import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/src/data/mobile_installation.dart';
import 'package:qr_scan_industry/src/exceptions/app_exceptions.dart';
import 'package:qr_scan_industry/src/http/api.dart';
import 'package:qr_scan_industry/src/model/announcement.dart';
import 'package:qr_scan_industry/src/model/company.dart';
import 'package:qr_scan_industry/src/model/user.dart';
import 'package:qr_scan_industry/src/notifications/announcement_card.dart';
import 'package:qr_scan_industry/src/notifications/announcements_service.dart';
import 'package:qr_scan_industry/strings.dart';

import 'support/test_data_provider.dart';

class _RealHttpOverrides extends HttpOverrides {}

void main() {
  group('announcementDeletesKey — изоляция от прочтений и по аккаунту', () {
    test('отличается от announcementReadsKey и зависит от сервера, компании и пользователя', () {
      const serverA = 'https://a.example.com';
      const serverB = 'https://b.example.com';
      final readKey = announcementReadsKey('u-1', serverA);
      final delKey =
          announcementDeletesKey('u-1', serverA, companyScope: '10');

      expect(delKey, isNot(readKey));
      expect(
        announcementDeletesKey('u-2', serverA, companyScope: '10'),
        isNot(delKey),
      );
      expect(
        announcementDeletesKey('u-1', serverA, companyScope: '20'),
        isNot(delKey),
      );
      expect(
        announcementDeletesKey('u-1', serverB, companyScope: '10'),
        isNot(delKey),
      );
    });
  });

  group('AnnouncementsApi + AnnouncementsService (loopback HTTP)', () {
    late HttpServer server;
    late Directory hiveDir;
    late Future<void> Function(HttpRequest req) handler;
    const installId = '11111111-1111-4111-8111-111111111111';

    setUpAll(() async {
      HttpOverrides.global = _RealHttpOverrides();
      handler = (req) async {
        req.response.statusCode = 404;
        await req.response.close();
      };
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) => handler(req));
      dotenv.testLoad(
        fileInput: 'API_ENDPOINT=http://127.0.0.1:${server.port}',
      );
    });

    tearDownAll(() async {
      await server.close(force: true);
      HttpOverrides.global = null;
    });

    Future<void> signInUser(String uuid, {int companyId = 10}) async {
      final provider = GlobalState.dataProvider;
      final user = User(username: 'u-$uuid', role: 'walker')
        ..uuid = uuid
        ..JWTToken = 'token-$uuid'
        ..companyId = '$companyId';
      GlobalState.authUser = user;
      await provider.userBox.put('auth_user', user);
      await provider.stringBox.put(mobileInstallationIdKey, installId);
      await provider.stringBox.put(
        installationMarkKey(uuid, API.baseUrl),
        encodeInstallationMark('1.1.0+1', DateTime.now()),
      );
    }

    setUp(() async {
      AnnouncementsService.instance.onLogout();
      hiveDir = await Directory.systemTemp.createTemp('announcement_del_');
      Hive.init(hiveDir.path);
      Hive.registerAdapter(UserAdapter(), override: true);
      Hive.registerAdapter(CompanyAdapter(), override: true);
      final companyBox = await Hive.openBox<Company>('company');
      await companyBox.put(
        'company',
        Company(id: 10, name: 'TestCo', allowRequestsWithoutQr: false),
      );
      await signInBeforeProvider(uuid: 'user-1');
      final provider = await testDataProvider();
      GlobalState.dataProvider = provider;
      await signInUser('user-1', companyId: 10);
      API.retryConnectionNow();
    });

    tearDown(() async {
      AnnouncementsService.instance.onLogout();
      await Hive.close();
      if (await hiveDir.exists()) {
        await hiveDir.delete(recursive: true);
      }
    });

    Map<String, dynamic> announcementJson({
      required String uuid,
      String kind = 'custom',
      String importance = 'normal',
      DateTime? readAt,
      DateTime? visibleUntil,
    }) =>
        {
          'announcement_uuid': uuid,
          'title': 'Заголовок $uuid',
          'body': 'Текст $uuid',
          'kind': kind,
          'importance': importance,
          'visible_from':
              DateTime.now().subtract(const Duration(hours: 1)).toUtc().toIso8601String(),
          'visible_until': (visibleUntil ??
                  DateTime.now().add(const Duration(hours: 6)))
              .toUtc()
              .toIso8601String(),
          if (readAt != null) 'read_at': readAt.toUtc().toIso8601String(),
        };

    test('deleteAnnouncement шлёт DELETE ?surface=mobile с X-Mobile-Installation-ID и принимает 204', () async {
      String? method;
      String? path;
      String? surface;
      String? headerInstall;
      handler = (req) async {
        method = req.method;
        path = req.uri.path;
        surface = req.uri.queryParameters['surface'];
        headerInstall = req.headers.value(API.installationHeader);
        req.response.statusCode = 204;
        await req.response.close();
      };

      await API().deleteAnnouncement(installId, 'ann-1');
      expect(method, 'DELETE');
      expect(path, '/v1/system/announcements/ann-1');
      expect(surface, 'mobile');
      expect(headerInstall, installId);

      // Повторное удаление также успешно при 204.
      await API().deleteAnnouncement(installId, 'ann-1');
    });

    test('deleteAnnouncement пробрасывает 404 / 403 / 409 как ServerFailureException', () async {
      for (final status in [404, 403, 409]) {
        handler = (req) async {
          req.response.statusCode = status;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({'detail': 'err-$status'}));
          await req.response.close();
        };
        await expectLater(
          () => API().deleteAnnouncement(installId, 'ann-$status'),
          throwsA(
            isA<ServerFailureException>()
                .having((e) => e.statusCode, 'statusCode', status),
          ),
        );
      }
    });

    test(
      'удаление прочитанного не меняет счётчик непрочитанных, не ставит read и игнорирует release',
      () async {
        final serverItems = [
          announcementJson(uuid: 'c-unread', importance: 'important'),
          announcementJson(
            uuid: 'c-read',
            readAt: DateTime.now().subtract(const Duration(minutes: 5)),
          ),
          announcementJson(uuid: 'r-1', kind: 'release'),
        ];
        final deletedOnServer = <String>[];
        handler = (req) async {
          if (req.method == 'GET' && req.uri.path == '/v1/system/announcements') {
            req.response.statusCode = 200;
            req.response.headers.contentType = ContentType.json;
            req.response.write(jsonEncode({'items': serverItems}));
            await req.response.close();
            return;
          }
          if (req.method == 'DELETE') {
            deletedOnServer.add(req.uri.pathSegments.last);
            req.response.statusCode = 204;
            await req.response.close();
            return;
          }
          req.response.statusCode = 404;
          await req.response.close();
        };

        await AnnouncementsService.instance.bootstrap();
        expect(AnnouncementsService.instance.current.value, hasLength(3));
        expect(AnnouncementsService.instance.unreadCount.value, 2);

        // Релизное объявление удалять нельзя.
        final relResult =
            await AnnouncementsService.instance.deleteAnnouncement('r-1');
        expect(relResult, AnnouncementDeleteResult.ignored);
        expect(deletedOnServer, isEmpty);

        // Удаление прочитанного не меняет счётчик непрочитанных (остаётся 2).
        final readResult =
            await AnnouncementsService.instance.deleteAnnouncement('c-read');
        expect(readResult, AnnouncementDeleteResult.deleted);
        expect(deletedOnServer, ['c-read']);
        expect(AnnouncementsService.instance.unreadCount.value, 2);

        // Удаление непрочитанного важного уменьшает счётчик и НЕ кладёт в reads.
        final unreadResult =
            await AnnouncementsService.instance.deleteAnnouncement('c-unread');
        expect(unreadResult, AnnouncementDeleteResult.deleted);
        expect(deletedOnServer, ['c-read', 'c-unread']);
        expect(AnnouncementsService.instance.unreadCount.value, 1);
        expect(
          GlobalState.dataProvider.stringBox
              .get(announcementReadsKey('user-1', API.baseUrl)),
          isNull,
        );
      },
    );

    test(
      'оффлайн-очередь удалений изолирована по пользователю и отправляется после возврата аккаунта',
      () async {
        final serverItems = [announcementJson(uuid: 'c-offline')];
        var deleteAvailable = false;
        final deleteCalls = <(String, String)>[];

        handler = (req) async {
          if (req.method == 'GET' && req.uri.path == '/v1/system/announcements') {
            req.response.statusCode = 200;
            req.response.headers.contentType = ContentType.json;
            req.response.write(jsonEncode({
              'items': deleteCalls.any((c) => c.$2 == 'c-offline')
                  ? <dynamic>[]
                  : serverItems,
            }));
            await req.response.close();
            return;
          }
          if (req.method == 'DELETE') {
            if (!deleteAvailable) {
              req.response.statusCode = 503;
              await req.response.close();
              return;
            }
            deleteCalls.add((
              req.headers.value('authorization') ?? '',
              req.uri.pathSegments.last,
            ));
            req.response.statusCode = 204;
            await req.response.close();
            return;
          }
          req.response.statusCode = 404;
          await req.response.close();
        };

        await AnnouncementsService.instance.bootstrap();
        final res = await AnnouncementsService.instance
            .deleteAnnouncement('c-offline');
        expect(res, AnnouncementDeleteResult.queuedOffline);
        expect(AnnouncementsService.instance.current.value, isEmpty);

        // Очередь удалений сохранена под ключом user-1, отдельно от прочтений.
        final delKey1 = announcementDeletesKey(
          'user-1',
          API.baseUrl,
          companyScope: '10',
        );
        expect(GlobalState.dataProvider.stringBox.get(delKey1), isNotNull);
        expect(
          GlobalState.dataProvider.stringBox
              .get(announcementReadsKey('user-1', API.baseUrl)),
          isNull,
        );

        // Смена пользователя на user-2: чужое удаление НЕ должно отправиться.
        deleteAvailable = true;
        AnnouncementsService.instance.onLogout();
        await signInUser('user-2', companyId: 10);
        await AnnouncementsService.instance.bootstrap();
        expect(deleteCalls, isEmpty);

        // Возврат user-1 после перезапуска: удаление уходит с его токеном.
        AnnouncementsService.instance.onLogout();
        await signInUser('user-1', companyId: 10);
        await AnnouncementsService.instance.bootstrap();
        expect(deleteCalls, [('Bearer token-user-1', 'c-offline')]);
        expect(GlobalState.dataProvider.stringBox.get(delKey1), isNull);
      },
    );

    test('истечение visible_until исключает карточку из кэша и счётчика без сети', () async {
      final expired = Announcement(
        uuid: 'c-expired',
        title: 'Старое',
        body: 'Истекло',
        visibleFrom: DateTime.now().subtract(const Duration(hours: 2)),
        visibleUntil: DateTime.now().subtract(const Duration(minutes: 1)),
      );
      final active = Announcement(
        uuid: 'c-active',
        title: 'Актуальное',
        body: 'Ещё идёт',
        visibleFrom: DateTime.now().subtract(const Duration(hours: 1)),
        visibleUntil: DateTime.now().add(const Duration(hours: 2)),
      );
      await GlobalState.dataProvider.stringBox.put(
        announcementsCacheKey('user-1', API.baseUrl),
        jsonEncode([expired.toJson(), active.toJson()]),
      );

      // Сеть недоступна (503).
      handler = (req) async {
        req.response.statusCode = 503;
        await req.response.close();
      };

      await AnnouncementsService.instance.bootstrap();
      expect(
        AnnouncementsService.instance.current.value.map((a) => a.uuid),
        ['c-active'],
      );
      expect(AnnouncementsService.instance.unreadCount.value, 1);
    });

    test(
      '403 и неповторяемая 400 при удалении откатывают локальное скрытие и чистят очередь удалений',
      () async {
        final serverItems = [
          announcementJson(uuid: 'c-403'),
          announcementJson(uuid: 'c-400'),
        ];
        var deleteStatus = 403;

        handler = (req) async {
          if (req.method == 'GET' && req.uri.path == '/v1/system/announcements') {
            req.response.statusCode = 200;
            req.response.headers.contentType = ContentType.json;
            req.response.write(jsonEncode({'items': serverItems}));
            await req.response.close();
            return;
          }
          if (req.method == 'DELETE') {
            req.response.statusCode = deleteStatus;
            req.response.write(jsonEncode({'detail': 'error'}));
            await req.response.close();
            return;
          }
          req.response.statusCode = 404;
          await req.response.close();
        };

        await AnnouncementsService.instance.bootstrap();
        expect(
          AnnouncementsService.instance.current.value.map((a) => a.uuid),
          containsAll(['c-403', 'c-400']),
        );

        final res403 =
            await AnnouncementsService.instance.deleteAnnouncement('c-403');
        expect(res403, AnnouncementDeleteResult.accessChanged);
        expect(
          AnnouncementsService.instance.current.value.map((a) => a.uuid),
          contains('c-403'),
        );
        final delKey = announcementDeletesKey(
          'user-1',
          API.baseUrl,
          companyScope: '10',
        );
        expect(GlobalState.dataProvider.stringBox.get(delKey), isNull);

        deleteStatus = 400;
        final res400 =
            await AnnouncementsService.instance.deleteAnnouncement('c-400');
        expect(res400, AnnouncementDeleteResult.failed);
        expect(
          AnnouncementsService.instance.current.value.map((a) => a.uuid),
          contains('c-400'),
        );
        expect(GlobalState.dataProvider.stringBox.get(delKey), isNull);
      },
    );
  });

  group('AnnouncementCard UI — кнопка «Удалить» только в окне просмотра для custom', () {
    final until = DateTime.now().add(const Duration(days: 3));

    Announcement sample({required String kind, String importance = 'normal'}) =>
        Announcement(
          uuid: 'a-$kind',
          title: 'Тестовое объявление',
          body: 'Подробный текст объявления',
          kind: kind,
          importance: importance,
          visibleFrom: DateTime.now().subtract(const Duration(hours: 1)),
          visibleUntil: until,
          readAt: DateTime.now(),
          targetVersion: kind == 'release' ? '1.1.0' : null,
          updateUrl: kind == 'release'
              ? 'https://www.rustore.ru/catalog/app/pakgroup.qr.scanner.prod'
              : null,
        );

    testWidgets(
      'custom (включая важное): на карточке кнопки «Удалить» нет, а в окне просмотра есть кнопка и подсказка',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ListView(
                children: [
                  AnnouncementCard(
                    announcement:
                        sample(kind: 'custom', importance: 'important'),
                  ),
                ],
              ),
            ),
          ),
        );

        // На самой карточке в списке иконки/кнопки удаления нет.
        expect(find.text(AnnouncementStrings.delete), findsNothing);
        expect(find.byIcon(Icons.delete_outline_rounded), findsNothing);

        // Открываем окно просмотра — кнопка «Удалить» и подсказка показаны.
        await tester.tap(find.byType(AnnouncementCard));
        await tester.pumpAndSettle();

        expect(find.text(AnnouncementStrings.delete), findsOneWidget);
        expect(find.text(AnnouncementStrings.deleteHint), findsOneWidget);
      },
    );

    testWidgets(
      'release: кнопки «Удалить» и подсказки нет ни на карточке, ни в окне просмотра',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ListView(
                children: [
                  AnnouncementCard(announcement: sample(kind: 'release')),
                ],
              ),
            ),
          ),
        );

        await tester.tap(find.byType(AnnouncementCard));
        await tester.pumpAndSettle();

        expect(find.text(MobileSupportStrings.update), findsOneWidget);
        expect(find.text(AnnouncementStrings.delete), findsNothing);
        expect(find.text(AnnouncementStrings.deleteHint), findsNothing);
      },
    );
  });
}

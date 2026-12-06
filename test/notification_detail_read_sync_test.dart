import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hive_ce/hive.dart';
import 'package:provider/provider.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/settings.dart';
import 'package:qr_scan_industry/src/data/data_provider.dart';
import 'package:qr_scan_industry/src/data/mobile_installation.dart';
import 'package:qr_scan_industry/src/http/api.dart';
import 'package:qr_scan_industry/src/model/announcement.dart';
import 'package:qr_scan_industry/src/model/notification.dart';
import 'package:qr_scan_industry/src/model/user.dart';
import 'package:qr_scan_industry/src/notifications/announcement_card.dart';
import 'package:qr_scan_industry/src/notifications/announcements_service.dart';
import 'package:qr_scan_industry/src/notifications/notifications_screen.dart';
import 'package:qr_scan_industry/src/notifications/notifications_service.dart';

import 'support/test_data_provider.dart';

class _RealHttpOverrides extends HttpOverrides {}

Announcement _announcement({
  String uuid = 'ann-1',
  DateTime? readAt,
}) =>
    Announcement(
      uuid: uuid,
      title: 'Плановые работы',
      body: 'Сервер будет обновляться с 22:00.',
      importance: 'important',
      kind: 'custom',
      visibleFrom: DateTime.now().subtract(const Duration(hours: 1)),
      visibleUntil: DateTime.now().add(const Duration(days: 2)),
      readAt: readAt,
    );

AppNotification _notification({
  String uuid = 'notif-1',
  bool isRead = false,
}) =>
    AppNotification(
      uuid: uuid,
      notificationType: NotificationTypes.assignedInspection,
      title: 'Назначен осмотр компрессора',
      description: 'Проверьте давление масла',
      status: isRead ? NotificationStatuses.viewed : NotificationStatuses.newStatus,
      isRead: isRead,
      readAt: isRead ? DateTime.utc(2026, 12, 6, 9, 5) : null,
      createdAt: DateTime.utc(2026, 12, 6, 9, 0),
      updatedAt: DateTime.utc(2026, 12, 6, 9, 0),
      priority: null,
      priorityDisplay: null,
      equipmentUuid: null,
      equipmentName: null,
      inspectionUuid: null,
      responsibleUserUuid: null,
      responsibleUserFullname: null,
      targetScope: 'personal',
      canOpenTarget: false,
      payload: const {},
    );

void main() {
  late Directory dir;
  late String previousBaseUrl;

  setUpAll(() {
    Hive.registerAdapter(UserAdapter(), override: true);
  });

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('a9_detail_sync_');
    Hive.init(dir.path);
    dotenv.testLoad(fileInput: 'API_ENDPOINT=http://127.0.0.1:9');
    previousBaseUrl = API.baseUrl;
    API.baseUrl = 'http://127.0.0.1:9';
    API.simulateOffline = true;
    API.retryConnectionNow();
  });

  tearDown(() async {
    AnnouncementsService.instance.onLogout();
    NotificationsService.instance.onLogout();
    API.simulateOffline = false;
    API.baseUrl = previousBaseUrl;
    API.retryConnectionNow();
    GlobalState.authUser = null;
    await Hive.close();
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  testWidgets(
    'открытый лист объявления обновляется с «Новая» на «Просмотрена» при '
    'отложенном прочтении, переживает ошибку, повтор и синхронизацию (A9)',
    (tester) async {
      final service = AnnouncementsService.instance;
      final ann = _announcement();
      var failRead = true;
      var readPostCount = 0;

      final server = (await tester.runAsync(() async {
        final s = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        s.listen((req) async {
          await req.drain<void>();
          if (req.method == 'PUT' && req.uri.path.endsWith('/read')) {
            readPostCount++;
            req.response.statusCode = failRead ? 503 : 200;
          } else {
            req.response
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..write(jsonEncode({'items': [ann.toJson()]}));
          }
          await req.response.close();
        });
        return s;
      }))!;
      addTearDown(() => tester.runAsync(() => server.close(force: true)));
      final liveUrl = 'http://127.0.0.1:${server.port}';
      API.baseUrl = liveUrl;
      API.simulateOffline = false;
      API.retryConnectionNow();

      final dp = (await tester.runAsync(() async {
        await Hive.openBox<String>('strings', bytes: Uint8List(0));
        await Hive.openBox<String>('account_state', bytes: Uint8List(0));
        await Hive.openBox<User>('users', bytes: Uint8List(0));
        final provider = await testDataProvider();
        GlobalState.dataProvider = provider;
        Settings.dataProvider = provider;
        await provider.ensureInstallationId();
        final user = User(username: 'walkerA', role: 'walker')
          ..uuid = 'user-a'
          ..JWTToken = 'jwt-a';
        GlobalState.authUser = user;
        await provider.stringBox.put(
          installationMarkKey('user-a', liveUrl),
          encodeInstallationMark('android|p|1|1', DateTime.now()),
        );
        await provider.stringBox.put(
          announcementsCacheKey('user-a', liveUrl),
          jsonEncode([ann.toJson()]),
        );
        return HttpOverrides.runWithHttpOverrides(
          () async {
            await service.bootstrap();
            return provider;
          },
          _RealHttpOverrides(),
        );
      }))!;

      expect(service.unreadCount.value, 1);

      late BuildContext sheetHostContext;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) {
                sheetHostContext = ctx;
                return ValueListenableBuilder<List<Announcement>>(
                  valueListenable: service.current,
                  builder: (_, items, __) => ListView(
                    children: [
                      for (final item in items)
                        AnnouncementCard(announcement: item),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Открываем лист ДО срабатывания отложенного события read.
      unawaited(
        showAnnouncementDetail(sheetHostContext, ann, autoMarkRead: false),
      );
      await tester.pumpAndSettle();

      expect(find.byType(BottomSheet), findsOneWidget);
      expect(find.text('Новая'), findsOneWidget);
      expect(find.text('Просмотрена'), findsNothing);
      // Все плашки в листе объявления лежат в одном плоском Wrap (без вложенного Wrap).
      expect(
        find.descendant(
          of: find.byType(BottomSheet),
          matching: find.byType(Wrap),
        ),
        findsOneWidget,
      );
      expect(service.unreadCount.value, 1);

      // 1. Отложенное событие прочтения при временной ошибке сервера (503):
      //    открытый лист сразу переключается на «Просмотрена», счётчик = 0,
      //    а отметка сохраняется в очереди досылки (announcementReadsKey).
      await tester.runAsync(
        () => HttpOverrides.runWithHttpOverrides(
          () => service.markRead(ann.uuid),
          _RealHttpOverrides(),
        ),
      );
      await tester.pumpAndSettle();

      expect(readPostCount, 1);
      expect(find.text('Просмотрена'), findsOneWidget);
      expect(find.text('Новая'), findsNothing);
      expect(service.unreadCount.value, 0);
      final pendingReadsKey = announcementReadsKey('user-a', liveUrl);
      expect(dp.stringBox.get(pendingReadsKey), contains(ann.uuid));

      // 2. Повторный вызов markRead идемпотентен и не сбивает счётчик.
      await tester.runAsync(
        () => HttpOverrides.runWithHttpOverrides(
          () => service.markRead(ann.uuid),
          _RealHttpOverrides(),
        ),
      );
      await tester.pumpAndSettle();
      expect(service.unreadCount.value, 0);
      expect(find.text('Просмотрена'), findsOneWidget);

      // 3. Повтор и синхронизация после восстановления сервера (200):
      //    POST .../read доходит, очередь досылки очищается, а открытый лист
      //    остаётся в состоянии «Просмотрена» со счётчиком 0.
      failRead = false;
      await tester.runAsync(
        () => HttpOverrides.runWithHttpOverrides(
          () => service.refresh(),
          _RealHttpOverrides(),
        ),
      );
      await tester.pumpAndSettle();

      expect(readPostCount, 2);
      expect(service.unreadCount.value, 0);
      expect(find.text('Просмотрена'), findsOneWidget);
      expect(find.text('Новая'), findsNothing);
      expect(dp.stringBox.get(pendingReadsKey), isNull);
    },
  );

  testWidgets(
    'открытый лист уведомления в NotificationsScreen синхронно показывает '
    '«Просмотрена» вместо устаревшей «Новая» (A9)',
    (tester) async {
      final dp = (await tester.runAsync(() async {
        await Hive.openBox<String>('strings', bytes: Uint8List(0));
        await Hive.openBox<String>('account_state', bytes: Uint8List(0));
        await Hive.openBox<User>('users', bytes: Uint8List(0));
        final provider = await testDataProvider();
        GlobalState.dataProvider = provider;
        Settings.dataProvider = provider;
        final user = User(username: 'walkerA', role: 'walker')
          ..uuid = 'user-a'
          ..JWTToken = 'jwt-a';
        GlobalState.authUser = user;
        return provider;
      }))!;

      final n = _notification(uuid: 'n-unread-1', isRead: false);
      final ns = NotificationsService.instance;

      final router = GoRouter(
        initialLocation: '/notifications',
        routes: [
          GoRoute(
            path: '/notifications',
            builder: (_, __) => const NotificationsScreen(),
          ),
        ],
      );
      addTearDown(() {
        ns.onLogout();
        router.dispose();
      });

      await tester.pumpWidget(
        Provider<DataProvider>.value(
          value: dp,
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.pump();

      // Подкладываем загруженное непрочитанное уведомление после старта экрана.
      ns.hasLoadedOnce.value = true;
      ns.isLoading.value = false;
      ns.notifications.value = [n];
      ns.unreadCount.value = 1;
      await tester.pumpAndSettle();

      // В списке карточка «Новая».
      expect(find.text('Новая'), findsOneWidget);
      expect(find.text('Просмотрена'), findsNothing);

      // Нажимаем на карточку: открывается лист И сразу срабатывает markRead.
      await tester.tap(find.text('Назначен осмотр компрессора'));
      await tester.pumpAndSettle();

      // И в открытом листе, и в списке — «Просмотрена»; «Новая» исчезла!
      expect(find.byType(BottomSheet), findsOneWidget);
      expect(find.text('Новая'), findsNothing);
      expect(find.text('Просмотрена'), findsAtLeastNWidgets(2));
      expect(ns.unreadCount.value, 0);
      ns.onLogout();
    },
  );
}

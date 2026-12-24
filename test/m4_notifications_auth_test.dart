import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/src/data/data_provider.dart';
import 'package:qr_scan_industry/src/exceptions/app_exceptions.dart';
import 'package:qr_scan_industry/src/http/api.dart';
import 'package:qr_scan_industry/src/http/token_refresher.dart';
import 'package:qr_scan_industry/src/model/user.dart';
import 'package:qr_scan_industry/src/notifications/notifications_service.dart';
import 'package:qr_scan_industry/src/notifications/push/notifications_task_handler.dart';
import 'package:qr_scan_industry/src/notifications/push/push_notifications_controller.dart';

import 'support/test_data_provider.dart';

void main() {
  late HttpServer server;
  late Future<void> Function(HttpRequest req) handler;
  late Directory tempDir;
  late DataProvider dataProvider;

  setUpAll(() async {
    dotenv.testLoad(fileInput: 'API_ENDPOINT=http://127.0.0.1:1\n');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) => handler(req));
  });

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('m4_notif_test_');
    Hive.init(tempDir.path);
    Hive.registerAdapter(UserAdapter(), override: true);
    dataProvider = await testDataProvider();
    GlobalState.dataProvider = dataProvider;
    GlobalState.authUser = User(username: 'walker', role: 'user')
      ..uuid = 'u-1'
      ..JWTToken = 'old-access'
      ..refreshToken = 'refresh-1';
    API.baseUrl = 'http://127.0.0.1:${server.port}';
    API.retryConnectionNow();
    API.simulateOffline = false;
    API.tokenRefresher = null;
    API.onAuthResponse = null;
    API.accessSession = () => dataProvider.accessSession;
    handler = (req) async {
      req.response.statusCode = 404;
      await req.response.close();
    };
  });

  tearDown(() async {
    API.tokenRefresher = null;
    API.onAuthResponse = null;
    API.accessSession = () => 0;
    API.simulateOffline = false;
    await Hive.close();
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  tearDownAll(() async {
    await server.close(force: true);
  });

  group('M4: openNotificationStream обновляет токен при 401', () {
    test('обменивает refresh_token, повторяет запрос 1 раз и открывает поток',
        () async {
      final seenAuth = <String?>[];
      final reportedStatuses = <int>[];
      var refreshCalls = 0;

      API.onAuthResponse = (status, token, session) {
        reportedStatuses.add(status);
      };
      API.tokenRefresher = TokenRefresher(
        currentAccess: () => GlobalState.authUser?.JWTToken,
        currentRefresh: () => GlobalState.authUser?.refreshToken,
        currentSession: () => dataProvider.accessSession,
        exchange: (refresh) async {
          refreshCalls++;
          return const TokenPair(access: 'fresh-access', refresh: 'refresh-2');
        },
        save: (pair) async {
          GlobalState.authUser!
            ..JWTToken = pair.access
            ..refreshToken = pair.refresh;
        },
      );

      handler = (req) async {
        seenAuth.add(req.headers.value('authorization'));
        if (req.headers.value('authorization') == 'Bearer old-access') {
          req.response
            ..statusCode = 401
            ..write('{"detail": "Token expired"}');
          await req.response.close();
          return;
        }
        req.response
          ..statusCode = 200
          ..headers.contentType = ContentType('text', 'event-stream')
          ..write('event: ping\ndata: {}\n\n');
        await req.response.close();
      };

      final handle = await API().openNotificationStream();
      final body = await utf8.decoder.bind(handle.response.stream).join();
      handle.close();

      expect(refreshCalls, 1);
      expect(seenAuth, ['Bearer old-access', 'Bearer fresh-access']);
      expect(reportedStatuses, [200]);
      expect(body, contains('event: ping'));
    });

    test(
        'при RefreshRejected уведомляет onAuthResponse(401) и бросает AuthExpiredException',
        () async {
      final reported = <(int, String?)>[];
      API.onAuthResponse = (status, token, session) {
        reported.add((status, token));
      };
      API.tokenRefresher = TokenRefresher(
        currentAccess: () => GlobalState.authUser?.JWTToken,
        currentRefresh: () => GlobalState.authUser?.refreshToken,
        currentSession: () => dataProvider.accessSession,
        exchange: (refresh) async => null,
        save: (_) async {},
      );

      handler = (req) async {
        req.response
          ..statusCode = 401
          ..write('{"detail": "Token revoked"}');
        await req.response.close();
      };

      await expectLater(
        API().openNotificationStream(),
        throwsA(isA<AuthExpiredException>()),
      );
      expect(reported, [(401, 'old-access')]);
    });

    test(
        'при временной недоступности refresh бросает RefreshUnavailableException без разлогина',
        () async {
      final reported = <int>[];
      API.onAuthResponse = (status, token, session) => reported.add(status);
      API.tokenRefresher = TokenRefresher(
        currentAccess: () => GlobalState.authUser?.JWTToken,
        currentRefresh: () => GlobalState.authUser?.refreshToken,
        currentSession: () => dataProvider.accessSession,
        exchange: (refresh) async => throw const SocketException('offline'),
        save: (_) async {},
      );

      handler = (req) async {
        req.response.statusCode = 401;
        await req.response.close();
      };

      await expectLater(
        API().openNotificationStream(),
        throwsA(isA<RefreshUnavailableException>()),
      );
      expect(reported, isEmpty);
    });
  });

  group(
      'M4: горячее обновление токена и защита от шторма 401 в фоновом изоляте',
      () {
    test(
        'pushServiceOnlyJwtChanged отличает смену токена от смены URL/установки',
        () {
      expect(
        pushServiceOnlyJwtChanged(
          savedUrl: 'https://api.example.com',
          savedJwt: 'old',
          currentUrl: 'https://api.example.com',
          currentJwt: 'new',
          savedInstallation: 'inst-1',
          currentInstallation: 'inst-1',
        ),
        isTrue,
      );
      expect(
        pushServiceOnlyJwtChanged(
          savedUrl: 'https://old.example.com',
          savedJwt: 'old',
          currentUrl: 'https://api.example.com',
          currentJwt: 'new',
          savedInstallation: 'inst-1',
          currentInstallation: 'inst-1',
        ),
        isFalse,
      );
      expect(
        pushServiceOnlyJwtChanged(
          savedUrl: 'https://api.example.com',
          savedJwt: 'old',
          currentUrl: 'https://api.example.com',
          currentJwt: 'new',
          savedInstallation: '',
          currentInstallation: 'inst-1',
        ),
        isFalse,
      );
    });

    test(
        'decideBackground401Action покрывает logout, свежий токен и лимит попыток',
        () {
      // 1. Пользователь вышел (sse_jwt очищен) -> немедленная остановка.
      expect(
        decideBackground401Action(
          currentJwt: 'old',
          storedJwt: null,
          consecutive401s: 0,
        ).action,
        Background401Action.stopLoggedOut,
      );
      expect(
        decideBackground401Action(
          currentJwt: 'old',
          storedJwt: '   ',
          consecutive401s: 0,
        ).action,
        Background401Action.stopLoggedOut,
      );

      // 2. В storage уже лежит новый токен -> подхватить без остановки.
      expect(
        decideBackground401Action(
          currentJwt: 'old',
          storedJwt: 'fresh',
          consecutive401s: 2,
        ).action,
        Background401Action.adoptFreshToken,
      );

      // 3. Ограниченные попытки с уведомлением main isolate (5s, 30s), затем остановка.
      final first = decideBackground401Action(
        currentJwt: 'old',
        storedJwt: 'old',
        consecutive401s: 0,
      );
      expect(first.action, Background401Action.notifyMainAndRetry);
      expect(first.retryDelay, const Duration(seconds: 5));

      final second = decideBackground401Action(
        currentJwt: 'old',
        storedJwt: 'old',
        consecutive401s: 1,
      );
      expect(second.action, Background401Action.notifyMainAndRetry);
      expect(second.retryDelay, const Duration(seconds: 30));

      final third = decideBackground401Action(
        currentJwt: 'old',
        storedJwt: 'old',
        consecutive401s: 2,
      );
      expect(third.action, Background401Action.stopExhausted);
      expect(third.retryDelay, isNull);
    });

    test(
        'decidePushTokenUpdateAction поднимает остановленный сервис при живой сессии',
        () {
      expect(
        decidePushTokenUpdateAction(
          isServiceRunning: true,
          isAuthorized: true,
          pushEnabled: true,
        ),
        PushTokenUpdateAction.sendToRunningTask,
      );
      expect(
        decidePushTokenUpdateAction(
          isServiceRunning: false,
          isAuthorized: true,
          pushEnabled: true,
        ),
        PushTokenUpdateAction.restartService,
      );
      expect(
        decidePushTokenUpdateAction(
          isServiceRunning: false,
          isAuthorized: false,
          pushEnabled: true,
        ),
        PushTokenUpdateAction.noop,
      );
      expect(
        decidePushTokenUpdateAction(
          isServiceRunning: true,
          isAuthorized: true,
          pushEnabled: false,
        ),
        PushTokenUpdateAction.noop,
      );
    });
  });

  group('NotificationsService.bootstrap isLoading при смене аккаунта', () {
    test(
      'поздний ответ getNotificationSettings прежней сессии не сбрасывает isLoading новой сессии',
      () async {
        final service = NotificationsService.instance;
        addTearDown(() => service.onLogout());

        final sessionASettingsStarted = Completer<void>();
        final releaseSessionA = Completer<void>();
        final sessionBSettingsStarted = Completer<void>();
        final releaseSessionB = Completer<void>();

        handler = (req) async {
          final auth = req.headers.value('authorization');
          if (req.uri.path == '/v1/company/notifications/mobile/settings') {
            if (auth == 'Bearer token-a') {
              if (!sessionASettingsStarted.isCompleted) {
                sessionASettingsStarted.complete();
              }
              await releaseSessionA.future;
            } else if (auth == 'Bearer token-b') {
              if (!sessionBSettingsStarted.isCompleted) {
                sessionBSettingsStarted.complete();
              }
              await releaseSessionB.future;
            }
            req.response
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..write(jsonEncode({
                'notifications_enabled': true,
                'realtime_enabled': false,
                'type_preferences': <String, bool>{},
                'status_preferences': <String, bool>{},
              }));
            await req.response.close();
            return;
          }
          if (req.uri.path == '/v1/company/notifications/mobile') {
            req.response
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..write(jsonEncode({
                'items': <Object>[],
                'unread_count': 0,
                'total': 0,
              }));
            await req.response.close();
            return;
          }
          if (req.uri.path == '/v1/system/announcements') {
            req.response
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..write('[]');
            await req.response.close();
            return;
          }
          req.response.statusCode = 404;
          await req.response.close();
        };

        // 1. Пользователь A запускает bootstrap(); запрос настроек ещё в полёте.
        GlobalState.authUser = User(username: 'user-a', role: 'user')
          ..uuid = 'u-a'
          ..JWTToken = 'token-a';
        final bootA = service.bootstrap();
        await sessionASettingsStarted.future;
        expect(service.isLoading.value, isTrue);

        // 2. Выход A сбрасывает isLoading.
        service.onLogout();
        expect(service.isLoading.value, isFalse);

        // 3. Пользователь B сразу входит и начинает свой bootstrap().
        GlobalState.authUser = User(username: 'user-b', role: 'user')
          ..uuid = 'u-b'
          ..JWTToken = 'token-b';
        final bootB = service.bootstrap();
        await sessionBSettingsStarted.future;
        expect(service.isLoading.value, isTrue);

        // 4. Запоздалый ответ A приходит во время загрузки B — isLoading у B остаётся true.
        releaseSessionA.complete();
        await bootA;
        expect(service.isLoading.value, isTrue);

        // 5. Завершаем загрузку B — isLoading корректно снимается.
        releaseSessionB.complete();
        await bootB;
        expect(service.isLoading.value, isFalse);
      },
    );
  });
}

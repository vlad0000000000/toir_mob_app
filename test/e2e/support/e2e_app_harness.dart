import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hive_ce/hive.dart';
// ignore: depend_on_referenced_packages
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/main.dart';
import 'package:qr_scan_industry/settings.dart';
import 'package:qr_scan_industry/src/data/access_session.dart';
import 'package:qr_scan_industry/src/data/account_data_store.dart';
import 'package:qr_scan_industry/src/data/data_provider.dart';
import 'package:qr_scan_industry/src/data/repair_photo_files.dart';
import 'package:qr_scan_industry/src/data/session_server.dart';
import 'package:qr_scan_industry/src/design/app_theme.dart';
import 'package:qr_scan_industry/src/http/api.dart';
import 'package:qr_scan_industry/src/http/token_refresher.dart';
import 'package:qr_scan_industry/src/login/login_screen.dart';
import 'package:qr_scan_industry/src/login/sign_out.dart';
import 'package:qr_scan_industry/src/model/mobile_build.dart';
import 'package:qr_scan_industry/src/notifications/announcements_service.dart';
import 'package:qr_scan_industry/src/notifications/notifications_service.dart';
import 'package:qr_scan_industry/src/notifications/push/push_notifications_controller.dart';
import 'package:qr_scan_industry/src/repairs/repairs_list_screen.dart';
import 'package:qr_scan_industry/src/spare_parts/spare_parts_screen.dart';
import 'package:qr_scan_industry/src/tasks/equipment_list_screen.dart';
import 'package:qr_scan_industry/src/utils/company_time.dart';
import 'package:qr_scan_industry/strings.dart';

import '../../support/test_data_provider.dart';
import 'fake_sampo_backend.dart';

class _LocalhostOnlyHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context);
    client.idleTimeout = const Duration(milliseconds: 50);
    return client;
  }
}

class _FakeImagePickerPlatform extends ImagePickerPlatform {
  final List<Uint8List> _images;
  int _index = 0;

  _FakeImagePickerPlatform(this._images);

  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async {
    if (_index >= _images.length) return null;
    final i = _index++;
    return XFile.fromData(_images[i], name: 'picked_$i.png');
  }
}

/// Полный каркас E2E-тестов уровня 2: поднимает настоящее приложение [MyApp]
/// с настоящим [GoRouter], настоящим [DataProvider]/Hive во временной папке и
/// программируемым [FakeSampoBackend] без Android-эмулятора.
class E2EAppHarness {
  final FakeSampoBackend backend;
  final Directory hiveDir;
  final HttpOverrides? _previousHttpOverrides;
  ImagePickerPlatform? _previousImagePicker;
  late DataProvider dataProvider;
  late GoRouter router;
  late GlobalKey<NavigatorState> _navigatorKey;
  VoidCallback? _accessBlockListener;
  VoidCallback? _authExpiredListener;
  bool _disposed = false;

  E2EAppHarness._({
    required this.backend,
    required this.hiveDir,
    required HttpOverrides? previousHttpOverrides,
  }) : _previousHttpOverrides = previousHttpOverrides;

  static Future<E2EAppHarness> create({
    bool seedDefaultWalker = true,
    bool onboardingCompleted = true,
    String initialLocation = '/',
    void Function(FakeSampoBackend backend)? configureBackend,
  }) async {
    TestWidgetsFlutterBinding.ensureInitialized();
    _installPlatformChannelMocks();
    final previousHttpOverrides = HttpOverrides.current;
    // TestWidgetsFlutterBinding по умолчанию подменяет HttpClient на заглушку,
    // отдающую 400 на все запросы. Восстанавливаем настоящий HttpClient для
    // локального FakeSampoBackend на 127.0.0.1.
    HttpOverrides.global = _LocalhostOnlyHttpOverrides();

    final backend = await FakeSampoBackend.start(
      seedDefaultWalker: seedDefaultWalker,
    );
    configureBackend?.call(backend);
    final hiveDir = await Directory.systemTemp.createTemp('sampo_e2e_');

    dotenv.testLoad(
      fileInput: '''
API_ENDPOINT=${backend.baseUrl}
APP_TITLE=Sampo E2E
APP_ID=local.sampo.mobile.e2e
APP_VERSION_CODE=100
APP_VERSION_NAME=1.0.0
''',
    );
    API.baseUrl = backend.baseUrl;
    API.simulateOffline = false;
    API.retryConnectionNow();
    // Фиксируем сборку синхронно, чтобы статический Future MobileBuild._current
    // не залипал в FakeAsync-зоне предыдущего теста между тестами в изоляте.
    MobileBuild.setCurrentForTesting(
      const MobileBuild(
        platform: 'android',
        packageName: 'local.sampo.mobile.e2e',
        buildNumber: 100,
        versionName: '1.0.0',
      ),
    );
    RepairPhotoFiles.dirOverrideForTest =
        Directory('${hiveDir.path}/repair_photos');

    final harness = E2EAppHarness._(
      backend: backend,
      hiveDir: hiveDir,
      previousHttpOverrides: previousHttpOverrides,
    );
    await harness._openProviderAndWire(
      initialLocation: initialLocation,
      onboardingCompleted: onboardingCompleted,
    );
    return harness;
  }

  /// Запускает сценарий внутри [E2EAppHarness] с гарантированной очисткой
  /// таймеров, Hive и HTTP-сервера даже при падении `expect` в середине теста.
  static Future<void> run(
    WidgetTester tester,
    Future<void> Function(E2EAppHarness harness) body, {
    bool seedDefaultWalker = true,
    bool onboardingCompleted = true,
    String initialLocation = '/',
    void Function(FakeSampoBackend backend)? configureBackend,
  }) async {
    final harness = await tester.runAsync(
      () => E2EAppHarness.create(
        seedDefaultWalker: seedDefaultWalker,
        onboardingCompleted: onboardingCompleted,
        initialLocation: initialLocation,
        configureBackend: configureBackend,
      ),
    );
    expect(harness, isNotNull);
    addTearDown(harness!.dispose);
    final prevHitTestFatal = WidgetController.hitTestWarningShouldBeFatal;
    WidgetController.hitTestWarningShouldBeFatal = true;
    try {
      await body(harness);
    } finally {
      WidgetController.hitTestWarningShouldBeFatal = prevHitTestFatal;
      await harness.finish(tester);
      await tester.runAsync(harness.dispose);
    }
  }

  Future<void> _openProviderAndWire({
    required String initialLocation,
    bool? onboardingCompleted,
  }) async {
    Hive.init(hiveDir.path);
    if (!Hive.isAdapterRegistered(0)) {
      registerAllHiveAdapters();
    }

    dataProvider = await testDataProvider(activeAccountScope: noAccountScope);
    GlobalState.dataProvider = dataProvider;
    Settings.dataProvider = dataProvider;
    // При холодном перезапуске с сохранённой сессией проверяем, не сменился
    // ли сервер (как делает main.dart), и открываем боксы вошедшей учётки.
    final restored = GlobalState.authUser;
    if (restored != null) {
      final stored = dataProvider.authUserServer ??
          dataProvider.userServer(restored.username);
      if (stored == null) {
        await dataProvider.rememberUserServer(restored.username);
        await dataProvider.rememberAuthUserServer();
        await dataProvider.ensureAccountScope(
          restored.uuid,
          username: restored.username,
        );
      } else if (!isSameServer(stored: stored, current: API.baseUrl)) {
        await signOut();
        dataProvider.pendingSessionNotice = SessionEndNotice(
          SessionEndReason.serverChanged,
          restored.username,
        );
      } else {
        if (dataProvider.authUserServer == null) {
          await dataProvider.rememberAuthUserServer();
        }
        await dataProvider.ensureAccountScope(
          restored.uuid,
          username: restored.username,
        );
      }
    }
    if (onboardingCompleted != null) {
      Settings.onboardingCompleted = onboardingCompleted;
      if (onboardingCompleted) {
        // Предзаполняем флаг онбординга для всех зарегистрированных пользователей
        // FakeSampoBackend, чтобы после ensureAccountScope при входе тесты сразу
        // попадали на главный экран /actions (если явно не тестируют онбординг).
        for (final user in backend.usersByUsername.values) {
          await dataProvider.ensureAccountScope(
            user.uuid,
            username: user.username,
          );
          Settings.onboardingCompleted = true;
        }
        await dataProvider.ensureAccountScope(null);
      }
    }
    // В хост-тестах фоновый Android foreground-сервис не запускаем.
    Settings.pushEnabled = false;

    CompanyTime.configure(dataProvider.companyTimezone);
    AppTheme.activeThemeId.value = Settings.themeId;

    await dataProvider.ensureInstallationId();
    await dataProvider.recoverPendingScans();
    await dataProvider.recoverPendingPeriodicTasks();
    dataProvider.loadSupportStatus(GlobalState.authUser);

    _navigatorKey = GlobalKey<NavigatorState>();
    router = createAppRouter(
      initialLocation: initialLocation,
      navigatorKey: _navigatorKey,
    );

    _wireAppCallbacks();
  }

  void _wireAppCallbacks() {
    API.onAccessBlocked = dataProvider.handleAccessBlocked;
    API.accessSession = () => dataProvider.accessSession;
    API.installationId = () => dataProvider.installationHeaderId;
    API.rawInstallationId = () => dataProvider.installationId;
    API.installedBuild = () => MobileBuild.known?.buildNumber ?? 100;
    API.onWorkBlocked = () => unawaited(dataProvider.refreshSupportStatus());
    API.onServerReachable =
        () => unawaited(dataProvider.registerInstallationIfPending());
    API.onAccessVersion = dataProvider.handleAccessVersion;
    API.onAuthResponse = dataProvider.handleAuthResponse;
    API.tokenRefresher = TokenRefresher(
      currentAccess: () => GlobalState.authUser?.JWTToken,
      currentRefresh: () => GlobalState.authUser?.refreshToken,
      currentSession: () => dataProvider.accessSession,
      exchange: dataProvider.api.refreshTokens,
      save: (pair) async {
        await dataProvider.saveRefreshedTokens(pair);
        unawaited(PushNotificationsController.instance.updateToken(pair.access));
      },
    );

    _accessBlockListener = () async {
      if (!GlobalState.isAuthorized) return;
      final stopping = signOut(revokeSession: true);
      router.go('/login');
      dataProvider.accessNoticeEvents.value++;
      await stopping;
    };
    dataProvider.accessBlockEvents.addListener(_accessBlockListener!);

    void signOutIfSessionExpired() {
      bool due() => shouldSignOutExpiredSession(
            expired: dataProvider.authExpired.value,
            authorized: GlobalState.isAuthorized,
            openForms: dataProvider.sessionSignOutHolds.value,
          );
      if (!due()) return;
      Future(() async {
        if (!due()) return;
        final login = GlobalState.authUser?.username;
        final stopping = signOut();
        dataProvider.pendingSessionNotice =
            SessionEndNotice(SessionEndReason.expired, login ?? '');
        router.go('/login');
        dataProvider.accessNoticeEvents.value++;
        await stopping;
      });
    }

    _authExpiredListener = signOutIfSessionExpired;
    dataProvider.authExpired.addListener(_authExpiredListener!);
    dataProvider.sessionSignOutHolds.addListener(_authExpiredListener!);
  }

  void _detachListeners() {
    if (_accessBlockListener != null) {
      dataProvider.accessBlockEvents.removeListener(_accessBlockListener!);
      _accessBlockListener = null;
    }
    if (_authExpiredListener != null) {
      dataProvider.authExpired.removeListener(_authExpiredListener!);
      dataProvider.sessionSignOutHolds.removeListener(_authExpiredListener!);
      _authExpiredListener = null;
    }
  }

  /// Монтирует реальное дерево [MyApp] на портретном телефоне (390×844).
  Future<void> pumpApp(
    WidgetTester tester, {
    Size surfaceSize = const Size(390, 844),
  }) async {
    tester.view.physicalSize = surfaceSize;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MyApp(
        key: UniqueKey(),
        dataProvider: dataProvider,
        router: router,
      ),
    );
    await pumpFrames(tester, count: 4);
  }

  void _clearApiCallbacks() {
    API.tokenRefresher = null;
    API.onAccessBlocked = null;
    API.onAccessVersion = null;
    API.onAuthResponse = null;
    API.onWorkBlocked = null;
    API.onServerReachable = null;
    API.accessSession = () => 0;
    API.installationId = () => null;
    API.rawInstallationId = () => null;
    API.installedBuild = () => null;
  }

  /// Ждёт завершения произвольного [Future], который может пересекать границу
  /// между реальным `dart:io` (Hive, HTTP) и `FakeAsync` (UI-коллбэки тестов).
  /// Поочерёдно даёт тик реальному event loop (`runAsync`) и `FakeAsync` (`pump`),
  /// исключая взаимную блокировку очередей.
  Future<T> awaitAsync<T>(
    WidgetTester tester,
    Future<T> future, {
    Duration timeout = const Duration(seconds: 10),
  }) async {
    var completed = false;
    late T value;
    Object? error;
    StackTrace? stackTrace;

    future.then(
      (v) {
        value = v;
        completed = true;
      },
      onError: (Object e, StackTrace st) {
        error = e;
        stackTrace = st;
        completed = true;
      },
    );

    final watch = Stopwatch()..start();
    while (!completed && watch.elapsed < timeout) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 5));
    }
    if (!completed) {
      throw TimeoutException('awaitAsync timed out after $timeout');
    }
    if (error != null) {
      Error.throwWithStackTrace(error!, stackTrace!);
    }
    return value;
  }

  /// Дожидается завершения всех активных HTTP-запросов к [FakeSampoBackend]
  /// и прокачивает кадры/микротаски, чтобы фоновые записи Hive и `.timeout()`
  /// таймеры успели корректно завершиться.
  Future<void> waitForNetworkIdle(
    WidgetTester tester, {
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final watch = Stopwatch()..start();
    var quietTicks = 0;
    var lastRequestCount = backend.requests.length;
    while (watch.elapsed < timeout) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 16));
      final currentCount = backend.requests.length;
      if (backend.inFlightCount == 0 &&
          currentCount == lastRequestCount &&
          !NotificationsService.instance.isLoading.value &&
          !dataProvider.isLoading) {
        quietTicks++;
        if (quietTicks >= 5) break;
        // Короткая пауза в тихих тиках даёт добежать очередям записи Hive
        // (CacheCommitQueue) после последнего HTTP-ответа до Hive.close().
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
      } else {
        lastRequestCount = currentCount;
        quietTicks = 0;
      }
    }
  }

  /// Перезапускает приложение «на холодную» поверх того же каталога Hive:
  /// размонтирует виджеты, ждёт завершения фоновых запросов, закрывает боксы
  /// и открывает приложение заново.
  ///
  /// [overrideBaseUrl] позволяет смоделировать смену `API_ENDPOINT` между
  /// запусками (для проверки сценария `SessionEndReason.serverChanged`).
  Future<void> reopenColdStart(
    WidgetTester tester, {
    String initialLocation = '/',
    Size surfaceSize = const Size(390, 844),
    String? overrideBaseUrl,
  }) async {
    _detachListeners();
    _clearApiCallbacks();
    dataProvider.stopSyncing();
    // Сначала размонтируем старое дерево, пока боксы ещё открыты, чтобы
    // dispose виджетов и уже запущенные фоновые запросы завершились без
    // HiveError('Box has already been closed').
    await tester.pumpWidget(const SizedBox.shrink());
    await waitForNetworkIdle(tester);
    // На реальном холодном старте RAM пустая: сбрасываем in-memory состояние
    // синглтонов уведомлений/объявлений (очереди на диске в stringBox остаются).
    NotificationsService.instance.onLogout();
    NotificationsService.instance.isLoading.value = false;
    NotificationsService.instance.hasLoadedOnce.value = false;
    AnnouncementsService.instance.onLogout();
    await awaitAsync(tester, PushNotificationsController.instance.stop());

    await awaitAsync(tester, Hive.close());
    if (overrideBaseUrl != null) {
      API.baseUrl = overrideBaseUrl;
    }
    await awaitAsync(
      tester,
      _openProviderAndWire(initialLocation: initialLocation),
    );
    await pumpApp(tester, surfaceSize: surfaceSize);
  }

  /// Заполняет форму [LoginScreen] и нажимает «Войти».
  Future<void> submitLoginForm(
    WidgetTester tester, {
    required String username,
    required String password,
  }) async {
    await waitUntilFound(tester, find.byType(LoginScreen));
    final fields = find.descendant(
      of: find.byType(LoginScreen),
      matching: find.byType(TextFormField),
    );
    expect(fields, findsNWidgets(2));
    await tester.enterText(fields.first, username);
    await tester.enterText(fields.last, password);
    final submit = find.widgetWithText(ElevatedButton, Strings.login);
    await tester.ensureVisible(submit);
    await tester.tap(submit);
  }

  /// Переводит приложение в офлайн-режим (имитация отсутствия сети).
  void goOffline() {
    API.simulateOffline = true;
  }

  /// Возвращает связь с [FakeSampoBackend].
  void goOnline() {
    API.simulateOffline = false;
    API.retryConnectionNow();
  }

  /// Быстрая авторизация напрямую через [DataProvider.login] и `mainSync()`
  /// (для тестов, где цель — проверить рабочие экраны, а не форму входа).
  Future<void> signInDirectly(
    WidgetTester tester, {
    String username = 'walker1',
    String password = 'password123',
  }) async {
    await tester.runAsync(() async {
      final user = await dataProvider.login(username, password);
      expect(user, isNotNull, reason: 'Ожидался успешный вход для $username');
      await dataProvider.mainSync();
      await dataProvider.syncCompany();
    });
  }

  /// Безопасная прокачка кадров под `testWidgets` (не зависает на бесконечных
  /// индикаторах и позволяет выполниться реальному async I/O в `runAsync`).
  Future<void> pumpFrames(
    WidgetTester tester, {
    int count = 5,
    Duration step = const Duration(milliseconds: 20),
  }) async {
    for (var i = 0; i < count; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(step);
    }
  }

  /// Детерминированное ожидание появления [finder] (учитывает реальный HTTP/Hive
  /// I/O через `tester.runAsync`).
  Future<void> waitUntilFound(
    WidgetTester tester,
    Finder finder, {
    Duration timeout = const Duration(seconds: 10),
    String? reason,
  }) async {
    final watch = Stopwatch()..start();
    while (finder.evaluate().isEmpty && watch.elapsed < timeout) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 16));
    }
    if (finder.evaluate().isEmpty) {
      final recentReqs = backend.requests
          .reversed
          .take(10)
          .toList()
          .reversed
          .map((r) => '${r.method} ${r.path}')
          .join(', ');
      final texts = tester
          .widgetList<Text>(find.byType(Text))
          .map((t) => t.data)
          .whereType<String>()
          .take(12)
          .join(' | ');
      final diag =
          'route=${router.location}; auth=${GlobalState.isAuthorized}; '
          'recentRequests=[$recentReqs]; visibleTexts=[$texts]';
      expect(
        finder,
        findsAtLeastNWidgets(1),
        reason: reason == null ? diag : '$reason ($diag)',
      );
      return;
    }
    expect(finder, findsAtLeastNWidgets(1), reason: reason);
  }

  /// Детерминированное ожидание выполнения произвольного условия [predicate]
  /// с прокачкой реального event loop (`runAsync`) и `FakeAsync` (`pump`).
  Future<void> waitForCondition(
    WidgetTester tester,
    bool Function() predicate, {
    Duration timeout = const Duration(seconds: 10),
    Duration step = const Duration(milliseconds: 16),
    String? reason,
  }) async {
    final watch = Stopwatch()..start();
    while (!predicate() && watch.elapsed < timeout) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(step);
    }
    expect(predicate(), isTrue, reason: reason);
  }

  /// Мгновенно убирает все активные и ожидающие `SnackBar` со всех
  /// [ScaffoldMessenger] в дереве, чтобы плавающие тосты (4 с в `FakeAsync`)
  /// не перекрывали нижние элементы списков при последующем `tester.tap(...)`
  /// при разной скорости I/O на CI и локальной машине.
  static Future<void> dismissSnackBars(WidgetTester tester) async {
    for (var attempt = 0; attempt < 5; attempt++) {
      final messengers = tester
          .stateList<ScaffoldMessengerState>(find.byType(ScaffoldMessenger))
          .toList();
      if (messengers.isEmpty) return;
      for (final messenger in messengers) {
        messenger.clearSnackBars();
        messenger.removeCurrentSnackBar();
      }
      await tester.pump();
      if (find.byType(SnackBar).evaluate().isEmpty) {
        return;
      }
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  /// Детерминированное ожидание исчезновения [finder].
  Future<void> waitUntilGone(
    WidgetTester tester,
    Finder finder, {
    Duration timeout = const Duration(seconds: 10),
    String? reason,
  }) async {
    final watch = Stopwatch()..start();
    while (finder.evaluate().isNotEmpty && watch.elapsed < timeout) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(finder, findsNothing, reason: reason);
  }

  /// Подменяет [ImagePickerPlatform.instance], отдавая тестовые PNG-байты
  /// из памяти через [XFile.fromData] при каждом `ImagePicker().pickImage`.
  Future<void> mockImagePickerBytes(List<List<int>> images) async {
    _previousImagePicker ??= ImagePickerPlatform.instance;
    ImagePickerPlatform.instance = _FakeImagePickerPlatform([
      for (final img in images) Uint8List.fromList(img),
    ]);
  }

  /// Останавливает фоновые задачи и ждёт завершения летящих HTTP-запросов
  /// перед выходом из `testWidgets`, чтобы не оставалось незавершённых
  /// FakeTimer'ов (`.timeout()` / keep-alive) и висящих очередей синглтонов.
  Future<void> finish(WidgetTester tester) async {
    _detachListeners();
    _clearApiCallbacks();
    RepairsListScreen.forgetFilter();
    SparePartsScreen.forgetFilter();
    EquipmentListScreen.forgetFilters();
    GlobalState.allowSyncMainOnce = false;
    API.simulateOffline = true;
    dataProvider.stopSyncing();
    await tester.pumpWidget(const SizedBox.shrink());
    if (dataProvider.userBox.isOpen) {
      GlobalState.authUser = null;
    }
    NotificationsService.instance.onLogout();
    NotificationsService.instance.isLoading.value = false;
    NotificationsService.instance.hasLoadedOnce.value = false;
    AnnouncementsService.instance.onLogout();
    await waitForNetworkIdle(tester);
    // Дожидаемся завершения цепочки _serialized в синглтоне
    // PushNotificationsController до выхода из FakeAsync-зоны этого теста,
    // иначе следующий тест в том же изоляте повиснет на _lifecycle.
    await awaitAsync(tester, PushNotificationsController.instance.stop());
    // Сдвигаем cacheGeneration и дренируем очередь записей в Hive, чтобы
    // уже летевший фоновый _mainSyncImpl не писал в закрываемые боксы.
    if (dataProvider.accountStateBox.isOpen) {
      await awaitAsync(tester, dataProvider.clearCachedData());
    }
    // Прокручиваем FakeAsync вперёд на случай, если остался короткий таймер
    // дебаунса/keep-alive или таймаут пинга API.isAlive (5 с), и закрываем
    // боксы с обеих сторон event loop.
    await tester.pump(const Duration(seconds: 6));
    await waitForNetworkIdle(tester);
    await awaitAsync(tester, Hive.close());
    API.simulateOffline = false;
  }

  /// Освобождает ресурсы каркаса (безопасно вызывать в `addTearDown(harness.dispose)`).
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _detachListeners();
    _clearApiCallbacks();
    dataProvider.stopSyncing();
    NotificationsService.instance.onLogout();
    NotificationsService.instance.isLoading.value = false;
    NotificationsService.instance.hasLoadedOnce.value = false;
    AnnouncementsService.instance.onLogout();
    await PushNotificationsController.instance.stop();
    if (dataProvider.userBox.isOpen) {
      GlobalState.authUser = null;
    }
    GlobalState.invalidateConnectionCache();
    MobileBuild.setCurrentForTesting(null);
    RepairPhotoFiles.dirOverrideForTest = null;
    RepairsListScreen.forgetFilter();
    SparePartsScreen.forgetFilter();
    EquipmentListScreen.forgetFilters();
    GlobalState.allowSyncMainOnce = false;
    if (_previousImagePicker != null) {
      ImagePickerPlatform.instance = _previousImagePicker!;
      _previousImagePicker = null;
    }
    API.simulateOffline = false;
    API.retryConnectionNow();
    HttpOverrides.global = _previousHttpOverrides;
    try {
      await Hive.close().timeout(const Duration(seconds: 3));
    } catch (_) {}
    await backend.close();
    if (hiveDir.existsSync()) {
      try {
        await hiveDir.delete(recursive: true);
      } catch (_) {}
    }
  }

  static void _installPlatformChannelMocks() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    const packageInfoChannel = MethodChannel(
      'dev.fluttercommunity.plus/package_info',
    );
    messenger.setMockMethodCallHandler(packageInfoChannel, (call) async {
      if (call.method == 'getAll') {
        return <String, dynamic>{
          'appName': 'Sampo E2E',
          'packageName': 'local.sampo.mobile.e2e',
          'version': '1.0.0',
          'buildNumber': '100',
          'buildSignature': '',
        };
      }
      return null;
    });

    const urlLauncherChannel = MethodChannel(
      'plugins.flutter.io/url_launcher',
    );
    messenger.setMockMethodCallHandler(urlLauncherChannel, (call) async {
      if (call.method == 'canLaunch') return true;
      return true;
    });

    const connectivityChannel = MethodChannel(
      'dev.fluttercommunity.plus/connectivity',
    );
    messenger.setMockMethodCallHandler(connectivityChannel, (call) async {
      if (call.method == 'check') return ['wifi'];
      return null;
    });

    const foregroundTaskChannel = MethodChannel(
      'flutter_foreground_task/methods',
    );
    messenger.setMockMethodCallHandler(foregroundTaskChannel, (call) async {
      if (call.method == 'isRunningService') return false;
      if (call.method == 'checkNotificationPermission') return 0;
      return true;
    });

    const localNotificationsChannel = MethodChannel(
      'dexterous.com/flutter/local_notifications',
    );
    messenger.setMockMethodCallHandler(localNotificationsChannel, (call) async {
      return true;
    });
  }
}

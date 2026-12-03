import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import '../../../global_state.dart';
import '../../../settings.dart';
import '../../http/api.dart';
import 'notifications_task_handler.dart';

/// Работающий сервис нужно перезапустить: он держит SSE не с тем адресом
/// ([savedUrl]) или не с тем токеном ([savedJwt]), что у вошедшего сейчас.
///
/// Так бывает после обновления сборки: Android сам поднимает сервис
/// (`autoRunOnMyPackageReplaced`, после перезагрузки — `autoRunOnBoot`) с
/// данными, сохранёнными прошлой сборкой, — адресом прошлого сервера и его
/// токеном. Раньше [PushNotificationsController.ensureRunning] видел «сервис
/// работает» и ничего не делал, и пуши о новых задачах шли со старого сервера
/// или не шли вовсе (стенд 05.11: `Failed host lookup` на адрес dev-сервера,
/// хотя приложение работало с локальным стендом).
///
/// И не с той установкой ([savedInstallation]): установку зарегистрировали
/// после запуска сервиса — его поток всё ещё без заголовка
/// `X-Mobile-Installation-ID` и получает карточки 1.0 вместо сигналов
/// объявлений. Пустое значение — «без заголовка».
bool pushServiceNeedsRestart({
  required String? savedUrl,
  required String? savedJwt,
  required String currentUrl,
  required String currentJwt,
  String? savedInstallation,
  String? currentInstallation,
}) =>
    (savedUrl ?? '').trim() != currentUrl.trim() ||
    (savedJwt ?? '').trim() != currentJwt.trim() ||
    (savedInstallation ?? '').trim() != (currentInstallation ?? '').trim();

/// Показывать ли системный запрос разрешения на уведомления.
///
/// Только по действию пользователя ([askPermission]: вход, переключатель и
/// перезапуск в настройках) и только если разрешения ещё нет. Автоматические
/// запуски ([PushNotificationsController.ensureRunning], watchdog) его лишь
/// проверяют. Запрос из них зацикливался: системное окно переводит
/// приложение в `inactive`, после ответа оно снова `resumed`, и
/// `ensureRunning` спрашивал опять. Сканер на каждом круге гасил и поднимал
/// камеру, превью мигало (отчёт тестирования ремонтов, п. 1.2). На Android 14
/// после второго отказа окно уже не показывается, но цикл шёл дальше.
bool shouldRequestNotificationPermission({
  required NotificationPermission current,
  required bool askPermission,
}) =>
    askPermission && current != NotificationPermission.granted;

class PushNotificationsController {
  PushNotificationsController._();

  static final PushNotificationsController instance =
      PushNotificationsController._();

  static const String _channelId = 'notifications_sse_service';
  static const String _channelName = 'Уведомления (фоновый канал)';

  /// Интервал watchdog'а — раз в полторы минуты проверяем, что сервис жив.
  static const Duration _watchdogInterval = Duration(seconds: 90);

  bool _initialized = false;
  Timer? _watchdog;

  /// Хвост очереди запусков и остановок сервиса.
  ///
  /// [start] и [stop] идут строго по одному, в порядке вызова. Без этого
  /// они пересекались: при блокировке доступа выход не дожидается остановки
  /// сервиса (экран входа открывается сразу), и обходчик успевал войти
  /// снова — новый [start] шёл одновременно со старым [stop], и тот мог
  /// остановить уже запущенный сервис или стереть сохранённый токен нового
  /// аккаунта. Уведомления молча переставали приходить. Сюда же попадают
  /// запуски из [ensureRunning] и watchdog'а.
  Future<void> _lifecycle = Future<void>.value();

  /// Выполняет [operation] после всех ранее поставленных запусков и
  /// остановок. Ошибка одной операции очередь не останавливает.
  Future<T> _serialized<T>(Future<T> Function() operation) {
    final previous = _lifecycle;
    final done = Completer<void>();
    _lifecycle = done.future;
    return previous.then((_) => operation()).whenComplete(done.complete);
  }

  /// Конфигурируем foreground task на старте приложения.
  /// Безопасно вызывать многократно.
  void init() {
    if (_initialized) return;
    if (kIsWeb || !Platform.isAndroid) return;
    _initialized = true;

    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: _channelId,
        channelName: _channelName,
        channelDescription: 'Поддерживает соединение для получения уведомлений',
        // MIN — нотификация уходит в «Тихие» (без иконки в статус-баре,
        // без peek, без звука). Полностью скрыть нельзя: foreground service
        // обязан показывать notification (Android API 26+).
        channelImportance: NotificationChannelImportance.MIN,
        priority: NotificationPriority.MIN,
        onlyAlertOnce: true,
      ),
      iosNotificationOptions: const IOSNotificationOptions(
        showNotification: false,
        playSound: false,
      ),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.nothing(),
        // Поднимаем сервис обратно после ребута устройства и после
        // обновления приложения — иначе пуши приходят только пока юзер
        // не выключил телефон.
        autoRunOnBoot: true,
        autoRunOnMyPackageReplaced: true,
        allowWakeLock: true,
        allowWifiLock: true,
      ),
    );
  }

  /// Стартует foreground-сервис с актуальным JWT и base URL.
  /// Без авторизации не запускается.
  /// **НЕ дёргает battery optimization** — это делается вручную через
  /// [requestBatteryOptimizationException] из экрана настроек.
  ///
  /// В очереди с [stop] — см. [_lifecycle]. Проверки авторизации и токена
  /// выполняются уже в свой черёд, а не в момент вызова: к тому времени
  /// пользователь мог смениться.
  ///
  /// [askPermission] — показать запрос разрешения на уведомления, если его
  /// нет. Только для вызовов по действию пользователя, см.
  /// [shouldRequestNotificationPermission]. Без разрешения и без запроса
  /// сервис не запускается.
  Future<bool> start({bool askPermission = false}) =>
      _serialized(() => _start(askPermission: askPermission));

  Future<bool> _start({required bool askPermission}) async {
    if (kIsWeb || !Platform.isAndroid) return false;
    if (!GlobalState.isAuthorized) return false;
    // Пользователь мог отключить пуши в настройках — уважаем это.
    if (!Settings.pushEnabled) {
      debugPrint('[Push] start aborted: disabled by user');
      return false;
    }
    final token = GlobalState.authUser?.JWTToken;
    if (token == null || token.isEmpty) {
      debugPrint('[Push] start aborted: no JWT');
      return false;
    }

    // Адрес — тот же, что у всех запросов приложения: без завершающего слеша.
    // Сырой `API_ENDPOINT` со слешем дал бы сервису `//v1/...` и 404.
    final baseUrl = API.baseUrl;
    if (baseUrl.isEmpty) {
      debugPrint('[Push] start aborted: no API_ENDPOINT');
      return false;
    }

    init();

    // Только notification permission — необходим для foreground-сервиса
    // на Android 13+. Без него сервис стартует, но persistent-уведомление
    // не показывается и систем может прибить сервис.
    final notifPerm = await FlutterForegroundTask.checkNotificationPermission();
    debugPrint('[Push] notification permission: $notifPerm');
    if (notifPerm != NotificationPermission.granted) {
      if (!shouldRequestNotificationPermission(
        current: notifPerm,
        askPermission: askPermission,
      )) {
        debugPrint('[Push] start skipped: no notification permission, '
            'automatic start does not ask');
        return false;
      }
      final newPerm =
          await FlutterForegroundTask.requestNotificationPermission();
      debugPrint('[Push] notification permission after request: $newPerm');
      if (newPerm != NotificationPermission.granted) {
        debugPrint('[Push] start aborted: user denied notifications');
        return false;
      }
    }

    // Прокидываем токен и base URL в изолят сервиса.
    await FlutterForegroundTask.saveData(key: 'sse_base_url', value: baseUrl);
    await FlutterForegroundTask.saveData(key: 'sse_jwt', value: token);
    await FlutterForegroundTask.saveData(
      key: pushInstallationKey,
      value: GlobalState.dataProvider.installationHeaderId ?? '',
    );

    if (await FlutterForegroundTask.isRunningService) {
      debugPrint('[Push] service already running — restart with new token');
      final result = await FlutterForegroundTask.restartService();
      return result is ServiceRequestSuccess;
    }

    debugPrint('[Push] starting foreground service…');
    final result = await FlutterForegroundTask.startService(
      serviceId: 736251,
      notificationTitle: 'Уведомления активны',
      notificationText: 'Слежу за новыми событиями',
      notificationIcon: null,
      callback: notificationsForegroundCallback,
    );
    final ok = result is ServiceRequestSuccess;
    debugPrint('[Push] startService result: $result (ok=$ok)');

    // Battery optimization автоматически НЕ просим — это раздражает и не
    // обязательно. Пользователь может явно разрешить из «Настройки уведомлений
    // → Push в фоне → Разрешить» если столкнётся с потерей сервиса на
    // агрессивных OEM (Xiaomi/Huawei/Samsung).
    if (ok) {
      _ensureWatchdog();
    }

    return ok;
  }

  /// Проверяет, что foreground-сервис жив, и поднимает его при необходимости.
  /// Безопасно вызывать на каждом resume — если сервис работает,
  /// никаких действий не делается.
  ///
  /// Разрешение на уведомления не запрашивает, только проверяет. Выданное
  /// в настройках системы подхватится при возврате в приложение, а запрет
  /// не превращается в бесконечный цикл запросов
  /// ([shouldRequestNotificationPermission]).
  Future<void> ensureRunning() async {
    if (kIsWeb || !Platform.isAndroid) return;
    if (!GlobalState.isAuthorized || !Settings.pushEnabled) {
      _cancelWatchdog();
      try {
        if (await FlutterForegroundTask.isRunningService) {
          debugPrint(
            '[Push] ensureRunning: unauthorized or disabled, stopping service',
          );
          await stop();
        }
      } catch (e) {
        debugPrint('[Push] ensureRunning stop error: $e');
      }
      return;
    }
    try {
      final running = await FlutterForegroundTask.isRunningService;
      if (!running) {
        debugPrint('[Push] ensureRunning: service is down, restarting');
        await start();
        return;
      }
      // Работает — но с теми ли адресом и токеном: после обновления сборки
      // Android поднимает его сам, с данными прошлой ([pushServiceNeedsRestart]).
      final stale = pushServiceNeedsRestart(
        savedUrl: await FlutterForegroundTask.getData<String>(
          key: 'sse_base_url',
        ),
        savedJwt: await FlutterForegroundTask.getData<String>(key: 'sse_jwt'),
        currentUrl: API.baseUrl,
        currentJwt: GlobalState.authUser?.JWTToken ?? '',
        savedInstallation: await FlutterForegroundTask.getData<String>(
          key: pushInstallationKey,
        ),
        currentInstallation: GlobalState.dataProvider.installationHeaderId,
      );
      if (stale) {
        debugPrint('[Push] ensureRunning: stale url or token, restarting');
        // Не поднялся с новыми (пуши выключены, нет разрешения) — гасим:
        // со старыми адресом и токеном он только стучится в чужой сервер.
        if (!await start()) await stop();
      } else {
        _ensureWatchdog();
      }
    } catch (e) {
      debugPrint('[Push] ensureRunning error: $e');
    }
  }

  void _ensureWatchdog() {
    if (kIsWeb || !Platform.isAndroid) return;
    if (_watchdog != null) return;
    _watchdog = Timer.periodic(_watchdogInterval, (_) => _watchdogTick());
  }

  void _cancelWatchdog() {
    _watchdog?.cancel();
    _watchdog = null;
  }

  Future<void> _watchdogTick() async {
    if (!GlobalState.isAuthorized) {
      _cancelWatchdog();
      return;
    }
    try {
      final running = await FlutterForegroundTask.isRunningService;
      if (!running) {
        debugPrint('[Push] watchdog: service not running — restart');
        await start();
      }
    } catch (e) {
      debugPrint('[Push] watchdog tick error: $e');
    }
  }

  /// Останавливаем сервис (logout / disable realtime).
  ///
  /// В очереди с [start] — см. [_lifecycle]: запуск нового аккаунта начнётся
  /// только после того, как эта остановка сотрёт токен старого.
  Future<void> stop() {
    // Watchdog гасим сразу, не дожидаясь очереди: иначе он успел бы
    // поставить в неё лишний запуск уже вышедшего пользователя.
    _cancelWatchdog();
    return _serialized(_stop);
  }

  Future<void> _stop() async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      if (await FlutterForegroundTask.isRunningService) {
        await FlutterForegroundTask.stopService();
      }
      await FlutterForegroundTask.removeData(key: 'sse_base_url');
      await FlutterForegroundTask.removeData(key: 'sse_jwt');
      await FlutterForegroundTask.removeData(key: pushInstallationKey);
    } catch (e) {
      debugPrint('[Push] stop failed: $e');
    }
  }

  /// Запрос на выключение battery optimization — вызывается только
  /// явным действием пользователя из настроек уведомлений.
  ///
  /// На многих OEM (Xiaomi/Huawei/Oppo/Samsung) показывается system-chooser
  /// «Завершить действие через Battery Saver» — это норма, пользователь
  /// должен выбрать системный диалог и разрешить.
  Future<bool> requestBatteryOptimizationException() async {
    if (kIsWeb || !Platform.isAndroid) return false;
    try {
      if (await FlutterForegroundTask.isIgnoringBatteryOptimizations) {
        return true;
      }
      await FlutterForegroundTask.requestIgnoreBatteryOptimization();
      return await FlutterForegroundTask.isIgnoringBatteryOptimizations;
    } catch (e) {
      debugPrint('[Push] requestIgnoreBatteryOptimization failed: $e');
      return false;
    }
  }

  /// Диагностический статус — для UI «почему не работает».
  Future<PushDiagnostics> diagnose() async {
    if (kIsWeb || !Platform.isAndroid) {
      return const PushDiagnostics(
        platformSupported: false,
        notificationPermission: 'n/a',
        batteryOptIgnored: false,
        serviceRunning: false,
      );
    }
    final perm = await FlutterForegroundTask.checkNotificationPermission();
    final battery = await FlutterForegroundTask.isIgnoringBatteryOptimizations;
    final running = await FlutterForegroundTask.isRunningService;
    return PushDiagnostics(
      platformSupported: true,
      notificationPermission: perm.toString(),
      batteryOptIgnored: battery,
      serviceRunning: running,
    );
  }
}

class PushDiagnostics {
  final bool platformSupported;
  final String notificationPermission;
  final bool batteryOptIgnored;
  final bool serviceRunning;

  const PushDiagnostics({
    required this.platformSupported,
    required this.notificationPermission,
    required this.batteryOptIgnored,
    required this.serviceRunning,
  });

  @override
  String toString() => 'PushDiagnostics(supported=$platformSupported, '
      'perm=$notificationPermission, batteryIgnored=$batteryOptIgnored, '
      'running=$serviceRunning)';
}

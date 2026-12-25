import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:http/http.dart' as http;

import '../../model/announcement.dart';
import '../sse_line_parser.dart';

/// Точка входа для изолята foreground-сервиса.
/// Должна быть top-level + `vm:entry-point`.
@pragma('vm:entry-point')
void notificationsForegroundCallback() {
  FlutterForegroundTask.setTaskHandler(NotificationsTaskHandler());
}

/// Ключ сохранённого uuid уведомления, по пушу которого тапнули, — для
/// холодного старта: основной изолят отметит его прочитанным после входа.
const String pushTapNotificationKey = 'push_tap_notification';

/// Сигнал SSE «статус поддержки версии изменился» — перечитать
/// `GET /v1/mobile/support-status`.
const String supportChangedEvent = 'mobile_support_changed';

/// Сигнал SSE «объявления изменились» — перечитать
/// `GET /v1/system/announcements`.
const String announcementsChangedEvent = 'announcements_changed';

/// Событие SSE — сигнал служебных методов, а не запись центра уведомлений:
/// пуш по нему не показываем.
bool isClientSignalEvent(String event) =>
    event == supportChangedEvent || event == announcementsChangedEvent;

/// Сигнал SSE «ППР изменился» (бэкенд `6296b61`): стартовал, выдал ждавшие
/// оборудование задачи, выполнен или закрыт — перечитать ППР. Пуша нет.
const String pprChangedEvent = 'ppr_changed';

/// Через сколько фоновый сервис повторит проверку объявлений после
/// временного сбоя (нет связи, 5xx, 408, 429).
const Duration announcementRetryDelay = Duration(minutes: 1);

/// Ответ проверки объявлений — временный сбой, который лечится повтором.
bool isTransientAnnouncementStatus(int statusCode) =>
    statusCode >= 500 || statusCode == 408 || statusCode == 429;

/// Паузы ожидания свежего токена от основного изолята после 401 в фоновом
/// обработчике (M4). После исчерпания попыток сервис останавливается, чтобы
/// исключить бесконечный шторм 401 на `/mobile/stream`.
const List<Duration> backgroundUnauthorizedRetryDelays = [
  Duration(seconds: 5),
  Duration(seconds: 30),
];

/// Решение фонового обработчика при получении `401` (M4).
enum Background401Action {
  /// В storage пустой `sse_jwt` — пользователь вышел, останавливаем сервис.
  stopLoggedOut,

  /// В storage уже лежит новый токен (`!= currentJwt`) — переподключаемся с ним.
  adoptFreshToken,

  /// Просим основной изолят обновить токен и ждём следующую ограниченную попытку.
  notifyMainAndRetry,

  /// Лимит попыток на один и тот же отклонённый токен исчерпан — гасим канал
  /// до следующего пробуждения приложения (`ensureRunning`).
  stopExhausted,
}

/// Чистое правило реакции фонового изолята на `401` (M4) — выделено для
/// прямого покрытия unit-тестами.
({Background401Action action, Duration? retryDelay}) decideBackground401Action({
  required String currentJwt,
  required String? storedJwt,
  required int consecutive401s,
}) {
  final fresh = (storedJwt ?? '').trim();
  if (fresh.isEmpty) {
    return (action: Background401Action.stopLoggedOut, retryDelay: null);
  }
  if (fresh != currentJwt.trim()) {
    return (action: Background401Action.adoptFreshToken, retryDelay: null);
  }
  if (consecutive401s >= backgroundUnauthorizedRetryDelays.length) {
    return (action: Background401Action.stopExhausted, retryDelay: null);
  }
  return (
    action: Background401Action.notifyMainAndRetry,
    retryDelay: backgroundUnauthorizedRetryDelays[consecutive401s],
  );
}

/// Ключ UUID установки для изолята сервиса — рядом с адресом и токеном
/// (`sse_base_url`, `sse_jwt`). Пусто — установка не зарегистрирована, поток
/// идёт без заголовка, и сервер шлёт карточки 1.0.
const String pushInstallationKey = 'sse_installation_id';

/// Заголовки установки для запросов изолята. Имя — `API.installationHeader`:
/// `api.dart` в изолят не тянем, он читает `.env` и общий клиент приложения.
Map<String, String> pushInstallationHeaders(String installationId) =>
    installationId.isEmpty
        ? const {}
        : {'X-Mobile-Installation-ID': installationId};

/// uuid уведомления из payload локального пуша (`uuid`, см.
/// [NotificationsTaskHandler._showLocalNotification]). `null` — нет или
/// payload не разобрался.
String? pushNotificationUuidOf(String? payload) {
  if (payload == null || payload.isEmpty) return null;
  try {
    final data = jsonDecode(payload);
    final uuid = data is Map ? data['uuid'] : null;
    return uuid is String && uuid.isNotEmpty ? uuid : null;
  } catch (_) {
    return null;
  }
}

/// Обработчик тапа по локальному пушу, который вызывается из background-изолята
/// (когда основное приложение убито/в фоне). Должен быть top-level и
/// помечен `vm:entry-point`.
@pragma('vm:entry-point')
Future<void> onLocalNotificationBackgroundTap(
    NotificationResponse response) async {
  // Ставим персистентный флаг — main isolate подхватит его в
  // `PushNotificationRouter.init()` и сделает редирект на /notifications,
  // даже если активити запустилась через launchApp (не через contentIntent).
  // Вместе с ним — само уведомление, чтобы отметить его прочитанным.
  // Дожидаемся записи до запуска активити — см. `_onLocalTap`.
  try {
    await FlutterForegroundTask.saveData(key: 'push_tap_pending', value: true);
    final notificationUuid = pushNotificationUuidOf(response.payload);
    if (notificationUuid != null) {
      await FlutterForegroundTask.saveData(
          key: pushTapNotificationKey, value: notificationUuid);
    }
  } catch (_) {}
  // Поднимаем активити на экран уведомлений.
  try {
    FlutterForegroundTask.launchApp('/notifications');
  } catch (_) {}
}

class NotificationsTaskHandler extends TaskHandler {
  static const String _eventsChannelId = 'notifications_events';
  static const String _eventsChannelName = 'Уведомления';

  final FlutterLocalNotificationsPlugin _localNotifications =
      FlutterLocalNotificationsPlugin();

  http.Client? _client;
  StreamSubscription<String>? _sseSub;
  Timer? _reconnectTimer;
  Timer? _keepaliveTimer;
  DateTime _lastSseActivity = DateTime.now();

  /// Если на SSE-потоке ничего не приходило дольше, чем этот порог —
  /// считаем соединение «тихо умершим» (TCP-сокет не отдал FIN) и
  /// перезапускаем подключение. Покрывает доза-режим и силовое
  /// убиение сокетов сетью оператора.
  static const Duration _silentDropThreshold = Duration(minutes: 3);
  static const Duration _keepaliveCheckInterval = Duration(seconds: 60);

  /// Паузы перед переподключением после **отказа** сервера (ответ не 200),
  /// по числу отказов подряд; дальше — последняя.
  ///
  /// Раньше и отказ, и обрыв связи переподключались через 5 секунд. Обрыв —
  /// пусть: без сети запрос до сервера не доходит. А отказ сам не пройдёт:
  /// при закрытом доступе компании (тариф истёк — 403) или протухшем токене
  /// (401) сервис, поднятый после перезагрузки телефона, стучался бы каждые
  /// 5 секунд, пока обходчик не откроет приложение, — тысячи запросов в
  /// сутки и батарея. Разлогинить его тут некому: это делает основное
  /// приложение по 403 своего запроса, а сюда его клиент не доходит. Сервис
  /// при этом не останавливаем: продлят тариф — уведомления вернутся сами,
  /// не позже чем через 15 минут.
  static const List<Duration> _refusalDelays = [
    Duration(seconds: 5),
    Duration(seconds: 30),
    Duration(minutes: 2),
    Duration(minutes: 5),
    Duration(minutes: 15),
  ];
  static const Duration _reconnectDelay = Duration(seconds: 5);

  /// Отказов сервера подряд. Сбрасывается удачным подключением и новым
  /// токеном.
  int _refusals = 0;

  /// Отказов `401` подряд на одном и том же токене (M4).
  int _unauthorizedAttempts = 0;
  bool _handlingUnauthorized = false;

  static const Duration _sseConnectTimeout = Duration(seconds: 20);

  String _baseUrl = '';
  String _jwt = '';
  String _installationId = '';

  bool _stopped = false;
  bool _hasConnectedOnce = false;
  int _nextNotificationId = 1000;

  /// Окно дедупа по ключу `notification_uuid|status`. SSE может слать один и
  /// тот же upsert повторно (особенно на ре-коннекте) — без дедупа получаются
  /// дубликаты пушей. Ключ включает `status`, а не только uuid: смена
  /// состояния на ТОМ ЖЕ уведомлении (напр. снятие исполнителя с осмотра —
  /// сервер апсертит тот же uuid со `status: unassigned`) должна давать новый
  /// пуш, иначе старый исполнитель его не получал.
  static const int _dedupeWindow = 200;
  final LinkedHashSet<String> _seenKeys = LinkedHashSet<String>();

  final SseLineParser _sseParser = SseLineParser();

  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {
    _hasConnectedOnce = false;
    _baseUrl =
        (await FlutterForegroundTask.getData<String>(key: 'sse_base_url') ?? '')
            .trim();
    _jwt = (await FlutterForegroundTask.getData<String>(key: 'sse_jwt') ?? '')
        .trim();
    _installationId = (await FlutterForegroundTask.getData<String>(
                key: pushInstallationKey) ??
            '')
        .trim();

    if (_baseUrl.isEmpty || _jwt.isEmpty) {
      debugPrint('[NotifTask] missing base url or jwt — abort');
      await FlutterForegroundTask.stopService();
      return;
    }

    await _initLocalNotifications();
    _connectSse();
  }

  @override
  void onRepeatEvent(DateTime timestamp) {
    // не используем — eventAction = nothing
  }

  @override
  Future<void> onDestroy(DateTime timestamp) async {
    _stopped = true;
    _hasConnectedOnce = false;
    _reconnectTimer?.cancel();
    _announcementTimer?.cancel();
    _announcementTimer = null;
    _keepaliveTimer?.cancel();
    _keepaliveTimer = null;
    await _sseSub?.cancel();
    _sseSub = null;
    try {
      _client?.close();
    } catch (_) {}
    _client = null;
  }

  @override
  void onReceiveData(Object data) {
    // Зарезервировано: можно прокинуть смену токена/baseUrl без рестарта.
    if (data is Map) {
      final token = data['jwt'];
      final url = data['base_url'];
      var needReconnect = false;
      if (token is String && token.isNotEmpty && token != _jwt) {
        _jwt = token;
        needReconnect = true;
      }
      if (url is String && url.isNotEmpty && url != _baseUrl) {
        _baseUrl = url;
        needReconnect = true;
      }
      if (needReconnect) {
        // Новый токен — прошлые отказы к нему не относятся.
        _refusals = 0;
        _unauthorizedAttempts = 0;
        _reconnectTimer?.cancel();
        _disconnectSse();
        _connectSse();
      }
    }
  }

  @override
  void onNotificationButtonPressed(String id) {}

  @override
  void onNotificationPressed() {
    FlutterForegroundTask.launchApp('/notifications');
  }

  @override
  void onNotificationDismissed() {}

  // ---------- internals ----------

  Future<void> _initLocalNotifications() async {
    const initSettings = InitializationSettings(
      android: AndroidInitializationSettings('@mipmap/ic_launcher'),
    );
    // ВАЖНО: background-изолят сервиса инициализирует плагин позже main-изолята,
    // поэтому его initialize() ПЕРЕЗАПИСЫВАЕТ tap-callback, выставленный в
    // main (PushNotificationRouter.init). Чтобы тап по пушу всё равно
    // открывал экран уведомлений, регистрируем callback и здесь.
    await _localNotifications.initialize(
      initSettings,
      onDidReceiveNotificationResponse: _onLocalTap,
      onDidReceiveBackgroundNotificationResponse:
          onLocalNotificationBackgroundTap,
    );

    const channel = AndroidNotificationChannel(
      _eventsChannelId,
      _eventsChannelName,
      description: 'Push-like уведомления о событиях',
      importance: Importance.high,
    );
    await _localNotifications
        .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>()
        ?.createNotificationChannel(channel);
  }

  Future<void> _onLocalTap(NotificationResponse response) async {
    // Ремонт открываем адресно; всё остальное — как раньше, общим экраном
    // уведомлений.
    String? repairUuid;
    try {
      final payload = jsonDecode(response.payload ?? '{}');
      if (payload is Map && payload['repair_uuid'] is String) {
        repairUuid = payload['repair_uuid'] as String;
      }
    } catch (_) {}
    // Само уведомление — чтобы основной изолят отметил его прочитанным:
    // обходчик его открыл, пусть и тапом по пушу, а не в списке.
    final notificationUuid = pushNotificationUuidOf(response.payload);

    // Подстраховка для cold-start: ставим персистентный флаг, который main
    // при `init()` подхватит и инициирует переход даже если активити пришлось
    // запускать через launchApp (а не через contentIntent самого пуша).
    //
    // Сохраняем **до** сигнала основному изоляту и дожидаемся записи: живой
    // основной изолят, сделав переход сам, снимает эти метки
    // (`PushNotificationRouter`). Пришли бы они после — остались бы на диске,
    // и следующий обычный запуск сам прыгнул бы на экран уведомлений или в
    // давно открытую карточку ремонта.
    try {
      await FlutterForegroundTask.saveData(
          key: 'push_tap_pending', value: true);
      if (repairUuid != null) {
        await FlutterForegroundTask.saveData(
            key: 'push_tap_repair', value: repairUuid);
      }
      if (notificationUuid != null) {
        await FlutterForegroundTask.saveData(
            key: pushTapNotificationKey, value: notificationUuid);
      }
    } catch (_) {}

    // Если main isolate жив — он сам сделает GoRouter навигацию.
    try {
      FlutterForegroundTask.sendDataToMain({
        'type': 'push_tap',
        if (repairUuid != null) 'repair_uuid': repairUuid,
        if (notificationUuid != null) 'notification_uuid': notificationUuid,
      });
    } catch (_) {}
    try {
      FlutterForegroundTask.launchApp('/notifications');
    } catch (_) {}
  }

  void _connectSse() {
    if (_stopped) return;
    if (_sseSub != null) return;

    final client = http.Client();
    _client = client;
    final requestJwt = _jwt;

    final request = http.Request(
        'GET', Uri.parse('$_baseUrl/v1/company/notifications/mobile/stream'));
    request.headers['Authorization'] = 'Bearer $requestJwt';
    request.headers['Accept'] = 'text/event-stream';
    request.headers['Cache-Control'] = 'no-cache';
    request.headers.addAll(pushInstallationHeaders(_installationId));

    client.send(request).timeout(_sseConnectTimeout).then((response) {
      if (_stopped || !identical(_client, client)) {
        client.close();
        return;
      }
      if (response.statusCode == 401) {
        client.close();
        _client = null;
        unawaited(_handleUnauthorized(source: 'sse', failedJwt: requestJwt));
        return;
      }
      if (response.statusCode == 403) {
        debugPrint(
          '[NotifTask] ${DateTime.now().toIso8601String()} SSE status=403 '
          'reason=forbidden',
        );
        client.close();
        _client = null;
        unawaited(_handleForbidden(failedJwt: requestJwt));
        return;
      }
      if (response.statusCode != 200) {
        debugPrint(
          '[NotifTask] ${DateTime.now().toIso8601String()} SSE '
          'status=${response.statusCode} reason=server_refusal',
        );
        client.close();
        _client = null;
        _scheduleReconnect(refused: true);
        return;
      }
      _refusals = 0;
      _unauthorizedAttempts = 0;
      _lastSseActivity = DateTime.now();
      _ensureKeepalive();
      final isReconnect = _hasConnectedOnce;
      _hasConnectedOnce = true;
      if (isReconnect) {
        try {
          FlutterForegroundTask.sendDataToMain({'type': 'sse_reconnected'});
        } catch (_) {}
      }
      // Важное объявление, вышедшее, пока потока не было, — тоже пушем.
      unawaited(_pushImportantAnnouncements());
      _sseSub = response.stream
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(
        (line) {
          if (_stopped || !identical(_client, client)) return;
          _lastSseActivity = DateTime.now();
          _sseParser.handleLine(line, _dispatchEvent);
        },
        onError: (Object e) {
          if (_stopped || !identical(_client, client)) return;
          debugPrint('[NotifTask] SSE error: $e');
          _scheduleReconnect();
        },
        onDone: () {
          if (_stopped || !identical(_client, client)) return;
          debugPrint('[NotifTask] SSE done');
          _scheduleReconnect();
        },
        cancelOnError: true,
      );
    }).catchError((Object e) {
      try {
        client.close();
      } catch (_) {}
      if (_stopped || !identical(_client, client)) return;
      debugPrint('[NotifTask] SSE connect failed: $e');
      _client = null;
      _scheduleReconnect();
    });
  }

  void _disconnectSse() {
    _sseSub?.cancel();
    _sseSub = null;
    try {
      _client?.close();
    } catch (_) {}
    _client = null;
    _sseParser.reset();
  }

  /// Обработка `401` на SSE или фоновом REST-запросе (M4).
  ///
  /// Логирует только время, источник, статус и действие — токены в лог не
  /// попадают. Сравнивает с [failedJwt], чтобы запоздалый `401` старого
  /// запроса не перезаписал свежий токен, уже полученный через `onReceiveData`.
  Future<void> _handleUnauthorized({
    required String source,
    String? failedJwt,
  }) async {
    if (_stopped || _handlingUnauthorized) return;
    final snapshotJwt = (failedJwt ?? _jwt).trim();
    if (snapshotJwt != _jwt.trim()) return;
    _handlingUnauthorized = true;
    try {
      _disconnectSse();
      _reconnectTimer?.cancel();
      final stored =
          await FlutterForegroundTask.getData<String>(key: 'sse_jwt');
      if (_stopped) return;
      // Пока читали хранилище, основной изолят уже прислал свежий токен через
      // onReceiveData и переподключил поток — старый 401 больше не актуален.
      if (_jwt.trim() != snapshotJwt) return;
      final decision = decideBackground401Action(
        currentJwt: snapshotJwt,
        storedJwt: stored,
        consecutive401s: _unauthorizedAttempts,
      );
      debugPrint(
        '[NotifTask] ${DateTime.now().toIso8601String()} status=401 '
        'source=$source attempt=$_unauthorizedAttempts action=${decision.action.name}',
      );
      switch (decision.action) {
        case Background401Action.stopLoggedOut:
          _stopped = true;
          await FlutterForegroundTask.stopService();
          return;
        case Background401Action.adoptFreshToken:
          _jwt = stored!.trim();
          _refusals = 0;
          _unauthorizedAttempts = 0;
          _connectSse();
          return;
        case Background401Action.notifyMainAndRetry:
          _unauthorizedAttempts++;
          try {
            FlutterForegroundTask.sendDataToMain({
              'type': 'sse_unauthorized',
              'jwt': snapshotJwt,
              'source': source,
            });
          } catch (_) {}
          _reconnectTimer?.cancel();
          _reconnectTimer = Timer(decision.retryDelay!, () {
            if (_stopped) return;
            _connectSse();
          });
          return;
        case Background401Action.stopExhausted:
          _stopped = true;
          await FlutterForegroundTask.stopService();
          return;
      }
    } finally {
      _handlingUnauthorized = false;
    }
  }

  /// Обработка `403`: уведомляем основной изолят для проверки доступа
  /// компании, но если `sse_jwt` уже очищен при выходе — останавливаем канал.
  Future<void> _handleForbidden({String? failedJwt}) async {
    if (_stopped) return;
    final snapshotJwt = (failedJwt ?? _jwt).trim();
    if (snapshotJwt != _jwt.trim()) return;
    final stored =
        (await FlutterForegroundTask.getData<String>(key: 'sse_jwt') ?? '')
            .trim();
    if (_stopped || _jwt.trim() != snapshotJwt) return;
    if (stored.isEmpty) {
      _stopped = true;
      await FlutterForegroundTask.stopService();
      return;
    }
    try {
      FlutterForegroundTask.sendDataToMain({
        'type': 'sse_forbidden',
        'status': 403,
      });
    } catch (_) {}
    _scheduleReconnect(refused: true);
  }

  /// [refused] — сервер ответил отказом: пауза растёт, см. [_refusalDelays].
  void _scheduleReconnect({bool refused = false}) {
    _disconnectSse();
    if (_stopped) return;
    _reconnectTimer?.cancel();
    final delay = refused
        ? _refusalDelays[min(_refusals++, _refusalDelays.length - 1)]
        : _reconnectDelay;
    _reconnectTimer = Timer(delay, () {
      if (_stopped) return;
      _connectSse();
    });
  }

  /// Сторож: SSE-сокет может «тихо умереть» (TCP keep-alive не успел
  /// отвалиться по таймауту → ни onError, ни onDone). Раз в минуту проверяем,
  /// что хоть что-то прилетало за последние [_silentDropThreshold]; если нет —
  /// форсируем reconnect. Сервер обычно шлёт `event: ping` каждые 30-60с,
  /// поэтому 3 минуты тишины — это уже точно мёртвое соединение.
  void _ensureKeepalive() {
    if (_keepaliveTimer != null) return;
    _keepaliveTimer = Timer.periodic(_keepaliveCheckInterval, (_) {
      if (_stopped) return;
      // Переподключение уже запланировано — тишина ожидаема. Без этого
      // сторож сбивал бы паузу после отказа сервера обратно на 5 секунд.
      if (_reconnectTimer?.isActive ?? false) return;
      final silentFor = DateTime.now().difference(_lastSseActivity);
      if (silentFor > _silentDropThreshold) {
        debugPrint(
            '[NotifTask] SSE silent for ${silentFor.inSeconds}s — force reconnect');
        _scheduleReconnect();
      }
    });
  }

  Future<void> _dispatchEvent(String event, String dataStr) async {
    // `repair_changed` — сигнал перечитать ремонты, а не запись центра
    // уведомлений: пуш по нему не показываем, только будим main-изолят.
    // Раньше сервер слал его под именем `notification`, и он приходил сюда
    // же; теперь у события собственное имя, и без этой ветки сигнал бы
    // отбрасывался.
    if (event == 'repair_changed') {
      try {
        FlutterForegroundTask.sendDataToMain({
          'type': 'repair_changed',
          'data': jsonDecode(dataStr),
        });
      } catch (_) {}
      return;
    }
    // `equipment_changed` — тот же технический сигнал (состояние
    // оборудования), пуш не показываем: справочник обновит main-изолят.
    if (event == 'equipment_changed') {
      try {
        FlutterForegroundTask.sendDataToMain({
          'type': 'equipment_changed',
          'data': jsonDecode(dataStr),
        });
      } catch (_) {}
      return;
    }
    // ППР изменился — технический сигнал, пуша нет: main-изолят
    // перечитает ППР.
    if (event == pprChangedEvent) {
      FlutterForegroundTask.sendDataToMain({'type': pprChangedEvent});
      return;
    }
    // Сигналы служебных методов (бэкенд `81f644c`, приходят только с
    // заголовком установки): содержимого нет, main-изолят перечитает REST.
    if (isClientSignalEvent(event)) {
      FlutterForegroundTask.sendDataToMain({'type': event});
      // Приложение закрыто — сервер системного пуша не шлёт: важное
      // объявление показываем локальным пушем сами (решение 18.11).
      if (event == announcementsChangedEvent) {
        unawaited(_pushImportantAnnouncements());
      }
      return;
    }
    if (event != 'notification') return;
    Map<String, dynamic> data = const {};
    try {
      data = jsonDecode(dataStr) as Map<String, dynamic>;
    } catch (_) {
      return;
    }

    final action = data['action'] as String?;
    // Доступ обходчика поменяли — пуш не показываем (это не уведомление), а
    // будим main-изолят: ему перечитать доступ и справочники. Сервер следом
    // закрывает поток, и переподключение получит уже новую область.
    if (action == 'access_changed') {
      FlutterForegroundTask.sendDataToMain({'type': 'access_changed'});
      return;
    }
    if (action != 'upsert') {
      // Сообщаем main isolate, что список изменился (если приложение открыто).
      FlutterForegroundTask.sendDataToMain({'type': 'sse_event', 'data': data});
      return;
    }

    final notificationUuid = data['notification_uuid'] as String?;
    final notificationType = data['notification_type']?.toString();

    // Деталь тянем ДО дедупа: она нужна и для текста пуша, и для ключа
    // дедупа (`uuid|status`). Без детали пуш не показываем — лучше пропустить
    // один кадр, чем светить системное имя типа («new_task» и т. п.).
    final detail = await _fetchNotificationDetail(notificationUuid);
    if (detail == null) {
      debugPrint(
          '[NotifTask] detail not found for $notificationUuid ($notificationType) — skip push');
      FlutterForegroundTask.sendDataToMain({'type': 'sse_event', 'data': data});
      return;
    }

    // Дедуп по `uuid|status`: тот же upsert может прилететь снова (re-connect
    // SSE, сетевой ретрай, двойная эмиссия сервера) — пуш показываем максимум
    // один раз. Но смена `status` на том же uuid (assigned -> unassigned) даёт
    // новый ключ и, как следствие, новый пуш.
    if (notificationUuid != null && notificationUuid.isNotEmpty) {
      final status = detail['status']?.toString() ?? '';
      final dedupeKey = '$notificationUuid|$status';
      if (_seenKeys.contains(dedupeKey)) {
        debugPrint('[NotifTask] duplicate upsert $dedupeKey — skip');
        FlutterForegroundTask.sendDataToMain(
            {'type': 'sse_event', 'data': data});
        return;
      }
      _seenKeys.add(dedupeKey);
      while (_seenKeys.length > _dedupeWindow) {
        _seenKeys.remove(_seenKeys.first);
      }
    }

    // Summary task — это агрегатный дайджест, его не нужно показывать
    // пушем (только в списке внутри приложения). Без этого фильтра
    // пользователь получал две нотификации: одну с cryptic-текстом
    // «summary_task» (когда деталь ещё не успела проиндексироваться на
    // бэке), и вторую — нормальную.
    //
    // Проверка стоит после дедупа намеренно: ключ сводки при этом попадает
    // в окно, и повторный upsert по нему не пойдёт дальше по коду.
    if (notificationType == 'summary_task') {
      debugPrint('[NotifTask] summary_task — skip push, only update list');
      FlutterForegroundTask.sendDataToMain({'type': 'sse_event', 'data': data});
      return;
    }

    await _showLocalNotification(detail);

    FlutterForegroundTask.sendDataToMain({'type': 'sse_event', 'data': data});
  }

  /// Тянем `GET /mobile?limit=20` и ищем уведомление по uuid.
  /// Если бэк отдаст несколько свежих — берём нужное.
  Future<Map<String, dynamic>?> _fetchNotificationDetail(String? uuid) async {
    if (uuid == null || uuid.isEmpty) return null;
    final requestJwt = _jwt;
    try {
      final response = await http.get(
        Uri.parse('$_baseUrl/v1/company/notifications/mobile?limit=20'),
        headers: {
          'Authorization': 'Bearer $requestJwt',
          'Accept': 'application/json',
          // Та же лента, что у приложения: с заголовком — без карточек 1.0.
          ...pushInstallationHeaders(_installationId),
        },
      ).timeout(const Duration(seconds: 10));
      if (response.statusCode == 401) {
        unawaited(
          _handleUnauthorized(
            source: 'notification_detail',
            failedJwt: requestJwt,
          ),
        );
        return null;
      }
      if (response.statusCode != 200) return null;
      const decoder = Utf8Decoder(allowMalformed: true);
      final body = jsonDecode(decoder.convert(response.bodyBytes))
          as Map<String, dynamic>;
      final items = (body['items'] as List?) ?? const [];
      for (final raw in items) {
        if (raw is Map<String, dynamic> && raw['uuid'] == uuid) {
          return raw;
        }
      }
    } catch (e) {
      debugPrint('[NotifTask] fetch detail failed: $e');
    }
    return null;
  }

  /// Ключ uuid объявлений, о которых уже был локальный пуш: сервис
  /// перезапускается, а показывать одно объявление дважды нельзя.
  static const String _pushedAnnouncementsKey = 'announcement_pushed';

  /// Сколько последних uuid помнить.
  static const int _pushedAnnouncementsLimit = 100;

  bool _checkingAnnouncements = false;

  /// Сигнал пришёл, пока шла проверка: её ответ мог быть ещё до публикации,
  /// поэтому после неё — ещё одна проверка, а не пропуск сигнала.
  bool _announcementsCheckAgain = false;

  /// Перепроверка объявлений на ближайшей границе показа (`next_change_at`):
  /// запланированное важное объявление начнёт показываться позже, а отдельного
  /// сигнала об этом сервер при живом потоке не шлёт.
  Timer? _announcementTimer;

  /// Важные непрочитанные объявления — локальным пушем, по одному разу
  /// ([announcementsToPush]). Только с зарегистрированной установкой: без неё
  /// объявления приходят карточками ленты и пушатся как уведомления.
  Future<void> _pushImportantAnnouncements() async {
    if (_installationId.isEmpty) return;
    if (_checkingAnnouncements) {
      _announcementsCheckAgain = true;
      return;
    }
    _checkingAnnouncements = true;
    _announcementsCheckAgain = false;
    final requestJwt = _jwt;
    try {
      final response = await http.get(
        Uri.parse('$_baseUrl/v1/system/announcements')
            .replace(queryParameters: {'surface': 'mobile'}),
        headers: {
          'Authorization': 'Bearer $requestJwt',
          'Accept': 'application/json',
          ...pushInstallationHeaders(_installationId),
        },
      ).timeout(const Duration(seconds: 10));
      // Временный сбой сервера — повтор через минуту: иначе важное
      // объявление, начавшее показываться в этот момент, осталось бы без
      // пуша до следующего сигнала. Прочие отказы (401 — токен устарел)
      // повтором не лечатся.
      if (isTransientAnnouncementStatus(response.statusCode)) {
        _retryAnnouncementsLater();
        return;
      }
      if (response.statusCode == 401) {
        unawaited(
          _handleUnauthorized(
            source: 'announcements',
            failedJwt: requestJwt,
          ),
        );
        return;
      }
      if (response.statusCode != 200) return;
      const decoder = Utf8Decoder(allowMalformed: true);
      final body = jsonDecode(decoder.convert(response.bodyBytes));
      if (body is! Map) return;
      _announcementTimer?.cancel();
      final delay = announcementRefreshDelay(
        DateTime.tryParse('${body['next_change_at'] ?? ''}'),
        DateTime.now(),
      );
      _announcementTimer = delay == null || _stopped
          ? null
          : Timer(delay, () => unawaited(_pushImportantAnnouncements()));
      final pushed = await _loadPushedAnnouncements();
      final fresh = announcementsToPush(body['items'], pushed.toSet());
      if (fresh.isEmpty) return;
      for (final a in fresh) {
        await _showAnnouncementNotification(a);
        pushed.add(a.uuid);
      }
      final kept = pushed.length > _pushedAnnouncementsLimit
          ? pushed.sublist(pushed.length - _pushedAnnouncementsLimit)
          : pushed;
      await FlutterForegroundTask.saveData(
        key: _pushedAnnouncementsKey,
        value: jsonEncode(kept),
      );
    } catch (e) {
      // Нет связи, таймаут — тоже повтор через минуту.
      debugPrint('[NotifTask] announcements check failed: $e');
      _retryAnnouncementsLater();
    } finally {
      _checkingAnnouncements = false;
      if (_announcementsCheckAgain && !_stopped) {
        _announcementsCheckAgain = false;
        unawaited(_pushImportantAnnouncements());
      }
    }
  }

  /// Повтор проверки объявлений после временного сбоя ([announcementRetryDelay]).
  void _retryAnnouncementsLater() {
    if (_stopped) return;
    _announcementTimer?.cancel();
    _announcementTimer = Timer(
      announcementRetryDelay,
      () => unawaited(_pushImportantAnnouncements()),
    );
  }

  Future<List<String>> _loadPushedAnnouncements() async {
    try {
      final raw = await FlutterForegroundTask.getData<String>(
        key: _pushedAnnouncementsKey,
      );
      final data = raw == null ? null : jsonDecode(raw);
      return data is List ? data.whereType<String>().toList() : <String>[];
    } catch (_) {
      return <String>[];
    }
  }

  /// Пуш объявления. Тап открывает «Уведомления» — объявления там сверху;
  /// `uuid` в данных нет намеренно: это не уведомление ленты, и отмечать его
  /// прочитанным как уведомление нельзя.
  Future<void> _showAnnouncementNotification(Announcement a) async {
    const androidDetails = AndroidNotificationDetails(
      _eventsChannelId,
      _eventsChannelName,
      channelDescription: 'Push-like уведомления о событиях',
      importance: Importance.high,
      priority: Priority.high,
      ticker: 'notification',
      icon: '@mipmap/ic_launcher',
      largeIcon: DrawableResourceAndroidBitmap('@mipmap/ic_launcher'),
    );
    const details = NotificationDetails(android: androidDetails);
    await _localNotifications.show(
      a.uuid.hashCode & 0x7FFFFFFF,
      a.title,
      a.body,
      details,
      payload: jsonEncode({'announcement_uuid': a.uuid}),
    );
  }

  Future<void> _showLocalNotification(Map<String, dynamic> item) async {
    final type = item['notification_type']?.toString();
    final isSummary = type == 'summary_task';

    final title = (item['title'] as String?)?.trim().isNotEmpty == true
        ? item['title'] as String
        : (isSummary ? 'Сводка по задачам' : 'Уведомление');

    var body = (item['description'] as String?) ?? '';
    // Для сводки сервер часто не кладёт description — собираем текст из
    // payload.summary.
    if (isSummary) {
      final summary =
          item['payload'] is Map ? (item['payload'] as Map)['summary'] : null;
      if (summary is Map) {
        final newTasks = (summary['new_tasks'] ?? 0);
        final assigned = (summary['assigned_inspections'] ?? 0);
        final overdue = (summary['overdue_tasks'] ?? 0);
        body =
            'Новых: $newTasks, Назначенных: $assigned, Просроченных: $overdue';
      } else if (body.isEmpty) {
        body = 'Есть новые задачи и осмотры';
      }
    }
    final uuid = item['uuid']?.toString();
    // Детерминированный id из uuid → если по какой-то причине пуш всё же
    // покажется повторно, Android заменит существующее уведомление,
    // а не выложит второе сверху.
    final id = (uuid != null && uuid.isNotEmpty)
        ? uuid.hashCode & 0x7FFFFFFF
        : _nextNotificationId++;
    // repair_uuid кладём отдельным полем: тап по пушу должен открывать саму
    // карточку ремонта, а не общий экран уведомлений. Наверху ответа его нет,
    // он лежит в payload.repair.uuid.
    String? repairUuid;
    final itemPayload = item['payload'];
    if (itemPayload is Map) {
      final repair = itemPayload['repair'];
      if (repair is Map && repair['uuid'] is String) {
        repairUuid = repair['uuid'] as String;
      }
    }

    final payload = jsonEncode({
      'uuid': item['uuid'],
      'notification_type': item['notification_type'],
      'equipment_uuid': item['equipment_uuid'],
      'inspection_uuid': item['inspection_uuid'],
      'repair_uuid': repairUuid,
    });

    const androidDetails = AndroidNotificationDetails(
      _eventsChannelId,
      _eventsChannelName,
      channelDescription: 'Push-like уведомления о событиях',
      importance: Importance.high,
      priority: Priority.high,
      ticker: 'notification',
      icon: '@mipmap/ic_launcher',
      largeIcon: DrawableResourceAndroidBitmap('@mipmap/ic_launcher'),
    );
    const details = NotificationDetails(android: androidDetails);

    await _localNotifications.show(id, title, body, details, payload: payload);
  }
}

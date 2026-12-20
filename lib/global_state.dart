import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';

// import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';
import '../../src/data/data_provider.dart';
import '../../src/http/api.dart';
import '../../src/model/user.dart';

class GlobalState {
  static DataProvider? _dataProvider;

  static DataProvider get dataProvider {
    final dp = _dataProvider;
    if (dp == null) {
      throw StateError('GlobalState.dataProvider has not been initialized');
    }
    return dp;
  }

  static set dataProvider(DataProvider value) {
    _dataProvider?.queueIndicators.removeListener(_onQueueIndicatorsChanged);
    _dataProvider = value;
    value.queueIndicators.addListener(_onQueueIndicatorsChanged);
    _syncDebugFromIndicators();
  }

  static void _onQueueIndicatorsChanged() {
    _syncDebugFromIndicators();
  }

  static String _currentServerAccessLabel() {
    if (API.simulateOffline || API.isServerKnownUnreachable) {
      return 'не доступен';
    }
    if (_cachedResult == false) return 'не доступен';
    return 'доступен';
  }

  /// Обновляет нижнюю строку состояния синхронно из единого снимка
  /// [DataProvider.queueIndicators] при каждом изменении очереди (A6).
  static void _syncDebugFromIndicators({String? serverAccessOverride}) {
    final dp = _dataProvider;
    if (dp == null || !dp.userBox.isOpen) return;
    final snapshot = dp.queueIndicators.value;
    final serverAccess = serverAccessOverride ?? _currentServerAccessLabel();
    final db = 'Осмотров не отправлено: ${snapshot.scansTotal}';
    final user = dp.userBox.get('auth_user');
    final loggedUser = user?.username ?? '';
    GlobalState.debug.value =
        'Сервер: $serverAccess  |  $db  |  Пользователь: $loggedUser';
  }

  static String digest(String input) {
    return md5.convert(utf8.encode(input)).toString();
  }

  static set authUser(User? user) {
    if (user == null) {
      dataProvider.userBox.delete('auth_user');
    } else {
      dataProvider.userBox.put('auth_user', user);
    }
    // Вход или выход снимает пометку «сессия истекла»: очередь поднимет её
    // снова, если новый токен окажется таким же негодным.
    dataProvider.authExpired.value = false;
    // Новая сессия: запоздалые ответы профиля доступа, запрошенные прежней,
    // не запишутся — даже если токен совпал.
    dataProvider.startAccessSession();
    // Профиль доступа — того, кто вошёл: вход сохраняет свежий профиль до
    // этой строки, офлайн-вход берёт прошлый сохранённый.
    dataProvider.accessProfile.value =
        user == null ? null : dataProvider.storedAccessProfile(user.uuid);
    // Плашки и счётчики очередей — того, кто вошёл: записи другого аккаунта
    // на этом телефоне ему не показываются (п. 1.5 отчёта).
    dataProvider.refreshQueueCounters();
    // Плашка поддержки версии — того, кто вошёл: по сохранённому статусу,
    // свежий принесёт регистрация установки.
    dataProvider.loadSupportStatus(user);
  }

  static User? get authUser {
    return dataProvider.userBox.get('auth_user');
  }

  static bool get isAuthorized {
    return dataProvider.userBox.get('auth_user') != null;
  }

  static bool allowSyncMainOnce = false;

  static Future<void> syncMainOnce() async {
    if (allowSyncMainOnce) {
      await dataProvider.mainSync();
      allowSyncMainOnce = false;
    }
  }

  static int get nowLocal =>
      (DateTime.now().millisecondsSinceEpoch / 1000).round();

  static int get nowUTC =>
      (DateTime.now().toUtc().millisecondsSinceEpoch / 1000).round();

  static String get nowUTCDate => DateTime.now().toUtc().toIso8601String();

  static String get nowLocalDate => DateTime.now().toIso8601String();

  static ValueNotifier<String> debug = ValueNotifier('');

  // static Future<bool> get hasConnectionToNetwork async {
  //   final connectivityResult = await Connectivity().checkConnectivity();
  //   if (connectivityResult != ConnectivityResult.none) {
  //     return true;
  //   }
  //   return false;
  // }

  /// Форматирует счётчик очереди для экрана «Информация»: если есть записи
  /// в повторе (`inFlight`) или отклонённые сервером (`rejected`), добавляет
  /// точную расшифровку в скобках.
  static String formatQueueSummary(
    int total, {
    int inFlight = 0,
    int rejected = 0,
  }) {
    final details = <String>[
      if (inFlight > 0) 'ждут повтора: $inFlight',
      if (rejected > 0) 'отклонено сервером: $rejected',
    ];
    if (details.isEmpty) return '$total';
    return '$total (${details.join(', ')})';
  }

  /// Собирает текст раздела «Сервис → Информация» из единого реактивного
  /// снимка [snapshot] — того же, которым обновляется нижняя строка
  /// [GlobalState.debug] (A6).
  static String buildInfoFromSnapshot({
    required QueueIndicatorsSnapshot snapshot,
    required String serverAccess,
    String appName = '',
    String packageName = '',
    String version = '',
    String buildNumber = '',
    bool includeHeading = true,
  }) {
    final pendingScans = formatQueueSummary(
      snapshot.scansTotal,
      inFlight: snapshot.scansInFlight,
      rejected: snapshot.scansRejected,
    );
    final pendingUsageUpdates = formatQueueSummary(
      snapshot.usageTotal,
      inFlight: snapshot.usageInFlight,
      rejected: snapshot.usageRejected,
    );
    final inventory = dataProvider.inventoryRecords.length.toString();
    final loggedUser =
        GlobalState.isAuthorized ? GlobalState.authUser!.username : '';
    final lastSyncDate = dataProvider.getLastSyncDate();
    final pendingRepairs = formatQueueSummary(
      snapshot.repairsTotal,
      rejected: snapshot.repairsRejected,
    );
    final pendingRepairEdits = formatQueueSummary(
      snapshot.repairEditsTotal,
      rejected: snapshot.repairEditsRejected,
    );
    final pendingProblemReports = snapshot.problemReportsPending.toString();
    final rejectedProblemReports = snapshot.problemReportsRejected.toString();
    final authState = dataProvider.authExpired.value
        ? "сессия истекла, нужно войти заново"
        : "в порядке";
    final heading = includeHeading ? '## Информация\n\n' : '';

    return """
$heading- **Сервер**: ${serverAccess}
- **Осмотров не отправлено**: ${pendingScans}
- **Наработок не отправлено**: ${pendingUsageUpdates}
- **Ремонтов не отправлено**: ${pendingRepairs}
- **Правок ремонтов не отправлено**: ${pendingRepairEdits}
- **Заявок о проблеме не отправлено**: $pendingProblemReports
- **Заявок о проблеме отклонено сервером**: $rejectedProblemReports
- **Авторизация**: ${authState}
- **ТМЦ/Оборудование**: ${inventory}
- **Пользователь**: ${loggedUser}
- **Дата последней синхронизации**: ${lastSyncDate}

---

- **appName**: ${appName}
- **packageName**: ${packageName}
- **version**: ${version}
- **buildNumber**: ${buildNumber}

---

- **Time UTC**: ${nowUTCDate}
- **Time local**: ${DateTime.now().toIso8601String()}

    """;
  }

  static Future<String> buildInfo() async {
    PackageInfo? packageInfo;
    try {
      packageInfo = await PackageInfo.fromPlatform();
    } catch (_) {}

    final serverAccess =
        (await GlobalState.hasConnectionToServer) ? "доступен" : "не доступен";
    dataProvider.refreshQueueIndicators();
    _syncDebugFromIndicators(serverAccessOverride: serverAccess);
    return buildInfoFromSnapshot(
      snapshot: dataProvider.queueIndicators.value,
      serverAccess: serverAccess,
      appName: packageInfo?.appName ?? '',
      packageName: packageInfo?.packageName ?? '',
      version: packageInfo?.version ?? '',
      buildNumber: packageInfo?.buildNumber ?? '',
    );
  }

  static Future<void> updateDebug() async {
    final serverAccess =
        (await GlobalState.hasConnectionToServer) ? "доступен" : "не доступен";
    dataProvider.refreshQueueIndicators();
    _syncDebugFromIndicators(serverAccessOverride: serverAccess);
  }

  static bool? _cachedResult;
  static DateTime? _cacheTime;
  static const Duration _cacheDuration = Duration(seconds: 10);

  /// Сбрасывает 10-секундный кэш доступности сервера: явное действие
  /// обходчика («Синхронизировать данные», «Войти») или живой ответ сервера
  /// не должны упираться в устаревший локальный `false`.
  static void invalidateConnectionCache() {
    _cachedResult = null;
    _cacheTime = null;
  }

  static Future<bool> get hasConnectionToServer async {
    // Имитация офлайна — отвечаем мгновенно, минуя кэш
    if (API.simulateOffline) {
      return false;
    }
    // Сервер только что не отозвался — отвечаем сразу, не занимая пять секунд
    // пингом. Это и делает экраны отзывчивыми без связи: те, кто спрашивает
    // «есть ли сервер», получают ответ мгновенно и сразу уходят в офлайнную
    // ветку — черновик, кэш, очередь.
    if (API.isServerKnownUnreachable) {
      _cachedResult = false;
      _cacheTime = DateTime.now();
      return false;
    }
    // Проверяем, есть ли актуальный кэш
    if (_cachedResult != null && _cacheTime != null) {
      if (DateTime.now().difference(_cacheTime!) < _cacheDuration) {
        return _cachedResult!;
      }
    }

    // Если кэш устарел или отсутствует — делаем запрос
    final result = await API().isAlive();

    // Обновляем кэш
    _cachedResult = result;
    _cacheTime = DateTime.now();

    return result;
  }

  static Future<bool> get hasConnectionToServer2 async {
    return API().isAlive();
  }
}

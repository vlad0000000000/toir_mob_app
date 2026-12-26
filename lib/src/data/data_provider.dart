import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:hive_ce/hive.dart';
import 'package:intl/intl.dart';
import 'package:logging/logging.dart';
import 'dart:convert';
import 'dart:io';
import '../../global_state.dart';
import '../../src/http/api.dart';
import '../../src/http/token_refresher.dart';
import '../../src/model/access_profile.dart';
import '../../src/model/company.dart';
import '../../src/model/component_target.dart';
import '../../src/model/inventory_record.dart';
import '../../src/model/pending_repair.dart';
import '../../src/model/pending_repair_update.dart';
import '../../src/model/repair_conflict.dart';
import '../../src/model/periodicity_rule.dart';
import '../../src/model/repair.dart';
import '../../src/model/scan.dart';
import '../../src/model/session.dart';
import '../../src/model/spare_part.dart';
import '../../src/model/task.dart';
import '../../src/model/task_access.dart';
import '../../src/model/responsible_user.dart';
import '../../src/model/typical_problem.dart';
import '../../src/model/usage_unit.dart';
import '../../src/model/user.dart';
import '../../src/model/equipment_state.dart';
import '../../src/model/periodic_task_request.dart';
import '../../src/model/consumption_norm.dart';
import '../../src/model/ppr.dart';
import '../../src/model/problem_direction_option.dart';
import '../model/mobile_build.dart';
import '../model/mobile_support_status.dart';
import '../model/queue_owned.dart';
import '../model/usage_update.dart';
import '../utils/company_time.dart';
import '../utils/idempotency_key.dart';
import '../utils/jwt_subject.dart';
import '../utils/offline_error.dart';
import '../exceptions/app_exceptions.dart';
import '../../strings.dart';
import '../feature_flags.dart';
import '../qr/scan_error_messages.dart';
import '../repairs/repair_error_messages.dart';
import 'access_session.dart';
import 'equipment_scope.dart';
import 'inspection_submission_journal.dart';
import 'ppr_waiting.dart';
import 'repair_update_queue.dart';
import 'problem_report_photos.dart';
import 'cache_commit_queue.dart';
import 'account_data_store.dart';
import 'serial_lock.dart';
import 'conditional_cache.dart';
import 'generation_pass.dart';
import 'mobile_installation.dart';
import 'pending_repair_swap_coordinator.dart';
import 'repair_photo_files.dart';
import 'storage_recovery_journal.dart';
import '../repairs/repair_delivery.dart';
import '../repairs/repair_edit_base.dart';
import 'section_access.dart';
import 'session_server.dart';
import 'sync_report.dart';
import 'sync_schedule.dart';
import 'subscription_blocks.dart';
import 'sync_window.dart';
import 'task_visibility.dart';
import 'usage_order.dart';
import '../tasks/removed_equipment.dart';
import '../notifications/pending_reads.dart';

part 'data_provider_remote.dart';
part 'data_provider_sync.dart';
part 'data_provider_outbox.dart';

/// Журнал самого хранилища и сетевых загрузок.
///
/// Третий и последний в этой библиотеке — рядом с `_outboxLog` (очереди
/// отправки) и `_syncLog` (синхронизация справочников). Разделены по имени
/// логгера намеренно: в записи оно печатается, и по нему сразу видно, откуда
/// пришло сообщение.
final _dataLog = Logger('DataProvider');

/// Сводка по анонимным (бесхозным) записям прошлых версий на текущем сервере,
/// для которых требуется явное подтверждение принадлежности пользователем (A4).
class UnownedLegacyQueueSummary {
  final int scans;
  final int usage;
  final int problemReports;
  final int repairs;
  final int repairEdits;

  const UnownedLegacyQueueSummary({
    this.scans = 0,
    this.usage = 0,
    this.problemReports = 0,
    this.repairs = 0,
    this.repairEdits = 0,
  });

  int get total => scans + usage + problemReports + repairs + repairEdits;
  bool get requiresRecovery => total > 0;
  String get statusLabel => 'Требуется восстановление';

  String describeBreakdown() {
    final parts = <String>[];
    if (scans > 0) parts.add('осмотры: $scans');
    if (usage > 0) parts.add('показания наработки: $usage');
    if (problemReports > 0) parts.add('заявки о проблеме: $problemReports');
    if (repairs > 0) parts.add('черновики ремонтов: $repairs');
    if (repairEdits > 0) parts.add('правки ремонтов: $repairEdits');
    return parts.join(', ');
  }
}

/// Единый реактивный снимок счётчиков очередей текущего пользователя (A6).
///
/// Его одновременно читают нижняя строка состояния (`GlobalState.debug`) и
/// раздел «Сервис → Информация» (`GlobalState.buildInfoFromSnapshot`), чтобы
/// индикаторы всегда совпадали и обновлялись без повторного входа в раздел.
class QueueIndicatorsSnapshot {
  final int scansTotal;
  final int scansInFlight;
  final int scansRejected;
  final int usageTotal;
  final int usageInFlight;
  final int usageRejected;
  final int repairsTotal;
  final int repairsRejected;
  final int repairEditsTotal;
  final int repairEditsRejected;
  final int problemReportsPending;
  final int problemReportsRejected;

  const QueueIndicatorsSnapshot({
    this.scansTotal = 0,
    this.scansInFlight = 0,
    this.scansRejected = 0,
    this.usageTotal = 0,
    this.usageInFlight = 0,
    this.usageRejected = 0,
    this.repairsTotal = 0,
    this.repairsRejected = 0,
    this.repairEditsTotal = 0,
    this.repairEditsRejected = 0,
    this.problemReportsPending = 0,
    this.problemReportsRejected = 0,
  });

  @override
  bool operator ==(Object other) =>
      other is QueueIndicatorsSnapshot &&
      other.scansTotal == scansTotal &&
      other.scansInFlight == scansInFlight &&
      other.scansRejected == scansRejected &&
      other.usageTotal == usageTotal &&
      other.usageInFlight == usageInFlight &&
      other.usageRejected == usageRejected &&
      other.repairsTotal == repairsTotal &&
      other.repairsRejected == repairsRejected &&
      other.repairEditsTotal == repairEditsTotal &&
      other.repairEditsRejected == repairEditsRejected &&
      other.problemReportsPending == problemReportsPending &&
      other.problemReportsRejected == problemReportsRejected;

  @override
  int get hashCode => Object.hash(
        scansTotal,
        scansInFlight,
        scansRejected,
        usageTotal,
        usageInFlight,
        usageRejected,
        repairsTotal,
        repairsRejected,
        repairEditsTotal,
        repairEditsRejected,
        problemReportsPending,
        problemReportsRejected,
      );
}

/// Запись очереди отправки с владельцем [owner] — работа пользователя
/// [userUuid] (п. 1.5 отчёта): её считают, показывают и отправляют только
/// ему. Записи другого обходчика ждут, пока тот снова войдёт на этом
/// телефоне.
///
/// * [owner] пуст — запись ничья (ревью 01.12.2026): её не отправляет, не
///   считает и не сбрасывает никто. Записям прошлой версии владельца
///   проставляют на старте ([DataProvider.assignQueueOwners]) — по отметке
///   прошлого входа, иначе по сохранённой сессии; без них владелец
///   неизвестен, и отдать чужую работу первому вошедшему нельзя;
/// * [userUuid] пуст — не вошёл никто: своего нет. Вход без uuid (офлайн по
///   записи прошлой версии) — не пустой uuid, а `login:<логин>`
///   ([DataProvider]: владелец его записей).
///
/// Сервер — проверка **первой и строже**: запись для сервера [ownerServer]
/// не своя на другом сервере [currentServer], даже у того же uuid и даже без
/// владельца. Базы стендов бывают копиями друг друга (dev — копия прода), и
/// uuid обходчика на обоих совпадает: осмотр, сделанный для A, после
/// пересборки под B ушёл бы на B и пропал из очереди. Такие записи ждут
/// возврата приложения на свой сервер. Сервера нет у записи (прошлая версия,
/// его проставляют на старте) или текущий неизвестен — по серверу не судим.
bool isQueueOwner(
  String? owner,
  String? userUuid, {
  String? ownerServer,
  String? currentServer,
}) {
  if (!isQueueRecordForServer(ownerServer, currentServer)) return false;
  if (owner == null || owner.isEmpty) return false;
  if (userUuid == null || userUuid.isEmpty) return false;
  return owner == userUuid;
}

/// Владелец, сервер и поколение кэша, закреплённые за одним сохранением —
/// [DataProvider.queueStamp].
typedef QueueStamp = ({String? owner, String server, int generation});

/// Запись очереди для сервера [ownerServer] относится к текущему серверу
/// [currentServer] — без оглядки на владельца. Половина [isQueueOwner] для
/// мест, где чужие записи того же сервера учитываются намеренно (задача,
/// закрытая неотправленным осмотром коллеги, скрыта и у вошедшего), а записи
/// другого сервера — нет: там свои задачи, хоть uuid и совпал у копии базы.
/// Сервер у записи не проставлен или текущий неизвестен — относится.
bool isQueueRecordForServer(String? ownerServer, String? currentServer) {
  if (ownerServer == null || ownerServer.isEmpty) return true;
  if (currentServer == null || currentServer.isEmpty) return true;
  return isSameServer(stored: ownerServer, current: currentServer);
}

/// Ключ правки ремонта в `pendingRepairUpdateBox`: ремонт, владелец и сервер.
///
/// Раньше ключом был один uuid ремонта, и правка B по ремонту, где лежала
/// неотправленная правка A, затирала её. Без владельца (запись прошлой
/// версии, вход без uuid) — прежний ключ, uuid ремонта. Сервер — отпечатком
/// адреса: у копии базы uuid ремонта и обходчика совпадают, и правка для
/// сервера B легла бы на место правки для A.
String pendingRepairUpdateKey(
  String repairUuid,
  String? ownerUuid, [
  String? ownerServer,
]) {
  if (ownerUuid == null || ownerUuid.isEmpty) return repairUuid;
  if (ownerServer == null || ownerServer.isEmpty) {
    return '$repairUuid@$ownerUuid';
  }
  final server = GlobalState.digest(normalizeServerAddress(ownerServer));
  return '$repairUuid@$ownerUuid@$server';
}

/// Хранилище приложения (Hive-боксы + in-memory кэш). Сетевые загрузки,
/// фоновая синхронизация и офлайн-очереди вынесены в part-файлы
/// (`*_remote`, `*_sync`, `*_outbox`) как extension на [DataProvider].
class DataProvider {
  final API api;
  final Box<User> userBox;
  final Box<Scan> scanBox;
  final Box<UsageUpdate> scanUsageBox;
  final Box<Scan> scanPendingBox;
  final Box<UsageUpdate> scanUsagePendingBox;
  final Box<PeriodicTaskRequest> periodicTaskBox;
  final Box<PeriodicTaskRequest> periodicTaskPendingBox;
  final Box<PendingRepair> pendingRepairBox;
  final Box<PendingRepairUpdate> pendingRepairUpdateBox;

  /// Общие настройки устройства и отметки очередей — не учётки.
  final Box<String> stringBox;

  // Справочники и задачи вошедшей учётки — свои у каждой учётки
  // ([AccountDataStore]). Не `final`: при смене учётки их заменяют боксы
  // другой учётки ([ensureAccountScope]), поэтому ссылку на бокс дольше
  // одной операции у себя не держат — берут из провайдера каждый раз.
  Box<Task> taskBox;
  Box<InventoryRecord> inventoryBox;
  Box<Session> sessionBox;
  Box<TypicalProblem> typicalProblemBox;
  Box<PeriodicityRule> periodicityRuleBox;
  Box<UsageUnit> usageUnitBox;
  Box<Company> companyBox;
  Box<EquipmentState> equipmentStateBox;
  Box<SparePart> sparePartBox;
  Box<Repair> repairBox;
  Box<ConsumptionNorm> consumptionNormBox;

  /// Отметки синхронизации вошедшей учётки — [accountStateKeys].
  Box<String> accountStateBox;

  /// Структура оборудования вошедшей учётки для работы без сети
  /// ([AccountBoxes.equipmentComponents], бэкенд `c5d685d`). `null` — кэша
  /// структуры нет (тесты, собранные без него): выбор компонента тогда —
  /// только онлайн.
  Box<String>? equipmentComponentBox;

  /// Где лежат данные учёток. `null` — по корню бокса `strings`.
  final AccountDataStore? _accountStoreOverride;
  late final AccountDataStore _accountStore =
      _accountStoreOverride ?? AccountDataStore.besides(stringBox);

  /// Учётка, чьи боксы сейчас открыты. `null` — не задана при создании:
  /// тогда по отметкам `stringBox` ([AccountDataStore.storedScope]).
  String? _activeScope;

  String get activeAccountScope =>
      _activeScope ??= AccountDataStore.storedScope(stringBox, API.baseUrl);

  /// Каталог Hive, где рядом с боксами лежит устойчивый журнал событий
  /// восстановления ([StorageRecoveryJournal]).
  final String? storageRecoveryDir;

  DataProvider(
      {required this.api,
      required this.userBox,
      required this.inventoryBox,
      required this.scanBox,
      required this.scanUsageBox,
      required this.scanPendingBox,
      required this.scanUsagePendingBox,
      required this.sessionBox,
      required this.taskBox,
      required this.typicalProblemBox,
      required this.periodicityRuleBox,
      required this.stringBox,
      required this.accountStateBox,
      required this.usageUnitBox,
      required this.companyBox,
      required this.equipmentStateBox,
      required this.sparePartBox,
      required this.repairBox,
      required this.pendingRepairBox,
      required this.pendingRepairUpdateBox,
      required this.consumptionNormBox,
      required this.periodicTaskBox,
      required this.periodicTaskPendingBox,
      this.equipmentComponentBox,
      String? activeAccountScope,
      AccountDataStore? accountStore,
      this.storageRecoveryDir})
      : _activeScope = activeAccountScope,
        _accountStoreOverride = accountStore {
    _loadSupersededDraftIds();
    refreshRejectedScansCount();
    refreshRejectedUsageCount();
    refreshRejectedProblemReportsCount();
    refreshRejectedRepairsCount();
    repairsRevision.addListener(refreshRejectedRepairsCount);
    refreshUnownedLegacyQueueCount();
    _watchQueueBoxes();
    refreshQueueIndicators();
    _users = userBox.values.toList();
    _loadAccountMemory();
  }

  /// Ключи `stringBox` прошлой версии, которые описывают данные учётки и
  /// живут теперь в её [accountStateBox]: курсоры и отметки справочников,
  /// ETag, кэш ППР, помещения подразделений, пояс. При переносе со старой
  /// версии ([AccountDataStore.migrateLegacy]) они переезжают туда.
  static const List<String> accountStateKeys = [
    _sparePartsCursorKey,
    _sparePartsSyncKey,
    _legacySparePartsSyncKey,
    _sparePartsWriteKey,
    _sparePartsFullSyncKey,
    _normsWriteKey,
    _equipmentCursorKey,
    _equipmentWriteKey,
    _equipmentFullSyncKey,
    _equipmentFormatKey,
    _removedEquipmentKey,
    _archivedLoadedKey,
    _typicalProblemsCursorKey,
    _typicalProblemsWriteKey,
    _typicalProblemsFullSyncKey,
    'last_sync_date',
    pprCacheKey,
    pprCompletedByMeCacheKey,
    legacyPprWaitingVisibilityKey,
    _myLocationsKey,
    _companyTimezoneKey,
    _problemDirectionsCacheKey,
    _problemDirectionsEtagKey,
    _problemDirectionsSupportKey,
    ...AccountDataStore.onboardingKeys,
    ...lookupEtagKeys,
  ];

  /// Префиксы ключей учётки с переменной частью: отметки «задачу закрыл этот
  /// обходчик» (`closed_task_<uuid>`). Переезжают из `stringBox` в
  /// [accountStateBox] при переносе ([AccountDataStore.migrateLegacy]).
  static const List<String> accountStateKeyPrefixes = [_closedTaskPrefix];

  /// Состояние учётки в памяти — из её боксов: при запуске и после смены
  /// учётки ([ensureAccountScope]).
  void _loadAccountMemory() {
    // Сортируем на старте, а не полагаемся на порядок записи в Hive: после
    // инкрементального прохода новые позиции лежат в конце бокса, и порядок
    // на диске отсортированным быть перестал. Один проход по каталогу при
    // запуске дешевле сортировки в `build` экрана.
    _spareParts = sparePartBox.values.toList()..sort(SparePart.compareByName);
    _rebuildSparePartIndex();
    _loadPendingStockRefreshUuids();
    // Отметки «задачу закрыл этот обходчик» — свои у каждой учётки (ревью
    // 01.12.2026): общая отметка А прятала бы задачу, которую администратор
    // тем временем переназначил на Б.
    _rebuildClosedTaskIndex();
    _repairs = repairBox.values.toList();
    _refreshActiveRepairsCount();
    _inventoryRecords = inventoryBox.values.toList();
    _typicalProblems = typicalProblemBox.values.toList();
    _periodicityRules = periodicityRuleBox.values.toList();
    _usageUnits = usageUnitBox.values.toList();
    _company = companyBox.get('company');
    _currentSession = sessionBox.get('current_session');
    _equipmentState = equipmentStateBox.get('equipment_state');
    _loadCachedPprs();
    _loadProblemDirections();
  }

  static const String _problemDirectionsCacheKey = 'problem_directions_cache';
  static const String _problemDirectionsEtagKey = 'problem_directions_etag';
  static const String _problemDirectionsSupportKey =
      'problem_directions_support';
  static const String _serverProblemDirectionsSupportPrefix =
      'problem_directions_server_support:';

  static String _serverProblemDirectionsSupportKey(String baseUrl) {
    final normalized = baseUrl.trim().replaceFirst(RegExp(r'/+$'), '');
    return '$_serverProblemDirectionsSupportPrefix$normalized';
  }

  /// Активные направления компании для выбора при создании задачи по проблеме
  /// (`GET /v1/custom_role/problem-options`).
  final ValueNotifier<List<ProblemDirectionOption>> problemDirections =
      ValueNotifier<List<ProblemDirectionOption>>(const []);

  /// Поддержка сервером единого создания задач по проблеме и выбора
  /// направления. Новая отправка включается только при
  /// [ProblemDirectionsSupport.supported], чтобы старый сервер не принял новые
  /// поля формы с молчаливым `201` без создания задачи.
  final ValueNotifier<ProblemDirectionsSupport> problemDirectionsSupport =
      ValueNotifier<ProblemDirectionsSupport>(
          ProblemDirectionsSupport.unknown);

  final GenerationPass<void> _problemDirectionsSync = GenerationPass<void>();
  bool _problemDirectionsProbedInSession = false;

  bool get problemDirectionsSupported =>
      problemDirectionsSupport.value == ProblemDirectionsSupport.supported;

  ProblemDirectionOption? problemDirectionByUuid(String? uuid) {
    final target = (uuid ?? '').trim();
    if (target.isEmpty) return null;
    for (final option in problemDirections.value) {
      if (option.uuid == target) return option;
    }
    return null;
  }

  void _loadProblemDirections() {
    final accountSupport = ProblemDirectionsSupport.fromStored(
      accountStateBox.get(_problemDirectionsSupportKey),
    );
    final serverSupport = API.baseUrl.trim().isEmpty
        ? ProblemDirectionsSupport.unknown
        : ProblemDirectionsSupport.fromStored(
            stringBox.get(_serverProblemDirectionsSupportKey(API.baseUrl)),
          );
    final support = accountSupport != ProblemDirectionsSupport.unknown
        ? accountSupport
        : serverSupport;
    problemDirectionsSupport.value = support;
    final raw = accountStateBox.get(_problemDirectionsCacheKey);
    if (support != ProblemDirectionsSupport.supported ||
        raw == null ||
        raw.isEmpty) {
      problemDirections.value = const [];
      return;
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        problemDirections.value = const [];
        return;
      }
      problemDirections.value = List.unmodifiable([
        for (final item in decoded)
          if (ProblemDirectionOption.tryFromJson(item) case final option?)
            option,
      ]);
    } catch (e) {
      _dataLog.warning('Failed to read problem directions cache: $e');
      problemDirections.value = const [];
    }
  }

  /// Восстанавливает актуальные ППР из кэша (`stringBox`), чтобы кнопка
  /// «ППР» и группа «ППР» работали до первой синхронизации и офлайн.
  void _loadCachedPprs() {
    final completed = accountStateBox.get(pprCompletedByMeCacheKey);
    if (completed != null && completed.isNotEmpty) {
      try {
        final raw = jsonDecode(completed) as Map<String, dynamic>;
        Set<String> read(String key) =>
            ((raw[key] as List<dynamic>?) ?? const [])
                .map((e) => e as String)
                .toSet();
        _pprCompletedByMe = read('mine');
        _pprCompletedByMeChecked = read('checked');
      } catch (e) {
        _dataLog.warning('Failed to read PPR progress cache: $e');
      }
    }
    // Кэш видимости ждущих задач прошлой версии больше не нужен
    // (`ppr_waiting.dart`).
    if (accountStateBox.containsKey(legacyPprWaitingVisibilityKey)) {
      unawaited(accountStateBox.delete(legacyPprWaitingVisibilityKey));
    }
    final cached = accountStateBox.get(pprCacheKey);
    if (cached == null || cached.isEmpty) return;
    try {
      final List<dynamic> raw = jsonDecode(cached);
      setActivePprs(
          raw.map((e) => Ppr.fromJson(e as Map<String, dynamic>)).toList());
    } catch (e) {
      _dataLog.warning('Failed to read PPR cache: $e');
    }
  }

  List<User> _users = [];
  List<InventoryRecord> _inventoryRecords = [];
  List<TypicalProblem> _typicalProblems = [];
  List<PeriodicityRule> _periodicityRules = [];
  List<UsageUnit> _usageUnits = [];
  List<SparePart> _spareParts = [];
  List<Repair> _repairs = [];
  Company? _company;
  EquipmentState? _equipmentState;
  bool _isLoading = false;

  /// Идущий проход синхронизации справочника ЗИП. К нему присоединяются все,
  /// кто попросил синхронизацию того же аккаунта, пока он не завершился.
  final GenerationPass<bool> _sparePartsSync = GenerationPass<bool>();

  /// То же для общего прохода по справочникам — см. `mainSync`.
  final GenerationPass<void> _mainSyncPass = GenerationPass<void>();

  /// Идущие проходы очередей отправки — наработки, осмотров и ad-hoc задач
  /// (`syncUsageScans`, `syncScans`, `syncPeriodicTasks`). Повторный вызов
  /// присоединяется к идущему.
  final GenerationPass<void> _usageSync = GenerationPass<void>();
  final GenerationPass<void> _scanSync = GenerationPass<void>();
  final GenerationPass<void> _periodicTaskSync = GenerationPass<void>();
  final GenerationPass<int> _pendingRepairsSync = GenerationPass<int>();
  final GenerationPass<int> _pendingRepairUpdatesSync = GenerationPass<int>();

  /// Координатор замены черновиков «на всё оборудование» и восстановления
  /// оборванных замен: держит общий замок для записи/удаления и дедупликацию
  /// параллельных нажатий по `localId`.
  final PendingRepairSwapCoordinator _draftSwap =
      PendingRepairSwapCoordinator();

  /// Сигнал пробуждения фонового цикла очередей (`startScanSyncing`): при
  /// ручном повторе снимает 5–60-секундную паузу, а если цикл в этот момент
  /// уже выполняет шаг, запоминает отложенное пробуждение в `_outboxWakePending`.
  Completer<void>? _outboxWake;
  Timer? _outboxTimer;
  Timer? _mainSyncTimer;
  Completer<void>? _mainSyncWake;
  bool _outboxWakePending = false;
  bool _syncLoopsStopped = false;
  bool _scanLoopRunning = false;
  bool _mainLoopRunning = false;
  int _scanLoopGeneration = 0;
  int _mainLoopGeneration = 0;

  void wakeOutboxLoop() {
    final wake = _outboxWake;
    if (wake != null && !wake.isCompleted) {
      wake.complete();
    } else {
      _outboxWakePending = true;
    }
  }

  /// Останавливает фоновые циклы синхронизации (`startSyncing`,
  /// `startScanSyncing`) и отменяет активные таймеры.
  ///
  /// Используется для чистого завершения E2E-тестов без утечек таймеров.
  void stopSyncing() {
    _syncLoopsStopped = true;
    _scanLoopGeneration++;
    _mainLoopGeneration++;
    _scanLoopRunning = false;
    _mainLoopRunning = false;
    _accessRefreshTimer?.cancel();
    _accessRefreshTimer = null;
    _outboxTimer?.cancel();
    _outboxTimer = null;
    final outboxWake = _outboxWake;
    _outboxWake = null;
    if (outboxWake != null && !outboxWake.isCompleted) {
      outboxWake.complete();
    }
    _mainSyncTimer?.cancel();
    _mainSyncTimer = null;
    final mainWake = _mainSyncWake;
    _mainSyncWake = null;
    if (mainWake != null && !mainWake.isCompleted) {
      mainWake.complete();
    }
  }

  /// Замок очереди осмотров: «Сбросить осмотры» ([deleteMyScans]) и
  /// перекладка осмотра между основным боксом и «в полёте» (`_moveScan`) не
  /// перемежаются (ревью 01.12.2026). Иначе перекладка, вставшая между
  /// очисткой двух боксов, вернула бы сброшенный осмотр в очередь.
  final SerialLock _scanQueueLock = SerialLock();

  /// Поколение для проходов очередей отправки — одно на всё время жизни:
  /// очереди к аккаунту не привязаны, и присоединяться к идущему проходу
  /// можно всегда.
  static const int _outboxPassGeneration = 0;

  /// Поколение кэша и очередь, через которую в него пишут: поколение растёт
  /// каждый раз, когда боксы вычищаются под сменившийся аккаунт
  /// ([clearCachedData]).
  ///
  /// Нужно всем, кто пишет данные аккаунта по ответу сервера. Проход живёт
  /// секунды, и за это время обходчик успевает выйти и войти другим:
  /// `clearCachedData` опустошит боксы, а уже летящие ответы лягут поверх —
  /// у инкрементальных справочников вместе с **курсором**, и полного
  /// справочника нового аккаунта синхронизация уже не восстановит.
  ///
  /// Проход запоминает поколение на старте и пишет только через [_commit]:
  /// там поколение сверяется непосредственно перед записью, а сама запись
  /// идёт по очереди с очисткой кэша. Подробности — [CacheCommitQueue].
  final CacheCommitQueue _commits = CacheCommitQueue();

  int get cacheGeneration => _commits.generation;

  /// Кэш успели вычистить с момента [generation] — писать нельзя.
  bool isStaleCacheGeneration(int generation) => _commits.isStale(generation);

  /// Записывает результат прохода поколения [generation] в кэш — или
  /// отбрасывает его, если аккаунт успел смениться. `false` — отброшен.
  ///
  /// В [body] — только запись в Hive и в память: боксы, курсор, служебные
  /// отметки одной операцией. Сеть внутри недопустима, вложенный `_commit` —
  /// тоже: очередь общая и повиснет.
  Future<bool> _commit(
    int generation,
    String what,
    Future<void> Function() body,
  ) async {
    final committed = await _commits.commit(generation, body);
    if (!committed) {
      _dataLog.info('$what: смена аккаунта в ходе прохода — '
          'загруженное отброшено');
    }
    return committed;
  }

  /// Ключ кэша актуальных ППР в `stringBox`.
  static const String pprCacheKey = 'ppr_active';

  /// Ключ кэша осмотров ППР, закрытых текущим пользователем.
  static const String pprCompletedByMeCacheKey = 'ppr_completed_by_me';

  /// Актуальные (незакрытые) ППР. Наполняются в [syncPpr], кэшируются в
  /// `stringBox` для офлайна.
  List<Ppr> _activePprs = [];

  /// UUID периодических задач всех актуальных ППР — производное от
  /// [_activePprs], чтобы не пересобирать множество на каждую задачу списка.
  Set<String> _pprPeriodicTaskUuids = {};

  /// UUID осмотров всех актуальных ППР. Принадлежность задачи к ППР считаем
  /// именно по осмотру: у одной периодической задачи может быть и осмотр из
  /// состава ППР, и обычный периодический — второй в ППР не показываем.
  Set<String> _pprInspectionUuids = {};

  /// Осмотры выполненных задач ППР, закрытые текущим пользователем, и
  /// осмотры, по которым принадлежность уже выяснена (закрытый осмотр не
  /// меняется, перезапрашивать его незачем). Наполняются в
  /// [syncPprCompletedByMe], кэшируются в `stringBox`.
  Set<String> _pprCompletedByMe = {};
  Set<String> _pprCompletedByMeChecked = {};

  /// Доступ сменился, а ППР ещё не перечитаны: их состав — прежней области,
  /// ждущие задачи не показываем (`ppr_waiting.dart`). Снимает [syncPpr].
  bool _pprAccessStale = false;

  /// Номер смены доступа: проход [syncPpr], начатый до смены, флаг
  /// [_pprAccessStale] не снимает — его ответ ещё прежней области.
  int _pprAccessEpoch = 0;

  /// Ждущие оборудование «В работе» задачи [ppr] из области обходчика
  /// (решение 18.11): сервер отдаёт в ППР только их — `visibleWaitingTasks`.
  List<PprWaitingTask> pprWaitingTasksForUser(Ppr ppr) =>
      visibleWaitingTasks(ppr, accessStale: _pprAccessStale);

  /// При выключенном [FeatureFlags.pprEnabled] раздел ППР не показывается
  /// вообще — даже при наличии старого кэша.
  List<Ppr> get activePprs =>
      FeatureFlags.pprEnabled ? _activePprs : const <Ppr>[];

  Set<String> get pprPeriodicTaskUuids => _pprPeriodicTaskUuids;

  /// Актуальные ППР, в которых текущему пользователю есть что делать, —
  /// то, что показывает экран ППР. Пустые ППР (все задачи чужие или уже
  /// выполнены) в списке не нужны.
  List<Ppr> pprsWithTasks() {
    final pprs = activePprs;
    if (pprs.isEmpty) return const <Ppr>[];
    // Сбрасываем кэш очередей на входе — тот же договор, что и у списка
    // оборудования: внутри одного прохода он живёт и экономит сотни обходов,
    // между кадрами очередь могла измениться.
    //
    // Сброс стоит именно здесь, а не на экране ППР: этот метод — общая точка
    // входа и для экрана, и для кнопки «ППР» на главной
    // ([hasPprInProgressWithTasks]), а на главную попадают, минуя «Задачи»,
    // которые раньше были единственным местом сброса.
    invalidateScanTaskCache();
    // Один проход по задачам: собираем осмотры ППР, доступные пользователю.
    final tasksInScans = _scannedTaskUuids();
    final Set<String> available = {};
    for (final task in taskBox.values) {
      if (!_pprInspectionUuids.contains(task.uuid)) continue;
      if (!_isTaskAvailable(task, tasksInScans)) continue;
      available.add(task.uuid);
    }
    // ППР, где все задачи обходчика ждут оборудование «В работе», тоже
    // показываем (решение 18.11): иначе он не узнал бы, что ППР идёт и ждёт
    // его действия.
    return pprs
        .where((ppr) =>
            ppr.inspectionUuids.any(available.contains) ||
            pprWaitingTasksForUser(ppr).isNotEmpty)
        .toList();
  }

  /// Признак для кнопки «ППР» на главном экране: есть ППР «В работе» (по ТЗ)
  /// и в нём есть задачи для текущего пользователя — иначе кнопка вела бы на
  /// пустой экран.
  bool get hasPprInProgressWithTasks =>
      pprsWithTasks().any((ppr) => ppr.isInProgress);

  /// Растёт с каждой записью списка ППР ([setActivePprs]). Догрузка осмотров
  /// возвращает готовность задач, только если список за это время не
  /// сменился (ревью 01.12.2026): иначе догрузка прежнего состава
  /// подтвердила бы готовность нового, где осмотр ещё не загружен.
  int pprListRevision = 0;

  void setActivePprs(List<Ppr> pprs) {
    _activePprs = pprs;
    pprListRevision++;
    _pprPeriodicTaskUuids = {
      for (final ppr in pprs) ...ppr.periodicTaskUuids,
    };
    _pprInspectionUuids = {
      for (final ppr in pprs) ...ppr.inspectionUuids,
    };
  }

  /// Входит ли периодическая задача в актуальный ППР. При выключенном
  /// [FeatureFlags.pprEnabled] всегда `false` — группа «ППР» не появляется
  /// даже при наличии старого кэша.
  bool isPeriodicTaskInPpr(String periodicTaskUuid) =>
      FeatureFlags.pprEnabled &&
      _pprPeriodicTaskUuids.contains(periodicTaskUuid);

  /// Актуальный ППР, в состав которого входит осмотр. Нужен, чтобы подписать
  /// группу именем конкретного ППР на экране задач оборудования.
  Ppr? pprForTask(Task task) {
    if (!FeatureFlags.pprEnabled) return null;
    if (!_pprInspectionUuids.contains(task.uuid)) return null;
    for (final ppr in activePprs) {
      if (ppr.inspectionUuids.contains(task.uuid)) return ppr;
    }
    return null;
  }

  /// Локальный список активных ППР авторитетен для текущего пользователя:
  /// раздел ППР включён, у роли есть `ppr.view` (или профиль доступа
  /// неизвестен на legacy-сервере), права ППР не устарели и последний проход
  /// [syncPpr] не падал.
  bool get _isPprListAuthoritative {
    if (!FeatureFlags.pprEnabled) return false;
    if (_pprAccessStale || pprSyncFailed) return false;
    final profile = accessProfile.value;
    if (profile != null &&
        profile.hasBusinessAccess &&
        !profile.permissions.contains(Perm.pprView)) {
      return false;
    }
    return true;
  }

  /// Прогресс ППР для текущего пользователя: сколько его задач выполнено
  /// из скольких. Общий счётчик ППР обходчику бесполезен — задачи чужих
  /// ролей он не увидит никогда.
  ({int done, int total}) pprProgressForUser(Ppr ppr) {
    final done =
        ppr.completedInspectionUuids.where(_pprCompletedByMe.contains).length;
    // Ждущие оборудование — тоже его задачи, просто ещё не выданные.
    return (
      done: done,
      total: done +
          getTasksForPpr(ppr.uuid).length +
          pprWaitingTasksForUser(ppr).length,
    );
  }

  /// Подпись к задаче в списке: «Общая задача» или чужое направление.
  /// `null` — подписывать нечего. Правило — [taskScopeLabel].
  String? taskScopeLabelFor(Task task) => taskScopeLabel(
        task.access,
        profile: accessProfile.value,
        sharedLabel: TaskScopeStrings.shared,
        notSelectedLabel: TaskScopeStrings.notSelected,
      );

  /// Задача текущего пользователя. В отличие от [_isTaskAvailable] работает
  /// и для закрытых осмотров — нужно для счётчика выполненных задач ППР.
  ///
  /// Точный ответ — исполнитель экземпляра: общую задачу или задачу
  /// направления закрывает кто-то один, и «моя» она, только если закрыл я.
  /// Исполнитель неизвестен (ответ прошлой версии сервера) — прежнее
  /// правило: назначенная — по ответственному, периодическая — по должности.
  bool isTaskMine(Task task) {
    final user = GlobalState.authUser;
    if (user == null) return false;
    final doneByMe = isTaskDoneByMe(task.access, user.uuid);
    if (doneByMe != null) return doneByMe;
    final responsible = task.responsibleUser;
    if (responsible != null) return responsible.uuid == user.uuid;
    final roles = task.periodicTask?.customRoles ?? const [];
    return roles.any((role) => role.id == user.customRoleId);
  }

  List<User> get users => _users;

  List<InventoryRecord> get inventoryRecords => _inventoryRecords;

  List<TypicalProblem> get typicalProblems => _typicalProblems;

  List<PeriodicityRule> get periodicityRules => _periodicityRules;

  List<UsageUnit> get usageUnits => _usageUnits;

  List<SparePart> get spareParts => _spareParts;

  /// Нормы расхода для оборудования из кэша — то, что можно выбрать без сети.
  ///
  /// Отбор по оборудованию делаем здесь: серверного фильтра офлайн нет, а
  /// норм на компанию десятки, так что полный перебор бокса дешевле индекса.
  List<ConsumptionNorm> consumptionNormsFor(String equipmentUuid) => [
        for (final norm in consumptionNormBox.values)
          if (norm.equipmentUuid == equipmentUuid) norm,
      ];

  /// Кладёт в кэш нормы, только что полученные с сервера по одному
  /// оборудованию.
  ///
  /// Весь справочник наливает `syncConsumptionNorms`, но она ходит только в
  /// общей синхронизации — то есть при живой связи и не чаще раза в сеанс.
  /// Форма создания ремонта спрашивает нормы у сервера сама и раньше ответ
  /// выбрасывала: обходчик видел список онлайн, а без связи тот же список
  /// оказывался пуст, хотя «нормы уже загружались». Теперь всё, что показали
  /// онлайн, остаётся доступным офлайн.
  ///
  /// Снимок по этому оборудованию замещается целиком — норму могли удалить на
  /// сервере. Чужие записи не трогаем: про них ответ ничего не сообщает.
  ///
  /// [generation] — поколение кэша на момент запроса: ответ, пришедший уже
  /// после входа другого обходчика, в его кэш не попадёт.
  Future<void> cacheConsumptionNorms(
    String equipmentUuid,
    List<ConsumptionNorm> norms, {
    required int generation,
  }) async {
    if (equipmentUuid.isEmpty) return;
    final fresh = {for (final norm in norms) norm.uuid: norm};
    await _commit(generation, 'Нормы оборудования', () async {
      final stale = [
        for (final entry in consumptionNormBox.toMap().entries)
          if (entry.value.equipmentUuid == equipmentUuid &&
              !fresh.containsKey(entry.key))
            entry.key,
      ];
      if (stale.isNotEmpty) await consumptionNormBox.deleteAll(stale);
      if (fresh.isNotEmpty) await consumptionNormBox.putAll(fresh);
    });
  }

  /// Открывает данные вошедшей учётки. `true` — учётка сменилась.
  ///
  /// Зовётся из [DataProviderRemote.login] сразу после успешной проверки
  /// учётных данных — онлайн и без связи — и **до** первой синхронизации.
  ///
  /// Данные принадлежат паре «сервер + пользователь» ([accountScopeId]) и
  /// лежат у каждой учётки свои ([AccountDataStore], решение 30.11.2026).
  /// Вошёл другой — боксы прежней учётки закрываются, свои открываются: без
  /// связи обходчик работает со своими справочниками и задачами, а не с
  /// пустым телефоном, и данные прежнего обходчика ждут его возвращения.
  /// Тот же — не трогаем ничего.
  ///
  /// Неизвестный uuid (офлайн-вход по локальной записи прошлой версии) —
  /// своя отдельная папка по логину [username] (ревью 01.12.2026): оставить
  /// открытыми данные прежнего обходчика значило бы показать их чужому. В
  /// отметку `account_scope` такой вход не пишется — по ней проставляют
  /// владельца записям очередей прошлой версии ([assignQueueOwners]).
  Future<bool> ensureAccountScope(String? userUuid, {String? username}) async {
    final user = (userUuid ?? '').trim();
    final login = (username ?? '').trim();
    if (user.isEmpty && login.isEmpty) return false;
    final scope = user.isNotEmpty
        ? accountScopeId(API.baseUrl, user)
        : accountScopeId(API.baseUrl, 'login:$login');
    final switched = scope != activeAccountScope;
    if (switched) {
      await _activateAccount(scope);
      // Отложенные установки и снятия отметок, накопившиеся, пока учётка была закрыта.
      await applyPendingClosedMarks();
      await applyPendingMarkReleases();
    }
    // Отметки — после переключения: оборвись процесс посередине, следующий
    // запуск откроет прежнюю учётку целой, а не наполовину чужую.
    await stringBox.put(AccountDataStore.activeScopeKey, scope);
    if (user.isNotEmpty) {
      await stringBox.put(_accountScopeKey, user);
      await stringBox.put(_accountServerKey, API.baseUrl);
    }
    await stringBox.put(
      accountSeenKey(scope),
      DateTime.now().toUtc().toIso8601String(),
    );
    if (switched) unawaited(purgeStaleAccounts());
    return switched;
  }

  /// Забывает работу, начатую под прежней учёткой: всё, что сейчас летит из
  /// сети, принадлежит ей и записано быть не должно ([cacheGeneration]).
  void _forgetAccountWork() {
    _commits.invalidate();
    // Ручная синхронизация прошлого аккаунта ещё может идти — дописать она
    // уже ничего не сможет, но держала бы новому обходчику крутящуюся иконку
    // и недоступную кнопку до своего конца. Забываем её и гасим индикатор
    // сразу; её поздний конец индикатор нового прохода не тронет.
    _manualSync.forget();
    manualSyncRunning.value = false;
    // Отметки событий оборудования, записей ремонтов и ЗИП — прошлого аккаунта.
    _equipmentEventSeqOf.clear();
    _repairSeqOf.clear();
    _sparePartSeqOf.clear();
    _pendingStockMarkedSeq.clear();
    _draftSwap.clearCompletedDrafts();
  }

  /// Боксы данных вошедшей учётки.
  List<BoxBase<dynamic>> get _accountBoxes => [
        inventoryBox,
        taskBox,
        sparePartBox,
        repairBox,
        consumptionNormBox,
        typicalProblemBox,
        periodicityRuleBox,
        usageUnitBox,
        equipmentStateBox,
        companyBox,
        sessionBox,
        accountStateBox,
        if (equipmentComponentBox case final box?) box,
      ];

  /// Переключает данные на учётку [scope]: открывает её боксы, затем
  /// закрывает прежние.
  ///
  /// В той же очереди, что и записи синхронизации: запись, которая уже идёт,
  /// доделается в боксы прежней учётки, а всё, что встанет следом, увидит
  /// новое поколение и писать не станет. Новые боксы открываются до закрытия
  /// прежних — имена у них свои ([AccountDataStore.boxNameOf]), и экран, что
  /// читает бокс в этот момент, не наткнётся на закрытый.
  Future<void> _activateAccount(String scope) async {
    _forgetAccountWork();
    await _commits.run(() async {
      final previous = _accountBoxes;
      final next = await _accountStore.open(scope);
      inventoryBox = next.inventory;
      taskBox = next.tasks;
      sparePartBox = next.spareParts;
      repairBox = next.repairs;
      consumptionNormBox = next.consumptionNorms;
      typicalProblemBox = next.typicalProblems;
      periodicityRuleBox = next.periodicityRules;
      usageUnitBox = next.usageUnits;
      equipmentStateBox = next.equipmentStates;
      companyBox = next.company;
      sessionBox = next.sessions;
      accountStateBox = next.state;
      equipmentComponentBox = next.equipmentComponents;
      // Ещё раз — уже после подмены боксов (ревью 01.12.2026): проход,
      // начатый между первым сбросом и подменой, взял поколение новой
      // учётки, а данные запросил прежней, и его фиксация легла бы в боксы
      // новой. Теперь такая фиксация устарела.
      _commits.invalidate();
      _activeScope = scope;
      for (final box in previous) {
        try {
          await box.close();
        } catch (error) {
          _dataLog.warning('не удалось закрыть бокс прежней учётки: $error');
        }
      }
      _resetAccountMemory();
      _loadAccountMemory();
      CompanyTime.configure(companyTimezone);
      await resyncRecoveredCacheBoxes(next.recovered, inMemory: next.inMemory);
      await trustLegacyTaskCache();
      inventoryRevision.value++;
      sparePartsRevision.value++;
      tasksRevision.value++;
      _dataLog.info('Сменилась учётка — открыты её данные ($scope)');
    });
  }

  /// Собирает идентификаторы папок учёток, у которых есть хотя бы одна
  /// неотправленная запись в очередях или в журнале пакетов осмотра.
  /// Такие папки нельзя удалять по сроку давности ([purgeStaleAccounts]).
  Set<String> _scopesWithQueuedWork() {
    final protected = <String>{};
    void collect(Iterable<QueueOwned> records) {
      for (final record in records) {
        final owner = (record.ownerUuid ?? '').trim();
        if (owner.isEmpty) continue;
        final server = (record.ownerServer ?? '').trim().isNotEmpty
            ? record.ownerServer!
            : API.baseUrl;
        protected.add(accountScopeId(server, owner));
      }
    }

    collect(scanBox.values);
    collect(scanPendingBox.values);
    collect(scanUsageBox.values);
    collect(scanUsagePendingBox.values);
    collect(periodicTaskBox.values);
    collect(periodicTaskPendingBox.values);
    collect(pendingRepairBox.values);
    collect(pendingRepairUpdateBox.values);

    for (final key in stringBox.keys) {
      if (key is! String || !key.startsWith(inspectionSubmissionBundlePrefix)) {
        continue;
      }
      final raw = stringBox.get(key);
      if (raw == null) continue;
      final bundle = InspectionSubmissionBundle.decode(raw);
      if (bundle == null) continue;
      final scope = (bundle.accountScope ?? '').trim();
      if (scope.isNotEmpty) protected.add(scope);
      final owner = (bundle.ownerUuid ?? '').trim();
      if (owner.isNotEmpty) {
        final server = (bundle.ownerServer ?? '').trim().isNotEmpty
            ? bundle.ownerServer!
            : API.baseUrl;
        protected.add(accountScopeId(server, owner));
      }
    }
    return protected;
  }

  /// Удаляет данные учёток, в которые не входили 30 дней (решение
  /// 30.11.2026). Очереди отправки не трогает — они в общих боксах; папки
  /// учёток с неотправленными очередями также защищены от удаления.
  Future<void> purgeStaleAccounts() async {
    try {
      final removed = await _accountStore.purgeStale(
        stringBox: stringBox,
        activeScope: activeAccountScope,
        now: DateTime.now(),
        protectedScopes: _scopesWithQueuedWork(),
      );
      if (removed.isNotEmpty) {
        _dataLog.info('Удалены данные давних учёток: ${removed.length}');
      }
    } catch (error) {
      _dataLog.warning('Не удалось убрать данные давних учёток: $error');
    }
  }

  /// Сервер, чей кэш лежит в боксах, — вторая половина [_accountScopeKey].
  /// По нему же на старте получают сервер записи очередей прошлой версии
  /// ([assignQueueOwners]).
  static const String _accountServerKey = 'account_scope_server';

  /// Запись очереди отправки принадлежит вошедшему обходчику на текущем
  /// сервере — см. [isQueueOwner].
  ///
  /// Вошедшего берём из своего же `userBox`, а не через `GlobalState`: тот
  /// читает то же самое, но [DataProvider] ещё не присвоен ему, пока идёт
  /// конструктор, — а счётчики плашек считаются уже там.
  bool isMine(QueueOwned record) => isQueueOwner(
        record.ownerUuid,
        _currentUserUuid,
        ownerServer: record.ownerServer,
        currentServer: API.baseUrl,
      );

  /// Владелец записей очередей вошедшего обходчика — его uuid. Вошёл без uuid
  /// (офлайн по записи прошлой версии) — устойчивый `login:<логин>`, а не
  /// пустая строка (ревью 01.12.2026): запись без владельца ничья, её не
  /// отправит и не сбросит никто, а свои записи такой вход должен видеть.
  String? get _currentUserUuid {
    final user = userBox.get('auth_user');
    if (user == null) return null;
    final uuid = user.uuid.trim();
    if (uuid.isNotEmpty) return uuid;
    final login = user.username.trim();
    return login.isEmpty ? null : 'login:$login';
  }

  /// Сколько записей [values] — мои ([isMine]). Для строк состояния очередей.
  int countMine<T extends QueueOwned>(Iterable<T> values) =>
      values.where(isMine).length;

  /// Количество уникальных моих записей по паре «основной + в полёте» без
  /// двойного подсчёта в микро-окне перекладки между боксами.
  int _countUniqueMine<T extends QueueOwned>(Box<T> primary, Box<T> pending) {
    final keys = <String>{};
    for (final entry in primary.toMap().entries) {
      if (isMine(entry.value)) keys.add(entry.key.toString());
    }
    for (final entry in pending.toMap().entries) {
      if (isMine(entry.value)) keys.add(entry.key.toString());
    }
    return keys.length;
  }

  /// Количество уникальных моих неотклонённых записей по паре боксов:
  /// pending-дубликат уже отклонённой записи из [primary] в счёт не идёт.
  int _countUniquePendingOnlyMine<T extends QueueOwned>(
    Box<T> primary,
    Box<T> pending,
    bool Function(T record) isRejected,
  ) {
    final activeKeys = <String>{};
    final rejectedKeys = <String>{};
    for (final entry in primary.toMap().entries) {
      if (!isMine(entry.value)) continue;
      final key = entry.key.toString();
      if (isRejected(entry.value)) {
        rejectedKeys.add(key);
      } else {
        activeKeys.add(key);
      }
    }
    for (final entry in pending.toMap().entries) {
      if (!isMine(entry.value)) continue;
      final key = entry.key.toString();
      if (!rejectedKeys.contains(key)) activeKeys.add(key);
    }
    return activeKeys.length;
  }

  /// Неотправленные осмотры вошедшего обходчика — вместе с «в полёте»,
  /// без двойного подсчёта в момент перекладки между боксами.
  int get myQueuedScansCount => _countUniqueMine(scanBox, scanPendingBox);

  /// Осмотры вошедшего обходчика, оставшиеся в неразложенном журнале пакетов
  /// (`inspectionSubmissionBundlePrefix`), которых ещё нет в `scanBox`/`scanPendingBox`.
  int get myStagedScansCount {
    final stamp = queueStamp();
    final staged = <String>{};
    for (final key in stringBox.keys) {
      if (key is! String || !key.startsWith(inspectionSubmissionBundlePrefix)) {
        continue;
      }
      final raw = stringBox.get(key);
      if (raw == null) continue;
      final bundle = InspectionSubmissionBundle.decode(raw);
      if (bundle == null) continue;
      for (final scan in bundle.scans) {
        if (!_ownedBy(scan, stamp)) continue;
        final scanKey = scan.key();
        if (!scanBox.containsKey(scanKey) &&
            !scanPendingBox.containsKey(scanKey)) {
          staged.add(scanKey);
        }
      }
    }
    return staged.length;
  }

  /// Осмотры вошедшего обходчика, ожидающие повтора в `scanPendingBox`
  /// (исключая временные дубликаты ключей, уже помеченных отклонёнными в
  /// основном `scanBox`).
  int get myInFlightScansCount {
    var count = 0;
    for (final entry in scanPendingBox.toMap().entries) {
      if (!isMine(entry.value)) continue;
      final primary = scanBox.get(entry.key);
      if (primary != null && primary.isRejected) continue;
      count++;
    }
    return count;
  }

  /// Неотправленные (не отклонённые) осмотры вошедшего обходчика — без
  /// двойного подсчёта и без учёта дубликата в pending для уже отклонённого.
  int get myPendingScansOnlyCount => _countUniquePendingOnlyMine(
        scanBox,
        scanPendingBox,
        (scan) => scan.isRejected,
      );

  /// «Сбросить осмотры»: удаляет неотправленные осмотры вошедшего обходчика —
  /// и в основном боксе, и «в полёте», вместе со служебными отметками
  /// таймстампов и ожидания наработки. Чужие остаются: это работа другого
  /// аккаунта, сбросить её может только он сам.
  ///
  /// Под замком очереди осмотров ([_scanQueueLock]): перекладка осмотра,
  /// начатая отправкой, не встанет между очисткой двух боксов.
  ///
  /// Возвращает, сколько освободившихся задач нет в кэше (осмотр поставлен
  /// прошлой версией, она задачу удаляла): они вернутся в список только после
  /// синхронизации, и экран об этом говорит.
  Future<int> deleteMyScans() {
    // Чей сброс — в момент нажатия (ревью 01.12.2026): пока сброс ждёт
    // замка, принудительный выход и вход другого не должны сделать своими
    // его записи. Дальше владелец не перечитывается.
    final stamp = queueStamp();
    final scope = activeAccountScope;
    return _scanQueueLock.run(() => _deleteMyScansNow(stamp, scope));
  }

  Future<int> _deleteMyScansNow(QueueStamp stamp, String scope) async {
    final keysByBox = <Box<Scan>, List<dynamic>>{};
    final removedKeys = <String>[];
    final removedTaskUuids = <String>{};
    for (final box in [scanBox, scanPendingBox]) {
      final keys = <dynamic>[];
      for (final entry in box.toMap().entries) {
        if (!_ownedBy(entry.value, stamp)) continue;
        keys.add(entry.key);
        removedKeys.add(entry.key.toString());
        final taskUuid = entry.value.taskUuid;
        if (taskUuid != null && taskUuid.isNotEmpty) {
          removedTaskUuids.add(taskUuid);
        }
      }
      keysByBox[box] = keys;
    }
    // Осмотры владельца, оставшиеся в неразложенных пакетах журнала после
    // сбоя записи, тоже отменяем — иначе перезапуск или синхронизация вернули
    // бы удалённый осмотр в очередь. Наработку и заявки пакета сохраняем.
    for (final key in stringBox.keys.toList()) {
      if (key is! String || !key.startsWith(inspectionSubmissionBundlePrefix)) {
        continue;
      }
      final raw = stringBox.get(key);
      if (raw == null) continue;
      final bundle = InspectionSubmissionBundle.decode(raw);
      if (bundle == null) continue;
      final removedFromBundle = <Scan>[];
      final remainingScans = <Scan>[];
      for (final scan in bundle.scans) {
        if (_ownedBy(scan, stamp)) {
          removedFromBundle.add(scan);
        } else {
          remainingScans.add(scan);
        }
      }
      if (removedFromBundle.isEmpty) continue;
      for (final scan in removedFromBundle) {
        final scanKey = scan.key();
        removedKeys.add(scanKey);
        _stagingQueueKeys.remove(scanKey);
        final taskUuid = scan.taskUuid;
        if (taskUuid != null && taskUuid.isNotEmpty) {
          removedTaskUuids.add(taskUuid);
        }
      }
      final keptTasks = {
        for (final scan in remainingScans)
          if (scan.taskUuid != null && scan.taskUuid!.isNotEmpty)
            scan.taskUuid!,
      };
      final remainingRevisions = {
        for (final entry in bundle.taskClosedRevisions.entries)
          if (keptTasks.contains(entry.key)) entry.key: entry.value,
      };
      if (remainingScans.isEmpty &&
          bundle.usageUpdates.isEmpty &&
          bundle.periodicTasks.isEmpty) {
        await stringBox.delete(key);
      } else {
        final updated = InspectionSubmissionBundle(
          id: bundle.id,
          ownerUuid: bundle.ownerUuid,
          ownerServer: bundle.ownerServer,
          accountScope: bundle.accountScope,
          taskClosedRevisions: remainingRevisions,
          usageUpdates: bundle.usageUpdates,
          periodicTasks: bundle.periodicTasks,
          scans: remainingScans,
        );
        await stringBox.put(key, updated.encode());
      }
    }
    // Все осмотры владельца уходят — все их задачи освобождаются.
    final missing = _missingTasks(removedTaskUuids, stamp);
    // Намерение снять отметки — **до** удаления (ревью 01.12.2026): убей
    // Android процесс между шагами, запуск доделает снятие, а не оставит
    // задачи скрытыми навсегда. Не дошло до удаления — осмотры на месте, и
    // применение снятия их увидит и отметки не тронет.
    await _recordMarkReleases(removedTaskUuids, scope, stamp.owner);
    for (final taskUuid in removedTaskUuids) {
      await stringBox.delete('$_closedMarkPrefix$scope|$taskUuid');
    }
    for (final entry in keysByBox.entries) {
      if (entry.value.isNotEmpty) await entry.key.deleteAll(entry.value);
    }
    for (final key in removedKeys) {
      await stringBox.delete('scan_pending_$key');
      await clearScanOutcomeUncertain(key);
    }
    await _dropLegacyMaintenanceMarks(removedTaskUuids);
    await applyPendingMarkReleases();
    invalidateScanTaskCache();
    return missing;
  }

  /// Безопасный сброс: удаляет **только отклонённые сервером** осмотры
  /// текущего пользователя, не трогая валидные офлайн-осмотры, ждущие связи.
  ///
  /// Освобождает локальные отметки закрытия задач только для тех задач, у
  /// которых не осталось других осмотров этого обходчика в очереди.
  Future<int> deleteMyRejectedScans() {
    final stamp = queueStamp();
    final scope = activeAccountScope;
    return _scanQueueLock.run(() => _deleteMyRejectedScansNow(stamp, scope));
  }

  Future<int> _deleteMyRejectedScansNow(QueueStamp stamp, String scope) async {
    final rejectedKeys = <String>[];
    final candidateTaskUuids = <String>{};
    for (final entry in scanBox.toMap().entries) {
      final scan = entry.value;
      if (!scan.isRejected || !_ownedBy(scan, stamp)) continue;
      rejectedKeys.add(entry.key.toString());
      final taskUuid = scan.taskUuid;
      if (taskUuid != null && taskUuid.isNotEmpty) {
        candidateTaskUuids.add(taskUuid);
      }
    }
    if (rejectedKeys.isEmpty) return 0;

    final removedKeySet = rejectedKeys.toSet();
    final freedTasks = <String>{};
    for (final taskUuid in candidateTaskUuids) {
      final stillHasOwn = [scanBox, scanPendingBox].any(
        (box) => box.toMap().entries.any(
              (entry) =>
                  !removedKeySet.contains(entry.key.toString()) &&
                  entry.value.taskUuid == taskUuid &&
                  _ownedBy(entry.value, stamp),
            ),
      );
      if (!stillHasOwn) freedTasks.add(taskUuid);
    }

    final missing = _missingTasks(freedTasks, stamp);
    await _recordMarkReleases(freedTasks, scope, stamp.owner);
    for (final taskUuid in freedTasks) {
      await stringBox.delete('$_closedMarkPrefix$scope|$taskUuid');
    }
    for (final key in rejectedKeys) {
      final pendingCopy = scanPendingBox.get(key);
      if (pendingCopy != null && _ownedBy(pendingCopy, stamp)) {
        await scanPendingBox.delete(key);
      }
      await stringBox.delete('scan_pending_$key');
      await clearScanOutcomeUncertain(key);
      await scanBox.delete(key);
      _scanFailureState.remove(key);
    }
    await _dropLegacyMaintenanceMarks(freedTasks);
    await applyPendingMarkReleases();
    refreshRejectedScansCount();
    invalidateScanTaskCache();
    return missing;
  }

  /// Запись очереди принадлежит владельцу и серверу, закреплённым в [stamp].
  static bool _ownedBy(QueueOwned item, QueueStamp stamp) => isQueueOwner(
        item.ownerUuid,
        stamp.owner,
        ownerServer: item.ownerServer,
        currentServer: stamp.server,
      );

  /// Убирает общие отметки «ждать наработку» прошлой версии
  /// (`maintenance_task_<задача>`) с задач [taskUuids], по которым в очереди не
  /// осталось ничьих осмотров (ревью 01.12.2026): отметка общая на всех
  /// обходчиков, и сброс одного не должен снимать её у другого. Новые записи
  /// держат признак в себе ([Scan.waitsForUsage]).
  Future<void> _dropLegacyMaintenanceMarks(Iterable<String> taskUuids) async {
    final queued = {
      for (final box in [scanBox, scanPendingBox])
        for (final scan in box.values)
          if (scan.taskUuid != null) scan.taskUuid!,
    };
    for (final uuid in taskUuids.toSet()) {
      if (queued.contains(uuid)) continue;
      await stringBox.delete('maintenance_task_$uuid');
    }
  }

  /// Снятие отметки «задачу закрыл этот обходчик» с задач, по которым его
  /// неотправленных осмотров больше нет (ревью 01.12.2026): «Сбросить
  /// осмотры» или удаление отклонённого. Иначе сервер отдавал бы задачу как
  /// активную, а синхронизация отбрасывала бы её по отметке и саму отметку не
  /// снимала — задача была бы скрыта навсегда. Задача в кэше осталась
  /// ([addScan]) и видна сразу; удалённую прошлой версией вернёт
  /// синхронизация.
  ///
  /// Намерение пишется в общий `stringBox` ([_closedReleasePrefix]) **до**
  /// удаления осмотров, с учёткой и владельцем на момент нажатия, и
  /// применяется к этой учётке ([applyPendingMarkReleases]) одной фиксацией
  /// кэша. Учётка успела смениться — снятие дождётся её следующего открытия и
  /// не попадёт в чужие отметки.
  Future<void> _recordMarkReleases(
    Iterable<String> taskUuids,
    String scope,
    String? owner,
  ) async {
    final entries = {
      for (final uuid in taskUuids)
        if (uuid.isNotEmpty) '$_closedReleasePrefix$scope|$uuid': owner ?? '',
    };
    if (entries.isNotEmpty) await stringBox.putAll(entries);
  }

  /// Сколько задач [taskUuids] нет в кэше учётки [stamp] — с отметкой или без
  /// (её могла убрать миграция): их удаляла прошлая версия, и в список они
  /// вернутся только после синхронизации. Учётка сменилась — кэш чужой, `0`.
  int _missingTasks(Iterable<String> taskUuids, QueueStamp stamp) {
    if (isStaleCacheGeneration(stamp.generation)) return 0;
    return taskUuids
        .where((uuid) => uuid.isNotEmpty && !taskBox.containsKey(uuid))
        .toSet()
        .length;
  }

  /// Отложенные установки отметок «закрыл я» для закрытой учётки при
  /// восстановлении прерванного пакета: `<префикс><учётка>|<задача>` →
  /// строка с версией результата (`revision`).
  static const String _closedMarkPrefix = 'closed_mark_v1:';

  /// Применяет отложенные установки отметок «закрыл я» к открытой учётке.
  Future<void> applyPendingClosedMarks() async {
    final scope = activeAccountScope;
    final prefix = '$_closedMarkPrefix$scope|';
    final pending = <String, int>{
      for (final key in stringBox.keys)
        if (key is String && key.startsWith(prefix))
          key: int.tryParse(stringBox.get(key) ?? '') ?? 0,
    };
    if (pending.isEmpty) return;
    var applied = false;
    await _commit(cacheGeneration, 'Отметки закрытия (восстановление)',
        () async {
      if (activeAccountScope != scope) return;
      for (final entry in pending.entries) {
        final taskUuid = entry.key.substring(prefix.length);
        final rev = entry.value;
        final current = _closedTaskUuids[taskUuid];
        if (current == null || current < rev) {
          await markTaskClosedLocally(taskUuid, revision: rev);
        }
      }
      applied = true;
    });
    if (!applied) return;
    for (final key in pending.keys) {
      await stringBox.delete(key);
    }
  }

  /// Дописывает отсутствующую отметку «закрыл я» для задачи [taskUuid] версии
  /// [revision], не трогая сам осмотр в очереди. Если учётка владельца сейчас
  /// закрыта, откладывает установку в `stringBox` до её открытия.
  Future<void> _ensureTaskClosedMark(
    String taskUuid,
    int revision, {
    required QueueStamp stamp,
    required String? accountScope,
  }) async {
    if (taskUuid.isEmpty) return;
    if (!isStaleCacheGeneration(stamp.generation)) {
      final current = _closedTaskUuids[taskUuid];
      final target =
          current != null && current > revision ? current : revision;
      final persisted = accountStateBox.get('$_closedTaskPrefix$taskUuid');
      if (current == null ||
          current < revision ||
          persisted != closedMarkValue(target)) {
        await markTaskClosedLocally(taskUuid, revision: target);
      }
      return;
    }
    if (accountScope == null || accountScope.isEmpty) return;
    final key = '$_closedMarkPrefix$accountScope|$taskUuid';
    final existing = int.tryParse(stringBox.get(key) ?? '');
    if (existing == null || existing < revision) {
      await stringBox.put(key, '$revision');
    }
  }

  /// Отложенные снятия отметок «закрыл я»: `<префикс><учётка>|<задача>`,
  /// значение — владелец, чьи осмотры освободили задачу.
  static const String _closedReleasePrefix = 'closed_release_v1:';

  /// Применяет отложенные снятия отметок ([_recordMarkReleases]) к открытой
  /// учётке — одной фиксацией кэша ([_commit]) с проверкой, что открыта она
  /// же: смена учётки посередине не направит их в отметки другой. Задачу, по
  /// которой у **того же владельца** снова стоит осмотр в очереди, не трогаем:
  /// её отметку снимет судьба этого осмотра. Осмотры коллег не в счёт (ревью
  /// 01.12.2026): отклонённый осмотр Б не должен навсегда оставить скрытой
  /// задачу А. Применённое или неактуальное намерение удаляется.
  /// Зовётся после снятия, на старте и после открытия учётки.
  Future<void> applyPendingMarkReleases() async {
    final scope = activeAccountScope;
    final prefix = '$_closedReleasePrefix$scope|';
    final pending = <String, String>{
      for (final key in stringBox.keys)
        if (key is String && key.startsWith(prefix))
          key: stringBox.get(key) ?? '',
    };
    if (pending.isEmpty) return;
    bool queuedFor(String uuid, String owner) {
      for (final box in [scanBox, scanPendingBox]) {
        for (final scan in box.values) {
          if (scan.taskUuid != uuid) continue;
          if (!isQueueRecordForServer(scan.ownerServer, API.baseUrl)) continue;
          // Владелец не записан (намерение прошлой сборки) — в счёт любой.
          if (owner.isEmpty || owner == '1' || scan.ownerUuid == owner) {
            return true;
          }
        }
      }
      return false;
    }

    final release = {
      for (final entry in pending.entries)
        if (!queuedFor(entry.key.substring(prefix.length), entry.value))
          entry.key.substring(prefix.length),
    };
    var applied = false;
    await _commit(cacheGeneration, 'Отметки закрытия', () async {
      // Учётку могли переключить между снимком и фиксацией: поколение уже
      // новое, а ключи — прежней. Снятие — только в своей учётке.
      if (activeAccountScope != scope) return;
      applied = true;
      for (final uuid in release) {
        await accountStateBox.delete('$_closedTaskPrefix$uuid');
      }
      _closedTaskUuids = {
        for (final entry in _closedTaskUuids.entries)
          if (!release.contains(entry.key)) entry.key: entry.value,
      };
    });
    if (applied) await stringBox.deleteAll(pending.keys);
  }

  /// Неотправленная наработка вошедшего обходчика — вместе с «в полёте»,
  /// без двойного подсчёта при перекладке.
  int get myQueuedUsageCount =>
      _countUniqueMine(scanUsageBox, scanUsagePendingBox);

  /// Наработка вошедшего обходчика в `scanUsagePendingBox` (исключая
  /// временные дубликаты ключей, уже помеченных отклонёнными в `scanUsageBox`).
  int get myInFlightUsageCount {
    var count = 0;
    for (final entry in scanUsagePendingBox.toMap().entries) {
      if (!isMine(entry.value)) continue;
      final primary = scanUsageBox.get(entry.key);
      if (primary != null && primary.isRejected) continue;
      count++;
    }
    return count;
  }

  /// Неотправленная (не отклонённая) наработка вошедшего обходчика — без
  /// двойного подсчёта и без учёта pending-дубликата уже отклонённой записи.
  int get myPendingUsageOnlyCount => _countUniquePendingOnlyMine(
        scanUsageBox,
        scanUsagePendingBox,
        (usage) => usage.isRejected,
      );

  /// Неотправленные правки ремонтов вошедшего обходчика.
  int get myQueuedRepairEditsCount => countMine(pendingRepairUpdateBox.values);

  /// Заявки «Проблема» вошедшего обходчика — вместе с «в полёте» и
  /// отклонёнными, без двойного подсчёта при перекладке.
  int get myQueuedProblemReportsCount =>
      _countUniqueMine(periodicTaskBox, periodicTaskPendingBox);

  /// Проставляет владельца и сервер записям очередей прошлых версий
  /// (`ownerUuid` / `ownerServer == null`) — аккаунт и сервер, под которыми
  /// приложение работало последним (`account_scope`, `account_scope_server`):
  /// записи создавались под ними.
  ///
  /// **Один раз — на первом запуске после обновления** (отметка
  /// [_queueOwnersAssignedKey], ревью 01.12.2026), до входа и до первого
  /// прохода очередей. Повторять на каждом старте нельзя: запись, оставшаяся
  /// без владельца (не было ни отметки прошлого входа, ни сессии), на
  /// следующем запуске получила бы владельцем того, кто успел войти между
  /// запусками, — чужую работу. Новые записи владельца получают при создании,
  /// так что после миграции бесхозных записей не появляется.
  ///
  /// Сервера кэша нет (прошлая версия) — записи получают текущий сервер:
  /// другого источника нет, а без сервера они ушли бы на любой.
  ///
  /// Перенос ключей и отметок прочтения повторяемы и идут на каждом старте:
  /// они долечивают оборванный прошлый раз.
  Future<void> assignQueueOwners() async {
    final server = (stringBox.get(_accountServerKey) ?? '').trim();
    final ownerServer = server.isNotEmpty ? server : API.baseUrl;
    if (stringBox.get(_queueOwnersAssignedKey) == null) {
      // Владелец — по отметке прошлого входа, без неё — по сохранённой
      // сессии (она и создавала эти записи). Ни того, ни другого — запись
      // остаётся ничьей: отдать её первому вошедшему нельзя.
      var owner = (stringBox.get(_accountScopeKey) ?? '').trim();
      if (owner.isEmpty) owner = _currentUserUuid ?? '';
      // Достоверная связь: если на этом сервере в `userBox` ровно один
      // локальный профиль с известным uuid (никакой двусмысленности между A и B),
      // привязываем к нему идемпотентно. При 0 или 2+ профилях оставляем
      // запись ничьей — для неё нужен явный процесс восстановления A4.
      if (owner.isEmpty) owner = _uniqueReliableServerUserUuid(ownerServer) ?? '';
      if (owner.isNotEmpty) await _assignOwners(owner);
      await _assignOwnerServers(ownerServer);
      // Отметка — после проставления: оборвись процесс посередине, следующий
      // запуск (тоже до входа) доделает с теми же отметкой и сессией.
      await stringBox.put(
        _queueOwnersAssignedKey,
        DateTime.now().toUtc().toIso8601String(),
      );
    }
    // Переносы записей офлайн-входа на uuid, начатые входом, — целиком:
    // сейчас ничего не в полёте ([adoptLoginQueueRecords]).
    await resumeQueueAdoptions();
    await _scopePendingReads(ownerServer);
    // Ключи записей с владельцем и сервером — другие (оба входят в ключ, см.
    // [Scan.key]): переносим записи под них.
    await _rekeyQueues();
    refreshUnownedLegacyQueueCount();
  }

  /// Неназначенные (бесхозные) записи прошлых версий на текущем сервере,
  /// которым требуется явное восстановление владельца (A4).
  final ValueNotifier<int> unownedLegacyQueueCount = ValueNotifier<int>(0);

  static bool _isOwnerless(QueueOwned record) =>
      (record.ownerUuid ?? '').trim().isEmpty;

  UnownedLegacyQueueSummary unownedLegacyQueueSummary({String? server}) {
    final targetServer = server ?? API.baseUrl;
    int uniqueOwnerless<T extends QueueOwned>(Box<T> primary, Box<T> pending) {
      final keys = <String>{};
      for (final box in [primary, pending]) {
        for (final entry in box.toMap().entries) {
          final r = entry.value;
          if (_isOwnerless(r) &&
              isQueueRecordForServer(r.ownerServer, targetServer)) {
            keys.add(entry.key.toString());
          }
        }
      }
      return keys.length;
    }

    int countOwnerless<T extends QueueOwned>(Box<T> box) => box.values
        .where(
          (r) =>
              _isOwnerless(r) &&
              isQueueRecordForServer(r.ownerServer, targetServer),
        )
        .length;

    return UnownedLegacyQueueSummary(
      scans: uniqueOwnerless(scanBox, scanPendingBox),
      usage: uniqueOwnerless(scanUsageBox, scanUsagePendingBox),
      problemReports: uniqueOwnerless(periodicTaskBox, periodicTaskPendingBox),
      repairs: countOwnerless(pendingRepairBox),
      repairEdits: countOwnerless(pendingRepairUpdateBox),
    );
  }

  void refreshUnownedLegacyQueueCount() {
    unownedLegacyQueueCount.value = unownedLegacyQueueSummary().total;
  }

  /// Возвращает uuid единственного локального профиля в `userBox` для [server],
  /// если он ровно один и имеет непустой `uuid`. Иначе — `null`.
  String? _uniqueReliableServerUserUuid(String server) {
    final usersOnServer = _serverUsersInBox(server);
    if (usersOnServer.length != 1) return null;
    final uuid = usersOnServer.single.uuid.trim();
    return uuid.isEmpty ? null : uuid;
  }

  /// Локальные профили (кроме `auth_user`), относящиеся к [server].
  List<User> _serverUsersInBox(String server) {
    final seenKeys = <String>{};
    final result = <User>[];
    for (final entry in userBox.toMap().entries) {
      final rawKey = entry.key.toString();
      if (rawKey == 'auth_user') continue;
      final scoped = parseScopedUserBoxKey(rawKey);
      if (scoped != null) {
        if (!isSameServer(stored: scoped.server, current: server)) continue;
      } else {
        final userSrv = userServer(entry.value.username);
        if (userSrv != null &&
            !isSameServer(stored: userSrv, current: server)) {
          continue;
        }
      }
      final dedupKey = entry.value.uuid.trim().isNotEmpty
          ? 'uuid:${entry.value.uuid.trim()}'
          : 'login:${entry.value.username.trim().toLowerCase()}';
      if (seenKeys.add(dedupKey)) {
        result.add(entry.value);
      }
    }
    return result;
  }

  /// Идемпотентно привязывает бесхозные (`ownerUuid == null`) записи [server]
  /// к [uuid], сохраняя ключи идемпотентности и пути к файлам вложений.
  Future<int> _bindOwnerlessRecordsForServer(String uuid, String server) async {
    final normalizedUuid = uuid.trim();
    if (normalizedUuid.isEmpty) return 0;
    await recoverPendingInspectionSubmissionsSafely();

    var bound = 0;
    final adoptedUsageKeys = <String, String>{};
    Future<void> bindBox<T extends QueueOwned>(Box<T> box) async {
      for (final entry in box.toMap().entries) {
        final record = entry.value;
        if (!_isOwnerless(record)) continue;
        if (!isQueueRecordForServer(record.ownerServer, server)) continue;
        if (_inFlightQueueKeys.contains(entry.key.toString())) continue;
        final oldKey = entry.key.toString();
        final oldRecordKey = record is UsageUpdate ? record.key() : null;
        _setOwner(record, normalizedUuid, server: false);
        if ((record.ownerServer ?? '').trim().isEmpty) {
          _setOwner(record, server, server: true);
        }
        if (record is UsageUpdate) {
          final newKey = record.key();
          if (oldKey != newKey) adoptedUsageKeys[oldKey] = newKey;
          if (oldRecordKey != null && oldRecordKey != newKey) {
            adoptedUsageKeys[oldRecordKey] = newKey;
          }
        }
        await box.put(entry.key, record);
        bound++;
      }
    }

    await _draftSwap.runExclusive(() => _scanQueueLock.run(() async {
          await bindBox<Scan>(scanBox);
          await bindBox<Scan>(scanPendingBox);
          await bindBox<UsageUpdate>(scanUsageBox);
          await bindBox<UsageUpdate>(scanUsagePendingBox);
          await bindBox<PeriodicTaskRequest>(periodicTaskBox);
          await bindBox<PeriodicTaskRequest>(periodicTaskPendingBox);
          await bindBox<PendingRepair>(pendingRepairBox);
          await bindBox<PendingRepairUpdate>(pendingRepairUpdateBox);
          if (bound > 0 || adoptedUsageKeys.isNotEmpty) {
            await _rekeyQueues(extraUsageKeyMap: adoptedUsageKeys);
          }
        }));

    if (bound > 0) {
      refreshQueueCounters();
    } else {
      refreshUnownedLegacyQueueCount();
    }
    return bound;
  }

  /// Явное восстановление анонимных записей прошлой версии с подтверждением
  /// принадлежности текущим пользователем (A4).
  ///
  /// Одного входа пользователя недостаточно: без [confirmedByUser] == `true`
  /// метод ничего не меняет. Чужие записи (с уже заполненным `ownerUuid`) и
  /// записи другого сервера не затрагиваются никогда.
  Future<int> claimUnownedLegacyQueueRecords({
    required bool confirmedByUser,
  }) async {
    if (!confirmedByUser) return 0;
    final owner = (_currentUserUuid ?? '').trim();
    if (owner.isEmpty) return 0;
    return _bindOwnerlessRecordsForServer(owner, API.baseUrl);
  }

  /// Отметка «владельцы записям прошлых версий проставлены» —
  /// [assignQueueOwners].
  static const String _queueOwnersAssignedKey = 'queue_owners_assigned_v1';

  /// Переносит записи очередей, сделанные при офлайн-входе без uuid
  /// (владелец `login:<логин>`, см. [_currentUserUuid]), на подтверждённый
  /// сервером uuid — после онлайн-входа ([DataProviderRemote.login], ревью
  /// 01.12.2026). Без переноса вошедший с uuid их не видел бы: они не его, и
  /// работа зависла бы в очереди навсегда.
  ///
  /// Связь — только по постоянному идентификатору пользователя на сервере:
  /// `sub` токена локальной записи входа, под которой делали офлайн-работу,
  /// равен `sub` токена этого входа ([jwtSubject]). Логин и пароль на
  /// сервере можно поменять и отдать другому сотруднику — по ним владельца не
  /// определить. Нет записи, у неё уже есть uuid, нет токена или `sub` другой
  /// — записи остаются ничьими: их не отправит и не сбросит никто, работа
  /// сохраняется до явного восстановления.
  ///
  /// Только записи того же сервера. Ключи идемпотентности (`eventId`,
  /// `mutationKey`) и связи очереди сохраняются: меняется только владелец, а
  /// ключ записи в боксе переносит [_rekeyQueues].
  ///
  /// Запись, чья отправка идёт прямо сейчас ([_inFlightQueueKeys]), не
  /// трогается: отправка держит прежний ключ и по нему убирает запись после
  /// ответа. Перенос запоминается ([_queueAdoptionPrefix]) и доделывается
  /// каждым проходом очереди осмотров и на холодном старте
  /// ([resumeQueueAdoptions]) — как только запись выйдет из полёта.
  ///
  /// Вызывать до того, как вход перезапишет локальную запись (`addUser`).
  Future<void> adoptLoginQueueRecords(
    String login,
    String userUuid, {
    required String accessToken,
  }) async {
    final name = login.trim();
    final uuid = userUuid.trim();
    if (name.isEmpty || uuid.isEmpty) return;
    final incomingSubject = jwtSubject(accessToken);
    if (incomingSubject == null) return;

    // Ищем все локальные записи без uuid на этом сервере с тем же `sub` токена:
    // так усыновление срабатывает и при отличии регистра логина, и после
    // переименования логина сотрудника на сервере.
    final matchedLogins = <String>{};
    final staleKeysToRemove = <dynamic>[];
    for (final entry in userBox.toMap().entries) {
      final rawKey = entry.key.toString();
      if (rawKey == 'auth_user') continue;
      final scoped = parseScopedUserBoxKey(rawKey);
      if (scoped != null) {
        if (!isSameServer(stored: scoped.server, current: API.baseUrl)) {
          continue;
        }
      } else if (!isUserOfThisServer(entry.value.username)) {
        continue;
      }
      final local = entry.value;
      if (local.uuid.trim().isNotEmpty) continue;
      if (jwtSubject(local.JWTToken) != incomingSubject) continue;
      final localLogin = local.username.trim();
      if (localLogin.isNotEmpty) {
        matchedLogins.add(localLogin);
        if (localLogin != name) {
          staleKeysToRemove.add(entry.key);
        }
      }
    }
    if (matchedLogins.isNotEmpty) {
      for (final localLogin in matchedLogins) {
        await stringBox.put(_queueAdoptionKey(localLogin, API.baseUrl), uuid);
      }
      for (final staleKey in staleKeysToRemove) {
        await userBox.delete(staleKey);
      }
      _hasQueueAdoptions = true;
      await resumeQueueAdoptions();
    }

    // Достоверная привязка бесхозных записей (ownerUuid == null) на текущем
    // сервере: срабатывает ТОЛЬКО если в userBox на этом сервере был ровно один
    // домиграционный профиль прошлой версии (без uuid — профили с uuid уже
    // обрабатываются на старте в assignQueueOwners до любого входа) и `sub` его
    // токена совпадает с `sub` нового входа. Это исключает захват анонимных
    // записей чужим пользователем B при повторном входе после того, как первый
    // вход B сохранил его профиль с uuid в userBox (A4).
    final serverUsers = _serverUsersInBox(API.baseUrl);
    if (serverUsers.length == 1 &&
        serverUsers.single.uuid.trim().isEmpty &&
        jwtSubject(serverUsers.single.JWTToken) == incomingSubject &&
        unownedLegacyQueueSummary(server: API.baseUrl).requiresRecovery) {
      await _bindOwnerlessRecordsForServer(uuid, API.baseUrl);
    } else {
      refreshUnownedLegacyQueueCount();
    }
  }

  /// Записи, отправка которых идёт прямо сейчас: от перекладки «в полёт» до
  /// конца обработки ответа. Ключи записей в боксах очередей.
  final Set<String> _inFlightQueueKeys = {};

  @visibleForTesting
  Set<String> get inFlightQueueKeys => _inFlightQueueKeys;

  /// Запомненные переносы `login:<логин>` → uuid: `<префикс><сервер>|<логин>`.
  static const String _queueAdoptionPrefix = 'queue_adopt_v2:';

  /// Переносы промежуточной сборки — связь по логину и паролю, не по
  /// постоянному id (ревью 01.12.2026). Не доделываются: записи остаются
  /// ничьими до явного восстановления.
  static const String _unverifiedAdoptionPrefix = 'queue_adopt_v1:';

  static String _queueAdoptionKey(String login, String server) =>
      '$_queueAdoptionPrefix${normalizeServerAddress(server)}|$login';

  /// Доделывает запомненные переносы ([adoptLoginQueueRecords]) — всё, что
  /// не в полёте. Перенос, после которого записей прежнего владельца не
  /// осталось, забывается. Зовётся на холодном старте и в начале каждого
  /// прохода очереди осмотров.
  Future<void> resumeQueueAdoptions() async {
    // Каждые пять секунд перебирать ключи незачем: переносов почти никогда нет.
    if (_hasQueueAdoptions == false) return;
    var pending = false;
    for (final key in stringBox.keys.toList()) {
      if (key is String && key.startsWith(_unverifiedAdoptionPrefix)) {
        await stringBox.delete(key);
        continue;
      }
      if (key is! String || !key.startsWith(_queueAdoptionPrefix)) continue;
      final rest = key.substring(_queueAdoptionPrefix.length);
      final split = rest.indexOf('|');
      final uuid = (stringBox.get(key) ?? '').trim();
      if (split <= 0 || uuid.isEmpty) {
        await stringBox.delete(key);
        continue;
      }
      final left = await _adoptLoginRecords(
        rest.substring(split + 1),
        uuid,
        rest.substring(0, split),
      );
      if (left == 0) {
        await stringBox.delete(key);
      } else {
        pending = true;
      }
    }
    _hasQueueAdoptions = pending;
  }

  /// Есть ли запомненные переносы: `null` — ещё не проверяли с запуска.
  bool? _hasQueueAdoptions;

  /// Переносит записи `login:<login>` сервера [server] на [uuid], кроме тех,
  /// что в полёте. Возвращает, сколько записей прежнего владельца осталось.
  Future<int> _adoptLoginRecords(
    String login,
    String uuid,
    String server,
  ) async {
    // Сначала дораскладываем нераспакованные пакеты журнала, чтобы их записи
    // попали в очереди и усыновились в этом же проходе.
    await recoverPendingInspectionSubmissionsSafely();

    final from = 'login:$login';
    var moved = 0;
    var left = 0;
    final adoptedUsageKeys = <String, String>{};
    Future<void> adopt<T extends QueueOwned>(Box<T> box) async {
      for (final entry in box.toMap().entries) {
        final record = entry.value;
        if (record.ownerUuid != from) continue;
        if (!isQueueRecordForServer(record.ownerServer, server)) continue;
        if (_inFlightQueueKeys.contains(entry.key.toString())) {
          left++;
          continue;
        }
        final oldKey = entry.key.toString();
        final oldRecordKey = record is UsageUpdate ? record.key() : null;
        _setOwner(record, uuid, server: false);
        if (record is UsageUpdate) {
          final newKey = record.key();
          if (oldKey != newKey) adoptedUsageKeys[oldKey] = newKey;
          if (oldRecordKey != null && oldRecordKey != newKey) {
            adoptedUsageKeys[oldRecordKey] = newKey;
          }
        }
        await box.put(entry.key, record);
        moved++;
      }
    }

    // Под замками черновиков и очереди осмотров: перенос ключей кладёт и
    // удаляет записи, и перекладка, вставшая между ними, вернула бы осмотр
    // под прежний ключ.
    await _draftSwap.runExclusive(() => _scanQueueLock.run(() async {
          await adopt<Scan>(scanBox);
          await adopt<Scan>(scanPendingBox);
          await adopt<UsageUpdate>(scanUsageBox);
          await adopt<UsageUpdate>(scanUsagePendingBox);
          await adopt<PeriodicTaskRequest>(periodicTaskBox);
          await adopt<PeriodicTaskRequest>(periodicTaskPendingBox);
          await adopt<PendingRepair>(pendingRepairBox);
          await adopt<PendingRepairUpdate>(pendingRepairUpdateBox);

          // Пакеты, оставшиеся в журнале (например, из-за временной ошибки
          // записи), тоже переводим с `login:<login>` на `uuid`, чтобы их
          // последующая распаковка не создала «ничьи» записи.
          final targetScope = accountScopeId(server, uuid);
          for (final key in stringBox.keys.toList()) {
            if (key is! String ||
                !key.startsWith(inspectionSubmissionBundlePrefix)) {
              continue;
            }
            final raw = stringBox.get(key);
            if (raw == null) continue;
            final bundle = InspectionSubmissionBundle.decode(raw);
            if (bundle == null ||
                bundle.ownerUuid != from ||
                !isQueueRecordForServer(bundle.ownerServer, server)) {
              continue;
            }
            if (_activeStagingBundleIds.contains(bundle.id)) {
              left++;
              continue;
            }
            final bundleUsageMap = <String, String>{};
            for (final u in bundle.usageUpdates) {
              if (u.ownerUuid == from) {
                final oldK = u.key();
                u.ownerUuid = uuid;
                final newK = u.key();
                if (oldK != newK) {
                  bundleUsageMap[oldK] = newK;
                  adoptedUsageKeys[oldK] = newK;
                }
              }
            }
            for (final t in bundle.periodicTasks) {
              if (t.ownerUuid == from) t.ownerUuid = uuid;
            }
            final updatedScans = <Scan>[];
            for (var s in bundle.scans) {
              if (s.ownerUuid == from) s.ownerUuid = uuid;
              final uKeys = s.usageKeys;
              if (uKeys != null && bundleUsageMap.isNotEmpty) {
                final relinked = [
                  for (final k in uKeys) bundleUsageMap[k] ?? k,
                ];
                if (!listEquals(relinked, uKeys)) {
                  s = s.withUsageKeys(relinked);
                }
              }
              updatedScans.add(s);
            }
            final adoptedBundle = InspectionSubmissionBundle(
              id: bundle.id,
              ownerUuid: uuid,
              ownerServer: bundle.ownerServer,
              accountScope: targetScope,
              taskClosedRevisions: bundle.taskClosedRevisions,
              usageUpdates: bundle.usageUpdates,
              periodicTasks: bundle.periodicTasks,
              scans: updatedScans,
            );
            await stringBox.put(key, adoptedBundle.encode());
            moved++;
          }

          if (moved > 0 || adoptedUsageKeys.isNotEmpty) {
            await _rekeyQueues(extraUsageKeyMap: adoptedUsageKeys);
          }
        }));

    // Переносим локальные отметки «закрыл я» (`closed_task_*`) из временного
    // scope `login:<login>` в постоянный scope `<uuid>`.
    await _adoptClosedTaskMarks(
      fromScope: accountScopeId(server, from),
      toScope: accountScopeId(server, uuid),
    );

    if (moved > 0) {
      _dataLog.info('Записи офлайн-входа перенесены на учётку: $moved');
      refreshQueueCounters();
    }
    return left;
  }

  /// Переносит локальные отметки `closed_task_*` из временной папки офлайн-входа
  /// [fromScope] в постоянную папку [toScope], включая отложенные отметки
  /// `closed_mark_v1:<fromScope>|*` в `stringBox`.
  Future<void> _adoptClosedTaskMarks({
    required String fromScope,
    required String toScope,
  }) async {
    if (fromScope == toScope) return;
    final stateMarks = await _accountStore.readPrefixedStateKeys(
      scope: fromScope,
      prefixes: const [_closedTaskPrefix],
    );
    final pendingPrefix = '$_closedMarkPrefix$fromScope|';
    final pendingKeys = <String>[];
    final mergedRevisions = <String, int>{};
    for (final entry in stateMarks.entries) {
      final taskUuid = entry.key.substring(_closedTaskPrefix.length);
      if (taskUuid.isEmpty) continue;
      final rev = parseClosedMark(entry.value);
      final prev = mergedRevisions[taskUuid];
      if (prev == null || rev > prev) mergedRevisions[taskUuid] = rev;
    }
    for (final key in stringBox.keys) {
      if (key is! String || !key.startsWith(pendingPrefix)) continue;
      final taskUuid = key.substring(pendingPrefix.length);
      pendingKeys.add(key);
      if (taskUuid.isEmpty) continue;
      final rev = int.tryParse(stringBox.get(key) ?? '') ?? 0;
      final prev = mergedRevisions[taskUuid];
      if (prev == null || rev > prev) mergedRevisions[taskUuid] = rev;
    }
    if (mergedRevisions.isEmpty && pendingKeys.isEmpty) return;
    var updatedActive = false;
    for (final entry in mergedRevisions.entries) {
      final taskUuid = entry.key;
      final revision = entry.value;
      if (activeAccountScope == toScope) {
        final before = _closedTaskUuids[taskUuid];
        await _ensureTaskClosedMark(
          taskUuid,
          revision,
          stamp: queueStamp(),
          accountScope: toScope,
        );
        if (_closedTaskUuids[taskUuid] != before) {
          updatedActive = true;
        }
      } else {
        final key = '$_closedMarkPrefix$toScope|$taskUuid';
        final existing = int.tryParse(stringBox.get(key) ?? '');
        if (existing == null || existing < revision) {
          await stringBox.put(key, '$revision');
        }
      }
    }
    for (final key in pendingKeys) {
      await stringBox.delete(key);
    }
    if (updatedActive) {
      tasksRevision.value++;
    }
  }

  /// Проставляет значение полю записей очередей, где его ещё нет, — во всех
  /// восьми боксах пяти очередей.
  Future<void> _assignQueueField(
    String value,
    String? Function(QueueOwned) read,
    void Function(QueueOwned, String) write,
  ) async {
    Future<void> assign<T extends QueueOwned>(Box<T> box) async {
      for (final entry in box.toMap().entries) {
        // Пустая строка — тоже «нет значения» (ревью 01.12.2026): прежде
        // такие записи пропускались и оставались общими.
        final current = read(entry.value);
        if (current != null && current.isNotEmpty) continue;
        write(entry.value, value);
        await box.put(entry.key, entry.value);
      }
    }

    await assign<Scan>(scanBox);
    await assign<Scan>(scanPendingBox);
    await assign<UsageUpdate>(scanUsageBox);
    await assign<UsageUpdate>(scanUsagePendingBox);
    await assign<PeriodicTaskRequest>(periodicTaskBox);
    await assign<PeriodicTaskRequest>(periodicTaskPendingBox);
    await assign<PendingRepair>(pendingRepairBox);
    await assign<PendingRepairUpdate>(pendingRepairUpdateBox);
  }

  /// Переносит очереди отметок прочтения уведомлений прошлой версии (ключ —
  /// один логин) под ключ с сервером [server] ([pendingReadKey]) — тем же
  /// правилом, что записи остальных очередей: сервер прошлой работы, иначе
  /// текущий. Под новым ключом уже что-то есть — объединяем, отметки не
  /// теряются. Повторяемо: сначала новый ключ, потом удаление старого.
  Future<void> _scopePendingReads(String server) async {
    for (final key in stringBox.keys.toList()) {
      final login = legacyPendingReadLogin(key);
      if (login == null) continue;
      final target = pendingReadKey(login, server);
      final merged =
          mergePendingReads(stringBox.get(target), stringBox.get(key));
      if (merged != null) await stringBox.put(target, merged);
      await stringBox.delete(key);
    }
  }

  Future<void> _assignOwners(String owner) => _assignQueueField(
        owner,
        (r) => r.ownerUuid,
        (r, v) => _setOwner(r, v, server: false),
      );

  Future<void> _assignOwnerServers(String server) => _assignQueueField(
        server,
        (r) => r.ownerServer,
        (r, v) => _setOwner(r, v, server: true),
      );

  /// Поля владельца у пяти моделей объявлены по отдельности — общий
  /// интерфейс [QueueOwned] даёт только чтение.
  static void _setOwner(QueueOwned record, String value,
      {required bool server}) {
    switch (record) {
      case Scan scan:
        server ? scan.ownerServer = value : scan.ownerUuid = value;
      case UsageUpdate usage:
        server ? usage.ownerServer = value : usage.ownerUuid = value;
      case PeriodicTaskRequest task:
        server ? task.ownerServer = value : task.ownerUuid = value;
      case PendingRepair draft:
        server ? draft.ownerServer = value : draft.ownerUuid = value;
      case PendingRepairUpdate update:
        server ? update.ownerServer = value : update.ownerUuid = value;
    }
  }

  /// Переносит записи очередей под ключи с владельцем — у каждой ключ в
  /// боксе обязан совпадать с её собственным (`key()`, `updateKeyOf`): по
  /// нему очередь кладёт, перекладывает и удаляет записи.
  ///
  /// Перенос **повторяемый**: идёт на каждом холодном старте и долечивает
  /// оборванный прошлый раз, поэтому опирается не на «что перенесли сейчас»,
  /// а на сами записи:
  /// * сначала отметка «в полёте» (`scan_pending_…`, `periodic_task_pending_…`),
  ///   потом запись — без отметки запись «в полёте» не вернулась бы в очередь
  ///   никогда; отметка, оставшаяся под прежним ключом ([Scan.legacyKey]),
  ///   переезжает, даже если запись уже на новом месте;
  /// * запись — сначала под новым ключом, потом старая убирается; новый ключ
  ///   уже занят — это тот же перенос, оборванный посередине, и старая копия
  ///   — дубль: её удаляем, иначе очередь отправляла бы её вечно (своим
  ///   ключом очередь её не нашла бы);
  /// * ссылки осмотров «только наработка» на ключи наработки
  ///   ([Scan.usageKeys]) — по прежнему ключу каждой наработки того же
  ///   владельца, при каждом проходе: иначе оборванный перенос оставил бы
  ///   ссылки в никуда, и осмотр ушёл бы раньше своих показаний.
  Future<void> _rekeyQueues({
    Map<String, String> extraUsageKeyMap = const {},
  }) async {
    Future<void> rekey<T>(
      Box<T> box,
      String Function(T) keyOf,
      String Function(T) legacyKeyOf, {
      String? timestampPrefix,
    }) async {
      for (final entry in box.toMap().entries) {
        final value = entry.value;
        final oldKey = entry.key.toString();
        final newKey = keyOf(value);
        final prefix = timestampPrefix;
        if (prefix != null) {
          for (final from in {oldKey, legacyKeyOf(value)}) {
            if (from == newKey) continue;
            final stamp = stringBox.get('$prefix$from');
            if (stamp == null) continue;
            if (stringBox.get('$prefix$newKey') == null) {
              await stringBox.put('$prefix$newKey', stamp);
            }
            await stringBox.delete('$prefix$from');
          }
        }
        if (oldKey == newKey) continue;
        if (!box.containsKey(newKey)) await box.put(newKey, value);
        await box.delete(entry.key);
      }
    }

    for (final box in [scanUsageBox, scanUsagePendingBox]) {
      await rekey<UsageUpdate>(box, (u) => u.key(), (u) => u.legacyKey());
    }
    for (final box in [scanBox, scanPendingBox]) {
      await rekey<Scan>(
        box,
        (s) => s.key(),
        (s) => s.legacyKey(),
        timestampPrefix: 'scan_pending_',
      );
    }
    await _relinkUsageKeys(extraKeyMap: extraUsageKeyMap);
    for (final box in [periodicTaskBox, periodicTaskPendingBox]) {
      await rekey<PeriodicTaskRequest>(
        box,
        (t) => t.key(),
        (t) => t.legacyKey(),
        timestampPrefix: 'periodic_task_pending_',
      );
    }
    // Правки ремонтов — под «ремонт + владелец» ([pendingRepairUpdateKey]);
    // прежний ключ — uuid ремонта.
    await rekey<PendingRepairUpdate>(
      pendingRepairUpdateBox,
      updateKeyOf,
      (u) => u.repairUuid,
    );
  }

  /// Ссылки осмотров «только наработка» ([Scan.usageKeys]) на прежние ключи
  /// наработки — на текущие. По каждой наработке в очереди: её прежний ключ
  /// ([UsageUpdate.legacyKey]) того же владельца → текущий. Идемпотентно:
  /// ссылка, уже указывающая на текущий ключ, не меняется.
  Future<void> _relinkUsageKeys({
    Map<String, String> extraKeyMap = const {},
  }) async {
    // Владелец и сервер — в ключе карты: ссылка осмотра ведёт только на
    // наработку того же обходчика для того же сервера.
    String owned(QueueOwned record, String key) =>
        '${record.ownerUuid}|${record.ownerServer}|$key';
    final current = <String, String>{};
    for (final box in [scanUsageBox, scanUsagePendingBox]) {
      for (final usage in box.values) {
        final key = usage.key();
        // Прежние ключи: без владельца (до привязки к аккаунту) и без
        // сервера (до привязки к серверу).
        for (final previous in {usage.legacyKey(), usage.ownerOnlyKey()}) {
          if (previous != key) current[owned(usage, previous)] = key;
        }
      }
    }
    if (current.isEmpty && extraKeyMap.isEmpty) return;
    for (final box in [scanBox, scanPendingBox]) {
      for (final entry in box.toMap().entries) {
        final scan = entry.value;
        final keys = scan.usageKeys;
        if (keys == null) continue;
        final relinked = [
          for (final key in keys)
            current[owned(scan, key)] ?? extraKeyMap[key] ?? key,
        ];
        if (listEquals(relinked, keys)) continue;
        // Ключ осмотра от ссылок на наработку не зависит — место то же.
        await box.put(entry.key, scan.withUsageKeys(relinked));
      }
    }
  }

  /// Выбрасывает данные вошедшей учётки — справочники, задачи и её отметки
  /// синхронизации ([accountStateBox]). Следующая синхронизация нальёт их
  /// заново. Смена учётки этим больше не пользуется: она переключает данные
  /// ([ensureAccountScope]).
  ///
  /// **Очереди отправки не трогаем.** В них лежит несделанная работа
  /// обходчика — осмотры, наработка, черновики ремонтов, — и стирать её
  /// молча нельзя. Отметки очередей (`closed_task_`, `maintenance_task_`) —
  /// в общем `stringBox`, рядом с самими очередями, и тоже остаются.
  Future<void> clearCachedData() async {
    _forgetAccountWork();
    // Сама очистка — в той же очереди, что и записи синхронизации. Запись,
    // которая уже идёт, доделается, и очистка сотрёт её результат; всё, что
    // встанет следом, увидит новое поколение и писать не станет.
    await _commits.run(_clearCachedDataNow);
  }

  Future<void> _clearCachedDataNow() async {
    await Future.wait([
      for (final box in _accountBoxes) box.clear(),
    ]);
    if (API.baseUrl.trim().isNotEmpty) {
      await stringBox.delete(_serverProblemDirectionsSupportKey(API.baseUrl));
    }
    CompanyTime.configure(null);
    _resetAccountMemory();
    _loadAccountMemory();
    inventoryRevision.value++;
    sparePartsRevision.value++;
    tasksRevision.value++;
  }

  /// Состояние в памяти, которое не перечитывается из боксов, а копится
  /// по ходу работы, — обнуляется вместе со сменой или очисткой данных
  /// учётки, иначе экраны рисовали бы прежнюю учётку.
  void _resetAccountMemory() {
    _myLocations = null;
    _myLocationsLoaded = false;
    _repairsCursor = null;
    equipmentSyncFailed = false;
    tasksSyncFailed = false;
    pprSyncFailed = false;
    sparePartsSyncFailed = false;
    repairsSyncFailed = false;
    _usageFailureState.clear();
    _periodicTaskFailureState.clear();
    _scanFailureState.clear();
    _pendingRepairFailureState.clear();
    _pendingRepairUpdateFailureState.clear();
    equipmentComponentsUnsupported = false;
    _sessionEquipmentComponentsLoaded = false;
    _structureSeqOf.clear();
    _equipmentEventSeqOf.clear();
    _sparePartSeqOf.clear();
    _pendingStockMarkedSeq.clear();
    stockVerificationPendingUuids.value = const {};
    _fullResyncBases.clear();
    _memoryOnlyBases.clear();
    _sessionEtags.clear();
    _pprCompletedByMe = {};
    _pprCompletedByMeChecked = {};
    _pprAccessStale = false;
    setActivePprs(const []);
    problemDirections.value = const [];
    problemDirectionsSupport.value = ProblemDirectionsSupport.unknown;
    _problemDirectionsProbedInSession = false;
    invalidateScanTaskCache();
  }

  /// Позиция справочника по uuid — за постоянное время.
  ///
  /// Индекс, а не перебор списка: остаток и единицу измерения спрашивают из
  /// `build` карточки ремонта, по разу на каждую строку расхода. На каталоге
  /// в десятки тысяч позиций это был полный проход на каждую строку и на
  /// каждый кадр — то есть сотни тысяч сравнений при нажатии «+».
  SparePart? sparePartByUuid(String uuid) => _sparePartsByUuid[uuid];

  Map<String, SparePart> _sparePartsByUuid = const {};

  /// Пересобирает индекс. Зовётся везде, где меняется [_spareParts].
  void _rebuildSparePartIndex() {
    _sparePartsByUuid = {for (final part in _spareParts) part.uuid: part};
    sparePartsRevision.value++;
  }

  /// Уменьшает локальные остатки на только что принятый сервером расход.
  ///
  /// Сервер списывает ЗИП в момент закрытия осмотра, а каталог у клиента
  /// освежается фоновым циклом раз в минуту. Всю эту минуту раздел «ЗИП»,
  /// карточка позиции и — что важнее — предупреждение о нехватке в блоке
  /// расхода работали по числу, которого на складе уже нет: обходчик закрывал
  /// вторую задачу на том же оборудовании, красной плашки не видел и получал
  /// отказ 409, который приложение могло предсказать.
  ///
  /// Это заплатка на минуту, а не источник правды: ближайшая синхронизация
  /// перезапишет остаток серверным значением. Поэтому ошибку разбора глотаем
  /// молча и ниже нуля не опускаемся — заплатка не вправе сломать каталог.
  ///
  /// [actualConsumptions] — та же строка, что ушла на сервер в поле формы
  /// (`[{"spare_part_uuid": "...", "quantity": 2}]`).
  Future<void> applyLocalStockWriteOff(String? actualConsumptions) async {
    final writeOff = parseConsumptionWriteOff(actualConsumptions);
    if (writeOff.isEmpty) return;

    final updated = <String, SparePart>{};
    writeOff.forEach((uuid, quantity) {
      final part = _sparePartsByUuid[uuid];
      // Позиции нет в каталоге — её удалили на сервере между списанием и
      // синхронизацией. Уменьшать нечего.
      if (part == null) return;
      final left = part.quantity - quantity;
      updated[uuid] = part.copyWithQuantity(left < 0 ? 0 : left);
    });
    if (updated.isEmpty) return;

    await sparePartBox.putAll(updated);
    // Порядок списка не трогаем: он отсортирован по названию, а название
    // списание не меняет.
    _spareParts = [
      for (final part in _spareParts) updated[part.uuid] ?? part,
    ];
    _rebuildSparePartIndex();
  }

  /// Ревизия каталога ЗИП: растёт на каждое его изменение.
  ///
  /// [DataProvider] не `ChangeNotifier` (он положен в дерево обычным
  /// `Provider`), поэтому `context.watch` по нему ничего не перерисовывает.
  /// Экраны, которым нужно узнавать об изменениях, подписываются на это число.
  ///
  /// Считать «сколько позиций» бесполезно: инкрементальная синхронизация чаще
  /// всего меняет остатки, не трогая состав каталога, — а остаток и есть то,
  /// ради чего экран перерисовывают.
  ///
  /// Увеличивается в [_rebuildSparePartIndex] — через него проходит любое
  /// изменение [_spareParts], и отдельный вызов на каждой стороне забыть
  /// нельзя.
  final ValueNotifier<int> sparePartsRevision = ValueNotifier<int>(0);

  /// Ключ персистентного списка UUID позиций ЗИП, чьи остатки ожидают
  /// серверной сверки после неопределённого исхода / повтора осмотра (M2).
  static const String _pendingStockRefreshKey = 'pending_stock_refresh_uuids';

  /// UUID позиций ЗИП, для которых UI показывает «Остаток уточняется» до
  /// подтверждённого ответа `GET /v1/company/spare_parts/{uuid}` или полного
  /// прохода каталога, начатого позже постановки на сверку.
  final ValueNotifier<Set<String>> stockVerificationPendingUuids =
      ValueNotifier<Set<String>>(const {});

  bool isSparePartStockPendingVerification(String uuid) =>
      stockVerificationPendingUuids.value.contains(uuid);

  /// Счётчик начала запросов, чьи ответы ложатся в кэш ЗИП (полный проход,
  /// дельта, точечное чтение `getSparePart`).
  int _sparePartRequestSeq = 0;

  int beginSparePartsRequest() => ++_sparePartRequestSeq;

  /// Позиция ЗИП → номер запроса, чьи данные о ней сейчас в кэше (M2):
  /// защищает от запоздалой записи старой страницы каталога поверх свежего
  /// ответа `getSparePart`.
  final Map<String, int> _sparePartSeqOf = {};

  bool _isSparePartNewerThan(String uuid, int seq) =>
      (_sparePartSeqOf[uuid] ?? 0) > seq;

  /// Счётчик завершённых коммитов `syncSpareParts`: если вырос за время
  /// полёта `sendScan`, локальное вычитание запрещено (каталог уже мог
  /// принести списанный сервером остаток).
  int _sparePartsSyncSeq = 0;

  /// Сколько проходов `syncSpareParts` идёт прямо сейчас.
  int _sparePartsSyncInFlight = 0;

  /// Момент (`_sparePartRequestSeq`), когда позиция встала в очередь сверки:
  /// полный проход каталога, начатый позже, автоматически её закрывает.
  final Map<String, int> _pendingStockMarkedSeq = {};

  Future<void>? _stockRefreshInFlight;
  int? _stockRefreshInFlightGen;
  bool _stockRefreshAgain = false;

  static String _scanUncertainKey(String scanKey) => 'scan_uncertain_$scanKey';

  /// Осмотр возвращался из `scanPendingBox` (потеря ответа / таймаут /
  /// перезапуск): сервер уже мог применить его списание, поэтому повторно
  /// вычитать остаток локально нельзя (M2).
  bool isScanOutcomeUncertain(String scanKey) =>
      stringBox.get(_scanUncertainKey(scanKey)) != null;

  Future<void> markScanOutcomeUncertain(String scanKey) =>
      stringBox.put(_scanUncertainKey(scanKey), '1');

  Future<void> clearScanOutcomeUncertain(String scanKey) =>
      stringBox.delete(_scanUncertainKey(scanKey));

  void _loadPendingStockRefreshUuids() {
    final raw = accountStateBox.get(_pendingStockRefreshKey);
    if (raw == null || raw.isEmpty) {
      stockVerificationPendingUuids.value = const {};
      return;
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        final set = <String>{
          for (final item in decoded)
            if (item is String && item.trim().isNotEmpty) item.trim(),
        };
        stockVerificationPendingUuids.value = Set.unmodifiable(set);
        return;
      }
    } catch (e) {
      _dataLog.warning('Не удалось прочитать очередь сверки ЗИП: $e');
    }
    stockVerificationPendingUuids.value = const {};
  }

  Future<void> _persistPendingStockRefreshUuids(Set<String> uuids) async {
    final normalized = Set<String>.unmodifiable(uuids);
    if (normalized.isEmpty) {
      await accountStateBox.delete(_pendingStockRefreshKey);
    } else {
      await accountStateBox.put(
        _pendingStockRefreshKey,
        jsonEncode(normalized.toList()..sort()),
      );
    }
    stockVerificationPendingUuids.value = normalized;
  }

  /// Ставит позиции [uuids] в персистентную очередь серверной сверки (M2).
  Future<void> markSparePartStocksPendingVerification(
    Iterable<String> uuids, {
    required int generation,
  }) async {
    final cleaned = <String>{
      for (final uuid in uuids)
        if (uuid.trim().isNotEmpty) uuid.trim(),
    };
    if (cleaned.isEmpty) return;
    final markSeq = beginSparePartsRequest();
    await _commit(generation, 'Очередь сверки ЗИП', () async {
      final next = {...stockVerificationPendingUuids.value, ...cleaned};
      for (final uuid in cleaned) {
        _pendingStockMarkedSeq[uuid] = markSeq;
      }
      await _persistPendingStockRefreshUuids(next);
    });
  }

  /// Записывает свежую серверную позицию ЗИП в кэш под защитой [requestSeq]
  /// и снимает её с ожидания сверки (M2).
  Future<void> applyFreshSparePart(
    SparePart part, {
    required int generation,
    int? requestSeq,
  }) async {
    final seq = requestSeq ?? beginSparePartsRequest();
    await _commit(generation, 'Остаток ЗИП', () async {
      if (!_isSparePartNewerThan(part.uuid, seq)) {
        await sparePartBox.put(part.uuid, part);
        _sparePartSeqOf[part.uuid] = seq;
        final all = sparePartBox.values.toList()..sort(SparePart.compareByName);
        _spareParts = all;
        _rebuildSparePartIndex();
      }
      if (stockVerificationPendingUuids.value.contains(part.uuid) &&
          (_pendingStockMarkedSeq[part.uuid] ?? 0) <= seq) {
        final next = {...stockVerificationPendingUuids.value}
          ..remove(part.uuid);
        _pendingStockMarkedSeq.remove(part.uuid);
        await _persistPendingStockRefreshUuids(next);
      }
    });
  }

  /// Перечитывает с сервера позиции из [stockVerificationPendingUuids] через
  /// `GET /v1/company/spare_parts/{uuid}` (M2).
  ///
  /// Никогда не бросает исключений наружу и не возвращает подтверждённый
  /// осмотр в очередь: при сбое сети UUID остаются в `accountStateBox` и
  /// перечитываются после восстановления связи или на следующем `syncSpareParts`.
  Future<void> refreshPendingSparePartStocks({int? generation}) {
    final gen = generation ?? cacheGeneration;
    if (isStaleCacheGeneration(gen)) return Future.value();
    if (stockVerificationPendingUuids.value.isEmpty) return Future.value();
    final running = _stockRefreshInFlight;
    if (running != null && _stockRefreshInFlightGen == gen) {
      _stockRefreshAgain = true;
      return running;
    }
    _stockRefreshAgain = false;
    late final Future<void> future;
    future = _runRefreshPendingSparePartStocks(gen).whenComplete(() {
      if (identical(_stockRefreshInFlight, future)) {
        _stockRefreshInFlight = null;
        _stockRefreshInFlightGen = null;
      }
    });
    _stockRefreshInFlight = future;
    _stockRefreshInFlightGen = gen;
    return future;
  }

  Future<void> _runRefreshPendingSparePartStocks(int gen) async {
    do {
      _stockRefreshAgain = false;
      final pending = stockVerificationPendingUuids.value.toList();
      for (final uuid in pending) {
        if (isStaleCacheGeneration(gen)) return;
        if (!GlobalState.isAuthorized || API.isServerKnownUnreachable) {
          return;
        }
        final session = _accessSession;
        final reqSeq = beginSparePartsRequest();
        try {
          final fresh = await api.getSparePart(uuid);
          await applyFreshSparePart(
            fresh,
            generation: gen,
            requestSeq: reqSeq,
          );
        } on AuthExpiredException {
          _authExpiredFlag.raise(requestSession: session);
          return;
        } on AccessDeniedException {
          // Нет права на просмотр ЗИП — не долбим сервер до смены доступа.
          return;
        } on ServerFailureException catch (e) {
          if (e.statusCode == 404) {
            await _commit(gen, 'Удалённый ЗИП', () async {
              if (!_isSparePartNewerThan(uuid, reqSeq)) {
                await sparePartBox.delete(uuid);
                _sparePartSeqOf[uuid] = reqSeq;
                final all = sparePartBox.values.toList()
                  ..sort(SparePart.compareByName);
                _spareParts = all;
                _rebuildSparePartIndex();
              }
              if (stockVerificationPendingUuids.value.contains(uuid) &&
                  (_pendingStockMarkedSeq[uuid] ?? 0) <= reqSeq) {
                final next = {...stockVerificationPendingUuids.value}
                  ..remove(uuid);
                _pendingStockMarkedSeq.remove(uuid);
                await _persistPendingStockRefreshUuids(next);
              }
            });
            continue;
          }
          _dataLog.warning('Сбой сверки остатка ЗИП $uuid: $e');
          return;
        } catch (e) {
          _dataLog.warning('Сверка остатка ЗИП $uuid отложена: $e');
          return;
        }
      }
    } while (_stockRefreshAgain &&
        !isStaleCacheGeneration(gen) &&
        stockVerificationPendingUuids.value.isNotEmpty);
  }

  /// Ревизия кэша ремонтов — по той же причине и с той же механикой.
  ///
  /// Отдельно от [activeRepairsCount]: тот меняется, только когда меняется
  /// **число** ремонтов, а список обязан перерисовываться и когда у ремонта
  /// поменялся статус, комментарий или появилась неотправленная правка.
  ///
  /// Увеличивается в [_refreshActiveRepairsCount] — общей точке всех
  /// изменений кэша — и в мутаторах очереди правок, которые счётчик не
  /// трогают.
  final ValueNotifier<int> repairsRevision = ValueNotifier<int>(0);

  /// Активные ремонты (открытые и на рассмотрении), доступные обходчику.
  /// Закрытые здесь не лежат: их тянет с сервера сам экран, в офлайн-кэш
  /// они не попадают.
  List<Repair> get repairs => _repairs;

  /// Счётчик активных ремонтов для плитки на главной.
  ///
  /// Именно [ValueNotifier], а не геттер: [DataProvider] не реактивный, и
  /// обычное число обновлялось бы на экране только при случайной
  /// перерисовке — после создания ремонта цифра появлялась бы с задержкой.
  /// Тот же приём, что у счётчика непрочитанных в `NotificationsService`.
  final ValueNotifier<int> activeRepairsCount = ValueNotifier<int>(0);

  /// Сервер не принимает токен — «Сессия истекла».
  ///
  /// Поднимает его 401 на любой запрос текущей сессии ([handleAuthResponse];
  /// очереди отправки поднимают его и сами), снимает только новая сессия —
  /// вход или выход: поздний успешный ответ старого запроса не должен гасить
  /// свежий отказ ([raisesAuthExpired]). Синхронизация и очередь работают в фоне, вне экранов, поэтому
  /// сами показать диалог не могут — вместо этого флаг, а экраны и раздел
  /// «Сервис» его показывают. Данные при этом не трогаются: после повторного
  /// входа отправка продолжится с того же места.
  final ValueNotifier<bool> authExpired = ValueNotifier<bool>(false);

  /// [authExpired] для очередей: ставит и снимает флаг только ответ на
  /// запрос текущей сессии. Номер сессии очередь запоминает до запроса —
  /// иначе 401/403 на запрос, ушедший до выхода, поднял бы «Сессия истекла»
  /// после нового входа (см. [SessionGuardedFlag]).
  late final SessionGuardedFlag _authExpiredFlag =
      SessionGuardedFlag(authExpired, () => _accessSession);

  /// Сколько экранов-форм сейчас открыто ([HoldsSessionSignOut]). Пока
  /// больше нуля, выход по истёкшей сессии ждёт — введённое в форме не
  /// пропадёт (правило — [shouldSignOutExpiredSession]). Слушает `main.dart`.
  ///
  /// Меняется из `initState`/`dispose`, поэтому строить по нему виджеты
  /// нельзя: перестройка посреди сборки дерева уронит кадр.
  final ValueNotifier<int> sessionSignOutHolds = ValueNotifier<int>(0);

  /// Обходчика вывели на вход без его участия — сессия истекла или выдана
  /// другим сервером: экран входа покажет окно с причиной и подставит логин.
  /// Показал — сбрасывает; удачный вход тоже сбрасывает.
  SessionEndNotice? pendingSessionNotice;

  /// Сервер, выдавший вход пользователю [username] (`null` — не знаем:
  /// запись прошлой версии). См. `data/session_server.dart`.
  String? userServer(String username) => stringBox.get(userServerKey(username));

  /// Запомнить, что [username] вошёл на текущем сервере ([API.baseUrl]).
  Future<void> rememberUserServer(String username) =>
      stringBox.put(userServerKey(username), API.baseUrl);

  /// Сервер активной сессии (`auth_user`).
  String? get authUserServer => stringBox.get(authUserServerKey);

  /// Запомнить текущий сервер для активной сессии (`auth_user`).
  Future<void> rememberAuthUserServer() =>
      stringBox.put(authUserServerKey, API.baseUrl);

  /// Стереть отметку сервера активной сессии при выходе.
  Future<void> forgetAuthUserServer() => stringBox.delete(authUserServerKey);

  /// Вход [username] выдан текущим сервером — или неизвестно каким.
  bool isUserOfThisServer(String username) =>
      isSameServer(stored: userServer(username), current: API.baseUrl);

  /// Блокировки по тарифу на этом телефоне — по компании, чтобы офлайн-вход
  /// их не обходил (правило — [SubscriptionBlocks]). В `stringBox`,
  /// переживают перезапуск; кэш аккаунта ([clearCachedData]) их не трогает —
  /// это не данные справочников.
  late final SubscriptionBlocks subscriptionBlocks = SubscriptionBlocks(
    read: (key) => stringBox.get(key),
    write: (key, value) => stringBox.put(key, value),
    delete: (key) => stringBox.delete(key),
    keys: () => stringBox.keys.whereType<String>(),
  );

  /// Профиль доступа текущего обходчика: роль, права, направление,
  /// подразделения. `null` — не вошёл или профиль ещё ни разу не приходил
  /// (вход прошлой версией приложения, без сети с тех пор).
  ///
  /// [ValueNotifier] — по той же причине, что [activeRepairsCount]:
  /// [DataProvider] не реактивный, а права меняются во время работы.
  /// Значение ставят вход ([GlobalState.authUser]) и синхронизация
  /// ([DataProviderSync.syncAccessProfile]).
  late final ValueNotifier<AccessProfile?> accessProfile =
      ValueNotifier<AccessProfile?>(
    storedAccessProfile(userBox.get('auth_user')?.uuid),
  );

  /// Что доступно по роли текущего обходчика — для замков на экранах.
  /// Правило — [SectionAccess]. Объект дешёвый, собирается на каждый вызов:
  /// так он не отстаёт от профиля.
  SectionAccess get sectionAccess =>
      SectionAccess(profile: accessProfile.value);

  /// Профиль доступа пользователя [userUuid] из `stringBox`.
  ///
  /// Хранится под uuid, а не один на телефон: на одном устройстве работают
  /// несколько обходчиков, и офлайн-вход каждого сверяется со своим
  /// профилем. Кэш аккаунта ([clearCachedData]) профили не трогает — это не
  /// данные справочников, а то, что сервер сказал о доступе.
  AccessProfile? storedAccessProfile(String? userUuid) {
    if (userUuid == null || userUuid.isEmpty) return null;
    return AccessProfile.decode(stringBox.get('$_accessProfileKey$userUuid'));
  }

  Future<void> saveAccessProfile(String userUuid, AccessProfile profile) async {
    if (userUuid.isEmpty) return;
    await stringBox.put('$_accessProfileKey$userUuid', profile.encode());
  }

  static const String _accessProfileKey = 'access_profile:';

  /// Запомненная блокировка роли пользователя [userUuid] — код отказа
  /// сервера (`access_role_missing` и т. п.) или `null`.
  ///
  /// Два источника: профиль (`AccessProfile.blockCode`) и отдельная отметка
  /// [rememberAccessBlock]. Отметка нужна, когда профиля ещё нет — сразу
  /// после обновления приложения его нет ни у кого, и без неё отказ сервера
  /// нигде бы не запомнился: офлайн-вход снова пустил бы, стоило выключить
  /// сеть.
  String? storedAccessBlock(String? userUuid) {
    if (userUuid == null || userUuid.isEmpty) return null;
    return storedAccessProfile(userUuid)?.blockCode ??
        stringBox.get('$_accessBlockKey$userUuid');
  }

  Future<void> rememberAccessBlock(String userUuid, String code) async {
    if (userUuid.isEmpty) return;
    await stringBox.put('$_accessBlockKey$userUuid', code);
  }

  /// Сервер подтвердил доступ (онлайн-вход, профиль без блокировки) —
  /// отметка больше не действует.
  Future<void> clearAccessBlock(String userUuid) async {
    if (userUuid.isEmpty) return;
    await stringBox.delete('$_accessBlockKey$userUuid');
  }

  static const String _accessBlockKey = 'access_block:';

  /// Событие «доступ закрыт во время работы» — растёт на каждую новую
  /// блокировку сессии: тариф истёк, роль сняли или отключили. Слушает
  /// `main.dart`: выход и переход на экран входа.
  ///
  /// Счётчик, а не значение: значение «залипало» — заполненное однажды, оно
  /// больше не будило слушателей, и следующая блокировка проходила молча.
  final ValueNotifier<int> accessBlockEvents = ValueNotifier<int>(0);

  /// Событие «экран входа на месте — можно показывать причину». Растёт
  /// **после** перехода на экран входа, и слушает его открытый экран входа.
  ///
  /// Отдельно от [accessBlockEvents] намеренно: покажи экран окно сразу
  /// по блокировке, переход (`clearStackAndNavigate`), начатый позже —
  /// например, после долгой остановки push-сервиса, — закрыл бы окно вместе
  /// со стеком, а причина к тому времени уже сброшена.
  final ValueNotifier<int> accessNoticeEvents = ValueNotifier<int>(0);

  /// Причина, которую экран входа ещё не показал. Показал — сбрасывает;
  /// удачный вход тоже сбрасывает: к новой сессии она не относится.
  AccessBlockedException? pendingAccessNotice;

  /// Токен сессии, блокировку которой уже обработали: остальные 403 той же
  /// пачки (все запросы, летевшие в этот момент) — уже не новость.
  String? _blockedSessionToken;

  /// Сессия с токеном [token] всё ещё текущая и не заблокирована — её
  /// ответам можно верить при записи состояния доступа.
  bool _isLiveSession(String token, int session) => isLiveAccessSession(
        requestToken: token,
        currentToken: GlobalState.authUser?.JWTToken,
        blockedToken: _blockedSessionToken,
        requestSession: session,
        currentSession: _accessSession,
      );

  /// Номер сессии входа — см. [isLiveAccessSession]. Запрос состояния
  /// доступа запоминает его до отправки, а ответ записывается, только если
  /// за это время не было ни входа, ни выхода.
  int _accessSession = 0;

  /// Начинает новую сессию: ответы на запросы, начатые раньше, больше не
  /// записываются. Зовут сеттер `GlobalState.authUser` (любой вход и выход)
  /// и вход — ещё до того, как сохранит свежий профиль.
  void startAccessSession() => _accessSession++;

  /// Номер текущей сессии — для общего HTTP-клиента ([API.accessSession]):
  /// он запоминает номер при отправке и возвращает его с отказом или
  /// версией доступа.
  int get accessSession => _accessSession;

  static const String _myLocationsKey = 'my_location_uuids';

  /// Помещения подразделений обходчика — по ним отличается своё
  /// оборудование ([isOwnEquipment]). `null` — ещё не загружены (или роль
  /// видит все подразделения, и список не нужен). В `stringBox`, чтобы
  /// фильтр работал без сети; при смене аккаунта стирается.
  ///
  /// Разобранный набор держим в памяти: фильтр спрашивает его на каждую
  /// единицу оборудования, а разбирать JSON тысячи раз за кадр незачем.
  Set<String>? get myLocationUuids {
    if (_myLocationsLoaded) return _myLocations;
    _myLocationsLoaded = true;
    final raw = accountStateBox.get(_myLocationsKey);
    if (raw == null) return _myLocations = null;
    try {
      final data = jsonDecode(raw);
      return _myLocations =
          data is List ? {for (final item in data) '$item'} : null;
    } catch (_) {
      return _myLocations = null;
    }
  }

  Set<String>? _myLocations;
  bool _myLocationsLoaded = false;

  Future<void> saveMyLocationUuids(Iterable<String> uuids) async {
    _myLocations = uuids.toSet();
    _myLocationsLoaded = true;
    await accountStateBox.put(_myLocationsKey, jsonEncode(uuids.toList()));
    // Помещения поменяли, что считать своим оборудованием.
    inventoryRevision.value++;
  }

  /// Оборудование из подразделений обходчика (см. [isMyEquipment]).
  bool isOwnEquipment(InventoryRecord equipment) => isMyEquipment(
        equipment,
        profile: accessProfile.value,
        myLocationUuids: myLocationUuids,
      );

  /// Сервер умеет возврат результата на доработку — и, значит, запрос
  /// [loadReturnedTasks]. `null` — ещё не знаем (до первого `/user/me`),
  /// `false` — не умеет. Узнаём по ответу `/user/me` ([noteServerFeatures]),
  /// а не храним: сервер обновляют, и приложение увидит это сразу.
  bool? returnsSupported;

  /// Отмечает, что умеет сервер, по ответу `/user/me`. Блок `company`
  /// появился в той же версии бэкенда, что и возврат на доработку.
  /// Однажды распознанное «не умеет» (страница [loadReturnedTasks] пришла не
  /// из возвращённых) держится до перезапуска.
  void noteServerFeatures(User me) {
    if (returnsSupported == false) return;
    returnsSupported = me.companyFlags != null;
  }

  static const String _companyTimezoneKey = 'company_timezone';

  /// Часовой пояс компании из `/user/me`. В `stringBox`: нужен и без сети.
  /// `null` — не знаем: ещё не было синхронизации или сервер прошлой версии.
  String? get companyTimezone => accountStateBox.get(_companyTimezoneKey);

  Future<void> _saveCompanyTimezone(String? timezone) async {
    CompanyTime.configure(timezone);
    if (timezone == null) {
      await accountStateBox.delete(_companyTimezoneKey);
    } else {
      await accountStateBox.put(_companyTimezoneKey, timezone);
    }
  }

  /// Порядок ответов `/user/me` в [syncAccessProfile]: запоздалый ответ
  /// более раннего запроса не ложится поверх свежего.
  final _profileResponses = AccessResponseOrder();

  /// Сервер сообщил версию доступа (`X-Access-Version`) на ответе к запросу
  /// с токеном [requestToken], отправленному в сессии [requestSession].
  /// Зовётся из общего HTTP-клиента ([API.onAccessVersion]) на каждом ответе.
  ///
  /// Другая версия, чем у профиля, — администратор поменял роль, права,
  /// направление или подразделения. Сервер уже отвечает по-новому, а
  /// приложение держало бы старые замки и списки до фоновой синхронизации —
  /// перечитываем сразу ([refreshAccess]).
  ///
  /// Запоздавший ответ прошлой сессии (чужой токен или тот же, но до
  /// нового входа) и неизвестный профиль не трогаем: профиль прошлой версии
  /// приложения нальёт обычная синхронизация, а сравнивать без него не с
  /// чем.
  void handleAccessVersion(
    String accessVersion,
    String? requestToken,
    int requestSession,
  ) {
    final user = GlobalState.authUser;
    if (user == null || requestToken == null) return;
    if (requestToken != user.JWTToken) return;
    if (requestSession != _accessSession) return;
    final known = accessProfile.value?.accessVersion;
    if (known == null || known == accessVersion) return;
    refreshAccess();
  }

  /// Ответ с кодом [statusCode] на запрос с токеном [requestToken],
  /// отправленный в сессии [requestSession]. Зовётся из общего HTTP-клиента
  /// ([API.onAuthResponse]) на каждом ответе.
  ///
  /// 401 поднимает «Сессия истекла» — только у живой сессии (правило —
  /// [raisesAuthExpired]); снимает её новый вход. Так флаг видит и синхронизация,
  /// а не только очереди отправки: раньше при пустых очередях 401 на каждом
  /// запросе синхронизации оставался незамеченным.
  void handleAuthResponse(
    int statusCode,
    String? requestToken,
    int requestSession,
  ) {
    if (raisesAuthExpired(
      statusCode: statusCode,
      requestToken: requestToken,
      currentToken: GlobalState.authUser?.JWTToken,
      requestSession: requestSession,
      currentSession: _accessSession,
    )) {
      authExpired.value = true;
    }
  }

  /// Отложенное перечитывание доступа: на смену версии приходит не один ответ,
  /// а все запросы, летевшие в этот момент, и каждый сообщает о ней.
  Timer? _accessRefreshTimer;

  /// Доступ поменялся: перечитать профиль, затем справочники и задачи.
  ///
  /// Секунда тишины склеивает серию сигналов (заголовки пачки запросов, SSE
  /// `access_changed`) в один проход. Профиль — первым: по нему перерисуются
  /// замки и отфильтруются задачи, а отклонённое за «нет прав» вернётся в
  /// отправку ([DataProviderOutbox.retryNoRightsRejections]). Справочники —
  /// свежим проходом ([DataProviderSync.mainSyncFresh]): идущий начался ещё
  /// при старом доступе. Курсоры инкрементальных справочников сбросит сам
  /// сервер ответом `resync_required`.
  void refreshAccess() {
    // Область могла поменяться — ждущие задачи ППР прежнего состава не
    // показываем, пока ППР не перечитаны (`ppr_waiting.dart`).
    _pprAccessStale = true;
    _pprAccessEpoch++;
    _accessRefreshTimer?.cancel();
    _accessRefreshTimer = Timer(const Duration(seconds: 1), () async {
      if (!GlobalState.isAuthorized) return;
      await syncAccessProfile();
      await mainSyncFresh();
    });
  }

  /// Сервер закрыл доступ — истёк тариф, роль сняли или отключили — в ответ
  /// на запрос с токеном [requestToken], отправленный в сессии
  /// [requestSession]. Зовётся из общего HTTP-клиента ([API.onAccessBlocked])
  /// и из синхронизации профиля ([DataProviderSync.syncAccessProfile]).
  ///
  /// Реагируем, только если это запрос **текущей** сессии. Ответ на запрос,
  /// отправленный ещё прошлым обходчиком, может прийти уже после входа
  /// другого — и записал бы блокировку новому, и выкинул бы его. Токена для
  /// этого мало: у повторного входа он может совпасть с прежним (время в нём
  /// — до секунды), поэтому сверяем и номер сессии ([isLiveAccessSession]).
  /// Запросы без токена — это сам вход, его разбирает
  /// [DataProviderRemote.login].
  ///
  /// Блокировка запоминается, чтобы офлайн-вход её не обходил: тариф — на
  /// компанию ([SubscriptionBlocks]), роль — отметкой по uuid
  /// ([rememberAccessBlock]) и, если профиль уже есть, в нём самом
  /// ([AccessProfile.blockedBy]) — чтобы замки и профиль не расходились.
  ///
  /// Очереди при этом ничего не теряют: исключение — наследник
  /// [AuthExpiredException], записи остаются неотклонёнными и уйдут, когда
  /// доступ вернут и обходчик войдёт снова.
  void handleAccessBlocked(
    AccessBlockedException blocked,
    String? requestToken,
    int requestSession,
  ) {
    final user = GlobalState.authUser;
    if (user == null || requestToken == null) return;
    // Та же сессия, тот же токен, и эту блокировку ещё не обрабатывали.
    if (!_isLiveSession(requestToken, requestSession)) return;
    _blockedSessionToken = requestToken;
    if (blocked is SubscriptionBlockedException) {
      subscriptionBlocks.block(user.username, blocked.accessState);
    } else {
      rememberAccessBlock(user.uuid, blocked.code);
      final profile = storedAccessProfile(user.uuid);
      if (profile != null) {
        saveAccessProfile(user.uuid, profile.blockedBy(blocked.code));
      }
    }
    pendingAccessNotice = blocked;
    accessBlockEvents.value++;
  }

  /// Идёт синхронизация, запущенная кнопкой «Синхронизировать данные».
  ///
  /// Только ручная: фоновый проход раз в минуту обходчик не запускал, и
  /// крутящаяся иконка по нему выглядела бы как что-то незавершённое. Живёт
  /// здесь, а не в экране: главный экран может уйти из дерева и вернуться,
  /// пока синхронизация ещё идёт.
  final ValueNotifier<bool> manualSyncRunning = ValueNotifier<bool>(false);

  /// Идущая ручная синхронизация — см. [DataProviderSync.syncDataAndScans].
  /// Флаг [manualSyncRunning] ведёт она сама: поднимает на старте, опускает
  /// по окончании — только своего, текущего прохода.
  late final GenerationPass<SyncReport> _manualSync =
      GenerationPass<SyncReport>(
    onRunningChanged: (running) => manualSyncRunning.value = running,
  );

  /// Сколько осмотров сервер отклонил и повторять их сам никто не будет.
  ///
  /// [ValueNotifier] по той же причине, что и [activeRepairsCount]: очередь
  /// работает в фоне, экранам нужно узнать об отказе без своей перерисовки.
  final ValueNotifier<int> rejectedScansCount = ValueNotifier<int>(0);

  /// Отклонённые осмотры — для полосы на главной и диалога с причинами.
  List<Scan> get rejectedScans =>
      scanBox.values.where((scan) => scan.isRejected && isMine(scan)).toList();

  void refreshRejectedScansCount() {
    rejectedScansCount.value = rejectedScans.length;
  }

  /// Сколько записей наработки сервер отклонил.
  ///
  /// Отдельно от [rejectedScansCount], хотя показываются они рядом: разбор у
  /// них разный. У осмотра есть экран разрешения конфликта — там правят
  /// расход ЗИП; наработка же это одно число, и сделать с ней можно только
  /// два: повторить (если администратор поправил на сервере) или выбросить.
  final ValueNotifier<int> rejectedUsageCount = ValueNotifier<int>(0);

  /// Отклонённая наработка — для полосы на главной и списка причин.
  List<UsageUpdate> get rejectedUsage => scanUsageBox.values
      .where((usage) => usage.isRejected && isMine(usage))
      .toList();

  void refreshRejectedUsageCount() {
    rejectedUsageCount.value = rejectedUsage.length;
  }

  /// Сколько заявок «Проблема» сервер отклонил
  /// ([PeriodicTaskRequest.rejectedReason]). Фон их не повторяет — без полосы
  /// на главной обходчик не узнал бы, что задача для администратора не
  /// создалась.
  final ValueNotifier<int> rejectedProblemReportsCount = ValueNotifier<int>(0);

  /// Ревизия списка отклонённых заявок: растёт при любом изменении (включая
  /// подтверждение доставки связанного осмотра при том же числе заявок), чтобы
  /// открытый экран ошибок отправки сразу обновил подсказку.
  final ValueNotifier<int> rejectedProblemReportsRevision =
      ValueNotifier<int>(0);

  /// Отклонённые заявки — для полосы на главной и листа с причинами.
  List<PeriodicTaskRequest> get rejectedProblemReports => periodicTaskBox.values
      .where((task) => task.isRejected && isMine(task))
      .toList();

  void refreshRejectedProblemReportsCount() {
    rejectedProblemReportsCount.value = rejectedProblemReports.length;
    rejectedProblemReportsRevision.value++;
  }

  /// Сколько черновиков и правок ремонтов сервер отклонил (включая отклонённые
  /// сервером снимки [photoErrors]). Фон их не повторяет — обходчик разбирает
  /// их через единый экран «Не отправлено» или карточку ремонта.
  final ValueNotifier<int> rejectedRepairsCount = ValueNotifier<int>(0);

  /// Отклонённые черновики ремонтов текущего пользователя.
  List<PendingRepair> get rejectedRepairDrafts => pendingRepairs
      .where((draft) => draft.isRejected || draft.photoErrors.isNotEmpty)
      .toList();

  /// Отклонённые правки ремонтов текущего пользователя.
  List<PendingRepairUpdate> get rejectedRepairUpdates => myPendingRepairUpdates
      .where((update) => update.isRejected || update.photoErrors.isNotEmpty)
      .toList();

  void refreshRejectedRepairsCount() {
    if (!_isBoxOpenSafe(pendingRepairBox) ||
        !_isBoxOpenSafe(pendingRepairUpdateBox)) {
      return;
    }
    rejectedRepairsCount.value =
        rejectedRepairDrafts.length + rejectedRepairUpdates.length;
  }

  /// Повторить одну отклонённую заявку — с листа разбора. Снимает пометку,
  /// заявку берёт следующий проход очереди; откажет сервер снова — пометка
  /// вернётся.
  Future<void> retryRejectedProblemReport(String key) async {
    final task = periodicTaskBox.get(key);
    if (task == null || !task.isRejected || !isMine(task)) return;
    API.retryConnectionNow();
    _periodicTaskFailureState.remove(key);
    final pending = periodicTaskPendingBox.get(key);
    if (pending != null && isMine(pending)) {
      await periodicTaskPendingBox.delete(key);
      await stringBox.delete('periodic_task_pending_$key');
    }
    await periodicTaskBox.put(key, task.withRejection(null));
    refreshRejectedProblemReportsCount();
    wakeOutboxLoop();
  }

  /// Заявку, отклонённую по компоненту (отключили, удалили), — на всё
  /// оборудование (решение 02.12.2026, вариант А). Ключ события новый: тело
  /// другое ([PeriodicTaskRequest.withoutComponent]). Ключ бокса прежний —
  /// компонент в него не входит.
  Future<void> recreateProblemReportWithoutComponent(String key) async {
    final task = periodicTaskBox.get(key);
    if (task == null ||
        !task.isRejected ||
        task.componentUuid == null ||
        !isMine(task)) {
      return;
    }
    API.retryConnectionNow();
    _periodicTaskFailureState.remove(key);
    final pending = periodicTaskPendingBox.get(key);
    if (pending != null && isMine(pending)) {
      await periodicTaskPendingBox.delete(key);
      await stringBox.delete('periodic_task_pending_$key');
    }
    await periodicTaskBox.put(key, task.withoutComponent(Scan.newEventId()));
    refreshRejectedProblemReportsCount();
    wakeOutboxLoop();
  }

  /// Выбрасывает отклонённую заявку. Осмотр «Другое» с тем же комментарием
  /// и фото уже на сервере — пропадает только отдельная задача «Проблема».
  Future<void> deleteRejectedProblemReport(String key) async {
    final task = periodicTaskBox.get(key);
    if (task != null && !isMine(task)) return;
    _periodicTaskFailureState.remove(key);
    // Сначала убираем копию из pending и её таймстамп, и только затем
    // отклонённую запись из основного бокса: обрыв между шагами не вернёт
    // копию без отказа в активную очередь при холодном старте.
    final pending = periodicTaskPendingBox.get(key);
    if (pending != null && isMine(pending)) {
      await periodicTaskPendingBox.delete(key);
      await stringBox.delete('periodic_task_pending_$key');
    }
    await periodicTaskBox.delete(key);
    refreshRejectedProblemReportsCount();
  }

  /// Снимает пометку об отказе — обходчик решил повторить отправку.
  ///
  /// Осмысленно после того, как причина устранена на сервере: параметр
  /// вернули, права выдали, показание поправили. Если нет — сервер откажет
  /// тем же текстом, и пометка вернётся.
  Future<void> retryRejectedUsage(String key) async {
    final usage = scanUsageBox.get(key);
    if (usage == null || !usage.isRejected || !isMine(usage)) return;
    API.retryConnectionNow();
    _usageFailureState.remove(key);
    usage.lastError = null;
    await scanUsageBox.put(key, usage);
    refreshRejectedUsageCount();
    wakeOutboxLoop();
  }

  /// Выбрасывает отклонённую наработку.
  ///
  /// Осмотр задачи ТО по этому оборудованию отклонённую наработку уже не
  /// ждёт, так что удаление ничего не разблокирует — оно просто убирает с
  /// главной то, с чем обходчик ничего сделать не может. Показание он снимет
  /// заново при следующем сканировании.
  ///
  /// Осмотр «только наработка» ([Scan.usageKeys]) удаляется вместе с ней: он
  /// существует только ради этих показаний, и отправленный без них сообщил
  /// бы в истории значение, которое сервер отклонил.
  ///
  /// Выполняется под `_scanQueueLock` с проверкой владельца (`stamp`) и
  /// очисткой таймстампов/отметок задач, чтобы не удалить чужую запись и не
  /// оставить осиротевшие отметки «закрыл я».
  Future<void> deleteRejectedUsage(String key) {
    final stamp = queueStamp();
    final scope = activeAccountScope;
    return _scanQueueLock.run(() async {
      final usage = scanUsageBox.get(key);
      if (usage == null || !_ownedBy(usage, stamp)) return;
      _usageFailureState.remove(key);
      // Сначала осмотры, потом наработка — порядок и есть защита. Берём
      // только свои осмотры: чужие не трогаем.
      final linked = [
        for (final scan in inspectionsWaitingForUsage(key))
          if (_ownedBy(scan, stamp)) scan,
      ];
      final linkedKeys = {for (final scan in linked) scan.key()};
      final freedTasks = <String>[];
      final taskUuids = {
        for (final scan in linked)
          if ((scan.taskUuid ?? '').isNotEmpty) scan.taskUuid!,
      };
      for (final taskUuid in taskUuids) {
        final otherOwn = [scanBox, scanPendingBox].any(
          (box) => box.toMap().entries.any(
                (entry) =>
                    !linkedKeys.contains(entry.key.toString()) &&
                    entry.value.taskUuid == taskUuid &&
                    _ownedBy(entry.value, stamp),
              ),
        );
        if (!otherOwn) freedTasks.add(taskUuid);
      }
      if (freedTasks.isNotEmpty) {
        await _recordMarkReleases(freedTasks, scope, stamp.owner);
      }
      for (final scan in linked) {
        final scanKey = scan.key();
        final pendingCopy = scanPendingBox.get(scanKey);
        if (pendingCopy != null && _ownedBy(pendingCopy, stamp)) {
          await scanPendingBox.delete(scanKey);
          await stringBox.delete('scan_pending_$scanKey');
        }
        await clearScanOutcomeUncertain(scanKey);
        await scanBox.delete(scanKey);
        _scanFailureState.remove(scanKey);
      }
      if (taskUuids.isNotEmpty) {
        await _dropLegacyMaintenanceMarks(taskUuids);
      }
      final pendingUsage = scanUsagePendingBox.get(key);
      if (pendingUsage != null && _ownedBy(pendingUsage, stamp)) {
        await scanUsagePendingBox.delete(key);
      }
      await scanUsageBox.delete(key);
      if (freedTasks.isNotEmpty) {
        await applyPendingMarkReleases();
      }
      if (linked.isNotEmpty) {
        refreshRejectedScansCount();
        invalidateScanTaskCache();
      }
      refreshRejectedUsageCount();
    });
  }

  /// Осмотры, которые ждут наработку [usageKey], — см. [Scan.usageKeys].
  List<Scan> inspectionsWaitingForUsage(String usageKey) => [
        for (final scan in [...scanBox.values, ...scanPendingBox.values])
          if (scan.usageKeys?.contains(usageKey) ?? false) scan,
      ];

  /// Пересчитывает плашки и счётчики очередей — после входа и выхода: они
  /// считают только записи вошедшего обходчика ([isMine]), а сами очереди
  /// при смене аккаунта не меняются, и без пересчёта под B висели бы цифры A.
  /// Единый реактивный источник всех счётчиков очередей для нижней строки
  /// статуса и экрана «Сервис → Информация» (A6).
  final ValueNotifier<QueueIndicatorsSnapshot> queueIndicators =
      ValueNotifier<QueueIndicatorsSnapshot>(const QueueIndicatorsSnapshot());

  final List<StreamSubscription<BoxEvent>> _queueWatchers = [];

  static bool _isBoxOpenSafe(BoxBase<dynamic> box) {
    try {
      return box.isOpen;
    } on NoSuchMethodError {
      return true;
    }
  }

  void _watchQueueBoxes() {
    final boxes = <BoxBase<dynamic>>[
      userBox,
      scanBox,
      scanPendingBox,
      scanUsageBox,
      scanUsagePendingBox,
      periodicTaskBox,
      periodicTaskPendingBox,
      pendingRepairBox,
      pendingRepairUpdateBox,
    ];
    for (final box in boxes) {
      if (!_isBoxOpenSafe(box)) continue;
      try {
        _queueWatchers.add(box.watch().listen((_) {
          refreshQueueIndicators();
          if (box == pendingRepairBox || box == pendingRepairUpdateBox) {
            refreshRejectedRepairsCount();
          }
        }));
      } on NoSuchMethodError {
        // Тестовая заглушка Box без реализации watch().
      }
    }
    if (_isBoxOpenSafe(stringBox)) {
      try {
        _queueWatchers.add(stringBox.watch().listen((event) {
          final key = event.key;
          if (key is String &&
              key.startsWith(inspectionSubmissionBundlePrefix)) {
            refreshQueueIndicators();
          }
        }));
      } on NoSuchMethodError {
        // Тестовая заглушка Box без реализации watch().
      }
    }
  }

  /// Актуальный снимок счётчиков очередей текущего вошедшего пользователя.
  QueueIndicatorsSnapshot computeQueueIndicatorsSnapshot() {
    if (!_isBoxOpenSafe(userBox) ||
        !_isBoxOpenSafe(scanBox) ||
        !_isBoxOpenSafe(scanPendingBox) ||
        !_isBoxOpenSafe(scanUsageBox) ||
        !_isBoxOpenSafe(scanUsagePendingBox) ||
        !_isBoxOpenSafe(periodicTaskBox) ||
        !_isBoxOpenSafe(periodicTaskPendingBox) ||
        !_isBoxOpenSafe(pendingRepairBox) ||
        !_isBoxOpenSafe(pendingRepairUpdateBox)) {
      return queueIndicators.value;
    }
    final stagedScans = _isBoxOpenSafe(stringBox) ? myStagedScansCount : 0;
    final drafts = pendingRepairs;
    final edits = myPendingRepairUpdates;
    final rejectedReports = rejectedProblemReports.length;
    final pendingReports = myQueuedProblemReportsCount - rejectedReports;
    return QueueIndicatorsSnapshot(
      scansTotal: myQueuedScansCount + stagedScans,
      scansInFlight: myInFlightScansCount,
      scansRejected: rejectedScans.length,
      usageTotal: myQueuedUsageCount,
      usageInFlight: myInFlightUsageCount,
      usageRejected: rejectedUsage.length,
      repairsTotal: drafts.length,
      repairsRejected: drafts
          .where((d) => d.isRejected || d.photoErrors.isNotEmpty)
          .length,
      repairEditsTotal: edits.length,
      repairEditsRejected: edits
          .where((e) => e.isRejected || e.photoErrors.isNotEmpty)
          .length,
      problemReportsPending: pendingReports < 0 ? 0 : pendingReports,
      problemReportsRejected: rejectedReports,
    );
  }

  /// Пересчитывает [queueIndicators] из живых боксов и оповещает подписчиков.
  void refreshQueueIndicators() {
    queueIndicators.value = computeQueueIndicatorsSnapshot();
  }

  void refreshQueueCounters() {
    refreshRejectedScansCount();
    refreshRejectedUsageCount();
    refreshRejectedProblemReportsCount();
    refreshRejectedRepairsCount();
    refreshUnownedLegacyQueueCount();
    invalidateScanTaskCache();
    _refreshActiveRepairsCount();
    refreshQueueIndicators();
  }

  void _refreshActiveRepairsCount() {
    // Черновики тоже активные ремонты — просто ещё не доехавшие. Не считать их
    // значило бы: обходчик создал ремонт в цеху, вернулся в меню, а счётчик
    // прежний, будто ничего не произошло.
    //
    // Но черновик, у которого уже есть `serverUuid`, — это тот же самый
    // ремонт, что лежит в кэше: очередь создала его на сервере и остановилась
    // на снимках или финальной правке. Складывать оба значило показывать на
    // плитке на единицу больше, чем ремонтов на самом деле.
    final active = _repairs.where((r) => r.isActive).toList();
    final known = {for (final repair in active) repair.uuid};
    // Запланированный черновик, как и запланированный ремонт, в счёт не идёт:
    // работы по нему ещё нет.
    final now = DateTime.now();
    final drafts = pendingRepairBox.values.where((draft) {
      if (!isMine(draft)) return false;
      if (isSupersededDraft(draft)) return false;
      if (draft.isScheduledAt(now)) return false;
      final uuid = draft.serverUuid;
      return uuid == null || !known.contains(uuid);
    }).length;
    activeRepairsCount.value = active.length + drafts;
    // Число могло и не измениться — например, администратор поменял ремонту
    // статус или обходчик правил комментарий. Список ремонтов всё равно обязан
    // перерисоваться, поэтому ревизию двигаем безусловно.
    repairsRevision.value++;
  }

  static const String _supersededDraftsKey = 'superseded_repair_drafts';

  void _loadSupersededDraftIds() {
    final raw = stringBox.get(_supersededDraftsKey);
    if (raw == null || raw.isEmpty) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        _draftSwap.loadSupersededIds(decoded.whereType<String>());
      }
    } catch (e) {
      _dataLog.warning('Не удалось прочитать список заменённых черновиков: $e');
    }
  }

  Future<bool> _persistSupersededDraftIds(Set<String> ids) async {
    try {
      if (ids.isEmpty) {
        await stringBox.delete(_supersededDraftsKey);
      } else {
        await stringBox.put(_supersededDraftsKey, jsonEncode(ids.toList()));
      }
      return true;
    } catch (e) {
      _dataLog.warning(
        'Не удалось сохранить список заменённых черновиков: $e',
      );
      return false;
    }
  }

  /// `localId` черновиков, чьи правки или фото уже перенесены в
  /// `pendingRepairUpdateBox` (устойчивая отметка переноса).
  Set<String> _handedOffDraftIds() => {
        for (final update in pendingRepairUpdateBox.values)
          if ((update.sourceDraftLocalId ?? '').isNotEmpty)
            update.sourceDraftLocalId!,
      };

  /// Исходный черновик уже заменён версией «на всё оборудование» или перенесён
  /// в очередь правок (`pendingRepairUpdateBox`): в боксе лежит его замена,
  /// правка с `sourceDraftLocalId` либо устойчивая отметка в `stringBox`.
  bool isSupersededDraft(PendingRepair draft) => _draftSwap.isSupersededDraft(
        draft,
        pendingRepairBox.containsKey,
        handedOffDraftIds: _handedOffDraftIds(),
      );

  /// Долечивает оборванные замены «на всё оборудование» и переносы в очередь
  /// правок до показа списка черновиков.
  Future<void> recoverInterruptedDraftSwaps() async {
    final removed = await _draftSwap.recoverInterruptedSwaps(
      snapshot: () => pendingRepairBox.values.toList(),
      containsKey: pendingRepairBox.containsKey,
      delete: pendingRepairBox.delete,
      handedOffDraftIds: _handedOffDraftIds,
      persistSuperseded: _persistSupersededDraftIds,
      onDeleteError: (localId, error) => _dataLog.warning(
        'Не удалось удалить остаток заменённого черновика $localId: $error',
      ),
    );
    if (removed > 0) {
      _refreshActiveRepairsCount();
    }
  }

  /// Серверный UUID ремонта, в который недавно превратился отправленный
  /// черновик [localId] (если он уже удалён из `pendingRepairBox`).
  String? completedDraftServerUuid(String localId) =>
      _draftSwap.completedDraftFor(localId)?.serverUuid;

  /// Помечает [localId] как черновик с идущим прямым `POST` с экрана создания,
  /// чтобы фоновая очередь не отправляла его параллельно.
  void beginDirectRepairSubmit(String localId) =>
      _draftSwap.beginDirectSubmit(localId);

  /// Снимает пометку прямого `POST` для [localId]. Список ремонтов
  /// перерисовывается: черновик снова можно открыть, либо он уже стал
  /// ремонтом.
  void endDirectRepairSubmit(String localId) {
    _draftSwap.endDirectSubmit(localId);
    repairsRevision.value++;
  }

  /// Идёт ли прямо сейчас прямой `POST` для черновика [localId].
  bool isDirectRepairSubmitting(String localId) =>
      _draftSwap.isDirectSubmitting(localId);

  /// Завершится вместе с прямым `POST` черновика [localId]; `null` — его
  /// сейчас нет.
  Future<void>? directRepairSubmitDone(String localId) =>
      _draftSwap.directSubmitDone(localId);

  /// Черновики ремонтов, ждущие отправки. Порядок — от новых к старым, как в
  /// списке ремонтов.
  List<PendingRepair> get pendingRepairs {
    final drafts = pendingRepairBox.values
        .where((draft) => isMine(draft) && !isSupersededDraft(draft))
        .toList();
    drafts.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return drafts;
  }

  /// В очереди есть черновик ремонта, который держит оборудование [uuid] «В
  /// ремонте»: сервер о нём ещё не знает, но оборудование уже занято.
  ///
  /// Запланированный черновик, чьё время не наступило, — не держит: и на
  /// сервере такой ремонт оборудование не трогает до даты начала.
  bool hasHoldingRepairDraft(String uuid) {
    final now = DateTime.now();
    return pendingRepairBox.values.any(
      (draft) =>
          draft.equipmentUuid == uuid &&
          isMine(draft) &&
          !isSupersededDraft(draft) &&
          !draft.isScheduledAt(now),
    );
  }

  /// Оборудование [uuid] уже «В ремонте» — по любому ремонту.
  ///
  /// Источников несколько, любого достаточно: серверный признак
  /// `has_open_repair` и состояние в справочнике — они видят и чужие
  /// ремонты; активный ремонт в кэше и черновик в очереди — работают, когда
  /// справочник отстал или сервер о ремонте ещё не знает. Запланированные
  /// не считаются: до даты начала оборудование они не трогают.
  bool isEquipmentHeldByRepair(String uuid) {
    for (final item in _inventoryRecords) {
      if (item.uuid != uuid) continue;
      if (item.hasOpenRepair || item.state == 'in_repair') return true;
      break;
    }
    return _repairs.any(
          (repair) => repair.equipmentUuid == uuid && repair.isActive,
        ) ||
        hasHoldingRepairDraft(uuid);
  }

  Future<void> _putPendingRepair(PendingRepair draft) async {
    draft.ownerUuid ??= _currentUserUuid;
    draft.ownerServer ??= API.baseUrl;
    await pendingRepairBox.put(draft.localId, draft);
    _refreshActiveRepairsCount();
  }

  /// Кладёт черновик в очередь. Ключ бокса — `localId`, он же
  /// `Idempotency-Key`: повторная запись того же черновика перезаписывает
  /// запись, а не плодит вторую.
  ///
  /// Владелец и сервер фиксируются синхронно **до** ожидания замка: если
  /// обходчик закроет форму и выйдет, пока запись ждёт замок, черновик не
  /// сохранится «ничьим» и не достанется следующему пользователю.
  Future<void> addPendingRepair(PendingRepair draft) {
    draft.ownerUuid ??= _currentUserUuid;
    draft.ownerServer ??= API.baseUrl;
    return _draftSwap.runExclusive(() async {
      if (isSupersededDraft(draft)) return;
      await _putPendingRepair(draft);
    });
  }

  /// Атомарно обновляет существующий черновик [localId] под общим замком,
  /// проверяя, что он ещё лежит в боксе и не заменён версией «на всё
  /// оборудование». Возвращает `false`, если черновик уже уехал, удалён или
  /// заменён.
  Future<bool> updatePendingRepair(
    String localId,
    PendingRepair Function(PendingRepair current) transform,
  ) {
    final ownerUuid = _currentUserUuid;
    final ownerServer = API.baseUrl;
    return _draftSwap.runExclusive(() async {
      final current = pendingRepairBox.get(localId);
      if (current == null || isSupersededDraft(current)) return false;
      final updated = transform(current);
      updated.ownerUuid ??= current.ownerUuid ?? ownerUuid;
      updated.ownerServer ??= current.ownerServer ?? ownerServer;
      await _putPendingRepair(updated);
      return true;
    });
  }

  /// Атомарно сохраняет правку формы черновика [localId] под общим замком.
  ///
  /// Если черновик был заменён версией «на всё оборудование», обновляет замену.
  /// Если фоновая отправка успела завершить черновик и создать серверный ремонт
  /// непосредственно перед нажатием «Сохранить» / «Отправить», введённые
  /// комментарий, расход и флаг отправки не теряются, а переносятся в очередь
  /// правок (`PendingRepairUpdate`) созданного серверного ремонта.
  Future<DraftSaveResult> saveDraftOrQueueServerUpdate({
    required String localId,
    required String comment,
    required List<RepairConsumption> consumptions,
    required bool submitForReview,
  }) {
    final ownerUuid = _currentUserUuid;
    final ownerServer = API.baseUrl;
    return _draftSwap.runExclusive(() async {
      var target = pendingRepairBox.get(localId);
      if (target == null || isSupersededDraft(target)) {
        target = pendingRepairBox.get(
              PendingRepair.withoutComponentId(localId),
            ) ??
            pendingRepairBox.get(
              PendingRepair.withoutNormId(localId),
            );
      }
      if (target != null) {
        var updated = target.copyWith(
          comment: comment,
          consumptions: List<RepairConsumption>.from(consumptions),
          submitForReview: submitForReview ? true : target.submitForReview,
        );
        if (updated.kind != RepairConflictKind.photosRejected) {
          updated = updated.clearRejection(clearPhotoErrors: false);
        }
        updated.ownerUuid ??= target.ownerUuid ?? ownerUuid;
        updated.ownerServer ??= target.ownerServer ?? ownerServer;
        await _putPendingRepair(updated);
        return DraftSaveResult(
          outcome: DraftSaveOutcome.savedToDraft,
          draftLocalId: updated.localId,
        );
      }

      final completed = _draftSwap.completedDraftFor(localId);
      if (completed != null &&
          isQueueOwner(
            completed.ownerUuid,
            ownerUuid,
            ownerServer: completed.ownerServer,
            currentServer: ownerServer,
          )) {
        await _upsertPendingUpdateForCompletedDraft(
          completed: completed,
          ownerUuid: completed.ownerUuid ?? ownerUuid,
          ownerServer: completed.ownerServer ?? ownerServer,
          comment: comment,
          consumptions: consumptions,
          submitForReview: submitForReview,
          photosOnly: false,
          sourceDraftLocalId: localId,
          // Основа для If-Match неизвестна на момент переноса — защищаем
          // серверные изменения администратора от тихой перезаписи.
          defaultBaseEtag: unknownBaseEtag,
        );
        return DraftSaveResult(
          outcome: DraftSaveOutcome.queuedForServerRepair,
          serverUuid: completed.serverUuid,
        );
      }

      return const DraftSaveResult(outcome: DraftSaveOutcome.draftRemoved);
    });
  }

  /// Ищет запись правки ремонта [repairUuid], принадлежащую строго владельцу
  /// [ownerUuid] на сервере [ownerServer] — без обращения к текущему
  /// авторизованному пользователю (защита от смешения очередей после смены
  /// аккаунта).
  PendingRepairUpdate? _findUpdateForOwner(
    String repairUuid, {
    required String? ownerUuid,
    required String? ownerServer,
  }) {
    final exactKey = pendingRepairUpdateKey(repairUuid, ownerUuid, ownerServer);
    final exact = pendingRepairUpdateBox.get(exactKey);
    if (exact != null &&
        isQueueOwner(
          exact.ownerUuid,
          ownerUuid,
          ownerServer: exact.ownerServer,
          currentServer: ownerServer,
        )) {
      return exact;
    }
    for (final legacyKey in {
      if (ownerUuid != null && ownerUuid.isNotEmpty)
        pendingRepairUpdateKey(repairUuid, ownerUuid),
      repairUuid,
    }) {
      if (legacyKey == exactKey) continue;
      final candidate = pendingRepairUpdateBox.get(legacyKey);
      if (candidate != null &&
          isQueueOwner(
            candidate.ownerUuid,
            ownerUuid,
            ownerServer: candidate.ownerServer,
            currentServer: ownerServer,
          )) {
        return candidate;
      }
    }
    return null;
  }

  Future<String> _upsertPendingUpdateForCompletedDraft({
    required CompletedDraftInfo completed,
    required String? ownerUuid,
    required String? ownerServer,
    String? comment,
    List<RepairConsumption>? consumptions,
    bool? submitForReview,
    List<String> addPhotoPaths = const [],
    Map<String, String> addPhotoErrors = const {},
    required bool photosOnly,
    bool rejectIfNotOpen = false,
    String? sourceDraftLocalId,
    String? defaultBaseEtag,
    bool allowServerCacheLookup = true,
  }) async {
    final existing = _findUpdateForOwner(
      completed.serverUuid,
      ownerUuid: ownerUuid,
      ownerServer: ownerServer,
    );
    final serverRepair =
        allowServerCacheLookup ? repairBox.get(completed.serverUuid) : null;
    final currentStatus = serverRepair?.status ?? completed.status;
    final notOpen = currentStatus == RepairStatuses.underReview ||
        currentStatus == RepairStatuses.closed;

    final mergedPhotos = [
      ...?existing?.photoPaths,
      for (final path in addPhotoPaths)
        if (!(existing?.photoPaths.contains(path) ?? false)) path,
    ];
    final mergedPhotoErrors = <String, String>{
      ...?existing?.photoErrors,
      for (final entry in addPhotoErrors.entries)
        if (mergedPhotos.contains(entry.key)) entry.key: entry.value,
    };

    PendingRepairUpdate nextUpdate;
    if (existing != null) {
      if (photosOnly) {
        nextUpdate = existing.copyWith(
          photoPaths: mergedPhotos,
          photoErrors: mergedPhotoErrors,
          sourceDraftLocalId: sourceDraftLocalId,
        );
      } else {
        nextUpdate = existing.copyWith(
          comment: comment ?? existing.comment,
          consumptions: consumptions != null
              ? List<RepairConsumption>.from(consumptions)
              : existing.consumptions,
          submitForReview: submitForReview ?? existing.submitForReview,
          photoPaths: mergedPhotos,
          photoErrors: mergedPhotoErrors,
          photosOnly: false,
          sourceDraftLocalId: sourceDraftLocalId,
        );
        if (nextUpdate.kind != RepairConflictKind.photosRejected) {
          nextUpdate = nextUpdate.clearRejection(clearPhotoErrors: false);
        }
        if (nextUpdate.baseEtag == null && defaultBaseEtag != null) {
          nextUpdate = nextUpdate.withBase(etag: defaultBaseEtag, state: null);
        }
      }
    } else {
      nextUpdate = PendingRepairUpdate(
        repairUuid: completed.serverUuid,
        repairId: serverRepair?.id ?? completed.repairId,
        equipmentName: serverRepair?.equipmentName ?? completed.equipmentName,
        baseStatus: currentStatus,
        createdAt: DateTime.now(),
        comment: comment ?? serverRepair?.comment ?? completed.comment,
        consumptions: List<RepairConsumption>.from(
          consumptions ??
              serverRepair?.actualConsumptions ??
              completed.consumptions,
        ),
        submitForReview: submitForReview ?? false,
        photoPaths: mergedPhotos,
        ownerUuid: ownerUuid,
        ownerServer: ownerServer,
        baseEtag: photosOnly ? null : defaultBaseEtag,
        photosOnly: photosOnly,
        sourceDraftLocalId: sourceDraftLocalId,
        photoErrors: mergedPhotoErrors,
      );
    }

    if (rejectIfNotOpen && notOpen && !nextUpdate.isRejected) {
      final isPhotosOnly = nextUpdate.photosOnly;
      nextUpdate = nextUpdate.markRejected(
        reason: isPhotosOnly && currentStatus == RepairStatuses.underReview
            ? RepairCardStrings.photosAfterSubmit
            : repairNotOpenMessage(currentStatus),
        serverStatus: currentStatus,
        conflictKind: isPhotosOnly
            ? RepairConflictKind.photosRejected.code
            : currentStatus == RepairStatuses.closed
                ? RepairConflictKind.repairClosed.code
                : RepairConflictKind.other.code,
      );
    }

    nextUpdate.ownerUuid ??= ownerUuid;
    nextUpdate.ownerServer ??= ownerServer;
    final updateKey = updateKeyOf(nextUpdate);
    if (existing != null) {
      final existingKey = updateKeyOf(existing);
      if (existingKey != updateKey) {
        await pendingRepairUpdateBox.delete(existingKey);
      }
    }
    await pendingRepairUpdateBox.put(updateKey, nextUpdate);
    repairsRevision.value++;
    return updateKey;
  }

  /// Атомарно прикрепляет локальный снимок [photoPath] к черновику [localId].
  ///
  /// Если исходный черновик уже заменён (даже если сам исходник уже удалён),
  /// находит его замену по детерминированному ключу. Если фоновая отправка
  /// успела создать ремонт и удалить черновик, пока камера или диск
  /// обрабатывали кадр, снимок не теряется, а переходит в `photosOnly`-запись
  /// очереди правок созданного серверного ремонта (без `PATCH` полей).
  Future<DraftPhotoAttachResult> attachPhotoToPendingRepair(
    String localId,
    String photoPath,
  ) async {
    final ownerUuid = _currentUserUuid;
    final ownerServer = API.baseUrl;
    final result = await _draftSwap.runExclusive(() async {
      var target = pendingRepairBox.get(localId);
      if (target == null || isSupersededDraft(target)) {
        target = pendingRepairBox.get(
              PendingRepair.withoutComponentId(localId),
            ) ??
            pendingRepairBox.get(
              PendingRepair.withoutNormId(localId),
            );
      }
      if (target != null) {
        final updated = target.photoPaths.contains(photoPath)
            ? target
            : target.copyWith(photoPaths: [...target.photoPaths, photoPath]);
        updated.ownerUuid ??= target.ownerUuid ?? ownerUuid;
        updated.ownerServer ??= target.ownerServer ?? ownerServer;
        await _putPendingRepair(updated);
        return DraftPhotoAttachResult(
          outcome: DraftPhotoAttachOutcome.attachedToDraft,
          draftLocalId: updated.localId,
          serverUuid: updated.serverUuid,
        );
      }

      final completed = _draftSwap.completedDraftFor(localId);
      if (completed != null &&
          isQueueOwner(
            completed.ownerUuid,
            ownerUuid,
            ownerServer: completed.ownerServer,
            currentServer: ownerServer,
          )) {
        await _upsertPendingUpdateForCompletedDraft(
          completed: completed,
          ownerUuid: completed.ownerUuid ?? ownerUuid,
          ownerServer: completed.ownerServer ?? ownerServer,
          addPhotoPaths: [photoPath],
          photosOnly: true,
          rejectIfNotOpen: true,
        );
        return DraftPhotoAttachResult(
          outcome: DraftPhotoAttachOutcome.queuedForServerRepair,
          serverUuid: completed.serverUuid,
        );
      }

      return const DraftPhotoAttachResult(
        outcome: DraftPhotoAttachOutcome.draftRemoved,
      );
    });
    return result;
  }

  /// Удаляет черновик и файлы его снимков, на которые больше никто в очередях
  /// не ссылается: иначе при обрыве между записью замены черновика и удалением
  /// старого (или при переносе в правку) удаление старого стёрло бы файлы,
  /// нужные новой записи.
  Future<void> deletePendingRepair(String localId) =>
      _draftSwap.runExclusive(() async {
        final draft = pendingRepairBox.get(localId);
        await pendingRepairBox.delete(localId);
        _pendingRepairFailureState.remove(localId);
        if (draft != null && draft.photoPaths.isNotEmpty) {
          final stillReferenced = referencedPhotoPaths;
          final orphanPaths = [
            for (final path in draft.photoPaths)
              if (!stillReferenced.contains(path)) path,
          ];
          await RepairPhotoFiles.deleteAll(orphanPaths);
        }
        _refreshActiveRepairsCount();
      });

  /// Все неотправленные правки ремонтов вошедшего обходчика — для блока «Не
  /// отправлено» в «Ремонтах»: правка, чей ремонт в списке не виден, иначе
  /// пропадала из виду.
  List<PendingRepairUpdate> get myPendingRepairUpdates => [
        for (final update in pendingRepairUpdateBox.values)
          if (isMine(update)) update,
      ];

  /// Правка конкретного ремонта, если она есть в очереди и она моя: правку
  /// другого обходчика на этом телефоне карточка не показывает.
  ///
  /// [stamp] — владелец и сервер, закреплённые за операцией (ревью
  /// 01.12.2026): ответ на запрос, начатый под А, должен лечь в правку А, даже
  /// если за время запроса вошёл Б.
  PendingRepairUpdate? pendingUpdateFor(
    String repairUuid, {
    QueueStamp? stamp,
  }) {
    final key = _myUpdateKey(repairUuid, stamp: stamp);
    return key == null ? null : pendingRepairUpdateBox.get(key);
  }

  /// Ключ, под которым лежит правка ремонта [repairUuid] владельца [stamp]
  /// (без него — вошедшего). `null` — такой правки нет.
  String? pendingUpdateKeyFor(String repairUuid, {QueueStamp? stamp}) =>
      _myUpdateKey(repairUuid, stamp: stamp);

  /// Ключ, под которым лежит **моя** правка ремонта [repairUuid], — см.
  /// [pendingRepairUpdateKey]. `null` — моей правки нет (чужая не в счёт).
  String? _myUpdateKey(String repairUuid, {QueueStamp? stamp}) {
    final me = stamp == null ? _currentUserUuid : stamp.owner;
    final server = stamp?.server ?? API.baseUrl;
    if (me != null && me.isNotEmpty) {
      final own = pendingRepairUpdateKey(repairUuid, me, server);
      if (pendingRepairUpdateBox.containsKey(own)) return own;
    }
    // Прежние ключи — без сервера и без владельца. Перенос на старте их
    // переводит, но запись под ними своя, только если она моя и для моего
    // сервера.
    for (final key in {
      if (me != null && me.isNotEmpty) pendingRepairUpdateKey(repairUuid, me),
      repairUuid,
    }) {
      final update = pendingRepairUpdateBox.get(key);
      if (update != null &&
          isQueueOwner(
            update.ownerUuid,
            me,
            ownerServer: update.ownerServer,
            currentServer: server,
          )) {
        return key;
      }
    }
    return null;
  }

  /// Ключ записи [update] в боксе — по её ремонту, владельцу и серверу.
  String updateKeyOf(PendingRepairUpdate update) => pendingRepairUpdateKey(
        update.repairUuid,
        update.ownerUuid,
        update.ownerServer,
      );

  /// Черновик, из которого создан этот ремонт, если он ещё в очереди.
  ///
  /// Такой черновик остаётся после первого шага конвейера — ремонт на сервере
  /// уже есть, а снимки или финальная правка ещё нет. Ключ бокса — `localId`
  /// черновика, а не uuid ремонта, поэтому ищем перебором: черновиков у
  /// обходчика единицы.
  PendingRepair? draftForRepair(String repairUuid) {
    if (repairUuid.isEmpty) return null;
    for (final draft in pendingRepairBox.values) {
      if (draft.serverUuid == repairUuid &&
          isMine(draft) &&
          !isSupersededDraft(draft)) {
        return draft;
      }
    }
    return null;
  }

  /// Кладёт правку в очередь. Ключ — ремонт и владелец
  /// ([pendingRepairUpdateKey]): у ремонта одна правка на обходчика,
  /// повторное сохранение накрывает его прежнюю, а чужую не трогает.
  Future<void> savePendingRepairUpdate(PendingRepairUpdate update) async {
    update.ownerUuid ??= _currentUserUuid;
    update.ownerServer ??= API.baseUrl;
    final key = updateKeyOf(update);
    // Правка того же владельца могла лежать под прежним ключом (без
    // владельца) — переносим, иначе у ремонта оказалось бы две его правки.
    // Ищем по владельцу записи, а не вошедшего (ревью 01.12.2026): запись А,
    // сохранённая после входа Б, не должна удалить правку Б.
    final previous = _myUpdateKey(
      update.repairUuid,
      stamp: (
        owner: update.ownerUuid,
        server: update.ownerServer ?? API.baseUrl,
        generation: cacheGeneration,
      ),
    );
    if (previous != null && previous != key) {
      await pendingRepairUpdateBox.delete(previous);
    }
    await pendingRepairUpdateBox.put(key, update);
    // Число ремонтов от правки не меняется, поэтому счётчик здесь не при чём —
    // а вот пометка «не отправлено» в списке появиться обязана.
    repairsRevision.value++;
  }

  /// Удаляет **мою** правку ремонта [repairUuid] вместе с файлами снимков.
  /// Правку другого обходчика по тому же ремонту не трогает.
  ///
  /// [key] — точный ключ записи, если он известен (очередь, отправившая
  /// именно её): тогда искать «мою» не нужно.
  ///
  /// [stillDeletable] — перепроверка записи перед самим удалением. У
  /// перенесённой из черновика правки удаление сначала ждёт общий замок
  /// ([ensureHandoffSourceSettled]), и за это время в ту же запись могли
  /// добавить снимок или сохранить новую форму. Очередь передаёт сюда то же
  /// условие, по которому решила удалять: изменившуюся запись не трогаем.
  ///
  /// Возвращает `true`, если записи больше нет. `false` — запись оставлена:
  /// её поменяли за время ожидания или исходный черновик перенесённой правки
  /// не удалось ни удалить, ни надёжно пометить заменённым. Без этого
  /// исходник после удаления правки снова стал бы виден и ушёл бы на сервер,
  /// хотя обходчик правку только что отменил.
  Future<bool> deletePendingRepairUpdate(
    String repairUuid, {
    String? key,
    bool Function(PendingRepairUpdate current)? stillDeletable,
  }) async {
    key ??= _myUpdateKey(repairUuid);
    if (key == null) return true;
    final sourceDraftId =
        pendingRepairUpdateBox.get(key)?.sourceDraftLocalId ?? '';
    if (sourceDraftId.isNotEmpty) {
      final settled = await ensureHandoffSourceSettled(sourceDraftId);
      if (!settled) {
        _dataLog.warning(
          'правка ремонта $repairUuid не удалена: исходный черновик '
          '$sourceDraftId не удалось ни удалить, ни пометить заменённым',
        );
        return false;
      }
    }
    // Перечитываем после ожидания: удаляем и чистим файлы по тому, что
    // лежит в боксе сейчас, а не по копии до замка.
    final update = pendingRepairUpdateBox.get(key);
    if (update == null) return true;
    if (stillDeletable != null && !stillDeletable(update)) return false;
    await pendingRepairUpdateBox.delete(key);
    _pendingRepairUpdateFailureState.remove(key);
    if (update.photoPaths.isNotEmpty) {
      final stillReferenced = referencedPhotoPaths;
      final orphanPaths = [
        for (final path in update.photoPaths)
          if (!stillReferenced.contains(path)) path,
      ];
      await RepairPhotoFiles.deleteAll(orphanPaths);
    }
    repairsRevision.value++;
    return true;
  }

  /// Добавляет снимок [addPath] или удаление снимка [deleteUuid] в **уже
  /// стоящую** в очереди мою правку ремонта [repairUuid], не трогая её
  /// поля, ключ и тело запроса (ревью 01.12.2026). `false` — правки в очереди
  /// нет, ставить новую — дело карточки.
  ///
  /// Иначе добавление фото копировало в правку текущие поля формы: обходчик
  /// сохранил комментарий А, набрал Б без сохранения, добавил фото — и в
  /// очередь уходило Б, хотя он нажал только «добавить фото».
  Future<bool> addPhotoToQueuedRepairUpdate(
    String repairUuid, {
    String? addPath,
    String? deleteUuid,
    QueueStamp? stamp,
  }) async {
    final key = _myUpdateKey(repairUuid, stamp: stamp);
    final update = key == null ? null : pendingRepairUpdateBox.get(key);
    if (key == null || update == null) return false;
    await pendingRepairUpdateBox.put(
      key,
      update.copyWith(
        photoPaths: [
          ...update.photoPaths,
          if (addPath != null && !update.photoPaths.contains(addPath)) addPath,
        ],
        deletedPhotoUuids: [
          ...update.deletedPhotoUuids,
          if (deleteUuid != null &&
              !update.deletedPhotoUuids.contains(deleteUuid))
            deleteUuid,
        ],
      ),
    );
    repairsRevision.value++;
    return true;
  }

  /// Снимок [path] уже на сервере (его загрузила карточка напрямую): убирает
  /// его из моей правки ремонта [repairUuid] и стирает файл, если на него
  /// больше никто не ссылается. Правка, в которой кроме этого снимка ничего не
  /// было (`photosOnly`), снимается целиком.
  ///
  /// Карточка кладёт кадр в очередь **до** запроса (ревью 01.12.2026): уйди
  /// обходчик назад или погибни процесс во время загрузки, кадр не пропадёт —
  /// его довезёт очередь тем же ключом идемпотентности. Здесь — уборка после
  /// подтверждения; работает и без открытой карточки.
  Future<void> dropUploadedRepairPhoto(
    String repairUuid,
    String path, {
    QueueStamp? stamp,
  }) async {
    final key = _myUpdateKey(repairUuid, stamp: stamp);
    final update = key == null ? null : pendingRepairUpdateBox.get(key);
    if (key != null && update != null && update.photoPaths.contains(path)) {
      final left = [
        for (final item in update.photoPaths)
          if (item != path) item,
      ];
      if (update.photosOnly &&
          left.isEmpty &&
          update.deletedPhotoUuids.isEmpty) {
        await deletePendingRepairUpdate(
          repairUuid,
          key: key,
          stillDeletable: (current) =>
              current.photosOnly &&
              current.deletedPhotoUuids.isEmpty &&
              current.photoPaths.every((item) => item == path),
        );
      } else {
        final errors = {...update.photoErrors}..remove(path);
        var next = update.copyWith(photoPaths: left, photoErrors: errors);
        // Отказ стоял только из-за этого кадра — снимаем его.
        if (next.kind == RepairConflictKind.photosRejected && errors.isEmpty) {
          next = next.clearRejection(clearPhotoErrors: false);
        }
        await pendingRepairUpdateBox.put(key, next);
      }
    }
    if (!referencedPhotoPaths.contains(path)) {
      await RepairPhotoFiles.delete(path);
    }
    repairsRevision.value++;
  }

  /// Сервер окончательно отклонил снимок [path] моей правки ремонта
  /// [repairUuid] (`400`/`413`/`422` или пустой `2xx`): файл остаётся в
  /// очереди с причиной [reason] по этому кадру — обходчик решит, удалить или
  /// заменить. Конфликт формы (например, 412) не перетирается: причина по
  /// снимку лежит отдельно в `photoErrors`.
  Future<void> markRepairPhotoRejected(
    String repairUuid,
    String path,
    String reason, {
    QueueStamp? stamp,
  }) async {
    final key = _myUpdateKey(repairUuid, stamp: stamp);
    final update = key == null ? null : pendingRepairUpdateBox.get(key);
    if (key == null || update == null || !update.photoPaths.contains(path)) {
      return;
    }
    var next = update.copyWith(photoErrors: {...update.photoErrors, path: reason});
    if (!next.isRejected || next.kind == RepairConflictKind.photosRejected) {
      next = next.markRejected(
        reason: reason,
        conflictKind: RepairConflictKind.photosRejected.code,
      );
    }
    await pendingRepairUpdateBox.put(key, next);
    repairsRevision.value++;
  }

  /// Все пути к файлам снимков, на которые ссылаются очереди. По этому набору
  /// уборка отличает нужные файлы от осиротевших.
  Set<String> get referencedPhotoPaths => {
        for (final draft in pendingRepairBox.values) ...draft.photoPaths,
        for (final update in pendingRepairUpdateBox.values)
          ...update.photoPaths,
      };

  /// Склады, встречающиеся в справочнике ЗИП, — «uuid → название».
  ///
  /// Отдельного запроса за складами нет намеренно: `GET /company/locations/`
  /// закрыт для роли «обходчик», а склад приезжает вложенным в каждую позицию
  /// справочника. Побочно это и правильнее — в фильтр попадают только склады,
  /// на которых что-то лежит.
  Map<String, String> sparePartWarehouses({
    bool Function(SparePart part)? where,
  }) =>
      _distinctSparePartRefs(
        (part) => part.warehouseUuid,
        (part) => part.warehouseName,
        where: where,
      );

  /// Группы номенклатуры из справочника ЗИП — «uuid → название».
  Map<String, String> sparePartNomenclatureGroups({
    bool Function(SparePart part)? where,
  }) =>
      _distinctSparePartRefs(
        (part) => part.nomenclatureGroupUuid,
        (part) => part.nomenclatureGroupName,
        where: where,
      );

  /// Уникальные пары «uuid → название» из справочника ЗИП, отсортированные по
  /// названию. Позиции без ссылки пропускаются — в фильтре им не место.
  ///
  /// [where] сужает выборку: экран передаёт сюда остальные условия фильтра,
  /// чтобы в списке не оказалось вариантов, которые заведомо дадут пустой
  /// результат.
  Map<String, String> _distinctSparePartRefs(
    String? Function(SparePart part) uuidOf,
    String? Function(SparePart part) nameOf, {
    bool Function(SparePart part)? where,
  }) {
    final result = <String, String>{};
    for (final part in _spareParts) {
      if (where != null && !where(part)) continue;
      final uuid = uuidOf(part);
      final name = nameOf(part);
      if (uuid == null || uuid.isEmpty || name == null || name.isEmpty) {
        continue;
      }
      result[uuid] = name;
    }
    final sorted = result.entries.toList()
      ..sort((a, b) => a.value.compareTo(b.value));
    return Map.fromEntries(sorted);
  }

  Company? get company => _company;

  EquipmentState? get equipmentState => _equipmentState;

  Session? get currentSession => _currentSession;
  Session? _currentSession;

  bool get isLoading => _isLoading;

  /// Префикс ключа отметки «задачу закрыл этот обходчик».
  static const String _closedTaskPrefix = 'closed_task_';

  /// Задачи, по которым осмотр уже отправлен, — индекс в памяти поверх Hive.
  ///
  /// Раньше это была статическая карта, и жила она до первого события
  /// жизненного цикла: `didChangeAppLifecycleState` чистил её безусловно, на
  /// любое состояние. Хватало заблокировать экран или открыть камеру — и
  /// закрытая задача снова появлялась в списке, а обходчик выполнял её
  /// второй раз.
  ///
  /// Индекс, а не чтение бокса на каждую задачу: список задач фильтруется в
  /// цикле по всему ящику, и поход в Hive на каждой итерации был бы дороже
  /// самой фильтрации.
  ///
  /// Значение — версия результата, на которую обходчик ответил
  /// ([closedMarkValue]): возвращённую позже на доработку задачу отметка
  /// прятать не должна.
  Map<String, int> _closedTaskUuids = {};

  /// Закрыл ли обходчик эту задачу сам — осмотр отправлен либо ждёт в
  /// очереди. Задача, которую с тех пор вернули на доработку ([access]),
  /// закрытой уже не считается ([isClosedMarkCurrent]).
  bool isTaskClosedLocally(String uuid, {TaskAccess? access}) {
    final marked = _closedTaskUuids[uuid];
    return marked != null &&
        isClosedMarkCurrent(markedRevision: marked, access: access);
  }

  /// [revision] — версия результата, которую закрывает осмотр: при обычном
  /// закрытии — текущая версия задачи, при доработке — `Scan.reviewRevision`.
  Future<void> markTaskClosedLocally(String uuid, {int revision = 0}) async {
    if (uuid.isEmpty) return;
    final value = closedMarkValue(revision);
    if (_closedTaskUuids[uuid] == revision &&
        accountStateBox.get('$_closedTaskPrefix$uuid') == value) {
      return;
    }
    // Сначала запись в Hive, потом индекс в памяти: при ошибке записи повтор
    // не примет несохранённую отметку в памяти за уже записанную на диск.
    await accountStateBox.put('$_closedTaskPrefix$uuid', value);
    _closedTaskUuids = {..._closedTaskUuids, uuid: revision};
  }

  /// Снимает отметки с задач, которых сервер больше не отдаёт.
  ///
  /// Отметка нужна ровно до того момента, как сервер сам перестанет считать
  /// задачу активной. Дальше она бесполезна и только копилась бы в боксе.
  Future<void> pruneClosedTasks(Set<String> stillReturned) async {
    final stale = _closedTaskUuids.keys.toSet().difference(stillReturned);
    if (stale.isEmpty) return;
    for (final uuid in stale) {
      await accountStateBox.delete('$_closedTaskPrefix$uuid');
    }
    _closedTaskUuids = {
      for (final entry in _closedTaskUuids.entries)
        if (!stale.contains(entry.key)) entry.key: entry.value,
    };
  }

  void _rebuildClosedTaskIndex() {
    _closedTaskUuids = {
      for (final key in accountStateBox.keys)
        if (key is String && key.startsWith(_closedTaskPrefix))
          key.substring(_closedTaskPrefix.length):
              parseClosedMark(accountStateBox.get(key)),
    };
  }

  /// Момент последней синхронизации — миллисекундами, а не готовой строкой:
  /// показывается он по поясу компании ([getLastSyncDate]), а пояс может
  /// прийти и позже самой синхронизации.
  saveLastSyncDate() async {
    await accountStateBox.put(
      'last_sync_date',
      DateTime.now().millisecondsSinceEpoch.toString(),
    );
  }

  /// Время последней синхронизации для «Сервиса» — по поясу компании, как и
  /// всё остальное время в приложении. Строка прошлой версии (уже готовая, по
  /// часам телефона) — как есть, до следующей синхронизации.
  /// У вошедшей учётки на телефоне уже есть данные: справочник оборудования
  /// или хотя бы один полный проход справочника, записанный целиком (в том
  /// числе честно пустой ответ). `false` — справочник учётки на этом телефоне
  /// ни разу не загрузился, и без связи взять её оборудование и задачи
  /// неоткуда (плашка на главной, `AccountDataBanner`).
  ///
  /// Не по `last_sync_date`: общий проход пишет её и тогда, когда загрузка
  /// оборудования упала внутри (`syncInventory` гасит ошибку), и плашка
  /// пропадала бы при пустом справочнике (ревью 01.12.2026).
  bool get hasAccountData =>
      inventoryBox.isNotEmpty ||
      (accountStateBox.containsKey(_equipmentFullSyncKey) &&
          !isEquipmentWriteIncomplete);

  /// Задачи учётки на телефоне загружались хотя бы раз целиком (в том числе
  /// честно пустой ответ) — отдельно от оборудования ([hasAccountData], ревью
  /// 01.12.2026): оборудование могло загрузиться, а задачи — упасть. Только
  /// по отметке полного прохода, а не по непустому ящику: частично
  /// загруженный набор (не пришёл список ППР или его осмотр) готовым к работе
  /// без связи не считается.
  bool get hasTaskData => accountStateBox.containsKey(tasksSyncedKey);

  /// Когда проход задач в последний раз записан целиком.
  static const String tasksSyncedKey = 'tasks_synced_at';

  /// Готовность, снятая из-за нового состава ППР ([holdTaskReadiness]): её
  /// возвращает догрузка осмотров ([releaseTaskReadinessHold]).
  static const String tasksReadinessHoldKey = 'tasks_synced_ppr_hold';

  /// Снимает готовность задач к работе без связи до догрузки осмотров
  /// нового состава ППР (ревью 01.12.2026). Готовности не было — держать
  /// нечего. Вызывать внутри фиксации кэша.
  Future<void> holdTaskReadiness() async {
    final ready = accountStateBox.get(tasksSyncedKey);
    if (ready == null) return;
    await accountStateBox.put(tasksReadinessHoldKey, ready);
    await accountStateBox.delete(tasksSyncedKey);
  }

  /// Осмотры нового состава ППР догружены — готовность, снятая
  /// [holdTaskReadiness], возвращается. Вызывать внутри фиксации кэша.
  Future<void> releaseTaskReadinessHold() async {
    if (!accountStateBox.containsKey(tasksReadinessHoldKey)) return;
    await accountStateBox.put(
      tasksSyncedKey,
      DateTime.now().toUtc().toIso8601String(),
    );
    await accountStateBox.delete(tasksReadinessHoldKey);
  }

  /// Кэш задач прошлой версии (до [tasksSyncedKey]) — один раз считаем
  /// готовым, если он не пуст: иначе после обновления без связи плашка
  /// «загружены не полностью» висела бы у всех до первой синхронизации.
  /// Дальше готовность ставит только полный проход ([syncTasks]).
  Future<void> trustLegacyTaskCache() async {
    if (accountStateBox.containsKey(_legacyTasksCheckedKey)) return;
    // Ящик задач восстановлен с потерями или открыт в памяти — доверять
    // нечему (ревью 01.12.2026).
    final damaged = _fullResyncBases.contains(AccountDataStore.tasksBox) ||
        _memoryOnlyBases.contains(AccountDataStore.tasksBox);
    try {
      if (!damaged &&
          taskBox.isNotEmpty &&
          !accountStateBox.containsKey(tasksSyncedKey)) {
        await accountStateBox.put(tasksSyncedKey, 'legacy');
      }
      await accountStateBox.put(_legacyTasksCheckedKey, '1');
    } catch (error) {
      _dataLog.warning('Не удалось отметить кэш задач прошлой версии: $error');
    }
  }

  static const String _legacyTasksCheckedKey = 'tasks_legacy_checked_v1';

  String getLastSyncDate() {
    final date = accountStateBox.get('last_sync_date');
    if (date == null) return '';
    final ms = int.tryParse(date);
    if (ms == null) return date;
    return DateFormat('dd-MM-yyyy HH:mm:ss').format(
      CompanyTime.of(DateTime.fromMillisecondsSinceEpoch(ms)),
    );
  }

  /// Отдельная отметка времени для справочника ЗИП. Нужна, чтобы экран мог
  /// обновлять только каталог остатков (это быстро), а подпись «Остатки на …»
  /// при этом оставалась правдой: общая `last_sync_date` относится ко всем
  /// справочникам сразу и после одиночной синхронизации ЗИП врала бы.
  /// Ключ отметки времени последней выгрузки справочника ЗИП.
  ///
  /// Хранится **момент в миллисекундах**, а не готовая строка «10.08 13:11».
  /// Строка врала бы при смене часового пояса устройства: записанная в одном
  /// поясе, она осталась бы прежней в другом. Момент же переводится в местное
  /// время в тот миг, когда его показывают.
  static const String _sparePartsSyncKey = 'spare_parts_last_sync_ms';

  /// Прежний ключ с отформатированной строкой. Читается только ради
  /// устройств, обновившихся со старой версии, и больше не пишется.
  static const String _legacySparePartsSyncKey = 'spare_parts_last_sync';

  /// Взводится на время перезаписи каталога ЗИП и снимается после неё.
  ///
  /// Каталог пишется как `clear()` + `addAll()`, и на десятках тысяч позиций
  /// это не мгновенно. Убьют приложение между ними — в боксе останется пусто
  /// или половина, а выглядеть это будет как готовый каталог: список не пуст,
  /// дозагрузка не запустится, и офлайн выбрать позицию расхода будет не из
  /// чего. Флаг переживает перезапуск и говорит, что прочитанному верить
  /// нельзя.
  static const String _sparePartsWriteKey = 'spare_parts_write_in_progress';

  /// Прервалась ли последняя запись каталога ЗИП.
  bool get isSparePartsWriteIncomplete =>
      _fullResyncBases.contains(AccountDataStore.sparePartsBox) ||
      (!_memoryOnlyBases.contains(AccountDataStore.sparePartsBox) &&
          accountStateBox.get(_sparePartsWriteKey) == '1');

  Future<void> markSparePartsWriteStarted() =>
      accountStateBox.put(_sparePartsWriteKey, '1');

  Future<void> markSparePartsWriteFinished() async {
    // Бокс в памяти: на диске он неполный — отметка остаётся до запуска.
    if (!_memoryOnlyBases.contains(AccountDataStore.sparePartsBox)) {
      await accountStateBox.delete(_sparePartsWriteKey);
    }
    _fullResyncBases.remove(AccountDataStore.sparePartsBox);
  }

  /// То же самое для норм расхода.
  ///
  /// Между `clear()` и `putAll()` бокс норм тоже пуст, и обрыв в этот момент
  /// оставляет форму создания ремонта без единой нормы на выбор — а без связи
  /// ремонт чаще всего и заводят. Справочник маленький и окно короткое, но
  /// приём готовый, а цена ошибки та же.
  static const String _normsWriteKey = 'consumption_norms_write_in_progress';

  bool get isNormsWriteIncomplete => accountStateBox.get(_normsWriteKey) == '1';

  Future<void> markNormsWriteStarted() => accountStateBox.put(_normsWriteKey, '1');

  Future<void> markNormsWriteFinished() => accountStateBox.delete(_normsWriteKey);

  /// То же для оборудования и типовых неисправностей: оба синхронизируются
  /// инкрементально, и обоим нужен курсор и отметка незавершённой записи.
  ///
  /// Оборудование — самый дорогой справочник: на пяти тысячах единиц полный
  /// проход это полсотни страниц по полтора мегабайта. Пока он ехал целиком
  /// на каждый проход, синхронизация занимала десятки секунд и десятки
  /// мегабайт трафика — ради справочника, который меняется раз в день.
  static const String _equipmentCursorKey = 'equipment_cursor';
  static const String _equipmentWriteKey = 'equipment_write_in_progress';
  static const String _typicalProblemsCursorKey = 'typical_problems_cursor';
  static const String _typicalProblemsWriteKey =
      'typical_problems_write_in_progress';

  DateTime? _readCursor(String key) {
    final raw = accountStateBox.get(key);
    if (raw == null || raw.isEmpty) return null;
    return DateTime.tryParse(raw);
  }

  Future<void> _writeCursor(String key, DateTime? value) async {
    if (value == null) {
      // Сервер границу не назвал — забываем отметку, иначе следующий проход
      // считал бы окно от устаревшего момента.
      await accountStateBox.delete(key);
      return;
    }
    await accountStateBox.put(key, value.toUtc().toIso8601String());
  }

  /// Как часто справочник перечитывается целиком, даже когда курсор цел.
  ///
  /// Дельта-синхронизация держится на том, что сервер сообщает обо **всех**
  /// изменениях — включая удаления. Любая дыра в этом контракте (запись
  /// заархивировали, а в `deleted` она не попала; запись выпала из окна,
  /// пока шла постраничная выгрузка) оседает в хранилище навсегда: окно
  /// следующего прохода начинается там, где закончилось прошлое, и пропущенное
  /// в него уже не попадает. Полная перезапись такие расхождения стирала сама,
  /// и, отказавшись от неё ради скорости, нужно оставить хотя бы редкую сверку.
  ///
  /// Трое суток — компромисс: расхождение живёт не дольше, а полный проход
  /// (на пяти тысячах единиц это десятки мегабайт, пока сервер отдаёт QR-коды
  /// картинкой) случается редко. Когда список оборудования похудеет, интервал
  /// можно сократить до суток — это одно число.
  static const Duration fullResyncInterval = Duration(days: 3);

  /// Насколько инкрементальный проход справочника (оборудование,
  /// неисправности, ЗИП) захватывает назад от сохранённой границы.
  ///
  /// Граница — серверный `sync_until`, и окно `(граница, сейчас]` пропускает
  /// одно: долгую транзакцию, которая на сервере зафиксировалась уже после
  /// `sync_until`, но с более ранним временем изменения. В наше окно она не
  /// попала бы никогда. Отступ назад ловит такие записи; повтор безвреден —
  /// записи кладутся по ключу, удаление уже удалённого ничего не делает. От
  /// произвольно долгих транзакций отступ не спасает — для этого остаётся
  /// полная сверка раз в [fullResyncInterval].
  static const Duration syncOverlap = Duration(minutes: 5);

  static const String _equipmentFullSyncKey = 'equipment_full_sync_at';
  static const String _typicalProblemsFullSyncKey =
      'typical_problems_full_sync_at';
  static const String _sparePartsFullSyncKey = 'spare_parts_full_sync_at';

  /// Пора ли перечитать справочник целиком. Само правило — в
  /// [isFullResyncDue], здесь только чтение отметки.
  bool _isFullResyncDue(String key) {
    final raw = accountStateBox.get(key);
    final ms = raw == null ? null : int.tryParse(raw);
    return isFullResyncDue(
      lastFullSyncAt:
          ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms),
      now: DateTime.now(),
      interval: fullResyncInterval,
    );
  }

  Future<void> _markFullResyncDone(String key) => accountStateBox.put(
        key,
        DateTime.now().millisecondsSinceEpoch.toString(),
      );

  /// Отметка «справочник оборудования уже перечитан в нынешнем формате» —
  /// с uuid помещения ([InventoryRecord.locationUuid]) и подразделения
  /// ([InventoryRecord.divisionUuid]). Записи прошлой версии этих полей не
  /// несут, а дельта перезаписывает только изменённые — без разовой полной
  /// сверки фильтр «Моё оборудование» до трёх суток считал бы их по-старому.
  /// Сервер `06b145f` и сам просит полную сверку (`resync_required` после
  /// смены версии каталога доступа), но только если приложение обновили
  /// раньше сервера. Ключ меняем вместе с форматом (были
  /// `equipment_location_uuid_v1`, `equipment_division_uuid_v1`; последняя
  /// смена — признак общего помещения, [InventoryRecord.sharedLocation]) —
  /// поэтому справочник перечитается один раз и у тех, кто уже прошёл прошлую
  /// сверку. К аккаунту не относится: это формат хранения, а не данные.
  static const String _equipmentFormatKey = 'equipment_shared_location_v1';

  bool get isEquipmentFullResyncDue =>
      _isFullResyncDue(_equipmentFullSyncKey) ||
      accountStateBox.get(_equipmentFormatKey) == null;

  Future<void> markEquipmentFullResyncDone() async {
    await _markFullResyncDone(_equipmentFullSyncKey);
    await accountStateBox.put(_equipmentFormatKey, '1');
  }

  bool get isTypicalProblemsFullResyncDue =>
      _isFullResyncDue(_typicalProblemsFullSyncKey);

  Future<void> markTypicalProblemsFullResyncDone() =>
      _markFullResyncDone(_typicalProblemsFullSyncKey);

  /// Полная сверка ЗИП раз в [fullResyncInterval] (3 дня, M3). Срок
  /// сдвигается только после успешного полного прохода; ошибки и дельты его
  /// не переносят.
  bool get isSparePartsFullResyncDue =>
      _isFullResyncDue(_sparePartsFullSyncKey);

  Future<void> markSparePartsFullResyncDone() =>
      _markFullResyncDone(_sparePartsFullSyncKey);

  DateTime? getEquipmentCursor() => _readCursor(_equipmentCursorKey);

  Future<void> saveEquipmentCursor(DateTime? value) =>
      _writeCursor(_equipmentCursorKey, value);

  /// Сервер не знает `include=components` (до бэкенда `c5d685d`) — до конца
  /// сеанса текущей учётки/сервера оборудование синхронизируется без структуры.
  bool equipmentComponentsUnsupported = false;

  /// Структура оборудования загружена полным проходом в текущем сеансе —
  /// используется, когда `equipment_components` открыт в памяти
  /// ([_memoryOnlyBases]) и дисковую отметку ставить нельзя.
  bool _sessionEquipmentComponentsLoaded = false;

  /// Структура оборудования ни разу не легла в кэш этой учётки целиком
  /// (учётка заведена до `c5d685d` или кэш был без бокса): следующий проход
  /// оборудования — полный, иначе дельта принесла бы структуру только
  /// изменившимся карточкам.
  bool get equipmentComponentsMissing =>
      !equipmentComponentsUnsupported &&
      equipmentComponentBox != null &&
      (_memoryOnlyBases.contains(AccountDataStore.equipmentComponentsBox)
          ? !_sessionEquipmentComponentsLoaded
          : !accountStateBox.containsKey(_equipmentComponentsKey));

  /// Отметка «структура оборудования загружена полным проходом».
  static const String _equipmentComponentsKey = 'equipment_components_at';

  Future<void> markEquipmentComponentsLoaded() async {
    _sessionEquipmentComponentsLoaded = true;
    // Бокс в памяти: на диске структура неполна — отметку туда не пишем,
    // чтобы следующий запуск обязательно сделал полный проход.
    if (!_memoryOnlyBases.contains(AccountDataStore.equipmentComponentsBox)) {
      await accountStateBox.put(
        _equipmentComponentsKey,
        DateTime.now().toUtc().toIso8601String(),
      );
    }
    _fullResyncBases.remove(AccountDataStore.equipmentComponentsBox);
  }

  /// Сырой JSON структуры оборудования [equipmentUuid] из кэша
  /// `equipment_components` (как строка синхронизации `include=components`).
  String? cachedEquipmentComponentsRaw(String equipmentUuid) =>
      equipmentComponentBox?.get(equipmentUuid);

  /// Компоненты оборудования [equipmentUuid] из кэша структуры — все, и
  /// отключённые (для подписей старых задач). `null` — структуры этой
  /// карточки в кэше нет: выбор компонента тогда — онлайн.
  List<EquipmentComponentItem>? cachedEquipmentComponents(
    String equipmentUuid,
  ) {
    final raw = cachedEquipmentComponentsRaw(equipmentUuid);
    if (raw == null) return null;
    return decodeEquipmentComponents(raw);
  }

  /// Номер последнего запроса/записи структуры оборудования — по нему фоновый
  /// проход `syncInventory` и точечная загрузка `include=structure` определяют,
  /// чей ответ свежее, чтобы задержавшаяся ранняя страница не затёрла свежую
  /// карточку.
  int _structureSeq = 0;

  /// Оборудование → номер запроса, чья структура записана в кэш.
  final Map<String, int> _structureSeqOf = {};

  /// Начальные номера активных окон загрузки структуры (фоновый проход и
  /// точечные запросы экрана ремонта).
  final List<int> _structureWindowsFrom = [];

  /// Открывает окно загрузки структуры оборудования до сетевого запроса.
  /// Парный вызов — [endEquipmentStructureWindow].
  int beginEquipmentStructureWindow() {
    final seq = ++_structureSeq;
    _structureWindowsFrom.add(seq);
    return seq;
  }

  /// Закрывает окно загрузки структуры и очищает ненужные отметки свежести.
  void endEquipmentStructureWindow(int from) {
    _structureWindowsFrom.remove(from);
    if (_structureWindowsFrom.isEmpty) {
      _structureSeqOf.clear();
      return;
    }
    final earliest = _structureWindowsFrom.reduce((a, b) => a < b ? a : b);
    _structureSeqOf.removeWhere((_, seq) => seq <= earliest);
  }

  /// Заменяет в [incoming] записи, по которым за время прохода (начатого на
  /// [requestedSeq]) уже успело прийти более свежее точечное обновление
  /// структуры, актуальным значением из [structure].
  Map<String, String> _mergeFresherCachedComponents(
    Map<String, String> incoming,
    Box<String> structure,
    int requestedSeq,
  ) {
    if (_structureSeqOf.isEmpty) return incoming;
    return {
      for (final entry in incoming.entries)
        entry.key: (_structureSeqOf[entry.key] ?? 0) > requestedSeq
            ? (structure.get(entry.key) ?? entry.value)
            : entry.value,
    };
  }

  /// Фиксирует номер [requestedSeq] для записанных проходом карточек, если
  /// параллельно открыто другое окно загрузки (например, более ранний запрос
  /// `include=structure` с экрана ремонта).
  void _recordStructureCommit(Iterable<String> uuids, int requestedSeq) {
    if (_structureWindowsFrom.length <= 1) return;
    for (final uuid in uuids) {
      final current = _structureSeqOf[uuid] ?? 0;
      if (requestedSeq > current) {
        _structureSeqOf[uuid] = requestedSeq;
      }
    }
  }

  /// Кладёт в кэш свежую структуру одного оборудования, полученную с сервера
  /// (например, экраном создания ремонта через `include=structure`), чтобы
  /// следующие открытия и форма осмотра сразу видели актуальное дерево.
  ///
  /// Возвращает `true`, если ответ принят как актуальный (либо кэш структуры
  /// не подключён), и `false`, если за время запроса уже записали более свежую
  /// структуру (`latest > seq`) или сменилась учётка — вызывающий экран тогда
  /// должен перечитать актуальное дерево из кэша.
  Future<bool> cacheEquipmentComponentsRaw(
    String equipmentUuid,
    String rawJson, {
    required int generation,
    int? requestSeq,
  }) async {
    if (equipmentUuid.isEmpty || equipmentComponentBox == null) return true;
    final seq = requestSeq ?? ++_structureSeq;
    var accepted = false;
    await _commit(generation, 'Структура оборудования', () async {
      final structure = equipmentComponentBox;
      if (structure == null) return;
      final latest = _structureSeqOf[equipmentUuid] ?? 0;
      if (latest > seq) return;
      accepted = true;
      if (_structureWindowsFrom.isNotEmpty) {
        _structureSeqOf[equipmentUuid] = seq;
      }
      if (structure.get(equipmentUuid) == rawJson) return;
      await structure.put(equipmentUuid, rawJson);
      inventoryRevision.value++;
    });
    return accepted;
  }

  /// Удаляет устаревшую структуру [equipmentUuid] из кэша, когда сервер
  /// подтвердил `404` (оборудование удалено или вышло из области доступа).
  Future<bool> removeCachedEquipmentComponents(
    String equipmentUuid, {
    required int generation,
    int? requestSeq,
  }) async {
    if (equipmentUuid.isEmpty || equipmentComponentBox == null) return true;
    final seq = requestSeq ?? ++_structureSeq;
    var accepted = false;
    await _commit(generation, 'Структура оборудования (удалена)', () async {
      final structure = equipmentComponentBox;
      if (structure == null) return;
      final latest = _structureSeqOf[equipmentUuid] ?? 0;
      if (latest > seq) return;
      accepted = true;
      if (_structureWindowsFrom.isNotEmpty) {
        _structureSeqOf[equipmentUuid] = seq;
      }
      if (!structure.containsKey(equipmentUuid)) return;
      await structure.delete(equipmentUuid);
      inventoryRevision.value++;
    });
    return accepted;
  }

  bool get isEquipmentWriteIncomplete =>
      _fullResyncBases.contains(AccountDataStore.inventoryBox) ||
      // Структуру приносит тот же проход: потерянную вернёт полный.
      _fullResyncBases.contains(AccountDataStore.equipmentComponentsBox) ||
      (_memoryOnlyBases.contains(AccountDataStore.equipmentComponentsBox) &&
          !_sessionEquipmentComponentsLoaded) ||
      (!_memoryOnlyBases.contains(AccountDataStore.inventoryBox) &&
          !_memoryOnlyBases.contains(AccountDataStore.equipmentComponentsBox) &&
          accountStateBox.get(_equipmentWriteKey) == '1');

  Future<void> markEquipmentWriteStarted() =>
      accountStateBox.put(_equipmentWriteKey, '1');

  Future<void> markEquipmentWriteFinished() async {
    // Бокс в памяти: на диске он неполный — отметка остаётся до запуска.
    if (!_memoryOnlyBases.contains(AccountDataStore.inventoryBox) &&
        !_memoryOnlyBases.contains(AccountDataStore.equipmentComponentsBox)) {
      await accountStateBox.delete(_equipmentWriteKey);
    }
    _fullResyncBases.remove(AccountDataStore.inventoryBox);
    if (equipmentComponentsUnsupported || equipmentComponentBox == null) {
      _fullResyncBases.remove(AccountDataStore.equipmentComponentsBox);
    }
  }

  DateTime? getTypicalProblemsCursor() =>
      _readCursor(_typicalProblemsCursorKey);

  Future<void> saveTypicalProblemsCursor(DateTime? value) =>
      _writeCursor(_typicalProblemsCursorKey, value);

  bool get isTypicalProblemsWriteIncomplete =>
      _fullResyncBases.contains(AccountDataStore.typicalProblemsBox) ||
      (!_memoryOnlyBases.contains(AccountDataStore.typicalProblemsBox) &&
          accountStateBox.get(_typicalProblemsWriteKey) == '1');

  Future<void> markTypicalProblemsWriteStarted() =>
      accountStateBox.put(_typicalProblemsWriteKey, '1');

  Future<void> markTypicalProblemsWriteFinished() async {
    // Бокс в памяти: на диске он неполный — отметка остаётся до запуска.
    if (!_memoryOnlyBases.contains(AccountDataStore.typicalProblemsBox)) {
      await accountStateBox.delete(_typicalProblemsWriteKey);
    }
    _fullResyncBases.remove(AccountDataStore.typicalProblemsBox);
  }

  /// Справочники, в которых при открытии не хватило записей (`openCacheBox`
  /// выбросил нечитаемые или пересоздал бокс), — к полной синхронизации.
  ///
  /// Иначе выброшенное не вернулось бы: инкрементальные справочники попросили
  /// бы только «что изменилось с тех пор», а условные — получили бы 304 на
  /// сохранённый ETag. Отметка незавершённой записи — тот же сигнал, что
  /// оставляет оборванная перезапись, и синхронизация уже умеет на него
  /// отвечать полным проходом.
  ///
  /// Задачи, ремонты, нормы, компания и сессия синхронизируются целиком на
  /// каждом проходе — им отметка не нужна.
  ///
  /// Сначала — в памяти сеанса ([_fullResyncBases]), потом на диск, и запись
  /// на диск не роняет запуск (ревью 01.12.2026): нет места или бокс отметок
  /// открыт в памяти — приложение всё равно стартует, а полный проход в этом
  /// сеансе случится по отметке в памяти.
  ///
  /// [inMemory] — справочники, открытые в памяти ([AccountBoxes.inMemory]):
  /// файл на диске может быть неполным (Hive отрезал хвост, а переписать
  /// не вышло). Их отметка полной синхронизации на диске не снимается до
  /// конца сеанса, а свежий ETag хранится только в памяти: иначе следующий
  /// запуск открыл бы неполный файл с новым курсором или ETag и не вернул
  /// бы недостающее (ревью 01.12.2026).
  Future<void> resyncRecoveredCacheBoxes(
    Iterable<String> boxNames, {
    Iterable<String> inMemory = const [],
  }) async {
    _fullResyncBases.addAll(boxNames);
    _memoryOnlyBases.addAll(inMemory);
    boxNames = {...boxNames, ...inMemory};
    // Правило одно — у хранилища учётки: открытие ставит ту же отметку ещё
    // до правки файла ([AccountDataStore.open]).
    for (final name in boxNames) {
      try {
        await AccountDataStore.markFullResync(accountStateBox, name);
      } catch (error) {
        _dataLog.warning('Не удалось отметить полную синхронизацию $name: '
            '$error');
      }
    }
  }

  /// Справочники текущей учётки, которым в этом сеансе нужен полный проход:
  /// при открытии у них выброшены записи ([resyncRecoveredCacheBoxes]).
  /// Дублирует отметку на диске на случай, когда записать её не вышло;
  /// снимается, когда полный проход справочника записан.
  final Set<String> _fullResyncBases = {};

  /// Справочники текущей учётки, открытые в памяти
  /// ([resyncRecoveredCacheBoxes]).
  final Set<String> _memoryOnlyBases = {};

  /// ETag справочников из [_memoryOnlyBases] — только на этот сеанс.
  final Map<String, String> _sessionEtags = {};

  /// Сохранённый ETag справочника [base] — если справочнику не нужен полный
  /// проход ([_fullResyncBases]): иначе 304 подтвердил бы неполный бокс.
  /// Справочник в памяти — ETag этого сеанса, а не с диска.
  String? storedEtagFor(String key, String base) {
    if (_fullResyncBases.contains(base)) return null;
    if (_memoryOnlyBases.contains(base)) return _sessionEtags[key];
    return accountStateBox.get(key);
  }

  /// Запоминает ETag справочника [base], записанного целиком, и снимает с
  /// него отметку полной синхронизации сеанса. Справочник в памяти — ETag
  /// только в памяти: на диске его файл может быть неполным.
  Future<void> saveLookupEtag(String key, String base, String? etag) async {
    if (_memoryOnlyBases.contains(base)) {
      if (etag != null) _sessionEtags[key] = etag;
    } else if (etag != null) {
      await accountStateBox.put(key, etag);
    }
    _fullResyncBases.remove(base);
  }

  /// Граница последнего согласованного окна для ремонтов.
  ///
  /// В памяти, а не в Hive: окно не сообщает о переназначении ремонта другому
  /// сотруднику — такой ремонт просто уходит из выдачи, не попадая ни в
  /// `items`, ни в `deleted`. Полный проход на каждом холодном старте
  /// ограничивает расхождение одним сеансом.
  DateTime? _repairsCursor;

  /// Чей кэш сейчас лежит в боксах — uuid пользователя.
  ///
  /// Выход из приложения кэш не чистит (и не должен: тот же обходчик, войдя
  /// обратно, обязан увидеть свои данные сразу и без сети). Но если вошёл
  /// **другой** — всё содержимое боксов принадлежит чужой компании, и
  /// показывать его нельзя.
  ///
  /// Само по себе это не спасало бы: почти все справочники синхронизация
  /// перезаписывает целиком (`clear()` + заливка), и чужие данные ушли бы на
  /// первом же проходе. Не уходил ровно один — **каталог ЗИП**: он
  /// синхронизируется инкрементально, от курсора `spare_parts_cursor`, а
  /// курсор переживал смену аккаунта. Проход видел непустой бокс и живой
  /// курсор, просил у сервера «что изменилось с тех пор» — и позиции прошлой
  /// компании оставались в справочнике навсегда.
  static const String _accountScopeKey = 'account_scope';

  /// Ключ отметки инкрементальной синхронизации ЗИП.
  ///
  /// Отдельно от [_sparePartsSyncKey]: та хранит локальное время для подписи
  /// «Остатки на …», а здесь — `sync_until` **сервера**. Часы телефона с
  /// сервером расходятся, и подставить местное «сейчас» в окно запроса
  /// значило бы либо потерять изменения, либо тянуть их повторно.
  static const String _sparePartsCursorKey = 'spare_parts_cursor';

  /// Момент, до которого каталог ЗИП уже согласован с сервером. `null` — ни
  /// разу, нужен полный проход.
  DateTime? getSparePartsCursor() {
    final raw = accountStateBox.get(_sparePartsCursorKey);
    if (raw == null || raw.isEmpty) return null;
    return DateTime.tryParse(raw);
  }

  Future<void> _saveSparePartsCursor(DateTime? value) async {
    if (value == null) {
      // Сервер границу не назвал — забываем отметку, иначе следующий проход
      // считал бы окно от устаревшего момента.
      await accountStateBox.delete(_sparePartsCursorKey);
      return;
    }
    await accountStateBox.put(
      _sparePartsCursorKey,
      value.toUtc().toIso8601String(),
    );
  }

  saveSparePartsSyncDate() async {
    await accountStateBox.put(
      _sparePartsSyncKey,
      DateTime.now().millisecondsSinceEpoch.toString(),
    );
  }

  /// Когда справочник ЗИП выгружали в последний раз. `null` — ни разу.
  DateTime? getSparePartsSyncAt() {
    final raw = accountStateBox.get(_sparePartsSyncKey);
    final ms = raw == null ? null : int.tryParse(raw);
    if (ms != null) return DateTime.fromMillisecondsSinceEpoch(ms);

    final legacy = accountStateBox.get(_legacySparePartsSyncKey);
    if (legacy == null || legacy.isEmpty) return null;
    try {
      return DateFormat('dd-MM-yyyy HH:mm:ss').parse(legacy);
    } catch (_) {
      return null;
    }
  }

  /// Свежесть остатков человеческим языком: «только что», «12 мин назад»,
  /// «сегодня в 13:11», «10.08 в 13:11».
  ///
  /// Относительное время для свежих данных — не украшение: обходчику важно
  /// «насколько эти числа устарели», а не точный момент. К тому же оно не
  /// зависит от часового пояса устройства, из-за которого абсолютное время
  /// на эмуляторе и на телефоне могло расходиться на несколько часов.
  ///
  /// `null` — справочник ни разу не выгружали.
  String? sparePartsFreshness() {
    final syncedAt = getSparePartsSyncAt();
    if (syncedAt == null) return null;
    final at = CompanyTime.of(syncedAt);
    final now = CompanyTime.now();
    final minutes = now.difference(at).inMinutes;
    if (minutes < 1) return SparePartStrings.freshnessJustNow;
    if (minutes < 60) return SparePartStrings.freshnessMinutes(minutes);

    final time = DateFormat('HH:mm').format(at);
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(at.year, at.month, at.day);
    if (day == today) return SparePartStrings.freshnessToday(time);
    return SparePartStrings.freshnessOn(DateFormat('dd.MM').format(at), time);
  }

  addUser(User user) async {
    final scopedKey = scopedUserBoxKey(user.username, API.baseUrl);
    // Если под легаси-ключом `<username>` уже лежит запись другого сервера,
    // переносим её под её собственный серверный ключ, чтобы последующий
    // `rememberUserServer(user.username)` не потерял офлайн-вход того сервера.
    final existingLegacy = userBox.get(user.username);
    final existingLegacyServer = userServer(user.username);
    if (existingLegacy != null &&
        existingLegacyServer != null &&
        !isSameServer(stored: existingLegacyServer, current: API.baseUrl)) {
      final otherKey = scopedUserBoxKey(user.username, existingLegacyServer);
      if (!userBox.containsKey(otherKey)) {
        await userBox.put(otherKey, existingLegacy);
      }
    }
    await userBox.put(scopedKey, user);
    await userBox.put(user.username, user);
    // Если логин сотрудника переименовали на сервере (тот же uuid на том же
    // сервере), убираем устаревший ключ, чтобы не плодить дубликаты в `userBox`.
    final uuid = user.uuid.trim();
    if (uuid.isNotEmpty) {
      final staleKeys = <dynamic>[];
      for (final entry in userBox.toMap().entries) {
        final key = entry.key.toString();
        if (key == 'auth_user' || key == scopedKey || key == user.username) {
          continue;
        }
        final parsed = parseScopedUserBoxKey(key);
        final sameServer = parsed != null
            ? isSameServer(stored: parsed.server, current: API.baseUrl)
            : isUserOfThisServer(entry.value.username);
        if (sameServer && entry.value.uuid.trim() == uuid) {
          staleKeys.add(entry.key);
        }
      }
      if (staleKeys.isNotEmpty) {
        await userBox.deleteAll(staleKeys);
      }
    }
    _users = userBox.values.toList();
  }

  /// UUID установки приложения ([mobileInstallationIdKey]). `null` — ещё не
  /// создан ([ensureInstallationId] зовётся на старте) или запись испорчена.
  String? get installationId {
    final value = stringBox.get(mobileInstallationIdKey);
    return isInstallationId(value) ? value : null;
  }

  /// Создаёт UUID установки, если его ещё нет. Один раз на всю жизнь
  /// установки: при выходе и смене аккаунта ключ не стирается.
  Future<String> ensureInstallationId() async {
    final current = installationId;
    if (current != null) return current;
    final created = newInstallationId();
    await stringBox.put(mobileInstallationIdKey, created);
    return created;
  }

  /// UUID для заголовка `X-Mobile-Installation-ID` — только если установка
  /// уже зарегистрирована у вошедшего на этом сервере. Иначе `null`: без
  /// заголовка сервер считает клиента «Версией 1.0» и отдаёт объявления
  /// карточками в ленте. С заголовком карточек уже нет, а версию
  /// незарегистрированной установки сервер не знает (`support-status` — 404).
  String? get installationHeaderId {
    final id = installationId;
    final user = GlobalState.authUser;
    if (id == null || user == null || user.uuid.isEmpty) return null;
    final mark = stringBox.get(installationMarkKey(user.uuid, API.baseUrl));
    return installationRegistered(mark) ? id : null;
  }

  /// Установку впервые зарегистрировали у вошедшего: заголовок появился.
  /// Ставит `main.dart` — фоновому сервису уведомлений нужно переподключить
  /// поток уже с заголовком.
  void Function()? onInstallationRegistered;

  /// Проход `mainSync` завершён у вошедшего — связь с сервером есть. Ставит
  /// `main.dart`: догрузить то, что не загрузилось без связи (объявления).
  void Function()? onMainSyncDone;

  Future<void>? _installationRegistrationInFlight;
  int? _installationRegistrationSession;

  /// Установка ещё не зарегистрирована в текущей сессии входа (сразу после
  /// старта/обновления APK или после неудачной попытки без сети).
  bool get isInstallationRegistrationPending =>
      GlobalState.isAuthorized && _installationSession != _accessSession;

  /// Регистрирует установку на сервере (`PUT /v1/mobile/installations/{uuid}`)
  /// — после входа, при старте, при восстановлении связи и в `mainSync`.
  /// Не чаще [installationRefreshInterval] для той же сборки: по этим запросам
  /// сервер считает время последнего подключения.
  ///
  /// Ошибки не бросает: без регистрации приложение работает как 1.0, а
  /// следующая попытка — при появлении связи или на следующем проходе
  /// синхронизации.
  ///
  /// Первый раз в сессии входа ([_installationSession]) регистрирует без
  /// оглядки на интервал. Параллельные вызовы в рамках одной сессии делят
  /// один идущий запрос.
  Future<void> registerInstallation({DateTime? now}) {
    final session = _accessSession;
    final inFlight = _installationRegistrationInFlight;
    if (inFlight != null && _installationRegistrationSession == session) {
      return inFlight;
    }
    late final Future<void> run;
    run = _registerInstallationImpl(now: now).whenComplete(() {
      if (identical(_installationRegistrationInFlight, run)) {
        _installationRegistrationInFlight = null;
        _installationRegistrationSession = null;
      }
    });
    _installationRegistrationInFlight = run;
    _installationRegistrationSession = session;
    return run;
  }

  /// Повторяет регистрацию установки, если в этой сессии она ещё не прошла
  /// (например, приложение обновили и открыли без сети). При [probeConnection]
  /// сначала проверяет доступность сервера пингом, минуя окно недоступности.
  Future<void> registerInstallationIfPending({
    bool probeConnection = false,
  }) async {
    if (!isInstallationRegistrationPending) return;
    if (probeConnection) {
      if (!await api.isAlive()) return;
    }
    if (!isInstallationRegistrationPending) return;
    await registerInstallation();
  }

  Future<void> _registerInstallationImpl({DateTime? now}) async {
    // Пользователь и сессия — до первого ожидания: вышли или вошёл другой за
    // это время — регистрация и отметка относились бы к разным аккаунтам.
    final user = GlobalState.authUser;
    final session = _accessSession;
    if (user == null || user.uuid.isEmpty || API.isServerKnownUnreachable) {
      return;
    }
    final build = await MobileBuild.current();
    if (session != _accessSession) return;
    if (build == null) {
      _dataLog.warning('сборка без номера — установку не регистрируем');
      return;
    }
    final at = now ?? DateTime.now();
    final markKey = installationMarkKey(user.uuid, API.baseUrl);
    final mark = stringBox.get(markKey);
    // Первая регистрация в сессии входа — без интервала: пока обходчика не
    // было, на телефоне мог войти другой сотрудник, и сервер связывает
    // установку с последним аккаунтом (бэкенд `811c4dc`). Иначе объявления
    // и статус поддержки до пяти минут шли бы мимо.
    if (_installationSession == _accessSession &&
        !needsInstallationRegistration(
          mark,
          buildSignature: build.signature,
          now: at,
        )) {
      return;
    }
    final id = await ensureInstallationId();
    // Сменился вход за ожидания — запрос ушёл бы с токеном другого.
    if (session != _accessSession) return;
    // Номер запроса статуса: ответ регистрации — тоже статус поддержки.
    final statusSeq = ++_supportRequestSeq;
    final Map<String, dynamic> response;
    try {
      response = await api.putMobileInstallation(id, build);
    } catch (error) {
      _dataLog.info('установка не зарегистрирована: $error');
      // 404 и на саму регистрацию (бэкенд `811c4dc`) — сервер не связывает
      // установку с этим аккаунтом: заголовок снимаем, без него сервер хотя
      // бы покажет карточки 1.0.
      if (error is ServerFailureException &&
          error.statusCode == 404 &&
          session == _accessSession) {
        await stringBox.delete(markKey);
      }
      return;
    }
    if (session != _accessSession) return;
    _installationSession = session;
    await stringBox.put(markKey, encodeInstallationMark(build.signature, at));
    // Ответ регистрации — та же установка со статусом поддержки: отдельный
    // запрос статуса после неё не нужен.
    // Пока шла регистрация, ушёл более свежий запрос статуса — его ответ
    // главнее: запоздалый мог бы снять плашку «работа ограничена».
    await _saveSupportStatus(
      user.uuid,
      response,
      at,
      build.signature,
      isCurrent: () =>
          session == _accessSession && statusSeq == _supportRequestSeq,
    );
    if (!installationRegistered(mark)) onInstallationRegistered?.call();
  }

  /// Статус поддержки версии у вошедшего: плашка на главной. `null` — статуса
  /// ещё нет (установка не зарегистрирована) или не вошли.
  final ValueNotifier<MobileSupportStatus?> supportStatus =
      ValueNotifier<MobileSupportStatus?>(null);

  /// Когда статус последний раз получен с сервера в этой сессии — чтобы
  /// возврат в приложение не дёргал сервер на каждом открытии камеры.
  DateTime? _supportFetchedAt;

  /// Номер последнего запроса статуса поддержки (регистрация или
  /// `support-status`): записывается только ответ последнего — два запроса
  /// могут идти одновременно (возврат в приложение, сигнал, 426, ручная
  /// синхронизация), и запоздалый старый ответ перезаписал бы свежий.
  int _supportRequestSeq = 0;

  /// Сессия входа, в которой установка уже зарегистрирована
  /// ([registerInstallation]). Другая — первая регистрация в сессии идёт без
  /// интервала.
  int? _installationSession;

  /// Сохранённый статус [user] — при старте и входе: без связи плашка
  /// показывается по нему. Пользователь — параметром: сеттер
  /// `GlobalState.authUser` пишет в бокс без ожидания, и геттер в этот миг
  /// мог бы вернуть прошлого.
  ///
  /// [buildSignature] — сборка, чей статус показывать; по умолчанию
  /// запущенная ([MobileBuild.known]). Параметр — для тестов.
  void loadSupportStatus(User? user, {String? buildSignature}) {
    _supportFetchedAt = null;
    if (user == null || user.uuid.isEmpty) {
      supportStatus.value = null;
      return;
    }
    // Только статус этой же сборки: после обновления приложения статус
    // прошлой («работа ограничена») ждёт подтверждения сервером.
    supportStatus.value = decodeStoredSupportStatus(
      stringBox.get(supportStatusKey(user.uuid, API.baseUrl)),
      buildSignature ?? MobileBuild.known?.signature,
    );
  }

  /// [isCurrent] — запрос всё ещё актуален: та же сессия входа и последний
  /// номер запроса статуса. Проверяется и до, и **после** записи в бокс: за
  /// время записи мог войти другой обходчик, и статус прошлого аккаунта
  /// («работа ограничена») показался бы новому.
  Future<void> _saveSupportStatus(
    String userUuid,
    Map<String, dynamic> json,
    DateTime at,
    String buildSignature, {
    required bool Function() isCurrent,
  }) async {
    final status = MobileSupportStatus.fromJson(json);
    if (status == null || !isCurrent()) return;
    await stringBox.put(
      supportStatusKey(userUuid, API.baseUrl),
      encodeStoredSupportStatus(status, buildSignature),
    );
    if (!isCurrent()) return;
    _supportFetchedAt = at;
    supportStatus.value = status;
  }

  /// Перечитывает статус поддержки (`GET /v1/mobile/support-status`) — при
  /// возврате в приложение и по сигналу SSE `mobile_support_changed`. При
  /// старте и появлении связи его приносит регистрация ([registerInstallation]).
  ///
  /// [maxAge] — не ходить, если статус свежее: возврат в приложение бывает
  /// часто (камера, системные окна). Сигнал сервера зовёт без него.
  ///
  /// Установка не зарегистрирована — регистрирует: ответ регистрации и есть
  /// статус. 404 — сервер не связывает её с этим аккаунтом и сборкой (база
  /// стенда пересоздана, после нас входил другой, обновили приложение):
  /// регистрируем заново сразу, отметку не трогаем. Прочие ошибки глушим —
  /// плашка остаётся по сохранённому.
  Future<void> refreshSupportStatus({Duration maxAge = Duration.zero}) async {
    // Пользователь и сессия — до первого ожидания (см. [registerInstallation]).
    final user = GlobalState.authUser;
    final session = _accessSession;
    if (user == null || user.uuid.isEmpty || API.isServerKnownUnreachable) {
      return;
    }
    final id = installationHeaderId;
    if (id == null) return registerInstallation();
    final now = DateTime.now();
    final fetched = _supportFetchedAt;
    if (maxAge > Duration.zero &&
        fetched != null &&
        now.difference(fetched) < maxAge) {
      return;
    }
    final build = await MobileBuild.current();
    if (build == null || session != _accessSession) return;
    final statusSeq = ++_supportRequestSeq;
    try {
      // Фактическая сборка — заголовком (бэкенд `811c4dc`): только что
      // обновлённое приложение получит 404 и зарегистрирует новую, а не
      // статус прошлой.
      final response =
          await api.getMobileSupportStatus(id, build: build.buildNumber);
      if (session != _accessSession || statusSeq != _supportRequestSeq) {
        return;
      }
      await _saveSupportStatus(
        user.uuid,
        response,
        now,
        build.signature,
        isCurrent: () =>
            session == _accessSession && statusSeq == _supportRequestSeq,
      );
    } on ServerFailureException catch (error) {
      if (error.statusCode != 404 || session != _accessSession) return;
      // Отметку не снимаем: без неё лента и поток на время ушли бы без
      // заголовка (сервер снова счёл бы телефон «1.0»), а сервис уведомлений
      // перезапустился бы как при первой регистрации. Регистрация — сразу, без
      // интервала; снимет отметку сама, если и она получит 404.
      _installationSession = null;
      await registerInstallation();
    } catch (error) {
      _dataLog.info('статус поддержки не получен: $error');
    }
  }

  /// Сохраняет пару токенов после обмена `refresh_token` (`TokenRefresher`) —
  /// вошедшему и в его запись логина (по ней офлайн-вход).
  ///
  /// Напрямую в бокс, **не** через `GlobalState.authUser = …`: сеттер начинает
  /// новую сессию входа, и ответы запросов, летевших в момент обмена,
  /// отбросились бы как запоздавшие ответы прошлой сессии.
  Future<void> saveRefreshedTokens(TokenPair pair) async {
    final user = userBox.get('auth_user');
    if (user == null) return;
    // Номер сессии — до первой записи: пока она идёт, обходчик может выйти.
    final session = _accessSession;
    user
      ..JWTToken = pair.access
      ..refreshToken = pair.refresh;
    await userBox.put('auth_user', user);
    // Вышел, пока шла запись: выход уже стёр `refresh_token` из записи логина
    // ([forgetRefreshToken]), и дописать туда новую пару — вернуть токен,
    // которым сессию можно продлевать без пароля. Вход другого или того же
    // обходчика тоже сдвигает номер: его пара свежее нашей.
    if (_accessSession != session) return;
    final scopedKey = scopedUserBoxKey(user.username, API.baseUrl);
    final scopedRecord = userBox.get(scopedKey);
    if (scopedRecord != null) {
      scopedRecord
        ..JWTToken = pair.access
        ..refreshToken = pair.refresh;
      await userBox.put(scopedKey, scopedRecord);
    }
    final record = userBox.get(user.username);
    if (record != null && isUserOfThisServer(user.username)) {
      record
        ..JWTToken = pair.access
        ..refreshToken = pair.refresh;
      await userBox.put(user.username, record);
    }
    _users = userBox.values.toList();
  }

  /// Стирает `refresh_token` из записи логина [username] — при выходе.
  /// Офлайн-вход после выхода работает по-прежнему, только без обмена: его
  /// 401 сразу ведёт в «Сессия истекла».
  Future<void> forgetRefreshToken(String username) async {
    final scopedKey = scopedUserBoxKey(username, API.baseUrl);
    final scopedRecord = userBox.get(scopedKey);
    var changed = false;
    if (scopedRecord != null && scopedRecord.refreshToken != null) {
      scopedRecord.refreshToken = null;
      await userBox.put(scopedKey, scopedRecord);
      changed = true;
    }
    final record = userBox.get(username);
    if (record != null &&
        record.refreshToken != null &&
        isUserOfThisServer(username)) {
      record.refreshToken = null;
      await userBox.put(username, record);
      changed = true;
    }
    if (changed) {
      _users = userBox.values.toList();
    }
  }

  /// Владелец, сервер и поколение кэша — один раз на всё сохранение формы
  /// осмотра (ревью 01.12.2026). Форма пишет наработку, заявку и осмотры
  /// несколькими `await`; принудительный выход (403) или вход другого
  /// посередине не должен оставить часть записей без владельца или с чужим,
  /// а задачу — спрятать уже в чужом кэше.
  QueueStamp queueStamp() => (
        owner: _currentUserUuid,
        server: API.baseUrl,
        generation: cacheGeneration,
      );

  /// Ставит осмотр в очередь. [stamp] — владелец и учётка, закреплённые за
  /// всем сохранением ([queueStamp]); без него — текущие.
  ///
  /// Задачу осмотр прячет только в кэше той учётки, под которой его сделали:
  /// сменилась учётка (поколение кэша устарело) — задачи и отметки текущей
  /// не трогаем, задачу прежней спрячет индекс неотправленных осмотров.
  ///
  /// Саму задачу из кэша не удаляем (ревью 01.12.2026): её прячут отметка
  /// «закрыл я» и индекс очереди. Удалили бы — сброс осмотра или удаление
  /// отклонённого без связи не вернули бы задачу до синхронизации, и
  /// повторить осмотр на месте было бы нельзя.
  Future<void> addScan(Scan scan, {QueueStamp? stamp}) async {
    final generation = stamp?.generation ?? cacheGeneration;
    scan.ownerUuid ??= stamp == null ? _currentUserUuid : stamp.owner;
    scan.ownerServer ??= stamp?.server ?? API.baseUrl;
    if ((scan.eventId ?? '').trim().isEmpty) {
      scan.eventId = Scan.newEventId();
    }
    if ((scan.storageKey ?? '').isEmpty) {
      scan.storageKey = Scan.storageKeyForEventId(scan.eventId!);
    }
    final taskUuid = scan.taskUuid;
    // Задача — до записи: после `await` кэш мог смениться.
    final task = taskUuid == null || isStaleCacheGeneration(generation)
        ? null
        : taskBox.get(taskUuid);
    // Закрытие ТО ждёт отправки наработки по оборудованию — признак в самой
    // записи (ревью 01.12.2026), а не общей отметкой по задаче: общую
    // снимал сброс одного обходчика и у другого. Наработку осмотр ТО,
    // везущий её с собой, не ждёт: порядок держит [isUsageOrderBlocked].
    if (scan.waitsForUsage == null && task != null) {
      scan.waitsForUsage = scan.periodicTaskUuid != null &&
          scan.periodicTaskUuid!.isNotEmpty &&
          scan.usageUpdates == null &&
          isMaintenanceTask(task);
    }
    await scanBox.put(scan.key(), scan);
    invalidateScanTaskCache();
    if (taskUuid == null || isStaleCacheGeneration(generation)) return;
    // С версией результата: вернут задачу ещё раз — версия вырастет, и
    // отметка её не спрячет.
    await markTaskClosedLocally(
      taskUuid,
      revision: scan.reviewRevision ?? task?.access?.reviewRevision ?? 0,
    );
  }

  /// Фиксирует владельца, сервер, постоянные ключи (`eventId`, `storageKey`)
  /// и признак `waitsForUsage` у всего пакета отправки формы осмотра до
  /// записи на диск, чтобы повторная раскладка после обрыва была полностью
  /// идемпотентной.
  InspectionSubmissionBundle prepareInspectionSubmissionBundle({
    required List<UsageUpdate> usageUpdates,
    required List<PeriodicTaskRequest> periodicTasks,
    required List<Scan> scans,
    QueueStamp? stamp,
  }) {
    final effectiveStamp = stamp ?? queueStamp();
    final generation = effectiveStamp.generation;
    final taskClosedRevisions = <String, int>{};
    for (final usage in usageUpdates) {
      usage.ownerUuid ??= effectiveStamp.owner;
      usage.ownerServer ??= effectiveStamp.server;
      usage.eventId ??= Scan.newEventId();
    }
    for (final task in periodicTasks) {
      task.ownerUuid ??= effectiveStamp.owner;
      task.ownerServer ??= effectiveStamp.server;
    }
    for (final scan in scans) {
      scan.ownerUuid ??= effectiveStamp.owner;
      scan.ownerServer ??= effectiveStamp.server;
      if ((scan.eventId ?? '').trim().isEmpty) {
        scan.eventId = Scan.newEventId();
      }
      if ((scan.storageKey ?? '').isEmpty) {
        scan.storageKey = Scan.storageKeyForEventId(scan.eventId!);
      }
      final taskUuid = scan.taskUuid;
      final task = taskUuid == null ||
              taskUuid.isEmpty ||
              isStaleCacheGeneration(generation)
          ? null
          : taskBox.get(taskUuid);
      if (taskUuid != null && taskUuid.isNotEmpty) {
        final rev = scan.reviewRevision ?? task?.access?.reviewRevision ?? 0;
        final prev = taskClosedRevisions[taskUuid];
        if (prev == null || rev > prev) {
          taskClosedRevisions[taskUuid] = rev;
        }
      }
      if (scan.waitsForUsage == null && task != null) {
        scan.waitsForUsage = scan.periodicTaskUuid != null &&
            scan.periodicTaskUuid!.isNotEmpty &&
            scan.usageUpdates == null &&
            isMaintenanceTask(task);
      }
    }
    return InspectionSubmissionBundle(
      id: Scan.newEventId(),
      ownerUuid: effectiveStamp.owner,
      ownerServer: effectiveStamp.server,
      accountScope:
          isStaleCacheGeneration(generation) ? null : activeAccountScope,
      taskClosedRevisions: taskClosedRevisions,
      usageUpdates: usageUpdates,
      periodicTasks: periodicTasks,
      scans: scans,
    );
  }

  /// Записывает подготовленный пакет одной операцией в журнал `stringBox`
  /// до раскладки по очередям.
  @visibleForTesting
  Future<void> saveInspectionSubmissionBundle(
    InspectionSubmissionBundle bundle,
  ) =>
      stringBox.put(bundle.storageKey, bundle.encode());

  /// Ключи записей пакета, который ещё не удалён из журнала `stringBox`
  /// ([enqueuePreparedInspectionSubmission]): фоновая отправка пропускает их
  /// до завершения публикации.
  final Set<String> _stagingQueueKeys = {};

  /// Идентификаторы пакетов, чья запись в [enqueuePreparedInspectionSubmission]
  /// идёт прямо сейчас: фоновое восстановление не вклинивается в активную
  /// запись, но дораскладывает пакеты, оставшиеся после завершившейся сбоем
  /// попытки.
  final Set<String> _activeStagingBundleIds = {};

  static Set<String> _bundleQueueKeys(InspectionSubmissionBundle bundle) => {
        for (final usage in bundle.usageUpdates) usage.key(),
        for (final task in bundle.periodicTasks) task.key(),
        for (final scan in bundle.scans) scan.key(),
      };

  /// Задерживает ли публикацию пакета ключ [key] (для тестов).
  @visibleForTesting
  bool isQueueKeyStaged(String key) => _stagingQueueKeys.contains(key);

  /// Сохраняет и публикует уже подготовленный [bundle] с фиксированными
  /// `eventId` и `storageKey`.
  ///
  /// Если запись оборвалась после сохранения журнала на диск, ключи пакета
  /// остаются в [_stagingQueueKeys] (фон их не отправляет), а повторный вызов
  /// с тем же [bundle] и `onlyIfMissing: true` либо проход очереди через
  /// [recoverPendingInspectionSubmissions] дораскладывает недостающее и
  /// открывает пакет отправке только после успешного удаления журнала.
  Future<void> enqueuePreparedInspectionSubmission(
    InspectionSubmissionBundle bundle, {
    required QueueStamp stamp,
    bool onlyIfMissing = false,
  }) =>
      _scanQueueLock.run(() async {
        final stagingKeys = _bundleQueueKeys(bundle);
        _activeStagingBundleIds.add(bundle.id);
        _stagingQueueKeys.addAll(stagingKeys);
        var journalSaved = stringBox.containsKey(bundle.storageKey);
        var published = false;
        try {
          if (!journalSaved) {
            await saveInspectionSubmissionBundle(bundle);
            journalSaved = true;
          }
          await _applyInspectionSubmissionBundle(
            bundle,
            stamp: stamp,
            onlyIfMissing: onlyIfMissing,
          );
          await stringBox.delete(bundle.storageKey);
          published = true;
        } finally {
          _activeStagingBundleIds.remove(bundle.id);
          if (published || !journalSaved) {
            _stagingQueueKeys.removeAll(stagingKeys);
          }
        }
      });

  /// Сохраняет пакет формы осмотра через персистентный журнал: сначала одной
  /// записью фиксируется весь пакет с постоянными ключами, затем он
  /// раскладывается по очередям наработки, заявок и осмотров (удерживая ключи
  /// в [_stagingQueueKeys], чтобы фон не подхватил половину пакета), и только
  /// после удаления записи журнала записи становятся доступны отправке. При
  /// остановке процесса посреди раскладки [recoverPendingInspectionSubmissions]
  /// доложит только недостающие части на старте, не затирая уже обработанные.
  Future<void> enqueueInspectionSubmission({
    required List<UsageUpdate> usageUpdates,
    required List<PeriodicTaskRequest> periodicTasks,
    required List<Scan> scans,
    QueueStamp? stamp,
  }) async {
    final effectiveStamp = stamp ?? queueStamp();
    final bundle = prepareInspectionSubmissionBundle(
      usageUpdates: usageUpdates,
      periodicTasks: periodicTasks,
      scans: scans,
      stamp: effectiveStamp,
    );
    await enqueuePreparedInspectionSubmission(bundle, stamp: effectiveStamp);
  }

  Future<void> _applyInspectionSubmissionBundle(
    InspectionSubmissionBundle bundle, {
    required QueueStamp stamp,
    required bool onlyIfMissing,
  }) async {
    for (final usage in bundle.usageUpdates) {
      final key = usage.key();
      if (onlyIfMissing &&
          (scanUsageBox.containsKey(key) ||
              scanUsagePendingBox.containsKey(key))) {
        continue;
      }
      await addUsageScan(usage, stamp: stamp);
    }
    for (final task in bundle.periodicTasks) {
      final key = task.key();
      if (onlyIfMissing &&
          (periodicTaskBox.containsKey(key) ||
              periodicTaskPendingBox.containsKey(key))) {
        continue;
      }
      await addPeriodicTask(task, stamp: stamp);
    }
    for (final scan in bundle.scans) {
      final key = scan.key();
      final taskUuid = scan.taskUuid;
      final hasTask = taskUuid != null && taskUuid.isNotEmpty;
      final revision = hasTask
          ? (bundle.taskClosedRevisions[taskUuid] ??
              scan.reviewRevision ??
              (isStaleCacheGeneration(stamp.generation)
                  ? 0
                  : taskBox.get(taskUuid)?.access?.reviewRevision ?? 0))
          : 0;
      final alreadyQueued =
          scanBox.containsKey(key) || scanPendingBox.containsKey(key);
      if (onlyIfMissing && alreadyQueued) {
        // Осмотр не перезаписываем (сохраняем его отказ/статус), но отдельно
        // дописываем отсутствующую отметку «закрыл я», если обрыв случился
        // между `scanBox.put` и `markTaskClosedLocally`.
        if (hasTask) {
          await _ensureTaskClosedMark(
            taskUuid,
            revision,
            stamp: stamp,
            accountScope: bundle.accountScope,
          );
        }
        continue;
      }
      await addScan(scan, stamp: stamp);
      if (hasTask) {
        await _ensureTaskClosedMark(
          taskUuid,
          revision,
          stamp: stamp,
          accountScope: bundle.accountScope,
        );
      }
    }
  }

  /// Дораскладывает пакеты отправки формы осмотра, прерванные остановкой
  /// приложения посреди записи ([enqueueInspectionSubmission]).
  ///
  /// Выполняется на старте до `assignQueueOwners()` и уборки фото, чтобы
  /// недостающие осмотры/заявки/наработка успели лечь в свои очереди, а их
  /// снимки не попали под удаление как осиротевшие. Уже существующие в
  /// основном или pending-боксе записи не перезаписываются, чтобы не затереть
  /// более свежее состояние очереди (например, сохранённую причину отказа),
  /// но отсутствующая отметка «закрыл я» для закрытой задачи дописывается.
  Future<int> recoverPendingInspectionSubmissions() async {
    final keys = [
      for (final key in stringBox.keys)
        if (key is String && key.startsWith(inspectionSubmissionBundlePrefix))
          key,
    ];
    if (keys.isEmpty) return 0;
    var recovered = 0;
    for (final key in keys) {
      final done = await _scanQueueLock.run(() async {
        final raw = stringBox.get(key);
        if (raw == null) return false;
        final bundle = InspectionSubmissionBundle.decode(raw);
        if (bundle == null) {
          _dataLog.warning('Повреждённый пакет отправки $key удалён из журнала');
          await stringBox.delete(key);
          return false;
        }
        if (_activeStagingBundleIds.contains(bundle.id)) return false;
        final sameOwner = bundle.ownerUuid == _currentUserUuid &&
            (bundle.ownerServer == null ||
                isSameServer(
                    stored: bundle.ownerServer!, current: API.baseUrl));
        final stamp = (
          owner: bundle.ownerUuid,
          server: bundle.ownerServer ?? API.baseUrl,
          // Локальные отметки задач текущей учётки ставим только если пакет
          // принадлежит ей же; иначе `-1` отложит отметку до открытия учётки
          // владельца и не тронет кэш другого обходчика.
          generation: sameOwner ? cacheGeneration : -1,
        );
        await _applyInspectionSubmissionBundle(
          bundle,
          stamp: stamp,
          onlyIfMissing: true,
        );
        await stringBox.delete(key);
        _stagingQueueKeys.removeAll(_bundleQueueKeys(bundle));
        return true;
      });
      if (done) recovered++;
    }
    return recovered;
  }

  /// Мягкая дораскладка пакетов, оставшихся в журнале после временной ошибки
  /// записи, в начале проходов очереди/ручной синхронизации: временный сбой
  /// Hive логируется и оставляет пакет в staging без падения прохода.
  Future<void> recoverPendingInspectionSubmissionsSafely() async {
    try {
      await recoverPendingInspectionSubmissions();
    } catch (e) {
      _dataLog.warning('Не удалось дораскладать пакет из журнала: $e');
    }
  }

  /// Задача ТО — та, закрытие которой сервер пересчитывает от счётчика.
  ///
  /// Признак берём у сервера (`periodic.isMaintenance`) и сохраняем в конце
  /// верхнеуровневого `TaskAdapter`, чтобы переименованные ТО распознавались
  /// даже после перезапуска без сети. Разбор по заголовку оставлен запасным
  /// для кэша прошлых версий (до первой синхронизации) и старых серверов без
  /// поля `is_maintenance`. Ошибиться здесь дорого: от этого зависит, уедет ли
  /// наработка вместе с закрытием ТО.
  bool isMaintenanceTask(Task? task) {
    final periodic = task?.periodicTask;
    if (periodic == null) return false;
    // Сервер сказал — окончательно, в том числе «нет» (ревью 01.12.2026):
    // обычная задача со словами «Техническое обслуживание» не должна ждать
    // наработку. Разбор по заголовку — только для данных старого сервера.
    if (periodic.maintenanceKnown) return periodic.isMaintenance;
    return periodic.isMaintenance ||
        periodic.title.contains('Техническое обслуживание');
  }

  Future<void> addUsageScan(UsageUpdate scan, {QueueStamp? stamp}) async {
    scan.ownerUuid ??= stamp == null ? _currentUserUuid : stamp.owner;
    scan.ownerServer ??= stamp?.server ?? API.baseUrl;
    await scanUsageBox.put(scan.key(), scan);
  }

  Future<void> addPeriodicTask(
    PeriodicTaskRequest taskRequest, {
    QueueStamp? stamp,
  }) async {
    taskRequest.ownerUuid ??= stamp == null ? _currentUserUuid : stamp.owner;
    taskRequest.ownerServer ??= stamp?.server ?? API.baseUrl;
    await periodicTaskBox.put(taskRequest.key(), taskRequest);
  }

  /// Кладёт обновлённый ремонт в бокс и освежает кэш в памяти. Нужен после
  /// операций над одним ремонтом (взять в работу, сохранить расход), чтобы не
  /// перекачивать весь список ради одной записи.
  ///
  /// Закрытый ремонт из кэша убираем: в нём живут только незакрытые
  /// ([Repair.isUnfinished]).
  ///
  /// [generation] передаёт экран, который получил ремонт с сервера: он
  /// запоминает поколение до запроса, и если за время запроса вошёл другой
  /// обходчик, чужой ремонт в его кэш не попадёт. Без него — запись сразу, как
  /// раньше (очередь отправки).
  ///
  /// [requestSeq] — номер, взятый [beginRepairRequest] **до** запроса, ответ
  /// которого записываем: из двух ответов о ремонте прав тот, чей запрос
  /// начался позже ([_writeRepair]). Без него — номер «сейчас», запись как
  /// самая свежая.
  Future<void> upsertRepair(
    Repair repair, {
    int? generation,
    int? requestSeq,
  }) async {
    final seq = requestSeq ?? beginRepairRequest();
    if (generation == null) return _writeRepair(repair, seq);
    await _commit(generation, 'Ремонт', () => _writeRepair(repair, seq));
  }

  /// Пишет [repair] в кэш — если в кэше о нём не данные запроса, начатого
  /// позже [seq].
  ///
  /// Номер — момент **начала** запроса, а не записи: поздний ответ карточки,
  /// запрошенной до начала синхронизации, старше её ответа, даже если лёг
  /// позже. По моменту записи он считался бы свежим, проход пропустил бы
  /// верный статус, а сдвинутый курсор уже не вернул бы его до полного
  /// прохода. Свежести ответа от сервера не взять: `updated_at` у ремонта нет.
  Future<void> _writeRepair(Repair repair, int seq) async {
    if (_isRepairNewerThan(repair.uuid, seq)) return;
    // Кэш держит незакрытые — с запланированными, см. [Repair.isUnfinished].
    if (repair.isUnfinished) {
      await repairBox.put(repair.uuid, repair);
    } else {
      await repairBox.delete(repair.uuid);
    }
    _repairSeqOf[repair.uuid] = seq;
    _repairs = repairBox.values.toList();
    _refreshActiveRepairsCount();
  }

  /// Счётчик начала запросов, чьи ответы ложатся в кэш ремонтов: точечных
  /// (создание, правка, карточка) и проходов синхронизации.
  int _repairRequestSeq = 0;

  /// Номер для запроса, ответ которого ляжет в кэш ремонтов, — брать **до**
  /// отправки, там же, где поколение кэша.
  int beginRepairRequest() => ++_repairRequestSeq;

  /// Ремонт → номер запроса, чьи данные о нём сейчас в кэше (или чьё
  /// удаление). Ремонтов у обходчика единицы — таблица живёт до смены
  /// аккаунта: чистить её по окончании проходов нельзя, иначе поздний ответ
  /// старого запроса снова прошёл бы.
  final Map<String, int> _repairSeqOf = {};

  /// О ремонте [uuid] в кэше данные запроса, начатого позже [seq]: ответ с
  /// номером [seq] о нём устарел — ни писать, ни удалять. Например, черновик
  /// создал ремонт после начала полной выгрузки и сразу удалился, а выгрузка
  /// о ремонте не знает.
  bool _isRepairNewerThan(String uuid, int seq) =>
      (_repairSeqOf[uuid] ?? 0) > seq;

  /// Uuid оборудования справочника — для [isTaskEquipmentKnown].
  ///
  /// Набор пересобирается, только когда список [_inventoryRecords] заменили:
  /// фильтр задач зовётся на каждую задачу каждого прохода, а справочник
  /// меняется редко.
  Set<String> get _knownEquipmentUuids {
    if (!identical(_knownEquipmentOf, _inventoryRecords)) {
      _knownEquipmentOf = _inventoryRecords;
      _knownEquipmentCache = {
        for (final record in _inventoryRecords) record.uuid,
      };
    }
    return _knownEquipmentCache;
  }

  List<InventoryRecord>? _knownEquipmentOf;
  Set<String> _knownEquipmentCache = const {};

  void updateInventoryRecords() async {
    _inventoryRecords = inventoryBox.values.toList();
    inventoryRevision.value++;
  }

  /// Ревизия того, что решает состав списков оборудования: самого
  /// справочника и помещений своих подразделений ([myLocationUuids]).
  ///
  /// Открытый экран без неё не узнал бы о синхронизации: пока помещения не
  /// загружены, фильтр «Моё подразделение» показывает всё, а пришли они —
  /// экран продолжал бы держать чужое оборудование до повторного открытия.
  /// Та же механика, что у [sparePartsRevision] и [repairsRevision].
  final ValueNotifier<int> inventoryRevision = ValueNotifier<int>(0);

  /// Растёт, когда проход задач записан целиком: плашка «данные не
  /// загружены» ([hasTaskData]) перерисовывается и по задачам.
  final ValueNotifier<int> tasksRevision = ValueNotifier<int>(0);

  /// Последний проход справочника оборудования / задач в этом сеансе упал —
  /// для итога ручной синхронизации (ревью 01.12.2026): оборудование могло
  /// загрузиться, а задачи — нет, и «успешно» обмануло бы обходчика перед
  /// уходом без связи.
  bool equipmentSyncFailed = false;
  bool tasksSyncFailed = false;
  bool pprSyncFailed = false;
  bool sparePartsSyncFailed = false;
  bool repairsSyncFailed = false;

  /// Порог эскалации устойчивых внутренних ошибок сервера (`500` /
  /// `FormatException` / невалидный 2xx): минимум [maxConsecutiveOutboxFailures]
  /// неудач И не меньше [minOutboxEscalationWindow] с первой неудачи.
  /// Временные сбои шлюза и деплоя (`502`, `503`, `504`, `408`, `429`, `409`)
  /// сюда не попадают и никогда не переводят очередь в «отклонённые».
  static const int maxConsecutiveOutboxFailures = 5;
  static const Duration minOutboxEscalationWindow = Duration(minutes: 30);
  @visibleForTesting
  DateTime Function() outboxClock = DateTime.now;
  final Map<String, ({int count, DateTime firstAt})> _usageFailureState = {};
  final Map<String, ({int count, DateTime firstAt})> _periodicTaskFailureState =
      {};
  final Map<String, ({int count, DateTime firstAt})> _scanFailureState = {};
  final Map<String, ({int count, DateTime firstAt})>
      _pendingRepairFailureState = {};
  final Map<String, ({int count, DateTime firstAt})>
      _pendingRepairUpdateFailureState = {};

  /// Устаревшее поле в памяти — сохранено только для совместимости с тестами;
  /// в бою события восстановления хранятся на диске ([StorageRecoveryJournal]).
  String? pendingStorageRecoveryNotice;

  /// Неподтверждённые пользователем события восстановления хранилища (A3).
  List<StorageRecoveryEvent> get pendingStorageRecoveryEvents =>
      StorageRecoveryJournal.loadUnacknowledged(
        hiveDir: storageRecoveryDir,
        stringBox: stringBox,
      );

  /// Текст предупреждения о неподтверждённых событиях восстановления (не
  /// сбрасывает статус — снятие происходит только после явного подтверждения
  /// через [acknowledgeStorageRecoveryEvents]).
  String? peekStorageRecoveryNotice() {
    final events = pendingStorageRecoveryEvents;
    if (events.isNotEmpty) {
      return StorageRecoveryJournal.formatNotice(events);
    }
    return pendingStorageRecoveryNotice;
  }

  /// Подтверждает показ предупреждения пользователю и сохраняет отметку на
  /// диске. Карантин вложений ремонтов A2 (`RepairPhotoQuarantine`) при этом
  /// не снимается.
  Future<void> acknowledgeStorageRecoveryEvents(
    Iterable<String> eventIds,
  ) async {
    pendingStorageRecoveryNotice = null;
    await StorageRecoveryJournal.acknowledge(
      eventIds,
      hiveDir: storageRecoveryDir,
      stringBox: stringBox,
    );
  }

  String? consumeStorageRecoveryNotice() {
    final notice = pendingStorageRecoveryNotice;
    pendingStorageRecoveryNotice = null;
    return notice;
  }

  /// Оборудование по локальному `id`. `null` — его нет в справочнике.
  ///
  /// Отдельный метод, потому что маршрут `/details/:index` ищет именно по
  /// `id`, а найтись оборудование может не всегда: его удалили на сервере, и
  /// синхронизация перезаписала бокс, пока экран был открыт или пока
  /// пользователь шёл по ссылке из пуш-уведомления.
  InventoryRecord? equipmentById(int id) {
    for (final record in _inventoryRecords) {
      if (record.id == id) return record;
    }
    return null;
  }

  /// Удалённое в вебе оборудование, по которому у обходчика остались взятые
  /// задачи ([isTaskEquipmentShown]) — записи для «Задач»
  /// ([removedEquipmentRecords]). Кэш очередей сбрасывает вызывающий, как и
  /// для [getTasksForMachine].
  List<InventoryRecord> get removedTaskEquipment {
    final tasksInScans = _scannedTaskUuids();
    return removedEquipmentRecords(
      taskBox.values.where((task) => _isTaskAvailable(task, tasksInScans)),
      knownEquipment: _knownEquipmentUuids,
    );
  }

  /// Запись [removedTaskEquipment] по uuid оборудования. `null` — такого нет.
  InventoryRecord? removedTaskEquipmentByUuid(String uuid) {
    invalidateScanTaskCache();
    for (final record in removedTaskEquipment) {
      if (record.uuid == uuid) return record;
    }
    return null;
  }

  /// Оборудование, удаление или списание которого подтвердил сервер:
  /// `deleted` синхронизации справочника и список `archived=true`
  /// (`DataProviderSync._loadArchivedEquipmentIfNeeded`). Набор аккаунта —
  /// [clearCachedData] его стирает.
  ///
  /// Кэш по сохранённой строке: фильтр задач спрашивает набор на каждую
  /// задачу каждого прохода, а меняется он редко.
  Set<String> get removedEquipmentUuids {
    final raw = accountStateBox.get(_removedEquipmentKey);
    if (!identical(raw, _removedEquipmentRaw)) {
      _removedEquipmentRaw = raw;
      _removedEquipmentCache = _decodeUuidSet(raw);
    }
    return _removedEquipmentCache;
  }

  String? _removedEquipmentRaw;
  Set<String> _removedEquipmentCache = const {};

  static Set<String> _decodeUuidSet(String? raw) {
    if (raw == null || raw.isEmpty) return const {};
    try {
      final data = jsonDecode(raw);
      return data is List ? {for (final item in data) '$item'} : const {};
    } catch (_) {
      return const {};
    }
  }

  /// Обновляет [removedEquipmentUuids] по ответу синхронизации справочника
  /// ([updateRemovedEquipment]).
  Future<void> rememberRemovedEquipment({
    required Iterable<String> deleted,
    required Iterable<String> restored,
  }) async {
    final before = removedEquipmentUuids;
    final after =
        updateRemovedEquipment(before, deleted: deleted, restored: restored);
    if (after.length == before.length && after.containsAll(before)) return;
    await (after.isEmpty
        ? accountStateBox.delete(_removedEquipmentKey)
        : accountStateBox.put(_removedEquipmentKey, jsonEncode(after.toList())));
    // Набор решает, какие взятые задачи видны в «Задачах»: открытый список
    // должен перестроиться. Архив грузится уже после прохода справочника,
    // и его собственная ревизия к этому моменту уже сдвинута.
    inventoryRevision.value++;
  }

  static const String _removedEquipmentKey = 'equipment_removed_uuids';

  /// Список списанного (`archived=true`) для текущего справочника уже
  /// загружен. Стирают полный проход справочника ([markArchivedEquipmentStale])
  /// и смена аккаунта ([clearCachedData]); у установок прошлой версии отметки
  /// нет — архив подтянется при первой же синхронизации.
  bool get isArchivedEquipmentLoaded =>
      accountStateBox.get(_archivedLoadedKey) == '1';

  Future<void> markArchivedEquipmentLoaded() =>
      accountStateBox.put(_archivedLoadedKey, '1');

  Future<void> markArchivedEquipmentStale() =>
      accountStateBox.delete(_archivedLoadedKey);

  static const String _archivedLoadedKey = 'equipment_archived_loaded';

  /// Отправляет смену состояния оборудования на сервер и обновляет
  /// локальную запись в Hive. Обработку ошибок (UI/снекбары) оставляем
  /// вызывающему — он ловит исключения этого метода.
  ///
  /// Ключ — на нажатие (бэкенд `81f644c`). Ответ потерялся — один повтор тем
  /// же ключом: сервер, уже сменивший состояние, ответит прежним результатом,
  /// а обходчик не увидит ошибку по сделанному ([isLostResponseError]).
  Future<void> updateEquipmentState(String equipmentUuid, String state) async {
    final generation = cacheGeneration;
    // Сессия — до запроса: повтор после обрыва ушёл бы с токеном того, кто
    // успел войти вместо нажавшего.
    final session = _accessSession;
    final key = newIdempotencyKey();
    try {
      await api.updateEquipmentState(equipmentUuid, state,
          idempotencyKey: key);
    } catch (error) {
      if (!isLostResponseError(error)) rethrow;
      if (session != _accessSession || isStaleCacheGeneration(generation)) {
        rethrow;
      }
      // Обрыв посреди обмена ставит окно «сервер не отвечает», и повтор упал
      // бы сразу, не уйдя в сеть. Обходчик нажал сам — идём честно.
      API.retryConnectionNow();
      await api.updateEquipmentState(equipmentUuid, state,
          idempotencyKey: key);
    }
    // Через очередь фиксации, как и синхронизация: иначе правка могла бы
    // лечь посреди полной перезаписи справочника — или в кэш уже другого
    // обходчика.
    await _commit(generation, 'Состояние оборудования', () async {
      for (var key in inventoryBox.keys) {
        final record = inventoryBox.get(key);
        if (record != null && record.uuid == equipmentUuid) {
          await inventoryBox.put(key, record.copyWith(state: state));
          updateInventoryRecords();
          break;
        }
      }
    });
  }

  /// Событие потока `equipment_changed` (бэкенд `8a88247`): ремонт сменил
  /// состояние оборудования — запланированный стартовал по расписанию, ремонт
  /// перенесли, закрыли или удалили. Обновляет запись справочника без
  /// синхронизации: `state`, `has_open_repair` (открытые + на рассмотрении)
  /// и счётчики незакрытых ремонтов.
  ///
  /// Пропущенное событие догонит обычная синхронизация справочника: сервер в
  /// этот момент двигает `updated_at` оборудования. Оборудования нет в
  /// справочнике (не наше) — ничего не делаем.
  Future<void> applyEquipmentChanged(Map<String, dynamic> data) async {
    final uuid = (data['equipment_uuid'] ?? data['entity_uuid'])?.toString();
    if (uuid == null || uuid.isEmpty) return;
    final open = InventoryRecord.unfinishedCount(data, 'open');
    final underReview = InventoryRecord.unfinishedCount(data, 'under_review');
    final state = data['state'];
    final generation = cacheGeneration;
    var changed = false;
    await _commit(generation, 'Событие оборудования', () async {
      for (final key in inventoryBox.keys) {
        final record = inventoryBox.get(key);
        if (record == null || record.uuid != uuid) continue;
        await inventoryBox.put(
          key,
          record.copyWith(
            // `state: null` в событии — состояния у оборудования больше нет
            // (закрыли последний ремонт, а до него состояния не было): снимаем,
            // иначе пилюля держала бы «В ремонте». Ключа нет — не трогаем.
            state: state is String && state.isNotEmpty ? state : null,
            clearState: data.containsKey('state') &&
                (state == null || (state is String && state.isEmpty)),
            hasOpenRepair: open == null ? null : open + (underReview ?? 0) > 0,
            unfinishedScheduled: InventoryRecord.unfinishedCount(
              data,
              'scheduled',
            ),
            unfinishedOpen: open,
            unfinishedUnderReview: underReview,
          ),
        );
        updateInventoryRecords();
        // Номер события — чтобы сверить с началом идущей синхронизации
        // ([_withFresherEquipmentEvent]). Номер, а не время: два вызова
        // `DateTime.now()` подряд могут совпасть, номер растёт строго.
        _equipmentEventSeqOf[uuid] = ++_equipmentEventSeq;
        changed = true;
        break;
      }
    });
    if (!changed) return;
    lastChangedEquipmentUuid = uuid;
    equipmentEvents.value++;
  }

  /// Номер последнего применённого события `equipment_changed` — растёт на
  /// каждое. Проход справочника запоминает его до запроса
  /// ([_withFresherEquipmentEvent]).
  int _equipmentEventSeq = 0;

  /// Оборудование → номер события, последним обновившего его запись.
  /// Сбрасывается вместе с кэшем при смене аккаунта и чистится по мере того,
  /// как заканчиваются проходы справочника ([endInventoryEventWindow]).
  final Map<String, int> _equipmentEventSeqOf = {};

  /// Номера событий на начало идущих проходов справочника. Проходы могут
  /// идти и параллельно — поэтому список, а не одно число.
  final List<int> _inventoryPassesFrom = [];

  /// Начало прохода справочника: номер событий, с которым сравнивать ответ
  /// ([_withFresherEquipmentEvent]). Парный вызов — [endInventoryEventWindow].
  int beginInventoryEventWindow() {
    _inventoryPassesFrom.add(_equipmentEventSeq);
    return _equipmentEventSeq;
  }

  /// Конец прохода, начатого с номером [from]. Отметки событий, не новее
  /// начала самого раннего из идущих проходов, больше никому не нужны:
  /// следующий проход начнётся с номера не меньше нынешнего. Идущих нет —
  /// не нужна ни одна.
  void endInventoryEventWindow(int from) {
    _inventoryPassesFrom.remove(from);
    if (_inventoryPassesFrom.isEmpty) {
      _equipmentEventSeqOf.clear();
      return;
    }
    final earliest = _inventoryPassesFrom.reduce((a, b) => a < b ? a : b);
    _equipmentEventSeqOf.removeWhere((_, seq) => seq <= earliest);
  }

  /// [incoming] из ответа синхронизации, запрошенного при номере событий
  /// [requestedSeq], — но с состоянием, `hasOpenRepair` и счётчиками ремонтов
  /// из кэша, если событие `equipment_changed` обновило запись **после**
  /// начала запроса.
  ///
  /// Иначе задержавшийся ответ вернул бы прежнее («В работе» вместо «В
  /// ремонте») поверх свежего события: поколение кэша защищает только от
  /// смены аккаунта. Сравниваются номера событий, а не время: часы телефона
  /// могут дать одно значение началу запроса и событию, номер — нет. Прочие
  /// поля — из ответа: событие их не касается.
  InventoryRecord _withFresherEquipmentEvent(
    InventoryRecord incoming,
    int requestedSeq,
  ) {
    final eventSeq = _equipmentEventSeqOf[incoming.uuid];
    if (eventSeq == null || eventSeq <= requestedSeq) return incoming;
    final cached = inventoryBox.get(incoming.uuid);
    if (cached == null) return incoming;
    return incoming.copyWith(
      state: cached.state,
      clearState: cached.state == null,
      hasOpenRepair: cached.hasOpenRepair,
      unfinishedScheduled: cached.unfinishedScheduled,
      unfinishedOpen: cached.unfinishedOpen,
      unfinishedUnderReview: cached.unfinishedUnderReview,
    );
  }

  /// Оборудование последнего события `equipment_changed` — его экран
  /// перечитывает пилюлю и блок незакрытых ремонтов ([equipmentEvents]).
  String? lastChangedEquipmentUuid;

  /// Счётчик событий `equipment_changed`: открытый экран оборудования
  /// слушает его и обновляется, если событие про него
  /// ([lastChangedEquipmentUuid]). Не [inventoryRevision]: тот двигает и
  /// каждая синхронизация, а блок ремонтов перечитывать на каждую незачем.
  final ValueNotifier<int> equipmentEvents = ValueNotifier<int>(0);

  String periodRealName(String periodName) {
    for (final rule in periodicityRuleBox.values) {
      if (rule.value == periodName) return rule.displayName;
    }
    if (periodName == 'custom') return 'По интервалу';
    return periodName;
  }

  List<TypicalProblem> getTypicalProblemsForMachine(String machineUUID) {
    return typicalProblemBox.values
        .where((problem) => problem.equipmentUUID == machineUUID)
        .toList();
  }

  /// Задачи, по которым осмотр уже снят и лежит в очереди отправки, — их не
  /// показываем как активные.
  ///
  /// Набор кэшируется: экран задач спрашивает задачи по каждой единице
  /// оборудования, и пересобирать его из двух боксов на каждый вызов значило
  /// бы проходить очереди сотни раз подряд.
  ///
  /// Кэш живёт ровно одно построение списка — экран сбрасывает его сам через
  /// [invalidateScanTaskCache] перед проходом. Ловить каждую запись в очередь
  /// было бы хрупко: мест много, и забытое дало бы задачу-призрак, которая не
  /// исчезает после снятого осмотра.
  Map<String, String?>? _scanTaskUuidsCache;

  void invalidateScanTaskCache() {
    _scanTaskUuidsCache = null;
    _scanTaskOwnersCache = null;
  }

  // Получение задач для машины
  List<Task> getTasksForMachine(String machineUUID) {
    // Demo mode: return predefined tasks without real data access
    if (machineUUID == 'demo-onboarding-conveyor') {
      final userUuid = GlobalState.authUser?.uuid ?? 'demo-user';
      return [
        Task(
          uuid: 'demo-task-inspection',
          resultStatus: 'open',
          targetType: 'check',
          periodicTask: null,
          equipmentUuid: machineUUID,
          roles: [],
          comment: 'Плановый технический осмотр конвейерной ленты',
          responsibleUser: ResponsibleUser(id: 0, uuid: userUuid),
          photos: [],
        ),
        Task(
          uuid: 'demo-task-lubrication',
          resultStatus: 'open',
          targetType: 'check',
          periodicTask: null,
          equipmentUuid: machineUUID,
          roles: [],
          comment: 'Смазка подшипников и направляющих роликов',
          responsibleUser: ResponsibleUser(id: 0, uuid: userUuid),
          photos: [],
        ),
      ];
    }
    final tasksInScans = _scannedTaskUuids();
    return taskBox.values
        .where((task) => task.equipmentUuid == machineUUID)
        .where((x) => _isTaskAvailable(x, tasksInScans))
        .toList();
  }

  /// Задачи актуального ППР, доступные текущему пользователю. Фильтр тот же,
  /// что и в [getTasksForMachine] — просто отбор идёт не по оборудованию, а
  /// по составу ППР (осмотры его периодических задач).
  List<Task> getTasksForPpr(String pprUuid) {
    final matched = activePprs.where((p) => p.uuid == pprUuid).toList();
    if (matched.isEmpty || matched.first.inspectionUuids.isEmpty) {
      return [];
    }
    final ppr = matched.first;
    final tasksInScans = _scannedTaskUuids();
    final tasks = taskBox.values
        .where((task) => ppr.inspectionUuids.contains(task.uuid))
        .where((task) => _isTaskAvailable(task, tasksInScans))
        .toList();
    tasks.sort((a, b) {
      final byEquipment = (a.periodicTask?.equipment.name ?? '')
          .toLowerCase()
          .compareTo((b.periodicTask?.equipment.name ?? '').toLowerCase());
      if (byEquipment != 0) return byEquipment;
      return (a.periodicTask?.title ?? '')
          .toLowerCase()
          .compareTo((b.periodicTask?.title ?? '').toLowerCase());
    });
    return tasks;
  }

  /// UUID осмотров, по которым уже есть скан (отправленный или в очереди) —
  /// такие задачи в списках не показываем.
  ///
  /// Результат кэшируется: экран задач спрашивает задачи по каждой единице
  /// оборудования, а экран ППР — по каждому ППР, и пересобирать набор из
  /// двух боксов на каждый вызов значило бы проходить очереди сотни раз
  /// подряд. Кэш живёт ровно одно построение списка — экран сбрасывает его
  /// сам через [invalidateScanTaskCache] перед проходом. Ловить каждую запись
  /// в очередь было бы хрупко: мест много, и забытое дало бы задачу-призрак,
  /// которая не исчезает после снятого осмотра.
  ///
  /// Осмотры других обходчиков **этого** сервера учитываются намеренно:
  /// задачу, закрытую неотправленным осмотром коллеги, иначе закрыли бы
  /// дважды. Кроме задачи, лично назначенной вошедшему
  /// ([_assignedToMeDespiteColleagueScan]): её переназначили на него, и
  /// осмотр коллеги её уже не закроет. Чужие отклонённые и ничьи осмотры —
  /// тоже нет: сами они не уйдут (ревью 01.12.2026).
  /// осмотр коллеги её уже не закроет. Осмотры **другого** сервера — нет
  /// ([isQueueRecordForServer]): у
  /// копии базы uuid задач совпадают, и неотправленный осмотр стенда A прятал
  /// бы ту же задачу на B, хотя там её никто не выполнял.
  @visibleForTesting
  Set<String> get scannedTaskUuids => {
        for (final uuid in _scannedTaskUuids().values)
          if (uuid != null) uuid,
      };

  Map<String, String?> _scannedTaskUuids() {
    final cached = _scanTaskUuidsCache;
    if (cached != null) return cached;
    final Map<String, String?> tasksInScans = {};
    final Map<String, Set<String>> owners = {};
    for (final box in [scanBox, scanPendingBox]) {
      for (final scan in box.values) {
        if (!isQueueRecordForServer(scan.ownerServer, API.baseUrl)) continue;
        // Чужой осмотр, который уже не уйдёт сам, задачу не держит (ревью
        // 01.12.2026): отклонённый ждёт решения коллеги, ничей — владельца,
        // которого может не быть, а владелец `login:<логин>` не подтверждён
        // сервером (вход без uuid, перенос на uuid не подтвердился). На
        // сервере задача открыта, и у вошедшего она была бы скрыта навсегда.
        if (!isMine(scan) && _cannotLeaveOnItsOwn(scan)) {
          continue;
        }
        tasksInScans[scan.taskUuid ?? ''] = scan.taskUuid;
        (owners[scan.taskUuid ?? ''] ??= {}).add(scan.ownerUuid ?? '');
      }
    }
    _scanTaskUuidsCache = tasksInScans;
    _scanTaskOwnersCache = owners;
    return tasksInScans;
  }

  /// Чужой осмотр сам уже не уйдёт: отклонён, без владельца или владелец не
  /// подтверждён сервером (`login:<логин>`).
  static bool _cannotLeaveOnItsOwn(Scan scan) {
    final owner = (scan.ownerUuid ?? '').trim();
    return scan.isRejected || owner.isEmpty || owner.startsWith('login:');
  }

  /// Чьи неотправленные осмотры закрывают задачу — к [_scannedTaskUuids].
  Map<String, Set<String>>? _scanTaskOwnersCache;

  /// Задачу прячет неотправленный осмотр **коллеги**, а она лично назначена
  /// вошедшему (ревью 01.12.2026). А выполнил осмотр без сети, администратор
  /// переназначил ещё открытую на сервере задачу на Б — у Б она должна быть
  /// видна: осмотр А сервер уже не примет как закрытие его задачи.
  bool _assignedToMeDespiteColleagueScan(Task task) {
    final me = _currentUserUuid;
    if (me == null) return false;
    final assignedToMe = task.access?.inspectorUuid == me ||
        task.responsibleUser?.uuid == me;
    if (!assignedToMe) return false;
    _scannedTaskUuids();
    final owners = _scanTaskOwnersCache?[task.uuid] ?? const <String>{};
    return !owners.contains(me);
  }

  /// Показывать ли задачу текущему пользователю: не закрыта локально,
  /// плановая — в его области и выполнима ([isScheduledTaskAvailable]),
  /// назначенная — ему и выполнима ([isOpenTaskActionable]), возвращённая на
  /// доработку — её исполнителю ([isReturnedTaskAvailable]).
  ///
  /// Задача без [Task.access] — запись прошлой версии приложения, до первой
  /// синхронизации: для неё прежнее правило по должности. Оно не видит
  /// общих задач и задач обходчика без направления, но ничего чужого не
  /// показывает — а синхронизация заменит такие записи через минуту.
  /// Задачу прячет неотправленный осмотр в очереди: свой или коллеги на этом
  /// сервере — кроме задачи, лично назначенной вошедшему, когда осмотр не
  /// его ([_assignedToMeDespiteColleagueScan]).
  @visibleForTesting
  bool isTaskHiddenByQueuedScan(Task task) =>
      _scannedTaskUuids().containsKey(task.uuid) &&
      !_assignedToMeDespiteColleagueScan(task);

  bool _isTaskAvailable(Task task, Map<String, String?> tasksInScans) {
    if ((tasksInScans.containsKey(task.uuid) &&
            !_assignedToMeDespiteColleagueScan(task)) ||
        isTaskClosedLocally(task.uuid, access: task.access)) {
      return false;
    }
    final user = GlobalState.authUser;
    if (user == null) {
      return false;
    }
    final access = task.access;
    // Оборудование удалили в вебе — видна только взятая этим обходчиком
    // задача, чтобы он мог её завершить ([isTaskEquipmentShown]).
    if (!isTaskEquipmentShown(
      equipmentUuid: task.equipmentUuid,
      knownEquipmentUuids: _knownEquipmentUuids,
      confirmedRemoved: removedEquipmentUuids,
      takenByMe: user.uuid.isNotEmpty && access?.inspectorUuid == user.uuid,
    )) {
      return false;
    }
    if (task.resultStatus == "scheduled") {
      // Осмотр без периодической задачи (её удалили) ролей не несёт —
      // показывать его некому. Раньше здесь падал `!`.
      final periodicTask = task.periodicTask;
      if (periodicTask == null) return false;
      // Шаблон каталога ППР (`task_kind == 'ppr'`, `feat/shifts`) имеет
      // `periodicity_rule == 'once'`, но вне активного ППР как обычная
      // периодическая задача не показывается (и сервер запрещает POST по нему).
      // Проверяем принадлежность к активному ППР только когда локальный список
      // ППР авторитетен: у роли без `ppr.view` или после сбоя `syncPpr` список
      // ППР пуст/устарел, хотя сервер выдал задачу по `tasks.view` +
      // `tasks.execute`.
      if (periodicTask.isPprTemplate &&
          _isPprListAuthoritative &&
          pprForTask(task) == null) {
        return false;
      }
      if (access != null) {
        return isScheduledTaskAvailable(
          access,
          userUuid: user.uuid,
          profile: accessProfile.value,
        );
      }
      return periodicTask.customRoles
              .where((role) => role.id == user.customRoleId)
              .length >
          0;
    } else if (task.resultStatus == "open") {
      return isOpenTaskAvailable(
        responsibleUuid: task.responsibleUser?.uuid,
        access: access,
        userUuid: user.uuid,
      );
    } else if (task.resultStatus == "closed") {
      // Закрытая приходит только одна — возвращённая на доработку.
      return access != null &&
          isReturnedTaskAvailable(access, userUuid: user.uuid);
    } else {
      return false;
    }
  }

  String getUsageUnitDisplayName(String value) {
    return _usageUnits
        .where((unit) => unit.value == value)
        .toList()[0]
        .displayName;
  }

  String getUsageUnitShortName(String value) {
    return _usageUnits
        .where((unit) => unit.value == value)
        .toList()[0]
        .shortName;
  }

  /// Безопасный поиск полного названия единицы наработки (не бросает на пустом
  /// справочнике).
  String? usageUnitDisplayNameOrNull(String unitType) {
    for (final unit in _usageUnits) {
      if (unit.value == unitType) return unit.displayName;
    }
    for (final unit in usageUnitBox.values) {
      if (unit.value == unitType) return unit.displayName;
    }
    return null;
  }

  /// Безопасный поиск краткого обозначения единицы наработки.
  String? usageUnitShortNameOrNull(String unitType) {
    for (final unit in _usageUnits) {
      if (unit.value == unitType) return unit.shortName;
    }
    for (final unit in usageUnitBox.values) {
      if (unit.value == unitType) return unit.shortName;
    }
    return null;
  }

  /// Название параметра наработки и краткая единица по локальному кэшу
  /// оборудования (`inventoryRecords -> usageParameters`). Не возвращает сырой
  /// UUID: если параметра в кэше уже нет, оба поля равны `null`.
  ({String? name, String? shortUnit}) usageParameterInfo({
    String? equipmentUuid,
    required String parameterUuid,
  }) {
    UsageParameter? found;
    if (equipmentUuid != null && equipmentUuid.isNotEmpty) {
      for (final record in _inventoryRecords) {
        if (record.uuid != equipmentUuid) continue;
        for (final param in record.usageParameters) {
          if (param.uuid == parameterUuid) {
            found = param;
            break;
          }
        }
        break;
      }
    }
    if (found == null) {
      outer:
      for (final record in _inventoryRecords) {
        for (final param in record.usageParameters) {
          if (param.uuid == parameterUuid) {
            found = param;
            break outer;
          }
        }
      }
    }
    if (found == null) return (name: null, shortUnit: null);
    return (
      name: usageUnitDisplayNameOrNull(found.unitType),
      shortUnit: usageUnitShortNameOrNull(found.unitType),
    );
  }

  /// Название типовой неисправности по её UUID из локального кэша.
  String? typicalProblemTitleByUuid(String uuid) {
    for (final problem in _typicalProblems) {
      if (problem.uuid == uuid) return problem.title;
    }
    for (final problem in typicalProblemBox.values) {
      if (problem.uuid == uuid) return problem.title;
    }
    return null;
  }

  String? getEquipmentStateName(String stateCode) {
    return _equipmentState?.getStateName(stateCode);
  }
}

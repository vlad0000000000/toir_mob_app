import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:qr_scan_industry/src/model/access_profile.dart';

/// Зафиксированный HTTP-запрос, пришедший в [FakeSampoBackend].
class RecordedRequest {
  final String method;
  final String path;
  final Map<String, List<String>> queryParametersAll;
  final Map<String, String> headers;
  final List<int> bodyBytes;

  RecordedRequest({
    required this.method,
    required this.path,
    required this.queryParametersAll,
    required this.headers,
    required this.bodyBytes,
  });

  String get bodyText => utf8.decode(bodyBytes, allowMalformed: true);

  Object? get jsonBody {
    if (bodyBytes.isEmpty) return null;
    try {
      return jsonDecode(bodyText);
    } catch (_) {
      return null;
    }
  }

  String? header(String name) => headers[name.toLowerCase()];

  /// Извлекает текстовые поля из `multipart/form-data` запроса.
  Map<String, String> get multipartFields => _parseMultipart().fields;

  /// Извлекает загруженные файлы из `multipart/form-data` запроса в порядке передачи.
  List<({String name, String? filename, List<int> bytes})> get multipartFiles =>
      _parseMultipart().files;

  ({
    Map<String, String> fields,
    List<({String name, String? filename, List<int> bytes})> files,
  }) _parseMultipart() {
    final fields = <String, String>{};
    final files = <({String name, String? filename, List<int> bytes})>[];
    final ct = header('content-type') ?? '';
    final match = RegExp(r'boundary=([^;\s]+)').firstMatch(ct);
    if (match == null || bodyBytes.isEmpty) {
      return (fields: fields, files: files);
    }
    var boundary = match.group(1)!;
    if (boundary.startsWith('"') && boundary.endsWith('"')) {
      boundary = boundary.substring(1, boundary.length - 1);
    }
    final delimiter = ascii.encode('--$boundary');
    final headerEnd = [13, 10, 13, 10]; // \r\n\r\n

    int indexOfSeq(List<int> haystack, List<int> needle, int start) {
      outer:
      for (var i = start; i <= haystack.length - needle.length; i++) {
        for (var j = 0; j < needle.length; j++) {
          if (haystack[i + j] != needle[j]) continue outer;
        }
        return i;
      }
      return -1;
    }

    var pos = indexOfSeq(bodyBytes, delimiter, 0);
    while (pos != -1) {
      pos += delimiter.length;
      if (pos + 2 <= bodyBytes.length &&
          bodyBytes[pos] == 45 &&
          bodyBytes[pos + 1] == 45) {
        break; // --boundary--
      }
      if (pos + 2 <= bodyBytes.length &&
          bodyBytes[pos] == 13 &&
          bodyBytes[pos + 1] == 10) {
        pos += 2;
      }
      final next = indexOfSeq(bodyBytes, delimiter, pos);
      if (next == -1) break;
      var partEnd = next;
      if (partEnd >= 2 &&
          bodyBytes[partEnd - 2] == 13 &&
          bodyBytes[partEnd - 1] == 10) {
        partEnd -= 2;
      }
      final hEnd = indexOfSeq(bodyBytes, headerEnd, pos);
      if (hEnd != -1 && hEnd < partEnd) {
        final headerText = utf8.decode(bodyBytes.sublist(pos, hEnd));
        final content = bodyBytes.sublist(hEnd + 4, partEnd);
        final nameMatch = RegExp(r'name="([^"]+)"').firstMatch(headerText);
        final fileMatch = RegExp(r'filename="([^"]*)"').firstMatch(headerText);
        if (nameMatch != null) {
          final name = nameMatch.group(1)!;
          if (fileMatch != null) {
            files.add((
              name: name,
              filename: fileMatch.group(1),
              bytes: content,
            ));
          } else {
            fields[name] = utf8.decode(content, allowMalformed: true);
          }
        }
      }
      pos = next;
    }
    return (fields: fields, files: files);
  }
}

/// Программируемый разовый HTTP-ответ для инъекции ошибок/краевых сценариев.
class FakeHttpResponse {
  final int statusCode;
  final Object? body;
  final Map<String, String> headers;

  const FakeHttpResponse({
    required this.statusCode,
    this.body,
    this.headers = const {},
  });

  factory FakeHttpResponse.json(
    int statusCode,
    Object payload, {
    Map<String, String> headers = const {},
  }) =>
      FakeHttpResponse(
        statusCode: statusCode,
        body: jsonEncode(payload),
        headers: {
          'content-type': 'application/json; charset=utf-8',
          ...headers,
        },
      );
}

/// Учётная запись пользователя на [FakeSampoBackend].
class FakeBackendUser {
  final String uuid;
  final String username;
  final String password;
  final String baseRole;
  final String fullName;
  final int companyId;
  final String companyName;
  Set<String> permissions;
  bool roleActive;
  String? roleUuid;
  String roleName;
  String? directionUuid;
  String directionName;
  int customRoleId;
  List<Map<String, dynamic>> divisions;
  String accessVersion;

  FakeBackendUser({
    required this.uuid,
    required this.username,
    required this.password,
    this.baseRole = 'walker',
    this.fullName = 'Иванов Иван',
    this.companyId = 1,
    this.companyName = 'Тестовый завод',
    Set<String>? permissions,
    this.roleActive = true,
    this.roleUuid = 'role-walker-1',
    this.roleName = 'Обходчик',
    this.directionUuid = 'dir-mech-1',
    this.directionName = 'Механика',
    this.customRoleId = 10,
    this.divisions = const [],
    this.accessVersion = 'v1',
  }) : permissions = permissions ?? defaultWalkerPermissions();

  static Set<String> defaultWalkerPermissions() => {
        Perm.tasksView,
        Perm.tasksExecute,
        Perm.inspectionView,
        Perm.inspectionCreate,
        Perm.equipmentView,
        Perm.equipmentChangeState,
        Perm.usageParametersRecord,
        Perm.pprView,
        Perm.repairView,
        Perm.repairCreate,
        Perm.repairExecute,
        Perm.sparePartsView,
        Perm.notificationsView,
        Perm.companyView,
        Perm.scopeAllDirections,
        Perm.scopeAllDivisions,
      };
}

class _QueuedOverride {
  final String? method;
  final String path;
  final bool prefixMatch;
  final FakeHttpResponse response;

  const _QueuedOverride({
    required this.method,
    required this.path,
    required this.prefixMatch,
    required this.response,
  });

  bool matches(String reqMethod, String reqPath) {
    if (method != null && method!.toUpperCase() != reqMethod.toUpperCase()) {
      return false;
    }
    return prefixMatch ? reqPath.startsWith(path) : reqPath == path;
  }
}

/// Единый stateful HTTP-сервер на `127.0.0.1:0` для сквозных E2E-тестов
/// мобильного приложения (аналог `page.route` из веб-E2E).
class FakeSampoBackend {
  late final HttpServer _server;
  final List<RecordedRequest> requests = [];
  final List<_QueuedOverride> _overrides = [];

  /// Кастомный перехватчик: если возвращает не-`null`, перекрывает стандартную
  /// логику сервера для данного запроса.
  Future<FakeHttpResponse?> Function(RecordedRequest request)? onRequest;

  // --- Состояние компании и данных ---
  final Map<String, FakeBackendUser> usersByUsername = {};
  final Map<String, FakeBackendUser> _accessTokens = {};
  final Map<String, FakeBackendUser> _refreshTokens = {};
  int _tokenSeq = 0;

  bool allowRequestsWithoutQr = true;
  bool allowMultipleTasksPerQrScan = true;
  String companyTimezone = 'Europe/Moscow';

  /// Включает серверный отбор задач (`only_my_roles`, `responsible_user_uuids`,
  /// `inspector_uuids`) и уведомлений по текущему пользователю и его направлению
  /// (зеркало бэкенда `04a8858` / `c6b6022` для мультиаккаунтных E2E-тестов).
  bool enforceDirectionScoping = false;

  Map<String, String> equipmentStates = {
    'in_operation': 'В работе',
    'in_repair': 'В ремонте',
    'stopped': 'Остановлено',
  };

  List<Map<String, dynamic>> usageUnitTypes = [
    {'value': 'hours', 'display_name': 'Моточасы', 'short_name': 'м/ч'},
    {'value': 'cycles', 'display_name': 'Циклы', 'short_name': 'цикл'},
  ];

  List<Map<String, dynamic>> periodicityRules = [
    {
      'value': 'eight_hours',
      'display_name': 'Каждые 8 часов',
      'value_in_seconds': 28800,
    },
    {
      'value': 'twelve_hours',
      'display_name': 'Каждые 12 часов',
      'value_in_seconds': 43200,
    },
    {
      'value': 'daily',
      'display_name': 'Ежедневно',
      'value_in_seconds': 86400,
    },
    {
      'value': 'weekly',
      'display_name': '1 раз в неделю',
      'value_in_seconds': 604800,
    },
    {
      'value': 'ten_days',
      'display_name': '1 раз в 10 дней',
      'value_in_seconds': 864000,
    },
    {
      'value': 'biweekly',
      'display_name': '1 раз в 2 недели',
      'value_in_seconds': 1209600,
    },
    {
      'value': 'monthly',
      'display_name': '1 раз в месяц',
      'value_in_seconds': 2592000,
    },
    {
      'value': 'bimonthly',
      'display_name': '1 раз в 2 месяца',
      'value_in_seconds': 5184000,
    },
    {
      'value': 'quarterly',
      'display_name': '1 раз в 3 месяца',
      'value_in_seconds': 7776000,
    },
    {
      'value': 'semi_annually',
      'display_name': '1 раз в 6 месяцев',
      'value_in_seconds': 15552000,
    },
    {
      'value': 'annually',
      'display_name': '1 раз в год',
      'value_in_seconds': 31536000,
    },
    {
      'value': 'biannually',
      'display_name': '1 раз в 2 года',
      'value_in_seconds': 63072000,
    },
    {
      'value': 'once',
      'display_name': 'Однократно',
      'value_in_seconds': 0,
    },
  ];

  List<Map<String, dynamic>> equipment = [];
  List<String> archivedEquipmentUuids = [];
  List<Map<String, dynamic>> tasks = [];
  List<Map<String, dynamic>> typicalProblems = [];
  List<Map<String, dynamic>> spareParts = [];
  List<Map<String, dynamic>> repairs = [];
  List<Map<String, dynamic>> recentClosedRepairs = [];
  List<Map<String, dynamic>> consumptionNorms = [];
  List<Map<String, dynamic>> pprs = [];
  List<Map<String, dynamic>> notifications = [];
  List<Map<String, dynamic>> announcements = [];
  List<Map<String, dynamic>> locations = [
    {'uuid': 'loc-1', 'name': 'Цех 1', 'type': 'room'},
  ];

  /// Поддержка `GET /v1/custom_role/problem-options` (бэкенд `04a8858`).
  /// При `false` сервер отвечает 404 (режим старого сервера).
  bool problemDirectionOptionsSupported = true;

  /// Активные направления компании для выбора при создании задачи «Проблема».
  List<Map<String, dynamic>> problemDirectionOptions = [
    {
      'id': 10,
      'uuid': 'dir-mech-1',
      'name': 'Механика',
      'description': 'Механические узлы и приводы',
    },
    {
      'id': 20,
      'uuid': 'dir-elec-2',
      'name': 'Электрика',
      'description': 'Шкафы управления и электрика',
    },
  ];

  Map<String, dynamic> notificationSettings = {
    'notifications_enabled': true,
    'realtime_enabled': false,
    'max_future_days': null,
    'type_preferences': <String, bool>{
      'assigned_inspection': true,
      'new_task': true,
      'overdue_task': true,
      'summary_task': true,
      'repair_assigned': true,
      'repair_returned_for_rework': true,
    },
    'status_preferences': <String, bool>{
      'new': true,
      'viewed': true,
      'completed': true,
      'overdue': true,
      'unassigned': true,
    },
  };

  Map<String, dynamic> mobileSupportStatus = {
    'status': 'supported',
    'support_ends_at': null,
    'update_url': null,
  };

  int _createdRepairId = 1000;
  int _createdInspectionSeq = 0;
  int _historySeq = 0;
  int _inFlightCount = 0;

  /// История событий по UUID ремонта (`GET /v1/repairs/{uuid}/history`).
  final Map<String, List<Map<String, dynamic>>> repairHistoryByUuid = {};
  final Map<String, int> _repairVersions = {};
  final Map<String, Map<String, dynamic>> _createdRepairsByIdemKey = {};
  final Map<String, List<Map<String, dynamic>>> _uploadedPhotosByIdemKey = {};
  final Map<String, FakeHttpResponse> _inspectionResponsesByIdemKey = {};

  String repairEtagFor(String uuid) =>
      '"rep-$uuid-v${_repairVersions[uuid] ?? 1}"';

  int bumpRepairVersion(String uuid) {
    final next = (_repairVersions[uuid] ?? 1) + 1;
    _repairVersions[uuid] = next;
    return next;
  }

  /// Количество обычных HTTP-запросов (без SSE), обрабатываемых сервером прямо сейчас.
  int get inFlightCount => _inFlightCount;

  /// Активные SSE-подписчики (для доставки событий в E2E-тестах).
  final List<HttpResponse> _sseClients = [];

  /// Количество активных открытых SSE-соединений.
  int get sseClientCount => _sseClients.length;

  FakeSampoBackend._();

  String get baseUrl => 'http://127.0.0.1:${_server.port}';

  static Future<FakeSampoBackend> start({
    bool seedDefaultWalker = true,
  }) async {
    final backend = FakeSampoBackend._();
    if (seedDefaultWalker) {
      backend.addUser(
        FakeBackendUser(
          uuid: 'walker-1',
          username: 'walker1',
          password: 'password123',
        ),
      );
    }
    backend._server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    backend._server.listen(backend._handleHttpRequest);
    return backend;
  }

  void addUser(FakeBackendUser user) {
    usersByUsername[user.username] = user;
  }

  /// Минимально валидный PNG 1×1 (красный пиксель) для E2E-проверок фото.
  static final List<int> validPngBytes = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
  );

  /// Вторая отличимая валидная PNG 1×1 (зелёный пиксель) для проверки порядка файлов.
  static final List<int> validPngBytesAlt = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
  );

  /// Формирует валидный JSON-элемент справочника оборудования в формате API.
  static Map<String, dynamic> equipmentJson({
    required int id,
    required String uuid,
    required String name,
    String? typeModel = 'М-100',
    String? serialNumber = 'SN-001',
    String state = 'in_operation',
    String locationUuid = 'loc-1',
    String locationName = 'Цех 1',
    String locationType = 'standard',
    Map<String, dynamic>? division,
    bool hasOpenRepair = false,
    List<Map<String, dynamic>> usageParameters = const [],
    List<Map<String, dynamic>> photos = const [],
    List<Map<String, dynamic>>? components,
  }) =>
      {
        'id': id,
        'uuid': uuid,
        'name': name,
        'type_model': typeModel,
        'serial_number': serialNumber,
        'state': state,
        'location': {
          'uuid': locationUuid,
          'name': locationName,
          'location_type': locationType,
        },
        'division': division,
        'has_open_repair': hasOpenRepair,
        'usage_parameters': usageParameters,
        'photos': photos,
        if (components != null) 'components': components,
      };

  static Map<String, dynamic> componentJson({
    required String uuid,
    required String name,
    String kind = 'block',
    String? parentUuid,
    String? code,
    int position = 0,
    bool isActive = true,
    required List<String> path,
  }) =>
      {
        'uuid': uuid,
        'parent_uuid': parentUuid,
        'kind': kind,
        'name': name,
        if (code != null) 'code': code,
        'position': position,
        'is_active': isActive,
        'path': path,
      };

  static Map<String, dynamic> usageParameterJson({
    required int id,
    required String uuid,
    String unitType = 'hours',
    double currentValue = 100.0,
    bool prohibitDecrease = true,
    bool createMaintenanceTasks = false,
    double? lastMaintenanceValue,
    double? maintenanceInterval,
    double? nextMaintenanceValue,
  }) =>
      {
        'id': id,
        'uuid': uuid,
        'unit_type': unitType,
        'current_value': currentValue.toStringAsFixed(2),
        'prohibit_decrease': prohibitDecrease,
        'create_maintenance_tasks': createMaintenanceTasks,
        'last_maintenance_value': lastMaintenanceValue?.toStringAsFixed(2),
        'maintenance_interval': maintenanceInterval?.toStringAsFixed(2),
        'next_maintenance_value': nextMaintenanceValue?.toStringAsFixed(2),
      };

  static Map<String, dynamic> sparePartJson({
    required String uuid,
    required String name,
    double quantity = 10.0,
    String? supplierCode = 'ART-01',
    String unitName = 'шт',
    String unitCode = '796',
    String warehouseUuid = 'wh-1',
    String warehouseName = 'Склад 1',
    double? minimumStock = 2.0,
    double? stockNorm = 5.0,
  }) =>
      {
        'uuid': uuid,
        'name': name,
        'supplier_code': supplierCode,
        'unit': {'code': unitCode, 'name': unitName},
        'warehouse': {'uuid': warehouseUuid, 'name': warehouseName},
        'nomenclature_group': {'uuid': 'grp-1', 'name': 'Расходники'},
        'quantity': quantity.toStringAsFixed(2),
        'minimum_stock': minimumStock?.toStringAsFixed(2),
        'stock_norm': stockNorm?.toStringAsFixed(2),
      };

  static Map<String, dynamic> typicalProblemJson({
    required int id,
    required String uuid,
    required String title,
    required String equipmentUuid,
    String defaultPriority = 'medium',
  }) =>
      {
        'id': id,
        'uuid': uuid,
        'title': title,
        'default_priority': defaultPriority,
        'equipment': {'uuid': equipmentUuid},
      };

  /// Серверная подпись периодичности (`backend/constants/periodic_task.py:rule_display`).
  static String ruleDisplay({
    required String periodicityRule,
    String taskKind = 'periodic',
    int? intervalValue,
    String? intervalUnit,
  }) {
    if (taskKind == 'ppr') return 'Для ППР';
    if (periodicityRule == 'custom' &&
        intervalValue != null &&
        intervalValue > 0) {
      const units = {
        'hours': 'ч',
        'days': 'дн.',
        'weeks': 'нед.',
        'months': 'мес.',
        'years': 'г.',
      };
      final unit = intervalUnit == null ? null : units[intervalUnit];
      if (unit != null) return 'Каждые $intervalValue $unit';
    }
    const names = {
      'eight_hours': 'Каждые 8 часов',
      'twelve_hours': 'Каждые 12 часов',
      'daily': 'Ежедневно',
      'weekly': '1 раз в неделю',
      'ten_days': '1 раз в 10 дней',
      'biweekly': '1 раз в 2 недели',
      'monthly': '1 раз в месяц',
      'bimonthly': '1 раз в 2 месяца',
      'quarterly': '1 раз в 3 месяца',
      'semi_annually': '1 раз в 6 месяцев',
      'annually': '1 раз в год',
      'biannually': '1 раз в 2 года',
      'once': 'Однократно',
      'custom': 'По интервалу',
    };
    return names[periodicityRule] ?? periodicityRule;
  }

  static Map<String, dynamic> taskJson({
    required String uuid,
    required String periodicTaskUuid,
    required int periodicTaskId,
    required String title,
    required String equipmentUuid,
    required int equipmentId,
    required String equipmentName,
    String? description = 'Проверить узел и уровень масла',
    String resultStatus = 'scheduled',
    String? priority,
    String targetType = 'periodic_task',
    String periodicityRule = 'daily',
    String? periodicityRuleDisplay,
    String taskKind = 'periodic',
    int? intervalValue,
    String? intervalUnit,
    String? scheduleAnchorAt,
    String? nextDueAt,
    int scheduleRevision = 0,
    String? deadlineAt,
    Map<String, dynamic>? target,
    Map<String, dynamic>? issuedTarget,
    List<Map<String, dynamic>> periodicTaskPhotos = const [],
    Map<String, dynamic>? sparePartUsage,
    String? inspectorUuid,
    String directionScope = 'all',
    String? problemDirectionMode,
    Map<String, dynamic>? direction,
    List<Map<String, dynamic>> directions = const [],
    Map<String, dynamic>? responsibleUser,
    List<String> allowedActions = const ['execute', 'take'],
    bool isMaintenance = false,
  }) =>
      {
        'uuid': uuid,
        'result_status': resultStatus,
        if (priority != null) 'priority': priority,
        'target_type': targetType,
        'equipment_uuid': equipmentUuid,
        'equipment': {'uuid': equipmentUuid, 'name': equipmentName},
        'comment': null,
        'photos': const <dynamic>[],
        'custom_roles': const <dynamic>[],
        'deadline_at': deadlineAt ??
            DateTime.now().toUtc().add(const Duration(hours: 6)).toIso8601String(),
        if (target != null) 'target': target,
        if (issuedTarget != null) 'issued_target': issuedTarget,
        if (sparePartUsage != null) 'spare_part_usage': sparePartUsage,
        'inspector': inspectorUuid == null ? null : {'uuid': inspectorUuid},
        if (responsibleUser != null) 'responsible_user': responsibleUser,
        'direction_scope': directionScope,
        'problem_direction_mode': problemDirectionMode,
        'direction': direction,
        'directions': directions,
        'allowed_actions': allowedActions,
        'periodic_task': {
          'id': periodicTaskId,
          'uuid': periodicTaskUuid,
          'equipment': {
            'id': equipmentId,
            'uuid': equipmentUuid,
            'name': equipmentName,
            'type_model': 'М-100',
          },
          'node': null,
          if (target != null) 'target': target,
          'title': title,
          'description': description,
          'periodicity_rule': periodicityRule,
          'periodicity_rule_display': periodicityRuleDisplay ??
              ruleDisplay(
                periodicityRule: periodicityRule,
                taskKind: taskKind,
                intervalValue: intervalValue,
                intervalUnit: intervalUnit,
              ),
          'task_kind': taskKind,
          'interval_value': intervalValue,
          'interval_unit': intervalUnit,
          'schedule_anchor_at': scheduleAnchorAt,
          'schedule_revision': scheduleRevision,
          'custom_roles': const <dynamic>[],
          'next_due_at': nextDueAt ??
              DateTime.now()
                  .toUtc()
                  .add(const Duration(days: 1))
                  .toIso8601String(),
          'last_run_at': null,
          'is_active': true,
          'created_at': DateTime.now().toUtc().toIso8601String(),
          'updated_at': DateTime.now().toUtc().toIso8601String(),
          'photos': periodicTaskPhotos,
          'is_maintenance': isMaintenance,
          'template_schedule': null,
        },
      };

  static Map<String, dynamic> pprTaskJson({
    required String periodicTaskUuid,
    required String title,
    String? equipmentName,
    String? inspectionUuid,
    String inspectionStatus = 'scheduled',
    String taskKind = 'ppr',
    String periodicityRule = 'once',
    int? intervalValue,
    String? intervalUnit,
    bool activeMembership = true,
    bool isCompleted = false,
    bool waitingForEquipment = false,
    String? equipmentState,
    Map<String, dynamic>? target,
  }) =>
      {
        'active_membership': activeMembership,
        'is_completed': isCompleted,
        'waiting_for_equipment': waitingForEquipment,
        if (equipmentState != null) 'equipment_state': equipmentState,
        'periodic_task': {
          'uuid': periodicTaskUuid,
          'title': title,
          if (equipmentName != null) 'equipment_name': equipmentName,
          if (target != null) 'target': target,
          'task_kind': taskKind,
          'periodicity_rule': periodicityRule,
          'periodicity_rule_display': ruleDisplay(
            periodicityRule: periodicityRule,
            taskKind: taskKind,
            intervalValue: intervalValue,
            intervalUnit: intervalUnit,
          ),
          'interval_value': intervalValue,
          'interval_unit': intervalUnit,
        },
        if (inspectionUuid != null)
          'inspection': {
            'uuid': inspectionUuid,
            'result_status': inspectionStatus,
          },
      };

  static Map<String, dynamic> pprJson({
    required String uuid,
    required String title,
    String status = 'IN_PROGRESS',
    required List<Map<String, dynamic>> tasks,
  }) =>
      {
        'uuid': uuid,
        'title': title,
        'status': status,
        'tasks_count': tasks.length,
        'completed_tasks_count':
            tasks.where((t) => t['is_completed'] == true).length,
        'tasks': tasks,
      };

  static Map<String, dynamic> consumptionNormJson({
    required String uuid,
    required String name,
    required String equipmentUuid,
    String usageType = 'repair',
    required List<Map<String, dynamic>> items,
  }) =>
      {
        'uuid': uuid,
        'name': name,
        'usage_type': usageType,
        'equipment': {'uuid': equipmentUuid},
        'items': items,
      };

  static Map<String, dynamic> repairJson({
    required int id,
    required String uuid,
    required String equipmentUuid,
    required String equipmentName,
    String? equipmentTypeModel = 'М-100',
    String status = 'open',
    String? comment,
    String? startedAt,
    String? createdAt,
    String? underReviewAt,
    String? completedAt,
    String? responsibleUserUuid,
    String? responsibleUserFullname,
    String? responsibleRoleUuid,
    String? responsibleRoleName,
    Map<String, dynamic>? consumptionNorm,
    Map<String, dynamic>? target,
    List<Map<String, dynamic>> actualConsumptions = const [],
    List<Map<String, dynamic>> photos = const [],
    List<String>? allowedActions = const ['execute', 'submit_review'],
  }) {
    final now = DateTime.now().toUtc().toIso8601String();
    return {
      'id': id,
      'uuid': uuid,
      'status': status,
      'comment': comment,
      'created_at': createdAt ?? now,
      'started_at': startedAt ?? now,
      if (underReviewAt != null) 'under_review_at': underReviewAt,
      if (completedAt != null) 'completed_at': completedAt,
      'equipment': {
        'uuid': equipmentUuid,
        'name': equipmentName,
        'type_model': equipmentTypeModel,
      },
      'responsible_user': responsibleUserUuid == null
          ? null
          : {
              'uuid': responsibleUserUuid,
              'fullname': responsibleUserFullname ?? 'Иванов Иван',
            },
      'responsible_role': responsibleRoleUuid == null
          ? null
          : {
              'uuid': responsibleRoleUuid,
              'name': responsibleRoleName ?? 'Обходчик',
            },
      if (consumptionNorm != null) 'consumption_norm': consumptionNorm,
      if (target != null) 'target': target,
      'actual_consumptions': actualConsumptions,
      'photos': photos,
      if (allowedActions != null) 'allowed_actions': allowedActions,
    };
  }

  static Map<String, dynamic> repairHistoryEntryJson({
    required int id,
    required String action,
    String source = 'user',
    String? createdAt,
    String? actorFullname,
    String? oldStatus,
    String? newStatus,
  }) =>
      {
        'id': id,
        'action': action,
        'source': source,
        'created_at': createdAt ?? DateTime.now().toUtc().toIso8601String(),
        if (actorFullname != null) 'actor_user': {'fullname': actorFullname},
        if (oldStatus != null) 'old_status': oldStatus,
        if (newStatus != null) 'new_status': newStatus,
      };

  static Map<String, dynamic> notificationJson({
    required String uuid,
    required String notificationType,
    required String title,
    String description = '',
    String status = 'new',
    bool isRead = false,
    String? readAt,
    String? createdAt,
    String? priority,
    String? priorityDisplay,
    String? equipmentUuid,
    String? equipmentName,
    String? inspectionUuid,
    String? responsibleUserUuid,
    String? responsibleUserFullname,
    String targetScope = 'mobile',
    bool canOpenTarget = true,
    Map<String, dynamic> payload = const {},
  }) =>
      {
        'uuid': uuid,
        'notification_type': notificationType,
        'title': title,
        'description': description,
        'status': status,
        'is_read': isRead,
        'read_at': readAt,
        'created_at': createdAt ?? DateTime.now().toUtc().toIso8601String(),
        'updated_at': null,
        'priority': priority,
        'priority_display': priorityDisplay,
        'equipment_uuid': equipmentUuid,
        'equipment_name': equipmentName,
        'inspection_uuid': inspectionUuid,
        'responsible_user_uuid': responsibleUserUuid,
        'responsible_user_fullname': responsibleUserFullname,
        'target_scope': targetScope,
        'can_open_target': canOpenTarget,
        'payload': payload,
      };

  static Map<String, dynamic> announcementJson({
    required String uuid,
    required String title,
    required String body,
    String importance = 'normal',
    String kind = 'custom',
    String? visibleFrom,
    String? visibleUntil,
    String? targetVersion,
    String? updateUrl,
    String? readAt,
  }) {
    final now = DateTime.now().toUtc();
    return {
      'announcement_uuid': uuid,
      'title': title,
      'body': body,
      'importance': importance,
      'kind': kind,
      'visible_from':
          visibleFrom ?? now.subtract(const Duration(hours: 1)).toIso8601String(),
      'visible_until':
          visibleUntil ?? now.add(const Duration(days: 7)).toIso8601String(),
      if (targetVersion != null)
        'target_release': {'version_name': targetVersion},
      'update_url': updateUrl,
      'read_at': readAt,
    };
  }

  /// Выдаёт валидную пару токенов для [username] (полезно для быстрого входа
  /// в тестах без прохождения UI логина).
  ({String access, String refresh}) issueTokensFor(String username) {
    final user = usersByUsername[username];
    if (user == null) {
      throw StateError('Unknown fake user: $username');
    }
    _tokenSeq++;
    final access = 'e2e-access-$username-$_tokenSeq';
    final refresh = 'e2e-refresh-$username-$_tokenSeq';
    _accessTokens[access] = user;
    _refreshTokens[refresh] = user;
    return (access: access, refresh: refresh);
  }

  /// Аннулирует все выданные access-токены (эмулирует истечение JWT → 401).
  void expireAllAccessTokens() => _accessTokens.clear();

  /// Аннулирует все выданные refresh-токены (эмулирует отказ `/auth/refresh`).
  void revokeAllRefreshTokens() => _refreshTokens.clear();

  /// Ставит разовый ответ в очередь перехватов (FIFO) на указанный путь.
  void enqueueResponse(
    String path,
    FakeHttpResponse response, {
    String? method,
    bool prefixMatch = false,
  }) {
    _overrides.add(
      _QueuedOverride(
        method: method,
        path: path,
        prefixMatch: prefixMatch,
        response: response,
      ),
    );
  }

  /// Отправляет SSE-событие всем открытым потокам уведомлений.
  void emitSseEvent(String event, Map<String, dynamic> data) {
    final payload = 'event: $event\ndata: ${jsonEncode(data)}\n\n';
    for (final client in List<HttpResponse>.from(_sseClients)) {
      try {
        client.write(payload);
        unawaited(client.flush().catchError((_) {}));
      } catch (_) {
        _sseClients.remove(client);
      }
    }
  }

  List<RecordedRequest> requestsFor(String path, {String? method}) => [
        for (final req in requests)
          if (req.path == path &&
              (method == null ||
                  req.method.toUpperCase() == method.toUpperCase()))
            req,
      ];

  Future<void> close() async {
    for (final client in List<HttpResponse>.from(_sseClients)) {
      try {
        await client.close();
      } catch (_) {}
    }
    _sseClients.clear();
    await _server.close(force: true);
  }

  Future<void> _handleHttpRequest(HttpRequest raw) async {
    _inFlightCount++;
    try {
      final bytes = <int>[];
      await for (final chunk in raw) {
        bytes.addAll(chunk);
      }
      final headers = <String, String>{};
      raw.headers.forEach((name, values) {
        headers[name.toLowerCase()] = values.join(', ');
      });
      final recorded = RecordedRequest(
        method: raw.method,
        path: raw.uri.path,
        queryParametersAll: raw.uri.queryParametersAll,
        headers: headers,
        bodyBytes: bytes,
      );
      requests.add(recorded);

      // 1. Разовые программируемые перехваты.
      for (var i = 0; i < _overrides.length; i++) {
        if (_overrides[i].matches(recorded.method, recorded.path)) {
          final hit = _overrides.removeAt(i);
          await _writeResponse(raw.response, hit.response);
          return;
        }
      }

      // 2. Кастомный обработчик теста.
      if (onRequest != null) {
        final custom = await onRequest!(recorded);
        if (custom != null) {
          await _writeResponse(raw.response, custom);
          return;
        }
      }

      // 3. SSE-поток обрабатывается отдельно (длинный ответ).
      if (recorded.method == 'GET' &&
          recorded.path == '/v1/company/notifications/mobile/stream') {
        await _handleSseStream(raw, recorded);
        return;
      }

      // 4. Стандартный stateful-роутинг.
      final response = _route(recorded);
      await _writeResponse(raw.response, response);
    } finally {
      _inFlightCount--;
    }
  }

  Future<void> _handleSseStream(HttpRequest raw, RecordedRequest req) async {
    final user = _authenticate(req);
    if (user == null) {
      await _writeResponse(
        raw.response,
        FakeHttpResponse.json(401, {'detail': 'Not authenticated'}),
      );
      return;
    }
    raw.response.statusCode = 200;
    raw.response.headers.set('content-type', 'text/event-stream; charset=utf-8');
    raw.response.headers.set('cache-control', 'no-cache');
    raw.response.headers.set('x-access-version', user.accessVersion);
    raw.response.bufferOutput = false;
    raw.response.write('event: ping\ndata: {}\n\n');
    await raw.response.flush();
    _sseClients.add(raw.response);
    unawaited(
      raw.response.done
          .catchError((_) {})
          .whenComplete(() => _sseClients.remove(raw.response)),
    );
  }

  FakeBackendUser? _authenticate(RecordedRequest req) {
    final auth = req.header('authorization') ?? '';
    if (!auth.startsWith('Bearer ')) return null;
    final token = auth.substring('Bearer '.length).trim();
    return _accessTokens[token];
  }

  FakeHttpResponse _route(RecordedRequest req) {
    final path = req.path;
    final method = req.method;

    // Публичные тестовые изображения (для Image.network в карточках задач/осмотров).
    if (method == 'GET' && path.startsWith('/test-assets/')) {
      final bytes = path.contains('alt') ? validPngBytesAlt : validPngBytes;
      return FakeHttpResponse(
        statusCode: 200,
        body: bytes,
        headers: const {'content-type': 'image/png'},
      );
    }

    // Публичные системные и auth-ручки.
    if (method == 'GET' && path == '/v1/system/ping') {
      return FakeHttpResponse.json(200, {'status': 'ok'});
    }
    if (method == 'POST' && path == '/v1/auth/login') {
      final body = req.jsonBody;
      final username =
          body is Map ? (body['username']?.toString() ?? '') : '';
      final password =
          body is Map ? (body['password']?.toString() ?? '') : '';
      final user = usersByUsername[username];
      if (user == null || user.password != password) {
        return FakeHttpResponse.json(401, {'detail': 'Invalid credentials'});
      }
      final pair = issueTokensFor(username);
      return FakeHttpResponse.json(200, {
        'access_token': pair.access,
        'refresh_token': pair.refresh,
        'token_type': 'bearer',
        'role': user.baseRole,
      });
    }
    if (method == 'POST' && path == '/v1/auth/refresh') {
      final body = req.jsonBody;
      final refresh =
          body is Map ? (body['refresh_token']?.toString() ?? '') : '';
      final user = _refreshTokens.remove(refresh);
      if (user == null) {
        return FakeHttpResponse.json(401, {'detail': 'Invalid refresh token'});
      }
      final pair = issueTokensFor(user.username);
      return FakeHttpResponse.json(200, {
        'access_token': pair.access,
        'refresh_token': pair.refresh,
        'token_type': 'bearer',
      });
    }
    if (method == 'DELETE' && path == '/v1/auth/logout/') {
      final body = req.jsonBody;
      if (body is Map && body['refresh_token'] is String) {
        _refreshTokens.remove(body['refresh_token']);
      }
      return FakeHttpResponse.json(200, {'ok': true});
    }

    // Все остальные ручки требуют валидный Bearer access-токен.
    final user = _authenticate(req);
    if (user == null) {
      return FakeHttpResponse.json(401, {'detail': 'Not authenticated'});
    }
    final accessHeaders = {'x-access-version': user.accessVersion};

    if (method == 'GET' && path == '/v1/user/me') {
      return FakeHttpResponse.json(
        200,
        _buildMeJson(user),
        headers: accessHeaders,
      );
    }
    if (method == 'GET' && path == '/v1/company/me') {
      return FakeHttpResponse.json(
        200,
        {
          'id': user.companyId,
          'name': user.companyName,
          'logo_url': null,
          'current_tariff': 'standard',
          'tariff_valid_until': null,
          'allow_requests_without_qr': allowRequestsWithoutQr,
          'allow_multiple_tasks_per_qr_scan': allowMultipleTasksPerQrScan,
        },
        headers: accessHeaders,
      );
    }
    if (method == 'PUT' && path.startsWith('/v1/mobile/installations/')) {
      return FakeHttpResponse.json(
        200,
        mobileSupportStatus,
        headers: accessHeaders,
      );
    }
    if (method == 'GET' && path == '/v1/mobile/support-status') {
      return FakeHttpResponse.json(
        200,
        mobileSupportStatus,
        headers: accessHeaders,
      );
    }
    if (method == 'GET' && path == '/v1/system/announcements') {
      final validationError = _validateAnnouncementContract(req, accessHeaders);
      if (validationError != null) return validationError;
      return FakeHttpResponse.json(
        200,
        {'items': announcements, 'next_change_at': null},
        headers: accessHeaders,
      );
    }
    if (method == 'PUT' &&
        path.startsWith('/v1/system/announcements/') &&
        path.endsWith('/read')) {
      final validationError = _validateAnnouncementContract(req, accessHeaders);
      if (validationError != null) return validationError;
      final uuid = path.substring(
        '/v1/system/announcements/'.length,
        path.length - '/read'.length,
      );
      final nowIso = DateTime.now().toUtc().toIso8601String();
      for (final item in announcements) {
        if (item['announcement_uuid'] == uuid || item['uuid'] == uuid) {
          item['read_at'] ??= nowIso;
        }
      }
      return FakeHttpResponse.json(200, {'ok': true}, headers: accessHeaders);
    }
    if (method == 'DELETE' && path.startsWith('/v1/system/announcements/')) {
      final validationError = _validateAnnouncementContract(req, accessHeaders);
      if (validationError != null) return validationError;
      final uuid = path.substring('/v1/system/announcements/'.length);
      final existing = announcements
          .where(
            (item) => item['announcement_uuid'] == uuid || item['uuid'] == uuid,
          )
          .firstOrNull;
      if (existing != null && existing['kind'] == 'release') {
        return FakeHttpResponse.json(
          404,
          {'detail': 'Release announcements cannot be deleted'},
          headers: accessHeaders,
        );
      }
      announcements.removeWhere(
        (item) => item['announcement_uuid'] == uuid || item['uuid'] == uuid,
      );
      return FakeHttpResponse(statusCode: 204, headers: accessHeaders);
    }

    // --- Справочники оборудования ---
    if (method == 'GET' && path == '/v1/company/equipment/states') {
      return FakeHttpResponse.json(
        200,
        {'states': equipmentStates},
        headers: accessHeaders,
      );
    }
    if (method == 'GET' && path == '/v1/company/equipment/usage-unit-types') {
      return FakeHttpResponse.json(
        200,
        {'unit_types': usageUnitTypes},
        headers: accessHeaders,
      );
    }
    if (method == 'GET' && path == '/v1/company/locations/brief') {
      return FakeHttpResponse.json(200, locations, headers: accessHeaders);
    }
    if (method == 'GET' && path == '/v1/company/equipment/') {
      final archived = req.queryParametersAll['archived']?.firstOrNull;
      if (archived == 'true') {
        return FakeHttpResponse.json(
          200,
          [
            for (final uuid in archivedEquipmentUuids) {'uuid': uuid},
          ],
          headers: accessHeaders,
        );
      }
      final requestedUuids = req.queryParametersAll['equipment_uuids'];
      if (requestedUuids != null && requestedUuids.isNotEmpty) {
        final filtered = [
          for (final item in equipment)
            if (requestedUuids.contains(item['uuid'])) item,
        ];
        return FakeHttpResponse.json(200, filtered, headers: accessHeaders);
      }
      final isSync = req.queryParametersAll.containsKey('updated_since') ||
          req.queryParametersAll['pagination']?.firstOrNull == 'cursor';
      if (isSync) {
        return FakeHttpResponse.json(
          200,
          _syncPage(equipment),
          headers: accessHeaders,
        );
      }
      return FakeHttpResponse.json(200, equipment, headers: accessHeaders);
    }
    if (method == 'PATCH' &&
        path.startsWith('/v1/company/equipment/') &&
        !path.contains('/usage-parameters/')) {
      final eqUuid = path.substring('/v1/company/equipment/'.length);
      final body = req.jsonBody;
      final state = req.multipartFields['state'] ??
          (body is Map ? body['state']?.toString() : null);
      for (final item in equipment) {
        if (item['uuid'] == eqUuid && state != null) {
          item['state'] = state;
        }
      }
      return FakeHttpResponse.json(
        200,
        {'uuid': eqUuid, if (state != null) 'state': state},
        headers: accessHeaders,
      );
    }
    if (method == 'PATCH' && path.contains('/usage-parameters/')) {
      final segments = path.split('/');
      final eqIdx = segments.indexOf('equipment');
      final paramIdx = segments.indexOf('usage-parameters');
      final eqUuid = eqIdx >= 0 && eqIdx + 1 < segments.length
          ? segments[eqIdx + 1]
          : null;
      final paramUuid = paramIdx >= 0 && paramIdx + 1 < segments.length
          ? segments[paramIdx + 1]
          : null;
      final body = req.jsonBody;
      final rawVal = body is Map ? body['current_value'] : null;
      final parsedVal = rawVal is num
          ? rawVal.toDouble()
          : (rawVal is String ? double.tryParse(rawVal) : null);
      if (eqUuid != null && paramUuid != null && parsedVal != null) {
        _applyUsageValue(eqUuid, paramUuid, parsedVal);
      }
      return FakeHttpResponse.json(
        200,
        {
          'uuid': paramUuid ?? 'up-unknown',
          if (parsedVal != null) 'current_value': parsedVal.toStringAsFixed(2),
        },
        headers: accessHeaders,
      );
    }

    // --- Направления для задач по проблеме (бэкенд `04a8858`) ---
    if (method == 'GET' && path == '/v1/custom_role/problem-options') {
      if (!problemDirectionOptionsSupported) {
        return FakeHttpResponse.json(
          404,
          {'detail': 'Not Found'},
          headers: accessHeaders,
        );
      }
      if (!user.permissions.contains(Perm.inspectionCreate)) {
        return FakeHttpResponse.json(
          403,
          {
            'code': 'permission_denied',
            'detail': 'Недостаточно прав для выполнения операции.',
          },
          headers: accessHeaders,
        );
      }
      final etag = _strongEtagOf(jsonEncode(problemDirectionOptions));
      final headers = {
        ...accessHeaders,
        'etag': etag,
        'cache-control': 'private, no-cache',
      };
      if (_matchesIfNoneMatch(req.header('if-none-match'), etag)) {
        return FakeHttpResponse(statusCode: 304, headers: headers);
      }
      return FakeHttpResponse.json(
        200,
        problemDirectionOptions,
        headers: headers,
      );
    }

    // --- Задачи, осмотры, ППР, типовые неисправности ---
    if (method == 'GET' &&
        path == '/v1/company/periodic_task/periodicity-rules') {
      final payload = {'rules': periodicityRules};
      final etag = _strongEtagOf(jsonEncode(payload));
      final headers = {
        ...accessHeaders,
        'etag': etag,
        'cache-control': 'private, no-cache',
      };
      if (_matchesIfNoneMatch(req.header('if-none-match'), etag)) {
        return FakeHttpResponse(statusCode: 304, headers: headers);
      }
      return FakeHttpResponse.json(200, payload, headers: headers);
    }
    if (method == 'POST' && path == '/v1/company/periodic_task/') {
      final body = req.jsonBody;
      if (body is Map<String, dynamic>) {
        final params = body['params'];
        final isAdHoc = params is Map && params['target_type'] == 'ad_hoc';
        if (isAdHoc) {
          const allowedKeys = {
            'equipment_uuid',
            'component_uuid',
            'node',
            'title',
            'description',
            'periodicity_rule',
            'params',
            'next_due_at',
            'next_due_local',
            'expected_timezone',
          };
          final extraKeys = body.keys.where((k) => !allowedKeys.contains(k));
          final forged = body['periodicity_rule'] != 'once' ||
              body['custom_role_id'] != null ||
              body['reviewer_role_id'] != null ||
              (body['custom_role_ids'] is List &&
                  (body['custom_role_ids'] as List).isNotEmpty) ||
              body['interval_value'] != null ||
              body['interval_unit'] != null ||
              body['spare_part_usage_mode'] != null ||
              body['consumption_norm_uuid'] != null ||
              body['planned_consumptions'] != null ||
              extraKeys.isNotEmpty;
          if (forged) {
            return FakeHttpResponse.json(
              422,
              {
                'code': 'invalid_problem_report',
                'detail':
                    'Разовая задача сообщения о проблеме создаётся только с '
                    'периодичностью «Однократно», без направления, роли '
                    'проверяющего и расхода ЗИП.',
              },
              headers: accessHeaders,
            );
          }
        }
      }
      final uuid = 'pt-created-${++_createdInspectionSeq}';
      return FakeHttpResponse.json(
        201,
        {'uuid': uuid},
        headers: accessHeaders,
      );
    }
    if (method == 'POST' &&
        path.startsWith('/v1/company/periodic_task/') &&
        path.endsWith('/photos')) {
      return FakeHttpResponse.json(200, {'ok': true}, headers: accessHeaders);
    }
    if (method == 'GET' && path == '/v1/company/eq_fault/') {
      return FakeHttpResponse.json(
        200,
        _syncPage(typicalProblems),
        headers: accessHeaders,
      );
    }
    if (method == 'GET' && path == '/v1/company/ppr/') {
      if (!user.permissions.contains(Perm.pprView)) {
        return FakeHttpResponse.json(
          403,
          {
            'code': 'permission_denied',
            'detail': 'Недостаточно прав для выполнения операции.',
          },
          headers: accessHeaders,
        );
      }
      return FakeHttpResponse.json(
        200,
        pprs,
        headers: {
          ...accessHeaders,
          'x-total-count': '${pprs.length}',
        },
      );
    }
    if (method == 'GET' && path.startsWith('/v1/company/ppr/')) {
      if (!user.permissions.contains(Perm.pprView)) {
        return FakeHttpResponse.json(
          403,
          {
            'code': 'permission_denied',
            'detail': 'Недостаточно прав для выполнения операции.',
          },
          headers: accessHeaders,
        );
      }
      final pprUuid = path.substring('/v1/company/ppr/'.length);
      final found = pprs.where((p) => p['uuid'] == pprUuid).firstOrNull;
      if (found == null) {
        return FakeHttpResponse.json(
          404,
          {'detail': 'PPR not found'},
          headers: accessHeaders,
        );
      }
      return FakeHttpResponse.json(200, found, headers: accessHeaders);
    }
    if (method == 'GET' && path == '/v1/company/fault_inspections/') {
      final statuses = req.queryParametersAll['status'] ??
          req.queryParametersAll['result_status'] ??
          const [];
      final executableOnly =
          req.queryParametersAll['executable_only']?.firstOrNull == 'true';
      final onlyMyRoles =
          req.queryParametersAll['only_my_roles']?.firstOrNull == 'true';
      final respUuids =
          req.queryParametersAll['responsible_user_uuids'] ?? const [];
      final inspUuids = req.queryParametersAll['inspector_uuids'] ?? const [];
      final filtered = <Map<String, dynamic>>[];
      for (final t in tasks) {
        if (statuses.isNotEmpty && !statuses.contains(t['result_status'])) {
          continue;
        }
        if (executableOnly &&
            t['result_status'] == 'closed' &&
            (t['review'] is! Map ||
                (t['review'] as Map)['state'] != 'returned')) {
          continue;
        }
        if (enforceDirectionScoping) {
          final inspectorUuid =
              t['inspector'] is Map ? (t['inspector'] as Map)['uuid'] : null;
          final responsibleUuid = t['responsible_user'] is Map
              ? (t['responsible_user'] as Map)['uuid']
              : null;
          if (respUuids.isNotEmpty && !respUuids.contains(responsibleUuid)) {
            continue;
          }
          if (inspUuids.isNotEmpty && !inspUuids.contains(inspectorUuid)) {
            continue;
          }
          if (onlyMyRoles && !_isTaskVisibleForUser(t, user)) {
            continue;
          }
        }
        filtered.add(t);
      }
      return FakeHttpResponse.json(200, filtered, headers: accessHeaders);
    }
    if (method == 'GET' && path.startsWith('/v1/company/fault_inspections/')) {
      final uuid = path.substring('/v1/company/fault_inspections/'.length);
      final found = tasks.where((t) => t['uuid'] == uuid).firstOrNull;
      if (found == null) {
        return FakeHttpResponse.json(
          404,
          {'detail': 'Inspection not found'},
          headers: accessHeaders,
        );
      }
      return FakeHttpResponse.json(200, found, headers: accessHeaders);
    }
    if (method == 'POST' && path == '/v1/company/fault_inspections/') {
      final idemKey = req.header('idempotency-key');
      final cacheKey =
          (idemKey != null && idemKey.isNotEmpty) ? 'POST:$idemKey' : null;
      if (cacheKey != null &&
          _inspectionResponsesByIdemKey.containsKey(cacheKey)) {
        return _inspectionResponsesByIdemKey[cacheKey]!;
      }
      final fields = req.multipartFields;
      final ptUuid = fields['periodic_task_uuid'];
      if (ptUuid != null && ptUuid.isNotEmpty) {
        final isPprTemplate = _isPprTemplateUuid(ptUuid);
        if (isPprTemplate) {
          return FakeHttpResponse.json(
            404,
            {'detail': 'Periodic task was not found'},
            headers: accessHeaders,
          );
        }
      }
      final createProblemTask = fields['create_problem_task'] == 'true';
      Map<String, dynamic>? resolvedProblemDir;
      if (createProblemTask) {
        if (req.multipartFiles.length > 3) {
          return FakeHttpResponse.json(
            422,
            {
              'code': 'task_photo_limit_exceeded',
              'detail': 'К задаче можно прикрепить не более 3 фотографий.',
            },
            headers: accessHeaders,
          );
        }
        final dirUuid = (fields['problem_direction_uuid'] ?? '').trim();
        if (dirUuid.isNotEmpty) {
          resolvedProblemDir = problemDirectionOptions
              .where((d) => d['uuid'] == dirUuid)
              .firstOrNull;
          if (resolvedProblemDir == null) {
            return FakeHttpResponse.json(
              422,
              {
                'code': 'invalid_direction',
                'detail': 'Направление не найдено или неактивно.',
              },
              headers: accessHeaders,
            );
          }
        }
        final isOther = fields['is_other_fault'] == 'true';
        if (isOther) {
          final prio = (fields['priority'] ?? '').trim();
          final comment = (fields['comment'] ?? '').trim();
          if (prio.isEmpty || comment.isEmpty || comment.length > 500) {
            return FakeHttpResponse.json(
              422,
              {
                'code': 'invalid_problem_report',
                'detail': 'Укажите приоритет и описание проблемы.',
              },
              headers: accessHeaders,
            );
          }
        } else {
          final faultUuid = (fields['fault_uuid'] ?? '').trim();
          final eqUuid = (fields['equipment_uuid'] ?? '').trim();
          final fault = typicalProblems
              .where((f) =>
                  f['uuid'] == faultUuid &&
                  (f['equipment_uuid'] == eqUuid ||
                      (f['equipment'] is Map &&
                          (f['equipment'] as Map)['uuid'] == eqUuid)))
              .firstOrNull;
          if (fault == null) {
            return FakeHttpResponse.json(
              422,
              {
                'code': 'invalid_problem_report',
                'detail': 'Выберите активную неисправность этого оборудования.',
              },
              headers: accessHeaders,
            );
          }
        }
      }
      _applyInspectionSideEffects(fields);
      final uuid = 'insp-created-${++_createdInspectionSeq}';
      if (createProblemTask) {
        _createProblemTaskSideEffects(
          inspectionUuid: uuid,
          fields: fields,
          files: req.multipartFiles,
          direction: resolvedProblemDir,
        );
      }
      final created = FakeHttpResponse.json(
        201,
        {'uuid': uuid, 'result_status': 'closed'},
        headers: accessHeaders,
      );
      if (cacheKey != null) {
        _inspectionResponsesByIdemKey[cacheKey] = FakeHttpResponse.json(
          200,
          {'uuid': uuid, 'result_status': 'closed'},
          headers: accessHeaders,
        );
      }
      return created;
    }
    if (method == 'PATCH' &&
        path.startsWith('/v1/company/fault_inspections/')) {
      final uuid = path.substring('/v1/company/fault_inspections/'.length);
      final idemKey = req.header('idempotency-key');
      final cacheKey =
          (idemKey != null && idemKey.isNotEmpty) ? 'PATCH:$uuid:$idemKey' : null;
      if (cacheKey != null &&
          _inspectionResponsesByIdemKey.containsKey(cacheKey)) {
        return _inspectionResponsesByIdemKey[cacheKey]!;
      }
      final fields = req.multipartFields;
      _applyInspectionSideEffects(fields, taskUuid: uuid);
      for (final task in tasks) {
        if (task['uuid'] == uuid) {
          task['result_status'] = 'closed';
        }
      }
      final response = FakeHttpResponse.json(
        200,
        {'uuid': uuid, 'result_status': 'closed'},
        headers: accessHeaders,
      );
      if (cacheKey != null) {
        _inspectionResponsesByIdemKey[cacheKey] = response;
      }
      return response;
    }

    // --- ЗИП ---
    if (method == 'GET' && path == '/v1/company/spare_parts/') {
      return FakeHttpResponse.json(
        200,
        _paginatedSyncPage(spareParts, req),
        headers: accessHeaders,
      );
    }
    if (method == 'GET' && path.startsWith('/v1/company/spare_parts/')) {
      final uuid = path.substring('/v1/company/spare_parts/'.length);
      final found = spareParts.where((s) => s['uuid'] == uuid).firstOrNull;
      if (found == null) {
        return FakeHttpResponse.json(
          404,
          {'detail': 'Spare part not found'},
          headers: accessHeaders,
        );
      }
      return FakeHttpResponse.json(200, found, headers: accessHeaders);
    }

    // --- Нормы расхода и ремонты ---
    if (method == 'GET' && path == '/v1/company/consumption_norms/') {
      final eqFilter = req.queryParametersAll['equipment_uuid'] ?? const [];
      final filtered = eqFilter.isEmpty
          ? consumptionNorms
          : [
              for (final norm in consumptionNorms)
                if (eqFilter.contains(
                  norm['equipment'] is Map
                      ? (norm['equipment'] as Map)['uuid']
                      : norm['equipment_uuid'],
                ))
                  norm,
            ];
      return FakeHttpResponse.json(
        200,
        filtered,
        headers: accessHeaders,
      );
    }
    if (method == 'GET' && path == '/v1/repairs/') {
      final statuses = req.queryParametersAll['status'] ?? const [];
      final eqUuid = req.queryParametersAll['equipment_uuid']?.firstOrNull;
      final filtered = [
        for (final r in repairs)
          if ((statuses.isEmpty || statuses.contains(r['status'])) &&
              (eqUuid == null ||
                  (r['equipment'] is Map &&
                      (r['equipment'] as Map)['uuid'] == eqUuid)))
            r,
      ];
      return FakeHttpResponse.json(
        200,
        _paginatedSyncPage(filtered, req),
        headers: accessHeaders,
      );
    }
    if (method == 'POST' && path == '/v1/repairs/reconcile') {
      final body = req.jsonBody;
      final known = body is Map && body['known_uuids'] is List
          ? (body['known_uuids'] as List).whereType<String>().toList()
          : const <String>[];
      final existing = {for (final r in repairs) r['uuid']?.toString()};
      final removed = [
        for (final uuid in known)
          if (!existing.contains(uuid)) uuid,
      ];
      return FakeHttpResponse.json(
        200,
        {'removed_uuids': removed},
        headers: accessHeaders,
      );
    }
    if (method == 'GET' && path == '/v1/repairs/recent-closed') {
      return FakeHttpResponse.json(
        200,
        recentClosedRepairs,
        headers: accessHeaders,
      );
    }
    if (method == 'POST' && path == '/v1/repairs/') {
      final idemKey = req.header('idempotency-key');
      if (idemKey != null && _createdRepairsByIdemKey.containsKey(idemKey)) {
        final existing = _createdRepairsByIdemKey[idemKey]!;
        final existingUuid = existing['uuid'] as String;
        return FakeHttpResponse.json(
          200,
          existing,
          headers: {
            ...accessHeaders,
            'etag': repairEtagFor(existingUuid),
          },
        );
      }
      final body = req.jsonBody;
      final id = ++_createdRepairId;
      final uuid = 'rep-created-$id';
      final eqUuid =
          body is Map ? (body['equipment_uuid']?.toString() ?? '') : '';
      final componentUuid =
          body is Map ? body['component_uuid']?.toString() : null;
      final normUuid =
          body is Map ? body['consumption_norm_uuid']?.toString() : null;
      final schedule = body is Map && body['schedule'] == true;
      final eq = equipment.where((e) => e['uuid'] == eqUuid).firstOrNull;
      Map<String, dynamic>? target;
      if (componentUuid != null &&
          componentUuid.isNotEmpty &&
          eq != null &&
          eq['components'] is List) {
        for (final raw in eq['components'] as List) {
          if (raw is Map && raw['uuid'] == componentUuid) {
            target = {
              'kind': raw['kind'] ?? 'node',
              'equipment_uuid': eqUuid,
              'component_uuid': componentUuid,
              'path': raw['path'] ?? <String>[raw['name']?.toString() ?? ''],
            };
            break;
          }
        }
      }
      final norm = normUuid == null || normUuid.isEmpty
          ? null
          : consumptionNorms.where((n) => n['uuid'] == normUuid).firstOrNull;
      final now = DateTime.now().toUtc().toIso8601String();
      final startedAt =
          (body is Map ? body['started_at']?.toString() : null) ?? now;
      final created = <String, dynamic>{
        'id': id,
        'uuid': uuid,
        'status': schedule ? 'scheduled' : 'open',
        'comment': body is Map ? body['comment'] : null,
        'created_at': now,
        'started_at': startedAt,
        'equipment': {
          'uuid': eqUuid,
          'name': eq?['name'] ?? 'Оборудование',
          'type_model': eq?['type_model'],
        },
        'responsible_user': {
          'uuid': user.uuid,
          'fullname': user.fullName,
        },
        if (norm != null)
          'consumption_norm': {
            'uuid': norm['uuid'],
            'name': norm['name'],
            'items': norm['items'] ?? const <dynamic>[],
          },
        if (target != null) 'target': target,
        'actual_consumptions': <Map<String, dynamic>>[],
        'photos': <Map<String, dynamic>>[],
        'allowed_actions': const ['execute', 'submit_review'],
      };
      if (!schedule && eq != null) {
        eq['state'] = 'in_repair';
        eq['has_open_repair'] = true;
      }
      _repairVersions[uuid] = 1;
      repairs.add(created);
      if (idemKey != null && idemKey.isNotEmpty) {
        _createdRepairsByIdemKey[idemKey] = created;
      }
      repairHistoryByUuid[uuid] = [
        repairHistoryEntryJson(
          id: ++_historySeq,
          action: 'created',
          actorFullname: user.fullName,
          newStatus: created['status'] as String,
        ),
      ];
      return FakeHttpResponse.json(
        201,
        created,
        headers: {
          ...accessHeaders,
          'etag': repairEtagFor(uuid),
        },
      );
    }
    if (method == 'GET' &&
        path.startsWith('/v1/company/equipment/') &&
        path.endsWith('/unfinished-repairs')) {
      return FakeHttpResponse.json(200, const [], headers: accessHeaders);
    }
    if (method == 'GET' &&
        path.startsWith('/v1/repairs/') &&
        path.endsWith('/history')) {
      final uuid = path.substring(
        '/v1/repairs/'.length,
        path.length - '/history'.length,
      );
      return FakeHttpResponse.json(
        200,
        repairHistoryByUuid[uuid] ?? const [],
        headers: accessHeaders,
      );
    }
    if (method == 'GET' &&
        path.startsWith('/v1/repairs/') &&
        path.endsWith('/edit-state')) {
      final uuid = path
          .substring('/v1/repairs/'.length, path.length - '/edit-state'.length);
      final found = repairs.where((r) => r['uuid'] == uuid).firstOrNull;
      if (found == null) {
        return FakeHttpResponse.json(
          404,
          {'detail': 'Repair not found'},
          headers: accessHeaders,
        );
      }
      return FakeHttpResponse.json(
        200,
        {
          'status': found['status'] ?? 'open',
          'comment': found['comment'],
          'actual_consumptions_count':
              (found['actual_consumptions'] as List?)?.length ?? 0,
          if (found['target'] != null) 'target': found['target'],
        },
        headers: {
          ...accessHeaders,
          'etag': repairEtagFor(uuid),
        },
      );
    }
    if (method == 'GET' && path.startsWith('/v1/repairs/')) {
      final uuid = path.substring('/v1/repairs/'.length);
      final found = repairs.where((r) => r['uuid'] == uuid).firstOrNull;
      if (found == null) {
        return FakeHttpResponse.json(
          404,
          {'detail': 'Repair not found'},
          headers: accessHeaders,
        );
      }
      return FakeHttpResponse.json(
        200,
        found,
        headers: {
          ...accessHeaders,
          'etag': repairEtagFor(uuid),
        },
      );
    }
    if (method == 'PATCH' && path.startsWith('/v1/repairs/')) {
      final uuid = path.substring('/v1/repairs/'.length);
      final found = repairs.where((r) => r['uuid'] == uuid).firstOrNull;
      if (found == null) {
        return FakeHttpResponse.json(
          404,
          {'detail': 'Repair not found'},
          headers: accessHeaders,
        );
      }
      final body = req.jsonBody;
      final isClaim = body is Map &&
          body.containsKey('responsible_user_uuid') &&
          body.length == 1;
      final ifMatch = req.header('if-match');
      final currentEtag = repairEtagFor(uuid);
      if (!isClaim &&
          ifMatch != null &&
          ifMatch.isNotEmpty &&
          ifMatch != currentEtag) {
        return FakeHttpResponse.json(
          412,
          {
            'code': 'stale_revision',
            'detail': 'Repair was modified on server',
            'current_state': {
              'status': found['status'] ?? 'open',
              'comment': found['comment'],
              'actual_consumptions_count':
                  (found['actual_consumptions'] as List?)?.length ?? 0,
              if (found['target'] != null) 'target': found['target'],
            },
          },
          headers: {
            ...accessHeaders,
            'etag': currentEtag,
          },
        );
      }
      if (body is Map) {
        if (isClaim) {
          found['responsible_user'] = {
            'uuid': user.uuid,
            'fullname': user.fullName,
          };
          found['allowed_actions'] = const ['execute', 'submit_review'];
        } else {
          if (body.containsKey('comment')) found['comment'] = body['comment'];
          if (body['actual_consumptions'] is List) {
            final updatedConsumptions = <Map<String, dynamic>>[];
            for (final item in body['actual_consumptions'] as List) {
              if (item is! Map) continue;
              final spUuid = item['spare_part_uuid']?.toString() ?? '';
              final sp = spareParts.where((s) => s['uuid'] == spUuid).firstOrNull;
              final qty = item['quantity'];
              updatedConsumptions.add({
                'spare_part': {
                  'uuid': spUuid,
                  'name': sp?['name'] ?? spUuid,
                  if (sp?['unit'] != null) 'unit': sp!['unit'],
                },
                'quantity': qty is num ? qty.toStringAsFixed(2) : '$qty',
              });
            }
            found['actual_consumptions'] = updatedConsumptions;
          }
          if (body.containsKey('status')) {
            final oldStatus = found['status']?.toString();
            final newStatus = body['status']?.toString();
            found['status'] = newStatus;
            if (newStatus == 'under_review') {
              found['under_review_at'] = DateTime.now().toUtc().toIso8601String();
              found['allowed_actions'] = const <String>[];
            }
            if (oldStatus != newStatus && newStatus != null) {
              (repairHistoryByUuid[uuid] ??= []).add(
                repairHistoryEntryJson(
                  id: ++_historySeq,
                  action: 'status_changed',
                  actorFullname: user.fullName,
                  oldStatus: oldStatus,
                  newStatus: newStatus,
                ),
              );
            }
          }
        }
      }
      bumpRepairVersion(uuid);
      return FakeHttpResponse.json(
        200,
        found,
        headers: {
          ...accessHeaders,
          'etag': repairEtagFor(uuid),
        },
      );
    }
    if (method == 'POST' &&
        path.startsWith('/v1/repairs/') &&
        path.endsWith('/photos')) {
      final uuid = path.substring(
        '/v1/repairs/'.length,
        path.length - '/photos'.length,
      );
      final idemKey = req.header('idempotency-key');
      if (idemKey != null && _uploadedPhotosByIdemKey.containsKey(idemKey)) {
        return FakeHttpResponse.json(
          200,
          _uploadedPhotosByIdemKey[idemKey]!,
          headers: accessHeaders,
        );
      }
      final found = repairs.where((r) => r['uuid'] == uuid).firstOrNull;
      final existingPhotos = found != null && found['photos'] is List
          ? List<Map<String, dynamic>>.from(
              (found['photos'] as List).whereType<Map<String, dynamic>>(),
            )
          : <Map<String, dynamic>>[];
      final fileCount =
          req.multipartFiles.isEmpty ? 1 : req.multipartFiles.length;
      final added = <Map<String, dynamic>>[];
      for (var i = 0; i < fileCount; i++) {
        final photo = <String, dynamic>{
          'uuid': 'rp-${++_createdInspectionSeq}',
          'url': '$baseUrl/test-assets/photo1.png',
          'order': existingPhotos.length + i,
        };
        added.add(photo);
        existingPhotos.add(photo);
      }
      if (found != null) {
        found['photos'] = existingPhotos;
      }
      if (idemKey != null && idemKey.isNotEmpty) {
        _uploadedPhotosByIdemKey[idemKey] = added;
      }
      return FakeHttpResponse.json(
        201,
        added,
        headers: accessHeaders,
      );
    }

    // --- Уведомления ---
    if (method == 'GET' &&
        path == '/v1/company/notifications/mobile/settings') {
      return FakeHttpResponse.json(
        200,
        notificationSettings,
        headers: accessHeaders,
      );
    }
    if (method == 'PATCH' &&
        path == '/v1/company/notifications/mobile/settings') {
      final body = req.jsonBody;
      if (body is Map<String, dynamic>) {
        for (final entry in body.entries) {
          if ((entry.key == 'type_preferences' ||
                  entry.key == 'status_preferences') &&
              entry.value is Map) {
            final existing = notificationSettings[entry.key];
            final merged = <String, bool>{
              if (existing is Map)
                for (final e in existing.entries)
                  e.key.toString(): e.value == true,
              for (final e in (entry.value as Map).entries)
                e.key.toString(): e.value == true,
            };
            notificationSettings[entry.key] = merged;
          } else {
            notificationSettings[entry.key] = entry.value;
          }
        }
      }
      return FakeHttpResponse.json(
        200,
        notificationSettings,
        headers: accessHeaders,
      );
    }
    if (method == 'GET' && path == '/v1/company/notifications/mobile') {
      final visible = enforceDirectionScoping
          ? [
              for (final n in notifications)
                if (_isNotificationVisibleForUser(n, user)) n,
            ]
          : notifications;
      final skip =
          int.tryParse(req.queryParametersAll['skip']?.firstOrNull ?? '') ?? 0;
      final limit =
          int.tryParse(req.queryParametersAll['limit']?.firstOrNull ?? '') ??
              50;
      final safeStart = skip.clamp(0, visible.length);
      final safeEnd = (safeStart + limit).clamp(0, visible.length);
      final slice = visible.sublist(safeStart, safeEnd);
      final unread = visible.where((n) => n['is_read'] != true).length;
      return FakeHttpResponse.json(
        200,
        {
          'items': slice,
          'unread_count': unread,
          'total': visible.length,
        },
        headers: accessHeaders,
      );
    }
    if (method == 'POST' &&
        path.startsWith('/v1/company/notifications/mobile/') &&
        path.endsWith('/read')) {
      final uuid = path.substring(
        '/v1/company/notifications/mobile/'.length,
        path.length - '/read'.length,
      );
      final visible = enforceDirectionScoping
          ? [
              for (final n in notifications)
                if (_isNotificationVisibleForUser(n, user)) n,
            ]
          : notifications;
      var matched = false;
      for (final n in visible) {
        if (n['uuid'] == uuid) {
          n['is_read'] = true;
          matched = true;
        }
      }
      if (enforceDirectionScoping && !matched) {
        return FakeHttpResponse.json(
          404,
          {'detail': 'Notification not found'},
          headers: accessHeaders,
        );
      }
      final unread = visible.where((n) => n['is_read'] != true).length;
      return FakeHttpResponse.json(
        200,
        {'unread_count': unread},
        headers: accessHeaders,
      );
    }

    return FakeHttpResponse.json(
      404,
      {'detail': 'Unhandled fake route: $method $path'},
      headers: accessHeaders,
    );
  }

  FakeHttpResponse? _validateAnnouncementContract(
    RecordedRequest req,
    Map<String, String> accessHeaders,
  ) {
    if (req.queryParametersAll['surface']?.firstOrNull != 'mobile') {
      return FakeHttpResponse.json(
        422,
        {'detail': 'Query parameter surface=mobile is required'},
        headers: accessHeaders,
      );
    }
    if ((req.header('x-mobile-installation-id') ?? '').trim().isEmpty) {
      return FakeHttpResponse.json(
        400,
        {'detail': 'Header X-Mobile-Installation-ID is required'},
        headers: accessHeaders,
      );
    }
    return null;
  }

  Map<String, dynamic> _buildMeJson(FakeBackendUser user) => {
        'uuid': user.uuid,
        'username': user.username,
        'fullname': user.fullName,
        'effective_role': user.baseRole,
        'custom_role_id': user.customRoleId,
        'access_version': user.accessVersion,
        'permissions': user.permissions.toList()..sort(),
        'user_role': user.roleUuid == null
            ? null
            : {
                'uuid': user.roleUuid,
                'name': user.roleName,
                'is_active': user.roleActive,
              },
        'direction': user.directionUuid == null
            ? null
            : {
                'id': user.customRoleId,
                'uuid': user.directionUuid,
                'name': user.directionName,
              },
        'divisions': user.divisions,
        'access_scope': {
          'company_id': user.companyId,
        },
        'company': {
          'name': user.companyName,
          'logo_url': null,
          'allow_requests_without_qr': allowRequestsWithoutQr,
          'allow_multiple_tasks_per_qr_scan': allowMultipleTasksPerQrScan,
          'timezone': companyTimezone,
        },
      };

  bool _isPprTemplateUuid(String periodicTaskUuid) {
    for (final task in tasks) {
      final pt = task['periodic_task'];
      if (pt is Map &&
          pt['uuid'] == periodicTaskUuid &&
          pt['task_kind'] == 'ppr') {
        return true;
      }
    }
    for (final ppr in pprs) {
      final pprTasks = ppr['tasks'];
      if (pprTasks is! List) continue;
      for (final item in pprTasks) {
        if (item is! Map) continue;
        final pt = item['periodic_task'];
        if (pt is Map &&
            pt['uuid'] == periodicTaskUuid &&
            pt['task_kind'] == 'ppr') {
          return true;
        }
      }
    }
    return false;
  }

  void _applyInspectionSideEffects(
    Map<String, String> fields, {
    String? taskUuid,
  }) {
    final rawConsumptions = fields['actual_consumptions'];
    if (rawConsumptions != null && rawConsumptions.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawConsumptions);
        if (decoded is List) {
          for (final item in decoded) {
            if (item is! Map) continue;
            final spUuid = item['spare_part_uuid']?.toString();
            final qtyRaw = item['quantity'];
            final qty = qtyRaw is num
                ? qtyRaw.toDouble()
                : double.tryParse('$qtyRaw');
            if (spUuid == null || qty == null) continue;
            for (final sp in spareParts) {
              if (sp['uuid'] == spUuid) {
                final cur = double.tryParse('${sp['quantity']}') ?? 0;
                final next = (cur - qty).clamp(0, double.infinity);
                sp['quantity'] = next.toStringAsFixed(2);
              }
            }
          }
        }
      } catch (_) {}
    }
    final rawUsage = fields['usage_updates'];
    var eqUuid = fields['equipment_uuid'];
    if ((eqUuid == null || eqUuid.isEmpty) && taskUuid != null) {
      final task = tasks.where((t) => t['uuid'] == taskUuid).firstOrNull;
      final pt = task?['periodic_task'];
      final eq = pt is Map ? pt['equipment'] : null;
      if (eq is Map) {
        eqUuid = eq['uuid']?.toString();
      }
    }
    if (rawUsage != null && rawUsage.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawUsage);
        if (decoded is List) {
          for (final item in decoded) {
            if (item is! Map) continue;
            final paramUuid = item['usage_parameter_uuid']?.toString();
            final valRaw = item['usage_parameter_value'] ??
                item['current_value'] ??
                item['value'];
            final val = valRaw is num
                ? valRaw.toDouble()
                : double.tryParse('$valRaw');
            if (paramUuid != null && val != null && eqUuid != null) {
              _applyUsageValue(eqUuid, paramUuid, val);
            }
          }
        }
      } catch (_) {}
    }
  }

  bool _isTaskVisibleForUser(
    Map<String, dynamic> task,
    FakeBackendUser user,
  ) {
    final inspectorUuid =
        task['inspector'] is Map ? (task['inspector'] as Map)['uuid'] : null;
    if (inspectorUuid == user.uuid) return true;
    final mode = task['problem_direction_mode'] as String?;
    if (mode == 'none') return false;
    final dirUuid =
        task['direction'] is Map ? (task['direction'] as Map)['uuid'] : null;
    final dirs = task['directions'] is List
        ? [
            for (final d in task['directions'] as List)
              if (d is Map && d['uuid'] is String) d['uuid'] as String,
          ]
        : const <String>[];
    final hasAllDirections =
        user.permissions.contains(Perm.scopeAllDirections);
    if (mode == 'single') {
      if (hasAllDirections) return true;
      return user.directionUuid != null &&
          (dirUuid == user.directionUuid || dirs.contains(user.directionUuid));
    }
    if (task['direction_scope'] == 'all') return true;
    return user.directionUuid != null &&
        (dirUuid == user.directionUuid || dirs.contains(user.directionUuid));
  }

  bool _isNotificationVisibleForUser(
    Map<String, dynamic> notification,
    FakeBackendUser user,
  ) {
    final targetUserUuid = notification['target_user_uuid'] as String?;
    if (targetUserUuid != null && targetUserUuid.isNotEmpty) {
      return targetUserUuid == user.uuid;
    }
    final payload = notification['payload'] is Map
        ? notification['payload'] as Map
        : const <String, dynamic>{};
    final dirUuid = payload['direction'] is Map
        ? (payload['direction'] as Map)['uuid'] as String?
        : (payload['target_role'] is Map
            ? (payload['target_role'] as Map)['uuid'] as String?
            : null);
    if (dirUuid == null || dirUuid.isEmpty) return true;
    if (user.permissions.contains(Perm.scopeAllDirections)) return true;
    return user.directionUuid == dirUuid;
  }

  void _createProblemTaskSideEffects({
    required String inspectionUuid,
    required Map<String, String> fields,
    required List<({String name, String? filename, List<int> bytes})> files,
    required Map<String, dynamic>? direction,
  }) {
    final eqUuid = (fields['equipment_uuid'] ?? '').trim();
    final eq = equipment.where((e) => e['uuid'] == eqUuid).firstOrNull;
    final eqId = (eq?['id'] as int?) ?? 1;
    final eqName = (eq?['name'] as String?) ?? 'Оборудование';
    final isOther = fields['is_other_fault'] == 'true';
    final comment = (fields['comment'] ?? '').trim();
    final faultUuid = (fields['fault_uuid'] ?? '').trim();
    final fault = isOther
        ? null
        : typicalProblems.where((f) => f['uuid'] == faultUuid).firstOrNull;
    final priority = isOther
        ? (fields['priority'] ?? 'medium').trim()
        : (fault?['default_priority']?.toString() ?? 'medium');
    final faultTitle = fault?['title']?.toString().trim() ?? '';
    final String description;
    if (!isOther && faultTitle.isNotEmpty) {
      description = comment.isNotEmpty
          ? 'Неисправность: $faultTitle\nКомментарий: $comment'
          : 'Неисправность: $faultTitle';
    } else {
      description = comment.isNotEmpty ? comment : 'Проблема';
    }
    final mode = direction != null ? 'single' : 'none';
    final dirRef = direction == null
        ? null
        : {
            'id': direction['id'],
            'uuid': direction['uuid'],
            'name': direction['name'],
          };
    Map<String, dynamic>? target;
    final compUuid = (fields['component_uuid'] ?? '').trim();
    if (compUuid.isNotEmpty) {
      final rawComps = eq?['components'];
      final comps = rawComps is List ? rawComps : const <dynamic>[];
      final comp = comps
          .whereType<Map>()
          .where((c) => c['uuid'] == compUuid)
          .firstOrNull;
      if (comp != null) {
        target = {
          'kind': comp['kind'] ?? 'node',
          'component_uuid': comp['uuid'],
          'path': comp['path'] ?? [comp['name']],
        };
      }
    }
    final copiedPhotos = [
      for (var i = 0; i < files.length; i++)
        {
          'uuid': 'pt-photo-$inspectionUuid-$i',
          'url': '/test-assets/problem-photo-$i.png',
        },
    ];
    final taskUuid = 'problem-task-$inspectionUuid';
    final ptUuid = 'problem-pt-$inspectionUuid';
    tasks.add(
      taskJson(
        uuid: taskUuid,
        periodicTaskUuid: ptUuid,
        periodicTaskId: 5000 + _createdInspectionSeq,
        title: 'Проблема',
        description: description,
        resultStatus: mode == 'none' ? 'open' : 'scheduled',
        priority: priority,
        equipmentUuid: eqUuid,
        equipmentId: eqId,
        equipmentName: eqName,
        periodicityRule: 'once',
        targetType: 'ad_hoc',
        target: target,
        issuedTarget: target,
        periodicTaskPhotos: copiedPhotos,
        directionScope: dirRef != null ? 'single' : 'all',
        problemDirectionMode: mode,
        direction: dirRef,
        directions: dirRef != null ? [dirRef] : const [],
        allowedActions: const ['execute', 'take'],
      ),
    );
    if (dirRef != null) {
      notifications.add(
        notificationJson(
          uuid: 'notif-new-task-$inspectionUuid',
          notificationType: 'new_task',
          title: 'Новая задача: Проблема',
          description: '$description\nНаправление: ${dirRef['name']}',
          equipmentUuid: eqUuid,
          equipmentName: eqName,
          inspectionUuid: taskUuid,
          targetScope: 'role',
          payload: {
            'periodic_task': {'direction_mode': 'single'},
            'direction': dirRef,
            'target_role': dirRef,
          },
        ),
      );
      if (priority == 'high') {
        notifications.add(
          notificationJson(
            uuid: 'notif-high-$inspectionUuid',
            notificationType: 'inspection_high_priority',
            title: 'Высокий приоритет: $eqName',
            description: description,
            priority: 'high',
            priorityDisplay: 'Высокий',
            equipmentUuid: eqUuid,
            equipmentName: eqName,
            inspectionUuid: taskUuid,
            targetScope: 'role',
            payload: {
              'target_role': dirRef,
              'direction': dirRef,
            },
          ),
        );
      }
    }
  }

  void _applyUsageValue(String eqUuid, String paramUuid, double value) {
    for (final eq in equipment) {
      if (eq['uuid'] != eqUuid) continue;
      final params = eq['usage_parameters'];
      if (params is! List) continue;
      for (final p in params) {
        if (p is Map && p['uuid'] == paramUuid) {
          p['current_value'] = value.toStringAsFixed(2);
        }
      }
    }
  }

  Map<String, dynamic> _syncPage(List<Map<String, dynamic>> items) => {
        'items': items,
        'deleted': const <String>[],
        'sync_until': DateTime.now().toUtc().toIso8601String(),
        'next_cursor': null,
      };

  /// Постраничная выдача с честным курсором `offset:<N>` и/или `skip`/`limit`.
  Map<String, dynamic> _paginatedSyncPage(
    List<Map<String, dynamic>> all,
    RecordedRequest req,
  ) {
    final limit = int.tryParse(req.queryParametersAll['limit']?.firstOrNull ?? '') ??
        100;
    final cursor = req.queryParametersAll['cursor']?.firstOrNull;
    var start = 0;
    if (cursor != null && cursor.startsWith('offset:')) {
      start = int.tryParse(cursor.substring('offset:'.length)) ?? 0;
    } else {
      start = int.tryParse(req.queryParametersAll['skip']?.firstOrNull ?? '') ??
          0;
    }
    final safeStart = start.clamp(0, all.length);
    final safeEnd = (safeStart + limit).clamp(0, all.length);
    final slice = all.sublist(safeStart, safeEnd);
    final nextCursor = safeEnd < all.length ? 'offset:$safeEnd' : null;
    return {
      'items': slice,
      'deleted': const <String>[],
      'sync_until': DateTime.now().toUtc().toIso8601String(),
      'next_cursor': nextCursor,
    };
  }

  String _strongEtagOf(String content) {
    // Детерминированный сильный ETag для условных справочников (`If-None-Match`).
    var hash = 0x811c9dc5;
    for (final byte in utf8.encode(content)) {
      hash ^= byte;
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    return '"${hash.toRadixString(16).padLeft(8, '0')}"';
  }

  bool _matchesIfNoneMatch(String? header, String etag) {
    if (header == null || header.trim().isEmpty) return false;
    final trimmed = header.trim();
    if (trimmed == '*') return true;
    for (final raw in trimmed.split(',')) {
      var candidate = raw.trim();
      if (candidate.startsWith('W/') || candidate.startsWith('w/')) {
        candidate = candidate.substring(2).trim();
      }
      if (candidate == etag) return true;
    }
    return false;
  }

  Future<void> _writeResponse(
    HttpResponse target,
    FakeHttpResponse res,
  ) async {
    target.statusCode = res.statusCode;
    // Закрываем TCP-соединение после ответа, чтобы dart:io HttpClient не
    // держал 20-секундные keep-alive таймеры в FakeAsync-зоне widget-тестов.
    target.headers.set(HttpHeaders.connectionHeader, 'close');
    res.headers.forEach((k, v) => target.headers.set(k, v));
    final body = res.body;
    if (body is String) {
      target.add(utf8.encode(body));
    } else if (body is List<int>) {
      target.add(body);
    }
    await target.close();
  }
}

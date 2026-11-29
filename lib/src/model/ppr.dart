import 'component_target.dart';

/// ППР — планово-предупредительный ремонт со своим набором периодических
/// задач. Мобильному клиенту нужны актуальные
/// (незакрытые) ППР: по ним показывается кнопка «ППР» на главном экране,
/// группа «ППР» в списке задач оборудования и экран задач ППР.
class Ppr {
  final String uuid;

  /// Название ППР. Необязательное — ППР могут создавать без имени.
  final String? title;

  /// Статус с сервера: `QUEUED`, `IN_PROGRESS` и т. д. (`PprStatus`).
  final String status;

  /// UUID периодических задач с активным членством в этом ППР.
  final Set<String> periodicTaskUuids;

  /// UUID незакрытых осмотров задач этого ППР. Их подгружаем поштучно:
  /// в общей выборке задач осмотр может отсутствовать, если у него вышел
  /// срок, а задача ППР актуальна, пока ППР не закрыт.
  final Set<String> inspectionUuids;

  /// UUID осмотров уже выполненных задач ППР. Нужны, чтобы посчитать, сколько
  /// задач ППР закрыл лично пользователь: в списках таких задач уже нет.
  final Set<String> completedInspectionUuids;

  /// Счётчики с сервера — прогресс ППР целиком, по всем ролям сразу.
  /// Обходчику показываем прогресс по его задачам (см. `DataProvider`),
  /// эти счётчики остаются для отладки и возможных общих экранов.
  final int tasksCount;
  final int completedTasksCount;

  /// Задачи ППР, которые ждут оборудование «В работе» (бэкенд `6296b61`):
  /// ППР идёт, а экземпляра у задачи ещё нет — сервер выдаст его, когда
  /// оборудование переведут «В работе». Все задачи ППР, без отбора по области
  /// обходчика: отбор — `DataProvider.pprWaitingTasksForUser`.
  final List<PprWaitingTask> waitingTasks;

  const Ppr({
    required this.uuid,
    required this.title,
    required this.status,
    required this.periodicTaskUuids,
    this.inspectionUuids = const {},
    this.completedInspectionUuids = const {},
    this.tasksCount = 0,
    this.completedTasksCount = 0,
    this.waitingTasks = const [],
  });

  static const String statusQueued = 'QUEUED';
  static const String statusInProgress = 'IN_PROGRESS';

  bool get isInProgress => status == statusInProgress;

  /// Заголовок для UI: имя ППР, а если его нет — просто «ППР».
  String get displayTitle {
    final t = title?.trim() ?? '';
    return t.isEmpty ? 'ППР' : t;
  }

  /// Заголовок группы «ППР» в списке задач оборудования: «ППР» для ППР без
  /// имени и «ППР · Название» — для именованного.
  String get groupTitle {
    final t = title?.trim() ?? '';
    return t.isEmpty ? 'ППР' : 'ППР · $t';
  }

  String get statusLabel {
    switch (status) {
      case statusInProgress:
        return 'В работе';
      case statusQueued:
        return 'В очереди';
      default:
        return '';
    }
  }

  /// Разбор ответа `/v1/company/ppr/` (список) вместе с уже собранными из
  /// детального ответа UUID периодических задач.
  factory Ppr.fromListJson(
    Map<String, dynamic> json,
    Set<String> periodicTaskUuids,
    Set<String> inspectionUuids,
    Set<String> completedInspectionUuids, {
    List<PprWaitingTask> waitingTasks = const [],
  }) {
    return Ppr(
      uuid: json['uuid'] as String,
      title: json['title'] as String?,
      status: (json['status'] as String?) ?? '',
      periodicTaskUuids: periodicTaskUuids,
      inspectionUuids: inspectionUuids,
      completedInspectionUuids: completedInspectionUuids,
      tasksCount: (json['tasks_count'] as int?) ?? 0,
      completedTasksCount: (json['completed_tasks_count'] as int?) ?? 0,
      waitingTasks: waitingTasks,
    );
  }

  /// Кэш в `stringBox` хранится обычным JSON — отдельный Hive-адаптер ради
  /// пары полей заводить незачем.
  Map<String, dynamic> toJson() => {
        'uuid': uuid,
        'title': title,
        'status': status,
        'periodic_task_uuids': periodicTaskUuids.toList(),
        'inspection_uuids': inspectionUuids.toList(),
        'completed_inspection_uuids': completedInspectionUuids.toList(),
        'tasks_count': tasksCount,
        'completed_tasks_count': completedTasksCount,
        'waiting_tasks': [for (final task in waitingTasks) task.toJson()],
      };

  factory Ppr.fromJson(Map<String, dynamic> json) {
    return Ppr(
      uuid: json['uuid'] as String,
      title: json['title'] as String?,
      status: (json['status'] as String?) ?? '',
      periodicTaskUuids:
          ((json['periodic_task_uuids'] as List<dynamic>?) ?? const [])
              .map((e) => e as String)
              .toSet(),
      inspectionUuids:
          ((json['inspection_uuids'] as List<dynamic>?) ?? const [])
              .map((e) => e as String)
              .toSet(),
      completedInspectionUuids:
          ((json['completed_inspection_uuids'] as List<dynamic>?) ?? const [])
              .map((e) => e as String)
              .toSet(),
      tasksCount: (json['tasks_count'] as int?) ?? 0,
      completedTasksCount: (json['completed_tasks_count'] as int?) ?? 0,
      // Кэш прошлой версии ждущих задач не знает — пусто.
      waitingTasks: [
        for (final item in (json['waiting_tasks'] as List<dynamic>?) ?? const [])
          if (PprWaitingTask.fromJson(item) case final task?) task,
      ],
    );
  }
}

/// Задача ППР, которая ждёт оборудование «В работе» (бэкенд `6296b61`):
/// элемент `tasks[]` ответа `GET /v1/company/ppr/{uuid}` с
/// `waiting_for_equipment` и активным членством.
class PprWaitingTask {
  final String periodicTaskUuid;
  final String title;
  final String? equipmentName;

  /// Состояние оборудования (`equipment_state`), `null` — не задано.
  final String? equipmentState;

  /// Путь целевого компонента из `periodic_task.target` (бэкенд `b424d9a`)
  /// или устаревшего текстового `periodic_task.node`.
  final String? targetPath;

  const PprWaitingTask({
    required this.periodicTaskUuid,
    required this.title,
    this.equipmentName,
    this.equipmentState,
    this.targetPath,
  });

  /// Из элемента `tasks[]` детального ответа ППР. `null` — задача не ждёт
  /// оборудование, вышла из ППР или без периодической задачи.
  static PprWaitingTask? fromPprTask(Object? task) {
    if (task is! Map) return null;
    if (task['active_membership'] != true) return null;
    if (task['waiting_for_equipment'] != true) return null;
    final periodic = task['periodic_task'];
    if (periodic is! Map) return null;
    final uuid = periodic['uuid'];
    if (uuid is! String || uuid.isEmpty) return null;
    final title = periodic['title'];
    final equipment = periodic['equipment_name'];
    final state = task['equipment_state'];
    final target = ComponentTarget.fromJson(periodic['target']);
    final rawNode = periodic['node'];
    final node = target != null
        ? target.pathLabel
        : (rawNode is String && rawNode.trim().isNotEmpty
            ? rawNode.trim()
            : null);
    return PprWaitingTask(
      periodicTaskUuid: uuid,
      title: title is String && title.isNotEmpty ? title : 'Задача ППР',
      equipmentName: equipment is String && equipment.isNotEmpty ? equipment : null,
      equipmentState: state is String && state.isNotEmpty ? state : null,
      targetPath: node,
    );
  }

  Map<String, dynamic> toJson() => {
        'periodic_task_uuid': periodicTaskUuid,
        'title': title,
        'equipment_name': equipmentName,
        'equipment_state': equipmentState,
        if (targetPath != null) 'target_path': targetPath,
      };

  static PprWaitingTask? fromJson(Object? json) {
    if (json is! Map) return null;
    final uuid = json['periodic_task_uuid'];
    final title = json['title'];
    if (uuid is! String || uuid.isEmpty || title is! String) return null;
    final equipment = json['equipment_name'];
    final state = json['equipment_state'];
    final targetPath = json['target_path'];
    return PprWaitingTask(
      periodicTaskUuid: uuid,
      title: title,
      equipmentName: equipment is String ? equipment : null,
      equipmentState: state is String ? state : null,
      targetPath: targetPath is String && targetPath.isNotEmpty
          ? targetPath
          : null,
    );
  }
}

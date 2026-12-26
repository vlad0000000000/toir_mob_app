import 'dart:convert';

import 'access_profile.dart';

/// Доступ к экземпляру задачи — как его видит сервер: кто исполнитель, к
/// каким направлениям экземпляр привязан и что текущему пользователю с ним
/// можно сделать.
///
/// Берётся из того же ответа `GET /v1/company/fault_inspections/`, что и
/// [Task]: поля `inspector`, `direction_scope`, `directions`,
/// `allowed_actions`. Сервер считает их по **сохранённому контексту
/// экземпляра**, а не по шаблону задачи: `periodic_task.custom_roles` у общей
/// задачи пустой, а у шаблона, переназначенного после создания экземпляра,
/// уже другой.
///
/// В Hive хранится JSON-строкой последним полем `Task` — без нового `typeId`
/// и без правки вложенных адаптеров.
class TaskAccess {
  /// Исполнитель — тот, кто взял экземпляр или записал результат. `null` —
  /// ещё никто.
  final String? inspectorUuid;

  /// `single`, `all` (общая задача компании) или `legacy_multiple`; `null` —
  /// прямой осмотр, а не экземпляр задачи.
  final String? directionScope;

  /// Действующие направления экземпляра: одно у `single`, все сохранённые у
  /// `legacy_multiple`, пусто у общей.
  final List<AccessRef> directions;

  /// Подсказка сервера, что пользователю можно: `take`, `execute`, `edit`,
  /// `review`, `reassign`. Сервер всё равно перепроверяет каждое действие.
  final List<String> allowedActions;

  /// Проверяющий вернул результат исполнителю на доработку (`review.state =
  /// returned`). Статус осмотра при этом остаётся `closed` — по нему одному
  /// возврат не узнать.
  final bool returned;

  /// Причина возврата — комментарий проверяющего.
  final String? returnComment;

  /// Кто вернул — ФИО проверяющего.
  final String? returnedBy;

  /// Версия результата (`review.revision`): растёт на каждом возврате.
  /// Повторную сдачу сервер принимает только с текущей — она уходит в
  /// осмотре полем `review_revision` (`Scan.reviewRevision`).
  final int reviewRevision;

  /// Режим направления для разовой задачи «Проблема» (`'none'` | `'single'`,
  /// бэкенд `04a8858`). `null` — обычная периодическая/плановая задача.
  ///
  /// Сервер намеренно сохраняет `direction_scope: 'all'` при `'none'` ради
  /// старых клиентов, поэтому [problemDirectionMode] имеет приоритет над
  /// [directionScope] при определении [isShared] и подписи списка задач.
  final String? problemDirectionMode;

  /// Основное направление экземпляра (`json['direction']`, бэкенд `04a8858`).
  final AccessRef? direction;

  /// Приоритет экземпляра (`'low' | 'medium' | 'high'`). Хранится внутри JSON
  /// [TaskAccess], чтобы не менять бинарную схему `TaskAdapter`.
  final String? priority;

  const TaskAccess({
    this.inspectorUuid,
    this.directionScope,
    this.directions = const [],
    this.allowedActions = const [],
    this.returned = false,
    this.returnComment,
    this.returnedBy,
    this.reviewRevision = 0,
    this.problemDirectionMode,
    this.direction,
    this.priority,
  });

  static const String scopeAll = 'all';
  static const String problemModeNone = 'none';
  static const String problemModeSingle = 'single';
  static const String actionExecute = 'execute';
  static const String actionEdit = 'edit';

  /// Общая задача компании — её выполняет любой, у кого есть право.
  /// Разовая задача «Проблема» (`problemDirectionMode != null`) никогда не
  /// считается общей, даже если старое поле `directionScope` равно `'all'`.
  bool get isShared =>
      problemDirectionMode == null && directionScope == scopeAll;

  /// Экземпляр периодической задачи, а не прямой осмотр. Сервер отдаёт
  /// `direction_scope` только экземплярам (`is_task_instance`), и смысл
  /// [inspectorUuid] у них разный: у экземпляра — исполнитель, у прямого
  /// осмотра — автор.
  bool get isTaskInstance => directionScope != null;

  bool can(String action) => allowedActions.contains(action);

  /// Доступ из ответа осмотра — или `null`, если сервер ролей доступа не
  /// знает (прошлая версия бэкенда: в ответе нет `allowed_actions`).
  ///
  /// Отличаем «поля нет» от «поле пустое»: пустой `allowed_actions: []` —
  /// явный ответ «выполнять нельзя», а отсутствие поля — старый контракт, при
  /// котором видимость решает прежнее правило по должности. Без этой разницы
  /// на старом сервере у обходчика пропадали все плановые задачи.
  static TaskAccess? fromServer(Map<String, dynamic> json) =>
      json.containsKey('allowed_actions')
          ? TaskAccess.fromInspectionJson(json)
          : null;

  factory TaskAccess.fromInspectionJson(Map<String, dynamic> json) {
    final inspector = json['inspector'];
    final uuid = inspector is Map ? inspector['uuid'] : null;
    // Проверка результата — только у экземпляра задачи; у прямого осмотра
    // и у сервера прошлой версии блока нет.
    final review = json['review'];
    final returnedBy = review is Map ? review['returned_by'] : null;
    final revision = review is Map ? review['revision'] : null;
    final rawProblemMode = json['problem_direction_mode'];
    final problemMode =
        rawProblemMode is String && rawProblemMode.trim().isNotEmpty
            ? rawProblemMode.trim()
            : null;
    final rawPriority = json['priority'];
    final priority = rawPriority is String && rawPriority.trim().isNotEmpty
        ? rawPriority.trim().toLowerCase()
        : null;
    return TaskAccess(
      inspectorUuid: uuid is String && uuid.isNotEmpty ? uuid : null,
      directionScope: json['direction_scope'] as String?,
      directions: _refs(json['directions']),
      allowedActions: [
        if (json['allowed_actions'] case final List<dynamic> raw)
          ...raw.whereType<String>(),
      ],
      returned: review is Map && review['state'] == 'returned',
      returnComment: review is Map ? review['return_comment'] as String? : null,
      returnedBy: returnedBy is Map ? returnedBy['fullname'] as String? : null,
      reviewRevision: revision is int ? revision : 0,
      problemDirectionMode: problemMode,
      direction: AccessRef.fromJson(json['direction']),
      priority: priority,
    );
  }

  Map<String, dynamic> toJson() => {
        if (inspectorUuid != null) 'inspector_uuid': inspectorUuid,
        if (directionScope != null) 'direction_scope': directionScope,
        'directions': [for (final ref in directions) ref.toJson()],
        'allowed_actions': allowedActions,
        if (returned) 'returned': true,
        if (returnComment != null) 'return_comment': returnComment,
        if (returnedBy != null) 'returned_by': returnedBy,
        if (reviewRevision != 0) 'review_revision': reviewRevision,
        if (problemDirectionMode != null)
          'problem_direction_mode': problemDirectionMode,
        if (direction != null) 'direction': direction!.toJson(),
        if (priority != null) 'priority': priority,
      };

  /// Разбор строки из Hive ([encode]). Поля возврата у записей прошлой
  /// версии отсутствуют — значит «не возвращено», как и было.
  factory TaskAccess.fromJson(Map<String, dynamic> json) {
    final revision = json['review_revision'];
    final rawProblemMode = json['problem_direction_mode'];
    final rawPriority = json['priority'];
    return TaskAccess(
      inspectorUuid: json['inspector_uuid'] as String?,
      directionScope: json['direction_scope'] as String?,
      directions: _refs(json['directions']),
      allowedActions: [
        if (json['allowed_actions'] case final List<dynamic> raw)
          ...raw.whereType<String>(),
      ],
      returned: json['returned'] == true,
      returnComment: json['return_comment'] as String?,
      returnedBy: json['returned_by'] as String?,
      reviewRevision: revision is int ? revision : 0,
      problemDirectionMode:
          rawProblemMode is String && rawProblemMode.trim().isNotEmpty
              ? rawProblemMode.trim()
              : null,
      direction: AccessRef.fromJson(json['direction']),
      priority: rawPriority is String && rawPriority.trim().isNotEmpty
          ? rawPriority.trim().toLowerCase()
          : null,
    );
  }

  /// `null` — строки нет (запись прошлой версии) или она не разбирается:
  /// доступ неизвестен, а не «ничего нельзя».
  static TaskAccess? decode(String? stored) {
    if (stored == null || stored.isEmpty) return null;
    try {
      final data = jsonDecode(stored);
      return data is Map<String, dynamic> ? TaskAccess.fromJson(data) : null;
    } catch (_) {
      return null;
    }
  }

  String encode() => jsonEncode(toJson());

  static List<AccessRef> _refs(Object? raw) => [
        if (raw is List)
          for (final item in raw)
            if (AccessRef.fromJson(item) case final ref?) ref,
      ];
}

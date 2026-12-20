import '../model/component_target.dart';

/// Компоненты, на которые можно уточнить осмотр (бэкенд `c5d685d`, правило
/// `resolve_target` в `backend/services/component_targets.py`).
///
/// [active] — активные компоненты оборудования из кэша структуры
/// ([activeEquipmentComponents]). [taskScopes] — цели выбранных задач при
/// выдаче ([Task.issuedTargetComponentUuid]); пусто — прямой осмотр без
/// задачи, тогда доступны все активные. Для каждой задачи:
/// - `''` — задача на всё оборудование: любой компонент;
/// - uuid блока — сам блок и его потомки;
/// - uuid узла — только этот узел;
/// - `null` (цель неизвестна) или компонента цели нет среди активных —
///   уточнять нельзя: сервер ответил бы `component_outside_task_target`.
///
/// Несколько задач на одном скане — только компоненты, допустимые для
/// **всех**: компонент один на весь пакет осмотров.
List<EquipmentComponentItem> allowedInspectionComponents({
  required List<EquipmentComponentItem> active,
  required List<String?> taskScopes,
}) {
  if (active.isEmpty) return const [];
  final byUuid = {for (final item in active) item.uuid: item};
  final children = <String, List<String>>{};
  for (final item in active) {
    final parent = item.parentUuid;
    if (parent != null) (children[parent] ??= []).add(item.uuid);
  }
  Set<String> subtreeOf(String root) {
    final result = <String>{};
    final stack = [root];
    while (stack.isNotEmpty) {
      final uuid = stack.removeLast();
      if (!result.add(uuid)) continue;
      stack.addAll(children[uuid] ?? const []);
    }
    return result;
  }

  Set<String>? allowed;
  for (final scope in taskScopes) {
    final Set<String> forTask;
    if (scope == null) {
      return const [];
    } else if (scope.isEmpty) {
      forTask = byUuid.keys.toSet();
    } else {
      final target = byUuid[scope];
      if (target == null) return const [];
      forTask = target.isBlock ? subtreeOf(scope) : {scope};
    }
    allowed = allowed == null ? forTask : allowed.intersection(forTask);
  }
  final result = allowed;
  if (result == null) return active;
  return [
    for (final item in active)
      if (result.contains(item.uuid)) item,
  ];
}

/// Есть ли среди выбранных задач хотя бы одна, выданная на конкретный
/// компонент (блок или узел). Для таких задач выбор компонента в форме осмотра
/// скрывается, а осмотр проводится по компоненту самой задачи.
bool hasComponentTargetedTask(Iterable<String?> taskScopes) =>
    taskScopes.any((scope) => scope != null && scope.isNotEmpty);

/// Общий компонент выбранных задач — для прямого осмотра/заявки «Проблема»,
/// созданных в том же пакете, когда выбор компонента скрыт. Возвращает запись,
/// только если выбрана хотя бы одна задача и **все** выбранные задачи имеют
/// один и тот же непустой компонент (блок или узел).
///
/// Если передан [activeComponentUuids] (кэш активных компонентов известен),
/// неактивное уточнение `targetUuid` пропускается в пользу активного
/// `issuedUuid`, а полностью неактивный компонент не наследуется — иначе
/// заявка «Проблема» и прямой осмотр гарантированно получили бы `409
/// inactive_component`.
({String uuid, String? path})? commonTaskComponent(
  Iterable<
      ({
        String? targetUuid,
        String? issuedUuid,
        String? path,
        String? issuedPath,
      })> tasks, {
  Set<String>? activeComponentUuids,
}) {
  bool isUsable(String? uuid) =>
      uuid != null &&
      uuid.isNotEmpty &&
      (activeComponentUuids == null || activeComponentUuids.contains(uuid));

  String? commonUuid;
  String? commonPath;
  var count = 0;
  for (final task in tasks) {
    count++;
    final String? candidate;
    final String? candidatePath;
    if (isUsable(task.targetUuid)) {
      candidate = task.targetUuid;
      candidatePath = (task.path != null && task.path!.isNotEmpty)
          ? task.path
          : (task.issuedPath != null && task.issuedPath!.isNotEmpty
              ? task.issuedPath
              : null);
    } else if (isUsable(task.issuedUuid)) {
      candidate = task.issuedUuid;
      candidatePath = (task.issuedPath != null && task.issuedPath!.isNotEmpty)
          ? task.issuedPath
          : (task.targetUuid == task.issuedUuid &&
                  task.path != null &&
                  task.path!.isNotEmpty
              ? task.path
              : null);
    } else {
      return null;
    }
    if (commonUuid == null) {
      commonUuid = candidate;
      commonPath = candidatePath;
    } else if (commonUuid != candidate) {
      return null;
    } else if (commonPath == null && candidatePath != null) {
      commonPath = candidatePath;
    }
  }
  if (count == 0 || commonUuid == null) return null;
  return (uuid: commonUuid, path: commonPath);
}

/// Есть ли смысл показывать выбор компонента в форме осмотра.
///
/// Для прямого осмотра достаточно непустого [allowed]. Если среди выбранных
/// задач есть хотя бы одна, выданная на конкретный компонент (блок или узел),
/// поле выбора компонента не показывается — осмотр проводится по компоненту
/// из задачи. Для задач на всё оборудование (`''`) выбор показывается, если
/// есть хотя бы один доступный компонент (или на доработке с прежним
/// уточнением нужно дать возможность сбросить его к цели задачи).
bool canRefineInspectionComponent({
  required List<EquipmentComponentItem> allowed,
  required List<String?> taskScopes,
  bool hasRefinedRework = false,
}) {
  if (allowed.isEmpty) return false;
  if (hasComponentTargetedTask(taskScopes)) return false;
  if (taskScopes.isEmpty || hasRefinedRework) return true;
  if (allowed.length > 1) return true;
  final singleUuid = allowed.single.uuid;
  return taskScopes.any((scope) => scope != singleUuid);
}

/// Нужно ли отправлять `reset_component=true` при пересдаче доработки без
/// выбранного компонента ([selectedComponent] == `null`).
///
/// Сбрасываем ранее сохранённое уточнение только при известном кэше структуры
/// [cached], и только когда:
/// - старый уточнённый компонент [targetComponentUuid] больше не активен
///   (автосброс к цели выдачи спасает от гарантированного `409`), либо
/// - выбрана одна эта задача с видимым выбором компонента, где обходчик видел
///   предзаполненный активный компонент и осознанно выбрал «Цель задачи».
///
/// Без кэша структуры (`cached == null`), при скрытом выборе или при
/// мультивыборе с активным уточнением флаг не ставим: сервер сохранит прежнее
/// уточнение, а при неожиданном `409` сработает кнопка сброса в конфликте.
bool shouldResetReworkComponent({
  required List<EquipmentComponentItem>? cached,
  required bool allowComponentPicker,
  required int selectedTaskCount,
  required String? issuedTargetComponentUuid,
  required String? targetComponentUuid,
  required EquipmentComponentItem? selectedComponent,
}) {
  if (selectedComponent != null) return false;
  if (issuedTargetComponentUuid == null) return false;
  if (targetComponentUuid == null ||
      targetComponentUuid.isEmpty ||
      targetComponentUuid == issuedTargetComponentUuid) {
    return false;
  }
  if (cached == null) return false;
  final active = activeEquipmentComponents(cached);
  final refinedStillActive =
      active.any((item) => item.uuid == targetComponentUuid);
  if (!refinedStillActive) return true;
  if (!allowComponentPicker || selectedTaskCount != 1) return false;
  final allowed = allowedInspectionComponents(
    active: active,
    taskScopes: [issuedTargetComponentUuid],
  );
  return canRefineInspectionComponent(
    allowed: allowed,
    taskScopes: [issuedTargetComponentUuid],
    hasRefinedRework: true,
  );
}

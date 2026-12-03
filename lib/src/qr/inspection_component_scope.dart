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

/// Есть ли смысл показывать выбор компонента в форме осмотра.
///
/// Для прямого осмотра достаточно непустого [allowed]. Для задач выбор нужен,
/// если есть более одного варианта или единственный вариант сужает цель хотя
/// бы одной выбранной задачи (например, задача на всё оборудование при одном
/// компоненте у станка). Когда все выбранные задачи уже выданы ровно на этот
/// единственный узел или блок без активных подузлов — уточнять некуда.
/// Исключение — [hasRefinedRework]: на доработке со старым уточнением
/// обходчику может понадобиться сбросить его обратно к цели задачи.
bool canRefineInspectionComponent({
  required List<EquipmentComponentItem> allowed,
  required List<String?> taskScopes,
  bool hasRefinedRework = false,
}) {
  if (allowed.isEmpty) return false;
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

import '../model/component_target.dart';
import '../model/task.dart';

/// Результат отбора задач машины по выбранной ветке (спецификация 1.1):
/// - [direct] — прямые назначения на выбранный уровень (всегда идут первыми);
/// - [nested] — задачи дочерних компонентов (для машины — всех блоков и узлов,
///   для блока — всех его узлов, для узла — пусто).
class BranchFilteredTasks {
  final List<Task> direct;
  final List<Task> nested;

  const BranchFilteredTasks({
    this.direct = const [],
    this.nested = const [],
  });

  List<Task> get all => [...direct, ...nested];
  bool get isEmpty => direct.isEmpty && nested.isEmpty;
  int get length => direct.length + nested.length;
}

/// Цепочка UUID от корня до целевого компонента задачи на момент выдачи.
///
/// Источники в порядке приоритета (строго по UUID, никогда по именам и без
/// обращения к актуальному шаблону `periodic_task`):
/// 1. `task.issuedTargetPathUuids` — работает и при первом запуске без дерева
///    компонентов в кэше;
/// 2. известное дерево компонентов [componentsByUuid] по `parentUuid` — для
///    старых снимков выдачи без `path_uuids`.
///
/// Возвращает `null`, если привязка при выдаче неизвестна, и пустой список для
/// явного назначения на всю машину.
List<String>? issuedTargetUuidChainOf(
  Task task,
  Map<String, EquipmentComponentItem> componentsByUuid,
) {
  if (task.isIssuedTargetUnknown) return null;
  if (task.isIssuedWholeEquipment) return const [];
  final componentUuid = task.issuedTargetComponentUuid;
  if (componentUuid == null || componentUuid.isEmpty) return null;

  final stored = task.issuedTargetPathUuids;
  if (stored != null &&
      stored.isNotEmpty &&
      stored.last == componentUuid) {
    return stored;
  }

  final reversed = <String>[];
  final visited = <String>{};
  String? current = componentUuid;
  while (current != null && current.isNotEmpty && visited.add(current)) {
    reversed.add(current);
    current = componentsByUuid[current]?.parentUuid;
  }
  return reversed.reversed.toList(growable: false);
}

/// Отбирает локальные задачи из Hive по таблице спецификации 1.1:
/// - **Оборудование** (`branch == null`): сначала прямые задачи всей машины и
///   задачи с неизвестной привязкой (`null`), затем задачи всех блоков и узлов;
/// - **Блок** (`branch.isBlock`): сначала прямые задачи блока, затем задачи
///   всех его узлов (задачи всей машины, других веток и неизвестные исключены);
/// - **Узел** (`!branch.isBlock`): только задачи этого узла, без дочерних узлов.
BranchFilteredTasks filterTasksForBranch({
  required List<Task> tasks,
  required EquipmentComponentItem? branch,
  List<EquipmentComponentItem> components = const [],
}) {
  final direct = <Task>[];
  final nested = <Task>[];

  if (branch == null) {
    for (final task in tasks) {
      if (task.isIssuedComponent) {
        nested.add(task);
      } else {
        // Явное назначение на всю машину (`equipment`) и неизвестная привязка
        // (`null`) остаются в общем списке машины.
        direct.add(task);
      }
    }
    return BranchFilteredTasks(direct: direct, nested: nested);
  }

  final byUuid = {for (final item in components) item.uuid: item};
  for (final task in tasks) {
    if (!task.isIssuedComponent) continue;
    final targetUuid = task.issuedTargetComponentUuid!;
    if (targetUuid == branch.uuid) {
      direct.add(task);
      continue;
    }
    if (!branch.isBlock) continue;
    final chain = issuedTargetUuidChainOf(task, byUuid);
    if (chain != null && chain.contains(branch.uuid)) {
      nested.add(task);
    }
  }
  return BranchFilteredTasks(direct: direct, nested: nested);
}

import '../model/component_target.dart';
import '../model/task.dart';
import 'task_models.dart';

/// Компонент, к которому относится задача, — ключ и сегменты пути в дереве.
class TaskComponentKey {
  const TaskComponentKey(
    this.key,
    this.label, {
    required this.segments,
  });

  /// UUID компонента (с префиксом `uuid:` при отсутствии пути) либо
  /// нормализованный путь `path:Блок › Узел`.
  final String key;

  /// Полный путь компонента: `Блок › Узел` (или пустая строка, если пути нет).
  final String label;

  /// Сегменты пути от корневого блока к конечному узлу: `['Блок', 'Узел']`.
  final List<String> segments;
}

List<String> _splitPathSegments(String label) => [
      for (final part in label.split(kComponentPathSeparator))
        if (part.trim().isNotEmpty) part.trim(),
    ];

/// Компонент задачи для раскладки; `null` — задача на всё оборудование.
///
/// Источник — тот же, что у подписи задачи ([Task.nodeLabel]):
/// - есть непустой `targetComponentUuid` — задача на компонент (если путь
///   известен, раскладывается по сегментам `' › '`, иначе попадает в корневую
///   секцию без названия, но не уезжает наверх к задачам на всё оборудование);
/// - цель известна и это всё оборудование (`''`) — верх экрана (`null`);
/// - цели нет вовсе (старый сервер, кэш прошлой версии) — по подписи
///   [Task.nodeLabel]: есть — дерево по её сегментам, нет — всё оборудование.
TaskComponentKey? taskComponentOf(Task task) {
  final uuid = task.targetComponentUuid;
  final label = task.nodeLabel;
  if (uuid != null && uuid.isNotEmpty) {
    final segments =
        label == null ? const <String>[] : _splitPathSegments(label);
    if (segments.isNotEmpty) {
      final normalized = segments.join(kComponentPathSeparator);
      return TaskComponentKey(
        'path:$normalized',
        normalized,
        segments: segments,
      );
    }
    return TaskComponentKey('uuid:$uuid', '', segments: const ['']);
  }
  if (uuid == '' || label == null) return null;
  final segments = _splitPathSegments(label);
  if (segments.isEmpty) return null;
  final normalized = segments.join(kComponentPathSeparator);
  return TaskComponentKey(
    'path:$normalized',
    normalized,
    segments: segments,
  );
}

/// Узел дерева компонентов в раскладке задач оборудования.
///
/// Может содержать задачи, привязанные непосредственно к этому компоненту
/// ([checklists]), и/или дочерние компоненты ([children]), в ветке которых
/// есть задачи. Компоненты без задач в дерево не попадают.
class ComponentSection {
  ComponentSection(
    this.key,
    this.label,
    this.checklists, {
    this.children = const [],
    this.isExpanded = false,
  });

  /// Устойчивый ключ узла в дереве (для `ValueKey` и состояния свёрнутости).
  final String key;

  /// Название этого уровня дерева (`'Привод'` или `'Узел 1'`).
  final String label;

  /// Группы задач по периодичности, привязанные непосредственно к этому
  /// компоненту.
  final List<Checklist> checklists;

  /// Дочерние компоненты (подблоки / узлы), у которых есть задачи.
  final List<ComponentSection> children;

  bool isExpanded;

  /// Число задач непосредственно на этом компоненте (без дочерних узлов).
  int get ownTaskCount =>
      checklists.fold(0, (sum, checklist) => sum + checklist.tasks.length);

  /// Общее число задач на этом компоненте и во всех его дочерних узлах.
  int get taskCount =>
      ownTaskCount + children.fold(0, (sum, child) => sum + child.taskCount);

  /// Все группы периодичности этого компонента и его поддерева.
  Iterable<Checklist> get allChecklists sync* {
    yield* checklists;
    for (final child in children) {
      yield* child.allChecklists;
    }
  }
}

/// Раскладка задач оборудования:
/// - сверху ([top]) — только задачи на всё оборудование (без привязки к
///   компоненту), сгруппированные по периодичности;
/// - ниже ([components]) — дерево компонентов оборудования, в котором
///   присутствуют только компоненты с задачами (напрямую или у потомков), а
///   внутри каждого узла — группы по периодичности и дочерние узлы.
class TaskLayout {
  const TaskLayout(this.top, this.components);

  /// Группы задач, относящихся ко всему оборудованию (без компонента).
  final List<Checklist> top;

  /// Корневые узлы дерева компонентов с задачами.
  final List<ComponentSection> components;

  /// Все группы экрана подряд (верх и всё дерево компонентов): для чипов
  /// фильтра и подсчётов.
  Iterable<Checklist> get allChecklists sync* {
    yield* top;
    for (final section in components) {
      yield* section.allChecklists;
    }
  }
}

class _MutableComponentNode {
  _MutableComponentNode(this.key, this.label);

  final String key;
  final String label;
  final Map<String, List<Task>> groups = {};
  final Map<String, _MutableComponentNode> children = {};
}

int _compareSectionLabels(
  _MutableComponentNode a,
  _MutableComponentNode b,
) {
  final byLower = a.label.toLowerCase().compareTo(b.label.toLowerCase());
  if (byLower != 0) return byLower;
  final byLabel = a.label.compareTo(b.label);
  if (byLabel != 0) return byLabel;
  return a.key.compareTo(b.key);
}

/// Раскладывает задачи [tasks] оборудования на задачи «на всё оборудование»
/// сверху и иерархическое дерево компонентов снизу.
///
/// [groupNameOf] — имя группы задачи (периодичность, «ППР …», «На доработку»,
/// «Назначенные задачи»); пустое — задача не показывается.
/// [compareGroups] — порядок групп, [compareTasks] — порядок задач в группе.
TaskLayout buildTaskLayout(
  List<Task> tasks, {
  required String Function(Task task) groupNameOf,
  required int Function(String a, String b) compareGroups,
  required int Function(Task a, Task b) compareTasks,
}) {
  final top = <String, List<Task>>{};
  final roots = <String, _MutableComponentNode>{};

  for (final task in tasks) {
    final group = groupNameOf(task);
    if (group.isEmpty) continue;
    final component = taskComponentOf(task);
    if (component == null) {
      (top[group] ??= []).add(task);
      continue;
    }
    if (component.label.isEmpty) {
      final node = roots.putIfAbsent(
        component.key,
        () => _MutableComponentNode(component.key, ''),
      );
      (node.groups[group] ??= []).add(task);
      continue;
    }

    var level = roots;
    final prefix = <String>[];
    late _MutableComponentNode current;
    for (final segment in component.segments) {
      prefix.add(segment);
      final nodeKey = 'path:${prefix.join(kComponentPathSeparator)}';
      current = level.putIfAbsent(
        nodeKey,
        () => _MutableComponentNode(nodeKey, segment),
      );
      level = current.children;
    }
    (current.groups[group] ??= []).add(task);
  }

  List<Checklist> checklistsOf(Map<String, List<Task>> groups) {
    final names = groups.keys.toList()..sort(compareGroups);
    return [
      for (final name in names)
        Checklist(name, groups[name]!..sort(compareTasks)),
    ];
  }

  List<ComponentSection> buildSections(
    Map<String, _MutableComponentNode> nodes,
  ) {
    final sorted = nodes.values.toList()..sort(_compareSectionLabels);
    return [
      for (final node in sorted)
        ComponentSection(
          node.key,
          node.label,
          checklistsOf(node.groups),
          children: buildSections(node.children),
        ),
    ];
  }

  return TaskLayout(
    checklistsOf(top),
    buildSections(roots),
  );
}

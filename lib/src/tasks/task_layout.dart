import '../model/task.dart';
import 'task_models.dart';

/// Компонент, к которому относится задача, — ключ и подпись секции.
class TaskComponentKey {
  const TaskComponentKey(this.key, this.label);

  /// UUID компонента; у записи без uuid — `path:` + подпись.
  final String key;

  /// Путь компонента для заголовка секции: `Блок › Узел`.
  final String label;
}

/// Компонент задачи для раскладки; `null` — задача на всё оборудование.
///
/// Источник — тот же, что у подписи задачи ([Task.nodeLabel]), поэтому
/// задача лежит ровно в той секции, чей путь написан у неё в карточке:
/// - есть uuid компонента — секция этого компонента;
/// - цель известна и это всё оборудование (`''`) — верх экрана;
/// - цели нет вовсе (старый сервер, кэш прошлой версии) — по подписи: она
///   есть — секция этого пути, нет — всё оборудование.
TaskComponentKey? taskComponentOf(Task task) {
  final uuid = task.targetComponentUuid;
  final label = task.nodeLabel;
  if (uuid != null && uuid.isNotEmpty) {
    return TaskComponentKey(uuid, label ?? '');
  }
  if (uuid == '' || label == null) return null;
  return TaskComponentKey('path:$label', label);
}

/// Задачи одного компонента: группы по периодичности внутри секции.
class ComponentSection {
  ComponentSection(this.key, this.label, this.checklists,
      {this.isExpanded = false});

  final String key;
  final String label;
  final List<Checklist> checklists;
  bool isExpanded;

  int get taskCount =>
      checklists.fold(0, (sum, checklist) => sum + checklist.tasks.length);
}

/// Раскладка задач оборудования (решение пользователя 30.11.2026): сверху —
/// группы, общие для всего оборудования, и задачи на всё оборудование по
/// периодичности; ниже — секции компонентов, внутри — по периодичности.
class TaskLayout {
  const TaskLayout(this.top, this.components);

  /// Группы над компонентами: сквозные (доработка, ППР, назначенные) и
  /// задачи на всё оборудование.
  final List<Checklist> top;

  /// Секции компонентов — по пути.
  final List<ComponentSection> components;

  /// Все группы экрана подряд: для чипов фильтра и подсчётов.
  Iterable<Checklist> get allChecklists sync* {
    yield* top;
    for (final section in components) {
      yield* section.checklists;
    }
  }
}

/// Раскладывает задачи [tasks] оборудования.
///
/// [groupNameOf] — имя группы задачи (периодичность, «ППР …», «На
/// доработку», «Назначенные задачи»); пустое — задача не показывается.
/// Группы, для которых [isCrossComponent] — `true`, остаются наверху целиком,
/// какой бы компонент ни был у задачи: это срочная работа, её не прячут
/// внутрь секций (подпись компонента у задачи остаётся). [compareGroups] —
/// порядок групп, [compareTasks] — порядок задач в группе.
TaskLayout buildTaskLayout(
  List<Task> tasks, {
  required String Function(Task task) groupNameOf,
  required bool Function(String group) isCrossComponent,
  required int Function(String a, String b) compareGroups,
  required int Function(Task a, Task b) compareTasks,
}) {
  final top = <String, List<Task>>{};
  final byComponent = <String, Map<String, List<Task>>>{};
  final labels = <String, String>{};
  for (final task in tasks) {
    final group = groupNameOf(task);
    if (group.isEmpty) continue;
    final component = isCrossComponent(group) ? null : taskComponentOf(task);
    if (component == null) {
      (top[group] ??= []).add(task);
      continue;
    }
    labels.putIfAbsent(component.key, () => component.label);
    ((byComponent[component.key] ??= {})[group] ??= []).add(task);
  }

  List<Checklist> checklistsOf(Map<String, List<Task>> groups) {
    final names = groups.keys.toList()..sort(compareGroups);
    return [
      for (final name in names)
        Checklist(name, groups[name]!..sort(compareTasks)),
    ];
  }

  final keys = byComponent.keys.toList()
    ..sort((a, b) {
      final byLabel = labels[a]!.compareTo(labels[b]!);
      return byLabel != 0 ? byLabel : a.compareTo(b);
    });
  return TaskLayout(
    checklistsOf(top),
    [
      for (final key in keys)
        ComponentSection(key, labels[key]!, checklistsOf(byComponent[key]!)),
    ],
  );
}

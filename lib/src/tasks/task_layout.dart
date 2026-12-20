import '../model/component_target.dart';
import '../model/task.dart';
import 'task_models.dart';

/// Компонент, к которому относится задача, — ключ и сегменты пути в дереве.
class TaskComponentKey {
  const TaskComponentKey(
    this.key,
    this.label, {
    required this.segments,
    this.codes = const [],
    this.uuid,
    this.pathUuids = const [],
  });

  /// UUID компонента (с префиксом `uuid:` при отсутствии пути) либо
  /// путь `path:` + сегменты через [_keySeparator].
  final String key;

  /// Полный путь компонента: `Блок › Узел` (или пустая строка, если пути нет).
  final String label;

  /// Сегменты пути от корневого блока к конечному узлу: `['Блок', 'Узел']`.
  final List<String> segments;

  /// Коды компонентов для каждого сегмента [segments] (`['ПРВ-01', null]`).
  /// Пустой список, если сервер ещё не прислал `target.path_codes`.
  final List<String?> codes;

  /// UUID компонента, если он известен.
  final String? uuid;

  /// UUID каждого уровня [segments] от корня до компонента
  /// (`target.path_uuids`, бэкенд `c5d685d`). Пустой — цепочки нет: ветки
  /// дерева тогда сводятся по именам.
  final List<String> pathUuids;
}

/// Разделитель сегментов в ключах узлов дерева. Не « › »: имя компонента
/// само может содержать этот символ, и ключи разных путей совпали бы.
const String _keySeparator = '\u001F';

String _pathKeyOf(List<String> segments) =>
    'path:${segments.join(_keySeparator)}';

/// Сегменты подписи старого кэша, где сегментов от сервера нет.
List<String> _splitPathSegments(String label) => [
      for (final part in label.split(kComponentPathSeparator))
        if (part.trim().isNotEmpty) part.trim(),
    ];

/// Компонент задачи для раскладки; `null` — задача на всё оборудование.
///
/// Источник — тот же, что у подписи задачи ([Task.nodeLabel]):
/// - есть непустой `targetComponentUuid` — задача на компонент. Дерево — по
///   сегментам пути от сервера ([Task.targetPathSegments], ревью 01.12.2026:
///   подпись по « › » резать нельзя, имя может содержать этот символ). Пути
///   нет — корневая секция без названия, но не верх экрана;
/// - цель известна и это всё оборудование (`''`) — верх экрана (`null`);
/// - цели нет вовсе (старый сервер, кэш прошлой версии) — по подписи
///   [Task.nodeLabel]: есть — дерево по её сегментам, нет — всё оборудование.
TaskComponentKey? taskComponentOf(Task task) {
  final uuid = task.targetComponentUuid;
  final label = task.nodeLabel;
  final codes = task.targetPathCodes ?? const <String?>[];
  if (uuid != null && uuid.isNotEmpty) {
    final fromServer = [
      for (final segment in task.targetPathSegments ?? const <String>[])
        if (segment.trim().isNotEmpty) segment.trim(),
    ];
    final segments = fromServer.isNotEmpty
        ? fromServer
        : (label == null ? const <String>[] : _splitPathSegments(label));
    if (segments.isNotEmpty) {
      // Цепочка uuid — только вровень с сегментами от сервера.
      final chain = task.targetPathUuids ?? const <String>[];
      return TaskComponentKey(
        _pathKeyOf(segments),
        segments.join(kComponentPathSeparator),
        segments: segments,
        codes: codes,
        uuid: uuid,
        pathUuids: fromServer.isNotEmpty && chain.length == segments.length
            ? chain
            : const [],
      );
    }
    return TaskComponentKey(
      'uuid:$uuid',
      '',
      segments: const [''],
      codes: codes,
      uuid: uuid,
    );
  }
  if (uuid == '' || label == null) return null;
  final segments = _splitPathSegments(label);
  if (segments.isEmpty) return null;
  return TaskComponentKey(
    _pathKeyOf(segments),
    segments.join(kComponentPathSeparator),
    segments: segments,
    codes: codes,
  );
}

/// Компонент задачи для модального выбора по QR-коду строго по снимку выдачи
/// (`issued_target`, спецификация 1.1):
/// - задача, выданная на всё оборудование (в т.ч. уточнённая при доработке),
///   всегда остаётся в общем списке машины (`null`);
/// - задача с неизвестной привязкой (`issued_target == null` и без структурного
///   `targetComponentUuid`), даже при наличии исторического `periodicTask.node`,
///   остаётся в общем списке машины (`null`) — ветка не угадывается по тексту;
/// - задача на компонент раскладывается строго по `issuedTarget*` без отката к
///   актуальному шаблону `periodic_task` и без подмены на позднее уточнение.
TaskComponentKey? issuedTaskComponentOf(Task task) {
  if (task.isIssuedWholeEquipment) return null;
  if (task.isIssuedComponent) {
    final uuid = task.issuedTargetComponentUuid!;
    final segments = task.effectiveIssuedTargetPath ?? const <String>[];
    final codes = task.targetComponentUuid == uuid
        ? (task.targetPathCodes ?? const <String?>[])
        : const <String?>[];
    if (segments.isNotEmpty) {
      final chain = task.issuedTargetPathUuids ?? const <String>[];
      return TaskComponentKey(
        _pathKeyOf(segments),
        segments.join(kComponentPathSeparator),
        segments: segments,
        codes: codes,
        uuid: uuid,
        pathUuids: chain.length == segments.length ? chain : const [],
      );
    }
    return TaskComponentKey(
      'uuid:$uuid',
      '',
      segments: const [''],
      codes: codes,
      uuid: uuid,
    );
  }
  // Привязка выдачи неизвестна: для записей старого кэша (до появления
  // `issuedTargetComponentUuid`), у которых уже есть структурный UUID цели,
  // сохраняем прежнюю раскладку; текстовые `node` без UUID оставляем в общем
  // списке машины.
  final legacyUuid = task.targetComponentUuid;
  if (legacyUuid != null && legacyUuid.isNotEmpty) {
    return taskComponentOf(task);
  }
  return null;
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
    this.code,
    this.children = const [],
    this.isExpanded = false,
  });

  /// Устойчивый ключ узла в дереве (для `ValueKey` и состояния свёрнутости).
  final String key;

  /// Название этого уровня дерева (`'Привод'` или `'Узел 1'`).
  final String label;

  /// Инвентарный/структурный код компонента (например, `'ПРВ-01'`), если его
  /// прислал сервер в `target.path_codes`.
  final String? code;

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
  _MutableComponentNode(this.key, this.label, {this.code});

  final String key;
  final String label;
  String? code;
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
  TaskComponentKey? Function(Task task) componentOf = taskComponentOf,
}) {
  final top = <String, List<Task>>{};
  final roots = <String, _MutableComponentNode>{};

  // Ветки дерева — по uuid компонентов (бэкенд `c5d685d`, `path_uuids`), а не
  // по именам: два физических блока «Привод» — две ветки, даже если задачи
  // есть только на их узлах (ревью 01.12.2026). Для каждого уровня пути
  // собираем, какие uuid под ним известны: из полных цепочек и из самих
  // компонентов задач. Задача без цепочки (снимок прошлой версии, кэш
  // прошлой версии) встаёт на уровень по имени, если под этим именем ровно
  // один известный uuid; их несколько — к какому относится, не сказать.
  final uuidsAt = <String, Set<String>>{};
  for (final task in tasks) {
    if (groupNameOf(task).isEmpty) continue;
    final component = componentOf(task);
    if (component == null || component.label.isEmpty) continue;
    final chain = component.pathUuids;
    for (var i = 0; i < component.segments.length; i++) {
      final prefixKey = _pathKeyOf(component.segments.sublist(0, i + 1));
      final isLeaf = i == component.segments.length - 1;
      final known =
          chain.isNotEmpty ? chain[i] : (isLeaf ? component.uuid : null);
      if (known != null && known.isNotEmpty) {
        (uuidsAt[prefixKey] ??= {}).add(known);
      }
    }
  }

  for (final task in tasks) {
    final group = groupNameOf(task);
    if (group.isEmpty) continue;
    final component = componentOf(task);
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

    final chain = component.pathUuids;
    // Ключ каждого уровня: uuid из цепочки; без неё — сам компонент на
    // последнем уровне, единственный известный uuid под этим именем выше,
    // иначе — имя.
    final levelKeys = <String>[];
    var ambiguousAncestor = false;
    for (var i = 0; i < component.segments.length; i++) {
      final prefixKey = _pathKeyOf(component.segments.sublist(0, i + 1));
      final isLeaf = i == component.segments.length - 1;
      if (chain.isNotEmpty) {
        levelKeys.add('uuid:${chain[i]}');
        continue;
      }
      final own = isLeaf ? component.uuid : null;
      if (own != null && own.isNotEmpty) {
        levelKeys.add('uuid:$own');
        continue;
      }
      final known = uuidsAt[prefixKey] ?? const <String>{};
      if (known.length == 1) {
        levelKeys.add('uuid:${known.single}');
      } else {
        if (known.length > 1) ambiguousAncestor = true;
        levelKeys.add(prefixKey);
      }
    }
    // Предок известен только по имени, а блоков с таким именем несколько:
    // показываем компонент отдельной секцией с полным путём, а не в
    // ложной общей ветке (ревью 01.12.2026).
    if (ambiguousAncestor) {
      final nodeKey = '${component.key}#full#${levelKeys.last}';
      final node = roots.putIfAbsent(
        nodeKey,
        () => _MutableComponentNode(nodeKey, component.label),
      );
      (node.groups[group] ??= []).add(task);
      continue;
    }
    var level = roots;
    late _MutableComponentNode current;
    for (var i = 0; i < component.segments.length; i++) {
      final segment = component.segments[i];
      final rawCode = i < component.codes.length ? component.codes[i] : null;
      final segCode =
          rawCode != null && rawCode.trim().isNotEmpty ? rawCode.trim() : null;
      final nodeKey = levelKeys[i];
      current = level.putIfAbsent(
        nodeKey,
        () => _MutableComponentNode(nodeKey, segment, code: segCode),
      );
      current.code ??= segCode;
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
          code: node.code,
          children: buildSections(node.children),
        ),
    ];
  }

  return TaskLayout(
    checklistsOf(top),
    buildSections(roots),
  );
}

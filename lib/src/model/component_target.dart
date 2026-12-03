import 'dart:convert';

/// Разделитель пути компонента оборудования — единый с веб-админкой.
const String kComponentPathSeparator = ' › ';

/// Целевой компонент оборудования (`ComponentTarget`, бэкенд `f4ed865` /
/// `b424d9a`): приходит в осмотрах (`target`), шаблонах задач
/// (`periodic_task.target`), ППР и ремонтах.
///
/// Отдельного Hive-адаптера намеренно не имеет: модели раскладывают его в
/// плоское поле (`targetPath`), чтобы не тратить `typeId` и не ломать бинарный
/// формат вложенных адаптеров.
class ComponentTarget {
  /// `'equipment'` (всё оборудование), `'block'` (блок) или `'node'` (узел).
  final String kind;
  final String? equipmentUuid;
  final String? componentUuid;
  final List<String> path;

  /// Коды компонентов для каждого сегмента [path] (`target.path_codes`,
  /// например `['ПРВ-01', null]`). Пустой список — сервер ещё не присылает
  /// коды; UI тогда показывает блоки и узлы без суффикса `· КОД`.
  final List<String?> pathCodes;

  /// UUID компонентов для каждого сегмента [path], от корня до
  /// [componentUuid] (`target.path_uuids`, бэкенд `c5d685d`). По ним дерево
  /// задач различает одноимённые блоки. Пустой список — сервер их не
  /// прислал (сервер прошлой версии или снимок, выданный до `c5d685d`) или
  /// они не сходятся с [path]: тогда — по именам.
  final List<String> pathUuids;

  const ComponentTarget({
    required this.kind,
    this.equipmentUuid,
    this.componentUuid,
    this.path = const [],
    this.pathCodes = const [],
    this.pathUuids = const [],
  });

  /// Привязана ли цель к конкретному компоненту (а не ко всему оборудованию).
  bool get isComponent =>
      componentUuid != null && componentUuid!.isNotEmpty && path.isNotEmpty;

  /// Явно выбрано «Всё оборудование» (`component_uuid == null`).
  bool get isWholeEquipment => componentUuid == null || componentUuid!.isEmpty;

  /// Путь компонента для показа: `Система смазки › Масляный насос`.
  /// `null` — выбрано всё оборудование или путь пуст.
  String? get pathLabel =>
      isComponent ? path.join(kComponentPathSeparator) : null;

  /// Разбирает объект `target` из ответа сервера. `null` — поля не было
  /// (старый осмотр или сервер прошлой версии) либо формат нераспознан.
  static ComponentTarget? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final kind = raw['kind'];
    if (kind is! String || kind.isEmpty) return null;
    final equipmentUuid = raw['equipment_uuid'] as String?;
    final componentUuid = raw['component_uuid'] as String?;
    final rawPath = raw['path'];
    final rawPathCodes = raw['path_codes'];
    final rawPathUuids = raw['path_uuids'];
    final path = <String>[];
    final pathCodes = <String?>[];
    // Uuid — только все целиком и вровень с `path`: один пропуск сдвинул бы
    // предков, и ветка ушла бы под чужой блок.
    final pathUuids = <String>[];
    var uuidsUsable = rawPathUuids is List &&
        rawPath is List &&
        rawPathUuids.length == rawPath.length;
    if (rawPath is List) {
      for (var i = 0; i < rawPath.length; i++) {
        final segment = rawPath[i];
        if (segment is! String || segment.trim().isEmpty) continue;
        path.add(segment.trim());
        if (uuidsUsable) {
          final rawUuid = (rawPathUuids as List)[i];
          if (rawUuid is String && rawUuid.trim().isNotEmpty) {
            pathUuids.add(rawUuid.trim());
          } else {
            uuidsUsable = false;
          }
        }
        if (rawPathCodes is List && i < rawPathCodes.length) {
          final rawCode = rawPathCodes[i];
          pathCodes.add(
            rawCode is String && rawCode.trim().isNotEmpty
                ? rawCode.trim()
                : null,
          );
        }
      }
    }
    return ComponentTarget(
      kind: kind,
      equipmentUuid: equipmentUuid,
      componentUuid: componentUuid != null && componentUuid.isNotEmpty
          ? componentUuid
          : null,
      path: path,
      pathCodes: pathCodes.any((code) => code != null) ? pathCodes : const [],
      // Последний uuid — сам компонент цели; не он — массив не про эту цель.
      pathUuids: uuidsUsable &&
              pathUuids.isNotEmpty &&
              pathUuids.length == path.length &&
              pathUuids.last == componentUuid
          ? List.unmodifiable(pathUuids)
          : const [],
    );
  }
}

/// Компонент структуры оборудования (`ComponentRow` из
/// `GET /v1/company/equipment/?include=components` / `include=structure`).
///
/// Хранится в поаккаунтном боксе `equipment_components` (сырым JSON-массивом
/// на оборудование) и используется для выбора блока/узла в ремонтах и осмотрах
/// — в том числе без связи.
class EquipmentComponentItem {
  final String uuid;
  final String? parentUuid;

  /// `'block'` или `'node'`.
  final String kind;
  final String name;
  final String? code;
  final int position;
  final bool isActive;
  final List<String> path;

  const EquipmentComponentItem({
    required this.uuid,
    this.parentUuid,
    required this.kind,
    required this.name,
    this.code,
    this.position = 0,
    required this.isActive,
    this.path = const [],
  });

  bool get isBlock => kind == 'block';

  /// Глубина вложенности в дереве (`0` — корневой блок/узел).
  int get depth => path.length > 1 ? path.length - 1 : 0;

  /// Полный путь компонента через `' › '` (или имя, если путь пуст).
  String get pathLabel =>
      path.isNotEmpty ? path.join(kComponentPathSeparator) : name;

  static EquipmentComponentItem? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final uuid = raw['uuid'];
    final name = raw['name'];
    if (uuid is! String || uuid.isEmpty || name is! String || name.isEmpty) {
      return null;
    }
    final parentUuid = raw['parent_uuid'] as String?;
    final kind = raw['kind'] as String? ?? 'node';
    final code = raw['code'] as String?;
    final rawPath = raw['path'];
    final path = <String>[
      if (rawPath is List)
        for (final segment in rawPath)
          if (segment is String && segment.trim().isNotEmpty) segment.trim(),
    ];
    return EquipmentComponentItem(
      uuid: uuid,
      parentUuid:
          parentUuid != null && parentUuid.isNotEmpty ? parentUuid : null,
      kind: kind,
      name: name.trim(),
      code: code != null && code.trim().isNotEmpty ? code.trim() : null,
      position: (raw['position'] as num?)?.toInt() ?? 0,
      isActive: raw['is_active'] == true,
      path: path,
    );
  }
}

/// Оставляет только компоненты, доступные для привязки работы: активные сами
/// **и** со всеми активными предками.
///
/// Сервер проверяет активность по всей ветке (`resolve_target` в
/// `backend/services/component_targets.py`), и дочерний узел под
/// деактивированным блоком получил бы `409 inactive_component`.
List<EquipmentComponentItem> activeEquipmentComponents(
  List<EquipmentComponentItem> items,
) {
  if (items.isEmpty) return const [];
  final byUuid = {for (final item in items) item.uuid: item};
  bool branchActive(EquipmentComponentItem item) {
    final visited = <String>{};
    EquipmentComponentItem? current = item;
    while (current != null) {
      if (!current.isActive) return false;
      if (!visited.add(current.uuid)) return false;
      final parent = current.parentUuid;
      current = parent == null ? null : byUuid[parent];
    }
    return true;
  }

  return [
    for (final item in items)
      if (branchActive(item)) item,
  ];
}

/// Узел дерева структуры оборудования для отображения в пикере компонентов
/// (аналог `EquipmentStructureNode` из веб-админки).
class EquipmentComponentNode {
  final EquipmentComponentItem item;
  final List<EquipmentComponentNode> children;

  const EquipmentComponentNode({
    required this.item,
    this.children = const [],
  });

  /// Есть ли среди потомков компонент с указанным [uuid] (сам узел не
  /// учитывается — нужно для авто-раскрытия ветки до выбранного узла).
  bool hasDescendant(String? uuid) {
    if (uuid == null || uuid.isEmpty) return false;
    for (final child in children) {
      if (child.item.uuid == uuid || child.hasDescendant(uuid)) {
        return true;
      }
    }
    return false;
  }
}

/// Строит дерево компонентов из плоского списка (`parentUuid` + сортировка
/// братьев по `position`), как `buildEquipmentStructureTree` в веб-админке.
///
/// Если у компонента указан `parentUuid`, которого нет в [items], он
/// поднимается в корень, чтобы не потеряться. Защита [visited] отсекает
/// возможные циклы в данных.
List<EquipmentComponentNode> buildEquipmentComponentTree(
  List<EquipmentComponentItem> items,
) {
  if (items.isEmpty) return const [];

  final knownUuids = {for (final item in items) item.uuid};
  final byParent = <String?, List<EquipmentComponentItem>>{};
  for (final item in items) {
    final key = item.parentUuid != null && knownUuids.contains(item.parentUuid)
        ? item.parentUuid
        : null;
    byParent.putIfAbsent(key, () => <EquipmentComponentItem>[]).add(item);
  }
  for (final siblings in byParent.values) {
    siblings.sort((a, b) => a.position.compareTo(b.position));
  }

  List<EquipmentComponentNode> buildChildren(
    String? parentUuid,
    Set<String> ancestors,
  ) {
    final siblings = byParent[parentUuid];
    if (siblings == null || siblings.isEmpty) return const [];
    final result = <EquipmentComponentNode>[];
    for (final item in siblings) {
      if (!ancestors.add(item.uuid)) continue;
      result.add(EquipmentComponentNode(
        item: item,
        children: buildChildren(item.uuid, ancestors),
      ));
      ancestors.remove(item.uuid);
    }
    return result;
  }

  return buildChildren(null, <String>{});
}

/// Фильтрует дерево компонентов по наименованию и коду без учёта регистра,
/// сохраняя родительские ветки до совпавших потомков (как
/// `filterEquipmentStructureTree` в веб-админке).
List<EquipmentComponentNode> filterEquipmentComponentTree(
  List<EquipmentComponentNode> nodes,
  String query,
) {
  final normalized = query.trim().toLowerCase();
  if (normalized.isEmpty) return nodes;

  final result = <EquipmentComponentNode>[];
  for (final node in nodes) {
    final filteredChildren =
        filterEquipmentComponentTree(node.children, normalized);
    final matchesName = node.item.name.toLowerCase().contains(normalized);
    final matchesCode =
        node.item.code?.toLowerCase().contains(normalized) ?? false;
    if (matchesName || matchesCode || filteredChildren.isNotEmpty) {
      result.add(EquipmentComponentNode(
        item: node.item,
        children: filteredChildren,
      ));
    }
  }
  return result;
}

/// Компоненты оборудования из кэша структуры (бокс `equipment_components`,
/// строка JSON — массив, как его прислал сервер в `include=components`).
/// Все — и отключённые: для выбора их отсекает [activeEquipmentComponents].
/// Строка не разбирается — пусто.
List<EquipmentComponentItem> decodeEquipmentComponents(String? raw) {
  if (raw == null || raw.isEmpty) return const [];
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! List) return const [];
    return [
      for (final item in decoded)
        if (EquipmentComponentItem.fromJson(item) case final component?)
          component,
    ];
  } catch (_) {
    return const [];
  }
}

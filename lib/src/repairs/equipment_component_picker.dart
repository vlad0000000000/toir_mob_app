import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../strings.dart';
import '../design/app_constants.dart';
import '../model/component_target.dart';
import '../widgets/app_bottom_sheet.dart';

/// Результат шторки выбора компонента. Отдельный тип нужен, чтобы отличить
/// «закрыли шторку» (`null`) от «выбрали Всё оборудование» (`component == null`).
class EquipmentComponentChoice {
  final EquipmentComponentItem? component;

  const EquipmentComponentChoice(this.component);
}

/// Статус загрузки структуры оборудования для пикера компонентов.
enum EquipmentComponentsLoadStatus { loading, ready, denied, error }

/// Состояние загрузки активных компонентов оборудования.
class EquipmentComponentsLoadState {
  final EquipmentComponentsLoadStatus status;
  final List<EquipmentComponentItem> components;

  /// Нашлось ли оборудование со структурой в ответе сервера: при `false`
  /// (старый сервер или оборудование вне списочной области) о наличии
  /// компонентов судить нельзя.
  final bool found;
  final String? errorMessage;

  const EquipmentComponentsLoadState.loading()
      : status = EquipmentComponentsLoadStatus.loading,
        components = const [],
        found = false,
        errorMessage = null;

  const EquipmentComponentsLoadState.ready(
    this.components, {
    this.found = true,
  })  : status = EquipmentComponentsLoadStatus.ready,
        errorMessage = null;

  const EquipmentComponentsLoadState.denied()
      : status = EquipmentComponentsLoadStatus.denied,
        components = const [],
        found = false,
        errorMessage = null;

  const EquipmentComponentsLoadState.error(String message)
      : status = EquipmentComponentsLoadStatus.error,
        components = const [],
        found = false,
        errorMessage = message;

  bool get isLoading => status == EquipmentComponentsLoadStatus.loading;
}

/// Значок цели компонента — единый с веб-админкой (`EquipmentComponentPicker`):
/// * `null` / `'equipment'` — кубик (всё оборудование, `spare_part.svg`);
/// * `'block'` — квадрат (блок);
/// * `'node'` — круг (узел).
class ComponentKindIcon extends StatelessWidget {
  final String? kind;
  final Color color;
  final double boxSize;

  const ComponentKindIcon({
    super.key,
    required this.kind,
    required this.color,
    this.boxSize = 18,
  });

  @override
  Widget build(BuildContext context) {
    final blockSize = (boxSize - 2).clamp(12.0, 24.0);
    final nodeSize = (boxSize - 3).clamp(12.0, 24.0);
    final Widget icon = switch (kind) {
      'block' => Icon(
          Icons.check_box_outline_blank_rounded,
          size: blockSize,
          color: color,
        ),
      'node' => Icon(
          Icons.radio_button_unchecked_rounded,
          size: nodeSize,
          color: color,
        ),
      _ => SvgPicture.asset(
          'assets/images/spare_part.svg',
          width: boxSize,
          height: boxSize,
          colorFilter: ColorFilter.mode(color, BlendMode.srcIn),
        ),
    };
    return SizedBox(
      width: boxSize,
      height: boxSize,
      child: Center(child: icon),
    );
  }
}

/// Поле выбора компонента оборудования на форме создания ремонта — как
/// триггер `EquipmentComponentPicker` в веб-админке:
/// * показывается всегда (даже если у оборудования нет компонентов);
/// * значок слева соответствует выбранному типу (куб / квадрат / круг);
/// * у выбранного компонента родительские сегменты пути приглушены, а сам
///   компонент выделен, справа доступна кнопка сброса `×`.
class EquipmentComponentField extends StatelessWidget {
  final EquipmentComponentItem? component;
  final bool isLoading;
  final VoidCallback? onTap;
  final VoidCallback? onClear;

  const EquipmentComponentField({
    super.key,
    required this.component,
    required this.isLoading,
    required this.onTap,
    this.onClear,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final selected = component;
    final segments = selected == null
        ? const <String>[]
        : (selected.path.isNotEmpty ? selected.path : <String>[selected.name]);

    return InkWell(
      borderRadius: BorderRadius.circular(AppConstants.radiusMD),
      onTap: onTap,
      child: Container(
        constraints: const BoxConstraints(
          minHeight: AppConstants.textFieldHeight,
        ),
        padding: const EdgeInsets.symmetric(
          horizontal: AppConstants.spacingMD,
          vertical: 10,
        ),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(AppConstants.radiusMD),
          border: Border.all(color: cs.outlineVariant),
        ),
        child: Row(
          children: [
            ComponentKindIcon(
              kind: selected?.kind,
              color: cs.onSurfaceVariant,
            ),
            const SizedBox(width: AppConstants.spacingSM),
            Expanded(
              child: selected == null
                  ? Text(
                      RepairStrings.componentAllEquipment,
                      style: tt.bodyLarge?.copyWith(color: cs.onSurfaceVariant),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    )
                  : Text.rich(
                      TextSpan(
                        style: tt.bodyLarge,
                        children: [
                          for (var i = 0; i < segments.length - 1; i++)
                            TextSpan(
                              text: '${segments[i]}$kComponentPathSeparator',
                              style: TextStyle(color: cs.onSurfaceVariant),
                            ),
                          TextSpan(
                            text: segments.last,
                            style: TextStyle(
                              fontWeight: FontWeight.w500,
                              color: cs.onSurface,
                            ),
                          ),
                        ],
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
            ),
            if (isLoading) ...[
              const SizedBox(width: AppConstants.spacingXS),
              SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: cs.onSurfaceVariant,
                ),
              ),
            ],
            if (selected != null && onClear != null) ...[
              const SizedBox(width: AppConstants.spacingXS),
              SizedBox(
                width: 32,
                height: 32,
                child: IconButton(
                  padding: EdgeInsets.zero,
                  iconSize: 18,
                  tooltip: RepairStrings.componentClearTooltip,
                  icon: Icon(Icons.close_rounded, color: cs.onSurfaceVariant),
                  onPressed: onClear,
                ),
              ),
            ],
            const SizedBox(width: 2),
            Icon(
              Icons.expand_more_rounded,
              size: 20,
              color: cs.onSurfaceVariant,
            ),
          ],
        ),
      ),
    );
  }
}

/// Открывает шторку выбора компонента оборудования.
Future<EquipmentComponentChoice?> showEquipmentComponentPicker(
  BuildContext context, {
  required ValueListenable<EquipmentComponentsLoadState> loadState,
  String? selectedUuid,
  ValueListenable<String?>? selectedUuidListenable,
  required VoidCallback onRetry,
  String? resetOptionLabel,
  bool showRefreshAction = false,
}) {
  return showModalBottomSheet<EquipmentComponentChoice>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    constraints: appBottomSheetConstraints(context),
    builder: (_) => EquipmentComponentPickerSheet(
      loadState: loadState,
      selectedUuid: selectedUuid,
      selectedUuidListenable: selectedUuidListenable,
      onRetry: onRetry,
      resetOptionLabel: resetOptionLabel,
      showRefreshAction: showRefreshAction,
    ),
  );
}

/// Шторка выбора компонента структуры оборудования — по образцу
/// `EquipmentComponentPicker` из веб-админки:
/// * поиск по наименованию и коду;
/// * пункт сброса («Всё оборудование (без компонента)» или «Цель задачи»)
///   с иконкой куба;
/// * сворачиваемое дерево с вертикальными направляющими, квадратами у блоков,
///   кругами у узлов и моноширинными кодами справа от наименования.
class EquipmentComponentPickerSheet extends StatefulWidget {
  final ValueListenable<EquipmentComponentsLoadState> loadState;
  final String? selectedUuid;

  /// Реактивный источник выбранного компонента: если при «Повторить» внутри
  /// открытой шторки компонент оказался недоступен и сбросился, подсветка
  /// сразу переходит на пункт сброса.
  final ValueListenable<String?>? selectedUuidListenable;
  final VoidCallback onRetry;

  /// Подпись верхнего пункта сброса (выбирает `null`). По умолчанию —
  /// «Всё оборудование (без компонента)»; для осмотра по задаче передаётся
  /// «Цель задачи».
  final String? resetOptionLabel;

  /// Показывать кнопку обновления структуры в заголовке шторки, чтобы можно
  /// было перечитать дерево с сервера и из состояния `ready`.
  final bool showRefreshAction;

  const EquipmentComponentPickerSheet({
    super.key,
    required this.loadState,
    this.selectedUuid,
    this.selectedUuidListenable,
    required this.onRetry,
    this.resetOptionLabel,
    this.showRefreshAction = false,
  });

  @override
  State<EquipmentComponentPickerSheet> createState() =>
      _EquipmentComponentPickerSheetState();
}

class _EquipmentComponentPickerSheetState
    extends State<EquipmentComponentPickerSheet> {
  final _searchController = TextEditingController();
  final Map<String, bool> _expanded = {};
  String _query = '';

  String? get _currentSelectedUuid =>
      widget.selectedUuidListenable?.value ?? widget.selectedUuid;

  @override
  void initState() {
    super.initState();
    widget.selectedUuidListenable?.addListener(_onSelectedChanged);
  }

  @override
  void didUpdateWidget(covariant EquipmentComponentPickerSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedUuidListenable != widget.selectedUuidListenable) {
      oldWidget.selectedUuidListenable?.removeListener(_onSelectedChanged);
      widget.selectedUuidListenable?.addListener(_onSelectedChanged);
    }
  }

  void _onSelectedChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.selectedUuidListenable?.removeListener(_onSelectedChanged);
    _searchController.dispose();
    super.dispose();
  }

  bool _isExpanded(EquipmentComponentNode node, bool expandAll) {
    if (expandAll) return true;
    return _expanded[node.item.uuid] ??
        (node.item.isBlock || node.hasDescendant(_currentSelectedUuid));
  }

  void _toggleNode(EquipmentComponentNode node) {
    final current = _isExpanded(node, false);
    setState(() => _expanded[node.item.uuid] = !current);
  }

  List<_VisibleTreeRow> _flatten(
    List<EquipmentComponentNode> nodes, {
    required int depth,
    required bool expandAll,
  }) {
    final rows = <_VisibleTreeRow>[];
    for (final node in nodes) {
      final open = _isExpanded(node, expandAll);
      rows.add(_VisibleTreeRow(node: node, depth: depth, open: open));
      if (open && node.children.isNotEmpty) {
        rows.addAll(_flatten(
          node.children,
          depth: depth + 1,
          expandAll: expandAll,
        ));
      }
    }
    return rows;
  }

  void _pick(EquipmentComponentItem? item) {
    Navigator.of(context).pop(EquipmentComponentChoice(item));
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final query = _query.trim();

    return SizedBox(
      height: MediaQuery.sizeOf(context).height * kAppBottomSheetMaxHeightFactor,
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppConstants.spacingMD,
              ),
              child: widget.showRefreshAction
                  ? ValueListenableBuilder<EquipmentComponentsLoadState>(
                      valueListenable: widget.loadState,
                      builder: (context, load, _) {
                        final loading =
                            load.status == EquipmentComponentsLoadStatus.loading;
                        return Row(
                          children: [
                            const SizedBox(width: 40),
                            Expanded(
                              child: Text(
                                RepairStrings.componentSheetTitle,
                                style: tt.titleLarge,
                                textAlign: TextAlign.center,
                              ),
                            ),
                            SizedBox(
                              width: 40,
                              height: 40,
                              child: IconButton(
                                tooltip: RepairStrings.componentRetry,
                                onPressed: loading ? null : widget.onRetry,
                                icon: Icon(
                                  Icons.refresh_rounded,
                                  color: loading
                                      ? cs.onSurfaceVariant.withValues(alpha: 0.4)
                                      : cs.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ],
                        );
                      },
                    )
                  : Text(
                      RepairStrings.componentSheetTitle,
                      style: tt.titleLarge,
                      textAlign: TextAlign.center,
                    ),
            ),
            const SizedBox(height: AppConstants.spacingMD),
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppConstants.spacingMD,
              ),
              child: TextField(
                controller: _searchController,
                textInputAction: TextInputAction.search,
                onChanged: (value) => setState(() => _query = value),
                decoration: InputDecoration(
                  hintText: RepairStrings.componentSearchHint,
                  prefixIcon: const Icon(Icons.search_rounded),
                  suffixIcon: _query.isEmpty
                      ? null
                      : IconButton(
                          icon: const Icon(Icons.close_rounded),
                          tooltip: RepairStrings.clearSearch,
                          onPressed: () {
                            _searchController.clear();
                            setState(() => _query = '');
                          },
                        ),
                ),
              ),
            ),
            const SizedBox(height: AppConstants.spacingSM),
            Expanded(
              child: ValueListenableBuilder<EquipmentComponentsLoadState>(
                valueListenable: widget.loadState,
                builder: (context, load, _) {
                  final allTree =
                      load.status == EquipmentComponentsLoadStatus.ready
                          ? buildEquipmentComponentTree(load.components)
                          : const <EquipmentComponentNode>[];
                  final visibleTree = query.isEmpty
                      ? allTree
                      : filterEquipmentComponentTree(allTree, query);
                  final rows = _flatten(
                    visibleTree,
                    // Корневые компоненты стоят на глубине 1 — под пунктом
                    // «Всё оборудование», чтобы направляющая шла от его куба.
                    depth: 1,
                    expandAll: query.isNotEmpty,
                  );

                  return ListView(
                    padding: const EdgeInsets.fromLTRB(
                      AppConstants.spacingMD,
                      AppConstants.spacingXS,
                      AppConstants.spacingMD,
                      AppConstants.spacingXL,
                    ),
                    children: [
                      _WholeEquipmentRow(
                        label: widget.resetOptionLabel ??
                            RepairStrings.componentAllEquipmentOption,
                        selected: _currentSelectedUuid == null,
                        onTap: () => _pick(null),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Divider(
                          height: 1,
                          thickness: 1,
                          color: cs.outlineVariant,
                        ),
                      ),
                      ..._buildBody(context, load, rows),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildBody(
    BuildContext context,
    EquipmentComponentsLoadState load,
    List<_VisibleTreeRow> rows,
  ) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;

    switch (load.status) {
      case EquipmentComponentsLoadStatus.loading:
        return [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 14),
            child: Row(
              children: [
                SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: cs.primary,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    RepairStrings.componentLoading,
                    style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
                  ),
                ),
              ],
            ),
          ),
        ];
      case EquipmentComponentsLoadStatus.denied:
        return [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 14),
            child: Text(
              RepairStrings.componentDenied,
              style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
            ),
          ),
        ];
      case EquipmentComponentsLoadStatus.error:
        return [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  load.errorMessage ?? RepairStrings.componentLoadFailed,
                  style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
                ),
                const SizedBox(height: AppConstants.spacingXS),
                TextButton(
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    minimumSize: const Size(0, 40),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  onPressed: widget.onRetry,
                  child: const Text(RepairStrings.componentRetry),
                ),
              ],
            ),
          ),
        ];
      case EquipmentComponentsLoadStatus.ready:
        if (rows.isEmpty) {
          final emptyText = !load.found
              ? RepairStrings.componentStructureUnavailable
              : load.components.isEmpty
                  ? RepairStrings.componentEmpty
                  : RepairStrings.componentNothingFound;
          return [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 14),
              child: Text(
                emptyText,
                style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
              ),
            ),
          ];
        }
        return [
          for (final row in rows)
            _ComponentTreeRow(
              node: row.node,
              depth: row.depth,
              open: row.open,
              selected: _currentSelectedUuid == row.node.item.uuid,
              onToggle: row.node.children.isEmpty
                  ? null
                  : () => _toggleNode(row.node),
              onPick: () => _pick(row.node.item),
            ),
        ];
    }
  }
}

class _VisibleTreeRow {
  final EquipmentComponentNode node;
  final int depth;
  final bool open;

  const _VisibleTreeRow({
    required this.node,
    required this.depth,
    required this.open,
  });
}

class _WholeEquipmentRow extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _WholeEquipmentRow({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    // Левый отступ 7 + половина иконки 9 = 16px — совпадает с первой
    // вертикальной направляющей дерева под этим пунктом.
    return Material(
      color: selected ? cs.primaryContainer : Colors.transparent,
      borderRadius: BorderRadius.circular(AppConstants.radiusSM),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 10),
          child: Row(
            children: [
              ComponentKindIcon(
                kind: null,
                color: cs.onSurface,
              ),
              const SizedBox(width: AppConstants.spacingSM),
              Expanded(
                child: Text(
                  label,
                  style: tt.bodyMedium?.copyWith(
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    color: cs.onSurface,
                  ),
                ),
              ),
              if (selected) ...[
                const SizedBox(width: AppConstants.spacingSM),
                Icon(Icons.check_rounded, size: 18, color: cs.primary),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _ComponentTreeRow extends StatelessWidget {
  /// Ограничение визуальной глубины отступа: на узком экране `360px` тексту
  /// всегда остаётся место даже при глубокой вложенности.
  static const int _maxVisualDepth = 5;
  static const double _indentStep = 20.0;
  static const double _guideBaseX = 16.0;
  static const double _chevronWidth = 28.0;

  final EquipmentComponentNode node;
  final int depth;
  final bool open;
  final bool selected;
  final VoidCallback? onToggle;
  final VoidCallback onPick;

  const _ComponentTreeRow({
    required this.node,
    required this.depth,
    required this.open,
    required this.selected,
    required this.onToggle,
    required this.onPick,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final visualDepth = depth.clamp(1, _maxVisualDepth);
    // При visualDepth = 1: leftPadding = 22, середина шеврона (28 / 2 = 14)
    // попадает точно на x = 36px — туда же, где рисуется направляющая уровня 1.
    final leftPadding = 2.0 + visualDepth * _indentStep;
    final item = node.item;
    final kindLabel = item.isBlock
        ? RepairStrings.componentKindBlock
        : RepairStrings.componentKindNode;

    return CustomPaint(
      foregroundPainter: _TreeGuidePainter(
        levels: visualDepth,
        baseX: _guideBaseX,
        step: _indentStep,
        color: cs.outlineVariant,
      ),
      child: Material(
        color: selected ? cs.primaryContainer : Colors.transparent,
        borderRadius: BorderRadius.circular(AppConstants.radiusSM),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: EdgeInsets.only(left: leftPadding),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (onToggle != null)
                Semantics(
                  button: true,
                  label: open
                      ? RepairStrings.componentCollapseTooltip(item.name)
                      : RepairStrings.componentExpandTooltip(item.name),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(AppConstants.radiusXS),
                    onTap: onToggle,
                    child: SizedBox(
                      width: _chevronWidth,
                      height: 44,
                      child: Center(
                        child: Icon(
                          open
                              ? Icons.keyboard_arrow_down_rounded
                              : Icons.keyboard_arrow_right_rounded,
                          size: 18,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                )
              else
                const SizedBox(width: _chevronWidth),
              Expanded(
                child: Semantics(
                  selected: selected,
                  label: '$kindLabel ${item.name}',
                  child: InkWell(
                    borderRadius: BorderRadius.circular(AppConstants.radiusSM),
                    onTap: onPick,
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 44),
                      padding: const EdgeInsets.fromLTRB(4, 11, 8, 11),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(top: 1),
                            child: ComponentKindIcon(
                              kind: item.kind,
                              color: cs.onSurface,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text.rich(
                              TextSpan(
                                children: [
                                  TextSpan(
                                    text: item.name,
                                    style: tt.bodyMedium?.copyWith(
                                      fontWeight: selected
                                          ? FontWeight.w600
                                          : FontWeight.w400,
                                      color: cs.onSurface,
                                    ),
                                  ),
                                  if (item.code != null)
                                    TextSpan(
                                      text: '  ${item.code}',
                                      style: tt.bodySmall?.copyWith(
                                        fontFamily: 'monospace',
                                        color: cs.onSurfaceVariant,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                          if (selected) ...[
                            const SizedBox(width: AppConstants.spacingSM),
                            Padding(
                              padding: const EdgeInsets.only(top: 1),
                              child: Icon(
                                Icons.check_rounded,
                                size: 18,
                                color: cs.primary,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TreeGuidePainter extends CustomPainter {
  final int levels;
  final double baseX;
  final double step;
  final Color color;

  const _TreeGuidePainter({
    required this.levels,
    required this.baseX,
    required this.step,
    required this.color,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1.0;
    for (var level = 0; level < levels; level++) {
      final x = baseX + level * step;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), paint);
    }
  }

  @override
  bool shouldRepaint(covariant _TreeGuidePainter oldDelegate) =>
      levels != oldDelegate.levels ||
      baseX != oldDelegate.baseX ||
      step != oldDelegate.step ||
      color != oldDelegate.color;
}

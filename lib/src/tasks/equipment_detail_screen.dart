import 'dart:async';

import 'package:flutter/material.dart';

import '../../global_state.dart';
import '../../src/app_bar/app_bar.dart';
import '../../src/model/inventory_record.dart';
import '../../src/model/task.dart';
import '../../strings.dart';
import '../design/app_constants.dart';
import '../utils/search_text.dart';
import '../widgets/app_bottom_sheet.dart';
import '../widgets/component_path_text.dart';
import '../widgets/empty_state.dart';
import '../widgets/filter_sheet.dart';
import 'block_tasks_screen.dart';
import 'equipment_detail_controller.dart';
import 'equipment_filter.dart';
import 'task_components.dart';
import 'task_deadline.dart';
import 'task_layout.dart';
import 'task_models.dart';

export 'task_components.dart'
    show
        kPprGroupName,
        pprGroupColor,
        reworkGroupColor,
        periodColors,
        periodColorFor;

class EquipmentDetailScreen extends StatefulWidget {
  final InventoryRecord machine;
  final bool isModal;
  final void Function(Task)? onTaskTap;
  final EquipmentDetailController? controller;

  const EquipmentDetailScreen({
    super.key,
    required this.machine,
    this.isModal = false,
    this.onTaskTap,
    this.controller,
  });

  @override
  State<EquipmentDetailScreen> createState() => _EquipmentDetailScreenState();
}

class _EquipmentDetailScreenState extends State<EquipmentDetailScreen> {
  late EquipmentDetailController _selectionController;
  bool _ownsSelectionController = false;

  bool get _isSelectionMode => widget.controller != null;

  /// Подсказку «Выберите только одну задачу» пользователь может закрыть
  /// крестиком — до следующего открытия окна выбора задач.
  bool _hintHidden = false;

  late Equipment equipment;

  /// В модальном режиме выбора задачи при скане QR: ключ блока, внутрь
  /// которого провалился обходчик (вариант 3А). `null` — обзор оборудования.
  String? _activeModalBlockKey;

  // ── Поиск и фильтр ─────────────────────────────────────────────────────
  // Только на отдельном экране «Задачи», не в окне выбора задачи при скане
  // QR. Разовые: сбрасываются при уходе с экрана.
  final _searchController = TextEditingController();
  String _query = '';
  Timer? _searchDebounce;
  static const Duration _searchDelay = Duration(milliseconds: 250);

  /// Выбранные условия фильтра (область + периодичность).
  TaskFilterSelection _filter = const TaskFilterSelection();

  /// Состояние раскрытия карточек периодичности и узлов.
  final Map<String, bool> _expanded = {};
  final Map<String, bool> _filteredExpanded = {};

  bool get _isFiltering => _query.trim().isNotEmpty || !_filter.isDefault;

  @override
  void initState() {
    super.initState();
    equipment = createEquipment(_resolveMachine());
    _ownsSelectionController = widget.controller == null;
    _selectionController = widget.controller ?? EquipmentDetailController();
    _selectionController.onSelectionChanged = _handleSelectionChanged;
    final provider = GlobalState.dataProvider;
    provider.tasksRevision.addListener(_onDataChanged);
    provider.inventoryRevision.addListener(_onDataChanged);
    provider.accessProfile.addListener(_onDataChanged);
  }

  @override
  void didUpdateWidget(covariant EquipmentDetailScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      if (_selectionController.onSelectionChanged == _handleSelectionChanged) {
        _selectionController.onSelectionChanged = null;
      }
      if (_ownsSelectionController) {
        _selectionController.dispose();
      }
      _ownsSelectionController = widget.controller == null;
      _selectionController = widget.controller ?? EquipmentDetailController();
      _selectionController.onSelectionChanged = _handleSelectionChanged;
    }
    if (oldWidget.machine.uuid != widget.machine.uuid) {
      equipment = createEquipment(_resolveMachine());
    }
  }

  @override
  void dispose() {
    final provider = GlobalState.dataProvider;
    provider.tasksRevision.removeListener(_onDataChanged);
    provider.inventoryRevision.removeListener(_onDataChanged);
    provider.accessProfile.removeListener(_onDataChanged);
    if (_selectionController.onSelectionChanged == _handleSelectionChanged) {
      _selectionController.onSelectionChanged = null;
    }
    if (_ownsSelectionController) {
      _selectionController.dispose();
    }
    _searchDebounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  InventoryRecord _resolveMachine() {
    for (final record in GlobalState.dataProvider.inventoryRecords) {
      if (record.uuid == widget.machine.uuid) return record;
    }
    return widget.machine;
  }

  void _onDataChanged() {
    if (!mounted) return;
    setState(() {
      equipment = createEquipment(_resolveMachine());
      if (_activeModalBlockKey != null &&
          _rawBlockByKey(_activeModalBlockKey!) == null) {
        _activeModalBlockKey = null;
      }
    });
  }

  void _handleSelectionChanged() {
    if (mounted) setState(() {});
  }

  void _onSearchChanged(String value) {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(_searchDelay, () {
      if (mounted) setState(() => _query = value);
    });
  }

  void _clearSearch() {
    _searchController.clear();
    _searchDebounce?.cancel();
    setState(() => _query = '');
  }

  void _applySearchNow() {
    _searchDebounce?.cancel();
    final text = _searchController.text;
    if (_query != text) setState(() => _query = text);
  }

  static const Map<TaskHierarchyScope, String> _scopeOptions = {
    TaskHierarchyScope.all: TaskFilterStrings.scopeAll,
    TaskHierarchyScope.directOnly: TaskFilterStrings.scopeWholeEquipment,
    TaskHierarchyScope.nestedOnly: TaskFilterStrings.scopeByBlocks,
  };

  TaskLayout _filteredLayout(TaskFilterSelection filter, String query) {
    final normalized = normalizeSearchText(query);
    final layout = equipment.layout;
    if (filter.isDefault && normalized.isEmpty) return layout;
    return TaskLayout(
      filter.scope == TaskHierarchyScope.nestedOnly
          ? const []
          : filterTaskChecklists(layout.top, filter.groups, normalized),
      filter.scope == TaskHierarchyScope.directOnly
          ? const []
          : filterComponentSections(
              layout.components,
              filter.groups,
              normalized,
            ),
    );
  }

  Future<void> _openFilter() async {
    _applySearchNow();
    final options = taskGroupOptionsOf(equipment.layout.allChecklists);
    final result = await showModalBottomSheet<TaskFilterSelection>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: appBottomSheetConstraints(context),
      builder: (_) => TaskFilterSheet(
        options: options,
        scopeOptions: _scopeOptions,
        initial: _filter,
        countFor: (filter) => _filteredLayout(filter, _query)
            .allChecklists
            .fold(0, (sum, checklist) => sum + checklist.tasks.length),
      ),
    );
    if (result == null || !mounted) return;
    setState(() => _filter = result);
  }

  void _resetFilters() => setState(() => _filter = const TaskFilterSelection());

  bool _isKeyExpanded(String key, bool filtering) {
    if (filtering) return _filteredExpanded[key] ?? true;
    return _expanded[key] ?? false;
  }

  void _toggleKey(String key, bool filtering) {
    setState(() {
      if (filtering) {
        _filteredExpanded[key] = !(_filteredExpanded[key] ?? true);
      } else {
        _expanded[key] = !(_expanded[key] ?? false);
      }
    });
  }

  /// Группа задачи: доработка, ППР, назначенная или периодичность.
  static String _groupNameOf(Task task) {
    final ppr = GlobalState.dataProvider.pprForTask(task);
    if (task.isReturnedForRework) {
      return ReworkStrings.group;
    }
    if (ppr != null) {
      return ppr.groupTitle;
    }
    if (task.resultStatus == 'open') return TaskFilterStrings.assignedGroup;
    return task.periodicTask?.resolvedPeriodicityDisplay ??
        TaskFilterStrings.assignedGroup;
  }

  Equipment createEquipment(InventoryRecord machine) {
    final provider = GlobalState.dataProvider;
    provider.invalidateScanTaskCache();
    final tasks = provider.getTasksForMachine(machine.uuid);
    return Equipment(
      machine,
      buildTaskLayout(
        tasks,
        groupNameOf: _groupNameOf,
        compareGroups: compareTaskGroups,
        compareTasks: compareTasksByDeadline,
        componentOf:
            widget.isModal ? issuedTaskComponentOf : taskComponentOf,
      ),
    );
  }

  ComponentSection? _rawBlockByKey(String key) {
    for (final block in equipment.layout.components) {
      if (block.key == key) return block;
    }
    return null;
  }

  void _openBlock(ComponentSection displayedSection) {
    if (widget.isModal) {
      setState(() => _activeModalBlockKey = displayedSection.key);
      return;
    }
    final sourceBlock =
        _rawBlockByKey(displayedSection.key) ?? displayedSection;
    final blockKey = sourceBlock.key;
    Navigator.of(context).push(
      PageRouteBuilder<void>(
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        pageBuilder: (_, __, ___) => BlockTasksScreen(
          block: sourceBlock,
          initialGroups: _filter.groups,
          blockResolver: () {
            final latest = createEquipment(_resolveMachine());
            for (final section in latest.layout.components) {
              if (section.key == blockKey) return section;
            }
            return null;
          },
        ),
      ),
    );
  }

  Widget _buildModalConfirmButton() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppConstants.spacingMD,
        AppConstants.spacingMD,
        AppConstants.spacingMD,
        0,
      ),
      child: SizedBox(
        width: double.infinity,
        height: 52,
        child: FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Выбрать'),
        ),
      ),
    );
  }

  Widget _buildSelectionHint(BuildContext context, String hintText) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Container(
      margin: const EdgeInsets.symmetric(
        horizontal: AppConstants.spacingMD,
        vertical: AppConstants.spacingSM,
      ),
      padding: const EdgeInsets.symmetric(
        horizontal: AppConstants.spacingMD,
        vertical: AppConstants.spacingSM,
      ),
      decoration: BoxDecoration(
        color: cs.primaryContainer,
        borderRadius: BorderRadius.circular(AppConstants.radiusMD),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              hintText,
              style: tt.bodyMedium?.copyWith(
                color: cs.onPrimaryContainer,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.clear_rounded),
            color: cs.onPrimaryContainer,
            onPressed: () => setState(() => _hintHidden = true),
            tooltip: 'Скрыть подсказку',
          ),
        ],
      ),
    );
  }

  Widget _buildEquipmentHeader(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final totalTasks = equipment.layout.allChecklists
        .fold(0, (sum, checklist) => sum + checklist.tasks.length);
    final location = equipmentLocationOf(widget.machine);
    final tasksLabel =
        '$totalTasks ${pluralRu(totalTasks, 'активная задача', 'активные задачи', 'активных задач')}';
    final subtitle = location != null ? '$location · $tasksLabel' : tasksLabel;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            widget.machine.name,
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w700,
              color: cs.onSurface,
              height: 1.2,
              letterSpacing: -0.2,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            subtitle,
            style: TextStyle(
              fontSize: 12.5,
              color: cs.onSurfaceVariant,
              height: 1.3,
            ),
          ),
        ],
      ),
    );
  }

  /// Сгруппированная карточка блоков (макет 2): квадратная иконка `□`,
  /// название + опциональный `· код`, счётчик-пилюля и стрелка перехода `>`.
  Widget _buildBlocksGroupCard(
    BuildContext context,
    List<ComponentSection> blocks,
  ) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppConstants.spacingMD),
      child: Material(
        color: cs.surfaceContainerLow,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppConstants.radiusLG),
          side: BorderSide(
            color: cs.outlineVariant,
            width: AppConstants.borderWidthThin,
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < blocks.length; i++) ...[
              if (i > 0)
                Divider(
                  height: 0.5,
                  thickness: 0.5,
                  indent: 44,
                  color: cs.outlineVariant,
                ),
              _BlockDrillRow(
                block: blocks[i],
                onTap: () => _openBlock(blocks[i]),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// Раздел «Выбрано» в модальном окне выбора задач: показывает названия всех
  /// выбранных задач и кнопку снятия выбора с любой из них.
  Widget? _buildSelectedTasksSection(BuildContext context) {
    if (!widget.isModal || !_isSelectionMode) return null;
    final selected = _selectionController.selectedTasks.toList();
    if (selected.isEmpty) return null;
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final titleCounts = <String, int>{};
    for (final task in selected) {
      final title = task.periodicTask?.title ?? TaskFilterStrings.assignedGroup;
      titleCounts[title] = (titleCounts[title] ?? 0) + 1;
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TaskSectionLabel(
          '${TaskFilterStrings.selectedHeader} (${selected.length})',
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
        ),
        Padding(
          padding:
              const EdgeInsets.symmetric(horizontal: AppConstants.spacingMD),
          child: Material(
            color: cs.primaryContainer.withValues(alpha: 0.32),
            clipBehavior: Clip.antiAlias,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppConstants.radiusLG),
              side: BorderSide(
                color: cs.primary.withValues(alpha: 0.35),
                width: AppConstants.borderWidthThin,
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < selected.length; i++) ...[
                  if (i > 0)
                    Divider(
                      height: 0.5,
                      thickness: 0.5,
                      color: cs.primary.withValues(alpha: 0.2),
                    ),
                  () {
                    final task = selected[i];
                    final title = task.periodicTask?.title ??
                        TaskFilterStrings.assignedGroup;
                    final showSubtitle = (titleCounts[title] ?? 0) > 1;
                    final nodeLabel = task.nodeLabel?.trim() ?? '';
                    final preview = problemTaskPreview(task);
                    final subtitle = [
                      if (preview != null) preview,
                      if (nodeLabel.isNotEmpty) nodeLabel,
                    ].isNotEmpty
                        ? [
                            if (preview != null) preview,
                            if (nodeLabel.isNotEmpty) nodeLabel,
                          ].join(' · ')
                        : TaskFilterStrings.scopeWholeEquipment;
                    return Padding(
                      padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  title,
                                  style: tt.bodyMedium?.copyWith(
                                    fontWeight: FontWeight.w600,
                                    color: cs.onSurface,
                                    height: 1.25,
                                  ),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                if (showSubtitle) ...[
                                  const SizedBox(height: 2),
                                  ComponentPathText(
                                    subtitle,
                                    style: tt.bodySmall?.copyWith(
                                      color: cs.onSurfaceVariant,
                                      height: 1.2,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ],
                              ],
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.close_rounded, size: 18),
                            color: cs.onSurfaceVariant,
                            tooltip: TaskFilterStrings.removeSelectedTooltip,
                            visualDensity: VisualDensity.compact,
                            onPressed: () =>
                                _selectionController.toggleTaskSelection(task),
                          ),
                        ],
                      ),
                    );
                  }(),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// Внутренний вид выбранного блока в модальном листе при сканировании QR.
  Widget _buildModalBlockView(BuildContext context, ComponentSection block) {
    final cs = Theme.of(context).colorScheme;
    final title =
        block.label.isEmpty ? TaskFilterStrings.componentUnnamed : block.label;
    final code = block.code?.trim();
    final selectable = widget.isModal && _isSelectionMode;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && mounted) {
          setState(() => _activeModalBlockKey = null);
        }
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 16, 8),
            child: Row(
              children: [
                IconButton(
                  icon: const Icon(Icons.arrow_back_rounded),
                  tooltip: 'Назад к оборудованию',
                  onPressed: () => setState(() => _activeModalBlockKey = null),
                ),
                const SizedBox(width: 2),
                Flexible(
                  child: Text(
                    title,
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                      color: cs.onSurface,
                      letterSpacing: -0.2,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (code != null && code.isNotEmpty) ...[
                  const SizedBox(width: 8),
                  const TaskCodeDot(size: 4),
                  const SizedBox(width: 8),
                  TaskComponentCode(code, fontSize: 13),
                ],
              ],
            ),
          ),
          Divider(height: 0.5, thickness: 0.5, color: cs.outlineVariant),
          if (_isSelectionMode && !_hintHidden)
            _buildSelectionHint(
              context,
              _selectionController.allowMultiSelect
                  ? 'Можно выбрать несколько задач. Фото и комментарий будут '
                      'доступны только при выборе одной задачи.'
                  : 'Выберите только одну задачу',
            ),
          Expanded(
            child: BlockTasksBody(
              block: block,
              isExpanded: (key) => _isKeyExpanded(key, false),
              onToggle: (key) => _toggleKey(key, false),
              selectable: selectable,
              isTaskSelected: (task) =>
                  _selectionController.selectedTasks.contains(task),
              onSelectTask: _selectionController.toggleTaskSelection,
              header: _buildSelectedTasksSection(context),
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: _buildModalConfirmButton(),
            ),
          ),
        ],
      ),
    );
  }

  Widget buildBody(Equipment equipment) {
    if (widget.isModal && _activeModalBlockKey != null) {
      final activeBlock = _rawBlockByKey(_activeModalBlockKey!);
      if (activeBlock != null) {
        return _buildModalBlockView(context, activeBlock);
      }
      _activeModalBlockKey = null;
    }

    final filtering = !widget.isModal && _isFiltering;
    final hasTextQuery = !widget.isModal && _query.trim().isNotEmpty;
    if (!filtering) _filteredExpanded.clear();

    final layout =
        filtering ? _filteredLayout(_filter, _query) : equipment.layout;
    final nothingFound = layout.top.isEmpty && layout.components.isEmpty;
    final selectable = widget.isModal && _isSelectionMode;

    Widget list;
    if (filtering && nothingFound) {
      list = EmptyState(
        icon: Icons.search_off_rounded,
        title: TaskFilterStrings.nothingFoundTitle,
        hint: TaskFilterStrings.nothingFoundHint,
        action: _filter.isDefault
            ? null
            : ElevatedButton(
                onPressed: _resetFilters,
                child: const Text(FilterStrings.resetFilters),
              ),
      );
    } else {
      final selectedSection = _buildSelectedTasksSection(context);
      list = ListView(
        padding: const EdgeInsets.only(bottom: 16),
        children: [
          if (selectedSection != null) selectedSection,
          if (layout.top.isNotEmpty) ...[
            const TaskSectionLabel(TaskFilterStrings.wholeEquipmentHeader),
            for (var i = 0; i < layout.top.length; i++)
              TaskPeriodAccordionCard(
                checklist: layout.top[i],
                expanded: _isKeyExpanded(
                  'top:${layout.top[i].period}',
                  filtering,
                ),
                onToggle: () => _toggleKey(
                  'top:${layout.top[i].period}',
                  filtering,
                ),
                selectable: selectable,
                isTaskSelected: (task) =>
                    _selectionController.selectedTasks.contains(task),
                onSelectTask: _selectionController.toggleTaskSelection,
                margin: EdgeInsets.fromLTRB(16, i == 0 ? 0 : 10, 16, 0),
              ),
          ],
          if (layout.components.isNotEmpty) ...[
            const TaskSectionLabel(TaskFilterStrings.blocksHeader),
            if (hasTextQuery)
              for (var i = 0; i < layout.components.length; i++)
                TaskNodeAccordionCard(
                  node: layout.components[i],
                  asBlock: true,
                  isExpanded: (key) => _isKeyExpanded(key, true),
                  onToggle: (key) => _toggleKey(key, true),
                  margin: EdgeInsets.fromLTRB(16, i == 0 ? 0 : 10, 16, 0),
                )
            else
              _buildBlocksGroupCard(context, layout.components),
          ],
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!widget.isModal)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppConstants.spacingMD,
              12,
              AppConstants.spacingMD,
              0,
            ),
            child: SearchFilterBar(
              controller: _searchController,
              hint: TaskFilterStrings.searchHint,
              onChanged: _onSearchChanged,
              onClear: _clearSearch,
              activeCount: _filter.activeCount,
              onFilter: _openFilter,
            ),
          ),
        _buildEquipmentHeader(context),
        if (_isSelectionMode && widget.isModal && !_hintHidden)
          _buildSelectionHint(
            context,
            _selectionController.allowMultiSelect
                ? 'Можно выбрать несколько задач. Фото и комментарий будут '
                    'доступны только при выборе одной задачи.'
                : 'Выберите только одну задачу',
          ),
        Expanded(child: list),
        if (widget.isModal)
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: _buildModalConfirmButton(),
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final body = buildBody(equipment);

    if (widget.isModal) {
      return body;
    }

    return Scaffold(
      appBar: MyAppBar.build(context) as AppBar,
      body: body,
    );
  }
}

/// Строка блока в сгруппированной карточке «ПО БЛОКАМ» (макет 2).
class _BlockDrillRow extends StatelessWidget {
  final ComponentSection block;
  final VoidCallback onTap;

  const _BlockDrillRow({
    required this.block,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final title =
        block.label.isEmpty ? TaskFilterStrings.componentUnnamed : block.label;
    final code = block.code?.trim();

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 15, 14, 15),
          child: Row(
            children: [
              const TaskComponentGlyph.block(),
              const SizedBox(width: 12),
              Expanded(
                child: code != null && code.isNotEmpty
                    ? Row(
                        children: [
                          Flexible(
                            child: Text(
                              title,
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                                color: cs.onSurface,
                                height: 1.25,
                              ),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 7),
                          const TaskCodeDot(),
                          const SizedBox(width: 7),
                          TaskComponentCode(code, fontSize: 12.5),
                        ],
                      )
                    : Text(
                        title,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: cs.onSurface,
                          height: 1.25,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
              ),
              const SizedBox(width: 10),
              TaskCountPill(block.taskCount),
              const SizedBox(width: 8),
              Icon(
                Icons.chevron_right_rounded,
                size: 20,
                color: cs.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

import 'dart:async';

import 'package:flutter/material.dart';

import '../../global_state.dart';
import '../../src/app_bar/app_bar.dart';
import '../../src/model/component_target.dart';
import '../../src/model/inventory_record.dart';
import '../../src/model/task.dart';
import '../../strings.dart';
import '../design/app_constants.dart';
import '../repairs/equipment_component_picker.dart';
import '../utils/search_text.dart';
import '../widgets/empty_state.dart';
import '../widgets/filter_sheet.dart';
import 'block_tasks_screen.dart';
import 'equipment_detail_controller.dart';
import 'equipment_filter.dart';
import 'task_branch_filter.dart';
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

  /// Начальная ветка фильтра списка задач в модальном выборе по QR-коду
  /// (спецификация 1.1). `null` — «Всё оборудование».
  final EquipmentComponentItem? initialBranch;

  /// Вызывается при смене ветки фильтра внутри модального списка задач.
  /// Не влияет на выбор задач и уточнение места результата осмотра.
  final ValueChanged<EquipmentComponentItem?>? onBranchChanged;

  const EquipmentDetailScreen({
    super.key,
    required this.machine,
    this.isModal = false,
    this.onTaskTap,
    this.controller,
    this.initialBranch,
    this.onBranchChanged,
  });

  @override
  State<EquipmentDetailScreen> createState() => _EquipmentDetailScreenState();
}

class _EquipmentDetailScreenState extends State<EquipmentDetailScreen> {
  late EquipmentDetailController _selectionController;

  bool get _isSelectionMode => widget.controller != null;

  /// Подсказку «Выберите только одну задачу» пользователь может закрыть
  /// крестиком — до следующего открытия окна выбора задач.
  bool _hintHidden = false;

  late Equipment equipment;

  /// В модальном режиме выбора задачи при скане QR: ключ блока, внутрь
  /// которого провалился обходчик (вариант 3А). `null` — обзор оборудования.
  String? _activeModalBlockKey;

  /// Активная ветка фильтра списка задач в модальном режиме выбора по QR
  /// (`null` — «Всё оборудование», блок — блок + его узлы, узел — только он).
  EquipmentComponentItem? _selectedBranch;

  /// Состояние раскрытия карточек периодичности в отфильтрованной ветке
  /// (по умолчанию раскрыты, чтобы сразу видеть задачи и пути выдачи).
  final Map<String, bool> _branchExpanded = {};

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
    _selectedBranch =
        widget.isModal ? _resolveActiveBranch(widget.initialBranch) : null;
    if (widget.isModal &&
        _branchDiffers(widget.initialBranch, _selectedBranch)) {
      final resolved = _selectedBranch;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.onBranchChanged?.call(resolved);
      });
    }
    equipment = createEquipment(_resolveMachine());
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
      _selectionController = widget.controller ?? EquipmentDetailController();
      _selectionController.onSelectionChanged = _handleSelectionChanged;
    }
    if (oldWidget.machine.uuid != widget.machine.uuid) {
      _selectedBranch =
          widget.isModal ? _resolveActiveBranch(widget.initialBranch) : null;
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

  EquipmentComponentItem? _resolveActiveBranch(EquipmentComponentItem? branch) {
    if (branch == null) return null;
    final cached =
        GlobalState.dataProvider.cachedEquipmentComponents(widget.machine.uuid);
    if (cached == null) return branch;
    for (final item in activeEquipmentComponents(cached)) {
      if (item.uuid == branch.uuid) return item;
    }
    return null;
  }

  static bool _branchDiffers(
    EquipmentComponentItem? a,
    EquipmentComponentItem? b,
  ) {
    if (identical(a, b)) return false;
    if (a == null || b == null) return true;
    return a.uuid != b.uuid ||
        a.name != b.name ||
        a.pathLabel != b.pathLabel ||
        a.kind != b.kind ||
        a.code != b.code;
  }

  void _onDataChanged() {
    if (!mounted) return;
    final nextBranch =
        widget.isModal ? _resolveActiveBranch(_selectedBranch) : null;
    final branchChanged =
        widget.isModal && _branchDiffers(_selectedBranch, nextBranch);
    setState(() {
      equipment = createEquipment(_resolveMachine());
      if (_activeModalBlockKey != null &&
          _rawBlockByKey(_activeModalBlockKey!) == null) {
        _activeModalBlockKey = null;
      }
      if (branchChanged) {
        _selectedBranch = nextBranch;
        if (nextBranch == null) _branchExpanded.clear();
      }
    });
    if (branchChanged) {
      widget.onBranchChanged?.call(nextBranch);
    }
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

  bool _isBranchKeyExpanded(String key) => _branchExpanded[key] ?? true;

  void _toggleBranchKey(String key) {
    setState(() {
      _branchExpanded[key] = !(_branchExpanded[key] ?? true);
    });
  }

  List<EquipmentComponentItem> get _cachedComponents =>
      GlobalState.dataProvider.cachedEquipmentComponents(widget.machine.uuid) ??
      const <EquipmentComponentItem>[];

  List<EquipmentComponentItem> get _activeComponents =>
      activeEquipmentComponents(_cachedComponents);

  String? _issuedPathLabel(Task task) =>
      task.issuedTargetLabel(machineName: widget.machine.name);

  void _setBranch(EquipmentComponentItem? branch) {
    setState(() {
      _selectedBranch = branch;
      _activeModalBlockKey = null;
      _branchExpanded.clear();
    });
    widget.onBranchChanged?.call(branch);
  }

  Future<void> _pickModalBranch() async {
    final components = _activeComponents;
    if (components.isEmpty) {
      if (_selectedBranch != null) _setBranch(null);
      return;
    }
    final loadState = ValueNotifier(
      EquipmentComponentsLoadState.ready(components, found: true),
    );
    final choice = await showEquipmentComponentPicker(
      context,
      loadState: loadState,
      selectedUuid: _selectedBranch?.uuid,
      onRetry: () {},
      resetOptionLabel: TaskFilterStrings.branchAllEquipment,
    );
    loadState.dispose();
    if (choice == null || !mounted) return;
    _setBranch(choice.component);
  }

  /// Группирует плоский список задач выбранной ветки по периодичности в том же
  /// порядке групп и дедлайнов, что и на основном экране оборудования.
  List<Checklist> _groupBranchTasks(List<Task> tasks) {
    if (tasks.isEmpty) return const [];
    final byGroup = <String, List<Task>>{};
    for (final task in tasks) {
      (byGroup[_groupNameOf(task)] ??= <Task>[]).add(task);
    }
    final groups = byGroup.keys.toList()..sort(compareTaskGroups);
    return [
      for (final group in groups)
        Checklist(
          group,
          [...byGroup[group]!]..sort(compareTasksByDeadline),
        ),
    ];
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
    return task.periodicTask!.periodicityRuleDisplay;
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
        child: FilledButton.icon(
          onPressed: () => Navigator.of(context).pop(),
          icon: const Icon(Icons.check_rounded),
          label: const Text('Выбрать'),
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
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: AppConstants.spacingMD),
      decoration: BoxDecoration(
        color: cs.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppConstants.radiusLG),
        border: Border.all(color: cs.outlineVariant, width: 0.5),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppConstants.radiusLG - 0.5),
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

  /// Панель фильтра ветки в модальном окне выбора задач по QR-коду:
  /// позволяет переключаться между «Всё оборудование», блоками и узлами без
  /// сброса выбранных задач, а при активной ветке даёт быстрый возврат к
  /// списку «Всё оборудование».
  Widget _buildModalBranchBar(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final branch = _selectedBranch;
    final hasComponents = _activeComponents.isNotEmpty;
    if (branch == null && !hasComponents) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppConstants.spacingMD,
        4,
        AppConstants.spacingMD,
        6,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(AppConstants.radiusMD),
            onTap: hasComponents ? _pickModalBranch : null,
            child: Container(
              padding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 9,
              ),
              decoration: BoxDecoration(
                color: branch != null
                    ? cs.primaryContainer.withValues(alpha: 0.45)
                    : cs.surfaceContainerLow,
                borderRadius: BorderRadius.circular(AppConstants.radiusMD),
                border: Border.all(
                  color: branch != null
                      ? cs.primary.withValues(alpha: 0.45)
                      : cs.outlineVariant,
                  width: 0.8,
                ),
              ),
              child: Row(
                children: [
                  ComponentKindIcon(
                    kind: branch?.kind,
                    color: branch != null ? cs.primary : cs.onSurfaceVariant,
                    boxSize: 16,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      branch?.pathLabel ?? TaskFilterStrings.branchAllEquipment,
                      style: tt.bodySmall?.copyWith(
                        color: branch != null ? cs.primary : cs.onSurface,
                        fontWeight: FontWeight.w600,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (hasComponents)
                    Icon(
                      Icons.expand_more_rounded,
                      size: 18,
                      color: branch != null ? cs.primary : cs.onSurfaceVariant,
                    ),
                ],
              ),
            ),
          ),
          if (branch != null) ...[
            const SizedBox(height: 4),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => _setBranch(null),
                icon: const Icon(Icons.arrow_back_rounded, size: 16),
                label: const Text(TaskFilterStrings.branchAllEquipment),
                style: TextButton.styleFrom(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                  minimumSize: const Size(0, 32),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// Раздел «Выбрано» в модальном окне выбора задач (спецификация 1.1):
  /// всегда показывает пути всех выбранных задач на момент выдачи (даже если
  /// открыта другая ветка) и кнопку снятия выбора с любой из них.
  Widget? _buildSelectedTasksSection(BuildContext context) {
    if (!widget.isModal || !_isSelectionMode) return null;
    final selected = _selectionController.selectedTasks.toList();
    if (selected.isEmpty) return null;
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TaskSectionLabel(
          '${TaskFilterStrings.selectedHeader} (${selected.length})',
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
        ),
        Container(
          margin: const EdgeInsets.symmetric(horizontal: AppConstants.spacingMD),
          decoration: BoxDecoration(
            color: cs.primaryContainer.withValues(alpha: 0.32),
            borderRadius: BorderRadius.circular(AppConstants.radiusLG),
            border: Border.all(
              color: cs.primary.withValues(alpha: 0.35),
              width: 0.6,
            ),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(AppConstants.radiusLG - 0.6),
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
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                selected[i].periodicTask?.title ??
                                    TaskFilterStrings.assignedGroup,
                                style: tt.bodyMedium?.copyWith(
                                  fontWeight: FontWeight.w600,
                                  color: cs.onSurface,
                                  height: 1.25,
                                ),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                              if (_issuedPathLabel(selected[i])
                                  case final pathLabel?) ...[
                                const SizedBox(height: 2),
                                Text(
                                  pathLabel,
                                  style: tt.bodySmall?.copyWith(
                                    color: cs.onSurfaceVariant,
                                    fontSize: 12,
                                    height: 1.25,
                                  ),
                                  maxLines: 2,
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
                          onPressed: () => _selectionController
                              .toggleTaskSelection(selected[i]),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// Модальный список задач, отфильтрованный по выбранной ветке (блок или
  /// узел) по таблице спецификации 1.1: сначала прямые задачи ветки, затем
  /// (для блока) вложенные задачи узлов.
  Widget _buildModalBranchView(
    BuildContext context,
    EquipmentComponentItem branch,
  ) {
    final allTasks =
        GlobalState.dataProvider.getTasksForMachine(widget.machine.uuid);
    final filtered = filterTasksForBranch(
      tasks: allTasks,
      branch: branch,
      components: _cachedComponents,
    );
    final directChecklists = _groupBranchTasks(filtered.direct);
    final nestedChecklists = _groupBranchTasks(filtered.nested);
    final selectable = _isSelectionMode;
    final selectedSection = _buildSelectedTasksSection(context);

    Widget content;
    if (filtered.isEmpty) {
      content = ListView(
        padding: const EdgeInsets.only(bottom: 16),
        children: [
          if (selectedSection != null) selectedSection,
          EmptyState(
            icon: Icons.account_tree_outlined,
            title: TaskFilterStrings.branchEmptyTitle,
            hint: TaskFilterStrings.branchEmptyHint,
            action: OutlinedButton(
              onPressed: () => _setBranch(null),
              child: const Text(TaskFilterStrings.branchAllEquipment),
            ),
          ),
        ],
      );
    } else {
      content = ListView(
        padding: const EdgeInsets.only(bottom: 16),
        children: [
          if (selectedSection != null) selectedSection,
          if (directChecklists.isNotEmpty) ...[
            TaskSectionLabel(
              branch.isBlock
                  ? TaskFilterStrings.wholeBlockHeader
                  : TaskFilterStrings.nodeTasksHeader,
            ),
            for (var i = 0; i < directChecklists.length; i++)
              TaskPeriodAccordionCard(
                checklist: directChecklists[i],
                expanded: _isBranchKeyExpanded(
                  'branch_direct:${branch.uuid}|${directChecklists[i].period}',
                ),
                onToggle: () => _toggleBranchKey(
                  'branch_direct:${branch.uuid}|${directChecklists[i].period}',
                ),
                selectable: selectable,
                isTaskSelected: (task) =>
                    _selectionController.selectedTasks.contains(task),
                onSelectTask: _selectionController.toggleTaskSelection,
                targetPathLabelOf: _issuedPathLabel,
                margin: EdgeInsets.fromLTRB(16, i == 0 ? 0 : 10, 16, 0),
              ),
          ],
          if (nestedChecklists.isNotEmpty) ...[
            const TaskSectionLabel(TaskFilterStrings.nodesHeader),
            for (var i = 0; i < nestedChecklists.length; i++)
              TaskPeriodAccordionCard(
                checklist: nestedChecklists[i],
                expanded: _isBranchKeyExpanded(
                  'branch_nested:${branch.uuid}|${nestedChecklists[i].period}',
                ),
                onToggle: () => _toggleBranchKey(
                  'branch_nested:${branch.uuid}|${nestedChecklists[i].period}',
                ),
                selectable: selectable,
                isTaskSelected: (task) =>
                    _selectionController.selectedTasks.contains(task),
                onSelectTask: _selectionController.toggleTaskSelection,
                targetPathLabelOf: _issuedPathLabel,
                margin: EdgeInsets.fromLTRB(16, i == 0 ? 0 : 10, 16, 0),
              ),
          ],
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildEquipmentHeader(context),
        _buildModalBranchBar(context),
        if (_isSelectionMode && !_hintHidden)
          _buildSelectionHint(
            context,
            _selectionController.allowMultiSelect
                ? 'Можно выбрать несколько задач. Фото и комментарий будут '
                    'доступны только при выборе одной задачи.'
                : 'Выберите только одну задачу',
          ),
        Expanded(child: content),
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
          _buildModalBranchBar(context),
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
              targetPathLabelOf: _issuedPathLabel,
              header: _buildSelectedTasksSection(context),
              footer: _buildModalConfirmButton(),
            ),
          ),
        ],
      ),
    );
  }

  Widget buildBody(Equipment equipment) {
    if (widget.isModal && _selectedBranch != null) {
      return _buildModalBranchView(context, _selectedBranch!);
    }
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
        padding: const EdgeInsets.only(bottom: 24),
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
                targetPathLabelOf: widget.isModal ? _issuedPathLabel : null,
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
          if (widget.isModal) _buildModalConfirmButton(),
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
        if (widget.isModal) _buildModalBranchBar(context),
        if (_isSelectionMode && widget.isModal && !_hintHidden)
          _buildSelectionHint(
            context,
            _selectionController.allowMultiSelect
                ? 'Можно выбрать несколько задач. Фото и комментарий будут '
                    'доступны только при выборе одной задачи.'
                : 'Выберите только одну задачу',
          ),
        Expanded(child: list),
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

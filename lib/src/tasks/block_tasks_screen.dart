import 'dart:async';

import 'package:flutter/material.dart';

import '../../global_state.dart';
import '../../strings.dart';
import '../design/app_constants.dart';
import '../model/task.dart';
import '../utils/search_text.dart';
import '../widgets/app_bottom_sheet.dart';
import '../widgets/empty_state.dart';
import '../widgets/filter_sheet.dart';
import 'task_components.dart';
import 'task_layout.dart';

/// Экран задач одного блока оборудования (макет 3):
/// - AppBar с названием блока (и опциональным кодом `· ПРВ-01`);
/// - строка поиска («Поиск задачи или узла») и фильтр по периодичности;
/// - сверху `НА ВЕСЬ БЛОК` — аккордеоны периодичностей задач самого блока;
/// - ниже `ПО УЗЛАМ` — карточки узлов 1-го уровня с древовидной веткой
///   вложенных периодичностей и подузлов.
class BlockTasksScreen extends StatefulWidget {
  final ComponentSection block;

  /// Начальный фильтр периодичности, перенесённый с экрана оборудования.
  final Set<String> initialGroups;

  /// Актуальная пересборка блока при фоновой синхронизации задач/оборудования.
  /// Если передан, экран подписывается на `tasksRevision`, `inventoryRevision`
  /// и `accessProfile` и обновляет содержимое без выхода на прошлый экран.
  final ComponentSection? Function()? blockResolver;

  const BlockTasksScreen({
    super.key,
    required this.block,
    this.initialGroups = const {},
    this.blockResolver,
  });

  @override
  State<BlockTasksScreen> createState() => _BlockTasksScreenState();
}

class _BlockTasksScreenState extends State<BlockTasksScreen> {
  final _searchController = TextEditingController();
  String _query = '';
  Timer? _searchDebounce;
  static const Duration _searchDelay = Duration(milliseconds: 250);

  late ComponentSection _sourceBlock = widget.block;

  late TaskFilterSelection _filter = TaskFilterSelection(
    groups: Set<String>.from(widget.initialGroups),
  );
  final Map<String, bool> _expanded = {};
  final Map<String, bool> _filteredExpanded = {};

  bool get _isFiltering => _query.trim().isNotEmpty || !_filter.isDefault;

  static const Map<TaskHierarchyScope, String> _scopeOptions = {
    TaskHierarchyScope.all: TaskFilterStrings.scopeAll,
    TaskHierarchyScope.directOnly: TaskFilterStrings.scopeWholeBlock,
    TaskHierarchyScope.nestedOnly: TaskFilterStrings.scopeByNodes,
  };

  @override
  void initState() {
    super.initState();
    if (widget.blockResolver != null) {
      final provider = GlobalState.dataProvider;
      provider.tasksRevision.addListener(_onDataChanged);
      provider.inventoryRevision.addListener(_onDataChanged);
      provider.accessProfile.addListener(_onDataChanged);
    }
  }

  @override
  void didUpdateWidget(covariant BlockTasksScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.blockResolver == null && widget.blockResolver != null) {
      final provider = GlobalState.dataProvider;
      provider.tasksRevision.addListener(_onDataChanged);
      provider.inventoryRevision.addListener(_onDataChanged);
      provider.accessProfile.addListener(_onDataChanged);
    } else if (oldWidget.blockResolver != null &&
        widget.blockResolver == null) {
      final provider = GlobalState.dataProvider;
      provider.tasksRevision.removeListener(_onDataChanged);
      provider.inventoryRevision.removeListener(_onDataChanged);
      provider.accessProfile.removeListener(_onDataChanged);
    }
    if (oldWidget.block != widget.block) {
      _sourceBlock = widget.block;
    }
  }

  void _onDataChanged() {
    final resolver = widget.blockResolver;
    if (!mounted || resolver == null) return;
    final fresh = resolver();
    setState(() {
      _sourceBlock = fresh ??
          ComponentSection(
            widget.block.key,
            widget.block.label,
            const [],
            code: widget.block.code,
          );
    });
  }

  @override
  void dispose() {
    if (widget.blockResolver != null) {
      final provider = GlobalState.dataProvider;
      provider.tasksRevision.removeListener(_onDataChanged);
      provider.inventoryRevision.removeListener(_onDataChanged);
      provider.accessProfile.removeListener(_onDataChanged);
    }
    _searchDebounce?.cancel();
    _searchController.dispose();
    super.dispose();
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

  Future<void> _openFilter() async {
    _applySearchNow();
    final options = taskGroupOptionsOf(_sourceBlock.allChecklists);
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
        countFor: (filter) => filterBlockSection(
          _sourceBlock,
          filter.groups,
          normalizeSearchText(_query),
          scope: filter.scope,
        ).taskCount,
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

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final filtering = _isFiltering;
    if (!filtering) _filteredExpanded.clear();

    final block = filterBlockSection(
      _sourceBlock,
      _filter.groups,
      normalizeSearchText(_query),
      scope: _filter.scope,
    );
    final nothingFound = block.checklists.isEmpty && block.children.isEmpty;
    final title =
        block.label.isEmpty ? TaskFilterStrings.componentUnnamed : block.label;
    final code = block.code?.trim();

    Widget content;
    if (filtering && nothingFound) {
      content = EmptyState(
        icon: Icons.search_off_rounded,
        title: TaskFilterStrings.nothingFoundTitle,
        hint: TaskFilterStrings.blockNothingFoundHint,
        action: _filter.isDefault
            ? null
            : ElevatedButton(
                onPressed: _resetFilters,
                child: const Text(FilterStrings.resetFilters),
              ),
      );
    } else if (nothingFound) {
      content = const EmptyState(
        icon: Icons.task_alt_rounded,
        title: TaskFilterStrings.nothingFoundTitle,
      );
    } else {
      content = BlockTasksBody(
        block: block,
        isExpanded: (key) => _isKeyExpanded(key, filtering),
        onToggle: (key) => _toggleKey(key, filtering),
      );
    }

    return Scaffold(
      appBar: AppBar(
        leading: const BackButton(),
        titleSpacing: 0,
        title: Row(
          children: [
            Flexible(
              child: Text(
                title,
                style: TextStyle(
                  fontSize: 21,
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
              TaskComponentCode(code, fontSize: 13.5),
            ],
            const SizedBox(width: 12),
          ],
        ),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppConstants.spacingMD,
              12,
              AppConstants.spacingMD,
              AppConstants.spacingXS,
            ),
            child: SearchFilterBar(
              controller: _searchController,
              hint: TaskFilterStrings.blockSearchHint,
              onChanged: _onSearchChanged,
              onClear: _clearSearch,
              activeCount: _filter.activeCount,
              onFilter: _openFilter,
            ),
          ),
          Expanded(child: content),
        ],
      ),
    );
  }
}

/// Прокручиваемое содержимое блока (`НА ВЕСЬ БЛОК` + `ПО УЗЛАМ`).
/// Переиспользуется и на отдельном экране [BlockTasksScreen], и при проваливании
/// в блок внутри модального выбора задачи при сканировании QR.
class BlockTasksBody extends StatelessWidget {
  final ComponentSection block;
  final bool Function(String key) isExpanded;
  final ValueChanged<String> onToggle;
  final bool selectable;
  final bool Function(Task task)? isTaskSelected;
  final ValueChanged<Task>? onSelectTask;
  final String? Function(Task task)? targetPathLabelOf;
  final Widget? header;
  final Widget? footer;

  const BlockTasksBody({
    super.key,
    required this.block,
    required this.isExpanded,
    required this.onToggle,
    this.selectable = false,
    this.isTaskSelected,
    this.onSelectTask,
    this.targetPathLabelOf,
    this.header,
    this.footer,
  });

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        if (header != null) header!,
        if (block.checklists.isNotEmpty) ...[
          const TaskSectionLabel(
            TaskFilterStrings.wholeBlockHeader,
            padding: EdgeInsets.fromLTRB(16, 12, 16, 8),
          ),
          for (var i = 0; i < block.checklists.length; i++)
            TaskPeriodAccordionCard(
              checklist: block.checklists[i],
              expanded: isExpanded(
                'block_period:${block.key}|${block.checklists[i].period}',
              ),
              onToggle: () => onToggle(
                'block_period:${block.key}|${block.checklists[i].period}',
              ),
              selectable: selectable,
              isTaskSelected: isTaskSelected,
              onSelectTask: onSelectTask,
              targetPathLabelOf: targetPathLabelOf,
              margin: EdgeInsets.fromLTRB(16, i == 0 ? 0 : 10, 16, 0),
            ),
        ],
        if (block.children.isNotEmpty) ...[
          const TaskSectionLabel(TaskFilterStrings.nodesHeader),
          for (var i = 0; i < block.children.length; i++)
            TaskNodeAccordionCard(
              node: block.children[i],
              isExpanded: isExpanded,
              onToggle: onToggle,
              selectable: selectable,
              isTaskSelected: isTaskSelected,
              onSelectTask: onSelectTask,
              targetPathLabelOf: targetPathLabelOf,
              margin: EdgeInsets.fromLTRB(16, i == 0 ? 0 : 10, 16, 0),
            ),
        ],
        if (footer != null) footer!,
      ],
    );
  }
}

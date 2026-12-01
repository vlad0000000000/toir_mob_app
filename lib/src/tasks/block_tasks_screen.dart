import 'dart:async';

import 'package:flutter/material.dart';

import '../../strings.dart';
import '../design/app_constants.dart';
import '../model/task.dart';
import '../utils/search_text.dart';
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

  const BlockTasksScreen({
    super.key,
    required this.block,
    this.initialGroups = const {},
  });

  @override
  State<BlockTasksScreen> createState() => _BlockTasksScreenState();
}

class _BlockTasksScreenState extends State<BlockTasksScreen> {
  final _searchController = TextEditingController();
  String _query = '';
  Timer? _searchDebounce;
  static const Duration _searchDelay = Duration(milliseconds: 250);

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
  void dispose() {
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
    final options = taskGroupOptionsOf(widget.block.allChecklists);
    final result = await showModalBottomSheet<TaskFilterSelection>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => TaskFilterSheet(
        options: options,
        scopeOptions: _scopeOptions,
        initial: _filter,
        countFor: (filter) => filterBlockSection(
          widget.block,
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
      widget.block,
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
              Text(
                code,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w500,
                  color: cs.onSurfaceVariant,
                ),
              ),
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
  final Widget? footer;

  const BlockTasksBody({
    super.key,
    required this.block,
    required this.isExpanded,
    required this.onToggle,
    this.selectable = false,
    this.isTaskSelected,
    this.onSelectTask,
    this.footer,
  });

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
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
              margin: EdgeInsets.fromLTRB(16, i == 0 ? 0 : 10, 16, 0),
            ),
        ],
        if (footer != null) footer!,
      ],
    );
  }
}

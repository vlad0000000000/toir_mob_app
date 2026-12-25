import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../strings.dart';
import '../design/app_constants.dart';
import '../model/problem_direction_option.dart';
import '../widgets/app_bottom_sheet.dart';

/// Результат выбора в нижнем листе [showProblemDirectionPicker].
///
/// Отдельная обёртка отличает закрытие свайпом/кнопкой «Назад» (`null` —
/// ничего не менять) от явного выбора «Не выбрано (без направления)»
/// ([ProblemDirectionSelection.cleared]).
class ProblemDirectionSelection {
  final ProblemDirectionOption? option;
  final bool isCleared;

  const ProblemDirectionSelection.selected(ProblemDirectionOption this.option)
      : isCleared = false;

  const ProblemDirectionSelection.cleared()
      : option = null,
        isCleared = true;
}

/// Открывает нижний лист выбора направления задачи «Проблема» по макету 3:
/// без заголовка в шапке, с поиском по названию и описанию, строкой сброса
/// «Не выбрано (без направления)» и списком активных направлений компании.
Future<ProblemDirectionSelection?> showProblemDirectionPicker(
  BuildContext context, {
  required ProblemDirectionOption? current,
  required ValueListenable<List<ProblemDirectionOption>> optionsListenable,
  Set<String> excludedUuids = const {},
  bool highlightClearedWhenNull = true,
  Future<void> Function()? onRefresh,
}) {
  return showModalBottomSheet<ProblemDirectionSelection>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    constraints: appBottomSheetConstraints(context),
    builder: (ctx) => _DirectionPickerSheet(
      current: current,
      optionsListenable: optionsListenable,
      excludedUuids: excludedUuids,
      highlightClearedWhenNull: highlightClearedWhenNull,
      onRefresh: onRefresh,
    ),
  );
}

class _DirectionPickerSheet extends StatefulWidget {
  final ProblemDirectionOption? current;
  final ValueListenable<List<ProblemDirectionOption>> optionsListenable;
  final Set<String> excludedUuids;
  final bool highlightClearedWhenNull;
  final Future<void> Function()? onRefresh;

  const _DirectionPickerSheet({
    required this.current,
    required this.optionsListenable,
    required this.excludedUuids,
    required this.highlightClearedWhenNull,
    this.onRefresh,
  });

  @override
  State<_DirectionPickerSheet> createState() => _DirectionPickerSheetState();
}

class _DirectionPickerSheetState extends State<_DirectionPickerSheet> {
  final TextEditingController _searchController = TextEditingController();
  String _query = '';
  bool _refreshing = false;

  @override
  void initState() {
    super.initState();
    _searchController.addListener(_onSearchChanged);
    if (widget.onRefresh != null) {
      unawaited(_refresh());
    }
  }

  Future<void> _refresh() async {
    if (_refreshing || widget.onRefresh == null) return;
    setState(() => _refreshing = true);
    try {
      await widget.onRefresh!();
    } catch (_) {
      // Работаем по кэшу без сбоя экрана.
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  void _onSearchChanged() {
    final next = _searchController.text.trim();
    if (next == _query) return;
    setState(() => _query = next);
  }

  @override
  void dispose() {
    _searchController.removeListener(_onSearchChanged);
    _searchController.dispose();
    super.dispose();
  }

  List<ProblemDirectionOption> _filtered(List<ProblemDirectionOption> all) {
    final visible = [
      for (final option in all)
        if (!widget.excludedUuids.contains(option.uuid)) option,
    ];
    if (_query.isEmpty) return visible;
    final needle = _query.toLowerCase();
    return [
      for (final option in visible)
        if (option.name.toLowerCase().contains(needle) ||
            (option.description ?? '').toLowerCase().contains(needle))
          option,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final maxHeight =
        MediaQuery.sizeOf(context).height * kAppBottomSheetMaxHeightFactor;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final currentUuid = widget.current?.uuid;

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(bottom: bottomInset),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: _searchController,
                  textInputAction: TextInputAction.search,
                  decoration: InputDecoration(
                    hintText: ProblemDirectionStrings.searchHint,
                    prefixIcon: const Icon(Icons.search_rounded, size: 20),
                    suffixIcon: _query.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'Очистить поиск',
                            icon: const Icon(Icons.close_rounded, size: 18),
                            onPressed: _searchController.clear,
                          ),
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 12,
                    ),
                    filled: true,
                    fillColor: cs.surfaceContainerLowest,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(AppConstants.radiusMD),
                      borderSide: BorderSide(color: cs.outlineVariant),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(AppConstants.radiusMD),
                      borderSide: BorderSide(color: cs.outlineVariant),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(AppConstants.radiusMD),
                      borderSide: BorderSide(color: cs.primary, width: 1.5),
                    ),
                  ),
                ),
                if (_refreshing) ...[
                  const SizedBox(height: 6),
                  const LinearProgressIndicator(minHeight: 2),
                ],
                const SizedBox(height: 10),
                _DirectionRow(
                  icon: Icons.remove_circle_outline_rounded,
                  title: ProblemDirectionStrings.notSelectedOption,
                  selected:
                      currentUuid == null && widget.highlightClearedWhenNull,
                  onTap: () => Navigator.of(context)
                      .pop(const ProblemDirectionSelection.cleared()),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Divider(height: 1, color: cs.outlineVariant),
                ),
                Flexible(
                  child: ValueListenableBuilder<List<ProblemDirectionOption>>(
                    valueListenable: widget.optionsListenable,
                    builder: (ctx, options, _) {
                      final items = _filtered(options);
                      if (items.isEmpty) {
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 20),
                          child: Text(
                            _query.isNotEmpty
                                ? ProblemDirectionStrings.nothingFound
                                : ProblemDirectionStrings.noAvailable,
                            textAlign: TextAlign.center,
                            style: tt.bodyMedium
                                ?.copyWith(color: cs.onSurfaceVariant),
                          ),
                        );
                      }
                      return ListView.separated(
                        shrinkWrap: true,
                        itemCount: items.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 4),
                        itemBuilder: (_, i) {
                          final option = items[i];
                          return _DirectionRow(
                            icon: Icons.explore_outlined,
                            title: option.name,
                            description: option.description,
                            selected: option.uuid == currentUuid,
                            onTap: () => Navigator.of(context).pop(
                              ProblemDirectionSelection.selected(option),
                            ),
                          );
                        },
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _DirectionRow extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? description;
  final bool selected;
  final VoidCallback onTap;

  const _DirectionRow({
    required this.icon,
    required this.title,
    this.description,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final hasDescription =
        description != null && description!.trim().isNotEmpty;
    return Material(
      color: selected ? cs.primaryContainer : Colors.transparent,
      borderRadius: BorderRadius.circular(AppConstants.radiusMD),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          child: Row(
            crossAxisAlignment: hasDescription
                ? CrossAxisAlignment.start
                : CrossAxisAlignment.center,
            children: [
              Padding(
                padding: EdgeInsets.only(top: hasDescription ? 2 : 0),
                child: Icon(
                  icon,
                  size: 20,
                  color: selected ? cs.primary : cs.onSurfaceVariant,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      style: tt.bodyLarge?.copyWith(
                        fontWeight:
                            selected ? FontWeight.w600 : FontWeight.w500,
                        color: cs.onSurface,
                        height: 1.25,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (hasDescription) ...[
                      const SizedBox(height: 2),
                      Text(
                        description!.trim(),
                        style: tt.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                          height: 1.35,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ],
                ),
              ),
              if (selected) ...[
                const SizedBox(width: 8),
                Icon(Icons.check_rounded, size: 20, color: cs.primary),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

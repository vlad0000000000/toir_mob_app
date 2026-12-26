import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../src/model/component_target.dart';
import '../../src/model/periodic_task_models.dart';
import '../../src/model/spare_part_usage.dart';
import '../../src/model/task.dart';
import '../../src/model/task_access.dart';
import '../../strings.dart';
import '../design/app_constants.dart';
import '../design/app_theme.dart';
import '../notifications/notification_formatters.dart';
import '../widgets/accent_bar_card.dart';
import '../widgets/app_bottom_sheet.dart';
import '../widgets/component_path_text.dart';
import '../widgets/spare_part_consumption.dart';
import 'task_components.dart';
import 'task_deadline.dart';
import 'task_layout.dart';

/// Страничная карточка периодической задачи (макеты 4 и 5) — общая для
/// экранов задач оборудования, экрана блока и списка задач ППР.
///
/// Открывается как один `ModalBottomSheet` с двумя внутренними страницами:
/// - Страница 0 (макет 4): название, описание, блок возврата на доработку
///   (если задача возвращена), карточка ключевых фактов (срок до, прошлый
///   осмотр, периодичность, расположение с иерархией компонента), норма
///   расхода ЗИП и превью фото.
/// - Страница 1 (макет 5): просмотр фото в том же bottom sheet — без
///   открытия второго окна, со свайпом, зумом, лентой миниатюр и кнопкой
///   «Вернуться назад», перерисовывающей лист обратно на карточку задачи.
void showPeriodicTaskCard(
  BuildContext context,
  PeriodicTask pt, {
  SparePartUsage? usage,
  TaskAccess? rework,
  Task? task,
  Widget Function(BuildContext context, String url, BoxFit fit)? imageBuilder,
}) {
  final cs = Theme.of(context).colorScheme;
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: false,
    backgroundColor: cs.surface,
    constraints: appBottomSheetConstraints(context),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(
        top: Radius.circular(kAppBottomSheetTopRadius),
      ),
    ),
    builder: (_) => _PeriodicTaskSheet(
      pt: pt,
      usage: usage,
      rework: rework,
      task: task,
      imageBuilder: imageBuilder,
    ),
  );
}

class _PeriodicTaskSheet extends StatefulWidget {
  final PeriodicTask pt;
  final SparePartUsage? usage;
  final TaskAccess? rework;
  final Task? task;
  final Widget Function(BuildContext context, String url, BoxFit fit)?
      imageBuilder;

  const _PeriodicTaskSheet({
    required this.pt,
    this.usage,
    this.rework,
    this.task,
    this.imageBuilder,
  });

  @override
  State<_PeriodicTaskSheet> createState() => _PeriodicTaskSheetState();
}

class _PeriodicTaskSheetState extends State<_PeriodicTaskSheet> {
  /// `null` — страница карточки задачи (макет 4).
  /// `0..N-1` — страница просмотра фото (макет 5).
  int? _viewingPhotoIndex;
  PageController? _pageController;

  late final List<PeriodicTaskPhoto> _photos = _sortedPhotos(widget.pt.photos);

  static List<PeriodicTaskPhoto> _sortedPhotos(List<PeriodicTaskPhoto> source) {
    if (source.length <= 1) return source;
    final copy = List<PeriodicTaskPhoto>.from(source);
    copy.sort((a, b) => a.order.compareTo(b.order));
    return copy;
  }

  @override
  void dispose() {
    _pageController?.dispose();
    super.dispose();
  }

  void _openPhoto(int index) {
    _pageController?.dispose();
    _pageController = PageController(initialPage: index);
    setState(() => _viewingPhotoIndex = index);
  }

  void _closePhoto() {
    final oldController = _pageController;
    _pageController = null;
    setState(() => _viewingPhotoIndex = null);
    oldController?.dispose();
  }

  void _jumpToPhoto(int index) {
    if (_viewingPhotoIndex == index) return;
    setState(() => _viewingPhotoIndex = index);
    _pageController?.animateToPage(
      index,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
    );
  }

  List<String> _componentSegments() {
    final task = widget.task;
    if (task != null) {
      final comp = taskComponentOf(task);
      if (comp == null) return const [];
      return [
        for (final seg in comp.segments)
          if (seg.trim().isNotEmpty) seg.trim(),
      ];
    }
    final raw = widget.pt.node?.trim() ?? '';
    if (raw.isEmpty) return const [];
    return [
      for (final seg in raw.split(kComponentPathSeparator))
        if (seg.trim().isNotEmpty) seg.trim(),
    ];
  }

  Widget _buildImage(BuildContext context, String url, BoxFit fit,
      {bool compact = false}) {
    if (widget.imageBuilder != null) {
      return widget.imageBuilder!(context, url, fit);
    }
    final cs = Theme.of(context).colorScheme;
    return Image.network(
      url,
      fit: fit,
      loadingBuilder: (context, child, progress) {
        if (progress == null) return child;
        return Center(
          child: SizedBox(
            width: compact ? 18 : 28,
            height: compact ? 18 : 28,
            child: CircularProgressIndicator(
              strokeWidth: compact ? 2 : 3,
              color: cs.primary,
            ),
          ),
        );
      },
      errorBuilder: (context, _, __) => Center(
        child: compact
            ? Icon(
                Icons.broken_image_outlined,
                size: 20,
                color: cs.onSurfaceVariant,
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.broken_image_outlined,
                    size: 36,
                    color: cs.onSurfaceVariant,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    TaskCardStrings.photoLoadFailed,
                    style: TextStyle(
                      fontSize: 13,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
      ),
    );
  }

  Widget _buildDragHandle(BuildContext context) {
    final isLight = Theme.of(context).brightness == Brightness.light;
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 10, bottom: 12),
      child: Center(
        child: Container(
          width: 36,
          height: 4,
          decoration: BoxDecoration(
            color: isLight
                ? const Color(0xFFD5CFC6)
                : cs.onSurfaceVariant.withValues(alpha: 0.4),
            borderRadius: BorderRadius.circular(AppConstants.radiusFull),
          ),
        ),
      ),
    );
  }

  Widget _buildPrimaryAction(
    BuildContext context, {
    required String label,
    required VoidCallback onPressed,
  }) {
    final cs = Theme.of(context).colorScheme;
    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 12, 16, 16 + bottomInset),
      child: SizedBox(
        width: double.infinity,
        height: 48,
        child: FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: cs.primary,
            foregroundColor: cs.onPrimary,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
            ),
            textStyle: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              letterSpacing: -0.1,
            ),
          ),
          onPressed: onPressed,
          child: Text(label),
        ),
      ),
    );
  }

  static String? _problemDirectionLabel(Task? task) {
    final access = task?.access;
    if (access == null || access.problemDirectionMode == null) return null;
    if (access.problemDirectionMode == TaskAccess.problemModeNone) {
      return TaskScopeStrings.notSelected;
    }
    final direct = access.direction?.name.trim() ?? '';
    if (direct.isNotEmpty) return direct;
    for (final ref in access.directions) {
      final name = ref.name.trim();
      if (name.isNotEmpty) return name;
    }
    return null;
  }

  static ({String label, Color color})? _problemPriorityInfo(
    Task? task,
    ColorScheme cs,
  ) {
    if (task == null || !isProblemTask(task)) return null;
    switch ((task.access?.priority ?? '').trim().toLowerCase()) {
      case 'high':
        return (label: 'Высокий', color: cs.priorityHigh);
      case 'medium':
        return (label: 'Средний', color: cs.priorityMedium);
      case 'low':
        return (label: 'Низкий', color: cs.priorityLow);
      default:
        return null;
    }
  }

  Widget _buildDetailsPage(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final pt = widget.pt;
    final task = widget.task;
    final usage = widget.usage;
    final rework = widget.rework;
    final now = DateTime.now();

    final deadline = task == null ? null : taskDeadlineValue(task, now);
    final overdue = task?.isOverdueAt(now) ?? false;
    final lastRun = pt.lastRunAt == null
        ? null
        : NotificationFormatters.formatDateTime(pt.lastRunAt!);
    final description = pt.description?.trim() ?? '';
    final periodicity = pt.resolvedPeriodicityDisplay;
    final equipmentName = (task?.equipmentName?.trim().isNotEmpty == true)
        ? task!.equipmentName!.trim()
        : pt.equipment.name.trim();
    final segments = _componentSegments();
    final problemDirection = _problemDirectionLabel(task);
    final problemPriority = _problemPriorityInfo(task, cs);

    return ConstrainedBox(
      key: const ValueKey('task_sheet_details'),
      constraints: appBottomSheetConstraints(context),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildDragHandle(context),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  _SheetSectionLabel(TaskCardStrings.titleLabel),
                  const SizedBox(height: 5),
                  Text(
                    pt.title,
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      color: cs.onSurface,
                      height: 1.3,
                      letterSpacing: -0.17,
                    ),
                  ),
                  if (rework != null && rework.returned) ...[
                    const SizedBox(height: 12),
                    _ReworkBlock(access: rework),
                  ],
                  if (description.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    _SheetSectionLabel(TaskCardStrings.descriptionLabel),
                    const SizedBox(height: 5),
                    Text(
                      description,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w400,
                        color: cs.onSurfaceVariant,
                        height: 1.45,
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  _KeyFactsCard(
                    deadline: deadline,
                    overdue: overdue,
                    lastRun: lastRun,
                    periodicity: periodicity,
                    directionLabel: problemDirection,
                    priorityLabel: problemPriority?.label,
                    priorityColor: problemPriority?.color,
                    equipmentName: equipmentName,
                    componentSegments: segments,
                  ),
                  if (usage != null && usage.hasPlan) ...[
                    const SizedBox(height: 12),
                    _SheetSectionLabel(TaskCardStrings.normLabel),
                    const SizedBox(height: 8),
                    for (var i = 0; i < usage.planned.length; i++) ...[
                      if (i > 0) const SizedBox(height: 8),
                      _NormSparePartCard(item: usage.planned[i]),
                    ],
                  ],
                  if (_photos.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    _SheetSectionLabel(TaskCardStrings.photosLabel),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (var i = 0; i < _photos.length; i++)
                          _PhotoThumbTile(
                            key: ValueKey('task_photo_thumb_$i'),
                            onTap: () => _openPhoto(i),
                            child: _buildImage(
                              context,
                              _photos[i].url,
                              BoxFit.cover,
                              compact: true,
                            ),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
          _buildPrimaryAction(
            context,
            label: TaskCardStrings.close,
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
      ),
    );
  }

  Widget _buildPhotoPage(BuildContext context, int activeIndex) {
    final cs = Theme.of(context).colorScheme;
    final safeIndex = activeIndex.clamp(0, _photos.length - 1);

    return LayoutBuilder(
      key: const ValueKey('task_sheet_photo'),
      builder: (context, constraints) {
        final fallbackHeight =
            MediaQuery.sizeOf(context).height * kAppBottomSheetMaxHeightFactor;
        final targetHeight = constraints.maxHeight.isFinite
            ? constraints.maxHeight
            : fallbackHeight;
        return SizedBox(
          height: targetHeight,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
          _buildDragHandle(context),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Row(
              children: [
                Text(
                  TaskCardStrings.photoViewerTitle,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: cs.onSurface,
                    letterSpacing: -0.16,
                  ),
                ),
                const Spacer(),
                Container(
                  height: 22,
                  padding: const EdgeInsets.symmetric(horizontal: 9),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: cs.surfaceContainerHigh,
                    borderRadius:
                        BorderRadius.circular(AppConstants.radiusFull),
                  ),
                  child: Text(
                    '${safeIndex + 1} / ${_photos.length}',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: cs.onSurfaceVariant,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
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
                child: PageView.builder(
                  controller: _pageController,
                  itemCount: _photos.length,
                  onPageChanged: (index) {
                    setState(() => _viewingPhotoIndex = index);
                  },
                  itemBuilder: (context, index) => InteractiveViewer(
                    minScale: 1.0,
                    maxScale: 4.0,
                    child: SizedBox.expand(
                      child: _buildImage(
                        context,
                        _photos[index].url,
                        BoxFit.contain,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (_photos.length > 1)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Center(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (var i = 0; i < _photos.length; i++) ...[
                        if (i > 0) const SizedBox(width: 10),
                        _PhotoStripThumb(
                          key: ValueKey('photo_strip_thumb_$i'),
                          active: i == safeIndex,
                          onTap: () => _jumpToPhoto(i),
                          child: _buildImage(
                            context,
                            _photos[i].url,
                            BoxFit.cover,
                            compact: true,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          _buildPrimaryAction(
            context,
            label: TaskCardStrings.back,
            onPressed: _closePhoto,
          ),
        ],
      ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final photoIndex = _viewingPhotoIndex;
    return PopScope(
      canPop: photoIndex == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && photoIndex != null && mounted) {
          _closePhoto();
        }
      },
      child: photoIndex == null || _photos.isEmpty
          ? _buildDetailsPage(context)
          : _buildPhotoPage(context, photoIndex),
    );
  }
}

/// Подпись секции внутри карточки задачи (`НАЗВАНИЕ`, `ОПИСАНИЕ`,
/// `НОРМА РАСХОДА ЗИП`, `ФОТО`).
class _SheetSectionLabel extends StatelessWidget {
  final String text;

  const _SheetSectionLabel(this.text);

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Text(
      text,
      style: TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.66,
        color: cs.onSurfaceVariant,
        height: 1.2,
      ),
    );
  }
}

/// Симметричная карточка ключевых фактов (макет 4):
/// - Строка 1: «Срок до» | «Прошлый осмотр» (при отсутствии одного из полей
///   оставшееся занимает всю ширину — вариант 4Б; без обоих строка скрыта);
/// - Строка 2: «Периодичность»;
/// - Строка 3: «Расположение» (оборудование + хлебные крошки компонента
///   `□ Блок › ○ Узел`).
class _KeyFactsCard extends StatelessWidget {
  final String? deadline;
  final bool overdue;
  final String? lastRun;
  final String periodicity;
  final String? directionLabel;
  final String? priorityLabel;
  final Color? priorityColor;
  final String equipmentName;
  final List<String> componentSegments;

  const _KeyFactsCard({
    required this.deadline,
    required this.overdue,
    required this.lastRun,
    required this.periodicity,
    this.directionLabel,
    this.priorityLabel,
    this.priorityColor,
    required this.equipmentName,
    required this.componentSegments,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final rows = <Widget>[];

    if (deadline != null && lastRun != null) {
      rows.add(
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: _FactCell(
                  label: TaskCardStrings.deadlineLabel,
                  value: deadline!,
                  valueStyle: TextStyle(
                    fontSize: 13,
                    fontWeight: overdue ? FontWeight.w600 : FontWeight.w400,
                    color: overdue ? cs.error : cs.onSurfaceVariant,
                    height: 1.35,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              VerticalDivider(
                width: 0.5,
                thickness: 0.5,
                color: cs.outlineVariant,
              ),
              Expanded(
                child: _FactCell(
                  label: TaskCardStrings.lastRunLabel,
                  value: lastRun!,
                  valueStyle: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w400,
                    color: cs.onSurfaceVariant,
                    height: 1.35,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          ),
        ),
      );
      if (periodicity.isNotEmpty) {
        rows.add(
          _FactCell(
            label: TaskCardStrings.periodicityLabel,
            value: periodicity,
          ),
        );
      }
    } else if (deadline != null) {
      rows.add(
        _FactCell(
          label: TaskCardStrings.deadlineLabel,
          value: deadline!,
          valueStyle: TextStyle(
            fontSize: 13,
            fontWeight: overdue ? FontWeight.w600 : FontWeight.w400,
            color: overdue ? cs.error : cs.onSurfaceVariant,
            height: 1.35,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      );
      if (periodicity.isNotEmpty) {
        rows.add(
          _FactCell(
            label: TaskCardStrings.periodicityLabel,
            value: periodicity,
          ),
        );
      }
    } else if (periodicity.isNotEmpty && lastRun != null) {
      // Как на макете задачи доработки (без «Срок до»): «Периодичность» и
      // «Прошлый осмотр» встают в одну симметричную двухколоночную строку.
      rows.add(
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: _FactCell(
                  label: TaskCardStrings.periodicityLabel,
                  value: periodicity,
                ),
              ),
              VerticalDivider(
                width: 0.5,
                thickness: 0.5,
                color: cs.outlineVariant,
              ),
              Expanded(
                child: _FactCell(
                  label: TaskCardStrings.lastRunLabel,
                  value: lastRun!,
                  valueStyle: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w400,
                    color: cs.onSurfaceVariant,
                    height: 1.35,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    } else {
      if (lastRun != null) {
        rows.add(
          _FactCell(
            label: TaskCardStrings.lastRunLabel,
            value: lastRun!,
            valueStyle: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w400,
              color: cs.onSurfaceVariant,
              height: 1.35,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        );
      }
      if (periodicity.isNotEmpty) {
        rows.add(
          _FactCell(
            label: TaskCardStrings.periodicityLabel,
            value: periodicity,
          ),
        );
      }
    }

    if (directionLabel != null && priorityLabel != null) {
      rows.add(
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: _FactCell(
                  label: TaskCardStrings.directionLabel,
                  value: directionLabel!,
                ),
              ),
              VerticalDivider(
                width: 0.5,
                thickness: 0.5,
                color: cs.outlineVariant,
              ),
              Expanded(
                child: _FactCell(
                  label: TaskCardStrings.priorityLabel,
                  value: priorityLabel!,
                  valueStyle: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: priorityColor ?? cs.onSurfaceVariant,
                    height: 1.35,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    } else {
      if (directionLabel != null) {
        rows.add(
          _FactCell(
            label: TaskCardStrings.directionLabel,
            value: directionLabel!,
          ),
        );
      }
      if (priorityLabel != null) {
        rows.add(
          _FactCell(
            label: TaskCardStrings.priorityLabel,
            value: priorityLabel!,
            valueStyle: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: priorityColor ?? cs.onSurfaceVariant,
              height: 1.35,
            ),
          ),
        );
      }
    }

    if (equipmentName.isNotEmpty || componentSegments.isNotEmpty) {
      rows.add(
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                TaskCardStrings.locationLabel,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: cs.onSurface,
                  height: 1.3,
                ),
              ),
              if (equipmentName.isNotEmpty) ...[
                const SizedBox(height: 3),
                Text(
                  equipmentName,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w400,
                    color: cs.onSurfaceVariant,
                    height: 1.35,
                  ),
                ),
              ],
              if (componentSegments.isNotEmpty) ...[
                const SizedBox(height: 4),
                Wrap(
                  spacing: 5,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    for (var i = 0; i < componentSegments.length; i++) ...[
                      if (i > 0)
                        ComponentPathChevron(
                          fontSize: 13,
                          color: cs.onSurfaceVariant,
                        ),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (i == 0)
                            TaskComponentGlyph.block(
                              size: 12,
                              strokeWidth: 2.5,
                              color: cs.onSurfaceVariant,
                            )
                          else if (i == 1)
                            TaskComponentGlyph.node(
                              size: 11,
                              strokeWidth: 2.5,
                              color: cs.onSurfaceVariant,
                            )
                          else
                            TaskComponentGlyph.subnode(
                              size: 10,
                              strokeWidth: 2.6,
                              color: cs.onSurfaceVariant,
                            ),
                          const SizedBox(width: 5),
                          Flexible(
                            child: Text(
                              componentSegments[i],
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w400,
                                color: cs.onSurfaceVariant,
                                height: 1.35,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ],
            ],
          ),
        ),
      );
    }

    if (rows.isEmpty) return const SizedBox.shrink();

    return Material(
      color: cs.surfaceContainerLow,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: cs.outlineVariant,
          width: AppConstants.borderWidthThin,
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0)
              Divider(height: 0.5, thickness: 0.5, color: cs.outlineVariant),
            rows[i],
          ],
        ],
      ),
    );
  }
}

class _FactCell extends StatelessWidget {
  final String label;
  final String value;
  final TextStyle? valueStyle;

  const _FactCell({
    required this.label,
    required this.value,
    this.valueStyle,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: cs.onSurface,
              height: 1.3,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            value,
            style: valueStyle ??
                TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w400,
                  color: cs.onSurfaceVariant,
                  height: 1.35,
                ),
          ),
        ],
      ),
    );
  }
}

/// Карточка позиции нормы расхода ЗИП (макет 4): белая подложка, иконка ЗИП
/// в контейнере `38×38`, название и приглушённая read-only пилюля количества.
class _NormSparePartCard extends StatelessWidget {
  final SparePartUsageItem item;

  const _NormSparePartCard({required this.item});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final quantity = formatConsumptionQuantity(item.quantity);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: cs.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(AppConstants.radiusMD),
        border: Border.all(
          color: cs.outlineVariant,
          width: AppConstants.borderWidthThin,
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: cs.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(AppConstants.radiusSM),
            ),
            child: SvgPicture.asset(
              'assets/images/spare_part.svg',
              width: 20,
              height: 20,
              colorFilter:
                  ColorFilter.mode(cs.onSurfaceVariant, BlendMode.srcIn),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              item.sparePartName,
              style: TextStyle(
                fontSize: 14.5,
                fontWeight: FontWeight.w400,
                color: cs.onSurface,
                height: 1.3,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: 10),
          Opacity(
            opacity: 0.6,
            child: Container(
              constraints: const BoxConstraints(minWidth: 54, minHeight: 36),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: cs.surfaceContainerLow,
                borderRadius: BorderRadius.circular(AppConstants.radiusFull),
                border: Border.all(color: cs.outlineVariant, width: 1),
              ),
              child: Text(
                quantity,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: cs.onSurface,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Превью фото `64×64` на странице карточки задачи (макет 4).
class _PhotoThumbTile extends StatelessWidget {
  final VoidCallback onTap;
  final Widget child;

  const _PhotoThumbTile({
    super.key,
    required this.onTap,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return GestureDetector(
      onTap: onTap,
      child: SizedBox(
        width: 64,
        height: 64,
        child: Material(
          color: cs.surfaceContainerLow,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppConstants.radiusSM),
            side: BorderSide(
              color: cs.outlineVariant,
              width: AppConstants.borderWidthThin,
            ),
          ),
          child: child,
        ),
      ),
    );
  }
}

/// Миниатюра в нижней ленте переключения фото (макет 5).
class _PhotoStripThumb extends StatelessWidget {
  final bool active;
  final VoidCallback onTap;
  final Widget child;

  const _PhotoStripThumb({
    super.key,
    required this.active,
    required this.onTap,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    if (active) {
      return GestureDetector(
        onTap: onTap,
        child: Container(
          width: 58,
          height: 58,
          padding: const EdgeInsets.all(2),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(11),
            border: Border.all(color: cs.primary, width: 2),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: child,
          ),
        ),
      );
    }

    return GestureDetector(
      onTap: onTap,
      child: Opacity(
        opacity: 0.6,
        child: SizedBox(
          width: 54,
          height: 54,
          child: Material(
            color: cs.surfaceContainerLow,
            clipBehavior: Clip.antiAlias,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(9),
              side: BorderSide(
                color: cs.outlineVariant,
                width: AppConstants.borderWidthThin,
              ),
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}

/// Блок «Возвращено на доработку» (макет 6): тёплая персиковая карточка
/// `#FDF1E8` с обводкой `#F3D1B8`, левой полосой `4px #EA580C`, причиной
/// возврата и отдельным полем «КТО ВЕРНУЛ» под тонким разделителем.
class _ReworkBlock extends StatelessWidget {
  final TaskAccess access;

  const _ReworkBlock({required this.access});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isLight = Theme.of(context).brightness == Brightness.light;
    final comment = access.returnComment?.trim() ?? '';
    final returnedBy = access.returnedBy?.trim() ?? '';

    final bgColor =
        isLight ? const Color(0xFFFDF1E8) : cs.warning.withValues(alpha: 0.14);
    final borderColor =
        isLight ? const Color(0xFFF3D1B8) : cs.warning.withValues(alpha: 0.35);
    final dividerColor =
        isLight ? const Color(0xFFF1D7C3) : cs.warning.withValues(alpha: 0.25);
    final titleColor = isLight ? const Color(0xFFC2410C) : cs.warning;
    final labelColor = isLight ? const Color(0xFF8A6A55) : cs.onSurfaceVariant;

    return AccentBarCard(
      accentColor: reworkGroupColor,
      backgroundColor: bgColor,
      borderColor: borderColor,
      borderRadius: 14.0,
      padding: const EdgeInsets.fromLTRB(13, 10, 13, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            ReworkStrings.sectionTitle,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: titleColor,
              height: 1.25,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            ReworkStrings.reasonLabel.toUpperCase(),
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.52,
              color: labelColor,
              height: 1.2,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            comment.isEmpty ? ReworkStrings.reasonEmpty : comment,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w400,
              height: 1.38,
              color: comment.isEmpty ? cs.onSurfaceVariant : cs.onSurface,
            ),
          ),
          if (returnedBy.isNotEmpty) ...[
            const SizedBox(height: 7),
            Divider(
              height: 0.5,
              thickness: 0.5,
              color: dividerColor,
            ),
            const SizedBox(height: 7),
            Text(
              ReworkStrings.returnedByLabel.toUpperCase(),
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.52,
                color: labelColor,
                height: 1.2,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              returnedBy,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                height: 1.38,
                color: cs.onSurface,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

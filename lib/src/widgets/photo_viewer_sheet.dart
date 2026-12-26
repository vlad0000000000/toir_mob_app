import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../strings.dart';
import '../design/app_constants.dart';
import 'app_bottom_sheet.dart';

/// Открывает нижнюю карточку просмотра фотографий в том же стиле, что и в
/// разделе «Задачи» (`periodic_task_card.dart`): выезжающий снизу лист до 78%
/// высоты экрана с ручкой, заголовком «Фото», счётчиком `1 / N`, свайпом и
/// зумом (`InteractiveViewer`), лентой миниатюр (при N > 1) и кнопкой «Закрыть».
Future<void> showPhotoViewerSheet(
  BuildContext context, {
  required int itemCount,
  required Widget Function(BuildContext context, int index, BoxFit fit)
      itemBuilder,
  int initialIndex = 0,
}) {
  if (itemCount <= 0) return Future<void>.value();
  final cs = Theme.of(context).colorScheme;
  return showModalBottomSheet<void>(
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
    builder: (_) => _PhotoViewerSheet(
      itemCount: itemCount,
      initialIndex: initialIndex,
      itemBuilder: itemBuilder,
    ),
  );
}

/// Удобная обёртка для просмотра локальных снимков из памяти (`Uint8List`).
Future<void> showMemoryPhotoViewerSheet(
  BuildContext context, {
  required List<Uint8List> photos,
  int initialIndex = 0,
}) {
  return showPhotoViewerSheet(
    context,
    itemCount: photos.length,
    initialIndex: initialIndex,
    itemBuilder: (ctx, index, fit) {
      final cs = Theme.of(ctx).colorScheme;
      return Image.memory(
        photos[index],
        fit: fit,
        gaplessPlayback: true,
        errorBuilder: (_, __, ___) => _PhotoBrokenPlaceholder(
          compact: fit == BoxFit.cover,
          color: cs.onSurfaceVariant,
        ),
      );
    },
  );
}

/// Удобная обёртка для просмотра локальных снимков из файлов на диске.
Future<void> showFilePhotoViewerSheet(
  BuildContext context, {
  required List<String> paths,
  int initialIndex = 0,
}) {
  return showPhotoViewerSheet(
    context,
    itemCount: paths.length,
    initialIndex: initialIndex,
    itemBuilder: (ctx, index, fit) {
      final cs = Theme.of(ctx).colorScheme;
      return Image.file(
        File(paths[index]),
        fit: fit,
        errorBuilder: (_, __, ___) => _PhotoBrokenPlaceholder(
          compact: fit == BoxFit.cover,
          color: cs.onSurfaceVariant,
        ),
      );
    },
  );
}

class _PhotoViewerSheet extends StatefulWidget {
  final int itemCount;
  final int initialIndex;
  final Widget Function(BuildContext context, int index, BoxFit fit)
      itemBuilder;

  const _PhotoViewerSheet({
    required this.itemCount,
    required this.initialIndex,
    required this.itemBuilder,
  });

  @override
  State<_PhotoViewerSheet> createState() => _PhotoViewerSheetState();
}

class _PhotoViewerSheetState extends State<_PhotoViewerSheet> {
  late int _activeIndex;
  late final PageController _pageController;

  @override
  void initState() {
    super.initState();
    _activeIndex = widget.initialIndex.clamp(0, widget.itemCount - 1);
    _pageController = PageController(initialPage: _activeIndex);
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  void _jumpTo(int index) {
    if (_activeIndex == index) return;
    setState(() => _activeIndex = index);
    _pageController.animateToPage(
      index,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;
    final safeIndex = _activeIndex.clamp(0, widget.itemCount - 1);

    return LayoutBuilder(
      key: const ValueKey('photo_viewer_sheet'),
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
              const AppBottomSheetHandle(),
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
                        borderRadius: BorderRadius.circular(
                          AppConstants.radiusFull,
                        ),
                      ),
                      child: Text(
                        '${safeIndex + 1} / ${widget.itemCount}',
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
                      borderRadius:
                          BorderRadius.circular(AppConstants.radiusLG),
                      side: BorderSide(
                        color: cs.outlineVariant,
                        width: AppConstants.borderWidthThin,
                      ),
                    ),
                    child: PageView.builder(
                      controller: _pageController,
                      itemCount: widget.itemCount,
                      onPageChanged: (index) {
                        setState(() => _activeIndex = index);
                      },
                      itemBuilder: (context, index) => InteractiveViewer(
                        minScale: 1.0,
                        maxScale: 4.0,
                        child: SizedBox.expand(
                          child: widget.itemBuilder(
                            context,
                            index,
                            BoxFit.contain,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              if (widget.itemCount > 1)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                  child: Center(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (var i = 0; i < widget.itemCount; i++) ...[
                            if (i > 0) const SizedBox(width: 10),
                            _ViewerStripThumb(
                              key: ValueKey('photo_viewer_thumb_$i'),
                              active: i == safeIndex,
                              onTap: () => _jumpTo(i),
                              child: widget.itemBuilder(
                                context,
                                i,
                                BoxFit.cover,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              Padding(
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
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text(TaskCardStrings.close),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _ViewerStripThumb extends StatelessWidget {
  final bool active;
  final VoidCallback onTap;
  final Widget child;

  const _ViewerStripThumb({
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

class _PhotoBrokenPlaceholder extends StatelessWidget {
  final bool compact;
  final Color color;

  const _PhotoBrokenPlaceholder({
    required this.compact,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      alignment: Alignment.center,
      child: compact
          ? Icon(Icons.broken_image_outlined, size: 22, color: color)
          : Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.broken_image_outlined, size: 36, color: color),
                const SizedBox(height: 8),
                Text(
                  TaskCardStrings.photoLoadFailed,
                  style: TextStyle(fontSize: 13, color: color),
                ),
              ],
            ),
    );
  }
}

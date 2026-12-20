import 'package:flutter/material.dart';

import '../design/app_constants.dart';
import 'modal.dart';

/// Максимальная доля высоты экрана для всех открывающихся снизу карточек
/// (как на эталонных карточках раздела «Задачи»): сверху остаётся полоса
/// затемнённого фона, лист никогда не растягивается на 100% экрана.
const double kAppBottomSheetMaxHeightFactor = 0.78;

/// Верхний радиус скругления всех нижних карточек.
const double kAppBottomSheetTopRadius = 28.0;

/// Единые ограничения высоты для `showModalBottomSheet`.
BoxConstraints appBottomSheetConstraints(BuildContext context) =>
    BoxConstraints(
      maxHeight:
          MediaQuery.sizeOf(context).height * kAppBottomSheetMaxHeightFactor,
    );

/// Единая верхняя ручка перетаскивания (36×4, как в карточке задачи).
class AppBottomSheetHandle extends StatelessWidget {
  const AppBottomSheetHandle({super.key});

  @override
  Widget build(BuildContext context) {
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
}

/// Единый каркас модального bottom-sheet: выезжает снизу без боковых отступов,
/// с верхним скруглением 28px и ограничением высоты до 78% экрана.
///
/// [expand] = `true` (по умолчанию) — фиксирует высоту листа на 78% экрана для
/// экранов со встроенным `Expanded` (выбор задачи, списки конфликтов);
/// `false` — лист подстраивается под содержимое, но не выше 78% экрана и
/// прокручивается внутри.
Future<T?> showAppModalSheet<T>(
  BuildContext context, {
  required Widget child,
  bool isDismissible = true,
  bool enableDrag = true,
  bool expand = true,
}) {
  final cs = Theme.of(context).colorScheme;
  return showModalBottomSheet<T>(
    context: context,
    barrierColor: Colors.black54,
    backgroundColor: cs.surface,
    useSafeArea: true,
    showDragHandle: false,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(
        top: Radius.circular(kAppBottomSheetTopRadius),
      ),
    ),
    constraints: appBottomSheetConstraints(context),
    isScrollControlled: true,
    enableDrag: enableDrag,
    isDismissible: isDismissible,
    builder: (context) => Modal(expand: expand, child: child),
  );
}

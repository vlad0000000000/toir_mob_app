import 'package:flutter/material.dart';

import 'app_bottom_sheet.dart';

class Modal extends StatelessWidget {
  final Widget child;
  final bool expand;

  const Modal({
    super.key,
    required this.child,
    this.expand = true,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final maxHeight =
        MediaQuery.sizeOf(context).height * kAppBottomSheetMaxHeightFactor;
    final content = expand
        ? SizedBox(
            height: maxHeight,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const AppBottomSheetHandle(),
                Expanded(child: child),
              ],
            ),
          )
        : ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxHeight),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const AppBottomSheetHandle(),
                Flexible(child: child),
              ],
            ),
          );
    return Material(
      color: cs.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(kAppBottomSheetTopRadius),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: content,
    );
  }
}

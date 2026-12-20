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
    final maxHeight =
        MediaQuery.sizeOf(context).height * kAppBottomSheetMaxHeightFactor;
    if (expand) {
      return SizedBox(
        height: maxHeight,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const AppBottomSheetHandle(),
            Expanded(child: child),
          ],
        ),
      );
    }
    return ConstrainedBox(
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
  }
}

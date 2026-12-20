import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

/// Векторная SVG-иконка из `assets/images/` (контуры Lucide, лицензия ISC),
/// которая ведёт себя как стандартный [Icon]: при отсутствии явного [color]
/// автоматически наследует цвет из [IconTheme], включая disabled-состояния
/// кнопок.
class AppSvgIcon extends StatelessWidget {
  static const String editSquare = 'assets/images/edit_square.svg';
  static const String sendPaperPlane = 'assets/images/send_paper_plane.svg';
  static const String undoBack = 'assets/images/undo_back.svg';
  static const String arrowDownFromLine =
      'assets/images/arrow_down_from_line.svg';

  final String assetPath;
  final double size;
  final Color? color;

  const AppSvgIcon(
    this.assetPath, {
    super.key,
    this.size = 20,
    this.color,
  });

  @override
  Widget build(BuildContext context) {
    final effectiveColor = color ?? IconTheme.of(context).color;
    return SvgPicture.asset(
      assetPath,
      width: size,
      height: size,
      colorFilter: effectiveColor == null
          ? null
          : ColorFilter.mode(effectiveColor, BlendMode.srcIn),
    );
  }
}

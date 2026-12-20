import 'package:flutter/material.dart';

import '../model/component_target.dart';

/// Симметричный векторный шеврон-разделитель для пути компонента (`Блок > Узел`).
///
/// Системный глиф `›` (U+203A) в шрифте Roboto заметно меньше строчных букв и
/// смещён вниз. Этот виджет масштабируется от [fontSize] и [fontWeight],
/// чтобы стрелка выглядела соразмерно тексту и сидела строго по его центру.
class ComponentPathChevron extends StatelessWidget {
  final double fontSize;
  final Color color;
  final FontWeight? fontWeight;

  const ComponentPathChevron({
    super.key,
    required this.fontSize,
    required this.color,
    this.fontWeight,
  });

  @override
  Widget build(BuildContext context) {
    final height = (fontSize * 0.92).clamp(10.0, 20.0);
    final width = (fontSize * 0.62).clamp(7.0, 14.0);
    final weight = fontWeight?.value ?? FontWeight.w400.value;
    final factor = weight >= FontWeight.w600.value
        ? 0.102
        : weight >= FontWeight.w500.value
            ? 0.095
            : 0.088;
    final strokeWidth = (fontSize * factor).clamp(1.0, 1.75);
    return SizedBox(
      width: width,
      height: height,
      child: CustomPaint(
        painter: _ComponentPathChevronPainter(
          color: color,
          strokeWidth: strokeWidth,
        ),
      ),
    );
  }
}

class _ComponentPathChevronPainter extends CustomPainter {
  final Color color;
  final double strokeWidth;

  const _ComponentPathChevronPainter({
    required this.color,
    required this.strokeWidth,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;
    final path = Path()
      ..moveTo(size.width * 0.24, size.height * 0.17)
      ..lineTo(size.width * 0.76, size.height * 0.50)
      ..lineTo(size.width * 0.24, size.height * 0.83);
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(_ComponentPathChevronPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.strokeWidth != strokeWidth;
}

/// Текст с путём компонента, где текстовый разделитель [kComponentPathSeparator]
/// заменяется на симметричный, выровненный по вертикальному центру
/// [ComponentPathChevron].
///
/// Если строка не содержит [kComponentPathSeparator], рендерится обычный [Text].
class ComponentPathText extends StatelessWidget {
  final String? _rawText;
  final List<String>? _segments;
  final TextStyle? style;
  final TextStyle? parentSegmentStyle;
  final TextStyle? lastSegmentStyle;
  final Color? separatorColor;
  final int? maxLines;
  final TextOverflow? overflow;
  final TextAlign? textAlign;

  const ComponentPathText(
    String text, {
    super.key,
    this.style,
    this.parentSegmentStyle,
    this.lastSegmentStyle,
    this.separatorColor,
    this.maxLines,
    this.overflow,
    this.textAlign,
  })  : _rawText = text,
        _segments = null;

  const ComponentPathText.segments(
    List<String> segments, {
    super.key,
    this.style,
    this.parentSegmentStyle,
    this.lastSegmentStyle,
    this.separatorColor,
    this.maxLines,
    this.overflow,
    this.textAlign,
  })  : _rawText = null,
        _segments = segments;

  @override
  Widget build(BuildContext context) {
    final defaultStyle = DefaultTextStyle.of(context).style;
    final effectiveStyle = defaultStyle.merge(style);
    final raw = _rawText;

    if (raw != null && !raw.contains(kComponentPathSeparator)) {
      return Text(
        raw,
        style: style,
        maxLines: maxLines,
        overflow: overflow,
        textAlign: textAlign,
      );
    }

    final segments = _segments ?? raw!.split(kComponentPathSeparator);
    if (segments.length <= 1) {
      final only = segments.isEmpty ? '' : segments.first;
      return Text(
        only,
        style: lastSegmentStyle != null
            ? effectiveStyle.merge(lastSegmentStyle)
            : style,
        maxLines: maxLines,
        overflow: overflow,
        textAlign: textAlign,
      );
    }

    final fontSize = effectiveStyle.fontSize ?? 14.0;
    final chevronColor = separatorColor ??
        parentSegmentStyle?.color ??
        effectiveStyle.color ??
        Theme.of(context).colorScheme.onSurfaceVariant;
    final chevronWeight =
        parentSegmentStyle?.fontWeight ?? effectiveStyle.fontWeight;
    final horizontalGap = (fontSize * 0.22).clamp(2.5, 4.0);

    final spans = <InlineSpan>[];
    for (var i = 0; i < segments.length; i++) {
      final isLast = i == segments.length - 1;
      if (i > 0) {
        spans.add(
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: horizontalGap),
              child: ComponentPathChevron(
                fontSize: fontSize,
                color: chevronColor,
                fontWeight: chevronWeight,
              ),
            ),
          ),
        );
      }
      spans.add(
        TextSpan(
          text: segments[i],
          style: isLast ? lastSegmentStyle : parentSegmentStyle,
        ),
      );
    }

    return Text.rich(
      TextSpan(style: style, children: spans),
      maxLines: maxLines,
      overflow: overflow,
      textAlign: textAlign,
    );
  }
}

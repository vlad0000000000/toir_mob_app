import 'package:flutter/material.dart';

import '../design/app_constants.dart';

/// Общая карточка с вертикальной цветной полосой-индикатором слева.
///
/// Реализует единую геометрию, согласованную с остальными карточками
/// приложения:
/// - равномерная внешняя рамка `1px` по всему периметру (включая левый край
///   цветной полосы);
/// - стандартный внешний радиус скругления карточек (`AppConstants.radiusLG`,
///   `16px`, с возможностью переопределения, например `14px` для вложенных);
/// - прямая цветная полоса `4px` внутри рамки, аккуратно обрезанная по
///   внутреннему радиусу `borderRadius - borderWidth` (`15px`) без наезда
///   рамки на полосу и без субпиксельных зазоров на углах.
///
/// Использование внешнего слоя цвета рамки + `Padding(borderWidth)` +
/// `ClipRRect(innerRadius)` воспроизводит CSS-модель
/// `border: 1px solid ...; border-radius: 16px; overflow: hidden;`
/// одинаково ровно на всех плотностях экрана (Skia и Impeller).
class AccentBarCard extends StatelessWidget {
  static const double defaultBorderRadius = AppConstants.radiusLG;
  static const double defaultBorderWidth = 1.0;
  static const double defaultBarWidth = 4.0;

  /// Цвет вертикальной полосы слева. Если `null`, полоса скрыта.
  final Color? accentColor;

  /// Основное содержимое карточки (располагается справа от полосы).
  final Widget child;

  /// Обработчик нажатия на всю карточку. Если не задан, внутренний `Material`
  /// всё равно остаётся доступным для вложенных `InkWell` (например, строк
  /// аккордеона или `ExpansionTile`).
  final VoidCallback? onTap;

  /// Обработчик долгого нажатия на всю карточку.
  final VoidCallback? onLongPress;

  /// Внутренний отступ содержимого справа от цветной полосы.
  final EdgeInsetsGeometry? padding;

  /// Внешний отступ карточки.
  final EdgeInsetsGeometry? margin;

  /// Явный цвет фона карточки. Если не задан, выбирается по [muted] и теме:
  /// - обычное состояние: `surfaceContainerLowest` (`#FFFFFF`) в светлой теме,
  ///   `surfaceContainer` в тёмной;
  /// - приглушённое (`muted: true`): `surfaceContainerLow` (`#F5F2EE`).
  final Color? backgroundColor;

  /// Явный цвет внешней рамки. Если не задан, используется `outlineVariant`
  /// (`#E0E0E0` в светлой теме) — как у карточек незакрытых ремонтов.
  final Color? borderColor;

  /// Приглушённый вид карточки (например, прочитанное уведомление/объявление).
  final bool muted;

  /// Внешний радиус скругления карточки.
  final double borderRadius;

  /// Толщина равномерной внешней рамки со всех 4 сторон.
  final double borderWidth;

  /// Ширина вертикальной цветной полосы внутри рамки.
  final double barWidth;

  /// Растягивать содержимое на всю доступную ширину карточки.
  final bool expandWidth;

  const AccentBarCard({
    super.key,
    required this.accentColor,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.padding,
    this.margin,
    this.backgroundColor,
    this.borderColor,
    this.muted = false,
    this.borderRadius = defaultBorderRadius,
    this.borderWidth = defaultBorderWidth,
    this.barWidth = defaultBarWidth,
    this.expandWidth = true,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isLight = theme.brightness == Brightness.light;

    final resolvedBackground = backgroundColor ??
        (muted
            ? cs.surfaceContainerLow
            : (isLight ? cs.surfaceContainerLowest : cs.surfaceContainer));
    final resolvedBorder = borderColor ?? cs.outlineVariant;

    // Внутренний слой лежит поверх подложки цвета рамки: если фон или рамка
    // полупрозрачны (например, в тёмной теме), заранее смешиваем их с фоном
    // экрана, чтобы рамка никогда не просвечивала сквозь фон карточки.
    final effectiveBackground = resolvedBackground.a < 1.0
        ? Color.alphaBlend(resolvedBackground, cs.surface)
        : resolvedBackground;
    final effectiveBorder = resolvedBorder.a < 1.0
        ? Color.alphaBlend(resolvedBorder, cs.surface)
        : resolvedBorder;

    final hasBar = accentColor != null && barWidth > 0;
    final effectiveBorderWidth = borderWidth > 0 ? borderWidth : 0.0;
    final innerRadius = (borderRadius - effectiveBorderWidth)
        .clamp(0.0, double.infinity)
        .toDouble();

    Widget content = child;
    if (padding != null) {
      content = Padding(padding: padding!, child: content);
    }
    if (expandWidth) {
      content = SizedBox(width: double.infinity, child: content);
    }

    Widget inner = hasBar
        ? Stack(
            children: [
              Padding(
                padding: EdgeInsets.only(left: barWidth),
                child: content,
              ),
              Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                width: barWidth,
                child: IgnorePointer(
                  child: ColoredBox(color: accentColor!),
                ),
              ),
            ],
          )
        : content;

    if (onTap != null || onLongPress != null) {
      inner = InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: inner,
      );
    }

    final clippedSurface = ClipRRect(
      borderRadius: BorderRadius.circular(innerRadius),
      child: Material(
        color: effectiveBackground,
        surfaceTintColor: Colors.transparent,
        child: inner,
      ),
    );

    Widget card = effectiveBorderWidth > 0
        ? DecoratedBox(
            decoration: BoxDecoration(
              color: effectiveBorder,
              borderRadius: BorderRadius.circular(borderRadius),
            ),
            child: Padding(
              padding: EdgeInsets.all(effectiveBorderWidth),
              child: clippedSurface,
            ),
          )
        : clippedSurface;

    if (margin != null) {
      card = Padding(padding: margin!, child: card);
    }

    return card;
  }
}

import 'package:flutter/material.dart';

import '../design/app_constants.dart';
import '../widgets/app_svg_icon.dart';
import '../widgets/component_path_text.dart';

/// Секционная подпись на детальных экранах ошибок отправки:
/// прописными с разрядкой (`ПРИЧИНА ОТКАЗА`, `ВАШИ ДАННЫЕ`, `СЕЙЧАС НА СЕРВЕРЕ`).
class ConflictSectionLabel extends StatelessWidget {
  final String text;

  const ConflictSectionLabel(this.text, {super.key});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Text(
      text.toUpperCase(),
      style: TextStyle(
        fontSize: 11.5,
        color: cs.onSurfaceVariant,
        letterSpacing: 0.6,
        fontWeight: FontWeight.w600,
      ),
    );
  }
}

/// Плашка причины отказа: светло-красный фон (`errorContainer`), заголовок и
/// пояснение о дальнейших действиях.
class ConflictReasonBox extends StatelessWidget {
  final String title;
  final String? body;

  const ConflictReasonBox({
    super.key,
    required this.title,
    this.body,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isLight = Theme.of(context).brightness == Brightness.light;
    final reasonBg =
        isLight ? cs.errorContainer : cs.error.withValues(alpha: 0.16);
    final trimmedBody = body?.trim();

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: reasonBg,
        borderRadius: BorderRadius.circular(AppConstants.radiusMD),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(
              fontSize: 14.5,
              fontWeight: FontWeight.w600,
              height: 1.35,
              color: cs.error,
            ),
          ),
          if (trimmedBody != null && trimmedBody.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              trimmedBody,
              style: TextStyle(
                fontSize: 13,
                height: 1.45,
                color: cs.error,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Строка поля внутри карточки данных: тёмный полужирный заголовок +
/// содержимое (текст, путь компонента, фото или список ЗИП).
class ConflictDataRow extends StatelessWidget {
  final String label;
  final Widget child;
  final double spacing;

  const ConflictDataRow({
    super.key,
    required this.label,
    required this.child,
    this.spacing = 4,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 11),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w600,
              height: 1.3,
              color: cs.onSurface,
            ),
          ),
          SizedBox(height: spacing),
          child,
        ],
      ),
    );
  }
}

/// Стандартный текст значения внутри [ConflictDataRow].
class ConflictValueText extends StatelessWidget {
  final String text;
  final bool tabularFigures;

  const ConflictValueText(
    this.text, {
    super.key,
    this.tabularFigures = false,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Text(
      text,
      style: TextStyle(
        fontSize: 14,
        height: 1.42,
        fontWeight: FontWeight.w400,
        color: cs.onSurfaceVariant,
        fontFeatures:
            tabularFigures ? const [FontFeature.tabularFigures()] : null,
      ),
    );
  }
}

/// Карточка данных на детальном экране ошибки отправки:
/// опциональная шапка оборудования, список строк с делителями и опциональный
/// подвал с кнопкой «Скопировать данные».
class ConflictDataCard extends StatelessWidget {
  final String? equipmentName;
  final String? headerSubtitle;
  final List<Widget> rows;
  final String? copyLabel;
  final String? copiedLabel;
  final bool copied;
  final VoidCallback? onCopy;

  const ConflictDataCard({
    super.key,
    this.equipmentName,
    this.headerSubtitle,
    required this.rows,
    this.copyLabel,
    this.copiedLabel,
    this.copied = false,
    this.onCopy,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final hasHeader = equipmentName != null && equipmentName!.trim().isNotEmpty;

    return Material(
      color: cs.surfaceContainerLowest,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppConstants.radiusLG),
        side: BorderSide(color: cs.outlineVariant, width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (hasHeader)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              decoration: BoxDecoration(
                color: cs.surfaceContainerLow,
                border: Border(
                  bottom: BorderSide(color: cs.outlineVariant, width: 1),
                ),
              ),
              child: Row(
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: cs.surfaceContainerHigh,
                      borderRadius: BorderRadius.circular(AppConstants.radiusMD),
                    ),
                    child: Icon(
                      Icons.precision_manufacturing_outlined,
                      size: 24,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          equipmentName!,
                          style: TextStyle(
                            fontSize: 15.5,
                            fontWeight: FontWeight.w600,
                            height: 1.3,
                            color: cs.onSurface,
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        if (headerSubtitle != null &&
                            headerSubtitle!.trim().isNotEmpty) ...[
                          const SizedBox(height: 2),
                          ComponentPathText(
                            headerSubtitle!,
                            style: TextStyle(
                              fontSize: 12.5,
                              height: 1.3,
                              color: cs.onSurfaceVariant,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          if (rows.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < rows.length; i++) ...[
                    if (i > 0)
                      Divider(
                        height: 1,
                        thickness: 1,
                        color: cs.surfaceContainer,
                      ),
                    rows[i],
                  ],
                ],
              ),
            ),
          if (copyLabel != null && onCopy != null)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: BoxDecoration(
                color: cs.surface,
                border: Border(
                  top: BorderSide(color: cs.outlineVariant, width: 1),
                ),
              ),
              child: SizedBox(
                width: double.infinity,
                height: 44,
                child: OutlinedButton.icon(
                  onPressed: onCopy,
                  style: OutlinedButton.styleFrom(
                    backgroundColor: copied
                        ? cs.primaryContainer
                        : cs.surfaceContainerLowest,
                    foregroundColor:
                        copied ? cs.onPrimaryContainer : cs.onSurface,
                    iconColor: copied ? cs.onPrimaryContainer : cs.onSurface,
                    side: BorderSide(
                      color: copied ? cs.primary : cs.outline,
                      width: 1,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppConstants.radiusMD),
                    ),
                    textStyle: TextStyle(
                      fontSize: 14,
                      fontWeight: copied ? FontWeight.w600 : FontWeight.w500,
                    ),
                  ),
                  icon: Icon(
                    copied ? Icons.check_rounded : Icons.content_copy_rounded,
                    size: 18,
                  ),
                  label: Text(
                    copied ? (copiedLabel ?? 'Скопировано') : copyLabel!,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Миниатюра фотографии со статусом загрузки (`Загружено` / `Не загружено`)
/// и цветной 2px-рамкой — как на макете `detail-scan-photo-limit`.
class ConflictPhotoStatusTile extends StatelessWidget {
  final Widget image;
  final bool hasError;
  final String? statusLabel;
  final VoidCallback? onTap;

  const ConflictPhotoStatusTile({
    super.key,
    required this.image,
    this.hasError = false,
    this.statusLabel,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final borderColor = statusLabel == null
        ? cs.outlineVariant
        : (hasError ? cs.error : cs.primary);
    final borderWidth = statusLabel == null ? 1.0 : 2.0;

    return GestureDetector(
      onTap: onTap,
      child: SizedBox(
        width: 78,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 74,
              height: 74,
              padding: const EdgeInsets.all(2),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(AppConstants.radiusMD),
                border: Border.all(color: borderColor, width: borderWidth),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(AppConstants.radiusSM),
                child: image,
              ),
            ),
            if (statusLabel != null) ...[
              const SizedBox(height: 4),
              Text(
                statusLabel!,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  height: 1.2,
                  fontWeight: FontWeight.w500,
                  color: hasError ? cs.error : cs.onPrimaryContainer,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Строка фактического расхода ЗИП в карточке ремонта с подсветкой нехватки —
/// как на макете `detail-repair-shortage`.
class ConflictSparePartTile extends StatelessWidget {
  final String name;
  final String quantityLabel;
  final String? shortageHint;

  const ConflictSparePartTile({
    super.key,
    required this.name,
    required this.quantityLabel,
    this.shortageHint,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isShortage = shortageHint != null && shortageHint!.isNotEmpty;
    final isLight = Theme.of(context).brightness == Brightness.light;
    final pillErrorBg =
        isLight ? cs.errorContainer : cs.error.withValues(alpha: 0.16);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: cs.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(AppConstants.radiusMD),
        border: Border.all(
          color: isShortage ? cs.error : cs.outlineVariant,
          width: 1,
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
            child: Icon(
              Icons.inventory_2_outlined,
              size: 20,
              color: cs.onSurfaceVariant,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  name,
                  style: TextStyle(
                    fontSize: 14,
                    height: 1.3,
                    color: cs.onSurface,
                  ),
                ),
                if (isShortage) ...[
                  const SizedBox(height: 2),
                  Text(
                    shortageHint!,
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.3,
                      fontWeight: FontWeight.w500,
                      color: cs.error,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 10),
          Container(
            constraints: const BoxConstraints(minWidth: 54, minHeight: 36),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: isShortage ? pillErrorBg : cs.surfaceContainerLow,
              borderRadius: BorderRadius.circular(AppConstants.radiusFull),
              border: Border.all(
                color: isShortage ? cs.error : cs.outlineVariant,
                width: 1,
              ),
            ),
            child: Text(
              quantityLabel,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                color: isShortage ? cs.error : cs.onSurfaceVariant,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Нижняя панель действий на детальных экранах ошибок отправки.
class ConflictBottomBar extends StatelessWidget {
  final List<Widget> children;

  const ConflictBottomBar({super.key, required this.children});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return SafeArea(
      child: Container(
        padding: const EdgeInsets.fromLTRB(
          AppConstants.spacingMD,
          12,
          AppConstants.spacingMD,
          16,
        ),
        decoration: BoxDecoration(
          color: cs.surface,
          border: Border(
            top: BorderSide(color: cs.outlineVariant, width: 1),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < children.length; i++) ...[
              if (i > 0) const SizedBox(height: AppConstants.spacingSM),
              children[i],
            ],
          ],
        ),
      ),
    );
  }
}

/// Основная зелёная кнопка действия (высота 52, радиус 12).
class ConflictPrimaryButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final String? iconAsset;
  final VoidCallback? onPressed;
  final bool loading;

  const ConflictPrimaryButton({
    super.key,
    required this.label,
    required this.icon,
    this.iconAsset,
    required this.onPressed,
    this.loading = false,
  });

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(
        minHeight: 52,
        minWidth: double.infinity,
      ),
      child: ElevatedButton.icon(
        onPressed: onPressed,
        icon: loading
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : (iconAsset != null
                ? AppSvgIcon(iconAsset!, size: 19)
                : Icon(icon, size: 20)),
        label: Text(label),
      ),
    );
  }
}

/// Вторичная белая кнопка с обводкой (высота 48, радиус 12) — например
/// «Отменить мою правку» на экране конфликта ремонта.
class ConflictOutlineButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final String? iconAsset;
  final VoidCallback? onPressed;
  final bool loading;

  const ConflictOutlineButton({
    super.key,
    required this.label,
    required this.icon,
    this.iconAsset,
    required this.onPressed,
    this.loading = false,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ConstrainedBox(
      constraints: const BoxConstraints(
        minHeight: AppConstants.buttonHeight,
        minWidth: double.infinity,
      ),
      child: OutlinedButton.icon(
        onPressed: onPressed,
        style: OutlinedButton.styleFrom(
          backgroundColor: cs.surfaceContainerLowest,
          foregroundColor: cs.onSurface,
          iconColor: cs.onSurface,
          side: BorderSide(color: cs.outline, width: 1),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppConstants.radiusMD),
          ),
          textStyle: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w600,
          ),
        ),
        icon: loading
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : (iconAsset != null
                ? AppSvgIcon(iconAsset!, size: 19)
                : Icon(icon, size: 20)),
        label: Text(label),
      ),
    );
  }
}

/// Красная кнопка удаления (высота 48, радиус 12).
class ConflictDangerButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final String? iconAsset;
  final VoidCallback? onPressed;
  final bool loading;

  const ConflictDangerButton({
    super.key,
    required this.label,
    this.icon = Icons.delete_outline_rounded,
    this.iconAsset,
    required this.onPressed,
    this.loading = false,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ConstrainedBox(
      constraints: const BoxConstraints(
        minHeight: AppConstants.buttonHeight,
        minWidth: double.infinity,
      ),
      child: ElevatedButton.icon(
        style: ElevatedButton.styleFrom(
          backgroundColor: cs.error,
          foregroundColor: cs.onError,
        ),
        onPressed: onPressed,
        icon: loading
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : (iconAsset != null
                ? AppSvgIcon(iconAsset!, size: 19)
                : Icon(icon, size: 20)),
        label: Text(label),
      ),
    );
  }
}

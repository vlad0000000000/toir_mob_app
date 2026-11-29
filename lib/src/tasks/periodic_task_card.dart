import 'package:flutter/material.dart';
import '../../src/model/periodic_task_models.dart';
import '../../src/model/spare_part_usage.dart';
import '../../src/model/task.dart';
import '../../src/model/task_access.dart';
import '../../strings.dart';
import '../design/app_constants.dart';
import '../design/app_theme.dart';
import '../widgets/app_bottom_sheet.dart';
import '../widgets/spare_part_consumption.dart';
import 'task_deadline.dart';

/// Карточка периодической задачи (узел, описание, норма расхода, фото) — общая
/// для списка задач оборудования и для списка задач ППР.
///
/// [usage] — блок расхода ЗИП из осмотра, а не из самой периодической задачи:
/// план приходит в `spare_part_usage` вместе с осмотром и уже разобран в
/// `Task`. Берём его оттуда, а не тащим норму в [PeriodicTask], — иначе
/// пришлось бы менять её Hive-адаптер и хранить одно и то же дважды.
/// `null` или пустой план — раздела нормы в карточке нет.
///
/// [rework] — доступ задачи, возвращённой на доработку (`TaskAccess.returned`):
/// причина возврата и кто вернул показываются блоком сразу под заголовком.
/// В списке задач их больше нет — там задача и так в группе «На доработку»,
/// а длинная причина раздувала строку.
///
/// [task] — выданный экземпляр: срок есть у него, а не у шаблона [pt]. Строка
/// «Срок» стоит сразу под названием (замечание 14, 09.11.2026); в списке её
/// больше нет, см. `TaskDeadlineLine`.
void showPeriodicTaskCard(
  BuildContext context,
  PeriodicTask pt, {
  SparePartUsage? usage,
  TaskAccess? rework,
  Task? task,
}) {
  final tt = Theme.of(context).textTheme;
  final now = DateTime.now();
  final deadline = task == null ? null : taskDeadlineValue(task, now);
  final overdue = task?.isOverdueAt(now) ?? false;
  // Приоритет — у замороженного снимка выданного осмотра (`task.targetPath`):
  // если на момент выдачи было «Всё оборудование», узел не показываем даже
  // при наличии старого `pt.node`. Без `task` откатываемся на `pt.node`.
  final nodeLabel = task != null
      ? task.nodeLabel
      : (pt.node?.trim().isNotEmpty == true ? pt.node!.trim() : null);
  showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    // Высота — по содержимому: раньше лист всегда открывался на 60% экрана, и
    // у короткой задачи снизу оставалась пустота. Длинное — описание, норма,
    // фото — упирается в 90% экрана и прокручивается.
    builder: (context) => ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.9,
      ),
      child: SingleChildScrollView(
        // Снизу — ещё и системная полоса жестов, чтобы «Закрыть» не уходила
        // под неё, когда лист стоит вплотную к краю экрана.
        padding: EdgeInsets.fromLTRB(
          AppConstants.spacingMD,
          0,
          AppConstants.spacingMD,
          AppConstants.spacingMD + MediaQuery.viewPaddingOf(context).bottom,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              pt.title,
              style: tt.titleLarge?.copyWith(fontWeight: FontWeight.w700),
            ),
            if (deadline != null) ...[
              const SizedBox(height: 8),
              _buildDetailRow(
                context,
                TaskDeadlineStrings.cardLabel,
                deadline,
                // Просроченный — красным и жирным, как было в списке.
                valueStyle: overdue
                    ? tt.bodyMedium?.copyWith(
                        color: Theme.of(context).colorScheme.error,
                        fontWeight: FontWeight.w600,
                      )
                    : null,
              ),
            ],
            if (rework != null && rework.returned) ...[
              const SizedBox(height: AppConstants.spacingMD),
              _ReworkBlock(access: rework),
            ],
            if (nodeLabel != null) ...[
              const SizedBox(height: 8),
              _buildDetailRow(context, 'Компонент:', nodeLabel),
            ],
            if (pt.description != null && pt.description!.isNotEmpty) ...[
              const SizedBox(height: 8),
              _buildDetailRow(context, 'Описание:', pt.description!),
            ],
            const SizedBox(height: 8),
            // Норма расхода — до фото: это такая же текстовая справка о задаче,
            // как узел и описание, и читают её чаще, чем смотрят снимки.
            if (usage != null && usage.hasPlan) ...[
              const SizedBox(height: 12),
              _buildSectionLabel(context, 'НОРМА РАСХОДА ЗИП'),
              const SizedBox(height: 8),
              for (final item in usage.planned) _buildNormRow(context, item),
            ],
            if (pt.photos.isNotEmpty) ...[
              const SizedBox(height: 12),
              _buildSectionLabel(context, 'ФОТО'),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: pt.photos
                    .map(
                      (photo) => InkWell(
                        onTap: () {
                          showAppModalSheet(
                            context,
                            isDismissible: true,
                            enableDrag: true,
                            child: SafeArea(
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: AppConstants.spacingMD,
                                  vertical: AppConstants.spacingSM,
                                ),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Expanded(
                                      child: ClipRRect(
                                        borderRadius: BorderRadius.circular(
                                            AppConstants.radiusMD),
                                        child: Image.network(
                                          photo.url,
                                          fit: BoxFit.contain,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(
                                        height: AppConstants.spacingSM),
                                    SizedBox(
                                      width: double.infinity,
                                      height: 48,
                                      child: FilledButton.tonal(
                                        onPressed: () =>
                                            Navigator.of(context).pop(),
                                        child: const Text('Закрыть'),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                        child: ClipRRect(
                          borderRadius:
                              BorderRadius.circular(AppConstants.radiusSM),
                          child: SizedBox(
                            width: 64,
                            height: 64,
                            child: Image.network(
                              photo.url,
                              fit: BoxFit.cover,
                            ),
                          ),
                        ),
                      ),
                    )
                    .toList(),
              ),
            ],
            const SizedBox(height: AppConstants.spacingLG),
            SizedBox(
              width: double.infinity,
              height: 48,
              child: FilledButton.tonal(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Закрыть'),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

/// Блок «Возвращено на доработку»: причина и кто вернул. Оранжевый, как
/// группа «На доработку» в списке, — чтобы с первого взгляда было видно, что
/// это не описание задачи, а замечание проверяющего.
class _ReworkBlock extends StatelessWidget {
  final TaskAccess access;

  const _ReworkBlock({required this.access});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final comment = access.returnComment?.trim() ?? '';
    final returnedBy = access.returnedBy?.trim() ?? '';
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppConstants.spacingMD),
      decoration: BoxDecoration(
        color: cs.warning.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(AppConstants.radiusMD),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Без значка, во всю ширину — как у всех плашек-подсказок; при
          // крупном шрифте заголовок переносится.
          Text(
            ReworkStrings.sectionTitle,
            style: tt.labelLarge?.copyWith(
              color: cs.warning,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: AppConstants.spacingSM),
          Text(
            ReworkStrings.reasonLabel.toUpperCase(),
            style: tt.labelSmall?.copyWith(
              color: cs.onSurfaceVariant,
              letterSpacing: 0.4,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            comment.isEmpty ? ReworkStrings.reasonEmpty : comment,
            style: tt.bodyMedium?.copyWith(
              color: comment.isEmpty ? cs.onSurfaceVariant : cs.onSurface,
            ),
          ),
          if (returnedBy.isNotEmpty) ...[
            const SizedBox(height: AppConstants.spacingSM),
            Text(
              ReworkStrings.returnedBy(returnedBy),
              style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
            ),
          ],
        ],
      ),
    );
  }
}

/// Подпись раздела карточки — «НОРМА РАСХОДА ЗИП», «ФОТО».
Widget _buildSectionLabel(BuildContext context, String text) {
  final tt = Theme.of(context).textTheme;
  return Text(
    text,
    style: tt.labelSmall?.copyWith(
      color: Theme.of(context).colorScheme.onSurfaceVariant,
      letterSpacing: 0.6,
      fontWeight: FontWeight.w600,
    ),
  );
}

/// Строка нормы: «Болт 6347-59 × 3». По левому краю, вровень с описанием и
/// узлом — карточка вся набрана без отступов и маркеров.
///
/// Знак «×» — уже принятый в приложении разделитель для состава нормы, тот же
/// что в `ConsumptionNorm.compositionSummary`. Единицу измерения не
/// показываем: в составе плана сервер её не присылает, в админке её тоже нет,
/// а тянуть ради неё каталог ЗИП на экран задач слишком дорого.
Widget _buildNormRow(BuildContext context, SparePartUsageItem item) {
  final tt = Theme.of(context).textTheme;
  final quantity = formatConsumptionQuantity(item.quantity);
  return Padding(
    padding: const EdgeInsets.only(bottom: AppConstants.spacingXS),
    child: Text(
      '${item.sparePartName} × $quantity',
      style: tt.bodyMedium,
    ),
  );
}

Widget _buildDetailRow(
  BuildContext context,
  String label,
  String value, {
  TextStyle? valueStyle,
}) {
  final cs = Theme.of(context).colorScheme;
  final tt = Theme.of(context).textTheme;
  return Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label.replaceAll(':', '').toUpperCase(),
          style: tt.labelSmall?.copyWith(
            color: cs.onSurfaceVariant,
            letterSpacing: 0.4,
          ),
        ),
        const SizedBox(height: 2),
        Text(value, style: valueStyle ?? tt.bodyMedium),
      ],
    ),
  );
}

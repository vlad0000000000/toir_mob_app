import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../global_state.dart';
import '../../strings.dart';
import '../data/problem_report_photos.dart';
import '../design/app_constants.dart';
import '../model/periodic_task_request.dart';
import '../repairs/repair_delete_dialog.dart';
import '../widgets/component_path_text.dart';
import 'scan_error_messages.dart';

/// Лист разбора отклонённых заявок «Проблема» — по полосе на главной.
///
/// Тот же вид, что у листа отклонённой наработки: запись с оборудованием,
/// комментарием и причиной отказа, действия «Повторить» и «Удалить». Осмотр
/// «Другое» по этим заявкам уже на сервере — не создана только задача для
/// администратора, поэтому удаление не теряет ни комментария, ни фото.
///
/// Перерисовывается по счётчику: фоновый проход может снова отклонить
/// повторённую заявку, пока лист открыт.
class RejectedProblemReportsSheet extends StatefulWidget {
  const RejectedProblemReportsSheet({super.key});

  @override
  State<RejectedProblemReportsSheet> createState() =>
      _RejectedProblemReportsSheetState();
}

class _RejectedProblemReportsSheetState
    extends State<RejectedProblemReportsSheet> {
  final Set<String> _busyKeys = {};

  /// Название оборудования по локальному кэшу: в заявке лежит только uuid.
  static String _equipmentName(String uuid) {
    for (final record in GlobalState.dataProvider.inventoryRecords) {
      if (record.uuid == uuid) return record.name;
    }
    return ProblemReportStrings.unknownEquipment;
  }

  void _closeIfEmpty() {
    if (GlobalState.dataProvider.rejectedProblemReports.isNotEmpty) return;
    if (Navigator.of(context).canPop()) Navigator.of(context).pop();
  }

  Future<void> _retry(PeriodicTaskRequest task) async {
    final key = task.key();
    if (!_busyKeys.add(key)) return;
    setState(() {});
    try {
      // Отправку не ждём: лист закрывается сразу, а `retryRejectedProblemReport`
      // сбрасывает окно недоступности и будит фоновый цикл отправки.
      await GlobalState.dataProvider.retryRejectedProblemReport(key);
      if (mounted) _closeIfEmpty();
    } finally {
      _busyKeys.remove(key);
      if (mounted) setState(() {});
    }
  }

  /// Отказ по компоненту — заявку создаём на всё оборудование (решение
  /// 02.12.2026, вариант А); повтор как есть сервер не принял бы.
  Future<void> _recreateWithoutComponent(PeriodicTaskRequest task) async {
    final key = task.key();
    if (!_busyKeys.add(key)) return;
    setState(() {});
    try {
      await GlobalState.dataProvider
          .recreateProblemReportWithoutComponent(key);
      if (mounted) _closeIfEmpty();
    } finally {
      _busyKeys.remove(key);
      if (mounted) setState(() {});
    }
  }

  Future<void> _copy(PeriodicTaskRequest task) async {
    final equipment = _equipmentName(task.equipmentUuid);
    final description = (task.description ?? '').trim();
    final component = (task.componentPath ?? '').trim();
    final text = [
      equipment,
      if (component.isNotEmpty)
        '${InspectionComponentStrings.title}: $component',
      '${ScanConflictStrings.commentLabel}: '
          '${description.isEmpty ? ProblemReportStrings.noComment : description}',
      'Причина отказа: ${problemReportStoredReason(task.rejectedReason)}',
    ].join('\n');
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      const SnackBar(content: Text(ProblemReportStrings.copiedSnack)),
    );
  }

  Future<void> _delete(PeriodicTaskRequest task) async {
    final key = task.key();
    if (_busyKeys.contains(key)) return;
    final fresh = GlobalState.dataProvider.periodicTaskBox.get(key) ?? task;
    final equipment = _equipmentName(fresh.equipmentUuid);
    final confirmed = await confirmRepairDelete(
      context,
      title: ProblemReportStrings.deleteTitle,
      body: fresh.linkedScanDelivered
          ? ProblemReportStrings.deleteBody(equipment)
          : ProblemReportStrings.deleteBodyUnconfirmed(equipment),
      note: RepairStrings.deleteIrreversible,
    );
    if (!confirmed || !mounted) return;
    if (!_busyKeys.add(key)) return;
    setState(() {});
    try {
      await GlobalState.dataProvider.deleteRejectedProblemReport(fresh.key());
      if (mounted) _closeIfEmpty();
    } finally {
      _busyKeys.remove(key);
      if (mounted) setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return ValueListenableBuilder<int>(
      valueListenable: GlobalState.dataProvider.rejectedProblemReportsRevision,
      builder: (context, _, __) {
        final items = GlobalState.dataProvider.rejectedProblemReports;
        final allScansDelivered =
            items.isNotEmpty && items.every((item) => item.linkedScanDelivered);
        // Прокрутка — здесь, а не у вызывающего: `Modal` отдаёт листу
        // `Expanded` фиксированной высоты (90% экрана) без прокрутки и
        // отступов. На 320×568 не помещалась уже одна заявка, на 480×1000 —
        // четыре: нижние кнопки уходили за край.
        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(
            AppConstants.spacingMD,
            0,
            AppConstants.spacingMD,
            AppConstants.spacingMD,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                allScansDelivered
                    ? ProblemReportStrings.sheetHint
                    : ProblemReportStrings.sheetHintUnconfirmed,
                style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
              ),
              const SizedBox(height: AppConstants.spacingMD),
              // Заявок единицы: список строится целиком, без itemBuilder.
              for (final task in items)
                Container(
                  margin: const EdgeInsets.only(bottom: AppConstants.spacingSM),
                  padding: const EdgeInsets.all(AppConstants.spacingMD),
                  decoration: BoxDecoration(
                    color: cs.surfaceContainerLowest,
                    borderRadius: BorderRadius.circular(AppConstants.radiusMD),
                    border: Border.all(color: cs.outlineVariant, width: 0.5),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _equipmentName(task.equipmentUuid),
                        style: tt.titleSmall,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        (task.description ?? '').trim().isEmpty
                            ? ProblemReportStrings.noComment
                            : task.description!.trim(),
                        style:
                            tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                      ),
                      // Компонент заявки (бэкенд `c5d685d`) — по нему и отказ.
                      if ((task.componentPath ?? '').trim().isNotEmpty) ...[
                        const SizedBox(height: 2),
                        ComponentPathText(
                          task.componentPath!.trim(),
                          style: tt.bodySmall
                              ?.copyWith(color: cs.onSurfaceVariant),
                        ),
                      ],
                      const SizedBox(height: AppConstants.spacingSM),
                      Text(
                        problemReportStoredReason(task.rejectedReason),
                        style: tt.bodySmall?.copyWith(color: cs.error),
                      ),
                      const SizedBox(height: AppConstants.spacingSM),
                      if ((task.componentUuid != null &&
                              isComponentRefusalReason(task.rejectedReason)) ||
                          (task.description ?? '').length <= 500) ...[
                        SizedBox(
                          width: double.infinity,
                          child: task.componentUuid != null &&
                                  isComponentRefusalReason(task.rejectedReason)
                              ? OutlinedButton(
                                  onPressed: _busyKeys.contains(task.key())
                                      ? null
                                      : () => _recreateWithoutComponent(task),
                                  child: const Text(
                                    InspectionComponentStrings
                                        .createWithoutComponent,
                                  ),
                                )
                              : OutlinedButton(
                                  onPressed: _busyKeys.contains(task.key())
                                      ? null
                                      : () => _retry(task),
                                  child:
                                      const Text(ProblemReportStrings.retry),
                                ),
                        ),
                        const SizedBox(height: AppConstants.spacingXS),
                      ],
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: _busyKeys.contains(task.key())
                                  ? null
                                  : () => _copy(task),
                              icon: const Icon(
                                Icons.content_copy_rounded,
                                size: 16,
                              ),
                              label: const Text(ProblemReportStrings.copy),
                            ),
                          ),
                          const SizedBox(width: AppConstants.spacingSM),
                          Expanded(
                            child: TextButton(
                              onPressed: _busyKeys.contains(task.key())
                                  ? null
                                  : () => _delete(task),
                              style: TextButton.styleFrom(
                                foregroundColor: cs.error,
                              ),
                              child: const Text(ProblemReportStrings.delete),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: AppConstants.spacingSM),
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text(ProblemReportStrings.close),
              ),
            ],
          ),
        );
      },
    );
  }
}

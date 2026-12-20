import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../global_state.dart';
import '../../strings.dart';
import '../data/data_provider.dart';
import '../data/problem_report_photos.dart';
import '../design/app_constants.dart';
import '../model/periodic_task_request.dart';
import '../repairs/repair_delete_dialog.dart';
import '../utils/company_time.dart';
import '../widgets/component_path_text.dart';
import 'conflict_detail_widgets.dart';
import 'scan_error_messages.dart';

/// Детальный экран ошибки отправки заявки о проблеме («Заявка не отправлена»).
///
/// Открывается по тапу на карточку во вкладке «Заявки» экрана
/// «Ошибки отправки». Реализует единый шаблон: причина отказа, карточка
/// «Ваши данные» (компонент, описание, фото, кнопка копирования) и нижняя
/// панель действий («Создать на всё оборудование» / «Повторить отправку» и
/// «Удалить заявку»).
class ProblemReportConflictScreen extends StatefulWidget {
  final PeriodicTaskRequest task;

  const ProblemReportConflictScreen({super.key, required this.task});

  @override
  State<ProblemReportConflictScreen> createState() =>
      _ProblemReportConflictScreenState();
}

class _ProblemReportConflictScreenState
    extends State<ProblemReportConflictScreen> {
  bool _busy = false;
  bool _deleting = false;
  bool _copied = false;
  Timer? _copiedTimer;
  List<String>? _cachedRawPhotos;
  List<Uint8List> _cachedPhotos = const [];

  @override
  void initState() {
    super.initState();
    final dp = GlobalState.dataProvider;
    dp.rejectedProblemReportsRevision.addListener(_onQueueChanged);
    dp.inventoryRevision.addListener(_onQueueChanged);
  }

  @override
  void dispose() {
    final dp = GlobalState.dataProvider;
    dp.rejectedProblemReportsRevision.removeListener(_onQueueChanged);
    dp.inventoryRevision.removeListener(_onQueueChanged);
    _copiedTimer?.cancel();
    super.dispose();
  }

  void _onQueueChanged() {
    if (mounted) setState(() {});
  }

  List<Uint8List> _photosOf(PeriodicTaskRequest task) {
    final raw = task.photos;
    if (!listEquals(_cachedRawPhotos, raw)) {
      _cachedRawPhotos = raw == null ? null : List<String>.from(raw);
      _cachedPhotos = _decodePhotos(raw);
    }
    return _cachedPhotos;
  }

  PeriodicTaskRequest get _currentTask =>
      GlobalState.dataProvider.periodicTaskBox.get(widget.task.key()) ??
      widget.task;

  static List<Uint8List> _decodePhotos(List<String>? raw) => [
        for (final item in raw ?? const <String>[])
          if (_decodePhoto(item) case final bytes?) bytes,
      ];

  static Uint8List? _decodePhoto(String raw) {
    try {
      return base64Decode(raw.contains(',') ? raw.split(',').last : raw);
    } catch (_) {
      return null;
    }
  }

  String _equipmentName(PeriodicTaskRequest task) {
    if (task.equipmentUuid.isNotEmpty) {
      for (final record in GlobalState.dataProvider.inventoryRecords) {
        if (record.uuid == task.equipmentUuid) return record.name;
      }
      final removed = GlobalState.dataProvider
          .removedTaskEquipmentByUuid(task.equipmentUuid);
      if (removed != null && removed.name.isNotEmpty) return removed.name;
    }
    return ProblemReportStrings.unknownEquipment;
  }

  String? _formattedTimestamp(PeriodicTaskRequest task) {
    final raw = task.nextDueAt.trim();
    if (raw.isEmpty) return null;
    final parsed = DateTime.tryParse(raw);
    if (parsed == null) return null;
    return DateFormat('dd.MM · HH:mm').format(CompanyTime.of(parsed));
  }

  ({String title, String body}) _reasonCopy(
    PeriodicTaskRequest task, {
    required bool photosOnlyFailure,
    required bool finalPhotoFailure,
    required bool tooLong,
    required bool canRecreateWithoutComponent,
  }) {
    final stored = problemReportStoredReason(task.rejectedReason);
    if (photosOnlyFailure) {
      return (
        title: stored,
        body: finalPhotoFailure
            ? ProblemReportStrings.photoRejectedFinalHint
            : ProblemReportStrings.photoRejectedHint,
      );
    }
    if (tooLong) {
      return (
        title: RejectedQueueStrings.requestTooLongTitle,
        body: RejectedQueueStrings.requestTooLongHint,
      );
    }
    if (canRecreateWithoutComponent) {
      return (
        title: stored,
        body: RejectedQueueStrings.requestComponentHint,
      );
    }
    final body = task.linkedScanDelivered
        ? ProblemReportStrings.sheetHint
        : RejectedQueueStrings.requestRetryHint;
    return (title: stored, body: body);
  }

  void _showSnack(String message, {bool isError = false}) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    messenger.clearSnackBars();
    messenger.showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 3),
        backgroundColor: isError ? cs.error : null,
        content: Text(
          message,
          style: isError ? tt.bodyMedium?.copyWith(color: cs.onError) : null,
        ),
      ),
    );
  }

  Future<void> _copyData(
    PeriodicTaskRequest task,
    String equipmentName,
  ) async {
    final description = (task.description ?? '').trim();
    final component = (task.componentPath ?? '').trim();
    final text = [
      equipmentName,
      if (component.isNotEmpty) '${InspectionComponentStrings.title}: $component',
      '${RejectedQueueStrings.requestDescriptionLabel}: '
          '${description.isEmpty ? ProblemReportStrings.noComment : description}',
      'Причина отказа: ${problemReportStoredReason(task.rejectedReason)}',
    ].join('\n');
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    _copiedTimer?.cancel();
    setState(() => _copied = true);
    _copiedTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
    _showSnack(ProblemReportStrings.copiedSnack);
  }

  void _handleOutcome(String key, QueueRetryOutcome outcome) {
    switch (outcome) {
      case QueueRetryOutcome.delivered:
        _showSnack(ProblemReportStrings.sentSuccess);
        Navigator.of(context).pop();
        return;
      case QueueRetryOutcome.deferred:
        _showSnack(ProblemReportStrings.deferredOffline);
        Navigator.of(context).pop();
        return;
      case QueueRetryOutcome.rejected:
        final fresh = GlobalState.dataProvider.periodicTaskBox.get(key);
        _showSnack(
          problemReportStoredReason(fresh?.rejectedReason),
          isError: true,
        );
        return;
      case QueueRetryOutcome.authExpired:
        Navigator.of(context).pop();
        return;
      case QueueRetryOutcome.unchanged:
        final fresh = GlobalState.dataProvider.periodicTaskBox.get(key);
        if (fresh == null || !fresh.isRejected) {
          Navigator.of(context).pop();
        }
        return;
    }
  }

  Future<void> _retry() async {
    if (_busy) return;
    final key = widget.task.key();
    setState(() {
      _busy = true;
      _deleting = false;
    });
    try {
      final outcome =
          await GlobalState.dataProvider.retryRejectedProblemReportNow(key);
      if (!mounted) return;
      _handleOutcome(key, outcome);
    } catch (_) {
      if (mounted) {
        _showSnack(ProblemReportStrings.retryFailed, isError: true);
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _deleting = false;
        });
      }
    }
  }

  Future<void> _recreateWithoutComponent() async {
    if (_busy) return;
    final key = widget.task.key();
    setState(() {
      _busy = true;
      _deleting = false;
    });
    try {
      final outcome = await GlobalState.dataProvider
          .recreateProblemReportWithoutComponentNow(key);
      if (!mounted) return;
      _handleOutcome(key, outcome);
    } catch (_) {
      if (mounted) {
        _showSnack(ProblemReportStrings.retryFailed, isError: true);
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _deleting = false;
        });
      }
    }
  }

  Future<void> _delete() async {
    if (_busy) return;
    final fresh = _currentTask;
    final equipment = _equipmentName(fresh);
    final photosOnlyFailure = (fresh.serverUuid ?? '').isNotEmpty;
    final confirmed = await confirmRepairDelete(
      context,
      title: photosOnlyFailure
          ? ProblemReportStrings.deletePhotosOnlyTitle
          : ProblemReportStrings.deleteTitle,
      body: photosOnlyFailure
          ? ProblemReportStrings.deletePhotosOnlyBody(equipment)
          : fresh.linkedScanDelivered
              ? ProblemReportStrings.deleteBody(equipment)
              : ProblemReportStrings.deleteBodyUnconfirmed(equipment),
      note: RepairStrings.deleteIrreversible,
    );
    if (!confirmed || !mounted) return;
    setState(() {
      _busy = true;
      _deleting = true;
    });
    try {
      await GlobalState.dataProvider.deleteRejectedProblemReport(fresh.key());
      if (!mounted) return;
      Navigator.of(context).pop();
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _deleting = false;
        });
        _showSnack(ProblemReportStrings.deleteFailed, isError: true);
      }
    }
  }

  void _showPhoto(Uint8List bytes) {
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.black,
        insetPadding: const EdgeInsets.all(AppConstants.spacingMD),
        child: Stack(
          alignment: Alignment.topRight,
          children: [
            InteractiveViewer(
              child: Image.memory(
                bytes,
                fit: BoxFit.contain,
                errorBuilder: (_, __, ___) => const Center(
                  child: Icon(
                    Icons.broken_image_outlined,
                    color: Colors.white54,
                    size: 48,
                  ),
                ),
              ),
            ),
            IconButton(
              onPressed: () => Navigator.of(ctx).pop(),
              icon: const Icon(Icons.close_rounded, color: Colors.white),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final task = _currentTask;
    final equipmentName = _equipmentName(task);
    final timestamp = _formattedTimestamp(task);
    final headerSub = timestamp == null
        ? null
        : '${RejectedQueueStrings.requestDatePrefix} $timestamp';
    final component = (task.componentPath ?? '').trim();
    final description = (task.description ?? '').trim();
    final photosOnlyFailure = (task.serverUuid ?? '').isNotEmpty;
    final finalPhotoFailure = photosOnlyFailure &&
        isFinalProblemPhotoRejectionReason(task.rejectedReason);
    final tooLong = !photosOnlyFailure && (task.description ?? '').length > 500;
    final canRecreateWithoutComponent = !photosOnlyFailure &&
        !tooLong &&
        task.componentUuid != null &&
        isComponentRefusalReason(task.rejectedReason);
    final reasonCopy = _reasonCopy(
      task,
      photosOnlyFailure: photosOnlyFailure,
      finalPhotoFailure: finalPhotoFailure,
      tooLong: tooLong,
      canRecreateWithoutComponent: canRecreateWithoutComponent,
    );

    final photos = _photosOf(task);
    final rows = <Widget>[
      if (component.isNotEmpty)
        ConflictDataRow(
          label: InspectionComponentStrings.title,
          child: ComponentPathText(
            component,
            style: TextStyle(
              fontSize: 14,
              height: 1.42,
              fontWeight: FontWeight.w400,
              color: cs.onSurfaceVariant,
            ),
          ),
        ),
      ConflictDataRow(
        label: RejectedQueueStrings.requestDescriptionLabel,
        child: ConflictValueText(
          description.isEmpty ? ProblemReportStrings.noComment : description,
        ),
      ),
      if (photos.isNotEmpty)
        ConflictDataRow(
          label: ScanConflictStrings.photosLabel,
          spacing: 6,
          child: Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                for (final bytes in photos)
                  ConflictPhotoStatusTile(
                    hasError: photosOnlyFailure,
                    statusLabel: photosOnlyFailure
                        ? RejectedQueueStrings.repairPhotoFailed
                        : null,
                    image: Image.memory(
                      bytes,
                      fit: BoxFit.cover,
                      cacheWidth: 222,
                      gaplessPlayback: true,
                      errorBuilder: (_, __, ___) => Container(
                        color: cs.surfaceContainerHigh,
                        alignment: Alignment.center,
                        child: Icon(
                          Icons.broken_image_outlined,
                          size: 24,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ),
                    onTap: () => _showPhoto(bytes),
                  ),
              ],
            ),
          ),
        ),
    ];

    return Scaffold(
      appBar: AppBar(
        leading: const BackButton(),
        title: Text(
          photosOnlyFailure
              ? ProblemReportStrings.photoRejectedTitle
              : RejectedQueueStrings.requestDetailTitle,
        ),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Divider(
            height: 1,
            thickness: 1,
            color: cs.outlineVariant,
          ),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(
          AppConstants.spacingMD,
          AppConstants.spacingMD,
          AppConstants.spacingMD,
          20,
        ),
        children: [
          const ConflictSectionLabel(ScanConflictStrings.reasonLabel),
          const SizedBox(height: AppConstants.spacingSM),
          ConflictReasonBox(
            title: reasonCopy.title,
            body: reasonCopy.body,
          ),
          const SizedBox(height: 20),
          const ConflictSectionLabel(ScanConflictStrings.dataLabel),
          const SizedBox(height: AppConstants.spacingSM),
          ConflictDataCard(
            equipmentName: equipmentName,
            headerSubtitle: headerSub,
            rows: rows,
            copyLabel: RejectedQueueStrings.requestCopyData,
            copiedLabel: ScanConflictStrings.dataCopied,
            copied: _copied,
            onCopy: () => _copyData(task, equipmentName),
          ),
        ],
      ),
      bottomNavigationBar: ConflictBottomBar(
        children: [
          if (canRecreateWithoutComponent)
            ConflictPrimaryButton(
              label: _busy && !_deleting
                  ? ScanConflictStrings.sending
                  : InspectionComponentStrings.createWithoutComponent,
              icon: Icons.add_rounded,
              loading: _busy && !_deleting,
              onPressed: _busy ? null : _recreateWithoutComponent,
            )
          else if (!tooLong && !finalPhotoFailure)
            ConflictPrimaryButton(
              label: _busy && !_deleting
                  ? ScanConflictStrings.sending
                  : RejectedQueueStrings.usageRetryAction,
              icon: Icons.refresh_rounded,
              loading: _busy && !_deleting,
              onPressed: _busy ? null : _retry,
            ),
          ConflictDangerButton(
            label: RejectedQueueStrings.requestDeleteAction,
            loading: _busy && _deleting,
            onPressed: _busy ? null : _delete,
          ),
        ],
      ),
    );
  }
}

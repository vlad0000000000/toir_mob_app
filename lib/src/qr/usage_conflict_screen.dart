import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../global_state.dart';
import '../../strings.dart';
import '../data/data_provider.dart';
import '../design/app_constants.dart';
import '../http/api.dart';
import '../model/usage_update.dart';
import '../repairs/repair_delete_dialog.dart';
import '../utils/company_time.dart';
import '../utils/quantity_format.dart';
import 'conflict_detail_widgets.dart';
import 'scan_error_messages.dart';

/// Детальный экран ошибки отправки наработки («Наработка не отправлена»).
///
/// Открывается по тапу на карточку во вкладке «Наработка» экрана
/// «Ошибки отправки». Оформлен по единому шаблону детальных карточек отказов:
/// причина отказа, карточка «Ваши данные» с копированием и нижняя панель
/// действий («Повторить отправку» для устранимых отказов и «Удалить показание»).
class UsageConflictScreen extends StatefulWidget {
  final UsageUpdate usage;

  const UsageConflictScreen({super.key, required this.usage});

  @override
  State<UsageConflictScreen> createState() => _UsageConflictScreenState();
}

class _UsageConflictScreenState extends State<UsageConflictScreen> {
  bool _busy = false;
  bool _deleting = false;
  bool _copied = false;
  Timer? _copiedTimer;

  @override
  void initState() {
    super.initState();
    GlobalState.dataProvider.inventoryRevision.addListener(_onInventoryChanged);
    if (GlobalState.isAuthorized &&
        isFinalUsageRefusalReason(widget.usage.lastError) &&
        !API.isServerKnownUnreachable) {
      unawaited(GlobalState.dataProvider.syncInventory());
    }
  }

  void _onInventoryChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    GlobalState.dataProvider.inventoryRevision
        .removeListener(_onInventoryChanged);
    _copiedTimer?.cancel();
    super.dispose();
  }

  UsageUpdate get _currentUsage =>
      GlobalState.dataProvider.scanUsageBox.get(widget.usage.key()) ??
      widget.usage;

  String _equipmentName(UsageUpdate usage) {
    final uuid = usage.equipmentUuid;
    if (uuid != null && uuid.isNotEmpty) {
      for (final record in GlobalState.dataProvider.inventoryRecords) {
        if (record.uuid == uuid) return record.name;
      }
      final removed =
          GlobalState.dataProvider.removedTaskEquipmentByUuid(uuid);
      if (removed != null && removed.name.isNotEmpty) return removed.name;
    }
    return UsageQueueStrings.unknownEquipment;
  }

  String? _formattedTimestamp(UsageUpdate usage) {
    final raw = (usage.createdAt ?? '').trim();
    if (raw.isEmpty) return null;
    final parsed = DateTime.tryParse(raw);
    if (parsed == null) return null;
    return DateFormat('dd.MM · HH:mm').format(CompanyTime.of(parsed));
  }

  ({String parameterName, String? shortUnit, double? currentServerValue})
      _parameterDetails(UsageUpdate usage) {
    final dp = GlobalState.dataProvider;
    final paramUuid = (usage.usageParameterUuid ?? '').trim();
    final info = paramUuid.isEmpty
        ? (name: null, shortUnit: null)
        : dp.usageParameterInfo(
            equipmentUuid: usage.equipmentUuid,
            parameterUuid: paramUuid,
          );
    double? serverCurrent;
    if (paramUuid.isNotEmpty && (usage.equipmentUuid ?? '').isNotEmpty) {
      for (final eq in dp.inventoryRecords) {
        if (eq.uuid == usage.equipmentUuid) {
          for (final param in eq.usageParameters) {
            if (param.uuid == paramUuid) {
              serverCurrent = param.currentValue;
              break;
            }
          }
          break;
        }
      }
    }
    final name = (info.name ?? '').trim();
    return (
      parameterName: name.isNotEmpty ? name : RejectedQueueStrings.tabUsage,
      shortUnit: info.shortUnit,
      currentServerValue: serverCurrent,
    );
  }

  String _formatNumberWithUnit(double? value, String? shortUnit) {
    if (value == null) return '—';
    final formatted = formatQuantity(value);
    final unit = (shortUnit ?? '').trim();
    return unit.isEmpty ? formatted : '$formatted $unit';
  }

  ({String title, String body}) _reasonCopy(
    UsageUpdate usage, {
    required bool isFinal,
    required bool hasLinkedInspection,
  }) {
    final raw = (usage.lastError ?? '').trim();
    final lower = raw.toLowerCase();
    if (isFinal) {
      final isSmaller = lower.contains('меньше текущ') ||
          lower.contains('уменьшать') ||
          lower.contains('меньше прежн');
      if (isSmaller) {
        return (
          title: RejectedQueueStrings.usageFinalTitle,
          body: RejectedQueueStrings.usageFinalHint,
        );
      }
      final isParamMissing = lower.contains('параметр наработки не найден') ||
          lower.contains('was not found for inspection equipment');
      if (isParamMissing) {
        return (
          title: raw.isEmpty ? RejectedQueueStrings.usageDetailTitle : raw,
          body: 'Этот счётчик удалён у оборудования на сервере. Повторная '
              'отправка не пройдёт — удалите запись.',
        );
      }
      return (
        title: raw.isEmpty ? RejectedQueueStrings.usageDetailTitle : raw,
        body: 'Повторная отправка с тем же значением не пройдёт. Удалите эту '
            'запись и при необходимости внесите показание заново.',
      );
    }

    final String title;
    if (raw.isEmpty) {
      title = RejectedQueueStrings.usageDetailTitle;
    } else if (lower.startsWith('у вашей роли нет прав на это действие')) {
      title = 'У вашей роли нет прав на это действие';
    } else {
      title = raw;
    }
    if (hasLinkedInspection) {
      return (
        title: title,
        body: '${UsageQueueStrings.linkedInspectionNote}. '
            '${RejectedQueueStrings.usageRetryHint}',
      );
    }
    return (
      title: title,
      body: RejectedQueueStrings.usageRetryHint,
    );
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
    UsageUpdate usage, {
    required String equipmentName,
    required String parameterName,
    required String enteredValue,
    required String? serverValue,
  }) async {
    final reason = (usage.lastError ?? '').trim();
    final lines = <String>[
      equipmentName,
      '${RejectedQueueStrings.usageParameterLabel}: $parameterName',
      '${RejectedQueueStrings.usageEnteredValueLabel}: $enteredValue',
      if (serverValue != null)
        '${RejectedQueueStrings.usageServerValueLabel}: $serverValue',
      if (reason.isNotEmpty) 'Причина отказа: $reason',
    ];
    await Clipboard.setData(ClipboardData(text: lines.join('\n')));
    if (!mounted) return;
    _copiedTimer?.cancel();
    setState(() => _copied = true);
    _copiedTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
    _showSnack(UsageQueueStrings.copiedSnack);
  }

  Future<void> _retry() async {
    if (_busy) return;
    final key = widget.usage.key();
    setState(() {
      _busy = true;
      _deleting = false;
    });
    try {
      final outcome = await GlobalState.dataProvider.retryRejectedUsageNow(key);
      if (!mounted) return;
      switch (outcome) {
        case QueueRetryOutcome.delivered:
          _showSnack(UsageQueueStrings.sentSuccess);
          Navigator.of(context).pop();
          return;
        case QueueRetryOutcome.deferred:
          _showSnack(UsageQueueStrings.deferredOffline);
          Navigator.of(context).pop();
          return;
        case QueueRetryOutcome.rejected:
          final fresh = GlobalState.dataProvider.scanUsageBox.get(key);
          _showSnack(
            (fresh?.lastError ?? '').isNotEmpty
                ? fresh!.lastError!
                : UsageQueueStrings.retryFailed,
            isError: true,
          );
          break;
        case QueueRetryOutcome.authExpired:
          Navigator.of(context).pop();
          return;
        case QueueRetryOutcome.unchanged:
          final fresh = GlobalState.dataProvider.scanUsageBox.get(key);
          if (fresh == null || !fresh.isRejected) {
            Navigator.of(context).pop();
            return;
          }
          break;
      }
    } catch (_) {
      if (mounted) _showSnack(UsageQueueStrings.retryFailed, isError: true);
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
    final usage = _currentUsage;
    final key = usage.key();
    final hasLinked = GlobalState.dataProvider
        .inspectionsWaitingForUsage(key)
        .isNotEmpty;
    final confirmed = await confirmRepairDelete(
      context,
      title: UsageQueueStrings.deleteTitle,
      body: UsageQueueStrings.deleteBody(
        _equipmentName(usage),
        withInspection: hasLinked,
      ),
      note: RepairStrings.deleteIrreversible,
    );
    if (!confirmed || !mounted) return;
    setState(() {
      _busy = true;
      _deleting = true;
    });
    try {
      await GlobalState.dataProvider.deleteRejectedUsage(key);
      if (!mounted) return;
      Navigator.of(context).pop();
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _deleting = false;
        });
        _showSnack(UsageQueueStrings.deleteFailed, isError: true);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final usage = _currentUsage;
    final equipmentName = _equipmentName(usage);
    final timestamp = _formattedTimestamp(usage);
    final headerSub = timestamp == null
        ? null
        : '${RejectedQueueStrings.usageDatePrefix} $timestamp';
    final details = _parameterDetails(usage);
    final enteredValue =
        _formatNumberWithUnit(usage.usageParameterValue, details.shortUnit);
    final isFinal = isFinalUsageRefusalReason(usage.lastError);
    final hasLinkedInspection = GlobalState.dataProvider
        .inspectionsWaitingForUsage(usage.key())
        .isNotEmpty;
    final serverValue = details.currentServerValue != null
        ? _formatNumberWithUnit(details.currentServerValue, details.shortUnit)
        : null;
    final reasonCopy = _reasonCopy(
      usage,
      isFinal: isFinal,
      hasLinkedInspection: hasLinkedInspection,
    );

    final rows = <Widget>[
      ConflictDataRow(
        label: RejectedQueueStrings.usageParameterLabel,
        child: ConflictValueText(details.parameterName),
      ),
      ConflictDataRow(
        label: RejectedQueueStrings.usageEnteredValueLabel,
        child: ConflictValueText(enteredValue, tabularFigures: true),
      ),
      if (serverValue != null)
        ConflictDataRow(
          label: RejectedQueueStrings.usageServerValueLabel,
          child: ConflictValueText(serverValue, tabularFigures: true),
        ),
      if (hasLinkedInspection)
        const ConflictDataRow(
          label: RejectedQueueStrings.usageLinkedInspectionLabel,
          child: ConflictValueText(UsageQueueStrings.linkedInspectionNote),
        ),
    ];

    return Scaffold(
      appBar: AppBar(
        leading: const BackButton(),
        title: const Text(RejectedQueueStrings.usageDetailTitle),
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
            copyLabel: RejectedQueueStrings.usageCopyData,
            copiedLabel: ScanConflictStrings.dataCopied,
            copied: _copied,
            onCopy: () => _copyData(
              usage,
              equipmentName: equipmentName,
              parameterName: details.parameterName,
              enteredValue: enteredValue,
              serverValue: serverValue,
            ),
          ),
        ],
      ),
      bottomNavigationBar: ConflictBottomBar(
        children: [
          if (!isFinal)
            ConflictPrimaryButton(
              label: _busy && !_deleting
                  ? ScanConflictStrings.sending
                  : RejectedQueueStrings.usageRetryAction,
              icon: Icons.refresh_rounded,
              loading: _busy && !_deleting,
              onPressed: _busy ? null : _retry,
            ),
          ConflictDangerButton(
            label: RejectedQueueStrings.usageDeleteAction,
            loading: _busy && _deleting,
            onPressed: _busy ? null : _delete,
          ),
        ],
      ),
    );
  }
}

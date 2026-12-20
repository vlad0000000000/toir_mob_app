import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../global_state.dart';
import '../../strings.dart';
import '../data/data_provider.dart';
import '../data/problem_report_photos.dart';
import '../design/app_constants.dart';
import '../model/pending_repair.dart';
import '../model/pending_repair_update.dart';
import '../model/periodic_task_request.dart';
import '../model/repair.dart';
import '../model/scan.dart';
import '../model/usage_update.dart';
import '../repairs/repair_delete_dialog.dart';
import '../repairs/repair_status_pill.dart';
import '../utils/company_time.dart';
import '../utils/quantity_format.dart';
import '../widgets/component_path_text.dart';
import '../widgets/empty_state.dart';
import 'scan_conflict_screen.dart';
import 'scan_error_messages.dart';

/// Вкладки единого экрана «Не отправлено» — по четырём очередям отказов сервера.
enum RejectedQueueTab {
  scans,
  repairs,
  usage,
  problemReports,
}

/// Единый центр разбора отклонённых сервером записей: осмотры, ремонты,
/// наработка и заявки «Проблема».
///
/// Показывает сверху горизонтальные вкладки только по непустым очередям;
/// если отказы есть только в одной категории — сразу список без лишней панели
/// вкладок. Когда текущая вкладка опустеет, автоматически переключается на
/// следующую непустую.
class RejectedQueueScreen extends StatefulWidget {
  final RejectedQueueTab? initialTab;

  const RejectedQueueScreen({super.key, this.initialTab});

  @override
  State<RejectedQueueScreen> createState() => _RejectedQueueScreenState();
}

class _RejectedQueueScreenState extends State<RejectedQueueScreen> {
  RejectedQueueTab? _selectedTab;
  final Set<String> _busyUsageKeys = {};
  final Set<String> _busyReportKeys = {};

  late final Listenable _queueChanges;

  @override
  void initState() {
    super.initState();
    _selectedTab = widget.initialTab;
    final dp = GlobalState.dataProvider;
    _queueChanges = Listenable.merge([
      dp.rejectedScansCount,
      dp.rejectedRepairsCount,
      dp.repairsRevision,
      dp.rejectedUsageCount,
      dp.rejectedProblemReportsCount,
      dp.rejectedProblemReportsRevision,
      dp.queueIndicators,
    ]);
  }

  static String _equipmentNameByUuid(
    String? uuid, {
    String? storedName,
    required String fallback,
  }) {
    if (uuid != null && uuid.isNotEmpty) {
      for (final record in GlobalState.dataProvider.inventoryRecords) {
        if (record.uuid == uuid) return record.name;
      }
      final removed =
          GlobalState.dataProvider.removedTaskEquipmentByUuid(uuid);
      if (removed != null && removed.name.isNotEmpty) return removed.name;
    }
    if (storedName != null && storedName.isNotEmpty) return storedName;
    return fallback;
  }

  static DateTime? _scanDateTime(Scan scan) {
    final raw = (scan.closedAt ?? '').trim().isNotEmpty
        ? scan.closedAt!.trim()
        : (scan.createdAt ?? '').trim();
    if (raw.isEmpty) return null;
    final parsed = DateTime.tryParse(raw);
    return parsed == null ? null : CompanyTime.of(parsed);
  }

  static String _formatDateTime(DateTime dt) =>
      DateFormat('dd.MM · HH:mm').format(CompanyTime.of(dt));

  static String? _formatScanTimestamp(Scan scan) {
    final dt = _scanDateTime(scan);
    return dt == null ? null : DateFormat('dd.MM · HH:mm').format(dt);
  }

  Future<void> _openScanConflict(Scan scan) async {
    await Navigator.of(context).push(
      PageRouteBuilder<void>(
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        pageBuilder: (_, __, ___) => ScanConflictScreen(scan: scan),
      ),
    );
    if (mounted) setState(() {});
  }

  Future<void> _openRepairDraft(PendingRepair draft) async {
    final serverUuid = draft.serverUuid;
    if (serverUuid != null && serverUuid.isNotEmpty) {
      Repair? cached;
      for (final repair in GlobalState.dataProvider.repairs) {
        if (repair.uuid == serverUuid) {
          cached = repair;
          break;
        }
      }
      if (cached != null) {
        await GoRouter.of(context)
            .push('/repairs/${cached.uuid}', extra: cached);
        if (mounted) setState(() {});
        return;
      }
    }
    await GoRouter.of(context).push('/repair_draft/${draft.localId}');
    if (mounted) setState(() {});
  }

  Future<void> _openRepairUpdate(PendingRepairUpdate update) async {
    Repair? cached;
    for (final repair in GlobalState.dataProvider.repairs) {
      if (repair.uuid == update.repairUuid) {
        cached = repair;
        break;
      }
    }
    await GoRouter.of(context).push(
      '/repairs/${update.repairUuid}',
      extra: cached ?? update.toRepair(),
    );
    if (mounted) setState(() {});
  }

  static String? _formatIsoDateTime(String? raw) {
    final trimmed = (raw ?? '').trim();
    if (trimmed.isEmpty) return null;
    final parsed = DateTime.tryParse(trimmed);
    return parsed == null ? null : _formatDateTime(parsed);
  }

  static String _formatUsageReading(UsageUpdate usage) {
    final dp = GlobalState.dataProvider;
    final paramUuid = (usage.usageParameterUuid ?? '').trim();
    final info = paramUuid.isEmpty
        ? (name: null, shortUnit: null)
        : dp.usageParameterInfo(
            equipmentUuid: usage.equipmentUuid,
            parameterUuid: paramUuid,
          );
    final rawValue = usage.usageParameterValue;
    final valueStr = rawValue == null ? '' : formatQuantity(rawValue);
    final withUnit = (info.shortUnit ?? '').isNotEmpty && valueStr.isNotEmpty
        ? '$valueStr ${info.shortUnit}'
        : valueStr;
    if ((info.name ?? '').isNotEmpty) {
      return '${info.name}: $withUnit';
    }
    return UsageQueueStrings.value(withUnit);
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

  Future<void> _copyProblemReport(
    PeriodicTaskRequest task,
    String equipmentName,
  ) async {
    final description = (task.description ?? '').trim();
    final component = (task.componentPath ?? '').trim();
    final text = [
      equipmentName,
      if (component.isNotEmpty) '${InspectionComponentStrings.title}: $component',
      '${ScanConflictStrings.commentLabel}: '
          '${description.isEmpty ? ProblemReportStrings.noComment : description}',
      'Причина отказа: ${problemReportStoredReason(task.rejectedReason)}',
    ].join('\n');
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    _showSnack(ProblemReportStrings.copiedSnack);
  }

  Future<void> _retryUsage(String key) async {
    if (!_busyUsageKeys.add(key)) return;
    setState(() {});
    try {
      final outcome = await GlobalState.dataProvider.retryRejectedUsageNow(key);
      if (!mounted) return;
      switch (outcome) {
        case QueueRetryOutcome.delivered:
          _showSnack(UsageQueueStrings.sentSuccess);
          break;
        case QueueRetryOutcome.deferred:
          _showSnack(UsageQueueStrings.deferredOffline);
          break;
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
        case QueueRetryOutcome.unchanged:
          break;
      }
    } catch (_) {
      if (mounted) _showSnack(UsageQueueStrings.retryFailed, isError: true);
    } finally {
      _busyUsageKeys.remove(key);
      if (mounted) setState(() {});
    }
  }

  Future<void> _deleteUsage(UsageUpdate usage) async {
    final key = usage.key();
    if (_busyUsageKeys.contains(key)) return;
    final confirmed = await confirmRepairDelete(
      context,
      title: UsageQueueStrings.deleteTitle,
      body: UsageQueueStrings.deleteBody(
        _equipmentNameByUuid(
          usage.equipmentUuid,
          fallback: UsageQueueStrings.unknownEquipment,
        ),
        withInspection: GlobalState.dataProvider
            .inspectionsWaitingForUsage(key)
            .isNotEmpty,
      ),
      note: RepairStrings.deleteIrreversible,
    );
    if (!confirmed || !mounted) return;
    if (!_busyUsageKeys.add(key)) return;
    setState(() {});
    try {
      await GlobalState.dataProvider.deleteRejectedUsage(key);
    } finally {
      _busyUsageKeys.remove(key);
      if (mounted) setState(() {});
    }
  }

  Future<void> _retryProblemReport(PeriodicTaskRequest task) async {
    final key = task.key();
    if (!_busyReportKeys.add(key)) return;
    setState(() {});
    try {
      final outcome =
          await GlobalState.dataProvider.retryRejectedProblemReportNow(key);
      if (!mounted) return;
      _handleProblemReportOutcome(key, outcome);
    } catch (_) {
      if (mounted) {
        _showSnack(ProblemReportStrings.retryFailed, isError: true);
      }
    } finally {
      _busyReportKeys.remove(key);
      if (mounted) setState(() {});
    }
  }

  Future<void> _recreateProblemReportWithoutComponent(
    PeriodicTaskRequest task,
  ) async {
    final key = task.key();
    if (!_busyReportKeys.add(key)) return;
    setState(() {});
    try {
      final outcome = await GlobalState.dataProvider
          .recreateProblemReportWithoutComponentNow(key);
      if (!mounted) return;
      _handleProblemReportOutcome(key, outcome);
    } catch (_) {
      if (mounted) {
        _showSnack(ProblemReportStrings.retryFailed, isError: true);
      }
    } finally {
      _busyReportKeys.remove(key);
      if (mounted) setState(() {});
    }
  }

  void _handleProblemReportOutcome(String key, QueueRetryOutcome outcome) {
    switch (outcome) {
      case QueueRetryOutcome.delivered:
        _showSnack(ProblemReportStrings.sentSuccess);
        return;
      case QueueRetryOutcome.deferred:
        _showSnack(ProblemReportStrings.deferredOffline);
        return;
      case QueueRetryOutcome.rejected:
        final fresh = GlobalState.dataProvider.periodicTaskBox.get(key);
        _showSnack(
          problemReportStoredReason(fresh?.rejectedReason),
          isError: true,
        );
        return;
      case QueueRetryOutcome.authExpired:
      case QueueRetryOutcome.unchanged:
        return;
    }
  }

  Future<void> _deleteProblemReport(PeriodicTaskRequest task) async {
    final key = task.key();
    if (_busyReportKeys.contains(key)) return;
    final fresh = GlobalState.dataProvider.periodicTaskBox.get(key) ?? task;
    final equipment = _equipmentNameByUuid(
      fresh.equipmentUuid,
      fallback: ProblemReportStrings.unknownEquipment,
    );
    final confirmed = await confirmRepairDelete(
      context,
      title: ProblemReportStrings.deleteTitle,
      body: fresh.linkedScanDelivered
          ? ProblemReportStrings.deleteBody(equipment)
          : ProblemReportStrings.deleteBodyUnconfirmed(equipment),
      note: RepairStrings.deleteIrreversible,
    );
    if (!confirmed || !mounted) return;
    if (!_busyReportKeys.add(key)) return;
    setState(() {});
    try {
      await GlobalState.dataProvider.deleteRejectedProblemReport(fresh.key());
    } finally {
      _busyReportKeys.remove(key);
      if (mounted) setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;

    return ListenableBuilder(
      listenable: _queueChanges,
      builder: (context, _) {
        final dp = GlobalState.dataProvider;
        final scans = dp.rejectedScans.toList()
          ..sort((a, b) {
            final da = _scanDateTime(a);
            final db = _scanDateTime(b);
            if (da == null && db == null) return 0;
            if (da == null) return 1;
            if (db == null) return -1;
            return db.compareTo(da);
          });
        final repairItems = <_RejectedRepairEntry>[
          for (final draft in dp.rejectedRepairDrafts)
            _RejectedRepairEntry.draft(draft),
          for (final update in dp.rejectedRepairUpdates)
            _RejectedRepairEntry.update(update),
        ]..sort((a, b) => b.createdAt.compareTo(a.createdAt));
        final usage = dp.rejectedUsage;
        final reports = dp.rejectedProblemReports;

        final availableTabs = <RejectedQueueTab>[
          if (scans.isNotEmpty) RejectedQueueTab.scans,
          if (repairItems.isNotEmpty) RejectedQueueTab.repairs,
          if (usage.isNotEmpty) RejectedQueueTab.usage,
          if (reports.isNotEmpty) RejectedQueueTab.problemReports,
        ];

        final activeTab = availableTabs.isEmpty
            ? null
            : (_selectedTab != null && availableTabs.contains(_selectedTab)
                ? _selectedTab!
                : availableTabs.first);
        final showTabs = availableTabs.length >= 2;

        return Scaffold(
          appBar: AppBar(
            leading: const BackButton(),
            title: const Text(RejectedQueueStrings.screenTitle),
            bottom: showTabs
                ? null
                : PreferredSize(
                    preferredSize: const Size.fromHeight(1),
                    child: Divider(
                      height: 1,
                      thickness: 1,
                      color: cs.outlineVariant,
                    ),
                  ),
          ),
          body: activeTab == null
              ? EmptyState(
                  icon: Icons.check_circle_outline_rounded,
                  title: RejectedQueueStrings.emptyTitle,
                  hint: RejectedQueueStrings.emptyHint,
                  action: OutlinedButton(
                    onPressed: () {
                      if (Navigator.of(context).canPop()) {
                        Navigator.of(context).pop();
                      }
                    },
                    child: const Text(RejectedQueueStrings.backHome),
                  ),
                )
              : Column(
                  children: [
                    if (showTabs)
                      _QueueTabsBar(
                        tabs: availableTabs,
                        selected: activeTab,
                        labelFor: (tab) => switch (tab) {
                          RejectedQueueTab.scans =>
                            RejectedQueueStrings.tabScans,
                          RejectedQueueTab.repairs =>
                            RejectedQueueStrings.tabRepairs,
                          RejectedQueueTab.usage =>
                            RejectedQueueStrings.tabUsage,
                          RejectedQueueTab.problemReports =>
                            RejectedQueueStrings.tabProblemReports,
                        },
                        onSelect: (tab) => setState(() => _selectedTab = tab),
                      ),
                    Expanded(
                      child: ListView(
                        padding: const EdgeInsets.fromLTRB(
                          AppConstants.spacingMD,
                          AppConstants.spacingMD,
                          AppConstants.spacingMD,
                          AppConstants.spacingXL,
                        ),
                        children: switch (activeTab) {
                          RejectedQueueTab.scans => [
                              for (final scan in scans)
                                _ScanRejectedCard(
                                  equipmentName: _equipmentNameByUuid(
                                    scan.equipmentUuid,
                                    storedName: scan.equipmentName,
                                    fallback: ScanQueueStrings
                                        .rejectedUnknownEquipment,
                                  ),
                                  taskTitle: scan.taskTitle,
                                  componentPath: scan.componentPath,
                                  timestamp: _formatScanTimestamp(scan),
                                  reason: scanStoredReason(scan.lastError),
                                  onTap: () => _openScanConflict(scan),
                                ),
                            ],
                          RejectedQueueTab.repairs => [
                              for (final entry in repairItems)
                                _RepairRejectedCard(
                                  entry: entry,
                                  timestamp: _formatDateTime(entry.createdAt),
                                  onTap: () => entry.draft != null
                                      ? _openRepairDraft(entry.draft!)
                                      : _openRepairUpdate(entry.update!),
                                ),
                            ],
                          RejectedQueueTab.usage => [
                              Text(
                                UsageQueueStrings.sheetHint,
                                style: tt.bodySmall
                                    ?.copyWith(color: cs.onSurfaceVariant),
                              ),
                              const SizedBox(height: AppConstants.spacingMD),
                              for (final item in usage)
                                _UsageRejectedCard(
                                  equipmentName: _equipmentNameByUuid(
                                    item.equipmentUuid,
                                    fallback:
                                        UsageQueueStrings.unknownEquipment,
                                  ),
                                  readingLabel: _formatUsageReading(item),
                                  timestamp:
                                      _formatIsoDateTime(item.createdAt),
                                  hasLinkedInspection: dp
                                      .inspectionsWaitingForUsage(item.key())
                                      .isNotEmpty,
                                  usage: item,
                                  busy: _busyUsageKeys.contains(item.key()),
                                  onRetry: () => _retryUsage(item.key()),
                                  onDelete: () => _deleteUsage(item),
                                ),
                            ],
                          RejectedQueueTab.problemReports => [
                              Text(
                                reports.every((r) => r.linkedScanDelivered)
                                    ? ProblemReportStrings.sheetHint
                                    : ProblemReportStrings.sheetHintUnconfirmed,
                                style: tt.bodySmall
                                    ?.copyWith(color: cs.onSurfaceVariant),
                              ),
                              const SizedBox(height: AppConstants.spacingMD),
                              for (final task in reports)
                                () {
                                  final equipment = _equipmentNameByUuid(
                                    task.equipmentUuid,
                                    fallback:
                                        ProblemReportStrings.unknownEquipment,
                                  );
                                  return _ProblemReportRejectedCard(
                                    equipmentName: equipment,
                                    task: task,
                                    busy: _busyReportKeys.contains(task.key()),
                                    onRetry: () => _retryProblemReport(task),
                                    onRecreateWithoutComponent: () =>
                                        _recreateProblemReportWithoutComponent(
                                      task,
                                    ),
                                    onCopy: () =>
                                        _copyProblemReport(task, equipment),
                                    onDelete: () => _deleteProblemReport(task),
                                  );
                                }(),
                            ],
                        },
                      ),
                    ),
                  ],
                ),
        );
      },
    );
  }
}

class _QueueTabsBar extends StatelessWidget {
  final List<RejectedQueueTab> tabs;
  final RejectedQueueTab selected;
  final String Function(RejectedQueueTab tab) labelFor;
  final ValueChanged<RejectedQueueTab> onSelect;

  const _QueueTabsBar({
    required this.tabs,
    required this.selected,
    required this.labelFor,
    required this.onSelect,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final barBg = Theme.of(context).appBarTheme.backgroundColor ?? cs.surface;

    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: barBg,
        border: Border(
          bottom: BorderSide(color: cs.outlineVariant, width: 1),
        ),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: AppConstants.spacingSM),
        child: Row(
          children: [
            for (final tab in tabs)
              _QueueTabButton(
                label: labelFor(tab),
                selected: tab == selected,
                colorScheme: cs,
                textTheme: tt,
                onTap: () => onSelect(tab),
              ),
          ],
        ),
      ),
    );
  }
}

class _QueueTabButton extends StatelessWidget {
  final String label;
  final bool selected;
  final ColorScheme colorScheme;
  final TextTheme textTheme;
  final VoidCallback onTap;

  const _QueueTabButton({
    required this.label,
    required this.selected,
    required this.colorScheme,
    required this.textTheme,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: InkWell(
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(
            minHeight: AppConstants.tabBarHeight,
          ),
          padding: const EdgeInsets.symmetric(
            horizontal: 12,
          ),
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(
                color: selected ? colorScheme.primary : Colors.transparent,
                width: 2.5,
              ),
            ),
          ),
          alignment: Alignment.center,
          child: Text(
            label,
            style: textTheme.titleSmall?.copyWith(
              color: selected
                  ? colorScheme.primary
                  : colorScheme.onSurfaceVariant,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}

class _RejectedCardFrame extends StatelessWidget {
  final Widget child;
  final VoidCallback? onTap;

  const _RejectedCardFrame({
    required this.child,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(AppConstants.radiusMD),
      side: BorderSide(color: cs.outlineVariant, width: 1),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: AppConstants.spacingSM),
      child: Material(
        color: cs.surfaceContainerLowest,
        shape: shape,
        clipBehavior: Clip.antiAlias,
        child: onTap == null
            ? Padding(
                padding: const EdgeInsets.all(AppConstants.spacingMD),
                child: child,
              )
            : InkWell(
                onTap: onTap,
                child: Padding(
                  padding: const EdgeInsets.all(AppConstants.spacingMD),
                  child: child,
                ),
              ),
      ),
    );
  }
}

class _ScanRejectedCard extends StatelessWidget {
  final String equipmentName;
  final String? taskTitle;
  final String? componentPath;
  final String? timestamp;
  final String reason;
  final VoidCallback onTap;

  const _ScanRejectedCard({
    required this.equipmentName,
    required this.taskTitle,
    required this.componentPath,
    required this.timestamp,
    required this.reason,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final trimmedTask = (taskTitle ?? '').trim();
    final trimmedPath = (componentPath ?? '').trim();

    return _RejectedCardFrame(
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  equipmentName,
                  style: tt.titleSmall,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: AppConstants.spacingSM),
              Icon(
                Icons.chevron_right_rounded,
                size: 20,
                color: cs.onSurfaceVariant,
              ),
            ],
          ),
          if (trimmedTask.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(
              trimmedTask,
              style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ],
          if (trimmedPath.isNotEmpty) ...[
            const SizedBox(height: 2),
            ComponentPathText(
              trimmedPath,
              style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ],
          if (timestamp != null) ...[
            const SizedBox(height: 2),
            Text(
              timestamp!,
              style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
            ),
          ],
          const SizedBox(height: AppConstants.spacingSM),
          Text(
            reason,
            style: tt.bodySmall?.copyWith(
              color: cs.error,
              fontWeight: FontWeight.w500,
            ),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }
}

class _RejectedRepairEntry {
  final PendingRepair? draft;
  final PendingRepairUpdate? update;

  const _RejectedRepairEntry.draft(this.draft) : update = null;
  const _RejectedRepairEntry.update(this.update) : draft = null;

  DateTime get createdAt => draft?.createdAt ?? update!.createdAt;

  String get equipmentName {
    final raw = (draft?.equipmentName ?? update!.equipmentName).trim();
    return raw.isEmpty ? RepairStrings.equipmentUnknown : raw;
  }

  String? get componentPath => draft?.componentPath;

  String get reason {
    final lastError = (draft?.lastError ?? update?.lastError ?? '').trim();
    if (lastError.isNotEmpty) return lastError;
    final photoErrors = draft?.photoErrors ?? update?.photoErrors ?? const {};
    if (photoErrors.isNotEmpty) return photoErrors.values.first;
    return RepairCardStrings.unsentRejectedFallback;
  }
}

class _RepairRejectedCard extends StatelessWidget {
  final _RejectedRepairEntry entry;
  final String timestamp;
  final VoidCallback onTap;

  const _RepairRejectedCard({
    required this.entry,
    required this.timestamp,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final trimmedPath = (entry.componentPath ?? '').trim();
    final update = entry.update;

    return _RejectedCardFrame(
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  entry.equipmentName,
                  style: tt.titleSmall,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: AppConstants.spacingSM),
              Icon(
                Icons.chevron_right_rounded,
                size: 20,
                color: cs.onSurfaceVariant,
              ),
            ],
          ),
          if (trimmedPath.isNotEmpty) ...[
            const SizedBox(height: 2),
            ComponentPathText(
              trimmedPath,
              style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ],
          const SizedBox(height: AppConstants.spacingSM),
          Wrap(
            spacing: AppConstants.spacingSM,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (entry.draft != null)
                const RepairDraftPill()
              else if (update != null)
                Text(
                  update.repairId > 0
                      ? RepairCardStrings.titleWithId(update.repairId)
                      : RejectedQueueStrings.repairEditLabel,
                  style: tt.bodySmall?.copyWith(
                    color: cs.onSurfaceVariant,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              Text(
                timestamp,
                style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
              ),
            ],
          ),
          const SizedBox(height: AppConstants.spacingSM),
          Text(
            entry.reason,
            style: tt.bodySmall?.copyWith(
              color: cs.error,
              fontWeight: FontWeight.w500,
            ),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }
}

class _UsageRejectedCard extends StatelessWidget {
  final String equipmentName;
  final String readingLabel;
  final String? timestamp;
  final bool hasLinkedInspection;
  final UsageUpdate usage;
  final bool busy;
  final VoidCallback onRetry;
  final VoidCallback onDelete;

  const _UsageRejectedCard({
    required this.equipmentName,
    required this.readingLabel,
    required this.timestamp,
    required this.hasLinkedInspection,
    required this.usage,
    required this.busy,
    required this.onRetry,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final canRetry = !isFinalUsageRefusalReason(usage.lastError);

    return _RejectedCardFrame(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            equipmentName,
            style: tt.titleSmall,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 2),
          Text(
            readingLabel,
            style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
          ),
          if (timestamp != null) ...[
            const SizedBox(height: 2),
            Text(
              timestamp!,
              style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
            ),
          ],
          if (hasLinkedInspection) ...[
            const SizedBox(height: 4),
            Text(
              UsageQueueStrings.linkedInspectionNote,
              style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
            ),
          ],
          const SizedBox(height: AppConstants.spacingSM),
          Text(
            usage.lastError ?? '',
            style: tt.bodySmall?.copyWith(color: cs.error),
          ),
          const SizedBox(height: AppConstants.spacingSM),
          Row(
            children: [
              if (canRetry) ...[
                Expanded(
                  child: OutlinedButton(
                    onPressed: busy ? null : onRetry,
                    child: Text(
                      busy
                          ? ScanConflictStrings.sending
                          : UsageQueueStrings.retry,
                    ),
                  ),
                ),
                const SizedBox(width: AppConstants.spacingSM),
              ],
              Expanded(
                child: TextButton(
                  onPressed: busy ? null : onDelete,
                  style: TextButton.styleFrom(foregroundColor: cs.error),
                  child: const Text(UsageQueueStrings.delete),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ProblemReportRejectedCard extends StatelessWidget {
  final String equipmentName;
  final PeriodicTaskRequest task;
  final bool busy;
  final VoidCallback onRetry;
  final VoidCallback onRecreateWithoutComponent;
  final VoidCallback onCopy;
  final VoidCallback onDelete;

  const _ProblemReportRejectedCard({
    required this.equipmentName,
    required this.task,
    required this.busy,
    required this.onRetry,
    required this.onRecreateWithoutComponent,
    required this.onCopy,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final componentRefusal = task.componentUuid != null &&
        isComponentRefusalReason(task.rejectedReason);
    final tooLong = (task.description ?? '').length > 500;
    final canRetryOrRecreate = componentRefusal || !tooLong;

    return _RejectedCardFrame(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            equipmentName,
            style: tt.titleSmall,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 2),
          Text(
            (task.description ?? '').trim().isEmpty
                ? ProblemReportStrings.noComment
                : task.description!.trim(),
            style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
          if ((task.componentPath ?? '').trim().isNotEmpty) ...[
            const SizedBox(height: 2),
            ComponentPathText(
              task.componentPath!.trim(),
              style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
            ),
          ],
          const SizedBox(height: AppConstants.spacingSM),
          Text(
            problemReportStoredReason(task.rejectedReason),
            style: tt.bodySmall?.copyWith(color: cs.error),
          ),
          const SizedBox(height: AppConstants.spacingSM),
          if (canRetryOrRecreate) ...[
            SizedBox(
              width: double.infinity,
              child: OutlinedButton(
                onPressed: busy
                    ? null
                    : (componentRefusal
                        ? onRecreateWithoutComponent
                        : onRetry),
                child: Text(
                  busy
                      ? ScanConflictStrings.sending
                      : (componentRefusal
                          ? InspectionComponentStrings.createWithoutComponent
                          : ProblemReportStrings.retry),
                ),
              ),
            ),
            const SizedBox(height: AppConstants.spacingXS),
          ],
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: busy ? null : onCopy,
                  icon: const Icon(Icons.content_copy_rounded, size: 16),
                  label: const Text(ProblemReportStrings.copy),
                ),
              ),
              const SizedBox(width: AppConstants.spacingSM),
              Expanded(
                child: TextButton(
                  onPressed: busy ? null : onDelete,
                  style: TextButton.styleFrom(foregroundColor: cs.error),
                  child: const Text(ProblemReportStrings.delete),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

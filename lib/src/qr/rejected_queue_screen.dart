import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../global_state.dart';
import '../../strings.dart';
import '../data/problem_report_photos.dart';
import '../design/app_constants.dart';
import '../model/pending_repair.dart';
import '../model/pending_repair_update.dart';
import '../model/periodic_task_request.dart';
import '../model/scan.dart';
import '../model/usage_update.dart';
import '../repairs/repair_conflict_screen.dart';
import '../utils/company_time.dart';
import '../widgets/empty_state.dart';
import 'problem_report_conflict_screen.dart';
import 'scan_conflict_screen.dart';
import 'scan_error_messages.dart';
import 'usage_conflict_screen.dart';

/// Вкладки единого экрана «Ошибки отправки» — по четырём очередям отказов сервера.
enum RejectedQueueTab {
  scans,
  repairs,
  usage,
  problemReports,
}

/// Единый центр разбора отклонённых сервером записей: осмотры, ремонты,
/// наработка и заявки «Проблема».
///
/// Сверху — вкладки только по непустым очередям (без счётчиков):
/// 4 вкладки распределяются на 100% ширины строки, 2–3 вкладки центрируются,
/// при 1 категории панель вкладок скрывается. В списке — единые компактные
/// карточки: тап по любой открывает её детальный экран ошибки отправки.
class RejectedQueueScreen extends StatefulWidget {
  final RejectedQueueTab? initialTab;

  const RejectedQueueScreen({super.key, this.initialTab});

  @override
  State<RejectedQueueScreen> createState() => _RejectedQueueScreenState();
}

class _RejectedQueueScreenState extends State<RejectedQueueScreen> {
  RejectedQueueTab? _selectedTab;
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

  static String? _formatIsoDateTime(String? raw) {
    final trimmed = (raw ?? '').trim();
    if (trimmed.isEmpty) return null;
    final parsed = DateTime.tryParse(trimmed);
    return parsed == null ? null : _formatDateTime(parsed);
  }

  Future<void> _pushInstant(Widget screen) async {
    await Navigator.of(context).push(
      PageRouteBuilder<void>(
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        pageBuilder: (_, __, ___) => screen,
      ),
    );
    if (mounted) setState(() {});
  }

  Future<void> _openScanConflict(Scan scan) =>
      _pushInstant(ScanConflictScreen(scan: scan));

  Future<void> _openRepairDraft(PendingRepair draft) =>
      _pushInstant(RepairConflictScreen.draft(draft));

  Future<void> _openRepairUpdate(PendingRepairUpdate update) =>
      _pushInstant(RepairConflictScreen.update(update));

  Future<void> _openUsageConflict(UsageUpdate usage) =>
      _pushInstant(UsageConflictScreen(usage: usage));

  Future<void> _openProblemReportConflict(PeriodicTaskRequest task) =>
      _pushInstant(ProblemReportConflictScreen(task: task));

  static String _usageReason(UsageUpdate usage) {
    final raw = (usage.lastError ?? '').trim();
    return raw.isEmpty ? RejectedQueueStrings.usageDetailTitle : raw;
  }

  static String _problemReportReason(PeriodicTaskRequest task) {
    if ((task.serverUuid ?? '').isEmpty &&
        (task.description ?? '').length > 500) {
      return 'Сервер не принял заявку — описание превышает допустимую длину';
    }
    return problemReportStoredReason(task.rejectedReason);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;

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
        final usage = dp.rejectedUsage.toList()
          ..sort((a, b) {
            final da = DateTime.tryParse((a.createdAt ?? '').trim());
            final db = DateTime.tryParse((b.createdAt ?? '').trim());
            if (da == null && db == null) return 0;
            if (da == null) return 1;
            if (db == null) return -1;
            return db.compareTo(da);
          });
        final reports = dp.rejectedProblemReports.toList()
          ..sort((a, b) {
            final da = DateTime.tryParse(a.nextDueAt.trim());
            final db = DateTime.tryParse(b.nextDueAt.trim());
            if (da == null && db == null) return 0;
            if (da == null) return 1;
            if (db == null) return -1;
            return db.compareTo(da);
          });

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
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
                        children: switch (activeTab) {
                          RejectedQueueTab.scans => [
                              for (var i = 0; i < scans.length; i++) ...[
                                if (i > 0) const SizedBox(height: 10),
                                _CompactRejectedCard(
                                  equipmentName: _equipmentNameByUuid(
                                    scans[i].equipmentUuid,
                                    storedName: scans[i].equipmentName,
                                    fallback: ScanQueueStrings
                                        .rejectedUnknownEquipment,
                                  ),
                                  timestamp: _formatScanTimestamp(scans[i]),
                                  reason: scanStoredReason(scans[i].lastError),
                                  onTap: () => _openScanConflict(scans[i]),
                                ),
                              ],
                            ],
                          RejectedQueueTab.repairs => [
                              for (var i = 0; i < repairItems.length; i++) ...[
                                if (i > 0) const SizedBox(height: 10),
                                _CompactRejectedCard(
                                  equipmentName: repairItems[i].equipmentName,
                                  timestamp:
                                      _formatDateTime(repairItems[i].createdAt),
                                  reason: repairItems[i].reason,
                                  onTap: () => repairItems[i].draft != null
                                      ? _openRepairDraft(repairItems[i].draft!)
                                      : _openRepairUpdate(
                                          repairItems[i].update!,
                                        ),
                                ),
                              ],
                            ],
                          RejectedQueueTab.usage => [
                              for (var i = 0; i < usage.length; i++) ...[
                                if (i > 0) const SizedBox(height: 10),
                                _CompactRejectedCard(
                                  equipmentName: _equipmentNameByUuid(
                                    usage[i].equipmentUuid,
                                    fallback:
                                        UsageQueueStrings.unknownEquipment,
                                  ),
                                  timestamp:
                                      _formatIsoDateTime(usage[i].createdAt),
                                  reason: _usageReason(usage[i]),
                                  onTap: () => _openUsageConflict(usage[i]),
                                ),
                              ],
                            ],
                          RejectedQueueTab.problemReports => [
                              for (var i = 0; i < reports.length; i++) ...[
                                if (i > 0) const SizedBox(height: 10),
                                _CompactRejectedCard(
                                  equipmentName: _equipmentNameByUuid(
                                    reports[i].equipmentUuid,
                                    fallback:
                                        ProblemReportStrings.unknownEquipment,
                                  ),
                                  timestamp:
                                      _formatIsoDateTime(reports[i].nextDueAt),
                                  reason: _problemReportReason(reports[i]),
                                  onTap: () =>
                                      _openProblemReportConflict(reports[i]),
                                ),
                              ],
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

/// Панель вкладок подразделов: при 4 вкладках делит 100% ширины на 4 равных
/// столбца (`repeat(4, 1fr)`), при 2–3 вкладках центрирует их по середине.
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
    final barBg = Theme.of(context).appBarTheme.backgroundColor ?? cs.surface;
    final fillFullWidth = tabs.length >= 4;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: barBg,
        border: Border(
          bottom: BorderSide(color: cs.outlineVariant, width: 1),
        ),
      ),
      child: Row(
        mainAxisAlignment: fillFullWidth
            ? MainAxisAlignment.start
            : MainAxisAlignment.center,
        children: [
          for (final tab in tabs)
            if (fillFullWidth)
              Expanded(
                child: _QueueTabButton(
                  label: labelFor(tab),
                  selected: tab == selected,
                  horizontalPadding: 4,
                  onTap: () => onSelect(tab),
                ),
              )
            else
              Flexible(
                child: _QueueTabButton(
                  label: labelFor(tab),
                  selected: tab == selected,
                  horizontalPadding: 18,
                  onTap: () => onSelect(tab),
                ),
              ),
        ],
      ),
    );
  }
}

class _QueueTabButton extends StatelessWidget {
  final String label;
  final bool selected;
  final double horizontalPadding;
  final VoidCallback onTap;

  const _QueueTabButton({
    required this.label,
    required this.selected,
    required this.horizontalPadding,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: InkWell(
        onTap: onTap,
        child: Container(
          height: 44,
          padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(
                color: selected ? cs.primary : Colors.transparent,
                width: 2.5,
              ),
            ),
          ),
          alignment: Alignment.center,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              label,
              maxLines: 1,
              softWrap: false,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                color: selected ? cs.primary : cs.onSurfaceVariant,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Единая компактная карточка ошибки отправки в списке (макеты `queue-*.html`):
/// иконка оборудования 36×36, название, дата/время, шеврон справа и красная
/// плашка причины отказа до 2 строк.
class _CompactRejectedCard extends StatelessWidget {
  final String equipmentName;
  final String? timestamp;
  final String reason;
  final VoidCallback onTap;

  const _CompactRejectedCard({
    required this.equipmentName,
    this.timestamp,
    required this.reason,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isLight = Theme.of(context).brightness == Brightness.light;
    final reasonBg =
        isLight ? cs.errorContainer : cs.error.withValues(alpha: 0.16);

    return Material(
      color: cs.surfaceContainerLowest,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppConstants.radiusLG),
        side: BorderSide(color: cs.outlineVariant, width: 1),
      ),
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Container(
                    width: 36,
                    height: 36,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: cs.surfaceContainerHigh,
                      borderRadius: BorderRadius.circular(AppConstants.radiusSM),
                    ),
                    child: Icon(
                      Icons.precision_manufacturing_outlined,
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
                          equipmentName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w600,
                            height: 1.25,
                            color: cs.onSurface,
                          ),
                        ),
                        if (timestamp != null && timestamp!.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            timestamp!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              height: 1.25,
                              color: cs.onSurfaceVariant,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 20,
                    color: cs.onSurfaceVariant,
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                decoration: BoxDecoration(
                  color: reasonBg,
                  borderRadius: BorderRadius.circular(AppConstants.radiusSM),
                ),
                child: Text(
                  reason,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                    height: 1.35,
                    color: cs.error,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RejectedRepairEntry {
  final PendingRepair? draft;
  final PendingRepairUpdate? update;

  const _RejectedRepairEntry.draft(PendingRepair this.draft) : update = null;
  const _RejectedRepairEntry.update(PendingRepairUpdate this.update)
      : draft = null;

  String get equipmentName => draft?.equipmentName ?? update!.equipmentName;

  DateTime get createdAt => draft?.createdAt ?? update!.createdAt;

  String get reason {
    final d = draft;
    if (d != null) {
      if ((d.lastError ?? '').isNotEmpty) return d.lastError!;
      if (d.photoErrors.isNotEmpty) return d.photoErrors.values.first;
      return RejectedQueueStrings.repairDetailTitle;
    }
    final u = update!;
    if ((u.lastError ?? '').isNotEmpty) return u.lastError!;
    if (u.photoErrors.isNotEmpty) return u.photoErrors.values.first;
    return RejectedQueueStrings.repairDetailTitle;
  }
}

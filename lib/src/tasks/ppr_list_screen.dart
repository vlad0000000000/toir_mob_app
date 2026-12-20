import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../../global_state.dart';
import '../../src/app_bar/app_bar.dart';
import '../../src/model/ppr.dart';
import '../../src/model/task.dart';
import '../design/app_constants.dart';
import '../widgets/component_path_text.dart';
import '../widgets/empty_state.dart';
import 'equipment_detail_screen.dart' show pprGroupColor;
import 'periodic_task_card.dart';
import 'task_deadline.dart';
import '../../strings.dart';

/// Список актуальных ППР: каждый ППР — сворачиваемый блок (по аналогии с
/// группами задач оборудования), внутри — задачи именно этого ППР.
/// У ППР может не быть названия — тогда в заголовке просто «ППР».
class PprListScreen extends StatefulWidget {
  const PprListScreen({super.key});

  @override
  State<PprListScreen> createState() => _PprListScreenState();
}

class _PprListScreenState extends State<PprListScreen> {
  /// UUID развёрнутых блоков. Единственный ППР раскрываем сразу — иначе
  /// экран выглядит как список из одной строки.
  final Set<String> _expanded = {};
  bool _autoExpanded = false;

  /// Синхронизация идёт в фоне — показываем тонкую линию под шапкой, но
  /// кэшированный список не прячем.
  bool _isSyncing = false;

  @override
  void initState() {
    super.initState();
    _syncInBackground();
    final provider = GlobalState.dataProvider;
    provider.inventoryRevision.addListener(_onDataChanged);
    provider.tasksRevision.addListener(_onDataChanged);
    provider.accessProfile.addListener(_onDataChanged);
  }

  @override
  void dispose() {
    final provider = GlobalState.dataProvider;
    provider.inventoryRevision.removeListener(_onDataChanged);
    provider.tasksRevision.removeListener(_onDataChanged);
    provider.accessProfile.removeListener(_onDataChanged);
    super.dispose();
  }

  void _onDataChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _syncInBackground() async {
    if (!GlobalState.allowSyncMainOnce) return;
    setState(() => _isSyncing = true);
    try {
      await GlobalState.syncMainOnce();
    } catch (_) {
      // При сбое оставляем кэш ППР и обязательно гасим индикатор загрузки.
    } finally {
      if (mounted) {
        setState(() => _isSyncing = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final provider = GlobalState.dataProvider;
    // Тот же источник, что и у кнопки «ППР» на главном экране, —
    // кнопка не должна вести на пустой список.
    final entries = provider
        .pprsWithTasks()
        .map((ppr) => _PprEntry(
              ppr,
              provider.getTasksForPpr(ppr.uuid),
              provider.pprWaitingTasksForUser(ppr),
            ))
        // ППР, где задачи обходчика только ждут оборудование, тоже в
        // списке (решение 18.11).
        .where((entry) => entry.tasks.isNotEmpty || entry.waiting.isNotEmpty)
        .toList();

    Widget content;
    if (entries.isEmpty) {
      content = _isSyncing
          ? const SizedBox.shrink()
          : const EmptyState(
              icon: Icons.event_repeat_rounded,
              title: 'Нет задач ППР',
              hint: 'В активных ППР нет задач, назначенных на вас.',
            );
    } else {
      if (!_autoExpanded && entries.length == 1) {
        _autoExpanded = true;
        _expanded.add(entries.first.ppr.uuid);
      }

      content = ListView.builder(
        padding: const EdgeInsets.symmetric(
          vertical: AppConstants.spacingMD,
        ),
        itemCount: entries.length,
        itemBuilder: (context, index) => _PprCard(
          entry: entries[index],
          expanded: _expanded.contains(entries[index].ppr.uuid),
          onExpansionChanged: (value) {
            setState(() {
              final uuid = entries[index].ppr.uuid;
              if (value) {
                _expanded.add(uuid);
              } else {
                _expanded.remove(uuid);
              }
            });
          },
        ),
      );
    }

    return Scaffold(
      appBar: MyAppBar.build(context) as AppBar,
      body: Column(
        children: [
          if (_isSyncing) const LinearProgressIndicator(minHeight: 2),
          Expanded(child: content),
        ],
      ),
    );
  }
}

class _PprEntry {
  final Ppr ppr;
  final List<Task> tasks;

  /// Задачи обходчика, ждущие оборудование «В работе» (бэкенд `6296b61`).
  final List<PprWaitingTask> waiting;

  _PprEntry(this.ppr, this.tasks, this.waiting);
}

/// Блок одного ППР. Раскладка повторяет карточки групп на экране задач
/// оборудования: цветная полоса слева, заголовок, счётчик, ExpansionTile.
class _PprCard extends StatelessWidget {
  final _PprEntry entry;
  final bool expanded;
  final ValueChanged<bool> onExpansionChanged;

  const _PprCard({
    required this.entry,
    required this.expanded,
    required this.onExpansionChanged,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final ppr = entry.ppr;

    // Считаем задачи пользователя, а не весь ППР: задачи чужих ролей
    // обходчик не увидит никогда, и общий счётчик выглядел бы недостижимым.
    final progress = GlobalState.dataProvider.pprProgressForUser(ppr);
    final subtitleParts = <String>[
      if (ppr.statusLabel.isNotEmpty) ppr.statusLabel,
      if (progress.total > 0) 'выполнено ${progress.done} из ${progress.total}',
      if (entry.waiting.isNotEmpty)
        PprWaitingStrings.count(entry.waiting.length),
    ];

    return Card(
      margin: const EdgeInsets.symmetric(
          horizontal: AppConstants.spacingMD,
          vertical: AppConstants.spacingSM / 2 + 2),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          Positioned(
            left: 0,
            top: 0,
            bottom: 0,
            child: Container(width: 4, color: pprGroupColor),
          ),
          Padding(
            padding: const EdgeInsets.only(left: 4),
            child: ExpansionTile(
              key: PageStorageKey<String>(ppr.uuid),
              shape: const Border(),
              collapsedShape: const Border(),
              initiallyExpanded: expanded,
              tilePadding: const EdgeInsets.symmetric(
                  horizontal: AppConstants.spacingMD),
              title: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          ppr.displayTitle,
                          style: tt.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        if (subtitleParts.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            subtitleParts.join(' · '),
                            style: tt.bodySmall
                                ?.copyWith(color: cs.onSurfaceVariant),
                          ),
                        ],
                      ],
                    ),
                  ),
                  // Выданных нет — только ждущие: «0» в значке смотрелся бы
                  // как ошибка, число ждущих уже в подзаголовке.
                  if (entry.tasks.isNotEmpty)
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: cs.surfaceContainerHighest,
                      borderRadius:
                          BorderRadius.circular(AppConstants.radiusFull),
                    ),
                    child: Text(
                      '${entry.tasks.length}',
                      style: tt.labelMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
              trailing: AnimatedRotation(
                turns: expanded ? 0.5 : 0,
                duration: const Duration(milliseconds: 180),
                child: const Icon(Icons.expand_more_rounded),
              ),
              childrenPadding: const EdgeInsets.only(
                left: AppConstants.spacingMD,
                right: AppConstants.spacingMD,
                bottom: AppConstants.spacingMD,
              ),
              onExpansionChanged: onExpansionChanged,
              children: [
                ...entry.tasks.map((task) => _PprTaskItem(task: task)),
                if (entry.waiting.isNotEmpty)
                  _PprWaitingSection(tasks: entry.waiting),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Задача ППР: название периодической задачи и оборудование, по тапу —
/// переход к задачам этого оборудования, где осмотр и выполняется.
class _PprTaskItem extends StatelessWidget {
  final Task task;

  const _PprTaskItem({required this.task});

  void _openEquipment(BuildContext context) {
    final equipmentUuid = task.equipmentUuid;
    final records = GlobalState.dataProvider.inventoryRecords
        .where((record) => record.uuid == equipmentUuid)
        .toList();
    if (records.isEmpty) {
      // Оборудование удалили в вебе, а задачу обходчик уже взял — карточка
      // завершения (`isTaskEquipmentShown`). Невзятые сюда не доходят: их
      // фильтр задач не пропускает.
      final removed =
          GlobalState.dataProvider.removedTaskEquipmentByUuid(equipmentUuid);
      if (removed != null) {
        GoRouter.of(context).push('/qr_result_removed', extra: removed);
      }
      return;
    }
    // `from=ppr` — чтобы кнопка «назад» вернула на список ППР, а не на задачи.
    GoRouter.of(context).push('/details/${records.first.id}?from=ppr');
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final periodicTask = task.periodicTask;
    final scopeLabel = GlobalState.dataProvider.taskScopeLabelFor(task);

    return Padding(
      padding: const EdgeInsets.only(top: AppConstants.spacingSM),
      child: Material(
        color: cs.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppConstants.radiusMD),
          side: BorderSide(
            color: cs.outlineVariant.withValues(alpha: 0.6),
            width: 0.5,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _openEquipment(context),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
                AppConstants.spacingMD,
                AppConstants.spacingMD - 2,
                AppConstants.spacingSM,
                AppConstants.spacingMD - 2),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        periodicTask?.title ?? 'Назначенная задача',
                        style: tt.bodyLarge?.copyWith(
                          fontWeight: FontWeight.w600,
                          color: cs.onSurface,
                        ),
                      ),
                      if (periodicTask != null) ...[
                        const SizedBox(height: 2),
                        Text(
                          // Подпись «общая» или чужое направление — через
                          // точку после оборудования: одна строка, как в
                          // карточке оборудования, только с его названием.
                          [
                            periodicTask.equipment.name,
                            if (scopeLabel != null) scopeLabel,
                          ].join(' · '),
                          style: tt.bodySmall
                              ?.copyWith(color: cs.onSurfaceVariant),
                        ),
                      ],
                      // Срок — в карточке по кнопке «i»; строкой — только
                      // у задачи без карточки.
                      if (periodicTask == null) TaskDeadlineLine(task: task),
                    ],
                  ),
                ),
                if (periodicTask != null)
                  IconButton(
                    icon: const Icon(Icons.info_outline_rounded),
                    visualDensity: VisualDensity.compact,
                    color: cs.onSurfaceVariant,
                    onPressed: () => showPeriodicTaskCard(
                      context,
                      periodicTask,
                      usage: task.sparePartUsage,
                      // Причина возврата — как на экране оборудования: без
                      // неё задача ППР на доработке открывалась бы без
                      // объяснения, что исправить.
                      rework: task.isReturnedForRework ? task.access : null,
                      task: task,
                    ),
                    tooltip: 'Карточка периодической задачи',
                  ),
                Icon(Icons.chevron_right_rounded, color: cs.onSurfaceVariant),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Задачи ППР обходчика, ждущие оборудование «В работе» (бэкенд `6296b61`):
/// экземпляра у них ещё нет, выполнять нечего — поэтому строки не нажимаются,
/// а снизу подсказка, что сделать. Состояние — как в справочнике состояний.
class _PprWaitingSection extends StatelessWidget {
  final List<PprWaitingTask> tasks;

  const _PprWaitingSection({required this.tasks});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final states = GlobalState.dataProvider.equipmentState;
    return Padding(
      padding: const EdgeInsets.only(top: AppConstants.spacingMD),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            PprWaitingStrings.sectionLabel,
            style: tt.labelSmall?.copyWith(
              color: cs.onSurfaceVariant,
              letterSpacing: 0.8,
            ),
          ),
          for (final task in tasks)
            Container(
              margin: const EdgeInsets.only(top: AppConstants.spacingSM),
              padding: const EdgeInsets.symmetric(
                horizontal: AppConstants.spacingMD,
                vertical: AppConstants.spacingMD - 4,
              ),
              decoration: BoxDecoration(
                color: cs.surfaceContainerLowest,
                borderRadius: BorderRadius.circular(AppConstants.radiusMD),
                border: Border.all(
                  color: cs.outlineVariant.withValues(alpha: 0.6),
                  width: 0.5,
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.hourglass_empty_rounded,
                    size: 20,
                    color: cs.onSurfaceVariant,
                  ),
                  const SizedBox(width: AppConstants.spacingSM),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          task.title,
                          style: tt.bodyLarge?.copyWith(
                            fontWeight: FontWeight.w600,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 2),
                        ComponentPathText(
                          [
                            task.equipmentName ??
                                PprWaitingStrings.unknownEquipment,
                            if ((task.targetPath ?? '').isNotEmpty)
                              task.targetPath!,
                            if (task.equipmentState != null)
                              states?.getStateName(task.equipmentState!) ??
                                  task.equipmentState!,
                          ].join(' · '),
                          style:
                              tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          const SizedBox(height: AppConstants.spacingSM),
          Text(
            PprWaitingStrings.hint,
            style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

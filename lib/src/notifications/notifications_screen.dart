import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../global_state.dart';
import '../../settings.dart';
import '../../strings.dart';
import '../model/inventory_record.dart';
import '../model/notification.dart';
import '../model/task.dart';
import '../tasks/task_deadline.dart';
import '../utils/go_router_ext.dart';
import '../design/app_constants.dart';
import '../design/app_theme.dart';
import '../widgets/app_bottom_sheet.dart';
import '../widgets/empty_state.dart';
import '../model/announcement.dart';
import 'announcement_card.dart';
import 'announcements_service.dart';
import 'feed_order.dart';
import 'notifications_service.dart';
import 'notification_card.dart';
import 'notification_formatters.dart';

class NotificationsScreen extends StatefulWidget {
  const NotificationsScreen({super.key});

  @override
  State<NotificationsScreen> createState() => _NotificationsScreenState();
}

class _NotificationsScreenState extends State<NotificationsScreen> {
  final NotificationsService _service = NotificationsService.instance;
  final ScrollController _scrollController = ScrollController();
  Timer? _tickTimer;
  bool _hideRead = false;

  @override
  void initState() {
    super.initState();
    _hideRead = Settings.notificationsHideRead;
    _service.bootstrap();
    _scrollController.addListener(_onScroll);
    _tickTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _tickTimer?.cancel();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
    if (position.pixels >= position.maxScrollExtent - 200) {
      _service.loadMore();
    }
  }

  /// Кнопка «Обновить» и жест вниз — и уведомления, и объявления: они на
  /// одном экране, и после пропущенного сигнала обходчик иначе видел бы
  /// старые объявления. Перечитка объявлений заодно отправит отметки
  /// «прочитано», не дошедшие раньше.
  Future<void> _refresh() async {
    await Future.wait([
      _service.refreshList(),
      AnnouncementsService.instance.refresh(),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        leading: BackButton(
          // На экран попадают и с главной, и тапом по пуш-уведомлению — во
          // втором случае возвращаться некуда, поэтому запасной адрес.
          onPressed: () => GoRouter.of(context).backOr('/actions'),
        ),
        title: const Text('Уведомления'),
        actions: [
          IconButton(
            tooltip: 'Настройки уведомлений',
            icon: const Icon(Icons.settings),
            onPressed: () {
              context.push('/notifications_settings');
            },
          ),
          IconButton(
            tooltip: 'Обновить',
            icon: const Icon(Icons.refresh),
            onPressed: _refresh,
          ),
        ],
      ),
      body: Column(
        children: [
          _HeaderRow(
            unreadCount: _service.unreadCount,
            announcementsUnread: AnnouncementsService.instance.unreadCount,
            hideRead: _hideRead,
            onHideReadChanged: (v) {
              setState(() => _hideRead = v);
              Settings.notificationsHideRead = v;
            },
          ),
          Expanded(
            child: ValueListenableBuilder<bool>(
              valueListenable: _service.hasLoadedOnce,
              builder: (context, loadedOnce, _) {
                return ValueListenableBuilder<bool>(
                  valueListenable: _service.isLoading,
                  builder: (context, loading, __) {
                    return ValueListenableBuilder<List<AppNotification>>(
                      valueListenable: _service.notifications,
                      builder: (context, allItems, ___) {
                        // Объявления — карточками в том же списке, первыми
                        // (решение 19.11): только с зарегистрированной
                        // установкой, иначе они приходят карточками ленты.
                        return ValueListenableBuilder<List<Announcement>>(
                          valueListenable:
                              AnnouncementsService.instance.current,
                          builder: (context, announcements, ____) {
                            return ValueListenableBuilder<bool>(
                              valueListenable: _service.lastLoadFailed,
                              builder: (context, loadFailed, _____) {
                                return _buildBody(
                                  context,
                                  allItems: allItems,
                                  announcements: announcements,
                                  loading: loading,
                                  loadedOnce: loadedOnce,
                                  loadFailed: loadFailed,
                                  loadOffline: _service.lastLoadOffline.value,
                                );
                              },
                            );
                          },
                        );
                      },
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBody(
    BuildContext context, {
    required List<AppNotification> allItems,
    required List<Announcement> announcements,
    required bool loading,
    required bool loadedOnce,
    required bool loadFailed,
    required bool loadOffline,
  }) {
    final items =
        _hideRead ? allItems.where((n) => !n.isRead).toList() : allItems;
    // «Скрыть прочитанные» — и для объявлений: они такие же карточки.
    final notices = _hideRead
        ? announcements.where((a) => !a.isRead).toList()
        : announcements;
    final showTopProgress = loading || !loadedOnce;
    final showOfflineError =
        loadFailed && allItems.isEmpty && announcements.isEmpty;
    // Пока сервер не ответил хоть раз — верхняя полоса загрузки, а не EmptyState.
    // Также не мигаем заглушкой, если запрос вышел в полёт, но список ещё
    // пустой. Объявления уже есть (кэш) — рисуем их сразу, ленту подгрузим следом.
    Widget content;
    if (notices.isEmpty && (!loadedOnce || (loading && items.isEmpty))) {
      content = const SizedBox.shrink();
    } else if (showOfflineError) {
      content = RefreshIndicator(
        onRefresh: _refresh,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            SizedBox(height: MediaQuery.of(context).size.height * 0.1),
            EmptyState(
              icon: loadOffline
                  ? Icons.wifi_off_rounded
                  : Icons.cloud_off_rounded,
              title: loadOffline
                  ? 'Нет связи с сервером'
                  : 'Не удалось загрузить уведомления',
              hint: loadOffline
                  ? 'Проверьте подключение к сети и потяните вниз, чтобы обновить.'
                  : 'Потяните вниз или нажмите кнопку ниже, чтобы повторить.',
              action: OutlinedButton(
                onPressed: _refresh,
                child: const Text('Повторить'),
              ),
            ),
          ],
        ),
      );
    } else if (items.isEmpty && notices.isEmpty) {
      content = RefreshIndicator(
        onRefresh: _refresh,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            SizedBox(height: MediaQuery.of(context).size.height * 0.1),
            EmptyState(
              icon: _hideRead
                  ? Icons.mark_email_read_outlined
                  : Icons.notifications_none_rounded,
              title: _hideRead ? 'Всё прочитано' : 'Уведомлений пока нет',
              hint: _hideRead
                  ? 'Здесь будут появляться новые уведомления о задачах и осмотрах.'
                  : 'Уведомления о задачах и осмотрах появятся здесь.',
            ),
          ],
        ),
      );
    } else {
      content = RefreshIndicator(
        onRefresh: _refresh,
        child: ValueListenableBuilder<bool>(
          valueListenable: _service.isLoadingMore,
          builder: (context, loadingMore, ___) {
            // Объявления и уведомления — одним списком по времени, новые
            // сверху, без подъёма важных (`mergeFeed`, решение 19.11).
            final feed = mergeFeed(notices, items);
            return ListView.separated(
              controller: _scrollController,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
              itemCount: feed.length + (loadingMore ? 1 : 0),
              separatorBuilder: (_, __) => const SizedBox(height: 10),
              itemBuilder: (context, i) {
                if (i >= feed.length) {
                  return const Padding(
                    padding: EdgeInsets.symmetric(vertical: 16),
                    child: LinearProgressIndicator(minHeight: 2),
                  );
                }
                final item = feed[i];
                if (item.announcement case final announcement?) {
                  return AnnouncementCard(announcement: announcement);
                }
                final n = item.notification!;
                return NotificationCard(
                  notification: n,
                  onTap: () => _onTap(n),
                );
              },
            );
          },
        ),
      );
    }
    return Column(
      children: [
        if (showTopProgress) const LinearProgressIndicator(minHeight: 2),
        Expanded(child: content),
      ],
    );
  }

  Future<void> _onTap(AppNotification n) async {
    // Без await: карточка становится прочитанной сразу, а сервер получает
    // отметку в фоне (не дошла — служба повторит). Раньше переход ждал
    // ответа — до 8 секунд при плохой связи, — а неудача терялась молча.
    if (!n.isRead) unawaited(_service.markRead(n.uuid));
    if (!mounted) return;
    // Отцеплённое уведомление «С вас снято назначение по задаче «Проблема».»
    // (бэкенд `04a8858`): не привязано ни к оборудованию, ни к осмотру —
    // только отмечаем прочитанным, карточку деталей не открываем.
    if (n.isDetachedUnassigned) return;
    // Уведомление про ремонт ведёт прямо в карточку ремонта: показывать
    // вместо неё сводку было бы лишним шагом — обходчику нужно доработать
    // ремонт, а не прочитать о нём.
    final repairUuid = n.repairUuid;
    if (repairUuid != null) {
      // push: экран уведомлений остаётся под карточкой, «назад» вернёт к
      // списку, а не выбросит на главную.
      GoRouter.of(context).push('/repairs/$repairUuid');
      return;
    }
    _showDetail(n);
  }

  void _showDetail(AppNotification initial) {
    InventoryRecord? equipment;
    if (initial.equipmentUuid != null) {
      final matches = GlobalState.dataProvider.inventoryRecords
          .where((r) => r.uuid == initial.equipmentUuid)
          .toList();
      if (matches.isNotEmpty) equipment = matches.first;
    }
    Task? task;
    if (initial.inspectionUuid != null) {
      for (final t in GlobalState.dataProvider.taskBox.values) {
        if (t.uuid == initial.inspectionUuid) {
          task = t;
          break;
        }
      }
    }

    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      constraints: appBottomSheetConstraints(context),
      builder: (ctx) {
        final maxHeight =
            MediaQuery.sizeOf(ctx).height * kAppBottomSheetMaxHeightFactor;
        return ValueListenableBuilder<List<AppNotification>>(
          valueListenable: _service.notifications,
          builder: (ctx, items, _) {
            // Всегда читаем живой снимок из единого списка службы: так статус
            // «Новая» / «Просмотрена» в уже открытом листе обновляется тем же
            // событием прочтения, что список и счётчик (A9).
            AppNotification n = initial;
            for (final item in items) {
              if (item.uuid == initial.uuid) {
                n = item;
                break;
              }
            }
            return SafeArea(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: maxHeight),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(AppConstants.spacingMD, 0,
                      AppConstants.spacingMD, AppConstants.spacingMD),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        NotificationFormatters.typeLabel(n).toUpperCase(),
                        style: tt.labelSmall?.copyWith(
                          color: cs.onSurfaceVariant,
                          letterSpacing: 0.8,
                        ),
                      ),
                      const SizedBox(height: AppConstants.spacingSM),
                      Text(
                        n.title.isEmpty ? '—' : n.title,
                        style: tt.headlineSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: AppConstants.spacingMD),
                      Builder(builder: (_) {
                        final summary = NotificationFormatters.summaryDescription(
                            n,
                            multiline: true);
                        final desc = summary ??
                            NotificationFormatters.effectiveDescription(n);
                        if (desc.isEmpty) return const SizedBox.shrink();
                        return Padding(
                          padding: const EdgeInsets.only(
                              bottom: AppConstants.spacingMD),
                          child: Text(desc, style: tt.bodyMedium),
                        );
                      }),
                      Wrap(
                        spacing: AppConstants.spacingSM,
                        runSpacing: AppConstants.spacingSM,
                        children: [
                          _statusChip(n),
                          if (n.priorityDisplay != null &&
                              n.priorityDisplay!.isNotEmpty)
                            _priorityChip(n),
                        ],
                      ),
                      const SizedBox(height: AppConstants.spacingMD),
                      // «Исполнитель» в сводке по задачам и в отцеплённом
                      // уведомлении о снятии с проблемы не имеет смысла —
                      // скрываем.
                      if (NotificationFormatters.shouldShowExecutor(n))
                        Builder(builder: (_) {
                          final executor =
                              NotificationFormatters.executorLabel(n);
                          if (executor.isEmpty) return const SizedBox.shrink();
                          return _metaRow(Icons.person_outline, executor);
                        }),
                      Builder(builder: (_) {
                        // Для уведомлений о назначении осмотра: показываем дату
                        // создания самого осмотра (приходит в payload), а ниже
                        // — когда нам это уведомление прислали.
                        final src = NotificationFormatters.sourceCreatedAt(n);
                        final isInspection = n.notificationType ==
                                NotificationTypes.assignedInspection ||
                            n.notificationType ==
                                NotificationTypes.inspectionHighPriority;
                        if (src != null && isInspection) {
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              _metaRow(
                                Icons.event_available_rounded,
                                'Осмотр создан ${NotificationFormatters.formatDateTime(src)}',
                              ),
                              _metaRow(
                                Icons.schedule_rounded,
                                'Уведомление ${NotificationFormatters.formatDateTime(n.createdAt)}',
                              ),
                            ],
                          );
                        }
                        return _metaRow(
                          Icons.schedule_rounded,
                          'Создано ${NotificationFormatters.formatDateTime(n.createdAt)}',
                        );
                      }),
                      if (task != null) ...[
                        const SizedBox(height: AppConstants.spacingLG),
                        _sectionDivider('Задача'),
                        ..._buildTaskInfo(
                          task,
                          hideComment: n.notificationType ==
                                  NotificationTypes.assignedInspection ||
                              n.notificationType ==
                                  NotificationTypes.inspectionHighPriority,
                        ),
                      ],
                      if (equipment != null) ...[
                        const SizedBox(height: AppConstants.spacingLG),
                        _sectionDivider('Оборудование'),
                        ..._buildEquipmentInfo(equipment),
                      ] else if (!n.isDetachedUnassigned &&
                          (n.equipmentName ?? '').trim().isNotEmpty) ...[
                        const SizedBox(height: AppConstants.spacingLG),
                        _sectionDivider('Оборудование'),
                        _kv('Название', n.equipmentName!.trim()),
                      ],
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _metaRow(IconData icon, String text) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        children: [
          Icon(icon, size: 16, color: cs.onSurfaceVariant),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
            ),
          ),
        ],
      ),
    );
  }

  Widget _sectionDivider(String label) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppConstants.spacingMD),
      child: Row(
        children: [
          Text(
            label.toUpperCase(),
            style: tt.labelSmall?.copyWith(
              color: cs.onSurfaceVariant,
              letterSpacing: 0.8,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(child: Divider(color: cs.outlineVariant, thickness: 0.5)),
        ],
      ),
    );
  }

  /// Чип приоритета в детальной карточке — тот же цветной стиль, что и в
  /// общем списке (`_PriorityPill`): цвет помогает быстро сориентироваться,
  /// а раньше тут был нейтральный серый и сбивал с толку.
  Widget _priorityChip(AppNotification n) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final color = switch (n.priority) {
      'high' => cs.priorityHigh,
      'medium' => cs.priorityMedium,
      'low' => cs.priorityLow,
      _ => cs.onSurfaceVariant,
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(AppConstants.radiusSM),
        border: Border.all(color: color.withValues(alpha: 0.4), width: 0.5),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.flag_rounded, size: 14, color: color),
          const SizedBox(width: 4),
          Text(n.priorityDisplay ?? '',
              style: tt.labelSmall
                  ?.copyWith(color: color, fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }

  List<Widget> _buildTaskInfo(Task task, {bool hideComment = false}) {
    final widgets = <Widget>[];
    final pt = task.periodicTask;
    if (pt != null) {
      if (pt.title.isNotEmpty) {
        widgets.add(_kv('Название', pt.title));
      }
      if (pt.description != null && pt.description!.isNotEmpty) {
        widgets.add(_kv('Описание', pt.description!));
      }
      final periodicity = pt.resolvedPeriodicityDisplay;
      if (periodicity.isNotEmpty) {
        widgets.add(_kv('Периодичность', periodicity));
      }
      // Срок задания — по тому же правилу, что в карточке задачи
      // ([taskDeadlineValue]): замороженный `deadline_at`, у доработки срока
      // нет, у просроченного — пометка. Дату следующего запуска шаблона
      // (`nextDueAt`) больше не подставляем: у выданного задания сервер её
      // обнуляет (бэкенд `ec225a5`), а список и карточка её не показывают.
      final due = taskDeadlineValue(task, DateTime.now());
      if (due != null) {
        widgets.add(_kv(TaskDeadlineStrings.cardLabel, due));
      }
    }
    final nodeLabel = task.nodeLabel;
    if (nodeLabel != null) {
      widgets.add(_kv('Компонент', nodeLabel));
    }
    // Для уведомлений типа «Назначение осмотра» комментарий относится
    // к самому осмотру и уже выведен в карточке выше — здесь дублировать
    // не нужно.
    if (!hideComment && task.comment != null && task.comment!.isNotEmpty) {
      widgets.add(_kv('Комментарий', task.comment!));
    }
    if (task.roles.isNotEmpty) {
      widgets.add(_kv('Роли', task.roles.join(', ')));
    }
    if (widgets.isEmpty) {
      widgets.add(Text('—',
          style: TextStyle(
              color: Theme.of(context).colorScheme.onSurfaceVariant)));
    }
    return widgets;
  }

  List<Widget> _buildEquipmentInfo(InventoryRecord eq) {
    final widgets = <Widget>[
      _kv('Название', eq.name),
    ];
    if (eq.typeModel != null && eq.typeModel!.isNotEmpty) {
      widgets.add(_kv('Тип / модель', eq.typeModel!));
    }
    if (eq.serialNumber != null && eq.serialNumber!.isNotEmpty) {
      widgets.add(_kv('Серийный номер', eq.serialNumber!));
    }
    if (eq.location != null && eq.location!.isNotEmpty) {
      widgets.add(_kv('Местоположение', eq.location!));
    }
    if (eq.manufacturer != null && eq.manufacturer!.isNotEmpty) {
      widgets.add(_kv('Производитель', eq.manufacturer!));
    }
    if (eq.description != null && eq.description!.isNotEmpty) {
      widgets.add(_kv('Описание', eq.description!));
    }
    return widgets;
  }

  Widget _kv(String key, String value) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            key,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w600,
              height: 1.3,
              color: cs.onSurface,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            value,
            style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  Widget _statusChip(AppNotification n) {
    final tt = Theme.of(context).textTheme;
    final status = NotificationFormatters.effectiveStatus(n);
    final color = NotificationFormatters.statusColor(context, status);
    final label = NotificationStatuses.displayName(status);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(AppConstants.radiusSM),
        border: Border.all(color: color.withValues(alpha: 0.4), width: 0.5),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(
              color: color,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 6),
          Text(label,
              style: tt.labelSmall?.copyWith(
                color: color,
                fontWeight: FontWeight.w600,
              )),
        ],
      ),
    );
  }
}

/// Шапка над списком: слева — chip со счётчиком непрочитанных
/// («N новых», если > 0), справа — переключатель «Скрыть прочитанные».
/// Counter вынесен из AppBar title, потому что при больших числах title
/// не помещается и тайтл обрезается на узких экранах.
class _HeaderRow extends StatelessWidget {
  final ValueNotifier<int> unreadCount;

  /// Непрочитанные объявления — в том же «N новых»: они карточки того же
  /// списка (решение 19.11).
  final ValueNotifier<int> announcementsUnread;
  final bool hideRead;
  final ValueChanged<bool> onHideReadChanged;

  const _HeaderRow({
    required this.unreadCount,
    required this.announcementsUnread,
    required this.hideRead,
    required this.onHideReadChanged,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Material(
      color: cs.surface,
      child: Container(
        decoration: BoxDecoration(
          border:
              Border(bottom: BorderSide(color: cs.outlineVariant, width: 0.5)),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
              AppConstants.spacingMD, 6, AppConstants.spacingSM, 4),
          child: Row(
            children: [
              AnimatedBuilder(
                animation: Listenable.merge([unreadCount, announcementsUnread]),
                builder: (context, _) {
                  final count = unreadCount.value + announcementsUnread.value;
                  if (count <= 0) {
                    return Text(
                      'Все прочитаны',
                      style:
                          tt.labelMedium?.copyWith(color: cs.onSurfaceVariant),
                    );
                  }
                  return Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: cs.primaryContainer,
                      borderRadius:
                          BorderRadius.circular(AppConstants.radiusFull),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 6,
                          height: 6,
                          decoration: BoxDecoration(
                            color: cs.primary,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          '$count новых',
                          style: tt.labelMedium?.copyWith(
                            color: cs.onPrimaryContainer,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Align(
                  alignment: Alignment.centerRight,
                  child: Text(
                    'Скрыть прочитанные',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                  ),
                ),
              ),
              const SizedBox(width: 4),
              Switch(
                value: hideRead,
                onChanged: onHideReadChanged,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

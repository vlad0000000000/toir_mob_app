import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:qr_scan_industry/src/update_manager.dart';
import '../../global_state.dart';
import '../../src/data/data_provider.dart';
import '../../src/data/sync_report.dart';
import '../../src/design/app_constants.dart';
import '../../src/design/app_theme.dart';
import '../../src/app_bar/app_bar.dart';
import '../../src/notifications/announcements_service.dart';
import '../../src/notifications/notifications_service.dart';
import '../../src/notifications/push/push_notifications_controller.dart';
import '../../src/widgets/info_dialog.dart';
import '../../src/utils/go_router_ext.dart';
import '../../strings.dart';
import '../../settings.dart';
import '../widgets/app_bottom_sheet.dart';
import '../widgets/no_access.dart';
import '../widgets/account_data_banner.dart';
import '../widgets/support_status_banner.dart';
import '../model/inventory_record.dart';
import '../model/pending_repair.dart';
import '../model/usage_update.dart';
import '../repairs/repair_camera_draft.dart';
import '../repairs/repair_delete_dialog.dart';
import 'inspection_camera_draft.dart';
import 'rejected_problem_reports_sheet.dart';
import 'scan_conflict_screen.dart';

/// Главный hub-экран: hero-карточка «Сканировать», ряд вторичных действий,
/// сворачиваемый раздел «Сервис» для редко используемых операций.
class QRActions extends StatefulWidget {
  const QRActions({super.key});

  @override
  State<QRActions> createState() => _QRActionsState();
}

class _QRActionsState extends State<QRActions> {
  bool _serviceExpanded = false;

  /// Экран разрешения конфликта уже открыт — второй поверх не открываем.
  bool _conflictOpen = false;

  /// Диалог предупреждения о восстановлении хранилища уже открыт.
  static bool _recoveryDialogOpen = false;

  /// Осмотры, разбор которых обходчик уже открывал и закрыл не решив.
  /// Хранится за сессию экрана: после перезапуска конфликт покажется снова.
  final Set<String> _seenConflicts = {};

  @override
  void initState() {
    super.initState();
    GlobalState.dataProvider.rejectedScansCount
        .addListener(_onRejectedCountChanged);
    // Роль меняют во время работы, и профиль перечитывается фоном раз в
    // минуту: замки на плитках должны появляться и сниматься без ухода с
    // главной.
    GlobalState.dataProvider.accessProfile.addListener(_onAccessChanged);
    if (GlobalState.isAuthorized) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        NotificationsService.instance.bootstrap();
        // Страховка: после свежей установки логин мог не дотянуть до
        // запуска foreground-сервиса (race с навигацией и т. п.). Поднимаем
        // сервис, если он не запущен. Запрос разрешения на уведомления
        // отсюда не показывается: его задают только вход и настройки
        // уведомлений, а здесь без разрешения сервис просто не стартует.
        PushNotificationsController.instance.ensureRunning();
        // Сначала показываем предупреждение о потере записей очереди (если
        // было), и только после его явного подтверждения — снимаем отметку
        // (не трогая карантин вложений A2) и открываем разбор конфликта.
        final dp = GlobalState.dataProvider;
        final recoveryEvents = dp.pendingStorageRecoveryEvents;
        final recoveryNotice = dp.peekStorageRecoveryNotice();
        if (recoveryNotice != null && mounted && !_recoveryDialogOpen) {
          _recoveryDialogOpen = true;
          try {
            await showInfoDialog(
              context,
              icon: Icons.warning_amber_rounded,
              tone: DialogTone.warning,
              title: 'Хранилище очередей восстановлено',
              body: recoveryNotice,
              barrierDismissible: false,
            );
            await dp.acknowledgeStorageRecoveryEvents(
              recoveryEvents.map((e) => e.id),
            );
          } finally {
            _recoveryDialogOpen = false;
          }
        }
        if (!mounted) return;
        if (_resumeCameraDraftIfNeeded()) return;
        _openConflict();
      });
      _refreshPpr();
    }
  }

  @override
  void dispose() {
    GlobalState.dataProvider.rejectedScansCount
        .removeListener(_onRejectedCountChanged);
    GlobalState.dataProvider.accessProfile.removeListener(_onAccessChanged);
    super.dispose();
  }

  bool _resumeCameraDraftIfNeeded() {
    final dp = GlobalState.dataProvider;
    final router = GoRouter.maybeOf(context);
    if (router == null) return false;

    final draft = InspectionCameraDraftStore.load(
      dp.stringBox,
      accountScope: dp.activeAccountScope,
    );
    if (draft != null) {
      if (draft.removedEquipment) {
        final machine = dp.removedTaskEquipmentByUuid(draft.equipmentUuid) ??
            InventoryRecord(
              id: 0,
              uuid: draft.equipmentUuid,
              name: draft.removedEquipmentName ?? '',
              typeModel: null,
              serialNumber: null,
            );
        router.push('/qr_result_removed', extra: machine);
        return true;
      }
      final matches = dp.inventoryRecords
          .where((r) => r.uuid == draft.equipmentUuid)
          .toList();
      if (matches.isEmpty) {
        InspectionCameraDraftStore.clear(
          dp.stringBox,
          accountScope: dp.activeAccountScope,
        );
      } else {
        // Возвращаемся именно в форму осмотра (/qr_result), а не в карточку
        // оборудования (/details/:id), чтобы _restoreCameraDraftIfNeeded()
        // подхватил кадр из retrieveLostData() и поля формы (A1).
        router.push('/qr_result', extra: matches.first);
        return true;
      }
    }

    final repairDraft = RepairCameraDraftStore.load(
      dp.stringBox,
      accountScope: dp.activeAccountScope,
    );
    if (repairDraft != null) {
      final draftLocalId = repairDraft.draftLocalId;
      if (draftLocalId != null && draftLocalId.isNotEmpty) {
        if (dp.pendingRepairBox.containsKey(draftLocalId)) {
          router.push('/repair_draft/$draftLocalId');
          return true;
        }
        final withoutComponentId =
            PendingRepair.withoutComponentId(draftLocalId);
        if (dp.pendingRepairBox.containsKey(withoutComponentId)) {
          router.push('/repair_draft/$withoutComponentId');
          return true;
        }
        final completedServerUuid = dp.completedDraftServerUuid(draftLocalId) ??
            dp.completedDraftServerUuid(withoutComponentId);
        if (completedServerUuid != null && completedServerUuid.isNotEmpty) {
          router.push('/repairs/$completedServerUuid');
          return true;
        }
      }
      if (repairDraft.repairUuid.isNotEmpty) {
        router.push('/repairs/${repairDraft.repairUuid}');
        return true;
      }
      RepairCameraDraftStore.clear(
        dp.stringBox,
        accountScope: dp.activeAccountScope,
      );
    }
    return false;
  }

  void _onAccessChanged() {
    if (mounted) setState(() {});
  }

  // Разделы открываются через push, а не сбросом стека: хаб остаётся под
  // ними, и «назад» из любого раздела возвращает сюда сам, без явного адреса.

  void _onScan() {
    GlobalState.dataProvider.mainSync();
    _openSection('/qr_scanner');
  }

  void _onInspection() {
    GlobalState.dataProvider.mainSync();
    _openSection('/problems');
  }

  void _onTasks() {
    GlobalState.allowSyncMainOnce = true;
    _openSection('/tasks');
  }

  void _onPpr() {
    GlobalState.allowSyncMainOnce = true;
    // Как и остальные разделы — push через _openSection, а не сброс стека:
    // хаб остаётся под экраном ППР, «назад» возвращает сюда сам, а на
    // обратном пути проверяется, не отклонила ли очередь осмотр, пока
    // обходчик был в разделе.
    _openSection('/ppr');
  }

  /// Кнопка «ППР» появляется, только когда есть ППР «В работе», — поэтому
  /// при заходе на главный экран подтягиваем актуальный список ППР.
  /// При выключенном фича-флаге `syncPpr()` в сеть не ходит.
  Future<void> _refreshPpr() async {
    if (!GlobalState.isAuthorized) return;
    await GlobalState.dataProvider.syncPpr();
    await GlobalState.dataProvider.syncPprInspections();
    if (mounted) setState(() {});
  }

  void _onNotifications() {
    _openSection('/notifications');
  }

  void _onSpareParts() {
    _openSection('/spare_parts');
  }

  void _onRepairs() {
    _openSection('/repairs');
  }

  Future<void> _onSync() async {
    // Синхронизация уже идёт — нажатие молча игнорируем: иконка и так
    // крутится, а окно с результатом покажет тот вызов, что её запустил.
    if (GlobalState.dataProvider.manualSyncRunning.value) return;
    final SyncReport report;
    try {
      report = await GlobalState.dataProvider.syncDataAndScans();
    } catch (_) {
      if (!mounted) return;
      showInfoDialog(
        context,
        icon: Icons.error_outline_rounded,
        tone: DialogTone.error,
        title: DialogStrings.syncUnexpectedError,
      );
      return;
    }
    if (!mounted) return;
    if (report.noConnection) {
      showInfoDialog(
        context,
        icon: Icons.cloud_off_rounded,
        tone: DialogTone.warning,
        title: DialogStrings.syncNoConnection,
      );
      return;
    }
    final troubles = report.troubles;
    if (troubles.isEmpty) {
      showInfoDialog(
        context,
        icon: Icons.cloud_done_rounded,
        tone: DialogTone.success,
        title: report.scansWereQueued
            ? DialogStrings.syncScansDone
            : DialogStrings.syncAllDone,
      );
      return;
    }
    // Отказ сервера — красным: само не уйдёт. Временный сбой — оранжевым.
    final rejected = troubles.any((trouble) => trouble.rejected);
    final icon = rejected
        ? Icons.report_gmailerrorred_rounded
        : Icons.sync_problem_rounded;
    final tone = rejected ? DialogTone.error : DialogTone.warning;
    // Ремонты и отклонённые осмотры/наработка/заявки разбираются по кнопке
    // прямо из окна синхронизации, а не только словами.
    final opensRepairs = troubles.any((trouble) => trouble.opensRepairs);
    final opensScans = troubles.any((trouble) => trouble.opensScans);
    final opensProblemReports =
        troubles.any((trouble) => trouble.opensProblemReports);
    // Работа версии ограничена (бэкенд `811c4dc`) — главная кнопка RuStore:
    // без обновления новых задач не будет. Итог отправки — строкой под
    // текстом, если всё ушло.
    final storeUri =
        troubles.any((trouble) => trouble.opensStore) ? report.storeUri : null;
    final note = report.sentNote;
    Future<void> openScansResolution() async {
      if (GlobalState.dataProvider.rejectedScans.isNotEmpty) {
        await _onRejectedScans();
      } else if (GlobalState.dataProvider.rejectedUsage.isNotEmpty) {
        await _onRejectedUsage();
      }
    }

    final actionCount = (storeUri != null ? 1 : 0) +
        (opensRepairs ? 1 : 0) +
        (opensScans ? 1 : 0) +
        (opensProblemReports ? 1 : 0);

    Future<void> show(
        {String? body, Widget? content, required String title}) async {
      if (storeUri != null || actionCount > 1) {
        // Несколько целевых действий — показываем явные кнопки в одном окне.
        final choice = await showDialog<String>(
          context: context,
          builder: (ctx) {
            var primaryUsed = storeUri != null;
            Widget makeButton(String label, String result) {
              if (!primaryUsed) {
                primaryUsed = true;
                return DialogPrimaryButton(
                  label: label,
                  onPressed: () => Navigator.of(ctx).pop(result),
                );
              }
              return DialogSecondaryButton(
                label: label,
                onPressed: () => Navigator.of(ctx).pop(result),
              );
            }

            return InfoDialog(
              icon: icon,
              tone: tone,
              title: title,
              body: body,
              content: content,
              note: note,
              actions: [
                if (storeUri != null)
                  DialogPrimaryButton(
                    label: MobileSupportStrings.openStore,
                    icon: Icons.arrow_circle_up_rounded,
                    onPressed: () => Navigator.of(ctx).pop('store'),
                  ),
                if (opensRepairs)
                  makeButton(DialogStrings.syncOpenRepairs, 'repairs'),
                if (opensScans)
                  makeButton(DialogStrings.syncResolveScans, 'scans'),
                if (opensProblemReports)
                  makeButton(
                    DialogStrings.syncResolveProblemReports,
                    'problem_reports',
                  ),
                DialogSecondaryButton(
                  label: DialogStrings.syncGotIt,
                  onPressed: () => Navigator.of(ctx).pop(),
                ),
              ],
            );
          },
        );
        if (!mounted) return;
        if (choice == 'store' && storeUri != null) {
          await openStoreLink(context, storeUri);
        } else if (choice == 'repairs') {
          _onRepairs();
        } else if (choice == 'scans') {
          await openScansResolution();
        } else if (choice == 'problem_reports') {
          await _onRejectedProblemReports();
        }
        return;
      }
      if (actionCount == 0) {
        await showInfoDialog(
          context,
          icon: icon,
          tone: tone,
          title: title,
          body: body,
          content: content,
          note: note,
        );
        return;
      }
      final confirmLabel = opensRepairs
          ? DialogStrings.syncOpenRepairs
          : opensScans
              ? DialogStrings.syncResolveScans
              : DialogStrings.syncResolveProblemReports;
      final open = await showConfirmDialog(
        context,
        icon: icon,
        tone: tone,
        title: title,
        body: body,
        content: content,
        confirmLabel: confirmLabel,
        cancelLabel: DialogStrings.syncGotIt,
      );
      if (open && mounted) {
        if (opensRepairs) {
          _onRepairs();
        } else if (opensScans) {
          await openScansResolution();
        } else if (opensProblemReports) {
          await _onRejectedProblemReports();
        }
      }
    }

    if (troubles.length == 1) {
      final trouble = troubles.single;
      await show(title: trouble.title, body: trouble.body);
      return;
    }
    // Не ушло сразу несколько видов данных — перечисляем все, а не первое
    // по порядку: раньше при застрявших осмотрах и заявках окно называло
    // только осмотры.
    final tt = Theme.of(context).textTheme;
    await show(
      title: DialogStrings.syncSeveralFailedTitle,
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final (index, trouble) in troubles.indexed) ...[
            if (index > 0) const SizedBox(height: AppConstants.spacingMD),
            Text(
              trouble.title,
              style: tt.titleSmall?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 2),
            Text(trouble.body, style: tt.bodyMedium),
          ],
        ],
      ),
    );
  }

  Future<void> _onResetScans() async {
    final provider = GlobalState.dataProvider;
    final count = provider.myQueuedScansCount + provider.myStagedScansCount;
    if (count == 0) {
      showInfoDialog(
        context,
        icon: Icons.info_outline_rounded,
        tone: DialogTone.info,
        title: DialogStrings.resetScansEmpty,
      );
      return;
    }
    final confirmed = await showConfirmDialog(
      context,
      icon: Icons.delete_outline_rounded,
      tone: DialogTone.error,
      title: DialogStrings.resetScansTitle,
      body: DialogStrings.resetScansBody(count),
      note: RepairStrings.deleteIrreversible,
      noteTinted: true,
      confirmLabel: DialogStrings.resetScansConfirm,
      confirmIcon: Icons.delete_outline_rounded,
      destructive: true,
      cancelLabel: RepairStrings.cancel,
    );
    if (!confirmed || !mounted) return;
    // Только свои: неотправленные осмотры другого аккаунта на этом телефоне
    // ждут его входа (п. 1.5 отчёта).
    final waitSync = await provider.deleteMyScans();
    GlobalState.dataProvider.refreshRejectedScansCount();
    // Очередь опустела — задачи снова должны стать активными. Без сброса
    // кэша они остались бы скрытыми до первого захода в «Задачи».
    GlobalState.dataProvider.invalidateScanTaskCache();
    if (!mounted) return;
    showInfoDialog(
      context,
      icon: Icons.check_circle_outline_rounded,
      tone: DialogTone.success,
      title: DialogStrings.scansReset,
      // Часть задач удаляла прошлая версия — вернёт только синхронизация.
      body: waitSync > 0 ? DialogStrings.tasksReturnAfterSync : null,
    );
  }

  /// Разбор отклонённого осмотра по тапу на полосе. Показывает даже то, что
  /// обходчик уже закрывал не решив, — в отличие от автоматического показа.
  Future<void> _onRejectedScans() => _openConflict(force: true);

  /// Разбор отклонённой наработки.
  ///
  /// Не экран, а лист: правь тут нечего — наработка это одно число, которое
  /// сервер отказался принять. Выбор только между «повторить» (причину
  /// устранили на сервере) и «удалить» (снять показание заново при следующем
  /// сканировании).
  ///
  /// Сам по себе, без тапа, этот лист не всплывает — в отличие от конфликта
  /// осмотра. Отклонённая наработка больше ничего не блокирует, поэтому
  /// вырывать обходчика из его дел ради неё незачем: полоса подождёт.
  Future<void> _onRejectedUsage() async {
    await showAppModalSheet<void>(
      context,
      isDismissible: true,
      enableDrag: true,
      child: const _RejectedUsageSheet(),
    );
    if (!mounted) return;
    setState(() {});
  }

  Future<void> _onRejectedProblemReports() async {
    await showAppModalSheet<void>(
      context,
      isDismissible: true,
      enableDrag: true,
      child: const RejectedProblemReportsSheet(),
    );
  }

  Future<void> _onUnownedLegacyQueue() async {
    final dp = GlobalState.dataProvider;
    final summary = dp.unownedLegacyQueueSummary();
    if (!summary.requiresRecovery) return;
    final breakdown = summary.describeBreakdown();
    final confirmed = await showConfirmDialog(
      context,
      icon: Icons.restore_page_outlined,
      tone: DialogTone.warning,
      title: 'Требуется восстановление очереди',
      body: 'Найдены неотправленные записи прошлой версии без указанного '
          'владельца ($breakdown).\n\n'
          'Они не отправляются автоматически, чтобы чужие данные не ушли от '
          'вашего имени. Подтвердите принадлежность, только если эти записи '
          'создавали вы на этом устройстве.',
      confirmLabel: 'Это мои записи — восстановить',
      confirmIcon: Icons.check_circle_outline_rounded,
      cancelLabel: 'Оставить',
    );
    if (!confirmed || !mounted) return;
    final claimed = await dp.claimUnownedLegacyQueueRecords(
      confirmedByUser: true,
    );
    if (!mounted) return;
    if (claimed > 0) {
      await showInfoDialog(
        context,
        icon: Icons.check_circle_outline_rounded,
        tone: DialogTone.success,
        title: 'Записи восстановлены',
        body: 'Привязано к вашему аккаунту: $claimed. Они будут отправлены '
            'при следующей синхронизации.',
      );
    }
  }

  void _onRejectedCountChanged() => _openConflict();

  /// Открывает разбор конфликта, если он есть и мы сейчас на главной.
  ///
  /// Только на главной: отказ приходит из фоновой очереди в произвольный
  /// момент, и экран, всплывший поверх формы осмотра, стёр бы уже введённое
  /// или сбил сканирование. Пока обходчик в другом разделе, конфликт ждёт
  /// полосой наверху и откроется, как только тот вернётся сюда.
  ///
  /// [force] — открыть по явному тапу, минуя [_seenConflicts].
  Future<void> _openConflict({bool force = false}) async {
    if (!mounted) return;
    final rejected = GlobalState.dataProvider.rejectedScans;
    // Если осмотр сняли с отказа (нажали «Повторить»), забываем его в
    // `_seenConflicts`: если обходчик вышел кнопкой «Назад» до ответа сервера,
    // а сервер отказал снова, экран конфликта честно откроется повторно.
    _seenConflicts.retainAll(rejected.map((scan) => scan.key()));
    if (_conflictOpen) return;
    final route = ModalRoute.of(context);
    if (route == null || !route.isCurrent) return;

    // Закрытый без решения конфликт сам больше не всплывает: иначе экран
    // открывался бы заново сразу после «назад», и выйти было бы нельзя.
    // Полоса при этом остаётся, и по ней он открывается снова.
    final pending = force
        ? rejected
        : rejected
            .where((scan) => !_seenConflicts.contains(scan.key()))
            .toList();
    if (pending.isEmpty) return;

    final scan = pending.first;
    _seenConflicts.add(scan.key());
    _conflictOpen = true;
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => ScanConflictScreen(scan: scan),
    ));
    _conflictOpen = false;
    final stillRejected = GlobalState.dataProvider.scanBox
            .get(scan.key())
            ?.isRejected ??
        false;
    if (stillRejected) {
      _seenConflicts.add(scan.key());
    } else {
      _seenConflicts.remove(scan.key());
    }
    if (!mounted) return;
    // Отклонённых могло накопиться несколько — разбираем по одному.
    _openConflict();
  }

  /// Переход в раздел с проверкой конфликта на обратном пути: пока обходчик
  /// был в сканере, очередь могла получить отказ.
  Future<void> _openSection(String location) async {
    await GoRouter.of(context).push(location);
    if (!mounted) return;
    _openConflict();
  }

  Future<void> _onInfo() async {
    PackageInfo? packageInfo;
    try {
      packageInfo = await PackageInfo.fromPlatform();
    } catch (_) {}
    final serverAccess =
        (await GlobalState.hasConnectionToServer) ? 'доступен' : 'не доступен';
    GlobalState.dataProvider.refreshQueueIndicators();
    if (!mounted) return;
    // Сводка строится реактивно из единого источника `queueIndicators` (A6):
    // при добавлении, переходе «в полёт», отказе сети или доставке шторка
    // обновляется прямо на глазах, без повторного входа в раздел.
    showAppModalSheet<void>(
      context,
      expand: false,
      child: _InfoSheet(
        serverAccess: serverAccess,
        appName: packageInfo?.appName ?? '',
        packageName: packageInfo?.packageName ?? '',
        version: packageInfo?.version ?? '',
        buildNumber: packageInfo?.buildNumber ?? '',
      ),
    );
  }

  void _onSettings() {
    showAppModalSheet<void>(
      context,
      expand: false,
      child: const _SettingsSheet(),
    );
  }

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      UpdateManager.checkForUpdate(context);
    });

    final allowRequestsWithoutQr =
        GlobalState.dataProvider.company?.allowRequestsWithoutQr ?? false;
    // Недоступное по роли не прячем — плитка с замком и объяснением по
    // нажатию (решение продукта, см. `SectionAccess`).
    final access = GlobalState.dataProvider.sectionAccess;

    return Scaffold(
      appBar: MyAppBar.build(context) as AppBar,
      body: ListView(
        padding: const EdgeInsets.fromLTRB(
          AppConstants.spacingMD,
          AppConstants.spacingMD,
          AppConstants.spacingMD,
          AppConstants.spacingXL,
        ),
        children: [
          // Полоса стоит первой намеренно: отклонённый осмотр больше никто
          // не отправит сам, и обходчик должен увидеть это до того, как уйдёт
          // сканировать следующее оборудование.
          ValueListenableBuilder<int>(
            valueListenable: GlobalState.dataProvider.rejectedScansCount,
            builder: (context, count, _) => count == 0
                ? const SizedBox.shrink()
                : Padding(
                    padding:
                        const EdgeInsets.only(bottom: AppConstants.spacingMD),
                    child: _RejectedScansBanner(
                      title: ScanQueueStrings.rejectedTitle,
                      count: count,
                      countLabel: ScanQueueStrings.rejectedCount,
                      onTap: _onRejectedScans,
                    ),
                  ),
          ),
          // Вторая полоса — отклонённая наработка. Отдельно от осмотров,
          // потому что и разбор другой: у осмотра правят расход ЗИП, у
          // наработки выбор только между «повторить» и «удалить».
          ValueListenableBuilder<int>(
            valueListenable: GlobalState.dataProvider.rejectedUsageCount,
            builder: (context, count, _) => count == 0
                ? const SizedBox.shrink()
                : Padding(
                    padding:
                        const EdgeInsets.only(bottom: AppConstants.spacingMD),
                    child: _RejectedScansBanner(
                      title: UsageQueueStrings.rejectedTitle,
                      count: count,
                      countLabel: UsageQueueStrings.rejectedCount,
                      onTap: _onRejectedUsage,
                    ),
                  ),
          ),
          // Третья — отклонённые заявки «Проблема»: фон их не повторяет, и
          // без полосы обходчик не узнал бы, что задача для администратора
          // не создалась. Счётчик обновляется при запуске и сразу после
          // фонового отказа.
          ValueListenableBuilder<int>(
            valueListenable:
                GlobalState.dataProvider.rejectedProblemReportsCount,
            builder: (context, count, _) => count == 0
                ? const SizedBox.shrink()
                : Padding(
                    padding:
                        const EdgeInsets.only(bottom: AppConstants.spacingMD),
                    child: _RejectedScansBanner(
                      title: ProblemReportStrings.rejectedTitle,
                      count: count,
                      countLabel: ProblemReportStrings.rejectedCount,
                      onTap: _onRejectedProblemReports,
                    ),
                  ),
          ),
          // Четвёртая — неназначенные записи прошлой версии (A4): требуют
          // явного подтверждения принадлежности перед отправкой.
          ValueListenableBuilder<int>(
            valueListenable: GlobalState.dataProvider.unownedLegacyQueueCount,
            builder: (context, count, _) => count == 0
                ? const SizedBox.shrink()
                : Padding(
                    padding:
                        const EdgeInsets.only(bottom: AppConstants.spacingMD),
                    child: _RejectedScansBanner(
                      title: 'Требуется восстановление очереди',
                      count: count,
                      countLabel: (n) => 'Неназначенных записей: $n',
                      onTap: _onUnownedLegacyQueue,
                    ),
                  ),
          ),
          // Поддержка версии — после полос отклонённого: те о данных,
          // которые сами уже не уйдут, эта — о самом приложении. Над
          // кнопками разделов (решение 18.11).
          const SupportStatusBanner(),
          // Учётка ни разу не синхронизировалась на этом телефоне — без
          // связи у неё нет ни оборудования, ни задач (решение 30.11.2026).
          const AccountDataBanner(),
          _PrimaryActionCard(
            icon: Icons.qr_code_scanner_rounded,
            title: Strings.scanner,
            subtitle: 'Откройте камеру и наведите на QR-код оборудования',
            onTap: _onScan,
            lockedWhat: access.scanner ? null : AccessStrings.scanner,
          ),
          const SizedBox(height: AppConstants.spacingMD),
          // Четыре квадратные плитки сеткой 2×2. Порядок читается слева
          // направо, сверху вниз: Задачи, Ремонты, ЗИП, Уведомления.
          Row(
            children: [
              Expanded(
                child: _SecondaryActionCard(
                  icon: Icons.checklist_rounded,
                  label: Strings.tasks,
                  onTap: _onTasks,
                  lockedWhat: access.tasks ? null : AccessStrings.tasks,
                ),
              ),
              const SizedBox(width: AppConstants.spacingMD),
              Expanded(
                child: ValueListenableBuilder<int>(
                  valueListenable: GlobalState.dataProvider.activeRepairsCount,
                  builder: (context, count, _) {
                    final provider = GlobalState.dataProvider;
                    final hasOwnUnsentRepairs =
                        provider.pendingRepairs.isNotEmpty ||
                            provider.myPendingRepairUpdates.isNotEmpty;
                    return _SecondaryActionCard(
                      icon: Icons.handyman_outlined,
                      label: 'Ремонты',
                      onTap: _onRepairs,
                      badgeCount: count,
                      // Если право на ремонты сняли, но у обходчика остались
                      // собственные неотправленные черновики или правки,
                      // оставляем плитку открытой для их разбора и удаления.
                      lockedWhat: (access.repairs || hasOwnUnsentRepairs)
                          ? null
                          : AccessStrings.repairs,
                    );
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: AppConstants.spacingMD),
          Row(
            children: [
              Expanded(
                child: _SecondaryActionCard(
                  icon: Icons.inventory_2_outlined,
                  iconAsset: 'assets/images/spare_parts.svg',
                  label: 'ЗИП',
                  onTap: _onSpareParts,
                  lockedWhat:
                      access.spareParts ? null : AccessStrings.spareParts,
                ),
              ),
              const SizedBox(width: AppConstants.spacingMD),
              Expanded(
                child: access.notifications
                    ? _NotificationsCard(onTap: _onNotifications)
                    // Без права уведомлений не будет вовсе — и счётчик
                    // непрочитанных рисовать незачем: обычная плитка с замком.
                    : _SecondaryActionCard(
                        icon: Icons.notifications_outlined,
                        label: 'Уведомления',
                        onTap: _onNotifications,
                        lockedWhat: AccessStrings.notifications,
                      ),
              ),
            ],
          ),
          if (GlobalState.dataProvider.hasPprInProgressWithTasks) ...[
            const SizedBox(height: AppConstants.spacingMD),
            _SecondaryActionCard(
              icon: Icons.event_repeat_rounded,
              iconAsset: 'assets/images/ppr.svg',
              label: 'ППР',
              onTap: _onPpr,
              fullWidth: true,
            ),
          ],
          if (allowRequestsWithoutQr) ...[
            const SizedBox(height: AppConstants.spacingMD),
            _SecondaryActionCard(
              icon: Icons.warehouse_outlined,
              label: 'Осмотр оборудования или ТМЦ',
              onTap: _onInspection,
              fullWidth: true,
              lockedWhat: access.inspection ? null : AccessStrings.inspection,
            ),
          ],
          const SizedBox(height: AppConstants.spacingXL),
          ValueListenableBuilder<bool>(
            valueListenable: GlobalState.dataProvider.manualSyncRunning,
            builder: (context, syncing, _) => _ServiceSection(
              expanded: _serviceExpanded,
              busy: syncing,
              onToggle: (v) {
                setState(() => _serviceExpanded = v);
                if (v &&
                    Settings.onboardingInProgress &&
                    Settings.onboardingStep == 5) {
                  GoRouter.of(context)
                      .clearStackAndNavigate('/onboarding_video');
                }
              },
              items: [
                _ServiceItem(
                  icon: Icons.sync_rounded,
                  label: syncing ? 'Синхронизация…' : Strings.syncData,
                  onTap: _onSync,
                  busy: syncing,
                ),
                _ServiceItem(
                  icon: Icons.delete_outline_rounded,
                  label: 'Сбросить осмотры',
                  onTap: _onResetScans,
                  destructive: true,
                ),
                _ServiceItem(
                  icon: Icons.info_outline_rounded,
                  label: 'Информация',
                  onTap: _onInfo,
                ),
                _ServiceItem(
                  icon: Icons.settings_outlined,
                  label: 'Настройки',
                  onTap: _onSettings,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────
// Hero scan card
// ─────────────────────────────────────────────────────────────────────────
class _PrimaryActionCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  /// Заперто по роли — к чему нет доступа (`AccessStrings`). `null` —
  /// доступно.
  final String? lockedWhat;

  const _PrimaryActionCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.lockedWhat,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final what = lockedWhat;
    if (what != null) return _buildLocked(context, what);
    return Material(
      color: cs.primary,
      borderRadius: BorderRadius.circular(AppConstants.radiusLG),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(AppConstants.spacingLG),
          child: Row(
            children: [
              Container(
                width: 64,
                height: 64,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: cs.onPrimary.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(AppConstants.radiusMD),
                ),
                child: Icon(icon, color: cs.onPrimary, size: 36),
              ),
              const SizedBox(width: AppConstants.spacingMD),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: tt.titleLarge?.copyWith(
                        color: cs.onPrimary,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      subtitle,
                      style: tt.bodySmall?.copyWith(
                        color: cs.onPrimary.withValues(alpha: 0.85),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppConstants.spacingSM),
              Icon(Icons.arrow_forward_rounded, color: cs.onPrimary),
            ],
          ),
        ),
      ),
    );
  }

  /// Запертая главная карточка — нейтральной заливкой вместо зелёной: яркий
  /// призыв «сканируйте» к недоступному действию сбивал бы с толку.
  Widget _buildLocked(BuildContext context, String what) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Material(
      color: cs.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(AppConstants.radiusLG),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => showNoAccessDialog(context, what),
        child: Padding(
          padding: const EdgeInsets.all(AppConstants.spacingLG),
          child: Row(
            children: [
              Container(
                width: 64,
                height: 64,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: cs.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(AppConstants.radiusMD),
                ),
                child: Icon(icon, color: cs.onSurfaceVariant, size: 36),
              ),
              const SizedBox(width: AppConstants.spacingMD),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: tt.titleLarge?.copyWith(
                        color: cs.onSurfaceVariant,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      AccessStrings.locked,
                      style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppConstants.spacingSM),
              const NoAccessIcon(size: 24),
            ],
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────
// Secondary action tiles
// ─────────────────────────────────────────────────────────────────────────
class _SecondaryActionCard extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool fullWidth;

  /// Необязательный SVG вместо Material-иконки — для разделов, у которых
  /// значок задан веб-админкой и должен совпадать с ней.
  ///
  /// `spare_parts.svg` — это иконка `Boxes` из lucide (ISC), ровно та же, что
  /// стоит у пункта «ЗИП» в `sampo_smart_frontend/src/widgets/Layout/config.ts`.
  /// Контуры скопированы из lucide-react без изменений; Material-аналога с
  /// такой формой нет.
  final String? iconAsset;

  /// Счётчик справа (только в режиме [fullWidth]). Ноль — badge не рисуется.
  final int badgeCount;

  /// Заперто по роли — к чему нет доступа (`AccessStrings`). `null` —
  /// доступно. Запертая плитка остаётся на месте и нажимается: объясняет,
  /// почему не открывается.
  final String? lockedWhat;

  const _SecondaryActionCard({
    required this.icon,
    required this.label,
    required this.onTap,
    this.fullWidth = false,
    this.iconAsset,
    this.badgeCount = 0,
    this.lockedWhat,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final what = lockedWhat;
    final locked = what != null;
    // Счётчик у запертого раздела не показываем: открыть его всё равно нельзя.
    final badgeCount = locked ? 0 : this.badgeCount;
    final onTap = locked ? () => showNoAccessDialog(context, what) : this.onTap;
    final labelStyle = locked
        ? tt.titleMedium?.copyWith(color: cs.onSurfaceVariant)
        : tt.titleMedium;
    return Material(
      color: cs.surfaceContainerLow,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: cs.outlineVariant, width: 0.5),
        borderRadius: BorderRadius.circular(AppConstants.radiusLG),
      ),
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(AppConstants.spacingMD),
          child: fullWidth
              ? Row(
                  children: [
                    _IconCircle(
                        icon: icon, assetPath: iconAsset, muted: locked),
                    const SizedBox(width: AppConstants.spacingMD),
                    Expanded(
                      child: Text(
                        label,
                        style: labelStyle,
                      ),
                    ),
                    if (badgeCount > 0) ...[
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        constraints: const BoxConstraints(
                          minWidth: 28,
                          minHeight: 24,
                        ),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: cs.primary,
                          borderRadius: BorderRadius.circular(
                            AppConstants.radiusFull,
                          ),
                        ),
                        child: Text(
                          '$badgeCount',
                          style: tt.labelMedium?.copyWith(
                            color: cs.onPrimary,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      const SizedBox(width: AppConstants.spacingSM),
                    ],
                    if (locked)
                      const NoAccessIcon(size: 20)
                    else
                      Icon(Icons.chevron_right_rounded,
                          color: cs.onSurfaceVariant),
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Бейдж на иконке — той же формы, что у плитки
                    // уведомлений, чтобы квадратные плитки читались одинаково.
                    // Запертая — с замком в правом верхнем углу: плитка
                    // остаётся чистой, а замок виден с первого взгляда.
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Stack(
                          clipBehavior: Clip.none,
                          children: [
                            _IconCircle(
                                icon: icon,
                                assetPath: iconAsset,
                                muted: locked),
                            if (badgeCount > 0)
                              Positioned(
                                right: -4,
                                top: -4,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 6, vertical: 2),
                                  constraints: const BoxConstraints(
                                      minWidth: 20, minHeight: 20),
                                  alignment: Alignment.center,
                                  decoration: BoxDecoration(
                                    color: cs.primary,
                                    borderRadius: BorderRadius.circular(
                                        AppConstants.radiusFull),
                                    border:
                                        Border.all(color: cs.surface, width: 2),
                                  ),
                                  child: Text(
                                    badgeCount > 99 ? '99+' : '$badgeCount',
                                    style: tt.labelSmall?.copyWith(
                                      color: cs.onPrimary,
                                      fontWeight: FontWeight.w700,
                                      fontSize: 10,
                                      height: 1.1,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const Spacer(),
                        if (locked) const NoAccessIcon(size: 20),
                      ],
                    ),
                    const SizedBox(height: AppConstants.spacingMD),
                    Text(
                      label,
                      style: labelStyle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 2),
                    // У запертой подписи «Открыть» нет, но место под неё
                    // остаётся: иначе плитка была бы ниже соседней в ряду.
                    Visibility(
                      visible: !locked,
                      maintainSize: true,
                      maintainAnimation: true,
                      maintainState: true,
                      child: Text(
                        'Открыть',
                        style:
                            tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}

class _IconCircle extends StatelessWidget {
  final IconData icon;
  final String? assetPath;

  /// Раздел заперт по роли — значок серый, без цвета раздела.
  final bool muted;

  const _IconCircle({required this.icon, this.assetPath, this.muted = false});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final asset = assetPath;
    final background = muted ? cs.surfaceContainerHigh : cs.secondaryContainer;
    final foreground = muted ? cs.onSurfaceVariant : cs.onSecondaryContainer;
    return Container(
      width: 44,
      height: 44,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(AppConstants.radiusMD),
      ),
      child: asset == null
          ? Icon(icon, color: foreground, size: 24)
          : SvgPicture.asset(
              asset,
              width: 24,
              height: 24,
              colorFilter: ColorFilter.mode(foreground, BlendMode.srcIn),
            ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────
// Notifications tile with badge
// ─────────────────────────────────────────────────────────────────────────
class _NotificationsCard extends StatelessWidget {
  final VoidCallback onTap;
  const _NotificationsCard({required this.onTap});

  @override
  Widget build(BuildContext context) {
    // Непрочитанные объявления — в тот же счётчик (решение 18.11): блок
    // объявлений стоит в том же разделе.
    return ValueListenableBuilder<int>(
      valueListenable: NotificationsService.instance.unreadCount,
      builder: (context, notificationsCount, _) => ValueListenableBuilder<int>(
        valueListenable: AnnouncementsService.instance.unreadCount,
        builder: (context, announcementsCount, _) =>
            _build(context, notificationsCount + announcementsCount),
      ),
    );
  }

  Widget _build(BuildContext context, int count) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Material(
      color: cs.surfaceContainerLow,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: cs.outlineVariant, width: 0.5),
        borderRadius: BorderRadius.circular(AppConstants.radiusLG),
      ),
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(AppConstants.spacingMD),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Stack(
                clipBehavior: Clip.none,
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: cs.secondaryContainer,
                      borderRadius:
                          BorderRadius.circular(AppConstants.radiusMD),
                    ),
                    child: Icon(
                      count > 0
                          ? Icons.notifications_rounded
                          : Icons.notifications_outlined,
                      color: cs.onSecondaryContainer,
                      size: 24,
                    ),
                  ),
                  if (count > 0)
                    Positioned(
                      right: -4,
                      top: -4,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        constraints: const BoxConstraints(
                            minWidth: 20, minHeight: 20),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: cs.error,
                          shape: BoxShape.rectangle,
                          borderRadius: BorderRadius.circular(
                              AppConstants.radiusFull),
                          border: Border.all(color: cs.surface, width: 2),
                        ),
                        child: Text(
                          count > 99 ? '99+' : '$count',
                          style: tt.labelSmall?.copyWith(
                            color: cs.onError,
                            fontWeight: FontWeight.w700,
                            fontSize: 10,
                            height: 1.1,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: AppConstants.spacingMD),
              Text(
                'Уведомления',
                style: tt.titleMedium,
              ),
              const SizedBox(height: 2),
              Text(
                count > 0 ? '$count новых' : 'Нет новых',
                style: tt.bodySmall?.copyWith(
                  color: count > 0 ? cs.error : cs.onSurfaceVariant,
                  fontWeight: count > 0 ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────
// Сервисная секция: компактные строки, по умолчанию свёрнута
// ─────────────────────────────────────────────────────────────────────────
class _ServiceItem {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool destructive;

  /// Действие выполняется: иконка крутится, нажатия не принимаются.
  final bool busy;

  _ServiceItem({
    required this.icon,
    required this.label,
    required this.onTap,
    this.destructive = false,
    this.busy = false,
  });
}

class _ServiceSection extends StatelessWidget {
  final bool expanded;
  final ValueChanged<bool> onToggle;
  final List<_ServiceItem> items;

  /// Идёт синхронизация — спиннер в заголовке. Нужен, когда секция свёрнута:
  /// крутящуюся иконку внутри тогда не видно.
  final bool busy;

  const _ServiceSection({
    required this.expanded,
    required this.onToggle,
    required this.items,
    this.busy = false,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          borderRadius: BorderRadius.circular(AppConstants.radiusSM),
          onTap: () => onToggle(!expanded),
          child: Padding(
            padding: const EdgeInsets.symmetric(
                horizontal: 4, vertical: AppConstants.spacingSM),
            child: Row(
              children: [
                Text(
                  'Сервис',
                  style: tt.titleSmall?.copyWith(
                    color: cs.onSurfaceVariant,
                    letterSpacing: 0.5,
                  ),
                ),
                if (busy) ...[
                  const SizedBox(width: AppConstants.spacingSM),
                  SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: cs.primary,
                    ),
                  ),
                ],
                const Spacer(),
                Text(
                  expanded ? 'Скрыть' : 'Показать',
                  style: tt.labelMedium?.copyWith(color: cs.primary),
                ),
                const SizedBox(width: 4),
                AnimatedRotation(
                  turns: expanded ? 0.5 : 0,
                  duration: const Duration(milliseconds: 180),
                  child: Icon(
                    Icons.expand_more_rounded,
                    color: cs.primary,
                    size: 20,
                  ),
                ),
              ],
            ),
          ),
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
          child: expanded
              ? Padding(
                  padding: const EdgeInsets.only(top: AppConstants.spacingSM),
                  // `Material`, а не `Container` с декорацией: рябь `InkWell`
                  // рисуется на ближайшем `Material`. Без своего она ложилась
                  // на `Material` экрана под карточкой — фон её закрывал, и
                  // торчала она только за скруглёнными углами, прямыми
                  // уголками сверху. Так же сделаны плитки разделов.
                  child: Material(
                    color: cs.surfaceContainerLow,
                    clipBehavior: Clip.antiAlias,
                    shape: RoundedRectangleBorder(
                      side: BorderSide(color: cs.outlineVariant, width: 0.5),
                      borderRadius:
                          BorderRadius.circular(AppConstants.radiusLG),
                    ),
                    child: Column(
                      children: [
                        for (var i = 0; i < items.length; i++) ...[
                          if (i > 0)
                            Divider(
                              height: 1,
                              thickness: 0.5,
                              color: cs.outlineVariant,
                              indent: 60,
                            ),
                          _ServiceTile(item: items[i]),
                        ],
                      ],
                    ),
                  ),
                )
              : const SizedBox.shrink(),
        ),
      ],
    );
  }
}

class _ServiceTile extends StatelessWidget {
  final _ServiceItem item;
  const _ServiceTile({required this.item});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final fg = item.destructive ? cs.error : cs.onSurface;
    final icon = Icon(item.icon, color: fg, size: 22);
    return InkWell(
      // `null` гасит и нажатие, и рябь: строка выглядит занятой, а не
      // сломанной.
      onTap: item.busy ? null : item.onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(
            horizontal: AppConstants.spacingMD,
            vertical: AppConstants.spacingMD),
        child: Row(
          children: [
            item.busy ? _SpinningIcon(child: icon) : icon,
            const SizedBox(width: AppConstants.spacingMD),
            Expanded(
              child: Text(
                item.label,
                style: tt.bodyLarge?.copyWith(color: fg),
              ),
            ),
            // Шеврон обещает переход — пока действие идёт, переходить некуда.
            if (!item.busy)
              Icon(Icons.chevron_right_rounded,
                  color: cs.onSurfaceVariant, size: 20),
          ],
        ),
      ),
    );
  }
}

/// Иконка, которая крутится, пока виджет на экране.
///
/// Единственная своя анимация в приложении, и намеренно: для загрузки внутри
/// кнопки проект берёт маленький `CircularProgressIndicator`, но у
/// синхронизации есть собственная иконка со стрелками по кругу — её вращение
/// читается как «идёт синхронизация» без подписи.
class _SpinningIcon extends StatefulWidget {
  final Widget child;
  const _SpinningIcon({required this.child});

  @override
  State<_SpinningIcon> createState() => _SpinningIconState();
}

class _SpinningIconState extends State<_SpinningIcon>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  )..repeat();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Стрелки `sync_rounded` смотрят против часовой — крутим в ту же сторону.
    return RotationTransition(
      turns: Tween<double>(begin: 0, end: -1).animate(_controller),
      child: widget.child,
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────
// Settings sheet
// ─────────────────────────────────────────────────────────────────────────
class _SettingsSheet extends StatefulWidget {
  const _SettingsSheet();

  @override
  State<_SettingsSheet> createState() => _SettingsSheetState();
}

class _SettingsSheetState extends State<_SettingsSheet> {
  late bool _tasksFirst;
  late bool _simplified;
  late AppThemeId _themeId;

  @override
  void initState() {
    super.initState();
    _tasksFirst = Settings.qrResultShowTasksFirst;
    _simplified = Settings.qrResultShowSimplifiedView;
    _themeId = Settings.themeId;
  }

  void _setTheme(AppThemeId id) {
    setState(() => _themeId = id);
    Settings.themeId = id;
    AppTheme.activeThemeId.value = id;
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppConstants.spacingMD,
            0,
            AppConstants.spacingMD,
            12,
          ),
          child: Text(
            'Настройки',
            style: tt.titleLarge?.copyWith(fontWeight: FontWeight.w700),
            textAlign: TextAlign.center,
          ),
        ),
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(
              horizontal: AppConstants.spacingMD,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: _tasksFirst,
                  onChanged: (v) {
                    setState(() => _tasksFirst = v);
                    Settings.qrResultShowTasksFirst = v;
                  },
                  title: Text(
                    'Сразу показывать задачи',
                    style: tt.bodyLarge,
                  ),
                  subtitle: Text(
                    'После сканирования сначала откроется список задач',
                    style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                  ),
                ),
                Divider(height: 1, color: cs.outlineVariant),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: _simplified,
                  onChanged: (v) {
                    setState(() => _simplified = v);
                    Settings.qrResultShowSimplifiedView = v;
                  },
                  title: Text(
                    'Упрощённый вид станка',
                    style: tt.bodyLarge,
                  ),
                  subtitle: Text(
                    'Скрыть подробный паспорт оборудования',
                    style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                  ),
                ),
                Divider(height: 1, color: cs.outlineVariant),
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                      0, AppConstants.spacingMD, 0, AppConstants.spacingSM),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Тема оформления', style: tt.bodyLarge),
                      const SizedBox(height: 2),
                      Text(
                        'Палитра интерфейса и кнопок',
                        style:
                            tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                      ),
                      const SizedBox(height: AppConstants.spacingSM),
                      SizedBox(
                        width: double.infinity,
                        child: SegmentedButton<AppThemeId>(
                          segments: const [
                            ButtonSegment(
                              value: AppThemeId.fresh,
                              label: Text('Свежая'),
                              icon: Icon(Icons.eco_outlined),
                            ),
                            ButtonSegment(
                              value: AppThemeId.industrial,
                              label: Text('Графит'),
                              icon: Icon(Icons.factory_outlined),
                            ),
                          ],
                          selected: {_themeId},
                          showSelectedIcon: false,
                          onSelectionChanged: (s) => _setTheme(s.first),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: AppConstants.spacingSM),
                SizedBox(
                  height: 48,
                  child: OutlinedButton.icon(
                    onPressed: () {
                      Navigator.of(context).pop();
                      Settings.resetOnboarding();
                      GoRouter.of(context).clearStackAndNavigate('/onboarding');
                    },
                    icon: const Icon(Icons.school_outlined),
                    label: const Text('Пройти обучение заново'),
                  ),
                ),
                const SizedBox(height: AppConstants.spacingSM),
              ],
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(
            AppConstants.spacingMD,
            12,
            AppConstants.spacingMD,
            16 + bottomInset,
          ),
          child: SizedBox(
            height: 48,
            child: FilledButton(
              style: FilledButton.styleFrom(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Закрыть'),
            ),
          ),
        ),
      ],
    );
  }
}

class _InfoSheet extends StatelessWidget {
  final String serverAccess;
  final String appName;
  final String packageName;
  final String version;
  final String buildNumber;

  const _InfoSheet({
    required this.serverAccess,
    required this.appName,
    required this.packageName,
    required this.version,
    required this.buildNumber,
  });

  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppConstants.spacingMD,
            0,
            AppConstants.spacingMD,
            12,
          ),
          child: Text(
            DialogStrings.infoTitle,
            style: tt.titleLarge?.copyWith(fontWeight: FontWeight.w700),
            textAlign: TextAlign.center,
          ),
        ),
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(
              AppConstants.spacingMD,
              0,
              AppConstants.spacingMD,
              AppConstants.spacingSM,
            ),
            child: Align(
              alignment: Alignment.centerLeft,
              child: ValueListenableBuilder<QueueIndicatorsSnapshot>(
                valueListenable: GlobalState.dataProvider.queueIndicators,
                builder: (context, snapshot, _) => MarkdownBody(
                  data: GlobalState.buildInfoFromSnapshot(
                    snapshot: snapshot,
                    serverAccess: serverAccess,
                    appName: appName,
                    packageName: packageName,
                    version: version,
                    buildNumber: buildNumber,
                    includeHeading: false,
                  ),
                ),
              ),
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(
            AppConstants.spacingMD,
            12,
            AppConstants.spacingMD,
            16 + bottomInset,
          ),
          child: SizedBox(
            height: 48,
            child: FilledButton(
              style: FilledButton.styleFrom(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
              onPressed: () => Navigator.of(context).pop(),
              child: const Text(DialogStrings.understand),
            ),
          ),
        ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────
// Отклонённые осмотры
// ─────────────────────────────────────────────────────────────────────────
/// Полоса на главной: сервер отказался принять осмотры, сами они не уйдут.
///
/// Оформление — как у `_Banner` в карточке ремонта: заливка цветом на 12%,
/// заголовок и пояснение тем же цветом. Красная, а не оранжевая: это не
/// «подождите», а «без вас не решится».
/// Красная полоса наверху главной: что-то не уехало и само не уедет.
///
/// Одна на два случая — отклонённый осмотр и отклонённая наработка. Выглядят
/// они одинаково намеренно: обходчику важно, что запись застряла и ждёт его
/// решения, а не какая именно очередь её держит. Различаются только тексты и
/// то, что открывается по нажатию.
class _RejectedScansBanner extends StatelessWidget {
  final String title;
  final int count;
  final String Function(int) countLabel;
  final VoidCallback onTap;

  const _RejectedScansBanner({
    required this.title,
    required this.count,
    required this.countLabel,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Material(
      color: cs.error.withValues(alpha: 0.12),
      borderRadius: BorderRadius.circular(AppConstants.radiusMD),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(AppConstants.spacingMD),
          // Значка нет, текст по центру — как во всех полосах-пояснениях
          // приложения. Вместо подписи «Разобраться» справа стрелка: полоса
          // и так нажимается целиком, а стрелка говорит о переходе тем же
          // языком, что карточки ремонтов и задач.
          child: Row(
            children: [
              // Пустой слот шириной со стрелку: без него текст, «отцентрованный»
              // в оставшемся месте, съезжал бы влево относительно самой полосы.
              const SizedBox(width: 24),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      textAlign: TextAlign.center,
                      style: tt.bodyMedium?.copyWith(
                        color: cs.error,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      countLabel(count),
                      textAlign: TextAlign.center,
                      style: tt.bodySmall?.copyWith(color: cs.error),
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right_rounded, color: cs.error),
            ],
          ),
        ),
      ),
    );
  }
}

/// Лист разбора отклонённой наработки.
///
/// Список записей, каждая с оборудованием, показанием и причиной отказа.
/// Действий два — повторить и удалить; править число здесь нельзя намеренно:
/// показание снимается при сканировании, у прибора, и выдумывать его в
/// диалоге обходчик не должен.
class _RejectedUsageSheet extends StatefulWidget {
  const _RejectedUsageSheet();

  @override
  State<_RejectedUsageSheet> createState() => _RejectedUsageSheetState();
}

class _RejectedUsageSheetState extends State<_RejectedUsageSheet> {
  final Set<String> _busyKeys = {};

  /// Название оборудования по локальному кэшу: в самой записи наработки
  /// лежит только uuid.
  String _equipmentName(String? uuid) {
    if (uuid == null || uuid.isEmpty) {
      return UsageQueueStrings.unknownEquipment;
    }
    for (final record in GlobalState.dataProvider.inventoryRecords) {
      if (record.uuid == uuid) return record.name;
    }
    return UsageQueueStrings.unknownEquipment;
  }

  Future<void> _retry(String key) async {
    if (!_busyKeys.add(key)) return;
    setState(() {});
    try {
      await GlobalState.dataProvider.retryRejectedUsage(key);
      if (!mounted) return;
      // Отправку не ждём: лист закрывается сразу, а `retryRejectedUsage`
      // сбрасывает окно недоступности и будит фоновый цикл отправки.
      _closeIfEmpty();
    } finally {
      _busyKeys.remove(key);
      if (mounted) setState(() {});
    }
  }

  Future<void> _delete(UsageUpdate usage) async {
    final key = usage.key();
    if (_busyKeys.contains(key)) return;
    final confirmed = await confirmRepairDelete(
      context,
      title: UsageQueueStrings.deleteTitle,
      body: UsageQueueStrings.deleteBody(
        _equipmentName(usage.equipmentUuid),
        withInspection: GlobalState.dataProvider
            .inspectionsWaitingForUsage(key)
            .isNotEmpty,
      ),
      note: RepairStrings.deleteIrreversible,
    );
    if (!confirmed || !mounted) return;
    if (!_busyKeys.add(key)) return;
    setState(() {});
    try {
      await GlobalState.dataProvider.deleteRejectedUsage(key);
      if (!mounted) return;
      _closeIfEmpty();
    } finally {
      _busyKeys.remove(key);
      if (mounted) setState(() {});
    }
  }

  void _closeIfEmpty() {
    if (GlobalState.dataProvider.rejectedUsage.isNotEmpty) return;
    if (Navigator.of(context).canPop()) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final items = GlobalState.dataProvider.rejectedUsage;

    // Прокрутка и отступы — здесь: `Modal` отдаёт листу `Expanded` без них,
    // и на маленьком экране нижние записи и кнопки уходили за край.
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
            UsageQueueStrings.sheetTitle,
            textAlign: TextAlign.center,
            style: tt.titleLarge,
          ),
          const SizedBox(height: AppConstants.spacingSM),
          Text(
            UsageQueueStrings.sheetHint,
            style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
          ),
          const SizedBox(height: AppConstants.spacingMD),
          // Записей единицы: список строится целиком, без itemBuilder.
          for (final usage in items) ...[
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
                    _equipmentName(usage.equipmentUuid),
                    style: tt.titleSmall,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    UsageQueueStrings.value(
                      '${usage.usageParameterValue ?? ''}',
                    ),
                    style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                  ),
                  const SizedBox(height: AppConstants.spacingSM),
                  Text(
                    usage.lastError ?? '',
                    style: tt.bodySmall?.copyWith(color: cs.error),
                  ),
                  const SizedBox(height: AppConstants.spacingSM),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: _busyKeys.contains(usage.key())
                              ? null
                              : () => _retry(usage.key()),
                          child: const Text(UsageQueueStrings.retry),
                        ),
                      ),
                      const SizedBox(width: AppConstants.spacingSM),
                      Expanded(
                        child: TextButton(
                          onPressed: _busyKeys.contains(usage.key())
                              ? null
                              : () => _delete(usage),
                          style: TextButton.styleFrom(
                            foregroundColor: cs.error,
                          ),
                          child: const Text(UsageQueueStrings.delete),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: AppConstants.spacingSM),
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text(UsageQueueStrings.close),
          ),
        ],
      ),
    );
  }
}

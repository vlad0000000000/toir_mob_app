import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:go_router/go_router.dart';
import 'package:hive_ce_flutter/hive_flutter.dart';
import 'package:logging/logging.dart';
import 'package:qr_scan_industry/settings.dart';
import 'package:qr_scan_industry/src/model/equipment_fault.dart';
import 'package:qr_scan_industry/src/model/responsible_user.dart';
import '../../src/model/company.dart';
import '../../src/model/usage_unit.dart';
import '../../src/model/usage_update.dart';
import '../../src/model/equipment_state.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';
import '../../src/login/login_screen.dart';
import '../../src/model/inventory_record.dart';
import '../../src/model/mobile_build.dart';
import '../../src/model/periodic_task_models.dart';
import '../../src/model/periodic_task_request.dart';
import '../../src/model/periodicity_rule.dart';
import '../../src/model/pending_repair.dart';
import '../../src/model/pending_repair_update.dart';
import '../../src/model/repair.dart';
import '../../src/model/scan.dart';
import '../../src/model/spare_part.dart';
import '../../src/model/task.dart';
import '../../src/model/typical_problem.dart';
import '../../src/qr/qr_screen.dart';
import '../../src/knowledge_base/knowledge_base_screen.dart';
import '../../src/qr/qa_actions.dart';
import '../../src/qr/qr_result_screen.dart';
import '../../src/qr/rejected_queue_screen.dart';
import '../../src/notifications/announcements_service.dart';
import '../../src/notifications/notifications_screen.dart';
import '../../src/notifications/notifications_service.dart';
import '../../src/notifications/notifications_settings_screen.dart';
import '../../src/notifications/push/notification_router.dart';
import '../../src/notifications/push/push_notifications_controller.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import '../../src/onboarding/onboarding_video_player.dart';
import '../../src/onboarding/onboarding_welcome_screen.dart';
import '../../src/model/consumption_norm.dart';
import '../../src/repairs/create_repair_screen.dart';
import '../../src/repairs/repair_history_screen.dart';
import '../../src/repairs/repair_detail_screen.dart';
import '../../src/repairs/repairs_list_screen.dart';
import '../../src/spare_parts/spare_part_detail_screen.dart';
import '../../src/spare_parts/spare_parts_screen.dart';
import '../../src/splash/splash_screen.dart';
import '../../src/style/snack_bar.dart';
import '../../src/app_bar/app_bar.dart';
import '../../src/tasks/tasks.dart';
import '../../src/utils/company_time.dart';
import '../../src/utils/dependent.dart';
import '../../src/utils/go_router_ext.dart';
import '../../src/widgets/empty_state.dart';
import '../../src/widgets/session_expired_strip.dart';

import 'global_state.dart';
import 'src/app_lifecycle/app_lifecycle.dart';
import 'src/data/access_session.dart';
import 'src/data/account_data_store.dart';
import 'src/data/cache_box_opener.dart';
import 'src/data/data_provider.dart';
import 'src/data/hive_storage_location.dart';
import 'src/data/session_server.dart';
import 'src/data/repair_photo_files.dart';
import 'src/data/repair_photo_quarantine.dart';
import 'src/data/storage_recovery_journal.dart';
import 'src/design/app_constants.dart';
import 'src/design/app_theme.dart';
import 'src/http/api.dart';
import 'src/http/token_refresher.dart';
import 'src/login/sign_out.dart';
import 'src/model/session.dart';
import 'src/model/user.dart';

bool _adaptersRegistered = false;

/// Регистрирует все 29 рукописных Hive-адаптеров приложения.
///
/// Единый источник правды для `main()` и сквозных E2E-тестов: при добавлении
/// нового адаптера он автоматически подхватывается и тестами.
void registerAllHiveAdapters({bool override = false}) {
  if (_adaptersRegistered && !override) return;
  Hive.registerAdapter(UserAdapter(), override: override);
  Hive.registerAdapter(InventoryAdapter(), override: override);
  Hive.registerAdapter(ScanAdapter(), override: override);
  Hive.registerAdapter(SessionAdapter(), override: override);
  Hive.registerAdapter(TaskAdapter(), override: override);
  Hive.registerAdapter(TypicalProblemAdapter(), override: override);
  Hive.registerAdapter(PeriodicityRuleAdapter(), override: override);
  Hive.registerAdapter(PeriodicTaskAdapter(), override: override);
  Hive.registerAdapter(PeriodicTaskPhotoAdapter(), override: override);
  Hive.registerAdapter(LocationAdapter(), override: override);
  Hive.registerAdapter(EquipmentAdapter(), override: override);
  Hive.registerAdapter(CustomRoleAdapter(), override: override);
  Hive.registerAdapter(UsageUnitAdapter(), override: override);
  Hive.registerAdapter(UsageParameterAdapter(), override: override);
  Hive.registerAdapter(MaintenanceRoleAdapter(), override: override);
  Hive.registerAdapter(UsageUpdateAdapter(), override: override);
  Hive.registerAdapter(CompanyAdapter(), override: override);
  Hive.registerAdapter(ResponsibleUserAdapter(), override: override);
  Hive.registerAdapter(EquipmentFaultAdapter(), override: override);
  Hive.registerAdapter(EquipmentStateAdapter(), override: override);
  Hive.registerAdapter(PeriodicTaskRequestAdapter(), override: override);
  Hive.registerAdapter(SparePartAdapter(), override: override);
  Hive.registerAdapter(RepairAdapter(), override: override);
  Hive.registerAdapter(RepairConsumptionAdapter(), override: override);
  Hive.registerAdapter(RepairPhotoAdapter(), override: override);
  Hive.registerAdapter(RepairNormItemAdapter(), override: override);
  Hive.registerAdapter(ConsumptionNormAdapter(), override: override);
  Hive.registerAdapter(PendingRepairAdapter(), override: override);
  Hive.registerAdapter(PendingRepairUpdateAdapter(), override: override);
  _adaptersRegistered = true;
}

final _appErrorLog = Logger('AppError');

void _installErrorHandlers() {
  final defaultOnError = FlutterError.onError;
  FlutterError.onError = (FlutterErrorDetails details) {
    _appErrorLog.severe(
      'FlutterError: ${details.exceptionAsString()}',
      details.exception,
      details.stack,
    );
    if (kReleaseMode) {
      return;
    }
    if (defaultOnError != null) {
      defaultOnError(details);
    } else {
      FlutterError.presentError(details);
    }
  };

  PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
    _appErrorLog.severe('Uncaught platform error: $error', error, stack);
    return kReleaseMode;
  };

  ErrorWidget.builder = (FlutterErrorDetails details) {
    if (!kReleaseMode) {
      return ErrorWidget(details.exception);
    }
    return AppRenderErrorFallback(
      onGoHome: () {
        try {
          MyApp._router.go(GlobalState.isAuthorized ? '/actions' : '/login');
        } catch (e, st) {
          _appErrorLog.severe('Fallback navigation failed: $e', e, st);
        }
      },
    );
  };
}

Future<void> main() async {
  if (kReleaseMode) {
    // Don't log anything below warnings in production.
    Logger.root.level = Level.WARNING;
  }
  Logger.root.onRecord.listen((record) {
    debugPrint('${record.level.name}: ${record.time}: '
        '${record.loggerName}: '
        '${record.message}');
  });
  WidgetsFlutterBinding.ensureInitialized();
  _installErrorHandlers();
  SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
  ]);
  await _bootstrapAndRun();
}

bool _bootstrapping = false;
bool _pushPortInitialized = false;
bool _pushControllerInitialized = false;
bool _pushRouterInitialized = false;
bool _hiveInitialized = false;
String? _resolvedHiveDir;
bool _debugLoopStarted = false;
bool _connectivityListenerStarted = false;

Future<void> _bootstrapAndRun() async {
  if (_bootstrapping) return;
  _bootstrapping = true;
  try {
    // Пошаговая одноразовая инициализация push/foreground-service: если упадёт
    // один из шагов, «Повторить запуск» продолжит со следующего без дублей.
    if (!kIsWeb) {
      if (!_pushPortInitialized) {
        FlutterForegroundTask.initCommunicationPort();
        _pushPortInitialized = true;
      }
      if (!_pushControllerInitialized) {
        PushNotificationsController.instance.init();
        _pushControllerInitialized = true;
      }
      if (!_pushRouterInitialized) {
        await PushNotificationRouter.init();
        _pushRouterInitialized = true;
      }
    }

    if (!dotenv.isInitialized) {
      await dotenv.load(fileName: ".env");
    }

    if (!_hiveInitialized) {
      PackageInfo packageInfo = await PackageInfo.fromPlatform();
      if (kIsWeb) {
        await Hive.initFlutter();
      } else {
        // Путь не зависит от версии приложения: иначе обновление открывало бы
        // пустую базу и теряло неотправленные осмотры. Подробности и перенос
        // данных прошлой версии — в HiveStorageLocation.
        _resolvedHiveDir = await HiveStorageLocation.resolve(packageInfo);
        await Hive.initFlutter(_resolvedHiveDir);
      }
      _hiveInitialized = true;
    }
    final hiveDir = _resolvedHiveDir;

    registerAllHiveAdapters();

    Box<String>? openedStringBox;
    Future<Box<T>> openQueueOrGlobalBox<T>(
      String name, {
      String? queueLabel,
      String? quarantineScope,
    }) async {
      String? pendingEventId;
      final result = await openGlobalBox<T>(
        name,
        backupDir: hiveDir,
        allowInMemory: false,
        onBeforeRecovery: (backupPath) async {
          if (queueLabel != null) {
            final event =
                await StorageRecoveryJournal.recordPendingBeforeRecovery(
              boxName: name,
              storageArea: queueLabel,
              backupPath: backupPath,
              hiveDir: hiveDir,
              stringBox: openedStringBox,
            );
            pendingEventId = event.id;
          }
          if (RepairPhotoQuarantine.repairQueueBoxNames
              .contains(name.toLowerCase())) {
            await RepairPhotoQuarantine.activateForBox(
              boxName: name,
              backupPath: backupPath,
              accountScope: quarantineScope,
              serverUrl: API.baseUrl,
            );
          }
        },
      );
      if (queueLabel != null) {
        await StorageRecoveryJournal.finalizeAfterOpen(
          boxName: name,
          storageArea: queueLabel,
          result: result,
          pendingEventId: pendingEventId,
          hiveDir: hiveDir,
          stringBox: openedStringBox,
        );
      }
      if (RepairPhotoQuarantine.repairQueueBoxNames
              .contains(name.toLowerCase()) &&
          (result.repaired || result.recreated)) {
        await RepairPhotoQuarantine.finalizeAfterOpen(
          boxName: name,
          hasConfirmedLoss: result.hasConfirmedLoss,
          backupPath: result.backupPath,
        );
      }
      return result.box;
    }

    // Справочники и задачи — свои у каждой учётки (решение 30.11.2026,
    // [AccountDataStore]). Сначала общие настройки: по их отметкам видно, чьи
    // данные открывать.
    final stringBox = await openQueueOrGlobalBox<String>(
      'strings',
      queueLabel: 'служебные настройки и журнал отправки',
    );
    openedStringBox = stringBox;
    await StorageRecoveryJournal.syncMirrors(
      hiveDir: hiveDir,
      stringBox: stringBox,
    );
    final accountStore = AccountDataStore.besides(stringBox);
    // Общие справочники прошлой версии — в папку учётки, чьи они были, до
    // открытия: обновление не должно стоить обходчику ни синхронизации, ни
    // справочников без связи.
    try {
      await accountStore.migrateLegacy(
        stringBox: stringBox,
        serverFallback: API.baseUrl,
        accountKeys: DataProvider.accountStateKeys,
        accountKeyPrefixes: DataProvider.accountStateKeyPrefixes,
      );
    } catch (error) {
      // Перенос не удался — стартуем на пустой папке учётки: справочники
      // нальёт синхронизация, а запуск не должен зависеть от переноса.
      debugPrint('[Accounts] перенос общих справочников не удался: $error');
    }
    final accountScope = AccountDataStore.storedScope(stringBox, API.baseUrl);
    final account = await accountStore.open(accountScope);

    final userBox = await openQueueOrGlobalBox<User>('users');
    final scanBox = await openQueueOrGlobalBox<Scan>(
      'scans',
      queueLabel: 'осмотры',
    );
    final scanUsageBox = await openQueueOrGlobalBox<UsageUpdate>(
      'usage_scans',
      queueLabel: 'показания наработки',
    );
    final scanPendingBox = await openQueueOrGlobalBox<Scan>(
      'pending_scans',
      queueLabel: 'осмотры',
    );
    final scanUsagePendingBox = await openQueueOrGlobalBox<UsageUpdate>(
      'pending_usage_scans',
      queueLabel: 'показания наработки',
    );
    final effectiveQuarantineScope =
        accountScope == 'none' ? null : accountScope;
    final pendingRepairBox = await openQueueOrGlobalBox<PendingRepair>(
      'pending_repairs',
      queueLabel: 'черновики ремонтов',
      quarantineScope: effectiveQuarantineScope,
    );
    final pendingRepairUpdateBox =
        await openQueueOrGlobalBox<PendingRepairUpdate>(
      'pending_repair_updates',
      queueLabel: 'правки ремонтов',
      quarantineScope: effectiveQuarantineScope,
    );
    final periodicTaskBox = await openQueueOrGlobalBox<PeriodicTaskRequest>(
      'periodic_tasks',
      queueLabel: 'заявки о проблеме',
    );
    final periodicTaskPendingBox =
        await openQueueOrGlobalBox<PeriodicTaskRequest>(
      'pending_periodic_tasks',
      queueLabel: 'заявки о проблеме',
    );

    var dataProvider = DataProvider(
        api: API(),
        userBox: userBox,
        inventoryBox: account.inventory,
        scanBox: scanBox,
        scanUsageBox: scanUsageBox,
        scanPendingBox: scanPendingBox,
        scanUsagePendingBox: scanUsagePendingBox,
        sessionBox: account.sessions,
        usageUnitBox: account.usageUnits,
        typicalProblemBox: account.typicalProblems,
        stringBox: stringBox,
        accountStateBox: account.state,
        equipmentComponentBox: account.equipmentComponents,
        periodicityRuleBox: account.periodicityRules,
        taskBox: account.tasks,
        companyBox: account.company,
        equipmentStateBox: account.equipmentStates,
        sparePartBox: account.spareParts,
        repairBox: account.repairs,
        pendingRepairBox: pendingRepairBox,
        pendingRepairUpdateBox: pendingRepairUpdateBox,
        consumptionNormBox: account.consumptionNorms,
        periodicTaskBox: periodicTaskBox,
        periodicTaskPendingBox: periodicTaskPendingBox,
        activeAccountScope: accountScope,
        accountStore: accountStore,
        storageRecoveryDir: hiveDir);

  // Справочникам, из которых при открытии выброшены нечитаемые записи, —
  // полный проход при следующей синхронизации: дельта «что изменилось с тех
  // пор» выброшенные записи не вернула бы.
  await dataProvider.resyncRecoveredCacheBoxes(
    account.recovered,
    inMemory: account.inMemory,
  );
  await dataProvider.trustLegacyTaskCache();
  // Отложенные установки и снятия отметок «закрыл я» для этой учётки.
  await dataProvider.applyPendingClosedMarks();
  await dataProvider.applyPendingMarkReleases();
  // Данные учёток, в которые не входили 30 дней, — долой. Фоном: запуск их
  // не ждёт, а текущую учётку очистка не трогает никогда.
  unawaited(dataProvider.purgeStaleAccounts());

  // Осмотры и заявки «Проблема», застрявшие «в полёте» после гибели процесса,
  // — обратно в очередь (без перезаписи уже отклонённых записей в основных
  // боксах и с очисткой дубликатов после прерванной перекладки).
  await dataProvider.recoverPendingScans();
  await dataProvider.recoverPendingPeriodicTasks();

  // То же самое для наработки — и по гораздо более серьёзному поводу.
  //
  // У осмотров запись, застрявшая в pending, вернулась бы и без этого цикла:
  // у каждой попытки есть отметка времени (`scan_pending_<key>`), по которой
  // она возвращается через 120 секунд. У наработки такой отметки нет, а
  // `syncUsageScans` перебирает только `scanUsageBox` — значит запись,
  // оставшаяся в pending после гибели процесса во время `PATCH`, не уйдёт
  // никогда.
  //
  // Стоило бы это не самой наработке, а закрытию ТО: его шлюз ждёт, пока
  // уедет наработка по тому же оборудованию, и проверяет pending-бокс **без**
  // фильтра по отказу — пометке там взяться неоткуда. Осмотр задачи ТО не
  // ушёл бы никогда, ЗИП не списался бы никогда, и на экране не появилось бы
  // ни слова: наработка не помечена отклонённой, полоса на главной молчит.
  // Заодно `_outboxIsEmpty` навсегда оставался бы `false`, и ранний выход
  // цикла отправки переставал работать.
  //
  // Повтор безвреден: если предыдущий запрос всё-таки дошёл, сервер примет
  // тот же `current_value` ещё раз.
  //
  // Кладём в основной бокс до удаления из pending, а не после: оборвись
  // процесс посередине, лишняя копия лучше потерянного показания. Снимок
  // списка (`toList`) — потому что бокс правится прямо в цикле.
  await dataProvider.recoverPendingUsageScans();

  // Долечиваем оборванную замену черновика ремонта «на всё оборудование» до
  // показа списка: иначе при офлайн-запуске в списке были бы видны оба
  // черновика, и обходчик мог бы править уже заменённый исходник.
  await dataProvider.recoverInterruptedDraftSwaps();

  // Дораскладываем пакеты формы осмотра, если процесс убили посреди сохранения
  // («Другое» = заявка + осмотр, наработка + задачи): до переноса владельцев
  // и уборки фото, чтобы снимки из журнала не считались осиротевшими.
  await dataProvider.recoverPendingInspectionSubmissions();

  // Записям очередей прошлых версий — владельца (п. 1.5 отчёта). До входа и
  // до первого прохода очередей: вход другим обходчиком перезапишет отметку
  // аккаунта, и его записи достались бы новому.
  await dataProvider.assignQueueOwners();

  // Уборка снимков без владельца. Делаем на старте, до того как обходчик
  // успеет снять новый кадр: набор «нужных» путей берётся из очередей, и
  // файл, сохранённый параллельно, в него бы не попал.
  //
  // Осиротеть файл может по-разному: сбой посреди отправки, чистка Hive,
  // переустановка базы. Каталог со снимками переживает всё это, и без уборки
  // они копились бы вечно (п. 4.1.5 отчёта).
  unawaited(RepairPhotoFiles.deleteOrphans(
    dataProvider.referencedPhotoPaths,
    hiveDir: hiveDir,
  ).then((removed) {
    if (removed > 0)
      debugPrint('[Photos] удалено осиротевших файлов: $removed');
  }));

  GlobalState.dataProvider = dataProvider;
  Settings.dataProvider = dataProvider;

  // Пояс компании из прошлой синхронизации: время на экранах — по нему и без
  // сети, и до первого ответа сервера. Свежая база поясов — только байты
  // файла, разбор ленивый (см. [CompanyTime.bundledDatabase]).
  await CompanyTime.loadBundledDatabase(rootBundle.load);
  CompanyTime.configure(dataProvider.companyTimezone);

  // Сохранённую сессию выдал другой сервер — приложение пересобрали или
  // перенастроили на другой `API_ENDPOINT`. Её токен здесь не примут, и
  // восстанавливать её нельзя: работа шла бы «вслепую», синхронизация падала
  // на 401. Выходим до первого экрана — откроется вход с причиной и логином.
  // Очереди не трогаем: у записей есть владелец, уйдут после входа.
  // Сессия прошлой версии без отметки — своя: запоминаем ей текущий сервер.
  final restoredUser = GlobalState.authUser;
  if (restoredUser != null) {
    final stored = dataProvider.authUserServer ??
        dataProvider.userServer(restoredUser.username);
    if (stored == null) {
      await dataProvider.rememberUserServer(restoredUser.username);
      await dataProvider.rememberAuthUserServer();
    } else if (!isSameServer(stored: stored, current: API.baseUrl)) {
      await signOut();
      dataProvider.pendingSessionNotice = SessionEndNotice(
        SessionEndReason.serverChanged,
        restoredUser.username,
      );
    } else if (dataProvider.authUserServer == null) {
      await dataProvider.rememberAuthUserServer();
    }
  }

  // Восстанавливаем выбранную тему из Hive (Settings.themeId → AppTheme).
  AppTheme.activeThemeId.value = Settings.themeId;

  // clear Hive of first launch
  // final prefs = await SharedPreferences.getInstance();
  // final isFirstLaunch = prefs.getBool('is_first_launch');
  // if (isFirstLaunch == null || isFirstLaunch) {
  //   // Clear all Hive boxes or specific boxes
  //   await Hive.deleteFromDisk(); // Clears all boxes
  //   // Or: await Hive.box('myBox').clear(); // Clears a specific box
  //   await prefs.setBool('is_first_launch', false);
  // }

  // Доступ закрыт (тариф истёк, компанию отключили, роль доступа сняли или
  // отключили): сервер отвечает 403 на любой запрос, его замечает общий
  // HTTP-клиент. Работать дальше нельзя — выходим из аккаунта и уводим на
  // экран входа, причину он покажет сам. Очереди при этом целы и уйдут,
  // когда доступ вернут.
  API.onAccessBlocked = dataProvider.handleAccessBlocked;
  // Номер сессии входа: общий клиент запоминает его при отправке запроса,
  // и запоздалый отказ прошлой сессии не выкинет нового входа с тем же
  // токеном.
  API.accessSession = () => dataProvider.accessSession;
  // Установка приложения (бэкенд `81f644c`): UUID создаётся один раз и
  // живёт до удаления приложения. Заголовок — только после регистрации у
  // вошедшего; регистрирует `mainSync`. Впервые зарегистрировали — фоновый
  // сервис переподключает поток уже с заголовком.
  await dataProvider.ensureInstallationId();
  // Сборка — до сохранённого статуса и первого запроса: по ней сверяется
  // статус поддержки и ставится `X-Mobile-Build-Number` (бэкенд `811c4dc`).
  await MobileBuild.current();
  dataProvider.loadSupportStatus(GlobalState.authUser);
  API.installationId = () => dataProvider.installationHeaderId;
  // Рабочие запросы (плановые задачи, взятие ремонта) — с UUID и сборкой
  // даже до регистрации: по ним сервер проверяет ограничение работы версии.
  API.rawInstallationId = () => dataProvider.installationId;
  API.installedBuild = () => MobileBuild.known?.buildNumber;
  // 426 — работа версии ограничена: статус с сервера сразу, плашка на
  // главной появится, не дожидаясь сигнала `mobile_support_changed`.
  API.onWorkBlocked = () => unawaited(dataProvider.refreshSupportStatus());
  // После старта в офлайне первый живой ответ сервера (или пинг) сразу
  // досылает регистрацию текущей сборки, не дожидаясь 60-секундной синхронизации.
  API.onServerReachable =
      () => unawaited(dataProvider.registerInstallationIfPending());
  dataProvider.onInstallationRegistered = () {
    unawaited(PushNotificationsController.instance.ensureRunning());
    // Лента без карточек 1.0, поток с заголовком, объявления — свои.
    NotificationsService.instance.onInstallationRegistered();
    unawaited(AnnouncementsService.instance.refresh());
  };
  // Проход синхронизации прошёл — связь есть: объявления, не загрузившиеся
  // без неё, догружаются.
  dataProvider.onMainSyncDone =
      () => unawaited(AnnouncementsService.instance.refreshIfStale());
  // Роль, права или область поменяли во время работы — перечитываем доступ
  // и справочники сразу, по заголовку первого же ответа.
  API.onAccessVersion = dataProvider.handleAccessVersion;
  // Токен не принимают (401) — «Сессия истекла» по любому запросу, а не
  // только в очередях отправки: иначе синхронизация падала бы молча, и
  // обходчик смотрел бы на старый кэш. Успешный ответ флаг снимает.
  API.onAuthResponse = dataProvider.handleAuthResponse;
  // Перед «Сессия истекла» общий клиент один раз обменивает refresh_token и
  // повторяет запрос. Новый токен нужен и фоновому сервису уведомлений: у
  // него своя копия, и `ensureRunning` перезапустит его с новой
  // (`pushServiceNeedsRestart`).
  API.tokenRefresher = TokenRefresher(
    currentAccess: () => GlobalState.authUser?.JWTToken,
    currentRefresh: () => GlobalState.authUser?.refreshToken,
    currentSession: () => dataProvider.accessSession,
    exchange: dataProvider.api.refreshTokens,
    save: (pair) async {
      await dataProvider.saveRefreshedTokens(pair);
      // Доставляем свежий токен в фоновый сервис на лету, без `stop()/start()`
      // (на Android 15 в фоне перезапуск гасил сервис, M4).
      unawaited(PushNotificationsController.instance.updateToken(pair.access));
    },
  );
  // Каждая новая блокировка сессии — событие (счётчик), а не «залипающее»
  // значение.
  //
  // Порядок — выход, переход, окно, и только потом ожидание остановки
  // push-сервиса. Пользователь сбрасывается синхронно, в первой же строке
  // `signOut`, а остановка сервиса может занять время: дождись её до
  // перехода — открытый экран входа успел бы показать окно, и переход закрыл
  // бы его вместе со стеком. Поэтому окно показывается по отдельному
  // событию, которое растёт уже после перехода.
  dataProvider.accessBlockEvents.addListener(() async {
    if (!GlobalState.isAuthorized) return;
    // Доступ закрыт, а сессия на сервере ещё жива — отзываем её.
    final stopping = signOut(revokeSession: true);
    MyApp._router.clearStackAndNavigate('/login');
    dataProvider.accessNoticeEvents.value++;
    await stopping;
  });

  // Сессия истекла — сервер не принимает токен (401): выводим на вход, но
  // не посреди формы — введённое пропало бы. Открытая форма держит выход
  // (`HoldsSessionSignOut`), ушёл с неё — срабатывает тот же слушатель.
  //
  // Не синхронно, а следующей задачей: держатель снимается из `dispose`, то
  // есть посреди сборки кадра, и переход оттуда уронил бы его. Условие
  // проверяем ещё раз — за это время могли войти заново или уйти в форму.
  void signOutIfSessionExpired() {
    bool due() => shouldSignOutExpiredSession(
          expired: dataProvider.authExpired.value,
          authorized: GlobalState.isAuthorized,
          openForms: dataProvider.sessionSignOutHolds.value,
        );
    if (!due()) return;
    Future(() async {
      if (!due()) return;
      final login = GlobalState.authUser?.username;
      final stopping = signOut();
      // Экран входа покажет «Сессия истекла» и подставит логин — по тому же
      // событию «переход выполнен», что и причину блокировки.
      dataProvider.pendingSessionNotice =
          SessionEndNotice(SessionEndReason.expired, login ?? '');
      MyApp._router.clearStackAndNavigate('/login');
      dataProvider.accessNoticeEvents.value++;
      await stopping;
    });
  }

  dataProvider.authExpired.addListener(signOutIfSessionExpired);
  dataProvider.sessionSignOutHolds.addListener(signOutIfSessionExpired);

    // Если пользователь не вошёл или фоновые уведомления выключены, гасим
    // оставшийся от прошлой сессии/обновления foreground-сервис при старте.
    if (!kIsWeb && (!GlobalState.isAuthorized || !Settings.pushEnabled)) {
      unawaited(PushNotificationsController.instance.ensureRunning());
    }

    runApp(
      MyApp(
        dataProvider: dataProvider,
      ),
    );

    // Фоновые циклы запускаем строго после успешного `runApp`, чтобы при
    // ошибке старта и нажатии «Повторить запуск» они никогда не задвоились.
    // При восстановленной сессии сразу отправляем номер текущей сборки без
    // полной синхронизации и без ожидания 60-секундного таймера `startSyncing`.
    if (GlobalState.isAuthorized) {
      unawaited(dataProvider.registerInstallation());
    }
    if (!kIsWeb && !_connectivityListenerStarted) {
      _connectivityListenerStarted = true;
      Connectivity().onConnectivityChanged.listen((results) {
        final hasTransport = results.any((r) => r != ConnectivityResult.none);
        if (!hasTransport) return;
        if (!GlobalState.dataProvider.isInstallationRegistrationPending) {
          return;
        }
        unawaited(
          GlobalState.dataProvider.registerInstallationIfPending(
            probeConnection: true,
          ),
        );
      });
    }
    dataProvider.startSyncing();
    dataProvider.startScanSyncing();

    if (kDebugMode && !_debugLoopStarted) {
      _debugLoopStarted = true;
      Future.sync(() async {
        while (true) {
          await GlobalState.updateDebug();
          await Future.delayed(Duration(seconds: 15));
        }
      });
    }
  } catch (error, stackTrace) {
    debugPrint('[Startup] критическая ошибка запуска: $error\n$stackTrace');
    runApp(_StartupErrorApp(error: error, onRetry: _bootstrapAndRun));
  } finally {
    _bootstrapping = false;
  }
}

/// Создаёт полный [GoRouter] приложения со всеми маршрутами и редиректами.
///
/// В продакшене используется единый экземпляр [MyApp._router]; в E2E-тестах
/// передаётся свежий роутер в `MyApp(dataProvider: ..., router: ...)`, чтобы
/// каждый сценарий начинал с чистого стека навигации.
GoRouter createAppRouter({
  String initialLocation = '/',
  GlobalKey<NavigatorState>? navigatorKey,
}) =>
    GoRouter(
      initialLocation: initialLocation,
      navigatorKey: navigatorKey ?? PushNotificationRouter.navigatorKey,
      routerNeglect: true,
      redirect: (BuildContext context, GoRouterState state) async {
      final bool isAuthenticated = GlobalState.isAuthorized;

      final bool isGoingToProtectedRoute =
          !state.matchedLocation.startsWith('/login') &&
              state.matchedLocation != '/knowledge_base';

      if (!isAuthenticated && isGoingToProtectedRoute) {
        return '/login';
      }

      if (isAuthenticated && state.matchedLocation == '/login') {
        if (!Settings.onboardingCompleted) {
          return '/onboarding';
        }
        return '/actions';
      }

      // Если приложение было запущено тапом по push-уведомлению — после
      // прохождения авторизационных редиректов перебрасываем сразу на
      // экран уведомлений (один раз).
      // Уведомление, открытое пушем до входа, отмечаем прочитанным — теперь
      // есть кому.
      if (isAuthenticated) PushNotificationRouter.markPendingRead();
      if (isAuthenticated && PushNotificationRouter.hasPendingOpen) {
        final target = PushNotificationRouter.pendingLocation;
        if (state.matchedLocation != target) {
          PushNotificationRouter.consumePendingOpen();
          return target;
        }
      }

      return null;
    },
    routes: [
      // Все маршруты отдают NoTransitionPage: анимация смены экранов в
      // приложении отключена целиком. Обходчик листает экраны десятками за
      // обход, и любой переход воспринимается как задержка.
      GoRoute(
        path: '/',
        pageBuilder: (context, state) {
          return NoTransitionPage<void>(
            key: state.pageKey,
            child: const SplashScreen(),
          );
        },
      ),
      GoRoute(
        path: '/login',
        pageBuilder: (context, state) {
          // Без const: конструктор LoginScreen не константный.
          return NoTransitionPage<void>(
            key: state.pageKey,
            child: LoginScreen(key: const Key('main')),
          );
        },
      ),
      GoRoute(
        path: '/onboarding',
        pageBuilder: (context, state) {
          return NoTransitionPage<void>(
            key: state.pageKey,
            child: const OnboardingWelcomeScreen(key: Key('onboarding')),
          );
        },
      ),
      GoRoute(
        path: '/onboarding_video',
        pageBuilder: (context, state) {
          return NoTransitionPage<void>(
            key: state.pageKey,
            child: const OnboardingVideoPlayer(key: Key('onboarding_video')),
          );
        },
      ),
      GoRoute(
        path: '/actions',
        pageBuilder: (context, state) {
          return NoTransitionPage<void>(
            key: state.pageKey,
            child: const QRActions(key: Key('qr_actions')),
          );
        },
      ),
      GoRoute(
        path: '/rejected_queue',
        pageBuilder: (context, state) {
          return NoTransitionPage<void>(
            key: state.pageKey,
            child: RejectedQueueScreen(
              key: const Key('rejected_queue'),
              initialTab: state.extra is RejectedQueueTab
                  ? state.extra as RejectedQueueTab
                  : null,
            ),
          );
        },
      ),
      GoRoute(
        path: '/tasks',
        pageBuilder: (context, state) {
          return NoTransitionPage<void>(
            key: state.pageKey,
            child: EquipmentListScreen(
              key: Key('tasks'),
            ),
          );
        },
      ),
      GoRoute(
        path: '/ppr',
        // Как и все остальные маршруты — NoTransitionPage. В ветке ППР здесь
        // был `buildMyTransition` с цветом из `Palette`; и анимация-шторка,
        // и сам `Palette` удалены рефактором (см. остальные 21 маршрут).
        pageBuilder: (context, state) {
          return NoTransitionPage<void>(
            key: state.pageKey,
            child: const PprListScreen(key: Key('ppr')),
          );
        },
      ),
      GoRoute(
        path: '/problems',
        pageBuilder: (context, state) {
          return NoTransitionPage<void>(
            key: state.pageKey,
            child: EquipmentListScreen(
              isProblems: true,
              key: Key('problems'),
            ),
          );
        },
      ),
      GoRoute(
        path: '/repairs',
        pageBuilder: (context, state) {
          return NoTransitionPage<void>(
            key: state.pageKey,
            child: const RepairsListScreen(key: Key('repairs')),
          );
        },
      ),
      GoRoute(
        path: '/repair_create',
        pageBuilder: (context, state) {
          final equipment = state.extra is InventoryRecord
              ? state.extra as InventoryRecord
              : null;
          if (equipment == null) {
            return NoTransitionPage<void>(
              key: state.pageKey,
              child: const _EquipmentGone(),
            );
          }
          return NoTransitionPage<void>(
            key: state.pageKey,
            child: CreateRepairScreen(
              key: const Key('repair_create'),
              equipment: equipment,
            ),
          );
        },
      ),
      GoRoute(
        // История ремонта (макет 14i). Номер — через `extra`, для заголовка.
        path: '/repairs/:uuid/history',
        pageBuilder: (context, state) {
          return NoTransitionPage<void>(
            key: state.pageKey,
            child: RepairHistoryScreen(
              key: Key('repair_history_${state.pathParameters['uuid']}'),
              repairUuid: state.pathParameters['uuid'] ?? '',
              repairId: state.extra is int ? state.extra as int : null,
            ),
          );
        },
      ),
      GoRoute(
        path: '/repairs/:uuid',
        pageBuilder: (context, state) {
          return NoTransitionPage<void>(
            key: state.pageKey,
            child: RepairDetailScreen(
              key: Key('repair_${state.pathParameters['uuid']}'),
              repairUuid: state.pathParameters['uuid'] ?? '',
              initial: state.extra is Repair ? state.extra as Repair : null,
            ),
          );
        },
      ),
      GoRoute(
        // Карточка локального черновика: та же карточка ремонта, но всё
        // заполненное сохраняется обратно в очередь.
        path: '/repair_draft/:localId',
        pageBuilder: (context, state) {
          return NoTransitionPage<void>(
            key: state.pageKey,
            child: RepairDetailScreen(
              key: Key('draft_${state.pathParameters['localId']}'),
              repairUuid: '',
              draftLocalId: state.pathParameters['localId'],
            ),
          );
        },
      ),
      GoRoute(
        path: '/spare_parts',
        pageBuilder: (context, state) {
          return NoTransitionPage<void>(
            key: state.pageKey,
            child: const SparePartsScreen(key: Key('spare_parts')),
          );
        },
      ),
      GoRoute(
        path: '/spare_parts/:uuid',
        // Без анимации: карточка ЗИП открывается по тапу из списка, и переход
        // «как будто грузится страница» здесь только тормозит — обходчик
        // листает справочник и заглядывает в позиции подряд.
        pageBuilder: (context, state) {
          return NoTransitionPage<void>(
            key: state.pageKey,
            child: SparePartDetailScreen(
              key: Key('spare_part_${state.pathParameters['uuid']}'),
              sparePartUuid: state.pathParameters['uuid'] ?? '',
              initial:
                  state.extra is SparePart ? state.extra as SparePart : null,
            ),
          );
        },
      ),
      GoRoute(
        path: '/knowledge_base',
        pageBuilder: (context, state) {
          return NoTransitionPage<void>(
            key: state.pageKey,
            child: const KnowledgeBaseScreen(key: Key('knowledge_base')),
          );
        },
      ),
      GoRoute(
        path: '/details/:index',
        pageBuilder: (context, state) {
          // Ни разбор пути, ни поиск оборудования не должны ронять маршрут.
          // Сюда попадают не только из списка: из раздела ППР, по тапу
          // в пуш-уведомлении, из восстановленного стека. Оборудование к
          // этому моменту могло исчезнуть из локального справочника — его
          // удалили на сервере, и синхронизация перезаписала бокс. Раньше
          // `.first` в таком случае бросал `StateError` прямо в build
          // маршрута, и приложение показывало красный экран.
          final index = int.tryParse(state.pathParameters['index'] ?? '');
          final machine = index == null
              ? null
              : GlobalState.dataProvider.equipmentById(index);
          if (machine == null) {
            return NoTransitionPage<void>(
              key: state.pageKey,
              child: const _EquipmentGone(),
            );
          }
          return NoTransitionPage<void>(
            key: state.pageKey,
            child: EquipmentDetailScreen(machine: machine),
          );
        },
      ),
      GoRoute(
        path: '/qr_scanner',
        pageBuilder: (context, state) {
          return NoTransitionPage<void>(
            key: state.pageKey,
            child: const QRScreen(key: Key('qr_scanner')),
            // child: const QRTabsScreen(key: Key('qr_scanner')),
          );
        },
      ),
      GoRoute(
        path: '/notifications',
        pageBuilder: (context, state) {
          return NoTransitionPage<void>(
            key: state.pageKey,
            child: const NotificationsScreen(key: Key('notifications')),
          );
        },
      ),
      GoRoute(
        path: '/notifications_settings',
        pageBuilder: (context, state) {
          return NoTransitionPage<void>(
            key: state.pageKey,
            child: const NotificationsSettingsScreen(
                key: Key('notifications_settings')),
          );
        },
      ),
      GoRoute(
        path: '/qr_result',
        pageBuilder: (context, state) {
          final machine = state.extra is InventoryRecord
              ? state.extra as InventoryRecord
              : null;
          if (machine == null) {
            return NoTransitionPage<void>(
              key: state.pageKey,
              child: const _EquipmentGone(),
            );
          }
          return NoTransitionPage<void>(
            key: state.pageKey,
            child: QRResultScreen(
              machine,
              key: const Key('qr_result'),
              openDateTime: GlobalState.nowUTCDate,
            ),
          );
        },
      ),
      // Взятая задача по оборудованию, удалённому в вебе: только завершить
      // её (`QRResultScreen.removedEquipment`). Открывается из «Задач» и ППР.
      GoRoute(
        path: '/qr_result_removed',
        pageBuilder: (context, state) {
          final machine = state.extra is InventoryRecord
              ? state.extra as InventoryRecord
              : null;
          if (machine == null) {
            return NoTransitionPage<void>(
              key: state.pageKey,
              child: const _EquipmentGone(),
            );
          }
          return NoTransitionPage<void>(
            key: state.pageKey,
            child: QRResultScreen(
              machine,
              key: const Key('qr_result_removed'),
              openDateTime: GlobalState.nowUTCDate,
              removedEquipment: true,
            ),
          );
        },
      ),
      GoRoute(
        path: '/qr_result_demo',
        pageBuilder: (context, state) {
          final machine = state.extra is InventoryRecord
              ? state.extra as InventoryRecord
              : null;
          if (machine == null) {
            return NoTransitionPage<void>(
              key: state.pageKey,
              child: const _EquipmentGone(),
            );
          }
          return NoTransitionPage<void>(
            key: state.pageKey,
            child: QRResultScreen(
              machine,
              key: const Key('qr_result_demo'),
              openDateTime: GlobalState.nowUTCDate,
            ),
          );
        },
      ),
      GoRoute(
        path: '/qr_result_problems',
        pageBuilder: (context, state) {
          final machine = state.extra is InventoryRecord
              ? state.extra as InventoryRecord
              : null;
          if (machine == null) {
            return NoTransitionPage<void>(
              key: state.pageKey,
              child: const _EquipmentGone(),
            );
          }
          return NoTransitionPage<void>(
            key: state.pageKey,
            child: QRResultScreen(
              machine,
              key: const Key('qr_result_problems'),
              openDateTime: GlobalState.nowUTCDate,
            ),
          );
        },
      )
    ],
  );

class MyApp extends StatelessWidget {
  static final _router = createAppRouter();

  final DataProvider dataProvider;
  final GoRouter? router;

  const MyApp({
    super.key,
    required this.dataProvider,
    this.router,
  });

  @override
  Widget build(BuildContext context) {
    final activeRouter = router ?? _router;
    // return NestedTabNavigationExampleApp();
    // return MyTabApp();

    return ScreenUtilInit(
      designSize: const Size(750, 1067),
      minTextAdapt: true,
      splitScreenMode: true,
      builder: (context, child) {
        return AppLifecycleObserver(
          child: MultiProvider(
            providers: [
              Provider(
                create: (context) => dataProvider,
              ),
            ],
            child: Builder(builder: (context) {
              var app = ValueListenableBuilder<AppThemeId>(
                valueListenable: AppTheme.activeThemeId,
                builder: (context, _, __) => MaterialApp.router(
                  // Полоса «Сессия истекла» — над любым экраном: видна она
                  // только над открытой формой, с остальных выход на вход
                  // срабатывает сразу.
                  builder: (context, child) => Column(
                    children: [
                      const SessionExpiredStrip(),
                      Expanded(child: child ?? const SizedBox.shrink()),
                    ],
                  ),
                  title: dotenv.env["APP_TITLE"]!,
                  theme: AppTheme.lightTheme,
                  themeMode: ThemeMode.light,
                  // flutter_localizations здесь намеренно нет: пакет из SDK
                  // требует intl 0.19, а понижение с 0.20 тянет за собой
                  // collection и vector_math до версий, с которыми не
                  // собирается уже сам Flutter. Русские дата и время делаются
                  // своими листами выбора — см. `showSingleDateSheet` и
                  // `showDateRangeSheet` в `widgets/date_range_sheet.dart`,
                  // а также `_TimeWheelSheet` в форме создания ремонта.
                  routeInformationProvider:
                      activeRouter.routeInformationProvider,
                  routeInformationParser: activeRouter.routeInformationParser,
                  routerDelegate: activeRouter.routerDelegate,
                  scaffoldMessengerKey: scaffoldMessengerKey,
                  showPerformanceOverlay: false,
                ),
              );
              return SafeArea(
                child: Column(
                  children: [
                    Expanded(child: app),
                    Builder(builder: (context) {
                      final cs = Theme.of(context).colorScheme;
                      return Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: AppConstants.spacingMD,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: cs.inverseSurface,
                          border: Border(
                            top: BorderSide(
                                color:
                                    cs.onInverseSurface.withValues(alpha: 0.1),
                                width: 0.5),
                          ),
                        ),
                        alignment: Alignment.centerLeft,
                        child: Dependent(
                          value: GlobalState.debug,
                          builder: (context, value, widget) {
                            return Text(
                              value,
                              style: Theme.of(context)
                                  .textTheme
                                  .labelSmall
                                  ?.copyWith(
                                    color: cs.onInverseSurface
                                        .withValues(alpha: 0.85),
                                    fontFamily: 'monospace',
                                    height: 1.3,
                                  ),
                              textDirection: TextDirection.ltr,
                            );
                          },
                        ),
                      );
                    }),
                  ],
                ),
              );
            }),
          ),
        );
      },
    );
  }
}

/// Заглушка маршрута `/details/:index`, когда оборудования нет в справочнике.
///
/// Своим экраном, а не редиректом: обходчик пришёл по конкретной ссылке — из
/// раздела ППР, из пуш-уведомления, из восстановленного стека, — и молча
/// переброшенный на другой экран он решил бы, что приложение сломалось.
/// Здесь же прямо сказано, что произошло, и предложено обновить справочник.
class _EquipmentGone extends StatelessWidget {
  const _EquipmentGone();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: MyAppBar.build(context) as AppBar,
      body: EmptyState(
        icon: Icons.search_off_rounded,
        title: 'Оборудование не найдено',
        hint: 'Возможно, его удалили. Синхронизируйте данные и попробуйте '
            'снова.',
        action: ElevatedButton(
          onPressed: () => GoRouter.of(context).backOr('/tasks'),
          child: const Text('К задачам'),
        ),
      ),
    );
  }
}

/// Резервная заглушка вместо глухого серого экрана в release-сборке при
/// неожиданной ошибке построения виджета.
///
/// Намеренно не зависит от `Theme.of`/`MediaQuery.of`/`Material`, чтобы не
/// упасть повторно, даже если сбой произошёл на уровне `Overlay` или выше
/// `MaterialApp`.
class AppRenderErrorFallback extends StatelessWidget {
  final VoidCallback onGoHome;

  const AppRenderErrorFallback({super.key, required this.onGoHome});

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.ltr,
      child: ColoredBox(
        color: const Color(0xFFF6F5F0),
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 340),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'Не удалось отобразить экран',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: Color(0xFF1F2421),
                      fontSize: 18,
                      fontWeight: FontWeight.w600,
                      decoration: TextDecoration.none,
                    ),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Вернитесь на главную и попробуйте повторить действие.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: Color(0xFF5A625E),
                      fontSize: 14,
                      fontWeight: FontWeight.w400,
                      decoration: TextDecoration.none,
                    ),
                  ),
                  const SizedBox(height: 20),
                  GestureDetector(
                    onTap: onGoHome,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 12,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFF66B22E),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Text(
                        'На главную',
                        style: TextStyle(
                          color: Color(0xFFFFFFFF),
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          decoration: TextDecoration.none,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Экран-страховка при критической ошибке инициализации до `runApp()`.
class _StartupErrorApp extends StatelessWidget {
  final Object error;
  final Future<void> Function() onRetry;

  const _StartupErrorApp({required this.error, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      theme: ThemeData.light(useMaterial3: true),
      home: Scaffold(
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.error_outline_rounded, size: 56),
                  const SizedBox(height: 16),
                  const Text(
                    'Не удалось запустить приложение',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Проверьте свободное место на устройстве и попробуйте '
                    'запустить снова.\n\n$error',
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 13),
                  ),
                  const SizedBox(height: 20),
                  ElevatedButton(
                    onPressed: () => unawaited(onRetry()),
                    child: const Text('Повторить запуск'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

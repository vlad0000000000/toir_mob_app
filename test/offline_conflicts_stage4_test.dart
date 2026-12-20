import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hive_ce/hive.dart';
import 'package:provider/provider.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/settings.dart';
import 'package:qr_scan_industry/src/data/data_provider.dart';
import 'package:qr_scan_industry/src/http/api.dart';
import 'package:qr_scan_industry/src/model/inventory_record.dart';
import 'package:qr_scan_industry/src/model/periodic_task_request.dart';
import 'package:qr_scan_industry/src/model/scan.dart';
import 'package:qr_scan_industry/src/model/typical_problem.dart';
import 'package:qr_scan_industry/src/model/usage_unit.dart';
import 'package:qr_scan_industry/src/model/usage_update.dart';
import 'package:qr_scan_industry/src/notifications/notifications_service.dart';
import 'package:qr_scan_industry/src/qr/problem_report_conflict_screen.dart';
import 'package:qr_scan_industry/src/qr/qa_actions.dart';
import 'package:qr_scan_industry/src/qr/rejected_queue_screen.dart';
import 'package:qr_scan_industry/src/qr/scan_conflict_screen.dart';
import 'package:qr_scan_industry/src/qr/usage_conflict_screen.dart';
import 'package:qr_scan_industry/strings.dart';

import 'support/test_data_provider.dart';

InventoryRecord _machineWithUsage() => InventoryRecord(
      id: 1,
      uuid: 'eq-1',
      name: 'Компрессор К-100',
      typeModel: 'K-100',
      serialNumber: 'SN-1',
      location: 'Цех 1',
      manufacturer: 'Завод',
      quantity: '1',
      dateOfEntry: null,
      description: null,
      imageData: '',
      usageParameters: [
        UsageParameter(
          id: 10,
          uuid: 'param-hours-uuid',
          unitType: 'moto_hours',
          currentValue: 1000,
          prohibitDecrease: true,
          createMaintenanceTasks: false,
          lastMaintenanceValue: null,
          maintenanceInterval: null,
          nextMaintenanceValue: null,
        ),
      ],
    );

void main() {
  late Directory dir;

  setUpAll(() {
    Hive.registerAdapter(ScanAdapter(), override: true);
    Hive.registerAdapter(UsageUpdateAdapter(), override: true);
    Hive.registerAdapter(PeriodicTaskRequestAdapter(), override: true);
    Hive.registerAdapter(InventoryAdapter(), override: true);
    Hive.registerAdapter(UsageParameterAdapter(), override: true);
    Hive.registerAdapter(MaintenanceRoleAdapter(), override: true);
    Hive.registerAdapter(UsageUnitAdapter(), override: true);
    Hive.registerAdapter(TypicalProblemAdapter(), override: true);
  });

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('stage4_conflicts');
    Hive.init(dir.path);
    API.simulateOffline = true;
    await signInBeforeProvider();
  });

  tearDown(() async {
    API.simulateOffline = false;
    NotificationsService.instance.onLogout();
    await Hive.close();
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });

  test(
    '*Now методы повтора наработки и заявок возвращают QueueRetryOutcome.deferred в офлайне',
    () async {
      final usageBox = await Hive.openBox<UsageUpdate>('usage_scans');
      final usage = UsageUpdate(
        equipmentUuid: 'eq-1',
        usageParameterUuid: 'param-hours-uuid',
        usageParameterValue: 1250,
        createdAt: '2026-12-20T09:00:00.000Z',
        lastError: 'Временный отказ',
        ownerUuid: testOwner,
        ownerServer: testServer,
      );
      await usageBox.put(usage.key(), usage);

      final reportsBox =
          await Hive.openBox<PeriodicTaskRequest>('periodic_tasks');
      final report = PeriodicTaskRequest(
        equipmentUuid: 'eq-1',
        title: 'Проблема',
        description: 'Посторонний шум',
        periodicityRule: 'once',
        nextDueAt: '2026-12-20T09:00:00.000Z',
        params: const {'target_type': 'ad_hoc', 'priority': 'high'},
        photos: const [],
        componentUuid: 'comp-1',
        componentPath: 'Блок А › Узел 1',
        rejectedReason: InspectionComponentStrings.inactive,
        eventId: 'ev-rep-1',
        ownerUuid: testOwner,
        ownerServer: testServer,
      );
      await reportsBox.put(report.key(), report);

      final dp = await testDataProvider();
      GlobalState.dataProvider = dp;

      expect(
        await dp.retryRejectedUsageNow(usage.key()),
        QueueRetryOutcome.deferred,
      );
      expect(
        await dp.recreateProblemReportWithoutComponentNow(report.key()),
        QueueRetryOutcome.deferred,
      );
      final updatedReport = dp.periodicTaskBox.get(report.key()) ??
          dp.periodicTaskPendingBox.get(report.key());
      expect(updatedReport, isNotNull);
      expect(updatedReport!.componentUuid, isNull);
    },
  );

  testWidgets(
    'карточки наработки и заявок в RejectedQueueScreen показывают параметр/единицу/связь, скрывают повтор на окончательных отказах и копируют заявку',
    (tester) async {
      tester.view.physicalSize = const Size(420, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      String? copiedText;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copiedText = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(() {
        tester.binding.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
      });

      final dp = (await tester.runAsync(() async {
        await Hive.openBox<String>('strings', bytes: Uint8List(0));
        await Hive.openBox<String>('account_state', bytes: Uint8List(0));
        final inv = await Hive.openBox<InventoryRecord>('inventory',
            bytes: Uint8List(0));
        await inv.put('eq-1', _machineWithUsage());
        final units =
            await Hive.openBox<UsageUnit>('usage_units', bytes: Uint8List(0));
        await units.put(
          'moto_hours',
          UsageUnit(
            value: 'moto_hours',
            displayName: 'Моточасы',
            shortName: 'м/ч',
          ),
        );

        final usageBox = await Hive.openBox<UsageUpdate>('usage_scans',
            bytes: Uint8List(0));
        final finalUsage = UsageUpdate(
          equipmentUuid: 'eq-1',
          usageParameterUuid: 'param-hours-uuid',
          usageParameterValue: 900,
          createdAt: '2026-12-20T09:15:00.000Z',
          lastError: 'Наработка меньше текущей, а уменьшать её запрещено.',
          ownerUuid: testOwner,
          ownerServer: testServer,
        );
        await usageBox.put(finalUsage.key(), finalUsage);

        // Привязанный осмотр «только наработка» — на карточке должна появиться пометка.
        final scansBox =
            await Hive.openBox<Scan>('scans', bytes: Uint8List(0));
        final linked = Scan(
          equipmentUuid: 'eq-1',
          resultStatus: 'closed',
          comment: 'Наработка: 900 м/ч',
          usageKeys: [finalUsage.key()],
          ownerUuid: testOwner,
          ownerServer: testServer,
        );
        await scansBox.put(linked.key(), linked);

        final reportsBox = await Hive.openBox<PeriodicTaskRequest>(
          'periodic_tasks',
          bytes: Uint8List(0),
        );
        final tooLongReport = PeriodicTaskRequest(
          equipmentUuid: 'eq-1',
          title: 'Проблема',
          description: 'Д' * 505,
          periodicityRule: 'once',
          nextDueAt: '2026-12-20T09:00:00.000Z',
          params: const {'target_type': 'ad_hoc', 'priority': 'high'},
          photos: const [],
          rejectedReason: ProblemReportStrings.rejectedOther,
          eventId: 'ev-long',
          ownerUuid: testOwner,
          ownerServer: testServer,
        );
        await reportsBox.put(tooLongReport.key(), tooLongReport);

        return testDataProvider();
      }))!;
      GlobalState.dataProvider = dp;
      Settings.dataProvider = dp;

      await tester.pumpWidget(
        MaterialApp(
          home: Provider<DataProvider>.value(
            value: dp,
            child: const RejectedQueueScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Вкладка «Наработка» активна первой: в списке компактная карточка,
      // по тапу открывается детальный экран UsageConflictScreen.
      expect(find.text('Компрессор К-100'), findsOneWidget);
      await tester.tap(find.text('Компрессор К-100'));
      await tester.pumpAndSettle();

      expect(find.byType(UsageConflictScreen), findsOneWidget);
      expect(find.text('Моточасы'), findsOneWidget);
      expect(find.text('900 м/ч'), findsOneWidget);
      expect(find.text(UsageQueueStrings.linkedInspectionNote), findsOneWidget);
      // Окончательный отказ наработки — кнопка «Повторить отправку» скрыта.
      expect(find.text(RejectedQueueStrings.usageRetryAction), findsNothing);
      expect(find.text('param-hours-uuid'), findsNothing);

      // Возвращаемся в список и переключаемся на «Заявки».
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Заявки'));
      await tester.pumpAndSettle();

      // Тапаем по карточке заявки -> открывается ProblemReportConflictScreen.
      await tester.tap(find.text('Компрессор К-100'));
      await tester.pumpAndSettle();
      expect(find.byType(ProblemReportConflictScreen), findsOneWidget);
      expect(
        find.text(RejectedQueueStrings.requestTooLongTitle),
        findsOneWidget,
      );

      // Описание > 500 символов — «Повторить отправку» скрыта, копирование работает.
      expect(find.text(RejectedQueueStrings.usageRetryAction), findsNothing);
      final copyBtn = find.text(RejectedQueueStrings.requestCopyData);
      await tester.scrollUntilVisible(
        copyBtn,
        300,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.ensureVisible(copyBtn);
      await tester.pumpAndSettle();
      expect(copyBtn, findsOneWidget);

      await tester.tap(copyBtn);
      await tester.pumpAndSettle();

      expect(copiedText, isNotNull);
      expect(copiedText, contains('Компрессор К-100'));
      expect(copiedText, contains(ProblemReportStrings.rejectedOther));
    },
  );

  testWidgets(
    'ScanConflictScreen показывает и копирует usageUpdates, типовую проблему и приоритет без сырых UUID',
    (tester) async {
      tester.view.physicalSize = const Size(420, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      String? copiedText;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copiedText = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(() {
        tester.binding.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
      });

      final scan = Scan(
        equipmentUuid: 'eq-1',
        equipmentName: 'Компрессор К-100',
        resultStatus: 'open',
        comment: 'Сильный нагрев',
        faultUuid: 'fault-overheat-uuid',
        isOtherFault: false,
        priority: 'high',
        usageUpdates: jsonEncode([
          {
            'usage_parameter_uuid': 'param-hours-uuid',
            'current_value': '1250.00',
          },
          {
            'usage_parameter_uuid': 'missing-param-uuid',
            'current_value': '42.50',
          },
        ]),
        lastError: ScanQueueStrings.errorNoRights,
        ownerUuid: testOwner,
        ownerServer: testServer,
      );

      final dp = (await tester.runAsync(() async {
        await Hive.openBox<String>('strings', bytes: Uint8List(0));
        await Hive.openBox<String>('account_state', bytes: Uint8List(0));
        final inv = await Hive.openBox<InventoryRecord>('inventory',
            bytes: Uint8List(0));
        await inv.put('eq-1', _machineWithUsage());
        final units =
            await Hive.openBox<UsageUnit>('usage_units', bytes: Uint8List(0));
        await units.put(
          'moto_hours',
          UsageUnit(
            value: 'moto_hours',
            displayName: 'Моточасы',
            shortName: 'м/ч',
          ),
        );
        final faults = await Hive.openBox<TypicalProblem>('typical_problems',
            bytes: Uint8List(0));
        await faults.put(
          'fault-overheat-uuid',
          TypicalProblem(
            id: 5,
            uuid: 'fault-overheat-uuid',
            title: 'Перегрев двигателя',
            defaultPriority: 'high',
            equipmentUUID: 'eq-1',
          ),
        );
        final scansBox =
            await Hive.openBox<Scan>('scans', bytes: Uint8List(0));
        await scansBox.put(scan.key(), scan);
        return testDataProvider();
      }))!;
      GlobalState.dataProvider = dp;
      Settings.dataProvider = dp;

      await tester.pumpWidget(MaterialApp(home: ScanConflictScreen(scan: scan)));
      await tester.pumpAndSettle();

      expect(find.text('Перегрев двигателя'), findsOneWidget);
      expect(find.text(Strings.high), findsOneWidget);
      expect(find.textContaining('Моточасы: 1250 м/ч'), findsOneWidget);
      expect(find.textContaining('42,5'), findsOneWidget);
      // Сырые UUID никогда не показываются пользователю.
      expect(find.textContaining('param-hours-uuid'), findsNothing);
      expect(find.textContaining('missing-param-uuid'), findsNothing);
      expect(find.textContaining('fault-overheat-uuid'), findsNothing);

      await tester.tap(find.text(ScanConflictStrings.copyData));
      await tester.pumpAndSettle();

      expect(copiedText, contains('Проблема: Перегрев двигателя'));
      expect(copiedText, contains('Приоритет: ${Strings.high}'));
      expect(copiedText, contains('Моточасы: 1250 м/ч'));
      expect(copiedText, isNot(contains('missing-param-uuid')));
      // Отменяем 3-секундный таймер кнопки «Данные скопированы» до завершения теста.
      await tester.pump(const Duration(seconds: 4));
    },
  );

  testWidgets(
    'Сервис → Сбросить осмотры предлагает «Удалить только отклонённые» и сохраняет ожидающие связи',
    (tester) async {
      final dp = (await tester.runAsync(() async {
        await Hive.openBox<String>('strings', bytes: Uint8List(0));
        await Hive.openBox<String>('account_state', bytes: Uint8List(0));
        final scans = await Hive.openBox<Scan>('scans', bytes: Uint8List(0));
        await Hive.openBox<Scan>('pending_scans', bytes: Uint8List(0));

        final waiting = Scan(
          equipmentUuid: 'eq-1',
          taskUuid: 'task-wait',
          resultStatus: 'done',
          comment: 'Ждёт связи',
          ownerUuid: testOwner,
          ownerServer: testServer,
        );
        final rejected = Scan(
          equipmentUuid: 'eq-2',
          taskUuid: 'task-rej',
          resultStatus: 'done',
          comment: 'Отклонён',
          lastError: ScanQueueStrings.errorClosedByOther,
          ownerUuid: testOwner,
          ownerServer: testServer,
        );
        final foreign = Scan(
          equipmentUuid: 'eq-3',
          taskUuid: 'task-foreign',
          resultStatus: 'done',
          comment: 'Чужой отклонённый',
          lastError: ScanQueueStrings.errorClosedByOther,
          ownerUuid: 'other-user',
          ownerServer: testServer,
        );
        await scans.put(waiting.key(), waiting);
        await scans.put(rejected.key(), rejected);
        await scans.put(foreign.key(), foreign);
        return testDataProvider();
      }))!;

      GlobalState.dataProvider = dp;
      Settings.dataProvider = dp;

      final router = GoRouter(
        initialLocation: '/actions',
        routes: [
          GoRoute(
            path: '/actions',
            builder: (_, __) => const QRActions(),
          ),
        ],
      );
      addTearDown(router.dispose);

      await tester.pumpWidget(
        Provider<DataProvider>.value(
          value: dp,
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.pumpAndSettle();

      final serviceTile = find.text('Сервис');
      await tester.scrollUntilVisible(serviceTile, 200);
      await tester.ensureVisible(serviceTile);
      await tester.pumpAndSettle();
      await tester.tap(serviceTile);
      await tester.pumpAndSettle();

      final resetBtn = find.text('Сбросить осмотры');
      await tester.scrollUntilVisible(resetBtn, 200);
      await tester.ensureVisible(resetBtn);
      await tester.pumpAndSettle();
      await tester.tap(resetBtn);
      await tester.pumpAndSettle();

      // Показывается разбивка и безопасная кнопка удаления только отклонённых.
      expect(
        find.textContaining('Ждут связи: 1 · Отклонены сервером: 1'),
        findsOneWidget,
      );
      final onlyRejectedBtn =
          find.text(DialogStrings.resetScansRejectedOnlyConfirm(1));
      expect(onlyRejectedBtn, findsOneWidget);
      expect(find.text(DialogStrings.resetScansAllConfirm(2)), findsOneWidget);

      await tester.tap(onlyRejectedBtn);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();

      expect(find.text(DialogStrings.rejectedScansReset), findsOneWidget);
      // Ожидающий осмотр и чужой осмотр сохранены; свой отклонённый удалён.
      expect(dp.rejectedScansCount.value, 0);
      expect(dp.myQueuedScansCount, 1);
      expect(dp.scanBox.length, 2);
      NotificationsService.instance.onLogout();
    },
  );
}

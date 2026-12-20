import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hive_ce/hive.dart';
import 'package:provider/provider.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/settings.dart';
import 'package:qr_scan_industry/src/data/data_provider.dart';
import 'package:qr_scan_industry/src/http/api.dart';
import 'package:qr_scan_industry/src/model/inventory_record.dart';
import 'package:qr_scan_industry/src/model/pending_repair.dart';
import 'package:qr_scan_industry/src/model/pending_repair_update.dart';
import 'package:qr_scan_industry/src/model/periodic_task_request.dart';
import 'package:qr_scan_industry/src/model/repair.dart';
import 'package:qr_scan_industry/src/model/scan.dart';
import 'package:qr_scan_industry/src/model/usage_update.dart';
import 'package:qr_scan_industry/src/notifications/notifications_service.dart';
import 'package:qr_scan_industry/src/qr/problem_report_conflict_screen.dart';
import 'package:qr_scan_industry/src/qr/qa_actions.dart';
import 'package:qr_scan_industry/src/qr/rejected_queue_screen.dart';
import 'package:qr_scan_industry/src/qr/scan_conflict_screen.dart';
import 'package:qr_scan_industry/src/repairs/repair_conflict_screen.dart';
import 'package:qr_scan_industry/strings.dart';

import 'support/test_data_provider.dart';

Scan _rejectedScan({
  required String id,
  required String equipmentName,
  required String reason,
  String? taskTitle,
  String? createdAt,
}) =>
    Scan(
      equipmentUuid: 'eq-$id',
      equipmentName: equipmentName,
      taskUuid: 'task-$id',
      taskTitle: taskTitle,
      resultStatus: 'done',
      comment: 'Комментарий $id',
      createdAt: createdAt ?? '2026-12-20T10:00:00.000Z',
      lastError: reason,
      eventId: 'ev-$id',
      ownerUuid: testOwner,
      ownerServer: testServer,
    );

PendingRepair _rejectedDraft({
  required String id,
  required String equipmentName,
  String? lastError,
  Map<String, String> photoErrors = const {},
  String ownerUuid = testOwner,
}) =>
    PendingRepair(
      localId: 'draft-$id',
      equipmentUuid: 'eq-r-$id',
      equipmentName: equipmentName,
      startedAt: DateTime.utc(2026, 12, 20, 9, 0),
      createdAt: DateTime.utc(2026, 12, 20, 9, 0),
      lastError: lastError,
      photoErrors: photoErrors,
      ownerUuid: ownerUuid,
      ownerServer: testServer,
    );

PendingRepairUpdate _rejectedUpdate({
  required String id,
  required String equipmentName,
  required String lastError,
  String ownerUuid = testOwner,
}) =>
    PendingRepairUpdate(
      repairUuid: 'rep-uuid-$id',
      repairId: 42,
      equipmentName: equipmentName,
      baseStatus: 'open',
      createdAt: DateTime.utc(2026, 12, 20, 11, 0),
      lastError: lastError,
      ownerUuid: ownerUuid,
      ownerServer: testServer,
    );

UsageUpdate _rejectedUsage({
  required String id,
  required double value,
  required String reason,
}) =>
    UsageUpdate(
      equipmentUuid: 'eq-u-$id',
      usageParameterUuid: 'param-$id',
      usageParameterValue: value,
      createdAt: '2026-12-20T08:00:00.000Z',
      lastError: reason,
      ownerUuid: testOwner,
      ownerServer: testServer,
    );

PeriodicTaskRequest _rejectedReport({
  required String id,
  required String description,
  required String reason,
  List<String>? photos = const [],
}) =>
    PeriodicTaskRequest(
      equipmentUuid: 'eq-p-$id',
      title: 'Проблема',
      description: description,
      periodicityRule: 'once',
      nextDueAt: '2026-12-20T07:00:00.000Z',
      params: const {'target_type': 'ad_hoc', 'priority': 'high'},
      photos: photos,
      eventId: 'ev-report-$id',
      rejectedReason: reason,
      ownerUuid: testOwner,
      ownerServer: testServer,
    );

void main() {
  late Directory dir;

  setUpAll(() {
    Hive.registerAdapter(ScanAdapter(), override: true);
    Hive.registerAdapter(UsageUpdateAdapter(), override: true);
    Hive.registerAdapter(PeriodicTaskRequestAdapter(), override: true);
    Hive.registerAdapter(PendingRepairAdapter(), override: true);
    Hive.registerAdapter(PendingRepairUpdateAdapter(), override: true);
    Hive.registerAdapter(RepairConsumptionAdapter(), override: true);
    Hive.registerAdapter(RepairNormItemAdapter(), override: true);
    Hive.registerAdapter(InventoryAdapter(), override: true);
  });

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('rejected_queue_screen');
    Hive.init(dir.path);
    API.simulateOffline = true;
    await signInBeforeProvider();
  });

  tearDown(() async {
    API.simulateOffline = false;
    NotificationsService.instance.onLogout();
    await Hive.close();
    await dir.delete(recursive: true);
  });

  test('PeriodicTaskRequestAdapter читает запись с photos == null без падения',
      () async {
    final box = await Hive.openBox<PeriodicTaskRequest>('periodic_tasks');
    final task = _rejectedReport(
      id: 'null-photos',
      description: 'Без фото',
      reason: ProblemReportStrings.rejectedOther,
      photos: null,
    );
    await box.put(task.key(), task);
    await box.close();

    final reopened = await Hive.openBox<PeriodicTaskRequest>('periodic_tasks');
    final restored = reopened.get(task.key());
    expect(restored, isNotNull);
    expect(restored!.photos, isNull);
    expect(restored.description, 'Без фото');
    expect(restored.rejectedReason, ProblemReportStrings.rejectedOther);
  });

  test('rejectedRepairsCount считает свои отклонённые черновики, правки и photoErrors',
      () async {
    final draftBox = await Hive.openBox<PendingRepair>('pending_repairs');
    final updateBox =
        await Hive.openBox<PendingRepairUpdate>('pending_repair_updates');

    final mineRejected = _rejectedDraft(
      id: '1',
      equipmentName: 'Насос Н-1',
      lastError: 'Оборудование уже в ремонте',
    );
    final minePhotoOnly = _rejectedDraft(
      id: '2',
      equipmentName: 'Насос Н-2',
      photoErrors: const {'/tmp/bad.jpg': 'Файл больше 10 МБ'},
    );
    final mineNormal = _rejectedDraft(
      id: '3',
      equipmentName: 'Насос Н-3',
    );
    final foreignRejected = _rejectedDraft(
      id: '4',
      equipmentName: 'Чужой насос',
      lastError: 'Ошибка',
      ownerUuid: 'other-user',
    );
    final mineUpdate = _rejectedUpdate(
      id: '10',
      equipmentName: 'Компрессор К-1',
      lastError: 'Ремонт изменился на сервере',
    );

    await draftBox.put(mineRejected.localId, mineRejected);
    await draftBox.put(minePhotoOnly.localId, minePhotoOnly);
    await draftBox.put(mineNormal.localId, mineNormal);
    await draftBox.put(foreignRejected.localId, foreignRejected);
    await updateBox.put(
      pendingRepairUpdateKey(mineUpdate.repairUuid, testOwner, testServer),
      mineUpdate,
    );

    final dp = await testDataProvider();
    expect(dp.rejectedRepairsCount.value, 3);
    expect(dp.rejectedRepairDrafts, hasLength(2));
    expect(dp.rejectedRepairUpdates, hasLength(1));

    await dp.deletePendingRepair(mineRejected.localId);
    expect(dp.rejectedRepairsCount.value, 2);
  });

  testWidgets(
    'главная показывает единую полосу с разбивкой, не открывает ScanConflictScreen сама и держит legacy отдельно',
    (tester) async {
      final dp = (await tester.runAsync(() async {
        final scans = await Hive.openBox<Scan>('scans');
        final s1 = _rejectedScan(
          id: '1',
          equipmentName: 'Конвейер КЛ-1',
          reason: ScanQueueStrings.errorClosedByOther,
        );
        final s2 = _rejectedScan(
          id: '2',
          equipmentName: 'Конвейер КЛ-2',
          reason: ScanQueueStrings.errorTakenByOther,
        );
        final legacyUnowned = Scan(
          equipmentUuid: 'eq-legacy',
          resultStatus: 'done',
          comment: 'Старая запись без владельца',
        );
        await scans.put(s1.key(), s1);
        await scans.put(s2.key(), s2);
        await scans.put(legacyUnowned.key(), legacyUnowned);

        final drafts = await Hive.openBox<PendingRepair>('pending_repairs');
        final d1 = _rejectedDraft(
          id: '1',
          equipmentName: 'Станок С-1',
          lastError: 'Оборудование уже в ремонте',
        );
        await drafts.put(d1.localId, d1);

        final usage = await Hive.openBox<UsageUpdate>('usage_scans');
        final u1 = _rejectedUsage(
          id: '1',
          value: 15,
          reason: 'Показание меньше текущего',
        );
        await usage.put(u1.key(), u1);

        final reports =
            await Hive.openBox<PeriodicTaskRequest>('periodic_tasks');
        final r1 = _rejectedReport(
          id: '1',
          description: 'Течь масла',
          reason: ProblemReportStrings.rejectedNotFound,
        );
        await reports.put(r1.key(), r1);

        return testDataProvider();
      }))!;

      GlobalState.dataProvider = dp;
      Settings.dataProvider = dp;

      final router = GoRouter(
        initialLocation: '/actions',
        routes: [
          GoRoute(
            path: '/actions',
            pageBuilder: (_, __) => const NoTransitionPage<void>(
              child: QRActions(),
            ),
          ),
          GoRoute(
            path: '/rejected_queue',
            pageBuilder: (_, state) => NoTransitionPage<void>(
              child: RejectedQueueScreen(
                initialTab: state.extra is RejectedQueueTab
                    ? state.extra as RejectedQueueTab
                    : null,
              ),
            ),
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

      // Автооткрытия конфликта поверх главной больше нет.
      expect(find.byType(ScanConflictScreen), findsNothing);
      expect(find.byType(QRActions), findsOneWidget);

      // Единый баннер на главной без счётчиков.
      expect(find.text(RejectedQueueStrings.bannerTitle), findsOneWidget);
      expect(find.text(RejectedQueueStrings.bannerSubtitle), findsOneWidget);
      // Одноразовая миграция legacy остаётся отдельным баннером.
      expect(find.text('Требуется восстановление очереди'), findsOneWidget);

      // Тап по сводной полосе открывает единый экран со вкладками без счётчиков.
      await tester.tap(find.text(RejectedQueueStrings.bannerTitle));
      await tester.pumpAndSettle();

      expect(find.byType(RejectedQueueScreen), findsOneWidget);
      expect(find.text('Ошибки отправки'), findsOneWidget);
      expect(find.text('Осмотры'), findsOneWidget);
      expect(find.text('Ремонты'), findsOneWidget);
      expect(find.text('Наработка'), findsOneWidget);
      expect(find.text('Заявки'), findsOneWidget);
      NotificationsService.instance.onLogout();
    },
  );

  testWidgets(
    'при 1 непустой категории вкладок нет; можно открыть 2-й осмотр без удаления 1-го и вернуться в список',
    (tester) async {
      final dp = (await tester.runAsync(() async {
        final scans = await Hive.openBox<Scan>('scans');
        final s1 = _rejectedScan(
          id: 'first',
          equipmentName: 'Первый агрегат',
          reason: ScanQueueStrings.errorClosedByOther,
          createdAt: '2026-12-20T12:00:00.000Z',
        );
        final s2 = _rejectedScan(
          id: 'second',
          equipmentName: 'Второй агрегат',
          reason: ScanQueueStrings.errorTakenByOther,
          createdAt: '2026-12-20T11:00:00.000Z',
        );
        await scans.put(s1.key(), s1);
        await scans.put(s2.key(), s2);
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

      // При одной категории вкладки скрыты — сразу список.
      expect(find.text('Осмотры'), findsNothing);
      expect(find.text('Первый агрегат'), findsOneWidget);
      expect(find.text('Второй агрегат'), findsOneWidget);

      // Открываем сразу 2-й осмотр, не удаляя 1-й.
      await tester.tap(find.text('Второй агрегат'));
      await tester.pumpAndSettle();

      expect(find.byType(ScanConflictScreen), findsOneWidget);
      expect(find.text('Второй агрегат'), findsOneWidget);

      // «Назад» возвращает в список, без конвейера на 1-й осмотр.
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();

      expect(find.byType(ScanConflictScreen), findsNothing);
      expect(find.byType(RejectedQueueScreen), findsOneWidget);
      expect(find.text('Первый агрегат'), findsOneWidget);
      expect(find.text('Второй агрегат'), findsOneWidget);
    },
  );

  testWidgets(
    'переключение вкладок на 360px без переполнения и автопереход при опустошении вкладки',
    (tester) async {
      tester.view.physicalSize = const Size(360, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      late String openedLocation;
      final dp = (await tester.runAsync(() async {
        final drafts = await Hive.openBox<PendingRepair>('pending_repairs');
        final d1 = _rejectedDraft(
          id: 'r1',
          equipmentName: 'Гидравлический пресс П-100',
          lastError: 'Оборудование уже в ремонте',
        );
        await drafts.put(d1.localId, d1);

        final usage = await Hive.openBox<UsageUpdate>('usage_scans');
        final u1 = _rejectedUsage(
          id: 'u1',
          value: 250,
          reason: 'Показание меньше текущего',
        );
        await usage.put(u1.key(), u1);

        final reports =
            await Hive.openBox<PeriodicTaskRequest>('periodic_tasks');
        final p1 = _rejectedReport(
          id: 'p1',
          description: 'Вибрация подшипника',
          reason: ProblemReportStrings.rejectedNotFound,
        );
        await reports.put(p1.key(), p1);

        return testDataProvider();
      }))!;

      GlobalState.dataProvider = dp;
      Settings.dataProvider = dp;

      final router = GoRouter(
        initialLocation: '/rejected_queue',
        routes: [
          GoRoute(
            path: '/rejected_queue',
            pageBuilder: (_, __) => const NoTransitionPage<void>(
              child: RejectedQueueScreen(),
            ),
          ),
          GoRoute(
            path: '/repair_draft/:localId',
            pageBuilder: (_, state) {
              openedLocation = state.matchedLocation;
              return NoTransitionPage<void>(
                child: Scaffold(
                  body: Text('Draft ${state.pathParameters['localId']}'),
                ),
              );
            },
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

      expect(tester.takeException(), isNull);
      // Показаны только 3 непустые вкладки (осмотров нет), без счётчиков.
      expect(find.text('Осмотры'), findsNothing);
      expect(find.text('Ремонты'), findsOneWidget);
      expect(find.text('Наработка'), findsOneWidget);
      expect(find.text('Заявки'), findsOneWidget);

      // Переходим во вкладку «Заявки» — в списке компактная карточка без
      // инлайн-кнопок. Тап открывает детальный экран заявки.
      final reportsTab = find.text('Заявки');
      await tester.ensureVisible(reportsTab);
      await tester.pumpAndSettle();
      await tester.tap(reportsTab);
      await tester.pumpAndSettle();
      expect(find.text(ProblemReportStrings.retry), findsNothing);
      expect(find.text(ProblemReportStrings.rejectedNotFound), findsOneWidget);

      await tester.tap(find.text(ProblemReportStrings.rejectedNotFound));
      await tester.pumpAndSettle();
      expect(find.byType(ProblemReportConflictScreen), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Вибрация подшипника'),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      expect(find.text('Вибрация подшипника'), findsOneWidget);

      await tester.runAsync(() async {
        await tester.tap(find.text(RejectedQueueStrings.usageRetryAction));
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pumpAndSettle();

      // Детальный экран закрылся, вкладка «Заявки» исчезла, экран
      // автоматически переключился на «Ремонты».
      expect(find.byType(ProblemReportConflictScreen), findsNothing);
      expect(find.text('Заявки'), findsNothing);
      expect(find.text('Ремонты'), findsOneWidget);
      expect(find.text('Наработка'), findsOneWidget);
      expect(find.text('Гидравлический пресс П-100'), findsOneWidget);

      // Тап по карточке черновика ремонта открывает RepairConflictScreen,
      // а кнопка «Вернуть в редактирование» ведёт в `/repair_draft/:localId`.
      await tester.tap(find.text('Гидравлический пресс П-100'));
      await tester.pumpAndSettle();
      expect(find.byType(RepairConflictScreen), findsOneWidget);
      expect(find.text(RejectedQueueStrings.repairDraftBadge), findsOneWidget);

      await tester.tap(find.text(RepairCardStrings.returnToEditing));
      await tester.pumpAndSettle();
      expect(openedLocation, '/repair_draft/draft-r1');
    },
  );
}

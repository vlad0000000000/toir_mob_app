import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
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
import 'package:qr_scan_industry/src/model/periodic_task_request.dart';
import 'package:qr_scan_industry/src/model/repair.dart';
import 'package:qr_scan_industry/src/model/scan.dart';
import 'package:qr_scan_industry/src/model/usage_update.dart';
import 'package:qr_scan_industry/src/model/user.dart';
import 'package:qr_scan_industry/src/notifications/notifications_service.dart';
import 'package:qr_scan_industry/src/qr/inspection_camera_draft.dart';
import 'package:qr_scan_industry/src/qr/qa_actions.dart';
import 'package:qr_scan_industry/src/qr/qr_result_screen.dart';
import 'package:qr_scan_industry/src/repairs/repair_camera_draft.dart';
import 'package:qr_scan_industry/src/data/repair_photo_files.dart';
import 'package:qr_scan_industry/src/repairs/repair_detail_screen.dart';

import 'support/test_data_provider.dart';

/// Минимальный валидный 1x1 PNG — проходит `validatePhotoBytes` и декодируется
/// в `Image.memory` без сетевых обращений.
final Uint8List _tinyPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);

InventoryRecord _machine() => const InventoryRecord(
      id: 42,
      uuid: 'eq-cam-1',
      name: 'Компрессор №1',
      typeModel: 'K-100',
      serialNumber: 'SN-42',
      state: 'operational',
    );

void main() {
  late Directory dir;
  late String previousBaseUrl;

  setUpAll(() {
    Hive
      ..registerAdapter(UserAdapter(), override: true)
      ..registerAdapter(InventoryAdapter(), override: true)
      ..registerAdapter(UsageParameterAdapter(), override: true);
  });

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('camera_draft_test');
    Hive.init(dir.path);
    dotenv.testLoad(fileInput: 'API_ENDPOINT=http://127.0.0.1:9');
    previousBaseUrl = API.baseUrl;
    API.baseUrl = 'http://127.0.0.1:9';
    API.simulateOffline = true;
    InspectionCameraDraftStore.clock = DateTime.now;
    InspectionCameraDraftStore.lostPhotoBytesReaderOverride = null;
  });

  tearDown(() async {
    NotificationsService.instance.onLogout();
    API.simulateOffline = false;
    InspectionCameraDraftStore.clock = DateTime.now;
    InspectionCameraDraftStore.lostPhotoBytesReaderOverride = null;
    API.baseUrl = previousBaseUrl;
    GlobalState.authUser = null;
    await Hive.close();
    await dir.delete(recursive: true);
  });

  test('черновик камеры изолирован по аккаунту и истекает через 30 минут',
      () async {
    final dp = await testDataProvider();
    GlobalState.dataProvider = dp;
    var now = DateTime(2026, 12, 6, 10, 0);
    InspectionCameraDraftStore.clock = () => now;

    await InspectionCameraDraftStore.save(
      dp.stringBox,
      accountScope: 'scope-a',
      draft: InspectionCameraDraft(
        equipmentUuid: 'eq-cam-1',
        comment: 'Течь масла на фланце',
        photos: [base64Encode(_tinyPng), '', ''],
        targetSlot: 1,
        createdAt: now,
      ),
    );

    expect(
      InspectionCameraDraftStore.load(dp.stringBox, accountScope: 'scope-b'),
      isNull,
    );
    final loaded =
        InspectionCameraDraftStore.load(dp.stringBox, accountScope: 'scope-a');
    expect(loaded, isNotNull);
    expect(loaded!.comment, 'Течь масла на фланце');
    expect(loaded.targetSlot, 1);

    now = now.add(const Duration(minutes: 31));
    expect(
      InspectionCameraDraftStore.load(dp.stringBox, accountScope: 'scope-a'),
      isNull,
    );
  });

  testWidgets(
    'пересоздание экрана после камеры восстанавливает комментарий и снятое фото',
    (tester) async {
      final now = DateTime(2026, 12, 6, 10, 0);
      InspectionCameraDraftStore.clock = () => now;
      InspectionCameraDraftStore.lostPhotoBytesReaderOverride =
          () async => _tinyPng;

      final machine = _machine();
      API.simulateOffline = true;
      final dp = (await tester.runAsync(() async {
        await signInBeforeProvider();
        await Hive.openBox<String>('strings', bytes: Uint8List(0));
        await Hive.openBox<String>('account_state', bytes: Uint8List(0));
        final invBox =
            await Hive.openBox<InventoryRecord>('inventory', bytes: Uint8List(0));
        await invBox.put(machine.uuid, machine);
        final provider = await testDataProvider();
        await InspectionCameraDraftStore.save(
          provider.stringBox,
          accountScope: provider.activeAccountScope,
          draft: InspectionCameraDraft(
            equipmentUuid: machine.uuid,
            comment: 'Вибрация подшипника',
            photos: const ['', '', ''],
            targetSlot: 0,
            createdAt: now,
          ),
        );
        return provider;
      }))!;
      GlobalState.dataProvider = dp;
      Settings.dataProvider = dp;

      final router = GoRouter(
        initialLocation: '/qr_result',
        routes: [
          GoRoute(
            path: '/qr_result',
            builder: (_, __) => QRResultScreen(
              machine,
              openDateTime: now.toIso8601String(),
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
      // Позволяем реальному I/O записи файла в RepairPhotoFiles.save завершиться.
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pumpAndSettle();

      // Комментарий восстановлен.
      expect(find.text('Вибрация подшипника'), findsOneWidget);
      // Фото из retrieveLostData подставилось в первый слот, а черновик очищен.
      expect(find.byType(Image), findsOneWidget);
      expect(
        InspectionCameraDraftStore.load(
          dp.stringBox,
          accountScope: dp.activeAccountScope,
        ),
        isNull,
      );
    },
  );

  testWidgets(
    'холодный старт QRActions с черновиком камеры открывает /qr_result '
    '(а не /details/:id) и для удалённого оборудования — /qr_result_removed',
    (tester) async {
      final now = DateTime(2026, 12, 6, 10, 0);
      InspectionCameraDraftStore.clock = () => now;
      InspectionCameraDraftStore.lostPhotoBytesReaderOverride =
          () async => _tinyPng;

      final machine = _machine();
      API.simulateOffline = true;
      final dp = (await tester.runAsync(() async {
        await signInBeforeProvider();
        await Hive.openBox<String>('strings', bytes: Uint8List(0));
        await Hive.openBox<String>('account_state', bytes: Uint8List(0));
        final invBox =
            await Hive.openBox<InventoryRecord>('inventory', bytes: Uint8List(0));
        await invBox.put(machine.uuid, machine);
        final provider = await testDataProvider();
        await InspectionCameraDraftStore.save(
          provider.stringBox,
          accountScope: provider.activeAccountScope,
          draft: InspectionCameraDraft(
            equipmentUuid: machine.uuid,
            comment: 'Холодный возврат',
            photos: const ['', '', ''],
            targetSlot: 0,
            problemKind: 'other',
            priorityValue: 'high',
            createdAt: now,
          ),
        );
        return provider;
      }))!;
      GlobalState.dataProvider = dp;
      Settings.dataProvider = dp;

      String? openedRoute;
      final router = GoRouter(
        initialLocation: '/actions',
        routes: [
          GoRoute(
            path: '/actions',
            builder: (_, __) => const QRActions(),
          ),
          GoRoute(
            path: '/details/:index',
            builder: (_, __) {
              openedRoute = '/details';
              return const Scaffold(body: Text('WRONG_DETAILS'));
            },
          ),
          GoRoute(
            path: '/qr_result',
            builder: (_, state) {
              openedRoute = '/qr_result';
              final extra = state.extra as InventoryRecord;
              return QRResultScreen(
                extra,
                openDateTime: now.toIso8601String(),
              );
            },
          ),
          GoRoute(
            path: '/qr_result_removed',
            builder: (_, state) {
              openedRoute = '/qr_result_removed';
              final extra = state.extra as InventoryRecord;
              return QRResultScreen(
                extra,
                openDateTime: now.toIso8601String(),
                removedEquipment: true,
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
      // Позволяем реальному I/O записи файла в RepairPhotoFiles.save завершиться.
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pumpAndSettle();

      expect(openedRoute, '/qr_result');
      expect(find.text('WRONG_DETAILS'), findsNothing);
      expect(find.text('Холодный возврат'), findsOneWidget);
      expect(find.byType(Image), findsOneWidget);

      // Проверяем также удалённое оборудование (/qr_result_removed).
      openedRoute = null;
      await tester.runAsync(() async {
        await InspectionCameraDraftStore.save(
          dp.stringBox,
          accountScope: dp.activeAccountScope,
          draft: InspectionCameraDraft(
            equipmentUuid: 'eq-removed-9',
            removedEquipment: true,
            removedEquipmentName: 'Списанный станок',
            comment: 'Списано',
            photos: const ['', '', ''],
            targetSlot: 0,
            createdAt: now,
          ),
        );
      });
      final router2 = GoRouter(
        initialLocation: '/actions',
        routes: [
          GoRoute(
            path: '/actions',
            builder: (_, __) => const QRActions(),
          ),
          GoRoute(
            path: '/qr_result_removed',
            builder: (_, state) {
              openedRoute = '/qr_result_removed';
              final extra = state.extra as InventoryRecord;
              return Scaffold(body: Text('REMOVED:${extra.name}'));
            },
          ),
        ],
      );
      addTearDown(router2.dispose);
      await tester.pumpWidget(
        Provider<DataProvider>.value(
          value: dp,
          child: MaterialApp.router(routerConfig: router2),
        ),
      );
      await tester.pumpAndSettle();

      expect(openedRoute, '/qr_result_removed');
      expect(find.text('REMOVED:Списанный станок'), findsOneWidget);
      NotificationsService.instance.onLogout();
    },
  );

  testWidgets(
    'RepairDetailScreen восстанавливает комментарий и потерянное фото из '
    'RepairCameraDraftStore после гибели Activity',
    (tester) async {
      final photosDir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('repair_cam_draft_photos_'),
      );
      addTearDown(() async {
        RepairPhotoFiles.dirOverrideForTest = null;
        PaintingBinding.instance.imageCache.clear();
        if (photosDir != null && await photosDir.exists()) {
          try {
            await photosDir.delete(recursive: true);
          } catch (_) {}
        }
      });
      RepairPhotoFiles.dirOverrideForTest = photosDir;

      final now = DateTime(2026, 12, 6, 10, 0);
      InspectionCameraDraftStore.clock = () => now;
      InspectionCameraDraftStore.lostPhotoBytesReaderOverride =
          () async => _tinyPng;

      final dp = (await tester.runAsync(() async {
        Hive.registerAdapter(PendingRepairAdapter(), override: true);
        Hive.registerAdapter(RepairConsumptionAdapter(), override: true);
        await signInBeforeProvider();
        await Hive.openBox<String>('strings', bytes: Uint8List(0));
        await Hive.openBox<String>('account_state', bytes: Uint8List(0));
        await Hive.openBox<PendingRepair>('pending_repairs',
            bytes: Uint8List(0));
        final provider = await testDataProvider();
        await provider.pendingRepairBox.put(
          'draft-cam-1',
          PendingRepair(
            localId: 'draft-cam-1',
            equipmentUuid: 'eq-cam-1',
            equipmentName: 'Компрессор №1',
            startedAt: now,
            createdAt: now,
            comment: 'Исходный',
            ownerUuid: testOwner,
            ownerServer: API.baseUrl,
          ),
        );
        await RepairCameraDraftStore.save(
          provider.stringBox,
          accountScope: provider.activeAccountScope,
          draft: RepairCameraDraft(
            repairUuid: '',
            draftLocalId: 'draft-cam-1',
            comment: 'Дописано до камеры',
            userEdited: true,
            createdAt: now,
          ),
        );
        return provider;
      }))!;
      GlobalState.dataProvider = dp;
      Settings.dataProvider = dp;

      final router = GoRouter(
        initialLocation: '/repair_draft/draft-cam-1',
        routes: [
          GoRoute(
            path: '/repair_draft/:localId',
            builder: (_, state) => RepairDetailScreen(
              repairUuid: '',
              draftLocalId: state.pathParameters['localId'],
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
      // Позволяем postFrameCallback и реальному I/O записи снимка завершиться.
      for (var i = 0; i < 20; i++) {
        await tester.pump();
        if (dp.pendingRepairBox.get('draft-cam-1')?.photoPaths.isNotEmpty ??
            false) {
          break;
        }
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
      }
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Дописано до камеры'), findsOneWidget);
      final updated = dp.pendingRepairBox.get('draft-cam-1');
      expect(updated?.photoPaths, hasLength(1));
      expect(
        RepairCameraDraftStore.load(
          dp.stringBox,
          accountScope: dp.activeAccountScope,
        ),
        isNull,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  testWidgets(
    'восстановленная из черновика камеры наработка не сбрасывается при отправке '
    'и компонент восстанавливается без локального кэша (A1)',
    (tester) async {
      final now = DateTime(2026, 12, 6, 10, 0);
      InspectionCameraDraftStore.clock = () => now;
      InspectionCameraDraftStore.lostPhotoBytesReaderOverride = () async => null;

      final machineWithUsage = InventoryRecord(
        id: 77,
        uuid: 'eq-usage-cam',
        name: 'Насос ВН-5',
        typeModel: 'ВН-5',
        serialNumber: 'SN-77',
        state: 'operational',
        usageParameters: [
          UsageParameter(
            id: 1,
            uuid: 'param-hours',
            unitType: 'hours',
            currentValue: 100,
            prohibitDecrease: true,
            createMaintenanceTasks: false,
            lastMaintenanceValue: null,
            maintenanceInterval: null,
            nextMaintenanceValue: null,
          ),
        ],
      );

      final dp = (await tester.runAsync(() async {
        Hive
          ..registerAdapter(ScanAdapter(), override: true)
          ..registerAdapter(UsageUpdateAdapter(), override: true)
          ..registerAdapter(PeriodicTaskRequestAdapter(), override: true);
        await signInBeforeProvider();
        await Hive.openBox<String>('strings', bytes: Uint8List(0));
        await Hive.openBox<String>('account_state', bytes: Uint8List(0));
        final invBox = await Hive.openBox<InventoryRecord>('inventory',
            bytes: Uint8List(0));
        await invBox.put(machineWithUsage.uuid, machineWithUsage);
        await Hive.openBox<Scan>('scans', bytes: Uint8List(0));
        await Hive.openBox<Scan>('pending_scans', bytes: Uint8List(0));
        await Hive.openBox<UsageUpdate>('usage_scans', bytes: Uint8List(0));
        await Hive.openBox<UsageUpdate>('pending_usage_scans',
            bytes: Uint8List(0));
        await Hive.openBox<PeriodicTaskRequest>('periodic_tasks',
            bytes: Uint8List(0));
        await Hive.openBox<PeriodicTaskRequest>('pending_periodic_tasks',
            bytes: Uint8List(0));
        final provider = await testDataProvider();
        await InspectionCameraDraftStore.save(
          provider.stringBox,
          accountScope: provider.activeAccountScope,
          draft: InspectionCameraDraft(
            equipmentUuid: machineWithUsage.uuid,
            comment: 'Шум в узле',
            photos: const ['', '', ''],
            targetSlot: 0,
            problemKind: 'other',
            priorityValue: 'high',
            componentUuid: 'comp-1',
            componentName: 'Подшипник',
            componentKind: 'node',
            componentPath: const ['Привод', 'Подшипник'],
            usageUpdates: const [
              {
                'usage_parameter_uuid': 'param-hours',
                'usage_parameter_value': 125.0,
                'equipment_uuid': 'eq-usage-cam',
              },
            ],
            createdAt: now,
          ),
        );
        return provider;
      }))!;
      GlobalState.dataProvider = dp;
      Settings.dataProvider = dp;

      final router = GoRouter(
        initialLocation: '/qr_result',
        routes: [
          GoRoute(
            path: '/qr_result',
            builder: (_, __) => QRResultScreen(
              machineWithUsage,
              openDateTime: now.toIso8601String(),
            ),
          ),
          GoRoute(
            path: '/actions',
            builder: (_, __) => const Scaffold(body: Text('ACTIONS')),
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

      // Восстановленная наработка видна в строке.
      expect(find.textContaining('125'), findsOneWidget);

      // Нажимаем «Отправить» и подтверждаем — восстановленная наработка 125
      // и компонент comp-1 обязаны попасть в очереди (без сброса наработки к 100
      // и даже при пустом кэше структуры оборудования).
      await tester.tap(find.text('Отправить'));
      await tester.pumpAndSettle();
      final sendButtons = find.text('Отправить');
      await tester.tap(sendButtons.last);
      await tester.pumpAndSettle();

      expect(dp.scanUsageBox.values, hasLength(1));
      expect(dp.scanUsageBox.values.single.usageParameterValue, 125.0);
      expect(dp.periodicTaskBox.values, hasLength(1));
      expect(dp.periodicTaskBox.values.single.componentUuid, 'comp-1');
    },
  );

  testWidgets(
    'QRActions находит пересозданный черновик ремонта (withoutComponentId) '
    'и открывает его карточку при холодном возврате камеры (A1)',
    (tester) async {
      final now = DateTime(2026, 12, 6, 10, 0);
      InspectionCameraDraftStore.clock = () => now;
      final swappedId = PendingRepair.withoutComponentId('draft-orig-1');

      final dp = (await tester.runAsync(() async {
        Hive.registerAdapter(PendingRepairAdapter(), override: true);
        Hive.registerAdapter(RepairConsumptionAdapter(), override: true);
        await signInBeforeProvider();
        await Hive.openBox<String>('strings', bytes: Uint8List(0));
        await Hive.openBox<String>('account_state', bytes: Uint8List(0));
        await Hive.openBox<PendingRepair>('pending_repairs',
            bytes: Uint8List(0));
        final provider = await testDataProvider();
        await provider.pendingRepairBox.put(
          swappedId,
          PendingRepair(
            localId: swappedId,
            equipmentUuid: 'eq-cam-1',
            equipmentName: 'Компрессор №1',
            startedAt: now,
            createdAt: now,
            ownerUuid: testOwner,
            ownerServer: API.baseUrl,
          ),
        );
        await RepairCameraDraftStore.save(
          provider.stringBox,
          accountScope: provider.activeAccountScope,
          draft: RepairCameraDraft(
            repairUuid: '',
            draftLocalId: 'draft-orig-1',
            comment: 'После замены компонента',
            userEdited: true,
            createdAt: now,
          ),
        );
        return provider;
      }))!;
      GlobalState.dataProvider = dp;
      Settings.dataProvider = dp;

      String? openedDraftId;
      final router = GoRouter(
        initialLocation: '/actions',
        routes: [
          GoRoute(path: '/actions', builder: (_, __) => const QRActions()),
          GoRoute(
            path: '/repair_draft/:localId',
            builder: (_, state) {
              openedDraftId = state.pathParameters['localId'];
              return Scaffold(body: Text('SWAPPED:$openedDraftId'));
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

      expect(openedDraftId, swappedId);
      final loaded = RepairCameraDraftStore.load(
        dp.stringBox,
        accountScope: dp.activeAccountScope,
      );
      expect(
        loaded?.matchesCard(repairUuid: '', draftLocalId: swappedId),
        isTrue,
      );
      NotificationsService.instance.onLogout();
    },
  );
}

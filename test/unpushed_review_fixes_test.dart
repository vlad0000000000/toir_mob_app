import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/settings.dart';
import 'package:qr_scan_industry/src/model/company.dart';
import 'package:qr_scan_industry/src/model/inventory_record.dart';
import 'package:qr_scan_industry/src/model/periodic_task_models.dart';
import 'package:qr_scan_industry/src/model/priority.dart';
import 'package:qr_scan_industry/src/model/scan.dart';
import 'package:qr_scan_industry/src/model/task.dart';
import 'package:qr_scan_industry/src/model/typical_problem.dart';
import 'package:qr_scan_industry/src/model/usage_update.dart';
import 'package:qr_scan_industry/src/qr/result_controls.dart';
import 'package:qr_scan_industry/src/qr/scan_conflict_screen.dart';
import 'package:qr_scan_industry/src/tasks/equipment_detail_controller.dart';
import 'package:qr_scan_industry/src/tasks/equipment_detail_screen.dart';
import 'package:qr_scan_industry/src/utils/any_controller.dart';
import 'package:qr_scan_industry/src/widgets/app_bottom_sheet.dart';
import 'package:qr_scan_industry/src/widgets/select_image_button.dart';
import 'package:qr_scan_industry/src/widgets/spare_part_consumption.dart';
import 'package:qr_scan_industry/strings.dart';

import 'support/test_data_provider.dart';

Task _scheduledTask(String uuid, {bool withTemplate = true}) => Task(
      uuid: uuid,
      resultStatus: 'scheduled',
      targetType: 'periodic',
      periodicTask: withTemplate ? null : null,
      equipmentUuid: 'eq-1',
      equipmentName: 'Станок 1',
      roles: const ['walker'],
      comment: null,
    );

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('unpushed_review_fixes');
    Hive.init(dir.path);
    Hive.registerAdapter(CompanyAdapter(), override: true);
    Hive.registerAdapter(TaskAdapter(), override: true);
    Hive.registerAdapter(ScanAdapter(), override: true);
    await signInBeforeProvider();
    final companyBox = await Hive.openBox<Company>('company');
    await companyBox.put(
      'company',
      Company(
        id: 1,
        name: 'Тест',
        allowRequestsWithoutQr: false,
        allowMultipleTasksPerQrScan: true,
      ),
    );
    final provider = await testDataProvider();
    GlobalState.dataProvider = provider;
    Settings.dataProvider = provider;
  });

  tearDown(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  testWidgets(
    'при 2+ выбранных задачах и «Проблема → Другое» поле описания проблемы '
    'остаётся доступным для ввода',
    (tester) async {
      const machine = InventoryRecord(
        id: 1,
        uuid: 'eq-1',
        name: 'Станок 1',
        typeModel: 'M-1',
        serialNumber: 'SN-1',
      );
      final descController = TextEditingController();
      final photo1 = SelectImageButtonController();
      final photo2 = SelectImageButtonController();
      final photo3 = SelectImageButtonController();
      final priorityController = AnyController<Priority>();
      final problemController = AnyController<TypicalProblem>();
      final equipmentController = EquipmentDetailController();
      final usageController = AnyController<List<UsageUpdate>>();
      final consumptionController = AnyController<List<ConsumptionLine>>();

      addTearDown(() {
        descController.dispose();
        photo1.dispose();
        photo2.dispose();
        photo3.dispose();
        priorityController.dispose();
        problemController.dispose();
        equipmentController.dispose();
        usageController.dispose();
        consumptionController.dispose();
      });

      final t1 = _scheduledTask('t-1');
      final t2 = _scheduledTask('t-2');
      equipmentController.toggleTaskSelection(t1);
      equipmentController.toggleTaskSelection(t2);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ResultControls(
                descController: descController,
                imageData1Controller: photo1,
                imageData2Controller: photo2,
                imageData3Controller: photo3,
                priorityController: priorityController,
                problemController: problemController,
                equipmentDetailController: equipmentController,
                usageController: usageController,
                consumptionController: consumptionController,
                machine: machine,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Без «Другое» поле комментария скрыто.
      expect(find.byType(TextFormField), findsNothing);

      // Выбираем «Проблема → Другое» — поле описания проблемы появляется.
      problemController.value = TypicalProblem.other;
      await tester.pumpAndSettle();

      expect(find.text('ОПИСАНИЕ ПРОБЛЕМЫ'), findsOneWidget);
      expect(find.byType(TextFormField), findsOneWidget);
      await tester.enterText(find.byType(TextFormField), 'Течь масла');
      expect(descController.text, 'Течь масла');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'EquipmentDetailScreen не падает на scheduled-задаче с periodicTask == null',
    (tester) async {
      const machine = InventoryRecord(
        id: 1,
        uuid: 'eq-1',
        name: 'Станок 1',
        typeModel: 'M-1',
        serialNumber: 'SN-1',
      );
      final provider = GlobalState.dataProvider;
      await tester.runAsync(() async {
        await provider.taskBox.put('t-null-pt', _scheduledTask('t-null-pt'));
      });
      provider.invalidateScanTaskCache();

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: EquipmentDetailScreen(machine: machine, isModal: true),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    },
  );

  testWidgets(
    'в блоке «Выбрано» при дубликатах названий показывается путь компонента, '
    'а для уникальных названий путь скрыт',
    (tester) async {
      const machine = InventoryRecord(
        id: 1,
        uuid: 'eq-1',
        name: 'Станок 1',
        typeModel: 'M-1',
        serialNumber: 'SN-1',
      );
      final ptDup = PeriodicTask(
        id: 1,
        uuid: 'pt-dup',
        title: 'Проверить затяжку',
        periodicityRule: 'day',
        periodicityRuleDisplay: 'Ежедневно',
        equipment: Equipment(
          id: 1,
          uuid: 'eq-1',
          name: 'Станок 1',
          typeModel: 'M-1',
        ),
        customRoles: [CustomRole(id: 1, name: 'walker', isActive: true)],
        isActive: true,
        nextDueAt: DateTime.utc(2026, 12, 18, 12),
        createdAt: DateTime.utc(2026, 12, 1),
      );
      final ptUnique = PeriodicTask(
        id: 2,
        uuid: 'pt-uniq',
        title: 'Осмотр корпуса',
        periodicityRule: 'day',
        periodicityRuleDisplay: 'Ежедневно',
        equipment: Equipment(
          id: 1,
          uuid: 'eq-1',
          name: 'Станок 1',
          typeModel: 'M-1',
        ),
        customRoles: [CustomRole(id: 1, name: 'walker', isActive: true)],
        isActive: true,
        nextDueAt: DateTime.utc(2026, 12, 18, 12),
        createdAt: DateTime.utc(2026, 12, 1),
      );
      final t1 = Task(
        uuid: 't-dup-1',
        resultStatus: 'scheduled',
        targetType: 'periodic',
        periodicTask: ptDup,
        equipmentUuid: 'eq-1',
        equipmentName: 'Станок 1',
        targetComponentUuid: 'n-1',
        targetPath: 'Блок А › Насос 1',
        targetPathSegments: const ['Блок А', 'Насос 1'],
        roles: const ['walker'],
        comment: null,
      );
      final t2 = Task(
        uuid: 't-dup-2',
        resultStatus: 'scheduled',
        targetType: 'periodic',
        periodicTask: ptDup,
        equipmentUuid: 'eq-1',
        equipmentName: 'Станок 1',
        targetComponentUuid: 'n-2',
        targetPath: 'Блок Б › Насос 2',
        targetPathSegments: const ['Блок Б', 'Насос 2'],
        roles: const ['walker'],
        comment: null,
      );
      final t3 = Task(
        uuid: 't-uniq-1',
        resultStatus: 'scheduled',
        targetType: 'periodic',
        periodicTask: ptUnique,
        equipmentUuid: 'eq-1',
        equipmentName: 'Станок 1',
        targetComponentUuid: 'n-3',
        targetPath: 'Блок В › Кожух',
        targetPathSegments: const ['Блок В', 'Кожух'],
        roles: const ['walker'],
        comment: null,
      );

      final controller = EquipmentDetailController();
      addTearDown(controller.dispose);
      controller.toggleTaskSelection(t1);
      controller.toggleTaskSelection(t2);
      controller.toggleTaskSelection(t3);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: EquipmentDetailScreen(
              machine: machine,
              isModal: true,
              controller: controller,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // У двух одноимённых задач отображаются подписи компонентов.
      expect(find.textContaining('Блок А'), findsOneWidget);
      expect(find.textContaining('Блок Б'), findsOneWidget);
      // У задачи с уникальным названием путь не добавляется.
      expect(find.textContaining('Блок В'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'ScanConflictScreen при ошибке фото не вешает статус «Загружено» на '
    'валидное фото атомарного осмотра',
    (tester) async {
      final tinyPng = base64Encode(const <int>[
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
        0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
        0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
        0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
        0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
        0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
        0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
        0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
        0x42, 0x60, 0x82,
      ]);
      final invalidPhoto = base64Encode(const <int>[0x01, 0x02, 0x03, 0x04]);
      final scan = Scan(
        taskUuid: 'task-1',
        resultStatus: 'closed',
        taskTitle: 'Проверка',
        equipmentName: 'Станок 1',
        files: [tinyPng, invalidPhoto],
        comment: 'Проверка',
        priority: '',
        equipmentUuid: 'eq-1',
        faultUuid: '',
        closedAt: '2026-12-20T08:40:00Z',
        createdAt: '2026-12-20T08:40:00Z',
        periodicTaskUuid: 'pt-1',
        eventId: 'evt-photo-1',
        lastError: ScanQueueStrings.errorPhotoInvalidFormat,
      );
      final provider = GlobalState.dataProvider;
      await tester.runAsync(() async {
        await provider.scanBox.put(scan.key(), scan);
      });

      await tester.pumpWidget(
        MaterialApp(
          home: ScanConflictScreen(scan: scan),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text(RejectedQueueStrings.repairPhotoFailed), findsOneWidget);
      expect(find.text(RejectedQueueStrings.repairPhotoUploaded), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    },
  );

  testWidgets(
    'showAppModalSheet + Modal перекрашивает фон шторки при смене темы',
    (tester) async {
      final isDark = ValueNotifier<bool>(false);
      addTearDown(isDark.dispose);
      const lightSurface = Color(0xFFF5F5F0);
      const darkSurface = Color(0xFF1A1B1E);

      await tester.pumpWidget(
        ValueListenableBuilder<bool>(
          valueListenable: isDark,
          builder: (_, dark, __) => MaterialApp(
            theme: ThemeData(
              colorScheme: ColorScheme.fromSeed(
                seedColor: Colors.green,
                surface: dark ? darkSurface : lightSurface,
                brightness: dark ? Brightness.dark : Brightness.light,
              ),
            ),
            home: Builder(
              builder: (ctx) => Scaffold(
                body: TextButton(
                  onPressed: () {
                    showAppModalSheet<void>(
                      ctx,
                      expand: false,
                      child: const SizedBox(height: 120, child: Text('Лист')),
                    );
                  },
                  child: const Text('Открыть'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Открыть'));
      await tester.pumpAndSettle();

      Material sheetMaterial() => tester.widget<Material>(
            find.ancestor(
              of: find.text('Лист'),
              matching: find.byWidgetPredicate(
                (w) =>
                    w is Material &&
                    w.shape is RoundedRectangleBorder &&
                    w.clipBehavior == Clip.antiAlias,
              ),
            ),
          );

      expect(sheetMaterial().color, lightSurface);

      isDark.value = true;
      await tester.pumpAndSettle();
      expect(sheetMaterial().color, darkSurface);
    },
  );
}

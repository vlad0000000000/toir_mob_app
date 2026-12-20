import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/settings.dart';
import 'package:qr_scan_industry/src/model/company.dart';
import 'package:qr_scan_industry/src/model/component_target.dart';
import 'package:qr_scan_industry/src/model/inventory_record.dart';
import 'package:qr_scan_industry/src/model/periodic_task_models.dart';
import 'package:qr_scan_industry/src/model/priority.dart';
import 'package:qr_scan_industry/src/model/task.dart';
import 'package:qr_scan_industry/src/model/typical_problem.dart';
import 'package:qr_scan_industry/src/model/usage_update.dart';
import 'package:qr_scan_industry/src/model/user.dart';
import 'package:qr_scan_industry/src/qr/result_controls.dart';
import 'package:qr_scan_industry/src/tasks/equipment_detail_controller.dart';
import 'package:qr_scan_industry/src/tasks/equipment_detail_screen.dart';
import 'package:qr_scan_industry/src/tasks/task_branch_filter.dart';
import 'package:qr_scan_industry/src/tasks/task_layout.dart';
import 'package:qr_scan_industry/src/utils/any_controller.dart';
import 'package:qr_scan_industry/src/widgets/select_image_button.dart';
import 'package:qr_scan_industry/src/widgets/spare_part_consumption.dart';

import 'support/test_data_provider.dart';

Task _branchTask({
  required String uuid,
  required String title,
  String? issuedKind,
  String? issuedComponentUuid,
  List<String>? issuedPath,
  List<String>? issuedPathUuids,
  String? targetComponentUuid,
  List<String>? targetPathSegments,
  String? legacyNode,
}) =>
    Task(
      uuid: uuid,
      resultStatus: 'scheduled',
      targetType: 'periodic',
      periodicTask: PeriodicTask(
        id: uuid.hashCode.abs(),
        uuid: 'pt-$uuid',
        title: title,
        periodicityRule: 'day',
        periodicityRuleDisplay: 'Ежедневно',
        equipment: Equipment(
          id: 1,
          uuid: 'eq-1',
          name: 'Компрессор 7',
          typeModel: 'K-7',
        ),
        customRoles: [
          CustomRole(id: 1, name: 'walker', isActive: true),
        ],
        isActive: true,
        nextDueAt: DateTime.utc(2026, 12, 18, 12),
        createdAt: DateTime.utc(2026, 12, 1),
        node: legacyNode,
      ),
      equipmentUuid: 'eq-1',
      equipmentName: 'Компрессор 7',
      roles: const ['walker'],
      comment: null,
      targetPath: targetPathSegments?.join(kComponentPathSeparator) ??
          issuedPath?.join(kComponentPathSeparator),
      targetComponentUuid: targetComponentUuid ?? issuedComponentUuid,
      targetPathSegments: targetPathSegments ?? issuedPath,
      targetPathUuids: issuedPathUuids,
      issuedTargetComponentUuid: issuedComponentUuid,
      issuedTargetKind: issuedKind,
      issuedTargetPath: issuedPath,
      issuedTargetPathUuids: issuedPathUuids,
    );

void main() {
  const blockA = EquipmentComponentItem(
    uuid: 'block-a',
    kind: 'block',
    name: 'Блок А',
    position: 1,
    isActive: true,
    path: ['Блок А'],
  );
  const nodeA1 = EquipmentComponentItem(
    uuid: 'node-a1',
    parentUuid: 'block-a',
    kind: 'node',
    name: 'Насос',
    position: 1,
    isActive: true,
    path: ['Блок А', 'Насос'],
  );
  const subnodeA1 = EquipmentComponentItem(
    uuid: 'subnode-a1',
    parentUuid: 'node-a1',
    kind: 'node',
    name: 'Подшипник',
    position: 1,
    isActive: true,
    path: ['Блок А', 'Насос', 'Подшипник'],
  );
  const nodeA2 = EquipmentComponentItem(
    uuid: 'node-a2',
    parentUuid: 'block-a',
    kind: 'node',
    name: 'Клапан',
    position: 2,
    isActive: true,
    path: ['Блок А', 'Клапан'],
  );
  const blockB = EquipmentComponentItem(
    uuid: 'block-b',
    kind: 'block',
    name: 'Блок Б',
    position: 2,
    isActive: true,
    path: ['Блок Б'],
  );
  const nodeB1 = EquipmentComponentItem(
    uuid: 'node-b1',
    parentUuid: 'block-b',
    kind: 'node',
    name: 'Насос',
    position: 1,
    isActive: true,
    path: ['Блок Б', 'Насос'],
  );
  const allComponents = [blockA, nodeA1, subnodeA1, nodeA2, blockB, nodeB1];

  group('filterTasksForBranch — таблица спецификации 1.1', () {
    final tMachine = _branchTask(
      uuid: 't-machine',
      title: 'Осмотр всей машины',
      issuedKind: 'equipment',
      issuedComponentUuid: '',
      issuedPath: const [],
      issuedPathUuids: const [],
    );
    final tUnknown = _branchTask(
      uuid: 't-unknown',
      title: 'Историческая задача без снимка',
      issuedKind: null,
      issuedComponentUuid: null,
      legacyNode: 'Насос',
    );
    final tBlockA = _branchTask(
      uuid: 't-block-a',
      title: 'Осмотр Блока А',
      issuedKind: 'block',
      issuedComponentUuid: 'block-a',
      issuedPath: const ['Блок А'],
      issuedPathUuids: const ['block-a'],
    );
    final tNodeA1 = _branchTask(
      uuid: 't-node-a1',
      title: 'Осмотр Насоса А',
      issuedKind: 'node',
      issuedComponentUuid: 'node-a1',
      issuedPath: const ['Блок А', 'Насос'],
      issuedPathUuids: const ['block-a', 'node-a1'],
    );
    final tSubnodeA1 = _branchTask(
      uuid: 't-subnode-a1',
      title: 'Осмотр Подшипника А1',
      issuedKind: 'node',
      issuedComponentUuid: 'subnode-a1',
      issuedPath: const ['Блок А', 'Насос', 'Подшипник'],
      issuedPathUuids: const ['block-a', 'node-a1', 'subnode-a1'],
    );
    final tNodeB1 = _branchTask(
      uuid: 't-node-b1',
      title: 'Осмотр Насоса Б',
      issuedKind: 'node',
      issuedComponentUuid: 'node-b1',
      issuedPath: const ['Блок Б', 'Насос'],
      issuedPathUuids: const ['block-b', 'node-b1'],
    );
    final allTasks = [
      tMachine,
      tUnknown,
      tBlockA,
      tNodeA1,
      tSubnodeA1,
      tNodeB1,
    ];

    test('Оборудование: сначала машина и неизвестные, затем все блоки и узлы', () {
      final result = filterTasksForBranch(
        tasks: allTasks,
        branch: null,
        components: allComponents,
      );
      expect(result.direct.map((t) => t.uuid), ['t-machine', 't-unknown']);
      expect(
        result.nested.map((t) => t.uuid),
        ['t-block-a', 't-node-a1', 't-subnode-a1', 't-node-b1'],
      );
    });

    test('Блок А: сначала Блок А, затем его узлы; машина, Блок Б и неизвестные исключены', () {
      final result = filterTasksForBranch(
        tasks: allTasks,
        branch: blockA,
        components: allComponents,
      );
      expect(result.direct.map((t) => t.uuid), ['t-block-a']);
      // Одноимённый «Насос» в Блоке Б (`t-node-b1`) и старый `node: 'Насос'`
      // (`t-unknown`) не попадают — сопоставление строго по UUID.
      expect(
        result.nested.map((t) => t.uuid),
        ['t-node-a1', 't-subnode-a1'],
      );
    });

    test('Узел «Насос» А: только этот узел, без дочерних подузлов и без Насоса Б', () {
      final result = filterTasksForBranch(
        tasks: allTasks,
        branch: nodeA1,
        components: allComponents,
      );
      expect(result.direct.map((t) => t.uuid), ['t-node-a1']);
      expect(result.nested, isEmpty);
    });

    test('первый запуск без дерева компонентов: фильтрация работает по path_uuids', () {
      final result = filterTasksForBranch(
        tasks: allTasks,
        branch: blockA,
        components: const [],
      );
      expect(result.direct.map((t) => t.uuid), ['t-block-a']);
      expect(
        result.nested.map((t) => t.uuid),
        ['t-node-a1', 't-subnode-a1'],
      );
    });

    test('старый снимок без path_uuids сопоставляется по дереву компонентов (по UUID)', () {
      final legacyNodeTask = _branchTask(
        uuid: 't-legacy-a1',
        title: 'Старая задача на Насос А',
        issuedKind: 'node',
        issuedComponentUuid: 'node-a1',
        issuedPath: const ['Блок А', 'Насос'],
        issuedPathUuids: null,
      );
      final result = filterTasksForBranch(
        tasks: [legacyNodeTask, tNodeB1],
        branch: blockA,
        components: allComponents,
      );
      expect(result.direct, isEmpty);
      expect(result.nested.map((t) => t.uuid), ['t-legacy-a1']);
    });
  });

  group('UI: модальный выбор задач по веткам и сохранение состояния', () {
    late Directory hiveDir;

    setUp(() async {
      hiveDir = await Directory.systemTemp.createTemp('branch_sel_');
      Hive.init(hiveDir.path);
    });

    tearDown(() async {
      await Hive.close();
      if (await hiveDir.exists()) {
        await hiveDir.delete(recursive: true);
      }
    });

    Future<void> seedProvider() async {
      Hive.registerAdapter(CompanyAdapter(), override: true);
      Hive.registerAdapter(InventoryAdapter(), override: true);
      Hive.registerAdapter(TaskAdapter(), override: true);
      Hive.registerAdapter(PeriodicTaskAdapter(), override: true);
      Hive.registerAdapter(EquipmentAdapter(), override: true);
      Hive.registerAdapter(CustomRoleAdapter(), override: true);
      Hive.registerAdapter(PeriodicTaskPhotoAdapter(), override: true);
      final inventoryBox = await Hive.openBox<InventoryRecord>('inventory');
      await inventoryBox.put(
        'eq-1',
        const InventoryRecord(
          id: 1,
          uuid: 'eq-1',
          name: 'Компрессор 7',
          typeModel: 'K-7',
          serialNumber: 'SN-7',
        ),
      );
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
      await signInBeforeProvider();
      final provider = await testDataProvider();
      GlobalState.dataProvider = provider;
      Settings.dataProvider = provider;
      final user = User(username: 'walker', role: 'walker')
        ..uuid = 'user-1'
        ..customRoleId = 1;
      GlobalState.authUser = user;
      await provider.userBox.put('auth_user', user);
      await provider.equipmentComponentBox!.put(
        'eq-1',
        jsonEncode([
          for (final item in allComponents)
            {
              'uuid': item.uuid,
              'parent_uuid': item.parentUuid,
              'kind': item.kind,
              'name': item.name,
              'position': item.position,
              'is_active': item.isActive,
              'path': item.path,
            },
        ]),
      );
      await provider.taskBox.put(
        't-a1',
        _branchTask(
          uuid: 't-a1',
          title: 'Проверить Насос А1',
          issuedKind: 'node',
          issuedComponentUuid: 'node-a1',
          issuedPath: const ['Блок А', 'Насос'],
          issuedPathUuids: const ['block-a', 'node-a1'],
        ),
      );
      await provider.taskBox.put(
        't-a2',
        _branchTask(
          uuid: 't-a2',
          title: 'Проверить Клапан А2',
          issuedKind: 'node',
          issuedComponentUuid: 'node-a2',
          issuedPath: const ['Блок А', 'Клапан'],
          issuedPathUuids: const ['block-a', 'node-a2'],
        ),
      );
      await provider.taskBox.put(
        't-b1',
        _branchTask(
          uuid: 't-b1',
          title: 'Проверить Насос Б1',
          issuedKind: 'node',
          issuedComponentUuid: 'node-b1',
          issuedPath: const ['Блок Б', 'Насос'],
          issuedPathUuids: const ['block-b', 'node-b1'],
        ),
      );
      provider.invalidateScanTaskCache();
      GlobalState.dataProvider = provider;
      Settings.dataProvider = provider;
    }

    testWidgets(
      'модальный выбор задач открывается на общем списке оборудования без фильтра веток и без путей у задач',
      (tester) async {
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.runAsync(seedProvider);

        const machine = InventoryRecord(
          id: 1,
          uuid: 'eq-1',
          name: 'Компрессор 7',
          typeModel: 'K-7',
          serialNumber: 'SN-7',
        );
        final controller = EquipmentDetailController();
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: EquipmentDetailScreen(
                machine: machine,
                isModal: true,
                controller: controller,
                initialBranch: blockA,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Кнопка «Выбрать» внизу без иконки галочки.
        final confirmButton = find.widgetWithText(FilledButton, 'Выбрать');
        expect(confirmButton, findsOneWidget);
        expect(
          find.descendant(
            of: confirmButton,
            matching: find.byIcon(Icons.check_rounded),
          ),
          findsNothing,
        );

        // Верхнего фильтра веток нет, сразу открыт общий список оборудования.
        expect(find.text('Всё оборудование'), findsNothing);
        expect(find.text('ПО БЛОКАМ'), findsOneWidget);
        expect(find.text('Блок А'), findsOneWidget);
        expect(find.text('Блок Б'), findsOneWidget);

        // Заходим в «Блок А» и раскрываем узлы.
        await tester.tap(find.text('Блок А'));
        await tester.pumpAndSettle();
        expect(find.text('Всё оборудование'), findsNothing);
        await tester.tap(find.text('Насос'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Ежедневно').first);
        await tester.pumpAndSettle();

        // Показано только название задачи — пути компонента под задачей нет.
        expect(find.text('Проверить Насос А1'), findsOneWidget);
        expect(find.text('Компрессор 7 › Блок А › Насос'), findsNothing);

        // Выбираем задачу А1: в «ВЫБРАНО (1)» тоже только название, без пути.
        await tester.tap(find.text('Проверить Насос А1'));
        await tester.pumpAndSettle();
        expect(controller.selectedTasks.map((t) => t.uuid), ['t-a1']);
        expect(find.text('ВЫБРАНО (1)'), findsOneWidget);
        expect(find.text('Компрессор 7 › Блок А › Насос'), findsNothing);

        // Снимаем выбор прямо из блока «Выбрано».
        await tester.tap(find.byTooltip('Снять выбор').first);
        await tester.pumpAndSettle();
        expect(controller.selectedTasks, isEmpty);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'ResultControls открывает выбор задач нижней шторкой, сохраняет комментарий и фото и сбрасывает компонент при выборе задач на компонент',
      (tester) async {
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.runAsync(seedProvider);

        const machine = InventoryRecord(
          id: 1,
          uuid: 'eq-1',
          name: 'Компрессор 7',
          typeModel: 'K-7',
          serialNumber: 'SN-7',
        );
        final descController = TextEditingController(text: 'Шум на входе');
        final photo1 = SelectImageButtonController()..value = 'fake-base64';
        final photo2 = SelectImageButtonController();
        final photo3 = SelectImageButtonController();
        final priorityController = AnyController<Priority>();
        final problemController = AnyController<TypicalProblem>();
        final equipmentController = EquipmentDetailController();
        final usageController = AnyController<List<UsageUpdate>>();
        final consumptionController = AnyController<List<ConsumptionLine>>();
        final componentController = AnyController<EquipmentComponentItem>()
          ..value = blockA;
        final branchFilterController = AnyController<EquipmentComponentItem>();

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
          componentController.dispose();
          branchFilterController.dispose();
        });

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
                  componentController: componentController,
                  branchFilterController: branchFilterController,
                  machine: machine,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Открываем шторку выбора задач — стартует на общем списке без фильтра веток.
        await tester.tap(find.text('Задачи'));
        await tester.pumpAndSettle();
        final modal = find.byType(EquipmentDetailScreen);
        expect(
          find.descendant(of: modal, matching: find.text('ПО БЛОКАМ')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: modal, matching: find.text('Всё оборудование')),
          findsNothing,
        );

        // Заходим в «Блок А», выбираем А1 и подтверждаем кнопкой «Выбрать».
        await tester.tap(
          find.descendant(of: modal, matching: find.text('Блок А')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(of: modal, matching: find.text('Насос')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(of: modal, matching: find.text('Ежедневно')).first,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Проверить Насос А1'));
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(of: modal, matching: find.text('Выбрать')),
        );
        await tester.pumpAndSettle();

        expect(componentController.value, isNull);
        expect(
          equipmentController.selectedTasks.map((t) => t.uuid).toSet(),
          {'t-a1'},
        );
        expect(descController.text, 'Шум на входе');
        expect(photo1.value, 'fake-base64');
        expect(tester.takeException(), isNull);
      },
    );

    test(
      'issuedTaskComponentOf оставляет исторический node без снимка и уточнённую доработку машины в общем списке машины',
      () {
        final legacyTextOnly = _branchTask(
          uuid: 't-legacy-text',
          title: 'Старая задача',
          issuedKind: null,
          issuedComponentUuid: null,
          targetComponentUuid: null,
          targetPathSegments: null,
          legacyNode: 'Насос',
        );
        final refinedRework = _branchTask(
          uuid: 't-rework-whole',
          title: 'Доработка всей машины',
          issuedKind: 'equipment',
          issuedComponentUuid: '',
          issuedPath: const [],
          issuedPathUuids: const [],
          targetComponentUuid: 'node-a1',
          targetPathSegments: const ['Блок А', 'Насос'],
        );
        expect(issuedTaskComponentOf(legacyTextOnly), isNull);
        expect(issuedTaskComponentOf(refinedRework), isNull);

        final layout = buildTaskLayout(
          [legacyTextOnly, refinedRework],
          groupNameOf: (_) => 'Ежедневно',
          compareGroups: (a, b) => a.compareTo(b),
          compareTasks: (a, b) => a.uuid.compareTo(b.uuid),
          componentOf: issuedTaskComponentOf,
        );
        expect(layout.components, isEmpty);
        expect(
          layout.top.single.tasks.map((t) => t.uuid),
          unorderedEquals(['t-legacy-text', 't-rework-whole']),
        );
      },
    );
  });
}

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hive_ce/hive.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/src/model/component_target.dart';
import 'package:qr_scan_industry/src/model/equipment_fault.dart';
import 'package:qr_scan_industry/src/model/inventory_record.dart';
import 'package:qr_scan_industry/src/model/periodic_task_models.dart' as pt;
import 'package:qr_scan_industry/src/model/responsible_user.dart';
import 'package:qr_scan_industry/src/model/spare_part_usage.dart';
import 'package:qr_scan_industry/src/model/task.dart';
import 'package:qr_scan_industry/src/model/task_access.dart';
import 'package:qr_scan_industry/src/model/user.dart';
import 'package:qr_scan_industry/src/tasks/equipment_detail_controller.dart';
import 'package:qr_scan_industry/src/tasks/equipment_detail_screen.dart';
import 'package:qr_scan_industry/src/tasks/periodic_task_card.dart';

import 'support/test_data_provider.dart';

pt.PeriodicTask _periodicTask({
  required String uuid,
  required String title,
  String period = 'Ежедневно',
  String? description,
  DateTime? lastRunAt,
  List<pt.PeriodicTaskPhoto> photos = const [],
}) =>
    pt.PeriodicTask(
      id: uuid.hashCode,
      uuid: 'pt-$uuid',
      equipment: pt.Equipment(
        id: 1,
        uuid: 'eq-1',
        name: 'Конвейер ленточный КЛ-800',
        typeModel: 'КЛ-800',
      ),
      node: null,
      title: title,
      description: description,
      periodicityRule: 'day',
      periodicityRuleDisplay: period,
      customRoles: const [],
      nextDueAt: null,
      lastRunAt: lastRunAt,
      isActive: true,
      createdAt: DateTime.utc(2026, 12, 1),
      updatedAt: DateTime.utc(2026, 12, 1),
      photos: photos,
    );

Task _task({
  required String uuid,
  required String title,
  String period = 'Ежедневно',
  String status = 'scheduled',
  String? description,
  DateTime? deadlineAt,
  DateTime? lastRunAt,
  String? componentUuid,
  List<String>? segments,
  List<String?>? codes,
  SparePartUsage? usage,
  List<pt.PeriodicTaskPhoto> photos = const [],
  TaskAccess? access,
}) =>
    Task(
      uuid: uuid,
      resultStatus: status,
      targetType: 'periodic',
      periodicTask: _periodicTask(
        uuid: uuid,
        title: title,
        period: period,
        description: description,
        lastRunAt: lastRunAt,
        photos: photos,
      ),
      equipmentUuid: 'eq-1',
      equipmentName: 'Конвейер ленточный КЛ-800',
      roles: const ['walker'],
      comment: null,
      deadlineAt: deadlineAt,
      sparePartUsage: usage,
      access: access ??
          TaskAccess(
            inspectorUuid: status == 'open' ? 'user-1' : null,
            directionScope: 'single',
            directions: const [],
            allowedActions: const ['execute'],
          ),
      targetPath:
          segments == null || segments.isEmpty ? '' : segments.join(' › '),
      targetComponentUuid: componentUuid ?? '',
      targetPathSegments: segments ?? const [],
      targetPathCodes: codes,
    );

void main() {
  group('ComponentTarget & TaskAdapter — поддержка path_codes', () {
    late Directory dir;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('task_path_codes');
      Hive.init(dir.path);
      Hive.registerAdapter(TaskAdapter(), override: true);
      Hive.registerAdapter(pt.PeriodicTaskAdapter(), override: true);
      Hive.registerAdapter(pt.EquipmentAdapter(), override: true);
      Hive.registerAdapter(pt.CustomRoleAdapter(), override: true);
      Hive.registerAdapter(pt.PeriodicTaskPhotoAdapter(), override: true);
      Hive.registerAdapter(ResponsibleUserAdapter(), override: true);
      Hive.registerAdapter(EquipmentFaultAdapter(), override: true);
    });

    tearDown(() async {
      await Hive.close();
      await dir.delete(recursive: true);
    });

    test('ComponentTarget.fromJson парсит path_codes и работает без них', () {
      final withCodes = ComponentTarget.fromJson({
        'kind': 'node',
        'equipment_uuid': 'eq-1',
        'component_uuid': 'cmp-1',
        'path': ['Привод', 'Барабан НБ-1'],
        'path_codes': ['ПРВ-01', null],
      });
      expect(withCodes, isNotNull);
      expect(withCodes!.path, ['Привод', 'Барабан НБ-1']);
      expect(withCodes.pathCodes, ['ПРВ-01', null]);

      final legacy = ComponentTarget.fromJson({
        'kind': 'block',
        'equipment_uuid': 'eq-1',
        'component_uuid': 'cmp-2',
        'path': ['Рама'],
      });
      expect(legacy, isNotNull);
      expect(legacy!.pathCodes, isEmpty);
    });

    test('TaskAdapter сохраняет и восстанавливает targetPathCodes в Hive',
        () async {
      final box = await Hive.openBox<Task>('tasks_codes_test');
      final original = _task(
        uuid: 't-code',
        title: 'Проверка привода',
        componentUuid: 'cmp-1',
        segments: const ['Привод', 'Барабан НБ-1'],
        codes: const ['ПРВ-01', null],
      );
      await box.put(original.uuid, original);
      final restored = box.get(original.uuid);
      expect(restored?.targetPathSegments, ['Привод', 'Барабан НБ-1']);
      expect(restored?.targetPathCodes, ['ПРВ-01', null]);
    });
  });

  group('Редизайн раздела «Задачи» — экраны 2, 3, 4 и 5', () {
    late Directory dir;

    const machine = InventoryRecord(
      id: 1,
      uuid: 'eq-1',
      name: 'Конвейер ленточный КЛ-800',
      typeModel: 'КЛ-800',
      serialNumber: 'SN-800',
      location: 'Цех №2 — окрасочный',
    );

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('task_redesign_ui');
      Hive.init(dir.path);
      Hive.registerAdapter(TaskAdapter(), override: true);
      Hive.registerAdapter(pt.PeriodicTaskAdapter(), override: true);
      Hive.registerAdapter(pt.EquipmentAdapter(), override: true);
      Hive.registerAdapter(pt.CustomRoleAdapter(), override: true);
      Hive.registerAdapter(pt.PeriodicTaskPhotoAdapter(), override: true);
      Hive.registerAdapter(ResponsibleUserAdapter(), override: true);
      Hive.registerAdapter(EquipmentFaultAdapter(), override: true);
      Hive.registerAdapter(UserAdapter(), override: true);
      Hive.registerAdapter(InventoryAdapter(), override: true);
      Hive.registerAdapter(UsageParameterAdapter(), override: true);
      Hive.registerAdapter(MaintenanceRoleAdapter(), override: true);
      final inventoryBox = await Hive.openBox<InventoryRecord>('inventory');
      await inventoryBox.put('eq-1', machine);
      final provider = await testDataProvider();
      GlobalState.dataProvider = provider;
      final user = User(username: 'walker', role: 'walker')..uuid = 'user-1';
      GlobalState.authUser = user;
      await provider.userBox.put('auth_user', user);

      await provider.taskBox.putAll({
        't-whole': _task(
          uuid: 't-whole',
          title: 'Осмотр рамы и ограждений',
          period: 'Ежедневно',
        ),
        't-block-own': _task(
          uuid: 't-block-own',
          title: 'Проверка тока двигателя привода',
          period: 'Каждые 8 часов',
          componentUuid: 'cmp-drive',
          segments: const ['Привод'],
          codes: const ['ПРВ-01'],
        ),
        't-node-1': _task(
          uuid: 't-node-1',
          title: 'Осмотр футеровки барабана',
          period: 'Ежедневно',
          componentUuid: 'cmp-drum',
          segments: const ['Привод', 'Барабан НБ-1'],
          codes: const ['ПРВ-01', null],
        ),
        't-subnode': _task(
          uuid: 't-subnode',
          title: 'Проверить нагрев и люфт подшипника',
          period: 'Ежедневно',
          componentUuid: 'cmp-bearing',
          segments: const ['Привод', 'Барабан НБ-1', 'Подшипник левый'],
          codes: const ['ПРВ-01', null, null],
        ),
      });
    });

    tearDown(() async {
      GlobalState.authUser = null;
      await Hive.close();
      await dir.delete(recursive: true);
    });

    testWidgets(
      'Экран 2 -> Экран 3: обзор оборудования и проваливание в экран блока с подузлами (360px)',
      (tester) async {
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final router = GoRouter(
          routes: [
            GoRoute(
              path: '/',
              builder: (_, __) => const EquipmentDetailScreen(machine: machine),
            ),
          ],
        );
        await tester.pumpWidget(MaterialApp.router(routerConfig: router));
        await tester.pumpAndSettle();

        // Шапка с названием, локацией и общим числом задач.
        expect(find.text('Конвейер ленточный КЛ-800'), findsOneWidget);
        expect(
          find.text('Цех №2 — окрасочный · 4 активные задачи'),
          findsOneWidget,
        );
        expect(find.text('НА ВСЁ ОБОРУДОВАНИЕ'), findsOneWidget);
        expect(find.text('ПО БЛОКАМ'), findsOneWidget);
        expect(find.text('Привод'), findsOneWidget);
        expect(find.text('ПРВ-01'), findsOneWidget);

        // Раскрываем «Ежедневно» на экране 2.
        await tester.tap(find.text('Ежедневно'));
        await tester.pumpAndSettle();
        expect(find.text('Осмотр рамы и ограждений'), findsOneWidget);

        // Переходим в экран блока «Привод» (Макет 3).
        await tester.tap(find.text('Привод'));
        await tester.pumpAndSettle();

        expect(find.text('НА ВЕСЬ БЛОК'), findsOneWidget);
        expect(find.text('ПО УЗЛАМ'), findsOneWidget);
        expect(find.text('Каждые 8 часов'), findsOneWidget);
        expect(find.text('Барабан НБ-1'), findsOneWidget);

        // Раскрываем узел 1-го уровня -> подузел 2-го уровня -> вложенная периодичность.
        await tester.tap(find.text('Барабан НБ-1'));
        await tester.pumpAndSettle();
        expect(find.text('Подшипник левый'), findsOneWidget);

        await tester.tap(find.text('Подшипник левый'));
        await tester.pumpAndSettle();
        // Во вложенном подузле появляется вторая карточка «Ежедневно».
        expect(find.text('Ежедневно'), findsNWidgets(2));
        await tester.tap(find.text('Ежедневно').last);
        await tester.pumpAndSettle();
        expect(
          find.text('Проверить нагрев и люфт подшипника'),
          findsOneWidget,
        );

        // Поиск внутри экрана блока.
        await tester.enterText(find.byType(TextField), 'футеровки');
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();
        expect(find.text('Осмотр футеровки барабана'), findsOneWidget);
        expect(find.text('Проверить нагрев и люфт подшипника'), findsNothing);

        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Модальный выбор задачи при скане QR (вариант 3А): выбор внутри блока и возврат сохраняют отметку',
      (tester) async {
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final controller = EquipmentDetailController();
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

        // Проваливаемся в блок «Привод» прямо внутри модалки.
        await tester.tap(find.text('Привод'));
        await tester.pumpAndSettle();
        expect(find.text('НА ВЕСЬ БЛОК'), findsOneWidget);

        // Раскрываем «Каждые 8 часов» и выбираем задачу.
        await tester.tap(find.text('Каждые 8 часов'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Проверка тока двигателя привода'));
        await tester.pumpAndSettle();
        expect(controller.selectedTasks.map((t) => t.uuid), ['t-block-own']);

        // Возвращаемся на обзор оборудования в модалке — выбор сохранён.
        await tester.tap(find.byTooltip('Назад к оборудованию'));
        await tester.pumpAndSettle();
        expect(find.text('НА ВСЁ ОБОРУДОВАНИЕ'), findsOneWidget);
        expect(controller.selectedTasks.map((t) => t.uuid), ['t-block-own']);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Экраны 4 и 5: страничная карточка задачи и встроенный просмотр фото без второго bottom sheet (360px)',
      (tester) async {
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final task = _task(
          uuid: 't-card',
          title: 'Проверить нагрев и люфт подшипника',
          description:
              'Проверить температуру корпуса пирометром, убедиться в отсутствии люфта.',
          period: 'Ежедневно',
          deadlineAt: DateTime.utc(2026, 12, 2, 15, 0),
          lastRunAt: DateTime.utc(2026, 12, 1, 5, 12),
          componentUuid: 'cmp-bearing',
          segments: const ['Привод', 'Барабан НБ-1', 'Подшипник левый'],
          usage: SparePartUsage(
            mode: 'optional',
            planned: const [
              SparePartUsageItem(
                sparePartUuid: 'sp-1',
                sparePartName: 'Смазка Литол-24 (400 г)',
                quantity: 2,
              ),
            ],
            actual: const [],
          ),
          photos: [
            pt.PeriodicTaskPhoto(
              id: 1,
              uuid: 'p-1',
              url: 'https://example.test/photo-1.jpg',
              order: 0,
            ),
            pt.PeriodicTaskPhoto(
              id: 2,
              uuid: 'p-2',
              url: 'https://example.test/photo-2.jpg',
              order: 1,
            ),
          ],
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () => showPeriodicTaskCard(
                      context,
                      task.periodicTask!,
                      usage: task.sparePartUsage,
                      task: task,
                      imageBuilder: (_, url, __) => ColoredBox(
                        color: Colors.grey.shade300,
                        child: Center(child: Text(url.split('/').last)),
                      ),
                    ),
                    child: const Text('Открыть карточку'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Открыть карточку'));
        await tester.pumpAndSettle();

        // Страница 0 (Макет 4).
        expect(find.text('НАЗВАНИЕ'), findsOneWidget);
        expect(find.text('ОПИСАНИЕ'), findsOneWidget);
        expect(find.text('Срок до'), findsOneWidget);
        expect(find.text('Прошлый осмотр'), findsOneWidget);
        expect(find.text('Периодичность'), findsOneWidget);
        expect(find.text('Расположение'), findsOneWidget);
        expect(find.text('Привод'), findsOneWidget);
        expect(find.text('Барабан НБ-1'), findsOneWidget);
        expect(find.text('Подшипник левый'), findsOneWidget);
        expect(find.text('НОРМА РАСХОДА ЗИП'), findsOneWidget);
        expect(find.text('Смазка Литол-24 (400 г)'), findsOneWidget);
        expect(find.text('2'), findsOneWidget);
        expect(find.text('ФОТО'), findsOneWidget);
        expect(find.text('Закрыть'), findsOneWidget);

        // Тап на миниатюру 0 перерисовывает ЭТОТ ЖЕ лист на страницу фото (Макет 5).
        await tester
            .ensureVisible(find.byKey(const ValueKey('task_photo_thumb_0')));
        await tester.tap(find.byKey(const ValueKey('task_photo_thumb_0')));
        await tester.pumpAndSettle();

        expect(find.text('Фото'), findsOneWidget);
        expect(find.text('1 / 2'), findsOneWidget);
        expect(find.text('Вернуться назад'), findsOneWidget);
        expect(find.text('НАЗВАНИЕ'), findsNothing);
        expect(find.text('Закрыть'), findsNothing);

        // Переключение на второе фото через нижнюю ленту миниатюр.
        await tester.tap(find.byKey(const ValueKey('photo_strip_thumb_1')));
        await tester.pumpAndSettle();
        expect(find.text('2 / 2'), findsOneWidget);

        // «Вернуться назад» возвращает на карточку задачи.
        await tester.tap(find.text('Вернуться назад'));
        await tester.pumpAndSettle();
        expect(find.text('НАЗВАНИЕ'), findsOneWidget);
        expect(find.text('Закрыть'), findsOneWidget);
        expect(find.text('Вернуться назад'), findsNothing);

        // «Закрыть» закрывает лист.
        await tester.tap(find.text('Закрыть'));
        await tester.pumpAndSettle();
        expect(find.text('НАЗВАНИЕ'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Вариант 4Б: при отсутствии «Прошлый осмотр» пустая ячейка скрыта, «Срок до» на всю ширину',
      (tester) async {
        final task = _task(
          uuid: 't-only-deadline',
          title: 'Первичный осмотр',
          deadlineAt: DateTime.utc(2026, 12, 2, 15, 0),
          lastRunAt: null,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: ElevatedButton(
                  onPressed: () => showPeriodicTaskCard(
                    context,
                    task.periodicTask!,
                    task: task,
                  ),
                  child: const Text('Открыть'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Открыть'));
        await tester.pumpAndSettle();

        expect(find.text('Срок до'), findsOneWidget);
        expect(find.text('Прошлый осмотр'), findsNothing);
        expect(find.byType(VerticalDivider), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Фильтры области: «На всё оборудование / По блокам» и «На весь блок / По узлам»',
      (tester) async {
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final router = GoRouter(
          routes: [
            GoRoute(
              path: '/',
              builder: (_, __) => const EquipmentDetailScreen(machine: machine),
            ),
          ],
        );
        await tester.pumpWidget(MaterialApp.router(routerConfig: router));
        await tester.pumpAndSettle();

        // Открываем фильтр на экране оборудования и выбираем «На всё оборудование».
        await tester.tap(find.byIcon(Icons.tune_rounded));
        await tester.pumpAndSettle();
        expect(find.text('Все'), findsOneWidget);
        expect(find.text('На всё оборудование'), findsOneWidget);
        expect(find.text('По блокам'), findsOneWidget);

        await tester.tap(find.text('На всё оборудование'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Показать 1 задачу'));
        await tester.pumpAndSettle();

        expect(find.text('НА ВСЁ ОБОРУДОВАНИЕ'), findsOneWidget);
        expect(find.text('ПО БЛОКАМ'), findsNothing);
        expect(find.text('Привод'), findsNothing);

        // Переключаем фильтр на «По блокам».
        await tester.tap(find.byIcon(Icons.tune_rounded));
        await tester.pumpAndSettle();
        await tester.tap(find.text('По блокам'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Показать 3 задачи'));
        await tester.pumpAndSettle();

        expect(find.text('НА ВСЁ ОБОРУДОВАНИЕ'), findsNothing);
        expect(find.text('ПО БЛОКАМ'), findsOneWidget);
        expect(find.text('Привод'), findsOneWidget);

        // Переходим в блок «Привод» и проверяем фильтр «На весь блок / По узлам».
        await tester.tap(find.text('Привод'));
        await tester.pumpAndSettle();

        await tester.tap(find.byIcon(Icons.tune_rounded));
        await tester.pumpAndSettle();
        expect(find.text('На весь блок'), findsOneWidget);
        expect(find.text('По узлам'), findsOneWidget);

        await tester.tap(find.text('На весь блок'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Показать 1 задачу'));
        await tester.pumpAndSettle();

        expect(find.text('НА ВЕСЬ БЛОК'), findsOneWidget);
        expect(find.text('ПО УЗЛАМ'), findsNothing);

        await tester.tap(find.byIcon(Icons.tune_rounded));
        await tester.pumpAndSettle();
        await tester.tap(find.text('По узлам'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Показать 2 задачи'));
        await tester.pumpAndSettle();

        expect(find.text('НА ВЕСЬ БЛОК'), findsNothing);
        expect(find.text('ПО УЗЛАМ'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Макет 6 (Возвращено на доработку): персиковая плашка, ПРИЧИНА ВОЗВРАТА, КТО ВЕРНУЛ и Периодичность | Прошлый осмотр (360px)',
      (tester) async {
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final reworkAccess = TaskAccess(
          inspectorUuid: 'user-1',
          directionScope: 'single',
          directions: const [],
          allowedActions: const ['execute'],
          returned: true,
          returnComment: 'На фото не видна пресс-маслёнка и корпус узла.',
          returnedBy: 'Смирнов Алексей Петрович',
        );
        final task = _task(
          uuid: 't-rework',
          title: 'Осмотр барабана на перегрев и посторонний шум',
          description: 'Проверить корпус натяжного барабана на перегрев.',
          period: 'Каждые 8 часов',
          status: 'closed',
          deadlineAt: DateTime.utc(2026, 12, 2, 15, 0),
          lastRunAt: DateTime.utc(2026, 12, 1, 8, 45),
          componentUuid: 'cmp-drum',
          segments: const ['Привод', 'Натяжной барабан НБ-1'],
          access: reworkAccess,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () => showPeriodicTaskCard(
                      context,
                      task.periodicTask!,
                      rework: reworkAccess,
                      task: task,
                    ),
                    child: const Text('Открыть доработку'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Открыть доработку'));
        await tester.pumpAndSettle();

        expect(find.text('Возвращено на доработку'), findsOneWidget);
        expect(find.text('ПРИЧИНА ВОЗВРАТА'), findsOneWidget);
        expect(
          find.text('На фото не видна пресс-маслёнка и корпус узла.'),
          findsOneWidget,
        );
        expect(find.text('КТО ВЕРНУЛ'), findsOneWidget);
        expect(find.text('Смирнов Алексей Петрович'), findsOneWidget);

        // У доработки «Срок до» скрыт, «Периодичность» и «Прошлый осмотр»
        // стоят рядом через VerticalDivider.
        expect(find.text('Срок до'), findsNothing);
        expect(find.text('Периодичность'), findsOneWidget);
        expect(find.text('Прошлый осмотр'), findsOneWidget);
        expect(find.byType(VerticalDivider), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Глубокая вложенность (3+ уровня узлов) выравнивается до 2-го уровня без лишних ступенек (вариант Б)',
      (tester) async {
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final provider = GlobalState.dataProvider;
        await tester.runAsync(() async {
          await provider.taskBox.clear();
          await provider.taskBox.putAll({
            // Уровень 2: Редуктор (1 своя задача)
            't-lvl2': _task(
              uuid: 't-lvl2',
              title: 'Проверка масла редуктора',
              period: 'Каждые 8 часов',
              componentUuid: 'cmp-gear',
              segments: const ['Привод', 'Барабан', 'Редуктор'],
            ),
            // Уровень 3 под Редуктором: Подшипник (1 своя задача)
            't-lvl3': _task(
              uuid: 't-lvl3',
              title: 'Проверка нагрева подшипника',
              period: 'Ежедневно',
              componentUuid: 'cmp-bear',
              segments: const ['Привод', 'Барабан', 'Редуктор', 'Подшипник'],
            ),
            // Уровень 4 под пустым промежуточным Корпусом: Сальник (1 своя задача)
            't-lvl4': _task(
              uuid: 't-lvl4',
              title: 'Проверка сальника',
              period: 'Еженедельно',
              componentUuid: 'cmp-seal',
              segments: const [
                'Привод',
                'Барабан',
                'Корпус',
                'Крышка',
                'Сальник',
              ],
            ),
          });
        });

        final router = GoRouter(
          routes: [
            GoRoute(
              path: '/',
              builder: (_, __) => const EquipmentDetailScreen(machine: machine),
            ),
          ],
        );
        await tester.pumpWidget(MaterialApp.router(routerConfig: router));
        await tester.pumpAndSettle();

        // Открываем блок «Привод».
        await tester.tap(find.text('Привод'));
        await tester.pumpAndSettle();

        // Раскрываем основной узел 1-го уровня «Барабан».
        await tester.tap(find.text('Барабан'));
        await tester.pumpAndSettle();

        // Все подузлы с задачами (уровни 2, 3 и 4) видны сразу на 2-м уровне
        // короткими именами; пустые промежуточные («Корпус», «Крышка») скрыты.
        expect(find.text('Редуктор'), findsOneWidget);
        expect(find.text('Подшипник'), findsOneWidget);
        expect(find.text('Сальник'), findsOneWidget);
        expect(find.text('Корпус'), findsNothing);
        expect(find.text('Крышка'), findsNothing);

        // Проверяем, что «Редуктор», «Подшипник» и «Сальник» стоят на одной
        // горизонтальной координате X (один 2-й уровень, никакой «лесенки»).
        final xGear = tester.getTopLeft(find.text('Редуктор')).dx;
        final xBear = tester.getTopLeft(find.text('Подшипник')).dx;
        final xSeal = tester.getTopLeft(find.text('Сальник')).dx;
        expect(xBear, closeTo(xGear, 0.5));
        expect(xSeal, closeTo(xGear, 0.5));

        // Раскрываем «Подшипник» (3-й уровень) — внутри только его периодичность.
        await tester.tap(find.text('Подшипник'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Ежедневно'));
        await tester.pumpAndSettle();
        expect(find.text('Проверка нагрева подшипника'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'EquipmentDetailScreen и BlockTasksScreen обновляются по tasksRevision, а dispose очищает onSelectionChanged',
      (tester) async {
        const machine = InventoryRecord(
          id: 99,
          uuid: 'eq-1',
          name: 'Насос живой',
          typeModel: 'Н-1',
          serialNumber: '001',
        );
        await tester.runAsync(() async {
          await GlobalState.dataProvider.taskBox.clear();
          await GlobalState.dataProvider.taskBox.put(
            't-live-1',
            _task(
              uuid: 't-live-1',
              title: 'Первая задача блока',
              componentUuid: 'c-block-1',
              segments: const ['Привод'],
            ),
          );
        });

        final controller = EquipmentDetailController();
        final router = GoRouter(
          routes: [
            GoRoute(
              path: '/',
              builder: (_, __) => EquipmentDetailScreen(
                machine: machine,
                controller: controller,
              ),
            ),
          ],
        );
        await tester.pumpWidget(MaterialApp.router(routerConfig: router));
        await tester.pumpAndSettle();
        expect(controller.onSelectionChanged, isNotNull);
        expect(find.text('1'), findsOneWidget);

        // Открываем экран блока и имитируем приход второй задачи фоновой синхронизацией.
        await tester.tap(find.text('Привод'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Ежедневно'));
        await tester.pumpAndSettle();
        expect(find.text('Первая задача блока'), findsOneWidget);
        expect(find.text('Вторая задача блока'), findsNothing);

        await tester.runAsync(() async {
          await GlobalState.dataProvider.taskBox.put(
            't-live-2',
            _task(
              uuid: 't-live-2',
              title: 'Вторая задача блока',
              componentUuid: 'c-block-1',
              segments: const ['Привод'],
            ),
          );
        });
        GlobalState.dataProvider.tasksRevision.value++;
        await tester.pumpAndSettle();
        expect(find.text('Вторая задача блока'), findsOneWidget);

        // Убираем дерево — внешний контроллер должен освободить колбэк State.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        expect(controller.onSelectionChanged, isNull);
      },
    );
  });
}

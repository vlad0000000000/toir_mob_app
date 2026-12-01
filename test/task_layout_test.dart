import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hive_ce/hive.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/src/model/equipment_fault.dart';
import 'package:qr_scan_industry/src/model/inventory_record.dart';
import 'package:qr_scan_industry/src/model/periodic_task_models.dart' as pt;
import 'package:qr_scan_industry/src/model/responsible_user.dart';
import 'package:qr_scan_industry/src/model/task.dart';
import 'package:qr_scan_industry/src/model/task_access.dart';
import 'package:qr_scan_industry/src/model/user.dart';
import 'package:qr_scan_industry/src/tasks/equipment_detail_controller.dart';
import 'package:qr_scan_industry/src/tasks/equipment_detail_screen.dart';
import 'package:qr_scan_industry/src/tasks/task_components.dart';
import 'package:qr_scan_industry/src/tasks/task_layout.dart';

import 'support/test_data_provider.dart';

/// Задача с нужной целью. [group] кладём в `targetType` — unit-тест читает
/// группу оттуда, чтобы не собирать шаблон периодической задачи.
Task _task(
  String uuid, {
  required String group,
  String? componentUuid,
  String? path,
  List<String>? segments,
}) =>
    Task(
      uuid: uuid,
      resultStatus: 'scheduled',
      targetType: group,
      periodicTask: null,
      equipmentUuid: 'eq-1',
      roles: const [],
      comment: null,
      targetPath: path,
      targetComponentUuid: componentUuid,
      targetPathSegments: segments,
    );

Task _realTask({
  required String uuid,
  required String title,
  String period = 'Ежедневно',
  String status = 'scheduled',
  String? componentUuid,
  String? path,
  List<String?>? pathCodes,
}) =>
    Task(
      uuid: uuid,
      resultStatus: status,
      targetType: 'periodic',
      periodicTask: pt.PeriodicTask(
        id: uuid.hashCode,
        uuid: 'pt-$uuid',
        equipment: pt.Equipment(
          id: 1,
          uuid: 'eq-1',
          name: 'Станок С-1',
          typeModel: 'С-1',
        ),
        node: path,
        title: title,
        description: null,
        periodicityRule: 'day',
        periodicityRuleDisplay: period,
        customRoles: const [],
        nextDueAt: null,
        lastRunAt: null,
        isActive: true,
        createdAt: DateTime.utc(2026, 12, 1),
        updatedAt: DateTime.utc(2026, 12, 1),
      ),
      equipmentUuid: 'eq-1',
      roles: const ['walker'],
      comment: null,
      access: TaskAccess(
        inspectorUuid: status == 'open' ? 'user-1' : null,
        directionScope: 'single',
        directions: const [],
        allowedActions: const ['execute'],
      ),
      targetPath: path ?? '',
      targetComponentUuid: componentUuid ?? '',
      targetPathCodes: pathCodes,
    );

const _rework = 'На доработку';
const _assigned = 'Назначенные задачи';
const _ppr = 'ППР';
const _daily = 'Ежедневно';
const _weekly = 'Еженедельно';

TaskLayout _layout(List<Task> tasks) => buildTaskLayout(
      tasks,
      groupNameOf: (task) => task.targetType,
      compareGroups: (a, b) {
        const order = [_rework, _ppr, _assigned, _daily, _weekly];
        return order.indexOf(a).compareTo(order.indexOf(b));
      },
      compareTasks: (a, b) => a.uuid.compareTo(b.uuid),
    );

void main() {
  group('taskComponentOf', () {
    test('uuid компонента с путём раскладывается на сегменты дерева', () {
      final key = taskComponentOf(
        _task('t',
            group: _daily, componentUuid: 'cmp-1', path: 'Привод › Узел 1'),
      );
      // Ключ — внутренний (разделитель не « › »), проверяем путь и сегменты.
      expect(key?.key, startsWith('path:'));
      expect(key?.label, 'Привод › Узел 1');
      expect(key?.segments, ['Привод', 'Узел 1']);
    });

    test('uuid компонента без пути остаётся компонентом (не уезжает наверх)',
        () {
      final key = taskComponentOf(
        _task('t', group: _daily, componentUuid: 'cmp-empty'),
      );
      expect(key?.key, 'uuid:cmp-empty');
      expect(key?.label, '');
      expect(key?.segments, ['']);
    });

    test('явное «всё оборудование» — без секции', () {
      expect(
        taskComponentOf(_task('t', group: _daily, componentUuid: '', path: '')),
        isNull,
      );
    });

    test('цели нет вовсе — по подписи, без подписи — всё оборудование', () {
      final legacy = taskComponentOf(
        _task('t', group: _daily, path: 'Старый узел'),
      );
      expect(legacy?.key, 'path:Старый узел');
      expect(legacy?.label, 'Старый узел');
      expect(legacy?.segments, ['Старый узел']);

      expect(taskComponentOf(_task('t', group: _daily)), isNull);
    });
  });

  group('buildTaskLayout — путь и uuid (ревью 01.12.2026)', () {
    test('разные компоненты с одинаковым путём — разные секции', () {
      final layout = _layout([
        _task('drive-1',
            group: _daily,
            componentUuid: 'cmp-1',
            path: 'Привод',
            segments: ['Привод']),
        _task('drive-2',
            group: _daily,
            componentUuid: 'cmp-2',
            path: 'Привод',
            segments: ['Привод']),
      ]);

      expect(layout.components.length, 2);
      expect(layout.components.map((s) => s.label), ['Привод', 'Привод']);
      expect(
        layout.components.map((s) => s.allChecklists.single.tasks.single.uuid),
        unorderedEquals(['drive-1', 'drive-2']),
      );
    });

    test('блок и его узел сходятся в одну ветку по пути', () {
      final layout = _layout([
        _task('block',
            group: _daily,
            componentUuid: 'cmp-block',
            path: 'Привод',
            segments: ['Привод']),
        _task('node',
            group: _daily,
            componentUuid: 'cmp-node',
            path: 'Привод › Подшипник',
            segments: ['Привод', 'Подшипник']),
      ]);

      expect(layout.components.single.label, 'Привод');
      expect(layout.components.single.children.single.label, 'Подшипник');
    });

    test(
      'узел под одним из двух одноимённых блоков — отдельной секцией с '
      'полным путём, а не в третьем «Приводе»',
      () {
        final layout = _layout([
          _task('drive-1',
              group: _daily,
              componentUuid: 'cmp-1',
              path: 'Привод',
              segments: ['Привод']),
          _task('drive-2',
              group: _daily,
              componentUuid: 'cmp-2',
              path: 'Привод',
              segments: ['Привод']),
          _task('bearing',
              group: _daily,
              componentUuid: 'cmp-node',
              path: 'Привод › Подшипник',
              segments: ['Привод', 'Подшипник']),
        ]);

        expect(
          layout.components.map((s) => s.label),
          unorderedEquals(['Привод', 'Привод', 'Привод › Подшипник']),
        );
        // Ни у одного из блоков нет ложного дочернего узла.
        for (final section in layout.components) {
          expect(section.children, isEmpty);
        }
      },
    );

    test('имя с « › » — один уровень, а не ложное дерево', () {
      final layout = _layout([
        _task('odd',
            group: _daily,
            componentUuid: 'cmp-odd',
            path: 'Насос › А',
            segments: ['Насос › А']),
      ]);

      expect(layout.components.single.label, 'Насос › А');
      expect(layout.components.single.children, isEmpty);
    });
  });

  group('buildTaskLayout', () {
    test(
      'всё оборудование сверху, а блок «Привод» с двумя узлами строится деревом',
      () {
        final layout = _layout([
          _task('w-weekly', group: _weekly, componentUuid: '', path: ''),
          _task('w-daily', group: _daily, componentUuid: '', path: ''),
          _task(
            'u1-daily',
            group: _daily,
            componentUuid: 'cmp-u1',
            path: 'Привод › Узел 1',
          ),
          _task(
            'u1-weekly',
            group: _weekly,
            componentUuid: 'cmp-u1',
            path: 'Привод › Узел 1',
          ),
          _task(
            'u2-daily',
            group: _daily,
            componentUuid: 'cmp-u2',
            path: 'Привод › Узел 2',
          ),
        ]);

        expect(layout.top.map((c) => c.period), [_daily, _weekly]);
        expect(layout.top.first.tasks.map((t) => t.uuid), ['w-daily']);
        expect(layout.top.last.tasks.map((t) => t.uuid), ['w-weekly']);

        // В корне компонентов — один блок «Привод» с двумя дочерними узлами.
        expect(layout.components.map((s) => s.label), ['Привод']);
        final drive = layout.components.single;
        expect(drive.checklists, isEmpty);
        expect(drive.ownTaskCount, 0);
        expect(drive.taskCount, 3);
        expect(drive.children.map((c) => c.label), ['Узел 1', 'Узел 2']);

        final u1 = drive.children.first;
        expect(u1.taskCount, 2);
        expect(u1.checklists.map((c) => c.period), [_daily, _weekly]);
        expect(u1.children, isEmpty);

        final u2 = drive.children.last;
        expect(u2.taskCount, 1);
        expect(u2.checklists.map((c) => c.period), [_daily]);

        expect(layout.allChecklists.length, 5);
      },
    );

    test(
      'прямые задачи блока и задачи его дочерних узлов объединяются в один узел дерева',
      () {
        final layout = _layout([
          _task(
            'drive-own',
            group: _daily,
            componentUuid: 'cmp-drive',
            path: 'Привод',
          ),
          _task(
            'u1-task',
            group: _weekly,
            componentUuid: 'cmp-u1',
            path: 'Привод › Узел 1',
          ),
          _task(
            'deep-task',
            group: _daily,
            componentUuid: 'cmp-b1',
            path: 'Привод › Редуктор › Подшипник',
          ),
        ]);

        expect(layout.top, isEmpty);
        expect(layout.components, hasLength(1));
        final drive = layout.components.single;
        expect(drive.label, 'Привод');
        expect(drive.ownTaskCount, 1);
        expect(drive.taskCount, 3);
        expect(drive.checklists.single.tasks.single.uuid, 'drive-own');
        expect(drive.children.map((c) => c.label), ['Редуктор', 'Узел 1']);

        final gearbox = drive.children.first;
        expect(gearbox.ownTaskCount, 0);
        expect(gearbox.taskCount, 1);
        expect(gearbox.children.single.label, 'Подшипник');
        expect(
          gearbox.children.single.checklists.single.tasks.single.uuid,
          'deep-task',
        );
      },
    );

    test(
      'задачи доработки, ППР и назначенные с привязкой к компоненту не попадают наверх',
      () {
        final layout = _layout([
          _task(
            'rework-node',
            group: _rework,
            componentUuid: 'cmp-u1',
            path: 'Привод › Узел 1',
          ),
          _task(
            'assigned-node',
            group: _assigned,
            componentUuid: 'cmp-u1',
            path: 'Привод › Узел 1',
          ),
          _task(
            'ppr-node',
            group: _ppr,
            componentUuid: 'cmp-u1',
            path: 'Привод › Узел 1',
          ),
          _task('rework-whole', group: _rework, componentUuid: '', path: ''),
        ]);

        // Сверху остаётся только задача на всё оборудование.
        expect(layout.top.map((c) => c.period), [_rework]);
        expect(layout.top.single.tasks.map((t) => t.uuid), ['rework-whole']);

        // Все задачи с компонентом лежат внутри Привод -> Узел 1.
        final u1 = layout.components.single.children.single;
        expect(u1.label, 'Узел 1');
        expect(u1.checklists.map((c) => c.period), [_rework, _ppr, _assigned]);
        expect(u1.taskCount, 3);
      },
    );

    test('задача без группы не показывается', () {
      final layout = _layout([
        _task('hidden', group: '', componentUuid: 'cmp-1', path: 'Узел'),
      ]);
      expect(layout.top, isEmpty);
      expect(layout.components, isEmpty);
    });

    test('без задач на компоненты раскладка — только верх', () {
      final layout = _layout([
        _task('a', group: _daily, componentUuid: '', path: ''),
        _task('b', group: _weekly),
      ]);
      expect(layout.top.map((c) => c.period), [_daily, _weekly]);
      expect(layout.components, isEmpty);
    });
  });

  group('EquipmentDetailScreen — дерево компонентов в UI', () {
    late Directory dir;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('equipment_detail_tree');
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
      await inventoryBox.put(
        'eq-1',
        const InventoryRecord(
          id: 1,
          uuid: 'eq-1',
          name: 'Станок С-1',
          typeModel: 'С-1',
          serialNumber: 'SN-01',
        ),
      );
      final provider = await testDataProvider();
      GlobalState.dataProvider = provider;
      final user = User(username: 'walker', role: 'walker')..uuid = 'user-1';
      GlobalState.authUser = user;
      await provider.userBox.put('auth_user', user);

      // Кладём 1 задачу на всё оборудование, 1 назначенную (open) на Узел 1,
      // и 1 периодическую на Узел 2 (оба узла в блоке «Привод»).
      final wholeTask = _realTask(
        uuid: 't-whole',
        title: 'Осмотр станины',
        period: 'Ежедневно',
      );
      final node1Task = _realTask(
        uuid: 't-node-1',
        title: 'Проверить натяжение ремня',
        status: 'open',
        componentUuid: 'cmp-u1',
        path: 'Привод › Узел 1',
      );
      final node2Task = _realTask(
        uuid: 't-node-2',
        title: 'Смазка подшипника',
        period: 'Еженедельно',
        componentUuid: 'cmp-u2',
        path: 'Привод › Узел 2',
      );
      await provider.taskBox.putAll({
        wholeTask.uuid: wholeTask,
        node1Task.uuid: node1Task,
        node2Task.uuid: node2Task,
      });
    });

    tearDown(() async {
      GlobalState.authUser = null;
      await Hive.close();
      await dir.delete(recursive: true);
    });

    testWidgets(
      'сверху только задачи на всё оборудование, снизу Привод -> Узел 1 / Узел 2 -> периодичность и задача (360px)',
      (tester) async {
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        const machine = InventoryRecord(
          id: 1,
          uuid: 'eq-1',
          name: 'Станок С-1',
          typeModel: 'С-1',
          serialNumber: 'SN-01',
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: EquipmentDetailScreen(
                machine: machine,
                isModal: true,
                controller: EquipmentDetailController(),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Сверху — только «Ежедневно» (задача на всё оборудование).
        // Назначенная задача на Узел 1 НЕ попала наверх.
        expect(find.text('НА ВСЁ ОБОРУДОВАНИЕ'), findsOneWidget);
        expect(find.text('Ежедневно'), findsOneWidget);
        expect(find.text('Назначенные задачи'), findsNothing);
        expect(find.text('ПО БЛОКАМ'), findsOneWidget);
        expect(find.text('Привод'), findsOneWidget);
        expect(find.text('Узел 1'), findsNothing);
        expect(find.text('Узел 2'), findsNothing);

        // Открываем блок «Привод» — переходим в вид блока с секцией «ПО УЗЛАМ».
        await tester.tap(find.text('Привод'));
        await tester.pumpAndSettle();
        expect(find.text('ПО УЗЛАМ'), findsOneWidget);
        expect(find.text('Узел 1'), findsOneWidget);
        expect(find.text('Узел 2'), findsOneWidget);
        expect(find.text('Проверить натяжение ремня'), findsNothing);
        expect(find.text('Смазка подшипника'), findsNothing);

        // Открываем «Узел 1» -> вложенный аккордеон «Назначенные задачи» -> задача.
        await tester.tap(find.text('Узел 1'));
        await tester.pumpAndSettle();
        expect(find.text('Назначенные задачи'), findsOneWidget);
        expect(find.text('Проверить натяжение ремня'), findsNothing);
        await tester.tap(find.text('Назначенные задачи'));
        await tester.pumpAndSettle();
        expect(find.text('Проверить натяжение ремня'), findsOneWidget);

        // Открываем «Узел 2» -> вложенный аккордеон «Еженедельно» -> задача.
        await tester.tap(find.text('Узел 2'));
        await tester.pumpAndSettle();
        expect(find.text('Еженедельно'), findsOneWidget);
        await tester.tap(find.text('Еженедельно'));
        await tester.pumpAndSettle();
        expect(find.text('Смазка подшипника'), findsOneWidget);

        // Проверяем, что вёрстка не даёт overflow на 360px.
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'длинный код блока на 360 px не вытесняет название и не переполняет '
      'строку (ревью 01.12.2026)',
      (tester) async {
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        const longCode = 'ПРИВОД-ГЛАВНЫЙ-0001-0002-0003-0004';
        // Запись в Hive — настоящий ввод-вывод: вне фейкового времени теста.
        await tester.runAsync(
          () => GlobalState.dataProvider.taskBox.put(
            't-coded',
            _realTask(
              uuid: 't-coded',
              title: 'Проверить муфту',
              componentUuid: 'cmp-coded',
              path: 'Приводной механизм главного конвейера › Муфта',
              pathCodes: const [longCode, 'МФТ-1'],
            ),
          ),
        );
        const machine = InventoryRecord(
          id: 1,
          uuid: 'eq-1',
          name: 'Станок С-1',
          typeModel: 'С-1',
          serialNumber: 'SN-01',
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: EquipmentDetailScreen(
                machine: machine,
                isModal: true,
                controller: EquipmentDetailController(),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.text('Приводной механизм главного конвейера'),
          findsOneWidget,
        );
        final code = find.text(longCode);
        expect(code, findsOneWidget);
        expect(
          tester.getSize(code).width,
          lessThanOrEqualTo(TaskComponentCode.maxWidth),
        );
        expect(tester.takeException(), isNull);

        // Вид блока: тот же код в заголовке.
        await tester.tap(find.text('Приводной механизм главного конвейера'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );
    testWidgets(
      'поиск по имени узла скрывает пустые ветки и раскрывает путь до задачи',
      (tester) async {
        const machine = InventoryRecord(
          id: 1,
          uuid: 'eq-1',
          name: 'Станок С-1',
          typeModel: 'С-1',
          serialNumber: 'SN-01',
        );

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

        await tester.enterText(find.byType(TextField), 'Узел 2');
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();

        // Найдена ветка Привод -> Узел 2 -> Еженедельно -> Смазка подшипника.
        final listFinder = find.byType(ListView);
        expect(
          find.descendant(of: listFinder, matching: find.text('Привод')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: listFinder, matching: find.text('Узел 2')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: listFinder,
            matching: find.text('Смазка подшипника'),
          ),
          findsOneWidget,
        );
        // Узел 1 и задача на всё оборудование скрыты.
        expect(
          find.descendant(of: listFinder, matching: find.text('Узел 1')),
          findsNothing,
        );
        expect(
          find.descendant(
              of: listFinder, matching: find.text('Осмотр станины')),
          findsNothing,
        );
      },
    );
  });
}

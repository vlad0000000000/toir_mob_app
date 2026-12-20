import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hive_ce/hive.dart';
import 'package:provider/provider.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/settings.dart';
import 'package:qr_scan_industry/src/data/data_provider.dart';
import 'package:qr_scan_industry/src/data/inspection_submission_journal.dart';
import 'package:qr_scan_industry/src/data/problem_report_photos.dart';
import 'package:qr_scan_industry/src/design/app_theme.dart';
import 'package:qr_scan_industry/src/exceptions/app_exceptions.dart';
import 'package:qr_scan_industry/src/model/component_target.dart';
import 'package:qr_scan_industry/src/model/inventory_record.dart';
import 'package:qr_scan_industry/src/model/periodic_task_request.dart';
import 'package:qr_scan_industry/src/model/priority.dart';
import 'package:qr_scan_industry/src/model/scan.dart';
import 'package:qr_scan_industry/src/model/task.dart';
import 'package:qr_scan_industry/src/model/task_access.dart';
import 'package:qr_scan_industry/src/model/typical_problem.dart';
import 'package:qr_scan_industry/src/model/usage_update.dart';
import 'package:qr_scan_industry/src/qr/inspection_component_scope.dart';
import 'package:qr_scan_industry/src/qr/qr_result_screen.dart';
import 'package:qr_scan_industry/src/qr/result_controls.dart';
import 'package:qr_scan_industry/src/qr/scan_error_messages.dart';
import 'package:qr_scan_industry/src/tasks/tasks.dart';
import 'package:qr_scan_industry/src/utils/any_controller.dart';
import 'package:qr_scan_industry/src/widgets/select_image_button.dart';
import 'package:qr_scan_industry/src/widgets/spare_part_consumption.dart';
import 'package:qr_scan_industry/strings.dart';

import 'support/test_data_provider.dart';

/// Компонент в осмотре (бэкенд `c5d685d`): границы выбора, модели,
/// отказы по компоненту (решение 02.12.2026, вариант А).
EquipmentComponentItem _item(
  String uuid, {
  String? parent,
  String kind = 'node',
}) =>
    EquipmentComponentItem(
      uuid: uuid,
      parentUuid: parent,
      kind: kind,
      name: uuid,
      isActive: true,
    );

/// Привод (b-1) › Узел 1 (n-1), Узел 2 (n-2); Рама (b-2) › Узел 3 (n-3).
final _tree = [
  _item('b-1', kind: 'block'),
  _item('n-1', parent: 'b-1'),
  _item('n-2', parent: 'b-1'),
  _item('b-2', kind: 'block'),
  _item('n-3', parent: 'b-2'),
];

List<String> _allowed(List<String?> scopes) => [
      for (final item
          in allowedInspectionComponents(active: _tree, taskScopes: scopes))
        item.uuid,
    ];

Scan _scan({String? component}) => Scan(
      files: const [],
      equipmentUuid: 'eq-1',
      resultStatus: 'closed',
      taskUuid: 'task-1',
      comment: 'Ок',
      eventId: 'evt-1',
      componentUuid: component,
      componentPath: component == null ? null : 'Привод › Узел 1',
    );

PeriodicTaskRequest _report({String? component}) => PeriodicTaskRequest(
      equipmentUuid: 'eq-1',
      title: 'Проблема',
      description: 'Течь',
      periodicityRule: 'once',
      nextDueAt: '2026-12-02T10:00:00Z',
      params: const {'target_type': 'ad_hoc', 'priority': 'high'},
      photos: const [],
      eventId: 'evt-r',
      componentUuid: component,
      componentPath: component == null ? null : 'Привод',
    );

void main() {
  group('границы выбора компонента', () {
    test('прямой осмотр — любой активный', () {
      expect(_allowed(const []), ['b-1', 'n-1', 'n-2', 'b-2', 'n-3']);
    });

    test('задача на всё оборудование — любой', () {
      expect(_allowed(const ['']), hasLength(5));
    });

    test('задача на блок — блок и его потомки', () {
      expect(_allowed(const ['b-1']), ['b-1', 'n-1', 'n-2']);
    });

    test('задача на узел — только он', () {
      expect(_allowed(const ['n-3']), ['n-3']);
    });

    test('цель неизвестна или компонента нет — уточнять нельзя', () {
      expect(_allowed(const [null]), isEmpty);
      expect(_allowed(const ['gone']), isEmpty);
    });

    test('несколько задач — общие для всех', () {
      expect(_allowed(const ['', 'b-1', 'n-2']), ['n-2']);
      expect(_allowed(const ['b-1', 'b-2']), isEmpty);
    });

    test(
        'canRefineInspectionComponent скрывает выбор при задаче на компонент '
        '(блок или узел) и оставляет для прямого осмотра и задач на всё '
        'оборудование', () {
      // Прямой осмотр — показываем выбор.
      expect(
        canRefineInspectionComponent(
          allowed: _tree,
          taskScopes: const [],
        ),
        isTrue,
      );
      // Задача на всё оборудование — показываем выбор.
      expect(
        canRefineInspectionComponent(
          allowed: [_item('b-1', kind: 'block')],
          taskScopes: const [''],
        ),
        isTrue,
      );
      // Задача на блок (даже с подузлами) — выбор скрыт.
      expect(
        canRefineInspectionComponent(
          allowed: _tree.sublist(0, 3),
          taskScopes: const ['b-1'],
        ),
        isFalse,
      );
      // Задача на узел — выбор скрыт (в том числе на доработке).
      expect(
        canRefineInspectionComponent(
          allowed: [_item('n-3')],
          taskScopes: const ['n-3'],
        ),
        isFalse,
      );
      expect(
        canRefineInspectionComponent(
          allowed: [_item('n-3')],
          taskScopes: const ['n-3'],
          hasRefinedRework: true,
        ),
        isFalse,
      );
      // Доработка задачи на всё оборудование с прежним уточнением — выбор виден.
      expect(
        canRefineInspectionComponent(
          allowed: [_item('n-3')],
          taskScopes: const [''],
          hasRefinedRework: true,
        ),
        isTrue,
      );
      // Мультивыбор с хотя бы одной задачей на компонент — выбор скрыт.
      expect(
        canRefineInspectionComponent(
          allowed: [_item('n-2', parent: 'b-1')],
          taskScopes: const ['', 'b-1', 'n-2'],
        ),
        isFalse,
      );
    });

    test('commonTaskComponent возвращает общий компонент задач пакета', () {
      expect(commonTaskComponent(const []), isNull);
      expect(
        commonTaskComponent(const [
          (
            targetUuid: 'b-1',
            issuedUuid: 'b-1',
            path: 'Первый блок',
            issuedPath: 'Первый блок',
          ),
        ]),
        (uuid: 'b-1', path: 'Первый блок'),
      );
      expect(
        commonTaskComponent(const [
          (
            targetUuid: 'n-1',
            issuedUuid: 'b-1',
            path: 'Первый блок › узел 1',
            issuedPath: 'Первый блок',
          ),
          (
            targetUuid: 'n-1',
            issuedUuid: 'n-1',
            path: 'Первый блок › узел 1',
            issuedPath: 'Первый блок › узел 1',
          ),
        ]),
        (uuid: 'n-1', path: 'Первый блок › узел 1'),
      );
      // Разные компоненты или задача на всё оборудование — общего компонента нет.
      expect(
        commonTaskComponent(const [
          (
            targetUuid: 'b-1',
            issuedUuid: 'b-1',
            path: 'Первый блок',
            issuedPath: 'Первый блок',
          ),
          (
            targetUuid: 'b-2',
            issuedUuid: 'b-2',
            path: 'Второй блок',
            issuedPath: 'Второй блок',
          ),
        ]),
        isNull,
      );
      expect(
        commonTaskComponent(const [
          (
            targetUuid: 'b-1',
            issuedUuid: 'b-1',
            path: 'Первый блок',
            issuedPath: 'Первый блок',
          ),
          (targetUuid: '', issuedUuid: '', path: null, issuedPath: null),
        ]),
        isNull,
      );
      // При известном кэше активных компонентов отключённое уточнение
      // пропускается в пользу активного issuedUuid, а полностью отключённый
      // компонент не наследуется.
      expect(
        commonTaskComponent(
          const [
            (
              targetUuid: 'n-inactive',
              issuedUuid: 'b-1',
              path: 'Первый блок › старый узел',
              issuedPath: 'Первый блок',
            ),
          ],
          activeComponentUuids: const {'b-1'},
        ),
        (uuid: 'b-1', path: 'Первый блок'),
      );
      expect(
        commonTaskComponent(
          const [
            (
              targetUuid: 'n-inactive',
              issuedUuid: 'b-inactive',
              path: 'Старый блок › старый узел',
              issuedPath: 'Старый блок',
            ),
          ],
          activeComponentUuids: const {'b-1'},
        ),
        isNull,
      );
    });

    test('shouldResetReworkComponent не сбрасывает уточнение вслепую', () {
      // Без кэша структуры — не сбрасываем молча.
      expect(
        shouldResetReworkComponent(
          cached: null,
          allowComponentPicker: true,
          selectedTaskCount: 1,
          issuedTargetComponentUuid: '',
          targetComponentUuid: 'n-1',
          selectedComponent: null,
        ),
        isFalse,
      );
      // Активное уточнение при 1 задаче на всё оборудование и видимом выборе — явный сброс.
      expect(
        shouldResetReworkComponent(
          cached: _tree,
          allowComponentPicker: true,
          selectedTaskCount: 1,
          issuedTargetComponentUuid: '',
          targetComponentUuid: 'n-1',
          selectedComponent: null,
        ),
        isTrue,
      );
      // Задача на конкретный блок: поле выбора скрыто, активное уточнение не сбрасываем молча.
      expect(
        shouldResetReworkComponent(
          cached: _tree,
          allowComponentPicker: true,
          selectedTaskCount: 1,
          issuedTargetComponentUuid: 'b-1',
          targetComponentUuid: 'n-1',
          selectedComponent: null,
        ),
        isFalse,
      );
      // Активное уточнение при мультивыборе или удалённом оборудовании — не сбрасываем.
      expect(
        shouldResetReworkComponent(
          cached: _tree,
          allowComponentPicker: true,
          selectedTaskCount: 2,
          issuedTargetComponentUuid: '',
          targetComponentUuid: 'n-1',
          selectedComponent: null,
        ),
        isFalse,
      );
      expect(
        shouldResetReworkComponent(
          cached: _tree,
          allowComponentPicker: false,
          selectedTaskCount: 1,
          issuedTargetComponentUuid: '',
          targetComponentUuid: 'n-1',
          selectedComponent: null,
        ),
        isFalse,
      );
      // Старое уточнение отключено в кэше — автосброс, даже при скрытом выборе и мультивыборе.
      final deactivated = [
        _item('b-1', kind: 'block'),
        const EquipmentComponentItem(
          uuid: 'n-1',
          parentUuid: 'b-1',
          kind: 'node',
          name: 'Узел 1',
          isActive: false,
        ),
      ];
      expect(
        shouldResetReworkComponent(
          cached: deactivated,
          allowComponentPicker: false,
          selectedTaskCount: 2,
          issuedTargetComponentUuid: 'b-1',
          targetComponentUuid: 'n-1',
          selectedComponent: null,
        ),
        isTrue,
      );
      // Выбран компонент — сброс не нужен.
      expect(
        shouldResetReworkComponent(
          cached: _tree,
          allowComponentPicker: true,
          selectedTaskCount: 1,
          issuedTargetComponentUuid: '',
          targetComponentUuid: 'n-1',
          selectedComponent: _item('n-2', parent: 'b-1'),
        ),
        isFalse,
      );
    });
  });

  group('модели', () {
    late Directory dir;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('inspection_component');
      Hive.init(dir.path);
      Hive.registerAdapter(ScanAdapter(), override: true);
      Hive.registerAdapter(PeriodicTaskRequestAdapter(), override: true);
      Hive.registerAdapter(TaskAdapter(), override: true);
    });

    tearDown(() async {
      await Hive.close();
      await dir.delete(recursive: true);
    });

    test('осмотр хранит компонент и шлёт его полем формы', () async {
      final box = await Hive.openBox<Scan>('scans');
      final scan = _scan(component: 'n-1');
      await box.put(scan.key(), scan);
      await box.close();
      final restored = (await Hive.openBox<Scan>('scans')).values.single;
      expect(restored.componentUuid, 'n-1');
      expect(restored.componentPath, 'Привод › Узел 1');
      expect(restored.toJson()['component_uuid'], 'n-1');
      // Компонент в ключ бокса не входит.
      expect(restored.key(), _scan().key());
    });

    test('без компонента поля формы нет; снятие сохраняет ключ события', () {
      final scan = _scan(component: 'n-1')..lastError = 'отказ';
      final without = scan.withComponent(null, null);
      expect(without.componentUuid, isNull);
      expect(without.toJson().containsKey('component_uuid'), isFalse);
      expect(without.toJson().containsKey('reset_component'), isFalse);
      expect(without.eventId, 'evt-1');
      expect(without.lastError, 'отказ');
    });

    test('resetComponent сохраняется в Hive и шлёт reset_component только в PATCH',
        () async {
      final box = await Hive.openBox<Scan>('scans_reset');
      final taskReset =
          _scan(component: 'n-1').withComponent(null, null, resetComponent: true);
      await box.put(taskReset.key(), taskReset);
      await box.close();
      final restored = (await Hive.openBox<Scan>('scans_reset')).values.single;
      expect(restored.resetComponent, isTrue);
      expect(restored.toJson()['reset_component'], 'true');
      expect(restored.toJson().containsKey('component_uuid'), isFalse);

      final direct = Scan(
        files: const [],
        equipmentUuid: 'eq-1',
        resultStatus: 'closed',
        taskUuid: '',
        comment: 'Прямой',
        resetComponent: true,
      );
      expect(direct.toJson().containsKey('reset_component'), isFalse);
    });

    test('заявка «Проблема» хранит компонент и шлёт component_uuid', () async {
      final box = await Hive.openBox<PeriodicTaskRequest>('reports');
      final report = _report(component: 'b-1');
      await box.put(report.key(), report);
      await box.close();
      final restored =
          (await Hive.openBox<PeriodicTaskRequest>('reports')).values.single;
      expect(restored.componentUuid, 'b-1');
      expect(restored.toJson()['component_uuid'], 'b-1');
    });

    test(
      'заявка на всё оборудование после отказа — новый ключ события, тот же '
      'ключ бокса, без отказа',
      () {
        final report = _report(component: 'b-1').withRejection('отказ');
        final recreated = report.withoutComponent('evt-new');
        expect(recreated.componentUuid, isNull);
        expect(recreated.toJson().containsKey('component_uuid'), isFalse);
        expect(recreated.createIdempotencyKey, 'evt-new');
        expect(recreated.isRejected, isFalse);
        expect(recreated.key(), report.key());
      },
    );

    test('цель задачи при выдаче — из issued_target, без него — из target',
        () async {
      Map<String, dynamic> json(Map<String, dynamic>? issued) => {
            'uuid': 't-1',
            'result_status': 'scheduled',
            'target_type': 'periodic',
            'equipment_uuid': 'eq-1',
            'photos': <dynamic>[],
            'target': {
              'kind': 'node',
              'equipment_uuid': 'eq-1',
              'component_uuid': 'n-1',
              'path': ['Привод', 'Узел 1'],
            },
            if (issued != null) 'issued_target': issued,
          };
      final refined = Task.fromJson(json({
        'kind': 'block',
        'equipment_uuid': 'eq-1',
        'component_uuid': 'b-1',
        'path': ['Привод'],
      }));
      expect(refined.issuedTargetComponentUuid, 'b-1');
      final whole = Task.fromJson(json({
        'kind': 'equipment',
        'equipment_uuid': 'eq-1',
        'component_uuid': null,
        'path': <String>[],
      }));
      expect(whole.issuedTargetComponentUuid, '');
      expect(Task.fromJson(json(null)).issuedTargetComponentUuid, 'n-1');

      final box = await Hive.openBox<Task>('tasks');
      await box.put(refined.uuid, refined);
      await box.close();
      final restored = (await Hive.openBox<Task>('tasks')).get('t-1');
      expect(restored?.issuedTargetComponentUuid, 'b-1');

      // Старый текстовый экземпляр без issued_target и target не должен
      // подхватывать target шаблона periodic_task (сервер ответил бы 422).
      final legacyWithTemplateTarget = Task.fromJson({
        'uuid': 't-legacy',
        'result_status': 'scheduled',
        'target_type': 'periodic',
        'equipment_uuid': 'eq-1',
        'photos': <dynamic>[],
        'periodic_task': {
          'id': 1,
          'uuid': 'pt-1',
          'equipment': {'id': 1, 'uuid': 'eq-1', 'name': 'Станок'},
          'title': 'Осмотр',
          'description': null,
          'node': 'Старый узел',
          'periodicity_rule': 'daily',
          'periodicity_rule_display': 'Ежедневно',
          'next_due_at': '2026-12-02T10:00:00Z',
          'is_active': true,
          'custom_roles': <dynamic>[],
          'photos': <dynamic>[],
          'target': {
            'kind': 'block',
            'equipment_uuid': 'eq-1',
            'component_uuid': 'b-1',
            'path': ['Привод'],
          },
        },
      });
      expect(legacyWithTemplateTarget.issuedTargetComponentUuid, isNull);
    });
  });

  group('отказы по компоненту', () {
    ServerFailureException refusal(int status, String code) =>
        ServerFailureException(status, 'x', errorCode: code);

    test('коды — свои причины, не повторяются фоном', () {
      final cases = {
        refusal(409, inactiveComponentCode):
            InspectionComponentStrings.inactive,
        refusal(422, invalidComponentCode): InspectionComponentStrings.invalid,
        refusal(422, componentOutsideTaskTargetCode):
            InspectionComponentStrings.outsideTaskTarget,
      };
      for (final entry in cases.entries) {
        expect(scanErrorMessage(entry.key), entry.value);
        expect(isComponentRefusalReason(scanErrorMessage(entry.key)), isTrue);
        expect(isRetryableScanError(entry.key), isFalse);
        expect(problemReportRejectionReason(entry.key), entry.value);
        expect(isProblemReportComponentRefusal(entry.key), isTrue);
      }
      expect(isComponentRefusalReason('Другая причина'), isFalse);
      expect(
        isProblemReportComponentRefusal(
          refusal(409, idempotencyKeyConflictCode),
        ),
        isFalse,
      );
    });
  });

  group('ResultControls и поздняя догрузка структуры на доработке', () {
    late Directory dir;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('result_controls_rework');
      Hive.init(dir.path);
    });

    tearDown(() async {
      GlobalState.authUser = null;
      await Hive.close();
      await dir.delete(recursive: true);
    });

    testWidgets(
      'предзаполняет активный компонент доработки, когда кэш появляется позже, '
      'и не перетирает ручной сброс обходчика',
      (tester) async {
        final provider = (await tester.runAsync(() async {
          await signInBeforeProvider();
          return testDataProvider();
        }))!;
        GlobalState.dataProvider = provider;
        Settings.dataProvider = provider;

        const machine = InventoryRecord(
          id: 1,
          uuid: 'eq-1',
          name: 'Станок 1',
          typeModel: 'M1',
          serialNumber: 'S1',
        );
        final reworkTask = Task(
          uuid: 't-rework',
          comment: 'Старый',
          resultStatus: 'closed',
          targetType: 'periodic',
          periodicTask: null,
          equipmentUuid: 'eq-1',
          photos: const [],
          roles: const [],
          access: const TaskAccess(
            returned: true,
            reviewRevision: 1,
          ),
          issuedTargetComponentUuid: '',
          targetComponentUuid: 'n-1',
          targetPath: 'Привод › Узел 1',
        );

        final descController = TextEditingController();
        final img1 = SelectImageButtonController();
        final img2 = SelectImageButtonController();
        final img3 = SelectImageButtonController();
        final priority = AnyController<Priority>();
        final problem = AnyController<TypicalProblem>();
        final usage = AnyController<List<UsageUpdate>>();
        final consumption = AnyController<List<ConsumptionLine>>();
        final component = AnyController<EquipmentComponentItem>();
        final detailController = EquipmentDetailController()
          ..toggleTaskSelection(reworkTask);
        addTearDown(() {
          descController.dispose();
          img1.dispose();
          img2.dispose();
          img3.dispose();
          priority.dispose();
          problem.dispose();
          usage.dispose();
          consumption.dispose();
          component.dispose();
          detailController.dispose();
        });

        await tester.pumpWidget(MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(
            body: SingleChildScrollView(
              child: ResultControls(
                descController: descController,
                imageData1Controller: img1,
                imageData2Controller: img2,
                imageData3Controller: img3,
                priorityController: priority,
                problemController: problem,
                machine: machine,
                equipmentDetailController: detailController,
                usageController: usage,
                consumptionController: consumption,
                componentController: component,
              ),
            ),
          ),
        ));

        // До загрузки кэша структуры компонент ещё не выбран.
        expect(component.value, isNull);

        // Приходит структура из `mainSync` и двигает `inventoryRevision`.
        await tester.runAsync(() async {
          await provider.equipmentComponentBox!.put(
            'eq-1',
            jsonEncode([
              {
                'uuid': 'b-1',
                'parent_uuid': null,
                'kind': 'block',
                'name': 'Привод',
                'position': 0,
                'is_active': true,
                'path': ['Привод'],
              },
              {
                'uuid': 'n-1',
                'parent_uuid': 'b-1',
                'kind': 'node',
                'name': 'Узел 1',
                'position': 0,
                'is_active': true,
                'path': ['Привод', 'Узел 1'],
              },
            ]),
          );
        });
        provider.inventoryRevision.value++;
        await tester.pump();

        expect(component.value?.uuid, 'n-1');

        // Обходчик вручную сбрасывает компонент на «Цель задачи» (`null`).
        component.value = null;
        await tester.pump();

        // Повторное обновление `inventoryRevision` не должно возвращать `n-1`.
        provider.inventoryRevision.value++;
        await tester.pump();

        expect(component.value, isNull);
      },
    );

    testWidgets(
      'при выборе задачи на блок или узел скрывает поле «Компонент» и '
      'сбрасывает ранее выбранный вручную компонент',
      (tester) async {
        final provider = (await tester.runAsync(() async {
          await signInBeforeProvider();
          final p = await testDataProvider();
          await p.equipmentComponentBox!.put(
            'eq-1',
            jsonEncode([
              {
                'uuid': 'b-1',
                'parent_uuid': null,
                'kind': 'block',
                'name': 'Первый блок',
                'position': 0,
                'is_active': true,
                'path': ['Первый блок'],
              },
              {
                'uuid': 'n-1',
                'parent_uuid': 'b-1',
                'kind': 'node',
                'name': 'узел 1',
                'position': 0,
                'is_active': true,
                'path': ['Первый блок', 'узел 1'],
              },
            ]),
          );
          return p;
        }))!;
        GlobalState.dataProvider = provider;
        Settings.dataProvider = provider;

        const machine = InventoryRecord(
          id: 1,
          uuid: 'eq-1',
          name: 'Трансформатор ТМ-400',
          typeModel: 'ТМ-400',
          serialNumber: 'TM400-7781',
        );
        final blockTask = Task(
          uuid: 't-block',
          comment: null,
          resultStatus: 'scheduled',
          targetType: 'periodic',
          periodicTask: null,
          equipmentUuid: 'eq-1',
          photos: const [],
          roles: const [],
          issuedTargetComponentUuid: 'b-1',
          targetComponentUuid: 'b-1',
          targetPath: 'Первый блок',
        );
        final wholeEquipmentTask = Task(
          uuid: 't-whole',
          comment: null,
          resultStatus: 'scheduled',
          targetType: 'periodic',
          periodicTask: null,
          equipmentUuid: 'eq-1',
          photos: const [],
          roles: const [],
          issuedTargetComponentUuid: '',
          targetComponentUuid: '',
          targetPath: '',
        );

        final descController = TextEditingController();
        final img1 = SelectImageButtonController();
        final img2 = SelectImageButtonController();
        final img3 = SelectImageButtonController();
        final priority = AnyController<Priority>();
        final problem = AnyController<TypicalProblem>();
        final usage = AnyController<List<UsageUpdate>>();
        final consumption = AnyController<List<ConsumptionLine>>();
        final component = AnyController<EquipmentComponentItem>()
          ..value = const EquipmentComponentItem(
            uuid: 'n-1',
            parentUuid: 'b-1',
            kind: 'node',
            name: 'узел 1',
            isActive: true,
            path: ['Первый блок', 'узел 1'],
          );
        final detailController = EquipmentDetailController();
        addTearDown(() {
          descController.dispose();
          img1.dispose();
          img2.dispose();
          img3.dispose();
          priority.dispose();
          problem.dispose();
          usage.dispose();
          consumption.dispose();
          component.dispose();
          detailController.dispose();
        });

        await tester.pumpWidget(MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(
            body: SingleChildScrollView(
              child: ResultControls(
                descController: descController,
                imageData1Controller: img1,
                imageData2Controller: img2,
                imageData3Controller: img3,
                priorityController: priority,
                problemController: problem,
                machine: machine,
                equipmentDetailController: detailController,
                usageController: usage,
                consumptionController: consumption,
                componentController: component,
              ),
            ),
          ),
        ));

        // До выбора задачи поле «Компонент» видно и держит выбранный узел.
        expect(find.text(InspectionComponentStrings.title), findsOneWidget);
        expect(component.value?.uuid, 'n-1');

        // Выбираем задачу на блок: поле скрывается, ручной выбор сбрасывается.
        detailController.toggleTaskSelection(blockTask);
        await tester.pump();
        expect(find.text(InspectionComponentStrings.title), findsNothing);
        expect(component.value, isNull);

        // Снимаем задачу на блок и выбираем задачу на всё оборудование: поле снова видно.
        detailController.toggleTaskSelection(blockTask);
        detailController.toggleTaskSelection(wholeEquipmentTask);
        await tester.pump();
        expect(find.text(InspectionComponentStrings.title), findsOneWidget);
      },
    );

    testWidgets(
      'QRResultScreen не отправляет осмотр на всё оборудование, если выбранный '
      'узел отключился, пока было открыто окно подтверждения',
      (tester) async {
        final provider = (await tester.runAsync(() async {
          await signInBeforeProvider();
          final p = await testDataProvider();
          await p.equipmentComponentBox!.put(
            'eq-1',
            jsonEncode([
              {
                'uuid': 'b-1',
                'parent_uuid': null,
                'kind': 'block',
                'name': 'Привод',
                'position': 0,
                'is_active': true,
                'path': ['Привод'],
              },
              {
                'uuid': 'n-1',
                'parent_uuid': 'b-1',
                'kind': 'node',
                'name': 'Двигатель',
                'position': 0,
                'is_active': true,
                'path': ['Привод', 'Двигатель'],
              },
            ]),
          );
          return p;
        }))!;
        GlobalState.dataProvider = provider;
        Settings.dataProvider = provider;

        const machine = InventoryRecord(
          id: 1,
          uuid: 'eq-1',
          name: 'Станок 1',
          typeModel: 'M1',
          serialNumber: 'S1',
        );

        final router = GoRouter(
          routes: [
            GoRoute(
              path: '/',
              builder: (_, __) => const QRResultScreen(
                machine,
                openDateTime: '2026-12-03T10:00:00Z',
              ),
            ),
          ],
        );
        addTearDown(router.dispose);

        await tester.pumpWidget(
          Provider<DataProvider>.value(
            value: provider,
            child: MaterialApp.router(
              theme: AppTheme.lightTheme,
              routerConfig: router,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Выбираем компонент «Двигатель» через поле выбора компонента.
        final pickerField = find.text(InspectionComponentStrings.wholeEquipment);
        await tester.ensureVisible(pickerField);
        await tester.tap(pickerField);
        await tester.pumpAndSettle();

        await tester.tap(find.textContaining('Двигатель').first);
        await tester.pumpAndSettle();

        // Вводим комментарий для прямого осмотра.
        final commentField = find.byType(TextField).first;
        await tester.ensureVisible(commentField);
        await tester.enterText(commentField, 'Проверено');
        await tester.pump();

        // Открываем диалог подтверждения отправки.
        await tester.tap(find.text('Отправить'));
        await tester.pumpAndSettle();
        expect(find.text(DialogStrings.sendInspectionTitle), findsOneWidget);

        // Пока диалог открыт, фоновая синхронизация деактивирует узел `n-1`.
        await tester.runAsync(() async {
          await provider.equipmentComponentBox!.put(
            'eq-1',
            jsonEncode([
              {
                'uuid': 'b-1',
                'parent_uuid': null,
                'kind': 'block',
                'name': 'Привод',
                'position': 0,
                'is_active': true,
                'path': ['Привод'],
              },
              {
                'uuid': 'n-1',
                'parent_uuid': 'b-1',
                'kind': 'node',
                'name': 'Двигатель',
                'position': 0,
                'is_active': false,
                'path': ['Привод', 'Двигатель'],
              },
            ]),
          );
        });
        provider.inventoryRevision.value++;
        await tester.pump();

        // Подтверждаем диалог: вместо молчаливой отправки на всё оборудование
        // должно появиться предупреждение, а очередь остаться пустой.
        await tester.tap(find.text(DialogStrings.send).last);
        await tester.pumpAndSettle();

        expect(provider.scanBox.isEmpty, isTrue);
        expect(
          find.text(InspectionComponentStrings.targetChangedTitle),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'QRResultScreen при ошибке удаления журнала продолжает тот же пакет '
      'на повторном нажатии «Отправить» без создания дубля',
      (tester) async {
        late Box<String> rawStrings;
        late _FailOnceDeleteBox flakyStrings;
        final provider = (await tester.runAsync(() async {
          await signInBeforeProvider();
          // В testWidgets боксы, в которые пишет UI из зоны FakeAsync,
          // открываем в памяти — иначе файловые записи Hive задерживают
          // выполнение и Hive.close() в tearDown.
          rawStrings = await Hive.openBox<String>(
            'strings',
            bytes: Uint8List(0),
          );
          await Hive.openBox<Scan>('scans', bytes: Uint8List(0));
          await Hive.openBox<String>('account_state', bytes: Uint8List(0));
          flakyStrings = _FailOnceDeleteBox(rawStrings);
          return testDataProvider(stringBox: flakyStrings);
        }))!;
        GlobalState.dataProvider = provider;
        Settings.dataProvider = provider;

        const machine = InventoryRecord(
          id: 1,
          uuid: 'eq-1',
          name: 'Станок 1',
          typeModel: 'M1',
          serialNumber: 'S1',
        );

        final router = GoRouter(
          routes: [
            GoRoute(
              path: '/',
              builder: (_, __) => const QRResultScreen(
                machine,
                openDateTime: '2026-12-03T10:00:00Z',
              ),
            ),
            GoRoute(
              path: '/qr_scanner',
              builder: (_, __) => const Scaffold(body: Text('scanner')),
            ),
          ],
        );
        addTearDown(router.dispose);

        await tester.pumpWidget(
          Provider<DataProvider>.value(
            value: provider,
            child: MaterialApp.router(
              theme: AppTheme.lightTheme,
              routerConfig: router,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final commentField = find.byType(TextField).first;
        await tester.ensureVisible(commentField);
        await tester.enterText(commentField, 'Прямой осмотр');
        await tester.pump();

        // Первая попытка: падает на удалении журнала, форма остаётся открытой,
        // показывается предупреждение, а осмотр скрыт от фоновой отправки.
        await tester.tap(find.text('Отправить'));
        await tester.pumpAndSettle();
        await tester.tap(find.text(DialogStrings.send).last);
        await tester.pumpAndSettle();
        expect(
          find.text(InspectionComponentStrings.saveFailedRetry),
          findsOneWidget,
        );

        expect(provider.scanBox.length, 1);
        final firstScan = provider.scanBox.values.single;
        expect(provider.isQueueKeyStaged(firstScan.key()), isTrue);
        expect(find.byType(QRResultScreen), findsOneWidget);

        // Повторное нажатие «Отправить» дораскладывает ТОТ ЖЕ пакет без
        // нового eventId и закрывает экран.
        await tester.tap(find.text('Отправить'));
        await tester.pumpAndSettle();

        expect(provider.scanBox.length, 1);
        expect(provider.scanBox.values.single.eventId, firstScan.eventId);
        expect(provider.isQueueKeyStaged(firstScan.key()), isFalse);
        expect(find.text('scanner'), findsOneWidget);
      },
    );
  });
}

class _FailOnceDeleteBox implements Box<String> {
  final Box<String> _inner;
  bool _fail = true;

  _FailOnceDeleteBox(this._inner);

  @override
  Future<void> delete(dynamic key) async {
    if (_fail &&
        key is String &&
        key.startsWith(inspectionSubmissionBundlePrefix)) {
      _fail = false;
      throw const FileSystemException('Simulated Hive delete failure');
    }
    return _inner.delete(key);
  }

  @override
  bool containsKey(dynamic key) => _inner.containsKey(key);

  @override
  String? get(dynamic key, {String? defaultValue}) =>
      _inner.get(key, defaultValue: defaultValue);

  @override
  Iterable<dynamic> get keys => _inner.keys;

  @override
  Future<void> put(dynamic key, String value) => _inner.put(key, value);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:qr_scan_industry/src/model/component_target.dart';
import 'package:qr_scan_industry/src/model/equipment_fault.dart';
import 'package:qr_scan_industry/src/model/periodic_task_models.dart';
import 'package:qr_scan_industry/src/model/ppr.dart';
import 'package:qr_scan_industry/src/model/responsible_user.dart';
import 'package:qr_scan_industry/src/model/task.dart';

Map<String, dynamic> _periodicTaskJson({
  String? node,
  Map<String, dynamic>? target,
}) =>
    {
      'id': 10,
      'uuid': 'pt-1',
      'equipment': {
        'id': 1,
        'uuid': 'eq-1',
        'name': 'Компрессор К-101',
        'type_model': 'К-101',
      },
      'node': node,
      if (target != null) 'target': target,
      'title': 'Проверить давление масла',
      'description': 'Сверить с нормой',
      'periodicity_rule': 'daily',
      'periodicity_rule_display': 'Ежедневно',
      'custom_roles': const [],
      'next_due_at': null,
      'last_run_at': null,
      'is_active': true,
      'created_at': '2026-11-28T10:00:00Z',
      'updated_at': '2026-11-28T10:00:00Z',
      'photos': const [],
    };

Map<String, dynamic> _taskJson({
  Map<String, dynamic>? target,
  Map<String, dynamic>? periodicTask,
}) =>
    {
      'uuid': 'task-1',
      'result_status': 'scheduled',
      'target_type': 'periodic',
      'equipment_uuid': 'eq-1',
      'equipment': {'uuid': 'eq-1', 'name': 'Компрессор К-101'},
      'photos': const [],
      'custom_roles': const [],
      'comment': null,
      'deadline_at': '2026-11-30T10:00:00Z',
      if (target != null) 'target': target,
      'periodic_task': periodicTask,
    };

/// Адаптер `Task` прошлой версии — до поля `targetComponentUuid`: пишет все
/// поля, кроме последнего.
class _LegacyTaskAdapter extends TaskAdapter {
  @override
  void write(BinaryWriter writer, Task obj) {
    writer.write(obj.uuid);
    writer.write(obj.resultStatus);
    writer.write(obj.targetType);
    writer.write(obj.periodicTask);
    writer.write(obj.equipmentUuid);
    writer.write(obj.roles);
    writer.write(obj.responsibleUser);
    writer.write(obj.comment);
    writer.write(obj.equipmentFault);
    writer.write(obj.photos);
    writer.write(obj.sparePartUsage == null
        ? null
        : jsonEncode(obj.sparePartUsage!.toJson()));
    writer.write(obj.access?.encode());
    writer.write(obj.deadlineAt);
    writer.write(obj.equipmentName);
    writer.write(obj.targetPath);
    writer.write(obj.periodicTask?.isMaintenance);
  }
}

void main() {
  group('ComponentTarget', () {
    test('собирает путь компонента через единый разделитель', () {
      final target = ComponentTarget.fromJson({
        'kind': 'node',
        'equipment_uuid': 'eq-1',
        'component_uuid': 'cmp-2',
        'path': ['Система смазки', 'Масляный насос'],
      });

      expect(target, isNotNull);
      expect(target!.isComponent, isTrue);
      expect(target.isWholeEquipment, isFalse);
      expect(target.pathLabel, 'Система смазки › Масляный насос');
    });

    test('различает явный выбор всего оборудования', () {
      final target = ComponentTarget.fromJson({
        'kind': 'equipment',
        'equipment_uuid': 'eq-1',
        'component_uuid': null,
        'path': const [],
      });

      expect(target, isNotNull);
      expect(target!.isComponent, isFalse);
      expect(target.isWholeEquipment, isTrue);
      expect(target.pathLabel, isNull);
    });
  });

  group('activeEquipmentComponents', () {
    test('отсекает неактивные узлы и детей под неактивным блоком', () {
      final items = [
        const EquipmentComponentItem(
          uuid: 'b-active',
          kind: 'block',
          name: 'Двигатель',
          isActive: true,
          path: ['Двигатель'],
        ),
        const EquipmentComponentItem(
          uuid: 'n-ok',
          parentUuid: 'b-active',
          kind: 'node',
          name: 'Подшипник',
          isActive: true,
          path: ['Двигатель', 'Подшипник'],
        ),
        const EquipmentComponentItem(
          uuid: 'b-off',
          kind: 'block',
          name: 'Старый блок',
          isActive: false,
          path: ['Старый блок'],
        ),
        const EquipmentComponentItem(
          uuid: 'n-under-off',
          parentUuid: 'b-off',
          kind: 'node',
          name: 'Дочерний узел',
          isActive: true,
          path: ['Старый блок', 'Дочерний узел'],
        ),
      ];

      final active = activeEquipmentComponents(items);

      expect(active.map((e) => e.uuid), ['b-active', 'n-ok']);
    });
  });

  group('buildEquipmentComponentTree и filterEquipmentComponentTree', () {
    const drive = EquipmentComponentItem(
      uuid: 'b-drive',
      kind: 'block',
      name: 'Привод',
      code: 'DRIVE',
      position: 2,
      isActive: true,
      path: ['Привод'],
    );
    const frame = EquipmentComponentItem(
      uuid: 'b-frame',
      kind: 'block',
      name: 'Рама',
      code: 'FRM-01',
      position: 1,
      isActive: true,
      path: ['Рама'],
    );
    const drum = EquipmentComponentItem(
      uuid: 'n-drum',
      parentUuid: 'b-drive',
      kind: 'node',
      name: 'Натяжной барабан НБ-1',
      code: 'NB-1',
      position: 2,
      isActive: true,
      path: ['Привод', 'Натяжной барабан НБ-1'],
    );
    const roller = EquipmentComponentItem(
      uuid: 'n-roller',
      parentUuid: 'b-drive',
      kind: 'node',
      name: 'Ролик опорный',
      code: 'ROL-1',
      position: 1,
      isActive: true,
      path: ['Привод', 'Ролик опорный'],
    );

    test('строит дерево и сортирует братьев по position', () {
      final tree = buildEquipmentComponentTree([drive, frame, drum, roller]);

      expect(tree.map((n) => n.item.uuid), ['b-frame', 'b-drive']);
      expect(tree[1].children.map((n) => n.item.uuid), ['n-roller', 'n-drum']);
      expect(tree[1].hasDescendant('n-drum'), isTrue);
      expect(tree[1].hasDescendant('b-drive'), isFalse);
      expect(tree[0].hasDescendant('n-drum'), isFalse);
    });

    test('поднимает сироту в корень и защищается от циклов', () {
      const orphan = EquipmentComponentItem(
        uuid: 'n-orphan',
        parentUuid: 'missing-parent',
        kind: 'node',
        name: 'Узел без родителя',
        isActive: true,
      );
      final tree = buildEquipmentComponentTree([orphan]);
      expect(tree.map((n) => n.item.uuid), ['n-orphan']);
    });

    test('фильтрует по наименованию и коду, сохраняя родительский путь', () {
      final tree = buildEquipmentComponentTree([drive, frame, drum, roller]);

      final byCode = filterEquipmentComponentTree(tree, 'nb-1');
      expect(byCode.map((n) => n.item.uuid), ['b-drive']);
      expect(byCode.single.children.map((n) => n.item.uuid), ['n-drum']);

      final byName = filterEquipmentComponentTree(tree, 'ролик');
      expect(byName.map((n) => n.item.uuid), ['b-drive']);
      expect(byName.single.children.map((n) => n.item.uuid), ['n-roller']);

      final none = filterEquipmentComponentTree(tree, 'несуществующий');
      expect(none, isEmpty);
    });
  });

  group('PeriodicTask.fromJson и Task.nodeLabel', () {
    test('приоритет у замороженного снимка осмотра над шаблоном', () {
      final task = Task.fromJson(_taskJson(
        target: {
          'kind': 'node',
          'equipment_uuid': 'eq-1',
          'component_uuid': 'cmp-old',
          'path': ['Система смазки', 'Насос 1'],
        },
        periodicTask: _periodicTaskJson(
          node: '',
          target: {
            'kind': 'node',
            'equipment_uuid': 'eq-1',
            'component_uuid': 'cmp-new',
            'path': ['Система смазки', 'Насос 2'],
          },
        ),
      ));

      expect(task.targetPath, 'Система смазки › Насос 1');
      expect(task.nodeLabel, 'Система смазки › Насос 1');
      expect(task.periodicTask?.node, 'Система смазки › Насос 2');
      // Ключ раскладки — из того же источника, что и подпись.
      expect(task.targetComponentUuid, 'cmp-old');
    });

    test('явный выбор всего оборудования в осмотре скрывает узел', () {
      final task = Task.fromJson(_taskJson(
        target: {
          'kind': 'equipment',
          'equipment_uuid': 'eq-1',
          'component_uuid': null,
          'path': const [],
        },
        periodicTask: _periodicTaskJson(
          node: 'Старый текстовый узел',
          target: {
            'kind': 'node',
            'equipment_uuid': 'eq-1',
            'component_uuid': 'cmp-1',
            'path': ['Блок А', 'Узел 1'],
          },
        ),
      ));

      expect(task.targetPath, '');
      expect(task.nodeLabel, isNull);
      expect(task.targetComponentUuid, '');
    });

    test('без снимка осмотра откатывается к periodic_task.target, затем к node',
        () {
      final fromPeriodicTarget = Task.fromJson(_taskJson(
        periodicTask: _periodicTaskJson(
          node: '',
          target: {
            'kind': 'node',
            'equipment_uuid': 'eq-1',
            'component_uuid': 'cmp-1',
            'path': ['Блок А', 'Узел 1'],
          },
        ),
      ));
      final fromLegacyNode = Task.fromJson(_taskJson(
        periodicTask: _periodicTaskJson(node: 'Старый узел'),
      ));

      expect(fromPeriodicTarget.targetPath, isNull);
      expect(fromPeriodicTarget.nodeLabel, 'Блок А › Узел 1');
      expect(fromPeriodicTarget.targetComponentUuid, 'cmp-1');
      expect(fromLegacyNode.targetPath, isNull);
      expect(fromLegacyNode.nodeLabel, 'Старый узел');
      // Цели нет вовсе — раскладка опирается на подпись.
      expect(fromLegacyNode.targetComponentUuid, isNull);
    });
  });

  group('PprWaitingTask с target', () {
    test('читает путь из periodic_task.target и переживает кэш JSON', () {
      final task = PprWaitingTask.fromPprTask({
        'active_membership': true,
        'waiting_for_equipment': true,
        'equipment_state': 'in_repair',
        'periodic_task': {
          'uuid': 'pt-1',
          'title': 'Смазка',
          'equipment_name': 'Компрессор',
          'node': '',
          'target': {
            'kind': 'node',
            'equipment_uuid': 'eq-1',
            'component_uuid': 'cmp-1',
            'path': ['Блок', 'Подшипник'],
          },
        },
      });

      expect(task, isNotNull);
      expect(task!.targetPath, 'Блок › Подшипник');

      final restored = PprWaitingTask.fromJson(task.toJson());
      expect(restored?.targetPath, 'Блок › Подшипник');
    });
  });

  group('TaskAdapter Hive round-trip', () {
    late Directory dir;

    setUpAll(() async {
      dir = await Directory.systemTemp.createTemp('task_target_hive');
      Hive.init(dir.path);
      Hive.registerAdapter(TaskAdapter());
      Hive.registerAdapter(PeriodicTaskAdapter());
      Hive.registerAdapter(EquipmentAdapter());
      Hive.registerAdapter(CustomRoleAdapter());
      Hive.registerAdapter(PeriodicTaskPhotoAdapter());
      Hive.registerAdapter(ResponsibleUserAdapter());
      Hive.registerAdapter(EquipmentFaultAdapter());
    });

    tearDownAll(() async {
      await Hive.close();
      await dir.delete(recursive: true);
    });

    Future<Task> roundTrip(String boxName, Task task) async {
      final box = await Hive.openBox<Task>(boxName);
      await box.put(task.uuid, task);
      await box.close();
      final reopened = await Hive.openBox<Task>(boxName);
      final stored = reopened.get(task.uuid)!;
      await reopened.close();
      return stored;
    }

    test(
        'сохраняет и восстанавливает путь компонента и явное «всё оборудование»',
        () async {
      final withComponent = Task.fromJson(_taskJson(
        target: {
          'kind': 'node',
          'equipment_uuid': 'eq-1',
          'component_uuid': 'cmp-1',
          'path': ['Система смазки', 'Масляный насос'],
        },
        periodicTask: _periodicTaskJson(node: ''),
      ));
      final wholeEquipment = Task.fromJson(_taskJson(
        target: {
          'kind': 'equipment',
          'equipment_uuid': 'eq-1',
          'component_uuid': null,
          'path': const [],
        },
        periodicTask: _periodicTaskJson(node: 'Не должно показаться'),
      ));

      final storedComponent = await roundTrip('tasks_component', withComponent);
      final storedWhole = await roundTrip('tasks_whole', wholeEquipment);

      expect(storedComponent.equipmentName, 'Компрессор К-101');
      expect(storedComponent.targetPath, 'Система смазки › Масляный насос');
      expect(storedComponent.nodeLabel, 'Система смазки › Масляный насос');

      expect(storedWhole.targetPath, '');
      expect(storedWhole.nodeLabel, isNull);

      expect(storedComponent.targetComponentUuid, 'cmp-1');
      expect(storedWhole.targetComponentUuid, '');
      // Сегменты пути — массивом от сервера, а не разрезанной подписью.
      expect(storedComponent.targetPathSegments,
          ['Система смазки', 'Масляный насос']);
      expect(storedWhole.targetPathSegments, isEmpty);
    });

    test('запись прошлой версии без uuid компонента читается', () async {
      // Пишем запись так, как писала прошлая версия адаптера: без последнего
      // поля. Сырой бокс хранит её как есть, а читаем уже текущим адаптером.
      final task = Task.fromJson(_taskJson(
        target: {
          'kind': 'node',
          'equipment_uuid': 'eq-1',
          'component_uuid': 'cmp-1',
          'path': ['Блок', 'Узел'],
        },
        periodicTask: _periodicTaskJson(node: ''),
      ));
      Hive.registerAdapter(_LegacyTaskAdapter(), override: true);
      final legacyBox = await Hive.openBox<Task>('tasks_legacy');
      await legacyBox.put(task.uuid, task);
      await legacyBox.close();
      Hive.registerAdapter(TaskAdapter(), override: true);

      final reopened = await Hive.openBox<Task>('tasks_legacy');
      final stored = reopened.get(task.uuid)!;
      await reopened.close();

      expect(stored.targetPath, 'Блок › Узел');
      expect(stored.targetComponentUuid, isNull);
      expect(stored.targetPathSegments, isNull);
    });
  });
}

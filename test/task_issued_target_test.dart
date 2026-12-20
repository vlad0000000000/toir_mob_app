import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:qr_scan_industry/src/model/periodic_task_models.dart';
import 'package:qr_scan_industry/src/model/task.dart';

Map<String, dynamic> _equipmentTarget() => {
      'kind': 'equipment',
      'equipment_uuid': 'eq-1',
      'component_uuid': null,
      'path': <String>[],
      'path_codes': <String?>[],
      'path_uuids': <String>[],
    };

Map<String, dynamic> _componentTarget(
  String kind,
  String componentUuid,
  List<String> path, {
  List<String>? uuids,
}) =>
    {
      'kind': kind,
      'equipment_uuid': 'eq-1',
      'component_uuid': componentUuid,
      'path': path,
      if (uuids != null) 'path_uuids': uuids,
    };

Map<String, dynamic> _periodicTaskJson({
  Map<String, dynamic>? target,
  String? node,
}) =>
    {
      'id': 1,
      'uuid': 'pt-1',
      'equipment': {'id': 1, 'uuid': 'eq-1', 'name': 'Компрессор 7'},
      'title': 'Осмотр компрессора',
      'periodicity_rule': 'day',
      'periodicity_rule_display': 'Ежедневно',
      'custom_roles': <dynamic>[],
      'is_active': true,
      if (node != null) 'node': node,
      if (target != null) 'target': target,
    };

Map<String, dynamic> _taskJson({
  Map<String, dynamic>? issuedTarget,
  Map<String, dynamic>? target,
  Map<String, dynamic>? templateTarget,
  String? legacyNode,
  String? equipmentName = 'Компрессор 7',
}) =>
    {
      'uuid': 't-1',
      'result_status': 'scheduled',
      'target_type': 'periodic',
      'equipment_uuid': 'eq-1',
      'photos': <dynamic>[],
      if (equipmentName != null) 'equipment': {'name': equipmentName},
      if (issuedTarget != null) 'issued_target': issuedTarget,
      if (target != null) 'target': target,
      'periodic_task': _periodicTaskJson(
        target: templateTarget,
        node: legacyNode,
      ),
    };

/// Адаптер формата до спецификации 1.1 (пишет поля ровно до
/// `issuedTargetComponentUuid` без `issuedTargetKind`, `issuedTargetPath`,
/// `issuedTargetPathUuids`) — проверяет обратную совместимость чтения кэша.
class _LegacyTaskAdapter extends TypeAdapter<Task> {
  @override
  final int typeId = 4;

  @override
  Task read(BinaryReader reader) => TaskAdapter().read(reader);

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
    final periodic = obj.periodicTask;
    writer.write(
      periodic != null && periodic.maintenanceKnown
          ? periodic.isMaintenance
          : null,
    );
    writer.write(obj.targetComponentUuid);
    writer.write(obj.targetPathSegments);
    writer.write(obj.targetPathCodes);
    writer.write(obj.targetPathUuids);
    writer.write(obj.issuedTargetComponentUuid);
  }
}

void main() {
  group('Task.fromJson — снимок назначения при выдаче (1.1)', () {
    test('сохраняет kind, path и path_uuids из issued_target', () {
      final task = Task.fromJson(_taskJson(
        issuedTarget: _componentTarget(
          'node',
          'n-1',
          ['Блок А', 'Насос'],
          uuids: ['b-1', 'n-1'],
        ),
      ));

      expect(task.issuedTargetKind, 'node');
      expect(task.issuedTargetComponentUuid, 'n-1');
      expect(task.issuedTargetPath, ['Блок А', 'Насос']);
      expect(task.issuedTargetPathUuids, ['b-1', 'n-1']);
      expect(task.isIssuedComponent, isTrue);
      expect(task.isIssuedWholeEquipment, isFalse);
      expect(task.isIssuedTargetUnknown, isFalse);
    });

    test('различает явное назначение на всю машину и отсутствие сведений', () {
      final wholeMachine = Task.fromJson(_taskJson(
        issuedTarget: _equipmentTarget(),
      ));
      expect(wholeMachine.issuedTargetKind, 'equipment');
      expect(wholeMachine.issuedTargetComponentUuid, '');
      expect(wholeMachine.issuedTargetPath, isEmpty);
      expect(wholeMachine.issuedTargetPathUuids, isEmpty);
      expect(wholeMachine.isIssuedWholeEquipment, isTrue);
      expect(wholeMachine.isIssuedTargetUnknown, isFalse);
      expect(wholeMachine.isIssuedComponent, isFalse);

      // Даже если у актуального шаблона `periodic_task.target` указан блок,
      // отсутствие `issued_target` и `target` в экземпляре = неизвестная привязка.
      final unknown = Task.fromJson(_taskJson(
        templateTarget: _componentTarget(
          'block',
          'b-9',
          ['Блок Б'],
          uuids: ['b-9'],
        ),
      ));
      expect(unknown.issuedTargetKind, isNull);
      expect(unknown.issuedTargetComponentUuid, isNull);
      expect(unknown.issuedTargetPath, isNull);
      expect(unknown.issuedTargetPathUuids, isNull);
      expect(unknown.isIssuedTargetUnknown, isTrue);
      expect(unknown.isIssuedWholeEquipment, isFalse);
      expect(unknown.isIssuedComponent, isFalse);
    });

    test(
      'изменение шаблона periodic_task.target и позднее уточнение target не меняют issued_target',
      () {
        final task = Task.fromJson(_taskJson(
          issuedTarget: _componentTarget(
            'block',
            'b-1',
            ['Блок А'],
            uuids: ['b-1'],
          ),
          // Позднее уточнение результата до узла (например, при доработке).
          target: _componentTarget(
            'node',
            'n-1',
            ['Блок А', 'Насос'],
            uuids: ['b-1', 'n-1'],
          ),
          // Актуальный шаблон успели перенести в другой блок.
          templateTarget: _componentTarget(
            'block',
            'b-2',
            ['Блок Б'],
            uuids: ['b-2'],
          ),
        ));

        expect(task.issuedTargetKind, 'block');
        expect(task.issuedTargetComponentUuid, 'b-1');
        expect(task.issuedTargetPath, ['Блок А']);
        expect(task.issuedTargetPathUuids, ['b-1']);
        // При этом текущая цель результата сохраняется для логики доработки.
        expect(task.targetComponentUuid, 'n-1');
      },
    );

    test('при отсутствии issued_target берёт target конкретной выданной задачи', () {
      final task = Task.fromJson(_taskJson(
        target: _componentTarget(
          'node',
          'n-1',
          ['Блок А', 'Насос'],
          uuids: ['b-1', 'n-1'],
        ),
        templateTarget: _componentTarget(
          'block',
          'b-2',
          ['Блок Б'],
          uuids: ['b-2'],
        ),
      ));

      expect(task.issuedTargetKind, 'node');
      expect(task.issuedTargetComponentUuid, 'n-1');
      expect(task.issuedTargetPath, ['Блок А', 'Насос']);
      expect(task.issuedTargetPathUuids, ['b-1', 'n-1']);
    });

    test('старый снимок без path_uuids сохраняет uuid, kind и path', () {
      final task = Task.fromJson(_taskJson(
        issuedTarget: _componentTarget('node', 'n-1', ['Блок А', 'Насос']),
      ));

      expect(task.issuedTargetKind, 'node');
      expect(task.issuedTargetComponentUuid, 'n-1');
      expect(task.issuedTargetPath, ['Блок А', 'Насос']);
      expect(task.issuedTargetPathUuids, isNull);
    });
  });

  group('Task.issuedTargetLabel — форматирование подписи пути', () {
    test('компонент с названием машины, без машины и с equipmentName', () {
      final task = Task.fromJson(_taskJson(
        issuedTarget: _componentTarget(
          'node',
          'n-1',
          ['Блок А', 'Насос'],
          uuids: ['b-1', 'n-1'],
        ),
        equipmentName: 'Компрессор 7',
      ));

      expect(
        task.issuedTargetLabel(machineName: 'Компрессор 7'),
        'Компрессор 7 › Блок А › Насос',
      );
      expect(
        task.issuedTargetLabel(),
        'Компрессор 7 › Блок А › Насос',
      );

      final withoutMachineName = Task.fromJson(_taskJson(
        issuedTarget: _componentTarget(
          'block',
          'b-1',
          ['Блок А'],
          uuids: ['b-1'],
        ),
        equipmentName: null,
      ));
      expect(withoutMachineName.issuedTargetLabel(), 'Блок А');
    });

    test('явное назначение на всю машину → «Всё оборудование»', () {
      final task = Task.fromJson(_taskJson(
        issuedTarget: _equipmentTarget(),
      ));
      expect(
        task.issuedTargetLabel(machineName: 'Компрессор 7'),
        'Всё оборудование',
      );
    });

    test('при неизвестной привязке показывает исторический node как есть', () {
      final withNode = Task.fromJson(_taskJson(legacyNode: 'Редуктор №2'));
      expect(
        withNode.issuedTargetLabel(machineName: 'Компрессор 7'),
        'Редуктор №2',
      );

      final withoutNode = Task.fromJson(_taskJson());
      expect(
        withoutNode.issuedTargetLabel(machineName: 'Компрессор 7'),
        isNull,
      );
    });

    test(
      'кэш прошлой версии не подменяет issuedTargetPath уточнённым target при доработке',
      () {
        final legacyRework = Task(
          uuid: 't-rework',
          resultStatus: 'closed',
          targetType: 'periodic',
          periodicTask: null,
          equipmentUuid: 'eq-1',
          roles: const [],
          comment: null,
          targetComponentUuid: 'n-refined',
          targetPathSegments: const ['Блок А', 'Насос'],
          issuedTargetComponentUuid: 'b-1',
          issuedTargetKind: null,
          issuedTargetPath: null,
          issuedTargetPathUuids: null,
        );
        expect(legacyRework.effectiveIssuedTargetPath, isNull);
        expect(legacyRework.issuedTargetLabel(machineName: 'Компрессор 7'), isNull);
      },
    );
  });

  group('TaskAdapter — Hive round-trip и обратная совместимость', () {
    late Directory dir;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('task_issued_target_');
      Hive.init(dir.path);
      Hive.registerAdapter(PeriodicTaskAdapter(), override: true);
      Hive.registerAdapter(EquipmentAdapter(), override: true);
      Hive.registerAdapter(CustomRoleAdapter(), override: true);
      Hive.registerAdapter(PeriodicTaskPhotoAdapter(), override: true);
    });

    tearDown(() async {
      await Hive.close();
      await dir.delete(recursive: true);
    });

    test('сохраняет и восстанавливает issuedTargetKind, Path и PathUuids', () async {
      Hive.registerAdapter(TaskAdapter(), override: true);
      final box = await Hive.openBox<Task>('tasks_new');
      final original = Task.fromJson(_taskJson(
        issuedTarget: _componentTarget(
          'node',
          'n-1',
          ['Блок А', 'Насос'],
          uuids: ['b-1', 'n-1'],
        ),
      ));
      await box.put('t-1', original);
      await box.put(
        't-eq',
        Task.fromJson(_taskJson(issuedTarget: _equipmentTarget())),
      );
      await box.close();

      final reopened = await Hive.openBox<Task>('tasks_new');
      final restored = reopened.get('t-1')!;
      expect(restored.issuedTargetKind, 'node');
      expect(restored.issuedTargetComponentUuid, 'n-1');
      expect(restored.issuedTargetPath, ['Блок А', 'Насос']);
      expect(restored.issuedTargetPathUuids, ['b-1', 'n-1']);

      final restoredEq = reopened.get('t-eq')!;
      expect(restoredEq.issuedTargetKind, 'equipment');
      expect(restoredEq.issuedTargetComponentUuid, '');
      expect(restoredEq.issuedTargetPath, isEmpty);
      expect(restoredEq.issuedTargetPathUuids, isEmpty);
      expect(restoredEq.isIssuedWholeEquipment, isTrue);
    });

    test('старые записи Hive без новых полей читаются без падений', () async {
      Hive.registerAdapter(_LegacyTaskAdapter(), override: true);
      final legacyBox = await Hive.openBox<Task>('tasks_legacy');
      await legacyBox.put(
        't-old',
        Task(
          uuid: 't-old',
          resultStatus: 'scheduled',
          targetType: 'periodic',
          periodicTask: null,
          equipmentUuid: 'eq-1',
          roles: const [],
          comment: null,
          equipmentName: 'Компрессор 7',
          targetPath: 'Блок А › Насос',
          targetComponentUuid: 'n-1',
          targetPathSegments: const ['Блок А', 'Насос'],
          targetPathUuids: const ['b-1', 'n-1'],
          issuedTargetComponentUuid: 'n-1',
        ),
      );
      await legacyBox.close();

      // Переключаемся на новый адаптер и читаем ту же базу.
      Hive.registerAdapter(TaskAdapter(), override: true);
      final reopened = await Hive.openBox<Task>('tasks_legacy');
      final restored = reopened.get('t-old')!;
      expect(restored.uuid, 't-old');
      expect(restored.issuedTargetComponentUuid, 'n-1');
      expect(restored.issuedTargetKind, isNull);
      expect(restored.issuedTargetPath, isNull);
      expect(restored.issuedTargetPathUuids, isNull);
      // Для совпадающего компонента подпись восстанавливается без падений.
      expect(
        restored.issuedTargetLabel(machineName: 'Компрессор 7'),
        'Компрессор 7 › Блок А › Насос',
      );
    });
  });
}

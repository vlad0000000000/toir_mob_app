import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:qr_scan_industry/src/model/component_target.dart';
import 'package:qr_scan_industry/src/model/task.dart';
import 'package:qr_scan_industry/src/tasks/task_layout.dart';

/// Uuid каждого уровня пути цели (`target.path_uuids`, бэкенд `c5d685d`):
/// по ним дерево задач различает одноимённые блоки — главная находка
/// внешних ревью мобилки 01.12.2026.
Map<String, dynamic> _target(
  String componentUuid,
  List<String> path, {
  List<String>? uuids,
}) =>
    {
      'kind': path.length == 1 ? 'block' : 'node',
      'equipment_uuid': 'eq-1',
      'component_uuid': componentUuid,
      'path': path,
      if (uuids != null) 'path_uuids': uuids,
    };

Map<String, dynamic> _periodic(Map<String, dynamic>? target) => {
      'id': 1,
      'uuid': 'pt-1',
      'equipment': {'id': 1, 'uuid': 'eq-1', 'name': 'Станок'},
      'title': 'Осмотр',
      'periodicity_rule': 'day',
      'periodicity_rule_display': 'Ежедневно',
      'custom_roles': <dynamic>[],
      'is_active': true,
      if (target != null) 'target': target,
    };

Task _task(
  String uuid,
  List<String> segments,
  String componentUuid, {
  List<String>? chain,
}) =>
    Task(
      uuid: uuid,
      resultStatus: 'scheduled',
      targetType: 'Ежедневно',
      periodicTask: null,
      equipmentUuid: 'eq-1',
      roles: const [],
      comment: null,
      targetPath: segments.join(kComponentPathSeparator),
      targetComponentUuid: componentUuid,
      targetPathSegments: segments,
      targetPathUuids: chain,
    );

TaskLayout _layout(List<Task> tasks) => buildTaskLayout(
      tasks,
      groupNameOf: (task) => task.targetType,
      compareGroups: (a, b) => a.compareTo(b),
      compareTasks: (a, b) => a.uuid.compareTo(b.uuid),
    );

/// Задачи под веткой дерева — для проверки, где какая оказалась.
List<String> _tasksUnder(ComponentSection section) => [
      for (final checklist in section.allChecklists)
        for (final task in checklist.tasks) task.uuid,
    ]..sort();

void main() {
  group('ComponentTarget.path_uuids', () {
    test('разбирается вровень с path', () {
      final target = ComponentTarget.fromJson(
        _target('n-1', ['Привод', 'Узел 1'], uuids: ['b-1', 'n-1']),
      )!;
      expect(target.pathUuids, ['b-1', 'n-1']);
    });

    test('нет, не той длины или не про этот компонент — пусто', () {
      expect(
        ComponentTarget.fromJson(_target('n-1', ['Привод', 'Узел 1']))!
            .pathUuids,
        isEmpty,
      );
      expect(
        ComponentTarget.fromJson(
          _target('n-1', ['Привод', 'Узел 1'], uuids: ['n-1']),
        )!
            .pathUuids,
        isEmpty,
      );
      expect(
        ComponentTarget.fromJson(
          _target('n-1', ['Привод', 'Узел 1'], uuids: ['b-1', 'n-2']),
        )!
            .pathUuids,
        isEmpty,
      );
      expect(
        ComponentTarget.fromJson(
          _target('n-1', ['Привод', 'Узел 1'], uuids: ['b-1', '']),
        )!
            .pathUuids,
        isEmpty,
      );
    });
  });

  group('Task.targetPathUuids', () {
    Map<String, dynamic> json({
      Map<String, dynamic>? target,
      Map<String, dynamic>? template,
    }) =>
        {
          'uuid': 't-1',
          'result_status': 'scheduled',
          'target_type': 'periodic',
          'equipment_uuid': 'eq-1',
          'photos': <dynamic>[],
          if (target != null) 'target': target,
          'periodic_task': _periodic(template),
        };

    test('из снимка экземпляра', () {
      final task = Task.fromJson(json(
        target: _target('n-1', ['Привод', 'Узел 1'], uuids: ['b-1', 'n-1']),
      ));
      expect(task.targetPathUuids, ['b-1', 'n-1']);
    });

    test(
      'у снимка до c5d685d — из шаблона, если он про тот же компонент и путь',
      () {
        final task = Task.fromJson(json(
          target: _target('n-1', ['Привод', 'Узел 1']),
          template: _target('n-1', ['Привод', 'Узел 1'], uuids: ['b-1', 'n-1']),
        ));
        expect(task.targetPathUuids, ['b-1', 'n-1']);
      },
    );

    test('шаблон про другой компонент или путь — цепочки нет', () {
      final moved = Task.fromJson(json(
        target: _target('n-1', ['Привод', 'Узел 1']),
        template: _target('n-9', ['Рама', 'Узел 9'], uuids: ['b-9', 'n-9']),
      ));
      expect(moved.targetPathUuids, isNull);
      final renamed = Task.fromJson(json(
        target: _target('n-1', ['Привод', 'Узел 1']),
        template:
            _target('n-1', ['Привод', 'Узел один'], uuids: ['b-1', 'n-1']),
      ));
      expect(renamed.targetPathUuids, isNull);
    });

    group('в Hive', () {
      late Directory dir;

      setUp(() async {
        dir = await Directory.systemTemp.createTemp('task_path_uuids');
        Hive.init(dir.path);
        Hive.registerAdapter(TaskAdapter(), override: true);
      });

      tearDown(() async {
        await Hive.close();
        await dir.delete(recursive: true);
      });

      test('TaskAdapter сохраняет и восстанавливает цепочку', () async {
        final box = await Hive.openBox<Task>('tasks');
        await box.put(
          't-1',
          _task('t-1', ['Привод', 'Узел 1'], 'n-1', chain: ['b-1', 'n-1']),
        );
        await box.close();
        final reopened = await Hive.openBox<Task>('tasks');
        expect(reopened.get('t-1')?.targetPathUuids, ['b-1', 'n-1']);
      });
    });
  });

  group('buildTaskLayout по uuid предков', () {
    test(
      'два блока «Привод» с задачами только на узлах — две ветки',
      () {
        final layout = _layout([
          _task('t-1', ['Привод', 'Узел 1'], 'n-1', chain: ['b-1', 'n-1']),
          _task('t-2', ['Привод', 'Узел 2'], 'n-2', chain: ['b-2', 'n-2']),
        ]);
        expect(layout.components, hasLength(2));
        expect(layout.components.map((c) => c.label), ['Привод', 'Привод']);
        expect(
          layout.components.map(_tasksUnder).toList(),
          unorderedEquals([
            ['t-1'],
            ['t-2'],
          ]),
        );
      },
    );

    test('один блок с двумя узлами — одна ветка', () {
      final layout = _layout([
        _task('t-1', ['Привод', 'Узел 1'], 'n-1', chain: ['b-1', 'n-1']),
        _task('t-2', ['Привод', 'Узел 2'], 'n-2', chain: ['b-1', 'n-2']),
      ]);
      expect(layout.components, hasLength(1));
      expect(layout.components.single.children, hasLength(2));
    });

    test(
      'задача без цепочки встаёт к единственному блоку с этим именем',
      () {
        final layout = _layout([
          _task('t-1', ['Привод', 'Узел 1'], 'n-1', chain: ['b-1', 'n-1']),
          _task('t-old', ['Привод', 'Узел 2'], 'n-2'),
        ]);
        expect(layout.components, hasLength(1));
        expect(_tasksUnder(layout.components.single), ['t-1', 't-old']);
      },
    );

    test(
      'задача без цепочки при двух блоках с этим именем — отдельной секцией '
      'с полным путём',
      () {
        final layout = _layout([
          _task('t-1', ['Привод', 'Узел 1'], 'n-1', chain: ['b-1', 'n-1']),
          _task('t-2', ['Привод', 'Узел 2'], 'n-2', chain: ['b-2', 'n-2']),
          _task('t-old', ['Привод', 'Узел 3'], 'n-3'),
        ]);
        expect(layout.components, hasLength(3));
        final full =
            layout.components.singleWhere((c) => c.label == 'Привод › Узел 3');
        expect(_tasksUnder(full), ['t-old']);
      },
    );

    test('задача на сам блок и задачи на его узлы — одна ветка', () {
      final layout = _layout([
        _task('t-block', ['Привод'], 'b-1', chain: ['b-1']),
        _task('t-node', ['Привод', 'Узел 1'], 'n-1'),
      ]);
      expect(layout.components, hasLength(1));
      expect(
        _tasksUnder(layout.components.single),
        ['t-block', 't-node'],
      );
    });

    test(
      'одноуровневая старая задача без uuid при двух одноимённых блоках — '
      'изолированная секция, не смешивается с блоками по uuid',
      () {
        final layout = _layout([
          _task('t-1', ['Привод', 'Узел 1'], 'n-1', chain: ['b-1', 'n-1']),
          _task('t-2', ['Привод', 'Узел 2'], 'n-2', chain: ['b-2', 'n-2']),
          Task(
            uuid: 't-legacy',
            comment: null,
            resultStatus: 'scheduled',
            targetType: 'periodic',
            periodicTask: null,
            equipmentUuid: 'eq-1',
            photos: const [],
            roles: const [],
            targetPath: 'Привод',
            targetPathSegments: const ['Привод'],
          ),
        ]);
        expect(layout.components, hasLength(3));
        expect(
          layout.components.map((c) => c.key).toSet(),
          hasLength(3),
        );
        expect(
          layout.components.where((c) => c.key.contains('#full#')),
          hasLength(1),
        );
      },
    );
  });
}

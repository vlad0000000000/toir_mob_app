import 'package:flutter_test/flutter_test.dart';
import 'package:qr_scan_industry/src/model/task.dart';
import 'package:qr_scan_industry/src/tasks/task_layout.dart';

/// Задача с нужной целью. [group] кладём в `targetType` — тест читает
/// группу оттуда, чтобы не собирать шаблон периодической задачи.
Task _task(
  String uuid, {
  required String group,
  String? componentUuid,
  String? path,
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
    );

const _rework = 'На доработку';
const _daily = 'Ежедневно';
const _weekly = 'Еженедельно';

TaskLayout _layout(List<Task> tasks) => buildTaskLayout(
      tasks,
      groupNameOf: (task) => task.targetType,
      isCrossComponent: (group) => group == _rework,
      compareGroups: (a, b) {
        const order = [_rework, _daily, _weekly];
        return order.indexOf(a).compareTo(order.indexOf(b));
      },
      compareTasks: (a, b) => a.uuid.compareTo(b.uuid),
    );

void main() {
  group('taskComponentOf', () {
    test('uuid компонента — секция этого компонента', () {
      final key = taskComponentOf(
        _task('t', group: _daily, componentUuid: 'cmp-1', path: 'Блок › Узел'),
      );
      expect(key?.key, 'cmp-1');
      expect(key?.label, 'Блок › Узел');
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

      expect(taskComponentOf(_task('t', group: _daily)), isNull);
    });
  });

  group('buildTaskLayout', () {
    test(
      'всё оборудование сверху по периодичности, компоненты — секциями',
      () {
        final layout = _layout([
          _task('w-weekly', group: _weekly, componentUuid: ''),
          _task('w-daily', group: _daily, componentUuid: ''),
          _task('pump-daily',
              group: _daily, componentUuid: 'cmp-pump', path: 'Смазка › Насос'),
          _task('pump-weekly',
              group: _weekly,
              componentUuid: 'cmp-pump',
              path: 'Смазка › Насос'),
          _task('drive',
              group: _daily, componentUuid: 'cmp-drive', path: 'Привод'),
        ]);

        expect(layout.top.map((c) => c.period), [_daily, _weekly]);
        expect(layout.top.first.tasks.map((t) => t.uuid), ['w-daily']);

        // Секции — по пути, внутри — группы периодичности по порядку.
        expect(layout.components.map((s) => s.label),
            ['Привод', 'Смазка › Насос']);
        final pump = layout.components.last;
        expect(pump.key, 'cmp-pump');
        expect(pump.checklists.map((c) => c.period), [_daily, _weekly]);
        expect(pump.taskCount, 2);

        expect(layout.allChecklists.length, 5);
      },
    );

    test('сквозная группа остаётся наверху целиком, с любым компонентом', () {
      final layout = _layout([
        _task('rework-pump',
            group: _rework, componentUuid: 'cmp-pump', path: 'Насос'),
        _task('rework-whole', group: _rework, componentUuid: ''),
        _task('pump', group: _daily, componentUuid: 'cmp-pump', path: 'Насос'),
      ]);

      expect(layout.top.map((c) => c.period), [_rework]);
      expect(layout.top.single.tasks.map((t) => t.uuid),
          ['rework-pump', 'rework-whole']);
      expect(
          layout.components.single.checklists.single.tasks.single.uuid, 'pump');
    });

    test('задача без группы не показывается', () {
      final layout = _layout([
        _task('hidden', group: '', componentUuid: 'cmp-1', path: 'Узел'),
      ]);
      expect(layout.top, isEmpty);
      expect(layout.components, isEmpty);
    });

    test('без задач на компоненты раскладка — как раньше, только верх', () {
      final layout = _layout([
        _task('a', group: _daily, componentUuid: ''),
        _task('b', group: _weekly),
      ]);
      expect(layout.top.map((c) => c.period), [_daily, _weekly]);
      expect(layout.components, isEmpty);
    });
  });
}

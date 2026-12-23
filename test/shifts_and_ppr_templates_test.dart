import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/src/data/inspection_submission_journal.dart';
import 'package:qr_scan_industry/src/http/api.dart';
import 'package:qr_scan_industry/src/model/access_profile.dart';
import 'package:qr_scan_industry/src/model/equipment_fault.dart';
import 'package:qr_scan_industry/src/model/inventory_record.dart';
import 'package:qr_scan_industry/src/model/periodic_task_models.dart';
import 'package:qr_scan_industry/src/model/periodic_task_request.dart';
import 'package:qr_scan_industry/src/model/periodicity_rule.dart';
import 'package:qr_scan_industry/src/model/ppr.dart';
import 'package:qr_scan_industry/src/model/responsible_user.dart';
import 'package:qr_scan_industry/src/model/task.dart';
import 'package:qr_scan_industry/src/model/user.dart';
import 'package:qr_scan_industry/src/tasks/task_components.dart';
import 'package:qr_scan_industry/src/tasks/task_deadline.dart';
import 'package:qr_scan_industry/src/utils/company_time.dart';

import 'support/test_data_provider.dart';

Map<String, dynamic> _taskJson({
  required String uuid,
  required String periodicTaskUuid,
  String title = 'Осмотр узла',
  String resultStatus = 'scheduled',
  String periodicityRule = 'custom',
  String? periodicityRuleDisplay = 'Каждые 3 дн.',
  String taskKind = 'periodic',
  int? intervalValue = 3,
  String? intervalUnit = 'days',
  String? scheduleAnchorAt = '2026-12-14T05:00:00Z',
  String? nextDueAt = '2026-12-17T05:00:00Z',
  String? deadlineAt = '2026-12-14T17:00:00Z',
  bool isMaintenance = false,
  Map<String, dynamic>? target,
  Map<String, dynamic>? issuedTarget,
  Map<String, dynamic>? review,
  String? inspectorUuid,
  List<String> allowedActions = const ['execute'],
}) =>
    {
      'uuid': uuid,
      'result_status': resultStatus,
      'target_type': 'periodic',
      'equipment_uuid': 'eq-1',
      'equipment': {'name': 'Станок С-1'},
      'comment': null,
      'photos': const <dynamic>[],
      'custom_roles': const <dynamic>[],
      'deadline_at': deadlineAt,
      if (target != null) 'target': target,
      if (issuedTarget != null) 'issued_target': issuedTarget,
      if (review != null) 'review': review,
      if (inspectorUuid != null) 'inspector': {'uuid': inspectorUuid},
      'direction_scope': 'single',
      'directions': const [
        {'id': 10, 'uuid': 'dir-1', 'name': 'Механика'},
      ],
      'allowed_actions': allowedActions,
      'periodic_task': {
        'id': uuid.hashCode.abs() % 100000 + 1,
        'uuid': periodicTaskUuid,
        'equipment': {
          'id': 1,
          'uuid': 'eq-1',
          'name': 'Станок С-1',
          'type_model': 'С-1',
        },
        'node': null,
        if (target != null) 'target': target,
        'title': title,
        'description': null,
        'periodicity_rule': periodicityRule,
        if (periodicityRuleDisplay != null)
          'periodicity_rule_display': periodicityRuleDisplay,
        'task_kind': taskKind,
        'interval_value': intervalValue,
        'interval_unit': intervalUnit,
        'schedule_anchor_at': scheduleAnchorAt,
        'custom_roles': const <dynamic>[],
        'next_due_at': nextDueAt,
        'last_run_at': '2026-12-14T05:00:00Z',
        'is_active': true,
        'created_at': '2026-12-01T08:00:00Z',
        'updated_at': '2026-12-14T05:00:00Z',
        'photos': const <dynamic>[],
        'is_maintenance': isMaintenance,
      },
    };

/// Адаптер формата до `d14b079` (21 поле: заканчивается `issuedTargetComponentUuid`,
/// без `issuedTargetKind..PathUuids` и без `scheduleMeta`).
class _LegacyPreD14b079TaskAdapter extends TypeAdapter<Task> {
  @override
  final int typeId = 4;

  @override
  Task read(BinaryReader reader) => throw UnimplementedError();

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

/// Адаптер формата `d14b079` (24 поля: с `issuedTargetKind`, `issuedTargetPath`,
/// `issuedTargetPathUuids`, но без trailing `scheduleMeta`).
class _LegacyD14b079TaskAdapter extends TypeAdapter<Task> {
  @override
  final int typeId = 4;

  @override
  Task read(BinaryReader reader) => throw UnimplementedError();

  @override
  void write(BinaryWriter writer, Task obj) {
    _LegacyPreD14b079TaskAdapter().write(writer, obj);
    writer.write(obj.issuedTargetKind);
    writer.write(obj.issuedTargetPath);
    writer.write(obj.issuedTargetPathUuids);
  }
}

void _registerAdapters({TypeAdapter<Task>? taskAdapter}) {
  Hive.registerAdapter(taskAdapter ?? TaskAdapter(), override: true);
  Hive.registerAdapter(PeriodicTaskAdapter(), override: true);
  Hive.registerAdapter(EquipmentAdapter(), override: true);
  Hive.registerAdapter(CustomRoleAdapter(), override: true);
  Hive.registerAdapter(PeriodicTaskPhotoAdapter(), override: true);
  Hive.registerAdapter(ResponsibleUserAdapter(), override: true);
  Hive.registerAdapter(EquipmentFaultAdapter(), override: true);
  Hive.registerAdapter(InventoryAdapter(), override: true);
  Hive.registerAdapter(UserAdapter(), override: true);
  Hive.registerAdapter(PeriodicityRuleAdapter(), override: true);
}

void main() {
  group('PeriodicTask.fromJson и форматирование периодичности (feat/shifts)',
      () {
    test('разбирает все 5 единиц произвольного интервала без server display',
        () {
      const cases = [
        (2, 'hours', 'Каждые 2 ч'),
        (3, 'days', 'Каждые 3 дн.'),
        (2, 'weeks', 'Каждые 2 нед.'),
        (4, 'months', 'Каждые 4 мес.'),
        (1, 'years', 'Каждые 1 г.'),
      ];
      for (final (value, unit, expected) in cases) {
        final task = Task.fromJson(_taskJson(
          uuid: 'insp-$unit',
          periodicTaskUuid: 'pt-$unit',
          periodicityRule: 'custom',
          periodicityRuleDisplay: null,
          intervalValue: value,
          intervalUnit: unit,
        ));
        final pt = task.periodicTask!;
        expect(pt.periodicityRule, 'custom');
        expect(pt.intervalValue, value);
        expect(pt.intervalUnit, unit);
        expect(pt.taskKind, 'periodic');
        expect(pt.isPprTemplate, isFalse);
        expect(pt.scheduleAnchorAt, DateTime.utc(2026, 12, 14, 5));
        expect(pt.periodicityRuleDisplay, expected);
        expect(pt.resolvedPeriodicityDisplay, expected);
      }
    });

    test('безопасно обрабатывает null, пустой и сырой custom в display', () {
      expect(
        formatPeriodicityDisplay(
          periodicityRule: 'custom',
          periodicityRuleDisplay: 'custom',
          intervalValue: 5,
          intervalUnit: 'days',
        ),
        'Каждые 5 дн.',
      );
      expect(
        formatPeriodicityDisplay(
          periodicityRule: 'custom',
          periodicityRuleDisplay: 'custom',
        ),
        'По интервалу',
      );
      expect(
        formatPeriodicityDisplay(
          periodicityRule: 'custom',
          periodicityRuleDisplay: null,
        ),
        'По интервалу',
      );
      expect(
        formatPeriodicityDisplay(
          periodicityRule: 'once',
          periodicityRuleDisplay: null,
          taskKind: 'ppr',
        ),
        'Для ППР',
      );
      expect(
        formatPeriodicityDisplay(
          periodicityRule: 'once',
          periodicityRuleDisplay: 'Однократно',
          taskKind: 'ppr',
        ),
        'Для ППР',
      );
      expect(
        formatPeriodicityDisplay(
          periodicityRule: 'once',
          periodicityRuleDisplay: 'once',
          taskKind: 'ppr',
        ),
        'Для ППР',
      );
      expect(
        formatPeriodicityDisplay(
          periodicityRule: 'custom',
          periodicityRuleDisplay: 'Каждые 3 дн.',
          intervalValue: 99,
          intervalUnit: 'years',
        ),
        'Каждые 3 дн.',
      );
    });

    test('разбирает ППР-шаблон (task_kind == ppr) и null custom_roles', () {
      final raw = _taskJson(
        uuid: 'insp-ppr-tpl',
        periodicTaskUuid: 'pt-ppr-tpl',
        periodicityRule: 'once',
        periodicityRuleDisplay: null,
        taskKind: 'ppr',
        intervalValue: null,
        intervalUnit: null,
      );
      (raw['periodic_task'] as Map<String, dynamic>)['custom_roles'] = null;

      final task = Task.fromJson(raw);
      final pt = task.periodicTask!;
      expect(pt.isPprTemplate, isTrue);
      expect(pt.taskKind, 'ppr');
      expect(pt.customRoles, isEmpty);
      expect(pt.periodicityRuleDisplay, 'Для ППР');
      expect(pt.resolvedPeriodicityDisplay, 'Для ППР');
    });

    test('withMaintenance и withScheduleMeta не затирают поля друг друга', () {
      final base = Task.fromJson(_taskJson(
        uuid: 'insp-combo',
        periodicTaskUuid: 'pt-combo',
        periodicityRule: 'custom',
        periodicityRuleDisplay: 'custom',
        intervalValue: null,
        intervalUnit: null,
        scheduleAnchorAt: null,
        isMaintenance: false,
      )).periodicTask!;

      final anchor = DateTime.utc(2026, 12, 20, 6);
      final order1 = base.withMaintenance(true).withScheduleMeta(
            taskKind: 'periodic',
            intervalValue: 4,
            intervalUnit: 'hours',
            scheduleAnchorAt: anchor,
          );
      final order2 = base
          .withScheduleMeta(
            taskKind: 'periodic',
            intervalValue: 4,
            intervalUnit: 'hours',
            scheduleAnchorAt: anchor,
          )
          .withMaintenance(true);

      for (final pt in [order1, order2]) {
        expect(pt.isMaintenance, isTrue);
        expect(pt.maintenanceKnown, isTrue);
        expect(pt.taskKind, 'periodic');
        expect(pt.intervalValue, 4);
        expect(pt.intervalUnit, 'hours');
        expect(pt.scheduleAnchorAt, anchor);
        expect(pt.resolvedPeriodicityDisplay, 'Каждые 4 ч');
      }
    });
  });

  group('TaskAdapter — Hive round-trip и совместимость с кэшем прошлых версий',
      () {
    test(
        'сохраняет и восстанавливает scheduleMeta вместе с issued_target и '
        'isMaintenance', () async {
      final dir = await Directory.systemTemp.createTemp('hive_shifts_rt_');
      try {
        Hive.init(dir.path);
        _registerAdapters();

        const nodeTarget = {
          'kind': 'node',
          'equipment_uuid': 'eq-1',
          'component_uuid': 'comp-node-1',
          'path': ['Система смазки', 'Насос'],
          'path_uuids': ['comp-block-1', 'comp-node-1'],
        };
        final customTask = Task.fromJson(_taskJson(
          uuid: 'insp-rt-custom',
          periodicTaskUuid: 'pt-rt-custom',
          periodicityRule: 'custom',
          periodicityRuleDisplay: 'Каждые 6 ч',
          intervalValue: 6,
          intervalUnit: 'hours',
          scheduleAnchorAt: '2026-12-14T05:00:00Z',
          isMaintenance: true,
          target: nodeTarget,
          issuedTarget: nodeTarget,
        ));
        final pprTask = Task.fromJson(_taskJson(
          uuid: 'insp-rt-ppr',
          periodicTaskUuid: 'pt-rt-ppr',
          periodicityRule: 'once',
          periodicityRuleDisplay: 'Для ППР',
          taskKind: 'ppr',
          intervalValue: null,
          intervalUnit: null,
          scheduleAnchorAt: null,
          target: nodeTarget,
          issuedTarget: nodeTarget,
        ));

        final box = await Hive.openBox<Task>('tasks_rt');
        await box.put(customTask.uuid, customTask);
        await box.put(pprTask.uuid, pprTask);
        await box.close();

        final reopened = await Hive.openBox<Task>('tasks_rt');
        final restoredCustom = reopened.get('insp-rt-custom')!;
        expect(restoredCustom.issuedTargetKind, 'node');
        expect(restoredCustom.issuedTargetPath, ['Система смазки', 'Насос']);
        expect(
          restoredCustom.issuedTargetPathUuids,
          ['comp-block-1', 'comp-node-1'],
        );
        expect(restoredCustom.periodicTask!.isMaintenance, isTrue);
        expect(restoredCustom.periodicTask!.maintenanceKnown, isTrue);
        expect(restoredCustom.periodicTask!.taskKind, 'periodic');
        expect(restoredCustom.periodicTask!.intervalValue, 6);
        expect(restoredCustom.periodicTask!.intervalUnit, 'hours');
        expect(
          restoredCustom.periodicTask!.scheduleAnchorAt,
          DateTime.utc(2026, 12, 14, 5),
        );
        expect(
          restoredCustom.periodicTask!.resolvedPeriodicityDisplay,
          'Каждые 6 ч',
        );

        final restoredPpr = reopened.get('insp-rt-ppr')!;
        expect(restoredPpr.issuedTargetKind, 'node');
        expect(restoredPpr.periodicTask!.isPprTemplate, isTrue);
        expect(restoredPpr.periodicTask!.resolvedPeriodicityDisplay, 'Для ППР');
        await reopened.close();
      } finally {
        await Hive.close();
        await dir.delete(recursive: true);
      }
    });

    test(
        'читает старые записи Hive до d14b079 (21 поле) и формата d14b079 '
        '(24 поля с issued_target, но без scheduleMeta)', () async {
      final dir = await Directory.systemTemp.createTemp('hive_shifts_legacy_');
      try {
        Hive.init(dir.path);

        const nodeTarget = {
          'kind': 'node',
          'equipment_uuid': 'eq-1',
          'component_uuid': 'comp-node-2',
          'path': ['Привод', 'Редуктор'],
          'path_uuids': ['comp-block-2', 'comp-node-2'],
        };
        final sample = Task.fromJson(_taskJson(
          uuid: 'insp-legacy',
          periodicTaskUuid: 'pt-legacy',
          periodicityRule: 'daily',
          periodicityRuleDisplay: 'Ежедневно',
          taskKind: 'periodic',
          intervalValue: null,
          intervalUnit: null,
          scheduleAnchorAt: null,
          isMaintenance: true,
          target: nodeTarget,
          issuedTarget: nodeTarget,
        ));

        // 1. Запись формата до d14b079 (21 поле).
        _registerAdapters(taskAdapter: _LegacyPreD14b079TaskAdapter());
        final oldBox1 = await Hive.openBox<Task>('legacy_pre_d14b079');
        await oldBox1.put(sample.uuid, sample);
        await oldBox1.close();

        // 2. Запись формата d14b079 (24 поля, с issuedTargetKind..PathUuids).
        _registerAdapters(taskAdapter: _LegacyD14b079TaskAdapter());
        final oldBox2 = await Hive.openBox<Task>('legacy_d14b079');
        await oldBox2.put(sample.uuid, sample);
        await oldBox2.close();

        // Переоткрываем оба бокса актуальным TaskAdapter.
        _registerAdapters();
        final box1 = await Hive.openBox<Task>('legacy_pre_d14b079');
        final t1 = box1.get('insp-legacy')!;
        expect(t1.issuedTargetComponentUuid, 'comp-node-2');
        expect(t1.issuedTargetKind, isNull);
        expect(t1.issuedTargetPath, isNull);
        expect(t1.periodicTask!.isMaintenance, isTrue);
        expect(t1.periodicTask!.taskKind, 'periodic');
        expect(t1.periodicTask!.intervalValue, isNull);
        expect(t1.periodicTask!.resolvedPeriodicityDisplay, 'Ежедневно');
        await box1.close();

        final box2 = await Hive.openBox<Task>('legacy_d14b079');
        final t2 = box2.get('insp-legacy')!;
        expect(t2.issuedTargetKind, 'node');
        expect(t2.issuedTargetPath, ['Привод', 'Редуктор']);
        expect(t2.issuedTargetPathUuids, ['comp-block-2', 'comp-node-2']);
        expect(t2.periodicTask!.isMaintenance, isTrue);
        expect(t2.periodicTask!.taskKind, 'periodic');
        expect(t2.periodicTask!.intervalValue, isNull);
        expect(t2.periodicTask!.resolvedPeriodicityDisplay, 'Ежедневно');
        await box2.close();
      } finally {
        await Hive.close();
        await dir.delete(recursive: true);
      }
    });

    test('PprWaitingTask и InspectionSubmissionBundle совместимы с feat/shifts',
        () {
      final waiting = PprWaitingTask.fromPprTask({
        'active_membership': true,
        'waiting_for_equipment': true,
        'equipment_state': 'stopped',
        'periodic_task': {
          'uuid': 'pt-wait-ppr',
          'title': 'Проверить кожух ППР',
          'equipment_name': 'Станок С-1',
          'task_kind': 'ppr',
          'periodicity_rule': 'once',
          'interval_value': null,
          'interval_unit': null,
        },
      });
      expect(waiting, isNotNull);
      expect(waiting!.periodicTaskUuid, 'pt-wait-ppr');
      expect(waiting.title, 'Проверить кожух ППР');

      final req = PeriodicTaskRequest(
        equipmentUuid: 'eq-1',
        title: 'Проблема',
        description: 'Посторонний шум',
        periodicityRule: 'once',
        nextDueAt: '2026-12-23T08:00:00Z',
        params: const {'target_type': 'ad_hoc', 'priority': 'medium'},
        photos: null,
        eventId: 'ev-1',
      );
      final json = req.toJson();
      expect(json['periodicity_rule'], 'once');
      expect(json['params'], {'target_type': 'ad_hoc', 'priority': 'medium'});
      expect(json.containsKey('custom_role_id'), isFalse);
      expect(json.containsKey('custom_role_ids'), isFalse);
      expect(json.containsKey('interval_value'), isFalse);
      expect(json.containsKey('interval_unit'), isFalse);

      final bundle = InspectionSubmissionBundle(
        id: 'b-1',
        ownerUuid: 'user-1',
        ownerServer: 'http://localhost',
        usageUpdates: const [],
        periodicTasks: [req],
        scans: const [],
      );
      final decoded = InspectionSubmissionBundle.decode(bundle.encode());
      expect(decoded, isNotNull);
      expect(decoded!.periodicTasks.single.toJson(), json);
    });
  });

  group('Фильтрация, сортировка и дедлайны смен (feat/shifts)', () {
    test('isCurrentScheduledTask (legacy-сервер) отсекает ppr-шаблон с once',
        () {
      final now = DateTime.utc(2026, 12, 14, 12);
      expect(
        isCurrentScheduledTask({
          'result_status': 'scheduled',
          'created_at': now.toIso8601String(),
          'periodic_task': {
            'periodicity_rule': 'once',
            'task_kind': 'periodic',
          },
        }, now),
        isTrue,
      );
      expect(
        isCurrentScheduledTask({
          'result_status': 'scheduled',
          'created_at': now.toIso8601String(),
          'periodic_task': {
            'periodicity_rule': 'once',
            'task_kind': 'ppr',
          },
        }, now),
        isFalse,
      );
    });

    test(
        'ППР-шаблон скрыт вне активного ППР, виден внутри активного ППР, а '
        'доработка ППР не теряется после закрытия ППР', () async {
      Hive.registerAdapter(PeriodicityRuleAdapter(), override: true);
      final provider = await testDataProvider();
      GlobalState.dataProvider = provider;
      final user = User(username: 'walker', role: 'walker')..uuid = 'user-1';
      GlobalState.authUser = user;
      addTearDown(() => GlobalState.authUser = null);
      await provider.userBox.put('auth_user', user);
      await provider.periodicityRuleBox.addAll([
        PeriodicityRule(value: 'daily', displayName: 'Ежедневно'),
        PeriodicityRule(value: 'once', displayName: 'Однократно'),
      ]);
      await provider.inventoryBox.put(
        'eq-1',
        InventoryRecord(
          id: 1,
          uuid: 'eq-1',
          name: 'Станок С-1',
          typeModel: 'С-1',
          serialNumber: 'SN-1',
        ),
      );
      provider.updateInventoryRecords();

      final orphanPpr = Task.fromJson(_taskJson(
        uuid: 'insp-ppr-orphan',
        periodicTaskUuid: 'pt-ppr-orphan',
        periodicityRule: 'once',
        periodicityRuleDisplay: 'Для ППР',
        taskKind: 'ppr',
        intervalValue: null,
        intervalUnit: null,
      ));
      final activePprTask = Task.fromJson(_taskJson(
        uuid: 'insp-ppr-active',
        periodicTaskUuid: 'pt-ppr-active',
        periodicityRule: 'once',
        periodicityRuleDisplay: 'Для ППР',
        taskKind: 'ppr',
        intervalValue: null,
        intervalUnit: null,
      ));
      final reworkPprTask = Task.fromJson(_taskJson(
        uuid: 'insp-ppr-rework',
        periodicTaskUuid: 'pt-ppr-rework',
        resultStatus: 'closed',
        periodicityRule: 'once',
        periodicityRuleDisplay: 'Для ППР',
        taskKind: 'ppr',
        intervalValue: null,
        intervalUnit: null,
        inspectorUuid: 'user-1',
        review: const {'state': 'returned', 'revision': 1},
        allowedActions: const ['execute'],
      ));
      final customTask = Task.fromJson(_taskJson(
        uuid: 'insp-custom',
        periodicTaskUuid: 'pt-custom',
      ));

      await provider.taskBox.putAll({
        orphanPpr.uuid: orphanPpr,
        activePprTask.uuid: activePprTask,
        reworkPprTask.uuid: reworkPprTask,
        customTask.uuid: customTask,
      });

      // Без активного ППР scheduled ppr-задачи скрыты, но custom и возврат на
      // доработку (closed + returned) остаются видны.
      expect(
        provider.getTasksForMachine('eq-1').map((t) => t.uuid).toSet(),
        {'insp-custom', 'insp-ppr-rework'},
      );

      // Подключаем активный ППР с insp-ppr-active.
      provider.setActivePprs([
        const Ppr(
          uuid: 'ppr-1',
          title: 'Плановый ППР',
          status: Ppr.statusInProgress,
          periodicTaskUuids: {'pt-ppr-active'},
          inspectionUuids: {'insp-ppr-active'},
        ),
      ]);

      expect(
        provider.getTasksForPpr('ppr-1').map((t) => t.uuid).toList(),
        ['insp-ppr-active'],
      );
      expect(
        provider.getTasksForMachine('eq-1').map((t) => t.uuid).toSet(),
        {'insp-custom', 'insp-ppr-active', 'insp-ppr-rework'},
      );

      // periodRealName работает без 'custom' в periodicityRuleBox.
      expect(provider.periodRealName('daily'), 'Ежедневно');
      expect(provider.periodRealName('custom'), 'По интервалу');
      expect(provider.periodRealName('unknown_rule'), 'unknown_rule');

      // Без права `ppr.view` список активных ППР пуст, но выданные сервером
      // задачи ППР (`task_kind == 'ppr'`) скрывать нельзя.
      provider.setActivePprs(const []);
      provider.accessProfile.value = const AccessProfile(
        permissions: {
          Perm.tasksView,
          Perm.tasksExecute,
        },
        role: AccessRef(uuid: 'role-no-ppr', name: 'Обходчик без ППР'),
        roleActive: true,
        direction: AccessRef(id: 10, uuid: 'dir-1', name: 'Механика'),
        companyId: '1',
      );
      expect(
        provider.getTasksForMachine('eq-1').map((t) => t.uuid).toSet(),
        {'insp-custom', 'insp-ppr-orphan', 'insp-ppr-active', 'insp-ppr-rework'},
      );

      // С правом `ppr.view`, но после сбоя `syncPpr` (`pprSyncFailed == true`),
      // локальный список ППР не авторитетен — новые задачи ППР тоже не скрыты.
      provider.accessProfile.value = const AccessProfile(
        permissions: {
          Perm.tasksView,
          Perm.tasksExecute,
          Perm.pprView,
        },
        role: AccessRef(uuid: 'role-ppr', name: 'Обходчик с ППР'),
        roleActive: true,
        direction: AccessRef(id: 10, uuid: 'dir-1', name: 'Механика'),
        companyId: '1',
      );
      provider.pprSyncFailed = true;
      expect(
        provider.getTasksForMachine('eq-1').map((t) => t.uuid).toSet(),
        {'insp-custom', 'insp-ppr-orphan', 'insp-ppr-active', 'insp-ppr-rework'},
      );

      // Как только `syncPpr` успешен (`pprSyncFailed == false`), orphan вне
      // активного ППР снова скрыт.
      provider.pprSyncFailed = false;
      expect(
        provider.getTasksForMachine('eq-1').map((t) => t.uuid).toSet(),
        {'insp-custom', 'insp-ppr-rework'},
      );
    });

    test(
        'compareTaskGroups сохраняет порядок всех стандартных правил (включая '
        '8 ч, 10 дн., 2 мес., Для ППР) выше произвольных интервалов', () {
      final groups = [
        'По интервалу',
        'Каждые 1 г.',
        'Каждые 1 мес.',
        'Каждые 2 нед.',
        '1 раз в 2 месяца',
        'Ежедневно',
        'Каждые 2 ч',
        'Каждые 8 часов',
        '1 раз в 10 дней',
        'ППР · Зимний',
        'Для ППР',
        'Назначенные задачи',
        'Каждые 3 дн.',
        'На доработку',
        'Однократно',
        'Каждые 12 часов',
        '1 раз в неделю',
        '1 раз в 2 недели',
        '1 раз в месяц',
        '1 раз в 3 месяца',
        'Автоматический счетчик обслуживания',
      ]..sort(compareTaskGroups);

      expect(groups, [
        'На доработку',
        'ППР · Зимний',
        'Для ППР',
        'Назначенные задачи',
        'Однократно',
        'Каждые 8 часов',
        'Каждые 12 часов',
        'Ежедневно',
        '1 раз в неделю',
        '1 раз в 10 дней',
        '1 раз в 2 недели',
        '1 раз в месяц',
        '1 раз в 2 месяца',
        '1 раз в 3 месяца',
        'Автоматический счетчик обслуживания',
        'Каждые 2 ч',
        'Каждые 3 дн.',
        'Каждые 2 нед.',
        'Каждые 1 мес.',
        'Каждые 1 г.',
        'По интервалу',
      ]);
      expect(periodColorFor('Каждые 8 часов'), isNull);
      expect(periodColorFor('Каждые 3 дн.'), isNull);
      expect(periodColorFor('Для ППР'), pprGroupColor);
    });

    test('сменный deadline_at форматируется в поясе компании (актуальный и просроченный)',
        () {
      CompanyTime.configure('Europe/Moscow');
      addTearDown(() => CompanyTime.configure(null));

      final task = Task.fromJson(_taskJson(
        uuid: 'insp-shift-deadline',
        periodicTaskUuid: 'pt-shift',
        deadlineAt: '2026-12-14T17:00:00Z',
      ));
      expect(
        taskDeadlineValue(task, DateTime.utc(2026, 12, 14, 10)),
        '14.12.2026 20:00',
      );
      expect(
        taskDeadlineText(task, DateTime.utc(2026, 12, 14, 18)),
        contains('14.12.2026 20:00'),
      );
      expect(task.isOverdueAt(DateTime.utc(2026, 12, 14, 18)), isTrue);
    });
  });
}

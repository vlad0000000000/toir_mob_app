import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:qr_scan_industry/src/data/inspection_submission_journal.dart';
import 'package:qr_scan_industry/src/model/scan.dart';
import 'package:qr_scan_industry/src/qr/inspection_camera_draft.dart';

/// Симулирует бинарную запись `ScanAdapter` прошлой версии (без 5 новых полей
/// в конце: `createProblemTask`, `problemDirectionUuid`,
/// `problemDirectionName`, `lastErrorCode`, `faultTitle`).
class _LegacyScanAdapter extends TypeAdapter<Scan> {
  @override
  final int typeId = 2;

  @override
  Scan read(BinaryReader reader) => ScanAdapter().read(reader);

  @override
  void write(BinaryWriter writer, Scan obj) {
    writer.write(obj.files);
    writer.write(obj.periodicTaskUuid);
    writer.write(obj.equipmentUuid);
    writer.write(obj.resultStatus);
    writer.write(obj.comment);
    writer.write(obj.faultUuid);
    writer.write(obj.taskUuid);
    writer.write(obj.priority);
    writer.write(obj.createdAt);
    writer.write(obj.closedAt);
    writer.write(obj.isOtherFault);
    writer.write(obj.actualConsumptions);
    writer.write(obj.lastError);
    writer.write(obj.lastShortages);
    writer.write(obj.consumptionNames);
    writer.write(obj.eventId);
    writer.write(obj.usageKeys);
    writer.write(obj.usageUpdates);
    writer.write(obj.reviewRevision);
    writer.write(obj.ownerUuid);
    writer.write(obj.ownerServer);
    writer.write(obj.taskTitle);
    writer.write(obj.equipmentName);
    writer.write(obj.waitsForUsage);
    writer.write(obj.componentUuid);
    writer.write(obj.componentPath);
    writer.write(obj.resetComponent);
    writer.write(obj.storageKey);
  }
}

void main() {
  late Directory hiveDir;

  setUp(() async {
    hiveDir = await Directory.systemTemp.createTemp('scan_problem_dir_');
    Hive.init(hiveDir.path);
  });

  tearDown(() async {
    await Hive.close();
    if (await hiveDir.exists()) {
      await hiveDir.delete(recursive: true);
    }
  });

  test('ScanAdapter сохраняет и читает все новые поля без потери данных',
      () async {
    Hive.registerAdapter(ScanAdapter(), override: true);
    final box = await Hive.openBox<Scan>('scans_new');
    final original = Scan(
      files: const ['abc123'],
      equipmentUuid: 'eq-1',
      resultStatus: 'closed',
      comment: 'Течь масла',
      faultUuid: 'fault-1',
      faultTitle: 'Течь сальника',
      isOtherFault: false,
      eventId: 'ev-1',
      storageKey: 'event:ev-1',
      createProblemTask: true,
      problemDirectionUuid: 'dir-mech',
      problemDirectionName: 'Механика',
      lastError: 'Выбранное направление больше недоступно',
      lastErrorCode: 'invalid_direction',
    );
    await box.put(original.key(), original);
    await box.close();

    final reopened = await Hive.openBox<Scan>('scans_new');
    final loaded = reopened.get('event:ev-1');
    expect(loaded, isNotNull);
    expect(loaded!.createProblemTask, isTrue);
    expect(loaded.problemDirectionUuid, 'dir-mech');
    expect(loaded.problemDirectionName, 'Механика');
    expect(loaded.lastErrorCode, 'invalid_direction');
    expect(loaded.faultTitle, 'Течь сальника');
    expect(loaded.files, ['abc123']);
  });

  test('ScanAdapter читает бинарную запись старого формата без падения',
      () async {
    Hive.registerAdapter(_LegacyScanAdapter(), override: true);
    final legacyBox = await Hive.openBox<Scan>('scans_legacy');
    final legacy = Scan(
      equipmentUuid: 'eq-old',
      resultStatus: 'closed',
      comment: 'Старый осмотр',
      faultUuid: 'fault-old',
      eventId: 'ev-old',
      storageKey: 'event:ev-old',
    );
    await legacyBox.put(legacy.key(), legacy);
    await legacyBox.close();

    Hive.registerAdapter(ScanAdapter(), override: true);
    final reopened = await Hive.openBox<Scan>('scans_legacy');
    final loaded = reopened.get('event:ev-old');
    expect(loaded, isNotNull);
    expect(loaded!.comment, 'Старый осмотр');
    expect(loaded.createProblemTask, isFalse);
    expect(loaded.problemDirectionUuid, isNull);
    expect(loaded.problemDirectionName, isNull);
    expect(loaded.lastErrorCode, isNull);
    expect(loaded.faultTitle, isNull);
  });

  test('Scan.toJson формирует поля строго по контракту бэкенда 04a8858', () {
    final regular = Scan(
      equipmentUuid: 'eq-1',
      resultStatus: 'closed',
      comment: 'Обычный осмотр',
      problemDirectionUuid: 'dir-ignored',
    );
    expect(regular.toJson().containsKey('create_problem_task'), isFalse);
    expect(regular.toJson().containsKey('problem_direction_uuid'), isFalse);

    final typicalWithDir = Scan(
      equipmentUuid: 'eq-1',
      resultStatus: 'closed',
      faultUuid: 'fault-1',
      faultTitle: 'Течь',
      isOtherFault: false,
      createProblemTask: true,
      problemDirectionUuid: 'dir-mech',
      problemDirectionName: 'Механика',
      lastErrorCode: 'invalid_direction',
    );
    final typicalJson = typicalWithDir.toJson();
    expect(typicalJson['create_problem_task'], 'true');
    expect(typicalJson['problem_direction_uuid'], 'dir-mech');
    expect(typicalJson['fault_uuid'], 'fault-1');
    expect(typicalJson.containsKey('is_other_fault'), isFalse);
    expect(typicalJson.containsKey('problem_direction_name'), isFalse);
    expect(typicalJson.containsKey('last_error_code'), isFalse);
    expect(typicalJson.containsKey('fault_title'), isFalse);

    final otherWithoutDir = Scan(
      equipmentUuid: 'eq-1',
      resultStatus: 'closed',
      comment: 'Шум редуктора',
      isOtherFault: true,
      priority: 'high',
      createProblemTask: true,
    );
    final otherJson = otherWithoutDir.toJson();
    expect(otherJson['create_problem_task'], 'true');
    expect(otherJson['is_other_fault'], 'true');
    expect(otherJson['priority'], 'high');
    expect(otherJson.containsKey('problem_direction_uuid'), isFalse);
  });

  test('withProblemDirection и withProblemReplacement меняют eventId, сохраняют storageKey и вложения',
      () {
    final base = Scan(
      files: const ['photo-1', 'photo-2'],
      equipmentUuid: 'eq-1',
      resultStatus: 'closed',
      comment: 'Исходный комментарий',
      faultUuid: 'fault-old',
      faultTitle: 'Старая поломка',
      isOtherFault: false,
      eventId: 'ev-orig',
      storageKey: 'event:ev-orig',
      componentUuid: 'comp-1',
      componentPath: 'Блок А › Насос',
      createProblemTask: true,
      problemDirectionUuid: 'dir-old',
      problemDirectionName: 'Механика',
      lastErrorCode: 'invalid_direction',
    );

    final redirected = base.withProblemDirection('dir-new', 'Электрика');
    expect(redirected.key(), 'event:ev-orig');
    expect(redirected.storageKey, 'event:ev-orig');
    expect(redirected.eventId, isNot('ev-orig'));
    expect(redirected.files, ['photo-1', 'photo-2']);
    expect(redirected.componentUuid, 'comp-1');
    expect(redirected.problemDirectionUuid, 'dir-new');
    expect(redirected.problemDirectionName, 'Электрика');
    expect(redirected.createProblemTask, isTrue);

    final clearedDir = redirected.withProblemDirection(null, null);
    expect(clearedDir.key(), 'event:ev-orig');
    expect(clearedDir.eventId, isNot(redirected.eventId));
    expect(clearedDir.problemDirectionUuid, isNull);
    expect(clearedDir.problemDirectionName, isNull);
    expect(clearedDir.createProblemTask, isTrue);

    final replacedTypical = base.withProblemReplacement(
      faultUuid: 'fault-new',
      faultTitle: 'Новая поломка',
      isOtherFault: false,
    );
    expect(replacedTypical.key(), 'event:ev-orig');
    expect(replacedTypical.eventId, isNot('ev-orig'));
    expect(replacedTypical.faultUuid, 'fault-new');
    expect(replacedTypical.faultTitle, 'Новая поломка');
    expect(replacedTypical.isOtherFault, isFalse);
    expect(replacedTypical.problemDirectionUuid, 'dir-old');
    expect(replacedTypical.files, ['photo-1', 'photo-2']);

    final replacedOther = base.withProblemReplacement(
      faultUuid: '',
      isOtherFault: true,
      priority: 'high',
      comment: 'Новое описание проблемы',
    );
    expect(replacedOther.key(), 'event:ev-orig');
    expect(replacedOther.eventId, isNot('ev-orig'));
    expect(replacedOther.faultUuid, '');
    expect(replacedOther.faultTitle, isNull);
    expect(replacedOther.isOtherFault, isTrue);
    expect(replacedOther.priority, 'high');
    expect(replacedOther.comment, 'Новое описание проблемы');
    expect(replacedOther.problemDirectionUuid, 'dir-old');
    expect(replacedOther.files, ['photo-1', 'photo-2']);
  });

  test('существующие copy-методы пробрасывают новые поля, а withoutFault сбрасывает createProblemTask',
      () {
    final base = Scan(
      files: const ['p1'],
      equipmentUuid: 'eq-1',
      resultStatus: 'closed',
      faultUuid: 'f-1',
      faultTitle: 'Поломка',
      eventId: 'ev-1',
      storageKey: 'event:ev-1',
      createProblemTask: true,
      problemDirectionUuid: 'dir-1',
      problemDirectionName: 'Механика',
      lastErrorCode: 'inactive_component',
    );

    final noComp = base.withComponent(null, null);
    expect(noComp.eventId, 'ev-1');
    expect(noComp.createProblemTask, isTrue);
    expect(noComp.problemDirectionUuid, 'dir-1');
    expect(noComp.problemDirectionName, 'Механика');
    expect(noComp.faultTitle, 'Поломка');

    final noFiles = base.withoutFiles();
    expect(noFiles.createProblemTask, isTrue);
    expect(noFiles.problemDirectionUuid, 'dir-1');

    final noUsage = base.withoutUsageUpdates();
    expect(noUsage.createProblemTask, isTrue);
    expect(noUsage.problemDirectionUuid, 'dir-1');

    final noFault = base.withoutFault();
    expect(noFault.faultUuid, '');
    expect(noFault.faultTitle, isNull);
    expect(noFault.createProblemTask, isFalse);
    expect(noFault.problemDirectionUuid, isNull);
    expect(noFault.problemDirectionName, isNull);
  });

  test('InspectionSubmissionBundle и InspectionCameraDraft сохраняют направление и новые поля Scan',
      () {
    final bundle = InspectionSubmissionBundle(
      id: 'b-1',
      ownerUuid: 'u-1',
      ownerServer: 'http://test',
      usageUpdates: const [],
      periodicTasks: const [],
      scans: [
        Scan(
          equipmentUuid: 'eq-1',
          resultStatus: 'closed',
          faultUuid: 'f-1',
          faultTitle: 'Износ ремня',
          createProblemTask: true,
          problemDirectionUuid: 'dir-mech',
          problemDirectionName: 'Механика',
          lastErrorCode: 'invalid_direction',
          eventId: 'ev-b1',
          storageKey: 'event:ev-b1',
        ),
      ],
    );
    final decodedBundle = InspectionSubmissionBundle.decode(bundle.encode());
    expect(decodedBundle, isNotNull);
    final scan = decodedBundle!.scans.single;
    expect(scan.createProblemTask, isTrue);
    expect(scan.problemDirectionUuid, 'dir-mech');
    expect(scan.problemDirectionName, 'Механика');
    expect(scan.lastErrorCode, 'invalid_direction');
    expect(scan.faultTitle, 'Износ ремня');

    final draft = InspectionCameraDraft(
      equipmentUuid: 'eq-1',
      comment: 'Шум',
      photos: const ['', '', ''],
      targetSlot: 0,
      problemKind: 'other',
      priorityValue: 'high',
      problemDirectionUuid: 'dir-elec',
      problemDirectionName: 'Электрика',
      createdAt: DateTime.utc(2026, 12, 25, 12, 0),
    );
    final decodedDraft = InspectionCameraDraft.decode(
      '{"equipment_uuid":"eq-1","comment":"Шум","photos":["","",""],"target_slot":0,"problem_kind":"other","priority_value":"high","problem_direction_uuid":"dir-elec","problem_direction_name":"Электрика","created_at_ms":${draft.createdAt.millisecondsSinceEpoch}}',
    );
    expect(decodedDraft, isNotNull);
    expect(decodedDraft!.problemDirectionUuid, 'dir-elec');
    expect(decodedDraft.problemDirectionName, 'Электрика');
    expect(draft.toJson()['problem_direction_uuid'], 'dir-elec');
    expect(draft.toJson()['problem_direction_name'], 'Электрика');
  });
}

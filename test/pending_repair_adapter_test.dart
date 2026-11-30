import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:qr_scan_industry/src/model/pending_repair.dart';
import 'package:qr_scan_industry/src/model/repair.dart';
import 'package:qr_scan_industry/src/model/repair_conflict.dart';

/// Запись и чтение черновика ремонта через настоящий Hive.
///
/// Адаптеры в проекте написаны руками: `read()` обязан повторять `write()`
/// поле в поле, и любая перестановка тихо портит уже сохранённые черновики —
/// не падением, а подменой значений (комментарий окажется в `lastError`,
/// счётчик попыток — в дате). Тест закрепляет порядок: он гоняет объект через
/// боксовый файл, а не сравнивает поля в памяти.
///
/// Проверяются и поля, дописанные в конец после первого выпуска
/// (`conflictRepairUuid` … `normItems`): они читаются через `_readTrailing`, и
/// первое же чтение за концом записи гасит все следующие — то есть их порядок
/// так же обязателен, как и у основных.
void main() {
  late Directory dir;

  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('pending_repair_hive');
    Hive.init(dir.path);
    Hive.registerAdapter(PendingRepairAdapter());
    Hive.registerAdapter(RepairConsumptionAdapter());
    Hive.registerAdapter(RepairNormItemAdapter());
  });

  tearDownAll(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  test('черновик переживает запись и чтение без перестановки полей', () async {
    final draft = PendingRepair(
      localId: 'local-1',
      equipmentUuid: 'eq-1',
      equipmentName: 'Насос НМ-125',
      consumptionNormUuid: 'norm-1',
      consumptionNormName: 'ТО-1 насоса',
      startedAt: DateTime.utc(2026, 8, 18, 10, 30),
      comment: 'заменил сальник',
      createdAt: DateTime.utc(2026, 8, 18, 11),
      attempts: 3,
      lastError: 'Сервер не принял ремонт',
      conflictRepairUuid: 'repair-9',
      consumptions: [
        RepairConsumption(
          sparePartUuid: 'sp-1',
          sparePartName: 'Сальник 40×60',
          unitName: 'шт',
          quantity: 2,
          normQuantity: 1.5,
        ),
      ],
      serverUuid: 'srv-1',
      photoPaths: const ['a.jpg', 'b.jpg'],
      submitForReview: true,
      normItems: [
        RepairNormItem(
          sparePartUuid: 'sp-1',
          sparePartName: 'Сальник 40×60',
          quantity: 1.5,
        ),
      ],
      ownerUuid: 'user-1',
      ownerServer: 'https://a.example',
      componentUuid: 'cmp-7',
      componentPath: 'Электродвигатель › Подшипник',
      conflictKind: RepairConflictKind.componentUnavailable.code,
      componentKind: 'node',
      photoErrors: const {'a.jpg': 'Максимум 10 фотографий'},
    );

    final box = await Hive.openBox<PendingRepair>('pending_repairs_test');
    await box.put(draft.localId, draft);
    // Закрываем и открываем заново: иначе вернулся бы объект из памяти, а не
    // разобранный адаптером.
    await box.close();
    final reopened = await Hive.openBox<PendingRepair>('pending_repairs_test');
    final stored = reopened.get('local-1')!;

    expect(stored.localId, 'local-1');
    expect(stored.equipmentUuid, 'eq-1');
    expect(stored.equipmentName, 'Насос НМ-125');
    expect(stored.consumptionNormUuid, 'norm-1');
    expect(stored.consumptionNormName, 'ТО-1 насоса');
    expect(stored.startedAt, DateTime.utc(2026, 8, 18, 10, 30));
    expect(stored.comment, 'заменил сальник');
    expect(stored.createdAt, DateTime.utc(2026, 8, 18, 11));
    expect(stored.attempts, 3);
    expect(stored.lastError, 'Сервер не принял ремонт');
    expect(stored.conflictRepairUuid, 'repair-9');
    expect(stored.serverUuid, 'srv-1');
    expect(stored.photoPaths, ['a.jpg', 'b.jpg']);
    expect(stored.submitForReview, isTrue);
    expect(stored.ownerUuid, 'user-1');
    expect(stored.ownerServer, 'https://a.example');
    expect(stored.componentUuid, 'cmp-7');
    expect(stored.componentPath, 'Электродвигатель › Подшипник');
    expect(stored.conflictKind, RepairConflictKind.componentUnavailable.code);
    expect(stored.componentKind, 'node');
    expect(stored.photoErrors, {'a.jpg': 'Максимум 10 фотографий'});
    expect(stored.copyWith(photoPaths: const ['b.jpg']).photoErrors, isEmpty);
    expect(stored.toRepair().targetPath, 'Электродвигатель › Подшипник');
    expect(stored.toRepair().targetKind, 'node');
    expect(stored.toRepair().targetComponentUuid, 'cmp-7');

    expect(stored.consumptions, hasLength(1));
    expect(stored.consumptions.single.sparePartUuid, 'sp-1');
    expect(stored.consumptions.single.quantity, 2);
    expect(stored.consumptions.single.normQuantity, 1.5);
    expect(stored.consumptions.single.unitName, 'шт');

    expect(stored.normItems, hasLength(1));
    expect(stored.normItems.single.sparePartUuid, 'sp-1');
    expect(stored.normItems.single.quantity, 1.5);

    await reopened.close();
  });

  test('пустые необязательные поля читаются как пустые, а не как чужие',
      () async {
    // Черновик без нормы, без снимков и без отказа — самый частый случай.
    // Если бы порядок чтения разъехался, `null`-поля не остались бы `null`:
    // в них попали бы значения соседей.
    final draft = PendingRepair(
      localId: 'local-2',
      equipmentUuid: 'eq-2',
      equipmentName: 'Задвижка',
      startedAt: DateTime.utc(2026, 8, 19, 9),
      createdAt: DateTime.utc(2026, 8, 19, 9),
      comment: '',
    );

    final box = await Hive.openBox<PendingRepair>('pending_repairs_empty');
    await box.put(draft.localId, draft);
    await box.close();
    final reopened = await Hive.openBox<PendingRepair>('pending_repairs_empty');
    final stored = reopened.get('local-2')!;

    expect(stored.consumptionNormUuid, isNull);
    expect(stored.consumptionNormName, isNull);
    expect(stored.lastError, isNull);
    expect(stored.conflictRepairUuid, isNull);
    expect(stored.serverUuid, isNull);
    expect(stored.attempts, 0);
    expect(stored.submitForReview, isFalse);
    expect(stored.consumptions, isEmpty);
    expect(stored.photoPaths, isEmpty);
    expect(stored.normItems, isEmpty);
    expect(stored.comment, '');
    expect(stored.startedAt, DateTime.utc(2026, 8, 19, 9));
    // Тело создания ещё не фиксировалось.
    expect(stored.isCreateFrozen, isFalse);

    await reopened.close();
  });

  test('зафиксированное тело создания переживает запись и чтение', () async {
    final draft = PendingRepair(
      localId: 'local-3',
      equipmentUuid: 'eq-3',
      equipmentName: 'Насос',
      startedAt: DateTime.utc(2026, 10, 24, 9),
      createdAt: DateTime.utc(2026, 10, 24, 9),
      comment: 'течь сальника',
      consumptionNormUuid: 'norm-1',
    ).freezeCreate(normUuid: 'norm-1');

    final box = await Hive.openBox<PendingRepair>('pending_repairs_frozen');
    await box.put(draft.localId, draft);
    await box.close();
    final reopened =
        await Hive.openBox<PendingRepair>('pending_repairs_frozen');
    final stored = reopened.get('local-3')!;

    expect(stored.isCreateFrozen, isTrue);
    expect(stored.createComment, 'течь сальника');
    expect(stored.createNormUuid, 'norm-1');
    expect(stored.normItems, isEmpty);
    expect(stored.componentUuid, isNull);
    expect(stored.componentPath, isNull);

    await reopened.close();
  });

  test('выбранный компонент сохраняется при freezeCreate, copyWith и отказе',
      () {
    final draft = PendingRepair.create(
      equipmentUuid: 'eq-1',
      equipmentName: 'Компрессор',
      startedAt: DateTime.utc(2026, 11, 29, 10),
      componentUuid: 'cmp-1',
      componentPath: 'Блок А › Узел 1',
    );
    final frozen = draft.freezeCreate();
    final updated = frozen.copyWith(comment: 'дополнено');
    final rejected = updated.markRejected(
      reason: 'ошибка',
      conflictKind: RepairConflictKind.componentUnavailable.code,
    );
    final cleared = rejected.clearRejection();

    for (final state in [draft, frozen, updated, rejected, cleared]) {
      expect(state.componentUuid, 'cmp-1');
      expect(state.componentPath, 'Блок А › Узел 1');
    }
    expect(rejected.conflictKind, RepairConflictKind.componentUnavailable.code);
    expect(cleared.conflictKind, isNull);
  });

  test('withoutComponent даёт новый ключ, снимает компонент и сохраняет данные',
      () {
    final original = PendingRepair(
      localId: 'orig-key',
      equipmentUuid: 'eq-1',
      equipmentName: 'Компрессор К-101',
      consumptionNormUuid: 'norm-1',
      consumptionNormName: 'ТО-1',
      startedAt: DateTime.utc(2026, 11, 29, 10),
      createdAt: DateTime.utc(2026, 11, 29, 9, 55),
      comment: 'заменить подшипник',
      consumptions: [
        RepairConsumption(
          sparePartUuid: 'sp-1',
          sparePartName: 'Подшипник 6205',
          unitName: 'шт',
          quantity: 2,
          normQuantity: 2,
        ),
      ],
      attempts: 1,
      lastError: 'Компонент больше недоступен.',
      conflictKind: RepairConflictKind.componentUnavailable.code,
      photoPaths: const ['photo_1.jpg', 'photo_2.jpg'],
      submitForReview: true,
      normItems: [
        RepairNormItem(
          sparePartUuid: 'sp-1',
          sparePartName: 'Подшипник 6205',
          quantity: 2,
        ),
      ],
      createComment: 'исходный комментарий',
      createNormUuid: 'norm-1',
      schedule: true,
      ownerUuid: 'user-1',
      ownerServer: 'https://srv.example',
      componentUuid: 'cmp-dead',
      componentPath: 'Привод › Подшипник',
      componentKind: 'node',
    );

    final next = original.withoutComponent();
    final second = original.withoutComponent();

    expect(next.localId, isNot(original.localId));
    // Ключ замены стабилен: повтор после падения не создаст второй ремонт.
    expect(next.localId, PendingRepair.withoutComponentId(original.localId));
    expect(second.localId, next.localId);
    expect(next.createdAt, original.createdAt);
    expect(next.componentUuid, isNull);
    expect(next.componentPath, isNull);
    expect(next.componentKind, isNull);
    expect(next.isRejected, isFalse);
    expect(next.lastError, isNull);
    expect(next.conflictKind, isNull);
    expect(next.conflictRepairUuid, isNull);
    expect(next.serverUuid, isNull);
    expect(next.attempts, 0);
    expect(next.isCreateFrozen, isFalse);
    expect(next.equipmentUuid, original.equipmentUuid);
    expect(next.equipmentName, original.equipmentName);
    expect(next.startedAt, original.startedAt);
    expect(next.schedule, isTrue);
    expect(next.comment, 'заменить подшипник');
    expect(next.consumptionNormUuid, 'norm-1');
    expect(next.consumptionNormName, 'ТО-1');
    expect(next.normItems, hasLength(1));
    expect(next.consumptions, hasLength(1));
    expect(next.photoPaths, ['photo_1.jpg', 'photo_2.jpg']);
    expect(next.submitForReview, isTrue);
    expect(next.ownerUuid, 'user-1');
    expect(next.ownerServer, 'https://srv.example');
  });

  test('запись версии 97cf164 с замороженным телом и снимками читается чисто',
      () async {
    final legacyDraft = PendingRepair(
      localId: 'legacy-97cf164',
      equipmentUuid: 'eq-9',
      equipmentName: 'Конвейер КЛ-800',
      consumptionNormUuid: 'norm-9',
      consumptionNormName: 'ТО-2',
      startedAt: DateTime.utc(2026, 11, 20, 8, 30),
      createdAt: DateTime.utc(2026, 11, 20, 8, 0),
      comment: 'обновлённый комментарий',
      photoPaths: const ['p1.jpg', 'p2.jpg'],
      submitForReview: true,
      createComment: 'исходный комментарий',
      createNormUuid: 'norm-9',
      schedule: true,
      ownerUuid: 'user-9',
      ownerServer: 'https://legacy.example',
    );

    Hive.registerAdapter(_LegacyPendingRepairAdapter97cf164(), override: true);
    try {
      final box =
          await Hive.openBox<PendingRepair>('pending_repairs_legacy_97cf164');
      await box.put(legacyDraft.localId, legacyDraft);
      await box.close();
    } finally {
      Hive.registerAdapter(PendingRepairAdapter(), override: true);
    }

    final reopened =
        await Hive.openBox<PendingRepair>('pending_repairs_legacy_97cf164');
    final stored = reopened.get('legacy-97cf164')!;
    await reopened.close();

    expect(stored.localId, 'legacy-97cf164');
    expect(stored.isCreateFrozen, isTrue);
    expect(stored.createComment, 'исходный комментарий');
    expect(stored.createNormUuid, 'norm-9');
    expect(stored.photoPaths, ['p1.jpg', 'p2.jpg']);
    expect(stored.submitForReview, isTrue);
    expect(stored.schedule, isTrue);
    expect(stored.ownerUuid, 'user-9');
    expect(stored.ownerServer, 'https://legacy.example');
    expect(stored.componentUuid, isNull);
    expect(stored.componentPath, isNull);
    expect(stored.conflictKind, isNull);
    expect(stored.componentKind, isNull);
  });
}

/// Адаптер версии `97cf164`: 21 поле до `ownerServer`, без полей компонента и
/// вида отказа.
class _LegacyPendingRepairAdapter97cf164 extends PendingRepairAdapter {
  @override
  void write(BinaryWriter writer, PendingRepair obj) {
    writer.write(obj.localId);
    writer.write(obj.equipmentUuid);
    writer.write(obj.equipmentName);
    writer.write(obj.consumptionNormUuid);
    writer.write(obj.consumptionNormName);
    writer.write(obj.startedAt);
    writer.write(obj.comment);
    writer.write(obj.createdAt);
    writer.write(obj.attempts);
    writer.write(obj.lastError);
    writer.write(obj.conflictRepairUuid);
    writer.write(obj.consumptions);
    writer.write(obj.serverUuid);
    writer.write(obj.photoPaths);
    writer.write(obj.submitForReview);
    writer.write(obj.normItems);
    writer.write(obj.createComment);
    writer.write(obj.createNormUuid);
    writer.write(obj.schedule);
    writer.write(obj.ownerUuid);
    writer.write(obj.ownerServer);
  }
}

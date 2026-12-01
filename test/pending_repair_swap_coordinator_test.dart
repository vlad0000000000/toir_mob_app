import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/src/data/data_provider.dart';
import 'package:qr_scan_industry/src/data/pending_repair_swap_coordinator.dart';
import 'package:qr_scan_industry/src/data/repair_photo_files.dart';
import 'package:qr_scan_industry/src/exceptions/app_exceptions.dart';
import 'package:qr_scan_industry/src/http/api.dart';
import 'package:qr_scan_industry/src/model/pending_repair.dart';
import 'package:qr_scan_industry/src/model/pending_repair_update.dart';
import 'package:qr_scan_industry/src/model/repair.dart';
import 'package:qr_scan_industry/src/model/repair_conflict.dart';
import 'package:qr_scan_industry/src/model/user.dart';
import 'package:qr_scan_industry/src/repairs/repair_edit_base.dart';
import 'package:qr_scan_industry/strings.dart';

import 'support/test_data_provider.dart';

class _FaultyBox<T> implements Box<T> {
  final Box<T> _inner;
  bool failPut = false;
  bool failDelete = false;

  _FaultyBox(this._inner);

  @override
  Future<void> put(dynamic key, T value) async {
    if (failPut) throw StateError('simulated put failure');
    return _inner.put(key, value);
  }

  @override
  Future<void> delete(dynamic key) async {
    if (failDelete) throw StateError('simulated delete failure');
    return _inner.delete(key);
  }

  @override
  bool containsKey(dynamic key) => _inner.containsKey(key);

  @override
  T? get(dynamic key, {T? defaultValue}) =>
      _inner.get(key, defaultValue: defaultValue);

  @override
  Iterable<T> get values => _inner.values;

  @override
  Iterable<dynamic> get keys => _inner.keys;

  @override
  bool get isEmpty => _inner.isEmpty;

  @override
  bool get isNotEmpty => _inner.isNotEmpty;

  @override
  int get length => _inner.length;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

PendingRepair _draft({
  String localId = 'draft-1',
  String? componentUuid = 'cmp-1',
  String? serverUuid,
  List<String> photoPaths = const ['/tmp/a.jpg'],
  String? ownerUuid,
  String? ownerServer,
}) {
  return PendingRepair(
    localId: localId,
    equipmentUuid: 'eq-1',
    equipmentName: 'Компрессор',
    createdAt: DateTime(2026, 11, 29, 10),
    startedAt: DateTime(2026, 11, 29, 10),
    comment: 'Шум подшипника',
    componentUuid: componentUuid,
    componentPath: componentUuid == null ? null : 'Привод > Подшипник',
    componentKind: componentUuid == null ? null : 'bearing',
    photoPaths: photoPaths,
    serverUuid: serverUuid,
    ownerUuid: ownerUuid,
    ownerServer: ownerServer,
  );
}

void main() {
  group('PendingRepairSwapCoordinator', () {
    test(
      'фоновое восстановление ждёт замок и не удаляет исходный черновик при откате put',
      () async {
        final coordinator = PendingRepairSwapCoordinator();
        final original = _draft();
        final replacementId = PendingRepair.withoutComponentId(
          original.localId,
        );
        final store = <String, PendingRepair>{original.localId: original};
        final putStarted = Completer<void>();
        final putFinish = Completer<void>();
        var syncCalled = false;
        var recoveryDeleteCalled = false;

        final swapFuture = coordinator.recreateWithoutComponent(
          original,
          performSwap: () async {
            final replacement = original.withoutComponent();
            // Имитируем Hive: ключ появляется в памяти ДО завершения записи на
            // диск, а при ошибке диска откатывается.
            store[replacementId] = replacement;
            putStarted.complete();
            try {
              await putFinish.future;
            } catch (_) {
              store.remove(replacementId);
              rethrow;
            }
            store.remove(original.localId);
            return replacement;
          },
          syncAfterSwap: () async {
            syncCalled = true;
          },
        );

        await putStarted.future;
        expect(store.containsKey(replacementId), isTrue);

        // Запускаем фоновую очередь, пока `put` ещё висит на диске, а ключ
        // замены уже виден в памяти.
        var recoveryCompleted = false;
        final recoveryFuture = coordinator
            .prepareOutboxSnapshot(
          snapshot: () => store.values.toList(),
          containsKey: store.containsKey,
          delete: (key) async {
            recoveryDeleteCalled = true;
            store.remove(key);
          },
        )
            .then((list) {
          recoveryCompleted = true;
          return list;
        });

        await Future<void>.delayed(Duration.zero);
        expect(recoveryCompleted, isFalse);
        expect(recoveryDeleteCalled, isFalse);

        // Имитируем ошибку записи на диск.
        putFinish.completeError(StateError('disk full'));
        await expectLater(swapFuture, throwsA(isA<StateError>()));

        final snapshot = await recoveryFuture;
        expect(syncCalled, isFalse);
        expect(recoveryDeleteCalled, isFalse);
        expect(store.containsKey(original.localId), isTrue);
        expect(store.containsKey(replacementId), isFalse);
        expect(snapshot.map((d) => d.localId), [original.localId]);
      },
    );

    test(
      'syncAfterSwap запускается после снятия замка и видит уже заменённый черновик',
      () async {
        final coordinator = PendingRepairSwapCoordinator();
        final original = _draft();
        final replacementId = PendingRepair.withoutComponentId(
          original.localId,
        );
        final store = <String, PendingRepair>{original.localId: original};
        List<String>? seenBySync;

        final replacement = await coordinator.recreateWithoutComponent(
          original,
          performSwap: () async {
            final next = original.withoutComponent();
            store[next.localId] = next;
            store.remove(original.localId);
            return next;
          },
          syncAfterSwap: () async {
            // Если бы замок не был снят до `syncAfterSwap`, этот вызов повис бы.
            final list = await coordinator.prepareOutboxSnapshot(
              snapshot: () => store.values.toList(),
              containsKey: store.containsKey,
              delete: (key) async => store.remove(key),
            );
            seenBySync = list.map((d) => d.localId).toList();
          },
        );

        expect(replacement!.localId, replacementId);
        expect(seenBySync, [replacementId]);
        expect(store.keys, [replacementId]);
      },
    );

    test(
      'prepareOutboxSnapshot долечивает оборванную замену и убирает старый остаток',
      () async {
        final coordinator = PendingRepairSwapCoordinator();
        final original = _draft();
        final replacement = original.withoutComponent();
        final store = <String, PendingRepair>{
          original.localId: original,
          replacement.localId: replacement,
        };

        final snapshot = await coordinator.prepareOutboxSnapshot(
          snapshot: () => store.values.toList(),
          containsKey: store.containsKey,
          delete: (key) async => store.remove(key),
        );

        expect(store.keys, [replacement.localId]);
        expect(snapshot.map((d) => d.localId), [replacement.localId]);
      },
    );

    test(
      'сбой Hive при удалении остатка не валит проход и скрывает исходник до повтора',
      () async {
        final coordinator = PendingRepairSwapCoordinator();
        final original = _draft();
        final replacement = original.withoutComponent();
        final store = <String, PendingRepair>{
          original.localId: original,
          replacement.localId: replacement,
        };
        final errors = <(String, Object)>[];
        var shouldFail = true;

        final firstSnapshot = await coordinator.prepareOutboxSnapshot(
          snapshot: () => store.values.toList(),
          containsKey: store.containsKey,
          delete: (key) async {
            if (shouldFail) throw StateError('hive delete failed');
            store.remove(key);
          },
          onDeleteError: (id, err) => errors.add((id, err)),
        );

        // Проход не упал, ошибка зафиксирована, исходник исключён из отправки.
        expect(errors.length, 1);
        expect(errors.single.$1, original.localId);
        expect(store.containsKey(original.localId), isTrue);
        expect(firstSnapshot.map((d) => d.localId), [replacement.localId]);

        // На следующем цикле удаление проходит успешно.
        shouldFail = false;
        final secondSnapshot = await coordinator.prepareOutboxSnapshot(
          snapshot: () => store.values.toList(),
          containsKey: store.containsKey,
          delete: (key) async => store.remove(key),
        );
        expect(store.keys, [replacement.localId]);
        expect(secondSnapshot.map((d) => d.localId), [replacement.localId]);
      },
    );

    test(
      'замена не попадает в отправку, если не удалось ни удалить исходник, ни сохранить отметку',
      () async {
        final coordinator = PendingRepairSwapCoordinator();
        final original = _draft();
        final replacement = original.withoutComponent();
        final store = <String, PendingRepair>{
          original.localId: original,
          replacement.localId: replacement,
        };
        var allowPersist = false;

        final blockedSnapshot = await coordinator.prepareOutboxSnapshot(
          snapshot: () => store.values.toList(),
          containsKey: store.containsKey,
          delete: (_) async => throw StateError('delete failed'),
          persistSuperseded: (_) async => allowPersist,
        );
        expect(blockedSnapshot, isEmpty);

        // Как только отметка зафиксировалась на диске, замена может уехать.
        allowPersist = true;
        final allowedSnapshot = await coordinator.prepareOutboxSnapshot(
          snapshot: () => store.values.toList(),
          containsKey: store.containsKey,
          delete: (_) async => throw StateError('delete failed'),
          persistSuperseded: (_) async => allowPersist,
        );
        expect(allowedSnapshot.map((d) => d.localId), [replacement.localId]);
      },
    );

    test(
      'ошибка замены не оставляет непойманного Future и освобождает _inFlight',
      () async {
        final unhandled = <Object>[];
        await runZonedGuarded(
          () async {
            final coordinator = PendingRepairSwapCoordinator();
            final original = _draft();
            final gate = Completer<void>();
            var attempts = 0;

            Future<PendingRepair?> runAttempt({required bool fail}) {
              return coordinator.recreateWithoutComponent(
                original,
                performSwap: () async {
                  attempts++;
                  await gate.future;
                  if (fail) throw StateError('io failed');
                  return original.withoutComponent();
                },
                syncAfterSwap: () async {},
              );
            }

            final first = runAttempt(fail: true);
            final second = runAttempt(fail: true);
            expect(identical(first, second), isTrue);

            gate.complete();
            await expectLater(first, throwsA(isA<StateError>()));
            await expectLater(second, throwsA(isA<StateError>()));
            expect(attempts, 1);

            // После сбоя повторный вызов должен пойти заново, а не вернуть
            // упавший кэшированный Future.
            final retried = await coordinator.recreateWithoutComponent(
              original,
              performSwap: () async {
                attempts++;
                return original.withoutComponent();
              },
              syncAfterSwap: () async {},
            );
            expect(attempts, 2);
            expect(
              retried!.localId,
              PendingRepair.withoutComponentId(original.localId),
            );

            await Future<void>.delayed(Duration.zero);
          },
          (error, _) {
            unhandled.add(error);
          },
        );

        expect(unhandled, isEmpty);
      },
    );

    test('не пересоздаёт черновик, у которого уже есть serverUuid', () async {
      final coordinator = PendingRepairSwapCoordinator();
      final created = _draft(serverUuid: 'srv-1');
      var swapCalled = false;
      var syncCalled = false;

      final result = await coordinator.recreateWithoutComponent(
        created,
        performSwap: () async {
          swapCalled = true;
          return created.withoutComponent();
        },
        syncAfterSwap: () async {
          syncCalled = true;
        },
      );

      expect(result!.localId, created.localId);
      expect(swapCalled, isFalse);
      expect(syncCalled, isFalse);
    });

    test(
      'прямой POST: карточка может дождаться его окончания',
      () async {
        final coordinator = PendingRepairSwapCoordinator();
        expect(coordinator.directSubmitDone('draft-1'), isNull);

        coordinator.beginDirectSubmit('draft-1');
        expect(coordinator.isDirectSubmitting('draft-1'), isTrue);
        final done = coordinator.directSubmitDone('draft-1');
        expect(done, isNotNull);
        var finished = false;
        unawaited(done!.then((_) => finished = true));
        await Future<void>.delayed(Duration.zero);
        expect(finished, isFalse);

        coordinator.endDirectSubmit('draft-1');
        await done;
        expect(finished, isTrue);
        expect(coordinator.isDirectSubmitting('draft-1'), isFalse);
        expect(coordinator.directSubmitDone('draft-1'), isNull);
        // Повторное снятие без пометки ничего не ломает.
        coordinator.endDirectSubmit('draft-1');
      },
    );
  });

  group('DataProvider pending repair coordination', () {
    late Directory dir;
    late DataProvider provider;

    User makeUser(String username, String uuid) =>
        User(username: username, role: 'walker')..uuid = uuid;

    setUpAll(() {
      Hive.registerAdapter(UserAdapter(), override: true);
      Hive.registerAdapter(PendingRepairAdapter(), override: true);
      Hive.registerAdapter(PendingRepairUpdateAdapter(), override: true);
      Hive.registerAdapter(RepairAdapter(), override: true);
      Hive.registerAdapter(RepairConsumptionAdapter(), override: true);
      Hive.registerAdapter(RepairNormItemAdapter(), override: true);
      Hive.registerAdapter(RepairPhotoAdapter(), override: true);
    });

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('draft_swap_provider');
      Hive.init(dir.path);
      provider = await testDataProvider();
      GlobalState.dataProvider = provider;
      GlobalState.authUser = null;
    });

    tearDown(() async {
      GlobalState.authUser = null;
      await Hive.close();
      await dir.delete(recursive: true);
    });

    test(
      'addPendingRepair фиксирует владельца до ожидания замка даже при немедленном выходе',
      () async {
        final userA = makeUser('userA', 'uuid-a');
        final userB = makeUser('userB', 'uuid-b');
        GlobalState.authUser = userA;

        // Ставим запись в очередь и синхронно выходим из аккаунта, пока она
        // ждёт замок.
        final saving = provider.addPendingRepair(_draft(localId: 'draft-a'));
        GlobalState.authUser = null;
        await saving;

        final stored = provider.pendingRepairBox.get('draft-a');
        expect(stored, isNotNull);
        expect(stored!.ownerUuid, 'uuid-a');
        expect(stored.ownerServer, testServer);

        // Следующий пользователь на том же сервере НЕ видит чужой черновик.
        GlobalState.authUser = userB;
        expect(provider.isMine(stored), isFalse);
        expect(provider.pendingRepairs, isEmpty);
      },
    );

    test(
      'оборванная замена скрывает исходник, блокирует его правку и чистится на старте',
      () async {
        final user = makeUser('userA', 'uuid-a');
        GlobalState.authUser = user;

        final original = _draft(
          localId: 'draft-old',
          ownerUuid: user.uuid,
          ownerServer: testServer,
          photoPaths: const ['/tmp/old.jpg'],
        );
        final replacement = original.withoutComponent();
        await provider.pendingRepairBox.put(original.localId, original);
        await provider.pendingRepairBox.put(replacement.localId, replacement);

        // До восстановления в списке видна только замена, исходник скрыт.
        expect(provider.pendingRepairs.map((d) => d.localId), [
          replacement.localId,
        ]);

        // Попытка обновить заменённый исходник отклоняется.
        final updated = await provider.updatePendingRepair(
          original.localId,
          (current) => current.copyWith(comment: 'Потерянная правка'),
        );
        expect(updated, isFalse);
        expect(
          provider.pendingRepairBox.get(original.localId)!.comment,
          original.comment,
        );

        // Прикрепление снимка к исходнику перенаправляется в замену.
        final attachResult = await provider.attachPhotoToPendingRepair(
          original.localId,
          '/tmp/new.jpg',
        );
        expect(attachResult.outcome, DraftPhotoAttachOutcome.attachedToDraft);
        expect(attachResult.draftLocalId, replacement.localId);
        expect(
          provider.pendingRepairBox.get(replacement.localId)!.photoPaths,
          ['/tmp/old.jpg', '/tmp/new.jpg'],
        );

        // Восстановление на старте убирает остаток исходника из бокса.
        await provider.recoverInterruptedDraftSwaps();
        expect(
            provider.pendingRepairBox.containsKey(original.localId), isFalse);
        expect(
          provider.pendingRepairBox.containsKey(replacement.localId),
          isTrue,
        );
      },
    );

    test(
      'снимок, добавленный до завершения отправки, переносится в photosOnly-правку без потери',
      () async {
        final user = makeUser('userA', 'uuid-a');
        GlobalState.authUser = user;

        final snapshotWithoutPhoto = _draft(
          localId: 'draft-race-1',
          serverUuid: 'srv-1',
          photoPaths: const [],
          ownerUuid: user.uuid,
          ownerServer: testServer,
        );
        await provider.addPendingRepair(snapshotWithoutPhoto);

        // Пока фоновая отправка создавала ремонт, камера прикрепила кадр.
        final attach = await provider.attachPhotoToPendingRepair(
          snapshotWithoutPhoto.localId,
          '/tmp/fresh.jpg',
        );
        expect(attach.outcome, DraftPhotoAttachOutcome.attachedToDraft);

        // Завершение по старому снимку без фото переносит снимок в
        // photosOnly-запись созданного ремонта (без лишнего PATCH полей).
        final completed = await provider.completePendingRepair(
          snapshotWithoutPhoto,
        );
        expect(completed, isFalse);
        expect(
          provider.pendingRepairBox.containsKey(snapshotWithoutPhoto.localId),
          isFalse,
        );
        final queued = provider.pendingUpdateFor('srv-1');
        expect(queued, isNotNull);
        expect(queued!.photosOnly, isTrue);
        expect(queued.photoPaths, ['/tmp/fresh.jpg']);
      },
    );

    test(
      'поздний снимок по старому ID находит замену даже после удаления исходника',
      () async {
        final user = makeUser('userA', 'uuid-a');
        GlobalState.authUser = user;

        final original = _draft(
          localId: 'draft-gone-old',
          ownerUuid: user.uuid,
          ownerServer: testServer,
          photoPaths: const ['/tmp/old.jpg'],
        );
        final replacement = original.withoutComponent();
        // Исходник уже удалён, в боксе лежит только замена.
        await provider.pendingRepairBox.put(replacement.localId, replacement);

        final attach = await provider.attachPhotoToPendingRepair(
          original.localId,
          '/tmp/late-after-swap.jpg',
        );
        expect(attach.outcome, DraftPhotoAttachOutcome.attachedToDraft);
        expect(attach.draftLocalId, replacement.localId);
        expect(
          provider.pendingRepairBox.get(replacement.localId)!.photoPaths,
          ['/tmp/old.jpg', '/tmp/late-after-swap.jpg'],
        );
      },
    );

    test(
      'снимок, сохранённый после удаления отправленного черновика, переходит в photosOnly-правку',
      () async {
        final user = makeUser('userA', 'uuid-a');
        GlobalState.authUser = user;

        final draft = _draft(
          localId: 'draft-race-2',
          serverUuid: 'srv-2',
          photoPaths: const [],
          ownerUuid: user.uuid,
          ownerServer: testServer,
        );
        await provider.addPendingRepair(draft);
        final serverRepair = Repair(
          id: 42,
          uuid: 'srv-2',
          status: RepairStatuses.open,
          equipmentUuid: 'eq-1',
          equipmentName: 'Компрессор',
          createdAt: DateTime(2026, 11, 29, 10),
          startedAt: DateTime(2026, 11, 29, 10),
          comment: 'Шум подшипника',
        );
        await provider.repairBox.put(serverRepair.uuid, serverRepair);

        // Фоновая отправка успела завершить и удалить черновик.
        final completed = await provider.completePendingRepair(
          draft,
          serverRepair: serverRepair,
        );
        expect(completed, isTrue);
        expect(provider.pendingRepairBox.containsKey(draft.localId), isFalse);

        // Камера/диск закончили сохранение файла уже после удаления черновика.
        final attach = await provider.attachPhotoToPendingRepair(
          draft.localId,
          '/tmp/late.jpg',
        );
        expect(
          attach.outcome,
          DraftPhotoAttachOutcome.queuedForServerRepair,
        );
        expect(attach.serverUuid, 'srv-2');

        final queuedUpdate = provider.pendingUpdateFor('srv-2');
        expect(queuedUpdate, isNotNull);
        expect(queuedUpdate!.repairId, 42);
        expect(queuedUpdate.photosOnly, isTrue);
        expect(queuedUpdate.photoPaths, ['/tmp/late.jpg']);
        expect(queuedUpdate.ownerUuid, user.uuid);
        expect(queuedUpdate.ownerServer, testServer);
      },
    );

    PendingRepairUpdate handoffUpdate({
      required String sourceDraftLocalId,
      List<String> photoPaths = const [],
    }) =>
        PendingRepairUpdate(
          repairUuid: 'srv-del',
          repairId: 7,
          equipmentName: 'Компрессор',
          baseStatus: RepairStatuses.open,
          createdAt: DateTime(2026, 11, 30, 10),
          comment: 'Перенесённая правка',
          photoPaths: photoPaths,
          ownerUuid: 'uuid-a',
          ownerServer: testServer,
          sourceDraftLocalId: sourceDraftLocalId,
        );

    test(
      'удаление перенесённой правки перепроверяет запись уже после замка',
      () async {
        GlobalState.authUser = makeUser('userA', 'uuid-a');
        final source = _draft(
          localId: 'draft-del-1',
          ownerUuid: 'uuid-a',
          ownerServer: testServer,
        );
        await provider.pendingRepairBox.put(source.localId, source);
        final update = handoffUpdate(sourceDraftLocalId: source.localId);
        final key = provider.updateKeyOf(update);
        await provider.pendingRepairUpdateBox.put(key, update);

        var checkedAfterSettle = false;
        final deleted = await provider.deletePendingRepairUpdate(
          update.repairUuid,
          key: key,
          stillDeletable: (current) {
            // Условие зовётся после того, как исходный черновик улажен, —
            // то есть по записи, перечитанной уже после ожидания замка.
            checkedAfterSettle =
                !provider.pendingRepairBox.containsKey(source.localId);
            return false;
          },
        );

        expect(checkedAfterSettle, isTrue);
        // Условие не выполнено — запись (например, с новым снимком) цела.
        expect(deleted, isFalse);
        expect(provider.pendingRepairUpdateBox.containsKey(key), isTrue);
      },
    );

    test(
      'удаление без условия убирает перенесённую правку и её исходник',
      () async {
        GlobalState.authUser = makeUser('userA', 'uuid-a');
        final source = _draft(
          localId: 'draft-del-2',
          ownerUuid: 'uuid-a',
          ownerServer: testServer,
        );
        await provider.pendingRepairBox.put(source.localId, source);
        final update = handoffUpdate(sourceDraftLocalId: source.localId);
        final key = provider.updateKeyOf(update);
        await provider.pendingRepairUpdateBox.put(key, update);

        final deleted = await provider.deletePendingRepairUpdate(
          update.repairUuid,
          key: key,
        );

        expect(deleted, isTrue);
        expect(provider.pendingRepairUpdateBox.containsKey(key), isFalse);
        expect(provider.pendingRepairBox.containsKey(source.localId), isFalse);
      },
    );

    PendingRepairUpdate photoUpdate({
      required List<String> photoPaths,
      bool photosOnly = true,
      String comment = 'Шум подшипника',
    }) =>
        PendingRepairUpdate(
          repairUuid: 'srv-photo',
          repairId: 7,
          equipmentName: 'Компрессор',
          baseStatus: RepairStatuses.open,
          createdAt: DateTime(2026, 12, 1, 10),
          comment: comment,
          photoPaths: photoPaths,
          photosOnly: photosOnly,
          ownerUuid: 'uuid-a',
          ownerServer: testServer,
        );

    test(
      'снимок, принятый сервером напрямую, убирается из очереди; правка '
      'только ради него снимается целиком',
      () async {
        final user = makeUser('userA', 'uuid-a');
        GlobalState.authUser = user;
        await provider.userBox.put('auth_user', user);
        final only = photoUpdate(photoPaths: const ['/tmp/only.jpg']);
        final key = provider.updateKeyOf(only);
        await provider.pendingRepairUpdateBox.put(key, only);

        await provider.dropUploadedRepairPhoto('srv-photo', '/tmp/only.jpg');
        expect(provider.pendingRepairUpdateBox.containsKey(key), isFalse);

        // В правке есть и поля формы — остаётся, без этого снимка.
        final withForm = photoUpdate(
          photoPaths: const ['/tmp/a.jpg', '/tmp/b.jpg'],
          photosOnly: false,
        );
        await provider.pendingRepairUpdateBox.put(key, withForm);
        await provider.dropUploadedRepairPhoto('srv-photo', '/tmp/a.jpg');
        expect(
          provider.pendingRepairUpdateBox.get(key)!.photoPaths,
          ['/tmp/b.jpg'],
        );
      },
    );

    test(
      'фото в стоящую правку не трогает её поля, ключ и тело запроса',
      () async {
        final user = makeUser('userA', 'uuid-a');
        GlobalState.authUser = user;
        await provider.userBox.put('auth_user', user);
        // Сохранён комментарий А, ключ и тело PATCH уже собраны.
        final saved = photoUpdate(
          photoPaths: const [],
          photosOnly: false,
          comment: 'А',
        ).frozen(key: 'key-a', body: '{"comment":"А"}');
        final key = provider.updateKeyOf(saved);
        await provider.pendingRepairUpdateBox.put(key, saved);

        // Обходчик набрал «Б» без сохранения и добавил фото: в очередь уходит
        // только снимок.
        expect(
          await provider.addPhotoToQueuedRepairUpdate(
            'srv-photo',
            addPath: '/tmp/new.jpg',
          ),
          isTrue,
        );

        final stored = provider.pendingRepairUpdateBox.get(key)!;
        expect(stored.photoPaths, ['/tmp/new.jpg']);
        expect(stored.comment, 'А');
        expect(stored.mutationKey, 'key-a');
        expect(stored.requestBody, '{"comment":"А"}');
        expect(stored.photosOnly, isFalse);
      },
    );

    test('правки в очереди нет — добавление фото решает карточка', () async {
      final user = makeUser('userA', 'uuid-a');
      GlobalState.authUser = user;
      await provider.userBox.put('auth_user', user);
      expect(
        await provider.addPhotoToQueuedRepairUpdate(
          'srv-none',
          addPath: '/tmp/x.jpg',
        ),
        isFalse,
      );
    });

    test('отклонённый сервером снимок остаётся в очереди с причиной', () async {
      final user = makeUser('userA', 'uuid-a');
      GlobalState.authUser = user;
      await provider.userBox.put('auth_user', user);
      final update = photoUpdate(photoPaths: const ['/tmp/big.jpg']);
      final key = provider.updateKeyOf(update);
      await provider.pendingRepairUpdateBox.put(key, update);

      await provider.markRepairPhotoRejected(
        'srv-photo',
        '/tmp/big.jpg',
        'Снимок больше допустимого размера',
      );

      final stored = provider.pendingRepairUpdateBox.get(key)!;
      expect(stored.photoPaths, ['/tmp/big.jpg']);
      expect(stored.photoErrors['/tmp/big.jpg'],
          'Снимок больше допустимого размера');
      expect(stored.kind, RepairConflictKind.photosRejected);
    });

    test(
      'правка А, сохранённая после входа Б, не трогает правку Б того же '
      'ремонта; снимок по закреплённому владельцу ложится к А (ревью '
      '01.12.2026)',
      () async {
        GlobalState.authUser = makeUser('userA', 'uuid-a');
        final stampA = provider.queueStamp();
        GlobalState.authUser = makeUser('userB', 'uuid-b');
        PendingRepairUpdate edit(String comment) => PendingRepairUpdate(
              repairUuid: 'r-1',
              repairId: 1,
              equipmentName: 'Насос',
              baseStatus: RepairStatuses.open,
              createdAt: DateTime(2026, 12, 1),
              comment: comment,
              consumptions: const [],
              submitForReview: false,
            );
        // Правка Б — под ключом прошлой версии (только uuid ремонта).
        final editB = edit('Б')
          ..ownerUuid = 'uuid-b'
          ..ownerServer = API.baseUrl;
        await provider.pendingRepairUpdateBox.put('r-1', editB);

        final editA = edit('А')
          ..ownerUuid = stampA.owner
          ..ownerServer = stampA.server;
        await provider.savePendingRepairUpdate(editA);

        expect(provider.pendingUpdateFor('r-1')?.comment, 'Б');
        expect(provider.pendingUpdateFor('r-1', stamp: stampA)?.comment, 'А');

        await provider.addPhotoToQueuedRepairUpdate(
          'r-1',
          addPath: '/tmp/a.jpg',
          stamp: stampA,
        );
        expect(
          provider.pendingUpdateFor('r-1', stamp: stampA)?.photoPaths,
          ['/tmp/a.jpg'],
        );
        expect(provider.pendingUpdateFor('r-1')?.photoPaths, isEmpty);
      },
    );

    test(
      'ручной перенос черновика восстанавливаем: правка ссылается на '
      'исходник, исходник удалён (ревью 01.12.2026)',
      () async {
        GlobalState.authUser = makeUser('userA', 'uuid-a');
        final draft = _draft(
          localId: 'draft-manual',
          photoPaths: const [],
          ownerUuid: 'uuid-a',
          ownerServer: API.baseUrl,
        );
        await provider.addPendingRepair(draft);
        final target = Repair(
          id: 7,
          uuid: 'srv-7',
          status: RepairStatuses.open,
          equipmentUuid: 'eq-1',
          equipmentName: 'Компрессор',
          createdAt: DateTime(2026, 11, 29, 10),
          startedAt: DateTime(2026, 11, 29, 10),
          comment: 'Было',
        );

        await provider.transferDraftToRepair(draft, target);

        final update = provider.pendingUpdateFor('srv-7');
        expect(update?.sourceDraftLocalId, 'draft-manual');
        expect(
          provider.pendingRepairBox.containsKey('draft-manual'),
          isFalse,
        );
      },
    );

    test(
      'ручной перенос черновика А со сменой на Б во время ожидания прошлого '
      'переноса не смешивает данные А в правку Б (ревью 01.12.2026)',
      () async {
        GlobalState.authUser = makeUser('userA', 'uuid-a');
        final stampA = provider.queueStamp();

        // У А уже есть незавершённый прошлый перенос в srv-7 и новый черновик.
        final prevDraftA = _draft(
          localId: 'prev-a',
          photoPaths: const [],
          ownerUuid: 'uuid-a',
          ownerServer: API.baseUrl,
        ).copyWith(comment: 'Старый черновик А');
        final draftA = _draft(
          localId: 'draft-a',
          photoPaths: const [],
          ownerUuid: 'uuid-a',
          ownerServer: API.baseUrl,
        ).copyWith(comment: 'Комментарий А');
        await provider.addPendingRepair(prevDraftA);
        await provider.addPendingRepair(draftA);
        await provider.savePendingRepairUpdate(
          PendingRepairUpdate(
            repairUuid: 'srv-7',
            repairId: 7,
            equipmentName: 'Компрессор',
            baseStatus: RepairStatuses.open,
            createdAt: DateTime(2026, 11, 29, 9),
            comment: 'Правка А',
            sourceDraftLocalId: 'prev-a',
            ownerUuid: 'uuid-a',
            ownerServer: API.baseUrl,
          ),
        );

        // У Б по тому же ремонту лежит своя правка.
        await provider.savePendingRepairUpdate(
          PendingRepairUpdate(
            repairUuid: 'srv-7',
            repairId: 7,
            equipmentName: 'Компрессор',
            baseStatus: RepairStatuses.open,
            createdAt: DateTime(2026, 11, 29, 9, 30),
            comment: 'Правка Б',
            ownerUuid: 'uuid-b',
            ownerServer: API.baseUrl,
          ),
        );

        final target = Repair(
          id: 7,
          uuid: 'srv-7',
          status: RepairStatuses.open,
          equipmentUuid: 'eq-1',
          equipmentName: 'Компрессор',
          createdAt: DateTime(2026, 11, 29, 10),
          startedAt: DateTime(2026, 11, 29, 10),
          comment: 'На сервере',
        );

        // Начинаем перенос под А и сразу переключаемся на Б, пока ждёт
        // ensureHandoffSourceSettled('prev-a').
        final transferring = provider.transferDraftToRepair(draftA, target);
        GlobalState.authUser = makeUser('userB', 'uuid-b');
        await provider.ensureAccountScope('uuid-b');
        await transferring;

        // Правка Б осталась нетронутой.
        final updateB = provider.pendingUpdateFor('srv-7');
        expect(updateB?.ownerUuid, 'uuid-b');
        expect(updateB?.comment, 'Правка Б');
        expect(updateB?.sourceDraftLocalId, isNull);

        // Данные А легли строго в правку А, оба исходных черновика А удалены.
        final updateA = provider.pendingUpdateFor('srv-7', stamp: stampA);
        expect(updateA?.ownerUuid, 'uuid-a');
        expect(updateA?.comment, 'Правка А\nКомментарий А');
        expect(updateA?.sourceDraftLocalId, 'draft-a');
        expect(provider.pendingRepairBox.containsKey('prev-a'), isFalse);
        expect(provider.pendingRepairBox.containsKey('draft-a'), isFalse);
      },
    );
  });

  group('End-to-end repair outbox synchronization', () {
    late Directory dir;
    late DataProvider provider;
    late HttpServer server;
    late String previousBaseUrl;

    Map<String, dynamic> repairJson({
      required String uuid,
      int id = 101,
      String status = 'open',
      String comment = 'Шум подшипника',
      List<Map<String, dynamic>> consumptions = const [],
    }) =>
        {
          'id': id,
          'uuid': uuid,
          'status': status,
          'equipment_uuid': 'eq-1',
          'equipment_name': 'Компрессор',
          'created_at': '2026-11-29T10:00:00Z',
          'started_at': '2026-11-29T10:00:00Z',
          'comment': comment,
          'actual_consumptions': consumptions,
          'photos': const [],
        };

    Future<File> writeTempPhoto(String name) async {
      final file = File('${dir.path}/$name');
      await file.writeAsBytes(Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xD9]));
      return file;
    }

    setUpAll(() {
      Hive.registerAdapter(UserAdapter(), override: true);
      Hive.registerAdapter(PendingRepairAdapter(), override: true);
      Hive.registerAdapter(PendingRepairUpdateAdapter(), override: true);
      Hive.registerAdapter(RepairAdapter(), override: true);
      Hive.registerAdapter(RepairConsumptionAdapter(), override: true);
      Hive.registerAdapter(RepairNormItemAdapter(), override: true);
      Hive.registerAdapter(RepairPhotoAdapter(), override: true);
    });

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('outbox_e2e');
      Hive.init(dir.path);
      provider = await testDataProvider();
      previousBaseUrl = API.baseUrl;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      API.baseUrl = 'http://127.0.0.1:${server.port}';
      API.retryConnectionNow();
      GlobalState.dataProvider = provider;
      final user = User(username: 'walker1', role: 'walker')
        ..uuid = 'uuid-1'
        ..JWTToken = 'test-jwt';
      GlobalState.authUser = user;
      await provider.userBox.put('auth_user', user);
    });

    tearDown(() async {
      RepairPhotoFiles.readOverrideForTest = null;
      await server.close(force: true);
      API.baseUrl = previousBaseUrl;
      API.retryConnectionNow();
      GlobalState.authUser = null;
      await Hive.close();
      await dir.delete(recursive: true);
    });

    test(
      'правка, сохранённая во время прохода, уходит новой формой, а не '
      'подготовленным заранее телом',
      () async {
        PendingRepairUpdate edit(String repairUuid, String comment) =>
            PendingRepairUpdate(
              repairUuid: repairUuid,
              repairId: 101,
              equipmentName: 'Компрессор',
              baseStatus: RepairStatuses.open,
              createdAt: DateTime(2026, 12, 1, 10),
              comment: comment,
              ownerUuid: 'uuid-1',
              ownerServer: API.baseUrl,
            );
        final first = edit('srv-1', 'Первый');
        // У второй правки ключ и тело уже собраны прошлым проходом.
        final second = edit('srv-2', 'Старый').frozen(
          key: 'old-key',
          body: jsonEncode({'comment': 'Старый'}),
        );
        final secondKey = provider.updateKeyOf(second);
        await provider.pendingRepairUpdateBox
            .put(provider.updateKeyOf(first), first);
        await provider.pendingRepairUpdateBox.put(secondKey, second);

        final bodies = <String, String>{};
        server.listen((req) async {
          final body = await utf8.decoder.bind(req).join();
          final uuid = req.uri.pathSegments.last;
          if (req.method == 'PATCH') {
            bodies[uuid] = body;
            if (uuid == 'srv-1') {
              // Пока уходит первый ремонт, обходчик сохраняет во втором новую
              // форму — сохранение сбрасывает готовое тело.
              final stored = provider.pendingRepairUpdateBox.get(secondKey)!;
              await provider.pendingRepairUpdateBox.put(
                secondKey,
                stored.copyWith(comment: 'Новый'),
              );
            }
          }
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode(repairJson(uuid: uuid)));
          await req.response.close();
        });

        await provider.syncPendingRepairUpdates();

        expect(bodies['srv-2'], contains('Новый'));
        expect(bodies['srv-2'], isNot(contains('Старый')));
      },
    );

    test(
      'поздний снимок после отправки черновика загружается без PATCH полей',
      () async {
        final requests = <String>[];
        server.listen((req) async {
          requests.add('${req.method} ${req.uri.path}');
          if (req.method == 'POST' && req.uri.path == '/v1/repairs/') {
            req.response
              ..statusCode = 201
              ..headers.contentType = ContentType.json
              ..write(jsonEncode(repairJson(uuid: 'srv-photo-only')));
            await req.response.close();
            return;
          }
          if (req.method == 'POST' &&
              req.uri.path == '/v1/repairs/srv-photo-only/photos') {
            req.response
              ..statusCode = 201
              ..headers.contentType = ContentType.json
              ..write(jsonEncode([
                {
                  'uuid': 'ph-1',
                  'url': 'https://example.local/ph-1.jpg',
                  'order': 1,
                },
              ]));
            await req.response.close();
            return;
          }
          req.response.statusCode = 500;
          await req.response.close();
        });

        final draft = _draft(
          localId: 'draft-po-1',
          photoPaths: const [],
          ownerUuid: 'uuid-1',
          ownerServer: API.baseUrl,
        );
        await provider.addPendingRepair(draft);
        expect(await provider.syncPendingRepairs(), 1);
        expect(provider.pendingRepairBox.containsKey(draft.localId), isFalse);

        final photoFile = await writeTempPhoto('late_po.jpg');
        final attach = await provider.attachPhotoToPendingRepair(
          draft.localId,
          photoFile.path,
        );
        expect(attach.outcome, DraftPhotoAttachOutcome.queuedForServerRepair);
        expect(provider.pendingUpdateFor('srv-photo-only')!.photosOnly, isTrue);

        expect(await provider.syncPendingRepairUpdates(), 1);
        expect(provider.pendingUpdateFor('srv-photo-only'), isNull);
        expect(await photoFile.exists(), isFalse);
        // Только создание ремонта и загрузка фото — НИ ОДНОГО PATCH полей.
        expect(requests, [
          'POST /v1/repairs/',
          'POST /v1/repairs/srv-photo-only/photos',
        ]);
      },
    );

    test(
      'свежий комментарий и расход, сохранённые во время PATCH черновика, не стираются',
      () async {
        final patchStarted = Completer<void>();
        final releasePatch = Completer<void>();
        server.listen((req) async {
          if (req.method == 'PATCH' && req.uri.path == '/v1/repairs/srv-edit') {
            if (!patchStarted.isCompleted) patchStarted.complete();
            await releasePatch.future;
            req.response
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..write(jsonEncode(repairJson(
                uuid: 'srv-edit',
                comment: 'Версия 1',
              )));
            await req.response.close();
            return;
          }
          req.response.statusCode = 404;
          await req.response.close();
        });

        final draft = _draft(
          localId: 'draft-edit-race',
          serverUuid: 'srv-edit',
          photoPaths: const [],
          ownerUuid: 'uuid-1',
          ownerServer: API.baseUrl,
        ).freezeCreate().copyWith(comment: 'Версия 1');
        await provider.addPendingRepair(draft);

        final syncing = provider.syncPendingRepairs();
        await patchStarted.future;

        // Пока сервер обрабатывает PATCH с «Версия 1», обходчик сохраняет
        // «Версия 2» с расходом.
        final saved = await provider.saveDraftOrQueueServerUpdate(
          localId: draft.localId,
          comment: 'Версия 2',
          consumptions: [
            RepairConsumption(
              sparePartUuid: 'sp-1',
              sparePartName: 'Сальник',
              quantity: 3,
            ),
          ],
          submitForReview: false,
        );
        expect(saved.outcome, DraftSaveOutcome.savedToDraft);

        releasePatch.complete();
        await syncing;

        // Черновик завершён, а свежая правка перенесена в очередь ремонта.
        expect(provider.pendingRepairBox.containsKey(draft.localId), isFalse);
        final queued = provider.pendingUpdateFor('srv-edit');
        expect(queued, isNotNull);
        expect(queued!.photosOnly, isFalse);
        expect(queued.comment, 'Версия 2');
        expect(queued.consumptions.single.sparePartUuid, 'sp-1');
        expect(queued.consumptions.single.quantity, 3);
      },
    );

    test(
      'фото, добавленное во время перевода на рассмотрение, сохраняется с отказом без цикла 409',
      () async {
        final patchStarted = Completer<void>();
        final releasePatch = Completer<void>();
        var requestCount = 0;
        server.listen((req) async {
          requestCount++;
          if (req.method == 'PATCH' &&
              req.uri.path == '/v1/repairs/srv-review') {
            if (!patchStarted.isCompleted) patchStarted.complete();
            await releasePatch.future;
            req.response
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..write(jsonEncode(repairJson(
                uuid: 'srv-review',
                status: RepairStatuses.underReview,
              )));
            await req.response.close();
            return;
          }
          req.response.statusCode = 409;
          await req.response.close();
        });

        final draft = _draft(
          localId: 'draft-review-photo',
          serverUuid: 'srv-review',
          photoPaths: const [],
          ownerUuid: 'uuid-1',
          ownerServer: API.baseUrl,
        ).freezeCreate().copyWith(submitForReview: true);
        await provider.addPendingRepair(draft);

        final syncing = provider.syncPendingRepairs();
        await patchStarted.future;

        final photoFile = await writeTempPhoto('during_submit.jpg');
        await provider.attachPhotoToPendingRepair(
          draft.localId,
          photoFile.path,
        );

        releasePatch.complete();
        await syncing;

        // Файл цел, правка помечена photosRejected и больше не долбит сервер.
        expect(await photoFile.exists(), isTrue);
        final queued = provider.pendingUpdateFor('srv-review');
        expect(queued, isNotNull);
        expect(queued!.photosOnly, isTrue);
        expect(queued.isRejected, isTrue);
        expect(queued.kind, RepairConflictKind.photosRejected);
        expect(queued.lastError, RepairCardStrings.photosAfterSubmit);
        expect(queued.photoPaths, [photoFile.path]);

        final countBefore = requestCount;
        await provider.syncPendingRepairs();
        await provider.syncPendingRepairUpdates();
        expect(requestCount, countBefore);
      },
    );

    test(
      'dropDeliveredRepairSubmissions не удаляет неотправленные фото отклонённого черновика',
      () async {
        server.listen((req) async {
          if (req.method == 'GET' && req.uri.path == '/v1/repairs/srv-drop') {
            req.response
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..write(jsonEncode(repairJson(
                uuid: 'srv-drop',
                status: RepairStatuses.underReview,
                comment: 'Шум подшипника',
              )));
            await req.response.close();
            return;
          }
          req.response.statusCode = 404;
          await req.response.close();
        });

        final photoFile = await writeTempPhoto('unsent_drop.jpg');
        final draft = _draft(
          localId: 'draft-drop-photos',
          serverUuid: 'srv-drop',
          photoPaths: [photoFile.path],
          ownerUuid: 'uuid-1',
          ownerServer: API.baseUrl,
        )
            .freezeCreate()
            .copyWith(submitForReview: true)
            .markRejected(reason: 'Ремонт уже на рассмотрении');
        await provider.addPendingRepair(draft);

        await provider.dropDeliveredRepairSubmissions();

        expect(await photoFile.exists(), isTrue);
        expect(provider.pendingRepairBox.containsKey(draft.localId), isFalse);
        final queued = provider.pendingUpdateFor('srv-drop');
        expect(queued, isNotNull);
        expect(queued!.photosOnly, isTrue);
        expect(queued.isRejected, isTrue);
        expect(queued.kind, RepairConflictKind.photosRejected);
        expect(queued.lastError, RepairCardStrings.photosAfterSubmit);
        expect(queued.photoPaths, [photoFile.path]);
      },
    );

    test(
      'пустой список [] от uploadRepairPhotos помечает отказ, не блокируя другие фото, а ioError сохраняет путь',
      () async {
        var uploadCalls = 0;
        server.listen((req) async {
          if (req.method == 'POST' &&
              req.uri.path == '/v1/repairs/srv-empty/photos') {
            uploadCalls++;
            req.response
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..write(
                uploadCalls == 1
                    ? '[]'
                    : jsonEncode([
                        {
                          'uuid': 'ph-good',
                          'url': 'https://example.local/ph-good.jpg',
                          'order': 1,
                        },
                      ]),
              );
            await req.response.close();
            return;
          }
          req.response.statusCode = 500;
          await req.response.close();
        });

        final badFile = await writeTempPhoto('unconfirmed.jpg');
        final goodFile = await writeTempPhoto('confirmed.jpg');
        await provider.savePendingRepairUpdate(PendingRepairUpdate(
          repairUuid: 'srv-empty',
          repairId: 55,
          equipmentName: 'Компрессор',
          baseStatus: RepairStatuses.open,
          createdAt: DateTime(2026, 11, 29, 10),
          photoPaths: [badFile.path, goodFile.path],
          ownerUuid: 'uuid-1',
          ownerServer: API.baseUrl,
          photosOnly: true,
        ));

        await provider.syncPendingRepairUpdates();
        expect(await goodFile.exists(), isFalse);
        expect(await badFile.exists(), isTrue);
        final rejected = provider.pendingUpdateFor('srv-empty')!;
        expect(rejected.isRejected, isTrue);
        expect(rejected.kind, RepairConflictKind.photosRejected);
        expect(rejected.lastError, PhotoUploadRejectedException.defaultMessage);
        expect(rejected.photoPaths, [badFile.path]);

        // Повторный проход больше не зацикливается на отклонённом снимке.
        final callsBefore = uploadCalls;
        await provider.syncPendingRepairUpdates();
        expect(uploadCalls, callsBefore);

        // Временная ошибка чтения на другой записи не вычёркивает путь и не
        // помечает её окончательно отклонённой.
        final ioFile = await writeTempPhoto('io_busy.jpg');
        await provider.savePendingRepairUpdate(PendingRepairUpdate(
          repairUuid: 'srv-io',
          repairId: 56,
          equipmentName: 'Компрессор',
          baseStatus: RepairStatuses.open,
          createdAt: DateTime(2026, 11, 29, 10),
          photoPaths: [ioFile.path],
          ownerUuid: 'uuid-1',
          ownerServer: API.baseUrl,
          photosOnly: true,
        ));
        RepairPhotoFiles.readOverrideForTest = (_) async =>
            PhotoReadResult.ioError(const FileSystemException('busy'));
        await provider.syncPendingRepairUpdates();
        final ioUpdate = provider.pendingUpdateFor('srv-io')!;
        expect(ioUpdate.isRejected, isFalse);
        expect(ioUpdate.photoPaths, [ioFile.path]);
      },
    );

    test(
      'удалённый второй замороженный черновик не уходит в POST пока первый ждёт сети',
      () async {
        final firstPostStarted = Completer<void>();
        final releaseFirstPost = Completer<void>();
        final createdKeys = <String>[];
        server.listen((req) async {
          if (req.method == 'POST' && req.uri.path == '/v1/repairs/') {
            final key = req.headers.value('idempotency-key') ?? '';
            createdKeys.add(key);
            if (key == 'draft-first') {
              if (!firstPostStarted.isCompleted) firstPostStarted.complete();
              await releaseFirstPost.future;
            }
            req.response
              ..statusCode = 201
              ..headers.contentType = ContentType.json
              ..write(jsonEncode(repairJson(uuid: 'srv-$key')));
            await req.response.close();
            return;
          }
          req.response.statusCode = 404;
          await req.response.close();
        });

        final first = _draft(
          localId: 'draft-first',
          photoPaths: const [],
          ownerUuid: 'uuid-1',
          ownerServer: API.baseUrl,
        );
        // Второй черновик уже имеет зафиксированное тело создания.
        final second = _draft(
          localId: 'draft-second',
          photoPaths: const [],
          ownerUuid: 'uuid-1',
          ownerServer: API.baseUrl,
        ).freezeCreate();
        await provider.addPendingRepair(first);
        await provider.addPendingRepair(second);

        final syncing = provider.syncPendingRepairs();
        await firstPostStarted.future;

        await provider.deletePendingRepair(second.localId);
        releaseFirstPost.complete();
        await syncing;

        expect(createdKeys, ['draft-first']);
      },
    );

    test(
      'заменённый исходник остаётся скрыт и не отправляется даже после отправки замены и перезапуска',
      () async {
        final createdKeys = <String>[];
        server.listen((req) async {
          if (req.method == 'POST' && req.uri.path == '/v1/repairs/') {
            final key = req.headers.value('idempotency-key') ?? '';
            createdKeys.add(key);
            req.response
              ..statusCode = 201
              ..headers.contentType = ContentType.json
              ..write(jsonEncode(repairJson(uuid: 'srv-$key')));
            await req.response.close();
            return;
          }
          req.response.statusCode = 404;
          await req.response.close();
        });

        final original = _draft(
          localId: 'draft-persist-old',
          photoPaths: const [],
          ownerUuid: 'uuid-1',
          ownerServer: API.baseUrl,
        );
        final replacement = original.withoutComponent();

        // Имитируем ситуацию после сбоя delete: замена уже уехала и удалена,
        // а исходник всё ещё лежит в боксе, но отмечен в `stringBox`.
        await provider.pendingRepairBox.put(original.localId, original);
        await provider.stringBox.put(
          'superseded_repair_drafts',
          jsonEncode([original.localId]),
        );

        // Пересоздаём DataProvider (имитация перезапуска приложения).
        final restarted = await testDataProvider();
        GlobalState.dataProvider = restarted;
        expect(restarted.isSupersededDraft(original), isTrue);
        expect(restarted.pendingRepairs, isEmpty);

        // Проход очереди удаляет остаток и НЕ отправляет исходник на сервер.
        expect(await restarted.syncPendingRepairs(), 0);
        expect(createdKeys, isEmpty);
        expect(
            restarted.pendingRepairBox.containsKey(original.localId), isFalse);
        expect(
          restarted.stringBox.containsKey('superseded_repair_drafts'),
          isFalse,
        );
        // Убеждаемся, что замена сама по себе корректно детерминирована.
        expect(
          replacement.localId,
          PendingRepair.withoutComponentId(original.localId),
        );
      },
    );

    test(
      'recreateDraftWithoutComponent не воскрешает удалённый черновик и перечитывает свежие фото из бокса',
      () async {
        final createdKeys = <String>[];
        server.listen((req) async {
          if (req.method == 'POST' && req.uri.path == '/v1/repairs/') {
            final key = req.headers.value('idempotency-key') ?? '';
            createdKeys.add(key);
            req.response
              ..statusCode = 201
              ..headers.contentType = ContentType.json
              ..write(jsonEncode(repairJson(uuid: 'srv-$key')));
            await req.response.close();
            return;
          }
          req.response.statusCode = 404;
          await req.response.close();
        });

        // 1. Удалённый черновик не должен воскреснуть.
        final deletedDraft = _draft(
          localId: 'draft-already-deleted',
          photoPaths: const [],
          ownerUuid: 'uuid-1',
          ownerServer: API.baseUrl,
        );
        final resDeleted =
            await provider.recreateDraftWithoutComponent(deletedDraft);
        expect(resDeleted, isNull);
        expect(provider.pendingRepairBox.isEmpty, isTrue);
        expect(createdKeys, isEmpty);

        // 2. Существующий черновик: в боксе уже появилось свежее фото, а с
        // экрана передаётся устаревшая копия с новым комментарием. Замена
        // должна сохранить и свежее фото из бокса, и новый комментарий.
        final stored = _draft(
          localId: 'draft-fresh-photo',
          photoPaths: const ['/tmp/old.jpg', '/tmp/from-box.jpg'],
          ownerUuid: 'uuid-1',
          ownerServer: API.baseUrl,
        );
        await provider.pendingRepairBox.put(stored.localId, stored);

        // Останавливаем сервер, чтобы замена осталась в боксе и мы могли
        // проверить её поля без сетевой отправки.
        await server.close(force: true);
        final staleFromScreen = stored.copyWith(
          comment: 'Обновлённый комментарий',
          photoPaths: const ['/tmp/old.jpg'],
        );
        final replaced =
            await provider.recreateDraftWithoutComponent(staleFromScreen);
        expect(replaced, isNotNull);
        expect(replaced!.comment, 'Обновлённый комментарий');
        expect(replaced.photoPaths, ['/tmp/old.jpg', '/tmp/from-box.jpg']);
        expect(replaced.componentUuid, isNull);
        expect(provider.pendingRepairBox.containsKey(stored.localId), isFalse);
        expect(
          provider.pendingRepairBox.get(replaced.localId)!.photoPaths,
          ['/tmp/old.jpg', '/tmp/from-box.jpg'],
        );
      },
    );

    test(
      'смена аккаунта во время финального PATCH не смешивает остаток А с правкой Б',
      () async {
        final patchStarted = Completer<void>();
        final releasePatch = Completer<void>();
        server.listen((req) async {
          if (req.method == 'PATCH' && req.uri.path == '/v1/repairs/srv-ab') {
            if (!patchStarted.isCompleted) patchStarted.complete();
            await releasePatch.future;
            req.response
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..write(jsonEncode(repairJson(uuid: 'srv-ab', comment: 'От А')));
            await req.response.close();
            return;
          }
          req.response.statusCode = 404;
          await req.response.close();
        });

        final draftA = _draft(
          localId: 'draft-owner-a',
          serverUuid: 'srv-ab',
          photoPaths: const [],
          ownerUuid: 'uuid-1',
          ownerServer: API.baseUrl,
        ).freezeCreate().copyWith(comment: 'От А');
        await provider.addPendingRepair(draftA);

        final syncing = provider.syncPendingRepairs();
        await patchStarted.future;

        // Во время PATCH обходчик А дописывает комментарий, затем выходит и
        // входит Б со своей правкой по тому же ремонту.
        await provider.pendingRepairBox.put(
          draftA.localId,
          draftA.copyWith(comment: 'Свежее от А'),
        );
        final userB = User(username: 'walker2', role: 'walker')
          ..uuid = 'uuid-2'
          ..JWTToken = 'jwt-b';
        GlobalState.authUser = userB;
        await provider.userBox.put('auth_user', userB);
        provider.startAccessSession();
        await provider.savePendingRepairUpdate(PendingRepairUpdate(
          repairUuid: 'srv-ab',
          repairId: 101,
          equipmentName: 'Компрессор',
          baseStatus: RepairStatuses.open,
          createdAt: DateTime(2026, 11, 29, 11),
          comment: 'Правка Б',
          ownerUuid: 'uuid-2',
          ownerServer: API.baseUrl,
        ));

        releasePatch.complete();
        await syncing;

        // Правка Б осталась строго своей; черновик А не перетёк в очередь Б.
        final updateB = provider.pendingUpdateFor('srv-ab');
        expect(updateB, isNotNull);
        expect(updateB!.comment, 'Правка Б');
        expect(updateB.ownerUuid, 'uuid-2');

        // Даже прямой вызов completePendingRepair при активном Б кладёт
        // остаток А строго под ключом А, не трогая запись Б.
        await provider.completePendingRepair(draftA);
        expect(provider.pendingUpdateFor('srv-ab')!.comment, 'Правка Б');
        final keyA = pendingRepairUpdateKey('srv-ab', 'uuid-1', API.baseUrl);
        final updateA = provider.pendingRepairUpdateBox.get(keyA);
        expect(updateA, isNotNull);
        expect(updateA!.ownerUuid, 'uuid-1');
        expect(updateA.comment, 'Свежее от А');
      },
    );

    test(
      'обрыв между записью PendingRepairUpdate и удалением PendingRepair не вызывает двойную отправку',
      () async {
        final patchBodies = <String>[];
        server.listen((req) async {
          if (req.method == 'PATCH' &&
              req.uri.path == '/v1/repairs/srv-handoff') {
            patchBodies.add(await utf8.decoder.bind(req).join());
            req.response
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..write(jsonEncode(repairJson(
                uuid: 'srv-handoff',
                comment: 'Перенесённая правка',
              )));
            await req.response.close();
            return;
          }
          req.response.statusCode = 404;
          await req.response.close();
        });

        final draft = _draft(
          localId: 'draft-handoff-1',
          serverUuid: 'srv-handoff',
          photoPaths: const [],
          ownerUuid: 'uuid-1',
          ownerServer: API.baseUrl,
        ).freezeCreate().copyWith(comment: 'Перенесённая правка');
        final update = PendingRepairUpdate(
          repairUuid: 'srv-handoff',
          repairId: 101,
          equipmentName: 'Компрессор',
          baseStatus: RepairStatuses.open,
          createdAt: DateTime(2026, 11, 29, 10),
          comment: 'Перенесённая правка',
          ownerUuid: 'uuid-1',
          ownerServer: API.baseUrl,
          sourceDraftLocalId: draft.localId,
        );
        // Имитируем падение ровно между записью PendingRepairUpdate и
        // удалением PendingRepair.
        await provider.pendingRepairBox.put(draft.localId, draft);
        await provider.pendingRepairUpdateBox.put(
          provider.updateKeyOf(update),
          update,
        );

        final restarted = await testDataProvider();
        GlobalState.dataProvider = restarted;
        expect(restarted.isSupersededDraft(draft), isTrue);
        expect(restarted.pendingRepairs, isEmpty);

        // Восстановление и синхронизация отправляют правку ровно один раз.
        expect(await restarted.syncPendingRepairs(), 0);
        expect(restarted.pendingRepairBox.containsKey(draft.localId), isFalse);
        expect(await restarted.syncPendingRepairUpdates(), 1);
        expect(patchBodies.length, 1);
      },
    );

    test(
      'перенесённая правка формы защищена If-Match: подтягивает ETag или держит unknownBaseEtag при чужом изменении',
      () async {
        String editStateComment = 'Версия 1';
        String? receivedIfMatch;
        server.listen((req) async {
          if (req.method == 'GET' &&
              req.uri.path == '/v1/repairs/srv-etag/edit-state') {
            req.response
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..headers.set('ETag', '"etag-v1"')
              ..write(jsonEncode({
                'status': 'open',
                'comment': editStateComment,
                'actual_consumptions': const [],
              }));
            await req.response.close();
            return;
          }
          if (req.method == 'PATCH' && req.uri.path == '/v1/repairs/srv-etag') {
            receivedIfMatch = req.headers.value('if-match');
            req.response
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..write(jsonEncode(repairJson(
                uuid: 'srv-etag',
                comment: 'Версия 2',
              )));
            await req.response.close();
            return;
          }
          req.response.statusCode = 404;
          await req.response.close();
        });

        final sent = _draft(
          localId: 'draft-etag-1',
          serverUuid: 'srv-etag',
          photoPaths: const [],
          ownerUuid: 'uuid-1',
          ownerServer: API.baseUrl,
        ).freezeCreate().copyWith(comment: 'Версия 1');
        await provider.pendingRepairBox.put(
          sent.localId,
          sent.copyWith(comment: 'Версия 2'),
        );
        final serverRepair = Repair.fromJson(
          repairJson(uuid: 'srv-etag', comment: 'Версия 1'),
        );

        // Случай 1: на сервере та же версия -> подтягивается реальный ETag.
        await provider.completePendingRepair(sent, serverRepair: serverRepair);
        expect(provider.pendingUpdateFor('srv-etag')!.baseEtag, '"etag-v1"');
        await provider.syncPendingRepairUpdates();
        expect(receivedIfMatch, '"etag-v1"');

        // Случай 2: админ успел поменять комментарий -> остаётся
        // `unknownBaseEtag` (на сервере вернётся 412 вместо тихой перезаписи).
        editStateComment = 'Правка администратора';
        final sent2 = _draft(
          localId: 'draft-etag-2',
          serverUuid: 'srv-etag',
          photoPaths: const [],
          ownerUuid: 'uuid-1',
          ownerServer: API.baseUrl,
        ).freezeCreate().copyWith(comment: 'Версия 1');
        await provider.pendingRepairBox.put(
          sent2.localId,
          sent2.copyWith(comment: 'Версия 3'),
        );
        await provider.completePendingRepair(sent2, serverRepair: serverRepair);
        expect(
          provider.pendingUpdateFor('srv-etag')!.baseEtag,
          unknownBaseEtag,
        );
      },
    );

    test(
      'beginDirectRepairSubmit удерживает предсохранённый черновик от параллельной отправки',
      () async {
        final createdKeys = <String>[];
        server.listen((req) async {
          if (req.method == 'POST' && req.uri.path == '/v1/repairs/') {
            final key = req.headers.value('idempotency-key') ?? '';
            createdKeys.add(key);
            req.response
              ..statusCode = 201
              ..headers.contentType = ContentType.json
              ..write(jsonEncode(repairJson(uuid: 'srv-$key')));
            await req.response.close();
            return;
          }
          req.response.statusCode = 404;
          await req.response.close();
        });

        final draft = _draft(
          localId: 'draft-direct-1',
          photoPaths: const [],
          ownerUuid: 'uuid-1',
          ownerServer: API.baseUrl,
        ).freezeCreate();

        // Пока экран создания держит directSubmit, черновик уже лежит на диске,
        // но фоновая очередь его не трогает.
        provider.beginDirectRepairSubmit(draft.localId);
        await provider.addPendingRepair(draft);
        expect(provider.pendingRepairBox.containsKey(draft.localId), isTrue);

        expect(await provider.syncPendingRepairs(), 0);
        expect(createdKeys, isEmpty);

        // После снятия флага (например, при таймауте прямого POST) очередь
        // отправляет черновик с тем же Idempotency-Key.
        provider.endDirectRepairSubmit(draft.localId);
        expect(await provider.syncPendingRepairs(), 1);
        expect(createdKeys, ['draft-direct-1']);
        expect(provider.pendingRepairBox.containsKey(draft.localId), isFalse);
      },
    );

    test(
      'перенесённая правка не отправляется, пока исходный черновик не удалён и не зафиксирован на диске',
      () async {
        final patchCalls = <String>[];
        server.listen((req) async {
          if (req.method == 'PATCH' && req.uri.path == '/v1/repairs/srv-gate') {
            patchCalls.add(await utf8.decoder.bind(req).join());
            req.response
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..write(jsonEncode(repairJson(
                uuid: 'srv-gate',
                comment: 'Перенесённая правка',
              )));
            await req.response.close();
            return;
          }
          req.response.statusCode = 404;
          await req.response.close();
        });

        final faultyDrafts = _FaultyBox<PendingRepair>(
          provider.pendingRepairBox,
        );
        final faultyStrings = _FaultyBox<String>(provider.stringBox);
        final gated = DataProvider(
          api: provider.api,
          userBox: provider.userBox,
          inventoryBox: provider.inventoryBox,
          scanBox: provider.scanBox,
          scanUsageBox: provider.scanUsageBox,
          scanPendingBox: provider.scanPendingBox,
          scanUsagePendingBox: provider.scanUsagePendingBox,
          sessionBox: provider.sessionBox,
          taskBox: provider.taskBox,
          typicalProblemBox: provider.typicalProblemBox,
          periodicityRuleBox: provider.periodicityRuleBox,
          stringBox: faultyStrings,
          accountStateBox: provider.accountStateBox,
          usageUnitBox: provider.usageUnitBox,
          companyBox: provider.companyBox,
          equipmentStateBox: provider.equipmentStateBox,
          sparePartBox: provider.sparePartBox,
          repairBox: provider.repairBox,
          pendingRepairBox: faultyDrafts,
          pendingRepairUpdateBox: provider.pendingRepairUpdateBox,
          consumptionNormBox: provider.consumptionNormBox,
          periodicTaskBox: provider.periodicTaskBox,
          periodicTaskPendingBox: provider.periodicTaskPendingBox,
        );
        GlobalState.dataProvider = gated;

        final draft = _draft(
          localId: 'draft-gate-1',
          serverUuid: 'srv-gate',
          photoPaths: const [],
          ownerUuid: 'uuid-1',
          ownerServer: API.baseUrl,
        ).freezeCreate().copyWith(comment: 'Перенесённая правка');
        final update = PendingRepairUpdate(
          repairUuid: 'srv-gate',
          repairId: 101,
          equipmentName: 'Компрессор',
          baseStatus: RepairStatuses.open,
          createdAt: DateTime(2026, 11, 29, 10),
          comment: 'Перенесённая правка',
          ownerUuid: 'uuid-1',
          ownerServer: API.baseUrl,
          sourceDraftLocalId: draft.localId,
        );
        await provider.pendingRepairBox.put(draft.localId, draft);
        await provider.pendingRepairUpdateBox.put(
          gated.updateKeyOf(update),
          update,
        );

        // Оба способа зафиксировать подавление исходника падают -> правка не
        // отправляется и не удаляется, чтобы исходник не воскрес после рестарта.
        faultyDrafts.failDelete = true;
        faultyStrings.failPut = true;
        expect(await gated.syncPendingRepairUpdates(), 0);
        expect(patchCalls, isEmpty);
        expect(gated.pendingUpdateFor('srv-gate'), isNotNull);

        // Как только запись отметки в stringBox начинает работать, шлюз
        // пропускает отправку, а исходник остаётся подавлен на диске.
        faultyStrings.failPut = false;
        expect(await gated.syncPendingRepairUpdates(), 1);
        expect(patchCalls, hasLength(1));
        expect(gated.pendingUpdateFor('srv-gate'), isNull);
        expect(
          provider.stringBox.get('superseded_repair_drafts'),
          contains(draft.localId),
        );
      },
    );

    test(
      '400 на загрузке фото сохраняет файл с русской причиной в photoErrors, пропускает валидное фото и разблокируется после удаления',
      () async {
        var uploadCalls = 0;
        var patchCalls = 0;
        server.listen((req) async {
          if (req.method == 'POST' &&
              req.uri.path == '/v1/repairs/srv-400/photos') {
            uploadCalls++;
            await req.drain<void>();
            if (uploadCalls == 1) {
              req.response
                ..statusCode = 400
                ..headers.contentType = ContentType.json
                ..write(
                  jsonEncode({
                    'detail': 'Maximum 10 photos per repair',
                  }),
                );
              await req.response.close();
              return;
            }
            req.response
              ..statusCode = 201
              ..headers.contentType = ContentType.json
              ..write(
                jsonEncode([
                  {
                    'uuid': 'photo-ok-400',
                    'url': 'https://cdn.example/photo-ok-400.jpg',
                  }
                ]),
              );
            await req.response.close();
            return;
          }
          if (req.method == 'PATCH' && req.uri.path == '/v1/repairs/srv-400') {
            patchCalls++;
            await req.drain<void>();
            req.response
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..write(jsonEncode(repairJson(
                uuid: 'srv-400',
                comment: 'Текст с правкой',
              )));
            await req.response.close();
            return;
          }
          req.response.statusCode = 404;
          await req.response.close();
        });

        final badFile = await writeTempPhoto('over_limit.jpg');
        final goodFile = await writeTempPhoto('valid_second.jpg');
        await provider.savePendingRepairUpdate(PendingRepairUpdate(
          repairUuid: 'srv-400',
          repairId: 77,
          equipmentName: 'Компрессор',
          baseStatus: RepairStatuses.open,
          createdAt: DateTime(2026, 11, 29, 10),
          comment: 'Текст с правкой',
          photoPaths: [badFile.path, goodFile.path],
          ownerUuid: 'uuid-1',
          ownerServer: API.baseUrl,
        ));

        await provider.syncPendingRepairUpdates();
        // Валидный снимок загрузился и удалился, отклонённый 400 остался на
        // диске с причиной в `photoErrors`.
        expect(await goodFile.exists(), isFalse);
        expect(await badFile.exists(), isTrue);
        final rejected = provider.pendingUpdateFor('srv-400')!;
        expect(rejected.isRejected, isTrue);
        expect(rejected.kind, RepairConflictKind.photosRejected);
        expect(rejected.photoPaths, [badFile.path]);
        expect(rejected.photoErrors.keys, [badFile.path]);
        expect(rejected.photoErrors[badFile.path], isNotEmpty);
        expect(rejected.lastError, rejected.photoErrors[badFile.path]);
        expect(patchCalls, 0);

        // Повторный проход больше не долбит сервер отклонённым файлом.
        final callsAfterFirst = uploadCalls;
        await provider.syncPendingRepairUpdates();
        expect(uploadCalls, callsAfterFirst);

        // Обходчик удаляет проблемный снимок — `photoErrors` пустеет, отказ
        // `photosRejected` снимается и оставшийся PATCH формы успешно уходит.
        final unblocked = rejected.copyWith(
            photoPaths: const []).clearRejection(clearPhotoErrors: false);
        expect(unblocked.photoErrors, isEmpty);
        expect(unblocked.isRejected, isFalse);
        await provider.savePendingRepairUpdate(unblocked);
        expect(await provider.syncPendingRepairUpdates(), 1);
        expect(patchCalls, 1);
        expect(provider.pendingUpdateFor('srv-400'), isNull);
      },
    );

    test(
      'photoErrors при отказе снимка не затирает конфликт формы 412 changedOnServer',
      () async {
        server.listen((req) async {
          if (req.method == 'POST' &&
              req.uri.path == '/v1/repairs/srv-412-photo/photos') {
            await req.drain<void>();
            req.response
              ..statusCode = 400
              ..headers.contentType = ContentType.json
              ..write(jsonEncode({'detail': 'Maximum 10 photos per repair'}));
            await req.response.close();
            return;
          }
          if (req.method == 'PATCH' &&
              req.uri.path == '/v1/repairs/srv-412-photo') {
            await req.drain<void>();
            req.response
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..write(jsonEncode(repairJson(
                uuid: 'srv-412-photo',
                comment: 'Моя правка',
              )));
            await req.response.close();
            return;
          }
          req.response.statusCode = 404;
          await req.response.close();
        });

        final badFile = await writeTempPhoto('bad_with_412.jpg');
        // Правка уже имеет конфликт формы 412 и проблемное фото в photoErrors.
        final conflicted = PendingRepairUpdate(
          repairUuid: 'srv-412-photo',
          repairId: 88,
          equipmentName: 'Компрессор',
          baseStatus: RepairStatuses.open,
          createdAt: DateTime(2026, 11, 29, 10),
          comment: 'Моя правка',
          photoPaths: [badFile.path],
          lastError: RepairCardStrings.changedOnServerReason,
          serverStatus: RepairStatuses.open,
          conflictKind: RepairConflictKind.changedOnServer.code,
          serverEtag: '"etag-srv-2"',
          serverState: jsonEncode({'status': 'open', 'comment': 'Чужая'}),
          ownerUuid: 'uuid-1',
          ownerServer: API.baseUrl,
          photoErrors: {badFile.path: 'Снимок не принят'},
        );
        await provider.savePendingRepairUpdate(conflicted);

        // `changedOnServer` и его ETag/state сохранены вместе с `photoErrors`.
        final stored = provider.pendingUpdateFor('srv-412-photo')!;
        expect(stored.kind, RepairConflictKind.changedOnServer);
        expect(stored.serverEtag, '"etag-srv-2"');
        expect(stored.photoErrors, {badFile.path: 'Снимок не принят'});

        // После «Отправить мою правку» (rebase) `photoErrors` остаётся на
        // месте, очередь не шлёт плохой файл в сеть, а ставит `photosRejected`.
        await provider.resendRepairUpdateOverServer('srv-412-photo');
        final afterRebase = provider.pendingUpdateFor('srv-412-photo')!;
        expect(afterRebase.kind, RepairConflictKind.photosRejected);
        expect(afterRebase.baseEtag, '"etag-srv-2"');
        expect(afterRebase.photoErrors, {badFile.path: 'Снимок не принят'});

        // Удаление плохого фото разблокирует уже перебазированную правку.
        await provider.savePendingRepairUpdate(
          afterRebase.copyWith(photoPaths: const []).clearRejection(
              clearPhotoErrors: false),
        );
        expect(await provider.syncPendingRepairUpdates(), 1);
        expect(provider.pendingUpdateFor('srv-412-photo'), isNull);
      },
    );
  });
}

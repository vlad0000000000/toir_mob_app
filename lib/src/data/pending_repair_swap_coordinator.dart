import 'dart:async';

import '../model/pending_repair.dart';
import '../model/repair.dart';

/// Краткий снимок черновика, уже полностью отправленного на сервер и удалённого
/// из `pendingRepairBox`.
///
/// Нужен, чтобы фотография или правка формы, сохранённая на мгновение позже
/// завершения фоновой отправки черновика, не пропала, а перешла в очередь
/// правок уже созданного серверного ремонта.
class CompletedDraftInfo {
  final String serverUuid;
  final int repairId;
  final String equipmentName;
  final String status;
  final String comment;
  final List<RepairConsumption> consumptions;
  final String? ownerUuid;
  final String? ownerServer;

  const CompletedDraftInfo({
    required this.serverUuid,
    required this.repairId,
    required this.equipmentName,
    required this.status,
    required this.comment,
    required this.consumptions,
    this.ownerUuid,
    this.ownerServer,
  });
}

/// Исход попытки прикрепить локальную фотографию к черновику ремонта.
enum DraftPhotoAttachOutcome {
  /// Фотография добавлена к черновику (исходному или его замене без компонента).
  attachedToDraft,

  /// Черновик уже уехал на сервер — фотография поставлена в очередь правок
  /// созданного серверного ремонта (`photosOnly: true`).
  queuedForServerRepair,

  /// Черновик был удалён пользователем — прикреплять кадр некуда.
  draftRemoved,
}

/// Результат прикрепления фотографии к черновику.
class DraftPhotoAttachResult {
  final DraftPhotoAttachOutcome outcome;
  final String? draftLocalId;
  final String? serverUuid;

  const DraftPhotoAttachResult({
    required this.outcome,
    this.draftLocalId,
    this.serverUuid,
  });
}

/// Исход сохранения формы черновика ремонта.
enum DraftSaveOutcome {
  /// Правка сохранена в черновик (исходный или его замену без компонента).
  savedToDraft,

  /// Черновик уже уехал на сервер — правка перенесена в очередь правок
  /// созданного серверного ремонта, ввод не потерян.
  queuedForServerRepair,

  /// Черновик удалён пользователем — сохранять некуда.
  draftRemoved,
}

/// Результат сохранения формы черновика.
class DraftSaveResult {
  final DraftSaveOutcome outcome;
  final String? draftLocalId;
  final String? serverUuid;

  const DraftSaveResult({
    required this.outcome,
    this.draftLocalId,
    this.serverUuid,
  });
}

/// Последовательный координатор операций над черновиками ремонтов:
///
/// * держит один асинхронный замок на запись, удаление, замену «на всё
///   оборудование», восстановление оборванных замен и прикрепление фотографий;
/// * не включает в замок сетевую отправку (она запускается после снятия замка);
/// * возвращает единый `Future` с очисткой `_inFlight` в `whenComplete`, чтобы
///   ошибка операции не утекала непойманным `Future`;
/// * ведёт устойчивый набор `_supersededIds` — `localId` исходных черновиков,
///   для которых уже создана замена, чтобы при сбое удаления исходника он не
///   вернулся в список и не создал второй ремонт даже после отправки замены;
/// * помнит недавно завершённые черновики (`localId -> CompletedDraftInfo`),
///   чтобы кадр или правка формы, дописанные после фоновой отправки черновика,
///   перешли к созданному серверному ремонту.
///
/// Отдельным классом без зависимости от Hive — чтобы гонки и сбои записи
/// проверялись модульными тестами.
class PendingRepairSwapCoordinator {
  static const int _maxCompletedDrafts = 100;

  Future<void> _tail = Future<void>.value();
  final Map<String, Future<PendingRepair?>> _inFlight = {};
  final Map<String, CompletedDraftInfo> _completedDrafts = {};
  final Set<String> _supersededIds = {};
  final Map<String, Completer<void>> _directSubmits = {};

  /// Помечает [localId] как черновик, который экран создания прямо сейчас
  /// отправляет прямым `POST`. Фоновая очередь пропускает такой черновик до
  /// завершения прямого запроса, но на диске он уже лежит и переживёт
  /// закрытие/падение приложения без дубля `Idempotency-Key`.
  void beginDirectSubmit(String localId) {
    if (localId.isEmpty) return;
    _directSubmits.putIfAbsent(localId, Completer<void>.new);
  }

  /// Снимает пометку прямого `POST` для [localId] и будит тех, кто ждёт его
  /// окончания ([directSubmitDone]).
  void endDirectSubmit(String localId) {
    final done = _directSubmits.remove(localId);
    if (done != null && !done.isCompleted) done.complete();
  }

  /// Отправляется ли [localId] прямо сейчас прямым `POST` с экрана создания.
  bool isDirectSubmitting(String localId) =>
      _directSubmits.containsKey(localId);

  /// Завершится, когда закончится прямой `POST` черновика [localId]; `null` —
  /// прямой отправки сейчас нет. Карточка черновика ждёт его, чтобы правки,
  /// сделанные во время запроса, не стёр его результат.
  Future<void>? directSubmitDone(String localId) =>
      _directSubmits[localId]?.future;

  /// Исходный черновик уже заменён версией «на всё оборудование» или «без
  /// нормы расхода», если в хранилище лежит его детерминированная замена.
  static bool isSuperseded(
    PendingRepair draft,
    bool Function(String key) containsKey,
  ) {
    if ((draft.componentUuid ?? '').isNotEmpty &&
        containsKey(PendingRepair.withoutComponentId(draft.localId))) {
      return true;
    }
    if ((draft.consumptionNormUuid ?? '').isNotEmpty &&
        containsKey(PendingRepair.withoutNormId(draft.localId))) {
      return true;
    }
    return false;
  }

  /// Загружает сохранённый список `localId` заменённых исходников (при старте
  /// приложения).
  void loadSupersededIds(Iterable<String> ids) {
    _supersededIds
      ..clear()
      ..addAll(ids.where((id) => id.isNotEmpty));
  }

  /// Неизменяемый снимок `localId` заменённых исходников, чьё удаление ещё не
  /// подтверждено.
  Set<String> get supersededIds => Set.unmodifiable(_supersededIds);

  /// Помечает [localId] как заменённый исходник. Возвращает `true`, если набор
  /// изменился.
  bool markSuperseded(String localId) {
    if (localId.isEmpty) return false;
    return _supersededIds.add(localId);
  }

  /// Снимает пометку заменённого исходника после подтверждённого удаления из
  /// хранилища. Возвращает `true`, если набор изменился.
  bool clearSuperseded(String localId) => _supersededIds.remove(localId);

  /// Исходный черновик уже заменён или перенесён в очередь правок — по
  /// устойчивой отметке `_supersededIds`, по наличию замены в `pendingRepairBox`
  /// либо по отметке `sourceDraftLocalId` в `pendingRepairUpdateBox`.
  bool isSupersededDraft(
    PendingRepair draft,
    bool Function(String key) containsKey, {
    Set<String> handedOffDraftIds = const {},
  }) {
    if (_supersededIds.contains(draft.localId)) return true;
    if (handedOffDraftIds.contains(draft.localId)) return true;
    return isSuperseded(draft, containsKey);
  }

  /// Выполняет [action] строго последовательно с остальными операциями над
  /// черновиками, не удерживая замок при ошибке.
  Future<T> runExclusive<T>(Future<T> Function() action) {
    final previous = _tail;
    final done = Completer<void>();
    _tail = done.future;
    return previous.then((_) => action()).whenComplete(done.complete);
  }

  /// Запоминает, в какой серверный ремонт превратился отправленный черновик
  /// [localId], чтобы позднее сохранение фотографии или формы не потерялось.
  void recordCompletedDraft(String localId, CompletedDraftInfo info) {
    _completedDrafts.remove(localId);
    _completedDrafts[localId] = info;
    if (_completedDrafts.length > _maxCompletedDrafts) {
      _completedDrafts.remove(_completedDrafts.keys.first);
    }
  }

  /// Ищет сведения о недавно отправленном черновике по [localId] или по ключу
  /// его замены («на всё оборудование» / «без нормы расхода»).
  CompletedDraftInfo? completedDraftFor(String localId) {
    return _completedDrafts[localId] ??
        _completedDrafts[PendingRepair.withoutComponentId(localId)] ??
        _completedDrafts[PendingRepair.withoutNormId(localId)];
  }

  /// Очищает историю завершённых черновиков (например, при смене аккаунта).
  void clearCompletedDrafts() => _completedDrafts.clear();

  /// Пересоздаёт [draft] без компонента под общим замком и запускает
  /// [syncAfterSwap] уже после снятия замка.
  ///
  /// Возвращает `null`, если исходный черновик успели удалить (замена не
  /// создаётся, [syncAfterSwap] не запускается). Повторный параллельный вызов
  /// для того же `draft.localId` присоединяется к уже идущей операции. Если
  /// ремонт уже создан на сервере (`serverUuid != null`), замена не выполняется.
  Future<PendingRepair?> recreateWithoutComponent(
    PendingRepair draft, {
    required Future<PendingRepair?> Function() performSwap,
    required Future<void> Function() syncAfterSwap,
  }) {
    if ((draft.serverUuid ?? '').isNotEmpty) return Future.value(draft);
    final inFlight = _inFlight[draft.localId];
    if (inFlight != null) return inFlight;

    late final Future<PendingRepair?> tracked;
    tracked = () async {
      final replacement = await runExclusive(performSwap);
      if (replacement != null) {
        await syncAfterSwap();
      }
      return replacement;
    }()
        .whenComplete(() {
      if (identical(_inFlight[draft.localId], tracked)) {
        _inFlight.remove(draft.localId);
      }
    });
    _inFlight[draft.localId] = tracked;
    return tracked;
  }

  Future<({int removed, Set<String> blockedReplacementIds})>
      _cleanupSupersededLocked({
    required List<PendingRepair> Function() snapshot,
    required bool Function(String key) containsKey,
    required Future<void> Function(String key) delete,
    Set<String> Function()? handedOffDraftIds,
    Future<bool> Function(Set<String> ids)? persistSuperseded,
    void Function(String localId, Object error)? onDeleteError,
  }) async {
    var removed = 0;
    var dirty = false;
    final blockedReplacementIds = <String>{};
    final handedOff = handedOffDraftIds?.call() ?? const <String>{};

    // Убираем устаревшие отметки для записей, которых уже нет в хранилище.
    final staleIds = [
      for (final id in _supersededIds)
        if (!containsKey(id)) id,
    ];
    for (final id in staleIds) {
      if (_supersededIds.remove(id)) dirty = true;
    }

    for (final draft in snapshot()) {
      if (!isSupersededDraft(
        draft,
        containsKey,
        handedOffDraftIds: handedOff,
      )) {
        continue;
      }
      var markPersisted = _supersededIds.contains(draft.localId);
      if (!markPersisted) {
        _supersededIds.add(draft.localId);
        if (persistSuperseded != null) {
          markPersisted = await persistSuperseded(supersededIds);
          if (!markPersisted) {
            _supersededIds.remove(draft.localId);
          }
        } else {
          markPersisted = true;
        }
      }
      try {
        await delete(draft.localId);
        removed++;
        if (_supersededIds.remove(draft.localId)) dirty = true;
      } catch (error) {
        onDeleteError?.call(draft.localId, error);
        // Если исходник не удалось ни удалить, ни персистентно пометить на
        // диске, нельзя отправлять его замену: после перезапуска исходник
        // вернулся бы в список и очередь.
        if (!markPersisted) {
          if ((draft.componentUuid ?? '').isNotEmpty) {
            blockedReplacementIds.add(
              PendingRepair.withoutComponentId(draft.localId),
            );
          }
          if ((draft.consumptionNormUuid ?? '').isNotEmpty) {
            blockedReplacementIds.add(
              PendingRepair.withoutNormId(draft.localId),
            );
          }
        }
      }
    }

    if (dirty && persistSuperseded != null) {
      await persistSuperseded(supersededIds);
    }
    return (removed: removed, blockedReplacementIds: blockedReplacementIds);
  }

  /// Долечивает оборванные замены и переносы (где новый черновик/правка уже
  /// записаны или исходник отмечен в `_supersededIds`) под общим замком.
  ///
  /// Ошибка удаления отдельной записи передаётся в [onDeleteError] и не
  /// прерывает проход: следующий цикл повторит очистку. Возвращает количество
  /// успешно удалённых остатков.
  Future<int> recoverInterruptedSwaps({
    required List<PendingRepair> Function() snapshot,
    required bool Function(String key) containsKey,
    required Future<void> Function(String key) delete,
    Set<String> Function()? handedOffDraftIds,
    Future<bool> Function(Set<String> ids)? persistSuperseded,
    void Function(String localId, Object error)? onDeleteError,
  }) {
    return runExclusive(() async {
      final result = await _cleanupSupersededLocked(
        snapshot: snapshot,
        containsKey: containsKey,
        delete: delete,
        handedOffDraftIds: handedOffDraftIds,
        persistSuperseded: persistSuperseded,
        onDeleteError: onDeleteError,
      );
      return result.removed;
    });
  }

  /// Долечивает оборванные замены и переносы под тем же замком и возвращает
  /// снимок актуальных черновиков для фоновой отправки.
  ///
  /// Если исходник не удалось ни удалить, ни зафиксировать персистентной
  /// отметкой на диске, его замена временно исключается из отправки до
  /// подтверждения отметки или удаления исходника.
  Future<List<PendingRepair>> prepareOutboxSnapshot({
    required List<PendingRepair> Function() snapshot,
    required bool Function(String key) containsKey,
    required Future<void> Function(String key) delete,
    Set<String> Function()? handedOffDraftIds,
    Future<bool> Function(Set<String> ids)? persistSuperseded,
    void Function(String localId, Object error)? onDeleteError,
  }) {
    return runExclusive(() async {
      final cleanup = await _cleanupSupersededLocked(
        snapshot: snapshot,
        containsKey: containsKey,
        delete: delete,
        handedOffDraftIds: handedOffDraftIds,
        persistSuperseded: persistSuperseded,
        onDeleteError: onDeleteError,
      );
      final handedOff = handedOffDraftIds?.call() ?? const <String>{};
      return [
        for (final draft in snapshot())
          if (!isSupersededDraft(
                draft,
                containsKey,
                handedOffDraftIds: handedOff,
              ) &&
              !cleanup.blockedReplacementIds.contains(draft.localId))
            draft,
      ];
    });
  }
}

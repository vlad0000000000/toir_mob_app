part of 'data_provider.dart';

/// Журнал очередей отправки.
///
/// Сообщения ниже пишутся только из веток `catch`, зато именно они нужны при
/// разборе жалобы «расход не списался» или «осмотр пропал». Уровень не ниже
/// `warning` намеренно: в релизной сборке `Logger.root.level` поднят до
/// `Level.WARNING` (`main.dart`), и всё, что тише, туда не доедет.
final _outboxLog = Logger('DataProviderOutbox');

/// Перевод отказа «No access to this repair» — по нему очередь узнаёт, что
/// ремонт передали другому сотруднику. Сравниваем с переводом, а не с
/// английским оригиналом, чтобы источник строки был ровно один.
const String _noAccessMessage = repairNoAccessMessage;

/// Перевод «Repair photo not found». Снимка на сервере уже нет — для
/// отложенного удаления это успех, а не отказ.
const String _photoNotFoundMessage = 'Фотография не найдена';

/// Итог уточнения статуса после 403 по правке — см. `_checkDenied`.
enum _DeniedCheck { wait, noRights, stateChanged, unknown }

/// Исход ручного повтора отклонённого осмотра.
enum ScanRetryOutcome {
  /// Осмотр не меняли (уже удалён, чужой или действие к нему не применимо).
  unchanged,

  /// Осмотр доставлен на сервер (или уже был доставлен ранее) и убран из очередей.
  delivered,

  /// Сервер снова отказал по существу — актуальная причина лежит в `scanBox`.
  rejected,

  /// Временный сбой связи/сервера — осмотр остался в очереди и уйдёт сам.
  deferred,

  /// Осмотр ждёт отправки связанной или более ранней наработки по оборудованию.
  waitingForUsage,

  /// Сессия истекла или доступ закрыт — экран должен закрыться и пропустить
  /// выход на экран входа (`HoldsSessionSignOut`).
  authExpired,
}

/// Исход ручного повтора отклонённой наработки или заявки «Проблема».
enum QueueRetryOutcome {
  /// Запись не меняли (уже удалена, чужая или действие к ней не применимо).
  unchanged,

  /// Запись доставлена на сервер и убрана из очередей.
  delivered,

  /// Сервер снова отказал по существу — актуальная причина сохранена в боксе.
  rejected,

  /// Временный сбой связи/сервера — запись осталась в очереди и уйдёт сама.
  deferred,

  /// Сессия истекла во время повтора (401).
  authExpired,
}

/// Офлайн-очереди отправки: осмотры (scans), наработки (usage),
/// периодические задачи, черновики ремонтов. Перекладывание pending ↔ box +
/// ретраи.
extension DataProviderOutbox on DataProvider {
  /// Правка [update] уже на сервере — ремонт [server] «На рассмотрении» с её
  /// комментарием и расходом ([isSubmissionDelivered]).
  bool _isDeliveredUpdate(PendingRepairUpdate update, Repair? server) =>
      isSubmissionDelivered(
        submitForReview: update.submitForReview,
        server: server,
        comment: update.comment,
        consumptions: sectionAccess.consumptionsToSend(update.consumptions),
      );

  /// Ремонт с сервера, `null` — не вышло (нет связи, нет доступа, удалён).
  Future<Repair?> _fetchRepairQuietly(String uuid) async {
    try {
      return await api.getRepair(uuid);
    } catch (_) {
      return null;
    }
  }

  /// Снимает записи очереди ремонтов, которые на самом деле дошли: отправка на
  /// проверку прошла, а ответ потерялся, и запись прежней версии осталась
  /// отклонённой ([isSubmissionDelivered]). Из «Синхронизировать данные»: так
  /// застрявшие на телефонах записи уходят без участия обходчика.
  ///
  /// Только отклонённые с «Отправить на проверку»: по каждой — запрос ремонта.
  /// Сменился аккаунт по ходу — останавливаемся. Возвращает число снятых.
  Future<int> dropDeliveredRepairSubmissions() async {
    if (!GlobalState.isAuthorized) return 0;
    final session = _accessSession;
    final generation = cacheGeneration;
    bool switched() =>
        isStaleCacheGeneration(generation) || session != _accessSession;
    var dropped = 0;
    final drafts = [
      for (final draft in pendingRepairs)
        if (draft.isRejected &&
            draft.submitForReview &&
            (draft.serverUuid ?? '').isNotEmpty)
          draft,
    ];
    for (final draft in drafts) {
      final server = await _fetchRepairQuietly(draft.serverUuid!);
      if (switched()) return dropped;
      if (!isSubmissionDelivered(
        submitForReview: true,
        server: server,
        comment: draft.commentChangedSinceCreate ? draft.comment : null,
        consumptions: sectionAccess.consumptionsToSend(draft.consumptions),
      )) {
        continue;
      }
      if (!pendingRepairBox.containsKey(draft.localId)) continue;
      // Завершаем через `completePendingRepair`, а не `deletePendingRepair`:
      // если у отклонённого черновика остались неподтверждённые снимки или
      // более свежая правка формы, файлы не удалятся — остаток перейдёт в
      // очередь правок созданного ремонта с видимой причиной отказа.
      final completed = await completePendingRepair(
        draft,
        serverRepair: server,
        submittedOnServer: true,
      );
      if (completed) dropped++;
    }
    final updates = [
      for (final update in pendingRepairUpdateBox.values)
        if (isMine(update) && update.isRejected && update.submitForReview)
          update,
    ];
    for (final update in updates) {
      final server = await _fetchRepairQuietly(update.repairUuid);
      if (switched()) return dropped;
      if (!_isDeliveredUpdate(update, server) || !_isQueued(update)) continue;
      // Пока шёл запрос, правку могли поменять в карточке ([_dropSentUpdate]).
      await _dropSentUpdate(update, result: server);
      dropped++;
    }
    return dropped;
  }

  /// Правка [update] ещё в очереди — её не удалили с экрана, пока шёл запрос.
  bool _isQueued(PendingRepairUpdate update) =>
      pendingRepairUpdateBox.containsKey(updateKeyOf(update));

  /// Запись очереди сейчас — с теми же полями формы, что ушли в запросе
  /// [sent]. `null` — записи нет или обходчик поменял правку в карточке, пока
  /// шёл запрос: тогда отказ или успех относятся к прежней правке, и писать
  /// поверх новой нельзя — она потерялась бы.
  PendingRepairUpdate? _sameQueuedEdit(PendingRepairUpdate sent) {
    final stored = pendingRepairUpdateBox.get(updateKeyOf(sent));
    return isSameQueuedEdit(stored, sent) ? stored : null;
  }

  /// Пометка об отказе (или новая основа) — на запись из бокса, а не на
  /// отправленную копию: снимки, добавленные за время запроса, сохраняются.
  /// Форму поменяли — не трогаем: новая правка уйдёт следующим проходом.
  Future<void> _markQueuedEdit(
    PendingRepairUpdate sent,
    PendingRepairUpdate Function(PendingRepairUpdate stored) mark,
  ) async {
    final stored = _sameQueuedEdit(sent);
    if (stored == null) return;
    await pendingRepairUpdateBox.put(updateKeyOf(sent), mark(stored));
  }

  Future<bool> _dropPhotosOnlyUpdate(PendingRepairUpdate sent) async {
    final key = updateKeyOf(sent);
    final stored = pendingRepairUpdateBox.get(key);
    if (stored == null) return true;
    if (!stored.photosOnly || stored.hasPhotoWork) return false;
    // То же условие ещё раз — уже после ожидания замка внутри удаления: за
    // это время в запись могли добавить снимок.
    return deletePendingRepairUpdate(
      sent.repairUuid,
      key: key,
      stillDeletable: (current) => current.photosOnly && !current.hasPhotoWork,
    );
  }

  /// Поля правки [sent] уже на сервере. Запись удаляется, только если за
  /// время запроса её не меняли: иначе удаление стёрло бы и новую правку, и
  /// файлы новых снимков. Что делать — решает [afterSentUpdate]
  /// (`repair_update_queue.dart`).
  ///
  /// [result] — ремонт после нашей отправки (ответ `PATCH` или перечитанный
  /// при «уже дошло»): с ним сверяется ETag для оставшейся правки.
  Future<void> _dropSentUpdate(
    PendingRepairUpdate sent, {
    required Repair? result,
  }) async {
    final key = updateKeyOf(sent);
    final session = _accessSession;
    var outcome = afterSentUpdate(pendingRepairUpdateBox.get(key), sent);
    if (outcome == null) return;
    if (outcome.delete) {
      // Решение «удалить» перепроверяется уже после ожидания замка внутри
      // удаления: за это время в запись могли добавить снимок или сохранить
      // новую форму, и удалилась бы уже обновлённая запись.
      final deleted = await deletePendingRepairUpdate(
        sent.repairUuid,
        key: key,
        stillDeletable: (current) =>
            afterSentUpdate(current, sent)?.delete ?? false,
      );
      if (deleted) return;
      // Запись оставлена. Поменяли — она остаётся новой правкой, дальше как
      // обычно. Не удалось уладить исходный черновик — она та же и уйдёт
      // следующим проходом тем же ключом (сервер повтор не применит).
      outcome = afterSentUpdate(pendingRepairUpdateBox.get(key), sent);
      if (outcome == null || outcome.delete) return;
    }
    var keep = outcome.keep!;
    // Осталась новая правка, а основа устарела нашей же отправкой. Сначала
    // основа «неизвестна» ([unknownBaseEtag]): не выйдет взять ETag — правка
    // получит 412 и покажет, что на сервере, а не затрёт молча чужое.
    final protect = !keep.isRejected && sent.baseEtag != null;
    if (protect) keep = keep.withBase(etag: unknownBaseEtag, state: null);
    await pendingRepairUpdateBox.put(key, keep);
    if (!protect || result == null) return;
    final base = await _fetchEditBaseQuietly(sent.repairUuid);
    if (base == null || session != _accessSession) return;
    // ETag — только той версии, что дала наша отправка: если между ней и
    // запросом ETag ремонт успели поменять, он про изменение, которого
    // обходчик не видел, — оставляем «неизвестную» основу.
    if (!editStateMatchesRepair(base.state, result)) return;
    final stored = pendingRepairUpdateBox.get(key);
    // За время запроса запись могли удалить, отклонить или дать ей основу.
    if (stored == null ||
        stored.isRejected ||
        stored.baseEtag != unknownBaseEtag) {
      return;
    }
    await pendingRepairUpdateBox.put(
      key,
      stored.withBase(etag: base.etag, state: base.state),
    );
  }

  /// ETag и состояние ремонта (`edit-state`), `null` — не вышло.
  Future<RepairEditBase?> _fetchEditBaseQuietly(String repairUuid) async {
    try {
      return await api.getRepairEditState(repairUuid);
    } catch (_) {
      return null;
    }
  }

  /// Отправляет черновики ремонтов, накопленные без связи.
  ///
  /// Схема проще, чем у осмотров: отдельный pending-бокс с возвратом через
  /// 120 секунд здесь не нужен, потому что защита от дубля живёт на сервере —
  /// каждый черновик уходит со своим `Idempotency-Key`, и повтор возвращает
  /// уже созданный ремонт вместо второго. Поэтому черновик просто лежит в
  /// очереди, пока не будет принят или явно отклонён.
  ///
  /// Возвращает число отправленных за проход.
  Future<int> syncPendingRepairs() => _pendingRepairsSync.run(
        DataProvider._outboxPassGeneration,
        _runPendingRepairsPass,
      );

  /// Проход по черновикам, начавшийся не раньше вызова. Нужен тем, кто только
  /// что положил или разблокировал черновик («Повторить», «Создать на всё
  /// оборудование»): идущий фоновый проход взял снимок бокса раньше и этот
  /// черновик пропустил бы.
  Future<int> syncPendingRepairsFresh() => _pendingRepairsSync.runFresh(
        DataProvider._outboxPassGeneration,
        _runPendingRepairsPass,
      );

  Future<int> _runPendingRepairsPass() async {
    try {
      return await _syncPendingRepairsImpl();
    } finally {
      // Проход правит черновики прямо в боксе: записывает `serverUuid`,
      // причину отказа, оставшиеся снимки. Число ремонтов при этом не
      // меняется, поэтому счётчик молчит, — а список ремонтов обязан показать
      // и «отправляется», и «не отправлено». Двигаем ревизию в `finally`:
      // проход мог оборваться на середине, но то, что он успел записать,
      // экран всё равно должен увидеть.
      repairsRevision.value++;
    }
  }

  Future<int> _syncPendingRepairsImpl() async {
    // Долечиваем оборванную замену «на всё оборудование» под тем же замком,
    // что и сама замена: фоновая очередь не может увидеть незавершённый `put`
    // в памяти Hive и удалить исходный черновик до записи замены на диск.
    // Сбой удаления отдельного остатка не прерывает проход и все остальные
    // очереди — заменённый исходник исключается из снимка, а удаление
    // повторится на следующем цикле.
    final drafts = await _draftSwap.prepareOutboxSnapshot(
      snapshot: () => pendingRepairBox.values.toList(),
      containsKey: pendingRepairBox.containsKey,
      delete: pendingRepairBox.delete,
      handedOffDraftIds: _handedOffDraftIds,
      persistSuperseded: _persistSupersededDraftIds,
      onDeleteError: (localId, error) => _outboxLog.warning(
        'не удалось удалить остаток заменённого черновика $localId: $error',
      ),
    );
    var sent = 0;
    for (final draft in drafts) {
      // Черновик другого обходчика с его токеном не уходит: ждёт, пока тот
      // снова войдёт на этом телефоне (п. 1.5 отчёта).
      if (!isMine(draft)) continue;
      // Черновик прямо сейчас отправляется прямым POST с экрана создания —
      // пропускаем, чтобы не гонять параллельный запрос до ответа формы.
      if (_draftSwap.isDirectSubmitting(draft.localId)) continue;
      // Отклонённые не долбим на каждом цикле: причина никуда не денется
      // сама («Для этого оборудования уже есть ремонт»), а обходчик увидит
      // её в списке и решит — повторить вручную или удалить черновик.
      if (draft.isRejected) continue;
      // Копится по ходу конвейера: после создания ремонта здесь уже лежит
      // serverUuid. Объявлен снаружи try, потому что именно этот объект должен
      // попасть в отказ — иначе черновик «забудет» созданный ремонт, и по
      // нему соврут сразу трое: текст подтверждения удаления, счётчик активных
      // ремонтов и удержание свежего ремонта в кэше при фоновой синхронизации.
      var current = draft;
      // Сессия — до запросов: ответ может прийти уже после нового входа.
      final session = _accessSession;
      // Поколение кэша — тоже до запросов. Конвейер — несколько запросов
      // подряд, а токен в `API` общий: выйди A посреди него и войди B,
      // следующий шаг ушёл бы с токеном B, а ответ с ремонтом A лёг бы в кэш
      // B. Поэтому после каждого сетевого шага сверяемся и при смене аккаунта
      // бросаем запись — она A, и дошлёт её A, когда войдёт.
      //
      // Сверяем и номер сессии: обычный «Выйти» поколение не трогает (оно
      // меняется только при входе другого), а токена после него нет вовсе.
      // Вышел и вошёл тот же A — проход бросит запись, следующий продолжит.
      final generation = cacheGeneration;
      bool switched() =>
          isStaleCacheGeneration(generation) || session != _accessSession;
      try {
        var uploadedPhotos = <String>{};
        Repair? createdRepair;
        // Перед началом отправки перечитываем черновик под замком и проверяем
        // наличие, владельца, замену и сессию: пока предыдущий черновик ждал
        // сети, этот могли удалить с экрана, заменить или сменить аккаунт.
        // Тело создания (включая норму ЗИП по правам текущей сессии) фиксируем
        // здесь же — строго после проверки сессии.
        final prepared = await _draftSwap.runExclusive(() async {
          if (switched()) return null;
          if (_draftSwap.isDirectSubmitting(current.localId)) return null;
          final latest = pendingRepairBox.get(current.localId);
          if (latest == null) return null;
          if (isSupersededDraft(latest)) return null;
          if (!isMine(latest) || latest.isRejected) return null;
          if (latest.serverUuid != null || latest.isCreateFrozen) return latest;
          final frozen = latest.freezeCreate(
            normUuid:
                sectionAccess.spareParts ? latest.consumptionNormUuid : null,
          );
          await pendingRepairBox.put(frozen.localId, frozen);
          return frozen;
        });
        if (prepared == null || switched()) continue;
        current = prepared;

        // Ремонт создаём только если его ещё нет: на повторном проходе
        // (например, когда доехал ремонт, но не доехали снимки) черновик уже
        // помнит серверный uuid.
        if (current.serverUuid == null) {
          // Номер — до запроса: о ремонте прав ответ запроса, начатого позже
          // ([DataProvider.beginRepairRequest]).
          final createSeq = beginRepairRequest();
          final repair = await api.createRepair(
            equipmentUuid: current.equipmentUuid,
            componentUuid: current.componentUuid,
            consumptionNormUuid: current.createNormUuid,
            startedAt: current.startedAt,
            comment: current.createComment,
            idempotencyKey: current.localId,
            // Флаг — тот, с которым черновик создан, а не «сейчас ли дата в
            // будущем»: он часть тела под ключом. Если время уже прошло,
            // сервер сам откроет ремонт сразу.
            schedule: current.schedule,
          );
          createdRepair = repair;
          await upsertRepair(
            repair,
            generation: generation,
            requestSeq: createSeq,
          );
          // Записываем uuid до загрузки снимков под общим замком, перечитывая
          // актуальный черновик: пока шёл запрос создания, обходчик мог
          // добавить снимок или удалить черновик с экрана.
          final saved = await _draftSwap.runExclusive(() async {
            final latest = pendingRepairBox.get(current.localId);
            if (latest == null) return null;
            final next = latest.copyWith(serverUuid: repair.uuid);
            await pendingRepairBox.put(next.localId, next);
            return next;
          });
          if (saved == null) continue;
          current = saved;
          if (switched()) continue;
        }

        // Ремонт создан, и отправлять больше нечего — черновик выполнен.
        // Раньше ожидания начала ниже: иначе запланированный без снимков и
        // расхода висел бы с пометкой «Не отправлено» до самой даты начала,
        // хотя сервер его уже принял.
        if (!current.hasWorkAfterCreate) {
          _pendingRepairFailureState.remove(current.localId);
          final completed = await completePendingRepair(
            current,
            uploadedPhotos: uploadedPhotos,
            serverRepair: createdRepair,
          );
          if (completed) sent++;
          continue;
        }

        // Ремонт создан запланированным, а время ещё не пришло: снимки и
        // финальную правку сервер исполнителю не примет (409
        // `repair_not_open`, у старого сервера — 403 «нет прав»). Ждём начала:
        // тогда сервер откроет ремонт, и конвейер дойдёт до конца.
        //
        // Решает ремонт в кэше, а не дата черновика: администратор мог
        // открыть ремонт досрочно или перенести его, и синхронизация уже это
        // принесла. Запланирован, но его время прошло — пробуем: сервер,
        // скорее всего, уже открыл; нет — 409 «запланирован», и ждём дальше.
        // Кэш о ремонте не знает — по дате черновика.
        final now = DateTime.now();
        final created = repairBox.get(current.serverUuid!);
        final waitsForStart = created != null
            ? created.isScheduled && created.startedAt.isAfter(now)
            : current.isScheduledAt(now);
        if (waitsForStart) continue;
        final attemptedPhotos = List<String>.from(current.photoPaths);
        final photoResult = await _uploadPhotos(
          current.serverUuid!,
          attemptedPhotos,
          stop: switched,
          skipPaths: current.photoErrors.keys.toSet(),
        );
        final left = photoResult.left;
        final leftSet = left.toSet();
        uploadedPhotos = {
          for (final path in attemptedPhotos)
            if (!leftSet.contains(path)) path,
        };
        if (attemptedPhotos.isNotEmpty) {
          // Вычёркиваем только реально отправленные снимки из актуального
          // черновика в боксе: пока шли запросы загрузки, обходчик мог снять
          // ещё один кадр. При отказе сервера по конкретному снимку (`400` /
          // пустой `2xx []`) сохраняем локальный файл и его причину в
          // `photoErrors`, не затирая уже стоящий конфликт формы.
          final afterPhotos = await _draftSwap.runExclusive(() async {
            final latest = pendingRepairBox.get(current.localId);
            if (latest == null) return null;
            final remaining = [
              for (final path in latest.photoPaths)
                if (!uploadedPhotos.contains(path)) path,
            ];
            final mergedPhotoErrors = <String, String>{
              for (final entry in latest.photoErrors.entries)
                if (remaining.contains(entry.key)) entry.key: entry.value,
              for (final entry in photoResult.rejectedPhotos.entries)
                if (remaining.contains(entry.key)) entry.key: entry.value,
            };
            var next = latest.copyWith(
              serverUuid: current.serverUuid ?? latest.serverUuid,
              photoPaths: remaining,
              photoErrors: mergedPhotoErrors,
            );
            if (mergedPhotoErrors.isNotEmpty &&
                (!next.isRejected ||
                    next.kind == RepairConflictKind.photosRejected)) {
              next = next.markRejected(
                reason: mergedPhotoErrors.values.first,
                conflictKind: RepairConflictKind.photosRejected.code,
              );
            } else if (photoResult.escalatableFailure &&
                remaining.isNotEmpty &&
                !next.isRejected &&
                _recordEscalatableOutboxFailure(
                    _pendingRepairFailureState, current.localId)) {
              next = next.markRejected(
                reason: 'Сервер длительное время не принимает фотографии '
                    'черновика ремонта. Повторите отправку позже или удалите '
                    'запись.',
              );
              _outboxLog.severe(
                  'фотографии черновика ремонта ${current.localId} '
                  'эскалированы в отклонённые после устойчивых ошибок 500');
            }
            await pendingRepairBox.put(next.localId, next);
            return next;
          });
          if (afterPhotos == null) continue;
          current = afterPhotos;
          if (current.photoPaths.isNotEmpty || current.isRejected) {
            // Часть снимков не ушла, отклонена сервером или добавились новые.
            continue;
          }
        }
        // Сессия могла смениться, пока грузились фото — завершать черновик
        // прежнего аккаунта под чужим кэшем/сессией нельзя.
        if (switched()) continue;
        // Последний шаг конвейера: расход, комментарий и — если обходчик уже
        // нажал «Отправить» — перевод в «На рассмотрении». Только теперь, по
        // порядку из п. 4.5.4: создание → фото → статус.
        //
        // И только если есть что менять. Комментарий уже ушёл в создании;
        // правка ремонта требует права работы над ним, которого у роли,
        // создающей ремонты, может и не быть, — запрос «ни о чём» получил
        // бы 403, и черновик застрял бы с уже созданным ремонтом.
        // У черновика прошлой версии исходный комментарий неизвестен — он
        // уходит всегда, в том числе очищенный
        // ([PendingRepair.commentChangedSinceCreate]).
        final commentChanged = current.commentChangedSinceCreate;
        if (!commentChanged &&
            current.consumptions.isEmpty &&
            !current.submitForReview) {
          _pendingRepairFailureState.remove(current.localId);
          final completed = await completePendingRepair(
            current,
            uploadedPhotos: uploadedPhotos,
            serverRepair: createdRepair ?? created,
          );
          if (completed) sent++;
          continue;
        }
        // Расход есть, а права на ЗИП уже нет — урезанной не отправляем,
        // иначе расход пропал бы вместе с черновиком. Держим с причиной
        // «нет прав» (см. [SectionAccess.consumptionsBlocked]).
        if (sectionAccess.consumptionsBlocked(current.consumptions)) {
          await _draftSwap.runExclusive(() async {
            final latest = pendingRepairBox.get(current.localId);
            if (latest == null) return;
            await pendingRepairBox.put(
              current.localId,
              latest
                  .copyWith(serverUuid: current.serverUuid ?? latest.serverUuid)
                  .markRejected(
                    reason: repairNoRightsMessage,
                    conflictKind: RepairConflictKind.noRights.code,
                  ),
            );
          });
          continue;
        }
        // Последний шаг — с токеном того, чей черновик.
        if (switched()) continue;
        final finishSeq = beginRepairRequest();
        final finishBody = repairUpdateBody(
          comment: commentChanged ? current.comment : null,
          consumptions: sectionAccess.consumptionsToSend(current.consumptions),
          submitForReview: current.submitForReview,
        );
        // Ключ — из черновика и тела ([repairFinishKey]): потерянный ответ
        // повторится тем же ключом, и «На рассмотрение» не уйдёт дважды.
        final finished = await api.sendRepairUpdate(
          current.serverUuid!,
          finishBody,
          idempotencyKey: repairFinishKey(current.localId, finishBody),
        );
        await upsertRepair(
          finished,
          generation: generation,
          requestSeq: finishSeq,
        );
        // Если аккаунт сменился пока летел финальный PATCH, не запускаем
        // перенос под чужой сессией: при возврате исходного обходчика повтор
        // с тем же `repairFinishKey` или `isSubmissionDelivered` чисто
        // завершит запись в его собственной очереди.
        if (switched()) continue;
        _pendingRepairFailureState.remove(current.localId);
        final completed = await completePendingRepair(
          current,
          uploadedPhotos: uploadedPhotos,
          serverRepair: finished,
          submittedOnServer: current.submitForReview ||
              finished.status == RepairStatuses.underReview ||
              finished.status == RepairStatuses.closed,
        );
        if (completed) sent++;
      } catch (e) {
        // Аккаунт сменился, пока шёл запрос: отказ мог прийти и на токен B —
        // черновик A не помечаем, он уйдёт, когда A войдёт.
        if (switched()) continue;
        if (e is AuthExpiredException) {
          // Токен протух. Черновик не виноват — оставляем как есть и поднимаем
          // пометку; после повторного входа отправка продолжится сама.
          // Отказ на запрос прошлой сессии пометку не поднимает.
          _authExpiredFlag.raise(requestSession: session);
          continue;
        }
        if (isRetryableRepairError(e)) {
          if (_isEscalatableServerFailure(e) &&
              _recordEscalatableOutboxFailure(
                  _pendingRepairFailureState, current.localId)) {
            await _draftSwap.runExclusive(() async {
              final latest = pendingRepairBox.get(current.localId);
              if (latest == null) return;
              await pendingRepairBox.put(
                current.localId,
                latest
                    .copyWith(
                      serverUuid: current.serverUuid ?? latest.serverUuid,
                    )
                    .markRejected(
                      reason: 'Сервер длительное время не принимает черновик '
                          'ремонта. Повторите отправку позже или удалите '
                          'запись.',
                    ),
              );
            });
            _outboxLog.severe(
                'черновик ремонта ${current.localId} эскалирован в '
                'отклонённые после устойчивых ошибок 500: $e');
          }
          // Связи нет или сервер ещё дожёвывает наш прошлый запрос с тем же
          // ключом — оставляем как есть, даже попытку не засчитываем.
          continue;
        }
        _pendingRepairFailureState.remove(current.localId);
        // Созданный ремонт ещё запланирован (часы телефона отстают от
        // сервера) — ждём начала, как и выше. На рассмотрении или закрыт —
        // обычный отказ ниже, с причиной по статусу.
        if (e is RepairNotOpenException && e.isScheduled) continue;
        // Ремонт создан, а «На рассмотрении» — возможно, наш перевод уже
        // прошёл, потерялся только ответ. Сверяем с сервером
        // ([isSubmissionDelivered]): дошло — черновик снимаем как
        // отправленный, а не прячем отклонённым.
        if (e is RepairNotOpenException &&
            e.status == RepairStatuses.underReview &&
            current.submitForReview &&
            (current.serverUuid ?? '').isNotEmpty) {
          final server = await _fetchRepairQuietly(current.serverUuid!);
          if (switched()) continue;
          if (isSubmissionDelivered(
            submitForReview: current.submitForReview,
            server: server,
            comment:
                current.commentChangedSinceCreate ? current.comment : null,
            consumptions: sectionAccess.consumptionsToSend(current.consumptions),
          )) {
            final completed = await completePendingRepair(
              current,
              serverRepair: server,
              submittedOnServer: true,
            );
            if (completed) sent++;
            continue;
          }
        }
        // Сервер ответил и отказал. Запоминаем причину по-русски и больше не
        // повторяем автоматически.
        //
        // Занявший ремонт доискиваем только тогда, когда отказ действительно
        // про занятое оборудование: поиск при промахе перекачивает весь
        // список ремонтов, и делать это на каждом отказе — включая сбой
        // сервера и ошибку валидации — значило гонять сеть впустую ради
        // значения, которое всё равно окажется пустым.
        final classified = classifyDraftRejection(
          e,
          hasServerRepair: (current.serverUuid ?? '').isNotEmpty,
        );
        final reason = classified.reason;
        final conflictKind = classified.kind == RepairConflictKind.other
            ? null
            : classified.kind.code;
        var blocking = isEquipmentBusyMessage(reason)
            ? await _findBlockingRepair(current.equipmentUuid)
            : null;
        // Поиск — ещё один запрос и чтение кэша: сменись за него аккаунт, он
        // ушёл бы с токеном B и нашёл бы ремонт по кэшу B. Сама причина верна
        // (пришла на запрос A) — ставим её без ссылки на ремонт: найдёт
        // следующий разбор под A.
        if (switched()) blocking = null;
        // Удалён с экрана, пока летел запрос или шёл поиск, — пометку ставить
        // некуда. Перечитываем актуальный черновик под замком, чтобы не
        // затереть параллельно добавленный снимок.
        await _draftSwap.runExclusive(() async {
          final latest = pendingRepairBox.get(current.localId);
          if (latest == null) return;
          await pendingRepairBox.put(
            current.localId,
            latest
                .copyWith(serverUuid: current.serverUuid ?? latest.serverUuid)
                .markRejected(
                  reason: reason,
                  conflictRepairUuid: blocking,
                  conflictKind: conflictKind,
                ),
          );
        });
        _outboxLog.severe(
            'черновик ремонта ${current.localId} отклонён сервером: $e');
      }
    }
    return sent;
  }

  /// Атомарно завершает отправленный черновик под общим замком.
  ///
  /// Сверяет всю отправленную версию [current]: и фотографии, и поля формы
  /// (комментарий, расход, флаг отправки на рассмотрение).
  /// * Если форма не менялась и неподтверждённых фото нет — фиксирует
  ///   [CompletedDraftInfo] и удаляет черновик (возвращает `true`).
  /// * Если за время сетевых запросов обходчик сохранил более свежую правку
  ///   формы или добавил снимок, а серверный ремонт уже создан — переносит
  ///   остаток в очередь правок этого ремонта (`photosOnly: true`, если форма
  ///   совпала и остались только фото; полноценный `PendingRepairUpdate`, если
  ///   форма изменилась). При [submittedOnServer] (или статусе `under_review` /
  ///   `closed`) сразу помечает остаток отказом с понятной причиной и
  ///   сохраняет файлы, чтобы не зацикливаться на `409 repair_not_open`.
  ///
  /// Зовут фоновая очередь и форма создания после успешного прямого `POST`.
  Future<bool> completePendingRepair(
    PendingRepair current, {
    Set<String> uploadedPhotos = const {},
    Repair? serverRepair,
    bool submittedOnServer = false,
  }) async {
    final session = _accessSession;
    ({String updateKey, String serverUuid, Repair serverRepair})? baseRefresh;
    final completed = await _draftSwap.runExclusive(() async {
      final latest = pendingRepairBox.get(current.localId);
      if (latest == null) return true;
      final remainingPhotos = [
        for (final path in latest.photoPaths)
          if (!uploadedPhotos.contains(path)) path,
      ];
      final sameForm = latest.sameFormAs(
        comment: current.comment,
        consumptions: current.consumptions,
        submitForReview: current.submitForReview,
      );
      final serverUuid = current.serverUuid ?? latest.serverUuid;
      final ownerUuid = latest.ownerUuid ?? current.ownerUuid;
      final ownerServer = latest.ownerServer ?? current.ownerServer;
      final ownSession = isQueueOwner(
        ownerUuid,
        _currentUserUuid,
        ownerServer: ownerServer,
        currentServer: API.baseUrl,
      );
      final cached = serverRepair ??
          (ownSession && serverUuid != null && serverUuid.isNotEmpty
              ? repairBox.get(serverUuid)
              : null);
      final effectiveStatus = cached?.status ??
          (submittedOnServer
              ? RepairStatuses.underReview
              : RepairStatuses.open);
      final lockedOnServer = submittedOnServer ||
          effectiveStatus == RepairStatuses.underReview ||
          effectiveStatus == RepairStatuses.closed;

      final CompletedDraftInfo? completedInfo =
          serverUuid != null && serverUuid.isNotEmpty
              ? CompletedDraftInfo(
                  serverUuid: serverUuid,
                  repairId: cached?.id ?? 0,
                  equipmentName: cached?.equipmentName ?? latest.equipmentName,
                  status: effectiveStatus,
                  comment: cached?.comment ?? current.comment,
                  consumptions: List<RepairConsumption>.from(
                    cached?.actualConsumptions ?? current.consumptions,
                  ),
                  ownerUuid: ownerUuid,
                  ownerServer: ownerServer,
                )
              : null;

      if (sameForm && remainingPhotos.isEmpty) {
        if (completedInfo != null) {
          _draftSwap.recordCompletedDraft(current.localId, completedInfo);
        }
        await pendingRepairBox.delete(current.localId);
        if (latest.photoPaths.isNotEmpty) {
          final stillReferenced = referencedPhotoPaths;
          final orphanPaths = [
            for (final path in latest.photoPaths)
              if (!stillReferenced.contains(path)) path,
          ];
          await RepairPhotoFiles.deleteAll(orphanPaths);
        }
        _refreshActiveRepairsCount();
        return true;
      }

      if (completedInfo != null) {
        // Пишем `PendingRepairUpdate` с `sourceDraftLocalId` и `unknownBaseEtag`
        // (для изменённой формы):
        // * при падении до удаления `PendingRepair` наличие `sourceDraftLocalId`
        //   завершит перенос на старте без двойной отправки;
        // * `unknownBaseEtag` защищает чужие изменения администратора на
        //   сервере до подтверждения ETag после снятия замка.
        final remainingPhotoErrors = <String, String>{
          for (final entry in latest.photoErrors.entries)
            if (remainingPhotos.contains(entry.key)) entry.key: entry.value,
        };
        final updateKey = await _upsertPendingUpdateForCompletedDraft(
          completed: completedInfo,
          ownerUuid: completedInfo.ownerUuid,
          ownerServer: completedInfo.ownerServer,
          comment: sameForm ? null : latest.comment,
          consumptions: sameForm ? null : latest.consumptions,
          submitForReview: sameForm ? null : latest.submitForReview,
          addPhotoPaths: remainingPhotos,
          addPhotoErrors: remainingPhotoErrors,
          photosOnly: sameForm,
          rejectIfNotOpen: lockedOnServer,
          sourceDraftLocalId: current.localId,
          defaultBaseEtag: sameForm ? null : unknownBaseEtag,
          allowServerCacheLookup: ownSession,
        );
        _draftSwap.recordCompletedDraft(current.localId, completedInfo);
        if (_draftSwap.markSuperseded(current.localId)) {
          final persisted =
              await _persistSupersededDraftIds(_draftSwap.supersededIds);
          if (!persisted) {
            _draftSwap.clearSuperseded(current.localId);
          }
        }
        // Черновик удаляем ПОСЛЕ сохранения `PendingRepairUpdate` и отметки
        // переноса: файлы из `remainingPhotos` уже удерживаются в
        // `pendingRepairUpdateBox`.
        try {
          await pendingRepairBox.delete(current.localId);
          if (_draftSwap.clearSuperseded(current.localId)) {
            await _persistSupersededDraftIds(_draftSwap.supersededIds);
          }
        } catch (e) {
          _outboxLog.warning(
            'не удалось удалить перенесённый черновик ${current.localId}: $e',
          );
        }
        if (latest.photoPaths.isNotEmpty) {
          final stillReferenced = referencedPhotoPaths;
          final orphanPaths = [
            for (final path in latest.photoPaths)
              if (!stillReferenced.contains(path)) path,
          ];
          await RepairPhotoFiles.deleteAll(orphanPaths);
        }
        if (!sameForm && !lockedOnServer && ownSession && serverRepair != null) {
          baseRefresh = (
            updateKey: updateKey,
            serverUuid: serverUuid!,
            serverRepair: serverRepair,
          );
        }
        _refreshActiveRepairsCount();
        return false;
      }

      await pendingRepairBox.put(
        current.localId,
        latest.copyWith(photoPaths: remainingPhotos),
      );
      _refreshActiveRepairsCount();
      return false;
    });

    if (baseRefresh != null && session == _accessSession) {
      await _refreshTransferredEditBase(
        updateKey: baseRefresh!.updateKey,
        repairUuid: baseRefresh!.serverUuid,
        serverRepair: baseRefresh!.serverRepair,
        session: session,
      );
    }
    return completed;
  }

  /// Подтягивает ETag версии [serverRepair] для правки [updateKey],
  /// перенесённой из черновика с защитным `unknownBaseEtag`.
  ///
  /// * Старый сервер без `edit-state` (404/405) — снимает `unknownBaseEtag`,
  ///   чтобы правка ушла без `If-Match`.
  /// * Актуальный сервер вернул состояние, совпадающее с [serverRepair] —
  ///   ставит реальный `etag` и `state`, и правка уйдёт без ложного 412.
  /// * Ремонт уже успели изменить (или нет связи) — оставляет `unknownBaseEtag`,
  ///   и при отправке сервер вернёт 412 вместо тихой перезаписи.
  Future<void> _refreshTransferredEditBase({
    required String updateKey,
    required String repairUuid,
    required Repair serverRepair,
    required int session,
  }) async {
    RepairEditBase? base;
    var unsupported = false;
    try {
      base = await api.getRepairEditState(repairUuid);
    } catch (error) {
      unsupported = isEditStateUnsupported(error);
    }
    if (session != _accessSession) return;
    final stored = pendingRepairUpdateBox.get(updateKey);
    if (stored == null ||
        stored.isRejected ||
        stored.baseEtag != unknownBaseEtag) {
      return;
    }
    if (unsupported) {
      await pendingRepairUpdateBox.put(updateKey, stored.withoutBase());
      return;
    }
    if (base == null || !editStateMatchesRepair(base.state, serverRepair)) {
      return;
    }
    await pendingRepairUpdateBox.put(
      updateKey,
      stored.withBase(etag: base.etag, state: base.state),
    );
  }

  /// Гарантирует перед отправкой или удалением перенесённой правки
  /// (`sourceDraftLocalId`), что исходный черновик не сможет «воскреснуть»
  /// после того, как правка уйдёт из `pendingRepairUpdateBox`.
  ///
  /// Возвращает `true`, если исходного черновика уже нет в `pendingRepairBox`,
  /// его удалось удалить прямо сейчас либо его отметка в `_supersededIds`
  /// надёжно записана на диск в `stringBox`. Если обе записи на диск не
  /// удались, возвращает `false`: отправку перенесённой правки откладываем,
  /// чтобы её `sourceDraftLocalId` продолжал удерживать исходник подавленным.
  @visibleForTesting
  Future<bool> ensureHandoffSourceSettled(String sourceDraftLocalId) {
    if (sourceDraftLocalId.isEmpty) return Future.value(true);
    return _draftSwap.runExclusive(() async {
      if (!pendingRepairBox.containsKey(sourceDraftLocalId)) {
        if (_draftSwap.clearSuperseded(sourceDraftLocalId)) {
          await _persistSupersededDraftIds(_draftSwap.supersededIds);
        }
        return true;
      }
      var markPersisted = _draftSwap.supersededIds.contains(sourceDraftLocalId);
      if (!markPersisted) {
        _draftSwap.markSuperseded(sourceDraftLocalId);
        markPersisted =
            await _persistSupersededDraftIds(_draftSwap.supersededIds);
        if (!markPersisted) {
          _draftSwap.clearSuperseded(sourceDraftLocalId);
        }
      }
      try {
        await pendingRepairBox.delete(sourceDraftLocalId);
        if (_draftSwap.clearSuperseded(sourceDraftLocalId)) {
          await _persistSupersededDraftIds(_draftSwap.supersededIds);
        }
        _refreshActiveRepairsCount();
        return true;
      } catch (e) {
        _outboxLog.warning(
          'не удалось удалить исходный черновик $sourceDraftLocalId '
          'перед отправкой перенесённой правки: $e',
        );
        return markPersisted;
      }
    });
  }

  /// Грузит снимки по одному и возвращает те, что отправить не удалось, и
  /// карту окончательных отказов по конкретным файлам (`path -> причина`).
  ///
  /// По одному, а не пачкой, — намеренно: сервер принимает список файлов
  /// одним запросом, но если он оборвётся на середине, узнать, какие снимки
  /// уже сохранились, будет неоткуда, и повтор их продублирует. Один файл —
  /// один запрос: успех означает ровно один принятый снимок, и путь тут же
  /// вычёркивается, а файл удаляется.
  ///
  /// Первая же временная неудача прекращает проход: связь пропала — остальные
  /// всё равно не уйдут, а долбить сервер незачем. Окончательный отказ по
  /// конкретному файлу (`400`, `413`, `422` или пустой ответ `2xx []`)
  /// фиксируется в `rejectedPhotos[path]` и НЕ блокирует остальные снимки.
  ///
  /// Дополнительно каждый снимок уходит со своим `Idempotency-Key`. Один файл
  /// на запрос защищает от дубля только тогда, когда ответ дошёл; если же
  /// связь оборвалась *после* сохранения на сервере, путь остаётся в очереди
  /// и повтор без ключа положил бы второй такой же снимок. Ключ считается от
  /// содержимого кадра (`RepairPhotoFiles.idempotencyKey`), поэтому он один и
  /// тот же при любом числе повторов — и совпадает с тем, под которым тот же
  /// кадр уже пытались отправить из карточки.
  ///
  /// [stop] — проверка конвейера «сменился аккаунт или вышли» (`switched()`:
  /// поколение кэша и номер сессии): сработала — следующий снимок не шлём
  /// (ушёл бы с чужим токеном или без него), он остаётся в оставшихся.
  Future<
      ({
        List<String> left,
        Map<String, String> rejectedPhotos,
        bool escalatableFailure,
      })> _uploadPhotos(
    String repairUuid,
    List<String> paths, {
    required bool Function() stop,
    Set<String> skipPaths = const {},
  }) async {
    final left = <String>[];
    final rejectedPhotos = <String, String>{};
    var failed = false;
    var escalatableFailure = false;
    for (final path in paths) {
      if (skipPaths.contains(path)) {
        // Снимок уже отклонён сервером в прошлом проходе — сохраняем файл на
        // диске до решения обходчика, но не мешаем отправке остальных фото.
        left.add(path);
        continue;
      }
      if (failed || stop()) {
        left.add(path);
        continue;
      }
      final readResult = await RepairPhotoFiles.readForUpload(path);
      if (readResult.status == PhotoReadStatus.missing) {
        // Файла действительно нет на диске — вычёркиваем: ждать его нечего.
        continue;
      }
      if (readResult.status == PhotoReadStatus.ioError ||
          readResult.bytes == null) {
        // Временная ошибка чтения (файл занят, сбой диска) — не теряем путь,
        // повторим на следующем цикле.
        failed = true;
        left.add(path);
        _outboxLog.warning(
          'не удалось прочитать снимок $path (повторим позже): '
          '${readResult.error}',
        );
        continue;
      }
      final bytes = readResult.bytes!;
      // Ещё раз — после чтения: оно асинхронное, и сменись сессия, пока
      // читался файл, снимок A ушёл бы с токеном B. Путь остаётся в
      // оставшихся, дальше не шлём — как при обрыве связи.
      if (stop()) {
        failed = true;
        left.add(path);
        continue;
      }
      final session = _accessSession;
      try {
        final uploaded = await api.uploadRepairPhotos(
          repairUuid,
          [base64Encode(bytes)],
          idempotencyKey: RepairPhotoFiles.idempotencyKey(repairUuid, bytes),
        );
        // Сервер допускает 2xx с пустым списком, если файл не прошёл валидацию
        // при запросе с ключом идемпотентности — и при повторе вернёт тот же
        // пустой список. Файл сохраняем, фиксируем причину отказа и НЕ
        // блокируем следующие валидные снимки в этой же пачке.
        final confirmed = uploaded.any(
          (photo) => photo.uuid.isNotEmpty || photo.url.isNotEmpty,
        );
        if (!confirmed) {
          left.add(path);
          rejectedPhotos[path] = PhotoUploadRejectedException.defaultMessage;
          _outboxLog.warning(
            'сервер не подтвердил сохранение снимка $path в ремонт $repairUuid',
          );
          continue;
        }
        await RepairPhotoFiles.delete(path);
      } catch (e) {
        // Ремонт ушёл из «Открыт» или нет прав/доступа — это не ошибка
        // конкретного файла: решает вызывающий (ждать начала, проверить
        // доступ или пометить всю запись). Принятые снимки уже удалены с
        // телефона, их путь следующая попытка просто пропустит.
        if (e is RepairNotOpenException ||
            e is AccessDeniedException ||
            e is WorkBlockedException) {
          rethrow;
        }
        if (e is AuthExpiredException) {
          _authExpiredFlag.raise(requestSession: session);
          failed = true;
          left.add(path);
          _outboxLog.warning(
              'снимок $path не загрузился в ремонт $repairUuid: $e');
          continue;
        }
        // Окончательный отказ сервера по снимку (`400` лимит 10 фото / формат /
        // размер, `413`, `422` и т.д.): повтор ничего не изменит. Файл
        // оставляем на диске, запоминаем русскую причину и не блокируем
        // остальные снимки.
        if (isPhotoRejectedByServer(e)) {
          left.add(path);
          rejectedPhotos[path] = repairErrorMessage(e);
          _outboxLog.warning(
            'сервер отклонил снимок $path в ремонт $repairUuid: $e',
          );
          continue;
        }
        if (_isEscalatableServerFailure(e)) {
          escalatableFailure = true;
        }
        failed = true;
        left.add(path);
        _outboxLog.warning(
            'снимок $path не загрузился в ремонт $repairUuid: $e');
      }
    }
    return (
      left: left,
      rejectedPhotos: rejectedPhotos,
      escalatableFailure: escalatableFailure,
    );
  }

  /// Удаляет снимки, убранные обходчиком без связи. Возвращает те, что
  /// удалить не удалось, и признак устойчивой ошибки сервера (500).
  ///
  /// Отсутствие снимка на сервере (его уже удалили с другого устройства) —
  /// это успех, а не ошибка: цель достигнута.
  Future<({List<String> left, bool escalatableFailure})> _deletePhotos(
    String repairUuid,
    List<String> photoUuids, {
    required bool Function() stop,
  }) async {
    final left = <String>[];
    var failed = false;
    var escalatableFailure = false;
    for (final uuid in photoUuids) {
      // Сменился аккаунт или вышли — как у загрузки: дальше не шлём.
      if (failed || stop()) {
        left.add(uuid);
        continue;
      }
      final session = _accessSession;
      try {
        await api.deleteRepairPhoto(repairUuid, uuid);
      } catch (e) {
        if (repairErrorMessage(e) == _photoNotFoundMessage) continue;
        // Ремонт ушёл из «Открыт», удалён, закрыт, нет прав/доступа или
        // версия ограничена — не сбой связи: решает вызывающий (ждать начала
        // или пометить правку с точной причиной). Повтор удаления уже
        // удалённых ранее кадров безвреден (404 по снимку — успех).
        if (e is RepairNotOpenException ||
            e is AccessDeniedException ||
            e is WorkBlockedException ||
            (e is ServerFailureException && !e.isTransient)) {
          rethrow;
        }
        if (e is AuthExpiredException) {
          _authExpiredFlag.raise(requestSession: session);
        }
        if (_isEscalatableServerFailure(e)) {
          escalatableFailure = true;
        }
        failed = true;
        left.add(uuid);
        _outboxLog.warning('снимок $uuid не удалён из ремонта $repairUuid: $e');
      }
    }
    return (left: left, escalatableFailure: escalatableFailure);
  }

  /// Ищет ремонт, занявший оборудование: сервер отвечает «Equipment is already
  /// in repair», но какой именно ремонт мешает — не говорит.
  ///
  /// Сначала перечитываем список: ремонт мог появиться только что и в
  /// офлайн-кэше его ещё нет. Если и после этого не нашёлся — значит он
  /// назначен на другого сотрудника, обходчику такие не отдают. Экран
  /// разрешения конфликта это переживёт: перенос всё равно был бы недоступен.
  /// Пометка «нет прав» у правки устарела: ремонт в кэше открыт, и сервер
  /// разрешает по нему работу (`execute` в `allowed_actions`).
  ///
  /// Так снимается отказ, полученный, пока ремонт был запланирован (работа
  /// по нему обходчику не положена — 403), — сам по себе он ушёл бы только
  /// со сменой доступа ([retryNoRightsRejections]), а её может и не быть.
  /// Настоящий отказ не трогаем, иначе пометка снималась и ставилась бы
  /// заново на каждом проходе — PATCH и GET впустую и мигающая карточка:
  /// * расход есть, а права на ЗИП нет;
  /// * сервер на отказе подтвердил, что ремонт открыт
  ///   ([RepairConflictKind.noRights]): `execute` бэкенд даёт без проверки
  ///   подразделения, а правку подразделение не пускает, и кэш после снятия
  ///   права ещё помнит `execute`.
  bool _noRightsRejectionIsStale(PendingRepairUpdate update) {
    if (!isRepairNoRightsMessage(update.lastError)) return false;
    if (update.kind == RepairConflictKind.noRights) return false;
    if (sectionAccess.consumptionsBlocked(update.consumptions)) return false;
    final repair = repairBox.get(update.repairUuid);
    return repair != null &&
        repair.isOpen &&
        repair.allows(RepairActions.execute) == true;
  }

  /// Что делать с правкой по ремонту [uuid] после 403 «нет прав». Кэш мог не
  /// знать о переносе ремонта на будущее — перечитывает ремонт с сервера и
  /// кладёт в кэш.
  ///
  /// * [_DeniedCheck.wait] — ремонт запланирован (правка ждёт его начала)
  ///   или, пока шёл запрос, сменился аккаунт: ответ отброшен, а правка не
  ///   нового обходчика — пометку в его очередь писать нельзя;
  /// * [_DeniedCheck.noRights] — ремонт открыт и он мой: отказ по правам
  ///   настоящий;
  /// * [_DeniedCheck.stateChanged] — дело не в правах: ремонт на
  ///   рассмотрении, закрыт или передан другому. Бэкенд и на это отвечает
  ///   403 `permission_denied` («Исполнитель может изменять только открытый
  ///   ремонт»), а «нет прав» назвало бы не ту причину;
  /// * [_DeniedCheck.unknown] — статус не уточнить: обычная пометка «нет
  ///   прав», её очередь снимет сама, когда ремонт в кэше откроется.
  ///
  /// Второе значение — свежий ремонт, если его удалось прочитать.
  Future<(_DeniedCheck, Repair?)> _checkDenied(String uuid) async {
    final generation = cacheGeneration;
    final readSeq = beginRepairRequest();
    try {
      final fresh = await api.getRepair(uuid);
      await upsertRepair(fresh, generation: generation, requestSeq: readSeq);
      if (isStaleCacheGeneration(generation) || fresh.isScheduled) {
        return (_DeniedCheck.wait, fresh);
      }
      final me = GlobalState.authUser?.uuid;
      final mine =
          fresh.isOpen && me != null && fresh.responsibleUserUuid == me;
      return (
        mine ? _DeniedCheck.noRights : _DeniedCheck.stateChanged,
        fresh,
      );
    } catch (_) {
      return (
        isStaleCacheGeneration(generation)
            ? _DeniedCheck.wait
            : _DeniedCheck.unknown,
        null,
      );
    }
  }

  /// Вид конфликта по свежему ремонту [fresh]: закрыт, передан другому или
  /// прочее.
  RepairConflictKind _conflictKindOf(Repair fresh) {
    if (fresh.isClosed) return RepairConflictKind.repairClosed;
    // Ремонт жив, но ответственный уже не мы — забрал другой обходчик или
    // переназначил администратор.
    final me = GlobalState.authUser?.uuid;
    final owner = fresh.responsibleUserUuid;
    if (me != null && owner != null && owner.isNotEmpty && owner != me) {
      return RepairConflictKind.repairReassigned;
    }
    return RepairConflictKind.other;
  }

  Future<String?> _findBlockingRepair(String equipmentUuid) async {
    String? search() {
      for (final repair in _repairs) {
        if (repair.equipmentUuid == equipmentUuid && repair.isActive) {
          return repair.uuid;
        }
      }
      return null;
    }

    final known = search();
    if (known != null) return known;
    await syncMyRepairs();
    return search();
  }

  /// Снимает пометку «нет прав» со всех отклонённых записей очередей —
  /// осмотров, наработки, черновиков и правок ремонтов, — а у осмотров ещё и
  /// «оборудование не найдено», у заявок «Проблема» — любой отказ
  /// ([retryRejectedProblemReports]). Возвращает, сколько записей вернулось
  /// в отправку.
  ///
  /// Зовётся, когда у обходчика поменялся доступ (другая версия профиля):
  /// администратор мог вернуть право, и записи должны уйти сами, без похода
  /// обходчика по экранам разбора. Если права так и нет, сервер откажет тем
  /// же — запись снова встанет с пометкой и будет ждать следующей смены
  /// доступа. Остальные отказы (нехватка ЗИП, «уже выполнил другой»,
  /// занятое оборудование) не трогаем: от смены доступа они не исчезают.
  Future<int> retryNoRightsRejections() async {
    var cleared = 0;
    // Сменился доступ вошедшего обходчика — пометки снимаем только с его
    // записей: у чужих свой доступ, и отправлять их всё равно не нам.
    final stamp = queueStamp();
    cleared += await _scanQueueLock.run(() async {
      var scansCleared = 0;
      for (final entry in scanBox.toMap().entries) {
        final scan = entry.value;
        if (!DataProvider._ownedBy(scan, stamp)) continue;
        // «Оборудование не найдено» — тоже про доступ (на сервере до `06b145f`
        // — чужое подразделение без флага «Осмотр без QR»). Флаг, роль и
        // выкладка `06b145f` меняют версию доступа.
        if (!isNoRightsReason(scan.lastError) &&
            !isEquipmentNotFoundReason(scan.lastError)) {
          continue;
        }
        final key = entry.key.toString();
        final pendingCopy = scanPendingBox.get(key);
        if (pendingCopy != null && DataProvider._ownedBy(pendingCopy, stamp)) {
          await scanPendingBox.delete(key);
          await stringBox.delete('scan_pending_$key');
        }
        scan.lastError = null;
        scan.lastErrorCode = null;
        scan.lastShortages = null;
        await scanBox.put(entry.key, scan);
        scansCleared++;
      }
      return scansCleared;
    });
    for (final entry in scanUsageBox.toMap().entries) {
      final usage = entry.value;
      if (!isMine(usage)) continue;
      if (!isNoRightsReason(usage.lastError)) continue;
      usage.lastError = null;
      await scanUsageBox.put(entry.key, usage);
      cleared++;
    }
    cleared += await _draftSwap.runExclusive(() async {
      var draftsCleared = 0;
      for (final draft in pendingRepairBox.values.toList()) {
        if (!isMine(draft)) continue;
        if (!isRepairNoRightsMessage(draft.lastError)) continue;
        await pendingRepairBox.put(draft.localId, draft.clearRejection());
        draftsCleared++;
      }
      return draftsCleared;
    });
    for (final update in pendingRepairUpdateBox.values.toList()) {
      if (!isMine(update)) continue;
      if (!isRepairNoRightsMessage(update.lastError)) continue;
      await pendingRepairUpdateBox.put(
          updateKeyOf(update), update.clearRejection());
      cleared++;
    }
    // Отказ заявки — не «нет прав», а «оборудование не видно», но от смены
    // доступа он тоже может уйти: роль с другими подразделениями.
    cleared += await retryRejectedProblemReports();
    if (cleared > 0) {
      refreshRejectedScansCount();
      refreshRejectedUsageCount();
      invalidateScanTaskCache();
      repairsRevision.value++;
      _outboxLog.warning(
          'доступ изменился — в отправку возвращено записей: $cleared');
    }
    return cleared;
  }

  /// Снимает пометку отказа со всех отклонённых заявок «Проблема» — их
  /// возьмёт следующий проход очереди. Возвращает, сколько снято.
  ///
  /// Зовётся из «Синхронизировать данные» и при смене доступа: отказ 404
  /// уйдёт сам, когда сервер начнёт пускать к оборудованию чужого
  /// подразделения или администратор поменяет роль.
  Future<int> retryRejectedProblemReports() async {
    var cleared = 0;
    for (final entry in periodicTaskBox.toMap().entries) {
      final task = entry.value;
      if (!task.isRejected || !isMine(task)) continue;
      // Отказ по компоненту (отключили/удалили) сам не пройдёт: ждёт выбора
      // обходчика («Создать на всё оборудование» или «Удалить»).
      if (task.componentUuid != null &&
          isComponentRefusalReason(task.rejectedReason)) {
        continue;
      }
      // Отказ валидации длины описания (> 500 символов) сам не пройдёт при
      // повторной синхронизации: оставляем отклонённым, чтобы не ломать
      // каждый ручной проход синхронизации.
      if ((task.serverUuid ?? '').isEmpty &&
          (task.description ?? '').length > 500) {
        continue;
      }
      // Окончательный отказ по фото созданной заявки (409 задачу уже взяли,
      // 404/410 удалена, > 10 МБ или битый файл) сам не пройдёт.
      if ((task.serverUuid ?? '').isNotEmpty &&
          isFinalProblemPhotoRejectionReason(task.rejectedReason)) {
        continue;
      }
      _periodicTaskFailureState.remove(entry.key.toString());
      await periodicTaskBox.put(entry.key, task.withRejection(null));
      cleared++;
    }
    if (cleared > 0) refreshRejectedProblemReportsCount();
    return cleared;
  }

  /// Повторить отправку отклонённого черновика вручную — с экрана списка.
  /// Снимает пометку об отказе, чтобы очередь снова взяла его в работу.
  Future<void> retryPendingRepair(String localId) async {
    final draft = pendingRepairBox.get(localId);
    if (draft == null) return;
    API.retryConnectionNow();
    _pendingRepairFailureState.remove(localId);
    await pendingRepairBox.put(localId, draft.clearRejection());
    await syncPendingRepairsFresh();
  }

  /// Отправляет правки существующих ремонтов, сделанные без связи.
  ///
  /// В отличие от черновиков создания, здесь нет ключа идемпотентности — он и
  /// не нужен: PATCH задаёт поля целиком, повтор с тем же телом приводит к
  /// тому же результату. Опасность другая: ремонт мог измениться на сервере,
  /// пока правка лежала в очереди. Такой отказ помечается конфликтом и ждёт
  /// решения человека, автоповторы по нему прекращаются.
  Future<int> syncPendingRepairUpdates() => _pendingRepairUpdatesSync.run(
        DataProvider._outboxPassGeneration,
        _runPendingRepairUpdatesPass,
      );

  /// Проход по правкам ремонтов, начавшийся не раньше вызова. Нужен тем, кто
  /// только что положил или разблокировал правку («Повторить», «Отправить мою
  /// правку», сохранение со снимками, ручная синхронизация): идущий фоновый
  /// проход снял снимок раньше и пропустил бы её.
  Future<int> syncPendingRepairUpdatesFresh() =>
      _pendingRepairUpdatesSync.runFresh(
        DataProvider._outboxPassGeneration,
        _runPendingRepairUpdatesPass,
      );

  Future<int> _runPendingRepairUpdatesPass() async {
    try {
      return await _syncPendingRepairUpdatesImpl();
    } finally {
      // По той же причине, что и у черновиков: пометка «не отправлено» в
      // строке списка появляется и снимается прямо здесь.
      repairsRevision.value++;
    }
  }

  Future<int> _syncPendingRepairUpdatesImpl() async {
    var sent = 0;
    for (var update in pendingRepairUpdateBox.values.toList()) {
      // Правка другого обходчика с его токеном не уходит (п. 1.5 отчёта).
      if (!isMine(update)) continue;
      // Сессия и поколение кэша — сразу за проверкой владельца, до первого
      // `await` (снятие устаревшей пометки ниже — уже ожидание): запомни мы их
      // позже, за это ожидание мог бы войти B, и проверка ниже приняла бы его
      // сессию за свою. Снимки и PATCH — несколько запросов подряд, и сменись
      // аккаунт посреди, следующий ушёл бы с токеном нового обходчика, а
      // ответ лёг бы в его кэш. Номер сессии — ради обычного выхода (см.
      // черновики).
      final session = _accessSession;
      final generation = cacheGeneration;
      bool switched() =>
          isStaleCacheGeneration(generation) || session != _accessSession;
      if (update.isRejected) {
        if (!_noRightsRejectionIsStale(update)) continue;
        // «Нет прав» устарело — сервер уже разрешает работу по ремонту.
        // Снимаем пометку и отправляем этим же проходом.
        update = update.clearRejection();
        await pendingRepairUpdateBox.put(updateKeyOf(update), update);
      }
      // Ремонт, пока правка лежала в очереди, перенесли на будущее (бэкенд
      // `7be3756`): работа по запланированному обходчику не положена, сервер
      // ответил бы 403, и правка встала бы с ложной причиной «нет прав».
      // Ждём молча: когда ремонт начнётся, синхронизация принесёт его
      // открытым, и правка уйдёт сама. Данные при этом не теряются.
      if (repairBox.get(update.repairUuid)?.isScheduled ?? false) continue;
      // Перенесённая из черновика правка не должна уходить и удаляться, пока
      // исходный черновик не удалён с диска или не подавлен устойчивой
      // отметкой в `stringBox` — иначе после перезапуска старый черновик
      // снова станет активным и сможет перезаписать более свежие данные.
      if ((update.sourceDraftLocalId ?? '').isNotEmpty) {
        final settled =
            await ensureHandoffSourceSettled(update.sourceDraftLocalId!);
        if (!settled || switched()) continue;
      }
      // Снаружи try по той же причине, что и у черновиков: в отказ должен
      // попасть объект с уже вычеркнутыми снимками и удалениями, а не
      // исходный — иначе следующая попытка проделает ту же работу заново.
      var current = update;
      final failureKey = updateKeyOf(current);
      try {
        // Фотографии — до PATCH, а не после. PATCH может перевести ремонт в
        // «На рассмотрении», и после этого сервер снимки уже не примет.
        // Внутри шага фото сначала выполняем удаления, чтобы освободить слоты
        // на сервере (лимит 10 снимков), и только если все удаления прошли —
        // загружаем новые кадры.
        if (current.hasPhotoWork) {
          final deleteResult = current.deletedPhotoUuids.isEmpty
              ? (left: const <String>[], escalatableFailure: false)
              : await _deletePhotos(
                  current.repairUuid,
                  current.deletedPhotoUuids,
                  stop: switched,
                );
          final ({
            List<String> left,
            Map<String, String> rejectedPhotos,
            bool escalatableFailure,
          }) photoResult;
          if (deleteResult.left.isEmpty && !switched()) {
            photoResult = await _uploadPhotos(
              current.repairUuid,
              current.photoPaths,
              stop: switched,
              skipPaths: current.photoErrors.keys.toSet(),
            );
          } else {
            photoResult = (
              left: List<String>.from(current.photoPaths),
              rejectedPhotos: const <String, String>{},
              escalatableFailure: false,
            );
          }
          // Вычёркиваем ушедшее из записи **в боксе**, а не из своей копии:
          // пока грузились снимки, обходчик мог добавить новые или поменять
          // правку — запись своей копией их бы затёрла.
          final stored = pendingRepairUpdateBox.get(updateKeyOf(current));
          if (stored == null) continue;
          current = afterPhotoUpload(
            stored: stored,
            sent: current,
            photosLeft: photoResult.left,
            deletesLeft: deleteResult.left,
          );
          final mergedPhotoErrors = <String, String>{
            for (final entry in current.photoErrors.entries)
              if (current.photoPaths.contains(entry.key))
                entry.key: entry.value,
            for (final entry in photoResult.rejectedPhotos.entries)
              if (current.photoPaths.contains(entry.key))
                entry.key: entry.value,
          };
          if (mergedPhotoErrors.isNotEmpty) {
            current = current.copyWith(photoErrors: mergedPhotoErrors);
            // Не затираем уже стоящий конфликт формы (например, `412
            // changedOnServer`): причина по снимкам хранится в `photoErrors`
            // отдельно, а статус `photosRejected` ставим только если нет
            // более приоритетного отказа формы.
            if (!current.isRejected ||
                current.kind == RepairConflictKind.photosRejected) {
              current = current.markRejected(
                reason: mergedPhotoErrors.values.first,
                conflictKind: RepairConflictKind.photosRejected.code,
              );
            }
          } else if ((deleteResult.escalatableFailure ||
                  photoResult.escalatableFailure) &&
              current.hasPhotoWork &&
              !current.isRejected &&
              _recordEscalatableOutboxFailure(
                  _pendingRepairUpdateFailureState, failureKey)) {
            current = current.markRejected(
              reason: 'Сервер длительное время не принимает фотографии '
                  'ремонта. Повторите отправку позже или отмените правку.',
              conflictKind: RepairConflictKind.other.code,
            );
            _outboxLog.severe(
                'фотографии правки ремонта ${current.repairUuid} эскалированы '
                'в отклонённые после устойчивых ошибок 500');
          }
          await pendingRepairUpdateBox.put(updateKeyOf(current), current);
          if (current.hasPhotoWork || current.isRejected) {
            // Связь пропала на фотографиях или сервер не принял снимок.
            continue;
          }
        }
        // Список снят в начале прохода, а проход долгий: пока уходили
        // предыдущие ремонты, обходчик мог сохранить в этом новую форму.
        // Отправленный по снимку PATCH (с уже готовыми ключом и телом) вернул
        // бы на сервер прежние поля. Перечитываем запись: форма другая —
        // отправляем её (сохранение формы сбрасывает готовое тело), а с новыми
        // снимками или отказом — следующим проходом.
        final latest = pendingRepairUpdateBox.get(updateKeyOf(current));
        if (latest == null) continue;
        // Новые снимки или отказ — сначала они, следующим проходом: PATCH
        // может перевести ремонт «На рассмотрение», и кадр, добавленный за
        // время ожидания, сервер потом не примет (ревью 01.12.2026).
        if (latest.hasPhotoWork || latest.isRejected) continue;
        if (!isSameQueuedEdit(latest, current) ||
            latest.photosOnly != current.photosOnly) {
          current = latest;
        }
        if (current.photosOnly) {
          // Запись создавалась только ради снимков (поздний кадр после
          // отправки черновика или оставшиеся фото после онлайн-сохранения):
          // после подтверждения фото завершаем её без PATCH полей, чтобы не
          // перезаписать чужие изменения на сервере без `If-Match`.
          final dropped = await _dropPhotosOnlyUpdate(current);
          if (dropped) {
            _pendingRepairUpdateFailureState.remove(failureKey);
            sent++;
          }
          continue;
        }
        // Расход есть, а права на ЗИП уже нет — не отправляем урезанной:
        // запись после отправки удаляется, и расход пропал бы. Исключение —
        // расход точно совпадает с уже сохранённым на сервере (обходчик
        // менял только комментарий): `PATCH` уйдёт без `actual_consumptions`.
        final cachedRepair = repairBox.get(current.repairUuid);
        final untouchedServerConsumptions = cachedRepair != null &&
            cachedRepair.detailsLoaded &&
            Repair.sameConsumptions(
              current.consumptions,
              cachedRepair.actualConsumptions,
            );
        if (sectionAccess.consumptionsBlocked(current.consumptions) &&
            !untouchedServerConsumptions) {
          if (!_isQueued(current)) continue;
          await _markQueuedEdit(
            current,
            (stored) => stored.markRejected(
              reason: repairNoRightsMessage,
              conflictKind: RepairConflictKind.noRights.code,
            ),
          );
          continue;
        }
        if (switched()) continue;
        // Ключ и тело — один раз, до запроса, и в бокс раньше отправки
        // ([PendingRepairUpdate.mutationKey]): потерянный ответ повторится
        // тем же ключом и тем же телом, и сервер не применит правку дважды.
        if (current.mutationKey == null || current.requestBody == null) {
          current = current.frozen(
            key: newIdempotencyKey(),
            body: repairUpdateBody(
              comment: current.comment,
              consumptions:
                  sectionAccess.consumptionsToSend(current.consumptions),
              submitForReview: current.submitForReview,
            ),
          );
          if (!_isQueued(current)) continue;
          await pendingRepairUpdateBox.put(updateKeyOf(current), current);
          if (switched()) continue;
        }
        // Старая запись очереди (до `e44b56a`) могла сохранить слабый тег
        // `W/...` из заголовка `ETag` после gzip-прокси. Снимать `W/` или
        // отправлять слабый тег в `If-Match` нельзя: перечитываем актуальный
        // `edit-state`. Если видимые поля не менялись — тихо обновляем тег на
        // сильный с сохранением исходного ключа повтора; если изменились (или
        // сильного тега нет) — переводим в конфликт и сохраняем черновик.
        if (current.baseEtag != null &&
            current.baseEtag != unknownBaseEtag &&
            !isStrongEditEtag(current.baseEtag)) {
          final freshBase = await api.getRepairEditState(current.repairUuid);
          if (switched() || !_isQueued(current)) continue;
          Map<String, dynamic>? freshMap;
          if (freshBase != null) {
            try {
              final decoded = jsonDecode(freshBase.state);
              if (decoded is Map) {
                freshMap = Map<String, dynamic>.from(decoded);
              }
            } catch (_) {
              freshMap = null;
            }
          }
          if (freshBase != null &&
              isStrongEditEtag(freshBase.etag) &&
              freshMap != null &&
              isSameRepairEditState(current.baseState, freshMap)) {
            current = current.withBase(
              etag: freshBase.etag,
              state: freshBase.state,
            );
            await pendingRepairUpdateBox.put(updateKeyOf(current), current);
            if (switched() || !_isQueued(current)) continue;
          } else {
            final server = await _fetchRepairQuietly(current.repairUuid);
            if (switched() || !_isQueued(current)) continue;
            if (_isDeliveredUpdate(current, server)) {
              await _dropSentUpdate(current, result: server);
              sent++;
              continue;
            }
            final status = freshMap?['status'];
            await _markQueuedEdit(
              current,
              (stored) => stored.markRejected(
                reason: RepairCardStrings.changedOnServerReason,
                serverStatus: status is String ? status : server?.status,
                conflictKind: RepairConflictKind.changedOnServer.code,
                serverEtag: freshBase != null && isStrongEditEtag(freshBase.etag)
                    ? freshBase.etag
                    : null,
                serverState: freshBase?.state,
              ),
            );
            continue;
          }
        }
        // Последняя сверка — непосредственно перед запросом, без `await`
        // между ней и отправкой: запись ключа выше тоже ожидание, и за него
        // могли сохранить форму или добавить снимок. Сверяется запись
        // целиком ([isReadyForPatch]).
        if (!isReadyForPatch(
          pendingRepairUpdateBox.get(updateKeyOf(current)),
          current,
        )) {
          continue;
        }
        final patchSeq = beginRepairRequest();
        final repair = await api.sendRepairUpdate(
          current.repairUuid,
          current.requestBody!,
          idempotencyKey: current.mutationKey,
          // Основа правки, если карточку открывали со связью (решение 22.11):
          // ремонт с тех пор изменили — 412, а не тихая перезапись.
          ifMatch: current.baseEtag,
        );
        await upsertRepair(
          repair,
          generation: generation,
          requestSeq: patchSeq,
        );
        // Правку могли поменять в карточке, пока шёл запрос, — тогда новая
        // остаётся в очереди ([_dropSentUpdate]).
        _pendingRepairUpdateFailureState.remove(failureKey);
        await _dropSentUpdate(current, result: repair);
        sent++;
      } catch (e) {
        // Аккаунт сменился, пока шёл запрос: отказ мог прийти на токен
        // нового обходчика — правку прежнего не помечаем и не разбираем.
        if (switched()) continue;
        if (e is AuthExpiredException) {
          _authExpiredFlag.raise(requestSession: session);
          continue;
        }
        if (isRetryableRepairError(e)) {
          if (_isEscalatableServerFailure(e) &&
              _recordEscalatableOutboxFailure(
                  _pendingRepairUpdateFailureState, failureKey)) {
            await _markQueuedEdit(
              current,
              (stored) => stored.markRejected(
                reason: 'Сервер длительное время не принимает правку ремонта. '
                    'Повторите отправку позже или отмените правку.',
                conflictKind: RepairConflictKind.other.code,
              ),
            );
            _outboxLog.severe(
                'правка ремонта ${current.repairUuid} эскалирована в '
                'отклонённые после устойчивых ошибок 500: $e');
          }
          continue;
        }
        _pendingRepairUpdateFailureState.remove(failureKey);
        // Ремонт изменили после того, как обходчик открыл карточку (412 на
        // `If-Match`, бэкенд `d22727e` / `e44b56a`).
        if (e is StaleRevisionException) {
          if (!_isQueued(current)) continue;
          var resolvedCurrent = e.current;
          var resolvedState = jsonEncode(e.current);
          String? resolvedEtag =
              isStrongEditEtag(e.currentEtag) ? e.currentEtag : null;
          if (resolvedEtag == null) {
            RepairEditBase? fresh;
            try {
              fresh = await api.getRepairEditState(current.repairUuid);
            } catch (err) {
              if (switched()) continue;
              if (isRetryableRepairError(err)) continue;
              fresh = null;
            }
            if (switched() || !_isQueued(current)) continue;
            if (fresh != null && isStrongEditEtag(fresh.etag)) {
              Map<String, dynamic>? freshMap;
              try {
                final decoded = jsonDecode(fresh.state);
                if (decoded is Map) {
                  freshMap = Map<String, dynamic>.from(decoded);
                }
              } catch (_) {}
              if (freshMap != null) {
                // Берём пару (etag, state) атомарно из одного ответа, чтобы
                // не показать старый снимок поверх более нового ETag.
                resolvedEtag = fresh.etag;
                resolvedState = fresh.state;
                resolvedCurrent = freshMap;
              }
            }
          }
          // Сдвинулось только время изменения (например, от снимков этой же
          // правки) — видимого нечего показывать, уходим на новый сильный ETag.
          if (resolvedEtag != null &&
              isSameRepairEditState(current.baseState, resolvedCurrent)) {
            await _markQueuedEdit(
              current,
              (stored) =>
                  stored.rebased(etag: resolvedEtag!, state: resolvedState),
            );
            continue;
          }
          // Правка могла дойти, а ответ потеряться: повтор с тем же ключом
          // сервер узнаёт раньше ETag, но ключ мог смениться (правку
          // пересобрали) — сверяем с ремонтом ([isSubmissionDelivered]).
          final server = await _fetchRepairQuietly(current.repairUuid);
          if (switched()) continue;
          if (!_isQueued(current)) continue;
          if (_isDeliveredUpdate(current, server)) {
            await _dropSentUpdate(current, result: server);
            sent++;
            continue;
          }
          final status = resolvedCurrent['status'];
          await _markQueuedEdit(
            current,
            (stored) => stored.markRejected(
              reason: RepairCardStrings.changedOnServerReason,
              serverStatus: status is String ? status : server?.status,
              conflictKind: RepairConflictKind.changedOnServer.code,
              serverEtag: resolvedEtag,
              serverState: resolvedState,
            ),
          );
          _outboxLog.severe(
              'правка ремонта ${current.repairUuid} отклонена: ремонт '
              'изменили на сервере');
          continue;
        }
        // 412 `stale_revision` без снимка `detail.current` (спецификация 1.1):
        // перечитываем карточку и актуальное состояние, сохраняя черновик.
        if (e is ServerFailureException &&
            e.statusCode == 412 &&
            e.errorCode == StaleRevisionException.code) {
          if (!_isQueued(current)) continue;
          RepairEditBase? fresh;
          try {
            fresh = await api.getRepairEditState(current.repairUuid);
          } catch (err) {
            if (switched()) continue;
            if (isRetryableRepairError(err)) continue;
            fresh = null;
          }
          if (switched() || !_isQueued(current)) continue;
          final server = await _fetchRepairQuietly(current.repairUuid);
          if (switched() || !_isQueued(current)) continue;
          if (_isDeliveredUpdate(current, server)) {
            await _dropSentUpdate(current, result: server);
            sent++;
            continue;
          }
          String? status = server?.status;
          if (fresh != null) {
            try {
              final decoded = jsonDecode(fresh.state);
              if (decoded is Map && decoded['status'] is String) {
                status = decoded['status'] as String;
              }
            } catch (_) {}
          }
          await _markQueuedEdit(
            current,
            (stored) => stored.markRejected(
              reason: RepairCardStrings.changedOnServerReason,
              serverStatus: status,
              conflictKind: RepairConflictKind.changedOnServer.code,
              serverEtag:
                  fresh != null && isStrongEditEtag(fresh.etag)
                      ? fresh.etag
                      : null,
              serverState: fresh?.state,
            ),
          );
          continue;
        }
        // Ремонт ушёл из «Открыт» — 409 `repair_not_open` со статусом
        // (бэкенд `8a88247`). Причина известна из ответа, угадывать её по
        // 403 и перечитанному ремонту ([_checkDenied]) не нужно.
        if (e is RepairNotOpenException) {
          if (e.isScheduled) {
            // Перенесли на будущее — правка ждёт начала, без пометки.
            // Ремонт перечитываем один раз: кэш ещё считает его открытым, и
            // без этого каждый проход слал бы PATCH заново (см. проверку
            // `isScheduled` в начале цикла).
            await _checkDenied(current.repairUuid);
            continue;
          }
          // Снова открыт (успели вернуть на доработку) — следующий проход.
          if (e.status == RepairStatuses.open) continue;
          // «На рассмотрении», а обходчик и отправлял на проверку — возможно,
          // правка дошла и потерялся ответ. Сверяем с сервером
          // ([isSubmissionDelivered]).
          if (e.status == RepairStatuses.underReview &&
              current.submitForReview) {
            final server = await _fetchRepairQuietly(current.repairUuid);
            if (switched()) continue;
            if (_isDeliveredUpdate(current, server)) {
              if (!_isQueued(current)) continue;
              await _dropSentUpdate(current, result: server);
              sent++;
              continue;
            }
          }
          if (!_isQueued(current)) continue;
          await _markQueuedEdit(
            current,
            (stored) => stored.markRejected(
              reason: stored.photosOnly &&
                      e.status == RepairStatuses.underReview
                  ? RepairCardStrings.photosAfterSubmit
                  : repairNotOpenMessage(e.status),
              serverStatus: e.status,
              conflictKind: stored.photosOnly
                  ? RepairConflictKind.photosRejected.code
                  : e.status == RepairStatuses.closed
                      ? RepairConflictKind.repairClosed.code
                      : RepairConflictKind.other.code,
            ),
          );
          _outboxLog.severe(
              'правка ремонта ${current.repairUuid} отклонена: ремонт '
              '«${e.status}»: $e');
          continue;
        }
        // Сервер прошлой версии заголовка `X-Repair-Conflict-Format` не знает
        // и на то же самое отвечает 403 — для него обход ниже остаётся.
        //
        // У роли нет права на это действие с ремонтом. Ремонт перечитывать
        // незачем — дело не в нём, и без права сервер его, скорее всего, и
        // не отдаст, а ответ «нет доступа к ремонту» превратился бы в
        // окончательное «передан другому». Помечаем своей причиной: по ней
        // правка уйдёт заново, когда доступ поменяется
        // ([retryNoRightsRejections]).
        if (e is AccessDeniedException && e.isNoRights) {
          // Кроме одного случая: ремонт перенесли на будущее, а кэш об этом
          // ещё не знал. Работа по запланированному обходчику не положена —
          // отсюда 403, — но право-то есть, и пометка «нет прав» правку
          // похоронила бы: снимается она только сменой доступа. Уточняем
          // статус у сервера; запланирован — кладём свежий ремонт в кэш и
          // оставляем правку ждать его начала (см. проверку в начале цикла).
          // Ремонт ушёл из «Открыт» или передан другому — это не права, а
          // конфликт состояния: помечаем так же, как прочий отказ ниже.
          final (check, fresh) = await _checkDenied(current.repairUuid);
          if (check == _DeniedCheck.wait) continue;
          // Перечитывание — ещё один запрос: вышли или сменился аккаунт за
          // него — GET упал бы без токена, а пометка легла бы на правку A.
          if (switched()) continue;
          if (!_isQueued(current)) continue;
          final changed = check == _DeniedCheck.stateChanged ? fresh : null;
          // Сервер прошлой версии отвечает на то же 403: отправка на проверку
          // могла дойти, а ответ потеряться ([isSubmissionDelivered]).
          if (_isDeliveredUpdate(current, changed)) {
            await _dropSentUpdate(current, result: changed);
            sent++;
            continue;
          }
          await _markQueuedEdit(
            current,
            (stored) => stored.markRejected(
              reason: changed != null
                  ? repairErrorMessage(e)
                  : repairNoRightsMessage,
              serverStatus: changed?.status,
              conflictKind: changed != null
                  ? _conflictKindOf(changed).code
                  : check == _DeniedCheck.noRights
                      ? RepairConflictKind.noRights.code
                      : RepairConflictKind.other.code,
            ),
          );
          _outboxLog.severe(changed != null
              ? 'правка ремонта ${current.repairUuid} отклонена: ремонт '
                  '«${changed.status}»: $e'
              : 'правка ремонта ${current.repairUuid} отклонена: нет прав: $e');
          continue;
        }
        // Сервер отказал. Чтобы обходчику было что показать, дочитываем
        // текущее состояние ремонта — чаще всего окажется, что администратор
        // закрыл ремонт или передал его другому.
        String? serverStatus;
        Repair? server;
        var kind = isPermanentRepairError(e)
            ? RepairConflictKind.permanent
            : RepairConflictKind.other;
        final readSeq = beginRepairRequest();
        try {
          final fresh = await api.getRepair(current.repairUuid);
          server = fresh;
          serverStatus = fresh.status;
          await upsertRepair(
            fresh,
            generation: generation,
            requestSeq: readSeq,
          );
          final serverKind = _conflictKindOf(fresh);
          if (serverKind != RepairConflictKind.other) {
            kind = serverKind;
          }
        } catch (readError) {
          // Доступа к ремонту больше нет — верный признак передачи другому
          // сотруднику: обходчику отдают только свои и своей должности.
          if (repairErrorMessage(readError) == _noAccessMessage) {
            kind = RepairConflictKind.repairReassigned;
          }
          // Иначе связь пропала сразу после отказа: вид останется прежним,
          // экран разрешения это переживёт.
        }
        // Как в ветке 403: за перечитывание могли выйти или сменить аккаунт.
        if (switched()) continue;
        // Правку могли удалить с экрана, пока запрос был в полёте, —
        // возвращать её в бокс нельзя.
        if (!_isQueued(current)) continue;
        // Перечитанный ремонт «На рассмотрении» ровно с правкой обходчика —
        // она дошла, потерялся ответ ([isSubmissionDelivered]).
        if (_isDeliveredUpdate(current, server)) {
          await _dropSentUpdate(current, result: server);
          sent++;
          continue;
        }
        await _markQueuedEdit(
          current,
          (stored) => stored.markRejected(
            reason: repairErrorMessage(e),
            serverStatus: serverStatus,
            conflictKind: kind.code,
          ),
        );
        _outboxLog.severe(
            'правка ремонта ${current.repairUuid} отклонена сервером: $e');
      }
    }
    return sent;
  }

  /// Переносит содержимое черновика в уже существующий ремонт и удаляет
  /// черновик. Доступно только когда ответственный по этому ремонту —
  /// текущий обходчик.
  ///
  /// Правила слияния выбраны так, чтобы ничего не пропало и ничего не
  /// удвоилось:
  /// * комментарий черновика **дописывается** к имеющемуся, а не заменяет его;
  /// * позиции расхода добавляются только те, которых в ремонте ещё нет.
  ///   Количества по совпадающим позициям не складываются: расход — это
  ///   списание со склада, и удваивать его молча нельзя. Такую позицию
  ///   обходчик поправит руками в карточке.
  ///
  /// Восстанавливаемо, как автоматический перенос (ревью 01.12.2026): правка
  /// получателя пишется со ссылкой на исходник (`sourceDraftLocalId`), а
  /// исходник помечается заменённым до удаления. Оборвись процесс между
  /// записью правки и удалением черновика — исходник не уйдёт на сервер вторым
  /// ремонтом и не перенесётся повторно, а старт доудалит его
  /// ([ensureHandoffSourceSettled]).
  Future<void> transferDraftToRepair(PendingRepair draft, Repair target) async {
    // Фиксируем владельца и сервер синхронно ДО любого `await`: если за время
    // ожидания `ensureHandoffSourceSettled` на телефоне войдёт коллега Б,
    // данные А не должны лечь в правку Б (ревью 01.12.2026).
    final initialStamp = queueStamp();
    final ownerUuid = (draft.ownerUuid?.isNotEmpty == true)
        ? draft.ownerUuid
        : initialStamp.owner;
    final ownerServer = (draft.ownerServer?.isNotEmpty == true)
        ? draft.ownerServer!
        : initialStamp.server;
    final stamp = (
      owner: ownerUuid,
      server: ownerServer,
      generation: initialStamp.generation,
    );

    // У правки получателя (того же владельца!) уже есть свой исходник от
    // прошлого переноса — доводим его, прежде чем ссылка перезапишется.
    final previousSource =
        pendingUpdateFor(target.uuid, stamp: stamp)?.sourceDraftLocalId;
    if ((previousSource ?? '').isNotEmpty && previousSource != draft.localId) {
      if (!await ensureHandoffSourceSettled(previousSource!)) {
        throw StateError('прежний перенос в этот ремонт не завершён');
      }
    }

    // Слияние, запись правки и удаление исходника — под `_draftSwap.runExclusive`
    // и строго под закреплённым `stamp` (А): смена учётки на Б не перенаправит
    // запись в очередь Б, а повторный вызов не продублирует данные.
    final transferred = await _draftSwap.runExclusive(() async {
      final currentDraft = pendingRepairBox.get(draft.localId);
      final existing = pendingUpdateFor(target.uuid, stamp: stamp);
      if (currentDraft == null) {
        return existing?.sourceDraftLocalId == draft.localId;
      }
      if ((currentDraft.serverUuid ?? '').isNotEmpty) {
        return false;
      }

      // Основой берём уже лежащую в очереди правку этого ремонта того же
      // владельца, а не только серверное состояние: обходчик мог править
      // ремонт офлайн раньше.
      final baseComment = (existing?.comment ?? target.comment ?? '').trim();
      final baseConsumptions =
          existing?.consumptions ?? target.actualConsumptions;

      final draftComment = draft.comment.trim();
      final comments = <String>[
        if (baseComment.isNotEmpty) baseComment,
        if (draftComment.isNotEmpty && !baseComment.contains(draftComment))
          draftComment,
      ];

      final merged = List<RepairConsumption>.from(baseConsumptions);
      final present = merged.map((item) => item.sparePartUuid).toSet();
      for (final item in draft.consumptions) {
        if (present.add(item.sparePartUuid)) merged.add(item);
      }

      final mergedPhotos = <String>[
        ...?existing?.photoPaths,
        for (final path in currentDraft.photoPaths)
          if (!(existing?.photoPaths.contains(path) ?? false)) path,
        for (final path in draft.photoPaths)
          if (!(existing?.photoPaths.contains(path) ?? false) &&
              !currentDraft.photoPaths.contains(path))
            path,
      ];

      await savePendingRepairUpdate(PendingRepairUpdate(
        repairUuid: target.uuid,
        repairId: target.id,
        equipmentName: target.equipmentName,
        // Статус, от которого правка отсчитывается, — тот же, что был у
        // прошлой правки: она уже привязана к состоянию, которое обходчик видел.
        baseStatus: existing?.baseStatus ?? target.status,
        createdAt: DateTime.now(),
        comment: comments.join('\n'),
        consumptions: merged,
        // Снимки переезжают вместе с остальным — файлы уже на устройстве, и
        // терять их при переносе нельзя.
        photoPaths: mergedPhotos,
        // Удаления, о которых сервер ещё не знает, тоже нельзя потерять.
        deletedPhotoUuids: existing?.deletedPhotoUuids ?? const [],
        // Намерение отправить на рассмотрение сохраняем от любой из сторон.
        submitForReview:
            (existing?.submitForReview ?? false) || draft.submitForReview,
        // Основа для If-Match — прошлой правки: на ней она и держится.
        baseEtag: existing?.baseEtag,
        baseState: existing?.baseState,
        sourceDraftLocalId: draft.localId,
        ownerUuid: ownerUuid,
        ownerServer: ownerServer,
      ));
      // Исходник — заменённым до удаления: обрыв между шагами не отправит его.
      if (_draftSwap.markSuperseded(draft.localId)) {
        final persisted =
            await _persistSupersededDraftIds(_draftSwap.supersededIds);
        if (!persisted) _draftSwap.clearSuperseded(draft.localId);
      }
      // Черновик убираем из бокса напрямую: deletePendingRepair снёс бы и файлы
      // снимков, которые только что перешли к правке.
      await pendingRepairBox.delete(draft.localId);
      _pendingRepairFailureState.remove(draft.localId);
      if (_draftSwap.clearSuperseded(draft.localId)) {
        await _persistSupersededDraftIds(_draftSwap.supersededIds);
      }
      _refreshActiveRepairsCount();
      return true;
    });

    if (!transferred) return;
    // Если за время переноса сессия сменилась, правка уже безопасно лежит в
    // очереди А и уедет при его возврате — не запускаем отправку под токеном Б.
    if (isStaleCacheGeneration(stamp.generation) ||
        !isQueueOwner(
          ownerUuid,
          _currentUserUuid,
          ownerServer: ownerServer,
          currentServer: API.baseUrl,
        )) {
      return;
    }
    // Связь может быть прямо сейчас — тогда правка уедет, не дожидаясь цикла.
    await syncPendingRepairUpdatesFresh();
  }

  /// Пересоздаёт отклонённый черновик без привязки к компоненту — на всё
  /// оборудование — когда выбранный компонент стал недоступен (`409
  /// inactive_component` / `422 invalid_component`).
  ///
  /// Операция идемпотентна и восстанавливаема после обрыва между записью и
  /// удалением:
  /// * ключ нового черновика ([PendingRepair.withoutComponentId]) вычисляется
  ///   детерминированно от `draft.localId`, поэтому повторный вызов не создаст
  ///   второй `Idempotency-Key`;
  /// * если замена уже лежит в боксе (приложение упало после записи замены),
  ///   она не перезаписывается — доудаляется только старый черновик;
  /// * повторный параллельный вызов для того же `draft.localId` присоединяется
  ///   к уже идущей операции.
  Future<PendingRepair?> recreateDraftWithoutComponent(
    PendingRepair draft,
  ) =>
      _recreateDraftReplacement(
        draft,
        replacementIdOf: PendingRepair.withoutComponentId,
        transform: (source) => source.withoutComponent(),
      );

  /// Выход из тупика черновика ремонта после `400 "Норма расхода не найдена
  /// для выбранного оборудования"`: создаёт замену без нормы расхода
  /// ([PendingRepair.withoutNorm]) с детерминированным ключом
  /// ([PendingRepair.withoutNormId]) под тем же координатором замков, что и
  /// [recreateDraftWithoutComponent].
  Future<PendingRepair?> recreateDraftWithoutNorm(
    PendingRepair draft,
  ) =>
      _recreateDraftReplacement(
        draft,
        replacementIdOf: PendingRepair.withoutNormId,
        transform: (source) => source.withoutNorm(),
      );

  Future<PendingRepair?> _recreateDraftReplacement(
    PendingRepair draft, {
    required String Function(String sourceLocalId) replacementIdOf,
    required PendingRepair Function(PendingRepair source) transform,
  }) {
    // Фиксируем владельца и сервер синхронно ДО ожидания замка.
    final ownerUuid = draft.ownerUuid ?? _currentUserUuid;
    final ownerServer = draft.ownerServer ?? API.baseUrl;
    return _draftSwap.recreateWithoutComponent(
      draft,
      performSwap: () async {
        // Повторно читаем черновик внутри замка: пока ждали, его могли
        // удалить, обновить фото или успеть создать ремонт на сервере.
        final current = pendingRepairBox.get(draft.localId);
        if ((current?.serverUuid ?? '').isNotEmpty) return current!;
        final replacementId = replacementIdOf(draft.localId);
        final existing = pendingRepairBox.get(replacementId);
        if (existing == null && current == null) {
          // Исходник уже удалён (или завершён) — не воскрешаем его из копии
          // с экрана.
          return null;
        }
        // Замену собираем из перечитанного `current`, накладывая введённые на
        // экране комментарий и расход — так свежие снимки и владелец не
        // потеряются.
        final replacement = existing ??
            transform(
              current!.copyWith(
                comment: draft.comment,
                consumptions: List<RepairConsumption>.from(
                  draft.consumptions,
                ),
              ),
            );
        replacement.ownerUuid ??= current?.ownerUuid ?? ownerUuid;
        replacement.ownerServer ??= current?.ownerServer ?? ownerServer;
        if (existing == null) {
          await _putPendingRepair(replacement);
        }
        var markPersisted = _draftSwap.supersededIds.contains(draft.localId);
        if (!markPersisted && _draftSwap.markSuperseded(draft.localId)) {
          markPersisted =
              await _persistSupersededDraftIds(_draftSwap.supersededIds);
          if (!markPersisted) {
            _draftSwap.clearSuperseded(draft.localId);
          }
        }
        var originalDeleted = !pendingRepairBox.containsKey(draft.localId);
        if (!originalDeleted) {
          try {
            await pendingRepairBox.delete(draft.localId);
            _pendingRepairFailureState.remove(draft.localId);
            originalDeleted = true;
            if (_draftSwap.clearSuperseded(draft.localId)) {
              await _persistSupersededDraftIds(_draftSwap.supersededIds);
            }
          } catch (e) {
            // Замена уже на диске; если отметка в `stringBox` подтверждена,
            // исходник останется скрытым и доудалится позже.
            _outboxLog.warning(
              'не удалось удалить заменённый черновик ${draft.localId}: $e',
            );
          }
        }
        if (!originalDeleted && !markPersisted) {
          // Ни исходник не удалён, ни устойчивая отметка не записалась на
          // диск: запускать отправку замены нельзя, иначе после перезапуска
          // исходник вернётся в список и очередь.
          _refreshActiveRepairsCount();
          throw StateError(
            'Не удалось зафиксировать замену черновика ${draft.localId}',
          );
        }
        _refreshActiveRepairsCount();
        return replacement;
      },
      // Свежий проход — строго после снятия замка: идущий фоновый проход снял
      // снимок бокса до добавления нового черновика и пропустил бы его.
      syncAfterSwap: syncPendingRepairsFresh,
    );
  }

  /// Повторить отправку правки после разбора конфликта.
  Future<void> retryPendingRepairUpdate(String repairUuid) async {
    final update = pendingUpdateFor(repairUuid);
    if (update == null) return;
    API.retryConnectionNow();
    final key = updateKeyOf(update);
    _pendingRepairUpdateFailureState.remove(key);
    await pendingRepairUpdateBox.put(
      key,
      update.clearRejection(),
    );
    await syncPendingRepairUpdatesFresh();
  }

  /// «Отправить мою правку» после 412 ([RepairConflictKind.changedOnServer]):
  /// обходчик видел, что на сервере сейчас, и отправляет свою правку поверх —
  /// с сильным ETag этого состояния. Изменят ремонт ещё раз — снова 412.
  Future<void> resendRepairUpdateOverServer(String repairUuid) async {
    final update = pendingUpdateFor(repairUuid);
    if (update == null) return;
    final session = _accessSession;
    final generation = cacheGeneration;
    final key = updateKeyOf(update);
    var etag = update.serverEtag;
    var state = update.serverState;
    API.retryConnectionNow();
    _pendingRepairUpdateFailureState.remove(key);
    // Если в старом конфликте остался слабый `W/...` или тег не пришёл с 412,
    // перечитываем сильный `X-Edit-ETag`: при совпадении снимка отправляем,
    // иначе обновляем конфликт для повторного подтверждения обходчика.
    if (etag == null || !isStrongEditEtag(etag) || state == null) {
      final RepairEditBase? fresh;
      try {
        fresh = await api.getRepairEditState(repairUuid);
      } on AuthExpiredException {
        _authExpiredFlag.raise(requestSession: session);
        return;
      }
      if (session != _accessSession || isStaleCacheGeneration(generation)) {
        return;
      }
      final latest = pendingRepairUpdateBox.get(key);
      if (latest == null) return;
      if (fresh == null || !isStrongEditEtag(fresh.etag)) return;
      Map<String, dynamic>? freshMap;
      try {
        final decoded = jsonDecode(fresh.state);
        if (decoded is Map) freshMap = Map<String, dynamic>.from(decoded);
      } catch (_) {}
      final seenMatches = state != null &&
          freshMap != null &&
          isSameRepairEditState(state, freshMap);
      if (!seenMatches) {
        final status = freshMap?['status'];
        await pendingRepairUpdateBox.put(
          key,
          latest.markRejected(
            reason: RepairCardStrings.changedOnServerReason,
            serverStatus: status is String ? status : latest.serverStatus,
            conflictKind: RepairConflictKind.changedOnServer.code,
            serverEtag: fresh.etag,
            serverState: fresh.state,
          ),
        );
        return;
      }
      etag = fresh.etag;
      state = fresh.state;
    }
    final latest = pendingRepairUpdateBox.get(key);
    if (latest == null) return;
    await pendingRepairUpdateBox.put(
      key,
      latest.rebased(etag: etag, state: state),
    );
    await syncPendingRepairUpdatesFresh();
  }

  /// Отправляет наработку, снятую обходчиком при сканировании.
  ///
  /// Отказ по существу помечается и больше не повторяется — как у осмотров и
  /// ремонтов. Раньше эта очередь была единственной без такой пометки: любая
  /// ошибка возвращала запись в бокс, и невыполнимый запрос (значение меньше
  /// предыдущего, параметр удалён, отозваны права) крутился в ней вечно.
  ///
  /// Стоило это дорого не самой наработке, а осмотрам: закрытие задачи ТО
  /// намеренно ждёт, пока уедет наработка по тому же оборудованию, — и
  /// зависало вместе с ней навсегда, вместе со списанием ЗИП и без единого
  /// слова на экране.
  ///
  /// Проход идёт один: повторный вызов (фоновый цикл и ручная синхронизация
  /// пересекаются) присоединяется к идущему и дожидается его. Отказывать
  /// нельзя — ручная синхронизация сразу за наработкой отправляет осмотры, и
  /// осмотр, ждущий наработку, проверил бы её раньше, чем она уедет.
  Future<void> syncUsageScans() =>
      _usageSync.run(DataProvider._outboxPassGeneration, _syncUsageScansImpl);

  /// Проход по наработке, начавшийся не раньше вызова — для ручной
  /// синхронизации: фоновый проход мог начаться до того, как обходчик внёс
  /// показание, и в его снимке его нет. См. [GenerationPass.runFresh].
  Future<void> syncUsageScansFresh() => _usageSync.runFresh(
      DataProvider._outboxPassGeneration, _syncUsageScansImpl);

  Future<void> _syncUsageScansImpl() async {
    // Дораскладываем пакеты, оставшиеся в журнале после временной ошибки записи
    // (например, если обходчик вышел из формы и нажал «Синхронизировать данные»).
    await recoverPendingInspectionSubmissionsSafely();
    for (final usage in scanUsageBox.values.toList()) {
      // Наработка другого обходчика с его токеном не уходит (п. 1.5 отчёта).
      if (!isMine(usage)) continue;
      // Отклонённые не долбим на каждом проходе: причина сама не изменится,
      // решение за обходчиком — повторить или выбросить.
      if (usage.isRejected) continue;
      final key = usage.key();
      // Запись ещё раскладывается из пакета формы — публикуется после удаления
      // журнала ([DataProvider.enqueueInspectionSubmission]).
      if (_stagingQueueKeys.contains(key)) continue;
      // Снимок мог устареть, пока шёл проход: запись уже удалили.
      if (!scanUsageBox.containsKey(key)) continue;
      // Более раннее показание по тому же оборудованию — в том числе внутри
      // осмотра — уходит первым, иначе счётчик откатится назад.
      if (isUsageOrderBlocked(
        (equipmentUuid: usage.equipmentUuid, createdAt: usage.createdAt),
        exceptKey: key,
      )) {
        continue;
      }
      final session = _accessSession;
      // Поколение и сессия — до первого `await`: перекладка в «в полёте» — это
      // ожидание, и сменись за него аккаунт, наработка A ушла бы с токеном B,
      // а отказ на него пометил бы её. Сверяемся перед запросом и в `catch`.
      final generation = cacheGeneration;
      bool switched() =>
          isStaleCacheGeneration(generation) || session != _accessSession;
      _inFlightQueueKeys.add(key);
      try {
        // Ключ показания — один раз, до первой отправки, и в бокс вместе с
        // перекладкой ниже ([UsageUpdate.eventId]): повтор после потерянного
        // ответа уйдёт тем же ключом, и сервер не запишет показание дважды.
        usage.eventId ??= newIdempotencyKey();
        // Переносим «сначала положить, потом убрать» — на всех переходах.
        // Наоборот между двумя шагами записи не было бы ни в одном боксе, и
        // осмотр, который ждёт эту наработку (`Scan.usageKeys`), в этот миг
        // решил бы, что она уже принята, и ушёл бы раньше неё — даже если
        // сервер её потом отклонит. Миг, когда запись лежит в обоих боксах,
        // безвреден: проверка ищет её в любом.
        await scanUsagePendingBox.put(key, usage);
        await scanUsageBox.delete(key);
        if (switched()) {
          // Без пометки — уйдёт, когда войдёт её владелец.
          await _returnUsageToQueue(key, usage);
          continue;
        }
        if (await api.updateUsageParameter(usage)) {
          // Принята — только теперь её нет нигде.
          _usageFailureState.remove(key);
          await scanUsagePendingBox.delete(key);
        } else {
          if (_recordEscalatableOutboxFailure(_usageFailureState, key)) {
            usage.lastError =
                'Сервер длительное время не принимает показание наработки. '
                'Повторите отправку позже или удалите запись.';
            await _returnUsageToQueue(key, usage);
            refreshRejectedUsageCount();
            _outboxLog.severe(
                'наработка $key эскалирована в отклонённые после серии неудач');
          } else {
            await _returnUsageToQueue(key, usage);
          }
        }
      } catch (e) {
        // Аккаунт сменился или вышли, пока шёл запрос: отказ мог прийти на
        // чужой токен — наработку не помечаем.
        if (switched()) {
          await _returnUsageToQueue(key, usage);
          continue;
        }
        if (e is AuthExpiredException) {
          // Токен протух — наработка не виновата. Возвращаем без пометки:
          // после повторного входа уйдёт сама.
          await _returnUsageToQueue(key, usage);
          _authExpiredFlag.raise(requestSession: session);
          continue;
        }
        if (isRetryableScanError(e)) {
          // Временные 502/503/504/408/429 (например, перезапуск бэка при
          // деплое) не эскалируем: иначе вся очередь наработки уйдёт в
          // «отклонённые» и сломает порядок `hasEarlierUsage`. Эскалация —
          // только на устойчивые 500 / FormatException за >= 30 минут.
          if (_isEscalatableServerFailure(e) &&
              _recordEscalatableOutboxFailure(_usageFailureState, key)) {
            usage.lastError =
                'Сервер длительное время не принимает показание наработки. '
                'Повторите отправку позже или удалите запись.';
            await _returnUsageToQueue(key, usage);
            refreshRejectedUsageCount();
            _outboxLog.severe(
                'наработка $key эскалирована в отклонённые после устойчивых '
                'ошибок 500: $e');
            continue;
          }
          await _returnUsageToQueue(key, usage);
          _outboxLog
              .warning('наработка $key не отправлена, осталась в очереди: $e');
          continue;
        }
        // Сервер ответил и отказал. Запоминаем причину и перестаём повторять,
        // иначе очередь ТО по этому оборудованию не сдвинется никогда.
        _usageFailureState.remove(key);
        usage.lastError = scanErrorMessage(e);
        await _returnUsageToQueue(key, usage);
        refreshRejectedUsageCount();
        _outboxLog
            .severe('наработка $key отклонена сервером: ${usage.lastError}');
        // При отказе «меньше текущего» подтягиваем свежие значения счётчиков,
        // чтобы экран конфликта показал реальное серверное значение, а не кэш.
        if (isFinalUsageRefusalReason(usage.lastError) &&
            !API.isServerKnownUnreachable) {
          unawaited(syncInventory());
        }
      } finally {
        _inFlightQueueKeys.remove(key);
      }
    }
  }

  /// Возвращает наработку из «в полёте» в очередь — тоже «сначала положить,
  /// потом убрать», см. [_syncUsageScansImpl].
  Future<void> _returnUsageToQueue(String key, UsageUpdate usage) async {
    await scanUsageBox.put(key, usage);
    await scanUsagePendingBox.delete(key);
  }

  /// Восстановление `scanUsagePendingBox` на холодном старте: возвращает
  /// зависшие «в полёте» показания наработки в `scanUsageBox` и убирает
  /// дубликаты после прерванной перекладки, не затирая уже лежащую в
  /// `scanUsageBox` запись (например, отклонённую сервером).
  Future<void> recoverPendingUsageScans() async {
    for (final usage in scanUsagePendingBox.values.toList()) {
      final key = usage.key();
      if (!scanUsageBox.containsKey(key)) {
        await scanUsageBox.put(key, usage);
      }
      await scanUsagePendingBox.delete(key);
    }
  }

  /// Защита от параллельного запуска: 5-секундный цикл (startScanSyncing) и
  /// ручная синхронизация («Синхронизировать данные») могут вызвать syncScans
  /// одновременно — оба прочитали бы scanBox и отправили один осмотр дважды.
  ///
  /// Второй вызов присоединяется к идущему проходу и дожидается его, а не
  /// возвращается сразу: иначе ручная синхронизация, попав на фоновый проход,
  /// отвечала бы «не получилось» по осмотрам, которые в этот момент как раз
  /// уезжают.
  Future<void> syncScans() =>
      _scanSync.run(DataProvider._outboxPassGeneration, _syncScansImpl);

  /// Проход по осмотрам, начавшийся не раньше вызова. Нужен тем, кто только
  /// что сделал осмотр готовым к отправке: ручная синхронизация, отправившая
  /// его наработку, и повтор отклонённого. Идущий фоновый проход такой осмотр
  /// уже пропустил («ждёт наработку», «отклонён») и к нему не вернётся, а
  /// присоединившись к нему, вызывающий получил бы ложное «не получилось».
  ///
  /// [requeuePendingNow] — сразу вернуть мои записи из `scanPendingBox` в
  /// `scanBox`, не дожидаясь 120-секундного таймера (безопасно, потому что
  /// `runFresh` предварительно дожидается завершения идущего прохода).
  /// [requeueKey] — точечно вернуть из `scanPendingBox` только конкретный мой
  /// осмотр (для ручного повтора одного осмотра без сброса таймера у прочих).
  Future<void> syncScansFresh({
    bool requeuePendingNow = false,
    String? requeueKey,
  }) =>
      _scanSync.runFresh(
        DataProvider._outboxPassGeneration,
        () => _syncScansImpl(
          requeuePendingNow: requeuePendingNow,
          requeueKey: requeueKey,
        ),
      );

  Future<void> _syncScansImpl({
    bool requeuePendingNow = false,
    String? requeueKey,
  }) async {
    await recoverPendingInspectionSubmissionsSafely();
    // Переносы записей офлайн-входа на uuid, ждавшие конца отправки
    // ([DataProvider.adoptLoginQueueRecords]): записи, вышедшие из полёта,
    // переходят новому владельцу сразу, а не на следующем холодном старте.
    await resumeQueueAdoptions();
    // Проверяем pending-сканы: возвращаем в scanBox те, что прождали 120 с,
    // потеряли/повредили timestamp в stringBox (обрыв между записью и
    // таймстампом) либо были запрошены на немедленный повтор кнопкой
    // «Синхронизировать данные» / «Повторить отправку».
    final pendingScans = scanPendingBox.values.toList();
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final scan in pendingScans) {
      final key = scan.key();
      final timestampKey = 'scan_pending_$key';
      final timestampStr = stringBox.get(timestampKey);
      final timestamp =
          timestampStr == null ? null : int.tryParse(timestampStr);
      final shouldRequeue =
          ((requeuePendingNow || key == requeueKey) && isMine(scan)) ||
              timestamp == null ||
              (now - timestamp) ~/ 1000 >= 120;
      // Удалённый, пока шёл проход («Сбросить осмотры»), не воскрешаем.
      // Если в `scanBox` уже лежит запись с тем же ключом (дубликат после
      // прерванного `_moveScan`), не затираем её старой копией из pending.
      if (shouldRequeue && scanPendingBox.containsKey(key)) {
        await _requeuePendingScan(key, timestampKey: timestampKey);
      }
    }

    // Обрабатываем сканы из scanBox
    final scans = scanBox.values.toList();
    var deliveredProblemTask = false;
    int? problemTaskGeneration;
    for (final scan in scans) {
      // Осмотр другого обходчика с его токеном не уходит: ждёт, пока тот
      // снова войдёт на этом телефоне (п. 1.5 отчёта).
      if (!isMine(scan)) continue;
      // Отклонённые сервером не долбим на каждом проходе: причина сама не
      // изменится («Недостаточно ЗИП на складе»), а обходчик увидит её на
      // главной и решит — повторить или сбросить. Тот же приём, что у
      // черновиков ремонта.
      if (scan.isRejected) continue;
      if (_stagingQueueKeys.contains(scan.key())) continue;
      // Осмотр «только наработка» ждёт свои показания: его комментарий — это
      // они и есть. Уйди он раньше, а сервер наработку отклони («меньше
      // прежнего»), история показывала бы значение, которого на сервере нет.
      // Отклонённая наработка держит осмотр, пока обходчик не решит: повтор
      // отправит обоих, удаление наработки удалит и осмотр
      // ([DataProvider.deleteRejectedUsage]).
      // Осмотр с наработкой внутри или задача ТО — после более ранних /
      // ожидающих показаний по тому же оборудованию.
      if (_isScanBlockedByUsage(scan)) continue;
      // Список снят в начале прохода, а проход долгий — пока шли предыдущие
      // осмотры, этот могли удалить: «Удалить» у отклонённой наработки вместе
      // с привязанным осмотром, «Сбросить осмотры», удаление отклонённого.
      // Без проверки проход переложил бы удалённый осмотр в pending и
      // отправил бы. Стоит последней перед переносом и без `await` между ними
      // и проверкой [_waitsForUsage]: удаление не может вклиниться.
      if (!scanBox.containsKey(scan.key())) continue;
      final timestampKey = 'scan_pending_${scan.key()}';
      final session = _accessSession;
      // Поколение и сессия — до первого `await`, как у наработки: сменись
      // аккаунт за перекладку, осмотр A ушёл бы с токеном B, а отказ на него
      // пометил бы осмотр. Сверяемся перед запросом и в `catch`.
      final generation = cacheGeneration;
      bool switched() =>
          isStaleCacheGeneration(generation) || session != _accessSession;
      // Обратно в очередь без пометки — уйдёт, когда войдёт владелец.
      // Удалённый, пока шёл запрос («Сбросить осмотры»), не воскрешаем.
      // Объект, который ушёл в запрос: после перечитывания — из бокса, а не
      // из снимка прохода. Его же возвращаем в очередь и помечаем отказом.
      var sent = scan;
      Future<void> returnToQueue() async {
        if (scanPendingBox.containsKey(scan.key())) {
          await _moveScan(sent, from: scanPendingBox, to: scanBox);
        }
        await stringBox.delete(timestampKey);
      }

      // В полёте — до конца обработки ответа: перенос владельца
      // ([DataProvider.adoptLoginQueueRecords]) такую запись не трогает.
      final flightKey = scan.key();
      _inFlightQueueKeys.add(flightKey);
      try {
        // Сначала фиксируем timestamp, потом перекладываем в pending — чтобы
        // обрыв процесса между операциями не оставил запись без таймстампа.
        await stringBox.put(timestampKey, now.toString());
        // Запись таймстампа — `await`: за это время осмотр могли удалить
        // («Сбросить осмотры», удаление отклонённого). Перечитываем его из
        // бокса, а не берём из снимка прохода — иначе удалённый осмотр
        // переложился бы в pending и ушёл, закрыв задачу и списав ЗИП уже
        // после подтверждённого сброса.
        var queued = scanBox.get(scan.key());
        if (queued == null) {
          await stringBox.delete(timestampKey);
          continue;
        }
        // Запись прошлой версии без ключа события — ключ до первой отправки
        // и в бокс (ревью 01.12.2026): потеряйся ответ, повтор уйдёт с ним же,
        // и сервер не заведёт второй осмотр. Запись, уже уходившую без ключа,
        // это не спасает — её первый запрос сервер не узнает.
        if ((queued.eventId ?? '').isEmpty) {
          queued = queued.withEventId(Scan.newEventId());
          await scanBox.put(scan.key(), queued);
          if (!scanBox.containsKey(scan.key())) {
            await stringBox.delete(timestampKey);
            continue;
          }
        }
        sent = queued;
        await _moveScan(queued, from: scanBox, to: scanPendingBox);

        if (switched()) {
          await returnToQueue();
          continue;
        }
        // И ещё раз — непосредственно перед запросом, без `await` между
        // проверкой и отправкой: сброс мог успеть и за перекладку.
        if (!scanPendingBox.containsKey(scan.key())) {
          await stringBox.delete(timestampKey);
          continue;
        }

        final sparePartsSeqBeforeSend = _sparePartsSyncSeq;
        final wasUncertain = isScanOutcomeUncertain(scan.key());

        // Пытаемся отправить
        if (await api.sendScan(queued)) {
          // Успешно - удаляем из всех хранилищ
          _scanFailureState.remove(flightKey);
          await scanPendingBox.delete(scan.key());
          await stringBox.delete(timestampKey);
          await clearScanOutcomeUncertain(scan.key());
          if (queued.createProblemTask && !switched()) {
            deliveredProblemTask = true;
            problemTaskGeneration = generation;
          }
          final deliveredEventId = queued.eventId;
          if (deliveredEventId != null && deliveredEventId.isNotEmpty) {
            await _markLinkedProblemReportsDelivered(deliveredEventId);
          }
          // Общая отметка прошлой версии — только если по задаче не осталось
          // ничьих осмотров (ревью 01.12.2026): её держит и чужой осмотр, в
          // том числе для другого стенда с тем же uuid задачи.
          if (scan.taskUuid != null) {
            await _dropLegacyMaintenanceMarks([scan.taskUuid!]);
          }
          // Локальное списание безопасно только на первичной доставке, пока
          // каталог ЗИП не обновлялся и не идёт параллельно (M2). При реплее
          // после неопределённого исхода или параллельной синхронизации
          // каталога повторно вычитать нельзя — перечитываем остатки с
          // сервера через `GET /v1/company/spare_parts/{uuid}`.
          final writtenOffUuids =
              parseConsumptionWriteOff(queued.actualConsumptions).keys.toSet();
          if (!queued.isRework && !switched() && writtenOffUuids.isNotEmpty) {
            final safeForOptimisticWriteOff = !wasUncertain &&
                _sparePartsSyncSeq == sparePartsSeqBeforeSend &&
                _sparePartsSyncInFlight == 0;
            if (safeForOptimisticWriteOff) {
              await applyLocalStockWriteOff(queued.actualConsumptions);
            } else {
              await markSparePartStocksPendingVerification(
                writtenOffUuids,
                generation: generation,
              );
              unawaited(refreshPendingSparePartStocks(generation: generation));
            }
          }
        } else {
          if (_recordEscalatableOutboxFailure(_scanFailureState, flightKey)) {
            sent.lastError =
                'Сервер длительное время не принимает осмотр. '
                'Повторите отправку позже или удалите запись.';
            sent.lastErrorCode = null;
            sent.lastShortages = null;
            await _moveScan(sent, from: scanPendingBox, to: scanBox);
            await stringBox.delete(timestampKey);
            refreshRejectedScansCount();
            _outboxLog.severe(
                'осмотр ${scan.key()} эскалирован в отклонённые после серии '
                'невалидных ответов сервера');
          }
          // Неуспешно — оставляем в pending с timestamp, вернётся через 120 с.
        }
      } catch (e) {
        // Аккаунт сменился или вышли, пока шёл запрос: отказ мог прийти на
        // чужой токен — осмотр не помечаем.
        if (switched()) {
          await returnToQueue();
          continue;
        }
        // Осмотр сбросили, пока шёл запрос: любая ветка ниже положила бы его
        // обратно в очередь — воскресила бы удалённое обходчиком.
        if (!scanPendingBox.containsKey(scan.key())) {
          await stringBox.delete(timestampKey);
          continue;
        }
        if (e is AuthExpiredException) {
          // Токен протух. Осмотр не виноват: возвращаем его в основной бокс
          // без пометки об отказе — после повторного входа уйдёт сам.
          await _moveScan(sent, from: scanPendingBox, to: scanBox);
          await stringBox.delete(timestampKey);
          // Ответ на запрос прошлой сессии (выход и новый вход, пока осмотр
          // был в пути) пометку не поднимает: новый вход живой.
          _authExpiredFlag.raise(requestSession: session);
          continue;
        }
        if (isScanAlreadyDelivered(e)) {
          _scanFailureState.remove(flightKey);
          // Сервер отвечает «Закрытый осмотр нельзя изменить» — значит наш
          // предыдущий запрос дошёл, а ответ на него потерялся. Осмотр на
          // месте: убираем из очереди ровно так же, как при успехе, иначе
          // обходчик увидел бы ошибку по благополучно закрытой задаче.
          await scanPendingBox.delete(scan.key());
          await stringBox.delete(timestampKey);
          await clearScanOutcomeUncertain(scan.key());
          // 410 значит, что осмотр уже удалили на сервере: повтор прекращаем,
          // но не помечаем связанную заявку как «осмотр доступен на сервере».
          final deliveredEventId = sent.eventId;
          if (!isScanDeletedOnServer(e) &&
              sent.createProblemTask &&
              !switched()) {
            deliveredProblemTask = true;
            problemTaskGeneration = generation;
          }
          if (!isScanDeletedOnServer(e) &&
              deliveredEventId != null &&
              deliveredEventId.isNotEmpty) {
            await _markLinkedProblemReportsDelivered(deliveredEventId);
          }
          // Общая отметка прошлой версии — только если по задаче не осталось
          // ничьих осмотров (ревью 01.12.2026): её держит и чужой осмотр, в
          // том числе для другого стенда с тем же uuid задачи.
          if (scan.taskUuid != null) {
            await _dropLegacyMaintenanceMarks([scan.taskUuid!]);
          }
          // Повтор после уже доставленного осмотра: каталог мог уже получить
          // списанный остаток, поэтому повторно вычитать локально нельзя (M2).
          // Перечитываем затронутые позиции напрямую с сервера.
          final writtenOffUuids =
              parseConsumptionWriteOff(sent.actualConsumptions).keys.toSet();
          if (!sent.isRework && !switched() && writtenOffUuids.isNotEmpty) {
            await markSparePartStocksPendingVerification(
              writtenOffUuids,
              generation: generation,
            );
            unawaited(refreshPendingSparePartStocks(generation: generation));
          }
          continue;
        }
        if (!isRetryableScanError(e)) {
          _scanFailureState.remove(flightKey);
          // Сервер ответил и отказал — например «Недостаточно ЗИП на складе».
          // Повторять бессмысленно: до правки данных ответ будет тот же, а
          // осмотр иначе крутился бы в очереди вечно, никак этого не
          // показывая. Запоминаем причину по-русски и ждём решения обходчика.
          // 404 на закрытие задачи — задачу сняли на сервере: своя причина,
          // запись с фото остаётся и ждёт решения обходчика.
          final closesTask = (scan.taskUuid ?? '').isNotEmpty;
          sent.lastError = scanRejectionMessage(e, closesTask: closesTask);
          sent.lastErrorCode = e is ServerFailureException ? e.errorCode : null;
          // Сняли — уточняем, как: экземпляр могли пропустить, выдав по
          // расписанию следующий (`missed`, бэкенд `5a789dc`), и тогда «удалили
          // или передали» было бы неправдой. Новый сервер говорит это сам —
          // 409 `inspection_missed` (бэкенд `811c4dc`). На 404 (сервер прошлой
          // версии или экземпляр вне доступа) — по-прежнему перечитываем:
          // сервер отдаёт пропущенный по uuid.
          if (isInspectionMissedError(e)) {
            sent.lastError = withdrawnTaskReason('missed');
          } else if (isTaskWithdrawnError(e, closesTask: closesTask)) {
            final status = await _refetchedTaskStatus(scan.taskUuid!);
            // Перечитывание — ещё один запрос: вышли или сменили аккаунт за
            // него — отказ к вошедшему не относится, осмотр без пометки.
            if (switched()) {
              await returnToQueue();
              continue;
            }
            // И за этот запрос осмотр могли сбросить — тогда не возвращаем
            // его в очередь с пометкой об отказе (ревью 01.12.2026).
            if (!scanPendingBox.containsKey(scan.key())) {
              await stringBox.delete(timestampKey);
              continue;
            }
            sent.lastError = withdrawnTaskReason(status);
          }
          // Нехватку ЗИП сервер описывает точными числами — сохраняем их
          // вместе с осмотром: экран разрешения конфликта откроют позже и,
          // возможно, без связи.
          sent.lastShortages = e is InsufficientStockException
              ? jsonEncode([for (final item in e.shortages) item.toJson()])
              : null;
          await _moveScan(sent, from: scanPendingBox, to: scanBox);
          await stringBox.delete(timestampKey);
          refreshRejectedScansCount();
          _outboxLog.severe(
              'осмотр ${scan.key()} отклонён сервером: ${sent.lastError}');
          continue;
        }
        // Временный сбой: устойчивые 500 / FormatException за >= 30 минут
        // (>= 5 попыток) эскалируем в «Ошибки отправки», чтобы один сломанный
        // осмотр с `usageUpdates` не держал навсегда наработку и ТО по станку.
        // Временные 502/503/504/408/429 и обрывы сети сюда не попадают.
        if (_isEscalatableServerFailure(e) &&
            _recordEscalatableOutboxFailure(_scanFailureState, flightKey)) {
          sent.lastError =
              'Сервер длительное время не принимает осмотр. '
              'Повторите отправку позже или удалите запись.';
          sent.lastErrorCode = null;
          sent.lastShortages = null;
          await _moveScan(sent, from: scanPendingBox, to: scanBox);
          await stringBox.delete(timestampKey);
          refreshRejectedScansCount();
          _outboxLog.severe(
              'осмотр ${scan.key()} эскалирован в отклонённые после устойчивых '
              'ошибок 500: $e');
          continue;
        }
        // Временный сбой: оставляем в pending с timestamp, вернётся сам.
        await scanPendingBox.put(sent.key(), sent);
        await stringBox.put(timestampKey, now.toString());
        _outboxLog.warning(
            'осмотр ${scan.key()} не отправлен, вернётся через 120 с: $e');
      } finally {
        _inFlightQueueKeys.remove(flightKey);
      }
    }
    if (deliveredProblemTask &&
        problemTaskGeneration != null &&
        !isStaleCacheGeneration(problemTaskGeneration) &&
        GlobalState.isAuthorized) {
      try {
        await syncTasks(generation: problemTaskGeneration);
      } catch (e) {
        _outboxLog.warning(
          'Не удалось обновить список задач после создания проблемы: $e',
        );
      }
    }
  }

  /// Статус экземпляра задачи [taskUuid] на сервере — после отказа 404 на
  /// закрытие ([withdrawnTaskReason]). `null` — экземпляра нет или перечитать
  /// не вышло (нет связи): причина останется общей «задачу сняли».
  Future<String?> _refetchedTaskStatus(String taskUuid) async {
    try {
      return (await api.getTaskByUuid(taskUuid))?.resultStatus;
    } catch (error) {
      _outboxLog.info('экземпляр $taskUuid после отказа не перечитан: $error');
      return null;
    }
  }

  /// Отмечает в заявках «Проблема», созданных вместе с осмотром
  /// [scanEventId], что доставка этого осмотра на сервер подтверждена.
  Future<void> _markLinkedProblemReportsDelivered(String scanEventId) async {
    var touchedRejected = false;
    for (final box in [periodicTaskBox, periodicTaskPendingBox]) {
      for (final entry in box.toMap().entries) {
        final task = entry.value;
        if (task.linkedScanEventId != scanEventId || task.linkedScanDelivered) {
          continue;
        }
        await box.put(entry.key, task.withLinkedScanDelivered());
        if (box == periodicTaskBox && task.isRejected) {
          touchedRejected = true;
        }
      }
    }
    if (touchedRejected) {
      refreshRejectedProblemReportsCount();
    }
  }

  /// Переносит осмотр между основным боксом и «в полёте» — **сначала
  /// положить, потом убрать**, на всех переходах.
  ///
  /// Наоборот между двумя шагами осмотра не было бы ни в одном боксе. Для
  /// осмотра с наработкой внутри это значит: в этот миг очередь наработки не
  /// видит более раннего показания по оборудованию и пропускает вперёд новое
  /// — а старое потом получает отказ «меньше прежнего». Миг, когда осмотр
  /// лежит в обоих боксах, безвреден: проверки ищут его в любом и исключают
  /// по ключу.
  Future<void> _moveScan(
    Scan scan, {
    required Box<Scan> from,
    required Box<Scan> to,
  }) =>
      // Под замком очереди осмотров и только если осмотр ещё на месте
      // (ревью 01.12.2026): «Сбросить осмотры», прошедший, пока перекладка
      // ждала замка, удалил его — возвращать его в очередь нельзя.
      _scanQueueLock.run(() async {
        final key = scan.key();
        if (!from.containsKey(key)) return;
        await to.put(key, scan);
        await from.delete(key);
      });

  /// Суммарный резерв ЗИП (`spare_part_uuid -> quantity`) по неотклонённым
  /// первичным осмотрам текущего пользователя в локальной очереди (`scanBox` +
  /// `scanPendingBox`, дедупликация по ключу).
  ///
  /// Доработки (`isRework`) не включаются: их прежний расход уже учтён в
  /// складском остатке сервера. Черновики и правки ремонтов также не
  /// включаются, поскольку сервер списывает ЗИП ремонта только при закрытии
  /// администратором.
  Map<String, double> queuedSparePartReservations() {
    final result = <String, double>{};
    final seenKeys = <String>{};

    void collectFromBox(Box<Scan> box) {
      if (!box.isOpen) return;
      for (final entry in box.toMap().entries) {
        final key = entry.key.toString();
        if (!seenKeys.add(key)) continue;
        final scan = entry.value;
        if (!isMine(scan) || scan.isRejected || scan.isRework) continue;
        final raw = (scan.actualConsumptions ?? '').trim();
        if (raw.isEmpty) continue;
        try {
          final decoded = jsonDecode(raw);
          if (decoded is! List) continue;
          for (final item in decoded) {
            if (item is! Map) continue;
            final uuid = (item['spare_part_uuid'] ?? '').toString().trim();
            final rawQty = item['quantity'];
            final qty = rawQty is num
                ? rawQty.toDouble()
                : double.tryParse(rawQty?.toString() ?? '');
            if (uuid.isEmpty || qty == null || qty <= 0) continue;
            final sum = (result[uuid] ?? 0) + qty;
            result[uuid] = (sum * 10000).roundToDouble() / 10000;
          }
        } catch (_) {}
      }
    }

    try {
      collectFromBox(scanBox);
      collectFromBox(scanPendingBox);
    } catch (_) {
      return result;
    }
    return result;
  }

  /// Последнее/максимальное неотправленное показание счётчика [parameterUuid]
  /// оборудования [equipmentUuid] в локальной очереди текущего пользователя
  /// (включая `usageUpdates` внутри осмотров).
  ///
  /// При [prohibitDecrease] возвращает максимальное значение в очереди, чтобы
  /// повторный офлайн-скан того же оборудования не пропускал заниженное число
  /// до сервера (`400 Cannot decrease current_value`). Без запрета уменьшения
  /// возвращает самое свежее по `createdAt` показание.
  double? queuedUsageBaseline(
    String equipmentUuid,
    String parameterUuid, {
    required bool prohibitDecrease,
  }) {
    if (equipmentUuid.isEmpty || parameterUuid.isEmpty) return null;
    double? bestValue;
    DateTime? bestTime;

    void consider(double value, String? rawCreatedAt) {
      if (!value.isFinite) return;
      if (prohibitDecrease) {
        if (bestValue == null || value > bestValue!) {
          bestValue = value;
        }
        return;
      }
      final ts = rawCreatedAt == null || rawCreatedAt.isEmpty
          ? null
          : DateTime.tryParse(rawCreatedAt);
      if (bestValue == null ||
          (ts != null && (bestTime == null || !ts.isBefore(bestTime!)))) {
        bestValue = value;
        bestTime = ts;
      }
    }

    try {
      for (final box in [scanUsageBox, scanUsagePendingBox]) {
        if (!box.isOpen) continue;
        for (final item in box.values) {
          if (item.isRejected || !isMine(item)) continue;
          if (item.equipmentUuid != equipmentUuid ||
              item.usageParameterUuid != parameterUuid) {
            continue;
          }
          final v = item.usageParameterValue;
          if (v != null) consider(v, item.createdAt);
        }
      }
      for (final box in [scanBox, scanPendingBox]) {
        if (!box.isOpen) continue;
        for (final scan in box.values) {
          if (scan.isRejected || !isMine(scan)) continue;
          if (scan.equipmentUuid != equipmentUuid) continue;
          final raw = scan.usageUpdates;
          if (raw == null || raw.isEmpty) continue;
          try {
            final decoded = jsonDecode(raw);
            if (decoded is! List) continue;
            for (final entry in decoded) {
              if (entry is! Map) continue;
              if (entry['usage_parameter_uuid'] != parameterUuid) continue;
              final rawVal = entry['current_value'];
              final parsed = rawVal is num
                  ? rawVal.toDouble()
                  : double.tryParse('$rawVal');
              if (parsed != null) consider(parsed, scan.createdAt);
            }
          } catch (_) {}
        }
      }
    } catch (_) {
      return null;
    }
    return bestValue;
  }

  /// По оборудованию [entry] ещё не уехало более раннее показание — в любой
  /// из двух очередей. Правило — [hasEarlierUsage]; здесь только сбор того,
  /// что не принято сервером: отдельная наработка и осмотры с наработкой
  /// внутри, в основных боксах и «в полёте», кроме отклонённых и самой
  /// записи [exceptKey] (при переносе она на миг лежит в двух боксах).
  ///
  /// Записи другого обходчика не в счёт: они ждут его входа и могли бы
  /// держать показания вошедшего сколько угодно долго.
  bool isUsageOrderBlocked(UsageOrderEntry entry, {required String exceptKey}) {
    final others = <UsageOrderEntry>[
      for (final box in [scanUsageBox, scanUsagePendingBox])
        for (final item in box.toMap().entries)
          if (item.key != exceptKey &&
              !item.value.isRejected &&
              isMine(item.value))
            (
              equipmentUuid: item.value.equipmentUuid,
              createdAt: item.value.createdAt,
            ),
      for (final box in [scanBox, scanPendingBox])
        for (final item in box.toMap().entries)
          if (item.key != exceptKey &&
              item.value.usageUpdates != null &&
              !item.value.isRejected &&
              isMine(item.value))
            (
              equipmentUuid: item.value.equipmentUuid,
              createdAt: item.value.createdAt,
            ),
    ];
    return hasEarlierUsage(entry, others);
  }

  /// Какая-то из наработок, к которым привязан осмотр, ещё не принята
  /// сервером — лежит в очереди, в полёте или отклонена.
  bool _waitsForUsage(Scan scan) {
    final keys = scan.usageKeys;
    if (keys == null || keys.isEmpty) return false;
    return keys.any(
      (key) =>
          scanUsageBox.containsKey(key) || scanUsagePendingBox.containsKey(key),
    );
  }

  /// Осмотр прямо сейчас не может уйти, потому что перед ним должна уехать
  /// связанная или более ранняя наработка по тому же оборудованию.
  bool _isScanBlockedByUsage(Scan scan) {
    if (_waitsForUsage(scan)) return true;
    if (scan.usageUpdates != null &&
        isUsageOrderBlocked(
          (equipmentUuid: scan.equipmentUuid, createdAt: scan.createdAt),
          exceptKey: scan.key(),
        )) {
      return true;
    }
    final taskUuid = scan.taskUuid;
    final isMaintenancePeriodicTask = taskUuid != null &&
        taskUuid.isNotEmpty &&
        scan.periodicTaskUuid != null &&
        scan.periodicTaskUuid!.isNotEmpty &&
        // Признак записи; у записи прошлой версии — общая отметка.
        (scan.waitsForUsage ??
            stringBox.get('maintenance_task_$taskUuid') == '1');
    if (isMaintenancePeriodicTask &&
        scan.equipmentUuid != null &&
        scan.equipmentUuid!.isNotEmpty) {
      // Отклонённую наработку не ждём: она уже не уедет сама, и ждать её —
      // значит не отправить осмотр ТО никогда. Пометка о ней висит на главной,
      // разбирать её обходчику; закрытие задачи и списание ЗИП это держать не
      // должно. Чужую — тоже.
      return scanUsageBox.values.any(
            (usage) =>
                usage.equipmentUuid == scan.equipmentUuid &&
                !usage.isRejected &&
                isMine(usage),
          ) ||
          scanUsagePendingBox.values.any(
            (usage) =>
                usage.equipmentUuid == scan.equipmentUuid && isMine(usage),
          ) ||
          isUsageOrderBlocked(
            (equipmentUuid: scan.equipmentUuid, createdAt: scan.createdAt),
            exceptKey: scan.key(),
          );
    }
    return false;
  }

  /// Завершает ручной повтор осмотра [key]: сбрасывает 30-секундное окно
  /// недоступности, при необходимости сначала отправляет блокирующую наработку,
  /// запускает свежий проход по осмотрам с точечным возвратом [key] из
  /// `scanPendingBox` и возвращает точный исход для экрана конфликта.
  Future<ScanRetryOutcome> _finishManualScanRetry(String key) async {
    refreshRejectedScansCount();
    invalidateScanTaskCache();
    API.retryConnectionNow();
    final current = scanBox.get(key);
    if (current != null &&
        _isScanBlockedByUsage(current) &&
        (scanUsageBox.values.any((usage) => !usage.isRejected && isMine(usage)) ||
            scanUsagePendingBox.values.any(isMine))) {
      await syncUsageScansFresh();
    }
    // Свежий проход: идущий снял снимок, когда осмотр ещё был отклонён, а при
    // перехвате фоном с временным сбоем точечно возвращаем `key` из pending.
    await syncScansFresh(requeueKey: key);
    if (authExpired.value || !GlobalState.isAuthorized) {
      return ScanRetryOutcome.authExpired;
    }
    final left = scanBox.get(key);
    if (left != null && left.isRejected) {
      return ScanRetryOutcome.rejected;
    }
    if (left != null && _isScanBlockedByUsage(left)) {
      return ScanRetryOutcome.waitingForUsage;
    }
    if (left != null || scanPendingBox.containsKey(key)) {
      return ScanRetryOutcome.deferred;
    }
    return ScanRetryOutcome.delivered;
  }

  /// Безопасно возвращает осмотр [key] из `scanPendingBox` в `scanBox`.
  ///
  /// Если под тем же ключом запись уже есть в `scanBox` (прерванная перекладка
  /// `_moveScan`, когда процесс упал между `to.put` и `from.delete`), не
  /// затирает её устаревшей копией из pending (например, отклонённый осмотр
  /// или исправленный расход ЗИП), а просто убирает зависший дубликат.
  Future<void> _requeuePendingScan(
    String key, {
    required String timestampKey,
  }) =>
      _scanQueueLock.run(() async {
        final pending = scanPendingBox.get(key);
        if (pending == null) return;
        final existing = scanBox.get(key);
        if (existing == null) {
          await scanBox.put(key, pending);
        } else if (!existing.isRejected &&
            (existing.eventId ?? '').isEmpty &&
            (pending.eventId ?? '').isNotEmpty) {
          // Сохраняем ключ события, если он успел записаться в pending-копию.
          await scanBox.put(key, existing.withEventId(pending.eventId!));
        }
        // Запись была в полёте с неопределённым исходом (обрыв, таймаут или
        // перезапуск): при следующем успехе локальное списание ЗИП запрещено,
        // остатки нужно перечитать с сервера (M2).
        await markScanOutcomeUncertain(key);
        await scanPendingBox.delete(key);
        await stringBox.delete(timestampKey);
      });

  /// Восстановление `scanPendingBox` на холодном старте (до запуска очередей):
  /// переносит застрявшие «в полёте» осмотры в `scanBox` и устраняет дубликаты
  /// в обоих боксах, оставшиеся после прерванного `_moveScan`, не затирая
  /// отклонённые записи в `scanBox` (ревью 01.12.2026).
  Future<void> recoverPendingScans() async {
    for (final scan in scanPendingBox.values.toList()) {
      final key = scan.key();
      await _requeuePendingScan(key, timestampKey: 'scan_pending_$key');
    }
  }

  /// Снимает отметку об отказе — обходчик решил повторить отправку.
  ///
  /// Осмысленно после того, как причина устранена: администратор пополнил
  /// склад. Если нет, сервер откажет тем же текстом, и экран разрешения
  /// конфликта откроется снова.
  Future<ScanRetryOutcome> retryRejectedScan(String key) async {
    final stamp = queueStamp();
    final updated = await _scanQueueLock.run(() async {
      final scan = scanBox.get(key);
      if (scan == null ||
          !scan.isRejected ||
          !DataProvider._ownedBy(scan, stamp)) {
        return false;
      }
      // Сначала убираем возможный дубликат в pending, затем снимаем отказ в
      // scanBox: обрыв между шагами оставит на диске только отклонённую запись.
      final pendingCopy = scanPendingBox.get(key);
      if (pendingCopy != null && DataProvider._ownedBy(pendingCopy, stamp)) {
        await scanPendingBox.delete(key);
        await stringBox.delete('scan_pending_$key');
      }
      scan.lastError = null;
      scan.lastErrorCode = null;
      // Числа нехватки принадлежали прошлому отказу. Не снять их — и после
      // отказа по другой причине экран показал бы позиции, к которым новый
      // отказ отношения не имеет.
      scan.lastShortages = null;
      _scanFailureState.remove(key);
      await scanBox.put(key, scan);
      return true;
    });
    if (!updated) return ScanRetryOutcome.unchanged;
    return _finishManualScanRetry(key);
  }


  /// Отправляет отклонённый по компоненту осмотр без компонента (решение
  /// 02.12.2026, вариант А): компонент отключили, удалили или он вне цели
  /// задачи, пока осмотр ждал связи. Прямой осмотр уходит на всё
  /// оборудование, осмотр по задаче — на цель задачи. Флаг
  /// `reset_component=true` уходит только на доработке ([Scan.isRework]): там
  /// на сервере сохранено прежнее уточнение, и без сброса оно останется. У
  /// первой сдачи сохранённого уточнения нет, а сброс заставил бы сервер
  /// заново проверить цель выдачи: отключённый блок задачи дал бы второй
  /// 409 `inactive_component`, и осмотр осталось бы только удалить. Ключ
  /// события тот же: после отказа сервер принимает его с исправленной формой.
  /// Запись — под тем же ключом бокса.
  Future<ScanRetryOutcome> resendScanWithoutComponent(String key) async {
    final stamp = queueStamp();
    final updated = await _scanQueueLock.run(() async {
      final scan = scanBox.get(key);
      if (scan == null ||
          !scan.isRejected ||
          !DataProvider._ownedBy(scan, stamp)) {
        return false;
      }
      final resetsTarget = (scan.taskUuid ?? '').isNotEmpty && scan.isRework;
      final canReset = scan.componentUuid != null ||
          (resetsTarget &&
              !scan.resetComponent &&
              isComponentRefusalReason(scan.lastError));
      if (!canReset) return false;
      final pendingCopy = scanPendingBox.get(key);
      if (pendingCopy != null && DataProvider._ownedBy(pendingCopy, stamp)) {
        await scanPendingBox.delete(key);
        await stringBox.delete('scan_pending_$key');
      }
      final next = scan.withComponent(null, null, resetComponent: resetsTarget)
        ..lastError = null
        ..lastErrorCode = null
        ..lastShortages = null;
      _scanFailureState.remove(key);
      await scanBox.put(key, next);
      return true;
    });
    if (!updated) return ScanRetryOutcome.unchanged;
    return _finishManualScanRetry(key);
  }

  /// Отправляет отклонённый из-за наработки осмотр без поля `usage_updates`:
  /// фотографии, комментарий, закрытие задачи и расход ЗИП доезжают на сервер,
  /// а показание наработки обходчик сможет внести отдельно позже.
  Future<ScanRetryOutcome> resendScanWithoutUsage(String key) async {
    final stamp = queueStamp();
    final updated = await _scanQueueLock.run(() async {
      final scan = scanBox.get(key);
      if (scan == null ||
          !scan.isRejected ||
          !DataProvider._ownedBy(scan, stamp) ||
          (scan.usageUpdates ?? '').isEmpty) {
        return false;
      }
      final pendingCopy = scanPendingBox.get(key);
      if (pendingCopy != null && DataProvider._ownedBy(pendingCopy, stamp)) {
        await scanPendingBox.delete(key);
        await stringBox.delete('scan_pending_$key');
      }
      final next = scan.withoutUsageUpdates()
        ..lastError = null
        ..lastErrorCode = null
        ..lastShortages = null;
      _scanFailureState.remove(key);
      await scanBox.put(key, next);
      return true;
    });
    if (!updated) return ScanRetryOutcome.unchanged;
    return _finishManualScanRetry(key);
  }

  /// Отправляет отклонённый из-за размера фото (`File exceeds 10 MB`) осмотр
  /// без вложений: задача, комментарий, проблема, расход ЗИП и наработка
  /// доезжают на сервер, а ключ записи в `scanBox` остаётся прежним благодаря
  /// фиксации `storageKey` в [Scan.withoutFiles].
  Future<ScanRetryOutcome> resendScanWithoutFiles(String key) async {
    final stamp = queueStamp();
    final updated = await _scanQueueLock.run(() async {
      final scan = scanBox.get(key);
      if (scan == null ||
          !scan.isRejected ||
          !DataProvider._ownedBy(scan, stamp) ||
          (scan.files?.isEmpty ?? true)) {
        return false;
      }
      final pendingCopy = scanPendingBox.get(key);
      if (pendingCopy != null && DataProvider._ownedBy(pendingCopy, stamp)) {
        await scanPendingBox.delete(key);
        await stringBox.delete('scan_pending_$key');
      }
      final next = scan.withoutFiles()
        ..lastError = null
        ..lastErrorCode = null
        ..lastShortages = null;
      _scanFailureState.remove(key);
      await scanBox.put(key, next);
      return true;
    });
    if (!updated) return ScanRetryOutcome.unchanged;
    return _finishManualScanRetry(key);
  }

  /// Отправляет отклонённый осмотр без удалённой типовой неисправности
  /// (`404 Fault not found`), сохраняя задачу, комментарий, фото, расход ЗИП и
  /// наработку. Ключ записи в `scanBox` сохраняется через фиксацию `storageKey`
  /// в [Scan.withoutFault].
  ///
  /// Запрещено для записей с `createProblemTask == true`: задача «Проблема» не
  /// может уйти без вида неисправности — для неё используется
  /// [resendScanWithProblem].
  Future<ScanRetryOutcome> resendScanWithoutFault(String key) async {
    final stamp = queueStamp();
    final updated = await _scanQueueLock.run(() async {
      final scan = scanBox.get(key);
      if (scan == null ||
          !scan.isRejected ||
          !DataProvider._ownedBy(scan, stamp) ||
          scan.createProblemTask ||
          (scan.faultUuid ?? '').isEmpty) {
        return false;
      }
      final pendingCopy = scanPendingBox.get(key);
      if (pendingCopy != null && DataProvider._ownedBy(pendingCopy, stamp)) {
        await scanPendingBox.delete(key);
        await stringBox.delete('scan_pending_$key');
      }
      final next = scan.withoutFault()
        ..lastError = null
        ..lastErrorCode = null
        ..lastShortages = null;
      _scanFailureState.remove(key);
      await scanBox.put(key, next);
      return true;
    });
    if (!updated) return ScanRetryOutcome.unchanged;
    return _finishManualScanRetry(key);
  }

  /// Переотправляет отклонённый по направлению (`422 invalid_direction`)
  /// осмотр-проблему с другим направлением или без направления (`null`).
  ///
  /// Сохраняет [Scan.storageKey], все вложения и компонент, но генерирует
  /// новый `eventId` ([Scan.withProblemDirection]).
  Future<ScanRetryOutcome> resendScanWithDirection(
    String key, {
    required String? directionUuid,
    required String? directionName,
  }) async {
    final stamp = queueStamp();
    final updated = await _scanQueueLock.run(() async {
      final scan = scanBox.get(key);
      if (scan == null ||
          !scan.isRejected ||
          !DataProvider._ownedBy(scan, stamp) ||
          !scan.createProblemTask) {
        return false;
      }
      final pendingCopy = scanPendingBox.get(key);
      if (pendingCopy != null && DataProvider._ownedBy(pendingCopy, stamp)) {
        await scanPendingBox.delete(key);
        await stringBox.delete('scan_pending_$key');
      }
      final next = scan.withProblemDirection(directionUuid, directionName)
        ..lastError = null
        ..lastErrorCode = null
        ..lastShortages = null;
      _scanFailureState.remove(key);
      await scanBox.put(key, next);
      return true;
    });
    if (!updated) return ScanRetryOutcome.unchanged;
    return _finishManualScanRetry(key);
  }

  /// Переотправляет отклонённый по неисправности (`422 invalid_problem_report`)
  /// осмотр-проблему с другой активной типовой неисправностью либо после
  /// переоформления в «Другое» (с обязательным приоритетом и комментарием
  /// 1..500 символов).
  ///
  /// Сохраняет [Scan.storageKey], фото, компонент и выбранное направление,
  /// генерируя новый `eventId` ([Scan.withProblemReplacement]).
  Future<ScanRetryOutcome> resendScanWithProblem(
    String key, {
    required String faultUuid,
    String? faultTitle,
    required bool isOtherFault,
    String? priority,
    String? comment,
  }) async {
    final trimmedFault = faultUuid.trim();
    final trimmedPriority = (priority ?? '').trim();
    final trimmedComment = (comment ?? '').trim();
    if (isOtherFault) {
      if (trimmedPriority.isEmpty ||
          trimmedComment.isEmpty ||
          trimmedComment.length > 500) {
        return ScanRetryOutcome.unchanged;
      }
    } else if (trimmedFault.isEmpty) {
      return ScanRetryOutcome.unchanged;
    }

    final stamp = queueStamp();
    final updated = await _scanQueueLock.run(() async {
      final scan = scanBox.get(key);
      if (scan == null ||
          !scan.isRejected ||
          !DataProvider._ownedBy(scan, stamp) ||
          !scan.createProblemTask) {
        return false;
      }
      final pendingCopy = scanPendingBox.get(key);
      if (pendingCopy != null && DataProvider._ownedBy(pendingCopy, stamp)) {
        await scanPendingBox.delete(key);
        await stringBox.delete('scan_pending_$key');
      }
      final next = scan.withProblemReplacement(
        faultUuid: isOtherFault ? '' : trimmedFault,
        faultTitle: isOtherFault ? null : faultTitle,
        isOtherFault: isOtherFault,
        priority: isOtherFault ? trimmedPriority : '',
        comment: isOtherFault ? trimmedComment : comment,
      )
        ..lastError = null
        ..lastErrorCode = null
        ..lastShortages = null;
      _scanFailureState.remove(key);
      await scanBox.put(key, next);
      return true;
    });
    if (!updated) return ScanRetryOutcome.unchanged;
    return _finishManualScanRetry(key);
  }

  /// Повторяет отклонённую наработку [key] и ждёт результата свежего прохода
  /// [syncUsageScansFresh], чтобы UI показал честный исход вместо слепого
  /// закрытия (сохраняя [retryRejectedUsage] для обратной совместимости).
  Future<QueueRetryOutcome> retryRejectedUsageNow(String key) async {
    final usage = scanUsageBox.get(key);
    if (usage == null || !usage.isRejected || !isMine(usage)) {
      return QueueRetryOutcome.unchanged;
    }
    API.retryConnectionNow();
    _usageFailureState.remove(key);
    final pendingCopy = scanUsagePendingBox.get(key);
    if (pendingCopy != null && isMine(pendingCopy)) {
      await scanUsagePendingBox.delete(key);
    }
    usage.lastError = null;
    await scanUsageBox.put(key, usage);
    refreshRejectedUsageCount();
    await syncUsageScansFresh();
    if (authExpired.value || !GlobalState.isAuthorized) {
      return QueueRetryOutcome.authExpired;
    }
    final left = scanUsageBox.get(key);
    if (left != null && left.isRejected) {
      return QueueRetryOutcome.rejected;
    }
    if (left != null || scanUsagePendingBox.containsKey(key)) {
      return QueueRetryOutcome.deferred;
    }
    return QueueRetryOutcome.delivered;
  }

  /// Повторяет отклонённую заявку «Проблема» [key] и ждёт свежего прохода
  /// [syncPeriodicTasksFresh], возвращая точный исход для UI.
  Future<QueueRetryOutcome> retryRejectedProblemReportNow(String key) async {
    final task = periodicTaskBox.get(key);
    if (task == null || !task.isRejected || !isMine(task)) {
      return QueueRetryOutcome.unchanged;
    }
    API.retryConnectionNow();
    _periodicTaskFailureState.remove(key);
    final pending = periodicTaskPendingBox.get(key);
    if (pending != null && isMine(pending)) {
      await periodicTaskPendingBox.delete(key);
      await stringBox.delete('periodic_task_pending_$key');
    }
    await periodicTaskBox.put(key, task.withRejection(null));
    refreshRejectedProblemReportsCount();
    await syncPeriodicTasksFresh(requeuePendingNow: true);
    return _problemReportRetryOutcome(key);
  }

  /// Пересоздаёт отклонённую по компоненту заявку [key] на всё оборудование и
  /// ждёт свежего прохода [syncPeriodicTasksFresh], возвращая исход для UI.
  Future<QueueRetryOutcome> recreateProblemReportWithoutComponentNow(
    String key,
  ) async {
    final task = periodicTaskBox.get(key);
    if (task == null ||
        !task.isRejected ||
        task.componentUuid == null ||
        !isMine(task)) {
      return QueueRetryOutcome.unchanged;
    }
    API.retryConnectionNow();
    _periodicTaskFailureState.remove(key);
    final pending = periodicTaskPendingBox.get(key);
    if (pending != null && isMine(pending)) {
      await periodicTaskPendingBox.delete(key);
      await stringBox.delete('periodic_task_pending_$key');
    }
    await periodicTaskBox.put(key, task.withoutComponent(Scan.newEventId()));
    refreshRejectedProblemReportsCount();
    await syncPeriodicTasksFresh(requeuePendingNow: true);
    return _problemReportRetryOutcome(key);
  }

  QueueRetryOutcome _problemReportRetryOutcome(String key) {
    if (authExpired.value || !GlobalState.isAuthorized) {
      return QueueRetryOutcome.authExpired;
    }
    final left = periodicTaskBox.get(key);
    if (left != null && left.isRejected) {
      return QueueRetryOutcome.rejected;
    }
    if (left != null || periodicTaskPendingBox.containsKey(key)) {
      return QueueRetryOutcome.deferred;
    }
    return QueueRetryOutcome.delivered;
  }
  /// Отправляет отклонённый осмотр заново с исправленным расходом ЗИП.
  ///
  /// Единственный случай, когда расход уже поставленного в очередь осмотра
  /// меняется: сервер отказал по нехватке на складе, и обходчик уменьшил
  /// количества до того, что там есть. Раньше выбора не было — либо ждать,
  /// пока склад пополнят, либо удалить осмотр целиком вместе с фотографиями,
  /// комментарием и фактом закрытия задачи.
  ///
  /// Запись кладётся под тем же ключом: `Scan.key()` расход не учитывает,
  /// поэтому копия заменяет оригинал, а не появляется второй.
  ///
  /// [actualConsumptions] и [consumptionNames] — уже готовые строки JSON, в
  /// том же виде, в каком их собирает экран результата скана. `null` означает
  /// «расхода нет»: поле тогда не уйдёт на сервер вовсе, и списания не будет.
  Future<ScanRetryOutcome> retryRejectedScanWithConsumption(
    String key, {
    required String? actualConsumptions,
    required String? consumptionNames,
  }) async {
    final stamp = queueStamp();
    final updated = await _scanQueueLock.run(() async {
      final scan = scanBox.get(key);
      if (scan == null || !DataProvider._ownedBy(scan, stamp)) return false;
      final pendingCopy = scanPendingBox.get(key);
      if (pendingCopy != null && DataProvider._ownedBy(pendingCopy, stamp)) {
        await scanPendingBox.delete(key);
        await stringBox.delete('scan_pending_$key');
      }
      final next = scan.copyWithConsumption(
        actualConsumptions: actualConsumptions,
        consumptionNames: consumptionNames,
      )
        ..lastError = null
        ..lastErrorCode = null
        ..lastShortages = null;
      _scanFailureState.remove(key);
      await scanBox.put(key, next);
      return true;
    });
    if (!updated) return ScanRetryOutcome.unchanged;
    return _finishManualScanRetry(key);
  }

  /// Выбрасывает отклонённый осмотр. Отдельно от «Сбросить осмотры»:
  /// та кнопка сносит очередь целиком, включая те, что ещё уйдут сами.
  ///
  /// `true` — задачи нет в кэше (осмотр поставлен прошлой версией, она задачу
  /// удаляла): в список она вернётся только после синхронизации.
  ///
  /// Владелец и учётка — на момент вызова, то есть подтверждения удаления
  /// (ревью 01.12.2026): смена учётки за время записи на диск не направит
  /// снятие отметки в чужую. Намерение снять отметку — до удаления, как у
  /// «Сбросить осмотры». Если после прерванной перекладки `_moveScan` под тем
  /// же ключом осталась копия в `scanPendingBox`, удаляем обе под одним замком.
  Future<bool> deleteRejectedScan(String key) {
    final stamp = queueStamp();
    final scope = activeAccountScope;
    return _scanQueueLock.run(() async {
      final scan = scanBox.get(key);
      if (scan == null) return false;
      if (!DataProvider._ownedBy(scan, stamp)) return false;
      final taskUuid = scan.taskUuid ?? '';
      // Задача освобождается, только если других осмотров того же владельца
      // по ней не осталось.
      final otherOwn = taskUuid.isNotEmpty &&
          [scanBox, scanPendingBox].any(
            (box) => box.toMap().entries.any(
                  (entry) =>
                      entry.key.toString() != key &&
                      entry.value.taskUuid == taskUuid &&
                      DataProvider._ownedBy(entry.value, stamp),
                ),
          );
      final freed =
          taskUuid.isEmpty || otherOwn ? const <String>[] : [taskUuid];
      final missing = _missingTasks(freed, stamp);
      await _recordMarkReleases(freed, scope, stamp.owner);
      // Сначала удаляем дубликат из scanPendingBox (и его таймстамп), и только
      // затем отклонённую запись из scanBox: обрыв между шагами оставит на
      // диске только отклонённую запись в scanBox, и холодный старт не вернёт
      // её в активную отправку (ревью 01.12.2026).
      final pendingCopy = scanPendingBox.get(key);
      if (pendingCopy != null && DataProvider._ownedBy(pendingCopy, stamp)) {
        await scanPendingBox.delete(key);
        await stringBox.delete('scan_pending_$key');
      }
      _scanFailureState.remove(key);
      await clearScanOutcomeUncertain(key);
      await scanBox.delete(key);
      if (taskUuid.isNotEmpty) {
        // Общая отметка «ждать наработку» прошлой версии — только если по
        // задаче не осталось ничьих осмотров: она общая на всех обходчиков.
        await _dropLegacyMaintenanceMarks([taskUuid]);
      }
      await applyPendingMarkReleases();
      refreshRejectedScansCount();
      // Задача снова свободна — кэш очередей о ней ещё помнит и прятал бы её
      // из списков до следующего захода в «Задачи».
      invalidateScanTaskCache();
      return missing > 0;
    });
  }

  /// Один проход за раз, повторный вызов присоединяется — как у осмотров.
  /// Ключ идемпотентности у создания заявки теперь есть
  /// ([PeriodicTaskRequest.createIdempotencyKey]), но сервер прошлой версии
  /// его не знает: там два прохода, снявшие одну запись, создали бы две
  /// задачи.
  Future<void> syncPeriodicTasks() => _periodicTaskSync.run(
      DataProvider._outboxPassGeneration, _syncPeriodicTasksImpl);

  /// Проход, начавшийся не раньше вызова, — для «Синхронизировать данные».
  /// Кнопка снимает отметку отказа ([retryRejectedProblemReports]) перед
  /// проходом, а идущий фоновый снял список раньше и такие заявки пропустил
  /// бы как отклонённые: присоединившись к нему, кнопка ответила бы «не всё
  /// отправлено» по тому, что даже не пробовала. Проход по-прежнему один —
  /// идущий дожидаемся.
  /// [requeuePendingNow] — сразу вернуть мои заявки из `periodicTaskPendingBox`
  /// в `periodicTaskBox`, не дожидаясь 120-секундного таймера.
  Future<void> syncPeriodicTasksFresh({bool requeuePendingNow = false}) =>
      _periodicTaskSync.runFresh(
        DataProvider._outboxPassGeneration,
        () => _syncPeriodicTasksImpl(requeuePendingNow: requeuePendingNow),
      );

  /// Безопасно возвращает заявку «Проблема» [key] из `periodicTaskPendingBox`
  /// в `periodicTaskBox`, не затирая уже лежащую в `periodicTaskBox` копию
  /// (например, отклонённую после прерванного переноса) и сохраняя `serverUuid`,
  /// если заявка уже успела создаться на сервере.
  Future<void> _requeuePendingPeriodicTask(
    String key, {
    required String timestampKey,
  }) async {
    final pending = periodicTaskPendingBox.get(key);
    if (pending == null) return;
    final existing = periodicTaskBox.get(key);
    if (existing == null) {
      await periodicTaskBox.put(key, pending);
    } else if (!existing.isRejected &&
        existing.serverUuid == null &&
        pending.serverUuid != null) {
      await periodicTaskBox.put(key, existing.withServerUuid(pending.serverUuid!));
    }
    await periodicTaskPendingBox.delete(key);
    await stringBox.delete(timestampKey);
  }

  /// Восстановление `periodicTaskPendingBox` на холодном старте: возвращает
  /// зависшие «в полёте» заявки в `periodicTaskBox` и подчищает дубликаты,
  /// оставшиеся после прерванной перекладки, не затирая отклонённые записи.
  Future<void> recoverPendingPeriodicTasks() async {
    for (final task in periodicTaskPendingBox.values.toList()) {
      final key = task.key();
      await _requeuePendingPeriodicTask(
        key,
        timestampKey: 'periodic_task_pending_$key',
      );
    }
  }

  Future<void> _syncPeriodicTasksImpl({bool requeuePendingNow = false}) async {
    await recoverPendingInspectionSubmissionsSafely();
    // Проверяем pending-задачи: возвращаем в periodicTaskBox те, что прождали
    // 120 с, остались без валидного timestamp либо запрошены на немедленный
    // повтор ручной синхронизацией.
    final pendingTasks = periodicTaskPendingBox.values.toList();
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final task in pendingTasks) {
      final key = task.key();
      final timestampKey = 'periodic_task_pending_$key';
      final timestampStr = stringBox.get(timestampKey);
      final timestamp =
          timestampStr == null ? null : int.tryParse(timestampStr);
      final shouldRequeue = (requeuePendingNow && isMine(task)) ||
          timestamp == null ||
          (now - timestamp) ~/ 1000 >= 120;
      if (shouldRequeue && periodicTaskPendingBox.containsKey(key)) {
        await _requeuePendingPeriodicTask(key, timestampKey: timestampKey);
      }
    }

    // Обрабатываем задачи из periodicTaskBox
    final tasks = periodicTaskBox.values.toList();
    for (final task in tasks) {
      // Заявка другого обходчика с его токеном не уходит (п. 1.5 отчёта).
      if (!isMine(task)) continue;
      // Снимок мог устареть, пока шёл проход, — как у осмотров.
      if (!periodicTaskBox.containsKey(task.key())) continue;
      if (_stagingQueueKeys.contains(task.key())) continue;
      // Отклонённую фон не повторяет: ответ был бы тем же. Пометку снимают
      // «Синхронизировать данные» и смена доступа
      // ([retryRejectedProblemReports]).
      if (task.isRejected) continue;
      // Копится по ходу: после создания здесь уже лежит uuid задачи. Снаружи
      // try — именно этот объект должен вернуться в очередь, иначе повтор
      // создал бы задачу заново вместо того, чтобы догрузить снимки.
      var current = task;
      final timestampKey = 'periodic_task_pending_${task.key()}';
      // Поколение кэша — до запросов, как у ремонтов: создание и снимки —
      // два запроса, токен в `API` общий, и сменись аккаунт между ними,
      // снимки A ушли бы с токеном B, а отказ на них удалил бы заявку A.
      // Номер сессии — ради обычного «Выйти»: поколение он не трогает, а
      // снимки без токена получили бы отказ, и запись была бы удалена.
      final generation = cacheGeneration;
      final session = _accessSession;
      bool switched() =>
          isStaleCacheGeneration(generation) || session != _accessSession;
      final flightKey = task.key();
      _inFlightQueueKeys.add(flightKey);
      try {
        // Сначала фиксируем timestamp и пишем в pending, потом убираем из
        // основного бокса — чтобы падение процесса не потеряло заявку.
        await stringBox.put(timestampKey, now.toString());
        await periodicTaskPendingBox.put(task.key(), task);
        await periodicTaskBox.delete(task.key());

        // Перекладка — три ожидания: сменись за них аккаунт, задача A
        // создалась бы от имени B. Заявка уже «в полёте» с отметкой — вернётся
        // в очередь как обычно, и отправит её A.
        if (switched()) continue;
        if (current.serverUuid == null) {
          final uuid = await api.createPeriodicTask(current);
          // Успех без uuid — эскалируем только после устойчивых неудач
          // (>= 5 раз за >= 30 минут), чтобы не реагировать на краткие сбои.
          if (uuid == null) {
            if (_recordEscalatableOutboxFailure(
                _periodicTaskFailureState, flightKey)) {
              await periodicTaskBox.put(
                flightKey,
                current.withRejection(
                  'Сервер длительное время не может создать заявку. '
                  'Повторите позже или удалите запись.',
                ),
              );
              await periodicTaskPendingBox.delete(flightKey);
              await stringBox.delete(timestampKey);
              refreshRejectedProblemReportsCount();
            }
            continue;
          }
          if ((current.photos ?? const <String>[]).isEmpty) {
            _periodicTaskFailureState.remove(flightKey);
            await periodicTaskPendingBox.delete(task.key());
            await stringBox.delete(timestampKey);
            continue;
          }
          // Задача есть — запоминаем до снимков: сорвись их загрузка, повтор
          // пойдёт сразу к ним, а не создаст вторую задачу.
          _periodicTaskFailureState.remove(flightKey);
          current = current.withServerUuid(uuid);
          await periodicTaskPendingBox.put(task.key(), current);
        }

        // Сменился аккаунт — снимки не шлём: заявка остаётся «в полёте» с
        // uuid созданной задачи и вернётся в очередь как обычно; дошлёт её
        // A, когда войдёт, — сразу к снимкам, без второй задачи.
        if (switched()) continue;
        await api.uploadPeriodicTaskPhotos(
          current.serverUuid!,
          current.photos ?? const <String>[],
          idempotencyKey: current.photosIdempotencyKey,
        );
        _periodicTaskFailureState.remove(flightKey);
        await periodicTaskPendingBox.delete(task.key());
        await stringBox.delete(timestampKey);
      } catch (e) {
        // Пока шёл запрос заявки, параллельный `syncScans` мог подтвердить
        // доставку связанного осмотра — переносим отметку в актуальную копию.
        if (!current.linkedScanDelivered) {
          final latestDelivered =
              (periodicTaskPendingBox.get(task.key())?.linkedScanDelivered ??
                      false) ||
                  (periodicTaskBox.get(task.key())?.linkedScanDelivered ??
                      false);
          if (latestDelivered) {
            current = current.withLinkedScanDelivered();
          }
        }
        final created = current.serverUuid != null;
        // Аккаунт сменился, пока шёл запрос: отказ мог прийти на токен B —
        // заявку A не удаляем и не помечаем. Возвращаем «в полёт» с тем, что
        // уже сделано (uuid созданной задачи).
        if (switched()) {
          await periodicTaskPendingBox.put(task.key(), current);
          await stringBox.put(timestampKey, now.toString());
          continue;
        }
        // Заявку удалили, пока шёл запрос: возвращать её в бокс нельзя.
        if (!periodicTaskPendingBox.containsKey(task.key())) {
          await stringBox.delete(timestampKey);
          continue;
        }
        if (e is AuthExpiredException) {
          // Токен протух. Заявка не виновата: возвращаем в основной бокс
          // (сохранив serverUuid, если задача уже создана) без пометки отказа —
          // после повторного входа уйдёт сама.
          await periodicTaskBox.put(task.key(), current);
          await periodicTaskPendingBox.delete(task.key());
          await stringBox.delete(timestampKey);
          _authExpiredFlag.raise(requestSession: session);
          continue;
        }
        // Отказ по компоненту (бэкенд `c5d685d`): 409 здесь не повтор по ключу,
        // а отключённый компонент — заявку не выбрасываем, ждёт решения
        // обходчика: создать на всё оборудование или удалить (вариант А).
        if (!created && isProblemReportComponentRefusal(e)) {
          _periodicTaskFailureState.remove(flightKey);
          await periodicTaskBox.put(task.key(),
              current.withRejection(problemReportRejectionReason(e)));
          await periodicTaskPendingBox.delete(task.key());
          await stringBox.delete(timestampKey);
          refreshRejectedProblemReportsCount();
          _outboxLog.warning(
              'заявка ${task.key()} отклонена по компоненту: $e');
          continue;
        }
        // Заявка создана на сервере (`created == true`), но фото сервер
        // отклонил по существу (409 задачу взяли, 403 нет прав, 413/400/404):
        // не удаляем снимки молча — переводим в «Ошибки отправки» с причиной
        // и миниатюрами, чтобы обходчик знал об этом (или повторил при 403).
        if (created && !isRetryableProblemPhotoError(e)) {
          _periodicTaskFailureState.remove(flightKey);
          final hasPhotos = (current.photos ?? const <String>[]).isNotEmpty;
          if (hasPhotos) {
            final photoReason = problemReportPhotoRejectionReason(e);
            await periodicTaskBox.put(
              task.key(),
              current.withRejection(photoReason),
            );
            await periodicTaskPendingBox.delete(task.key());
            await stringBox.delete(timestampKey);
            refreshRejectedProblemReportsCount();
            _outboxLog.severe(
              'снимки заявки ${current.serverUuid} не приняты сервером, '
              'сохранены в «Ошибки отправки»: $e',
            );
          } else {
            await periodicTaskPendingBox.delete(task.key());
            await stringBox.delete(timestampKey);
            _outboxLog.severe(
              'снимки заявки ${current.serverUuid} не приняты сервером, '
              'заявка доставлена без них: $e',
            );
          }
          continue;
        }
        // Создание отклонено так, что повтор ответит тем же (410 задачу по
        // ключу удалили, 409 такая уже есть / конфликт ключа).
        if (!created && isProblemReportSettled(e)) {
          _periodicTaskFailureState.remove(flightKey);
          await periodicTaskPendingBox.delete(task.key());
          await stringBox.delete(timestampKey);
          _outboxLog.severe(
            'заявка ${task.key()} не создана, повтор бесполезен: $e',
          );
          continue;
        }
        // Отказ по существу (оборудования не видно, нет права, данные не
        // приняты, невалидный ответ) — повтор фоном бесполезен, а бросать
        // нельзя: задачи «Проблема» тогда не будет вовсе. Возвращаем в
        // основной бокс с причиной — до ручного повтора или смены доступа.
        if (!created && isProblemReportRejected(e)) {
          _periodicTaskFailureState.remove(flightKey);
          // Сначала сохраняем отклонённую копию в основной бокс, и только
          // потом убираем запись из pending: обрыв между шагами не потеряет
          // заявку, а `_requeuePendingPeriodicTask` не затрёт отказ.
          await periodicTaskBox.put(task.key(),
              current.withRejection(problemReportRejectionReason(e)));
          await periodicTaskPendingBox.delete(task.key());
          await stringBox.delete(timestampKey);
          // Полоса на главной — сразу, а не после ручной синхронизации.
          refreshRejectedProblemReportsCount();
          _outboxLog.warning(
              'заявка ${task.key()} отклонена, ждёт ручного повтора: $e');
          continue;
        }
        // Эскалируем только устойчивые внутренние ошибки сервера 500 или
        // FormatException за >= 30 минут (и >= 5 попыток). Временные 502/503/504
        // во время деплоя бэка и сетевые сбои очередь в «отклонённые» не переводят.
        if (_isEscalatableServerFailure(e) &&
            _recordEscalatableOutboxFailure(
                _periodicTaskFailureState, flightKey)) {
          await periodicTaskBox.put(
            task.key(),
            current.withRejection(
              created
                  ? 'Заявка создана, но сервер длительное время не '
                      'принимает фотографии. Повторите позже или удалите запись.'
                  : 'Сервер длительное время не принимает заявку. '
                      'Повторите позже или удалите запись.',
            ),
          );
          await periodicTaskPendingBox.delete(task.key());
          await stringBox.delete(timestampKey);
          refreshRejectedProblemReportsCount();
          _outboxLog.severe(
              'заявка ${task.key()} эскалирована в отклонённые после устойчивых '
              'ошибок 500: $e');
          continue;
        }
        // Остальное — повторим: оставляем в pending с timestamp, вместе с
        // uuid созданной задачи, если он уже есть.
        await periodicTaskPendingBox.put(task.key(), current);
        await stringBox.put(timestampKey, now.toString());
        _outboxLog.warning(created
            ? 'снимки заявки ${current.serverUuid} не загрузились, '
                'повтор через 120 с: $e'
            : 'периодическая задача ${task.key()} не отправлена,'
                ' вернётся через 120 с: $e');
      } finally {
        _inFlightQueueKeys.remove(flightKey);
      }
    }
  }

  /// Временные сбои шлюза/деплоя (`502`, `503`, `504`, `408`, `429`) сюда не
  /// попадают: эскалируем только устойчивые внутренние ошибки `500` или
  /// `FormatException`.
  static bool _isEscalatableServerFailure(Object error) =>
      error is FormatException ||
      (error is ServerFailureException && error.statusCode == 500) ||
      scanErrorStatusCode(error) == 500;

  /// Фиксирует ошибку для [key] и возвращает `true`, только когда накопилось
  /// >= [DataProvider.maxConsecutiveOutboxFailures] попыток И прошло >=
  /// [DataProvider.minOutboxEscalationWindow] с первой ошибки.
  bool _recordEscalatableOutboxFailure(
    Map<String, ({int count, DateTime firstAt})> store,
    String key,
  ) {
    final now = outboxClock();
    final prev = store[key];
    final count = (prev?.count ?? 0) + 1;
    final firstAt = prev?.firstAt ?? now;
    if (count >= DataProvider.maxConsecutiveOutboxFailures &&
        now.difference(firstAt) >= DataProvider.minOutboxEscalationWindow) {
      store.remove(key);
      return true;
    }
    store[key] = (count: count, firstAt: firstAt);
    return false;
  }
}

part of 'data_provider.dart';

/// Журнал синхронизации справочников.
///
/// Отдельный от `_outboxLog` — у них разные поводы для разбора: очередь
/// отвечает за то, что обходчик уже сделал и не может потерять, а
/// синхронизация лишь освежает справочники. Уровень `warning`: неудачный
/// проход не страшен, следующий повторит его через минуту, — но в релизной
/// сборке `Logger.root.level` поднят до `Level.WARNING`, и всё, что тише,
/// туда не доедет.
final _syncLog = Logger('DataProviderSync');

/// Фоновая синхронизация справочников/задач с сервером.
extension DataProviderSync on DataProvider {
  /// Справочник оборудования — инкрементально, как каталог ЗИП.
  ///
  /// Полный проход тут самый дорогой во всём приложении: запись несёт QR-код
  /// картинкой в base64 (~14 КБ на единицу), так что пять тысяч единиц — это
  /// полсотни страниц и десятки мегабайт. Качать это на каждый проход, а он
  /// заводится раз в минуту фоновым циклом, незачем: справочник меняется
  /// редко, и сервер умеет отдавать только изменившееся.
  Future<void> syncInventory() async {
    _isLoading = true;
    final generation = cacheGeneration;
    try {
      // Инкрементально — только когда есть от чего отсчитывать и бокс цел.
      // Иначе полный проход: он же переводит бокс на ключи по uuid, без
      // которых точечное обновление невозможно.
      // Полный проход — не только когда дельту считать не от чего, но и раз
      // в [DataProvider.fullResyncInterval]: редкая сверка стирает
      // расхождения, которые дельта накопить может, а исправить — нет.
      //
      // Поколение — один раз на весь проход, включая откат с дельты на полный:
      // запись должна принадлежать тому аккаунту, под которым проход начался.
      // Номер событий `equipment_changed` на начало прохода — по нему видно,
      // какие события свежее ответа ([DataProvider._withFresherEquipmentEvent]).
      // Тоже один раз на весь проход; закрывается в `finally` ниже.
      final fromSeq = beginInventoryEventWindow();
      final structureSeq = beginEquipmentStructureWindow();
      try {
        final cursor = getEquipmentCursor();
        if (cursor != null &&
            inventoryBox.isNotEmpty &&
            !isEquipmentWriteIncomplete &&
            !isEquipmentFullResyncDue &&
            !equipmentComponentsMissing) {
          await _syncInventoryIncremental(
            cursor,
            generation,
            fromSeq,
            structureSeq,
          );
        } else {
          await _syncInventoryFull(generation, fromSeq, structureSeq);
        }
      } finally {
        endEquipmentStructureWindow(structureSeq);
        endInventoryEventWindow(fromSeq);
      }
      await _loadArchivedEquipmentIfNeeded(generation);
      if (!isStaleCacheGeneration(generation)) equipmentSyncFailed = false;
    } catch (e, s) {
      if (!isStaleCacheGeneration(generation)) equipmentSyncFailed = true;
      // Стек кладём в само сообщение: слушатель в `main.dart` печатает только
      // `record.message`, поэтому третьим аргументом он бы просто потерялся.
      _syncLog.severe('Failed sync inventory: $e\n$s');
    } finally {
      _isLoading = false;
    }
  }

  /// Подтверждения удаления из списка `archived=true`
  /// ([DataProvider.rememberRemovedEquipment]) — пока их нет для текущего
  /// справочника ([DataProvider.isArchivedEquipmentLoaded]).
  ///
  /// Отдельно от полной сверки: полный проход `deleted` не сообщает и лишь
  /// стирает отметку, а сам архив подтягивается здесь, после любого прохода
  /// справочника. Сбой — отметка остаётся снятой, следующая синхронизация
  /// попробует снова; иначе один упавший запрос скрывал бы взятые задачи по
  /// удалённому оборудованию до следующей полной сверки.
  Future<void> _loadArchivedEquipmentIfNeeded(int generation) async {
    if (isArchivedEquipmentLoaded) return;
    final Set<String> archived;
    try {
      archived = await api.getArchivedEquipmentUuids();
    } catch (e) {
      _syncLog.warning('Failed to load archived equipment: $e');
      return;
    }
    await _commit(generation, 'Списанное оборудование', () async {
      await rememberRemovedEquipment(
        deleted: archived,
        restored: [for (final record in inventoryBox.values) record.uuid],
      );
      await markArchivedEquipmentLoaded();
    });
  }

  /// Полная выгрузка оборудования.
  ///
  /// Окно «с начала времён», а не простой список: тем же запросом приходит
  /// серверная граница `sync_until`, от которой считается следующий проход.
  /// Сервер инкрементальный режим не понял — границы не будет, и клиент
  /// останется на полных проходах.
  ///
  /// Выборка — курсором, с откатом на `skip` для старого сервера (см.
  /// [loadSyncWindow]); пишем только выбранное целиком окно.
  ///
  /// [requestedSeq] — номер событий оборудования на начало прохода, см.
  /// [syncInventory].
  Future<void> _syncInventoryFull(
    int generation,
    int requestedSeq,
    int requestedStructureSeq,
  ) async {
    final loaded = await _loadEquipmentWindow(
      since: DateTime.utc(1970),
      fullPass: true,
    );
    final window = loaded.window;
    final components = loaded.components;
    final all = window.items;
    // Пока мы качали, обходчик мог выйти и войти другим — тогда всё
    // загруженное принадлежит прошлому аккаунту, и фиксация его отбросит
    // (см. [DataProvider.cacheGeneration]). Данные, курсор и отметки — одной
    // фиксацией: смена аккаунта не должна вклиниться между ними.
    await _commit(generation, 'Оборудование', () async {
      // Обновляем справочник без предварительного clear(): сначала кладём
      // актуальные записи, затем убираем исчезнувшие и старые числовые ключи.
      // Если процесс остановится между операциями, на холодном офлайн-старте
      // прежний или новый справочник останется доступен, а флаг
      // `equipment_write_in_progress` запустит повторный полный проход онлайн.
      final merged = {
        for (final record in all)
          record.uuid: _withFresherEquipmentEvent(record, requestedSeq),
      };
      await markEquipmentWriteStarted();
      await inventoryBox.putAll(merged);
      final staleInventoryKeys = [
        for (final key in inventoryBox.keys)
          if (!merged.containsKey(key)) key,
      ];
      if (staleInventoryKeys.isNotEmpty) {
        await inventoryBox.deleteAll(staleInventoryKeys);
      }
      // Структура — без предварительного clear(): сначала пишем актуальные
      // карточки (сохраняя более свежие точечные обновления), затем убираем
      // исчезнувшие ключи. Остановка процесса посреди записи не оставит учётку
      // без структуры при холодном старте без сети.
      final structure = equipmentComponentBox;
      if (components != null && structure != null) {
        final freshComponents = _mergeFresherCachedComponents(
          components,
          structure,
          requestedStructureSeq,
        );
        await structure.putAll(freshComponents);
        final staleKeys = [
          for (final key in structure.keys)
            if (!freshComponents.containsKey(key)) key,
        ];
        if (staleKeys.isNotEmpty) {
          await structure.deleteAll(staleKeys);
        }
        _recordStructureCommit(freshComponents.keys, requestedStructureSeq);
        await markEquipmentComponentsLoaded();
      }
      // Снова пришедшее — уже не удалено. Списаний полный проход не сообщает:
      // их подтянет [_loadArchivedEquipmentIfNeeded] — отметку стираем.
      await rememberRemovedEquipment(deleted: const [], restored: merged.keys);
      await markArchivedEquipmentStale();
      await markEquipmentWriteFinished();
      await saveEquipmentCursor(window.syncUntil);
      await markEquipmentFullResyncDone();
      updateInventoryRecords();
    });
  }


  /// Окно оборудования — со структурой каждой карточки (`include=components`,
  /// бэкенд `c5d685d`), а сервер прошлой версии её не знает — без неё.
  /// `components` `null` — структуры в этот раз нет, бокс не трогаем.
  Future<
      ({
        SyncWindow<InventoryRecord> window,
        Map<String, String>? components,
      })> _loadEquipmentWindow({
    required DateTime since,
    required bool fullPass,
  }) async {
    if (!equipmentComponentsUnsupported && equipmentComponentBox != null) {
      try {
        final window = await loadSyncWindow(
          api.getEquipmentWithComponentsPage,
          since: since,
          fullPass: fullPass,
          guard: _guardPagingLimit,
          onAccessChanged: _onSyncAccessChanged,
        );
        return (
          window: (
            items: [for (final item in window.items) item.record],
            deleted: window.deleted,
            syncUntil: window.syncUntil,
          ),
          components: {
            for (final item in window.items)
              if (item.components case final json?) item.record.uuid: json,
          },
        );
      } on IncludeComponentsUnsupported {
        // До конца сеанса не спрашиваем: ответ сервера не изменится.
        equipmentComponentsUnsupported = true;
      }
    }
    final window = await loadSyncWindow(
      api.getEquipmentPage,
      since: since,
      fullPass: fullPass,
      guard: _guardPagingLimit,
      onAccessChanged: _onSyncAccessChanged,
    );
    return (window: window, components: null);
  }
  /// Догружает оборудование, изменившееся с момента [cursor].
  ///
  /// Курсор двигаем последним: оборванный проход повторит то же окно, а
  /// повтор безвреден — записи кладутся по ключу, удаление уже удалённого
  /// ничего не делает.
  Future<void> _syncInventoryIncremental(
    DateTime cursor,
    int generation,
    int requestedSeq,
    int requestedStructureSeq,
  ) async {
    final ({
      SyncWindow<InventoryRecord> window,
      Map<String, String>? components,
    }) loaded;
    try {
      loaded = await _loadEquipmentWindow(
        since: cursor.subtract(DataProvider.syncOverlap),
        fullPass: false,
      );
    } on SyncWindowRejected {
      // Курсор из будущего или часы сервера сдвинулись назад — сбрасываем
      // дельту и перекачиваем справочник целиком.
      _syncLog.warning(
        'Инкрементальное окно оборудования отклонено (422) — выполняем полный проход',
      );
      return _syncInventoryFull(generation, requestedSeq, requestedStructureSeq);
    }
    final window = loaded.window;
    final components = loaded.components;
    // Сервер не понял инкрементальный режим — откатываемся на полный
    // проход, чтобы не принять «всё подряд» за список изменений.
    if (window.syncUntil == null) {
      return _syncInventoryFull(generation, requestedSeq, requestedStructureSeq);
    }
    final changed = window.items;
    final deleted = window.deleted;
    final until = window.syncUntil;

    await _commit(generation, 'Оборудование', () async {
      if (changed.isNotEmpty) {
        // Событие `equipment_changed` свежее ответа — его поля не затираем.
        await inventoryBox.putAll({
          for (final record in changed)
            record.uuid: _withFresherEquipmentEvent(record, requestedSeq),
        });
      }
      if (deleted.isNotEmpty) await inventoryBox.deleteAll(deleted);
      // Карточка пришла — её структура целиком новая (правка структуры
      // двигает `equipment.updated_at`); удалена — структура тоже.
      // Более свежие точечные обновления, пришедшие за время прохода, не
      // затираем устаревшим ответом страницы.
      final structure = equipmentComponentBox;
      if (structure != null) {
        if (components != null && components.isNotEmpty) {
          final freshComponents = _mergeFresherCachedComponents(
            components,
            structure,
            requestedStructureSeq,
          );
          await structure.putAll(freshComponents);
          _recordStructureCommit(freshComponents.keys, requestedStructureSeq);
        }
        if (deleted.isNotEmpty) {
          final removable = [
            for (final uuid in deleted)
              if ((_structureSeqOf[uuid] ?? 0) <= requestedStructureSeq) uuid,
          ];
          if (removable.isNotEmpty) await structure.deleteAll(removable);
        }
      }
      // `deleted` — подтверждение удаления: взятые задачи такого
      // оборудования остаются видны ([isTaskEquipmentShown]).
      await rememberRemovedEquipment(
        deleted: deleted,
        restored: [for (final record in changed) record.uuid],
      );
      await saveEquipmentCursor(until);
      updateInventoryRecords();
    });
  }

  /// Типовые неисправности — тот же инкрементальный протокол. Их на компанию
  /// бывает несколько тысяч, то есть два десятка страниц за проход.
  Future<void> syncTypicalProblems() async {
    _isLoading = true;
    try {
      final generation = cacheGeneration;
      final cursor = getTypicalProblemsCursor();
      if (cursor != null &&
          typicalProblemBox.isNotEmpty &&
          !isTypicalProblemsWriteIncomplete &&
          !isTypicalProblemsFullResyncDue) {
        await _syncTypicalProblemsIncremental(cursor, generation);
      } else {
        await _syncTypicalProblemsFull(generation);
      }
    } catch (e) {
      _syncLog.warning('Failed sync typical problems: $e');
    } finally {
      _isLoading = false;
    }
  }

  Future<void> _syncTypicalProblemsFull(int generation) async {
    final window = await loadSyncWindow(
      api.getTypicalProblemsPage,
      since: DateTime.utc(1970),
      fullPass: true,
      guard: _guardPagingLimit,
      onAccessChanged: _onSyncAccessChanged,
    );
    final all = window.items;
    await _commit(generation, 'Неисправности', () async {
      await markTypicalProblemsWriteStarted();
      final freshByUuid = {for (final problem in all) problem.uuid: problem};
      final staleKeys = [
        for (final key in typicalProblemBox.keys)
          if (!freshByUuid.containsKey(key)) key,
      ];
      if (freshByUuid.isNotEmpty) {
        await typicalProblemBox.putAll(freshByUuid);
      }
      if (staleKeys.isNotEmpty) {
        await typicalProblemBox.deleteAll(staleKeys);
      }
      await markTypicalProblemsWriteFinished();
      await saveTypicalProblemsCursor(window.syncUntil);
      await markTypicalProblemsFullResyncDone();
      _typicalProblems = typicalProblemBox.values.toList();
    });
  }

  Future<void> _syncTypicalProblemsIncremental(
    DateTime cursor,
    int generation,
  ) async {
    final SyncWindow<TypicalProblem> window;
    try {
      window = await loadSyncWindow(
        api.getTypicalProblemsPage,
        since: cursor.subtract(DataProvider.syncOverlap),
        fullPass: false,
        guard: _guardPagingLimit,
        onAccessChanged: _onSyncAccessChanged,
      );
    } on SyncWindowRejected {
      _syncLog.warning(
        'Инкрементальное окно типовых неисправностей отклонено (422) — выполняем полный проход',
      );
      return _syncTypicalProblemsFull(generation);
    }
    if (window.syncUntil == null) return _syncTypicalProblemsFull(generation);
    final changed = window.items;
    final deleted = window.deleted;
    final until = window.syncUntil;

    await _commit(generation, 'Неисправности', () async {
      if (changed.isNotEmpty) {
        await typicalProblemBox
            .putAll({for (final problem in changed) problem.uuid: problem});
      }
      if (deleted.isNotEmpty) await typicalProblemBox.deleteAll(deleted);
      await saveTypicalProblemsCursor(until);
      _typicalProblems = typicalProblemBox.values.toList();
    });
  }

  Future<void> syncPeriodicityRules() async {
    _isLoading = true;

    try {
      final generation = cacheGeneration;
      final result = await api.getPeriodicityRules(
        ifNoneMatch: ifNoneMatchFor(
          storedEtag: storedEtagFor(
            periodicityRulesEtagKey,
            AccountDataStore.periodicityRulesBox,
          ),
          hasCachedData: periodicityRuleBox.isNotEmpty,
        ),
      );
      // 304 — справочник не менялся, сохранённый в боксе актуален.
      final rules = result.data;
      if (rules == null) return;
      await _commit(generation, 'Правила периодичности', () async {
        _periodicityRules = rules;
        // ETag — снять до перезаписи и поставить после: оборвись запись
        // посреди, следующий запрос уйдёт без условия, а не получит 304 на
        // неполный бокс.
        await accountStateBox.delete(periodicityRulesEtagKey);
        await periodicityRuleBox.clear();
        await periodicityRuleBox.addAll(rules);
        await saveLookupEtag(
          periodicityRulesEtagKey,
          AccountDataStore.periodicityRulesBox,
          result.etag,
        );
      });
    } catch (e) {
      _syncLog.warning('Failed sync periodicity rules: $e');
    } finally {
      _isLoading = false;
    }
  }

  Future<void> syncUsageUnitTypes() async {
    _isLoading = true;

    try {
      final generation = cacheGeneration;
      final result = await api.getUsageUnitTypes(
        ifNoneMatch: ifNoneMatchFor(
          storedEtag: storedEtagFor(
            usageUnitTypesEtagKey,
            AccountDataStore.usageUnitsBox,
          ),
          hasCachedData: usageUnitBox.isNotEmpty,
        ),
      );
      final units = result.data;
      if (units == null) return;
      await _commit(generation, 'Единицы наработки', () async {
        _usageUnits = units;
        await accountStateBox.delete(usageUnitTypesEtagKey);
        await usageUnitBox.clear();
        await usageUnitBox.addAll(units);
        await saveLookupEtag(
          usageUnitTypesEtagKey,
          AccountDataStore.usageUnitsBox,
          result.etag,
        );
      });
    } catch (e) {
      _syncLog.warning('Failed sync usage unit types: $e');
    } finally {
      _isLoading = false;
    }
  }

  /// Перекачивает справочник ЗИП. `true` — каталог и отметка «Остатки на …»
  /// обновились, `false` — не вышло (нет связи, отказ сервера).
  ///
  /// Результат возвращается, а не глотается молча: экран показывает по нему
  /// причину. Раньше обходчик тянул список вниз, ничего не менялось, и
  /// понять, устарели ли остатки или просто нечему меняться, было нельзя.
  Future<bool> syncSpareParts() {
    // Проход уже идёт — присоединяемся к нему, а не отказываем.
    //
    // Фоновый цикл (раз в 60 секунд) и жест «потянуть вниз» легко
    // пересекаются. Запускать второй проход нельзя: внутри `clear()` и
    // `addAll()`, и при наложении второй `addAll` ляжет поверх уже очищенного
    // бокса — справочник задвоится. Но и отвечать «не вышло» неправда:
    // синхронизация идёт, просто не наша. Тогда обходчик тянул список,
    // получал отказ, а отметка «Остатки на …» обновлялась мгновением позже
    // чужим проходом — со стороны это и выглядело как «время не то».
    //
    // Присоединяемся только к проходу своего аккаунта — по той же причине,
    // что и в [mainSync].
    final generation = cacheGeneration;
    return _sparePartsSync.run(
      generation,
      () => _syncSparePartsImpl(generation),
    );
  }

  /// Подтягивает каталог ЗИП, если его ещё нет.
  ///
  /// Вызывают экраны, которым каталог нужен прямо сейчас: раздел ЗИП, список
  /// ремонтов и карточка ремонта (подбор позиций и остатки в расходе). Нужно
  /// это ровно для первого захода — [mainSync] мог ещё не отработать, и
  /// подобрать позицию в расходе было бы не из чего.
  ///
  /// Ничего не ждёт, если каталог уже загружен: это проверка на входе в
  /// экран, а не обновление. Освежает каталог [mainSync] — он же и держит
  /// остатки свежими, — а также жест «потянуть вниз» в разделе ЗИП.
  Future<void> ensureSparePartsLoaded() async {
    // Непустого списка мало: прерванная запись оставляет в боксе половину
    // каталога, и она выглядит как готовая.
    if (spareParts.isNotEmpty && !isSparePartsWriteIncomplete) return;
    await syncSpareParts();
  }

  Future<bool> _syncSparePartsImpl(int generation) async {
    _isLoading = true;
    _sparePartsSyncInFlight++;
    final from = beginSparePartsRequest();

    try {
      // Инкрементально — только когда есть от чего отсчитывать и каталог в
      // хранилище цел. Иначе полный проход: он же и переводит бокс на ключи
      // по uuid, без которых точечное обновление невозможно.
      final cursor = getSparePartsCursor();
      final ok = (cursor != null &&
              sparePartBox.isNotEmpty &&
              !isSparePartsWriteIncomplete &&
              !isSparePartsFullResyncDue)
          ? await _syncSparePartsIncremental(cursor, generation, from)
          : await _syncSparePartsFull(generation, from);
      if (!isStaleCacheGeneration(generation)) {
        sparePartsSyncFailed = !ok;
      }
      // Даже если инкрементальная дельта пустая, дренируем очередь сверки
      // остатков ЗИП после неопределённого исхода / повтора осмотра (M2).
      if (ok &&
          !isStaleCacheGeneration(generation) &&
          stockVerificationPendingUuids.value.isNotEmpty) {
        await refreshPendingSparePartStocks(generation: generation);
      }
      return ok;
    } catch (e) {
      if (!isStaleCacheGeneration(generation)) {
        sparePartsSyncFailed = true;
      }
      _syncLog.warning('Failed sync spare parts: $e');
      return false;
    } finally {
      _sparePartsSyncInFlight--;
      _isLoading = false;
    }
  }

  /// Полная выгрузка каталога. Нужна на первом запуске, после сброса и когда
  /// прошлая запись оборвалась на середине.
  ///
  /// Ключ в боксе — uuid позиции: только так потом можно обновить и удалить
  /// точечно. Прежде ключи были автоинкрементными, поэтому первый проход
  /// после обновления приложения обязательно полный — он и перекладывает
  /// каталог на новые ключи.
  Future<bool> _syncSparePartsFull(int generation, int from) async {
    // Окно «с начала времён» через [loadSyncWindow]: курсорная пагинация с
    // автоматическим откатом на `skip` для старого сервера (M3).
    final window = await loadSyncWindow(
      api.getSparePartsPage,
      since: DateTime.utc(1970),
      fullPass: true,
      guard: _guardPagingLimit,
      onAccessChanged: _onSyncAccessChanged,
    );
    final all = window.items;
    return _commit(generation, 'ЗИП', () async {
      // Сначала дописываем актуальные позиции, затем удаляем устаревшие —
      // без предварительного clear(), чтобы прерванный процесс не оставил
      // учётку с пустым каталогом ЗИП офлайн.
      // Позиции, уже обновлённые более свежим точечным `getSparePart`
      // (`_isSparePartNewerThan`), не перетираем устаревшей страницей (M2).
      await markSparePartsWriteStarted();
      final incomingUuids = {for (final part in all) part.uuid};
      final toPut = <String, SparePart>{
        for (final part in all)
          if (!_isSparePartNewerThan(part.uuid, from)) part.uuid: part,
      };
      final staleKeys = [
        for (final key in sparePartBox.keys)
          if (!incomingUuids.contains(key) &&
              !(key is String && _isSparePartNewerThan(key, from)))
            key,
      ];
      if (toPut.isNotEmpty) {
        await sparePartBox.putAll(toPut);
        for (final uuid in toPut.keys) {
          _sparePartSeqOf[uuid] = from;
        }
      }
      if (staleKeys.isNotEmpty) {
        await sparePartBox.deleteAll(staleKeys);
        for (final key in staleKeys) {
          if (key is String) _sparePartSeqOf[key] = from;
        }
      }
      await markSparePartsWriteFinished();
      await _saveSparePartsCursor(window.syncUntil);
      await markSparePartsFullResyncDone();
      await saveSparePartsSyncDate();
      // Полный проход, начатый ПОСЛЕ постановки позиций на сверку, уже
      // принёс актуальные остатки с сервера — снимаем их с ожидания.
      if (stockVerificationPendingUuids.value.isNotEmpty) {
        final remaining = <String>{
          for (final uuid in stockVerificationPendingUuids.value)
            if ((_pendingStockMarkedSeq[uuid] ?? 0) > from) uuid,
        };
        if (remaining.length != stockVerificationPendingUuids.value.length) {
          for (final uuid in stockVerificationPendingUuids.value) {
            if (!remaining.contains(uuid)) {
              _pendingStockMarkedSeq.remove(uuid);
            }
          }
          await _persistPendingStockRefreshUuids(remaining);
        }
      }
      _sparePartsSyncSeq++;
      final sorted = sparePartBox.values.toList()..sort(SparePart.compareByName);
      _spareParts = sorted;
      _rebuildSparePartIndex();
    });
  }

  /// Догружает только изменившееся с момента [cursor] через [loadSyncWindow].
  ///
  /// Отметку двигаем последней: если проход оборвётся, следующий повторит то
  /// же окно. Повтор безвреден — записи кладутся по ключу, а удаление уже
  /// удалённого ничего не делает.
  Future<bool> _syncSparePartsIncremental(
    DateTime cursor,
    int generation,
    int from,
  ) async {
    final SyncWindow<SparePart> window;
    try {
      window = await loadSyncWindow(
        api.getSparePartsPage,
        since: cursor.subtract(DataProvider.syncOverlap),
        fullPass: false,
        guard: _guardPagingLimit,
        onAccessChanged: _onSyncAccessChanged,
      );
    } on SyncWindowRejected {
      // Курсор из будущего или часы сервера сдвинулись назад — сбрасываем
      // дельту и перекачиваем каталог ЗИП целиком.
      _syncLog.warning(
        'Инкрементальное окно ЗИП отклонено (422) — выполняем полный проход',
      );
      return _syncSparePartsFull(generation, from);
    }
    // Сервер не понял инкрементальный режим либо запросил `resync_required` —
    // откатываемся на полный проход.
    if (window.syncUntil == null) {
      return _syncSparePartsFull(generation, from);
    }
    final changed = window.items;
    final deleted = window.deleted;
    final until = window.syncUntil;

    return _commit(generation, 'ЗИП', () async {
      final toPut = <String, SparePart>{
        for (final part in changed)
          if (!_isSparePartNewerThan(part.uuid, from)) part.uuid: part,
      };
      if (toPut.isNotEmpty) {
        await sparePartBox.putAll(toPut);
        for (final uuid in toPut.keys) {
          _sparePartSeqOf[uuid] = from;
        }
      }
      final toDelete = [
        for (final uuid in deleted)
          if (!_isSparePartNewerThan(uuid, from)) uuid,
      ];
      if (toDelete.isNotEmpty) {
        await sparePartBox.deleteAll(toDelete);
        for (final uuid in toDelete) {
          _sparePartSeqOf[uuid] = from;
        }
      }
      // Порядок на диске после точечных правок уже не отсортирован —
      // сортируем список в памяти. На старте приложения это делает
      // конструктор.
      _sparePartsSyncSeq++;
      final all = sparePartBox.values.toList()..sort(SparePart.compareByName);
      _spareParts = all;
      _rebuildSparePartIndex();
      await _saveSparePartsCursor(until);
      await saveSparePartsSyncDate();
    });
  }

  /// Перекачивает активные ремонты обходчика в офлайн-кэш.
  ///
  /// Без `clear()`: сначала кладём свежие, потом убираем лишние. Очистка
  /// с последующей заливкой оставляла окно, в котором бокс пуст, — а этот
  /// метод крутится в фоне каждую минуту параллельно с очередью отправки, и
  /// попади окно на чтение карточки, обходчик увидел бы «ремонт не найден»
  /// на ровном месте.
  ///
  /// Ремонты, только что созданные очередью, из кэша не выбрасываем, даже
  /// если их нет в ответе: список мог быть запрошен до их появления. Такой
  /// ремонт помнит свой черновик — по `serverUuid`.
  /// Перекачивает активные ремонты обходчика в офлайн-кэш.
  ///
  /// Инкрементально, если в этом запуске уже был полный проход. Курсор живёт
  /// **в памяти**, а не в Hive, и это осознанно: окно сообщает об изменениях
  /// и удалениях, но не о том, что ремонт передали другому сотруднику — тогда
  /// он просто уходит из выдачи, не попадая ни в `items`, ни в `deleted`, и
  /// завис бы в кэше. Полный проход на каждом холодном старте ограничивает
  /// такое расхождение одним сеансом. Ремонтов у обходчика единицы, так что
  /// цена этой страховки — один запрос при запуске.
  Future<void> syncMyRepairs({bool forceFull = false}) async {
    final generation = cacheGeneration;
    // Номер начала прохода — как у точечного запроса
    // ([DataProvider.beginRepairRequest]): о ремонте прав тот ответ, чей
    // запрос начался позже. Один раз на весь проход, включая откат с дельты
    // на полный.
    final from = beginRepairRequest();
    final cursor = _repairsCursor;
    if (!forceFull && cursor != null && repairBox.isNotEmpty) {
      return _syncMyRepairsIncremental(cursor, generation, from);
    }
    return _syncMyRepairsFull(generation, from);
  }

  ///
  /// [from] — номер начала прохода, см. [syncMyRepairs].
  Future<void> _syncMyRepairsFull(int generation, int from) async {
    _isLoading = true;

    try {
      final (fresh, until) = await _loadActiveRepairsWithCursor();
      // Ремонты прошлого обходчика — чужая работа, в кэш нового их не пускаем:
      // фиксация отбросит проход, начатый до смены аккаунта.
      await _commit(generation, 'Ремонты', () async {
        _repairsCursor = until;
        final keep = {for (final repair in fresh) repair.uuid};
        for (final draft in pendingRepairBox.values) {
          // Ремонт чужого черновика — тоже чужая работа.
          if (!isMine(draft)) continue;
          final uuid = draft.serverUuid;
          if (uuid == null || uuid.isEmpty) continue;
          // Только пока ремонт не закрыт: если администратор успел его
          // закрыть, держать запись в кэше незачем — она попала бы во
          // вкладку «Закрыт» вторым экземпляром рядом с серверным.
          final cached = repairBox.get(uuid);
          if (cached != null && cached.isUnfinished) keep.add(uuid);
        }
        // О них в кэше данные запроса, начатого позже прохода, — свежее его
        // ответа. Так ремонт, который черновик создал и сразу удалился, не
        // пропадает из кэша, а отправленный на рассмотрение не откатывается в
        // «Открыт». Обратное тоже верно: поздний ответ карточки, запрошенной
        // до прохода, проход перезапишет (номер у неё меньше).
        final newer = {
          for (final key in repairBox.keys)
            if (_isRepairNewerThan(key as String, from)) key,
        };
        keep.addAll(newer);
        // Ключ — uuid, а не автоинкремент: так отдельный ремонт можно
        // обновить точечно (см. DataProvider.upsertRepair), не перекачивая
        // весь список.
        //
        // `withDetailsFrom` обязателен: список не отдаёт ни расхода, ни
        // комментария, ни фото, и без него запись из списка затирала бы
        // карточку, прочитанную целиком.
        final written = {
          for (final repair in fresh)
            if (!_isRepairNewerThan(repair.uuid, from))
              repair.uuid: repair.withDetailsFrom(repairBox.get(repair.uuid)),
        };
        await repairBox.putAll(written);
        for (final uuid in written.keys) {
          _repairSeqOf[uuid] = from;
        }
        for (final key in repairBox.keys.toList()) {
          if (keep.contains(key)) continue;
          await repairBox.delete(key);
          // Удаление — тоже данные прохода: поздний ответ более раннего
          // запроса ремонт не воскресит.
          _repairSeqOf[key as String] = from;
        }
        _repairs = repairBox.values.toList();
        _refreshActiveRepairsCount();
        repairsSyncFailed = false;
      });
    } catch (e) {
      if (!isStaleCacheGeneration(generation)) repairsSyncFailed = true;
      _syncLog.warning('Failed sync repairs: $e');
    } finally {
      _isLoading = false;
    }
  }

  /// Активные ремонты постранично — вместе с серверной границей окна.
  ///
  /// Окно «с начала времён» вместо простого списка: тем же запросом приходит
  /// `sync_until`, от которого дальше считается инкрементальный проход. Без
  /// него отметку было бы неоткуда взять, и каждый проход оставался бы полным.
  ///
  /// Запланированные — тоже: их обходчик видит в списке и карточке заранее
  /// (бэкенд `7be3756`).
  ///
  /// Сервер прошлой версии статуса `scheduled` не знает и на весь запрос
  /// отвечает 422 — синхронизация ремонтов падала бы целиком, и список не
  /// обновлялся бы вовсе. Тогда повторяем без него: запланированных там и
  /// не бывает.
  Future<(List<Repair>, DateTime?)> _loadActiveRepairsWithCursor() async {
    try {
      return await _loadRepairsWithCursor(const [
        RepairStatuses.scheduled,
        RepairStatuses.open,
        RepairStatuses.underReview,
      ]);
    } on ServerFailureException catch (e) {
      if (e.statusCode != 422) rethrow;
      return _loadRepairsWithCursor(const [
        RepairStatuses.open,
        RepairStatuses.underReview,
      ]);
    }
  }

  Future<(List<Repair>, DateTime?)> _loadRepairsWithCursor(
    List<String> statuses,
  ) async {
    final window = await loadSyncWindow<Repair>(
      ({
        int limit = 100,
        int offset = 0,
        DateTime? updatedSince,
        DateTime? syncUntil,
        bool cursorMode = false,
        String? cursor,
      }) =>
          api.getRepairsPage(
        statuses: statuses,
        limit: limit,
        offset: offset,
        updatedSince: updatedSince,
        syncUntil: syncUntil,
        cursorMode: cursorMode,
        cursor: cursor,
      ),
      since: DateTime.utc(1970),
      fullPass: true,
      guard: _guardPagingLimit,
      onAccessChanged: _onSyncAccessChanged,
    );
    return (window.items, window.syncUntil);
  }

  /// Догружает ремонты, изменившиеся с момента [cursor], через [loadSyncWindow],
  /// а затем сверяет активные серверные UUID через `POST /v1/repairs/reconcile`
  /// (M3), чтобы переназначенные или выбывшие из доступа ремонты исчезали без
  /// перезапуска.
  ///
  /// **Без фильтра по статусу** — намеренно. Закрытый ремонт должен приехать
  /// в `items` со своим новым статусом, чтобы уйти из кэша активных; с
  /// фильтром он бы просто не пришёл и остался в кэше открытым.
  Future<void> _syncMyRepairsIncremental(
    DateTime cursor,
    int generation,
    int from,
  ) async {
    _isLoading = true;
    try {
      final window = await loadSyncWindow<Repair>(
        ({
          int limit = 100,
          int offset = 0,
          DateTime? updatedSince,
          DateTime? syncUntil,
          bool cursorMode = false,
          String? cursor,
        }) =>
            api.getRepairsPage(
          limit: limit,
          offset: offset,
          updatedSince: updatedSince,
          syncUntil: syncUntil,
          cursorMode: cursorMode,
          cursor: cursor,
        ),
        since: cursor,
        fullPass: false,
        guard: _guardPagingLimit,
        onAccessChanged: _onSyncAccessChanged,
      );
      if (window.syncUntil == null) {
        if (!isStaleCacheGeneration(generation)) _repairsCursor = null;
        return _syncMyRepairsFull(generation, from);
      }

      final changed = window.items;
      final deleted = window.deleted;
      final until = window.syncUntil;

      await _commit(generation, 'Ремонты', () async {
        for (final repair in changed) {
          // О нём в кэше данные запроса, начатого позже прохода, — ответ о
          // нём устарел, см. полный проход. Удаления (`deleted`) ниже
          // применяем всегда: это слово сервера, что ремонта больше нет.
          if (_isRepairNewerThan(repair.uuid, from)) continue;
          _repairSeqOf[repair.uuid] = from;
          if (repair.isUnfinished) {
            await repairBox.put(
              repair.uuid,
              repair.withDetailsFrom(repairBox.get(repair.uuid)),
            );
          } else {
            await repairBox.delete(repair.uuid);
          }
        }
        if (deleted.isNotEmpty) await repairBox.deleteAll(deleted);
        for (final uuid in deleted) {
          _repairSeqOf[uuid] = from;
        }

        _repairs = repairBox.values.toList();
        _refreshActiveRepairsCount();
        _repairsCursor = until;
        repairsSyncFailed = false;
      });

      // Между полными проходами сверяем серверные UUID активных ремонтов
      // через POST /v1/repairs/reconcile (не трогая черновики и границу).
      await _reconcileActiveRepairs(generation, from);
    } on SyncWindowRejected {
      if (!isStaleCacheGeneration(generation)) _repairsCursor = null;
      return _syncMyRepairsFull(generation, from);
    } catch (e) {
      if (!isStaleCacheGeneration(generation)) repairsSyncFailed = true;
      _syncLog.warning('Failed sync repairs: $e');
    } finally {
      _isLoading = false;
    }
  }

  /// Сверка активных серверных UUID через `POST /v1/repairs/reconcile` (M3).
  ///
  /// - Отправляет только серверные UUID из `repairBox` (локальные черновики
  ///   лежат в `pendingRepairBox` и сюда не попадают) пачками до 100 штук.
  /// - Проверяет, что каждый UUID в `removed_uuids` реально был в своём пакете.
  /// - Применяет удаления атомарно (all-or-nothing) только после успеха всех
  ///   пакетов, при совпадении аккаунта (`generation`), версии прав и
  ///   `_isRepairNewerThan`. Границу `_repairsCursor`, черновики и фото не
  ///   меняет.
  /// - На `404` или `405` (старый API) выполняет полный проход через `GET`.
  Future<void> _reconcileActiveRepairs(int generation, int from) async {
    if (isStaleCacheGeneration(generation)) return;
    final profile = accessProfile.value;
    if (profile != null &&
        profile.hasBusinessAccess &&
        !profile.permissions.contains(Perm.repairView)) {
      return;
    }
    final knownUuids = [
      for (final key in repairBox.keys)
        if (key is String && key.trim().isNotEmpty) key.trim(),
    ];
    if (knownUuids.isEmpty) return;

    final accessVersionBefore = profile?.accessVersion;
    final allRemoved = <String>{};
    const batchSize = 100;

    try {
      for (var i = 0; i < knownUuids.length; i += batchSize) {
        if (isStaleCacheGeneration(generation)) return;
        final end = (i + batchSize > knownUuids.length)
            ? knownUuids.length
            : i + batchSize;
        final batch = knownUuids.sublist(i, end);
        final removed = await api.reconcileRepairs(batch);
        if (removed == null) {
          // Старый сервер ответил 404 или 405 на /v1/repairs/reconcile —
          // откатываемся на полную загрузку через GET (M3).
          await _syncMyRepairsFull(generation, beginRepairRequest());
          return;
        }
        final batchSet = batch.toSet();
        if (removed.any((uuid) => !batchSet.contains(uuid))) {
          _syncLog.warning(
            'reconcileRepairs вернул UUID вне отправленного пакета — ответ отброшен',
          );
          return;
        }
        allRemoved.addAll(removed);
      }
    } catch (e) {
      // Ошибка любого пакета отменяет применение удалений из всех пакетов:
      // прежний кэш и `_repairsCursor` остаются нетронутыми.
      _syncLog.warning('Failed to reconcile repairs: $e');
      return;
    }

    if (allRemoved.isEmpty) return;
    await _commit(generation, 'Сверка ремонтов', () async {
      if (accessProfile.value?.accessVersion != accessVersionBefore) {
        return;
      }
      var changed = false;
      for (final uuid in allRemoved) {
        if (_isRepairNewerThan(uuid, from)) continue;
        if (repairBox.containsKey(uuid)) {
          await repairBox.delete(uuid);
          _repairSeqOf[uuid] = from;
          changed = true;
        }
      }
      if (changed) {
        _repairs = repairBox.values.toList();
        _refreshActiveRepairsCount();
      }
    });
  }

  /// Перечитывает профиль доступа текущего обходчика (`GET /v1/user/me`).
  ///
  /// Роль, права и направление меняет администратор во время работы — сервер
  /// применяет их со следующего же запроса, без повторного входа. Раз в
  /// минуту, вместе со справочниками: один лёгкий запрос. Заодно профиль
  /// появляется у тех, кто вошёл прошлой версией приложения и не выходил.
  ///
  /// Роль сняли или отключили — `/user/me` отвечает 200 (по нему и узнают
  /// причину), а рабочие запросы получат 403. Не ждём их: выводим на экран
  /// входа сразу, тем же путём, что и при отказе сервера
  /// ([DataProvider.handleAccessBlocked]).
  Future<void> syncAccessProfile() async {
    try {
      final user = GlobalState.authUser;
      final token = API.jwtToken;
      if (user == null || token == null || user.uuid.isEmpty) return;
      final generation = cacheGeneration;
      final before = storedAccessProfile(user.uuid);
      final session = _accessSession;
      final ticket = _profileResponses.begin();
      final me = await api.me(token);
      // Флаги компании едут в этом же ответе (блок `company`). Сервер прошлой
      // версии его не присылает — тогда флаги берём, как раньше, из
      // `/v1/company/me`.
      final flags = me.companyFlags;
      if (flags == null) await syncCompany();
      noteServerFeatures(me);
      final profile = me.accessProfile;
      if (profile == null) return;
      var wrote = false;
      await _commit(generation, 'Профиль доступа', () async {
        // Ответ мог запоздать. Пока он летел, другой запрос этой же сессии
        // получил отказ «роль снята», приложение запомнило блокировку и
        // вышло — а этот, начатый раньше, несёт ещё активный профиль.
        // Записанный поверх, он стёр бы блокировку, и офлайн-вход снова
        // пустил бы. Поколение кэша выход не меняет, поэтому проверяем
        // саму сессию: с начала запроса не было входа или выхода, всё ещё
        // вошёл тот же токен, и его не блокировали.
        if (!_isLiveSession(token, session)) return;
        // Два запроса одной сессии проверку выше проходят оба, а ответы
        // могут прийти наоборот. Записан ответ более позднего запроса —
        // этот старше, его права уже неактуальны (см. [AccessResponseOrder]).
        if (!_profileResponses.tryApply(ticket)) return;
        // До профиля: экраны перерисовываются по [accessProfile], и главная
        // должна увидеть уже свежие флаги (плитка «Осмотр оборудования» —
        // по флагу «Осмотр без QR»).
        if (flags != null) {
          final company = flags.applyTo(
            _company,
            companyId: int.tryParse(me.companyId ?? ''),
          );
          if (company != null) {
            _company = company;
            await companyBox.put('company', company);
          }
          await _saveCompanyTimezone(flags.timezone);
        }
        await saveAccessProfile(user.uuid, profile);
        if (profile.blockCode == null) await clearAccessBlock(user.uuid);
        // Пока шла запись, мог пройти вход: он сохранит свой профиль позже
        // этого (на диске победит его) и выставит его в память сам — наш
        // туда класть уже нельзя.
        if (!_isLiveSession(token, session)) return;
        accessProfile.value = profile;
        wrote = true;
      });
      if (!wrote) return;
      // Доступ поменялся — записи, отклонённые за «нет прав», пробуем
      // отправить заново: администратор мог право и вернуть.
      if (before != null && before.accessVersion != profile.accessVersion) {
        await retryNoRightsRejections();
      }
      final blockCode = profile.blockCode;
      if (blockCode != null) {
        handleAccessBlocked(
            NoBusinessAccessException(blockCode), token, session);
      }
    } catch (e) {
      _syncLog.warning('Failed sync access profile: $e');
    }
  }

  /// Помещения подразделений обходчика — для фильтра «Моё / Всё
  /// оборудование» ([DataProvider.isOwnEquipment]).
  ///
  /// Не нужны, когда подразделений нет (сервер без ролей) или роль видит
  /// все: тогда всё оборудование своё. Один-два лёгких запроса раз в минуту
  /// вместе со справочниками — подразделения обходчику меняют на лету.
  Future<void> syncMyLocations({int? generation}) async {
    final passGeneration = generation ?? cacheGeneration;
    if (isStaleCacheGeneration(passGeneration)) return;
    final profile = accessProfile.value;
    if (profile == null || profile.allDivisions) return;
    try {
      const limit = 100;
      final uuids = <String>{};
      for (var offset = 0;; offset += limit) {
        final page = await api.getMyLocationUuids(limit: limit, offset: offset);
        uuids.addAll(page);
        if (page.length < limit) break;
        _guardPagingLimit(offset + limit);
      }
      await _commit(passGeneration, 'Помещения подразделений', () async {
        await saveMyLocationUuids(uuids);
      });
    } catch (e) {
      _syncLog.warning('Failed sync my locations: $e');
    }
  }

  Future<void> syncCompany() async {
    _isLoading = true;

    try {
      final generation = cacheGeneration;
      final company = await api.getCompany();
      await _commit(generation, 'Компания', () async {
        _company = company;
        await companyBox.put('company', company);
      });
    } catch (e) {
      _syncLog.warning('Failed sync company: $e');
    } finally {
      _isLoading = false;
    }
  }

  Future<void> syncEquipmentStates() async {
    _isLoading = true;

    try {
      final generation = cacheGeneration;
      final result = await api.getEquipmentStates(
        ifNoneMatch: ifNoneMatchFor(
          storedEtag: storedEtagFor(
            equipmentStatesEtagKey,
            AccountDataStore.equipmentStatesBox,
          ),
          hasCachedData: equipmentStateBox.containsKey('equipment_state'),
        ),
      );
      final states = result.data;
      if (states == null) return;
      await _commit(generation, 'Состояния оборудования', () async {
        _equipmentState = states;
        await accountStateBox.delete(equipmentStatesEtagKey);
        await equipmentStateBox.put('equipment_state', states);
        await saveLookupEtag(
          equipmentStatesEtagKey,
          AccountDataStore.equipmentStatesBox,
          result.etag,
        );
      });
    } catch (e) {
      _syncLog.warning('Failed sync equipment states: $e');
    } finally {
      _isLoading = false;
    }
  }

  /// Выгружает нормы расхода для ремонта в кэш.
  ///
  /// Целиком, а не по оборудованию: заранее неизвестно, какой станок обходчик
  /// заведёт в ремонт, а без связи спросить сервер будет уже не у кого. Норм
  /// на компанию десятки — одна-две страницы, поэтому проход дешёвый и едет
  /// вместе с остальными справочниками.
  ///
  /// Бокс переписываем целиком: норму могли удалить на сервере, и остаться в
  /// выборе она не должна.
  Future<void> syncConsumptionNorms() async {
    _isLoading = true;
    try {
      final generation = cacheGeneration;
      const pageSize = 100;
      final List<ConsumptionNorm> all = [];
      for (var skip = 0;; skip += pageSize) {
        final page = await api.getConsumptionNorms(limit: pageSize, skip: skip);
        all.addAll(page);
        if (page.length < pageSize) break;
        // Тот же предохранитель, что и у постраничных загрузок в
        // `data_provider_remote`: без него сервер, перестав учитывать `skip`,
        // загонял бы этот цикл в бесконечную загрузку.
        _guardPagingLimit(all.length);
      }
      await _commit(generation, 'Нормы расхода', () async {
        // Сначала записываем свежие нормы, затем убираем устаревшие ключи —
        // без предварительного clear(), чтобы при обрыве справочник не опустел.
        await markNormsWriteStarted();
        final freshByUuid = {for (final norm in all) norm.uuid: norm};
        final staleKeys = [
          for (final key in consumptionNormBox.keys)
            if (!freshByUuid.containsKey(key)) key,
        ];
        if (freshByUuid.isNotEmpty) {
          await consumptionNormBox.putAll(freshByUuid);
        }
        if (staleKeys.isNotEmpty) {
          await consumptionNormBox.deleteAll(staleKeys);
        }
        await markNormsWriteFinished();
      });
    } catch (e) {
      // Как и остальные справочники: при сбое остаётся прошлый снимок.
      _syncLog.warning('Failed sync consumption norms: $e');
    } finally {
      _isLoading = false;
    }
  }

  /// Плановые задачи; работа версии ограничена (426, бэкенд `811c4dc`) —
  /// сохранённые плановые из ящика. Сервер ограничивает только этот список:
  /// взятые задачи и доработки [syncTasks] перечитывает как обычно, иначе
  /// возвращённая на доработку задача не приехала бы на телефон.
  Future<List<Task>> _scheduledOrCached() async {
    try {
      return await loadAllTasks();
    } on WorkBlockedException {
      return taskBox.values
          .where((task) => task.resultStatus == 'scheduled')
          .toList();
    }
  }

  /// Синхронизация задач. [pprLoaded] — итог [syncPpr] того же вызова: весь
  /// ли набор ППР на руках. `null` — ППР в этот раз не запрашивали: набор
  /// ППР из кэша, и отметку готовности ([DataProvider.tasksSyncedKey]) такой
  /// проход не ставит, а снимает только при явной неполноте.
  ///
  /// [generation] — поколение кэша всего вызова «ППР → задачи» (ревью
  /// 01.12.2026): учётка сменилась после ППР — проход задач не начинается,
  /// иначе итог ППР прежней учётки снял бы готовность у новой.
  /// Реакция на `resync_required` (`access_changed`) при синхронизации
  /// справочников: перечитывает профиль доступа и целиком обновляет очередь
  /// задач (`taskBox`), не затрагивая локальные неотправленные очереди и фото.
  Future<void> _onSyncAccessChanged() async {
    final generation = cacheGeneration;
    await syncAccessProfile();
    if (!isStaleCacheGeneration(generation)) {
      unawaited(syncTasks(generation: generation));
    }
  }

  Future<void> syncTasks({
    bool? pprLoaded,
    int? generation,
    int resyncAttempt = 0,
  }) async {
    final passGeneration = generation ?? cacheGeneration;
    if (isStaleCacheGeneration(passGeneration)) return;
    _isLoading = true;
    try {
      final generation = passGeneration;
      // Три независимых постраничных прохода — тянем их параллельно, а не
      // один за другим. Третий — возвращённые на доработку: у них статус
      // `closed`, ни в плановые, ни в открытые они не попадают.
      final loaded = await Future.wait<List<Task>?>(
          [_scheduledOrCached(), loadAllOpenTasks(), loadReturnedTasks()]);
      // Умеет ли сервер возврат, ещё неизвестно (`null`) — доработки берём из
      // кэша, а не стираем: ящик ниже перезаписывается целиком.
      final reworks = loaded[2] ??
          taskBox.values.where((task) => task.isReturnedForRework).toList();
      final tasks = [...loaded[0]!, ...loaded[1]!, ...reworks];
      Map<String, Task> tasksDict = {};
      for (var task in tasks) {
        tasksDict[task.uuid] = task;
      }
      // Осмотры задач ППР добираем до записи в ящик: очистка и заливка
      // должны быть одной операцией, иначе между ними раздел «ППР»
      // ненадолго пропадает из списков.
      final ppr = await loadPprInspections(tasksDict.keys.toSet());
      for (final task in ppr.tasks) {
        tasksDict[task.uuid] = task;
      }
      // Не загрузившиеся осмотры ППР — прежние из кэша, а проход считается
      // незавершённым (ревью 01.12.2026): частичный набор не должен ни
      // вытеснить доступные осмотры, ни сойти за готовность к работе без
      // связи.
      for (final uuid in ppr.failed) {
        final cached = taskBox.get(uuid);
        if (cached != null) tasksDict[uuid] = cached;
      }
      // Что сервер вообще отдал в этот раз — считаем до фильтрации: по этому
      // набору ниже снимаются отработавшие отметки.
      final returned = tasksDict.keys.toSet();
      // Осмотры ППР, закрытые обходчиком, не запрашиваются, пока стоит
      // отметка — оставляем их из кэша: снимут осмотр из очереди без связи —
      // задача должна вернуться в список сразу (ревью 01.12.2026).
      for (final uuid in _pprInspectionUuids) {
        if (tasksDict.containsKey(uuid) || !isTaskClosedLocally(uuid)) continue;
        final cached = taskBox.get(uuid);
        if (cached != null) tasksDict[uuid] = cached;
      }
      // Готовность к работе без связи — только за полный набор на диске: не
      // при ящике задач в памяти, не при недогруженных осмотрах ППР и не при
      // упавшем списке ППР (ревью 01.12.2026).
      final partial = ppr.failed.isNotEmpty ||
          pprLoaded == false ||
          _memoryOnlyBases.contains(AccountDataStore.tasksBox);
      final complete = !partial && pprLoaded == true;
      // Задачи и отметки закрытых — одной фиксацией: и то и другое данные
      // аккаунта, и смена аккаунта не должна вклиниться между ними.
      await _commit(generation, 'Задачи', () async {
        // Закрытые обходчиком остаются в ящике (ревью 01.12.2026): из
        // списков их прячут отметка «закрыл я» и индекс очереди
        // ([DataProvider._isTaskAvailable]), а снимут осмотр без связи —
        // задача вернётся сразу. Возвращённую на доработку после закрытия
        // отметка не прячет: её версия результата новее.
        // Без `clear()` (ревью 01.12.2026): сначала новый набор поверх
        // прежнего, потом удаление лишнего. Оборвись процесс между шагами —
        // в ящике останется больше задач, но не пусто.
        final stale = [
          for (final key in taskBox.keys)
            if (!tasksDict.containsKey(key)) key,
        ];
        await taskBox.putAll(tasksDict);
        if (stale.isNotEmpty) await taskBox.deleteAll(stale);
        // Неполный набор снимает прежнюю отметку (ревью 01.12.2026): вчерашняя
        // готовность не должна прятать сегодняшнюю дыру.
        if (complete) {
          await accountStateBox.put(
            DataProvider.tasksSyncedKey,
            DateTime.now().toUtc().toIso8601String(),
          );
          await accountStateBox.delete(DataProvider.tasksReadinessHoldKey);
        } else if (partial) {
          await accountStateBox.delete(DataProvider.tasksSyncedKey);
          await accountStateBox.delete(DataProvider.tasksReadinessHoldKey);
        }
        // Отметка нужна ровно до тех пор, пока сервер сам не перестанет
        // считать задачу активной. Как только он её не вернул — снимаем,
        // иначе отметки копились бы в боксе без конца.
        //
        // Осмотры действующих ППР исключаем: [loadPprInspections] их и не
        // запрашивает, пока стоит отметка, — значит в `returned` их нет по
        // нашей же вине. Сняли бы отметку — на следующем проходе осмотр
        // подгрузился бы по uuid и вернулся в список. Их отметки снимутся
        // сами, когда осмотр уйдёт из состава актуального ППР.
        await pruneClosedTasks(returned.union(_pprInspectionUuids));
      });
      if (!isStaleCacheGeneration(generation)) {
        tasksSyncFailed = partial;
        tasksRevision.value++;
      }
    } on SyncAccessChanged catch (e) {
      if (resyncAttempt < 1 && !isStaleCacheGeneration(passGeneration)) {
        if (e.isAccessChanged) {
          await syncAccessProfile();
        }
        await syncTasks(
          pprLoaded: pprLoaded,
          generation: passGeneration,
          resyncAttempt: resyncAttempt + 1,
        );
        return;
      }
      if (!isStaleCacheGeneration(passGeneration)) tasksSyncFailed = true;
      _syncLog.warning('Tasks sync resync_required retry exhausted: $e');
    } catch (e, stack) {
      if (!isStaleCacheGeneration(passGeneration)) tasksSyncFailed = true;
      _syncLog.severe('Error syncing tasks: $e\n$stack');
    } finally {
      _isLoading = false;
    }
  }

  /// Синхронизирует актуальные ППР и состав их периодических задач.
  /// Ошибку глотаем (как и остальные sync-методы) — при сбое остаётся
  /// последний закэшированный набор из `stringBox`.
  ///
  /// Сами осмотры задач ППР догружает [syncTasks] (или [syncPprInspections],
  /// если задачи перечитывать не нужно), поэтому вызывать до [syncTasks].
  ///
  /// При выключенном [FeatureFlags.pprEnabled] не ходит в сеть.
  ///
  /// Результат — весь ли набор ППР учётки на руках (ревью 01.12.2026): его
  /// передают проходу задач того же вызова ([syncTasks] `pprLoaded`), а не
  /// общим флагом — поздний ответ прошлой учётки не должен решать за
  /// новую. `true` — загружен или раздел неприменим (функция выключена, у
  /// учётки нет права `ppr.view`); `false` — сбой или ответ прежней учётки.
  Future<bool> syncPpr({int? generation}) async {
    if (!FeatureFlags.pprEnabled) return true;
    generation ??= cacheGeneration;
    if (isStaleCacheGeneration(generation)) return false;
    // Права на ППР нет по подтверждённому профилю — сервер ответил бы 403, и
    // задачи учётки никогда не считались бы загруженными. Раздел для неё
    // неприменим: прежний снимок (право могли снять) — долой.
    final profile = accessProfile.value;
    if (profile != null &&
        profile.hasBusinessAccess &&
        !profile.permissions.contains(Perm.pprView)) {
      return _commit(generation, 'ППР', () async {
        pprSyncFailed = false;
        setActivePprs(const []);
        await accountStateBox.delete(DataProvider.pprCacheKey);
      });
    }
    _isLoading = true;
    try {
      // Смена доступа во время запроса — ответ ещё прежней области.
      final accessEpoch = _pprAccessEpoch;
      final pprs = await api.getActivePprs();
      var accessChanged = false;
      final committed = await _commit(generation, 'ППР', () async {
        // Доступ сменился, пока шёл запрос (ревью 01.12.2026): ответ — ещё
        // прежней области, и записать его значило бы вернуть в кэш то, что
        // новый проход уже убрал (например, после отзыва `ppr.view`).
        if (accessEpoch != _pprAccessEpoch) {
          accessChanged = true;
          return;
        }
        // Сервер отдаёт в ППР только задачи области обходчика
        // (`ppr_waiting.dart`): ждущие можно показывать.
        _pprAccessStale = false;
        pprSyncFailed = false;
        // В составе появились осмотры, которых нет в кэше, — готовность к
        // работе без связи снимается до записи нового списка (ревью
        // 01.12.2026): не догрузятся или оборвётся процесс — предупреждение
        // будет видно. Вернёт её догрузка осмотров ([syncPprInspections]) или
        // полный проход задач.
        final missing = pprs.any(
          (ppr) =>
              ppr.inspectionUuids.any((uuid) => !taskBox.containsKey(uuid)),
        );
        if (missing) await holdTaskReadiness();
        setActivePprs(pprs);
        await accountStateBox.put(DataProvider.pprCacheKey,
            jsonEncode(pprs.map((ppr) => ppr.toJson()).toList()));
      });
      // Проход прошлого аккаунта: прогресс по чужим ППР считать незачем.
      if (!committed || accessChanged) return false;
      await syncPprCompletedByMe(generation: generation);
      return true;
    } catch (e) {
      if (!isStaleCacheGeneration(generation)) pprSyncFailed = true;
      _syncLog.warning('Failed sync PPR: $e');
      return false;
    } finally {
      _isLoading = false;
    }
  }

  /// Определяет, какие из уже выполненных задач актуальных ППР закрывал
  /// текущий пользователь, — по ним строится счётчик «выполнено N из M»
  /// на экране ППР. Закрытые осмотры в ящик задач не кладём: они не должны
  /// попасть в списки, нужен только факт «эта задача была моей».
  ///
  /// Осмотр закрыт навсегда, поэтому проверенные uuid не перезапрашиваем.
  ///
  /// [generation] — поколение прохода [syncPpr], по составу которого здесь
  /// всё и считается.
  Future<void> syncPprCompletedByMe({required int generation}) async {
    final Set<String> known = {};
    for (final ppr in activePprs) {
      known.addAll(ppr.completedInspectionUuids);
    }
    // Осмотры закрытых ППР из кэша выкидываем, чтобы он не рос вечно.
    final Set<String> mine = _pprCompletedByMe.intersection(known);
    final Set<String> checked = _pprCompletedByMeChecked.intersection(known);

    for (final uuid in known.difference(checked)) {
      try {
        final task = await api.getTaskByUuid(uuid);
        checked.add(uuid);
        if (task != null && isTaskMine(task)) {
          mine.add(uuid);
        }
      } catch (e) {
        _syncLog.warning('Failed to load completed PPR inspection $uuid: $e');
      }
    }

    await _commit(generation, 'Прогресс ППР', () async {
      _pprCompletedByMe = mine;
      _pprCompletedByMeChecked = checked;
      await accountStateBox.put(
          DataProvider.pprCompletedByMeCacheKey,
          jsonEncode({
            'mine': mine.toList(),
            'checked': checked.toList(),
          }));
    });
  }

  /// Осмотры задач актуальных ППР, которых нет среди уже загруженных [have].
  ///
  /// Общая выборка ([TaskApi.getCurrentTasks]) отдаёт осмотр только пока не
  /// вышел его срок, а задача ППР актуальна, пока ППР не закрыт, — поэтому
  /// такие осмотры берём поштучно по uuid из состава ППР. `failed` — uuid,
  /// загрузка которых не удалась (сеть, сбой сервера): прежние их копии
  /// вызывающий оставляет из кэша.
  Future<({List<Task> tasks, Set<String> failed})> loadPprInspections(
    Set<String> have,
  ) async {
    final Set<String> missing = {};
    for (final ppr in activePprs) {
      for (final uuid in ppr.inspectionUuids) {
        // Закрытый обходчиком не запрашиваем — его копия в кэше. Кроме
        // удалённого прошлой версией при постановке осмотра в очередь:
        // снимок нужен, чтобы задача вернулась, если осмотр снимут (ревью
        // 01.12.2026).
        if (!have.contains(uuid) &&
            (!isTaskClosedLocally(uuid) || !taskBox.containsKey(uuid))) {
          missing.add(uuid);
        }
      }
    }
    final List<Task> tasks = [];
    final Set<String> failed = {};
    for (final uuid in missing) {
      try {
        final task = await api.getTaskByUuid(uuid);
        if (task != null && task.resultStatus != 'closed') {
          tasks.add(task);
        }
      } catch (e) {
        failed.add(uuid);
        _syncLog.warning('Failed to load PPR inspection $uuid: $e');
      }
    }
    return (tasks: tasks, failed: failed);
  }

  /// Добавляет недостающие осмотры ППР в ящик задач, не трогая остальные.
  /// Нужен там, где перечитывать весь список задач ради ППР незачем
  /// (главный экран).
  Future<void> syncPprInspections() async {
    final generation = cacheGeneration;
    final revision = pprListRevision;
    final have = taskBox.keys.map((key) => key.toString()).toSet();
    final result = await loadPprInspections(have);
    final tasks = result.tasks;
    await _commit(generation, 'Осмотры ППР', () async {
      if (tasks.isNotEmpty) {
        await taskBox.putAll({for (final task in tasks) task.uuid: task});
      }
      // Догрузили всё, из-за чего список ППР снял готовность, — вернуть её.
      // Только для того же состава: новый список с тех пор принёс свои
      // осмотры, их догрузит следующий проход.
      if (result.failed.isEmpty && revision == pprListRevision) {
        await releaseTaskReadinessHold();
      }
    });
  }

  /// Синхронизация оперативных справочников.
  ///
  /// Загрузки идут параллельно, а не одна за другой: между собой они
  /// независимы — разные эндпоинты, разные боксы. Последовательный проход
  /// складывал время всех, и на медленной сети кнопка «Синхронизировать
  /// данные» думала минутами. Каждая из них уже глотает свою ошибку и
  /// логирует, так что `Future.wait` не оборвётся из-за одной неудачной.
  ///
  /// **Исключение — пара ППР → задачи.** [syncTasks] по составу ППР догружает
  /// его осмотры и пишет всё в ящик задач одной операцией, поэтому [syncPpr]
  /// обязан завершиться раньше. Эти двое идут последовательно, но параллельно
  /// со всем остальным.
  ///
  /// Каталог ЗИП, оборудование и неисправности здесь же — они
  /// инкрементальные, и в устоявшемся состоянии каждый стоит одного запроса.
  ///
  /// Каждый справочник пишет результат через очередь фиксации
  /// ([DataProvider.cacheGeneration]): проход, начатый до смены аккаунта, в
  /// кэш нового обходчика ничего не запишет.
  ///
  /// Проход уже идёт — присоединяемся к нему, а не запускаем второй.
  ///
  /// Фоновый цикл (раз в 60 секунд), кнопка «Синхронизировать данные» и вход
  /// на экраны зовут [mainSync] независимо друг от друга и легко
  /// пересекаются. Раньше два прохода шли бок о бок и качали одно и то же: в
  /// логе сервера видно два параллельных обхода справочника оборудования с
  /// разными `skip`. Половина работы впустую, а у справочников, которые
  /// пишутся как `clear()` + заливка, наложение ещё и опасно — второй `addAll`
  /// ложится поверх уже очищенного бокса.
  ///
  /// Тот же приём, что у [syncSpareParts]: ждущий получает результат идущего
  /// прохода, а не отказ.
  ///
  /// Присоединяемся только к проходу **своего** аккаунта: вход зовёт
  /// `mainSync()` сразу после смены учётной записи, и, присоединившись к
  /// идущему проходу прошлого обходчика, новый остался бы вовсе без первой
  /// синхронизации — а всё, что тот проход дозагрузит, будет отброшено по
  /// поколению кэша.
  Future mainSync() {
    final generation = cacheGeneration;
    return _mainSyncPass.run(generation, () => _mainSyncImpl(generation));
  }

  /// Проход, начавшийся не раньше вызова, — после смены доступа
  /// ([DataProvider.refreshAccess]). Идущий проход начался при старом
  /// доступе, и присоединиться к нему значило бы получить старые списки.
  /// См. [GenerationPass.runFresh].
  Future mainSyncFresh() {
    final generation = cacheGeneration;
    return _mainSyncPass.runFresh(
      generation,
      () => _mainSyncImpl(generation, forceProbeDirections: true),
    );
  }

  /// Синхронизирует список активных направлений компании для выбора при
  /// проблеме (`GET /v1/custom_role/problem-options`, бэкенд `04a8858`).
  ///
  /// - `200`/`304` -> подтверждает [ProblemDirectionsSupport.supported] и
  ///   сохраняет кэш + `ETag` в `accountStateBox`;
  /// - `404`/`405` -> сохраняет [ProblemDirectionsSupport.unsupported] и не
  ///   повторяет запрос в текущей сессии без [forceProbe];
  /// - `403` -> нет права `inspection.create`: очищает список в памяти, но не
  ///   ставит `unsupported`;
  /// - сеть / `5xx` / `401` -> оставляет текущий кэш и статус нетронутыми.
  Future<void> syncProblemDirections({
    int? generation,
    bool forceProbe = false,
  }) {
    final passGeneration = generation ?? cacheGeneration;
    if (isStaleCacheGeneration(passGeneration)) return Future<void>.value();
    Future<void> run() => _syncProblemDirectionsImpl(
          passGeneration,
          forceProbe: forceProbe,
        );
    return forceProbe
        ? _problemDirectionsSync.runFresh(passGeneration, run)
        : _problemDirectionsSync.run(passGeneration, run);
  }

  Future<void> _clearProblemDirectionsCache(
    int generation, {
    required String label,
  }) async {
    await _commit(generation, label, () async {
      await accountStateBox.delete(DataProvider._problemDirectionsCacheKey);
      await accountStateBox.delete(DataProvider._problemDirectionsEtagKey);
      problemDirections.value = const [];
    });
  }

  Future<void> _syncProblemDirectionsImpl(
    int generation, {
    required bool forceProbe,
  }) async {
    if (!GlobalState.isAuthorized || isStaleCacheGeneration(generation)) return;
    if (!sectionAccess.inspection) {
      await _clearProblemDirectionsCache(
        generation,
        label: 'Направления для проблем (нет права inspection)',
      );
      return;
    }
    if (problemDirectionsSupport.value ==
            ProblemDirectionsSupport.unsupported &&
        _problemDirectionsProbedInSession &&
        !forceProbe) {
      return;
    }

    final hasCache =
        problemDirectionsSupport.value == ProblemDirectionsSupport.supported &&
            accountStateBox.containsKey(DataProvider._problemDirectionsCacheKey);
    final storedEtag = hasCache
        ? accountStateBox.get(DataProvider._problemDirectionsEtagKey)
        : null;
    final serverBaseUrl = API.baseUrl.trim();

    try {
      final result = await api.getProblemDirectionOptions(
        ifNoneMatch:
            storedEtag != null && storedEtag.isNotEmpty ? storedEtag : null,
      );
      await _commit(generation, 'Направления для проблем', () async {
        _problemDirectionsProbedInSession = true;
        if (!result.notModified) {
          final fresh = List<ProblemDirectionOption>.unmodifiable(result.data!);
          await accountStateBox.put(
            DataProvider._problemDirectionsCacheKey,
            jsonEncode([for (final item in fresh) item.toJson()]),
          );
          problemDirections.value = fresh;
        }
        if (result.etag != null && result.etag!.isNotEmpty) {
          await accountStateBox.put(
            DataProvider._problemDirectionsEtagKey,
            result.etag!,
          );
        } else if (!result.notModified) {
          await accountStateBox.delete(DataProvider._problemDirectionsEtagKey);
        }
        await accountStateBox.put(
          DataProvider._problemDirectionsSupportKey,
          ProblemDirectionsSupport.supported.storageValue!,
        );
        if (serverBaseUrl.isNotEmpty) {
          await stringBox.put(
            DataProvider._serverProblemDirectionsSupportKey(serverBaseUrl),
            ProblemDirectionsSupport.supported.storageValue!,
          );
        }
        problemDirectionsSupport.value = ProblemDirectionsSupport.supported;
      });
    } on ProblemDirectionsUnsupportedException {
      await _commit(generation, 'Направления для проблем (unsupported)',
          () async {
        _problemDirectionsProbedInSession = true;
        await accountStateBox.delete(DataProvider._problemDirectionsCacheKey);
        await accountStateBox.delete(DataProvider._problemDirectionsEtagKey);
        await accountStateBox.put(
          DataProvider._problemDirectionsSupportKey,
          ProblemDirectionsSupport.unsupported.storageValue!,
        );
        if (serverBaseUrl.isNotEmpty) {
          await stringBox.put(
            DataProvider._serverProblemDirectionsSupportKey(serverBaseUrl),
            ProblemDirectionsSupport.unsupported.storageValue!,
          );
        }
        problemDirections.value = const [];
        problemDirectionsSupport.value = ProblemDirectionsSupport.unsupported;
      });
    } on AccessDeniedException catch (e) {
      await _clearProblemDirectionsCache(
        generation,
        label: 'Направления для проблем (403)',
      );
      _syncLog.warning('No access to problem directions: $e');
    } on AuthExpiredException {
      // Истечение сессии обрабатывает общий HTTP-клиент; кэш не трогаем.
    } catch (e) {
      _syncLog.warning('Failed sync problem directions: $e');
    }
  }

  /// Подтягивает направления при раннем открытии формы осмотра до завершения
  /// первого `mainSync()`: исключает гонку, когда сервер уже поддерживает
  /// фичу, а локальный статус ещё `unknown`.
  Future<void> ensureProblemDirectionsLoaded() async {
    if (!GlobalState.isAuthorized || !sectionAccess.inspection) return;
    final support = problemDirectionsSupport.value;
    if (support == ProblemDirectionsSupport.unknown ||
        (support == ProblemDirectionsSupport.supported &&
            problemDirections.value.isEmpty)) {
      await syncProblemDirections();
    }
  }

  Future<void> _mainSyncImpl(
    int generation, {
    bool forceProbeDirections = false,
  }) async {
    if (!GlobalState.isAuthorized) return;
    // Девять параллельных синхронизаций к недоступному серверу — самый
    // дорогой способ ничего не узнать: часть из них постраничные, и каждая
    // страница ждала своего таймаута. Пока стоит отметка недоступности, не
    // начинаем вовсе; снимет её пинг живости, когда связь вернётся.
    if (API.isServerKnownUnreachable) return;
    await Future.wait([
      syncInventory(),
      // Одно поколение на оба этапа: сменилась учётка — проход прекращается.
      syncPpr(generation: generation).then(
        (loaded) => syncTasks(pprLoaded: loaded, generation: generation),
      ),
      syncTypicalProblems(),
      syncPeriodicityRules(),
      syncUsageUnitTypes(),
      syncEquipmentStates(),
      syncConsumptionNorms(),
      syncMyRepairs(),
      // Флаги компании и свежий профиль — до помещений подразделений и
      // направлений для проблем: если роль изменили, обе загрузки увидят уже
      // актуальный профиль в том же проходе.
      syncAccessProfile().then(
        (_) => Future.wait([
          syncMyLocations(generation: generation),
          syncProblemDirections(
            generation: generation,
            forceProbe: forceProbeDirections,
          ),
        ]),
      ),
      // Каталог ЗИП вернулся в общий проход — теперь он инкрементальный.
      // Исключали его, когда каждый проход перекачивал десятки тысяч позиций
      // сотнями страниц; сейчас в устоявшемся состоянии это один запрос с
      // пустым ответом. За это остатки на складе перестали ждать: раньше они
      // обновлялись раз в десять минут фоновым тиком или вручную в разделе
      // ЗИП, и в расходе по ремонту обходчик видел вчерашние числа.
      //
      // Полным проход бывает только на первом заходе и после оборванной
      // записи — то есть худший случай остался прежним, но разовым.
      syncSpareParts(),
      // Установка приложения: сборка и время подключения на сервере. Сама
      // решает, пора ли (не чаще раза в 5 минут), и ошибок не бросает.
      registerInstallation(),
    ]);
    // Отметку ставим после всех: она значит «справочники обновлены», а не
    // «начали обновлять». И только своему аккаунту: проход прошлого
    // обходчика справочники нового не обновлял.
    await _commit(generation, 'Отметка синхронизации', () async {
      await saveLastSyncDate();
    });
    // Только своему аккаунту — как и отметка выше.
    if (!isStaleCacheGeneration(generation)) onMainSyncDone?.call();
  }

  /// В очередях отправки нет записей вошедшего обходчика — гонять по ним
  /// проход незачем. Записи другого аккаунта не в счёт: проход их всё равно
  /// пропустит (п. 1.5 отчёта), а цикл крутился бы впустую.
  bool get _outboxIsEmpty =>
      _myScansAndUsageCount == 0 &&
      myQueuedProblemReportsCount == 0 &&
      pendingRepairs.isEmpty &&
      myQueuedRepairEditsCount == 0;

  /// Мои осмотры и наработка — в основных боксах и «в полёте».
  int get _myScansAndUsageCount =>
      myQueuedScansCount +
      myQueuedUsageCount +
      countMine(scanUsagePendingBox.values);

  /// Задержки цикла отправки: обычная и те, на которые он отходит, пока
  /// сервер недоступен.
  ///
  /// Без бэкоффа цикл долбился в недоступный сервер каждые пять секунд весь
  /// день: пять проходов по очередям, каждый со своим ожиданием соединения.
  /// Данные от этого не уезжают быстрее — уезжают они, когда связь вернётся,
  /// а до тех пор проверять чаще раза в минуту незачем.
  static const List<int> _outboxBackoffSeconds = [5, 15, 60];

  void startScanSyncing() {
    if (_scanLoopRunning && !_syncLoopsStopped) return;
    _syncLoopsStopped = false;
    _scanLoopRunning = true;
    final loopGen = ++_scanLoopGeneration;
    Future.sync(() async {
      try {
        var backoff = 0;
        while (!_syncLoopsStopped && loopGen == _scanLoopGeneration) {
          if (_outboxWakePending) {
            _outboxWakePending = false;
          } else {
            final wake = Completer<void>();
            _outboxWake = wake;
            _outboxTimer?.cancel();
            _outboxTimer = Timer(
              Duration(seconds: _outboxBackoffSeconds[backoff]),
              () {
                if (!wake.isCompleted) wake.complete();
              },
            );
            await wake.future;
            _outboxTimer?.cancel();
            _outboxTimer = null;
            if (identical(_outboxWake, wake)) _outboxWake = null;
            _outboxWakePending = false;
          }
          if (_syncLoopsStopped || loopGen != _scanLoopGeneration) break;
          // Сервер только что не отозвался — расходимся сразу, не трогая сеть,
          // и в следующий раз просыпаемся реже.
          if (API.isServerKnownUnreachable) {
            if (backoff < _outboxBackoffSeconds.length - 1) backoff++;
            continue;
          }
          backoff = 0;
          // Без авторизации не отправляем ничего.
          //
          // Цикл заводится в `main()` и крутится всё время жизни приложения —
          // в том числе до входа и после выхода. Без этой проверки методы API
          // бросали бы `Exception('Not authenticated')`, а очередь принимала
          // бы это за отказ сервера по существу: осмотр помечался отклонённым
          // и больше не отправлялся сам, хотя с ним всё в порядке. У очереди
          // ремонтов ровно та же чувствительность, поэтому проверка стоит
          // здесь, до всех пяти проходов, а не в каждом по отдельности.
          if (!GlobalState.isAuthorized) continue;
          // Ранний выход: очереди почти всегда пусты, а без этой проверки
          // каждые 5 секунд пять методов читали свои боксы вхолостую — всё
          // время работы приложения.
          if (_outboxIsEmpty) continue;
          // Каждая очередь — в отдельном `try`: повторяющийся сбой хранилища в
          // одной очереди не должен блокировать отправку остальных.
          Future<void> runQueue(
            String name,
            Future<Object?> Function() run,
          ) async {
            try {
              await run();
            } catch (e, st) {
              _syncLog.warning(
                'Ошибка фоновой отправки очереди $name: $e',
                e,
                st,
              );
            }
          }
          await runQueue('осмотров', syncScans);
          await runQueue('наработки', syncUsageScans);
          await runQueue('задач', syncPeriodicTasks);
          await runQueue('черновиков ремонтов', syncPendingRepairs);
          await runQueue('правок ремонтов', syncPendingRepairUpdates);
        }
      } finally {
        if (loopGen == _scanLoopGeneration) {
          _scanLoopRunning = false;
        }
      }
    });
  }

  void startSyncing() {
    if (_mainLoopRunning && !_syncLoopsStopped) return;
    _syncLoopsStopped = false;
    _mainLoopRunning = true;
    final loopGen = ++_mainLoopGeneration;
    Future.sync(() async {
      try {
        while (!_syncLoopsStopped && loopGen == _mainLoopGeneration) {
          final wake = Completer<void>();
          _mainSyncWake = wake;
          _mainSyncTimer?.cancel();
          _mainSyncTimer = Timer(const Duration(seconds: 60), () {
            if (!wake.isCompleted) wake.complete();
          });
          await wake.future;
          _mainSyncTimer?.cancel();
          _mainSyncTimer = null;
          if (identical(_mainSyncWake, wake)) _mainSyncWake = null;
          if (_syncLoopsStopped || loopGen != _mainLoopGeneration) break;
          if (await GlobalState.hasConnectionToServer) {
            // Отдельного редкого прохода по каталогу ЗИП больше нет: он внутри
            // mainSync и стоит один запрос.
            await mainSync();
          }
        }
      } finally {
        if (loopGen == _mainLoopGeneration) {
          _mainLoopRunning = false;
        }
      }
    });
  }

  /// Ручная синхронизация (кнопка «Синхронизировать данные»): справочники +
  /// осмотры. Возвращает результат; UI-диалоги — на стороне вызывающего.
  ///
  /// Идёт не больше одной: повторный вызов получает уже идущий проход. Раньше
  /// каждое нажатие запускало свой, и каждый по завершении показывал своё
  /// окно — пять нажатий давали пять окон «успешно» подряд. Пока проход идёт,
  /// поднят [DataProvider.manualSyncRunning] — по нему экран крутит иконку и
  /// не принимает нажатия.
  ///
  /// Присоединяемся только к проходу своего аккаунта, как и в [mainSync]: при
  /// входе другого обходчика `clearCachedData` забывает идущий проход и гасит
  /// индикатор, и его кнопка сразу запускает собственную синхронизацию.
  Future<SyncReport> syncDataAndScans() =>
      _manualSync.run(cacheGeneration, _syncDataAndScansImpl);

  Future<SyncReport> _syncDataAndScansImpl() async {
    // Кнопку нажали руками — отметку недоступности забываем и идём в сеть
    // честно: обходчик мог только что дойти до места, где связь есть.
    API.retryConnectionNow();
    // Второй вход в очереди, помимо вечного цикла, — и та же причина
    // проверять авторизацию: без токена отправка не отказ, а бессмыслица.
    if (!GlobalState.isAuthorized || !await GlobalState.hasConnectionToServer) {
      return SyncReport.offline;
    }
    // Черновики ремонтов отправляем до справочников, а не после: иначе
    // syncMyRepairs перекачал бы список ещё без только что созданного ремонта,
    // и обходчик не увидел бы его до следующего цикла.
    // Записи, которые на самом деле дошли («На рассмотрении» с правкой
    // обходчика), а прежняя версия пометила отклонёнными, — снимаем: иначе
    // они навсегда давали бы «Не все ремонты отправлены».
    await dropDeliveredRepairSubmissions();
    await syncPendingRepairsFresh();
    await syncPendingRepairUpdatesFresh();
    // Осмотры уезжают параллельно со справочниками: очереди пишут в свои
    // боксы и на загрузку справочников не влияют, а по очереди это было
    // сложением двух самых долгих частей.
    final queueWas = _myScansAndUsageCount;
    // Отклонённые заявки фон не повторяет — кнопка и есть ручной повтор.
    await retryRejectedProblemReports();
    await Future.wait([
      mainSync(),
      // Каталог ЗИП есть и внутри `mainSync`, но тот мог уже идти — тогда
      // кнопка присоединилась бы к проходу, начатому до нажатия. Свой вызов
      // гарантирует свежие остатки; идущий проход каталога он не дублирует,
      // а присоединяется к нему (см. [syncSpareParts]).
      syncSpareParts(),
      // Наработка — раньше осмотров, а не рядом с ними: осмотр «только
      // наработка» ждёт свои показания (`Scan.usageKeys`), и без них ручная
      // синхронизация оставляла бы его в очереди и отвечала «не получилось».
      // Наработку она раньше не отправляла вовсе, как и ad-hoc задачи, —
      // кнопка «всё синхронизировать» молча оставляла их фоновому циклу.
      //
      // Оба прохода — свежие, а не присоединение к фоновым: фоновый проход
      // осмотров мог начаться до отправки наработки и уже пропустить
      // ждущий её осмотр, а фоновый проход наработки — до того, как обходчик
      // её внёс. Присоединившись, кнопка ответила бы «не получилось» по тому,
      // что уехало бы следующим циклом.
      if (queueWas > 0) _flushUsageAndScans(),
      if (myQueuedProblemReportsCount > 0)
        syncPeriodicTasksFresh(requeuePendingNow: true),
    ]);
    // Остаток считаем раздельно: отклонённые сервером сами не уйдут и требуют
    // разбора обходчиком, а ждущие повтора (включая pending-боксы) уйдут сами.
    final scansRejected = rejectedScans.isNotEmpty || rejectedUsage.isNotEmpty;
    final pendingScansAndUsage =
        myPendingScansOnlyCount + myPendingUsageOnlyCount;
    // Заявки «Проблема» — тоже данные обходчика: раньше их остаток не
    // считался, и при 503 на создании задачи кнопка отвечала «успешно».
    // Отклонённые — отдельно, с причинами: сами они не уйдут.
    final rejected = rejectedProblemReports;
    // Ремонты — раздельно: отклонённые ждут решения обходчика, остальные
    // уйдут сами. Раньше это был один пункт «Не все ремонты отправлены».
    final drafts = pendingRepairs;
    final edits = myPendingRepairUpdates;
    // Статус версии — и при пустой очереди (бэкенд `811c4dc`): работу могли
    // ограничить, а сигнал до телефона не дошёл. После `mainSync`: он
    // регистрирует установку, если ещё не.
    await refreshSupportStatus();
    // Отладочный показ (`PREVIEW_SUPPORT_STATUS`) — и в окне синхронизации.
    final support = previewSupportStatus(DateTime.now()) ?? supportStatus.value;
    return SyncReport(
      notLoaded: [
        if (equipmentSyncFailed) DialogStrings.syncDataPartEquipment,
        if (tasksSyncFailed) DialogStrings.syncDataPartTasks,
        if (sparePartsSyncFailed) DialogStrings.syncDataPartSpareParts,
        if (repairsSyncFailed && sectionAccess.repairs)
          DialogStrings.syncDataPartRepairs,
      ],
      workBlocked: support?.workBlocked ?? false,
      storeUri: support?.safeUpdateUri,
      scansWereQueued: queueWas > 0,
      scansLeft: queueWas > 0 && pendingScansAndUsage > 0,
      scansRejected: scansRejected,
      repairsRejected: drafts.any((draft) => draft.isRejected) ||
          edits.any((edit) => edit.isRejected),
      repairsLeft: drafts.any((draft) => !draft.isRejected) ||
          edits.any((edit) => !edit.isRejected),
      problemReportsLeft: myQueuedProblemReportsCount - rejected.length > 0,
      problemReportReasons: [
        ...{
          for (final task in rejected)
            problemReportStoredReason(task.rejectedReason),
        },
      ],
    );
  }

  /// Наработка и осмотры — раундами, до трёх, пока есть продвижение.
  ///
  /// Один проход «наработка → осмотры» не всегда всё отправляет: если более
  /// раннее показание лежит внутри осмотра, отдельная наработка по тому же
  /// оборудованию в этом проходе ждёт его и пропускается, осмотр уезжает
  /// следом — и новое показание остаётся в очереди до фонового цикла, а
  /// кнопка говорит «успешно». Новый раунд подбирает то, что разблокировал
  /// предыдущий. Останавливаемся, когда отправлять нечего или раунд ничего
  /// не сдвинул (отклонённые, нет связи): крутиться дальше бессмысленно.
  Future<void> _flushUsageAndScans() async {
    int unsent() => myPendingScansOnlyCount + myPendingUsageOnlyCount;
    for (var round = 0; round < 3; round++) {
      final before = unsent();
      await syncUsageScansFresh();
      // На первом раунде ручной синхронизации сразу возвращаем мои осмотры из
      // `scanPendingBox` без ожидания 120 с; на следующих раундах — уже нет,
      // чтобы не долбить сервер трижды подряд при текущем 5xx.
      await syncScansFresh(requeuePendingNow: round == 0);
      final after = unsent();
      if (after == 0 || after >= before) break;
    }
  }
}

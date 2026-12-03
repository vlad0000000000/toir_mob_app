import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:hive_ce/hive.dart';

import '../../global_state.dart';
import '../model/company.dart';
import '../model/consumption_norm.dart';
import '../model/equipment_state.dart';
import '../model/inventory_record.dart';
import '../model/periodicity_rule.dart';
import '../model/repair.dart';
import '../model/session.dart';
import '../model/spare_part.dart';
import '../model/task.dart';
import '../model/typical_problem.dart';
import '../model/usage_unit.dart';
import 'cache_box_opener.dart';
import 'session_server.dart';

/// Учётка, под которой ещё никто не входил (свежая установка), — её данные
/// тоже живут в своей папке, чтобы у [DataProvider] всегда были боксы.
const String noAccountScope = 'none';

/// Ключ данных учётки: сервер и uuid пользователя. Один uuid на двух
/// стендах — разные учётки (базы стендов бывают копиями друг друга).
String accountScopeId(String server, String userUuid) => GlobalState.digest(
      '${normalizeServerAddress(server)}|${userUuid.trim()}',
    );

/// Отметка последнего входа в учётку — в общем `stringBox`: по ней
/// [AccountDataStore.purgeStale] удаляет данные давно не входивших.
String accountSeenKey(String scope) => 'account_seen:$scope';

/// Боксы-справочники одной учётки и её служебные отметки синхронизации.
///
/// Решение 30.11.2026 (`docs/mobile-plan-components-accounts.md`, задача 3):
/// справочники и задачи хранятся отдельно для каждой учётки, и смена учётки —
/// это переключение, а не очистка. Тогда обходчик, вошедший без связи после
/// коллеги, работает со своими данными, а не с пустым телефоном.
class AccountBoxes {
  AccountBoxes({
    required this.scope,
    required this.inventory,
    required this.tasks,
    required this.spareParts,
    required this.repairs,
    required this.consumptionNorms,
    required this.typicalProblems,
    required this.periodicityRules,
    required this.usageUnits,
    required this.equipmentStates,
    required this.company,
    required this.sessions,
    required this.state,
    required this.equipmentComponents,
    this.recovered = const {},
    this.inMemory = const {},
  });

  final String scope;
  final Box<InventoryRecord> inventory;
  final Box<Task> tasks;
  final Box<SparePart> spareParts;
  final Box<Repair> repairs;
  final Box<ConsumptionNorm> consumptionNorms;
  final Box<TypicalProblem> typicalProblems;
  final Box<PeriodicityRule> periodicityRules;
  final Box<UsageUnit> usageUnits;
  final Box<EquipmentState> equipmentStates;
  final Box<Company> company;
  final Box<Session> sessions;

  /// Курсоры, ETag, кэш ППР, помещения, пояс — всё, что описывает данные
  /// этой учётки ([DataProvider.accountStateKeys]).
  final Box<String> state;

  /// Структура оборудования для работы без сети (`include=components`, бэкенд
  /// `c5d685d`): ключ — uuid оборудования, значение — массив компонентов
  /// строкой JSON, как его прислал сервер. Без своего адаптера: формат
  /// компонента в Hive не закрепляется.
  final Box<String> equipmentComponents;

  /// Базовые имена боксов, в которых при открытии не хватило записей —
  /// им нужна полная синхронизация ([DataProvider.resyncRecoveredCacheBoxes]).
  final Set<String> recovered;

  /// Базовые имена боксов, открытых в памяти: файл на диске не переписан
  /// (нет места, отметка не записалась) и может быть неполным (ревью
  /// 01.12.2026). Отметку полной синхронизации и ETag таких справочников
  /// на диске не обновляют — [DataProvider.resyncRecoveredCacheBoxes].
  final Set<String> inMemory;

  Iterable<BoxBase<dynamic>> get all => [
        inventory,
        tasks,
        spareParts,
        repairs,
        consumptionNorms,
        typicalProblems,
        periodicityRules,
        usageUnits,
        equipmentStates,
        company,
        sessions,
        state,
        equipmentComponents,
      ];

  Future<void> close() => Future.wait([for (final box in all) box.close()]);
}

/// Где и как лежат данные учёток: `<корень Hive>/accounts/<ключ>/`.
///
/// Имена боксов — с ключом учётки (`inventory_<ключ>`): Hive различает боксы
/// по имени, и с одинаковыми именами новую учётку нельзя было бы открыть,
/// пока открыта прежняя.
class AccountDataStore {
  AccountDataStore(this.rootPath, {HiveInterface? hive}) : _hive = hive ?? Hive;

  /// Корень базы Hive — каталог, где лежат общие боксы.
  final String rootPath;
  final HiveInterface _hive;

  /// Хвост очереди открытий и очисток: они идут строго по одной. Иначе
  /// очистка, начатая при учётке А, могла бы удалить папку давней учётки Б,
  /// пока её уже открывают для входа (ревью 01.12.2026).
  Future<void> _tail = Future<void>.value();

  /// Учётки, открытые за эту сессию, — очистка их не трогает.
  final Set<String> _opened = {};

  Future<T> _exclusive<T>(Future<T> Function() action) {
    final previous = _tail;
    final done = Completer<void>();
    _tail = done.future;
    return previous.then((_) => action()).whenComplete(done.complete);
  }

  /// Корень по уже открытому боксу из корня (обычно `strings`).
  factory AccountDataStore.besides(BoxBase<dynamic> rootBox) =>
      AccountDataStore(File(rootBox.path!).parent.path);

  /// Базовые имена боксов-справочников учётки — те же, что были у общих
  /// боксов до разделения по учёткам.
  static const String inventoryBox = 'inventory';
  static const String tasksBox = 'tasks';
  static const String sparePartsBox = 'spare_parts';
  static const String repairsBox = 'repairs';
  static const String consumptionNormsBox = 'consumption_norms';
  static const String typicalProblemsBox = 'typical_problems';
  static const String periodicityRulesBox = 'periodicity_rules';
  static const String usageUnitsBox = 'usage_units';
  static const String equipmentStatesBox = 'equipment_states';
  static const String companyBox = 'company';
  static const String sessionsBox = 'sessions';
  static const String equipmentComponentsBox = 'equipment_components';
  static const String stateBox = 'account_state';

  static const List<String> cacheBoxNames = [
    inventoryBox,
    tasksBox,
    sparePartsBox,
    repairsBox,
    consumptionNormsBox,
    typicalProblemsBox,
    periodicityRulesBox,
    usageUnitsBox,
    equipmentStatesBox,
    companyBox,
    sessionsBox,
    equipmentComponentsBox,
  ];

  /// Отметка выполненного переноса общих боксов в папку учётки.
  static const String migrationKey = 'account_storage_v1';

  /// Учётка, в чью папку идёт перенос [migrationKey] и ключей с префиксами
  /// ([prefixMigrationKey]), — одна на оба этапа и закреплена до первого шага
  /// (ревью 01.12.2026). Раздельные получатели развели бы боксы и отметки
  /// `closed_task_*` по разным учёткам, и отметка одного прятала бы задачу
  /// другого. Оборвись перенос, а первым после сбоя войди другой обходчик,
  /// повтор по текущей учётке унёс бы остаток общих боксов и отметок
  /// прежнего в чужую папку.
  static const String migrationTargetKey = 'account_storage_v1_target';

  /// Учётка — получатель переноса: закреплённая в [key], а если её нет —
  /// нынешняя ([storedScope]), и она тут же закрепляется. Запись — до
  /// первого шага переноса: не записалась — ничего не перенесено.
  static Future<String> _pinnedTarget(
    Box<String> stringBox,
    String key,
    String serverFallback,
  ) async {
    final pinned = (stringBox.get(key) ?? '').trim();
    if (pinned.isNotEmpty) return pinned;
    final scope = storedScope(stringBox, serverFallback);
    await stringBox.put(key, scope);
    return scope;
  }

  String get _accountsPath => '$rootPath${Platform.pathSeparator}accounts';

  String folderOf(String scope) =>
      '$_accountsPath${Platform.pathSeparator}$scope';

  static String boxNameOf(String base, String scope) => '${base}_$scope';

  /// Открывает боксы учётки [scope], создавая папку при первом входе.
  /// Нечитаемые записи справочников выбрасываются, а не роняют запуск
  /// ([openCacheBox]).
  ///
  /// Под тем же замком, что и [purgeStale]: открываемую учётку очистка уже
  /// не удалит. Бокс отметок открывается первым — справочник, который
  /// пришлось чинить, получает отметку полной синхронизации **до** правки
  /// файла ([markFullResync]): оборвись процесс посреди починки, следующий
  /// запуск всё равно не поверит неполному справочнику.
  Future<AccountBoxes> open(String scope) => _exclusive(() async {
        _opened.add(scope);
        final folder = folderOf(scope);
        await Directory(folder).create(recursive: true);
        final recovered = <String>{};
        final inMemory = <String>{};
        final stateResult = await openCacheBox<String>(
          boxNameOf(stateBox, scope),
          hive: _hive,
          path: folder,
        );
        final state = stateResult.box;
        // Бокс отметок сам открыт в памяти — отметка в нём не переживёт
        // процесс (ревью 01.12.2026). Чинить файлы справочников под такую
        // отметку нельзя: оборвись запуск, следующий поверил бы
        // переписанному неполному справочнику. Отказ отметки — и
        // `openCacheBox` откроет справочник в памяти, файл не трогая.
        Future<void> mark(String base) async {
          if (stateResult.inMemory) {
            throw StateError('бокс отметок учётки открыт в памяти');
          }
          await markFullResync(state, base);
        }

        Future<Box<T>> openBox<T>(String base) async {
          final result = await openCacheBox<T>(
            boxNameOf(base, scope),
            hive: _hive,
            path: folder,
            beforeRepair: () => mark(base),
          );
          if (result.lostRecords) recovered.add(base);
          if (result.inMemory) inMemory.add(base);
          return result.box;
        }

        return AccountBoxes(
          scope: scope,
          inventory: await openBox<InventoryRecord>(inventoryBox),
          tasks: await openBox<Task>(tasksBox),
          spareParts: await openBox<SparePart>(sparePartsBox),
          repairs: await openBox<Repair>(repairsBox),
          consumptionNorms: await openBox<ConsumptionNorm>(consumptionNormsBox),
          typicalProblems: await openBox<TypicalProblem>(typicalProblemsBox),
          periodicityRules: await openBox<PeriodicityRule>(periodicityRulesBox),
          usageUnits: await openBox<UsageUnit>(usageUnitsBox),
          equipmentStates: await openBox<EquipmentState>(equipmentStatesBox),
          company: await openBox<Company>(companyBox),
          sessions: await openBox<Session>(sessionsBox),
          equipmentComponents: await openBox<String>(equipmentComponentsBox),
          state: state,
          recovered: recovered,
          inMemory: inMemory,
        );
      });

  /// Отметка полной синхронизации справочника [base] в боксе отметок
  /// учётки: инкрементальным — «запись не завершена» (проход станет полным),
  /// условным — забыть ETag (иначе 304 подтвердил бы неполный справочник).
  /// Задачам — снять готовность к работе без связи (`tasks_synced_at`).
  /// Ремонты, нормы, компания и сессия синхронизируются целиком на каждом
  /// проходе — им отметка не нужна.
  static Future<void> markFullResync(Box<String> state, String base) async {
    switch (base) {
      case inventoryBox:
        await state.put('equipment_write_in_progress', '1');
      case typicalProblemsBox:
        await state.put('typical_problems_write_in_progress', '1');
      case sparePartsBox:
        await state.put('spare_parts_write_in_progress', '1');
      case equipmentStatesBox:
        await state.delete('etag_equipment_states');
      case usageUnitsBox:
        await state.delete('etag_usage_unit_types');
      // Структуру приносит синхронизация оборудования: потерянное вернёт её
      // полный проход.
      case equipmentComponentsBox:
        await state.put('equipment_write_in_progress', '1');
      case periodicityRulesBox:
        await state.delete('etag_periodicity_rules');
      // Задачи синхронизируются целиком, но отметка готовности к работе без
      // связи с потерянными записями лгала бы (ревью 01.12.2026).
      case tasksBox:
        await state.delete('tasks_synced_at');
        await state.delete('tasks_synced_ppr_hold');
    }
  }

  /// Ключ учётки, чьи данные открыты сейчас, — пишет вход
  /// ([DataProvider.ensureAccountScope]), в том числе вход без uuid, у
  /// которого своя папка по логину и нет отметки `account_scope`.
  static const String activeScopeKey = 'account_active_scope';

  /// Учётка, чьи данные лежат на телефоне сейчас: [activeScopeKey], а до
  /// первого входа новой версией — по отметкам `account_scope` и
  /// `account_scope_server`. Сервера в отметке нет (прошлая версия) —
  /// [serverFallback], нынешний.
  static String storedScope(Box<String> stringBox, String serverFallback) {
    final active = (stringBox.get(activeScopeKey) ?? '').trim();
    if (active.isNotEmpty) return active;
    final user = (stringBox.get('account_scope') ?? '').trim();
    if (user.isEmpty) return noAccountScope;
    final server = stringBox.get('account_scope_server') ?? serverFallback;
    return accountScopeId(server, user);
  }

  /// Переносит общие боксы-справочники прошлой версии в папку учётки, чьи
  /// они были, — без повторной синхронизации. Ключи [accountKeys] из
  /// `stringBox` переезжают в её бокс отметок.
  ///
  /// Повтор после обрыва безопасен: файл, уже перенесённый, повторно не
  /// трогается, ключи пишутся поверх тех же значений, а отметка о переносе
  /// ставится последней. Общие боксы к этому моменту не открыты.
  Future<void> migrateLegacy({
    required Box<String> stringBox,
    required String serverFallback,
    required List<String> accountKeys,
    List<String> accountKeyPrefixes = const [],
  }) async {
    if (stringBox.get(migrationKey) != '1') {
      await _migrateBoxesAndKeys(
        stringBox: stringBox,
        serverFallback: serverFallback,
        accountKeys: accountKeys,
      );
    }
    if (accountKeyPrefixes.isNotEmpty &&
        stringBox.get(prefixMigrationKey) != '1') {
      await _migratePrefixedKeys(
        stringBox: stringBox,
        serverFallback: serverFallback,
        prefixes: accountKeyPrefixes,
      );
    }
    if (stringBox.get(onboardingMigrationKey) != '1') {
      await _migrateOnboardingKeys(
        stringBox: stringBox,
        serverFallback: serverFallback,
      );
    }
  }

  /// Отметка переноса ключей учётки с переменной частью (`closed_task_<uuid>`,
  /// ревью 01.12.2026) — отдельная: на телефонах, где первый перенос уже
  /// прошёл, эти ключи ещё лежат в общем `stringBox`.
  static const String prefixMigrationKey = 'account_storage_marks_v1';

  /// Отметка однократного переноса ключей онбординга из общего `stringBox`
  /// в `accountStateBox` владельца прежней сессии, чтобы новые обходчики на
  /// обновлённом устройстве не пропускали обучение.
  static const String onboardingMigrationKey = 'account_storage_onboarding_v1';

  /// Ключи состояния обучения (онбординга) — свои у каждой учётки.
  static const List<String> onboardingKeys = [
    'onboardingCompleted',
    'onboardingInProgress',
    'onboardingStep',
  ];

  /// Однократно переносит устаревшие ключи онбординга из общего `stringBox`
  /// в `accountStateBox` прежней учётки и удаляет их из `stringBox`.
  Future<void> _migrateOnboardingKeys({
    required Box<String> stringBox,
    required String serverFallback,
  }) async {
    final present = [
      for (final key in onboardingKeys)
        if (stringBox.containsKey(key)) key,
    ];
    if (present.isNotEmpty) {
      final pinned = (stringBox.get(migrationTargetKey) ?? '').trim();
      final scope =
          pinned.isNotEmpty ? pinned : storedScope(stringBox, serverFallback);
      if (scope != noAccountScope) {
        final boxName = boxNameOf(stateBox, scope);
        final alreadyOpen = _hive.isBoxOpen(boxName);
        final Box<String> state;
        if (alreadyOpen) {
          state = _hive.box<String>(boxName);
        } else {
          final folder = folderOf(scope);
          await Directory(folder).create(recursive: true);
          state = await _hive.openBox<String>(boxName, path: folder);
        }
        try {
          final toPut = <String, String>{
            for (final key in present)
              if (!state.containsKey(key)) key: stringBox.get(key)!,
          };
          if (toPut.isNotEmpty) {
            await state.putAll(toPut);
          }
        } finally {
          if (!alreadyOpen) {
            await state.close();
          }
        }
      }
      await stringBox.deleteAll(present);
    }
    await stringBox.put(onboardingMigrationKey, '1');
  }

  /// Переносит ключи `stringBox` с префиксами [prefixes] в бокс отметок
  /// учётки, чьи данные открыты ([storedScope]).
  Future<void> _migratePrefixedKeys({
    required Box<String> stringBox,
    required String serverFallback,
    required List<String> prefixes,
  }) async {
    final keys = [
      for (final key in stringBox.keys)
        if (key is String && prefixes.any(key.startsWith)) key,
    ];
    // Общие боксы перенесла промежуточная сборка, которая получателя ещё не
    // закрепляла (ревью 01.12.2026): с тех пор мог войти другой, и чьи эти
    // отметки — не установить. Отметки «закрыл я» не переносим, а убираем:
    // без них задачу всё равно прячет неотправленный осмотр в очереди, а
    // чужая отметка спрятала бы задачу другого обходчика.
    final ambiguous = keys.isNotEmpty &&
        stringBox.get(migrationKey) == '1' &&
        (stringBox.get(migrationTargetKey) ?? '').trim().isEmpty;
    if (ambiguous) {
      await stringBox.deleteAll(keys);
    } else if (keys.isNotEmpty) {
      final scope =
          await _pinnedTarget(stringBox, migrationTargetKey, serverFallback);
      final folder = folderOf(scope);
      await Directory(folder).create(recursive: true);
      final state = await _hive.openBox<String>(
        boxNameOf(stateBox, scope),
        path: folder,
      );
      await state.putAll({for (final key in keys) key: stringBox.get(key)!});
      await state.close();
      await stringBox.deleteAll(keys);
    }
    await stringBox.put(prefixMigrationKey, '1');
  }

  Future<void> _migrateBoxesAndKeys({
    required Box<String> stringBox,
    required String serverFallback,
    required List<String> accountKeys,
  }) async {
    final scope =
        await _pinnedTarget(stringBox, migrationTargetKey, serverFallback);
    final folder = folderOf(scope);
    await Directory(folder).create(recursive: true);
    var moved = 0;
    for (final base in cacheBoxNames) {
      final legacy = File('$rootPath${Platform.pathSeparator}$base.hive');
      final lock = File('$rootPath${Platform.pathSeparator}$base.lock');
      if (await lock.exists()) await lock.delete();
      if (!await legacy.exists()) continue;
      final target = File(
        '$folder${Platform.pathSeparator}${boxNameOf(base, scope)}.hive',
      );
      // Пустой файл в папке учётки — заготовка: прошлый перенос оборвался, и
      // запуск открыл недостающие боксы пустыми (ревью 01.12.2026). Общий
      // бокс полнее — ставим его на место заготовки. С записями — данные
      // учётки уже свежее общего бокса (их записала синхронизация).
      if (await target.exists() && await target.length() == 0) {
        await target.delete();
        final targetLock = File(
          '$folder${Platform.pathSeparator}${boxNameOf(base, scope)}.lock',
        );
        if (await targetLock.exists()) await targetLock.delete();
      }
      if (await target.exists()) {
        await legacy.delete();
      } else {
        await legacy.rename(target.path);
        moved++;
      }
    }

    final present = [
      for (final key in accountKeys)
        if (stringBox.containsKey(key)) key,
    ];
    if (present.isNotEmpty) {
      final state = await _hive.openBox<String>(
        boxNameOf(stateBox, scope),
        path: folder,
      );
      await state.putAll({
        for (final key in present) key: stringBox.get(key)!,
      });
      await state.close();
      await stringBox.deleteAll(present);
    }
    // Перенесённой учётке — отметка входа сейчас: иначе очистка по сроку
    // сочла бы её данные давними и удалила бы сразу после обновления.
    await stringBox.put(
      accountSeenKey(scope),
      DateTime.now().toUtc().toIso8601String(),
    );
    await stringBox.put(migrationKey, '1');
    debugPrint('[Accounts] общие справочники перенесены в учётку $scope: '
        'боксов $moved, отметок ${present.length}');
  }

  /// Читает ключи с заданными префиксами из бокса отметок учётки [scope]
  /// (например, чтобы перенести локальные `closed_task_*` из временной папки
  /// офлайн-входа `login:<name>` в постоянную папку `<uuid>`).
  Future<Map<String, String>> readPrefixedStateKeys({
    required String scope,
    required List<String> prefixes,
  }) =>
      _exclusive(() async {
        if (prefixes.isEmpty) return const {};
        final boxName = boxNameOf(stateBox, scope);
        if (_hive.isBoxOpen(boxName)) {
          final opened = _hive.box<String>(boxName);
          return {
            for (final entry in opened.toMap().entries)
              if (entry.key is String &&
                  prefixes.any((p) => (entry.key as String).startsWith(p)))
                entry.key as String: entry.value,
          };
        }
        final folder = folderOf(scope);
        final stateFile = File(
          '$folder${Platform.pathSeparator}$boxName.hive',
        );
        if (!await stateFile.exists()) return const {};
        final box = await _hive.openBox<String>(
          boxName,
          path: folder,
        );
        try {
          return {
            for (final entry in box.toMap().entries)
              if (entry.key is String &&
                  prefixes.any((p) => (entry.key as String).startsWith(p)))
                entry.key as String: entry.value,
          };
        } finally {
          await box.close();
        }
      });

  /// Удаляет данные учёток, в которые не входили дольше [maxAge] (решение
  /// 30.11.2026 — 30 дней). Учётку [activeScope] и учётки из [protectedScopes]
  /// (у которых есть неотправленные записи в очередях) не трогает никогда.
  ///
  /// Учётке без отметки входа (папка появилась до отметок) отметка ставится
  /// сейчас — отсчёт начинается с этого запуска. Возвращает удалённые ключи.
  Future<List<String>> purgeStale({
    required Box<String> stringBox,
    required String activeScope,
    required DateTime now,
    Duration maxAge = const Duration(days: 30),
    Set<String> protectedScopes = const {},
  }) =>
      _exclusive(() => _purgeStaleNow(
            stringBox: stringBox,
            activeScope: activeScope,
            now: now,
            maxAge: maxAge,
            protectedScopes: protectedScopes,
          ));

  Future<List<String>> _purgeStaleNow({
    required Box<String> stringBox,
    required String activeScope,
    required DateTime now,
    required Duration maxAge,
    required Set<String> protectedScopes,
  }) async {
    final root = Directory(_accountsPath);
    if (!await root.exists()) return const [];
    final removed = <String>[];
    await for (final entity in root.list(followLinks: false)) {
      if (entity is! Directory) continue;
      final scope =
          entity.uri.pathSegments.where((segment) => segment.isNotEmpty).last;
      // Текущую, любую открытую за сессию и любую учётку с неотправленными
      // записями в очередях не трогаем.
      if (scope == activeScope ||
          _opened.contains(scope) ||
          protectedScopes.contains(scope)) {
        continue;
      }
      final seenKey = accountSeenKey(scope);
      final seen = DateTime.tryParse(stringBox.get(seenKey) ?? '');
      if (seen == null) {
        await stringBox.put(seenKey, now.toUtc().toIso8601String());
        continue;
      }
      if (now.difference(seen) <= maxAge) continue;
      try {
        await entity.delete(recursive: true);
        await stringBox.delete(seenKey);
        removed.add(scope);
      } catch (error) {
        // Файл занят или каталог недоступен — попробуем при следующем запуске.
        debugPrint('[Accounts] не удалось удалить данные учётки $scope: '
            '$error');
      }
    }
    return removed;
  }
}

import 'package:flutter/foundation.dart';
import 'package:hive_ce/hive.dart';

/// Чем закончилось открытие бокса-справочника ([openCacheBox]).
class CacheBoxOpenResult<T> {
  const CacheBoxOpenResult(
    this.box, {
    this.droppedRecords = 0,
    this.recreated = false,
    this.repaired = false,
    this.inMemory = false,
  });

  final Box<T> box;

  /// Сколько нечитаемых записей выброшено. Остальные сохранены.
  final int droppedRecords;

  /// Спасти записи не удалось — бокс пересоздан пустым.
  final bool recreated;

  /// Файл чинили (повреждённый хвост, нечитаемые записи, оборванная
  /// пересборка): записей может не хватать, даже если [droppedRecords] — 0.
  final bool repaired;

  /// Переписать файл не удалось (например, кончилось место) — читаемые записи
  /// открыты в памяти на эту сессию, а файл на диске не тронут: следующий
  /// запуск попробует снова. Записанное в такой бокс на диск не попадёт.
  final bool inMemory;

  /// В боксе может не хватать записей, которые были на диске: следующая
  /// синхронизация должна быть полной, а не «что изменилось с тех пор»
  /// (`DataProvider.resyncRecoveredCacheBoxes`).
  bool get lostRecords => droppedRecords > 0 || recreated || repaired;
}

/// Имя временного бокса, через который переписываются читаемые записи.
String _restoreNameOf(String name) => '${name}__restore';

/// Отметка «временный бокс записан целиком». Без неё временный — обрывок
/// (процесс погиб, пока его писали), и исходный трогать нельзя.
String _restoreDoneNameOf(String name) => '${name}__restore_done';

/// Открывает бокс-справочник, а если он не читается — спасает читаемые
/// записи.
///
/// `Hive.openBox` разбирает **все** записи сразу, и одна нечитаемая роняет
/// открытие целиком. Раньше в этом случае бокс стирался полностью: со связью
/// это незаметно (синхронизация наливала заново), а без связи обходчик
/// оставался, например, без справочника оборудования — и сканер молчал на
/// любой QR (прод, 30.11.2026).
///
/// Порядок (ревью 01.12.2026):
/// 1. Обычное открытие — **без автообрезки** (`crashRecovery: false`): с
///    настройкой по умолчанию Hive молча отрезает файл на повреждённом
///    фрейме и сообщает об успехе, а клиент продолжал бы синхронизацию
///    дельтой и не вернул бы потерянное.
/// 2. Не открылся — [beforeRepair] **до любой правки файла**: отметка полной
///    синхронизации переживает обрыв процесса посреди починки. Не
///    записалась — файл не трогаем вовсе: читаемые записи (без обрезки
///    хвоста) открываются в памяти, следующий запуск попробует снова.
/// 3. Ленивое открытие (`openLazyBox`) читает только ключи; каждая запись
///    читается отдельно — у Hive у каждой записи своя длина и контрольная
///    сумма. Повреждённый хвост Hive здесь отрезает: разобрать его нельзя.
/// 4. Читаемые записи пишутся во временный бокс, затем исходный удаляется и
///    наполняется из временного. Обрыв посередине долечивается при
///    следующем открытии (шаг 0): данные лежат во временном. Не вышло и
///    тогда — записи временного открываются в памяти, а неполный основной
///    файл за готовый не принимается.
/// 5. Записать временный не вышло (кончилось место, файл занят) — исходный
///    файл не трогаем, читаемые записи открываем в памяти на эту сессию.
/// 6. Пустым бокс пересоздаётся, только если не открылся даже ленивым —
///    прочитать записи невозможно.
///
/// Годится **только** для боксов, содержимое которых целиком приходит с
/// сервера: потерянное вернёт следующая синхронизация. Очереди отправки и
/// данные входа открываются обычным `Hive.openBox` — молча выбросить
/// неотправленное нельзя, такой сбой обязан быть заметным.
Future<CacheBoxOpenResult<T>> openCacheBox<T>(
  String name, {
  HiveInterface? hive,
  String? path,
  Future<void> Function()? beforeRepair,
}) async {
  final store = hive ?? Hive;

  // 0. Оборванная пересборка прошлого запуска. Временный записан целиком —
  // возвращаем его записи в основной. Обрывок — выбрасываем: исходный ещё
  // не трогали, он цел.
  final restoreName = _restoreNameOf(name);
  final doneName = _restoreDoneNameOf(name);
  if (!await store.boxExists(doneName, path: path) &&
      await store.boxExists(restoreName, path: path)) {
    await store.deleteBoxFromDisk(restoreName, path: path);
  }
  // Основной файл мог остаться пустым или неполным: пересборка его уже
  // удалила, а наполнить не успела. Такой нельзя принять за целый.
  var mainMayBeIncomplete = false;
  if (await store.boxExists(doneName, path: path)) {
    final marked = await _mark(beforeRepair, name);
    if (marked) {
      try {
        await _finishRestore<T>(store, name, restoreName, path);
        debugPrint('[Hive] бокс "$name": пересборка прошлого запуска '
            'завершена');
        return CacheBoxOpenResult(
          await store.openBox<T>(name, path: path, crashRecovery: false),
          repaired: true,
        );
      } catch (error) {
        debugPrint('[Hive] бокс "$name": не удалось завершить пересборку '
            '($error)');
      }
    }
    // Не вышло (или без отметки файл трогать нельзя) — записи из целой
    // временной копии в память на эту сессию; основной файл не открываем как
    // готовый (ревью 01.12.2026): синхронизация записала бы в него свежее, а
    // следующий запуск затёр бы это старой копией. Копия и отметка остаются —
    // следующий запуск попробует снова.
    try {
      // Без обрезки: повреждённая копия — не копия (ревью 01.12.2026).
      final records = await _readRestoreCopy<T>(store, restoreName, path);
      return CacheBoxOpenResult(
        await _memoryBox<T>(store, name, records),
        repaired: true,
        inMemory: true,
      );
    } catch (error) {
      // Копия сама не читается — она бесполезна: выбрасываем её, а основной
      // файл дальше проверяем как обычно, помня, что он может быть неполным.
      debugPrint('[Hive] бокс "$name": временная копия не читается ($error)');
      await store.deleteBoxFromDisk(doneName, path: path);
      await store.deleteBoxFromDisk(restoreName, path: path);
      mainMayBeIncomplete = true;
    }
  }

  try {
    final box = await store.openBox<T>(name, path: path, crashRecovery: false);
    if (mainMayBeIncomplete) await _mark(beforeRepair, name);
    return CacheBoxOpenResult(box, repaired: mainMayBeIncomplete);
  } catch (error) {
    // Текст «не читается» ищут в logcat при разборе офлайн-сбоев — не менять.
    debugPrint('[Hive] бокс "$name" не читается ($error) — '
        'сохраняем читаемые записи');
  }

  // Файл можно менять только после того, как отметка полной синхронизации
  // записана (ревью 01.12.2026): иначе обрыв процесса посреди починки
  // оставил бы старый курсор действующим. Не записалась — файл не трогаем:
  // читаемые записи читаем без обрезки хвоста и открываем в памяти,
  // следующий запуск попробует снова.
  final marked = await _mark(beforeRepair, name);

  final _ReadableRecords<T> readable;
  try {
    readable = await _readReadableRecords<T>(
      store,
      name,
      path,
      allowTruncate: marked,
    );
  } catch (error) {
    if (!marked) {
      debugPrint('[Hive] бокс "$name": без отметки файл не трогаем — '
          'открыт пустым в памяти ($error)');
      return CacheBoxOpenResult(
        await _memoryBox<T>(store, name, const {}),
        repaired: true,
        inMemory: true,
      );
    }
    debugPrint('[Hive] бокс "$name" не открывается даже ключами ($error) — '
        'пересоздаём');
    await _closeIfOpen<T>(store, name);
    await store.deleteBoxFromDisk(name, path: path);
    return CacheBoxOpenResult(
      await store.openBox<T>(name, path: path),
      recreated: true,
    );
  }
  if (!marked) {
    return CacheBoxOpenResult(
      await _memoryBox<T>(store, name, readable.records),
      droppedRecords: readable.dropped,
      repaired: true,
      inMemory: true,
    );
  }
  debugPrint('[Hive] бокс "$name": отброшено нечитаемых записей — '
      '${readable.dropped}, сохранено — ${readable.records.length}'
      '${readable.firstError == null ? '' : ', первая — ${readable.firstError}'}');

  try {
    await _rewrite<T>(store, name, restoreName, path, readable.records);
    return CacheBoxOpenResult(
      await store.openBox<T>(name, path: path, crashRecovery: false),
      droppedRecords: readable.dropped,
      repaired: true,
    );
  } catch (error) {
    debugPrint('[Hive] бокс "$name": переписать не удалось ($error) — '
        'читаемые записи открыты в памяти');
    return CacheBoxOpenResult(
      await _memoryBox<T>(store, name, readable.records),
      droppedRecords: readable.dropped,
      repaired: true,
      inMemory: true,
    );
  }
}

/// Безопасно открывает глобальный бокс (настройки, сессии, очереди отправки),
/// не давая повреждённому файлу уронить запуск приложения до `runApp()`.
///
/// Сначала открывает бокс обычным `Hive.openBox` (с `crashRecovery: true`,
/// чтобы Hive отрезал только битый хвост и сохранил все целые записи). Если
/// файл всё равно не читается — пытается спасти все читаемые записи поштучно
/// через ленивое открытие и переписать файл. Пересоздаёт бокс пустым только
/// если файл невозможно прочитать даже по ключам.
Future<CacheBoxOpenResult<T>> openGlobalBox<T>(
  String name, {
  HiveInterface? hive,
  String? path,
}) async {
  final store = hive ?? Hive;
  final restoreName = _restoreNameOf(name);
  final doneName = _restoreDoneNameOf(name);

  if (!await store.boxExists(doneName, path: path) &&
      await store.boxExists(restoreName, path: path)) {
    await store.deleteBoxFromDisk(restoreName, path: path);
  }
  if (await store.boxExists(doneName, path: path)) {
    try {
      await _finishRestore<T>(store, name, restoreName, path);
      debugPrint('[Hive] глобальный бокс "$name": пересборка прошлого запуска '
          'завершена');
      return CacheBoxOpenResult(
        await store.openBox<T>(name, path: path),
        repaired: true,
      );
    } catch (error) {
      debugPrint('[Hive] глобальный бокс "$name": не удалось завершить '
          'пересборку ($error)');
      try {
        final records = await _readRestoreCopy<T>(store, restoreName, path);
        return CacheBoxOpenResult(
          await _memoryBox<T>(store, name, records),
          repaired: true,
          inMemory: true,
        );
      } catch (_) {
        await store.deleteBoxFromDisk(doneName, path: path);
        await store.deleteBoxFromDisk(restoreName, path: path);
      }
    }
  }

  try {
    final box = await store.openBox<T>(name, path: path);
    return CacheBoxOpenResult(box);
  } catch (error) {
    debugPrint('[Hive] глобальный бокс "$name" не читается ($error) — '
        'пытаемся спасти читаемые записи');
  }

  final _ReadableRecords<T> readable;
  try {
    readable = await _readReadableRecords<T>(
      store,
      name,
      path,
      allowTruncate: true,
    );
  } catch (error) {
    debugPrint('[Hive] глобальный бокс "$name" не открывается даже ключами '
        '($error) — пересоздаём пустым');
    await _closeIfOpen<T>(store, name);
    await store.deleteBoxFromDisk(name, path: path);
    return CacheBoxOpenResult(
      await store.openBox<T>(name, path: path),
      recreated: true,
    );
  }

  debugPrint('[Hive] глобальный бокс "$name": отброшено нечитаемых записей — '
      '${readable.dropped}, сохранено — ${readable.records.length}'
      '${readable.firstError == null ? '' : ', первая — ${readable.firstError}'}');

  try {
    await _rewrite<T>(store, name, restoreName, path, readable.records);
    return CacheBoxOpenResult(
      await store.openBox<T>(name, path: path),
      droppedRecords: readable.dropped,
      repaired: true,
    );
  } catch (error) {
    debugPrint('[Hive] глобальный бокс "$name": переписать не удалось ($error) '
        '— читаемые записи открыты в памяти');
    return CacheBoxOpenResult(
      await _memoryBox<T>(store, name, readable.records),
      droppedRecords: readable.dropped,
      repaired: true,
      inMemory: true,
    );
  }
}

/// Записывает отметку полной синхронизации. `false` — не записалась: тогда
/// файл бокса менять нельзя.
Future<bool> _mark(Future<void> Function()? beforeRepair, String name) async {
  try {
    await beforeRepair?.call();
    return true;
  } catch (error) {
    debugPrint('[Hive] бокс "$name": отметка полной синхронизации не '
        'записалась ($error)');
    return false;
  }
}

/// Бокс [name] в памяти с записями [records] — на эту сессию, без файла.
Future<Box<T>> _memoryBox<T>(
  HiveInterface store,
  String name,
  Map<dynamic, T> records,
) async {
  await _closeIfOpen<T>(store, name);
  final memory = await store.openBox<T>(name, bytes: Uint8List(0));
  await memory.putAll(records);
  return memory;
}

class _ReadableRecords<T> {
  _ReadableRecords(this.records, this.dropped, this.firstError);

  final Map<dynamic, T> records;
  final int dropped;
  final String? firstError;
}

/// Читает записи бокса [name] по одной через ленивое открытие. Нечитаемые
/// пропускает. Бокс после чтения закрыт. [allowTruncate] — можно ли Hive
/// отрезать повреждённый хвост файла (только после записанной отметки).
Future<_ReadableRecords<T>> _readReadableRecords<T>(
  HiveInterface store,
  String name,
  String? path, {
  required bool allowTruncate,
}) async {
  final lazy = await _openLazyAfterFailure<T>(
    store,
    name,
    path,
    crashRecovery: allowTruncate,
  );
  try {
    final records = <dynamic, T>{};
    var dropped = 0;
    String? firstError;
    for (final key in lazy.keys.toList()) {
      try {
        final value = await lazy.get(key);
        if (value != null) records[key] = value;
      } catch (error) {
        dropped++;
        firstError ??= '$key: $error';
      }
    }
    return _ReadableRecords(records, dropped, firstError);
  } finally {
    await lazy.close();
  }
}

/// Пересобирает бокс [name] из [records]: временный бокс → удалить исходный →
/// наполнить исходный → удалить временный. До удаления исходного любой сбой
/// оставляет его как был.
Future<void> _rewrite<T>(
  HiveInterface store,
  String name,
  String restoreName,
  String? path,
  Map<dynamic, T> records,
) async {
  final restore = await store.openBox<T>(restoreName, path: path);
  try {
    await restore.clear();
    await restore.putAll(records);
  } finally {
    await restore.close();
  }
  // Временный записан целиком — только теперь исходный можно удалять.
  final done =
      await store.openBox<String>(_restoreDoneNameOf(name), path: path);
  await done.put('done', '1');
  await done.close();
  await _finishRestore<T>(store, name, restoreName, path);
}

/// Наполняет бокс [name] из временного [restoreName] (записанного целиком)
/// и удаляет временный вместе с отметкой о его готовности.
///
/// Копию проверяем **до** удаления основного (ревью 01.12.2026): её нет или
/// она не читается без обрезки — исключение, основной файл не тронут.
/// Иначе пропавшая или повреждённая копия стёрла бы целый основной бокс.
Future<void> _finishRestore<T>(
  HiveInterface store,
  String name,
  String restoreName,
  String? path,
) async {
  final records = await _readRestoreCopy<T>(store, restoreName, path);
  await _closeIfOpen<T>(store, name);
  await store.deleteBoxFromDisk(name, path: path);
  final target = await store.openBox<T>(name, path: path);
  try {
    await target.putAll(records);
  } finally {
    await target.close();
  }
  await store.deleteBoxFromDisk(_restoreDoneNameOf(name), path: path);
  await store.deleteBoxFromDisk(restoreName, path: path);
}

/// Записи временной копии [restoreName]: файл должен быть на месте и
/// читаться целиком без обрезки хвоста (`crashRecovery: false`). Иначе —
/// исключение, и копия за готовую не принимается.
Future<Map<dynamic, T>> _readRestoreCopy<T>(
  HiveInterface store,
  String restoreName,
  String? path,
) async {
  if (!await store.boxExists(restoreName, path: path)) {
    throw StateError('временной копии "$restoreName" нет');
  }
  final restore =
      await store.openBox<T>(restoreName, path: path, crashRecovery: false);
  try {
    return Map<dynamic, T>.from(restore.toMap());
  } finally {
    await restore.close();
  }
}

Future<void> _closeIfOpen<T>(HiveInterface store, String name) async {
  if (!store.isBoxOpen(name)) return;
  try {
    await store.lazyBox<T>(name).close();
  } catch (_) {
    try {
      await store.box<T>(name).close();
    } catch (_) {
      // Уже закрыт — делать нечего.
    }
  }
}

/// Открывает бокс ленивым сразу после неудачного обычного открытия.
///
/// Hive закрывает упавший бокс без ожидания (`unawaited(close())`), и файл
/// блокировки может ещё держаться — тогда пробуем ещё раз чуть позже.
/// [crashRecovery] — Hive отрежет повреждённый хвост файла: разобрать его
/// нельзя. Только когда отметка полной синхронизации уже записана; без неё —
/// `false`, и на повреждённом файле открытие упадёт, не тронув его.
Future<LazyBox<T>> _openLazyAfterFailure<T>(
  HiveInterface store,
  String name,
  String? path, {
  required bool crashRecovery,
}) async {
  const attempts = 5;
  for (var attempt = 1;; attempt++) {
    try {
      return await store.openLazyBox<T>(
        name,
        path: path,
        crashRecovery: crashRecovery,
        compactionStrategy: (entries, deletedEntries) => false,
      );
    } catch (_) {
      if (attempt >= attempts) rethrow;
      await Future<void>.delayed(Duration(milliseconds: 50 * attempt));
    }
  }
}

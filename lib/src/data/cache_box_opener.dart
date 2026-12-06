import 'dart:io';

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
    this.truncatedLoss = false,
    this.backupPath,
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

  /// При ленивом чтении Hive обрезал файл не на недописанной последней
  /// записи, а на повреждённом кадре в середине файла (или повреждённой
  /// длине кадра) — часть сохранённых записей после него потеряна.
  final bool truncatedLoss;

  /// Путь к резервной копии повреждённого файла `.hive.bak`, сохранённой до
  /// перезаписи или пересоздания глобального бокса (для разбора и спасения
  /// неотправленных записей). `null`, если файл не чинили или копия не нужна.
  final String? backupPath;

  /// В боксе может не хватать записей, которые были на диске: следующая
  /// синхронизация должна быть полной, а не «что изменилось с тех пор»
  /// (`DataProvider.resyncRecoveredCacheBoxes`).
  bool get lostRecords =>
      droppedRecords > 0 || recreated || repaired || truncatedLoss;

  /// Подтверждённая потеря данных при восстановлении бокса (часть записей
  /// отброшена, файл обрезан не на недописанном хвосте или бокс пересоздан
  /// пустым). Обычная обрезка недописанного последнего кадра после убитого
  /// процесса (`repaired == true`, `droppedRecords == 0`, `truncatedLoss == false`)
  /// сюда не входит, чтобы не вызывать ложную тревогу у обходчика.
  bool get hasConfirmedLoss => droppedRecords > 0 || recreated || truncatedLoss;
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
    await _rewrite<T>(
      store,
      name,
      restoreName,
      path,
      readable.records,
      droppedRecords: readable.dropped,
    );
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
/// не давая повреждённому файлу молча потерять неотправленные данные.
///
/// 1. Открывает бокс с `crashRecovery: false`, чтобы Hive не обрезал тихо
///    повреждённый хвост очереди без бэкапа и предупреждения.
/// 2. Если файл не читается — **до любой правки или удаления** сохраняет
///    резервную копию `<name>.corrupt_<ts>.hive.bak` в [backupDir] (или [path]).
///    Для очередей ([allowInMemory] == `false`), если исходный файл существует,
///    но бэкап сохранить не удалось (например, нет места на диске), файл не
///    трогается и бросается ошибка запуска.
/// 3. Спасает все читаемые записи поштучно и переписывает бокс на диск.
/// 4. Если переписать не удалось, при [allowInMemory] == `false` не переходит
///    в режим тихой работы в памяти (где смена потерялась бы при перезапуске),
///    а бросает ошибку запуска.
Future<CacheBoxOpenResult<T>> openGlobalBox<T>(
  String name, {
  HiveInterface? hive,
  String? path,
  String? backupDir,
  bool allowInMemory = true,
  Future<void> Function(String? backupPath)? onBeforeRecovery,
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
      final meta = await _readRestoreDoneMeta(store, doneName, path);
      await _finishRestore<T>(store, name, restoreName, path);
      debugPrint('[Hive] глобальный бокс "$name": пересборка прошлого запуска '
          'завершена');
      return CacheBoxOpenResult(
        await store.openBox<T>(name, path: path, crashRecovery: false),
        droppedRecords: meta.dropped,
        repaired: true,
        truncatedLoss: meta.truncated,
        backupPath: meta.backupPath,
      );
    } catch (error) {
      debugPrint('[Hive] глобальный бокс "$name": не удалось завершить '
          'пересборку ($error)');
      if (!allowInMemory) {
        throw StateError(
          'Не удалось завершить восстановление хранилища "$name". '
          'Проверьте свободное место на устройстве и повторите запуск.',
        );
      }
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
    final box = await store.openBox<T>(name, path: path, crashRecovery: false);
    return CacheBoxOpenResult(box);
  } catch (error) {
    debugPrint('[Hive] глобальный бокс "$name" не читается ($error) — '
        'сохраняем резервную копию и пытаемся спасти читаемые записи');
  }

  // Сохраняем копию исходного файла до любых операций обрезки, перезаписи
  // или удаления и фиксируем исходный размер, чтобы отличить обычный обрыв
  // недописанного хвоста от повреждения байта в середине файла.
  final effectiveDir = path ?? backupDir;
  final sourceFile = _hiveBoxFile(effectiveDir, name);
  final beforeSize =
      sourceFile != null && sourceFile.existsSync() ? sourceFile.lengthSync() : null;
  final backup = _backupCorruptHiveFile(
    name: name,
    dir: effectiveDir,
    requireSuccess: !allowInMemory,
  );

  // До обрезки, пересоздания или перезаписи бокса уведомляем вызывающего
  // (например, чтобы поставить вложения ремонтов в карантин A2 и/или
  // сохранить журнал события восстановления A3 до модификации файла).
  if (onBeforeRecovery != null) {
    await onBeforeRecovery(backup);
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
        '($error) — пересоздаём пустым (бэкап: $backup)');
    await _closeIfOpen<T>(store, name);
    await store.deleteBoxFromDisk(name, path: path);
    return CacheBoxOpenResult(
      await store.openBox<T>(name, path: path, crashRecovery: false),
      recreated: true,
      backupPath: backup,
    );
  }

  final afterSize =
      sourceFile != null && sourceFile.existsSync() ? sourceFile.lengthSync() : null;
  final wasTruncated =
      beforeSize != null && afterSize != null && beforeSize > afterSize;
  final truncatedLoss = _hasMidFileTruncationLoss(
    backupPath: backup,
    beforeSize: beforeSize,
    afterSize: afterSize,
  );

  debugPrint('[Hive] глобальный бокс "$name": отброшено нечитаемых записей — '
      '${readable.dropped}, сохранено — ${readable.records.length}'
      '${truncatedLoss ? ', обрезан повреждённый участок в файле' : ''}'
      '${readable.firstError == null ? '' : ', первая — ${readable.firstError}'}');

  try {
    await _rewrite<T>(
      store,
      name,
      restoreName,
      path,
      readable.records,
      droppedRecords: readable.dropped,
      truncatedLoss: truncatedLoss,
      backupPath: backup,
    );
    final reopened =
        await store.openBox<T>(name, path: path, crashRecovery: false);
    // При любой обрезке файла или отброшенных записях резервную копию НЕ
    // удаляем — ротация уже ограничивает место двумя копиями на бокс. От
    // классификатора (`truncatedLoss`) зависит только показ тревоги обходчику,
    // а исходные байты в `.hive.bak` сохраняются на диске в любом случае.
    final keepBackup = readable.dropped > 0 || wasTruncated;
    String? keptBackup = backup;
    if (!keepBackup) {
      _deleteFileQuietly(backup);
      keptBackup = null;
    } else {
      _pruneCorruptBackups(effectiveDir, name, maxKeep: _maxCorruptBackups);
    }
    return CacheBoxOpenResult(
      reopened,
      droppedRecords: readable.dropped,
      repaired: true,
      truncatedLoss: truncatedLoss,
      backupPath: keptBackup,
    );
  } catch (error) {
    if (!allowInMemory) {
      throw StateError(
        'Не удалось сохранить восстановленное хранилище "$name" на диск '
        '(исходная копия сохранена). Проверьте свободное место и повторите '
        'запуск: $error',
      );
    }
    debugPrint('[Hive] глобальный бокс "$name": переписать не удалось ($error) '
        '— читаемые записи открыты в памяти');
    return CacheBoxOpenResult(
      await _memoryBox<T>(store, name, readable.records),
      droppedRecords: readable.dropped,
      repaired: true,
      inMemory: true,
      truncatedLoss: truncatedLoss,
      backupPath: backup,
    );
  }
}

/// Максимум сохранённых резервных копий повреждённого файла на один бокс.
const int _maxCorruptBackups = 2;

/// Верхняя граница правдоподобного размера одного кадра Hive (32 МБ):
/// защищает от случая, когда побитый старший бит в поле длины превращает
/// повреждённый кадр в середине файла в «недописанный» кадр на гигабайты.
const int _maxPlausibleFrameBytes = 32 * 1024 * 1024;

File? _hiveBoxFile(String? dir, String name) {
  if (kIsWeb || dir == null || dir.isEmpty) return null;
  final sep = Platform.pathSeparator;
  final cleanDir = dir.endsWith(sep) ? dir.substring(0, dir.length - 1) : dir;
  return File('$cleanDir$sep${name.toLowerCase()}.hive');
}

/// Определяет, потерял ли Hive сохранённые записи при обрезке файла во время
/// `openLazyBox(..., crashRecovery: true)`.
///
/// Формат кадра Hive (`BinaryReaderImpl.readFrame`): первые 4 байта — полная
/// длина кадра `frameLength` (little-endian uint32, включая длину и 4-байтный
/// CRC, минимум 8 байт).
/// - Обычный обрыв недописанной последней записи: либо обрезано < 4 байт, либо
///   `frameLength > truncatedBytes` и размер кадра в разумных пределах
///   (`8 <= frameLength <= _maxPlausibleFrameBytes`,
///   `truncatedBytes <= _maxPlausibleFrameBytes`).
/// - Повреждение байта в середине файла: кадр помещался целиком
///   (`frameLength <= truncatedBytes`), но не прошёл CRC, либо побито само
///   поле длины (`frameLength < 8` или `> _maxPlausibleFrameBytes`). Это
///   подтверждённая потеря данных.
bool _hasMidFileTruncationLoss({
  required String? backupPath,
  required int? beforeSize,
  required int? afterSize,
}) {
  if (kIsWeb || beforeSize == null || afterSize == null) return false;
  final truncatedBytes = beforeSize - afterSize;
  if (truncatedBytes <= 0) return false;
  if (truncatedBytes < 4) return false;
  if (backupPath == null || backupPath.isEmpty) return true;
  RandomAccessFile? raf;
  try {
    final file = File(backupPath);
    if (!file.existsSync()) return true;
    raf = file.openSync(mode: FileMode.read);
    raf.setPositionSync(afterSize);
    // Читаем 4 байта длины кадра и (если хватает байт) 5-й байт — тип ключа
    // (`FrameKeyType.uintT == 0` или `FrameKeyType.utf8StringT == 1`).
    final toRead = truncatedBytes >= 5 ? 5 : 4;
    final header = raf.readSync(toRead);
    if (header.length < 4) return false;
    final frameLength =
        ByteData.sublistView(header, 0, 4).getUint32(0, Endian.little);
    // Хвост из одних нулей (`0x00`) — типичный след внезапного отключения
    // питания на ext4/f2fs: все ранее записанные кадры целы, тревога не нужна
    // (резервная копия при этом всё равно сохраняется).
    if (frameLength == 0 &&
        truncatedBytes <= _maxPlausibleFrameBytes &&
        _isAllZeroRegion(raf, afterSize, truncatedBytes)) {
      return false;
    }
    final validKeyType =
        header.length < 5 || header[4] == 0 || header[4] == 1;
    final isIncompleteTail = frameLength >= 8 &&
        frameLength > truncatedBytes &&
        frameLength <= _maxPlausibleFrameBytes &&
        truncatedBytes <= _maxPlausibleFrameBytes &&
        validKeyType;
    return !isIncompleteTail;
  } catch (_) {
    // Не смогли прочитать заголовок в точке обрезки — перестраховываемся.
    return true;
  } finally {
    try {
      raf?.closeSync();
    } catch (_) {}
  }
}

/// Проверяет чанками, что все [length] байт файла начиная с [offset] — нули.
bool _isAllZeroRegion(RandomAccessFile raf, int offset, int length) {
  raf.setPositionSync(offset);
  var remaining = length;
  const chunkSize = 64 * 1024;
  while (remaining > 0) {
    final toRead = remaining < chunkSize ? remaining : chunkSize;
    final chunk = raf.readSync(toRead);
    if (chunk.isEmpty) return false;
    for (var i = 0; i < chunk.length; i++) {
      if (chunk[i] != 0) return false;
    }
    remaining -= chunk.length;
  }
  return true;
}

/// Копирует повреждённый `<name>.hive` в `<name>.corrupt_<ts>.hive.bak` до
/// любой обрезки, перезаписи или удаления. Перед копированием чистит старые
/// копии сверх лимита, а при сбое удаляет недописанный файл.
String? _backupCorruptHiveFile({
  required String name,
  required String? dir,
  required bool requireSuccess,
}) {
  if (kIsWeb || dir == null || dir.isEmpty) return null;
  final sep = Platform.pathSeparator;
  final cleanDir = dir.endsWith(sep) ? dir.substring(0, dir.length - 1) : dir;
  final source = File('$cleanDir$sep${name.toLowerCase()}.hive');
  if (!source.existsSync()) return null;
  // Освобождаем место заранее: оставляем не больше (_maxCorruptBackups - 1)
  // старых копий, чтобы после создания новой их было не больше лимита.
  _pruneCorruptBackups(cleanDir, name, maxKeep: _maxCorruptBackups - 1);
  final ts = DateTime.now().microsecondsSinceEpoch;
  final targetPath = '$cleanDir$sep${name.toLowerCase()}.corrupt_$ts.hive.bak';
  try {
    source.copySync(targetPath);
    debugPrint('[Hive] сохранена резервная копия "$name": $targetPath');
    return targetPath;
  } catch (error) {
    // Удаляем недописанную копию, чтобы она не съедала остаток места на диске.
    _deleteFileQuietly(targetPath);
    debugPrint('[Hive] не удалось сохранить резервную копию "$name": $error');
    if (requireSuccess) {
      throw StateError(
        'Повреждено локальное хранилище "$name", но не удалось сохранить '
        'резервную копию исходного файла. Освободите место на устройстве '
        'и повторите запуск.',
      );
    }
    return null;
  }
}

void _deleteFileQuietly(String? filePath) {
  if (kIsWeb || filePath == null || filePath.isEmpty) return;
  try {
    final file = File(filePath);
    if (file.existsSync()) file.deleteSync();
  } catch (_) {
    // Ошибка уборки временного файла не должна ломать основной поток.
  }
}

/// Оставляет не больше [maxKeep] самых новых `.corrupt_*.hive.bak` для [name].
void _pruneCorruptBackups(String? dir, String name, {required int maxKeep}) {
  if (kIsWeb || dir == null || dir.isEmpty) return;
  try {
    final directory = Directory(dir);
    if (!directory.existsSync()) return;
    final prefix = '${name.toLowerCase()}.corrupt_';
    const suffix = '.hive.bak';
    final sep = Platform.pathSeparator;
    final backups = directory
        .listSync()
        .whereType<File>()
        .where((file) {
          final base = file.path.split(sep).last.toLowerCase();
          return base.startsWith(prefix) && base.endsWith(suffix);
        })
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    final excess = backups.length - maxKeep;
    for (var i = 0; i < excess; i++) {
      _deleteFileQuietly(backups[i].path);
    }
  } catch (_) {
    // Игнорируем сбой перечисления каталога.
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

Future<({int dropped, bool truncated, String? backupPath})> _readRestoreDoneMeta(
  HiveInterface store,
  String doneName,
  String? path,
) async {
  try {
    final done = await store.openBox<String>(doneName, path: path);
    try {
      final dropped = int.tryParse(done.get('dropped') ?? '') ?? 0;
      final truncated = done.get('truncated') == '1';
      final backupPath = done.get('backup_path');
      return (
        dropped: dropped,
        truncated: truncated,
        backupPath:
            (backupPath == null || backupPath.isEmpty) ? null : backupPath,
      );
    } finally {
      await done.close();
    }
  } catch (_) {
    return (dropped: 0, truncated: false, backupPath: null);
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
  Map<dynamic, T> records, {
  int droppedRecords = 0,
  bool truncatedLoss = false,
  String? backupPath,
}) async {
  final restore = await store.openBox<T>(restoreName, path: path);
  try {
    await restore.clear();
    await restore.putAll(records);
  } finally {
    await restore.close();
  }
  // Временный записан целиком — только теперь исходный можно удалять.
  // Сохраняем итоги восстановления в маркер готовности, чтобы при гибели
  // процесса между этой точкой и возвратом из openGlobalBox следующий запуск
  // знал точное число утраченных записей и путь бэкапа (A3).
  final done =
      await store.openBox<String>(_restoreDoneNameOf(name), path: path);
  await done.put('done', '1');
  await done.put('dropped', '$droppedRecords');
  await done.put('truncated', truncatedLoss ? '1' : '0');
  if (backupPath != null && backupPath.isNotEmpty) {
    await done.put('backup_path', backupPath);
  }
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

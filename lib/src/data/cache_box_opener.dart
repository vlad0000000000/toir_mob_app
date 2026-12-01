import 'package:flutter/foundation.dart';
import 'package:hive_ce/hive.dart';

/// Чем закончилось открытие бокса-справочника ([openCacheBox]).
class CacheBoxOpenResult<T> {
  const CacheBoxOpenResult(
    this.box, {
    this.droppedRecords = 0,
    this.recreated = false,
  });

  final Box<T> box;

  /// Сколько нечитаемых записей выброшено. Остальные сохранены.
  final int droppedRecords;

  /// Спасти записи не удалось — бокс пересоздан пустым.
  final bool recreated;

  /// В боксе не хватает записей, которые были на диске: следующая
  /// синхронизация должна быть полной, а не «что изменилось с тех пор»
  /// (`DataProvider.resyncRecoveredCacheBoxes`).
  bool get lostRecords => droppedRecords > 0 || recreated;
}

/// Открывает бокс-справочник, а если он не читается — спасает читаемые
/// записи.
///
/// `Hive.openBox` разбирает **все** записи сразу, и одна нечитаемая роняет
/// открытие целиком. Раньше в этом случае бокс стирался полностью: со связью
/// это незаметно (синхронизация наливала заново), а без связи обходчик
/// оставался, например, без справочника оборудования — и сканер молчал на
/// любой QR (прод, 30.11.2026).
///
/// Теперь при сбое бокс открывается ленивым (`openLazyBox`): при открытии он
/// читает только ключи, а не значения. Каждая запись читается отдельно —
/// у Hive у каждой записи своя длина и контрольная сумма, так что сбой одной
/// не мешает прочитать остальные. Нечитаемые удаляются, файл сжимается
/// (`compact` копирует байты живых записей, не разбирая их), и бокс
/// открывается заново обычным. Пересоздание пустым осталось только на случай,
/// когда не удалось и это.
///
/// Годится **только** для боксов, содержимое которых целиком приходит с
/// сервера: потерянное вернёт следующая синхронизация. Очереди отправки и
/// данные входа открываются обычным `Hive.openBox` — молча выбросить
/// неотправленное нельзя, такой сбой обязан быть заметным.
Future<CacheBoxOpenResult<T>> openCacheBox<T>(
  String name, {
  HiveInterface? hive,
  String? path,
}) async {
  final store = hive ?? Hive;
  try {
    return CacheBoxOpenResult(await store.openBox<T>(name, path: path));
  } catch (error) {
    // Текст «не читается» ищут в logcat при разборе офлайн-сбоев — не менять.
    debugPrint('[Hive] бокс "$name" не читается ($error) — '
        'сохраняем читаемые записи');
  }

  try {
    final dropped = await _dropUnreadableRecords<T>(store, name, path);
    final box = await store.openBox<T>(name, path: path);
    debugPrint('[Hive] бокс "$name": отброшено нечитаемых записей — '
        '$dropped, сохранено — ${box.length}');
    return CacheBoxOpenResult(box, droppedRecords: dropped);
  } catch (error) {
    debugPrint('[Hive] бокс "$name" спасти не удалось ($error) — '
        'пересоздаём');
  }

  if (store.isBoxOpen(name)) {
    try {
      await store.lazyBox<T>(name).close();
    } catch (_) {
      // Закрыть не вышло — удаление ниже всё равно попробует.
    }
  }
  await store.deleteBoxFromDisk(name, path: path);
  return CacheBoxOpenResult(await store.openBox<T>(name, path: path),
      recreated: true);
}

/// Удаляет из бокса [name] записи, которые не читаются, и сжимает файл.
/// Возвращает число удалённых.
Future<int> _dropUnreadableRecords<T>(
  HiveInterface store,
  String name,
  String? path,
) async {
  final lazy = await _openLazyAfterFailure<T>(store, name, path);
  try {
    final unreadable = <dynamic>[];
    String? firstError;
    for (final key in lazy.keys.toList()) {
      try {
        await lazy.get(key);
      } catch (error) {
        unreadable.add(key);
        firstError ??= '$key: $error';
      }
    }
    if (unreadable.isNotEmpty) {
      debugPrint('[Hive] бокс "$name": нечитаемых записей — '
          '${unreadable.length}, первая — $firstError');
      await lazy.deleteAll(unreadable);
    }
    // Сжимаем всегда: в обычном открытии Hive снова разбирал бы и удалённые
    // записи — они остаются в файле до сжатия, и сбой повторился бы.
    await lazy.compact();
    return unreadable.length;
  } finally {
    await lazy.close();
  }
}

/// Открывает бокс ленивым сразу после неудачного обычного открытия.
///
/// Hive закрывает упавший бокс без ожидания (`unawaited(close())`), и файл
/// блокировки может ещё держаться — тогда пробуем ещё раз чуть позже.
Future<LazyBox<T>> _openLazyAfterFailure<T>(
  HiveInterface store,
  String name,
  String? path,
) async {
  const attempts = 5;
  for (var attempt = 1;; attempt++) {
    try {
      // Без автоматического сжатия: сжимаем сами и ровно один раз, после
      // удаления нечитаемых записей.
      return await store.openLazyBox<T>(
        name,
        path: path,
        compactionStrategy: (entries, deletedEntries) => false,
      );
    } catch (_) {
      if (attempt >= attempts) rethrow;
      await Future<void>.delayed(Duration(milliseconds: 50 * attempt));
    }
  }
}

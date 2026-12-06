import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'repair_photo_quarantine.dart';

/// Исход чтения локального файла фотографии перед отправкой в очереди.
enum PhotoReadStatus {
  /// Файл успешно прочитан.
  ok,

  /// Файла на диске нет (удалён системой или переустановкой) — путь можно
  /// вычеркнуть из очереди.
  missing,

  /// Временная ошибка чтения (файл занят, сбой доступа/диска) — путь НЕ
  /// вычёркиваем, повторим на следующем проходе.
  ioError,
}

/// Результат чтения файла фотографии для очереди отправки.
class PhotoReadResult {
  final PhotoReadStatus status;
  final Uint8List? bytes;
  final Object? error;

  const PhotoReadResult._(this.status, {this.bytes, this.error});

  const PhotoReadResult.ok(Uint8List bytes)
      : this._(PhotoReadStatus.ok, bytes: bytes);

  const PhotoReadResult.missing() : this._(PhotoReadStatus.missing);

  const PhotoReadResult.ioError(Object error)
      : this._(PhotoReadStatus.ioError, error: error);
}

/// Файлы снимков ремонта, снятых без связи.
///
/// В Hive кладём только путь, а сам снимок лежит отдельным файлом: base64
/// одной фотографии — это сотни килобайт, и десяток таких в боксе раздул бы
/// его до неприличия, а Hive переписывает бокс целиком.
///
/// Каталог общий и плоский. Раскладывать по подкаталогам «на черновик» смысла
/// нет: файл всегда упоминается ровно одной записью очереди, а поиск
/// осиротевших проще, когда файлы в одном месте.
class RepairPhotoFiles {
  RepairPhotoFiles._();

  static const String _dirName = 'repair_photos';

  /// Расширение фиксированное: `image_picker` отдаёт JPEG, и сервер принимает
  /// снимки как `image/jpeg` (см. `uploadRepairPhotos`).
  static const String _extension = '.jpg';

  static Directory? _cachedDir;

  /// Подмена каталога снимков для тестов с настоящими временными файлами.
  @visibleForTesting
  static Directory? dirOverrideForTest;

  static Future<Directory> resolveDirectory() async {
    final override = dirOverrideForTest;
    if (override != null) {
      if (!await override.exists()) {
        await override.create(recursive: true);
      }
      return override;
    }
    final cached = _cachedDir;
    if (cached != null) return cached;
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory('${docs.path}/$_dirName');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    _cachedDir = dir;
    return dir;
  }

  static Future<Directory> _dir() => resolveDirectory();

  /// Сохраняет снимок и возвращает абсолютный путь к файлу.
  ///
  /// Имя — время в миллисекундах плюс счётчик: два снимка подряд в одну
  /// миллисекунду маловероятны, но счётчик снимает вопрос совсем.
  static int _counter = 0;

  static Future<String> save(Uint8List bytes) async {
    final dir = await _dir();
    final name = '${DateTime.now().millisecondsSinceEpoch}_${_counter++}'
        '$_extension';
    final file = File('${dir.path}/$name');
    await file.writeAsBytes(bytes, flush: true);
    return file.path;
  }

  /// `Idempotency-Key` для отправки снимка на сервер.
  ///
  /// Считается от **содержимого** кадра, а не от пути к файлу или от времени.
  /// Это важно: снимок сначала пробуют отправить прямо из карточки, и если
  /// ответ потерялся (таймаут — ошибка «повторяемая»), тот же кадр ложится в
  /// очередь уже под новым именем файла. Ключ от содержимого у обеих попыток
  /// один, поэтому сервер вернёт уже сохранённый снимок вместо второго.
  ///
  /// Ремонт входит в ключ, чтобы один и тот же кадр можно было приложить к
  /// разным ремонтам.
  static String idempotencyKey(String repairUuid, List<int> bytes) =>
      'photo-$repairUuid-${md5.convert(bytes)}';

  /// Разделитель пути — принимаем оба, чтобы не зависеть от платформы.
  static final RegExp _pathSeparator = RegExp(r'[\\/]');

  static String _basename(String path) =>
      path.split(_pathSeparator).where((part) => part.isNotEmpty).last;

  /// Приводит сохранённый путь к тому, что есть на диске **сейчас**.
  ///
  /// В очереди лежит абсолютный путь — так проще всего показать снимок в
  /// карточке (`Image.file`). Но каталог приложения не вечен: на iOS при
  /// переустановке меняется идентификатор контейнера, и старый абсолютный
  /// путь перестаёт существовать, хотя сам файл на месте. Поэтому если по
  /// пути ничего нет, пробуем то же имя в текущем каталоге снимков.
  static Future<File?> _resolve(String path) async {
    final direct = File(path);
    if (await direct.exists()) return direct;
    final dir = await _dir();
    final fallback = File('${dir.path}/${_basename(path)}');
    return await fallback.exists() ? fallback : null;
  }

  /// Читает снимок для отправки в очереди, отличая отсутствие файла от
  /// временной ошибки ввода-вывода.
  ///
  /// В тестах можно подменить через [readOverrideForTest].
  @visibleForTesting
  static Future<PhotoReadResult> Function(String path)? readOverrideForTest;

  static Future<PhotoReadResult> readForUpload(String path) async {
    final override = readOverrideForTest;
    if (override != null) return override(path);
    try {
      final file = await _resolve(path);
      if (file == null) return const PhotoReadResult.missing();
      final bytes = await file.readAsBytes();
      return PhotoReadResult.ok(bytes);
    } on PathNotFoundException {
      return const PhotoReadResult.missing();
    } catch (e) {
      // Временная ошибка чтения (файл занят, сбой хранилища): НЕ считаем файл
      // пропавшим и не вычёркиваем путь из очереди.
      debugPrint('[Photos] временная ошибка чтения $path: $e');
      return PhotoReadResult.ioError(e);
    }
  }

  static Future<Uint8List?> read(String path) async {
    final result = await readForUpload(path);
    return result.bytes;
  }

  static Future<void> delete(String path) async {
    try {
      final file = await _resolve(path);
      if (file != null) await file.delete();
    } catch (e) {
      debugPrint('[Photos] не удалось удалить $path: $e');
    }
  }

  static Future<void> deleteAll(Iterable<String> paths) async {
    for (final path in paths) {
      await delete(path);
    }
  }

  /// Удаляет файлы, на которые больше никто не ссылается.
  ///
  /// Такие остаются после сбоя на середине отправки, после удаления черновика
  /// сторонним кодом и — главное — после переустановки базы: каталог с
  /// файлами переживает и очистку Hive, и обновление приложения. Без уборки
  /// они копились бы вечно (п. 4.1.5 отчёта).
  ///
  /// [referenced] — все пути, упомянутые в очередях **на момент вызова**.
  /// Вызывать только на старте, до того как обходчик успеет снять новый
  /// кадр: иначе гонка удалит только что сохранённый файл.
  ///
  /// При активном карантине восстановления Hive ([RepairPhotoQuarantine]) или
  /// наличии `.hive.bak*` для боксов ремонтов уборка удерживает существующие
  /// снимки и не удаляет вложения до завершения процедуры восстановления (A2).
  static Future<int> deleteOrphans(
    Set<String> referenced, {
    String? hiveDir,
  }) async {
    var removed = 0;
    try {
      final dir = await _dir();
      if (await RepairPhotoQuarantine.shouldHoldAllExisting(
        photosDir: dir,
        hiveDir: hiveDir,
      )) {
        debugPrint(
          '[Photos] уборка осиротевших отложена: активен карантин восстановления',
        );
        return 0;
      }
      // Сверяем по именам файлов, а не по полным путям: после переустановки
      // каталог мог переехать, и уцелевший снимок с «старым» путём в очереди
      // иначе выглядел бы осиротевшим и был бы удалён.
      final keep = <String>{
        ...referenced.map(_basename),
        ...await RepairPhotoQuarantine.protectedBasenames(
          photosDir: dir,
          hiveDir: hiveDir,
        ),
      };
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File) continue;
        final name = _basename(entity.path);
        if (name.startsWith('.')) continue;
        if (keep.contains(name)) continue;
        await entity.delete();
        removed++;
      }
    } catch (e) {
      debugPrint('[Photos] уборка осиротевших не удалась: $e');
    }
    return removed;
  }
}

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import 'repair_photo_files.dart';

/// Метаданные проверенной резервной копии одного снимка в карантине.
class QuarantinedPhotoCopy {
  final String basename;
  final String copyName;
  final String sha256Hex;
  final int byteLength;

  const QuarantinedPhotoCopy({
    required this.basename,
    required this.copyName,
    required this.sha256Hex,
    required this.byteLength,
  });

  Map<String, dynamic> toJson() => {
        'basename': basename,
        'copy_name': copyName,
        'sha256': sha256Hex,
        'bytes': byteLength,
      };

  static QuarantinedPhotoCopy? fromJson(Object? raw) {
    if (raw is! Map<String, dynamic>) return null;
    final basename = (raw['basename'] as String? ?? '').trim();
    final copyName = (raw['copy_name'] as String? ?? '').trim();
    final sha256Hex = (raw['sha256'] as String? ?? '').trim();
    final byteLength = raw['bytes'];
    if (basename.isEmpty ||
        copyName.isEmpty ||
        sha256Hex.isEmpty ||
        byteLength is! int ||
        byteLength < 0) {
      return null;
    }
    return QuarantinedPhotoCopy(
      basename: basename,
      copyName: copyName,
      sha256Hex: sha256Hex,
      byteLength: byteLength,
    );
  }
}

/// Запись карантина вложений для одного повреждённого бокса ремонтов.
class RepairPhotoQuarantineEntry {
  final String boxName;
  final String? backupPath;
  final DateTime createdAt;
  final String? accountScope;
  final String? serverUrl;
  final bool holdAllExisting;
  final Set<String> protectedBasenames;
  final Map<String, QuarantinedPhotoCopy> verifiedCopies;

  const RepairPhotoQuarantineEntry({
    required this.boxName,
    required this.backupPath,
    required this.createdAt,
    required this.accountScope,
    required this.serverUrl,
    required this.holdAllExisting,
    required this.protectedBasenames,
    required this.verifiedCopies,
  });

  Map<String, dynamic> toJson() => {
        'box_name': boxName,
        'backup_path': backupPath,
        'created_at': createdAt.toUtc().toIso8601String(),
        'account_scope': accountScope,
        'server_url': serverUrl,
        'hold_all_existing': holdAllExisting,
        'protected_basenames': protectedBasenames.toList()..sort(),
        'verified_copies': {
          for (final e in verifiedCopies.entries) e.key: e.value.toJson(),
        },
      };

  static RepairPhotoQuarantineEntry? decode(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final boxName = (decoded['box_name'] as String? ?? '').trim();
      if (boxName.isEmpty) return null;
      final createdRaw = decoded['created_at'] as String? ?? '';
      final createdAt = DateTime.tryParse(createdRaw) ?? DateTime.now().toUtc();
      final protectedRaw = decoded['protected_basenames'];
      final protected = <String>{};
      if (protectedRaw is List) {
        for (final item in protectedRaw) {
          if (item is String && item.trim().isNotEmpty) {
            protected.add(item.trim());
          }
        }
      }
      final copies = <String, QuarantinedPhotoCopy>{};
      final copiesRaw = decoded['verified_copies'];
      if (copiesRaw is Map) {
        for (final entry in copiesRaw.entries) {
          final parsed = QuarantinedPhotoCopy.fromJson(entry.value);
          if (parsed != null) copies[parsed.basename] = parsed;
        }
      }
      return RepairPhotoQuarantineEntry(
        boxName: boxName,
        backupPath: decoded['backup_path'] as String?,
        createdAt: createdAt,
        accountScope: decoded['account_scope'] as String?,
        serverUrl: decoded['server_url'] as String?,
        holdAllExisting: decoded['hold_all_existing'] == true,
        protectedBasenames: protected,
        verifiedCopies: copies,
      );
    } catch (_) {
      return null;
    }
  }
}

/// Карантин вложений ремонтов на время восстановления повреждённых боксов Hive.
///
/// Проблема A2: когда `openGlobalBox` отбрасывает повреждённый черновик ремонта
/// из `pending_repairs` / `pending_repair_updates`, путь к его снимку исчезает
/// из `DataProvider.referencedPhotoPaths`, хотя резервная копия `.hive.bak`
/// всё ещё ссылается на него. Если запустить `RepairPhotoFiles.deleteOrphans`,
/// файл снимка физически удаляется.
///
/// Карантин включается **до** любой перезаписи/обрезки бокса, сохраняет
/// защищённый набор имён и проверенные по SHA-256 копии снимков, переживает
/// повторные запуски и обрыв процесса между шагами, и не снимается простым
/// закрытием пользовательского предупреждения A3.
class RepairPhotoQuarantine {
  RepairPhotoQuarantine._();

  static const Set<String> repairQueueBoxNames = {
    'pending_repairs',
    'pending_repair_updates',
  };

  static const String _quarantineDirName = '.recovery_quarantine';
  static const String _filesDirName = 'files';

  static final RegExp _sep = RegExp(r'[\\/]');
  static final RegExp _jpgInBackup = RegExp(r'[A-Za-z0-9_.-]+\.jpg');

  static String _basename(String path) =>
      path.split(_sep).where((p) => p.isNotEmpty).last;

  static Directory _quarantineDir(Directory photosDir) =>
      Directory('${photosDir.path}${Platform.pathSeparator}$_quarantineDirName');

  static Directory _filesDir(Directory photosDir) => Directory(
        '${_quarantineDir(photosDir).path}${Platform.pathSeparator}$_filesDirName',
      );

  static File _manifestFile(Directory photosDir, String boxName) => File(
        '${_quarantineDir(photosDir).path}${Platform.pathSeparator}'
        '${boxName.toLowerCase()}.json',
      );

  static File _pendingMarkerFile(Directory photosDir, String boxName) => File(
        '${_quarantineDir(photosDir).path}${Platform.pathSeparator}'
        '${boxName.toLowerCase()}.pending',
      );

  static String _safeCopyName(String boxName, String basename) =>
      '${boxName.toLowerCase()}__$basename';

  static Future<Directory> _resolvePhotosDir(Directory? photosDir) async =>
      photosDir ?? await RepairPhotoFiles.resolveDirectory();

  /// Извлекает имена `.jpg`-файлов из сырых байт резервной копии `.hive.bak`.
  ///
  /// В Hive пути к фото ремонта лежат в строковых полях UTF-8/ASCII, поэтому
  /// поиск по сырым байтам находит ссылки даже тогда, когда сам кадр не
  /// читается `Hive.openBox`.
  static Set<String> extractPhotoBasenamesFromBackup(String? backupPath) {
    if (kIsWeb || backupPath == null || backupPath.isEmpty) return const {};
    final file = File(backupPath);
    if (!file.existsSync()) return const {};
    try {
      final bytes = file.readAsBytesSync();
      final latin = latin1.decode(bytes, allowInvalid: true);
      final found = <String>{};
      for (final match in _jpgInBackup.allMatches(latin)) {
        final name = match.group(0);
        if (name != null && name.length > 4) {
          found.add(name);
        }
      }
      return found;
    } catch (_) {
      return const {};
    }
  }

  /// Включает карантин для повреждённого бокса ремонтов **до** его обрезки,
  /// пересоздания или перезаписи.
  ///
  /// 1. Сразу ставит маркер `.pending` — если процесс оборвётся во время
  ///    копирования снимков, следующий запуск увидит незавершённый карантин
  ///    и не даст `deleteOrphans` ничего удалить.
  /// 2. Собирает имена файлов из `.hive.bak` И все существующие снимки в
  ///    `repair_photos/` (если ссылки из бокса получить нельзя, удерживаются
  ///    все потенциальные вложения).
  /// 3. Копирует каждый существующий защищаемый снимок через `.tmp` + rename
  ///    и проверяет совпадение длины и SHA-256.
  /// 4. Атомарно записывает манифест `<boxName>.json` и снимает `.pending`.
  ///
  /// [interruptAfterPendingForTest] и [interruptAfterCopyCountForTest] нужны
  /// только тестам для воспроизведения обрыва процесса между шагами.
  static Future<RepairPhotoQuarantineEntry?> activateForBox({
    required String boxName,
    String? backupPath,
    Directory? photosDir,
    String? accountScope,
    String? serverUrl,
    @visibleForTesting bool interruptAfterPendingForTest = false,
    @visibleForTesting int? interruptAfterCopyCountForTest,
  }) async {
    if (kIsWeb) return null;
    final normalizedBox = boxName.toLowerCase();
    if (!repairQueueBoxNames.contains(normalizedBox)) return null;

    final dir = await _resolvePhotosDir(photosDir);
    final qDir = _quarantineDir(dir);
    final fDir = _filesDir(dir);
    if (!await qDir.exists()) await qDir.create(recursive: true);
    if (!await fDir.exists()) await fDir.create(recursive: true);

    final pendingFile = _pendingMarkerFile(dir, normalizedBox);
    await pendingFile.writeAsString(
      jsonEncode({
        'box_name': normalizedBox,
        'backup_path': backupPath,
        'started_at': DateTime.now().toUtc().toIso8601String(),
        'account_scope': accountScope,
        'server_url': serverUrl,
      }),
      flush: true,
    );

    if (interruptAfterPendingForTest) {
      return null;
    }

    // Сохраняем уже существующие записи карантина для этого бокса (если
    // повреждение повторилось до снятия прежнего карантина).
    final existingEntry = await readEntry(normalizedBox, photosDir: dir);
    final protected = <String>{
      ...?existingEntry?.protectedBasenames,
      ...extractPhotoBasenamesFromBackup(backupPath),
    };
    final verifiedCopies = <String, QuarantinedPhotoCopy>{
      ...?existingEntry?.verifiedCopies,
    };

    // Все существующие файлы в каталоге снимков также удерживаются в карантине:
    // при полном разрушении бокса извлечь ссылки из битых байт может не выйти.
    final existingFiles = <File>[];
    if (await dir.exists()) {
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File) continue;
        final name = _basename(entity.path);
        if (name.startsWith('.')) continue;
        existingFiles.add(entity);
        protected.add(name);
      }
    }

    var copiedCount = 0;
    for (final file in existingFiles) {
      final name = _basename(file.path);
      final copyName = _safeCopyName(normalizedBox, name);
      final dst = File('${fDir.path}${Platform.pathSeparator}$copyName');
      final tmp = File('${dst.path}.tmp');
      try {
        final srcBytes = await file.readAsBytes();
        final expectedHash = sha256.convert(srcBytes).toString();
        await tmp.writeAsBytes(srcBytes, flush: true);
        if (await dst.exists()) await dst.delete();
        await tmp.rename(dst.path);
        final dstBytes = await dst.readAsBytes();
        if (dstBytes.length == srcBytes.length &&
            sha256.convert(dstBytes).toString() == expectedHash) {
          verifiedCopies[name] = QuarantinedPhotoCopy(
            basename: name,
            copyName: copyName,
            sha256Hex: expectedHash,
            byteLength: srcBytes.length,
          );
        }
      } catch (e) {
        debugPrint('[Photos] не удалось скопировать $name в карантин: $e');
        if (await tmp.exists()) {
          try {
            await tmp.delete();
          } catch (_) {}
        }
      }
      copiedCount++;
      if (interruptAfterCopyCountForTest != null &&
          copiedCount >= interruptAfterCopyCountForTest) {
        // Имитация гибели процесса посреди копирования: `.pending` остаётся!
        return null;
      }
    }

    final entry = RepairPhotoQuarantineEntry(
      boxName: normalizedBox,
      backupPath: backupPath ?? existingEntry?.backupPath,
      createdAt: DateTime.now().toUtc(),
      accountScope: accountScope ?? existingEntry?.accountScope,
      serverUrl: serverUrl ?? existingEntry?.serverUrl,
      holdAllExisting: true,
      protectedBasenames: protected,
      verifiedCopies: verifiedCopies,
    );

    final manifest = _manifestFile(dir, normalizedBox);
    final manifestTmp = File('${manifest.path}.tmp');
    await manifestTmp.writeAsString(jsonEncode(entry.toJson()), flush: true);
    if (await manifest.exists()) await manifest.delete();
    await manifestTmp.rename(manifest.path);

    if (await pendingFile.exists()) {
      await pendingFile.delete();
    }
    return entry;
  }

  static Future<RepairPhotoQuarantineEntry?> readEntry(
    String boxName, {
    Directory? photosDir,
  }) async {
    if (kIsWeb) return null;
    final dir = await _resolvePhotosDir(photosDir);
    final file = _manifestFile(dir, boxName);
    if (!await file.exists()) return null;
    try {
      return RepairPhotoQuarantineEntry.decode(await file.readAsString());
    } catch (_) {
      return null;
    }
  }

  /// Все активные записи карантина.
  static Future<List<RepairPhotoQuarantineEntry>> activeEntries({
    Directory? photosDir,
  }) async {
    if (kIsWeb) return const [];
    final dir = await _resolvePhotosDir(photosDir);
    final qDir = _quarantineDir(dir);
    if (!await qDir.exists()) return const [];
    final entries = <RepairPhotoQuarantineEntry>[];
    await for (final entity in qDir.list(followLinks: false)) {
      if (entity is! File) continue;
      if (!entity.path.endsWith('.json')) continue;
      try {
        final decoded =
            RepairPhotoQuarantineEntry.decode(await entity.readAsString());
        if (decoded != null) entries.add(decoded);
      } catch (_) {}
    }
    return entries;
  }

  static bool _isRepairBackupFileName(String fileName, {String? onlyBox}) {
    final lower = fileName.toLowerCase();
    final boxes = onlyBox == null ? repairQueueBoxNames : {onlyBox.toLowerCase()};
    for (final box in boxes) {
      if (lower.startsWith('$box.hive.bak') ||
          (lower.startsWith('$box.corrupt_') && lower.endsWith('.hive.bak'))) {
        return true;
      }
    }
    return false;
  }

  static List<File> _repairBackupFilesIn(String? hiveDir) {
    if (kIsWeb || hiveDir == null || hiveDir.isEmpty) return const [];
    final dir = Directory(hiveDir);
    if (!dir.existsSync()) return const [];
    final out = <File>[];
    try {
      for (final entity in dir.listSync(followLinks: false)) {
        if (entity is! File) continue;
        final name = _basename(entity.path);
        if (_isRepairBackupFileName(name)) {
          out.add(entity);
        }
      }
    } catch (_) {}
    return out;
  }

  static Future<bool> _hasPendingMarkers(Directory photosDir) async {
    final qDir = _quarantineDir(photosDir);
    if (!await qDir.exists()) return false;
    await for (final entity in qDir.list(followLinks: false)) {
      if (entity is File && entity.path.endsWith('.pending')) {
        return true;
      }
    }
    return false;
  }

  /// Нужно ли удерживать ВСЕ существующие снимки в `repair_photos/` от
  /// автоматической уборки `deleteOrphans`.
  ///
  /// Возвращает `true`, если:
  /// - есть активный маркер `.pending` (процесс был прерван посреди копирования);
  /// - есть активный манифест карантина с `holdAllExisting == true`;
  /// - в каталоге Hive лежит `.hive.bak*` от `pending_repairs` или
  ///   `pending_repair_updates` (даже если процесс погиб сразу после создания
  ///   `.hive.bak` и не успел создать манифест карантина).
  static Future<bool> shouldHoldAllExisting({
    Directory? photosDir,
    String? hiveDir,
  }) async {
    if (kIsWeb) return false;
    final dir = await _resolvePhotosDir(photosDir);
    if (await _hasPendingMarkers(dir)) return true;
    final entries = await activeEntries(photosDir: dir);
    if (entries.any((e) => e.holdAllExisting)) return true;
    final finalizedBoxes = {
      for (final e in entries)
        if (!e.holdAllExisting) e.boxName.toLowerCase(),
    };
    for (final bak in _repairBackupFilesIn(hiveDir)) {
      final name = _basename(bak.path);
      final covered = finalizedBoxes.any(
        (box) => _isRepairBackupFileName(name, onlyBox: box),
      );
      if (!covered) return true;
    }
    return false;
  }

  /// Завершает фазу глобального удержания (`holdAllExisting`) после штатного
  /// завершения `openGlobalBox` для бокса ремонтов (A2).
  ///
  /// Все снимки, существовавшие на момент инцидента, и ссылки из `.hive.bak`
  /// уже зафиксированы в `protectedBasenames` и скопированы с проверкой
  /// SHA-256. Переводим `holdAllExisting` в `false`, чтобы эти вложения
  /// оставались защищены от `deleteOrphans` (даже после закрытия A3), но
  /// будущие посторонние осиротевшие файлы продолжали штатно убираться.
  ///
  /// При ложной тревоге (`!hasConfirmedLoss`) и отсутствии `.hive.bak`
  /// манифест карантина полностью удаляется.
  static Future<void> finalizeAfterOpen({
    required String boxName,
    required bool hasConfirmedLoss,
    String? backupPath,
    Directory? photosDir,
  }) async {
    if (kIsWeb) return;
    final normalizedBox = boxName.toLowerCase();
    if (!repairQueueBoxNames.contains(normalizedBox)) return;
    final dir = await _resolvePhotosDir(photosDir);
    if (await _hasPendingMarkers(dir)) return;
    final entry = await readEntry(normalizedBox, photosDir: dir);
    if (entry == null) return;
    // Уже финализированный манифест прошлого инцидента на повторном здоровом
    // запуске не трогаем — его protectedBasenames и verifiedCopies должны
    // сохраниться до явного completeRecovery().
    if (!entry.holdAllExisting) return;

    final effectiveBackup = (backupPath != null && backupPath.isNotEmpty)
        ? backupPath
        : entry.backupPath;
    final hasBackup = effectiveBackup != null &&
        effectiveBackup.isNotEmpty &&
        File(effectiveBackup).existsSync();
    if (!hasConfirmedLoss && !hasBackup) {
      final manifest = _manifestFile(dir, normalizedBox);
      if (await manifest.exists()) await manifest.delete();
      return;
    }

    final updated = RepairPhotoQuarantineEntry(
      boxName: entry.boxName,
      backupPath: effectiveBackup,
      createdAt: entry.createdAt,
      accountScope: entry.accountScope,
      serverUrl: entry.serverUrl,
      holdAllExisting: false,
      protectedBasenames: {
        ...entry.protectedBasenames,
        ...extractPhotoBasenamesFromBackup(effectiveBackup),
      },
      verifiedCopies: entry.verifiedCopies,
    );
    final manifest = _manifestFile(dir, normalizedBox);
    final manifestTmp = File('${manifest.path}.tmp');
    await manifestTmp.writeAsString(jsonEncode(updated.toJson()), flush: true);
    if (await manifest.exists()) await manifest.delete();
    await manifestTmp.rename(manifest.path);
  }

  /// Имена файлов, защищённых активным карантином или `.hive.bak*`.
  static Future<Set<String>> protectedBasenames({
    Directory? photosDir,
    String? hiveDir,
  }) async {
    if (kIsWeb) return const {};
    final dir = await _resolvePhotosDir(photosDir);
    final result = <String>{};
    for (final entry in await activeEntries(photosDir: dir)) {
      result.addAll(entry.protectedBasenames);
    }
    for (final bak in _repairBackupFilesIn(hiveDir)) {
      result.addAll(extractPhotoBasenamesFromBackup(bak.path));
    }
    return result;
  }

  /// Проверяет целостность сохранённой в карантине копии снимка (существование,
  /// размер и контрольная сумма SHA-256).
  static Future<bool> verifyCopy(
    String boxName,
    String basename, {
    Directory? photosDir,
  }) async {
    if (kIsWeb) return false;
    final dir = await _resolvePhotosDir(photosDir);
    final entry = await readEntry(boxName, photosDir: dir);
    if (entry == null) return false;
    final copyMeta = entry.verifiedCopies[basename];
    if (copyMeta == null) return false;
    final copyFile = File(
      '${_filesDir(dir).path}${Platform.pathSeparator}${copyMeta.copyName}',
    );
    if (!await copyFile.exists()) return false;
    try {
      final bytes = await copyFile.readAsBytes();
      if (bytes.length != copyMeta.byteLength) return false;
      return sha256.convert(bytes).toString() == copyMeta.sha256Hex;
    } catch (_) {
      return false;
    }
  }

  /// Явная процедура завершения восстановления для [boxName].
  ///
  /// Оригиналы из `repair_photos/` можно удалять ТОЛЬКО при
  /// `removeVerifiedOriginals: true`, после проверки целостности копии
  /// (`verifyCopy`), при совпадении границ аккаунта/сервера и только если на
  /// файл не ссылается ни одна живая запись (включая чужие аккаунты/серверы)
  /// и ни один другой активный карантин.
  static Future<int> completeRecovery({
    required String boxName,
    required Set<String> liveReferencedPaths,
    Directory? photosDir,
    String? hiveDir,
    String? expectedAccountScope,
    String? expectedServerUrl,
    bool removeVerifiedOriginals = false,
  }) async {
    if (kIsWeb) return 0;
    final normalizedBox = boxName.toLowerCase();
    final dir = await _resolvePhotosDir(photosDir);
    final entry = await readEntry(normalizedBox, photosDir: dir);
    if (entry == null) return 0;

    // Границы аккаунта и сервера: чужая учётка или другой сервер не могут
    // снять чужой карантин и удалить чужие оригиналы.
    if (entry.accountScope != null &&
        expectedAccountScope != null &&
        entry.accountScope != expectedAccountScope) {
      return 0;
    }
    if (entry.serverUrl != null &&
        expectedServerUrl != null &&
        entry.serverUrl!.trim().toLowerCase() !=
            expectedServerUrl.trim().toLowerCase()) {
      return 0;
    }

    final liveKeep = liveReferencedPaths.map(_basename).toSet();
    final otherEntries = (await activeEntries(photosDir: dir))
        .where((e) => e.boxName != normalizedBox)
        .toList();
    final otherProtected = <String>{
      for (final e in otherEntries) ...e.protectedBasenames,
    };

    var removedOriginals = 0;
    if (removeVerifiedOriginals) {
      for (final name in entry.protectedBasenames) {
        if (liveKeep.contains(name) || otherProtected.contains(name)) {
          continue;
        }
        final copyOk = await verifyCopy(normalizedBox, name, photosDir: dir);
        if (!copyOk) continue;
        final original = File('${dir.path}${Platform.pathSeparator}$name');
        if (await original.exists()) {
          await original.delete();
          removedOriginals++;
        }
      }
    }

    // Удаляем манифест, `.pending` и резервный `.hive.bak` только после
    // завершения проверки.
    final manifest = _manifestFile(dir, normalizedBox);
    if (await manifest.exists()) await manifest.delete();
    final pending = _pendingMarkerFile(dir, normalizedBox);
    if (await pending.exists()) await pending.delete();
    if (hiveDir != null && hiveDir.isNotEmpty) {
      for (final bak in _repairBackupFilesIn(hiveDir)) {
        if (_isRepairBackupFileName(_basename(bak.path), onlyBox: normalizedBox)) {
          try {
            await bak.delete();
          } catch (_) {}
        }
      }
    }
    return removedOriginals;
  }
}

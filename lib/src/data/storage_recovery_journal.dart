import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:hive_ce/hive.dart';

import 'cache_box_opener.dart';

/// Зафиксированное событие восстановления повреждённого локального хранилища.
///
/// Хранится на диске до явного подтверждения пользователем (A3): переживает
/// перезапуски и прерванный запуск. Подтверждение снимает только показ
/// предупреждения и не затрагивает карантин вложений A2.
class StorageRecoveryEvent {
  final String id;
  final String boxName;
  final String storageArea;
  final int droppedRecords;
  final bool recreated;
  final bool truncatedLoss;
  final bool pendingInFlight;
  final String? backupPath;
  final DateTime detectedAt;
  final DateTime? acknowledgedAt;

  const StorageRecoveryEvent({
    required this.id,
    required this.boxName,
    required this.storageArea,
    this.droppedRecords = 0,
    this.recreated = false,
    this.truncatedLoss = false,
    this.pendingInFlight = false,
    this.backupPath,
    required this.detectedAt,
    this.acknowledgedAt,
  });

  bool get isAcknowledged => acknowledgedAt != null;

  StorageRecoveryEvent copyWith({
    int? droppedRecords,
    bool? recreated,
    bool? truncatedLoss,
    bool? pendingInFlight,
    String? backupPath,
    DateTime? acknowledgedAt,
  }) =>
      StorageRecoveryEvent(
        id: id,
        boxName: boxName,
        storageArea: storageArea,
        droppedRecords: droppedRecords ?? this.droppedRecords,
        recreated: recreated ?? this.recreated,
        truncatedLoss: truncatedLoss ?? this.truncatedLoss,
        pendingInFlight: pendingInFlight ?? this.pendingInFlight,
        backupPath: backupPath ?? this.backupPath,
        detectedAt: detectedAt,
        acknowledgedAt: acknowledgedAt ?? this.acknowledgedAt,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'box_name': boxName,
        'storage_area': storageArea,
        'dropped_records': droppedRecords,
        'recreated': recreated,
        'truncated_loss': truncatedLoss,
        'pending_in_flight': pendingInFlight,
        'backup_path': backupPath,
        'detected_at': detectedAt.toUtc().toIso8601String(),
        'acknowledged_at': acknowledgedAt?.toUtc().toIso8601String(),
      };

  static StorageRecoveryEvent? fromJson(Object? raw) {
    if (raw is! Map<String, dynamic>) return null;
    final id = (raw['id'] as String? ?? '').trim();
    final boxName = (raw['box_name'] as String? ?? '').trim();
    final storageArea = (raw['storage_area'] as String? ?? '').trim();
    if (id.isEmpty || boxName.isEmpty || storageArea.isEmpty) return null;
    final detectedRaw = raw['detected_at'] as String? ?? '';
    final ackRaw = raw['acknowledged_at'] as String?;
    return StorageRecoveryEvent(
      id: id,
      boxName: boxName,
      storageArea: storageArea,
      droppedRecords:
          raw['dropped_records'] is int ? raw['dropped_records'] as int : 0,
      recreated: raw['recreated'] == true,
      truncatedLoss: raw['truncated_loss'] == true,
      pendingInFlight: raw['pending_in_flight'] == true,
      backupPath: raw['backup_path'] as String?,
      detectedAt: DateTime.tryParse(detectedRaw) ?? DateTime.now().toUtc(),
      acknowledgedAt: ackRaw == null ? null : DateTime.tryParse(ackRaw),
    );
  }
}

/// Устойчивый журнал событий восстановления боксов очередей (A3).
///
/// Пишется в атомарный JSON-файл в каталоге Hive (работает даже когда сам
/// `strings`-бокс ещё не открыт или восстанавливается) и при наличии
/// дублируется в `stringBox`. Дедупликация по `id` инцидента исключает
/// повторные записи при повторных запусках.
class StorageRecoveryJournal {
  StorageRecoveryJournal._();

  static const String stringBoxKey = 'storage_recovery_events_v1';
  static const String _fileName = 'storage_recovery_events_v1.json';
  static final RegExp _sep = RegExp(r'[\\/]');

  static File? _journalFile(String? hiveDir) {
    if (kIsWeb || hiveDir == null || hiveDir.isEmpty) return null;
    final sep = Platform.pathSeparator;
    final clean =
        hiveDir.endsWith(sep) ? hiveDir.substring(0, hiveDir.length - 1) : hiveDir;
    return File('$clean$sep$_fileName');
  }

  static String _incidentId(String boxName, String? backupPath) {
    final normalizedBox = boxName.toLowerCase();
    if (backupPath != null && backupPath.trim().isNotEmpty) {
      final parts = backupPath.split(_sep).where((p) => p.isNotEmpty).toList();
      if (parts.isNotEmpty) return '$normalizedBox:${parts.last}';
    }
    return '$normalizedBox:${DateTime.now().toUtc().microsecondsSinceEpoch}';
  }

  static List<StorageRecoveryEvent> _decodeList(String? raw) {
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return [
        for (final item in decoded)
          if (StorageRecoveryEvent.fromJson(item) case final event?) event,
      ];
    } catch (_) {
      return const [];
    }
  }

  static List<StorageRecoveryEvent> _readFile(String? hiveDir) {
    final file = _journalFile(hiveDir);
    if (file == null || !file.existsSync()) return const [];
    try {
      return _decodeList(file.readAsStringSync());
    } catch (_) {
      return const [];
    }
  }

  static List<StorageRecoveryEvent> _readStringBox(Box<String>? stringBox) {
    if (stringBox == null || !stringBox.isOpen) return const [];
    return _decodeList(stringBox.get(stringBoxKey));
  }

  /// Загружает объединённый и дедуплицированный список событий из файла и
  /// `stringBox`. При совпадении `id` приоритет у более финального состояния
  /// (подтверждённое > завершённое > in-flight).
  static List<StorageRecoveryEvent> loadAll({
    String? hiveDir,
    Box<String>? stringBox,
  }) {
    final merged = <String, StorageRecoveryEvent>{};
    void putAll(List<StorageRecoveryEvent> source) {
      for (final event in source) {
        final existing = merged[event.id];
        if (existing == null) {
          merged[event.id] = event;
          continue;
        }
        // Если в одном из хранилищ событие уже подтверждено — считаем
        // подтверждённым, иначе берём завершённую версию поверх in-flight.
        if (event.isAcknowledged && !existing.isAcknowledged) {
          merged[event.id] = event;
        } else if (!existing.isAcknowledged &&
            existing.pendingInFlight &&
            !event.pendingInFlight) {
          merged[event.id] = event;
        }
      }
    }

    putAll(_readFile(hiveDir));
    putAll(_readStringBox(stringBox));
    final list = merged.values.toList()
      ..sort((a, b) => a.detectedAt.compareTo(b.detectedAt));
    return list;
  }

  static Future<void> _writeAll(
    List<StorageRecoveryEvent> events, {
    String? hiveDir,
    Box<String>? stringBox,
  }) async {
    // Оставляем все неподтверждённые и до 20 последних подтверждённых (чтобы
    // история подтверждённых инцидентов не росла бесконечно, но и не теряла
    // защиту от повторного показа старого id).
    final unacked = events.where((e) => !e.isAcknowledged).toList();
    final acked = events.where((e) => e.isAcknowledged).toList();
    final trimmed = [
      ...unacked,
      if (acked.length > 20) ...acked.sublist(acked.length - 20) else ...acked,
    ];
    final encoded = jsonEncode([for (final e in trimmed) e.toJson()]);

    final file = _journalFile(hiveDir);
    if (file != null) {
      try {
        final parent = file.parent;
        if (!await parent.exists()) await parent.create(recursive: true);
        final tmp = File('${file.path}.tmp');
        await tmp.writeAsString(encoded, flush: true);
        if (await file.exists()) await file.delete();
        await tmp.rename(file.path);
      } catch (e) {
        debugPrint('[StorageRecovery] не удалось записать журнал: $e');
      }
    }

    if (stringBox != null && stringBox.isOpen) {
      try {
        await stringBox.put(stringBoxKey, encoded);
      } catch (e) {
        debugPrint('[StorageRecovery] не удалось синхронизировать stringBox: $e');
      }
    }
  }

  /// Записывает событие **до** любой обрезки, пересоздания или перезаписи бокса.
  ///
  /// Если процесс погибнет после модификации бокса, но до показа диалога,
  /// следующий запуск увидит эту запись и всё равно предупредит обходчика.
  static Future<StorageRecoveryEvent> recordPendingBeforeRecovery({
    required String boxName,
    required String storageArea,
    String? backupPath,
    String? hiveDir,
    Box<String>? stringBox,
  }) async {
    final events = loadAll(hiveDir: hiveDir, stringBox: stringBox);
    final id = _incidentId(boxName, backupPath);
    final existingIdx = events.indexWhere((e) => e.id == id);
    if (existingIdx >= 0) {
      return events[existingIdx];
    }
    final event = StorageRecoveryEvent(
      id: id,
      boxName: boxName.toLowerCase(),
      storageArea: storageArea,
      pendingInFlight: true,
      backupPath: backupPath,
      detectedAt: DateTime.now().toUtc(),
    );
    events.add(event);
    await _writeAll(events, hiveDir: hiveDir, stringBox: stringBox);
    return event;
  }

  /// Финализирует запись после завершения `openGlobalBox`.
  ///
  /// - При подтверждённой потере (`hasConfirmedLoss == true`) обновляет
  ///   событие без дублирования, фиксируя точное число отброшенных записей,
  ///   пересоздание или потерю при обрезке.
  /// - При ложной тревоге (обычный обрыв недописанного хвоста, 0 потерь)
  ///   удаляет предварительную `pendingInFlight`-запись.
  static Future<void> finalizeAfterOpen({
    required String boxName,
    required String storageArea,
    required CacheBoxOpenResult<dynamic> result,
    String? pendingEventId,
    String? hiveDir,
    Box<String>? stringBox,
  }) async {
    final events = loadAll(hiveDir: hiveDir, stringBox: stringBox);
    final normalizedBox = boxName.toLowerCase();
    final targetId = pendingEventId ?? _incidentId(normalizedBox, result.backupPath);

    if (!result.hasConfirmedLoss) {
      if (pendingEventId != null) {
        events.removeWhere((e) => e.id == pendingEventId && e.pendingInFlight);
        await _writeAll(events, hiveDir: hiveDir, stringBox: stringBox);
      } else if (result.repaired) {
        // Прерванная в прошлом запуске пересборка завершилась через
        // `_finishRestore` с подтверждёнными 0 потерями — снимаем сиротскую
        // `pendingInFlight`-запись этого бокса.
        final before = events.length;
        events.removeWhere(
          (e) => e.boxName == normalizedBox && e.pendingInFlight,
        );
        if (events.length != before) {
          await _writeAll(events, hiveDir: hiveDir, stringBox: stringBox);
        }
      }
      return;
    }

    final idx = events.indexWhere((e) => e.id == targetId);
    final finalized = StorageRecoveryEvent(
      id: targetId,
      boxName: normalizedBox,
      storageArea: storageArea,
      droppedRecords: result.droppedRecords,
      recreated: result.recreated,
      truncatedLoss: result.truncatedLoss,
      pendingInFlight: false,
      backupPath: result.backupPath,
      detectedAt:
          idx >= 0 ? events[idx].detectedAt : DateTime.now().toUtc(),
      acknowledgedAt: idx >= 0 ? events[idx].acknowledgedAt : null,
    );
    if (idx >= 0) {
      events[idx] = finalized;
    } else {
      events.add(finalized);
    }
    await _writeAll(events, hiveDir: hiveDir, stringBox: stringBox);
  }

  /// Неподтверждённые события восстановления (включая незавершённые после
  /// прерванного запуска).
  static List<StorageRecoveryEvent> loadUnacknowledged({
    String? hiveDir,
    Box<String>? stringBox,
  }) =>
      loadAll(hiveDir: hiveDir, stringBox: stringBox)
          .where((e) => !e.isAcknowledged)
          .toList();

  /// Синхронизирует события между файлом и `stringBox` после открытия `stringBox`.
  static Future<void> syncMirrors({
    String? hiveDir,
    Box<String>? stringBox,
  }) async {
    final events = loadAll(hiveDir: hiveDir, stringBox: stringBox);
    if (events.isEmpty) return;
    await _writeAll(events, hiveDir: hiveDir, stringBox: stringBox);
  }

  /// Явное подтверждение предупреждения пользователем.
  ///
  /// НЕ затрагивает карантин вложений ремонтов A2 (`RepairPhotoQuarantine`).
  static Future<void> acknowledge(
    Iterable<String> eventIds, {
    String? hiveDir,
    Box<String>? stringBox,
  }) async {
    final ids = eventIds.toSet();
    if (ids.isEmpty) return;
    final events = loadAll(hiveDir: hiveDir, stringBox: stringBox);
    final now = DateTime.now().toUtc();
    var changed = false;
    for (var i = 0; i < events.length; i++) {
      if (ids.contains(events[i].id) && !events[i].isAcknowledged) {
        events[i] = events[i].copyWith(
          pendingInFlight: false,
          acknowledgedAt: now,
        );
        changed = true;
      }
    }
    if (changed) {
      await _writeAll(events, hiveDir: hiveDir, stringBox: stringBox);
    }
  }

  /// Формирует понятное предупреждение обходчику с перечислением затронутых
  /// областей хранилища и числа утраченных записей.
  static String? formatNotice(List<StorageRecoveryEvent> events) {
    if (events.isEmpty) return null;
    final byArea = <String, ({int dropped, bool recreated, bool truncated, bool interrupted})>{};
    for (final e in events) {
      final prev = byArea[e.storageArea];
      byArea[e.storageArea] = (
        dropped: (prev?.dropped ?? 0) + e.droppedRecords,
        recreated: (prev?.recreated ?? false) || e.recreated,
        truncated: (prev?.truncated ?? false) || e.truncatedLoss,
        interrupted: (prev?.interrupted ?? false) || e.pendingInFlight,
      );
    }
    final parts = <String>[];
    for (final entry in byArea.entries) {
      final info = entry.value;
      if (info.dropped > 0) {
        parts.add('${entry.key} (утрачено записей: ${info.dropped})');
      } else if (info.recreated) {
        parts.add('${entry.key} (хранилище пересоздано)');
      } else if (info.truncated) {
        parts.add('${entry.key} (обрезан повреждённый участок)');
      } else if (info.interrupted) {
        parts.add('${entry.key} (предыдущее восстановление было прервано)');
      } else {
        parts.add(entry.key);
      }
    }
    return 'На устройстве обнаружено повреждение локального хранилища '
        '(${parts.join(', ')}). Читаемые записи восстановлены, '
        'а резервная копия повреждённого файла сохранена на устройстве. '
        'Проверьте неотправленные данные и при необходимости внесите их '
        'повторно.';
  }
}

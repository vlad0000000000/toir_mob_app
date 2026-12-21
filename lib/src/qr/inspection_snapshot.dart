import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../model/scan.dart';

double _roundQty(double value) => (value * 10000).round() / 10000;

/// Строка фактического расхода ЗИП в серверном снимке осмотра.
class ServerInspectionConsumption {
  final String sparePartUuid;
  final String sparePartName;
  final String unitName;
  final double quantity;

  const ServerInspectionConsumption({
    required this.sparePartUuid,
    required this.sparePartName,
    required this.unitName,
    required this.quantity,
  });

  factory ServerInspectionConsumption.fromJson(Map<String, dynamic> json) {
    final sparePart = json['spare_part'];
    String uuid = (json['spare_part_uuid'] ?? '').toString().trim();
    String name = '';
    String unit = '';
    if (sparePart is Map) {
      if (uuid.isEmpty) {
        uuid = (sparePart['uuid'] ?? '').toString().trim();
      }
      name = (sparePart['name'] ?? '').toString().trim();
      final rawUnit = sparePart['unit'];
      if (rawUnit is Map) {
        unit = (rawUnit['short_name'] ?? rawUnit['name'] ?? '')
            .toString()
            .trim();
      } else if (rawUnit is String) {
        unit = rawUnit.trim();
      }
    }
    final rawQty = json['quantity'];
    final qty = rawQty is num
        ? rawQty.toDouble()
        : double.tryParse(rawQty?.toString().replaceAll(',', '.') ?? '') ?? 0;
    return ServerInspectionConsumption(
      sparePartUuid: uuid,
      sparePartName: name.isNotEmpty ? name : uuid,
      unitName: unit,
      quantity: _roundQty(qty),
    );
  }
}

/// Фотография в серверном снимке осмотра (`PhotoSchema`).
class ServerInspectionPhoto {
  final String uuid;
  final String url;
  final String? contentSha256;

  const ServerInspectionPhoto({
    required this.uuid,
    required this.url,
    this.contentSha256,
  });

  factory ServerInspectionPhoto.fromJson(Map<String, dynamic> json) {
    final sha = json['content_sha256']?.toString().trim().toLowerCase();
    return ServerInspectionPhoto(
      uuid: (json['uuid'] ?? '').toString().trim(),
      url: (json['url'] ?? '').toString().trim(),
      contentSha256: (sha == null || sha.isEmpty) ? null : sha,
    );
  }
}

/// Лёгкий снимок серверного результата осмотра для сверки конфликта
/// `409 inspection_result_conflict` (`GET /v1/company/fault_inspections/{uuid}`).
///
/// Вынесен отдельно от Hive-модели [Task], чтобы не менять `TaskAdapter` и не
/// рисковать бинарной несовместимостью кэша.
class ServerInspectionSnapshot {
  final String uuid;
  final String resultStatus;
  final String? comment;
  final String? inspectorName;
  final DateTime? closedAt;
  final List<ServerInspectionConsumption> consumptions;
  final List<ServerInspectionPhoto> photos;
  final int? reviewRevision;

  const ServerInspectionSnapshot({
    required this.uuid,
    required this.resultStatus,
    this.comment,
    this.inspectorName,
    this.closedAt,
    this.consumptions = const [],
    this.photos = const [],
    this.reviewRevision,
  });

  factory ServerInspectionSnapshot.fromJson(Map<String, dynamic> json) {
    String? inspectorName;
    final inspector = json['inspector'];
    if (inspector is Map) {
      final full = (inspector['fullname'] ?? '').toString().trim();
      final login = (inspector['username'] ?? '').toString().trim();
      if (full.isNotEmpty) {
        inspectorName = full;
      } else if (login.isNotEmpty) {
        inspectorName = login;
      }
    }

    final rawClosedAt =
        json['closed_at']?.toString() ?? json['app_closed_at']?.toString();
    final closedAt = rawClosedAt != null ? DateTime.tryParse(rawClosedAt) : null;

    final rawConsumptions = json['actual_consumptions'];
    final consumptions = <ServerInspectionConsumption>[
      if (rawConsumptions is List)
        for (final item in rawConsumptions)
          if (item is Map<String, dynamic>)
            ServerInspectionConsumption.fromJson(item)
          else if (item is Map)
            ServerInspectionConsumption.fromJson(
              Map<String, dynamic>.from(item),
            ),
    ];

    final rawPhotos = json['photos'];
    final photos = <ServerInspectionPhoto>[
      if (rawPhotos is List)
        for (final item in rawPhotos)
          if (item is Map<String, dynamic>)
            ServerInspectionPhoto.fromJson(item)
          else if (item is Map)
            ServerInspectionPhoto.fromJson(Map<String, dynamic>.from(item)),
    ];

    int? reviewRevision;
    final review = json['review'];
    if (review is Map && review['revision'] is num) {
      reviewRevision = (review['revision'] as num).toInt();
    }

    return ServerInspectionSnapshot(
      uuid: (json['uuid'] ?? '').toString().trim(),
      resultStatus: (json['result_status'] ?? '').toString().trim(),
      comment: json['comment']?.toString(),
      inspectorName: inspectorName,
      closedAt: closedAt,
      consumptions: consumptions,
      photos: photos,
      reviewRevision: reviewRevision,
    );
  }
}

/// Итог сравнения локальной записи очереди с принятым серверным результатом.
class InspectionComparisonResult {
  final bool commentMatches;
  final bool consumptionMatches;

  /// `true` — фото совпали (оба пустые или совпали `content_sha256` как
  /// мультимножество), `false` — фото гарантированно отличаются, `null` —
  /// количество совпадает, но автоматически подтвердить совпадение нельзя
  /// (сервер не прислал `content_sha256` или локальный кадр повреждён).
  final bool? photosMatches;

  /// В локальном осмотре есть показания наработки (`Scan.usageUpdates`),
  /// которые бэкенд отклоняет на закрытом осмотре (`409 inspection_result_conflict`)
  /// и не возвращает в снимке `GET /fault_inspections/{uuid}`.
  final bool hasUnverifiedUsageUpdates;

  /// Часть локальных файлов в `Scan.files` не декодировалась из base64.
  final bool hasUndecodableLocalPhotos;

  const InspectionComparisonResult({
    required this.commentMatches,
    required this.consumptionMatches,
    required this.photosMatches,
    this.hasUnverifiedUsageUpdates = false,
    this.hasUndecodableLocalPhotos = false,
  });

  bool get isExactMatch =>
      commentMatches &&
      consumptionMatches &&
      photosMatches == true &&
      !hasUnverifiedUsageUpdates;

  bool get hasKnownDifference =>
      !commentMatches || !consumptionMatches || photosMatches == false;
}

/// Сравнивает локальный [scan] (и его декодированные [localPhotos]) с
/// серверным снимком [server] по комментарию, расходу ЗИП и фотографиям.
InspectionComparisonResult compareLocalAndServerInspection({
  required Scan scan,
  required List<Uint8List> localPhotos,
  required ServerInspectionSnapshot server,
}) {
  final localComment = (scan.comment ?? '').trim();
  final serverComment = (server.comment ?? '').trim();
  final commentMatches = localComment == serverComment;

  final localCons = _parseLocalConsumptions(scan.actualConsumptions);
  final serverCons = <String, double>{};
  for (final item in server.consumptions) {
    final qty = _roundQty(item.quantity);
    if (item.sparePartUuid.isEmpty || qty <= 0) continue;
    serverCons[item.sparePartUuid] = _roundQty(
      (serverCons[item.sparePartUuid] ?? 0) + qty,
    );
  }
  final consumptionMatches = _mapsEqual(localCons, serverCons);

  final rawFilesCount = scan.files?.length ?? 0;
  final hasUndecodableLocalPhotos = rawFilesCount > localPhotos.length;
  final bool? photosMatches;
  if (hasUndecodableLocalPhotos) {
    // Повреждённые локальные кадры не должны превращать список в «пустой»
    // и давать ложное совпадение с сервером.
    photosMatches = rawFilesCount != server.photos.length ? false : null;
  } else if (localPhotos.length != server.photos.length) {
    photosMatches = false;
  } else if (localPhotos.isEmpty) {
    photosMatches = true;
  } else {
    final serverHashes = [
      for (final photo in server.photos)
        if ((photo.contentSha256 ?? '').isNotEmpty)
          photo.contentSha256!.toLowerCase(),
    ];
    if (serverHashes.length != server.photos.length) {
      // Старый сервер не отдаёт content_sha256: равенство числа кадров не
      // доказывает совпадение снимков.
      photosMatches = null;
    } else {
      final localHashes = [
        for (final bytes in localPhotos) sha256.convert(bytes).toString(),
      ]..sort();
      serverHashes.sort();
      var same = true;
      for (var i = 0; i < localHashes.length; i++) {
        if (localHashes[i] != serverHashes[i]) {
          same = false;
          break;
        }
      }
      photosMatches = same;
    }
  }

  final hasUnverifiedUsageUpdates = _hasLocalUsageUpdates(scan.usageUpdates);

  return InspectionComparisonResult(
    commentMatches: commentMatches,
    consumptionMatches: consumptionMatches,
    photosMatches: photosMatches,
    hasUnverifiedUsageUpdates: hasUnverifiedUsageUpdates,
    hasUndecodableLocalPhotos: hasUndecodableLocalPhotos,
  );
}

bool _hasLocalUsageUpdates(String? raw) {
  if (raw == null) return false;
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return false;
  try {
    final decoded = jsonDecode(trimmed);
    if (decoded is List) return decoded.isNotEmpty;
    if (decoded is Map) return decoded.isNotEmpty;
    return false;
  } catch (_) {
    return true;
  }
}

Map<String, double> _parseLocalConsumptions(String? raw) {
  if (raw == null || raw.trim().isEmpty) return const {};
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! List) return const {};
    final result = <String, double>{};
    for (final item in decoded) {
      if (item is! Map) continue;
      final uuid = (item['spare_part_uuid'] ?? '').toString().trim();
      final rawQty = item['quantity'];
      final qty = rawQty is num
          ? rawQty.toDouble()
          : double.tryParse(rawQty?.toString().replaceAll(',', '.') ?? '') ?? 0;
      final rounded = _roundQty(qty);
      if (uuid.isEmpty || rounded <= 0) continue;
      result[uuid] = _roundQty((result[uuid] ?? 0) + rounded);
    }
    return result;
  } catch (_) {
    return const {};
  }
}

bool _mapsEqual(Map<String, double> a, Map<String, double> b) {
  if (a.length != b.length) return false;
  for (final entry in a.entries) {
    final other = b[entry.key];
    if (other == null || (other - entry.value).abs() > 0.0001) {
      return false;
    }
  }
  return true;
}

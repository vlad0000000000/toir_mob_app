import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:hive_ce/hive.dart';
import 'package:image_picker/image_picker.dart';

import '../utils/photo_downscale.dart';
import '../utils/photo_validation.dart';

/// Черновик формы осмотра, сохранённый прямо перед запуском системной камеры.
///
/// На Android система может выгрузить `MainActivity` или весь процесс, пока
/// открыта внешняя камера. После возврата снимок лежит в
/// `ImagePicker().retrieveLostData()`, а несохранённые поля формы осмотра и
/// ранее прикреплённые фото восстанавливаются из этого черновика.
class InspectionCameraDraft {
  final String equipmentUuid;
  final bool removedEquipment;
  final String? removedEquipmentName;
  final String comment;
  final List<String> photos;
  final int targetSlot;
  final List<String> selectedTaskUuids;
  final String? problemKind;
  final String? problemUuid;
  final String? priorityValue;
  final String? problemDirectionUuid;
  final String? problemDirectionName;
  final String? componentUuid;
  final String? componentName;
  final String? componentKind;
  final List<String> componentPath;
  final List<Map<String, dynamic>> usageUpdates;
  final List<Map<String, dynamic>> consumptions;
  final DateTime createdAt;

  const InspectionCameraDraft({
    required this.equipmentUuid,
    this.removedEquipment = false,
    this.removedEquipmentName,
    required this.comment,
    required this.photos,
    required this.targetSlot,
    this.selectedTaskUuids = const [],
    this.problemKind,
    this.problemUuid,
    this.priorityValue,
    this.problemDirectionUuid,
    this.problemDirectionName,
    this.componentUuid,
    this.componentName,
    this.componentKind,
    this.componentPath = const [],
    this.usageUpdates = const [],
    this.consumptions = const [],
    required this.createdAt,
  });

  Map<String, dynamic> toJson() => {
        'equipment_uuid': equipmentUuid,
        if (removedEquipment) 'removed_equipment': true,
        if (removedEquipmentName != null && removedEquipmentName!.isNotEmpty)
          'removed_equipment_name': removedEquipmentName,
        'comment': comment,
        'photos': photos,
        'target_slot': targetSlot,
        if (selectedTaskUuids.isNotEmpty)
          'selected_task_uuids': selectedTaskUuids,
        if (problemKind != null && problemKind!.isNotEmpty)
          'problem_kind': problemKind,
        if (problemUuid != null && problemUuid!.isNotEmpty)
          'problem_uuid': problemUuid,
        if (priorityValue != null && priorityValue!.isNotEmpty)
          'priority_value': priorityValue,
        if (problemDirectionUuid != null && problemDirectionUuid!.isNotEmpty)
          'problem_direction_uuid': problemDirectionUuid,
        if (problemDirectionName != null && problemDirectionName!.isNotEmpty)
          'problem_direction_name': problemDirectionName,
        if (componentUuid != null && componentUuid!.isNotEmpty)
          'component_uuid': componentUuid,
        if (componentName != null && componentName!.isNotEmpty)
          'component_name': componentName,
        if (componentKind != null && componentKind!.isNotEmpty)
          'component_kind': componentKind,
        if (componentPath.isNotEmpty) 'component_path': componentPath,
        if (usageUpdates.isNotEmpty) 'usage_updates': usageUpdates,
        if (consumptions.isNotEmpty) 'consumptions': consumptions,
        'created_at_ms': createdAt.millisecondsSinceEpoch,
      };

  static List<Map<String, dynamic>> _decodeMapList(Object? raw) {
    if (raw is! List) return const [];
    return [
      for (final item in raw)
        if (item is Map) Map<String, dynamic>.from(item),
    ];
  }

  static List<String> _decodeStringList(Object? raw) {
    if (raw is! List) return const [];
    return [
      for (final item in raw)
        if (item is String && item.trim().isNotEmpty) item.trim(),
    ];
  }

  static InspectionCameraDraft? decode(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final equipmentUuid = (decoded['equipment_uuid'] as String? ?? '').trim();
      if (equipmentUuid.isEmpty) return null;
      final rawPhotos = decoded['photos'];
      final photos = rawPhotos is List
          ? [for (final item in rawPhotos) item is String ? item : '']
          : const <String>[];
      final selectedTaskUuids = _decodeStringList(decoded['selected_task_uuids']);
      final targetSlot = decoded['target_slot'] is int
          ? decoded['target_slot'] as int
          : 0;
      final createdAtMs = decoded['created_at_ms'] is int
          ? decoded['created_at_ms'] as int
          : 0;
      if (createdAtMs <= 0) return null;
      return InspectionCameraDraft(
        equipmentUuid: equipmentUuid,
        removedEquipment: decoded['removed_equipment'] == true,
        removedEquipmentName: decoded['removed_equipment_name'] as String?,
        comment: decoded['comment'] is String ? decoded['comment'] as String : '',
        photos: photos,
        targetSlot: targetSlot.clamp(0, 2),
        selectedTaskUuids: selectedTaskUuids,
        problemKind: decoded['problem_kind'] as String?,
        problemUuid: decoded['problem_uuid'] as String?,
        priorityValue: decoded['priority_value'] as String?,
        problemDirectionUuid: decoded['problem_direction_uuid'] as String?,
        problemDirectionName: decoded['problem_direction_name'] as String?,
        componentUuid: decoded['component_uuid'] as String?,
        componentName: decoded['component_name'] as String?,
        componentKind: decoded['component_kind'] as String?,
        componentPath: _decodeStringList(decoded['component_path']),
        usageUpdates: _decodeMapList(decoded['usage_updates']),
        consumptions: _decodeMapList(decoded['consumptions']),
        createdAt: DateTime.fromMillisecondsSinceEpoch(createdAtMs),
      );
    } catch (_) {
      return null;
    }
  }
}

/// Результат восстановления снимка после пересоздания Activity.
class RecoveredCameraPhoto {
  final String? base64Data;
  final String? errorMessage;

  const RecoveredCameraPhoto({this.base64Data, this.errorMessage});
}

/// Результат восстановления сырых байтов снимка из `retrieveLostData()`.
class RecoveredCameraPhotoBytes {
  final Uint8List? bytes;
  final String? errorMessage;

  const RecoveredCameraPhotoBytes({this.bytes, this.errorMessage});
}

/// Хранилище черновика камеры в `stringBox` с разграничением по аккаунту.
class InspectionCameraDraftStore {
  InspectionCameraDraftStore._();

  static const String _keyPrefix = 'inspection_camera_draft_v1:';
  static const Duration _maxAge = Duration(minutes: 30);

  @visibleForTesting
  static Future<Uint8List?> Function()? lostPhotoBytesReaderOverride;

  @visibleForTesting
  static DateTime Function() clock = DateTime.now;

  static DateTime now() => clock();

  static String _keyFor(String accountScope) => '$_keyPrefix$accountScope';

  static Future<void> save(
    Box<String> stringBox, {
    required String accountScope,
    required InspectionCameraDraft draft,
  }) async {
    await stringBox.put(_keyFor(accountScope), jsonEncode(draft.toJson()));
  }

  static InspectionCameraDraft? load(
    Box<String> stringBox, {
    required String accountScope,
  }) {
    final raw = stringBox.get(_keyFor(accountScope));
    if (raw == null || raw.isEmpty) return null;
    final draft = InspectionCameraDraft.decode(raw);
    if (draft == null) return null;
    final age = clock().difference(draft.createdAt);
    if (age.isNegative || age > _maxAge) return null;
    return draft;
  }

  static Future<void> clear(
    Box<String> stringBox, {
    required String accountScope,
  }) async {
    await stringBox.delete(_keyFor(accountScope));
  }

  /// Забирает сырые валидированные байты снимка из `ImagePicker().retrieveLostData()`.
  static Future<RecoveredCameraPhotoBytes> retrieveLostPhotoBytes() async {
    try {
      final Uint8List? bytes;
      final override = lostPhotoBytesReaderOverride;
      if (override != null) {
        bytes = await override();
      } else {
        if (kIsWeb || !Platform.isAndroid) {
          return const RecoveredCameraPhotoBytes();
        }
        final response = await ImagePicker().retrieveLostData();
        if (response.isEmpty) return const RecoveredCameraPhotoBytes();
        final file = response.file;
        if (file == null) return const RecoveredCameraPhotoBytes();
        bytes = await file.readAsBytes();
      }
      if (bytes == null || bytes.isEmpty) {
        return const RecoveredCameraPhotoBytes();
      }
      final prepared = await downscalePhotoIfTooLarge(bytes);
      final error = validatePhotoBytes(prepared);
      if (error != null) {
        return RecoveredCameraPhotoBytes(errorMessage: error);
      }
      return RecoveredCameraPhotoBytes(bytes: prepared);
    } catch (_) {
      return const RecoveredCameraPhotoBytes(
        errorMessage:
            'Не удалось восстановить фото после возврата из камеры — попробуйте снять ещё раз.',
      );
    }
  }

  /// Забирает снимок, сохранённый плагином `image_picker_android` при гибели
  /// Activity во время работы системной камеры.
  static Future<RecoveredCameraPhoto> retrieveLostPhoto() async {
    final recovered = await retrieveLostPhotoBytes();
    if (recovered.errorMessage != null) {
      return RecoveredCameraPhoto(errorMessage: recovered.errorMessage);
    }
    final bytes = recovered.bytes;
    if (bytes == null || bytes.isEmpty) {
      return const RecoveredCameraPhoto();
    }
    return RecoveredCameraPhoto(base64Data: base64Encode(bytes));
  }
}

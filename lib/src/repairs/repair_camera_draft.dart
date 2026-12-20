import 'dart:convert';

import 'package:hive_ce/hive.dart';

import '../model/pending_repair.dart';
import '../model/repair.dart';
import '../qr/inspection_camera_draft.dart';

/// Черновик карточки ремонта, сохранённый перед открытием системной камеры/галереи.
///
/// Если Android выгрузит `MainActivity` или процесс приложения во время съёмки
/// фото ремонта, после возврата снимок забирается через
/// `ImagePicker().retrieveLostData()`, а несохранённый комментарий и расход
/// восстанавливаются из этого черновика (A1).
class RepairCameraDraft {
  final String repairUuid;
  final String? draftLocalId;
  final String comment;
  final bool userEdited;
  final List<RepairConsumption> consumptions;
  final DateTime createdAt;

  const RepairCameraDraft({
    required this.repairUuid,
    this.draftLocalId,
    required this.comment,
    required this.userEdited,
    this.consumptions = const [],
    required this.createdAt,
  });

  bool matchesCard({
    required String repairUuid,
    String? draftLocalId,
    String? resolvedServerUuid,
  }) {
    final draftId = (this.draftLocalId ?? '').trim();
    final targetDraftId = (draftLocalId ?? '').trim();
    if (draftId.isNotEmpty) {
      if (targetDraftId.isNotEmpty) {
        return draftId == targetDraftId ||
            PendingRepair.withoutComponentId(draftId) == targetDraftId ||
            PendingRepair.withoutNormId(draftId) == targetDraftId;
      }
      final resolved = (resolvedServerUuid ?? '').trim();
      return resolved.isNotEmpty && resolved == repairUuid.trim();
    }
    if (targetDraftId.isNotEmpty) return false;
    return this.repairUuid.trim().isNotEmpty &&
        this.repairUuid.trim() == repairUuid.trim();
  }

  Map<String, dynamic> toJson() => {
        'repair_uuid': repairUuid,
        if (draftLocalId != null && draftLocalId!.isNotEmpty)
          'draft_local_id': draftLocalId,
        'comment': comment,
        'user_edited': userEdited,
        if (consumptions.isNotEmpty)
          'consumptions': [
            for (final c in consumptions)
              {
                'spare_part_uuid': c.sparePartUuid,
                'spare_part_name': c.sparePartName,
                if (c.unitName != null) 'unit_name': c.unitName,
                'quantity': c.quantity,
                if (c.normQuantity != null) 'norm_quantity': c.normQuantity,
              },
          ],
        'created_at_ms': createdAt.millisecondsSinceEpoch,
      };

  static RepairCameraDraft? decode(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final repairUuid = (decoded['repair_uuid'] as String? ?? '').trim();
      final draftLocalId = (decoded['draft_local_id'] as String?)?.trim();
      if (repairUuid.isEmpty && (draftLocalId == null || draftLocalId.isEmpty)) {
        return null;
      }
      final createdAtMs = decoded['created_at_ms'] is int
          ? decoded['created_at_ms'] as int
          : 0;
      if (createdAtMs <= 0) return null;
      final rawConsumptions = decoded['consumptions'];
      final consumptions = <RepairConsumption>[];
      if (rawConsumptions is List) {
        for (final item in rawConsumptions) {
          if (item is! Map) continue;
          final spUuid = (item['spare_part_uuid'] as String? ?? '').trim();
          final spName = (item['spare_part_name'] as String? ?? '').trim();
          final qty = item['quantity'];
          if (spUuid.isEmpty || qty is! num) continue;
          consumptions.add(
            RepairConsumption(
              sparePartUuid: spUuid,
              sparePartName: spName,
              unitName: item['unit_name'] as String?,
              quantity: qty.toDouble(),
              normQuantity: (item['norm_quantity'] as num?)?.toDouble(),
            ),
          );
        }
      }
      return RepairCameraDraft(
        repairUuid: repairUuid,
        draftLocalId:
            (draftLocalId == null || draftLocalId.isEmpty) ? null : draftLocalId,
        comment: decoded['comment'] is String ? decoded['comment'] as String : '',
        userEdited: decoded['user_edited'] == true,
        consumptions: consumptions,
        createdAt: DateTime.fromMillisecondsSinceEpoch(createdAtMs),
      );
    } catch (_) {
      return null;
    }
  }
}

/// Хранилище черновика камеры карточки ремонта в `stringBox` по аккаунту.
class RepairCameraDraftStore {
  RepairCameraDraftStore._();

  static const String _keyPrefix = 'repair_camera_draft_v1:';
  static const Duration _maxAge = Duration(minutes: 30);

  static String _keyFor(String accountScope) => '$_keyPrefix$accountScope';

  static Future<void> save(
    Box<String> stringBox, {
    required String accountScope,
    required RepairCameraDraft draft,
  }) async {
    await stringBox.put(_keyFor(accountScope), jsonEncode(draft.toJson()));
  }

  static RepairCameraDraft? load(
    Box<String> stringBox, {
    required String accountScope,
  }) {
    final raw = stringBox.get(_keyFor(accountScope));
    if (raw == null || raw.isEmpty) return null;
    final draft = RepairCameraDraft.decode(raw);
    if (draft == null) return null;
    final age = InspectionCameraDraftStore.now().difference(draft.createdAt);
    if (age.isNegative || age > _maxAge) return null;
    return draft;
  }

  static Future<void> clear(
    Box<String> stringBox, {
    required String accountScope,
  }) async {
    await stringBox.delete(_keyFor(accountScope));
  }
}

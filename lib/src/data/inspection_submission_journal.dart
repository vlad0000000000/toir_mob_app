import 'dart:convert';

import '../model/periodic_task_request.dart';
import '../model/scan.dart';
import '../model/usage_update.dart';

/// Префикс записей журнала неразложенных пакетов отправки формы осмотра в
/// `stringBox`.
///
/// Форма осмотра может класть записи сразу в три очереди (`scanUsageBox`,
/// `periodicTaskBox`, `scanBox`). Чтобы остановка процесса посреди записи не
/// оставила, например, заявку «Проблема» без её осмотра или часть выбранных
/// задач без остальных, пакет сначала целиком и с постоянными `eventId` /
/// `storageKey` записывается одной операцией в `stringBox`, затем идемпотентно
/// раскладывается по очередям, и только после этого удаляется из журнала.
const String inspectionSubmissionBundlePrefix = 'pending_inspection_bundle_';

/// Пакет одной отправки формы осмотра, готовый к атомарной записи в журнал и
/// повторной идемпотентной раскладке после сбоя.
class InspectionSubmissionBundle {
  final String id;
  final String? ownerUuid;
  final String? ownerServer;
  final String? accountScope;
  final Map<String, int> taskClosedRevisions;
  final List<UsageUpdate> usageUpdates;
  final List<PeriodicTaskRequest> periodicTasks;
  final List<Scan> scans;

  const InspectionSubmissionBundle({
    required this.id,
    required this.ownerUuid,
    required this.ownerServer,
    this.accountScope,
    this.taskClosedRevisions = const {},
    required this.usageUpdates,
    required this.periodicTasks,
    required this.scans,
  });

  String get storageKey => '$inspectionSubmissionBundlePrefix$id';

  String encode() => jsonEncode({
        'v': 1,
        'id': id,
        'owner_uuid': ownerUuid,
        'owner_server': ownerServer,
        'account_scope': accountScope,
        'task_closed_revisions': taskClosedRevisions,
        'usage_updates': [for (final u in usageUpdates) _encodeUsage(u)],
        'periodic_tasks': [
          for (final t in periodicTasks) _encodePeriodicTask(t),
        ],
        'scans': [for (final s in scans) _encodeScan(s)],
      });

  static InspectionSubmissionBundle? decode(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final id = decoded['id'];
      if (id is! String || id.isEmpty) return null;
      final usageRaw = decoded['usage_updates'];
      final tasksRaw = decoded['periodic_tasks'];
      final scansRaw = decoded['scans'];
      if (usageRaw is! List || tasksRaw is! List || scansRaw is! List) {
        return null;
      }
      final revisions = <String, int>{};
      final revisionsRaw = decoded['task_closed_revisions'];
      if (revisionsRaw is Map) {
        for (final entry in revisionsRaw.entries) {
          final key = entry.key;
          final value = entry.value;
          if (key is String && key.isNotEmpty && value is num) {
            revisions[key] = value.toInt();
          }
        }
      }
      final usageUpdates = <UsageUpdate>[];
      for (final item in usageRaw) {
        if (item is! Map) return null;
        usageUpdates.add(_decodeUsage(Map<String, dynamic>.from(item)));
      }
      final periodicTasks = <PeriodicTaskRequest>[];
      for (final item in tasksRaw) {
        if (item is! Map) return null;
        final decodedTask =
            _decodePeriodicTask(Map<String, dynamic>.from(item));
        if (decodedTask == null) return null;
        periodicTasks.add(decodedTask);
      }
      final scans = <Scan>[];
      for (final item in scansRaw) {
        if (item is! Map) return null;
        final decodedScan = _decodeScan(Map<String, dynamic>.from(item));
        if (decodedScan == null) return null;
        scans.add(decodedScan);
      }
      return InspectionSubmissionBundle(
        id: id,
        ownerUuid: decoded['owner_uuid'] as String?,
        ownerServer: decoded['owner_server'] as String?,
        accountScope: decoded['account_scope'] as String?,
        taskClosedRevisions: revisions,
        usageUpdates: usageUpdates,
        periodicTasks: periodicTasks,
        scans: scans,
      );
    } catch (_) {
      return null;
    }
  }

  static Map<String, dynamic> _encodeUsage(UsageUpdate u) => {
        'usage_parameter_uuid': u.usageParameterUuid,
        'usage_parameter_value': u.usageParameterValue,
        'equipment_uuid': u.equipmentUuid,
        'last_error': u.lastError,
        'created_at': u.createdAt,
        'owner_uuid': u.ownerUuid,
        'owner_server': u.ownerServer,
        'event_id': u.eventId,
      };

  static UsageUpdate _decodeUsage(Map<String, dynamic> map) => UsageUpdate(
        usageParameterUuid: map['usage_parameter_uuid'] as String?,
        usageParameterValue: (map['usage_parameter_value'] as num?)?.toDouble(),
        equipmentUuid: map['equipment_uuid'] as String?,
        lastError: map['last_error'] as String?,
        createdAt: map['created_at'] as String?,
        ownerUuid: map['owner_uuid'] as String?,
        ownerServer: map['owner_server'] as String?,
        eventId: map['event_id'] as String?,
      );

  static Map<String, dynamic> _encodePeriodicTask(PeriodicTaskRequest t) => {
        'equipment_uuid': t.equipmentUuid,
        'node': t.node,
        'title': t.title,
        'description': t.description,
        'periodicity_rule': t.periodicityRule,
        'custom_role_ids': t.customRoleIds,
        'next_due_at': t.nextDueAt,
        'params': t.params,
        'photos': t.photos,
        'event_id': t.eventId,
        'server_uuid': t.serverUuid,
        'rejected_reason': t.rejectedReason,
        'owner_uuid': t.ownerUuid,
        'owner_server': t.ownerServer,
        'component_uuid': t.componentUuid,
        'component_path': t.componentPath,
        'linked_scan_event_id': t.linkedScanEventId,
        'linked_scan_delivered': t.linkedScanDelivered,
      };

  static PeriodicTaskRequest? _decodePeriodicTask(Map<String, dynamic> map) {
    final equipmentUuid = map['equipment_uuid'];
    final title = map['title'];
    final periodicityRule = map['periodicity_rule'];
    final nextDueAt = map['next_due_at'];
    final params = map['params'];
    if (equipmentUuid is! String ||
        title is! String ||
        periodicityRule is! String ||
        nextDueAt is! String ||
        params is! Map) {
      return null;
    }
    return PeriodicTaskRequest(
      equipmentUuid: equipmentUuid,
      node: map['node'] as String?,
      title: title,
      description: map['description'] as String?,
      periodicityRule: periodicityRule,
      customRoleIds: (map['custom_role_ids'] as List?)
          ?.map((e) => (e as num).toInt())
          .toList(),
      nextDueAt: nextDueAt,
      params: Map<String, dynamic>.from(params),
      photos: (map['photos'] as List?)?.cast<String>(),
      eventId: map['event_id'] as String?,
      serverUuid: map['server_uuid'] as String?,
      rejectedReason: map['rejected_reason'] as String?,
      ownerUuid: map['owner_uuid'] as String?,
      ownerServer: map['owner_server'] as String?,
      componentUuid: map['component_uuid'] as String?,
      componentPath: map['component_path'] as String?,
      linkedScanEventId: map['linked_scan_event_id'] as String?,
      linkedScanDelivered: map['linked_scan_delivered'] == true,
    );
  }

  static Map<String, dynamic> _encodeScan(Scan s) => {
        'files': s.files,
        'periodic_task_uuid': s.periodicTaskUuid,
        'equipment_uuid': s.equipmentUuid,
        'result_status': s.resultStatus,
        'comment': s.comment,
        'fault_uuid': s.faultUuid,
        'is_other_fault': s.isOtherFault,
        'task_uuid': s.taskUuid,
        'priority': s.priority,
        'created_at': s.createdAt,
        'closed_at': s.closedAt,
        'actual_consumptions': s.actualConsumptions,
        'consumption_names': s.consumptionNames,
        'last_error': s.lastError,
        'last_shortages': s.lastShortages,
        'event_id': s.eventId,
        'usage_keys': s.usageKeys,
        'usage_updates': s.usageUpdates,
        'review_revision': s.reviewRevision,
        'owner_uuid': s.ownerUuid,
        'owner_server': s.ownerServer,
        'task_title': s.taskTitle,
        'equipment_name': s.equipmentName,
        'waits_for_usage': s.waitsForUsage,
        'component_uuid': s.componentUuid,
        'component_path': s.componentPath,
        'reset_component': s.resetComponent,
        'storage_key': s.storageKey,
        'create_problem_task': s.createProblemTask,
        'problem_direction_uuid': s.problemDirectionUuid,
        'problem_direction_name': s.problemDirectionName,
        'last_error_code': s.lastErrorCode,
        'fault_title': s.faultTitle,
      };

  static Scan? _decodeScan(Map<String, dynamic> map) {
    final resultStatus = map['result_status'];
    if (resultStatus is! String) return null;
    return Scan(
      files: (map['files'] as List?)?.cast<String>(),
      periodicTaskUuid: map['periodic_task_uuid'] as String?,
      equipmentUuid: map['equipment_uuid'] as String?,
      resultStatus: resultStatus,
      comment: map['comment'] as String?,
      faultUuid: map['fault_uuid'] as String?,
      isOtherFault: map['is_other_fault'] as bool?,
      taskUuid: map['task_uuid'] as String?,
      priority: map['priority'] as String?,
      createdAt: map['created_at'] as String?,
      closedAt: map['closed_at'] as String?,
      actualConsumptions: map['actual_consumptions'] as String?,
      consumptionNames: map['consumption_names'] as String?,
      lastError: map['last_error'] as String?,
      lastShortages: map['last_shortages'] as String?,
      eventId: map['event_id'] as String?,
      usageKeys: (map['usage_keys'] as List?)?.cast<String>(),
      usageUpdates: map['usage_updates'] as String?,
      reviewRevision: (map['review_revision'] as num?)?.toInt(),
      ownerUuid: map['owner_uuid'] as String?,
      ownerServer: map['owner_server'] as String?,
      taskTitle: map['task_title'] as String?,
      equipmentName: map['equipment_name'] as String?,
      waitsForUsage: map['waits_for_usage'] as bool?,
      componentUuid: map['component_uuid'] as String?,
      componentPath: map['component_path'] as String?,
      resetComponent: map['reset_component'] == true,
      storageKey: map['storage_key'] as String?,
      createProblemTask: map['create_problem_task'] == true,
      problemDirectionUuid: map['problem_direction_uuid'] as String?,
      problemDirectionName: map['problem_direction_name'] as String?,
      lastErrorCode: map['last_error_code'] as String?,
      faultTitle: map['fault_title'] as String?,
    );
  }
}

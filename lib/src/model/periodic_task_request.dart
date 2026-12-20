import 'dart:convert';

import 'package:hive_ce/hive.dart';
import '../../global_state.dart';
import 'queue_owned.dart';

class PeriodicTaskRequest implements QueueOwned {
  final String equipmentUuid;
  final String? node;
  final String title;
  final String? description;
  final String periodicityRule;
  final List<int>? customRoleIds;
  final String nextDueAt;
  final Map<String, dynamic> params;
  final List<String>? photos;

  /// Постоянный ключ события — основа `Idempotency-Key` обоих запросов
  /// заявки ([createIdempotencyKey], [photosIdempotencyKey]). Создаётся
  /// вместе с записью и не меняется при повторах: потерянный ответ сервер
  /// узнаёт по ключу и вторую задачу не заводит. `null` — запись прошлой
  /// версии, ключ тогда выводится из [key].
  final String? eventId;

  /// Uuid задачи, уже созданной на сервере, — снимки ещё не приняты. Повтор
  /// такой записи создание пропускает и грузит только фото. В [key] не
  /// входит: запись остаётся под тем же ключом бокса.
  final String? serverUuid;

  /// Сервер отказал в создании задачи так, что фоновый повтор ответил бы тем
  /// же (404: оборудование чужого подразделения, пока сервер пускает к нему
  /// только сам осмотр). Запись остаётся в очереди с причиной; фоновая
  /// отправка её пропускает, а «Синхронизировать данные» и смена доступа
  /// снимают пометку и пробуют снова. `null` — не отклонена.
  final String? rejectedReason;

  /// Обходчик, поставивший заявку в очередь, — см. [Scan.ownerUuid]. Не
  /// `final`: перенос старых записей ставит его на месте. В [key] и [toJson]
  /// не входит.
  @override
  String? ownerUuid;

  /// Сервер, на который заявка должна уйти, — см. [Scan.ownerServer]. Не
  /// `final`: перенос старых записей ставит его на месте. Входит в [key], но
  /// не в [createIdempotencyKey].
  @override
  String? ownerServer;

  /// Компонент, на который создаётся задача «Проблема» (бэкенд `c5d685d`,
  /// поле `component_uuid` создания). `null` — всё оборудование. Входит в
  /// тело и в ключ создания, но не в [key] бокса.
  final String? componentUuid;

  /// Путь компонента [componentUuid] для показа.
  final String? componentPath;

  /// `eventId` осмотра «Другое», созданного вместе с этой заявкой. Нужен,
  /// чтобы после подтверждённой доставки осмотра отметить [linkedScanDelivered]
  /// и не обещать обходчику в диалоге удаления, что комментарий и фото уже
  /// на сервере, если осмотр на самом деле был отклонён или удалён из очереди.
  final String? linkedScanEventId;

  /// Связанный осмотр «Другое» гарантированно принят сервером (успешный
  /// `sendScan` либо `isScanAlreadyDelivered`).
  final bool linkedScanDelivered;

  bool get isRejected => rejectedReason != null;

  /// Ключ создания задачи. Сервер сверяет с ним и само тело запроса, поэтому
  /// [toJson] обязан давать одно и то же при каждом повторе.
  ///
  /// Без [eventId] (заявка прошлой версии) — от содержимого **без** владельца:
  /// ключ в боксе с владельцем стал другим ([key]), а этот обязан остаться
  /// прежним — иначе повтор после потерянного ответа создал бы на сервере
  /// вторую задачу.
  String get createIdempotencyKey =>
      eventId ?? 'problem-report-${_digest(withOwner: false)}';

  /// Ключ загрузки снимков — свой: у сервера это отдельная операция.
  String get photosIdempotencyKey => '$createIdempotencyKey:photos';

  /// Ключ записи в боксе. Владелец — в ключе, как у [Scan.key]: одинаковая
  /// заявка другого обходчика не должна лечь на место этой. Только если
  /// задан — у записей без владельца ключ прежний.
  String key() => _digest(withOwner: true);

  /// Ключ до привязки очередей к аккаунту — без владельца, см.
  /// [Scan.legacyKey].
  String legacyKey() => _digest(withOwner: false);

  String _digest({required bool withOwner}) {
    final owner = ownerUuid;
    final server = ownerServer;
    return GlobalState.digest(jsonEncode({
      'equipment_uuid': equipmentUuid,
      'node': node,
      'title': title,
      'description': description,
      'periodicity_rule': periodicityRule,
      'custom_role_ids': customRoleIds,
      'next_due_at': nextDueAt,
      'params': params,
      'photos': photos,
      if (withOwner && owner != null && owner.isNotEmpty) 'owner_uuid': owner,
      if (withOwner && server != null && server.isNotEmpty)
        'owner_server': server,
    }));
  }

  @override
  String toString() {
    return "PeriodicTaskRequest(title: $title, equipmentUuid: $equipmentUuid)";
  }

  PeriodicTaskRequest({
    required this.equipmentUuid,
    this.node,
    required this.title,
    this.description,
    required this.periodicityRule,
    this.customRoleIds,
    required this.nextDueAt,
    required this.params,
    required this.photos,
    this.eventId,
    this.serverUuid,
    this.rejectedReason,
    this.ownerUuid,
    this.ownerServer,
    this.componentUuid,
    this.componentPath,
    this.linkedScanEventId,
    this.linkedScanDelivered = false,
  });

  /// Та же заявка, уже созданная на сервере под [uuid].
  PeriodicTaskRequest withServerUuid(String uuid) => PeriodicTaskRequest(
        equipmentUuid: equipmentUuid,
        node: node,
        title: title,
        description: description,
        periodicityRule: periodicityRule,
        customRoleIds: customRoleIds,
        nextDueAt: nextDueAt,
        params: params,
        photos: photos,
        eventId: eventId,
        serverUuid: uuid,
        rejectedReason: rejectedReason,
        ownerUuid: ownerUuid,
        ownerServer: ownerServer,
        componentUuid: componentUuid,
        componentPath: componentPath,
        linkedScanEventId: linkedScanEventId,
        linkedScanDelivered: linkedScanDelivered,
      );

  /// Та же заявка с пометкой отказа [reason]; `null` — пометка снята.
  PeriodicTaskRequest withRejection(String? reason) => PeriodicTaskRequest(
        equipmentUuid: equipmentUuid,
        node: node,
        title: title,
        description: description,
        periodicityRule: periodicityRule,
        customRoleIds: customRoleIds,
        nextDueAt: nextDueAt,
        params: params,
        photos: photos,
        eventId: eventId,
        serverUuid: serverUuid,
        rejectedReason: reason,
        ownerUuid: ownerUuid,
        ownerServer: ownerServer,
        componentUuid: componentUuid,
        componentPath: componentPath,
        linkedScanEventId: linkedScanEventId,
        linkedScanDelivered: linkedScanDelivered,
      );

  /// Та же заявка с подтверждённой доставкой связанного осмотра «Другое».
  PeriodicTaskRequest withLinkedScanDelivered() => PeriodicTaskRequest(
        equipmentUuid: equipmentUuid,
        node: node,
        title: title,
        description: description,
        periodicityRule: periodicityRule,
        customRoleIds: customRoleIds,
        nextDueAt: nextDueAt,
        params: params,
        photos: photos,
        eventId: eventId,
        serverUuid: serverUuid,
        rejectedReason: rejectedReason,
        ownerUuid: ownerUuid,
        ownerServer: ownerServer,
        componentUuid: componentUuid,
        componentPath: componentPath,
        linkedScanEventId: linkedScanEventId,
        linkedScanDelivered: true,
      );

  /// Та же заявка без компонента — на всё оборудование: компонент отключили
  /// или удалили, пока она ждала связи, и обходчик выбрал «Создать на всё
  /// оборудование» (ревью и решение 02.12.2026, вариант А). Ключ события —
  /// новый [eventId]: тело другое, а сервер сверяет ключ с телом. Пометка
  /// отказа снята.
  PeriodicTaskRequest withoutComponent(String eventId) => PeriodicTaskRequest(
        equipmentUuid: equipmentUuid,
        node: node,
        title: title,
        description: description,
        periodicityRule: periodicityRule,
        customRoleIds: customRoleIds,
        nextDueAt: nextDueAt,
        params: params,
        photos: photos,
        eventId: eventId,
        serverUuid: serverUuid,
        ownerUuid: ownerUuid,
        ownerServer: ownerServer,
        linkedScanEventId: linkedScanEventId,
        linkedScanDelivered: linkedScanDelivered,
      );

  // "equipment_uuid": "3fa85f64-5717-4562-b3fc-2c963f66afa6",
  // "node": "string",
  // "title": "string",
  // "description": "string",
  // "periodicity_rule": "once",
  // "params": {
  // "target_type": "ad_hoc",
  // "result_status": "open",
  // "priority": "low"
  // }

  Map<String, dynamic> toJson() {
    return {
      'equipment_uuid': equipmentUuid,
      if (node != null) 'node': node,
      'title': title,
      if (description != null) 'description': description,
      'periodicity_rule': periodicityRule,
      // if (customRoleIds != null && customRoleIds!.isNotEmpty)
      //   'custom_role_ids': customRoleIds,
      // 'next_due_at': nextDueAt,
      'params': params,
      if (componentUuid != null) 'component_uuid': componentUuid,
    };
  }
}

class PeriodicTaskRequestAdapter extends TypeAdapter<PeriodicTaskRequest> {
  @override
  final int typeId = 20;

  @override
  PeriodicTaskRequest read(BinaryReader reader) {
    return PeriodicTaskRequest(
      equipmentUuid: reader.read(),
      node: reader.read(),
      title: reader.read(),
      description: reader.read(),
      periodicityRule: reader.read(),
      customRoleIds: reader.read()?.cast<int>(),
      nextDueAt: reader.read(),
      params: Map<String, dynamic>.from(reader.read()),
      photos: (reader.read() as List?)?.cast<String>(),
      // Поля добавлены позже — у записей прошлой версии их нет. Объект
      // верхнего уровня (свой бокс), поэтому дочитать конец записи безопасно.
      eventId: reader.availableBytes > 0 ? reader.read() as String? : null,
      serverUuid: reader.availableBytes > 0 ? reader.read() as String? : null,
      rejectedReason:
          reader.availableBytes > 0 ? reader.read() as String? : null,
      ownerUuid: reader.availableBytes > 0 ? reader.read() as String? : null,
      ownerServer: reader.availableBytes > 0 ? reader.read() as String? : null,
      componentUuid:
          reader.availableBytes > 0 ? reader.read() as String? : null,
      componentPath:
          reader.availableBytes > 0 ? reader.read() as String? : null,
      linkedScanEventId:
          reader.availableBytes > 0 ? reader.read() as String? : null,
      linkedScanDelivered:
          reader.availableBytes > 0 ? reader.read() == true : false,
    );
  }

  @override
  void write(BinaryWriter writer, PeriodicTaskRequest obj) {
    writer.write(obj.equipmentUuid);
    writer.write(obj.node);
    writer.write(obj.title);
    writer.write(obj.description);
    writer.write(obj.periodicityRule);
    writer.write(obj.customRoleIds);
    writer.write(obj.nextDueAt);
    writer.write(obj.params);
    writer.write(obj.photos);
    writer.write(obj.eventId);
    writer.write(obj.serverUuid);
    writer.write(obj.rejectedReason);
    writer.write(obj.ownerUuid);
    writer.write(obj.ownerServer);
    writer.write(obj.componentUuid);
    writer.write(obj.componentPath);
    writer.write(obj.linkedScanEventId);
    writer.write(obj.linkedScanDelivered);
  }
}

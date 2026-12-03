import 'package:hive_ce/hive.dart';

import 'component_target.dart';
import 'server_decimal.dart';

/// Статусы ремонта. Значения совпадают с `RepairStatus` на сервере.
class RepairStatuses {
  RepairStatuses._();

  /// Запланирован: дата начала в будущем. Оборудование «В ремонт» не
  /// переводит — в «Открыт» его переводит сервер, когда дата наступит.
  static const String scheduled = 'scheduled';
  static const String open = 'open';
  static const String underReview = 'under_review';
  static const String closed = 'closed';

  static String displayName(String status) {
    switch (status) {
      case scheduled:
        return 'Запланирован';
      case open:
        return 'Открыт';
      case underReview:
        return 'На рассмотрении';
      case closed:
        return 'Закрыт';
    }
    return status;
  }
}

/// Длительность ремонта строкой — так же, как её собирает сервер
/// (`format_repair_duration` в `backend/schemas/repair.py`): без секунд,
/// нулевые дни и часы опускаются, «0 мин» — только если иначе пусто.
/// «2 дн 16 ч 4 мин», «45 мин». Отрицательная (часы телефона отстают от
/// сервера) — как ноль.
String formatRepairDuration(Duration value) {
  final totalMinutes = value.isNegative ? 0 : value.inMinutes;
  final days = totalMinutes ~/ (24 * 60);
  final hours = totalMinutes % (24 * 60) ~/ 60;
  final minutes = totalMinutes % 60;
  final parts = [
    if (days > 0) '$days дн',
    if (hours > 0) '$hours ч',
  ];
  if (minutes > 0 || parts.isEmpty) parts.add('$minutes мин');
  return parts.join(' ');
}

/// Действия над ремонтом из `allowed_actions` сервера. Значения совпадают с
/// `repair_allowed_actions` бэкенда (`backend/security/policies/repairs.py`);
/// здесь — только те, по которым что-то решает мобилка.
class RepairActions {
  RepairActions._();

  /// Взять свободный ремонт в работу.
  static const String claim = 'claim';

  /// Работать над своим ремонтом: комментарий, расход, фото.
  static const String execute = 'execute';

  /// Отправить на рассмотрение.
  static const String submitReview = 'submit_review';
}

/// Ремонт оборудования.
///
/// Одна модель обслуживает и список, и карточку: `GET /v1/repairs/` отдаёт
/// урезанный `RepairListSchema` (без комментария, расхода и фото), а
/// `GET /v1/repairs/{uuid}` — полный `RepairSchema`. Поэтому [fromJson]
/// терпимо относится к отсутствующим полям, а не требует их.
///
/// Вложенные объекты сервера разложены в плоские поля «uuid + название» —
/// как в [SparePart]: экрану нужны только подписи, а плоские поля экономят
/// рукописные адаптеры и typeId.
class Repair {
  final int id;
  final String uuid;
  final String status;
  final String equipmentUuid;
  final String equipmentName;
  final String? equipmentTypeModel;
  final String? consumptionNormUuid;
  final String? consumptionNormName;
  final DateTime createdAt;
  final DateTime startedAt;
  final DateTime? underReviewAt;
  final DateTime? completedAt;

  /// Готовая строка вида «2 дн 16 ч 4 мин» — её собирает сервер. Показывать
  /// через [durationAt]: у открытого ремонта эта строка устаревает.
  final String? duration;

  final String? comment;
  final String? responsibleUserUuid;
  final String? responsibleUserFullname;
  final String? responsibleRoleUuid;
  final String? responsibleRoleName;
  final List<RepairConsumption> actualConsumptions;
  final List<RepairPhoto> photos;

  /// Состав нормы расхода. Приходит вложенным в сам ремонт
  /// (`RepairSchema.consumption_norm.items`), поэтому «Заполнить из нормы»
  /// работает без дополнительного запроса — и в том числе без сети.
  final List<RepairNormItem> normItems;

  /// Подробности ремонта известны: запись пришла из `GET /v1/repairs/{uuid}`,
  /// а не из списка.
  ///
  /// Различать обязательно. `RepairListSchema` не содержит ни `comment`, ни
  /// `actual_consumptions`, ни `photos`, ни состава нормы — [fromJson]
  /// подставляет вместо них пустые значения, и «поле не пришло» становится
  /// неотличимо от «на сервере пусто».
  ///
  /// Из-за этого офлайн получался обманчивым: карточка ремонта «На
  /// рассмотрении» рисовалась целиком по кэшу, а блок фактического расхода
  /// был пуст с подписью «Расход не указан — списания со склада не будет»,
  /// хотя на сервере расход есть. Правки в блоке при этом недоступны, и
  /// обходчику оставалось поверить, что расход потерян.
  final bool detailsLoaded;

  /// Что сервер разрешает текущему пользователю с этим ремонтом
  /// ([RepairActions]). Считается теми же правилами политики, что и сами
  /// изменения: право, свой ли ремонт, статус, направление, подразделение —
  /// повторять их на телефоне не нужно.
  ///
  /// `null` — неизвестно: сервер прошлой версии, запись кэша прошлой версии
  /// или черновик. Тогда кнопки решаются по-старому, по праву роли и
  /// исполнителю (`repairWorkBlock`). Сервер всё равно перепроверяет каждое
  /// действие.
  final List<String>? allowedActions;

  /// Путь целевого компонента строкой (`'Блок › Узел'`). `null` — ремонт на
  /// всё оборудование либо запись кэша прошлой версии.
  final String? targetPath;

  /// Тип целевого компонента (`'block'` или `'node'`, из `target.kind`).
  /// Нужен для иконки в карточке оборудования ремонта; `null` — ремонт на всё
  /// оборудование либо запись кэша прошлой версии.
  final String? targetKind;

  /// UUID целевого компонента (`target.component_uuid`, бэкенд `f4ed865`).
  /// Нужен для сверки версии с `edit-state` перед принятием ETag (`If-Match`):
  /// без него перепривязка компонента администратором между `GET` карточки и
  /// `GET edit-state` считалась бы «версия совпала».
  final String? targetComponentUuid;

  Repair({
    required this.id,
    required this.uuid,
    required this.status,
    required this.equipmentUuid,
    required this.equipmentName,
    this.equipmentTypeModel,
    this.consumptionNormUuid,
    this.consumptionNormName,
    required this.createdAt,
    required this.startedAt,
    this.underReviewAt,
    this.completedAt,
    this.duration,
    this.comment,
    this.responsibleUserUuid,
    this.responsibleUserFullname,
    this.responsibleRoleUuid,
    this.responsibleRoleName,
    this.actualConsumptions = const [],
    this.photos = const [],
    this.normItems = const [],
    this.detailsLoaded = false,
    this.allowedActions,
    this.targetPath,
    this.targetKind,
    this.targetComponentUuid,
  });

  /// Разрешено ли действие [action]. `null` — сервер не сказал
  /// ([allowedActions]).
  bool? allows(String action) => allowedActions?.contains(action);

  bool get isScheduled => status == RepairStatuses.scheduled;

  bool get isOpen => status == RepairStatuses.open;

  bool get isUnderReview => status == RepairStatuses.underReview;

  bool get isClosed => status == RepairStatuses.closed;

  /// Активный ремонт — открытый или отправленный на рассмотрение: он держит
  /// оборудование «В ремонте» и запирает смену его состояния. Запланированный
  /// сюда не входит — до даты начала оборудование он не трогает.
  bool get isActive => isOpen || isUnderReview;

  /// Незакрытый ремонт — запланированный или активный. Именно их приложение
  /// держит в офлайн-кэше; закрытые тянутся с сервера по запросу.
  ///
  /// Раньше кэш держал «активные», и запланированные выбрасывались из него
  /// при каждой синхронизации — обходчик их не видел вовсе.
  bool get isUnfinished => isScheduled || isActive;

  /// Длительность ремонта для показа на момент [now].
  ///
  /// У открытого ремонта сервер (с `ce8525e`) считает длительность до
  /// момента своего ответа. А ремонт приходит в кэш только когда меняется —
  /// строка застыла бы на последней синхронизации: ремонт идёт третий день,
  /// а карточка показывает «2 ч 15 мин», без связи тем более. Поэтому её
  /// считаем здесь, от [startedAt], в том же формате, что сервер. На
  /// рассмотрении и закрытый — строка сервера: она уже не меняется.
  ///
  /// Черновику (`id == 0`, на сервере ремонта ещё нет) длительность не
  /// показываем, как и раньше. Запланированному — тоже: он ещё не начался, а
  /// сервер с будущей датой начала присылает «0 мин».
  String? durationAt(DateTime now) {
    if (isScheduled) return null;
    if (isOpen && id > 0) {
      return formatRepairDuration(now.difference(startedAt));
    }
    return duration;
  }

  /// Ремонт назначен на должность, но исполнителя ещё нет — такой может
  /// взять в работу любой обходчик подходящей роли (этап 4).
  bool get isUnassigned =>
      (responsibleUserUuid == null || responsibleUserUuid!.isEmpty) &&
      responsibleRoleUuid != null;

  static DateTime? _parseDate(dynamic value) {
    if (value is! String || value.isEmpty) return null;
    return DateTime.tryParse(value);
  }

  factory Repair.fromJson(Map<String, dynamic> json) {
    final equipment = json['equipment'] as Map<String, dynamic>?;
    final norm = json['consumption_norm'] as Map<String, dynamic>?;
    final user = json['responsible_user'] as Map<String, dynamic>?;
    final role = json['responsible_role'] as Map<String, dynamic>?;
    final target = ComponentTarget.fromJson(json['target']);
    final startedAt = _parseDate(json['started_at']);
    final createdAt = _parseDate(json['created_at']);
    return Repair(
      id: json['id'] as int,
      uuid: json['uuid'] as String,
      status: json['status'] as String,
      equipmentUuid: equipment?['uuid'] as String? ?? '',
      equipmentName: equipment?['name'] as String? ?? '',
      equipmentTypeModel: equipment?['type_model'] as String?,
      consumptionNormUuid: norm?['uuid'] as String?,
      consumptionNormName: norm?['name'] as String?,
      // Даты обязательны на сервере, но подставляем запасной вариант вместо
      // падения: одна кривая запись не должна ронять разбор всего списка.
      createdAt: createdAt ?? startedAt ?? DateTime.now().toUtc(),
      startedAt: startedAt ?? createdAt ?? DateTime.now().toUtc(),
      underReviewAt: _parseDate(json['under_review_at']),
      completedAt: _parseDate(json['completed_at']),
      duration: json['duration'] as String?,
      comment: json['comment'] as String?,
      responsibleUserUuid: user?['uuid'] as String?,
      responsibleUserFullname: user?['fullname'] as String?,
      responsibleRoleUuid: role?['uuid'] as String?,
      responsibleRoleName: role?['name'] as String?,
      actualConsumptions: (json['actual_consumptions'] as List<dynamic>?)
              ?.map((item) =>
                  RepairConsumption.fromJson(item as Map<String, dynamic>))
              .toList() ??
          const [],
      photos: (json['photos'] as List<dynamic>?)
              ?.map(
                  (item) => RepairPhoto.fromJson(item as Map<String, dynamic>))
              .toList() ??
          const [],
      normItems: (norm?['items'] as List<dynamic>?)
              ?.map((item) =>
                  RepairNormItem.fromJson(item as Map<String, dynamic>))
              .toList() ??
          const [],
      // По наличию ключа, а не по его значению: пустой `actual_consumptions`
      // в полном ответе — это честное «расхода нет», а отсутствие ключа —
      // «эта схема про расход не рассказывает». Значения у них одинаковые,
      // смысл противоположный.
      detailsLoaded: json.containsKey('actual_consumptions'),
      // По наличию ключа: сервер прошлой версии поля не присылает, и это
      // «неизвестно», а не «ничего нельзя».
      allowedActions: _parseActions(json['allowed_actions']),
      targetPath: target?.pathLabel,
      targetKind: target?.isComponent == true ? target!.kind : null,
      targetComponentUuid:
          target?.isComponent == true ? target!.componentUuid : null,
    );
  }

  static List<String>? _parseActions(dynamic value) => value is List
      ? [
          for (final item in value)
            if (item is String) item
        ]
      : null;

  /// Совпадают ли два списка фактического расхода ЗИП по позициям и количествам.
  ///
  /// Используется для отличия нетронутого серверного расхода от локально
  /// добавленного/изменённого (например, когда у роли сняли право на ЗИП,
  /// а обходчик меняет только комментарий).
  static bool sameConsumptions(
    List<RepairConsumption> a,
    List<RepairConsumption> b,
  ) {
    if (a.length != b.length) return false;
    final mapA = <String, double>{};
    for (final item in a) {
      mapA[item.sparePartUuid] = (mapA[item.sparePartUuid] ?? 0) + item.quantity;
    }
    final mapB = <String, double>{};
    for (final item in b) {
      mapB[item.sparePartUuid] = (mapB[item.sparePartUuid] ?? 0) + item.quantity;
    }
    if (mapA.length != mapB.length) return false;
    for (final entry in mapA.entries) {
      final other = mapB[entry.key];
      if (other == null || (entry.value - other).abs() > 1e-6) return false;
    }
    return true;
  }

  /// Дополняет запись из списка подробностями, которые список не отдаёт.
  ///
  /// `GET /v1/repairs/` присылает `RepairListSchema` — без комментария,
  /// расхода, фото и состава нормы. Фоновая синхронизация раскладывает эти
  /// записи в кэш и **затирала** ими же карточку, прочитанную целиком: стоило
  /// открыть ремонт онлайн, а через минуту пройти синхронизации — и расход из
  /// кэша исчезал. Дальше без связи карточка показывала пустой блок расхода.
  ///
  /// Двусмысленности здесь нет: в этот метод приходит только запись из
  /// списка, поэтому её пустые подробности всегда означают «не знаю», а не
  /// «пусто».
  ///
  /// Состав нормы переносим, только если норма не сменилась: иначе к новой
  /// норме прицепился бы состав старой.
  Repair withDetailsFrom(Repair? cached) {
    if (cached == null || !cached.detailsLoaded) return this;
    final sameNorm = cached.consumptionNormUuid == consumptionNormUuid;
    return Repair(
      id: id,
      uuid: uuid,
      status: status,
      equipmentUuid: equipmentUuid,
      equipmentName: equipmentName,
      equipmentTypeModel: equipmentTypeModel,
      consumptionNormUuid: consumptionNormUuid,
      consumptionNormName: consumptionNormName,
      createdAt: createdAt,
      startedAt: startedAt,
      underReviewAt: underReviewAt,
      completedAt: completedAt,
      duration: duration,
      responsibleUserUuid: responsibleUserUuid,
      responsibleUserFullname: responsibleUserFullname,
      responsibleRoleUuid: responsibleRoleUuid,
      responsibleRoleName: responsibleRoleName,
      // Подробности — из кэша: свежее них у списка ничего нет.
      comment: cached.comment,
      actualConsumptions: cached.actualConsumptions,
      photos: cached.photos,
      normItems: sameNorm ? cached.normItems : const [],
      detailsLoaded: true,
      // Разрешения — из списка: он отдаёт их так же, как карточка, и они
      // свежее кэша.
      allowedActions: allowedActions,
      // Целевой компонент приходит и в списке, и в карточке — берём свежий
      // из ответа, т.к. администратор мог перепривязать ремонт.
      targetPath: targetPath,
      targetKind: targetKind,
      targetComponentUuid: targetComponentUuid,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is Repair && runtimeType == other.runtimeType && uuid == other.uuid;

  @override
  int get hashCode => uuid.hashCode;
}

/// Позиция фактического расхода ЗИП в ремонте.
class RepairConsumption {
  final String sparePartUuid;
  final String sparePartName;
  final String? unitName;
  final double quantity;

  /// Плановое количество по норме. `null` — позиции нет в норме либо нормы
  /// у ремонта нет вовсе.
  final double? normQuantity;

  RepairConsumption({
    required this.sparePartUuid,
    required this.sparePartName,
    this.unitName,
    this.quantity = 0,
    this.normQuantity,
  });

  factory RepairConsumption.fromJson(Map<String, dynamic> json) {
    final sparePart = json['spare_part'] as Map<String, dynamic>?;
    final unit = sparePart?['unit'] as Map<String, dynamic>?;
    return RepairConsumption(
      sparePartUuid: sparePart?['uuid'] as String? ?? '',
      sparePartName: sparePart?['name'] as String? ?? '',
      unitName: unit?['name'] as String? ?? unit?['code'] as String?,
      quantity: parseServerDecimal(json['quantity']) ?? 0,
      normQuantity: parseServerDecimal(json['norm_quantity']),
    );
  }
}

/// Позиция состава нормы расхода: что и сколько положено по норме.
class RepairNormItem {
  final String sparePartUuid;
  final String sparePartName;
  final double quantity;

  RepairNormItem({
    required this.sparePartUuid,
    required this.sparePartName,
    this.quantity = 0,
  });

  factory RepairNormItem.fromJson(Map<String, dynamic> json) {
    final sparePart = json['spare_part'] as Map<String, dynamic>?;
    return RepairNormItem(
      sparePartUuid: sparePart?['uuid'] as String? ?? '',
      sparePartName: sparePart?['name'] as String? ?? '',
      quantity: parseServerDecimal(json['quantity']) ?? 0,
    );
  }
}

/// Фотография, приложенная к ремонту.
class RepairPhoto {
  final String uuid;
  final String url;
  final int? order;

  RepairPhoto({required this.uuid, required this.url, this.order});

  factory RepairPhoto.fromJson(Map<String, dynamic> json) {
    return RepairPhoto(
      uuid: json['uuid'] as String? ?? '',
      url: json['url'] as String? ?? '',
      order: json['order'] as int?,
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────
// Hive-адаптеры. Написаны руками: порядок чтения обязан совпадать с
// порядком записи, новое поле — только в конец write() и через try/catch
// в read(). typeId переиспользованию не подлежат.
// ─────────────────────────────────────────────────────────────────────────

class RepairAdapter extends TypeAdapter<Repair> {
  @override
  final int typeId = 23;

  @override
  Repair read(BinaryReader reader) {
    // Поля читаем по одному, а не прямо в аргументах конструктора: порядок
    // вычисления именованных аргументов в Dart совпадает с порядком записи,
    // но полагаться на это в формате хранения не стоит. Так же написан
    // `SparePartAdapter`. Здесь это ещё и необходимость: прочитанные
    // значения нужны, чтобы восстановить `detailsLoaded` у старых записей.
    final id = reader.read();
    final uuid = reader.read();
    final status = reader.read();
    final equipmentUuid = reader.read();
    final equipmentName = reader.read();
    final equipmentTypeModel = reader.read();
    final consumptionNormUuid = reader.read();
    final consumptionNormName = reader.read();
    final createdAt = reader.read();
    final startedAt = reader.read();
    final underReviewAt = reader.read();
    final completedAt = reader.read();
    final duration = reader.read();
    final comment = reader.read() as String?;
    final responsibleUserUuid = reader.read();
    final responsibleUserFullname = reader.read();
    final responsibleRoleUuid = reader.read();
    final responsibleRoleName = reader.read();
    final actualConsumptions = reader.read().cast<RepairConsumption>()
        as List<RepairConsumption>;
    final photos = reader.read().cast<RepairPhoto>() as List<RepairPhoto>;
    // Поля дописаны позже остальных, поэтому читаются последними и через
    // try/catch: в записях, сохранённых до их появления, их просто нет.
    final normItems = _readTrailingList<RepairNormItem>(reader);
    final detailsLoaded =
        _readDetailsLoaded(reader, comment, actualConsumptions, photos);
    final allowedActions = _readAllowedActions(reader);
    final targetPath = _readTrailingString(reader);
    final targetKind = _readTrailingString(reader);
    final targetComponentUuid = _readTrailingString(reader);
    return Repair(
      id: id,
      uuid: uuid,
      status: status,
      equipmentUuid: equipmentUuid,
      equipmentName: equipmentName,
      equipmentTypeModel: equipmentTypeModel,
      consumptionNormUuid: consumptionNormUuid,
      consumptionNormName: consumptionNormName,
      createdAt: createdAt,
      startedAt: startedAt,
      underReviewAt: underReviewAt,
      completedAt: completedAt,
      duration: duration,
      comment: comment,
      responsibleUserUuid: responsibleUserUuid,
      responsibleUserFullname: responsibleUserFullname,
      responsibleRoleUuid: responsibleRoleUuid,
      responsibleRoleName: responsibleRoleName,
      actualConsumptions: actualConsumptions,
      photos: photos,
      normItems: normItems,
      detailsLoaded: detailsLoaded,
      allowedActions: allowedActions,
      targetPath: targetPath,
      targetKind: targetKind,
      targetComponentUuid: targetComponentUuid,
    );
  }

  static String? _readTrailingString(BinaryReader reader) {
    try {
      final value = reader.read();
      return value is String ? value : null;
    } catch (_) {
      return null;
    }
  }

  /// Разрешения сервера — дописаны последними. У записей прошлой версии их
  /// нет: «неизвестно» (`null`), а не пустой список, иначе кнопки ремонта,
  /// закэшированного до обновления, заперлись бы до первой синхронизации.
  static List<String>? _readAllowedActions(BinaryReader reader) {
    try {
      final value = reader.read();
      return value is List ? value.cast<String>() : null;
    } catch (_) {
      return null;
    }
  }

  static List<T> _readTrailingList<T>(BinaryReader reader) {
    try {
      return reader.read().cast<T>();
    } catch (_) {
      return const [];
    }
  }

  /// Отметка «подробности известны» у записей, сохранённых до её появления.
  ///
  /// Поля в потоке нет, и честного ответа не существует. Восстанавливаем по
  /// содержимому: если в записи есть хоть что-то из того, чего список не
  /// отдаёт, — значит она пришла из полной схемы. Иначе считаем подробности
  /// незагруженными, и карточка честно скажет об этом вместо «расхода нет».
  ///
  /// Ошибиться в эту сторону безопасно: первая же удачная загрузка карточки
  /// перезапишет запись с настоящей отметкой.
  static bool _readDetailsLoaded(
    BinaryReader reader,
    String? comment,
    List<RepairConsumption> consumptions,
    List<RepairPhoto> photos,
  ) {
    try {
      return reader.read() as bool;
    } catch (_) {
      return consumptions.isNotEmpty ||
          photos.isNotEmpty ||
          (comment != null && comment.isNotEmpty);
    }
  }

  @override
  void write(BinaryWriter writer, Repair obj) {
    writer.write(obj.id);
    writer.write(obj.uuid);
    writer.write(obj.status);
    writer.write(obj.equipmentUuid);
    writer.write(obj.equipmentName);
    writer.write(obj.equipmentTypeModel);
    writer.write(obj.consumptionNormUuid);
    writer.write(obj.consumptionNormName);
    writer.write(obj.createdAt);
    writer.write(obj.startedAt);
    writer.write(obj.underReviewAt);
    writer.write(obj.completedAt);
    writer.write(obj.duration);
    writer.write(obj.comment);
    writer.write(obj.responsibleUserUuid);
    writer.write(obj.responsibleUserFullname);
    writer.write(obj.responsibleRoleUuid);
    writer.write(obj.responsibleRoleName);
    writer.write(obj.actualConsumptions);
    writer.write(obj.photos);
    writer.write(obj.normItems);
    // Новое поле — строго в конец: read() читает его так же, через try/catch.
    writer.write(obj.detailsLoaded);
    writer.write(obj.allowedActions);
    writer.write(obj.targetPath);
    writer.write(obj.targetKind);
    writer.write(obj.targetComponentUuid);
  }
}

class RepairNormItemAdapter extends TypeAdapter<RepairNormItem> {
  @override
  final int typeId = 26;

  @override
  RepairNormItem read(BinaryReader reader) {
    return RepairNormItem(
      sparePartUuid: reader.read(),
      sparePartName: reader.read(),
      quantity: reader.read(),
    );
  }

  @override
  void write(BinaryWriter writer, RepairNormItem obj) {
    writer.write(obj.sparePartUuid);
    writer.write(obj.sparePartName);
    writer.write(obj.quantity);
  }
}

class RepairConsumptionAdapter extends TypeAdapter<RepairConsumption> {
  @override
  final int typeId = 24;

  @override
  RepairConsumption read(BinaryReader reader) {
    return RepairConsumption(
      sparePartUuid: reader.read(),
      sparePartName: reader.read(),
      unitName: reader.read(),
      quantity: reader.read(),
      normQuantity: reader.read(),
    );
  }

  @override
  void write(BinaryWriter writer, RepairConsumption obj) {
    writer.write(obj.sparePartUuid);
    writer.write(obj.sparePartName);
    writer.write(obj.unitName);
    writer.write(obj.quantity);
    writer.write(obj.normQuantity);
  }
}

class RepairPhotoAdapter extends TypeAdapter<RepairPhoto> {
  @override
  final int typeId = 25;

  @override
  RepairPhoto read(BinaryReader reader) {
    return RepairPhoto(
      uuid: reader.read(),
      url: reader.read(),
      order: reader.read(),
    );
  }

  @override
  void write(BinaryWriter writer, RepairPhoto obj) {
    writer.write(obj.uuid);
    writer.write(obj.url);
    writer.write(obj.order);
  }
}

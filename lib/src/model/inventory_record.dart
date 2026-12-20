import 'package:hive_ce/hive.dart';

import '../utils/quantity_format.dart';

class InventoryRecord {
  final int id;
  final String uuid;
  final String name;
  final String? typeModel;
  final String? serialNumber;
  final String? location;
  final String? manufacturer;
  final String? quantity;
  final String? dateOfEntry;
  final String? description;
  final String imageData;
  final List<UsageParameter> usageParameters;
  final String? state;

  /// По оборудованию есть незакрытый ремонт — `open` или `under_review`.
  ///
  /// Считает сервер (`has_open_repair` с коммита `48ac528`), и это важно:
  /// приложение само знает только ремонты **своего** обходчика — их приносит
  /// `syncMyRepairs`. Если станок занял ремонт другого сотрудника, локально
  /// об этом узнать неоткуда, и обходчик упирался в отказ сервера уже после
  /// заполнения формы.
  ///
  /// `false` у записей, синхронизированных до появления поля, — тогда
  /// работает прежняя проверка по кэшу своих ремонтов.
  final bool hasOpenRepair;

  /// Помещение оборудования — uuid; [location] — только его название.
  ///
  /// Подразделение оборудования сервер определяет **через помещение**. С
  /// сервером прошлой версии, где [divisionUuid] не приходит, мобилка по
  /// нему отличает своё оборудование от чужого (`isMyEquipment`). `null` —
  /// помещения нет или запись сохранена прошлой версией (её поправит
  /// ближайшая полная сверка справочника).
  final String? locationUuid;

  /// Подразделение оборудования — uuid из `division` элемента справочника
  /// (бэкенд `06b145f`). Сервер отдаёт его прямо, и «своё» мобилка теперь
  /// определяет по нему, а не через помещения (`isMyEquipment`).
  ///
  /// Три состояния, потому что сервер прошлой версии поля не присылает:
  /// - `null` — поля не было (старый сервер или запись прошлой версии):
  ///   своё определяем по-старому, через [locationUuid];
  /// - `''` — сервер прислал `division: null`: подразделения нет, оборудование
  ///   ни к одному не относится;
  /// - uuid подразделения.
  final String? divisionUuid;

  /// Сервер прислал поле `division` ([divisionUuid] не `null`).
  bool get hasDivisionField => divisionUuid != null;

  /// Оборудование в общем помещении: обычное помещение без подразделения
  /// сервер считает доступным всем (бэкенд `65ef960`), и для обходчика оно
  /// своё (`isMyEquipment`). Отдельным признаком, потому что `division: null`
  /// бывает и у склада без подразделения, и у оборудования без помещения —
  /// они общими не считаются. `false` и у записей прошлой версии: их поправит
  /// разовая полная сверка справочника.
  final bool sharedLocation;

  /// Незакрытые ремонты оборудования по статусам — по **всем** службам, без
  /// удалённых (`unfinished_repairs`, бэкенд `8a88247`; обновляется и
  /// событием `equipment_changed`). `null` — неизвестно: сервер прошлой
  /// версии или запись кэша до появления полей.
  ///
  /// Нужны без сети: кэш ремонтов знает только свои, а эти числа — сколько их
  /// всего ([unfinishedRepairsTotal]).
  final int? unfinishedScheduled;
  final int? unfinishedOpen;
  final int? unfinishedUnderReview;

  /// Всего незакрытых ремонтов. `null` — счётчиков нет.
  int? get unfinishedRepairsTotal => unfinishedOpen == null
      ? null
      : (unfinishedScheduled ?? 0) +
          unfinishedOpen! +
          (unfinishedUnderReview ?? 0);

  String get descriptionText {
    final List<String> parts = [];
    parts.add('**Наименование оборудования**: $name');
    if (typeModel != null && typeModel!.isNotEmpty)
      parts.add('**Тип / модель**: $typeModel');
    if (serialNumber != null && serialNumber!.isNotEmpty)
      parts.add('**Серийный номер**: $serialNumber');
    if (location != null && location!.isNotEmpty)
      parts.add('**Местоположение**: $location');
    if (manufacturer != null && manufacturer!.isNotEmpty)
      parts.add('**Производитель**: $manufacturer');
    if (description != null && description!.isNotEmpty)
      parts.add('**Описание**: $description');
    return parts.join('\n\n');
  }

  String get descriptionTextSimple {
    final List<String> parts = [];
    parts.add('$name');

    // if (state != null && state!.isNotEmpty) {
    //   // Получаем название состояния из dataProvider
    //   final stateName = GlobalState.dataProvider.getEquipmentStateName(state!);
    //   if (stateName != null && stateName.isNotEmpty) {
    //     parts.add('($stateName)');
    //   }
    //   // else {
    //   //   parts.add('**Состояние**: $state');
    //   // }
    // }

    return parts.join('\n');
  }

  const InventoryRecord({
    required this.id,
    required this.uuid,
    required this.name,
    required this.typeModel,
    required this.serialNumber,
    this.location = '',
    this.manufacturer,
    this.quantity,
    this.dateOfEntry,
    this.description,
    this.imageData = '',
    this.usageParameters = const [],
    this.state,
    this.hasOpenRepair = false,
    this.locationUuid,
    this.divisionUuid,
    this.unfinishedScheduled,
    this.unfinishedOpen,
    this.unfinishedUnderReview,
    this.sharedLocation = false,
  });

  InventoryRecord copyWith({
    int? id,
    String? uuid,
    String? name,
    String? typeModel,
    String? serialNumber,
    String? location,
    String? manufacturer,
    String? quantity,
    String? dateOfEntry,
    String? description,
    String? imageData,
    List<UsageParameter>? usageParameters,
    String? state,
    bool? hasOpenRepair,
    String? locationUuid,
    String? divisionUuid,
    int? unfinishedScheduled,
    int? unfinishedOpen,
    int? unfinishedUnderReview,
    bool? sharedLocation,
    // `state: null` значит «не менять» — снять состояние им нельзя. Снимает
    // этот флаг: событие `equipment_changed` с `state: null` после закрытия
    // последнего ремонта, когда прежнего состояния не было.
    bool clearState = false,
  }) {
    return InventoryRecord(
      id: id ?? this.id,
      uuid: uuid ?? this.uuid,
      name: name ?? this.name,
      typeModel: typeModel ?? this.typeModel,
      serialNumber: serialNumber ?? this.serialNumber,
      location: location ?? this.location,
      manufacturer: manufacturer ?? this.manufacturer,
      quantity: quantity ?? this.quantity,
      dateOfEntry: dateOfEntry ?? this.dateOfEntry,
      description: description ?? this.description,
      imageData: imageData ?? this.imageData,
      usageParameters: usageParameters ?? this.usageParameters,
      state: clearState ? null : state ?? this.state,
      // Параметра с этим именем в сигнатуре не было, и выражение сравнивало
      // поле само с собой — анализатор ругался `dead_null_aware_expression`.
      // Признак при этом сохранялся, так что данные не страдали, но строка
      // выглядела рабочей передачей аргумента, а `copyWith` признак открытого
      // ремонта менять не умел, хотя по виду должен.
      hasOpenRepair: hasOpenRepair ?? this.hasOpenRepair,
      locationUuid: locationUuid ?? this.locationUuid,
      divisionUuid: divisionUuid ?? this.divisionUuid,
      unfinishedScheduled: unfinishedScheduled ?? this.unfinishedScheduled,
      unfinishedOpen: unfinishedOpen ?? this.unfinishedOpen,
      unfinishedUnderReview:
          unfinishedUnderReview ?? this.unfinishedUnderReview,
      sharedLocation: sharedLocation ?? this.sharedLocation,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is InventoryRecord &&
          runtimeType == other.runtimeType &&
          uuid == other.uuid;

  @override
  int get hashCode => uuid.hashCode;

  String getQRValue() {
    return '{"uuid": "$uuid", "name": "$name"}';
  }

  @override
  String toString() {
    return "$id, $uuid, $name, $typeModel, $serialNumber, $location";
  }

  /// Счётчик [status] из `unfinished_repairs` ответа сервера или события
  /// `equipment_changed`. `null` — счётчиков нет (сервер прошлой версии).
  static int? unfinishedCount(Map<String, dynamic> json, String status) {
    final counts = json['unfinished_repairs'];
    if (counts is! Map) return null;
    final value = counts[status];
    return value is num ? value.toInt() : 0;
  }

  /// Элемент справочника — оборудование в общем помещении
  /// ([sharedLocation]): поле `division` пришло пустым, а помещение есть и оно
  /// не склад. То же условие у сервера — `Equipment.shared_location`, само
  /// это поле в ответ не входит. Нет ключа `division` — сервер прошлой версии.
  static bool isSharedLocation(Map<String, dynamic> json) {
    if (!json.containsKey('division') || json['division'] != null) return false;
    final location = json['location'];
    return location is Map && location['location_type'] == 'standard';
  }

  factory InventoryRecord.fromJson(Map<String, dynamic> json) {
    return switch (json) {
      {
        'id': int id,
        'uuid': String uuid,
        'name': String name,
        'type_model': String? typeModel,
        'serial_number': String? serialNumber,
      } =>
        InventoryRecord(
          id: id,
          uuid: uuid,
          name: name,
          typeModel: typeModel,
          serialNumber: serialNumber,
          location: (json['location']?['name'] as String?) ?? '',
          manufacturer: json['manufacturer'] as String?,
          quantity: json['quantity'] as String?,
          dateOfEntry: json['date_of_entry'] as String?,
          description: json['description'] as String?,
          imageData: (json['photos'] as List<dynamic>?)?.isNotEmpty == true
              ? json['photos']![0]['url'] as String
              : '',
          usageParameters: (json['usage_parameters'] as List<dynamic>?)
                  ?.map(
                      (e) => UsageParameter.fromJson(e as Map<String, dynamic>))
                  .toList() ??
              const [],
          state: json['state'] as String?,
          hasOpenRepair: json['has_open_repair'] as bool? ?? false,
          locationUuid: json['location']?['uuid'] as String?,
          // Ключа нет — сервер прошлой версии (`null`); есть, но `null` —
          // подразделения нет (`''`). См. [divisionUuid].
          divisionUuid: json.containsKey('division')
              ? (json['division']?['uuid'] as String? ?? '')
              : null,
          unfinishedScheduled: unfinishedCount(json, 'scheduled'),
          unfinishedOpen: unfinishedCount(json, 'open'),
          unfinishedUnderReview: unfinishedCount(json, 'under_review'),
          sharedLocation: isSharedLocation(json),
        ),
      _ => throw const FormatException('Failed to load InventoryRecord.'),
    };
  }
}

class InventoryAdapter extends TypeAdapter<InventoryRecord> {
  @override
  final int typeId = 1;

  @override
  InventoryRecord read(BinaryReader reader) {
    return InventoryRecord(
      id: reader.read(),
      uuid: reader.read(),
      name: reader.read(),
      typeModel: reader.read(),
      serialNumber: reader.read(),
      location: reader.read(),
      manufacturer: reader.read(),
      quantity: reader.read(),
      dateOfEntry: reader.read(),
      description: reader.read(),
      imageData: reader.read(),
      usageParameters: reader.read().cast<UsageParameter>(),
      state: reader.read(),
      // Новое поле — строго в конец и под try/catch: записи, сохранённые до
      // его появления, его не содержат.
      hasOpenRepair: _readTrailingBool(reader),
      locationUuid: _readTrailingString(reader),
      divisionUuid: _readTrailingString(reader),
      // Счётчики незакрытых ремонтов — у записей до бэкенда `8a88247` их нет.
      unfinishedScheduled: _readTrailingInt(reader),
      unfinishedOpen: _readTrailingInt(reader),
      unfinishedUnderReview: _readTrailingInt(reader),
      // Общее помещение — у записей до бэкенда `65ef960` признака нет.
      sharedLocation: _readTrailingBool(reader),
    );
  }

  static int? _readTrailingInt(BinaryReader reader) {
    try {
      return reader.read() as int?;
    } catch (_) {
      return null;
    }
  }

  /// Строковое поле в хвосте записи. `null`, если его там нет — запись
  /// сохранена до его появления.
  static String? _readTrailingString(BinaryReader reader) {
    try {
      return reader.read() as String?;
    } catch (_) {
      return null;
    }
  }

  /// Читает необязательное поле в хвосте записи. `false`, если его там нет.
  static bool _readTrailingBool(BinaryReader reader) {
    try {
      return reader.read() as bool? ?? false;
    } catch (_) {
      return false;
    }
  }

  @override
  void write(BinaryWriter writer, InventoryRecord obj) {
    writer.write(obj.id);
    writer.write(obj.uuid);
    writer.write(obj.name);
    writer.write(obj.typeModel);
    writer.write(obj.serialNumber);
    writer.write(obj.location);
    writer.write(obj.manufacturer);
    writer.write(obj.quantity);
    writer.write(obj.dateOfEntry);
    writer.write(obj.description);
    writer.write(obj.imageData);
    writer.write(obj.usageParameters);
    writer.write(obj.state);
    writer.write(obj.hasOpenRepair);
    writer.write(obj.locationUuid);
    writer.write(obj.divisionUuid);
    writer.write(obj.unfinishedScheduled);
    writer.write(obj.unfinishedOpen);
    writer.write(obj.unfinishedUnderReview);
    writer.write(obj.sharedLocation);
  }
}

class MaintenanceRoleAdapter extends TypeAdapter<MaintenanceRole> {
  @override
  final int typeId = 19;

  @override
  MaintenanceRole read(BinaryReader reader) {
    return MaintenanceRole(
      uuid: reader.read(),
      name: reader.read(),
    );
  }

  @override
  void write(BinaryWriter writer, MaintenanceRole obj) {
    writer.write(obj.uuid);
    writer.write(obj.name);
  }
}

class MaintenanceRole {
  final String uuid;
  final String name;

  const MaintenanceRole({
    required this.uuid,
    required this.name,
  });

  factory MaintenanceRole.fromJson(Map<String, dynamic> json) {
    return MaintenanceRole(
      uuid: json['uuid'] as String,
      name: json['name'] as String,
    );
  }
}

class UsageParameterAdapter extends TypeAdapter<UsageParameter> {
  @override
  final int typeId = 13;

  @override
  UsageParameter read(BinaryReader reader) {
    return UsageParameter(
      id: reader.read(),
      uuid: reader.read(),
      unitType: reader.read(),
      currentValue: reader.read(),
      prohibitDecrease: reader.read(),
      createMaintenanceTasks: reader.read(),
      lastMaintenanceValue: reader.read(),
      maintenanceInterval: reader.read(),
      nextMaintenanceValue: reader.read(),
      maintenanceRole: reader.read(),
    );
  }

  @override
  void write(BinaryWriter writer, UsageParameter obj) {
    writer.write(obj.id);
    writer.write(obj.uuid);
    writer.write(obj.unitType);
    writer.write(obj.currentValue);
    writer.write(obj.prohibitDecrease);
    writer.write(obj.createMaintenanceTasks);
    writer.write(obj.lastMaintenanceValue);
    writer.write(obj.maintenanceInterval);
    writer.write(obj.nextMaintenanceValue);
    writer.write(obj.maintenanceRole);
  }
}

class UsageParameter {
  final int id;
  final String uuid;
  final String unitType;
  double currentValue;
  final bool prohibitDecrease;
  final bool createMaintenanceTasks;
  final double? lastMaintenanceValue;
  final double? maintenanceInterval;
  final double? nextMaintenanceValue;
  final MaintenanceRole? maintenanceRole;

  /// Максимальное допустимое показание счётчика — совпадает с колонкой БД
  /// `Numeric(15, 2)` (`backend/schemas/numeric.py`).
  static const double maxUsageValue = 9999999999999.99;

  String? validate(value, {allowCurrentValue = false, double? minValue}) {
    if (value == null || value.isEmpty) {
      return 'Значение не может быть пустым';
    }
    // Запятая и точка равнозначны: поле наработки показывает значение с
    // запятой (`formatQuantity`), и вводят его так же — отвечать на это
    // «значение должно быть числом» нельзя.
    final parsed = parseQuantity(value);
    if (parsed == null || !parsed.isFinite) {
      return 'Значение должно быть числом';
    }
    if (parsed < 0) {
      return 'Значение не может быть отрицательным';
    }
    if (parsed > maxUsageValue) {
      return 'Значение слишком большое';
    }
    // Сервер хранит наработку с точностью до сотых. Лишний знак в составе
    // осмотра он отклоняет вместе с осмотром — лучше сказать сразу, чем
    // потом разбирать отказ на главной.
    final normalized = value.trim().replaceAll(',', '.');
    if (normalized.contains('e') || normalized.contains('E')) {
      return 'Значение должно быть обычным числом';
    }
    final fraction = normalized.split('.');
    if (fraction.length > 1 && fraction.last.length > 2) {
      return 'Не больше двух знаков после запятой';
    }
    final double v = parsed;
    final bool queuedHigher = minValue != null && minValue > currentValue;
    final double floor = queuedHigher ? minValue : currentValue;
    if (prohibitDecrease) {
      if (allowCurrentValue) {
        if (v < floor) {
          return queuedHigher
              ? 'Значение не может быть меньше введённого в очереди '
                  '(${formatQuantity(floor)})'
              : 'Значение должно быть больше текущего';
        }
      } else {
        if (v <= floor) {
          return queuedHigher
              ? 'Значение должно быть больше введённого в очереди '
                  '(${formatQuantity(floor)})'
              : 'Значение должно быть больше текущего';
        }
      }
    } else if (!allowCurrentValue && v == currentValue) {
      return 'Новое значение должно отличаться от текущего';
    }
    return null;
  }

  UsageParameter({
    required this.id,
    required this.uuid,
    required this.unitType,
    required this.currentValue,
    required this.prohibitDecrease,
    required this.createMaintenanceTasks,
    required this.lastMaintenanceValue,
    required this.maintenanceInterval,
    required this.nextMaintenanceValue,
    this.maintenanceRole,
  });

  factory UsageParameter.fromJson(Map<String, dynamic> json) {
    return UsageParameter(
      id: json['id'] as int,
      uuid: json['uuid'] as String,
      unitType: json['unit_type'] as String,
      currentValue: double.parse(json['current_value']),
      prohibitDecrease: json['prohibit_decrease'] as bool,
      createMaintenanceTasks: json['create_maintenance_tasks'] as bool,
      // lastMaintenanceValue: 0,
      // maintenanceInterval: 0,
      // nextMaintenanceValue: 0,
      lastMaintenanceValue: json['last_maintenance_value'] != null
          ? double.parse(json['last_maintenance_value'])
          : null,
      maintenanceInterval: json['maintenance_interval'] != null
          ? double.parse(json['maintenance_interval'])
          : null,
      nextMaintenanceValue: json['next_maintenance_value'] != null
          ? double.parse(json['next_maintenance_value'])
          : null,
      maintenanceRole: (json['maintenance_role'] is Map<String, dynamic>)
          ? MaintenanceRole.fromJson(
              json['maintenance_role'] as Map<String, dynamic>)
          : null,
    );
  }
}

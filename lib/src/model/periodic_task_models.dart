import 'package:hive_ce/hive.dart';

import 'component_target.dart';

class Equipment {
  final int id;
  final String uuid;
  final String name;
  final String? typeModel;

  Equipment({
    required this.id,
    required this.uuid,
    required this.name,
    required this.typeModel,
  });

  factory Equipment.fromJson(Map<String, dynamic> json) {
    return Equipment(
      id: json['id'] as int,
      uuid: json['uuid'] as String,
      name: json['name'] as String,
      typeModel: json['type_model'] as String?,
    );
  }
}

class EquipmentAdapter extends TypeAdapter<Equipment> {
  @override
  final int typeId = 8;

  @override
  Equipment read(BinaryReader reader) {
    return Equipment(
      id: reader.read(),
      uuid: reader.read(),
      name: reader.read(),
      typeModel: reader.read(),
    );
  }

  @override
  void write(BinaryWriter writer, Equipment obj) {
    writer.write(obj.id);
    writer.write(obj.uuid);
    writer.write(obj.name);
    writer.write(obj.typeModel);
  }
}

class CustomRole {
  final int id;
  final String name;
  final String? description;
  final bool isActive;

  CustomRole({
    required this.id,
    required this.name,
    this.description,
    required this.isActive,
  });

  factory CustomRole.fromJson(Map<String, dynamic> json) {
    return CustomRole(
      id: json['id'] as int,
      name: json['name'] as String,
      description: json['description'] as String?,
      isActive: json['is_active'] as bool,
    );
  }
}

class CustomRoleAdapter extends TypeAdapter<CustomRole> {
  @override
  final int typeId = 9;

  @override
  CustomRole read(BinaryReader reader) {
    return CustomRole(
      id: reader.read(),
      name: reader.read(),
      description: reader.read(),
      isActive: reader.read(),
    );
  }

  @override
  void write(BinaryWriter writer, CustomRole obj) {
    writer.write(obj.id);
    writer.write(obj.name);
    writer.write(obj.description);
    writer.write(obj.isActive);
  }
}

class Location {
  final int id;
  final String uuid;
  final String name;

  Location({
    required this.id,
    required this.uuid,
    required this.name,
  });

  factory Location.fromJson(Map<String, dynamic> json) {
    return Location(
      id: json['id'] as int,
      uuid: json['uuid'] as String,
      name: json['name'] as String,
    );
  }
}

class LocationAdapter extends TypeAdapter<Location> {
  @override
  final int typeId = 10;

  @override
  Location read(BinaryReader reader) {
    return Location(
      id: reader.read(),
      uuid: reader.read(),
      name: reader.read(),
    );
  }

  @override
  void write(BinaryWriter writer, Location obj) {
    writer.write(obj.id);
    writer.write(obj.uuid);
    writer.write(obj.name);
  }
}

class PeriodicTaskPhoto {
  final int id;
  final String uuid;
  final String url;
  final int order;

  PeriodicTaskPhoto({
    required this.id,
    required this.uuid,
    required this.url,
    required this.order,
  });

  factory PeriodicTaskPhoto.fromJson(Map<String, dynamic> json) {
    return PeriodicTaskPhoto(
      id: json['id'] as int,
      uuid: json['uuid'] as String,
      url: json['url'] as String,
      order: json['order'] as int,
    );
  }
}

class PeriodicTaskPhotoAdapter extends TypeAdapter<PeriodicTaskPhoto> {
  @override
  final int typeId = 21;

  @override
  PeriodicTaskPhoto read(BinaryReader reader) {
    return PeriodicTaskPhoto(
      id: reader.read(),
      uuid: reader.read(),
      url: reader.read(),
      order: reader.read(),
    );
  }

  @override
  void write(BinaryWriter writer, PeriodicTaskPhoto obj) {
    writer.write(obj.id);
    writer.write(obj.uuid);
    writer.write(obj.url);
    writer.write(obj.order);
  }
}

/// Подпись периодичности для UI: приоритет у серверного
/// `periodicity_rule_display` (`rule_display` в `feat/shifts`), кроме сырого
/// значения `'custom'`; при отсутствии — безопасный расчёт по `taskKind`,
/// `intervalValue` и `intervalUnit`.
String formatPeriodicityDisplay({
  required String periodicityRule,
  String? periodicityRuleDisplay,
  String taskKind = 'periodic',
  int? intervalValue,
  String? intervalUnit,
}) {
  final server = periodicityRuleDisplay?.trim() ?? '';
  final isGenericCustom = periodicityRule == 'custom' &&
      (server == 'custom' || server == 'По интервалу');
  final isGenericPpr =
      taskKind == 'ppr' && (server == 'once' || server == 'Однократно');
  if (server.isNotEmpty &&
      server != 'custom' &&
      !isGenericCustom &&
      !isGenericPpr) {
    return server;
  }
  if (taskKind == 'ppr') return 'Для ППР';
  if (periodicityRule == 'custom') {
    const units = {
      'hours': 'ч',
      'days': 'дн.',
      'weeks': 'нед.',
      'months': 'мес.',
      'years': 'г.',
    };
    final unit = intervalUnit == null ? null : units[intervalUnit];
    if (intervalValue != null && intervalValue > 0 && unit != null) {
      return 'Каждые $intervalValue $unit';
    }
    return 'По интервалу';
  }
  return periodicityRule;
}

class PeriodicTask {
  final int id;
  final String uuid;
  final Equipment equipment;
  final String? node;
  final String title;
  final String? description;
  final String periodicityRule;
  final String periodicityRuleDisplay;
  final List<CustomRole> customRoles;
  final DateTime? nextDueAt;
  final DateTime? lastRunAt;
  final bool isActive;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final List<PeriodicTaskPhoto> photos;

  /// Это задача технического обслуживания, а не обычная периодическая.
  ///
  /// Считает сервер (`PeriodicTask.is_maintenance`): по `target_type` в
  /// параметрах задачи, а для созданных до этого поля — по связке
  /// «параметр наработки + интервал периода + заголовок». Приложение раньше
  /// опознавало ТО само, по вхождению «Техническое обслуживание» в заголовок,
  /// и переименование задачи в админке эту догадку ломало.
  ///
  /// **В [PeriodicTaskAdapter] (typeId = 11) не пишется**, потому что этот
  /// объект вложен в [Task] и делит с ним бинарный поток: дописать поле в
  /// конец вложенного адаптера нельзя (лишний `read()` съел бы следующее поле
  /// родителя). Вместо этого флаг сохраняется отдельным trailing-полем в конце
  /// верхнеуровневого `TaskAdapter` и восстанавливается через
  /// [withMaintenance] при чтении из Hive.
  final bool isMaintenance;

  /// Признак [isMaintenance] прислал сервер — `true` или `false`. Тогда он
  /// окончательный: обычная задача со словами «Техническое обслуживание» в
  /// заголовке не встанет в очередь как ТО (ревью 01.12.2026). `false` —
  /// поля не было (сервер прошлой версии, кэш до поля): только тогда
  /// работает прежний разбор по заголовку (`DataProvider.isMaintenanceTask`).
  final bool maintenanceKnown;

  /// Вид шаблона (`feat/shifts`): `'periodic'` — обычная периодическая задача,
  /// `'ppr'` — разовый шаблон каталога ППР (`periodicity_rule == 'once'`,
  /// подпись «Для ППР»). В `PeriodicTaskAdapter` (typeId = 11) не пишется —
  /// хранится в trailing-JSON верхнеуровневого `TaskAdapter`.
  final String taskKind;

  /// Значение произвольного интервала (`periodicity_rule == 'custom'`).
  final int? intervalValue;

  /// Единица произвольного интервала (`hours | days | weeks | months | years`).
  final String? intervalUnit;

  /// Якорь расписания (`schedule_anchor_at`, `feat/shifts`).
  final DateTime? scheduleAnchorAt;

  /// Шаблон каталога ППР: вне активного ППР не должен показываться как обычная
  /// разовая задача (и на бэке `create_inspection_record` запрещён).
  bool get isPprTemplate => taskKind == 'ppr';

  /// Безопасная подпись периодичности: сначала серверное
  /// [periodicityRuleDisplay], при пустом значении или сыром `'custom'` —
  /// расчёт по полям расписания.
  String get resolvedPeriodicityDisplay => formatPeriodicityDisplay(
        periodicityRule: periodicityRule,
        periodicityRuleDisplay: periodicityRuleDisplay,
        taskKind: taskKind,
        intervalValue: intervalValue,
        intervalUnit: intervalUnit,
      );

  PeriodicTask({
    required this.id,
    required this.uuid,
    required this.equipment,
    this.node,
    required this.title,
    this.description,
    required this.periodicityRule,
    required this.periodicityRuleDisplay,
    required this.customRoles,
    required this.nextDueAt,
    this.lastRunAt,
    required this.isActive,
    required this.createdAt,
    this.updatedAt,
    this.photos = const [],
    this.isMaintenance = false,
    this.maintenanceKnown = false,
    this.taskKind = 'periodic',
    this.intervalValue,
    this.intervalUnit,
    this.scheduleAnchorAt,
  });

  /// Возвращает копию с восстановленным флагом [isMaintenance] из
  /// верхнеуровневого поля `TaskAdapter` — флаг оттуда всегда от сервера.
  PeriodicTask withMaintenance(bool value) =>
      isMaintenance == value && maintenanceKnown
      ? this
      : PeriodicTask(
          id: id,
          uuid: uuid,
          equipment: equipment,
          node: node,
          title: title,
          description: description,
          periodicityRule: periodicityRule,
          periodicityRuleDisplay: periodicityRuleDisplay,
          customRoles: customRoles,
          nextDueAt: nextDueAt,
          lastRunAt: lastRunAt,
          isActive: isActive,
          createdAt: createdAt,
          updatedAt: updatedAt,
          photos: photos,
          isMaintenance: value,
          maintenanceKnown: true,
          taskKind: taskKind,
          intervalValue: intervalValue,
          intervalUnit: intervalUnit,
          scheduleAnchorAt: scheduleAnchorAt,
        );

  /// Возвращает копию с восстановленными метаданными расписания (`feat/shifts`)
  /// из trailing-поля `TaskAdapter`, не затирая [isMaintenance]/[maintenanceKnown].
  PeriodicTask withScheduleMeta({
    String? taskKind,
    int? intervalValue,
    String? intervalUnit,
    DateTime? scheduleAnchorAt,
  }) {
    final nextKind = (taskKind != null && taskKind.isNotEmpty)
        ? taskKind
        : this.taskKind;
    final nextValue = intervalValue ?? this.intervalValue;
    final nextUnit = (intervalUnit != null && intervalUnit.isNotEmpty)
        ? intervalUnit
        : this.intervalUnit;
    final nextAnchor = scheduleAnchorAt ?? this.scheduleAnchorAt;
    final nextDisplay = formatPeriodicityDisplay(
      periodicityRule: periodicityRule,
      periodicityRuleDisplay: periodicityRuleDisplay,
      taskKind: nextKind,
      intervalValue: nextValue,
      intervalUnit: nextUnit,
    );
    if (nextKind == this.taskKind &&
        nextValue == this.intervalValue &&
        nextUnit == this.intervalUnit &&
        nextAnchor == this.scheduleAnchorAt &&
        nextDisplay == periodicityRuleDisplay) {
      return this;
    }
    return PeriodicTask(
      id: id,
      uuid: uuid,
      equipment: equipment,
      node: node,
      title: title,
      description: description,
      periodicityRule: periodicityRule,
      periodicityRuleDisplay: nextDisplay,
      customRoles: customRoles,
      nextDueAt: nextDueAt,
      lastRunAt: lastRunAt,
      isActive: isActive,
      createdAt: createdAt,
      updatedAt: updatedAt,
      photos: photos,
      isMaintenance: isMaintenance,
      maintenanceKnown: maintenanceKnown,
      taskKind: nextKind,
      intervalValue: nextValue,
      intervalUnit: nextUnit,
      scheduleAnchorAt: nextAnchor,
    );
  }

  factory PeriodicTask.fromJson(Map<String, dynamic> json) {
    // Бэкенд `f4ed865` / `b424d9a` для задач, привязанных к компоненту
    // структуры, очищает устаревший текстовый `node` и передаёт цель в
    // `target`. Кладём готовый путь в существующее поле `node` (без правки
    // вложенного `PeriodicTaskAdapter`, typeId = 11), чтобы подпись
    // переживала офлайн-кэш без риска сломать бинарный поток `Task`.
    final target = ComponentTarget.fromJson(json['target']);
    final resolvedNode = target == null
        ? json['node'] as String?
        : target.pathLabel;
    final periodicityRule = json['periodicity_rule'] as String;
    final rawTaskKind = json['task_kind'];
    final taskKind = (rawTaskKind is String && rawTaskKind.isNotEmpty)
        ? rawTaskKind
        : 'periodic';
    final rawIntervalValue = json['interval_value'];
    final intervalValue = rawIntervalValue is int ? rawIntervalValue : null;
    final rawIntervalUnit = json['interval_unit'];
    final intervalUnit =
        (rawIntervalUnit is String && rawIntervalUnit.isNotEmpty)
            ? rawIntervalUnit
            : null;
    final scheduleAnchorAt = DateTime.tryParse(
      json['schedule_anchor_at'] as String? ?? '',
    );
    final periodicityRuleDisplay = formatPeriodicityDisplay(
      periodicityRule: periodicityRule,
      periodicityRuleDisplay: json['periodicity_rule_display'] as String?,
      taskKind: taskKind,
      intervalValue: intervalValue,
      intervalUnit: intervalUnit,
    );
    return PeriodicTask(
      id: json['id'] as int,
      uuid: json['uuid'] as String,
      equipment: Equipment.fromJson(json['equipment'] as Map<String, dynamic>),
      node: resolvedNode,
      title: json['title'] as String,
      description: json['description'] as String?,
      periodicityRule: periodicityRule,
      periodicityRuleDisplay: periodicityRuleDisplay,
      customRoles: (json['custom_roles'] as List<dynamic>?)
              ?.map((e) => CustomRole.fromJson(e as Map<String, dynamic>))
              .toList() ??
          const [],
      nextDueAt: json['next_due_at'] != null
          ? DateTime.parse(json['next_due_at'] as String)
          : null,
      lastRunAt: json['last_run_at'] != null
          ? DateTime.parse(json['last_run_at'] as String)
          : null,
      isActive: json['is_active'] as bool,
      createdAt: json['created_at'] != null
          ? DateTime.parse(json['created_at'] as String)
          : null,
      updatedAt: json['updated_at'] != null
          ? DateTime.parse(json['updated_at'] as String)
          : null,
      photos: (json['photos'] as List<dynamic>?)
              ?.map(
                  (e) => PeriodicTaskPhoto.fromJson(e as Map<String, dynamic>))
              .toList() ??
          [],
      // Поле появилось в `1d99a25`; со старого сервера не придёт, и тогда
      // остаётся прежний разбор по заголовку.
      isMaintenance: json['is_maintenance'] as bool? ?? false,
      maintenanceKnown: json['is_maintenance'] is bool,
      taskKind: taskKind,
      intervalValue: intervalValue,
      intervalUnit: intervalUnit,
      scheduleAnchorAt: scheduleAnchorAt,
    );
  }
}

class PeriodicTaskAdapter extends TypeAdapter<PeriodicTask> {
  @override
  final int typeId = 11;

  /// Формат намеренно не содержит `isMaintenance` — см. комментарий у поля.
  ///
  /// Дописать поле в конец, как в `TaskAdapter`, здесь **нельзя**: этот объект
  /// вложен в [Task], и оба пишутся в один поток. Лишний `read()` не упёрся бы
  /// в конец записи, а съел бы следующее поле родителя — дальше всё
  /// разъезжается, `Hive.openBox` падает на разборе, и приложение навсегда
  /// остаётся на заставке.
  @override
  PeriodicTask read(BinaryReader reader) {
    return PeriodicTask(
      id: reader.read(),
      uuid: reader.read(),
      equipment: reader.read(),
      node: reader.read(),
      title: reader.read(),
      description: reader.read(),
      periodicityRule: reader.read(),
      periodicityRuleDisplay: reader.read(),
      customRoles: reader.read().cast<CustomRole>(),
      nextDueAt: reader.read(),
      lastRunAt: reader.read(),
      isActive: reader.read(),
      createdAt: reader.read(),
      updatedAt: reader.read(),
      photos: reader.read().cast<PeriodicTaskPhoto>(),
    );
  }

  @override
  void write(BinaryWriter writer, PeriodicTask obj) {
    writer.write(obj.id);
    writer.write(obj.uuid);
    writer.write(obj.equipment);
    writer.write(obj.node);
    writer.write(obj.title);
    writer.write(obj.description);
    writer.write(obj.periodicityRule);
    writer.write(obj.periodicityRuleDisplay);
    writer.write(obj.customRoles);
    writer.write(obj.nextDueAt);
    writer.write(obj.lastRunAt);
    writer.write(obj.isActive);
    writer.write(obj.createdAt);
    writer.write(obj.updatedAt);
    writer.write(obj.photos);
  }
}

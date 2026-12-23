import 'dart:convert';

import 'package:hive_ce/hive.dart';
import '../../strings.dart';
import '../../src/model/periodic_task_models.dart';
import '../../src/model/responsible_user.dart';
import '../../src/model/equipment_fault.dart';
import 'component_target.dart';
import 'spare_part_usage.dart';
import 'task_access.dart';

class Task {
  final String uuid;
  final String resultStatus;
  final String targetType;
  final PeriodicTask? periodicTask;
  final String equipmentUuid;
  final String? comment;
  final List<String> roles;
  final ResponsibleUser? responsibleUser;
  final EquipmentFault? equipmentFault;
  final List<String> photos;

  /// Плановый и фактический расход ЗИП по этой задаче. `null` — задачи нет
  /// вовсе (осмотр заведён по заявке), и раздел расхода показывать негде.
  ///
  /// У периодической задачи блок есть всегда, даже когда норму в админке не
  /// выбирали, — см. [SparePartUsage].
  final SparePartUsage? sparePartUsage;

  /// Исполнитель, направления экземпляра и что с ним можно сделать — по
  /// правилам ролей доступа. `null` — запись прошлой версии приложения:
  /// видимость тогда решает прежнее правило (см. `DataProvider`), а после
  /// ближайшей синхронизации поле появится.
  final TaskAccess? access;

  /// Срок выданного задания (`deadline_at`, бэкенд `fd3f703`): сервер заморозил
  /// его при выдаче, и смена расписания шаблона его не двигает. `null` — срока
  /// нет: разовая задача, ТО, заявка или сервер прошлой версии.
  final DateTime? deadlineAt;

  /// Название оборудования из самого экземпляра (`equipment.name`). Нужно,
  /// когда оборудования нет в справочнике (его удалили в вебе), а шаблона
  /// задачи нет тоже (его удалили, а взятый экземпляр сервер оставил): иначе
  /// в «Задачах» строка была бы безымянной. `null` — запись прошлой версии.
  final String? equipmentName;

  /// Замороженный путь целевого компонента из снимка осмотра
  /// (`inspection.target`, бэкенд `f4ed865` / `b424d9a`):
  /// - непустая строка (`'Блок › Узел'`) — привязка к компоненту;
  /// - пустая строка (`''`) — в снимке явно выбрано «Всё оборудование»
  ///   (`component_uuid == null`), узел показывать не нужно;
  /// - `null` — снимка не было (старый осмотр, старый сервер или запись кэша
  ///   прошлой версии), тогда используется откат на [periodicTask.node].
  final String? targetPath;

  /// UUID целевого компонента — ключ раскладки задач оборудования по
  /// компонентам (`tasks/task_layout.dart`). Источник тот же, что у
  /// подписи [nodeLabel]: снимок экземпляра (`target`), без него — шаблон
  /// (`periodic_task.target`).
  /// - uuid — задача на компонент;
  /// - `''` — цель известна и это всё оборудование;
  /// - `null` — цели нет вовсе (старый сервер или запись кэша прошлой
  ///   версии): раскладка опирается на подпись [nodeLabel].
  final String? targetComponentUuid;

  /// Сегменты пути целевого компонента — как их прислал сервер, массивом
  /// (`target.path`), из того же источника, что и [targetComponentUuid].
  /// Раскладка строит по ним дерево: разрезать подпись по « › » нельзя — имя
  /// компонента само может содержать этот символ (ревью 01.12.2026).
  /// `null` — сегментов нет (кэш прошлой версии): тогда — по подписи.
  final List<String>? targetPathSegments;

  /// Коды компонентов для сегментов [targetPathSegments] (`target.path_codes`,
  /// например `['ПРВ-01', null]`). `null` — сервер ещё не присылает коды или
  /// запись из кэша прошлой версии.
  final List<String?>? targetPathCodes;

  /// UUID компонентов для сегментов [targetPathSegments], от корня до
  /// [targetComponentUuid] (`target.path_uuids`, бэкенд `c5d685d`). Дерево
  /// задач строит ветки по ним и так различает одноимённые блоки. `null` —
  /// сервер их не прислал или запись кэша прошлой версии: тогда по именам.
  final List<String>? targetPathUuids;

  /// Цель задачи при выдаче (`issued_target`, бэкенд `c5d685d`) — границы
  /// уточнения компонента в осмотре: на всё оборудование — любой компонент,
  /// на блок — он и его потомки, на узел — только он. Значения — как у
  /// [targetComponentUuid]: uuid, `''` — всё оборудование, `null` — цель
  /// неизвестна (старый сервер или кэш прошлой версии): уточнять нельзя,
  /// сервер ответил бы `component_outside_task_target`. Без `issued_target`
  /// — текущая цель экземпляра: до уточнения она и есть выданная.
  final String? issuedTargetComponentUuid;

  /// Тип цели задачи при выдаче (`issued_target.kind`, спецификация 1.1):
  /// `'equipment'`, `'block'`, `'node'` либо `null`, если снимка не было
  /// (отличает явное назначение на всю машину от отсутствия сведений и
  /// позволяет отличать блок от узла до загрузки дерева компонентов).
  final String? issuedTargetKind;

  /// Сегменты пути компонента на момент выдачи (`issued_target.path`,
  /// спецификация 1.1): для `'equipment'` — пустой список, для компонента —
  /// сегменты пути от корня до компонента, `null` — снимка не было.
  final List<String>? issuedTargetPath;

  /// UUID сегментов пути на момент выдачи (`issued_target.path_uuids`,
  /// спецификация 1.1): для `'equipment'` — пустой список, для компонента —
  /// цепочка UUID от корня до [issuedTargetComponentUuid], `null` — снимка
  /// не было или старый снимок без `path_uuids`.
  final List<String>? issuedTargetPathUuids;

  Task({
    required this.uuid,
    required this.resultStatus,
    required this.targetType,
    required this.periodicTask,
    required this.equipmentUuid,
    required this.roles,
    this.responsibleUser,
    required this.comment,
    this.equipmentFault,
    this.photos = const [],
    this.sparePartUsage,
    this.access,
    this.deadlineAt,
    this.equipmentName,
    this.targetPath,
    this.targetComponentUuid,
    this.targetPathSegments,
    this.targetPathCodes,
    this.targetPathUuids,
    this.issuedTargetComponentUuid,
    this.issuedTargetKind,
    this.issuedTargetPath,
    this.issuedTargetPathUuids,
  });

  /// Цель задачи из ответа сервера: снимок экземпляра важнее шаблона, как и
  /// у подписи [nodeLabel].
  static ComponentTarget? _effectiveTargetOf(
    ComponentTarget? instanceTarget,
    Object? periodicTaskJson,
  ) =>
      instanceTarget ??
      (periodicTaskJson is Map
          ? ComponentTarget.fromJson(periodicTaskJson['target'])
          : null);

  /// [targetComponentUuid] из ответа сервера.
  static String? _targetComponentUuidOf(ComponentTarget? target) {
    if (target == null) return null;
    return target.isComponent ? target.componentUuid! : '';
  }

  /// [targetPathSegments] из ответа сервера: у задачи на всё оборудование —
  /// пусто.
  static List<String>? _targetPathSegmentsOf(ComponentTarget? target) {
    if (target == null) return null;
    return target.isComponent ? List.unmodifiable(target.path) : const [];
  }

  /// [targetPathCodes] из ответа сервера: `null`, если кодов не было.
  static List<String?>? _targetPathCodesOf(ComponentTarget? target) {
    if (target == null || !target.isComponent || target.pathCodes.isEmpty) {
      return null;
    }
    return List.unmodifiable(target.pathCodes);
  }

  /// [targetPathUuids] из ответа сервера. У снимка экземпляра, выданного до
  /// `c5d685d`, их нет (бэкенд дозаполняет старым снимкам только коды) —
  /// тогда берём из шаблона (`periodic_task.target`), если он про тот же
  /// компонент с тем же путём.
  static List<String>? _targetPathUuidsOf(
    ComponentTarget? instanceTarget,
    Object? periodicTaskJson,
  ) {
    final target = _effectiveTargetOf(instanceTarget, periodicTaskJson);
    if (target == null || !target.isComponent) return null;
    if (target.pathUuids.isNotEmpty) return target.pathUuids;
    final template = periodicTaskJson is Map
        ? ComponentTarget.fromJson(periodicTaskJson['target'])
        : null;
    if (template == null ||
        template.pathUuids.isEmpty ||
        template.componentUuid != target.componentUuid ||
        template.path.join('\u001F') != target.path.join('\u001F')) {
      return null;
    }
    return template.pathUuids;
  }

  /// [issuedTargetComponentUuid] строго из снимка выдачи экземпляра
  /// (`issued_target ?? target`, без шаблона `periodic_task`).
  static String? _issuedTargetComponentUuidOf(ComponentTarget? target) {
    if (target == null) return null;
    return target.isWholeEquipment ? '' : target.componentUuid!;
  }

  /// [issuedTargetKind] строго из снимка выдачи экземпляра.
  static String? _issuedTargetKindOf(ComponentTarget? target) {
    if (target == null) return null;
    if (target.isWholeEquipment) return 'equipment';
    if (target.kind == 'block' || target.kind == 'node') return target.kind;
    return null;
  }

  /// [issuedTargetPath] строго из снимка выдачи экземпляра.
  static List<String>? _issuedTargetPathOf(ComponentTarget? target) {
    if (target == null) return null;
    if (target.isWholeEquipment) return const [];
    return target.path.isNotEmpty ? List.unmodifiable(target.path) : null;
  }

  /// [issuedTargetPathUuids] строго из снимка выдачи экземпляра.
  static List<String>? _issuedTargetPathUuidsOf(ComponentTarget? target) {
    if (target == null) return null;
    if (target.isWholeEquipment) return const [];
    return target.pathUuids.isNotEmpty ? target.pathUuids : null;
  }

  /// Явно назначена на всё оборудование при выдаче.
  bool get isIssuedWholeEquipment =>
      issuedTargetKind == 'equipment' ||
      (issuedTargetKind == null && issuedTargetComponentUuid == '');

  /// Привязка при выдаче неизвестна (старый снимок без `issued_target`/`target`
  /// или кэш прошлой версии).
  bool get isIssuedTargetUnknown =>
      issuedTargetKind == null && issuedTargetComponentUuid == null;

  /// Задача выдана на конкретный компонент (блок или узел).
  bool get isIssuedComponent =>
      issuedTargetComponentUuid != null &&
      issuedTargetComponentUuid!.isNotEmpty;

  /// Сегменты пути компонента на момент выдачи. Для записей кэша до появления
  /// [issuedTargetPath] допускает [targetPathSegments] только если компонент
  /// не менялся с момента выдачи (не было позднего уточнения результата).
  List<String>? get effectiveIssuedTargetPath {
    final stored = issuedTargetPath;
    if (stored != null) {
      final clean = [
        for (final segment in stored)
          if (segment.trim().isNotEmpty) segment.trim(),
      ];
      return clean;
    }
    if (isIssuedComponent &&
        targetComponentUuid == issuedTargetComponentUuid &&
        targetPathSegments != null &&
        targetPathSegments!.isNotEmpty) {
      return [
        for (final segment in targetPathSegments!)
          if (segment.trim().isNotEmpty) segment.trim(),
      ];
    }
    return null;
  }

  /// Подпись пути задачи на момент выдачи (спецификация 1.1):
  /// - компонент → `<Название машины> › Блок А › Насос` (если имя машины
  ///   известно, иначе `Блок А › Насос`);
  /// - явное назначение на всю машину → `Всё оборудование`;
  /// - нет структурного снимка, но остался исторический `periodicTask.node` →
  ///   показать как есть;
  /// - сведений нет вовсе → `null`.
  String? issuedTargetLabel({String? machineName}) {
    if (isIssuedComponent) {
      final segments = effectiveIssuedTargetPath;
      if (segments == null || segments.isEmpty) return null;
      final machine = (machineName ?? equipmentName)?.trim() ?? '';
      final pathText = segments.join(kComponentPathSeparator);
      return machine.isNotEmpty
          ? '$machine$kComponentPathSeparator$pathText'
          : pathText;
    }
    if (isIssuedWholeEquipment) {
      return InspectionComponentStrings.wholeEquipment;
    }
    final legacyNode = periodicTask?.node?.trim() ?? '';
    return legacyNode.isNotEmpty ? legacyNode : null;
  }

  /// Подпись целевого узла/компонента для показа и поиска: приоритет у
  /// замороженного снимка осмотра ([targetPath]), при его отсутствии (`null`)
  /// — откат к шаблону (`periodicTask.target` / устаревший `periodicTask.node`).
  String? get nodeLabel {
    final snapshot = targetPath;
    if (snapshot != null) {
      return snapshot.isEmpty ? null : snapshot;
    }
    final fallback = periodicTask?.node?.trim() ?? '';
    return fallback.isEmpty ? null : fallback;
  }

  /// Проверяющий вернул результат на доработку. Статус при этом `closed` —
  /// [comment], [photos] и фактический расход в [sparePartUsage] — это
  /// прежний, сданный результат.
  bool get isReturnedForRework =>
      resultStatus == 'closed' && (access?.returned ?? false);

  /// Срок задания [deadlineAt] уже прошёл. Сервер выданные задания сам не
  /// закрывает, и обходчик видит все незакрытые экземпляры — эта пометка
  /// отличает старые от текущего. Доработку не помечаем: срок относится к
  /// первой сдаче, а её ждут в отдельной группе.
  bool isOverdueAt(DateTime now) {
    final deadline = deadlineAt;
    return deadline != null && !isReturnedForRework && now.isAfter(deadline);
  }

  /// Комментарий осмотра. Сервер отдаёт его либо строкой (старый формат),
  /// либо объектом `{text, timestamp}` — принимаем оба, иначе разбор задачи
  /// падает и список задач остаётся пустым.
  static String? _parseComment(dynamic raw) {
    if (raw == null) return null;
    if (raw is String) return raw;
    if (raw is Map) return raw['text'] as String?;
    return null;
  }

  factory Task.fromJson(Map<String, dynamic> json) {
    final target = ComponentTarget.fromJson(json['target']);
    final issuedTarget =
        ComponentTarget.fromJson(json['issued_target']) ?? target;
    return Task(
      comment: _parseComment(json['comment']),
      uuid: json['uuid'] as String,
      resultStatus: json['result_status'] as String,
      targetType: json['target_type'] as String,
      periodicTask: json['periodic_task'] == null
          ? null
          : PeriodicTask.fromJson(
              json['periodic_task'] as Map<String, dynamic>),
      equipmentUuid: json['equipment_uuid'] as String,
      photos: (json['photos'] as List<dynamic>)
          .map(
            (e) => e['url'] as String,
          )
          .toList(),
      roles: (json['custom_roles'] == null
              ? []
              : json['custom_roles'] as List<dynamic>)
          .map((x) {
        return (x['name'] as String);
      }).toList(),
      responsibleUser: json['responsible_user'] != null
          ? ResponsibleUser.fromJson(
              json['responsible_user'] as Map<String, dynamic>)
          : null,
      equipmentFault: json['equipment_fault'] != null
          ? EquipmentFault.fromJson(
              json['equipment_fault'] as Map<String, dynamic>)
          : null,
      sparePartUsage: json['spare_part_usage'] != null
          ? SparePartUsage.fromJson(
              json['spare_part_usage'] as Map<String, dynamic>)
          : null,
      access: TaskAccess.fromServer(json),
      deadlineAt: DateTime.tryParse(json['deadline_at'] as String? ?? ''),
      equipmentName: switch (json['equipment']) {
        {'name': final String name} when name.isNotEmpty => name,
        _ => null,
      },
      // Пустая строка отличает «в снимке явно всё оборудование» от «снимка не
      // было» (`null`, откат к шаблону).
      targetPath: target == null ? null : (target.pathLabel ?? ''),
      targetComponentUuid: _targetComponentUuidOf(
        _effectiveTargetOf(target, json['periodic_task']),
      ),
      targetPathSegments: _targetPathSegmentsOf(
        _effectiveTargetOf(target, json['periodic_task']),
      ),
      targetPathCodes: _targetPathCodesOf(
        _effectiveTargetOf(target, json['periodic_task']),
      ),
      targetPathUuids: _targetPathUuidsOf(target, json['periodic_task']),
      // Цель задачи при выдаче — только из снимков самого экземпляра
      // (`issued_target`, без него — `target`). Сервер (`set_inspection_component`)
      // к `periodic_task.target` не откатывается: у старых текстовых задач без
      // снимков экземпляра уточнение компонента запрещено (422).
      issuedTargetComponentUuid: _issuedTargetComponentUuidOf(issuedTarget),
      issuedTargetKind: _issuedTargetKindOf(issuedTarget),
      issuedTargetPath: _issuedTargetPathOf(issuedTarget),
      issuedTargetPathUuids: _issuedTargetPathUuidsOf(issuedTarget),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is Task && runtimeType == other.runtimeType && uuid == other.uuid;

  @override
  int get hashCode => uuid.hashCode;
}

class TaskAdapter extends TypeAdapter<Task> {
  @override
  final int typeId = 4;

  @override
  Task read(BinaryReader reader) {
    // Поля читаются в локальные переменные, а не прямо в конструктор: только
    // так последнее поле можно обернуть в try/catch и открыть записи,
    // сохранённые до его появления.
    var uuid = reader.read();
    var resultStatus = reader.read();
    var targetType = reader.read();
    var periodicTask = reader.read();
    var equipmentUuid = reader.read();
    var roles = reader.read();
    var responsibleUser = reader.read();
    var comment = reader.read();
    var equipmentFault = reader.read();
    var photos = reader.read();
    SparePartUsage? sparePartUsage;
    try {
      final raw = reader.read() as String?;
      if (raw != null && raw.isNotEmpty) {
        sparePartUsage =
            SparePartUsage.fromJson(jsonDecode(raw) as Map<String, dynamic>);
      }
    } catch (_) {
      // Старые записи без поля spare_part_usage: задача остаётся рабочей,
      // просто без раздела расхода — он появится после синхронизации.
      sparePartUsage = null;
    }
    // Доступ — отдельным полем после расхода и со своим try/catch: у
    // записей прошлой версии его нет, а у ещё более старых нет и расхода —
    // тогда оба чтения упрутся в конец записи независимо друг от друга.
    TaskAccess? access;
    try {
      access = TaskAccess.decode(reader.read() as String?);
    } catch (_) {
      access = null;
    }
    // Срок — последним, у записей прошлых версий его нет.
    DateTime? deadlineAt;
    try {
      deadlineAt = reader.read() as DateTime?;
    } catch (_) {
      deadlineAt = null;
    }
    // Название оборудования — ещё дальше в конец, по тому же правилу.
    String? equipmentName;
    try {
      equipmentName = reader.read() as String?;
    } catch (_) {
      equipmentName = null;
    }
    // Снимок цели осмотра (`targetPath`) — последним, через try/catch для
    // совместимости с кэшем прошлых версий.
    String? targetPath;
    try {
      targetPath = reader.read() as String?;
    } catch (_) {
      targetPath = null;
    }
    // Признак задачи ТО (`periodicTask.isMaintenance`) — отдельным полем в
    // самом конце верхнеуровневого `TaskAdapter`: вложенный
    // `PeriodicTaskAdapter` менять нельзя. У записей прошлых версий (включая
    // 1.0.61) поля нет — остаётся `null` и запасной разбор по заголовку.
    bool? isMaintenance;
    try {
      isMaintenance = reader.read() as bool?;
    } catch (_) {
      isMaintenance = null;
    }
    if (periodicTask is PeriodicTask && isMaintenance != null) {
      periodicTask = periodicTask.withMaintenance(isMaintenance);
    }
    // UUID целевого компонента — в самом конце, по тому же правилу: у
    // записей прошлых версий его нет, раскладка тогда опирается на подпись.
    String? targetComponentUuid;
    try {
      targetComponentUuid = reader.read() as String?;
    } catch (_) {
      targetComponentUuid = null;
    }
    // Сегменты пути компонента — ещё дальше в конец, по тому же правилу.
    List<String>? targetPathSegments;
    try {
      targetPathSegments = (reader.read() as List?)?.cast<String>();
    } catch (_) {
      targetPathSegments = null;
    }
    // Коды сегментов пути компонента — в самом конце, через try/catch.
    List<String?>? targetPathCodes;
    try {
      targetPathCodes = (reader.read() as List?)?.cast<String?>();
    } catch (_) {
      targetPathCodes = null;
    }
    // Uuid сегментов пути — ещё дальше в конец, по тому же правилу (бэкенд
    // `c5d685d`): у записей прошлых версий их нет, дерево тогда по именам.
    List<String>? targetPathUuids;
    try {
      targetPathUuids = (reader.read() as List?)?.cast<String>();
    } catch (_) {
      targetPathUuids = null;
    }
    // Цель при выдаче — ещё дальше в конец, по тому же правилу.
    String? issuedTargetComponentUuid;
    try {
      issuedTargetComponentUuid = reader.read() as String?;
    } catch (_) {
      issuedTargetComponentUuid = null;
    }
    // Тип, путь и UUID пути на момент выдачи (`issued_target`, спецификация
    // 1.1) — в самом конце, через независимые try/catch для совместимости с
    // кэшем прошлых версий.
    String? issuedTargetKind;
    try {
      issuedTargetKind = reader.read() as String?;
    } catch (_) {
      issuedTargetKind = null;
    }
    List<String>? issuedTargetPath;
    try {
      issuedTargetPath = (reader.read() as List?)?.cast<String>();
    } catch (_) {
      issuedTargetPath = null;
    }
    List<String>? issuedTargetPathUuids;
    try {
      issuedTargetPathUuids = (reader.read() as List?)?.cast<String>();
    } catch (_) {
      issuedTargetPathUuids = null;
    }
    // Метаданные расписания шаблона (`feat/shifts`: `task_kind`,
    // `interval_value`, `interval_unit`, `schedule_anchor_at`) — отдельным
    // trailing-JSON строго после `issuedTargetPathUuids` в самом конце
    // верхнеуровневого `TaskAdapter`: вложенный `PeriodicTaskAdapter`
    // (typeId = 11) менять нельзя.
    try {
      final rawMeta = reader.read() as String?;
      if (periodicTask is PeriodicTask &&
          rawMeta != null &&
          rawMeta.isNotEmpty) {
        final meta = jsonDecode(rawMeta);
        if (meta is Map<String, dynamic>) {
          final rawIntervalValue = meta['interval_value'];
          periodicTask = periodicTask.withScheduleMeta(
            taskKind: meta['task_kind'] as String?,
            intervalValue: rawIntervalValue is int ? rawIntervalValue : null,
            intervalUnit: meta['interval_unit'] as String?,
            scheduleAnchorAt: DateTime.tryParse(
              meta['schedule_anchor_at'] as String? ?? '',
            ),
          );
        }
      }
    } catch (_) {
      // Записи кэша прошлых версий (до и после `d14b079` без scheduleMeta):
      // остаются дефолтные `taskKind = 'periodic'` и пустые поля интервала.
    }
    return Task(
      uuid: uuid,
      resultStatus: resultStatus,
      targetType: targetType,
      periodicTask: periodicTask,
      equipmentUuid: equipmentUuid,
      roles: roles,
      responsibleUser: responsibleUser,
      comment: comment,
      equipmentFault: equipmentFault,
      photos: photos,
      sparePartUsage: sparePartUsage,
      access: access,
      deadlineAt: deadlineAt,
      equipmentName: equipmentName,
      targetPath: targetPath,
      targetComponentUuid: targetComponentUuid,
      targetPathSegments: targetPathSegments,
      targetPathCodes: targetPathCodes,
      targetPathUuids: targetPathUuids,
      issuedTargetComponentUuid: issuedTargetComponentUuid,
      issuedTargetKind: issuedTargetKind,
      issuedTargetPath: issuedTargetPath,
      issuedTargetPathUuids: issuedTargetPathUuids,
    );
  }

  @override
  void write(BinaryWriter writer, Task obj) {
    writer.write(obj.uuid);
    writer.write(obj.resultStatus);
    writer.write(obj.targetType);
    writer.write(obj.periodicTask);
    writer.write(obj.equipmentUuid);
    writer.write(obj.roles);
    writer.write(obj.responsibleUser);
    writer.write(obj.comment);
    writer.write(obj.equipmentFault);
    writer.write(obj.photos);
    // Блок расхода кладём строкой JSON, а не отдельными адаптерами: он
    // read-only и целиком приходит с сервера, а два новых typeId ради
    // сквозного поля — лишний риск для формата на устройствах.
    writer.write(obj.sparePartUsage == null
        ? null
        : jsonEncode(obj.sparePartUsage!.toJson()));
    // Последним — см. чтение. Тоже строкой JSON и по той же причине.
    writer.write(obj.access?.encode());
    // Срок — ещё дальше в конец, по тому же правилу.
    writer.write(obj.deadlineAt);
    writer.write(obj.equipmentName);
    writer.write(obj.targetPath);
    // Признак ТО — только если его прислал сервер: `null` оставляет разбор по
    // заголовку для данных старого сервера ([PeriodicTask.maintenanceKnown]).
    final periodic = obj.periodicTask;
    writer.write(
      periodic != null && periodic.maintenanceKnown
          ? periodic.isMaintenance
          : null,
    );
    writer.write(obj.targetComponentUuid);
    writer.write(obj.targetPathSegments);
    writer.write(obj.targetPathCodes);
    writer.write(obj.targetPathUuids);
    writer.write(obj.issuedTargetComponentUuid);
    writer.write(obj.issuedTargetKind);
    writer.write(obj.issuedTargetPath);
    writer.write(obj.issuedTargetPathUuids);
    final hasScheduleMeta = periodic != null &&
        (periodic.taskKind != 'periodic' ||
            periodic.intervalValue != null ||
            periodic.intervalUnit != null ||
            periodic.scheduleAnchorAt != null);
    writer.write(
      hasScheduleMeta
          ? jsonEncode({
              'task_kind': periodic.taskKind,
              if (periodic.intervalValue != null)
                'interval_value': periodic.intervalValue,
              if (periodic.intervalUnit != null)
                'interval_unit': periodic.intervalUnit,
              if (periodic.scheduleAnchorAt != null)
                'schedule_anchor_at':
                    periodic.scheduleAnchorAt!.toUtc().toIso8601String(),
            })
          : null,
    );
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:go_router/go_router.dart';
import '../design/app_constants.dart';
import '../design/app_theme.dart';
import 'package:qr_scan_industry/settings.dart';
import 'package:provider/provider.dart';
import '../../global_state.dart';
import '../../src/app_bar/app_bar.dart';
import '../../src/data/data_provider.dart';
import '../data/inspection_submission_journal.dart';
import '../../src/model/inventory_record.dart';
import '../../src/model/priority.dart';
import '../../src/model/scan.dart';
import '../../src/tasks/tasks.dart';
import '../widgets/app_bottom_sheet.dart';
import '../widgets/info_dialog.dart';
import '../../src/utils/go_router_ext.dart';
import '../../src/widgets/controller_listener_mixin.dart';
import '../../src/widgets/select_image_button.dart';
import '../../src/widgets/spare_part_consumption.dart';
import '../../strings.dart';
import '../exceptions/app_exceptions.dart';
import '../model/component_target.dart';
import '../model/problem_direction_option.dart';
import '../model/repair.dart';
import '../model/typical_problem.dart';
import '../model/usage_update.dart';
import '../model/periodic_task_request.dart';
import '../update_manager.dart';
import '../utils/any_controller.dart';
import '../utils/offline_error.dart';
import '../utils/photo_validation.dart';
import '../utils/quantity_format.dart';
import '../widgets/no_access.dart';
import '../widgets/session_sign_out_hold.dart';
import '../../src/onboarding/demo_equipment.dart';
import '../repairs/repair_unfinished.dart';
import '../tasks/removed_equipment_banner.dart';
import 'inspection_camera_draft.dart';
import 'inspection_component_scope.dart';
import 'result_controls.dart';

/// Код состояния «В ремонте» на сервере (`EquipmentState.IN_REPAIR`).
/// Нужен и экрану (перехват смены состояния), и списку состояний.
const String _inRepairState = 'in_repair';

class QRResultScreen extends StatefulWidget {
  final InventoryRecord machine;
  final String openDateTime;

  /// Оборудование удалено в вебе, [machine] собран из задачи
  /// (`removedEquipmentRecords`): экран только для завершения взятой задачи —
  /// без паспорта и пилюли состояния (через неё создаётся ремонт), без блока
  /// ремонтов и без выбора проблемы (через него создаётся заявка). Решение
  /// пользователя от 08.11.2026.
  final bool removedEquipment;

  /// Подменяемый источник байтов фото (для widget-тестов формы A7).
  final Future<Uint8List?> Function()? photoBytesPicker;

  const QRResultScreen(
    this.machine, {
    super.key,
    required this.openDateTime,
    this.removedEquipment = false,
    this.photoBytesPicker,
  });

  @override
  State<QRResultScreen> createState() => _QRResultScreenState();
}

class _QRResultScreenState extends State<QRResultScreen>
    with HoldsSessionSignOut<QRResultScreen> {
  final descController = TextEditingController();
  final imageData1Controller = SelectImageButtonController();
  final imageData2Controller = SelectImageButtonController();
  final imageData3Controller = SelectImageButtonController();
  final priorityController = AnyController<Priority>();
  final problemController = AnyController<TypicalProblem>();

  /// Компонент осмотра на весь пакет (бэкенд `c5d685d`). `null` — всё
  /// оборудование или цель задачи без уточнения.
  final componentController = AnyController<EquipmentComponentItem>();

  /// Направление для задачи «Проблема» (бэкенд `04a8858`). `null` — «Не выбрано».
  final directionController = AnyController<ProblemDirectionOption>();
  final equipmentController = EquipmentDetailController();
  final usageController = AnyController<List<UsageUpdate>>();
  final usageCommitter = UsageDraftCommitter();
  final consumptionController = AnyController<List<ConsumptionLine>>();
  final stateController = AnyController<String>();
  String? _previousState;
  bool _highlightDescError = false;
  String? _descErrorText;
  bool _highlightPriorityError = false;

  void _showStateSnack({required String message, required bool ok}) {
    if (!mounted) return;
    final cs = Theme.of(context).colorScheme;
    final fg = ok ? cs.onSuccess : cs.onError;
    final bg = ok ? cs.success : cs.error;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Row(
        children: [
          Icon(
            ok ? Icons.check_circle_rounded : Icons.error_outline_rounded,
            color: fg,
            size: 18,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(message,
                style: Theme.of(context)
                    .textTheme
                    .bodyMedium
                    ?.copyWith(color: fg)),
          ),
        ],
      ),
      backgroundColor: bg,
      behavior: SnackBarBehavior.floating,
    ));
  }

  // Детект офлайна переехал в `utils/offline_error.dart`: та же проверка
  // понадобилась очереди осмотров, а четвёртой копии в проекте быть не должно.
  bool _isOfflineError(Object e) => isOfflineError(e);

  /// Незакрытые ремонты этого оборудования — блок под паспортом (макет 14h).
  /// Сначала из кэша — блок рисуется вместе с карточкой, — потом с сервера.
  late UnfinishedRepairs _unfinished = cachedUnfinishedRepairs(
    widget.machine.uuid,
  );

  /// `has_open_repair` — свежий: событие `equipment_changed` обновляет его в
  /// справочнике ([_onEquipmentEvent]), а [QRResultScreen.machine] — снимок
  /// на момент скана.
  late bool _hasOpenRepair = widget.machine.hasOpenRepair;

  /// Событие `equipment_changed` про это оборудование (запланированный ремонт
  /// стартовал, ремонт закрыли, перенесли, удалили): пилюля состояния и блок
  /// ремонтов — без ручной синхронизации.
  void _onEquipmentEvent() {
    final provider = GlobalState.dataProvider;
    if (!mounted || provider.lastChangedEquipmentUuid != widget.machine.uuid) {
      return;
    }
    InventoryRecord? fresh;
    for (final record in provider.inventoryRecords) {
      if (record.uuid == widget.machine.uuid) fresh = record;
    }
    if (fresh == null) return;
    final record = fresh;
    setState(() {
      _hasOpenRepair = record.hasOpenRepair;
      // Пилюлю двигаем, только если обходчик её не трогал и черновик её не
      // держит: выбранное им не перетираем. `_previousState` — первым, чтобы
      // [_onStateChanged] принял смену за уже применённую.
      // Пустое состояние — тоже значение: сервер снял «В ремонте» после
      // последнего ремонта, а прежнего не было. Иначе пилюля держала бы
      // «В ремонте» и замок вместе с ней.
      final state = record.state;
      final untouched = stateController.value == _previousState;
      final draftHolds = provider.hasHoldingRepairDraft(widget.machine.uuid);
      if (untouched && !draftHolds && state != _previousState) {
        _previousState = state;
        stateController.value = state;
      }
    });
    _loadUnfinished();
  }

  /// Номер последней загрузки блока. Блок перечитывается не раз — после
  /// возврата из карточки, после создания ремонта, — и ответ более раннего
  /// запуска, пришедший позже, вернул бы прежний статус («Открыт» у уже
  /// отправленного на рассмотрение).
  int _unfinishedSeq = 0;

  Future<void> _loadUnfinished() async {
    // Удалённое оборудование: блока ремонтов нет — и спрашивать не о чем.
    if (widget.removedEquipment) return;
    if (widget.machine.uuid == DemoEquipment.demoUuid) return;
    final seq = ++_unfinishedSeq;
    bool current() => mounted && seq == _unfinishedSeq;
    final result = await loadUnfinishedRepairs(
      widget.machine.uuid,
      onList: (list) {
        if (current()) setState(() => _unfinished = list);
      },
    );
    if (!current()) return;
    setState(() => _unfinished = result);
  }

  /// Окно «Оборудование в ремонте» (макет 14h-2): почему состояние заперто и
  /// что можно сделать — создать ещё один ремонт (ремонтов по оборудованию
  /// может быть несколько, бэкенд `7be3756`) или закрыть.
  ///
  /// «Открыть ремонт» здесь нет: незакрытые ремонты и так видны блоком на
  /// этом экране, оттуда их и открывают.
  ///
  /// Одно окно на все случаи. Раньше их было три — свой ремонт, черновик в
  /// очереди, чужой ремонт, — и ни одно не давало завести второй ремонт.
  void _showEquipmentInRepair() {
    final access = GlobalState.dataProvider.sectionAccess;
    showDialog<void>(
      context: context,
      builder: (ctx) => InfoDialog(
        icon: Icons.handyman_rounded,
        tone: DialogTone.error,
        title: DialogStrings.repairInProgressTitle,
        note: DialogStrings.repairsInProgressNote,
        noteTinted: true,
        actions: [
          if (access.repairCreate)
            DialogPrimaryButton(
              label: DialogStrings.createRepair,
              icon: Icons.add_rounded,
              onPressed: () {
                Navigator.of(ctx).pop();
                _openCreateRepair();
              },
            ),
          DialogSecondaryButton(
            label: DialogStrings.close,
            onPressed: () => Navigator.of(ctx).pop(),
          ),
        ],
      ),
    );
  }

  /// Карточка ремонта или черновика поверх экрана. После возврата
  /// перечитываем блок незакрытых ремонтов и пилюлю: в карточке ремонт могли
  /// отправить на рассмотрение, а черновик — удалить, и блок показывал бы
  /// прежнее.
  Future<void> _openRepairPage(String location, {Object? extra}) async {
    await GoRouter.of(context).push(location, extra: extra);
    if (!mounted) return;
    // Черновики — из очереди сразу: удалённый в карточке не должен висеть в
    // блоке, пока идёт запрос.
    setState(
      () => _unfinished = withCurrentDrafts(widget.machine.uuid, _unfinished),
    );
    _loadUnfinished();
  }

  /// Форма создания ремонта по этому оборудованию.
  ///
  /// push: карточка оборудования остаётся под формой, и закрытие формы
  /// возвращает обходчика ровно туда, откуда он её открыл. Ждём возврата и
  /// перечитываем: пока форма была открыта, ремонт мог появиться — на сервере
  /// или черновиком в очереди. Пилюля читает это в `build`.
  Future<void> _openCreateRepair() async {
    await GoRouter.of(context).push('/repair_create', extra: widget.machine);
    if (!mounted) return;
    // Новый черновик — в блоке сразу, не дожидаясь ответа сервера.
    setState(
      () => _unfinished = withCurrentDrafts(widget.machine.uuid, _unfinished),
    );
    _loadUnfinished();
  }

  void _onStateChanged() async {
    final newState = stateController.value;
    if (newState == null || newState.isEmpty || newState == _previousState) {
      return;
    }
    const successMsg = 'Состояние оборудования успешно изменено';
    const offlineMsg = 'Состояние не обновлено: нет интернета';
    const otherMsg = 'Не удалось изменить состояние оборудования';

    if (widget.machine.uuid == DemoEquipment.demoUuid) {
      _previousState = newState;
      _showStateSnack(message: successMsg, ok: true);
      return;
    }

    // Оборудование в ремонте — состояние не меняется вообще никак, пока
    // ремонт не закрыт. Проверка стоит до разбора самого состояния: раньше
    // она была только в ветке «В ремонте», и любое другое состояние
    // («Исправно», «Неисправно») уходило на сервер, ломая логику «состояние
    // вернётся само при закрытии ремонта».
    //
    // То же самое для черновика: ремонта на сервере ещё нет, но оборудование
    // уже считается занятым — иначе состояние уехало бы на сервер, а следом
    // очередь создала бы по нему ремонт и снова переставила состояние.
    if (_activeRepairForMachine() != null ||
        GlobalState.dataProvider.hasHoldingRepairDraft(widget.machine.uuid)) {
      // Пилюлю возвращаем к прежнему значению: ничего не поменялось.
      stateController.value = _previousState;
      if (!mounted) return;
      _showEquipmentInRepair();
      return;
    }

    // Право на выбранное — после проверок на ремонт: «оборудование в
    // ремонте» объясняет больше, чем «нет доступа». «В ремонте» заводит
    // ремонт (`repair.create`), остальное меняет само состояние
    // (`equipment.edit`), и роль может давать одно без другого — поэтому
    // список открыт, а недоступный пункт объясняется здесь.
    final access = GlobalState.dataProvider.sectionAccess;
    final toRepair = newState == _inRepairState;
    if (!(toRepair ? access.repairCreate : access.changeState)) {
      stateController.value = _previousState;
      if (!mounted) return;
      showNoAccessDialog(
        context,
        toRepair ? AccessStrings.repairCreate : AccessStrings.changeState,
      );
      return;
    }

    // «В ремонте» — особый случай: состояние ставит сервер сам при создании
    // ремонта и отклоняет создание для оборудования, которое уже в этом
    // состоянии. Поменяем состояние сами — ремонт создать станет нельзя.
    // Поэтому вместо смены открываем форму создания. В веб-админке так же.
    if (newState == _inRepairState) {
      // Возвращаем пилюлю к прежнему значению: состояние поменяется только
      // после успешного создания ремонта, и сделает это сервер.
      stateController.value = _previousState;
      if (!mounted) return;
      await _openCreateRepair();
      return;
    }

    try {
      await GlobalState.dataProvider
          .updateEquipmentState(widget.machine.uuid, newState);
      _previousState = newState;
      _showStateSnack(message: successMsg, ok: true);
    } catch (e) {
      if (!mounted) return;
      // Ремонт мог появиться, пока обходчик стоял на экране: локальная
      // проверка его не увидела, а сервер отказал. Показываем то же
      // объяснение, а не сырую ошибку (п. 4.4.5 отчёта).
      if (await _reloadBlockingRepair() != null) {
        if (!mounted) return;
        stateController.value = _previousState;
        _showEquipmentInRepair();
        return;
      }
      if (!mounted) return;
      stateController.value = _previousState;
      final serverMessage = e is ServerFailureException &&
              !e.isTransient &&
              RegExp(r'[А-Яа-яЁё]').hasMatch(e.message)
          ? e.message
          : null;
      _showStateSnack(
        message: _isOfflineError(e) ? offlineMsg : (serverMessage ?? otherMsg),
        ok: false,
      );
    }
  }

  /// Активный ремонт по этому оборудованию из офлайн-кэша. Работает без сети —
  /// в кэше лежат все активные ремонты обходчика.
  Repair? _activeRepairForMachine() {
    for (final repair in GlobalState.dataProvider.repairs) {
      if (repair.equipmentUuid == widget.machine.uuid && repair.isActive) {
        return repair;
      }
    }
    return null;
  }

  /// Перечитывает ремонты с сервера и ищет тот, что занял оборудование.
  /// Нужен после отказа: локальный кэш мог отстать.
  Future<Repair?> _reloadBlockingRepair() async {
    try {
      await GlobalState.dataProvider.syncMyRepairs();
    } catch (_) {
      // Без связи остаёмся на том, что есть в кэше.
    }
    // Блок незакрытых ремонтов — тоже: окно выбирает ремонт по нему.
    await _loadUnfinished();
    return _activeRepairForMachine();
  }

  /// Оборудование занято ремонтом — состояние менять нельзя.
  ///
  /// Четыре признака, любого достаточно:
  /// * `has_open_repair` от сервера — единственный, который видит **чужие**
  ///   ремонты: `syncMyRepairs` приносит только ремонты этого обходчика;
  /// * состояние уже «В ремонте»;
  /// * активный ремонт в кэше — работает без связи, когда серверный признак
  ///   успел устареть;
  /// * черновик в очереди — ремонта на сервере ещё нет, но он вот-вот будет.
  bool get _isLockedByRepair =>
      _hasOpenRepair ||
      stateController.value == _inRepairState ||
      _activeRepairForMachine() != null ||
      // Запланированный черновик оборудование не держит — см.
      // [DataProvider.hasHoldingRepairDraft].
      GlobalState.dataProvider.hasHoldingRepairDraft(widget.machine.uuid);

  /// Объясняет, почему состояние заблокировано. Молчаливо неактивная пилюля
  /// вернула бы ровно ту жалобу, с которой всё началось: «нажимаю — ничего
  /// не происходит».
  ///
  /// Окно одно на все случаи — свой ремонт, черновик в очереди, чужой
  /// ремонт: «Открыть ремонт» появляется, только когда есть что открыть.
  void _explainLockedState() => _showEquipmentInRepair();

  Widget passport() {
    if (widget.removedEquipment) {
      return _RemovedEquipmentHeader(name: widget.machine.name);
    }
    return _HeroPassport(
      machine: widget.machine,
      stateController: stateController,
      showDetails: !Settings.qrResultShowSimplifiedView,
      lockedByRepair: () => _isLockedByRepair,
      onLockedTap: _explainLockedState,
      // Ни сменить состояние, ни завести ремонт роль не даёт — выбирать в
      // списке нечего. Если можно хоть одно, список открывается, а
      // недоступный пункт объясняется при выборе ([_onStateChanged]).
      noAccess: !GlobalState.dataProvider.sectionAccess.changeState &&
          !GlobalState.dataProvider.sectionAccess.repairCreate,
      onNoAccessTap: () =>
          showNoAccessDialog(context, AccessStrings.changeState),
    );
  }

  /// Наработка с формы — с отметкой времени и округлённая до сотых.
  ///
  /// Отметка — время открытия карточки, та же, что у осмотров этой пачки
  /// (`Scan.createdAt`): по ней очередь держит порядок показаний по
  /// оборудованию (`UsageUpdate.createdAt`). Сотые — потому что в базе
  /// `Numeric(15, 2)`: в составе осмотра лишний знак сервер отклоняет вместе
  /// с осмотром, а отдельным запросом молча обрезает.
  ///
  /// Без права на ввод показаний — пусто, что бы ни лежало в контроллере.
  /// Поле на экране в этом случае заперто, но роль могли сменить, пока
  /// карточка была открыта, а показание в составе осмотра без права сервер
  /// не принимает и откатывает весь осмотр — вместе с закрытием задачи и
  /// списанием ЗИП. Потерять одно показание дешевле.
  List<UsageUpdate> createUsageScans() {
    if (!GlobalState.dataProvider.sectionAccess.usage) return const [];
    return [
      for (final usage in usageController.value ?? const <UsageUpdate>[])
        UsageUpdate(
          usageParameterUuid: usage.usageParameterUuid,
          usageParameterValue: usage.usageParameterValue == null
              ? null
              : roundUsageValue(usage.usageParameterValue!),
          equipmentUuid: usage.equipmentUuid,
          createdAt: widget.openDateTime,
        ),
    ];
  }

  /// Фактический расход для отправки — готовая строка поля
  /// `actual_consumptions` формы `PATCH /v1/company/fault_inspections/{uuid}`.
  ///
  /// `null` — расход не заполнен. Поле тогда не отправляем вовсе: пустой
  /// список сервер понял бы как «расхода нет» и стёр бы уже сохранённые
  /// позиции, а списание не выполнил бы.
  String? _consumptionsPayload() {
    final lines = (consumptionController.value ?? const <ConsumptionLine>[])
        .where((line) => line.quantity > 0)
        .toList();
    if (lines.isEmpty) return null;
    return jsonEncode([
      for (final line in lines)
        {'spare_part_uuid': line.sparePartUuid, 'quantity': line.quantity},
    ]);
  }

  /// Названия позиций расхода — для показа, а не для сервера.
  ///
  /// Кладём их в осмотр вместе с расходом, потому что в самой очереди имён
  /// нет: `actual_consumptions` — это формат запроса, там только uuid. Если
  /// позицию удалят на сервере (а отказ «на складе 0» ровно об этом и
  /// говорит), справочник её потеряет, и подписать расход будет нечем.
  String? _consumptionNamesPayload() {
    final lines = (consumptionController.value ?? const <ConsumptionLine>[])
        .where((line) => line.quantity > 0)
        .toList();
    if (lines.isEmpty) return null;
    return jsonEncode({
      for (final line in lines) line.sparePartUuid: line.sparePartName,
    });
  }

  /// [maintenanceUsage] — готовое поле `usage_updates` (см.
  /// [usageUpdatesPayload]): уходит вместе с закрытием **каждой** задачи ТО
  /// в пачке — плановой или открытой (переназначенной), — одной транзакцией. Сервер считает следующее ТО от счётчика, и
  /// показание должно лечь до закрытия этой самой задачи. Раньше его вёз
  /// только первый ТО: упади его запрос (503), следующий закрылся бы без
  /// нового показания, и сервер посчитал бы ТО от старого счётчика. Повтор
  /// того же значения сервер принимает — это не уменьшение. С обычными
  /// задачами и заявками наработку не связываем: их отказ (нехватка ЗИП)
  /// держал бы и её, и наоборот.
  List<Scan>? createScans({String? maintenanceUsage}) {
    List<Scan> result = [];
    // Считаем один раз: расход относится к единственной выбранной задаче.
    final consumptionTask = consumptionTaskOf(equipmentController);
    final consumptionsPayload =
        consumptionTask == null ? null : _consumptionsPayload();
    final consumptionNames =
        consumptionTask == null ? null : _consumptionNamesPayload();

    // Если у компании включён множественный выбор задач и выбрано 2+ —
    // поля фото и комментария в UI заблокированы, поэтому не отправляем их
    // значения вместе с задачами, даже если они остались в контроллерах.
    final tasksLocked = equipmentController.allowMultiSelect &&
        equipmentController.value.length >= 2;

    var images = tasksLocked
        ? <String>[]
        : [
            imageData1Controller.value,
            imageData2Controller.value,
            imageData3Controller.value,
          ].where((v) {
            return v.length > 0;
          }).toList();
    final trimmedDesc = descController.text.trim();
    var taskComment = tasksLocked ? '' : trimmedDesc;

    var faultUUID =
        problemController.value != null && problemController.value!.id != 0
            ? problemController.value!.uuid
            : '';
    var priority = priorityController.value == null
        ? null
        : priorityController.value!.value;
    if (problemController.value != null && priority == null) {
      priority = (problemController.value!).defaultPriority;
    }
    var hasDesc = trimmedDesc.isNotEmpty;
    var hasPriority = priority != null;
    var hasOtherProblem = (problemController.value == TypicalProblem.other);
    var hasTypicalProblem = (problemController.value != null &&
        problemController.value != TypicalProblem.other);

    // Снимки прикладываем ровно к одной записи пачки, а не к каждой.
    //
    // Раньше `files: images` стояло и у осмотра задачи, и у заявки, а
    // `sendScan` грузит файлы отдельно на каждый запрос — одни и те же кадры
    // уезжали дважды. В цеху со слабой связью очередь из-за этого разбиралась
    // вдвое дольше.
    //
    // Отдаём их **заявке**, а не первой записи пачки, как предлагал план:
    // заявка — это сообщение о неисправности, и снимок там доказательство, а
    // у закрытой периодической задачи он иллюстрация. Если заявки нет, снимки
    // остаются у осмотра.
    //
    // Третья ветка условия создания заявки (`hasDesc && … && !hasTasks`) сюда
    // не входит намеренно: она срабатывает только когда задач нет вовсе, и
    // делить снимки не с кем.
    final willCreateProblem =
        (hasDesc && hasOtherProblem && hasPriority) || hasTypicalProblem;
    final taskImages = willCreateProblem ? const <String>[] : images;

    var hasTasks = false;
    for (var task in equipmentController.value) {
      if (task.resultStatus == 'scheduled') {
        final carriesUsage = maintenanceUsage != null &&
            GlobalState.dataProvider.isMaintenanceTask(task);
        result.add(Scan(
            taskUuid: task.uuid,
            resultStatus: 'closed',
            taskTitle: task.periodicTask?.title,
            equipmentName: widget.machine.name,
            files: taskImages,
            comment: taskComment,
            priority: '',
            equipmentUuid: widget.machine.uuid,
            faultUuid: '',
            closedAt: GlobalState.nowUTCDate,
            createdAt: widget.openDateTime,
            actualConsumptions:
                task.uuid == consumptionTask?.uuid ? consumptionsPayload : null,
            consumptionNames:
                task.uuid == consumptionTask?.uuid ? consumptionNames : null,
            periodicTaskUuid: task.periodicTask?.uuid ?? '',
            eventId: Scan.newEventId(),
            usageUpdates: carriesUsage ? maintenanceUsage : null));
        hasTasks = true;
      }
      // Возвращённая на доработку: статус у неё `closed`, сдаётся снова как
      // выполненная — с версией результата, на которую отвечает обходчик.
      // Остальное — как у плановой: связь с периодической задачей (ожидание
      // наработки), показание ТО в том же запросе.
      final returned = task.access;
      if (task.resultStatus == 'closed' &&
          returned != null &&
          returned.returned) {
        final carriesUsage = maintenanceUsage != null &&
            GlobalState.dataProvider.isMaintenanceTask(task);
        final resetsRefinedComponent = shouldResetReworkComponent(
          cached: GlobalState.dataProvider
              .cachedEquipmentComponents(widget.machine.uuid),
          allowComponentPicker: !widget.removedEquipment,
          selectedTaskCount: equipmentController.value.length,
          issuedTargetComponentUuid: task.issuedTargetComponentUuid,
          targetComponentUuid: task.targetComponentUuid,
          selectedComponent: componentController.value,
        );
        result.add(Scan(
            taskUuid: task.uuid,
            resultStatus: 'closed',
            taskTitle: task.periodicTask?.title,
            equipmentName: widget.machine.name,
            files: taskImages,
            comment: taskComment,
            priority: '',
            equipmentUuid: widget.machine.uuid,
            faultUuid: '',
            closedAt: GlobalState.nowUTCDate,
            createdAt: widget.openDateTime,
            // Расход не указан — поля нет, и на сервере остаётся прежний;
            // указан — заменяет прежний (сервер спишет или вернёт разницу).
            actualConsumptions:
                task.uuid == consumptionTask?.uuid ? consumptionsPayload : null,
            consumptionNames:
                task.uuid == consumptionTask?.uuid ? consumptionNames : null,
            periodicTaskUuid: task.periodicTask?.uuid ?? '',
            eventId: Scan.newEventId(),
            usageUpdates: carriesUsage ? maintenanceUsage : null,
            reviewRevision: returned.reviewRevision,
            resetComponent: resetsRefinedComponent));
        hasTasks = true;
      }
      if (task.resultStatus == 'open') {
        // Открытым бывает и ТО — переназначенное (`reassign` переводит
        // экземпляр из `scheduled` в `open`). Сервер пересчитывает следующее
        // ТО по задаче самого осмотра, поэтому наработка едет в том же
        // запросе, что и у плановой: отдельной очередью она ушла бы позже
        // закрытия, и ТО посчиталось бы от старого показания.
        //
        // Связь с периодической задачей сохраняем, как у плановой: по ней
        // `addScan` ставит признак ТО, и очередь держит закрытие, пока не
        // уйдёт показание, внесённое **раньше** (лежит в очереди наработки, а
        // в этот осмотр нового не вписали). Пустая связь пускала закрытие
        // вперёд. Прямой осмотр периодической задачи не имеет — у него пусто.
        final carriesUsage = maintenanceUsage != null &&
            GlobalState.dataProvider.isMaintenanceTask(task);
        result.add(Scan(
            taskUuid: task.uuid,
            resultStatus: 'closed',
            taskTitle: task.periodicTask?.title,
            equipmentName: widget.machine.name,
            files: taskImages,
            comment: taskComment,
            priority: '',
            equipmentUuid: widget.machine.uuid,
            faultUuid: '',
            closedAt: GlobalState.nowUTCDate,
            createdAt: widget.openDateTime,
            actualConsumptions:
                task.uuid == consumptionTask?.uuid ? consumptionsPayload : null,
            consumptionNames:
                task.uuid == consumptionTask?.uuid ? consumptionNames : null,
            periodicTaskUuid: task.periodicTask?.uuid ?? '',
            eventId: Scan.newEventId(),
            usageUpdates: carriesUsage ? maintenanceUsage : null));
        hasTasks = true;
      }
    }

    if (hasOtherProblem) {
      final tooLong = trimmedDesc.length > problemDescriptionLimit;
      var returnEmpty = false;
      if (!hasDesc || tooLong) {
        returnEmpty = true;
      }
      if (!hasPriority) {
        returnEmpty = true;
      }
      if (returnEmpty) {
        if (mounted) {
          setState(() {
            _highlightDescError = !hasDesc || tooLong;
            _descErrorText = tooLong
                ? 'Описание проблемы — не больше $problemDescriptionLimit символов (сейчас ${trimmedDesc.length})'
                : null;
            _highlightPriorityError = !hasPriority;
          });
        }
        return null;
      }
    }

    if (mounted) {
      setState(() {
        _highlightDescError = false;
        _descErrorText = null;
        _highlightPriorityError = false;
      });
    }

    final canCreateDirectInspection =
        GlobalState.dataProvider.sectionAccess.inspection;
    final useUnifiedProblemTask =
        GlobalState.dataProvider.problemDirectionsSupported;
    final chosenDirection =
        useUnifiedProblemTask ? directionController.value : null;
    final createsProblem =
        (hasDesc && hasOtherProblem && hasPriority) || hasTypicalProblem;
    if (canCreateDirectInspection &&
        (createsProblem ||
            ((hasDesc || (images.isNotEmpty && maintenanceUsage == null)) &&
                !hasOtherProblem &&
                !hasPriority &&
                !hasTypicalProblem &&
                !hasTasks))) {
      final unified = useUnifiedProblemTask && createsProblem;
      result.add(Scan(
        taskUuid: '',
        equipmentName: widget.machine.name,
        resultStatus: (!unified && hasOtherProblem && faultUUID.isEmpty)
            ? 'open'
            : 'closed',
        files: images,
        comment: trimmedDesc,
        priority: hasOtherProblem ? priority : (unified ? '' : priority),
        equipmentUuid: widget.machine.uuid,
        closedAt: GlobalState.nowUTCDate,
        createdAt: widget.openDateTime,
        faultUuid: faultUUID,
        faultTitle: hasTypicalProblem ? problemController.value!.title : null,
        isOtherFault: hasOtherProblem,
        periodicTaskUuid: '',
        eventId: Scan.newEventId(),
        createProblemTask: unified,
        problemDirectionUuid: unified ? chosenDirection?.uuid : null,
        problemDirectionName: unified ? chosenDirection?.name : null,
      ));
    }
    return result;
  }

  /// Закрытый осмотр оборудования без задачи и без неисправности — для
  /// случая, когда обходчик внёс только наработку.
  ///
  /// Сервер такой принимает так же, как осмотр «только с комментарием».
  /// Комментарий — показания, иначе запись в истории была бы пустой. Свой
  /// комментарий обходчика здесь всегда пуст: будь он, осмотр собрал бы
  /// [createScans].
  ///
  /// Задачу на ТО это не создаёт и не должно: её создаёт сервер сам, когда
  /// наработка доходит до порога, — по значению параметра, а не по осмотру.
  ///
  /// Показания уходят в том же запросе ([Scan.usageUpdates]): сервер
  /// применяет их в одной транзакции с осмотром, отклонил — откатил обоих.
  /// Отдельной записью в очередь наработки они не кладутся.
  Scan _usageOnlyInspection(List<UsageUpdate> usageScans, String usage) {
    final images = [
      imageData1Controller.value,
      imageData2Controller.value,
      imageData3Controller.value,
    ].where((v) => v.isNotEmpty).toList();
    return Scan(
      taskUuid: '',
      equipmentName: widget.machine.name,
      resultStatus: 'closed',
      files: images,
      comment: UsageQueueStrings.inspectionComment([
        for (final reading in usageScans)
          if (reading.usageParameterValue != null) _usageReading(reading),
      ]),
      priority: null,
      equipmentUuid: widget.machine.uuid,
      closedAt: GlobalState.nowUTCDate,
      createdAt: widget.openDateTime,
      faultUuid: '',
      periodicTaskUuid: '',
      eventId: Scan.newEventId(),
      usageUpdates: usage,
    );
  }

  /// Показание для комментария: «1250 м/ч». Единица — из справочника; без
  /// него (не синхронизирован) остаётся одно число, а не падение:
  /// `getUsageUnitShortName` на пустом справочнике бросает.
  String _usageReading(UsageUpdate usage) {
    final value = formatQuantity(usage.usageParameterValue!);
    String? unitType;
    for (final parameter in widget.machine.usageParameters) {
      if (parameter.uuid == usage.usageParameterUuid) {
        unitType = parameter.unitType;
      }
    }
    String? shortName;
    for (final unit in GlobalState.dataProvider.usageUnits) {
      if (unit.value == unitType) shortName = unit.shortName;
    }
    if (shortName == null || shortName.isEmpty) return value;
    return '$value $shortName';
  }

  /// Проверяет, что выбранный до окна подтверждения [chosen] компонент всё
  /// ещё доступен после закрытия диалога (за это время фоновая синхронизация
  /// могла отключить узел и сбросить `componentController.value` в `null`).
  bool _isChosenComponentStillAvailable(EquipmentComponentItem chosen) {
    if (componentController.value?.uuid != chosen.uuid) return false;
    final cached = GlobalState.dataProvider
        .cachedEquipmentComponents(widget.machine.uuid);
    if (cached == null) return true;
    final active = activeEquipmentComponents(cached);
    final taskScopes = [
      for (final task in equipmentController.selectedTasks)
        task.issuedTargetComponentUuid,
    ];
    if (hasComponentTargetedTask(taskScopes)) return false;
    final allowed = allowedInspectionComponents(
      active: active,
      taskScopes: taskScopes,
    );
    return allowed.any((item) => item.uuid == chosen.uuid);
  }

  /// Проверяет, что выбранное до окна подтверждения направление не отключили
  /// в фоне за время показа диалога (включая случай, когда отключили последнее
  /// активное направление и список стал пустым при подтверждённом `supported`).
  bool _isChosenDirectionStillAvailable(ProblemDirectionOption chosen) {
    if (directionController.value?.uuid != chosen.uuid) return false;
    final dp = GlobalState.dataProvider;
    final list = dp.problemDirections.value;
    if (!dp.problemDirectionsSupported && list.isEmpty) return true;
    return list.any((item) => item.uuid == chosen.uuid);
  }

  /// Проверяет, что выбранная типовая неисправность не пропала из справочника
  /// в фоне за время показа диалога подтверждения.
  bool _isChosenTypicalProblemStillAvailable(TypicalProblem chosen) {
    if (chosen == TypicalProblem.other || chosen == TypicalProblem.empty) {
      return true;
    }
    final list = GlobalState.dataProvider.typicalProblems;
    if (list.isEmpty) return true;
    return list.any((item) => item.uuid == chosen.uuid);
  }

  /// Пакет, уже записанный в журнал `stringBox`, но не доведённый до конца
  /// публикации из-за ошибки Hive. Повторное нажатие «Отправить» дораскладывает
  /// именно его с теми же `eventId` и `storageKey`, не создавая дубликат.
  InspectionSubmissionBundle? _pendingSubmissionBundle;
  QueueStamp? _pendingSubmissionStamp;
  List<UsageUpdate> _pendingSubmissionUsageScans = const [];

  InspectionSubmissionBundle _prepareSubmissionBundle(
    List<Scan> scans,
    List<UsageUpdate> usageScans, {
    required EquipmentComponentItem? component,
    required QueueStamp stamp,
  }) {
    final provider = GlobalState.dataProvider;
    final periodicTasks = <PeriodicTaskRequest>[];
    final preparedScans = <Scan>[];

    // Компонент — один на весь пакет, зафиксированный до окна подтверждения:
    // осмотры и заявка «Проблема» ложатся на него (бэкенд `c5d685d`).
    // Если выбраны задачи на конкретный компонент (поле выбора скрыто и
    // `component == null`), сами задачи закрываются по своей цели на сервере,
    // а привязанная к пакету проблема/прямой осмотр наследует общий компонент
    // этих задач.
    final cachedComponents =
        provider.cachedEquipmentComponents(widget.machine.uuid);
    final activeComponentUuids = cachedComponents == null
        ? null
        : {
            for (final item in activeEquipmentComponents(cachedComponents))
              item.uuid,
          };
    final inheritedTaskComponent = component == null
        ? commonTaskComponent(
            [
              for (final task in equipmentController.selectedTasks)
                (
                  targetUuid: task.targetComponentUuid,
                  issuedUuid: task.issuedTargetComponentUuid,
                  path: task.nodeLabel,
                  issuedPath: task.effectiveIssuedTargetPath
                      ?.join(kComponentPathSeparator),
                ),
            ],
            activeComponentUuids: activeComponentUuids,
          )
        : null;
    for (var scan in scans) {
      if ((scan.eventId ?? '').trim().isEmpty) {
        scan.eventId = Scan.newEventId();
      }
      final isDirectScan = scan.taskUuid == null || scan.taskUuid!.isEmpty;
      final directUuid = component?.uuid ?? inheritedTaskComponent?.uuid;
      final directPath = component?.pathLabel ?? inheritedTaskComponent?.path;
      if (component != null) {
        scan = scan.withComponent(component.uuid, component.pathLabel);
      } else if (isDirectScan && directUuid != null) {
        scan = scan.withComponent(directUuid, directPath);
      }
      if (scan.resultStatus == 'open') {
        scan.resultStatus = 'closed';
        final trimmedDesc = descController.text.trim();
        periodicTasks.add(PeriodicTaskRequest(
          equipmentUuid: widget.machine.uuid,
          node: null,
          title: 'Проблема',
          description: trimmedDesc.isNotEmpty ? trimmedDesc : null,
          periodicityRule: 'once',
          customRoleIds: null,
          nextDueAt: GlobalState.nowUTCDate,
          photos: scan.files,
          params: {
            'target_type': 'ad_hoc',
            'priority': scan.priority,
          },
          // Ключ события — один на все повторы отправки этой заявки.
          eventId: Scan.newEventId(),
          componentUuid: directUuid,
          componentPath: directPath,
          linkedScanEventId: scan.eventId,
        ));
      }
      preparedScans.add(scan);
    }

    return provider.prepareInspectionSubmissionBundle(
      usageUpdates: usageScans,
      periodicTasks: periodicTasks,
      scans: preparedScans,
      stamp: stamp,
    );
  }

  Future<void> _publishBundle(
    DataProvider dataProvider,
    InspectionSubmissionBundle bundle,
    QueueStamp stamp,
    List<UsageUpdate> usageScans, {
    required bool onlyIfMissing,
  }) async {
    _pendingSubmissionBundle = bundle;
    _pendingSubmissionStamp = stamp;
    _pendingSubmissionUsageScans = usageScans;
    try {
      await dataProvider.enqueuePreparedInspectionSubmission(
        bundle,
        stamp: stamp,
        onlyIfMissing: onlyIfMissing,
      );
    } catch (_) {
      // Если запись упала ДО сохранения журнала на диск, пакета в журнале нет —
      // очищаем незаписанный черновик, чтобы повтор собрал форму заново.
      if (!dataProvider.stringBox.containsKey(bundle.storageKey)) {
        _pendingSubmissionBundle = null;
        _pendingSubmissionStamp = null;
        _pendingSubmissionUsageScans = const [];
      }
      rethrow;
    }
    _pendingSubmissionBundle = null;
    _pendingSubmissionStamp = null;
    _pendingSubmissionUsageScans = const [];
    dataProvider.mainSync();
    for (var usageScan in usageScans) {
      if (usageScan.usageParameterValue == null) continue;
      for (var usageParam in widget.machine.usageParameters) {
        if (usageScan.usageParameterUuid == usageParam.uuid) {
          usageParam.currentValue = usageScan.usageParameterValue!;
        }
      }
    }
    await _clearCameraDraft();
    if (!mounted) return;
    // Осмотр отправлен — закрываем карточку и возвращаемся туда, откуда её
    // открыли: к камере или в список осмотров. Запасной адрес нужен, если
    // карточку открыли с пустым стеком.
    GoRouter.of(context).backOr(
      GoRouter.of(context).location == '/qr_result_problems'
          ? '/problems'
          : '/qr_scanner',
    );
  }

  @override
  Widget build(BuildContext context) {
    // `read`, а не `watch`: DataProvider не ChangeNotifier и положен в дерево
    // обычным Provider, так что подписываться тут не на что — `watch` лишь
    // выглядел реактивным. За изменениями данных следят ревизии кэша
    // (`repairsRevision`, `sparePartsRevision`).
    final dataProvider = context.read<DataProvider>();

    WidgetsBinding.instance.addPostFrameCallback(
      (timeStamp) {
        UpdateManager.checkForUpdate(context);
      },
    );

    return Scaffold(
      appBar: MyAppBar.build(context) as AppBar,
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
        child: Column(
          spacing: 8,
          children: [
            // Плашки паузы новых задач здесь больше нет (решение 09.11.2026):
            // обходчику пауза ничего не меняет — выданные задачи, заявки и
            // ППР работают как обычно, а плановую выдачу решает сервер.
            passport(),
            // Незакрытые ремонты по оборудованию (макет 14h): кто и когда уже
            // работает. Нажатие открывает ремонт.
            if (!widget.removedEquipment && !_unfinished.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppConstants.spacingSM,
                  vertical: AppConstants.spacingSM,
                ),
                child: UnfinishedRepairsBlock(
                  data: _unfinished,
                  onOpen: (uuid, repair) =>
                      _openRepairPage('/repairs/$uuid', extra: repair),
                  onOpenDraft: (draft) =>
                      _openRepairPage('/repair_draft/${draft.localId}'),
                ),
              ),
            ResultControls(
              machine: widget.machine,
              descController: descController,
              imageData1Controller: imageData1Controller,
              imageData2Controller: imageData2Controller,
              imageData3Controller: imageData3Controller,
              priorityController: priorityController,
              problemController: problemController,
              componentController: componentController,
              directionController: directionController,
              equipmentDetailController: equipmentController,
              usageController: usageController,
              consumptionController: consumptionController,
              highlightDescError: _highlightDescError,
              descErrorText: _descErrorText,
              highlightPriorityError: _highlightPriorityError,
              usageCommitter: usageCommitter,
              // Проблема по удалённому оборудованию создала бы заявку.
              allowProblem: !widget.removedEquipment,
              onBeforeCameraPick: _saveCameraDraft,
              onAfterCameraPick: _clearCameraDraft,
              photoBytesPicker: widget.photoBytesPicker,
            ),
          ],
        ),
      ),
      bottomNavigationBar: _SubmitBar(
        onSubmit: _isSubmitting ? null : () => _submit(dataProvider),
      ),
    );
  }

  /// Отправка уже идёт — с первого нажатия до конца записи или отмены (ревью
  /// 01.12.2026). Второе нажатие, пока Hive пишет первый пакет, создало бы
  /// второй осмотр или заявку с новыми ключами событий, и сервер принял бы
  /// их как отдельные.
  bool _isSubmitting = false;

  Future<void> _submit(DataProvider dataProvider) async {
    if (_isSubmitting) return;
    setState(() => _isSubmitting = true);
    try {
      await _submitNow(dataProvider);
    } catch (_) {
      if (mounted) {
        final cs = Theme.of(context).colorScheme;
        final messenger = ScaffoldMessenger.of(context);
        messenger.clearSnackBars();
        messenger.showSnackBar(SnackBar(
          content: Text(
            InspectionComponentStrings.saveFailedRetry,
            style: Theme.of(context)
                .textTheme
                .bodyMedium
                ?.copyWith(color: cs.onError),
          ),
          backgroundColor: cs.error,
          behavior: SnackBarBehavior.floating,
        ));
      }
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  Future<void> _submitNow(DataProvider dataProvider) async {
    // Прошлая попытка уже зафиксировала пакет в журнале, но не завершила
    // раскладку/удаление журнала — продолжаем тот же пакет с теми же eventId.
    // Если фон/синхронизация уже успела его опубликовать (журнал удалён),
    // не пересоздаём пакет повторно, а завершаем выход из формы.
    final pendingBundle = _pendingSubmissionBundle;
    final pendingStamp = _pendingSubmissionStamp;
    if (pendingBundle != null && pendingStamp != null) {
      if (!dataProvider.stringBox.containsKey(pendingBundle.storageKey)) {
        final usageScans = _pendingSubmissionUsageScans;
        _pendingSubmissionBundle = null;
        _pendingSubmissionStamp = null;
        _pendingSubmissionUsageScans = const [];
        dataProvider.mainSync();
        for (var usageScan in usageScans) {
          if (usageScan.usageParameterValue == null) continue;
          for (var usageParam in widget.machine.usageParameters) {
            if (usageScan.usageParameterUuid == usageParam.uuid) {
              usageParam.currentValue = usageScan.usageParameterValue!;
            }
          }
        }
        await _clearCameraDraft();
        if (!mounted) return;
        GoRouter.of(context).backOr(
          GoRouter.of(context).location == '/qr_result_problems'
              ? '/problems'
              : '/qr_scanner',
        );
        return;
      }
      await _publishBundle(
        dataProvider,
        pendingBundle,
        pendingStamp,
        _pendingSubmissionUsageScans,
        onlyIfMissing: true,
      );
      return;
    }
    final isDemoMode = widget.machine.uuid == DemoEquipment.demoUuid;
    if (isDemoMode) {
      Settings.onboardingStep = 4;
      GoRouter.of(context).clearStackAndNavigate('/onboarding_video');
      return;
    }
    // Удалённое оборудование: отправить можно только взятую задачу. Без неё
    // ушёл бы прямой осмотр с одним комментарием или заявка — сервер прямой
    // осмотр принимает (стенд 09.11.2026, 201) и пишет в историю по
    // оборудованию, которого уже нет.
    //
    // Статус — текущий, а не с открытия экрана: оборудование могли удалить,
    // пока осмотр был открыт, и синхронизация это уже подтвердила.
    final removedNow = widget.removedEquipment ||
        dataProvider.removedEquipmentUuids.contains(widget.machine.uuid);
    final hasActiveProblem = problemController.value != null &&
        problemController.value != TypicalProblem.empty;
    if (removedNow &&
        (equipmentController.selectedTasks.isEmpty || hasActiveProblem)) {
      showInfoDialog(
        context,
        icon: Icons.checklist_rounded,
        tone: DialogTone.warning,
        title: widget.removedEquipment
            ? RemovedEquipmentStrings.chooseTaskTitle
            : RemovedEquipmentStrings.removedWhileOpenTitle,
        body: widget.removedEquipment
            ? RemovedEquipmentStrings.chooseTaskBody
            : RemovedEquipmentStrings.removedWhileOpenBody,
      );
      return;
    }
    // Принимаем и проверяем несохранённый ввод в раскрытых полях наработки:
    // ошибка валидации останавливает отправку с подсветкой поля, а корректное
    // число не теряется, если обходчик не нажал галочку внутри строки.
    final usageError = usageCommitter.commitPending();
    if (usageError != null) {
      showInfoDialog(
        context,
        icon: Icons.speed_rounded,
        tone: DialogTone.warning,
        title: 'Проверьте показания счётчиков',
        body: usageError,
      );
      return;
    }
    // Проверяем все прикреплённые снимки до постановки в очередь, чтобы пустой,
    // битый или > 10 МБ кадр не попал в кэш и не завис отклонённым.
    final tasksLocked = equipmentController.allowMultiSelect &&
        equipmentController.value.length >= 2;
    final attachedImages = tasksLocked
        ? const <String>[]
        : [
            imageData1Controller.value,
            imageData2Controller.value,
            imageData3Controller.value,
          ].where((v) => v.isNotEmpty).toList();
    final photoError = validateBase64Photos(attachedImages);
    if (photoError != null) {
      showInfoDialog(
        context,
        icon: Icons.broken_image_outlined,
        tone: DialogTone.warning,
        title: 'Проверьте фотографии',
        body: photoError,
      );
      return;
    }
    // Прямой осмотр (без выбранной задачи) требует права `inspection.create`:
    // без него сервер ответит 403, и запись застрянет в очереди. Предупреждаем
    // сразу на форме; чистый ввод наработки при наличии `access.usage` уходит
    // отдельным PATCH без прямого осмотра.
    final access = dataProvider.sectionAccess;
    final hasSelectedTasks = equipmentController.selectedTasks.isNotEmpty;
    final trimmedDesc = descController.text.trim();
    final wantsDirectInspection = !hasSelectedTasks &&
        (trimmedDesc.isNotEmpty ||
            attachedImages.isNotEmpty ||
            hasActiveProblem);
    if (wantsDirectInspection && !access.inspection) {
      showNoAccessDialog(context, AccessStrings.inspection);
      return;
    }
    // Фиксируем выбранный компонент, направление и проблему вместе с данными
    // формы до окна подтверждения: фоновая синхронизация не должна подменить
    // выбор молча, пока открыт диалог.
    final chosenComponent = componentController.value;
    final chosenDirection =
        dataProvider.problemDirectionsSupported ? directionController.value : null;
    final chosenProblem = problemController.value;
    final usageScans = createUsageScans();
    final usagePayload = usageUpdatesPayload(usageScans);
    final scans = createScans(maintenanceUsage: usagePayload);
    if (scans == null) return;
    // Внесли только наработку — осмотр всё равно создаём, если у роли есть право
    // `inspection.create`. Без этого права показания уйдут отдельным PATCH
    // параметра, не застревая с 403 в очереди осмотров.
    if (scans.isEmpty && usagePayload != null && access.inspection) {
      scans.add(_usageOnlyInspection(usageScans, usagePayload));
    }
    // Наработка, уехавшая внутри осмотра (ТО или «только наработка»),
    // отдельной записью в очередь наработки не кладётся: второй запрос с тем
    // же значением был бы лишним, а при отказе одного из двух история снова
    // разошлась бы с фактом.
    final separateUsage = scans.any((scan) => scan.usageUpdates != null)
        ? const <UsageUpdate>[]
        : usageScans;
    // Отдельная наработка по удалённому оборудованию ушла бы своим запросом
    // на его параметры, а проверки удаления там на сервере нет. Внутри задачи
    // ТО она остаётся — это часть завершения взятой задачи. Молча не
    // выкидываем: обходчик решил бы, что показания ушли.
    if (removedNow && separateUsage.isNotEmpty) {
      showInfoDialog(
        context,
        icon: Icons.speed_rounded,
        tone: DialogTone.warning,
        title: RemovedEquipmentStrings.usageBlockedTitle,
        body: RemovedEquipmentStrings.usageBlockedBody,
      );
      return;
    }
    if (scans.length + usageScans.length == 0) {
      showInfoDialog(
        context,
        icon: Icons.edit_note_rounded,
        tone: DialogTone.warning,
        title: DialogStrings.nothingToSendTitle,
        body: DialogStrings.nothingToSendBody,
      );
      return;
    }
    // Задача с настроенным расходом закрывается без единой позиции — значит
    // со склада ничего не спишется. Не запрещаем: ТО не всегда требует ЗИП.
    // Но переспрашиваем — забытый расход всплыл бы только у администратора,
    // в разъехавшихся остатках, и задним числом его уже не поправить.
    //
    // Спрашиваем только по настроенной задаче. Раздел расхода теперь есть у
    // каждой периодической задачи, и без этой проверки подтверждение вылезало
    // бы при закрытии любого обычного осмотра — там пустой расход не забывчивость,
    // а норма жизни.
    //
    // Считаем по всем выбранным задачам, а не по единственной. Раньше проверка
    // начиналась с `consumptionTask != null`, а он пуст при двух и более
    // выбранных, — и предупреждение молчало ровно там, где нужнее всего:
    // расход в этом случае не только не заполнен, но и заполнить его негде.
    final consumptionTask = consumptionTaskOf(equipmentController);
    // Доработка без нового расхода ничего не «пропускает»: на сервере
    // остаётся прежний, — переспрашивать о ней незачем.
    final configuredTasks = configuredConsumptionTasksOf(equipmentController)
        .where((task) => !task.isReturnedForRework)
        .toList();
    final skipsWriteOff = configuredTasks.isNotEmpty &&
        (consumptionTask == null || _consumptionsPayload() == null);
    // Причина разная — «забыли заполнить» или «выбрано несколько задач», — и
    // текст подтверждения тоже.
    final multipleTasks = equipmentController.selectedTasks.length > 1;

    // Второй повод переспросить: расход заполнен, но на складе столько нет.
    // С первым он не пересекается — при пустом расходе нехватке взяться
    // неоткуда, — поэтому это не «или/или», а два независимых случая.
    //
    // Считаем по локальному справочнику, и потому именно спрашиваем, а не
    // запрещаем: без сети остатки могли устареть, и «сервер откажет» здесь
    // предположение, пусть и почти всегда верное.
    final shortages = consumptionTask == null
        ? const <ConsumptionShortage>[]
        : consumptionShortages(
            consumptionController.value ?? const <ConsumptionLine>[]);
    final shortageList = [
      for (final shortage in shortages)
        shortage.hasQueuedReservation
            ? (shortage.available <= 0
                ? InspectionConsumptionStrings.shortagePositionEmptyWithQueued(
                    shortage.sparePartName,
                    shortage.queuedReservedLabel,
                  )
                : InspectionConsumptionStrings.shortagePositionWithQueued(
                    shortage.sparePartName,
                    shortage.availableLabel,
                    shortage.queuedReservedLabel,
                  ))
            : (shortage.available <= 0
                ? InspectionConsumptionStrings.shortagePositionEmpty(
                    shortage.sparePartName)
                : InspectionConsumptionStrings.shortagePosition(
                    shortage.sparePartName, shortage.availableLabel)),
    ].join(', ');

    // Без особых обстоятельств — простое «Отправить осмотр?». Расход не
    // записан или на складе меньше — оранжевое окно со своим заголовком и
    // пояснением.
    final warnsConsumption = skipsWriteOff || shortages.isNotEmpty;
    final confirmed = await showConfirmDialog(
      context,
      icon: warnsConsumption ? Icons.inventory_2_outlined : Icons.send_rounded,
      tone: warnsConsumption ? DialogTone.warning : DialogTone.primary,
      title: skipsWriteOff
          ? (multipleTasks
              ? InspectionConsumptionStrings.confirmMultiTaskTitle
              : InspectionConsumptionStrings.confirmEmptyTitle)
          : (shortages.isEmpty
              ? DialogStrings.sendInspectionTitle
              : InspectionConsumptionStrings.confirmShortageTitle),
      body: skipsWriteOff
          ? (multipleTasks
              ? InspectionConsumptionStrings.confirmMultiTaskBody
              : InspectionConsumptionStrings.confirmEmptyBody)
          : (shortages.isEmpty
              ? null
              : InspectionConsumptionStrings.confirmShortageBody(shortageList)),
      confirmLabel: DialogStrings.send,
      confirmIcon: Icons.send_rounded,
    );
    if (!confirmed || !mounted) return;
    if (chosenComponent != null &&
        !_isChosenComponentStillAvailable(chosenComponent)) {
      showInfoDialog(
        context,
        icon: Icons.account_tree_outlined,
        tone: DialogTone.warning,
        title: InspectionComponentStrings.targetChangedTitle,
        body: InspectionComponentStrings.targetChangedBody(
          chosenComponent.pathLabel,
        ),
      );
      return;
    }
    if (chosenDirection != null &&
        !_isChosenDirectionStillAvailable(chosenDirection)) {
      directionController.value = null;
      showInfoDialog(
        context,
        icon: Icons.explore_outlined,
        tone: DialogTone.warning,
        title: ProblemDirectionStrings.directionChangedTitle,
        body: ProblemDirectionStrings.directionChangedBody(chosenDirection.name),
      );
      return;
    }
    if (chosenProblem != null &&
        !_isChosenTypicalProblemStillAvailable(chosenProblem)) {
      problemController.value = null;
      showInfoDialog(
        context,
        icon: Icons.warning_amber_rounded,
        tone: DialogTone.warning,
        title: ProblemDirectionStrings.faultChangedTitle,
        body: ProblemDirectionStrings.faultChangedBody(chosenProblem.title),
      );
      return;
    }
    // Владелец и учётка — одни на всё сохранение (ревью 01.12.2026): выход
    // или вход другого посреди записи не должен разделить пакет.
    final stamp = dataProvider.queueStamp();
    final bundle = _prepareSubmissionBundle(
      scans,
      separateUsage,
      component: chosenComponent,
      stamp: stamp,
    );
    await _publishBundle(
      dataProvider,
      bundle,
      stamp,
      usageScans,
      onlyIfMissing: false,
    );
  }

  void _clearValidationHighlights() {
    if (_highlightDescError ||
        _highlightPriorityError ||
        _descErrorText != null) {
      setState(() {
        _highlightDescError = false;
        _descErrorText = null;
        _highlightPriorityError = false;
      });
    }
  }

  bool _isProcessingConflict = false;

  void _onProblemChanged() async {
    if (_isProcessingConflict) return;

    final problem = problemController.value;

    if (problem != null && problem != TypicalProblem.empty) {
      if (equipmentController.selectedTasks.isNotEmpty) {
        if (!mounted) return;

        // Только что выбрали проблему — главная кнопка оставляет её и
        // снимает задачу; отказ возвращает прежний выбор.
        final cancelTask = await _askTaskOrProblem(keepTaskFirst: false);

        if (!mounted) return;

        if (cancelTask == true) {
          equipmentController.clearSelection();
        } else {
          _isProcessingConflict = true;
          problemController.value = null;
          _isProcessingConflict = false;
          return;
        }
      }
    }

    final currentProblem = problemController.value;
    if (currentProblem != TypicalProblem.other &&
        priorityController.value != null) {
      priorityController.value = null;
    }
    // Сбрасываем направление при снятии проблемы; при переключении между
    // типовой и «Другое» выбранное направление сохраняем.
    if ((currentProblem == null || currentProblem == TypicalProblem.empty) &&
        directionController.value != null) {
      directionController.value = null;
    }
  }

  void _onTaskChanged() async {
    if (_isProcessingConflict) return;

    if (equipmentController.selectedTasks.isNotEmpty) {
      final currentProblem = problemController.value;
      if (currentProblem != null && currentProblem != TypicalProblem.empty) {
        if (!mounted) return;

        // Только что выбрали задачу — главная кнопка оставляет её и снимает
        // проблему; отказ возвращает прежний выбор.
        final cancelProblem = await _askTaskOrProblem(keepTaskFirst: true);

        if (!mounted) return;

        if (cancelProblem == true) {
          _isProcessingConflict = true;
          problemController.value = null;
          priorityController.value = null;
          directionController.value = null;
          _isProcessingConflict = false;
        } else {
          _isProcessingConflict = true;
          equipmentController.clearSelection();
          _isProcessingConflict = false;
        }
      }
    }
  }

  /// Задачу и проблему одновременно выбрать нельзя — что оставить.
  ///
  /// Главная кнопка — только что выбранное ([keepTaskFirst] — задача), вторая
  /// — прежнее. `true` — оставить только что выбранное. Мимо окна не
  /// закрыть: без ответа непонятно, что снимать; «назад» — как вторая кнопка.
  Future<bool> _askTaskOrProblem({required bool keepTaskFirst}) {
    return showConfirmDialog(
      context,
      icon: Icons.rule_rounded,
      tone: DialogTone.warning,
      title: DialogStrings.taskOrProblemTitle,
      body: DialogStrings.taskOrProblemBody,
      confirmLabel:
          keepTaskFirst ? DialogStrings.keepTask : DialogStrings.keepProblem,
      cancelLabel:
          keepTaskFirst ? DialogStrings.keepProblem : DialogStrings.keepTask,
      barrierDismissible: false,
    );
  }

  @override
  void initState() {
    super.initState();
    // Локальная пометка «В ремонте» (п. 4.5.7 отчёта): состояние ставит
    // сервер при создании ремонта, но пока черновик лежит в очереди, сервер о
    // нём не знает, и справочник оборудования показывал бы прежнее состояние.
    // Отдельного хранилища пометок не заводим — очередь черновиков и есть
    // хранилище, независимое от справочника: синхронизация перезаписывает
    // справочник целиком, а очередь не трогает.
    final hasDraft =
        GlobalState.dataProvider.hasHoldingRepairDraft(widget.machine.uuid);
    _previousState = hasDraft ? _inRepairState : widget.machine.state;
    stateController.value = _previousState;
    stateController.valueNotifier.addListener(_onStateChanged);
    // Подсказка «уже есть ремонты» — в фоне: экран рисуется сразу, блок
    // появится, когда придёт ответ (без сети — из кэша).
    _loadUnfinished();
    GlobalState.dataProvider.equipmentEvents.addListener(_onEquipmentEvent);
    descController.addListener(_clearValidationHighlights);
    priorityController.valueNotifier.addListener(_clearValidationHighlights);
    problemController.valueNotifier.addListener(_onProblemChanged);
    equipmentController.valueNotifier.addListener(_onTaskChanged);

    // Справочник ЗИП и список направлений для проблем нужны прямо на форме,
    // а на карточку попадают сразу со сканера — подтягиваем в фоне без блокировки.
    GlobalState.dataProvider.ensureSparePartsLoaded();
    unawaited(GlobalState.dataProvider.ensureProblemDirectionsLoaded());

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() {});
      _restoreCameraDraftIfNeeded();
    });
  }

  Future<void> _saveCameraDraft(int slotIndex) async {
    final dp = GlobalState.dataProvider;
    // Тихо фиксируем валидный несохранённый ввод наработки в раскрытых полях,
    // чтобы он попал в черновик камеры даже без промежуточного нажатия «✓» (A1).
    usageCommitter.commitValidDrafts();
    final problem = problemController.value;
    String? problemKind;
    String? problemUuid;
    if (problem != null) {
      if (problem == TypicalProblem.other) {
        problemKind = 'other';
      } else if (problem == TypicalProblem.empty) {
        problemKind = 'empty';
      } else {
        problemKind = 'uuid';
        problemUuid = problem.uuid;
      }
    }
    final priority = priorityController.value;
    final usageList = usageController.value ?? const <UsageUpdate>[];
    final consumptionList =
        consumptionController.value ?? const <ConsumptionLine>[];
    await InspectionCameraDraftStore.save(
      dp.stringBox,
      accountScope: dp.activeAccountScope,
      draft: InspectionCameraDraft(
        equipmentUuid: widget.machine.uuid,
        removedEquipment: widget.removedEquipment,
        removedEquipmentName:
            widget.removedEquipment ? widget.machine.name : null,
        comment: descController.text,
        photos: [
          imageData1Controller.value,
          imageData2Controller.value,
          imageData3Controller.value,
        ],
        targetSlot: slotIndex,
        selectedTaskUuids: [
          for (final t in equipmentController.selectedTasks) t.uuid,
        ],
        problemKind: problemKind,
        problemUuid: problemUuid,
        priorityValue: priority?.value?.toString(),
        problemDirectionUuid: directionController.value?.uuid,
        problemDirectionName: directionController.value?.name,
        componentUuid: componentController.value?.uuid,
        componentName: componentController.value?.name,
        componentKind: componentController.value?.kind,
        componentPath: componentController.value?.path ?? const [],
        usageUpdates: [
          for (final u in usageList)
            if (u.usageParameterUuid != null &&
                u.usageParameterUuid!.isNotEmpty &&
                u.usageParameterValue != null)
              {
                'usage_parameter_uuid': u.usageParameterUuid,
                'usage_parameter_value': u.usageParameterValue,
                'equipment_uuid': u.equipmentUuid ?? widget.machine.uuid,
                if (u.createdAt != null) 'created_at': u.createdAt,
              },
        ],
        consumptions: [
          for (final c in consumptionList)
            {
              'spare_part_uuid': c.sparePartUuid,
              'spare_part_name': c.sparePartName,
              if (c.unitName != null) 'unit_name': c.unitName,
              'quantity': c.quantity,
              if (c.normQuantity != null) 'norm_quantity': c.normQuantity,
            },
        ],
        createdAt: InspectionCameraDraftStore.now(),
      ),
    );
  }

  Future<void> _clearCameraDraft() async {
    final dp = GlobalState.dataProvider;
    await InspectionCameraDraftStore.clear(
      dp.stringBox,
      accountScope: dp.activeAccountScope,
    );
  }

  Future<void> _restoreCameraDraftIfNeeded() async {
    final dp = GlobalState.dataProvider;
    final draft = InspectionCameraDraftStore.load(
      dp.stringBox,
      accountScope: dp.activeAccountScope,
    );
    if (draft == null || draft.equipmentUuid != widget.machine.uuid) return;
    final controllers = [
      imageData1Controller,
      imageData2Controller,
      imageData3Controller,
    ];
    _isProcessingConflict = true;
    try {
      if (equipmentController.selectedTasks.isEmpty &&
          draft.selectedTaskUuids.isNotEmpty) {
        final wanted = draft.selectedTaskUuids.toSet();
        final available = dp.getTasksForMachine(widget.machine.uuid);
        final matched = [
          for (final task in available)
            if (wanted.contains(task.uuid)) task,
        ];
        if (matched.isNotEmpty) {
          equipmentController.selectedTasks
            ..clear()
            ..addAll(matched);
          equipmentController.value = equipmentController.selectedTasks.toList();
        }
      }
      if (equipmentController.selectedTasks.isEmpty &&
          problemController.value == null &&
          draft.problemKind != null) {
        if (draft.problemKind == 'other') {
          problemController.value = TypicalProblem.other;
        } else if (draft.problemKind == 'uuid' && draft.problemUuid != null) {
          for (final tp in dp.typicalProblems) {
            if (tp.uuid == draft.problemUuid) {
              problemController.value = tp;
              break;
            }
          }
        }
      }
      if (priorityController.value == null &&
          draft.priorityValue != null &&
          draft.priorityValue!.isNotEmpty) {
        for (final p in Priorities.ALL) {
          if (p.value.toString() == draft.priorityValue) {
            priorityController.value = p;
            break;
          }
        }
      }
      if (equipmentController.selectedTasks.isEmpty &&
          problemController.value != null &&
          problemController.value != TypicalProblem.empty &&
          directionController.value == null &&
          draft.problemDirectionUuid != null &&
          draft.problemDirectionUuid!.isNotEmpty) {
        final cached = dp.problemDirectionByUuid(draft.problemDirectionUuid);
        if (cached != null) {
          directionController.value = cached;
        } else if (dp.problemDirections.value.isEmpty &&
            draft.problemDirectionName != null &&
            draft.problemDirectionName!.isNotEmpty) {
          directionController.value = ProblemDirectionOption(
            id: 0,
            uuid: draft.problemDirectionUuid!,
            name: draft.problemDirectionName!,
          );
        }
      }
    } finally {
      _isProcessingConflict = false;
    }
    final restoredScopes = [
      for (final task in equipmentController.selectedTasks)
        task.issuedTargetComponentUuid,
    ];
    if (componentController.value == null &&
        !hasComponentTargetedTask(restoredScopes) &&
        draft.componentUuid != null &&
        draft.componentUuid!.isNotEmpty) {
      EquipmentComponentItem? restoredComponent;
      final cached = dp.cachedEquipmentComponents(widget.machine.uuid);
      if (cached != null) {
        for (final item in activeEquipmentComponents(cached)) {
          if (item.uuid == draft.componentUuid) {
            restoredComponent = item;
            break;
          }
        }
      } else if (draft.componentName != null &&
          draft.componentName!.isNotEmpty) {
        restoredComponent = EquipmentComponentItem(
          uuid: draft.componentUuid!,
          kind: (draft.componentKind != null && draft.componentKind!.isNotEmpty)
              ? draft.componentKind!
              : 'node',
          name: draft.componentName!,
          isActive: true,
          path: draft.componentPath,
        );
      }
      if (restoredComponent != null) {
        componentController.value = restoredComponent;
      }
    }
    if ((usageController.value == null || usageController.value!.isEmpty) &&
        draft.usageUpdates.isNotEmpty) {
      final restoredUsage = <UsageUpdate>[];
      for (final raw in draft.usageUpdates) {
        final paramUuid = (raw['usage_parameter_uuid'] as String? ?? '').trim();
        final val = raw['usage_parameter_value'];
        if (paramUuid.isEmpty || val is! num) continue;
        restoredUsage.add(
          UsageUpdate(
            usageParameterUuid: paramUuid,
            usageParameterValue: val.toDouble(),
            equipmentUuid:
                (raw['equipment_uuid'] as String?) ?? widget.machine.uuid,
            createdAt: raw['created_at'] as String?,
          ),
        );
      }
      if (restoredUsage.isNotEmpty) {
        usageController.value = restoredUsage;
      }
    }
    if ((consumptionController.value == null ||
            consumptionController.value!.isEmpty) &&
        draft.consumptions.isNotEmpty) {
      final restoredConsumptions = <ConsumptionLine>[];
      for (final raw in draft.consumptions) {
        final spUuid = (raw['spare_part_uuid'] as String? ?? '').trim();
        final spName = (raw['spare_part_name'] as String? ?? '').trim();
        final qty = raw['quantity'];
        if (spUuid.isEmpty || qty is! num) continue;
        restoredConsumptions.add(
          ConsumptionLine(
            sparePartUuid: spUuid,
            sparePartName: spName,
            unitName: raw['unit_name'] as String?,
            quantity: qty.toDouble(),
            normQuantity: (raw['norm_quantity'] as num?)?.toDouble(),
          ),
        );
      }
      if (restoredConsumptions.isNotEmpty) {
        consumptionController.value = restoredConsumptions;
      }
    }
    if (descController.text.isEmpty && draft.comment.isNotEmpty) {
      descController.text = draft.comment;
    }
    for (var i = 0; i < controllers.length && i < draft.photos.length; i++) {
      if (controllers[i].value.isEmpty && draft.photos[i].isNotEmpty) {
        controllers[i].value = draft.photos[i];
      }
    }
    final lost = await InspectionCameraDraftStore.retrieveLostPhoto();
    await _clearCameraDraft();
    if (!mounted) return;
    if (lost.base64Data != null && lost.base64Data!.isNotEmpty) {
      final slot = draft.targetSlot.clamp(0, controllers.length - 1);
      controllers[slot].value = lost.base64Data!;
    } else if (lost.errorMessage != null) {
      _showStateSnack(message: lost.errorMessage!, ok: false);
    }
    setState(() {});
  }

  @override
  void dispose() {
    stateController.valueNotifier.removeListener(_onStateChanged);
    GlobalState.dataProvider.equipmentEvents.removeListener(_onEquipmentEvent);
    descController.removeListener(_clearValidationHighlights);
    priorityController.valueNotifier.removeListener(_clearValidationHighlights);
    problemController.valueNotifier.removeListener(_onProblemChanged);
    equipmentController.valueNotifier.removeListener(_onTaskChanged);
    stateController.dispose();
    descController.dispose();
    imageData1Controller.dispose();
    imageData2Controller.dispose();
    imageData3Controller.dispose();
    priorityController.dispose();
    problemController.dispose();
    componentController.dispose();
    directionController.dispose();
    equipmentController.dispose();
    usageController.dispose();
    consumptionController.dispose();
    super.dispose();
  }
}

/// Компактный паспорт оборудования: 64px превью слева, имя + подзаголовок
/// (модель / S/N) + chip состояния — справа. Полная разметка свёрнута в
/// `ExpansionTile «Подробнее»`. Тап по превью открывает lightbox.
/// Шапка карточки взятой задачи по удалённому оборудованию: название из
/// задачи и плашка, что здесь можно только завершить задачу. Без паспорта и
/// пилюли состояния — через неё создаётся ремонт.
class _RemovedEquipmentHeader extends StatelessWidget {
  final String name;

  const _RemovedEquipmentHeader({required this.name});

  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    return Card(
      margin: const EdgeInsets.fromLTRB(8, 12, 8, 0),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              name,
              style: tt.titleMedium?.copyWith(fontWeight: FontWeight.w700),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: AppConstants.spacingSM),
            const RemovedEquipmentBanner(),
          ],
        ),
      ),
    );
  }
}

class _HeroPassport extends StatelessWidget {
  final InventoryRecord machine;
  final AnyController<String> stateController;
  final bool showDetails;

  /// Оборудование в ремонте — пилюля состояния заперта.
  ///
  /// Функция, а не готовое значение: пилюля пересчитывает признак на каждое
  /// изменение списка ремонтов. Иначе она застывала бы в том виде, в каком
  /// экран построился, — а ремонт появляется, пока экран уже открыт.
  final bool Function() lockedByRepair;

  /// Что делать по нажатию на запертую пилюлю: объяснить причину.
  final VoidCallback onLockedTap;

  /// Состояние менять не даёт роль — см. [_StateChip.noAccess].
  final bool noAccess;
  final VoidCallback onNoAccessTap;

  const _HeroPassport({
    required this.machine,
    required this.stateController,
    required this.showDetails,
    required this.lockedByRepair,
    required this.onLockedTap,
    required this.noAccess,
    required this.onNoAccessTap,
  });

  String? _subtitle() {
    final parts = <String>[];
    if (machine.typeModel != null && machine.typeModel!.isNotEmpty) {
      parts.add(machine.typeModel!);
    }
    if (machine.serialNumber != null && machine.serialNumber!.isNotEmpty) {
      parts.add('S/N ${machine.serialNumber}');
    }
    return parts.isEmpty ? null : parts.join(' · ');
  }

  void _showLightbox(BuildContext context) {
    if (machine.imageData.isEmpty) return;
    showDialog(
      context: context,
      barrierColor: Colors.black87,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.all(16),
        child: Stack(
          children: [
            Center(
              child: InteractiveViewer(
                child: Image.network(
                  machine.imageData,
                  fit: BoxFit.contain,
                  errorBuilder: (_, __, ___) => const Icon(
                    Icons.broken_image_outlined,
                    color: Colors.white54,
                    size: 64,
                  ),
                ),
              ),
            ),
            Positioned(
              top: 0,
              right: 0,
              child: Material(
                color: Colors.black.withValues(alpha: 0.55),
                shape: const CircleBorder(),
                child: IconButton(
                  color: Colors.white,
                  icon: const Icon(Icons.close_rounded),
                  onPressed: () => Navigator.of(ctx).pop(),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final subtitle = _subtitle();

    return Card(
      clipBehavior: Clip.antiAlias,
      margin: const EdgeInsets.fromLTRB(8, 12, 8, 0),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _Thumb(
                  imageData: machine.imageData,
                  onTap: () => _showLightbox(context),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        machine.name,
                        style: tt.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w700),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (subtitle != null) ...[
                        const SizedBox(height: 2),
                        Text(
                          subtitle,
                          style: tt.bodySmall
                              ?.copyWith(color: cs.onSurfaceVariant),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                      const SizedBox(height: 8),
                      // Перестраиваем пилюлю на любое изменение списка
                      // ремонтов: создание, отправку черновика, закрытие.
                      // Так замок и подпись «В ремонте» появляются сразу
                      // после создания ремонта, не дожидаясь ни возврата на
                      // экран, ни синхронизации инвентаря.
                      ValueListenableBuilder<int>(
                        valueListenable:
                            GlobalState.dataProvider.activeRepairsCount,
                        builder: (context, _, __) => _StateChip(
                          controller: stateController,
                          initialValue: machine.state,
                          locked: lockedByRepair(),
                          onLockedTap: onLockedTap,
                          noAccess: noAccess,
                          onNoAccessTap: onNoAccessTap,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (showDetails)
            Theme(
              data:
                  Theme.of(context).copyWith(dividerColor: Colors.transparent),
              child: ExpansionTile(
                shape: const Border(),
                collapsedShape: const Border(),
                tilePadding: const EdgeInsets.symmetric(horizontal: 12),
                title: Text(
                  'Подробнее об оборудовании',
                  style: tt.labelLarge?.copyWith(
                    color: cs.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                trailing: Icon(Icons.expand_more_rounded, color: cs.primary),
                childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                children: [
                  Align(
                    alignment: Alignment.centerLeft,
                    child: MarkdownBody(data: machine.descriptionText),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _Thumb extends StatelessWidget {
  final String imageData;
  final VoidCallback onTap;
  const _Thumb({required this.imageData, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final hasImage = imageData.isNotEmpty;
    return Material(
      color: cs.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(AppConstants.radiusSM),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: hasImage ? onTap : null,
        child: SizedBox(
          width: 64,
          height: 64,
          child: hasImage
              ? Image.network(
                  imageData,
                  fit: BoxFit.cover,
                  errorBuilder: (_, __, ___) => Icon(
                    Icons.broken_image_outlined,
                    color: cs.onSurfaceVariant,
                  ),
                )
              : Icon(
                  Icons.precision_manufacturing_outlined,
                  color: cs.onSurfaceVariant,
                ),
        ),
      ),
    );
  }
}

/// Chip с текущим состоянием оборудования. Тап открывает bottom-sheet со
/// списком состояний из `GlobalState.dataProvider.equipmentState`. Если
/// состояний нет — chip не рендерится.
class _StateChip extends StatefulWidget {
  final AnyController<String> controller;
  final String? initialValue;

  /// Состояние менять нельзя — оборудование занято ремонтом.
  ///
  /// Так же ведёт себя админка: пока ремонт не закрыт, состояние принадлежит
  /// ему. Раньше список состояний открывался, «В ремонте» было подписано
  /// «Откроется форма создания ремонта», и нажатие ничего не давало — форма
  /// не открывалась, потому что ремонт уже есть.
  final bool locked;

  /// Нажатие на запертую пилюлю — объяснить причину, а не промолчать.
  final VoidCallback? onLockedTap;

  /// Менять состояние не даёт роль доступа. В отличие от [locked], пилюля
  /// показывает настоящее состояние и не краснеет: оборудование не занято,
  /// просто выбирать здесь этому обходчику нельзя. Ремонт важнее — при
  /// [locked] этот признак не учитывается.
  final bool noAccess;
  final VoidCallback? onNoAccessTap;

  const _StateChip({
    required this.controller,
    this.initialValue,
    this.locked = false,
    this.onLockedTap,
    this.noAccess = false,
    this.onNoAccessTap,
  });

  @override
  State<_StateChip> createState() => _StateChipState();
}

class _StateChipState extends State<_StateChip> with ControllerListenerMixin {
  @override
  Listenable get controllerListenable => widget.controller.valueNotifier;

  /// Что показывать — берём из контроллера, своей копии значения у пилюли нет.
  ///
  /// Экран откатывает смену состояния сразу несколькими путями: оборудование
  /// в ремонте, черновик ремонта в очереди, отказ сервера, нет связи. Откат
  /// возвращает в контроллер прежнее значение, и собственная копия внутри
  /// пилюли осталась бы с выбранным — обходчик видел бы состояние, которого
  /// на самом деле нет.
  String? get _value {
    final value = widget.controller.value;
    return (value == null || value.isEmpty) ? null : value;
  }

  @override
  void initState() {
    super.initState();
    // Контроллер уже инициализируется родителем (в том числе значением
    // `in_repair` при наличии офлайн-черновика ремонта). Перезаписывать его
    // из `initialValue` во время первого build нельзя — это синхронно вызовет
    // слушатель `_onStateChanged` и `showDialog` посреди сборки дерева.
    final iv = widget.initialValue;
    if (widget.controller.value == null && iv != null && iv.isNotEmpty) {
      widget.controller.value = iv;
    }
  }

  String? _label(String? id) {
    if (id == null) return null;
    final states = GlobalState.dataProvider.equipmentState?.states;
    return states?[id];
  }

  Future<void> _pick() async {
    final eq = GlobalState.dataProvider.equipmentState;
    if (eq == null || eq.states.isEmpty) return;
    final cs = Theme.of(context).colorScheme;
    final selected = await showModalBottomSheet<String?>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      constraints: appBottomSheetConstraints(context),
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: Text(
                'СОСТОЯНИЕ ОБОРУДОВАНИЯ',
                style: Theme.of(ctx).textTheme.labelSmall?.copyWith(
                      color: cs.onSurfaceVariant,
                      letterSpacing: 0.6,
                      fontWeight: FontWeight.w600,
                    ),
              ),
            ),
            ListTile(
              leading: Icon(Icons.remove_circle_outline_rounded,
                  color: cs.onSurfaceVariant),
              title: const Text('Без состояния'),
              onTap: () => Navigator.of(ctx).pop(''),
            ),
            Divider(height: 1, color: cs.outlineVariant),
            for (final entry in eq.states.entries)
              // «В ремонте» — не обычный пункт списка: состояние ставит
              // сервер при создании ремонта, а приложение вместо смены
              // открывает форму. Поэтому строка выделена и подписана, чтобы
              // обходчик не удивился уходу на другой экран.
              if (entry.key == _inRepairState)
                Container(
                  color: cs.primaryContainer.withValues(alpha: 0.45),
                  child: ListTile(
                    leading: Icon(Icons.handyman_rounded, color: cs.primary),
                    title: Text(
                      entry.value,
                      style: Theme.of(ctx)
                          .textTheme
                          .bodyLarge
                          ?.copyWith(fontWeight: FontWeight.w600),
                    ),
                    subtitle: Text(
                      'Откроется форма создания ремонта',
                      style: Theme.of(ctx)
                          .textTheme
                          .bodySmall
                          ?.copyWith(color: cs.onSurfaceVariant),
                    ),
                    trailing: Icon(Icons.arrow_forward_rounded,
                        color: cs.onSurfaceVariant),
                    onTap: () => Navigator.of(ctx).pop(entry.key),
                  ),
                )
              else
                ListTile(
                  leading: Icon(Icons.circle, size: 12, color: cs.primary),
                  title: Text(entry.value),
                  trailing: _value == entry.key
                      ? Icon(Icons.check_rounded, color: cs.primary)
                      : null,
                  onTap: () => Navigator.of(ctx).pop(entry.key),
                ),
          ],
        ),
      ),
    );
    if (selected == null) return;
    // Своё значение не выставляем: пилюля перерисуется от контроллера. Если
    // экран откатит смену, она покажет прежнее состояние, а не выбранное.
    widget.controller.value = selected;
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final states = GlobalState.dataProvider.equipmentState?.states;
    if (states == null || states.isEmpty) return const SizedBox.shrink();
    final locked = widget.locked;
    final noAccess = !locked && widget.noAccess;
    final hasValue = _value != null;
    // У запертой пилюли подпись всегда «В ремонте», а не то, что лежит в
    // контроллере. Состояние оборудования ставит сервер при создании ремонта,
    // и до ближайшей синхронизации инвентаря в кэше остаётся прежнее: сразу
    // после создания ремонта обходчик видел замок рядом со старым
    // состоянием. Раз замок висит — ремонт есть, а значит и состояние на
    // сервере уже «В ремонте».
    final label = locked
        ? (_label(_inRepairState) ?? RepairStrings.equipmentInRepair)
        : _label(_value);

    // Запертая пилюля — красная, с замком вместо шеврона и без точки:
    // точка отмечает выбранное состояние, а выбирать здесь не из чего.
    final foreground = locked
        ? cs.error
        : hasValue
            ? cs.onPrimaryContainer
            : cs.onSurfaceVariant;

    return Material(
      color: locked
          ? cs.error.withValues(alpha: 0.12)
          : hasValue
              ? cs.primaryContainer
              : cs.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(20),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: locked
            ? widget.onLockedTap
            : noAccess
                ? widget.onNoAccessTap
                : _pick,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 6, 8, 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!locked) ...[
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: hasValue ? cs.primary : cs.onSurfaceVariant,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 6),
              ],
              Text(
                label ?? 'Состояние',
                style: tt.labelMedium?.copyWith(
                  color: foreground,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                locked || noAccess
                    ? Icons.lock_outline_rounded
                    : Icons.expand_more_rounded,
                size: locked || noAccess ? 15 : 18,
                color: foreground,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Sticky bottom CTA для отправки осмотра. Surface фон + тонкая верхняя
/// граница из outlineVariant, primary FilledButton 56px высоты с иконкой.
class _SubmitBar extends StatelessWidget {
  /// `null` — отправка уже идёт, кнопка неактивна.
  final VoidCallback? onSubmit;
  const _SubmitBar({required this.onSubmit});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return SafeArea(
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        decoration: BoxDecoration(
          color: cs.surface,
          border: Border(
            top: BorderSide(color: cs.outlineVariant, width: 0.5),
          ),
        ),
        child: SizedBox(
          height: 56,
          width: double.infinity,
          child: ElevatedButton.icon(
            onPressed: onSubmit,
            icon: const Icon(Icons.send_rounded, size: 20),
            label: const Text('Отправить'),
          ),
        ),
      ),
    );
  }
}

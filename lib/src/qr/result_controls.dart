import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' as scheduler;
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:qr_scan_industry/settings.dart';
import '../../global_state.dart';
import '../../src/model/priority.dart';
import '../../src/model/inventory_record.dart';
import '../../src/model/usage_unit.dart';
import '../../src/tasks/tasks.dart';
import '../../src/widgets/app_bottom_sheet.dart';
import '../../src/widgets/app_svg_icon.dart';
import '../../src/widgets/component_path_text.dart';
import '../../src/widgets/select_image_button.dart';
import '../../src/widgets/select_task_button.dart';
import '../../strings.dart';
import '../data/data_provider.dart';
import '../design/app_constants.dart';
import '../design/app_theme.dart';
import '../http/api.dart';
import '../model/component_target.dart';
import '../model/problem_direction_option.dart';
import '../model/spare_part_usage.dart';
import '../model/task.dart';
import '../model/typical_problem.dart';
import '../model/usage_update.dart';
import '../repairs/equipment_component_picker.dart';
import '../repairs/spare_part_picker_sheet.dart';
import '../utils/any_controller.dart';
import '../utils/photo_downscale.dart';
import '../utils/photo_validation.dart';
import '../utils/quantity_format.dart';
import '../widgets/no_access.dart';
import '../widgets/spare_part_consumption.dart';
import 'direction_picker_sheet.dart';
import 'inspection_component_scope.dart';

/// Задача, по которой сервер ждёт фактический расход ЗИП.
///
/// Условие ровно то же, что и на бэкенде: блок `spare_part_usage` приходит у
/// любой периодической задачи, а у заявки без задачи его нет — списывать не по
/// чему. Настроена задаче норма или нет, значения больше не имеет: сервер
/// принимает и внеплановый расход.
///
/// Ровно одна выбранная задача — обязательное условие, и это **решение
/// заказчика**, а не техническое ограничение: при двух и более выбранных
/// задачах указать и списать фактический расход нельзя вовсе. Так и должно
/// быть — не «пока не сделали».
///
/// Технически сервер принял бы расход по каждой задаче отдельным `PATCH`, так
/// что соблазн «починить» это есть. Не надо: раздел расхода при множественном
/// выборе не показывается намеренно, а о том, что списания не будет, обходчика
/// предупреждает [configuredConsumptionTasksOf] перед отправкой.
///
/// Живёт здесь, а не в модели: правило описывает поведение формы осмотра, и
/// нужно оно двоим — самой форме и сборке осмотра на экране результата.
Task? consumptionTaskOf(EquipmentDetailController controller) {
  final selected = controller.selectedTasks;
  if (selected.length != 1) return null;
  final task = selected.first;
  return task.sparePartUsage == null ? null : task;
}

/// Выбранные задачи, которым администратор настроил расход ЗИП.
///
/// Считается по **всем** выбранным, а не по единственной, — и в этом всё дело.
/// Предупреждение о незаполненном расходе раньше опиралось на
/// [consumptionTaskOf], то есть молчало при двух и более выбранных задачах:
/// настроенное ТО закрывалось без единой позиции и без единого вопроса, а
/// расхождение всплывало уже у администратора, в остатках склада.
///
/// Пустой список — предупреждать не о чем: по ненастроенной задаче пустой
/// расход обычное дело, и переспрашивать про каждый рядовой осмотр незачем.
List<Task> configuredConsumptionTasksOf(EquipmentDetailController controller) =>
    [
      for (final task in controller.selectedTasks)
        if (task.sparePartUsage?.isConfigured == true) task,
    ];

/// Максимальная длина комментария осмотра и описания заявки «Проблема»
/// (`PeriodicTaskCreateSchema` на бэкенде: `Field(None, max_length=500)`).
const int problemDescriptionLimit = 500;

/// Ограничивает ввод по `String.length` (UTF-16 code units), не разрывая
/// графемы и суррогатные пары. Стандартный `maxLength` в Flutter считает
/// графемы (`characters`), поэтому составные эмодзи могли бы пройти лимит 500
/// в UI и нарушить серверный `max_length=500` (Unicode code points) или
/// проверку `trimmedDesc.length <= 500` при отправке.
class Utf16LengthLimitingFormatter extends TextInputFormatter {
  final int maxCodeUnits;

  const Utf16LengthLimitingFormatter(this.maxCodeUnits);

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    if (newValue.text.length <= maxCodeUnits) return newValue;
    if (oldValue.text.length == maxCodeUnits &&
        newValue.text.length > oldValue.text.length) {
      return oldValue;
    }
    final buffer = StringBuffer();
    var units = 0;
    for (final grapheme in newValue.text.characters) {
      if (units + grapheme.length > maxCodeUnits) break;
      buffer.write(grapheme);
      units += grapheme.length;
    }
    final truncated = buffer.toString();
    final clampedOffset =
        newValue.selection.extentOffset.clamp(0, truncated.length);
    return TextEditingValue(
      text: truncated,
      selection: TextSelection.collapsed(offset: clampedOffset),
    );
  }
}

/// Связывает экран осмотра со встроенным редактором наработки ([_UsageList]):
/// при нажатии «Отправить» фиксирует несохранённый ввод или возвращает ошибку
/// валидации, чтобы ошибочное/неподтверждённое показание не пропало молча.
class UsageDraftCommitter {
  String? Function()? _commit;
  VoidCallback? _commitValidOnly;

  void attach(
    String? Function() handler, {
    VoidCallback? commitValidOnly,
  }) {
    _commit = handler;
    _commitValidOnly = commitValidOnly;
  }

  void detach(String? Function() handler) {
    if (_commit == handler) {
      _commit = null;
      _commitValidOnly = null;
    }
  }

  /// Принимает несохранённый ввод во всех полях наработки. Возвращает текст
  /// ошибки валидации или `null`, если все поля корректны.
  String? commitPending() => _commit?.call();

  /// Тихо переносит валидные набранные показания в `usageController` без
  /// показа ошибок валидации (например, перед уходом в системную камеру A1).
  void commitValidDrafts() => _commitValidOnly?.call();
}

class ResultControls extends StatefulWidget {
  final TextEditingController descController;
  final SelectImageButtonController imageData1Controller;
  final SelectImageButtonController imageData2Controller;
  final SelectImageButtonController imageData3Controller;
  final AnyController<Priority> priorityController;
  final AnyController<TypicalProblem> problemController;
  final EquipmentDetailController equipmentDetailController;
  final AnyController<List<UsageUpdate>> usageController;

  /// Фактический расход ЗИП по выбранной задаче. Живёт в состоянии экрана
  /// результата — оттуда же его забирает сборка осмотра.
  final AnyController<List<ConsumptionLine>> consumptionController;

  final InventoryRecord machine;
  final bool highlightDescError;
  final String? descErrorText;
  final bool highlightPriorityError;
  final UsageDraftCommitter? usageCommitter;

  /// Строка «Проблема». Нет у взятой задачи по удалённому оборудованию:
  /// проблема создала бы заявку на оборудование, которого больше нет.
  final bool allowProblem;

  /// Компонент осмотра (бэкенд `c5d685d`). `null` в значении — всё
  /// оборудование, у осмотра по задаче — цель задачи без уточнения. Без
  /// контроллера строки «Компонент» нет.
  final AnyController<EquipmentComponentItem>? componentController;

  /// Направление для задачи «Проблема» (бэкенд `04a8858`). `null` в значении —
  /// «Не выбрано» (без направления). Без контроллера строки «Направление» нет.
  final AnyController<ProblemDirectionOption>? directionController;

  /// Вызывается перед открытием системной камеры, чтобы экран сохранил
  /// черновик формы на случай пересоздания Android Activity.
  final Future<void> Function(int slotIndex)? onBeforeCameraPick;

  /// Вызывается после возврата из системной камеры (с результатом или отменой).
  final Future<void> Function()? onAfterCameraPick;

  /// Подменяемый источник байтов фото (для widget-тестов).
  final Future<Uint8List?> Function()? photoBytesPicker;

  const ResultControls({
    super.key,
    required this.descController,
    required this.imageData1Controller,
    required this.imageData2Controller,
    required this.imageData3Controller,
    required this.priorityController,
    required this.problemController,
    required this.machine,
    required this.equipmentDetailController,
    required this.usageController,
    required this.consumptionController,
    this.highlightDescError = false,
    this.descErrorText,
    this.highlightPriorityError = false,
    this.usageCommitter,
    this.allowProblem = true,
    this.componentController,
    this.directionController,
    this.onBeforeCameraPick,
    this.onAfterCameraPick,
    this.photoBytesPicker,
  });

  @override
  State<ResultControls> createState() => _ResultControlsState();
}

class _ResultControlsState extends State<ResultControls> {
  bool firstPaint = true;

  void _openTasksModal() {
    SelectTaskButton.showModal(
      context,
      widget.machine,
      widget.equipmentDetailController,
    );
  }

  void _onValueChanged() => setState(() {});

  /// Смена выбранной задачи обнуляет расход.
  ///
  /// Иначе позиции, набранные для одной задачи, уехали бы вместе с другой —
  /// и списались бы со склада не по тому поводу. Плана у новой задачи тоже
  /// другой, и «Норма N» в строках стала бы враньём.
  void _onTaskChanged() {
    final task = _consumptionTask;
    if (task?.uuid != _lastConsumptionTaskUuid) {
      _lastConsumptionTaskUuid = task?.uuid;
      // Сравниваем именно uuid, а не «есть задача / нет»: при переходе с одной
      // задачи с расходом на другую позиции тоже обязаны обнулиться.
      if (_consumptions.isNotEmpty) {
        widget.consumptionController.value = const [];
      }
    }
    _syncSelectedComponentWithAllowed();
    setState(() {});
  }

  void _onInventoryChanged() {
    _syncSelectedComponentWithAllowed();
    if (mounted) setState(() {});
  }

  void _onProblemDirectionsChanged() {
    final controller = widget.directionController;
    final current = controller?.value;
    if (controller != null && current != null) {
      final dp = GlobalState.dataProvider;
      final list = dp.problemDirections.value;
      if (list.isNotEmpty || dp.problemDirectionsSupported) {
        ProblemDirectionOption? fresh;
        for (final item in list) {
          if (item.uuid == current.uuid) {
            fresh = item;
            break;
          }
        }
        if (fresh == null) {
          controller.value = null;
        } else if (fresh.name != current.name ||
            fresh.description != current.description) {
          controller.value = fresh;
        }
      }
    }
    if (mounted) setState(() {});
  }

  /// Сигнатура выбранных задач, для которых уже проверяли предзаполнение
  /// компонента на доработке (чтобы не перетирать ручной сброс обходчика).
  String _lastComponentTasksSignature = '';

  void _syncSelectedComponentWithAllowed() {
    final componentController = widget.componentController;
    if (componentController == null) return;
    final selectedTasks = widget.equipmentDetailController.selectedTasks;
    final taskScopes = [
      for (final task in selectedTasks) task.issuedTargetComponentUuid,
    ];
    // Выбрана задача на конкретный компонент (блок или узел): поле выбора
    // компонента скрыто, осмотр идёт по компоненту из задачи. Сбрасываем ранее
    // выбранный вручную компонент, чтобы он не перекрыл цель задачи.
    if (hasComponentTargetedTask(taskScopes)) {
      _lastComponentTasksSignature = selectedTasks.map((t) => t.uuid).join('|');
      if (componentController.value != null) {
        componentController.value = null;
      }
      return;
    }
    final signature = selectedTasks.map((t) => t.uuid).join('|');
    final tasksChanged = signature != _lastComponentTasksSignature;
    final allowed = _allowedComponents;
    // Пока структура не загружена в кэш (`allowed == null`), сигнатуру задач
    // не фиксируем: когда `mainSync` допишет `equipment_components` и поднимет
    // `inventoryRevision`, предзаполнение активного уточнения доработки
    // отработает честно.
    if (tasksChanged && allowed != null) {
      _lastComponentTasksSignature = signature;
      // На доработке с сохранённым уточнением показываем реальный компонент
      // (если он всё ещё активен), а не ложную подпись «Цель задачи».
      if (selectedTasks.length == 1) {
        final task = selectedTasks.single;
        final currentUuid = task.targetComponentUuid;
        if (task.isReturnedForRework &&
            task.issuedTargetComponentUuid != null &&
            currentUuid != null &&
            currentUuid.isNotEmpty &&
            currentUuid != task.issuedTargetComponentUuid) {
          EquipmentComponentItem? refined;
          for (final item in allowed) {
            if (item.uuid == currentUuid) {
              refined = item;
              break;
            }
          }
          if (refined != null) {
            componentController.value = refined;
            return;
          }
        }
      }
    }

    // Выбранный компонент мог выйти за цель новых задач или отключиться после
    // фоновой синхронизации — сбрасываем, иначе сервер ответит отказом.
    final component = componentController.value;
    if (component != null) {
      final list = allowed ?? const <EquipmentComponentItem>[];
      EquipmentComponentItem? fresh;
      for (final item in list) {
        if (item.uuid == component.uuid) {
          fresh = item;
          break;
        }
      }
      if (fresh == null) {
        componentController.value = null;
      } else if (fresh.name != component.name ||
          fresh.pathLabel != component.pathLabel ||
          fresh.kind != component.kind) {
        componentController.value = fresh;
      }
    }
  }

  /// Задача, под которую собран текущий расход.
  String? _lastConsumptionTaskUuid;

  List<SelectImageButtonController> get _photoControllers => [
        widget.imageData1Controller,
        widget.imageData2Controller,
        widget.imageData3Controller,
      ];

  @override
  void initState() {
    super.initState();
    widget.problemController.valueNotifier.addListener(_onValueChanged);
    widget.priorityController.valueNotifier.addListener(_onValueChanged);
    widget.equipmentDetailController.valueNotifier.addListener(_onTaskChanged);
    widget.consumptionController.valueNotifier.addListener(_onValueChanged);
    widget.componentController?.valueNotifier.addListener(_onValueChanged);
    widget.directionController?.valueNotifier.addListener(_onValueChanged);
    for (final c in _photoControllers) {
      c.valueNotifier.addListener(_onValueChanged);
    }
    // Каталог ЗИП грузится на входе в экран и не мгновенно. Пока он не приехал,
    // `_unitOf` и остатки отдают пустоту: строки расхода стоят без единиц
    // измерения, а предупреждения о нехватке на складе не показываются вовсе.
    // Экран об этом не узнавал — `context.watch<DataProvider>()` ничего не
    // перерисовывает, провайдер не реактивный, — и так и оставался до
    // переоткрытия. Подписываемся на ревизию каталога.
    GlobalState.dataProvider.sparePartsRevision.addListener(_onValueChanged);
    // Структура оборудования тоже приезжает в `mainSync`: без подписки строка
    // «Компонент» не появится после первичного входа, а отключённый в фоне
    // узел не сбросится из контроллера.
    GlobalState.dataProvider.inventoryRevision.addListener(_onInventoryChanged);
    GlobalState.dataProvider.problemDirections
        .addListener(_onProblemDirectionsChanged);
    GlobalState.dataProvider.problemDirectionsSupport
        .addListener(_onValueChanged);
    _syncSelectedComponentWithAllowed();
  }

  @override
  void didUpdateWidget(covariant ResultControls oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.directionController != widget.directionController) {
      oldWidget.directionController?.valueNotifier
          .removeListener(_onValueChanged);
      widget.directionController?.valueNotifier.addListener(_onValueChanged);
    }
    if (oldWidget.componentController != widget.componentController) {
      oldWidget.componentController?.valueNotifier
          .removeListener(_onValueChanged);
      widget.componentController?.valueNotifier.addListener(_onValueChanged);
    }
    final oldPhotos = [
      oldWidget.imageData1Controller,
      oldWidget.imageData2Controller,
      oldWidget.imageData3Controller,
    ];
    final newPhotos = _photoControllers;
    for (var i = 0; i < oldPhotos.length; i++) {
      if (oldPhotos[i] != newPhotos[i]) {
        oldPhotos[i].valueNotifier.removeListener(_onValueChanged);
        newPhotos[i].valueNotifier.addListener(_onValueChanged);
      }
    }
  }

  @override
  void dispose() {
    widget.problemController.valueNotifier.removeListener(_onValueChanged);
    widget.priorityController.valueNotifier.removeListener(_onValueChanged);
    widget.equipmentDetailController.valueNotifier
        .removeListener(_onTaskChanged);
    widget.consumptionController.valueNotifier.removeListener(_onValueChanged);
    widget.componentController?.valueNotifier.removeListener(_onValueChanged);
    widget.directionController?.valueNotifier.removeListener(_onValueChanged);
    for (final c in _photoControllers) {
      c.valueNotifier.removeListener(_onValueChanged);
    }
    GlobalState.dataProvider.sparePartsRevision.removeListener(_onValueChanged);
    GlobalState.dataProvider.inventoryRevision
        .removeListener(_onInventoryChanged);
    GlobalState.dataProvider.problemDirections
        .removeListener(_onProblemDirectionsChanged);
    GlobalState.dataProvider.problemDirectionsSupport
        .removeListener(_onValueChanged);
    super.dispose();
  }

  // ── Компонент осмотра ──────────────────────────────────────────────

  /// Компоненты, на которые можно уточнить осмотр с выбранными задачами
  /// ([allowedInspectionComponents]). `null` — структуры этой карточки в
  /// кэше нет (не синхронизировалась или сервер до `c5d685d`): строки нет.
  List<EquipmentComponentItem>? get _allowedComponents {
    final cached =
        GlobalState.dataProvider.cachedEquipmentComponents(widget.machine.uuid);
    if (cached == null) return null;
    return allowedInspectionComponents(
      active: activeEquipmentComponents(cached),
      taskScopes: [
        for (final task in widget.equipmentDetailController.selectedTasks)
          task.issuedTargetComponentUuid,
      ],
    );
  }

  Future<void> _pickComponent(List<EquipmentComponentItem> allowed) async {
    final controller = widget.componentController;
    if (controller == null) return;
    final loadState = ValueNotifier(
      EquipmentComponentsLoadState.ready(allowed, found: true),
    );
    final isRefreshing = ValueNotifier<bool>(false);
    final selectedUuid = ValueNotifier<String?>(controller.value?.uuid);
    var closed = false;
    var disposed = false;
    void syncSelectedUuid() {
      if (!closed && !disposed) selectedUuid.value = controller.value?.uuid;
    }

    controller.valueNotifier.addListener(syncSelectedUuid);
    final taskScopes = [
      for (final task in widget.equipmentDetailController.selectedTasks)
        task.issuedTargetComponentUuid,
    ];
    Future<void> refreshInBackground({bool force = false}) async {
      if (force) API.retryConnectionNow();
      if (API.isServerKnownUnreachable) return;
      final provider = GlobalState.dataProvider;
      final generation = provider.cacheGeneration;
      final structureSeq = provider.beginEquipmentStructureWindow();
      if (!closed && !disposed) isRefreshing.value = true;
      try {
        final result = await API().getEquipmentComponents(widget.machine.uuid);
        if (result.found && result.rawJson != null) {
          await provider.cacheEquipmentComponentsRaw(
            widget.machine.uuid,
            result.rawJson!,
            generation: generation,
            requestSeq: structureSeq,
          );
          if (!closed && !disposed) {
            final freshCached =
                provider.cachedEquipmentComponents(widget.machine.uuid);
            final freshList = freshCached ?? result.components;
            final nextAllowed = allowedInspectionComponents(
              active: activeEquipmentComponents(freshList),
              taskScopes: taskScopes,
            );
            loadState.value = EquipmentComponentsLoadState.ready(
              nextAllowed,
              found: true,
            );
          }
        }
      } catch (_) {
        // Фоновое обновление при открытии шторки: при оффлайне или сбое
        // оставляем уже показанный кэш.
      } finally {
        provider.endEquipmentStructureWindow(structureSeq);
        if (!closed && !disposed) isRefreshing.value = false;
      }
    }

    final hasTasks = widget.equipmentDetailController.selectedTasks.isNotEmpty;
    void disposeNotifiers() {
      if (disposed) return;
      closed = true;
      disposed = true;
      controller.valueNotifier.removeListener(syncSelectedUuid);
      loadState.dispose();
      isRefreshing.dispose();
      selectedUuid.dispose();
    }

    final choice = await showEquipmentComponentPicker(
      context,
      loadState: loadState,
      isRefreshing: isRefreshing,
      selectedUuidListenable: selectedUuid,
      onOpenRefresh: () => unawaited(refreshInBackground()),
      onRetry: () => unawaited(refreshInBackground(force: true)),
      resetOptionLabel:
          hasTasks ? InspectionComponentStrings.taskTarget : null,
      // Не освобождаем `loadState`/`isRefreshing` сразу после `await`:
      // шторка `showModalBottomSheet` ещё ~200 мс проигрывает анимацию
      // закрытия, и перестройка (например, скрытие клавиатуры) упала бы
      // на disposed-нотификаторе с последующим `_dependents.isEmpty`.
      onDisposed: disposeNotifiers,
    );
    closed = true;
    if (choice == null || !mounted) return;
    controller.value = choice.component;
  }

  // ── Фактический расход ЗИП ────────────────────────────────────────────

  Task? get _consumptionTask =>
      consumptionTaskOf(widget.equipmentDetailController);

  List<ConsumptionLine> get _consumptions =>
      widget.consumptionController.value ?? const [];

  /// Единица измерения из локального справочника ЗИП: в плане сервер её не
  /// присылает (`SparePartSchemaShort` — только uuid и название).
  static String? _unitOf(String sparePartUuid) {
    final part = GlobalState.dataProvider.sparePartByUuid(sparePartUuid);
    final unit = part?.unitLabel ?? '';
    return unit.isEmpty ? null : unit;
  }

  /// Плановое количество позиции — чтобы строка, добавленная руками,
  /// показывала «Норма N» и отклонение, если такая позиция в плане есть.
  double? _plannedQuantityOf(String sparePartUuid) {
    for (final item in _consumptionTask?.sparePartUsage?.planned ??
        const <SparePartUsageItem>[]) {
      if (item.sparePartUuid == sparePartUuid) return item.quantity;
    }
    return null;
  }

  /// Позиции плана, которых в расходе ещё нет.
  List<ConsumptionLine> get _missingPlanItems {
    final existing = _consumptions.map((item) => item.sparePartUuid).toSet();
    return [
      for (final item in _consumptionTask?.sparePartUsage?.planned ??
          const <SparePartUsageItem>[])
        if (!existing.contains(item.sparePartUuid))
          ConsumptionLine(
            sparePartUuid: item.sparePartUuid,
            sparePartName: item.sparePartName,
            unitName: _unitOf(item.sparePartUuid),
            quantity: item.quantity,
            normQuantity: item.quantity,
          ),
    ];
  }

  void _fillFromPlan() {
    final added = _missingPlanItems;
    if (added.isEmpty) return;
    widget.consumptionController.value = [..._consumptions, ...added];
  }

  Future<void> _addConsumptionPosition() async {
    final picked = await showSparePartPicker(
      context,
      alreadyAddedUuids:
          _consumptions.map((item) => item.sparePartUuid).toSet(),
    );
    if (picked == null || !mounted) return;
    widget.consumptionController.value = [
      ..._consumptions,
      ConsumptionLine(
        sparePartUuid: picked.uuid,
        sparePartName: picked.name,
        unitName: picked.unitLabel.isEmpty ? null : picked.unitLabel,
        quantity: 1,
        normQuantity: _plannedQuantityOf(picked.uuid),
      ),
    ];
  }

  void _changeConsumptionQuantity(int index, double delta) {
    final next = _consumptions[index].quantity + delta;
    // Граница — «больше нуля», а не «не меньше единицы». Прежняя проверка
    // блокировала «−» у любой дробной позиции: у 0,5 следующим значением было
    // бы 0,4, и кнопка молча переставала работать без всякого объяснения.
    if (next <= 0) return;
    _setConsumptionQuantity(index, next);
  }

  /// Ноль и отрицательные не принимаем: позиция с нулём всё равно не списалась
  /// бы на сервере, а в списке выглядела бы заполненной.
  void _setConsumptionQuantity(int index, double value) {
    value = roundConsumptionQuantity(value);
    if (value <= 0) return;
    final item = _consumptions[index];
    if (item.quantity == value) return;
    final next = [..._consumptions];
    next[index] = ConsumptionLine(
      sparePartUuid: item.sparePartUuid,
      sparePartName: item.sparePartName,
      unitName: item.unitName,
      quantity: value,
      normQuantity: item.normQuantity,
    );
    widget.consumptionController.value = next;
  }

  void _removeConsumptionPosition(int index) {
    widget.consumptionController.value = [..._consumptions]..removeAt(index);
  }

  /// Параметры наработки, которые обходчик может внести, — **все** параметры
  /// оборудования.
  ///
  /// Решение продукта: показания снимает тот, кто подошёл к оборудованию, а
  /// не только направление, на которое настроено ТО. Сервер для ввода
  /// показания проверяет право, а не направление
  /// (`update_usage_parameter`: направление нужно только для настроек ТО).
  /// Раньше отбор шёл по имени направления (`maintenanceRole.name ==
  /// effectiveRole`) — переименование направления прятало параметры, а у
  /// обходчика без направления их не было совсем. Нет права — раздел
  /// заперт целиком (`SectionAccess.usage`).
  List<UsageParameter> get _matchingUsage => widget.machine.usageParameters;

  bool get _hasMachineTasks {
    return GlobalState.dataProvider
        .getTasksForMachine(widget.machine.uuid)
        .isNotEmpty;
  }

  Future<void> _pickProblem() async {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final problems = [
      TypicalProblem.empty,
      ...GlobalState.dataProvider
          .getTypicalProblemsForMachine(widget.machine.uuid),
      TypicalProblem.other,
    ];
    final selected = await showModalBottomSheet<TypicalProblem>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: appBottomSheetConstraints(context),
      builder: (ctx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'ВЫБЕРИТЕ ПРОБЛЕМУ',
                  style: tt.labelSmall?.copyWith(
                    color: cs.onSurfaceVariant,
                    letterSpacing: 0.6,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 8),
                Flexible(
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: problems.length,
                    separatorBuilder: (_, __) =>
                        Divider(height: 1, color: cs.outlineVariant),
                    itemBuilder: (_, i) {
                      final p = problems[i];
                      final isCurrent = widget.problemController.value == p ||
                          (widget.problemController.value == null &&
                              p == TypicalProblem.empty);
                      final isOther = p == TypicalProblem.other;
                      final isEmpty = p == TypicalProblem.empty;
                      return ListTile(
                        leading: Icon(
                          isEmpty
                              ? Icons.remove_circle_outline_rounded
                              : isOther
                                  ? Icons.add_circle_outline_rounded
                                  : Icons.warning_amber_rounded,
                          color: isOther
                              ? cs.error
                              : isEmpty
                                  ? cs.onSurfaceVariant
                                  : cs.primary,
                        ),
                        title: Text(p.title),
                        trailing: isCurrent
                            ? Icon(Icons.check_rounded, color: cs.primary)
                            : null,
                        onTap: () => Navigator.of(ctx).pop(p),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
    if (selected == null) return;
    widget.problemController.value =
        selected == TypicalProblem.empty ? null : selected;
  }

  Future<void> _pickPriority() async {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final current = widget.priorityController.value;
    final selected = await showModalBottomSheet<Priority>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: appBottomSheetConstraints(context),
      builder: (ctx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'ВЫБЕРИТЕ ПРИОРИТЕТ',
                  style: tt.labelSmall?.copyWith(
                    color: cs.onSurfaceVariant,
                    letterSpacing: 0.6,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 8),
                for (final p in Priorities.ALL)
                  ListTile(
                    leading: Container(
                      width: 12,
                      height: 12,
                      decoration: BoxDecoration(
                        color: p.color,
                        shape: BoxShape.circle,
                      ),
                    ),
                    title: Text(p.name as String),
                    trailing: current == p
                        ? Icon(Icons.check_rounded, color: cs.primary)
                        : null,
                    onTap: () => Navigator.of(ctx).pop(p),
                  ),
              ],
            ),
          ),
        );
      },
    );
    if (selected != null) widget.priorityController.value = selected;
  }

  Future<void> _pickDirection() async {
    final controller = widget.directionController;
    if (controller == null) return;
    final dp = GlobalState.dataProvider;
    final selected = await showProblemDirectionPicker(
      context,
      current: controller.value,
      optionsListenable: dp.problemDirections,
      onRefresh: API.jwtToken != null ? dp.syncProblemDirections : null,
    );
    if (selected == null || !mounted) return;
    controller.value = selected.isCleared ? null : selected.option;
  }

  @override
  Widget build(BuildContext context) {
    // Сохраняем поведение «при наличии задач — сразу показать модалку выбора».
    //
    // Флаг гасим **здесь, в build**, а не внутри колбэка. Раньше проверка шла
    // в build, а сброс — после кадра, и между ними экран успевал
    // перестроиться: на нём висят слушатели пяти контроллеров, а сразу после
    // первого кадра `qr_result_screen` делает `setState`. Каждый такой проход
    // ставил ещё один пост-кадровый колбэк, и окно выбора задач открывалось
    // столько раз, сколько было перестроений.
    if (Settings.qrResultShowTasksFirst && firstPaint && _hasMachineTasks) {
      firstPaint = false;
      scheduler.SchedulerBinding.instance.addPostFrameCallback((_) {
        // Между планированием и кадром экран могли закрыть — например
        // кнопкой «назад» сразу после скана.
        if (!mounted) return;
        _openTasksModal();
      });
    }

    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final usage = _matchingUsage;
    // Локальная переменная, а не геттер в разметке: без неё анализатор не
    // сузит тип и `sparePartUsage!` пришлось бы писать с лишними проверками.
    final consumptionTask = _consumptionTask;
    final selectedTasks = widget.equipmentDetailController.selectedTasks;
    final problem = widget.problemController.value;
    final priority = widget.priorityController.value;
    final hasProblem = problem != null && problem != TypicalProblem.empty;
    final showPriority = problem == TypicalProblem.other;
    final directionController = widget.directionController;
    final problemDirections = GlobalState.dataProvider.problemDirections.value;
    final showDirection = widget.allowProblem &&
        hasProblem &&
        selectedTasks.isEmpty &&
        directionController != null &&
        GlobalState.dataProvider.problemDirectionsSupported;
    final selectedDirection = directionController?.value;
    final hasDirections = problemDirections.isNotEmpty;
    final allowMultiSelect = widget.equipmentDetailController.allowMultiSelect;
    final fieldsLocked = allowMultiSelect && selectedTasks.length >= 2;
    // Что запрещено ролью — показывается с замком (`SectionAccess`).
    final access = GlobalState.dataProvider.sectionAccess;
    // Компонент осмотра — только при структуре в кэше, не у удалённого
    // оборудования и только когда есть куда уточнять (или нужно сбросить
    // прежнее уточнение на доработке).
    final componentController = widget.componentController;
    final allowedComponents =
        componentController == null || !widget.allowProblem
            ? null
            : _allowedComponents;
    final taskScopes = [
      for (final task in selectedTasks) task.issuedTargetComponentUuid,
    ];
    final hasRefinedRework = selectedTasks.any(
      (task) =>
          task.isReturnedForRework &&
          task.issuedTargetComponentUuid != null &&
          task.targetComponentUuid != task.issuedTargetComponentUuid,
    );
    final showComponentPicker = allowedComponents != null &&
        canRefineInspectionComponent(
          allowed: allowedComponents,
          taskScopes: taskScopes,
          hasRefinedRework: hasRefinedRework,
        );
    final component = componentController?.value;

    String taskValue;
    Color? taskAccent;
    if (!_hasMachineTasks) {
      taskValue = 'Нет активных';
    } else if (selectedTasks.isEmpty) {
      taskValue = 'Выбрать';
    } else {
      taskValue = '${selectedTasks.length} выбрано';
      taskAccent = cs.primary;
    }

    String problemValue;
    Color? problemAccent;
    if (problem == null) {
      problemValue = 'Не выбрана';
    } else if (problem == TypicalProblem.other) {
      problemValue = 'Другое';
      problemAccent = cs.error;
    } else {
      problemValue = problem.title;
      problemAccent = cs.primary;
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // ── Что сделано ──────────────────────────────────────
          const SizedBox(height: AppConstants.spacingMD),
          _SectionLabel('Что сделано во время обхода'),
          _ActionCard(
            children: [
              _ActionRow(
                icon: Icons.checklist_rounded,
                title: 'Задачи',
                titleWidth: _actionTitleColumnWidth,
                value: taskValue,
                valueColor: taskAccent,
                enabled: _hasMachineTasks,
                onTap: _hasMachineTasks ? _openTasksModal : null,
                lockedWhat: access.tasks ? null : AccessStrings.tasks,
              ),
              // Проблема без задачи — это прямой осмотр, право на него
              // отдельное от выполнения задач.
              if (widget.allowProblem)
                _ActionRow(
                  icon: Icons.warning_amber_rounded,
                  title: 'Проблема',
                  titleWidth: _actionTitleColumnWidth,
                  value: problemValue,
                  valueColor: problemAccent,
                  onTap: _pickProblem,
                  lockedWhat:
                      access.inspection ? null : AccessStrings.inspection,
                ),
              if (widget.allowProblem && showPriority)
                _ActionRow(
                  icon: Icons.flag_outlined,
                  title: 'Приоритет',
                  titleWidth: _actionTitleColumnWidth,
                  value:
                      priority == null ? 'Не выбран' : priority.name as String,
                  valueColor: priority?.color,
                  error: widget.highlightPriorityError
                      ? 'Укажите приоритет'
                      : null,
                  onTap: _pickPriority,
                ),
              if (showDirection)
                _ActionRow(
                  icon: Icons.explore_outlined,
                  title: ProblemDirectionStrings.title,
                  titleWidth: _actionTitleColumnWidth,
                  value: !hasDirections
                      ? ProblemDirectionStrings.noAvailable
                      : (selectedDirection?.name ??
                          ProblemDirectionStrings.notSelected),
                  valueColor: selectedDirection == null ? null : cs.primary,
                  onTap: _pickDirection,
                ),
              if (showComponentPicker)
                _ActionRow(
                  icon: Icons.account_tree_outlined,
                  title: InspectionComponentStrings.title,
                  titleWidth: _actionTitleColumnWidth,
                  value: component?.pathLabel ??
                      (selectedTasks.isEmpty
                          ? InspectionComponentStrings.wholeEquipment
                          : InspectionComponentStrings.taskTarget),
                  valueColor: component == null ? null : cs.primary,
                  onTap: () => _pickComponent(allowedComponents),
                ),
            ],
          ),

          // ── Доработка ────────────────────────────────────────
          // Выбрана задача, которую вернул проверяющий: причина и прежний
          // результат — над формой и только для чтения. Сама форма пустая:
          // обходчик сдаёт исправленное, а не правит старое.
          for (final task in selectedTasks)
            if (task.isReturnedForRework) ...[
              const SizedBox(height: AppConstants.spacingMD),
              _SectionLabel(ReworkStrings.sectionTitle),
              _ReworkCard(task: task),
            ],

          // ── Наработка ────────────────────────────────────────
          if (usage.isNotEmpty && !access.usage) ...[
            // Без права показание не вводится вовсе: сервер отклонил бы с
            // ним весь осмотр — и закрытие задачи, и списание ЗИП.
            const SizedBox(height: AppConstants.spacingMD),
            _SectionLabel('Наработка'),
            _ActionCard(
              children: [
                _ActionRow(
                  icon: Icons.speed_rounded,
                  title: 'Показания счётчиков',
                  lockedWhat: AccessStrings.usage,
                ),
              ],
            ),
          ] else if (usage.isNotEmpty) ...[
            const SizedBox(height: AppConstants.spacingMD),
            _SectionLabel(
              'Наработка',
              trailing: _CountChip(
                count: (widget.usageController.value?.length ?? 0),
                total: usage.length,
                label: 'из',
              ),
            ),
            _UsageList(
              machine: widget.machine,
              controller: widget.usageController,
              parameters: usage,
              committer: widget.usageCommitter,
            ),
          ],

          // ── Фото и комментарий недоступны при выборе 2+ задач ──
          // Исключение — проблема «Другое»: ей обязательно описание, поэтому
          // поле комментария показываем (в задачи оно всё равно не попадёт,
          // см. `taskComment = tasksLocked ? '' : trimmedDesc`), а фото
          // остаются заблокированными.
          if (fieldsLocked) ...[
            const SizedBox(height: AppConstants.spacingMD),
            _LockedFieldsHint(allowProblemDescription: showPriority),
            if (showPriority) ...[
              const SizedBox(height: AppConstants.spacingMD),
              const _SectionLabel('Описание проблемы'),
              TextFormField(
                minLines: 3,
                maxLines: 6,
                maxLength: problemDescriptionLimit,
                maxLengthEnforcement: MaxLengthEnforcement.enforced,
                inputFormatters: const [
                  Utf16LengthLimitingFormatter(problemDescriptionLimit),
                ],
                controller: widget.descController,
                decoration: InputDecoration(
                  hintText: 'Опишите обнаруженную проблему',
                  hintStyle: tt.bodyMedium?.copyWith(
                    color: cs.onSurfaceVariant.withValues(alpha: 0.7),
                  ),
                  alignLabelWithHint: true,
                  errorText: widget.highlightDescError
                      ? (widget.descErrorText ?? 'Укажите комментарий')
                      : null,
                ),
              ),
            ],
          ] else ...[
            // ── Комментарий ──────────────────────────────────────
            const SizedBox(height: AppConstants.spacingMD),
            _SectionLabel('Комментарий'),
            TextFormField(
              minLines: 3,
              maxLines: 6,
              maxLength: problemDescriptionLimit,
              maxLengthEnforcement: MaxLengthEnforcement.enforced,
              inputFormatters: const [
                Utf16LengthLimitingFormatter(problemDescriptionLimit),
              ],
              controller: widget.descController,
              decoration: InputDecoration(
                hintText: 'Опишите состояние, наблюдения или дефекты',
                hintStyle: tt.bodyMedium?.copyWith(
                  color: cs.onSurfaceVariant.withValues(alpha: 0.7),
                ),
                alignLabelWithHint: true,
                errorText: widget.highlightDescError
                    ? (widget.descErrorText ?? 'Укажите комментарий')
                    : null,
              ),
            ),

            // ── Фото ─────────────────────────────────────────────
            const SizedBox(height: AppConstants.spacingMD),
            _SectionLabel(
              'Фото',
              trailing: _CountChip(
                count:
                    _photoControllers.where((c) => c.value.isNotEmpty).length,
                total: _photoControllers.length,
                label: 'из',
              ),
            ),
            _PhotoStrip(
              controllers: _photoControllers,
              onBeforePick: widget.onBeforeCameraPick,
              onAfterPick: widget.onAfterCameraPick,
              photoBytesPicker: widget.photoBytesPicker,
            ),
          ],

          // ── Фактический расход ЗИП ───────────────────────────
          // Последним блоком формы: расход заполняют, когда работа уже
          // описана. Стоит **снаружи** пары «поля заблокированы / поля
          // доступны»: при двух и более выбранных задачах расход и так не
          // показывается — [consumptionTaskOf] требует ровно одну задачу,
          // потому что отправлять его серверу можно только по конкретной.
          if (consumptionTask != null && !access.spareParts) ...[
            // Без права на ЗИП каталог пуст — выбрать позицию не из чего.
            const SizedBox(height: AppConstants.spacingMD),
            _SectionLabel(RepairCardStrings.consumptionTitle),
            _ActionCard(
              children: [
                _ActionRow(
                  icon: Icons.inventory_2_outlined,
                  title: 'Израсходованные позиции',
                  lockedWhat: AccessStrings.consumption,
                ),
              ],
            ),
          ] else if (consumptionTask != null) ...[
            const SizedBox(height: AppConstants.spacingMD),
            SparePartConsumptionSection(
              lines: _consumptions,
              editable: true,
              hasNorm: consumptionTask.sparePartUsage!.hasPlan,
              canFillFromNorm: _missingPlanItems.isNotEmpty,
              writeOffNote: InspectionConsumptionStrings.writeOffNote,
              emptyNote: InspectionConsumptionStrings.emptyNote,
              onAdd: _addConsumptionPosition,
              onFillFromNorm: _fillFromPlan,
              onChangeQuantity: _changeConsumptionQuantity,
              onSetQuantity: _setConsumptionQuantity,
              onRemove: _removeConsumptionPosition,
            ),
          ],
          const SizedBox(height: AppConstants.spacingMD),
        ],
      ),
    );
  }
}

// ════════════════════════════════════════════════════════════════════
// Section helpers
// ════════════════════════════════════════════════════════════════════

class _SectionLabel extends StatelessWidget {
  final String text;
  final Widget? trailing;
  const _SectionLabel(this.text, {this.trailing});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 0, 4, 6),
      child: Row(
        children: [
          Expanded(
            child: Text(
              text.toUpperCase(),
              style: tt.labelSmall?.copyWith(
                color: cs.onSurfaceVariant,
                letterSpacing: 0.6,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          if (trailing != null) trailing!,
        ],
      ),
    );
  }
}

/// Подсказка вместо полей фото/комментария, когда выбрано 2+ задач и у
/// компании включён множественный выбор задач при сканировании QR.
/// Возвращённая на доработку задача: кто и почему вернул, что было сдано, и
/// как поведёт себя расход при повторной сдаче.
class _ReworkCard extends StatelessWidget {
  final Task task;
  const _ReworkCard({required this.task});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final access = task.access;
    final reason = access?.returnComment ?? '';
    final returnedBy = access?.returnedBy ?? '';
    final comment = task.comment ?? '';
    final consumption = task.sparePartUsage?.actual ?? const [];
    final hasPrevious =
        comment.isNotEmpty || consumption.isNotEmpty || task.photos.isNotEmpty;

    Widget label(String text) => Padding(
          padding: const EdgeInsets.only(top: AppConstants.spacingSM),
          child: Text(
            text,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w600,
              height: 1.3,
              color: cs.onSurface,
            ),
          ),
        );

    return Material(
      color: cs.warning.withValues(alpha: 0.08),
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppConstants.radiusLG),
        side: BorderSide(
          color: cs.warning.withValues(alpha: 0.5),
          width: AppConstants.borderWidthThin,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(AppConstants.spacingMD),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              task.periodicTask?.title ?? 'Назначенная задача',
              style: tt.bodyLarge?.copyWith(fontWeight: FontWeight.w600),
            ),
            if (reason.isNotEmpty) ...[
              const SizedBox(height: AppConstants.spacingXS),
              Text(
                ReworkStrings.reason(reason),
                style: tt.bodyMedium?.copyWith(
                  color: cs.warning,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
            if (returnedBy.isNotEmpty) ...[
              const SizedBox(height: 2),
              Text(
                ReworkStrings.returnedBy(returnedBy),
                style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
              ),
            ],
            const SizedBox(height: AppConstants.spacingMD),
            Text(
              ReworkStrings.previousResult,
              style: tt.labelSmall?.copyWith(
                color: cs.onSurfaceVariant,
                letterSpacing: 0.6,
                fontWeight: FontWeight.w600,
              ),
            ),
            if (!hasPrevious)
              Padding(
                padding: const EdgeInsets.only(top: AppConstants.spacingXS),
                child: Text(
                  ReworkStrings.previousEmpty,
                  style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
                ),
              ),
            if (comment.isNotEmpty) ...[
              label(ReworkStrings.previousComment),
              const SizedBox(height: 2),
              Text(
                comment,
                style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
              ),
            ],
            if (consumption.isNotEmpty) ...[
              label(ReworkStrings.previousConsumption),
              const SizedBox(height: 2),
              for (final item in consumption)
                Text(
                  '${item.sparePartName} × '
                  '${formatConsumptionQuantity(item.quantity)}',
                  style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
                ),
            ],
            if (task.photos.isNotEmpty) ...[
              label(ReworkStrings.previousPhotos),
              const SizedBox(height: AppConstants.spacingXS),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final url in task.photos)
                    ClipRRect(
                      borderRadius:
                          BorderRadius.circular(AppConstants.radiusSM),
                      child: SizedBox(
                        width: 56,
                        height: 56,
                        child: Image.network(
                          url,
                          fit: BoxFit.cover,
                          // Без сети кадр не загрузится — на месте снимка
                          // значок, а не красный экран ошибки.
                          errorBuilder: (_, __, ___) => ColoredBox(
                            color: cs.surfaceContainerHigh,
                            child: Icon(Icons.image_outlined,
                                color: cs.onSurfaceVariant),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ],
            if (task.sparePartUsage != null) ...[
              const SizedBox(height: AppConstants.spacingMD),
              Text(
                ReworkStrings.consumptionHint,
                style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _LockedFieldsHint extends StatelessWidget {
  final bool allowProblemDescription;

  const _LockedFieldsHint({this.allowProblemDescription = false});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Material(
      color: cs.surfaceContainerLow,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppConstants.radiusLG),
        side: BorderSide(
          color: cs.outlineVariant,
          width: AppConstants.borderWidthThin,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(AppConstants.spacingMD),
        // Без значка, текст во всю ширину — как у всех плашек-подсказок.
        child: SizedBox(
          width: double.infinity,
          child: Text(
            allowProblemDescription
                ? 'Фото недоступны при выборе нескольких задач. Комментарий '
                    'ниже будет отправлен только в заявку по проблеме.'
                : 'Фото и комментарий недоступны при выборе нескольких задач. '
                    'Оставьте только одну задачу, чтобы их заполнить.',
            style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
          ),
        ),
      ),
    );
  }
}

class _CountChip extends StatelessWidget {
  final int count;
  final int total;
  final String label;
  const _CountChip(
      {required this.count, required this.total, required this.label});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final active = count > 0;
    return Text(
      '$count $label $total',
      style: tt.labelSmall?.copyWith(
        color: active ? cs.primary : cs.onSurfaceVariant,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.3,
      ),
    );
  }
}

class _ActionCard extends StatelessWidget {
  final List<Widget> children;
  const _ActionCard({required this.children});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      color: cs.surfaceContainerLow,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppConstants.radiusLG),
        side: BorderSide(
          color: cs.outlineVariant,
          width: AppConstants.borderWidthThin,
        ),
      ),
      child: Column(
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0)
              Divider(
                height: 1,
                thickness: 0.5,
                color: cs.outlineVariant,
                indent: 52,
              ),
            children[i],
          ],
        ],
      ),
    );
  }
}

/// Ширина левой колонки заголовков в карточке «Что сделано во время обхода»,
/// чтобы правые значения («Нет активных», «Не выбрана», «Всё оборудование»)
/// всегда начинались на одной вертикальной линии.
/// 112px вмещает кириллическое «Направление» в одну строку без переноса на 360px.
const double _actionTitleColumnWidth = 112;

class _ActionRow extends StatelessWidget {
  final IconData icon;
  final String title;
  final double? titleWidth;
  final String? value;
  final Color? valueColor;
  final VoidCallback? onTap;
  final bool enabled;
  final String? error;

  /// Заперто по роли — к чему нет доступа (`AccessStrings`). Строка серая, с
  /// замком вместо стрелки и подписью «Нет доступа», нажатие объясняет
  /// почему; [value] и [onTap] при этом не используются.
  final String? lockedWhat;

  const _ActionRow({
    required this.icon,
    required this.title,
    this.titleWidth,
    this.value,
    this.valueColor,
    this.onTap,
    this.enabled = true,
    this.error,
    this.lockedWhat,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final what = lockedWhat;
    final locked = what != null;
    final value = locked ? AccessStrings.locked : this.value;
    final valueColor = locked ? null : this.valueColor;
    final onTap = locked ? () => showNoAccessDialog(context, what) : this.onTap;
    // Запертая строка нажимается (объяснение), но выглядит неактивной.
    final disabled = locked || !enabled || onTap == null;
    final titleStyle = tt.bodyLarge?.copyWith(
      height: 1.25,
      leadingDistribution: TextLeadingDistribution.even,
      color: disabled ? cs.onSurface.withValues(alpha: 0.5) : cs.onSurface,
    );
    final valueStyle = tt.bodyMedium?.copyWith(
      height: 1.25,
      leadingDistribution: TextLeadingDistribution.even,
      color: valueColor ?? cs.onSurfaceVariant,
      fontWeight: valueColor != null ? FontWeight.w600 : FontWeight.w400,
    );
    return InkWell(
      onTap: locked || !disabled
          ? () {
              // Снимаем фокус с открытого поля ввода (наработка/комментарий),
              // чтобы после закрытия шторки Flutter не возвращал ему фокус и
              // не поднимал клавиатуру заново.
              FocusManager.instance.primaryFocus?.unfocus();
              onTap?.call();
            }
          : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppConstants.spacingMD,
          vertical: 12,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                SizedBox(
                  width: 20,
                  height: 20,
                  child: Center(
                    child: Icon(
                      icon,
                      size: 20,
                      color: disabled
                          ? cs.onSurfaceVariant.withValues(alpha: 0.5)
                          : cs.onSurfaceVariant,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                if (value != null && titleWidth != null) ...[
                  SizedBox(
                    width: MediaQuery.textScalerOf(context)
                        .scale(titleWidth!)
                        .clamp(titleWidth!, 144.0),
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: titleStyle,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: ComponentPathText(
                      value,
                      textAlign: TextAlign.start,
                      style: valueStyle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 4),
                ] else if (value != null) ...[
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: titleStyle,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Flexible(
                    child: ComponentPathText(
                      value,
                      textAlign: TextAlign.end,
                      style: valueStyle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 4),
                ] else
                  Expanded(
                    child: Text(title, style: titleStyle),
                  ),
                // Место под стрелку занято всегда, даже когда строка неактивна
                // и стрелки нет, чтобы правая колонка сохраняла одинаковую ширину.
                SizedBox(
                  width: 20,
                  height: 20,
                  child: Center(
                    child: locked
                        ? const NoAccessIcon()
                        : disabled
                            ? null
                            : Icon(
                                Icons.chevron_right_rounded,
                                size: 20,
                                color: cs.onSurfaceVariant,
                              ),
                  ),
                ),
              ],
            ),
            if (error != null) ...[
              const SizedBox(height: 4),
              Padding(
                padding: const EdgeInsets.only(left: 32),
                child: Text(
                  error!,
                  style: tt.bodySmall?.copyWith(color: cs.error),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

// ════════════════════════════════════════════════════════════════════
// Наработка — inline-список со встроенным редактором значения
// ════════════════════════════════════════════════════════════════════

class _UsageList extends StatefulWidget {
  final InventoryRecord machine;
  final AnyController<List<UsageUpdate>> controller;
  final List<UsageParameter> parameters;
  final UsageDraftCommitter? committer;

  const _UsageList({
    required this.machine,
    required this.controller,
    required this.parameters,
    this.committer,
  });

  @override
  State<_UsageList> createState() => _UsageListState();
}

class _UsageListState extends State<_UsageList> {
  final Map<String, TextEditingController> _edit = {};
  final Map<String, FocusNode> _focus = {};
  final Map<String, String?> _errors = {};
  String? _expanded;
  bool _updatingController = false;

  double? _draftValueFor(UsageParameter p) {
    final list = widget.controller.value;
    if (list == null) return null;
    for (final u in list) {
      if (u.usageParameterUuid == p.uuid) return u.usageParameterValue;
    }
    return null;
  }

  double? _queuedValueFor(UsageParameter p) =>
      GlobalState.dataProvider.queuedUsageBaseline(
        widget.machine.uuid,
        p.uuid,
        prohibitDecrease: p.prohibitDecrease,
      );

  double _effectiveBaselineFor(UsageParameter p) {
    final queued = _queuedValueFor(p);
    if (queued == null) return p.currentValue;
    if (p.prohibitDecrease) {
      return queued > p.currentValue ? queued : p.currentValue;
    }
    return queued;
  }

  void _onControllerChanged() {
    if (_updatingController) return;
    for (final p in widget.parameters) {
      if (_expanded == p.uuid) continue;
      final tc = _edit[p.uuid];
      if (tc == null) continue;
      final expected =
          formatQuantity(_draftValueFor(p) ?? _effectiveBaselineFor(p));
      if (tc.text != expected) {
        tc.text = expected;
      }
      _errors.remove(p.uuid);
    }
    if (mounted) setState(() {});
  }

  void _setControllerValue(List<UsageUpdate> list) {
    _updatingController = true;
    try {
      widget.controller.value = list;
    } finally {
      _updatingController = false;
    }
  }

  @override
  void initState() {
    super.initState();
    for (final p in widget.parameters) {
      final tc = TextEditingController();
      final draft = _draftValueFor(p);
      tc.text = formatQuantity(draft ?? _effectiveBaselineFor(p));
      _edit[p.uuid] = tc;
      _focus[p.uuid] = FocusNode();
    }
    widget.controller.valueNotifier.addListener(_onControllerChanged);
    widget.committer?.attach(_commitPending, commitValidOnly: _commitValidOnly);
  }

  @override
  void didUpdateWidget(covariant _UsageList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.valueNotifier.removeListener(_onControllerChanged);
      widget.controller.valueNotifier.addListener(_onControllerChanged);
    }
    if (oldWidget.committer != widget.committer) {
      oldWidget.committer?.detach(_commitPending);
      widget.committer
          ?.attach(_commitPending, commitValidOnly: _commitValidOnly);
    }
    for (final p in widget.parameters) {
      _edit.putIfAbsent(p.uuid, () {
        final draft = _draftValueFor(p);
        return TextEditingController(
          text: formatQuantity(draft ?? _effectiveBaselineFor(p)),
        );
      });
      _focus.putIfAbsent(p.uuid, FocusNode.new);
    }
  }

  @override
  void dispose() {
    widget.controller.valueNotifier.removeListener(_onControllerChanged);
    widget.committer?.detach(_commitPending);
    for (final c in _edit.values) {
      c.dispose();
    }
    for (final f in _focus.values) {
      f.dispose();
    }
    super.dispose();
  }

  /// Тихо фиксирует валидные введённые значения без показа ошибок (A1).
  void _commitValidOnly() {
    final list = List<UsageUpdate>.from(widget.controller.value ?? const []);
    var listChanged = false;
    for (final p in widget.parameters) {
      final tc = _edit[p.uuid];
      if (tc == null) continue;
      final draft = _draftValueFor(p);
      final baseline = _effectiveBaselineFor(p);
      final acceptedText = formatQuantity(draft ?? baseline);
      if (tc.text.trim() == acceptedText) continue;
      final err = p.validate(
        tc.text,
        allowCurrentValue: true,
        minValue: p.prohibitDecrease ? baseline : null,
      );
      if (err != null) continue;
      final v = parseQuantity(tc.text);
      if (v == null || v == draft) continue;
      list.removeWhere((u) => u.usageParameterUuid == p.uuid);
      if (v != baseline) {
        list.add(UsageUpdate(
          equipmentUuid: widget.machine.uuid,
          usageParameterUuid: p.uuid,
          usageParameterValue: v,
        ));
      }
      listChanged = true;
    }
    if (listChanged) {
      _setControllerValue(list);
    }
  }

  /// Проверяет и принимает несохранённый ввод наработки при нажатии «Отправить».
  String? _commitPending() {
    String? firstError;
    String? errorParamUuid;
    final list = List<UsageUpdate>.from(widget.controller.value ?? const []);
    var listChanged = false;
    var stateChanged = false;

    for (final p in widget.parameters) {
      final tc = _edit[p.uuid];
      if (tc == null) continue;
      final draft = _draftValueFor(p);
      final baseline = _effectiveBaselineFor(p);
      final acceptedText = formatQuantity(draft ?? baseline);
      final rawText = tc.text.trim();
      final isTouched =
          rawText != acceptedText || _errors[p.uuid] != null || _expanded == p.uuid;
      if (!isTouched) continue;

      final err = p.validate(
        tc.text,
        allowCurrentValue: true,
        minValue: p.prohibitDecrease ? baseline : null,
      );
      if (err != null) {
        if (_errors[p.uuid] != err) {
          _errors[p.uuid] = err;
          stateChanged = true;
        }
        firstError ??= err;
        errorParamUuid ??= p.uuid;
        continue;
      }

      if (_errors.remove(p.uuid) != null) {
        stateChanged = true;
      }
      final v = parseQuantity(tc.text)!;
      if (v != draft) {
        list.removeWhere((u) => u.usageParameterUuid == p.uuid);
        if (v != baseline) {
          list.add(UsageUpdate(
            equipmentUuid: widget.machine.uuid,
            usageParameterUuid: p.uuid,
            usageParameterValue: v,
          ));
        }
        listChanged = true;
      }
      if (_expanded == p.uuid && firstError == null) {
        _expanded = null;
        stateChanged = true;
      }
    }

    if (listChanged) {
      _setControllerValue(list);
    }
    if (errorParamUuid != null && _expanded != errorParamUuid) {
      _expanded = errorParamUuid;
      stateChanged = true;
    }
    if (stateChanged && mounted) {
      setState(() {});
    }
    return firstError;
  }

  void _toggle(UsageParameter p) {
    final expanding = _expanded != p.uuid;
    setState(() {
      _expanded = expanding ? p.uuid : null;
    });
    if (expanding) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _expanded == p.uuid) {
          _focus[p.uuid]?.requestFocus();
        }
      });
    } else {
      _focus[p.uuid]?.unfocus();
    }
  }

  void _save(UsageParameter p) {
    final tc = _edit[p.uuid]!;
    final baseline = _effectiveBaselineFor(p);
    final err = p.validate(
      tc.text,
      allowCurrentValue: true,
      minValue: p.prohibitDecrease ? baseline : null,
    );
    if (err != null) {
      setState(() => _errors[p.uuid] = err);
      return;
    }
    // Разделитель — и запятая, и точка: поле показывает значение с запятой,
    // а набрать его могут через точку.
    final v = parseQuantity(tc.text)!;
    final list = (widget.controller.value ?? [])
        .where((u) => u.usageParameterUuid != p.uuid)
        .toList();
    if (v != baseline) {
      list.add(UsageUpdate(
        equipmentUuid: widget.machine.uuid,
        usageParameterUuid: p.uuid,
        usageParameterValue: v,
      ));
    }
    _setControllerValue(list);
    setState(() {
      _errors.remove(p.uuid);
      _expanded = null;
    });
  }

  void _reset(UsageParameter p) {
    final tc = _edit[p.uuid]!;
    tc.text = formatQuantity(_effectiveBaselineFor(p));
    final list = (widget.controller.value ?? [])
        .where((u) => u.usageParameterUuid != p.uuid)
        .toList();
    _setControllerValue(list);
    setState(() {
      _errors.remove(p.uuid);
    });
  }

  @override
  Widget build(BuildContext context) {
    final units = GlobalState.dataProvider.usageUnits.toList();
    final rows = <Widget>[];
    for (final p in widget.parameters) {
      final unit = units.firstWhere(
        (u) => u.value == p.unitType,
        orElse: () => UsageUnit(
            value: p.unitType, displayName: p.unitType, shortName: ''),
      );
      rows.add(_UsageRow(
        param: p,
        unit: unit,
        edit: _edit[p.uuid]!,
        focusNode: _focus[p.uuid]!,
        draft: _draftValueFor(p),
        queuedValue: _queuedValueFor(p),
        expanded: _expanded == p.uuid,
        error: _errors[p.uuid],
        onTap: () => _toggle(p),
        onSave: () => _save(p),
        onReset: () => _reset(p),
      ));
    }
    return _ActionCard(children: rows);
  }
}

/// Пропускает в поле наработки только цифры и один десятичный разделитель:
/// до 13 целых цифр и до 2 знаков после разделителя (`Numeric(15, 2)` в БД).
class UsageInputFormatter extends TextInputFormatter {
  static const int _maxIntegerDigits = 13;
  static const int _maxDecimals = 2;
  static const String _digits = '0123456789';

  const UsageInputFormatter();

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final buffer = StringBuffer();
    var integerDigits = 0;
    var hasSeparator = false;
    var decimals = 0;
    for (final char in newValue.text.split('')) {
      if (_digits.contains(char)) {
        if (hasSeparator) {
          if (decimals >= _maxDecimals) continue;
          decimals++;
        } else {
          if (integerDigits >= _maxIntegerDigits) continue;
          integerDigits++;
        }
        buffer.write(char);
      } else if (char == ',' || char == '.') {
        if (hasSeparator) continue;
        hasSeparator = true;
        buffer.write(char);
      }
    }
    final text = buffer.toString();
    if (text == newValue.text) return newValue;
    return TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }
}

class _UsageRow extends StatelessWidget {
  final UsageParameter param;
  final UsageUnit unit;
  final TextEditingController edit;
  final FocusNode focusNode;
  final double? draft;
  final double? queuedValue;
  final bool expanded;
  final String? error;
  final VoidCallback onTap;
  final VoidCallback onSave;
  final VoidCallback onReset;

  const _UsageRow({
    required this.param,
    required this.unit,
    required this.edit,
    required this.focusNode,
    required this.draft,
    required this.queuedValue,
    required this.expanded,
    required this.error,
    required this.onTap,
    required this.onSave,
    required this.onReset,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final baseline = queuedValue != null &&
            (!param.prohibitDecrease || queuedValue! > param.currentValue)
        ? queuedValue!
        : param.currentValue;
    final current = formatQuantity(baseline);
    final isChanged = draft != null && draft != baseline;
    final short = unit.shortName.isEmpty ? '' : ' ${unit.shortName}';
    final hasQueuedHigher = queuedValue != null &&
        queuedValue != param.currentValue &&
        (!param.prohibitDecrease || queuedValue! > param.currentValue);
    final currentHint = hasQueuedHigher
        ? 'Текущее: ${formatQuantity(param.currentValue)}$short '
            '(в очереди: ${formatQuantity(queuedValue!)}$short)'
        : 'Текущее: ${formatQuantity(param.currentValue)}$short';

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppConstants.spacingMD,
              vertical: 12,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                SizedBox(
                  width: 20,
                  height: 20,
                  child: Center(
                    child: Icon(Icons.speed_rounded,
                        size: 20, color: cs.onSurfaceVariant),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    unit.displayName,
                    style: tt.bodyLarge?.copyWith(
                      height: 1.25,
                      leadingDistribution: TextLeadingDistribution.even,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (isChanged)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Text(
                        '$current →',
                        style: tt.bodySmall?.copyWith(
                          height: 1.25,
                          leadingDistribution: TextLeadingDistribution.even,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(width: 4),
                      Text(
                        '${formatQuantity(draft!)}$short',
                        style: tt.bodyMedium?.copyWith(
                          height: 1.25,
                          leadingDistribution: TextLeadingDistribution.even,
                          color: cs.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  )
                else
                  Text(
                    '$current$short',
                    style: tt.bodyMedium?.copyWith(
                      height: 1.25,
                      leadingDistribution: TextLeadingDistribution.even,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                const SizedBox(width: 4),
                SizedBox(
                  width: 20,
                  height: 20,
                  child: Center(
                    child: AnimatedRotation(
                      turns: expanded ? 0.5 : 0,
                      duration: const Duration(milliseconds: 180),
                      child: Icon(Icons.expand_more_rounded,
                          size: 20, color: cs.onSurfaceVariant),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          child: !expanded
              ? const SizedBox.shrink()
              : Padding(
                  padding: const EdgeInsets.fromLTRB(
                      AppConstants.spacingMD, 0, AppConstants.spacingMD, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Text(
                          currentHint,
                          style: tt.bodySmall
                              ?.copyWith(color: cs.onSurfaceVariant),
                        ),
                      ),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: TextFormField(
                              controller: edit,
                              focusNode: focusNode,
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                      decimal: true),
                              inputFormatters: const [UsageInputFormatter()],
                              decoration: InputDecoration(
                                isDense: true,
                                labelText: 'Новое значение',
                                suffixText: unit.shortName,
                                errorText: error,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          SizedBox(
                            height: 48,
                            child: FilledButton(
                              onPressed: onSave,
                              child: const Icon(Icons.check_rounded),
                            ),
                          ),
                        ],
                      ),
                      if (isChanged)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: TextButton.icon(
                            onPressed: onReset,
                            icon: const AppSvgIcon(AppSvgIcon.undoBack, size: 16),
                            label: const Text('Сбросить'),
                          ),
                        ),
                    ],
                  ),
                ),
        ),
      ],
    );
  }
}

// ════════════════════════════════════════════════════════════════════
// Фото — компактная полоса миниатюр + одна кнопка «+»
// ════════════════════════════════════════════════════════════════════

class _PhotoStrip extends StatefulWidget {
  final List<SelectImageButtonController> controllers;
  final Future<void> Function(int slotIndex)? onBeforePick;
  final Future<void> Function()? onAfterPick;
  final Future<Uint8List?> Function()? photoBytesPicker;
  const _PhotoStrip({
    required this.controllers,
    this.onBeforePick,
    this.onAfterPick,
    this.photoBytesPicker,
  });

  @override
  State<_PhotoStrip> createState() => _PhotoStripState();
}

class _PhotoStripState extends State<_PhotoStrip> {
  @override
  void initState() {
    super.initState();
    for (final c in widget.controllers) {
      c.valueNotifier.addListener(_onChange);
    }
  }

  @override
  void didUpdateWidget(covariant _PhotoStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controllers, widget.controllers)) {
      for (final c in oldWidget.controllers) {
        c.valueNotifier.removeListener(_onChange);
      }
      for (final c in widget.controllers) {
        c.valueNotifier.addListener(_onChange);
      }
    }
  }

  @override
  void dispose() {
    for (final c in widget.controllers) {
      c.valueNotifier.removeListener(_onChange);
    }
    super.dispose();
  }

  void _onChange() {
    if (mounted) setState(() {});
  }

  void _showPhotoError(String message) {
    if (!mounted) return;
    final cs = Theme.of(context).colorScheme;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(
        content: Text(
          message,
          style: Theme.of(context)
              .textTheme
              .bodyMedium
              ?.copyWith(color: cs.onError),
        ),
        backgroundColor: cs.error,
        behavior: SnackBarBehavior.floating,
      ));
  }

  Future<void> _pick(int slotIndex, SelectImageButtonController target) async {
    await widget.onBeforePick?.call(slotIndex);
    try {
      final Uint8List? bytes;
      final customPicker = widget.photoBytesPicker;
      if (customPicker != null) {
        bytes = await customPicker();
      } else {
        final picker = ImagePicker();
        final image = await picker.pickImage(
          source: ImageSource.camera,
          maxWidth: 1024,
          maxHeight: 1024,
          imageQuality: 80,
        );
        bytes = image == null ? null : await image.readAsBytes();
      }
      if (bytes == null) return;
      final prepared = await downscalePhotoIfTooLarge(bytes);
      final error = validatePhotoBytes(prepared);
      if (error != null) {
        _showPhotoError(error);
        return;
      }
      target.value = base64Encode(prepared);
    } catch (_) {
      _showPhotoError(
        'Не удалось получить фото — проверьте доступ к камере и попробуйте снова.',
      );
    } finally {
      await widget.onAfterPick?.call();
    }
  }

  static Uint8List? _safeDecode(String raw) {
    if (raw.isEmpty) return null;
    try {
      final clean = raw.contains(',') ? raw.split(',').last.trim() : raw.trim();
      if (clean.isEmpty) return null;
      return base64Decode(clean);
    } catch (_) {
      return null;
    }
  }

  void _preview(BuildContext context, SelectImageButtonController c) {
    final bytes = _safeDecode(c.value);
    showDialog(
      context: context,
      barrierColor: Colors.black87,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.all(16),
        child: Stack(
          children: [
            Center(
              child: bytes != null && bytes.isNotEmpty
                  ? InteractiveViewer(
                      child: Image.memory(
                        bytes,
                        fit: BoxFit.contain,
                        errorBuilder: (_, __, ___) => const Icon(
                          Icons.broken_image_outlined,
                          color: Colors.white70,
                          size: 48,
                        ),
                      ),
                    )
                  : const Icon(
                      Icons.broken_image_outlined,
                      color: Colors.white70,
                      size: 48,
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
            Positioned(
              bottom: 16,
              left: 0,
              right: 0,
              child: Center(
                child: FilledButton.tonalIcon(
                  onPressed: () {
                    c.value = '';
                    Navigator.of(ctx).pop();
                  },
                  icon: const Icon(Icons.delete_outline_rounded),
                  label: const Text('Удалить'),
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
    final filledCount =
        widget.controllers.where((c) => c.value.isNotEmpty).length;
    final allEmpty = filledCount == 0;

    if (allEmpty) {
      // Большая «+ Добавить фото» — экономнее, чем 3 пустых ячейки.
      return Material(
        color: cs.surfaceContainerLow,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppConstants.radiusLG),
          side: BorderSide(
            color: cs.outlineVariant,
            width: AppConstants.borderWidthThin,
          ),
        ),
        child: InkWell(
          onTap: () => _pick(0, widget.controllers.first),
          child: SizedBox(
            height: 80,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Icon(Icons.camera_alt_rounded, color: cs.primary, size: 22),
                const SizedBox(width: 8),
                Text(
                  'Добавить фото',
                  style: tt.titleMedium?.copyWith(
                    height: 1.2,
                    leadingDistribution: TextLeadingDistribution.even,
                    color: cs.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return SizedBox(
      height: 80,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < widget.controllers.length; i++) ...[
            if (i > 0) const SizedBox(width: 8),
            Expanded(
              child: _PhotoSlot(
                controller: widget.controllers[i],
                onPick: () => _pick(i, widget.controllers[i]),
                onPreview: () => _preview(context, widget.controllers[i]),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _PhotoSlot extends StatelessWidget {
  final SelectImageButtonController controller;
  final VoidCallback onPick;
  final VoidCallback onPreview;
  const _PhotoSlot({
    required this.controller,
    required this.onPick,
    required this.onPreview,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final filled = controller.value.isNotEmpty;
    final bytes = filled ? _PhotoStripState._safeDecode(controller.value) : null;
    return Material(
      color: filled ? cs.surfaceContainerHigh : cs.surfaceContainerLow,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppConstants.radiusMD),
        side: BorderSide(
          color: cs.outlineVariant,
          width: AppConstants.borderWidthThin,
        ),
      ),
      child: InkWell(
        onTap: filled ? onPreview : onPick,
        child: filled
            ? (bytes != null && bytes.isNotEmpty
                ? Image.memory(
                    bytes,
                    fit: BoxFit.cover,
                    gaplessPlayback: true,
                    errorBuilder: (_, __, ___) => Center(
                      child: Icon(
                        Icons.broken_image_outlined,
                        color: cs.onSurfaceVariant,
                        size: 22,
                      ),
                    ),
                  )
                : Center(
                    child: Icon(
                      Icons.broken_image_outlined,
                      color: cs.onSurfaceVariant,
                      size: 22,
                    ),
                  ))
            : Center(
                child: Icon(Icons.add_a_photo_outlined,
                    color: cs.onSurfaceVariant, size: 22),
              ),
      ),
    );
  }
}

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../global_state.dart';
import '../../strings.dart';
import '../data/data_provider.dart';
import '../design/app_constants.dart';
import '../exceptions/app_exceptions.dart';
import '../http/api.dart';
import '../model/component_target.dart';
import '../model/consumption_norm.dart';
import '../model/inventory_record.dart';
import '../model/pending_repair.dart';
import '../model/repair.dart';
import '../design/app_theme.dart';
import '../utils/go_router_ext.dart';
import '../utils/offline_error.dart';
import '../widgets/app_bottom_sheet.dart';
import '../widgets/date_range_sheet.dart';
import '../widgets/no_access.dart';
import '../widgets/offline_banner.dart';
import '../widgets/session_sign_out_hold.dart';
import 'equipment_component_picker.dart';
import 'repair_error_messages.dart';
import 'repair_unfinished.dart';
import '../utils/company_time.dart';

/// Форма создания ремонта — по макету «Рисунок 11».
///
/// Открывается вместо смены состояния на «В ремонте»: состояние оборудованию
/// ставит сервер сам при создании ремонта и отклоняет создание, если
/// оборудование уже в этом состоянии. Поменяй состояние сначала — ремонт стало
/// бы невозможно создать. В веб-админке сделано так же.
class CreateRepairScreen extends StatefulWidget {
  final InventoryRecord equipment;

  const CreateRepairScreen({super.key, required this.equipment});

  @override
  State<CreateRepairScreen> createState() => _CreateRepairScreenState();
}

class _CreateRepairScreenState extends State<CreateRepairScreen>
    with HoldsSessionSignOut<CreateRepairScreen> {
  static const int _commentLimit = 2000;

  final _commentController = TextEditingController();
  /// Цифры на форме — время компании ([CompanyTime]); моменты сравниваются как
  /// обычно, а в черновик уходит обычный [DateTime] (`CompanyTime.plain`).
  DateTime _startedAt = CompanyTime.now();
  EquipmentComponentItem? _component;
  final _selectedComponentUuid = ValueNotifier<String?>(null);
  final _componentsLoad = ValueNotifier<EquipmentComponentsLoadState>(
    const EquipmentComponentsLoadState.loading(),
  );
  final _componentsRefreshing = ValueNotifier<bool>(false);
  ConsumptionNorm? _norm;
  bool _isSaving = false;

  void _setComponent(EquipmentComponentItem? next) {
    _component = next;
    _selectedComponentUuid.value = next?.uuid;
  }

  /// Незакрытые ремонты этого оборудования — подсказка «уже есть ремонты» и
  /// предупреждение о совпадении времени (макеты 14b, 14c-2). Сначала из
  /// кэша — блок рисуется вместе с формой, — потом с сервера.
  late UnfinishedRepairs _unfinished = cachedUnfinishedRepairs(
    widget.equipment.uuid,
  );

  @override
  void initState() {
    super.initState();
    GlobalState.dataProvider.inventoryRevision.addListener(_onInventoryChanged);
    _loadUnfinished();
    _loadComponents();
  }

  /// Номер последней загрузки структуры оборудования, чтобы поздний ответ
  /// не затёр более свежий.
  int _componentsSeq = 0;

  /// Сырой JSON структуры именно этого оборудования, уже применённый к форме.
  /// Нужен, чтобы чужие обновления `inventoryRevision` (другие станки, пустая
  /// дельта или эхо собственной записи в кэш) не инкрементировали
  /// [_componentsSeq] и не отменяли идущий фоновый `include=structure`.
  String? _lastCachedStructureRaw;

  /// Коды компонентов, полученные этим экраном от `include=structure`:
  /// сохраняются при обновлении из кэша и при офлайн-откате «Обновить».
  final Map<String, String> _knownCodes = {};

  /// Кэш структуры обновился (синхронизация или запись этого же экрана):
  /// показанное дерево перечитывается из него. Только из состояния `ready`
  /// с найденной структурой — отказ 403, ошибку и идущую загрузку решает
  /// сетевой ответ, а не кэш.
  void _onInventoryChanged() {
    if (!mounted) return;
    final current = _componentsLoad.value;
    if (current.status != EquipmentComponentsLoadStatus.ready ||
        !current.found) {
      return;
    }
    final raw = GlobalState.dataProvider
        .cachedEquipmentComponentsRaw(widget.equipment.uuid);
    if (raw == null || raw == _lastCachedStructureRaw) return;
    _lastCachedStructureRaw = raw;
    // Ответ, ушедший до этого обновления, не должен вернуть прежнее дерево.
    _componentsSeq++;
    final active = _withKnownCodes(
      activeEquipmentComponents(decodeEquipmentComponents(raw)),
      _knownCodes,
    );
    _componentsLoad.value = EquipmentComponentsLoadState.ready(
      active,
      found: true,
    );
    _reconcileSelectedComponent(active, showUnavailableSnack: true);
  }

  /// В кэше синхронизации кодов компонентов нет (`EquipmentComponentSyncRow`),
  /// их приносит только `include=structure` этого экрана — переносим уже
  /// показанные коды, чтобы они не пропадали из шторки при обновлении кэша
  /// и при офлайн-откате кнопки «Обновить».
  static List<EquipmentComponentItem> _withKnownCodes(
    List<EquipmentComponentItem> items,
    Map<String, String> codes,
  ) {
    if (codes.isEmpty) return items;
    return [
      for (final item in items)
        if (item.code == null && codes[item.uuid] != null)
          EquipmentComponentItem(
            uuid: item.uuid,
            parentUuid: item.parentUuid,
            kind: item.kind,
            name: item.name,
            code: codes[item.uuid],
            position: item.position,
            isActive: item.isActive,
            path: item.path,
          )
        else
          item,
    ];
  }

  void _rememberCodes(List<EquipmentComponentItem> components) {
    for (final item in components) {
      final code = item.code;
      if (code != null) {
        _knownCodes[item.uuid] = code;
      } else {
        _knownCodes.remove(item.uuid);
      }
    }
  }

  void _reconcileSelectedComponent(
    List<EquipmentComponentItem> freshComponents, {
    required bool showUnavailableSnack,
  }) {
    final selected = _component;
    if (selected == null) return;
    EquipmentComponentItem? fresh;
    for (final item in freshComponents) {
      if (item.uuid == selected.uuid) {
        fresh = item;
        break;
      }
    }
    if (fresh == null) {
      setState(() => _setComponent(null));
      if (showUnavailableSnack) {
        final cs = Theme.of(context).colorScheme;
        final messenger = ScaffoldMessenger.of(context);
        messenger.clearSnackBars();
        messenger.showSnackBar(SnackBar(
          content: Text(
            RepairStrings.componentUnavailableReset,
            style: Theme.of(context)
                .textTheme
                .bodyMedium
                ?.copyWith(color: cs.onError),
          ),
          backgroundColor: cs.error,
          behavior: SnackBarBehavior.floating,
        ));
      }
    } else if (fresh.name != selected.name ||
        fresh.pathLabel != selected.pathLabel ||
        fresh.kind != selected.kind) {
      setState(() => _setComponent(fresh));
    }
  }

  Future<void> _loadComponents({
    bool userRetry = false,
    bool showUnavailableSnack = true,
  }) async {
    final seq = ++_componentsSeq;
    final provider = GlobalState.dataProvider;
    final generation = provider.cacheGeneration;
    // Структура — сначала из кэша учётки (выбор у станка работает мгновенно и
    // без связи), а при наличии связи тихо обновляется с сервера и ложится в
    // кэш, чтобы не держать устаревшее дерево до следующего `mainSync`.
    final cachedRaw =
        provider.cachedEquipmentComponentsRaw(widget.equipment.uuid);
    final cached =
        cachedRaw == null ? null : decodeEquipmentComponents(cachedRaw);
    final silentRefresh = cached != null && !userRetry;
    if (silentRefresh) {
      _lastCachedStructureRaw = cachedRaw;
      _componentsLoad.value = EquipmentComponentsLoadState.ready(
        _withKnownCodes(activeEquipmentComponents(cached), _knownCodes),
        found: true,
      );
      if (API.isServerKnownUnreachable) return;
    }
    if (userRetry) {
      // Ручной «Повторить» / «Обновить» обязан пробовать сеть честно, минуя
      // 30-секундное окно недоступности.
      API.retryConnectionNow();
    }
    if (!silentRefresh) {
      _componentsLoad.value = const EquipmentComponentsLoadState.loading();
    }
    _componentsRefreshing.value = true;
    final structureSeq = provider.beginEquipmentStructureWindow();
    try {
      final result =
          await API().getEquipmentComponents(widget.equipment.uuid);
      if (!mounted || seq != _componentsSeq) return;
      if (result.found) {
        _rememberCodes(result.components);
        var componentsToShow = result.components;
        if (result.rawJson != null) {
          final accepted = await provider.cacheEquipmentComponentsRaw(
            widget.equipment.uuid,
            result.rawJson!,
            generation: generation,
            requestSeq: structureSeq,
          );
          if (!mounted || seq != _componentsSeq) return;
          if (accepted) {
            _lastCachedStructureRaw = result.rawJson;
          } else {
            // За время загрузки кэш уже обновился более свежим проходом
            // синхронизации — не показываем устаревший ответ, берём дерево из кэша.
            final fresherRaw =
                provider.cachedEquipmentComponentsRaw(widget.equipment.uuid);
            if (fresherRaw != null) {
              _lastCachedStructureRaw = fresherRaw;
              componentsToShow = _withKnownCodes(
                activeEquipmentComponents(
                  decodeEquipmentComponents(fresherRaw),
                ),
                _knownCodes,
              );
            }
          }
        }
        _componentsLoad.value = EquipmentComponentsLoadState.ready(
          componentsToShow,
          found: true,
        );
        _reconcileSelectedComponent(
          componentsToShow,
          showUnavailableSnack: showUnavailableSnack,
        );
      } else {
        // Сервер подтвердил 404 (оборудование удалено/недоступно) — сбрасываем
        // устаревшую структуру из кэша и снимаем выбранный узел.
        final removed = await provider.removeCachedEquipmentComponents(
          widget.equipment.uuid,
          generation: generation,
          requestSeq: structureSeq,
        );
        if (!mounted || seq != _componentsSeq) return;
        if (removed) {
          _lastCachedStructureRaw = null;
          _componentsLoad.value = EquipmentComponentsLoadState.ready(
            result.components,
            found: false,
          );
          _reconcileSelectedComponent(
            const [],
            showUnavailableSnack: showUnavailableSnack,
          );
        }
      }
    } on AccessDeniedException {
      if (!mounted || seq != _componentsSeq || silentRefresh) return;
      _componentsLoad.value = const EquipmentComponentsLoadState.denied();
    } on ServerFailureException catch (e) {
      if (!mounted || seq != _componentsSeq || silentRefresh) return;
      if (e.statusCode == 403) {
        _componentsLoad.value = const EquipmentComponentsLoadState.denied();
      } else {
        _componentsLoad.value = EquipmentComponentsLoadState.error(
          e.message.isNotEmpty ? e.message : RepairStrings.componentLoadFailed,
        );
      }
    } catch (e) {
      if (!mounted || seq != _componentsSeq || silentRefresh) return;
      // Связи нет, а структура в кэше есть — берём её и сохраняем уже
      // загруженные ранее коды компонентов.
      if (cached != null && isOfflineError(e)) {
        _lastCachedStructureRaw = cachedRaw;
        _componentsLoad.value = EquipmentComponentsLoadState.ready(
          _withKnownCodes(activeEquipmentComponents(cached), _knownCodes),
          found: true,
        );
        return;
      }
      // Без связи или при сбое форма остаётся рабочей: ремонт можно создать
      // на всё оборудование, а структуру перечитать кнопкой «Повторить».
      _componentsLoad.value = EquipmentComponentsLoadState.error(
        isOfflineError(e)
            ? RepairStrings.noConnection
            : e is AuthExpiredException
                ? repairErrorMessage(e)
                : RepairStrings.componentLoadFailed,
      );
    } finally {
      if (mounted && seq == _componentsSeq) {
        _componentsRefreshing.value = false;
      }
      provider.endEquipmentStructureWindow(structureSeq);
    }
  }

  /// Номер последней загрузки блока: после возврата из карточки блок
  /// перечитывается, и поздний ответ прежнего запуска не должен вернуть
  /// старое.
  int _unfinishedSeq = 0;

  Future<void> _loadUnfinished() async {
    final seq = ++_unfinishedSeq;
    bool current() => mounted && seq == _unfinishedSeq;
    final result = await loadUnfinishedRepairs(
      widget.equipment.uuid,
      onList: (list) {
        if (current()) setState(() => _unfinished = list);
      },
    );
    if (!current()) return;
    setState(() => _unfinished = result);
  }

  /// Карточка ремонта или черновика из блока поверх формы. После возврата
  /// перечитываем блок: черновик могли удалить, ремонт — отправить на
  /// рассмотрение, и блок показывал бы прежнее.
  Future<void> _openFromBlock(String location, {Object? extra}) async {
    await GoRouter.of(context).push(location, extra: extra);
    if (!mounted) return;
    setState(
      () => _unfinished = withCurrentDrafts(widget.equipment.uuid, _unfinished),
    );
    _loadUnfinished();
  }

  bool _isDisposed = false;
  int _openComponentSheets = 0;

  void _disposeComponentNotifiersIfDone() {
    if (!_isDisposed || _openComponentSheets > 0) return;
    _selectedComponentUuid.dispose();
    _componentsLoad.dispose();
    _componentsRefreshing.dispose();
  }

  @override
  void dispose() {
    GlobalState.dataProvider.inventoryRevision
        .removeListener(_onInventoryChanged);
    _startPassed?.cancel();
    _isDisposed = true;
    _disposeComponentNotifiersIfDone();
    _commentController.dispose();
    super.dispose();
  }

  /// Дата начала в будущем — ремонт будет запланирован (бэкенд `7be3756`):
  /// подпись под датой, рамка и кнопка «Запланировать». Только для вида —
  /// сам флаг решается в момент отправки ([_create]).
  bool get _isFuture => _startedAt.isAfter(DateTime.now());

  /// Перестраивает форму, когда выбранное время наступит: обходчик мог
  /// выбрать «через минуту» и задуматься — подпись «запланирован» осталась
  /// бы врать, хотя ремонт уже откроется сразу.
  Timer? _startPassed;

  void _watchStart() {
    _startPassed?.cancel();
    _startPassed = null;
    final left = _startedAt.difference(DateTime.now());
    if (left.isNegative) return;
    _startPassed = Timer(left + const Duration(milliseconds: 50), () {
      if (mounted) setState(() {});
    });
  }

  Future<void> _pickDate() async {
    final now = CompanyTime.now();
    // Тот же календарь, что в фильтре периода карточки ЗИП, только панель
    // одна. Штатный showDatePicker не годится: без flutter_localizations он
    // английский, а поставить пакет нельзя — он ломает сборку (см. main.dart).
    //
    // Дату начала можно поставить и в будущем: ремонт заводят заранее, «на
    // завтра». Сервер `started_at` не ограничивает — валидаторов на будущее в
    // `RepairCreateSchema` нет, — поэтому и приложение не ограничивает.
    // Границы календаря широкие просто чтобы колесу лет было где крутиться.
    final picked = await showSingleDateSheet(
      context,
      initial: _startedAt,
      firstDate: DateTime(now.year - 5),
      lastDate: DateTime(now.year + 5, 12, 31),
      title: RepairStrings.labelStartedAtField,
    );
    if (picked == null || !mounted) return;
    setState(() {
      _startedAt = CompanyTime.fromFields(
        picked.year,
        picked.month,
        picked.day,
        _startedAt.hour,
        _startedAt.minute,
      );
    });
    _watchStart();
  }

  /// Время выбирается колёсами часов и минут — как `TimeWheelPicker` в
  /// веб-админке. Штатный `showTimePicker` здесь не годится: без
  /// `flutter_localizations` он показывает английский AM/PM-циферблат,
  /// совсем не похожий на админку.
  Future<void> _pickTime() async {
    final picked = await showModalBottomSheet<TimeOfDay>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: appBottomSheetConstraints(context),
      builder: (_) => _TimeWheelSheet(
        initial: TimeOfDay.fromDateTime(_startedAt),
      ),
    );
    if (picked == null || !mounted) return;
    setState(() {
      // Время тоже не зажимаем «не позже сейчас»: ремонт заводят и на будущее,
      // и подрезка превращала бы 09:00 завтрашнего дня в текущий момент.
      _startedAt = CompanyTime.fromFields(
        _startedAt.year,
        _startedAt.month,
        _startedAt.day,
        picked.hour,
        picked.minute,
      );
    });
    _watchStart();
  }

  Future<void> _pickComponent() async {
    _openComponentSheets++;
    var sheetDisposed = false;
    void onSheetDisposed() {
      if (sheetDisposed) return;
      sheetDisposed = true;
      _openComponentSheets--;
      _disposeComponentNotifiersIfDone();
    }

    final picked = await showEquipmentComponentPicker(
      context,
      loadState: _componentsLoad,
      isRefreshing: _componentsRefreshing,
      selectedUuidListenable: _selectedComponentUuid,
      onOpenRefresh: () {
        if (!mounted || _isDisposed || _componentsRefreshing.value) return;
        unawaited(_loadComponents(
          userRetry: _componentsLoad.value.status ==
              EquipmentComponentsLoadStatus.error,
          showUnavailableSnack: false,
        ));
      },
      onRetry: () {
        if (!mounted || _isDisposed) return;
        unawaited(_loadComponents(
          userRetry: true,
          showUnavailableSnack: false,
        ));
      },
      onDisposed: onSheetDisposed,
    );
    if (picked == null || !mounted) return;
    setState(() => _setComponent(picked.component));
  }

  Future<void> _pickNorm() async {
    final picked = await showModalBottomSheet<_NormChoice>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: appBottomSheetConstraints(context),
      builder: (_) => _NormPickerSheet(
        equipmentUuid: widget.equipment.uuid,
        selectedUuid: _norm?.uuid,
      ),
    );
    if (picked == null || !mounted) return;
    setState(() => _norm = picked.norm);
  }

  Future<void> _create() async {
    if (_isSaving) return;
    // Запрета «один ремонт на оборудование» больше нет (бэкенд `7be3756`):
    // механика и электрика могут чинить одно и то же одновременно, поэтому
    // второй черновик по тому же оборудованию — нормальный случай. Двойное
    // нажатие отсекает [_isSaving], а повтор отправки — ключ черновика.
    setState(() => _isSaving = true);
    final draft = PendingRepair.create(
      equipmentUuid: widget.equipment.uuid,
      equipmentName: widget.equipment.name,
      startedAt: CompanyTime.plain(_startedAt),
      consumptionNormUuid: _norm?.uuid,
      consumptionNormName: _norm?.name,
      comment: _commentController.text.trim(),
      // Состав нормы кладём в черновик: без сети карточка не сможет ни
      // показать плановые количества, ни заполнить расход из нормы.
      normItems: _norm?.items ?? const [],
      // Планирование решается здесь, в момент отправки, а не по подписи на
      // форме: время могло наступить, пока обходчик заполнял остальное. Без
      // флага сервер будущую дату подменил бы на «сейчас».
      schedule: _isFuture,
      componentUuid: _component?.uuid,
      componentPath: _component?.pathLabel,
      componentKind: _component?.kind,
      // Тело создания фиксируем сразу: если ответ потеряется и черновик
      // уйдёт в очередь, повтор пошлёт ровно то же — сервер сверяет ключ с
      // телом. Норма здесь возможна только с правом на ЗИП: без него поле на
      // форме заперто.
    ).freezeCreate(normUuid: _norm?.uuid);
    // Поколение кэша и номер запроса — до запроса, см.
    // [DataProvider.upsertRepair].
    final provider = GlobalState.dataProvider;
    final generation = provider.cacheGeneration;
    final requestSeq = provider.beginRepairRequest();

    // Сохраняем замороженный черновик с `Idempotency-Key` на диск ДО сетевого
    // POST и держим пометку `directSubmitting`, чтобы фоновая очередь не
    // отправляла его параллельно:
    // * при падении/закрытии приложения во время POST черновик уже на диске;
    // * при таймауте/обрыве связи он уже лежит в очереди с тем же ключом;
    // * при сбое записи кэша после успешного POST ремонт всё равно открывается,
    //   а повторный клик «Создать» с новым ключом исключён.
    provider.beginDirectRepairSubmit(draft.localId);
    try {
      await provider.addPendingRepair(draft);
    } catch (storageError) {
      provider.endDirectRepairSubmit(draft.localId);
      if (!mounted) return;
      setState(() => _isSaving = false);
      _showErrorSnack(_messageOf(storageError));
      return;
    }

    // Учётка сменилась за время записи: черновик — работа того, кто нажал
    // «Создать» (владелец проставлен до первого ожидания), и остаётся в
    // очереди (ревью 01.12.2026) — уйдёт, когда он войдёт снова. Удалять
    // его значило бы потерять ремонт. Прямой запрос — уже не под его сессией.
    if (provider.isStaleCacheGeneration(generation)) {
      provider.endDirectRepairSubmit(draft.localId);
      if (mounted) setState(() => _isSaving = false);
      return;
    }

    Repair? createdRepair;
    try {
      // Ключ идемпотентности берём у черновика с самого начала, даже когда
      // связь есть: если ответ потеряется по дороге, повтор из очереди уйдёт
      // с тем же ключом и второй ремонт не появится. Комментарий — в самом
      // создании: на него хватает права создания ремонтов.
      createdRepair = await API().createRepair(
        equipmentUuid: draft.equipmentUuid,
        componentUuid: draft.componentUuid,
        consumptionNormUuid: draft.createNormUuid,
        startedAt: draft.startedAt,
        comment: draft.createComment,
        idempotencyKey: draft.localId,
        schedule: draft.schedule,
      );
    } catch (e) {
      if (isRetryableRepairError(e)) {
        // Связи нет или таймаут — черновик с тем же ключом уже на диске,
        // отпускаем его в фоновую очередь и переходим в список ремонтов.
        provider.endDirectRepairSubmit(draft.localId);
        if (!mounted) return;
        if (provider.isStaleCacheGeneration(generation)) {
          setState(() => _isSaving = false);
          return;
        }
        // Показываем список: там черновик виден с пометкой «Не отправлено», и
        // сразу понятно, что данные не потеряны. Форму заменяем, а не кладём
        // поверх — возвращаться в неё уже незачем.
        GoRouter.of(context).pushReplacement('/repairs');
        return;
      }
      // Сервер дал окончательный отказ — ремонт не создан, временный
      // черновик удаляем.
      try {
        await provider.deletePendingRepair(draft.localId);
      } catch (_) {}
      provider.endDirectRepairSubmit(draft.localId);
      if (!mounted) return;
      setState(() => _isSaving = false);
      if (isComponentUnavailableError(e)) {
        // Обновляем список активных компонентов с сервера (минуя кэш):
        // `_loadComponents` тихо сбросит выбор на «Всё оборудование», не
        // затирая точный снекбар отказа ниже.
        _loadComponents(userRetry: true, showUnavailableSnack: false);
      }
      _showErrorSnack(_messageOf(e));
      return;
    }

    // POST уже успешен: ошибка записи кэша или завершения временного
    // черновика не должна возвращать форму к кнопке «Создать». Если черновик
    // завершить не удалось, фоновая очередь повторит `Idempotency-Key` и
    // идемпотентно завершит его без дубликата.
    try {
      await provider.upsertRepair(
        createdRepair,
        generation: generation,
        requestSeq: requestSeq,
      );
    } catch (_) {}
    try {
      // Завершаем тем же механизмом, что и фоновая очередь, а не простым
      // удалением: если черновик всё же успели поменять за время запроса,
      // остаток уйдёт правкой созданного ремонта, а не сотрётся.
      await provider.completePendingRepair(
        draft.copyWith(serverUuid: createdRepair.uuid),
        serverRepair: createdRepair,
      );
    } catch (_) {}
    provider.endDirectRepairSubmit(draft.localId);

    if (!mounted || provider.isStaleCacheGeneration(generation)) return;
    // Сразу открываем карточку, а не список: обходчик тут же заполняет
    // расход и отправляет. `extra: createdRepair` гарантирует открытие
    // карточки даже при сбое записи кэша выше.
    GoRouter.of(context).pushReplacement(
      '/repairs/${createdRepair.uuid}',
      extra: createdRepair,
    );
  }

  void _showErrorSnack(String message) {
    final cs = Theme.of(context).colorScheme;
    final messenger = ScaffoldMessenger.of(context);
    // Плашки копятся в очереди, а не заменяют друг друга: два нажатия
    // «Создать» подряд — два одинаковых сообщения одно за другим.
    messenger.clearSnackBars();
    messenger.showSnackBar(SnackBar(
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

  static String _messageOf(Object error) => repairErrorMessage(error);

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final responsible = GlobalState.authUser?.username ?? '';
    // Один раз на кадр: подпись, рамка и кнопка должны договориться.
    final isFuture = _isFuture;
    final sameStart = sameStartWarning(
      sameStartRepairs(_unfinished.hints, _startedAt),
      drafts: sameStartDrafts(_unfinished.drafts, _startedAt),
    );
    // Подпись под кнопкой — что будет с состоянием оборудования:
    // * совпало время — напоминаем, что предупреждение не мешает (14c-2);
    // * запланированный — ничего: об этом строка под датой (14c);
    // * оборудование уже «В ремонте» — состояние не изменится (14b);
    // * иначе — перейдёт «В ремонт».
    final footer = sameStart != null
        ? RepairStrings.sameStartFooter
        : isFuture
            ? null
            : GlobalState.dataProvider
                    .isEquipmentHeldByRepair(widget.equipment.uuid)
                ? RepairStrings.createFooterBusy
                : RepairStrings.createFooter;

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.close_rounded),
          tooltip: RepairStrings.cancel,
          // Возвращаемся туда, откуда пришли: на карточку оборудования после
          // скана либо в список осмотров. Сканер — только запасной адрес, на
          // случай если форму открыли с пустым стеком.
          onPressed: () => GoRouter.of(context).backOr('/qr_scanner'),
        ),
        title: const Text(RepairStrings.createTitle),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(
          AppConstants.spacingMD,
          AppConstants.spacingMD,
          AppConstants.spacingMD,
          AppConstants.spacingXL,
        ),
        children: [
          const OfflineBanner(
            hint: RepairStrings.createOfflineHint,
          ),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(AppConstants.spacingMD),
              child: Row(
                children: [
                  Container(
                    width: 64,
                    height: 64,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: cs.surfaceContainerHigh,
                      borderRadius:
                          BorderRadius.circular(AppConstants.radiusMD),
                    ),
                    child: Icon(
                      Icons.precision_manufacturing_outlined,
                      size: 32,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(width: AppConstants.spacingMD),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        // Замок стоит у названия: он относится к самому
                        // выбору оборудования, а не к пояснению под ним.
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Text(
                                widget.equipment.name,
                                style: tt.titleMedium
                                    ?.copyWith(fontWeight: FontWeight.w700),
                              ),
                            ),
                            // Замка здесь нет: про то, что оборудование
                            // выбрано автоматически и не меняется, говорит
                            // подпись строкой ниже — значок это дублировал.
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          RepairStrings.createEquipmentLocked,
                          style: tt.bodySmall
                              ?.copyWith(color: cs.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          // Уже есть ремонты по этому оборудованию — показываем, кто и когда
          // (макет 14b). Создание это не блокирует.
          if (!_unfinished.isEmpty) ...[
            const SizedBox(height: AppConstants.spacingLG),
            UnfinishedRepairsBlock(
              data: _unfinished,
              onOpen: (uuid, repair) =>
                  _openFromBlock('/repairs/$uuid', extra: repair),
              onOpenDraft: (draft) =>
                  _openFromBlock('/repair_draft/${draft.localId}'),
            ),
          ],
          const SizedBox(height: AppConstants.spacingLG),
          _Label(RepairStrings.labelComponent),
          const SizedBox(height: AppConstants.spacingSM),
          ValueListenableBuilder<EquipmentComponentsLoadState>(
            valueListenable: _componentsLoad,
            builder: (context, load, _) => EquipmentComponentField(
              component: _component,
              isLoading: load.isLoading,
              onTap: _isSaving ? null : _pickComponent,
              onClear: _isSaving || _component == null
                  ? null
                  : () => setState(() => _setComponent(null)),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            RepairStrings.componentHint,
            style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
          ),
          const SizedBox(height: AppConstants.spacingLG),
          _Label(RepairStrings.labelResponsible),
          const SizedBox(height: AppConstants.spacingSM),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(AppConstants.spacingMD),
            decoration: BoxDecoration(
              color: cs.surfaceContainer,
              borderRadius: BorderRadius.circular(AppConstants.radiusMD),
            ),
            child: Text(
              responsible.isEmpty
                  ? RepairStrings.responsibleSelf
                  : RepairStrings.responsibleYou(responsible),
              style: tt.bodyLarge,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            RepairStrings.responsibleHint,
            style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
          ),
          const SizedBox(height: AppConstants.spacingLG),
          _Label(RepairStrings.labelNorm),
          const SizedBox(height: AppConstants.spacingSM),
          // Норма — часть ЗИП: без права на него сервер отклоняет создание
          // ремонта с нормой целиком. Поле с замком объясняет, а не ведёт в
          // отказ; ремонт без нормы создаётся как обычно.
          if (GlobalState.dataProvider.sectionAccess.spareParts)
            _PickerField(
              icon: Icons.checklist_rounded,
              value: _norm?.name ?? RepairStrings.normNotSet,
              muted: _norm == null,
              trailing: Icons.expand_more_rounded,
              onTap: _isSaving ? null : _pickNorm,
            )
          else
            _PickerField(
              icon: Icons.checklist_rounded,
              value: AccessStrings.locked,
              muted: true,
              trailing: Icons.lock_outline_rounded,
              onTap: () =>
                  showNoAccessDialog(context, AccessStrings.spareParts),
            ),
          const SizedBox(height: 4),
          Text(
            RepairStrings.normHint,
            style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
          ),
          const SizedBox(height: AppConstants.spacingLG),
          Row(
            children: [
              Expanded(child: _Label(RepairStrings.labelStartedAt)),
              // Часовой пояс времени ниже — макет 14c.
              Text(
                RepairStrings.timeZone(
                  CompanyTime.now().timeZoneOffset,
                  zoneName: CompanyTime.zoneName,
                ),
                style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
              ),
            ],
          ),
          const SizedBox(height: AppConstants.spacingSM),
          Row(
            children: [
              Expanded(
                child: _PickerField(
                  value: DateFormat('dd.MM.yyyy').format(_startedAt),
                  trailingAsset: 'assets/images/calendar.svg',
                  onTap: _isSaving ? null : _pickDate,
                  highlighted: isFuture,
                ),
              ),
              const SizedBox(width: AppConstants.spacingMD),
              Expanded(
                child: _PickerField(
                  value: DateFormat('HH:mm').format(_startedAt),
                  trailingAsset: 'assets/images/clock.svg',
                  onTap: _isSaving ? null : _pickTime,
                  highlighted: isFuture,
                ),
              ),
            ],
          ),
          if (isFuture) ...[
            const SizedBox(height: AppConstants.spacingSM),
            Text(
              RepairCardStrings.scheduledOn(
                DateFormat('dd.MM.yyyy HH:mm').format(_startedAt),
              ),
              style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
            ),
          ],
          // На это же время уже есть ремонт — оранжевым, но не запрет
          // (макет 14c-2).
          if (sameStart != null) ...[
            const SizedBox(height: AppConstants.spacingSM),
            Text(
              sameStart,
              style: tt.bodySmall?.copyWith(color: cs.warning),
            ),
          ],
          const SizedBox(height: AppConstants.spacingLG),
          _Label(RepairStrings.labelComment),
          const SizedBox(height: AppConstants.spacingSM),
          TextField(
            controller: _commentController,
            enabled: !_isSaving,
            minLines: 3,
            maxLines: 6,
            maxLength: _commentLimit,
            decoration: const InputDecoration(
              hintText: RepairStrings.commentHint,
            ),
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Container(
          padding: const EdgeInsets.symmetric(
            horizontal: AppConstants.spacingMD,
            vertical: 12,
          ),
          decoration: BoxDecoration(
            color: cs.surface,
            border:
                Border(top: BorderSide(color: cs.outlineVariant, width: 0.5)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                height: 56,
                width: double.infinity,
                child: ElevatedButton.icon(
                  onPressed: _isSaving ? null : _create,
                  icon: _isSaving
                      ? SizedBox(
                          width: 22,
                          height: 22,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.5,
                            color: cs.onPrimary,
                          ),
                        )
                      : Icon(
                          isFuture ? Icons.event_rounded : Icons.add_rounded),
                  label: Text(_isSaving
                      ? RepairStrings.createSubmitting
                      : isFuture
                          ? RepairStrings.createSchedule
                          : RepairStrings.createSubmit),
                ),
              ),
              // «Оборудование перейдёт в „В ремонте“» — только у ремонта,
              // который начнётся сразу: запланированный состояние не трогает
              // до даты начала (об этом строка под датой).
              if (footer != null) ...[
                const SizedBox(height: AppConstants.spacingSM),
                Text(
                  footer,
                  style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                  textAlign: TextAlign.center,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _Label extends StatelessWidget {
  final String text;

  const _Label(this.text);

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Text(
      text,
      style: tt.labelSmall?.copyWith(
        color: cs.onSurfaceVariant,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.6,
      ),
    );
  }
}

class _PickerField extends StatelessWidget {
  /// Значок слева от значения. У даты и времени его нет — там значок стоит
  /// справа и задаётся через [trailingAsset].
  final IconData? icon;
  final String value;
  final VoidCallback? onTap;

  /// Значение не выбрано — показываем его как подсказку, а не как данные.
  final bool muted;

  /// Значок в правом краю: шеврон у выпадающих полей.
  final IconData? trailing;

  /// Значок в правом краю картинкой — календарь и часы взяты из админки.
  final String? trailingAsset;

  /// Рамка цветом бренда — дата начала в будущем, ремонт планируется
  /// (макет 14c).
  final bool highlighted;

  const _PickerField({
    this.icon,
    required this.value,
    required this.onTap,
    this.muted = false,
    this.trailing,
    this.trailingAsset,
    this.highlighted = false,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return InkWell(
      borderRadius: BorderRadius.circular(AppConstants.radiusMD),
      onTap: onTap,
      child: Container(
        height: AppConstants.textFieldHeight,
        padding: const EdgeInsets.symmetric(
          horizontal: AppConstants.spacingMD,
        ),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(AppConstants.radiusMD),
          border: Border.all(
            color: highlighted ? cs.primary : cs.outlineVariant,
          ),
        ),
        child: Row(
          children: [
            if (icon != null) ...[
              Icon(icon, size: 18, color: cs.onSurfaceVariant),
              const SizedBox(width: AppConstants.spacingSM),
            ],
            Expanded(
              child: Text(
                value,
                style: tt.bodyLarge?.copyWith(
                  color: muted ? cs.onSurfaceVariant : null,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (trailingAsset != null)
              SvgPicture.asset(
                trailingAsset!,
                width: 18,
                height: 18,
                colorFilter:
                    ColorFilter.mode(cs.onSurfaceVariant, BlendMode.srcIn),
              ),
            if (trailing != null)
              Icon(trailing, size: 20, color: cs.onSurfaceVariant),
          ],
        ),
      ),
    );
  }
}

/// Результат листа выбора нормы. Отдельный тип нужен, чтобы отличить
/// «закрыли лист» (`null`) от «выбрали Не задана» (`norm == null`).
class _NormChoice {
  final ConsumptionNorm? norm;

  const _NormChoice(this.norm);
}

/// Лист выбора нормы расхода. Фильтр тот же, что в форме создания ремонта
/// в веб-админке: нормы этого оборудования с назначением «для ремонта».
class _NormPickerSheet extends StatefulWidget {
  final String equipmentUuid;
  final String? selectedUuid;

  const _NormPickerSheet({
    required this.equipmentUuid,
    required this.selectedUuid,
  });

  @override
  State<_NormPickerSheet> createState() => _NormPickerSheetState();
}

class _NormPickerSheetState extends State<_NormPickerSheet> {
  List<ConsumptionNorm>? _norms;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    // Сначала кэш: без связи это единственное, из чего можно выбрать, а при
    // живой — список рисуется сразу и через миг обновляется свежим.
    //
    // Исключение — оборвавшаяся запись справочника: между `clear()` и
    // `putAll()` в боксе могла остаться половина норм, и отличить её от
    // полного набора нельзя. Такой кэш не показываем вовсе — иначе обходчик
    // выбирал бы из неполного списка, не зная об этом. Запрос ниже вернёт
    // нормы этого оборудования и заодно починит их в кэше.
    final provider = GlobalState.dataProvider;
    final cached = provider.isNormsWriteIncomplete
        ? const <ConsumptionNorm>[]
        : provider.consumptionNormsFor(widget.equipmentUuid);
    setState(() {
      _failed = false;
      if (cached.isNotEmpty) _norms = cached;
    });
    // Поколение кэша — до запроса: ответ, пришедший после входа другого
    // обходчика, в его кэш не попадёт.
    final generation = provider.cacheGeneration;
    try {
      final norms = await API().getConsumptionNorms(
        equipmentUuid: widget.equipmentUuid,
      );
      // Ответ сохраняем в кэш: следующий заход в форму может случиться уже без
      // связи, и выбирать тогда будет не из чего.
      await GlobalState.dataProvider.cacheConsumptionNorms(
        widget.equipmentUuid,
        norms,
        generation: generation,
      );
      if (!mounted) return;
      setState(() => _norms = norms);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _norms = cached;
        // Ошибку показываем, только когда показать больше нечего: с кэшем на
        // руках обходчику важнее список, чем сообщение о сбое.
        _failed = cached.isEmpty;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final norms = _norms;

    return LayoutBuilder(
      builder: (context, constraints) {
        final fallbackHeight =
            MediaQuery.sizeOf(context).height * kAppBottomSheetMaxHeightFactor;
        final sheetHeight = constraints.maxHeight.isFinite
            ? constraints.maxHeight
            : fallbackHeight;
        return SizedBox(
          height: sheetHeight,
          child: Column(
            children: [
              Expanded(
                child: norms == null
                    ? const Column(
                        children: [
                          LinearProgressIndicator(minHeight: 2),
                          Expanded(child: SizedBox.shrink()),
                        ],
                      )
                    : ListView(
                        padding: const EdgeInsets.fromLTRB(
                          AppConstants.spacingMD,
                          0,
                          AppConstants.spacingMD,
                          AppConstants.spacingXL,
                        ),
                        children: [
                          _NormTile(
                            title: RepairStrings.normNotSet,
                            selected: widget.selectedUuid == null,
                            onTap: () => Navigator.of(context)
                                .pop(const _NormChoice(null)),
                          ),
                          if (norms.isEmpty) ...[
                            const SizedBox(height: AppConstants.spacingLG),
                            Text(
                              _failed
                                  ? RepairStrings.normLoadFailed
                                  : RepairStrings.normsEmpty,
                              style: tt.bodyMedium
                                  ?.copyWith(color: cs.onSurfaceVariant),
                              textAlign: TextAlign.center,
                            ),
                          ],
                          for (final norm in norms) ...[
                            const SizedBox(height: AppConstants.spacingSM),
                            _NormTile(
                              title: norm.name,
                              // Состав нормы прямо в строке: он и есть главный
                              // критерий выбора, прятать его в подсказку на
                              // телефоне бессмысленно — наведения нет.
                              items: norm.items,
                              selected: widget.selectedUuid == norm.uuid,
                              onTap: () =>
                                  Navigator.of(context).pop(_NormChoice(norm)),
                            ),
                          ],
                        ],
                      ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _NormTile extends StatelessWidget {
  final String title;

  /// Состав нормы. Показывается маркированным списком, по позиции на строку:
  /// одной строкой через разделитель состав из четырёх позиций упирался в
  /// многоточие, а именно по нему норму и выбирают.
  final List<RepairNormItem> items;

  final bool selected;
  final VoidCallback onTap;

  const _NormTile({
    required this.title,
    required this.selected,
    required this.onTap,
    this.items = const [],
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Material(
      color: selected ? cs.primaryContainer : cs.surfaceContainerLowest,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppConstants.radiusMD),
        side: BorderSide(
          color: selected ? cs.primary : cs.outlineVariant,
          width: selected ? 1 : 0.5,
        ),
      ),
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(AppConstants.spacingMD),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      style: tt.bodyLarge?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (items.isNotEmpty) ...[
                      const SizedBox(height: AppConstants.spacingSM),
                      for (final item in items)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 2),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '•  ',
                                style: tt.bodyMedium
                                    ?.copyWith(color: cs.onSurfaceVariant),
                              ),
                              Expanded(
                                child: Text(
                                  '${item.sparePartName} × '
                                  '${_formatNormQuantity(item.quantity)}',
                                  style: tt.bodyMedium
                                      ?.copyWith(color: cs.onSurfaceVariant),
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ],
                ),
              ),
              if (selected) ...[
                const SizedBox(width: AppConstants.spacingSM),
                Icon(Icons.check_circle_rounded, color: cs.primary, size: 20),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Колёса часов и минут — мобильный аналог `TimeWheelPicker` из админки.
class _TimeWheelSheet extends StatefulWidget {
  final TimeOfDay initial;

  const _TimeWheelSheet({required this.initial});

  @override
  State<_TimeWheelSheet> createState() => _TimeWheelSheetState();
}

class _TimeWheelSheetState extends State<_TimeWheelSheet> {
  late int _hour = widget.initial.hour;
  late int _minute = widget.initial.minute;

  late final FixedExtentScrollController _hourController =
      FixedExtentScrollController(initialItem: _hour);
  late final FixedExtentScrollController _minuteController =
      FixedExtentScrollController(initialItem: _minute);

  @override
  void dispose() {
    _hourController.dispose();
    _minuteController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    // Та же рамка, что у календаря: подпись, содержимое в панели с обводкой,
    // «Готово» липкой строкой снизу. Лист времени и лист даты должны
    // выглядеть одинаково — их открывают из соседних полей.
    return SheetFrame(
      onDone: () => Navigator.of(context).pop(
        TimeOfDay(hour: _hour, minute: _minute),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            RepairStrings.timeSheetTitle,
            style: tt.bodySmall?.copyWith(
              color: cs.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: AppConstants.spacingSM),
          Container(
            padding: const EdgeInsets.all(AppConstants.spacingMD),
            decoration: BoxDecoration(
              color: cs.surfaceContainerLowest,
              borderRadius: BorderRadius.circular(AppConstants.radiusMD),
              border: Border.all(color: cs.outlineVariant),
            ),
            child: SizedBox(
              height: 176,
              child: Stack(
                children: [
                  // Подсветка выбранной строки — как рамка выбора в админке.
                  Center(
                    child: Container(
                      height: 40,
                      decoration: BoxDecoration(
                        color: cs.surfaceContainerHigh,
                        borderRadius:
                            BorderRadius.circular(AppConstants.radiusSM),
                      ),
                    ),
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      _Wheel(
                        controller: _hourController,
                        count: 24,
                        onChanged: (value) => setState(() => _hour = value),
                      ),
                      Text(':', style: tt.titleLarge),
                      _Wheel(
                        controller: _minuteController,
                        count: 60,
                        onChanged: (value) => setState(() => _minute = value),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Wheel extends StatelessWidget {
  final FixedExtentScrollController controller;
  final int count;
  final ValueChanged<int> onChanged;

  const _Wheel({
    required this.controller,
    required this.count,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    return SizedBox(
      width: 72,
      child: ListWheelScrollView.useDelegate(
        controller: controller,
        itemExtent: 40,
        physics: const FixedExtentScrollPhysics(),
        overAndUnderCenterOpacity: 0.4,
        onSelectedItemChanged: onChanged,
        childDelegate: ListWheelChildBuilderDelegate(
          childCount: count,
          builder: (context, index) => Center(
            child: Text(
              index.toString().padLeft(2, '0'),
              style: tt.titleLarge?.copyWith(
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Плановое количество без хвоста: «2», а не «2.0». Сервер отдаёт
/// `Numeric(14, 4)`, и «2.0000» в списке норм читать неудобно.
String _formatNormQuantity(double value) {
  if (value == value.roundToDouble()) return value.toInt().toString();
  return value.toString();
}

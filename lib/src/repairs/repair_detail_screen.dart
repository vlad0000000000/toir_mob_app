import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';

import '../../global_state.dart';
import '../../strings.dart';
// Импорт библиотеки целиком, а не part-файла: ensureSparePartsLoaded
// объявлен в extension DataProviderSync и виден только через data_provider.dart.
import '../data/data_provider.dart';
import '../data/pending_repair_swap_coordinator.dart';
import '../data/repair_photo_files.dart';
import '../design/app_constants.dart';
import '../design/app_theme.dart';
import '../widgets/app_bottom_sheet.dart';
import '../widgets/app_svg_icon.dart';
import '../widgets/component_path_text.dart';
import '../exceptions/app_exceptions.dart';
import '../http/api.dart';
import '../model/pending_repair.dart';
import '../model/pending_repair_update.dart';
import '../model/repair.dart';
import '../model/repair_conflict.dart';
import '../utils/go_router_ext.dart';
import '../utils/idempotency_key.dart';
import '../utils/offline_error.dart';
import '../utils/photo_downscale.dart';
import '../utils/photo_validation.dart';
import '../widgets/empty_state.dart';
import '../widgets/info_dialog.dart';
import '../widgets/no_access.dart';
import '../widgets/session_sign_out_hold.dart';
import '../widgets/spare_part_consumption.dart';
import '../qr/inspection_camera_draft.dart';
import 'equipment_component_picker.dart';
import 'repair_access.dart';
import 'repair_camera_draft.dart';
import 'repair_clipboard.dart';
import 'repair_delete_dialog.dart';
import 'repair_edit_base.dart';
import 'repair_error_messages.dart';
import 'repair_status_pill.dart';
import 'spare_part_picker_sheet.dart';
import '../utils/company_time.dart';

/// Карточка ремонта — основной рабочий экран обходчика.
///
/// Собран по макету «Рисунок 5» из отчёта: паспорт оборудования, детали в две
/// колонки, комментарий со счётчиком, блок фактического расхода со счётчиками
/// и липкая панель «Сохранить» / «Отправить».
///
/// Редактируется только в статусе «Открыт»: сервер отклоняет правки ремонта,
/// уже отправленного на рассмотрение, поэтому и UI переходит в режим чтения.
///
/// Всегда перечитывает ремонт с сервера — в списке приходит урезанный
/// `RepairListSchema` без комментария, расхода и фотографий. Без связи
/// откатывается на офлайн-кэш активных ремонтов и накладывает поверх
/// неотправленную правку, если она есть.
class RepairDetailScreen extends StatefulWidget {
  final String repairUuid;
  final Repair? initial;

  /// Карточка открыта по локальному черновику: серверной записи ещё нет.
  /// Тогда [repairUuid] пуст, а всё, что обходчик заполнит, сохраняется
  /// обратно в очередь (п. 4.5.1 отчёта).
  final String? draftLocalId;

  const RepairDetailScreen({
    super.key,
    required this.repairUuid,
    this.initial,
    this.draftLocalId,
  });

  @override
  State<RepairDetailScreen> createState() => _RepairDetailScreenState();
}

class _RepairDetailScreenState extends State<RepairDetailScreen>
    with HoldsSessionSignOut<RepairDetailScreen> {
  static const int _commentLimit = 2000;

  /// Сколько времени тот же самый текст считается уже показанным. Чуть больше
  /// времени жизни плашки: пока обходчик её читает, повтор не нужен.
  static const Duration _snackRepeatWindow = Duration(seconds: 5);

  final _commentController = TextEditingController();

  Repair? _repair;
  List<RepairConsumption> _consumptions = [];
  bool _isLoading = true;
  bool _failed = false;

  /// Сервер ответил, что ремонт обходчику больше не виден
  /// ([isRepairOutOfScope]).
  bool _outOfScope = false;
  bool _isSaving = false;
  bool _isClaiming = false;
  bool _isPhotoBusy = false;

  /// Идёт действие из блока «Не отправлено»: перенос, повтор или удаление.
  bool _isUnsentBusy = false;

  /// Идёт именно сетевой повтор из блока «Не отправлено» (показываем спиннер
  /// на основной кнопке блока и удерживаем неизменяемый снимок записи до
  /// ответа сервера, чтобы не мигали плашка причины и блок 412).
  bool _isUnsentRetrying = false;
  PendingRepair? _frozenUnsentDraft;
  PendingRepairUpdate? _frozenUnsentUpdate;

  void _beginUnsentBusy({
    bool retrying = false,
    PendingRepair? draft,
    PendingRepairUpdate? update,
  }) {
    setState(() {
      _isUnsentBusy = true;
      _isUnsentRetrying = retrying;
      _frozenUnsentDraft = retrying ? draft : null;
      _frozenUnsentUpdate = retrying ? update : null;
    });
  }

  void _endUnsentBusy([VoidCallback? extra]) {
    if (!mounted) return;
    setState(() {
      _isUnsentBusy = false;
      _isUnsentRetrying = false;
      _frozenUnsentDraft = null;
      _frozenUnsentUpdate = null;
      extra?.call();
    });
  }

  /// ETag и состояние ремонта, которые видит обходчик, — для `If-Match`
  /// (бэкенд `d22727e`, решение 22.11). Берутся при загрузке карточки со
  /// связью ([_refreshEditBase]); `null` — без связи или сервер прошлой
  /// версии: правка уйдёт без `If-Match`, как раньше.
  RepairEditBase? _editBase;

  /// Версия ремонта, из которой заполнена форма. С ней сверяется ETag перед
  /// сохранением ([_send]): обновление карточки с правками в форме меняет
  /// [_repair] на свежую версию, а поля оставляет прежними — и ETag свежей
  /// версии вернул бы на сервер старые значения полей, которых обходчик не
  /// трогал.
  Repair? _formSource;

  /// Номер последнего запроса ETag ([_refreshEditBase]): ответ более раннего,
  /// пришедший позже, не затирает свежий.
  int _editBaseSeq = 0;

  /// Номер последнего завершённого (или отменённого) запроса ETag: меньше
  /// [_editBaseSeq] — запрос ещё летит.
  int _editBaseDoneSeq = 0;

  bool get _editBaseInFlight => _editBaseDoneSeq < _editBaseSeq;

  /// [_editBase] ушёл в правку очереди ([_queueUpdate]). Очередь её отправит —
  /// и ремонт изменится нашей же правкой, а ETag в карточке останется
  /// прежним. Поэтому следующая онлайн-отправка без правки в очереди сначала
  /// берёт ETag заново.
  bool _editBaseSpent = false;

  /// Правка, которую карточка последней положила в очередь, — с ней сверяется
  /// ETag после её отправки ([_refreshEditBase]).
  PendingRepairUpdate? _spentEdit;

  /// Перезагрузки подряд из-за ETag другой версии ([_refreshEditBase]).
  int _baseReloads = 0;

  /// Завершится, когда ETag карточки загружен (или загрузить не вышло):
  /// онлайн-сохранение ждёт его, иначе быстрое «Сохранить» ушло бы без
  /// `If-Match` ([_send]).
  Future<void>? _baseReady;

  /// Обходчик что-то менял в форме с момента последней загрузки с сервера.
  bool _userEdited = false;

  /// Текущая первичная загрузка карточки ремонта с сервера.
  Future<void>? _initialLoadFuture;

  @override
  void initState() {
    super.initState();
    if (_isDraft) {
      // У черновика нет ни серверной карточки, ни правок в очереди: он сам и
      // есть всё состояние. Грузить нечего.
      _applyRepair(_draftRepair());
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _restoreRepairCameraDraftIfNeeded();
      });
      return;
    }
    // Рисуем сразу то, что уже есть: переданный из списка объект, а если его
    // не передали — запись из офлайн-кэша. Кэш читался и раньше, но только в
    // `catch` у [_load], то есть уже **после** отказа сети: без связи экран
    // висел со спиннером все 15 секунд таймаута и лишь потом показывал ремонт,
    // который всё это время лежал в Hive. Теперь запрос к серверу лишь
    // обновляет уже показанную карточку.
    _applyRepair(widget.initial ?? _cachedRepair());
    // Неотправленную правку накладываем сразу: если она есть, форма должна
    // открыться с цифрами обходчика, а не с серверными.
    _applyPendingUpdate();
    _initialLoadFuture = _load();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _restoreRepairCameraDraftIfNeeded();
    });
    // Каталог ЗИП нужен здесь для подбора позиций и остатков в расходе, а в
    // общей синхронизации его больше нет. В карточку попадают и напрямую —
    // из уведомления или после скана, минуя список ремонтов, — поэтому
    // подстраховываемся и тут. Экран загрузки не ждёт.
    GlobalState.dataProvider.ensureSparePartsLoaded();
  }

  /// Идентификатор текущего черновика в очереди: при пересоздании черновика
  /// на всё оборудование меняется на месте без `pushReplacement`, чтобы не
  /// завершать преждевременно `await push(...)` у вызывающего экрана.
  late String? _draftLocalId = widget.draftLocalId;

  @override
  void didUpdateWidget(covariant RepairDetailScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.draftLocalId != oldWidget.draftLocalId) {
      _draftLocalId = widget.draftLocalId;
    }
  }

  bool get _isDraft => _draftLocalId != null;

  PendingRepair? get _draft {
    final id = _draftLocalId;
    if (id == null || id.isEmpty) return null;
    final provider = GlobalState.dataProvider;
    final draft = provider.pendingRepairBox.get(id);
    if (draft == null || provider.isSupersededDraft(draft)) return null;
    return draft;
  }

  /// Незавершённый черновик, который уже создал этот серверный ремонт
  /// (`serverUuid == widget.repairUuid`), но ещё не доставил фото или перевод
  /// «На рассмотрении» (в том числе после отказа сервера).
  PendingRepair? get _linkedDraft {
    if (_isDraft || widget.repairUuid.isEmpty) return null;
    return GlobalState.dataProvider.draftForRepair(widget.repairUuid);
  }

  /// Активный черновик этой карточки: открытый черновик либо привязанный к
  /// этому серверному ремонту незавершённый черновик создания.
  PendingRepair? get _activeDraft => _draft ?? _linkedDraft;

  Repair? _draftRepair() {
    final draft = _draft;
    if (draft == null) return null;
    final user = GlobalState.authUser;
    return draft.toRepair(
      responsibleUuid: user?.uuid,
      responsibleName: user?.username,
    );
  }

  @override
  void dispose() {
    _commentController.dispose();
    super.dispose();
  }

  /// Кладёт серверную версию ремонта в состояние экрана и сбрасывает форму —
  /// после сохранения или перезагрузки правки считаются принятыми.
  void _applyRepair(Repair? repair) {
    _repair = repair;
    _formSource = repair;
    _userEdited = false;
    if (repair == null) return;
    _commentController.text = repair.comment ?? '';
    _consumptions = List<RepairConsumption>.from(repair.actualConsumptions);
  }

  /// Отмечает, что обходчик трогал форму. Проверяется **после** ответа
  /// сервера, а не до запроса: иначе набранное, пока запрос был в полёте,
  /// затиралось бы ответом.
  void _markEdited() {
    _userEdited = true;
  }

  /// Правки доступны только по открытому ремонту, у которого обходчик —
  /// личный ответственный.
  ///
  /// Назначенный на должность и ещё никем не взятый ремонт сервер теперь
  /// разрешает только смотреть: менять его может лишь тот, кто уже указан
  /// ответственным (`_walker_can_modify_repair`). Раньше поля были активны, а
  /// кнопки «Сохранить» всё равно не было — правки просто пропадали. Теперь
  /// карточка сразу показывает, что сначала надо взять ремонт в работу.
  ///
  /// Плюс подробности ремонта должны быть на руках ([_detailsMissing]), и в
  /// блоке «Не отправлено» не должна идти операция замены/переноса
  /// ([_isUnsentBusy]), иначе ввод потеряется после её завершения.
  /// Форму можно править. Пока идёт «Сохранить» — нельзя (ревью 01.12.2026):
  /// ответ кладёт в форму отправленную версию, и дописанное за время запроса
  /// молча пропало бы.
  bool get _editable =>
      _workAllowed && !_detailsMissing && !_isUnsentBusy && !_isSaving;

  /// Работа над ремонтом разрешена по статусу, исполнителю и роли — без
  /// оглядки на то, загружены ли подробности. Решает, есть ли у карточки
  /// панель «Сохранить» / «Отправить» и плашка о запрете.
  bool get _workAllowed {
    final repair = _repair;
    if (repair == null) return false;
    // Черновик, который обходчик уже отправил, правке не подлежит: очередь
    // отправит его при первой связи вместе со всем содержимым, и правка
    // после нажатия «Отправить» уехала бы незаметно для самого обходчика.
    // Разблокировать можно, отменив отправку, — см. [_cancelSubmit].
    if (_submittedDraft) return false;
    // Сервер ответил, что ремонт обходчику больше не виден: любая правка
    // упрётся в тот же отказ. Смотреть, копировать и удалять накопленное
    // можно — это блок «Не отправлено», он от правки не зависит.
    if (_outOfScope) return false;
    return repair.isOpen && !repair.isUnassigned && _workBlock == null;
  }

  /// Расход можно указывать: роль даёт доступ к ЗИП. Без него каталог пуст
  /// (сервер отдаёт его пустым), и добавить позицию не из чего.
  bool get _canEditConsumption =>
      GlobalState.dataProvider.sectionAccess.spareParts;

  /// Почему открытый назначенный ремонт этому обходчику не править — по
  /// роли, а не по статусу. `null` — править можно.
  ///
  /// Сервер разрешает работу над ремонтом только его исполнителю и только с
  /// правом `repair.execute`. Чужой ремонт в списке бывает: роль с правом
  /// «Ремонты всех исполнителей» видит ремонты коллег своего направления.
  /// Решает подсказка сервера `allowed_actions`, без неё — право и
  /// исполнитель ([repairWorkBlock]).
  String? get _workBlock {
    final repair = _repair;
    if (repair == null) return null;
    return switch (repairWorkBlock(
      repair,
      roleCanWork: GlobalState.dataProvider.sectionAccess.repairWork,
      myUuid: GlobalState.authUser?.uuid ?? '',
    )) {
      RepairWorkBlock.noAccess => RepairCardStrings.lockedNoAccess,
      RepairWorkBlock.notMine => RepairCardStrings.lockedNotMine,
      null => null,
    };
  }

  /// Показан ремонт без подробностей (из списка или кэша): комментарий, фото
  /// и расход неизвестны. Править такую карточку нельзя — правка уходит
  /// целиком, и пустые поля заменили бы на сервере сохранённый комментарий и
  /// расход. Карточка заперта, пока подробности не придут; без связи —
  /// плашка с предложением потянуть вниз.
  ///
  /// Неотправленная правка обходчика — исключение: в форме его собственные
  /// значения, а не пустые поля списка.
  bool get _detailsMissing {
    final repair = _repair;
    return !_isDraft &&
        repair != null &&
        !repair.detailsLoaded &&
        _pendingUpdate == null;
  }

  /// Подробности ещё грузятся: вместо комментария, фото и расхода —
  /// индикатор загрузки (замечание 12).
  bool get _detailsPending => _isLoading && _detailsMissing;

  /// Черновик помечен к отправке и ждёт связи.
  bool get _submittedDraft => _activeDraft?.submitForReview ?? false;

  /// Оборудование запланированного [repair] уже «В ремонте» — по другому
  /// ремонту: сам запланированный оборудование не держит, поэтому любой
  /// признак занятости — от другого ремонта.
  static bool _equipmentBusyByOther(Repair repair) =>
      GlobalState.dataProvider.isEquipmentHeldByRepair(repair.equipmentUuid);

  /// Кнопка «Сохранить» активна только при реальных изменениях — так обходчик
  /// видит, есть ли неотправленное.
  bool get _hasChanges {
    final repair = _repair;
    if (repair == null) return false;
    if (_commentController.text.trim() != (repair.comment ?? '').trim()) {
      return true;
    }
    if (_consumptions.length != repair.actualConsumptions.length) return true;
    for (final item in _consumptions) {
      RepairConsumption? original;
      for (final candidate in repair.actualConsumptions) {
        if (candidate.sparePartUuid == item.sparePartUuid) {
          original = candidate;
          break;
        }
      }
      if (original == null || original.quantity != item.quantity) return true;
    }
    return false;
  }

  int get _overNormCount => _consumptions
      .where((item) =>
          item.normQuantity != null && item.quantity > item.normQuantity!)
      .length;

  Future<void> _load() async {
    // Черновик перечитывать неоткуда — обновляем из очереди и выходим.
    if (_isDraft) {
      if (!mounted) return;
      // Черновик ещё отправляется прямым `POST` с формы создания: пока ответа
      // нет, править его нельзя — итог запроса стёр бы такие правки. Ждём и
      // открываем то, во что он превратился.
      final draftId = _draftLocalId ?? '';
      final submitting =
          GlobalState.dataProvider.directRepairSubmitDone(draftId);
      if (submitting != null) {
        // Без карточки: вместо формы — индикатор загрузки, править нечего.
        setState(() {
          _isLoading = true;
          _repair = null;
        });
        await submitting;
        if (!mounted) return;
        final provider = GlobalState.dataProvider;
        final serverUuid = provider.completedDraftServerUuid(draftId) ??
            provider.pendingRepairBox.get(draftId)?.serverUuid;
        if (serverUuid != null && serverUuid.isNotEmpty) {
          GoRouter.of(context).pushReplacement(
            '/repairs/$serverUuid',
            extra: provider.repairBox.get(serverUuid),
          );
          return;
        }
      }
      setState(() {
        _isLoading = false;
        _repair = _draftRepair();
      });
      return;
    }
    setState(() {
      _isLoading = true;
      _failed = false;
      _outOfScope = false;
    });
    // ETag карточки готов, когда завершится вся загрузка вместе с ним
    // ([_baseReady]): онлайн-сохранение до этого ушло бы без `If-Match`.
    // Прежнее ожидание — до замены: форма с правками останется той версии,
    // и её ETag (может, ещё не пришедший) по-прежнему нужен сохранению.
    final previousReady = _baseReady;
    final ready = Completer<void>();
    _baseReady = ready.future;
    void baseDone() {
      if (!ready.isCompleted) ready.complete();
    }

    // Форму не перезаполняем (правки обходчика или нет ответа) — готовность
    // та же, что у ETag прежней версии, а не «сразу».
    void keepPreviousBase() {
      if (previousReady == null) {
        baseDone();
      } else {
        unawaited(previousReady.whenComplete(baseDone));
      }
    }

    // Поколение кэша — до запроса, см. [DataProvider.upsertRepair].
    final generation = GlobalState.dataProvider.cacheGeneration;
    final requestSeq = GlobalState.dataProvider.beginRepairRequest();
    try {
      final repair = await API().getRepair(widget.repairUuid);
      // Карточку — в кэш целиком: список ремонтов комментария, расхода и фото
      // не отдаёт, и без этого каждое открытие начиналось бы с неполной
      // карточки и перерисовывалось ответом (замечание 12, 09.11.2026).
      // Проход синхронизации подробности не затирает (`withDetailsFrom`), так
      // что следующее открытие — сразу полное, в том числе без связи.
      await GlobalState.dataProvider.upsertRepair(
        repair,
        generation: generation,
        requestSeq: requestSeq,
      );
      // Основа правки — то, что обходчик сейчас увидит (решение 22.11). Форму
      // с его правками перечитанные данные не трогают (ниже) — тогда и ETag
      // остаётся прежним: правки сделаны поверх старой версии, и новый ETag
      // молча затёр бы то, что за это время поменяли на сервере.
      if (!_userEdited) {
        unawaited(_refreshEditBase(shown: repair).whenComplete(baseDone));
      } else {
        keepPreviousBase();
      }
      if (!mounted) return;
      setState(() {
        // Заполненную форму серверными данными не перетираем. Признак
        // «трогали форму» и сами значения снимаем здесь, после ответа:
        // обходчик мог начать печатать, пока запрос летел.
        final keepLocalEdits = _userEdited;
        final localComment = _commentController.text;
        final localConsumptions = _consumptions;
        final localSource = _formSource;

        _applyRepair(repair);
        if (keepLocalEdits) {
          _commentController.text = localComment;
          _consumptions = localConsumptions;
          _userEdited = true;
          // Поля — прежней версии, значит и сверять ETag с ней.
          _formSource = localSource;
        }
        _isLoading = false;
      });
    } catch (e) {
      keepPreviousBase();
      if (!mounted) return;
      // Без связи показываем карточку из офлайн-кэша, а не пустой экран с
      // ошибкой: активные ремонты там лежат целиком, и обходчик в цеху
      // должен видеть ремонт и заполнять расход, а не упираться в «нет сети».
      final cached = _cachedRepair();
      setState(() {
        _isLoading = false;
        // Ремонт ушёл из области обходчика — передан другому или доступ
        // изменился. Не путаем с отсутствием связи: показывать сохранённую
        // карточку как «данные не загрузились» значило бы звать к работе
        // над ремонтом, которую сервер уже не примет.
        _outOfScope = isRepairOutOfScope(e);
        // Ремонта нет и в кэше (удалён на сервере, передан другому), а
        // неотправленная правка к нему есть — показываем ремонт по ней:
        // иначе правку было бы не открыть и не удалить, а синхронизация
        // вечно говорила бы «Не все ремонты отправлены».
        final fallback = cached ?? _pendingUpdate?.toRepair();
        if (fallback != null && !_userEdited) {
          final previousSource = _formSource;
          _applyRepair(fallback);
          // Форма теперь из кэша, а ETag — прежней загруженной версии. Кэш
          // мог успеть обновиться синхронизацией: другая версия — основа
          // «неизвестна», и перед сохранением ETag загрузится заново
          // (иначе лишний вопрос «Ремонт изменили»).
          // И когда ETag ещё грузится: пришёл бы ETag прежней версии при
          // форме из кэша новой.
          if (previousSource != null &&
              (_editBase != null || _editBaseInFlight) &&
              !sameEditableFields(previousSource, fallback)) {
            _setEditBase((etag: unknownBaseEtag, state: ''));
          }
          _applyPendingUpdate();
        } else if (fallback != null) {
          _repair = fallback;
        } else {
          _failed = true;
        }
      });
    }
  }

  /// Перезагрузка, которую обходчик запустил сам: свайп вниз или «Повторить
  /// загрузку». Отметку «сервер недоступен» забываем, как у «Повторить
  /// отправку»: связь могла только что вернуться, и без этого запрос
  /// получал бы мгновенный отказ по памяти о прошлой неудаче.
  Future<void> _reloadByUser() {
    API.retryConnectionNow();
    return _load();
  }

  Repair? _cachedRepair() {
    for (final repair in GlobalState.dataProvider.repairs) {
      if (repair.uuid == widget.repairUuid) return repair;
    }
    return null;
  }

  /// Накладывает на форму неотправленную правку, если она есть: обходчик
  /// должен видеть **свои** цифры, а не серверные, пока правка не уехала.
  void _applyPendingUpdate() {
    final update = GlobalState.dataProvider.pendingUpdateFor(widget.repairUuid);
    // Запись `photosOnly` держит только снимки, а не правку комментария или
    // расхода — подменять ею серверные поля формы нельзя.
    if (update == null || update.photosOnly) return;
    _commentController.text = update.comment;
    _consumptions = List<RepairConsumption>.from(update.consumptions);
    // Неотправленная правка — это и есть «форма расходится с сервером».
    // Без этого признака ответ _load затёр бы её серверными значениями.
    _userEdited = true;
  }

  // ── действия ──────────────────────────────────────────────────────────

  /// Берёт ETag и состояние ремонта для `If-Match` (`edit-state`, бэкенд
  /// `d22727e`). Не вышло — правка уйдёт без него, как раньше: ничего не
  /// ломается, пропадает только проверка «ремонт изменили».
  ///
  /// Пишет только ответ последнего запроса: запрос из [_load] мог уйти до
  /// сохранения, а вернуться после него — со старым ETag.
  ///
  /// ETag приходит отдельным запросом, и ремонт мог измениться между ним и
  /// загрузкой карточки. Поэтому он принимается, только если его состояние
  /// совпадает с тем, что обходчик видит: [shown] — ремонт в карточке,
  /// [sentEdit] — правка, которую очередь уже отправила (`_editBaseSpent`).
  /// Не совпало — форма без правок перезагружается (не больше двух раз
  /// подряд), а с правками основа помечается неизвестной ([unknownBaseEtag]):
  /// сохранение получит 412 и покажет, что на сервере.
  ///
  /// Загрузить ETag не вышло (нет связи, 5xx) — основа тоже «неизвестна»:
  /// сброс в `null` отправил бы правку без `If-Match`. Без `If-Match` правка
  /// уходит, только если сервер `edit-state` не знает (прошлая версия) или
  /// ответил без ETag. [allowReload] — можно ли перезагрузить форму при
  /// чужой версии (нельзя посреди сохранения).
  Future<void> _refreshEditBase({
    Repair? shown,
    PendingRepairUpdate? sentEdit,
    bool allowReload = true,
  }) {
    final future = _fetchEditBase(
      shown: shown,
      sentEdit: sentEdit,
      allowReload: allowReload,
    );
    _baseReady = future;
    return future;
  }

  Future<void> _fetchEditBase({
    Repair? shown,
    PendingRepairUpdate? sentEdit,
    required bool allowReload,
  }) async {
    final seq = ++_editBaseSeq;
    RepairEditBase? base;
    var failed = false;
    var unsupported = false;
    try {
      base = await API().getRepairEditState(widget.repairUuid);
    } catch (error) {
      base = null;
      unsupported = isEditStateUnsupported(error);
      failed = !unsupported;
    }
    if (seq > _editBaseDoneSeq) _editBaseDoneSeq = seq;
    if (!mounted || seq != _editBaseSeq) return;
    // Если сервер поддерживает `edit-state` (200), но не отдал сильный ETag
    // (например, прокси ослабил `ETag` в `W/...` без `X-Edit-ETag`), версию
    // считаем неизвестной: защищённую запись без `If-Match` отправлять нельзя.
    if (failed || (!unsupported && base == null)) {
      _editBase = (etag: unknownBaseEtag, state: '');
      _editBaseSpent = false;
      return;
    }
    if (base != null) {
      final sentBaseComponent = sentEdit == null
          ? (valid: false, uuid: null)
          : parseEditStateComponentUuid(sentEdit.baseState);
      final sentTargetComponentUuid = sentBaseComponent.valid
          ? sentBaseComponent.uuid
          : (_formSource ?? _repair)?.targetComponentUuid;
      final matches = shown != null
          ? editStateMatchesRepair(base.state, shown)
          : sentEdit == null ||
              editStateMatchesSentEdit(
                base.state,
                sentComment: sentEdit.comment,
                sentConsumptions: sentEdit.consumptions,
                submitted: sentEdit.submitForReview,
                targetComponentUuid: sentTargetComponentUuid,
              );
      if (!matches) {
        _editBaseSpent = false;
        if (allowReload && shown != null && !_userEdited && _baseReloads < 2) {
          _baseReloads++;
          _editBase = null;
          unawaited(_load());
          return;
        }
        _editBase = (etag: unknownBaseEtag, state: '');
        return;
      }
      _baseReloads = 0;
    }
    _editBase = base;
    _editBaseSpent = false;
  }

  /// Ставит ETag, известный без запроса (из ответа 412); идущие запросы
  /// [_refreshEditBase] его уже не затрут.
  void _setEditBase(RepairEditBase base) {
    _editBaseSeq++;
    // Запрос, который ещё летит, этим отменён — его ответ не запишется.
    _editBaseDoneSeq = _editBaseSeq;
    _editBase = base;
    _editBaseSpent = false;
  }

  /// ETag и состояние, на которых держится правка: у правки в очереди — её
  /// собственные (созданная без связи — без них), иначе — загруженные с
  /// карточкой.
  ({String? etag, String? state}) _baseForEdit() {
    final existing = _pendingUpdate;
    switch (_baseSource()) {
      case EditBaseSource.card:
        return (etag: _editBase?.etag, state: _editBase?.state);
      // После 412 обходчик видел блок «Сейчас на сервере» — «Сохранить» и
      // «Отправить» идут поверх этого состояния, а не снова в тот же отказ.
      case EditBaseSource.serverConflict:
        return (etag: existing!.serverEtag, state: existing.serverState);
      case EditBaseSource.queued:
        return (etag: existing!.baseEtag, state: existing.baseState);
      // Правка, сделанная без связи, — без `If-Match`, как раньше.
      case EditBaseSource.none:
        return (etag: null, state: null);
    }
  }

  /// Откуда сейчас брать основу правки ([editBaseSource]).
  EditBaseSource _baseSource() => editBaseSource(
        queued: _pendingUpdate,
        formSource: _formSource ?? _repair,
      );

  static String? _statusOf(Map<String, dynamic> state) {
    final status = state['status'];
    return status is String ? status : null;
  }

  Future<void> _save() async {
    await _send(submitForReview: false);
  }

  /// Проверяет локальные снимки черновика/правки перед отправкой ремонта на
  /// рассмотрение, чтобы битый или потерянный файл не попал в очередь с отказом.
  Future<String?> _validatePendingPhotosBeforeSubmit() async {
    final draft = _activeDraft;
    final pending = _pendingUpdate;
    final photoErrors = <String, String>{
      ...?draft?.photoErrors,
      ...?pending?.photoErrors,
    };
    if (photoErrors.isNotEmpty) {
      if (_submittedDraft) {
        return '${RepairCardStrings.submittedPhotoErrorHint} '
            '(${photoErrors.values.first})';
      }
      return 'Удалите или переснимите проблемные фото перед отправкой: '
          '${photoErrors.values.first}';
    }
    final photoPaths = <String>[
      ...?draft?.photoPaths,
      for (final path in pending?.photoPaths ?? const <String>[])
        if (draft == null || !draft.photoPaths.contains(path)) path,
    ];
    for (var i = 0; i < photoPaths.length; i++) {
      final read = await RepairPhotoFiles.readForUpload(photoPaths[i]);
      if (read.status == PhotoReadStatus.missing) {
        return 'Один из прикреплённых снимков не найден на устройстве — '
            'удалите его или снимите заново.';
      }
      if (read.status == PhotoReadStatus.ioError || read.bytes == null) {
        return 'Не удалось прочитать прикреплённый снимок ${i + 1} — '
            'попробуйте ещё раз или переснимите его.';
      }
      final err = validatePhotoBytes(read.bytes!);
      if (err != null) {
        return 'Снимок ${i + 1}: $err';
      }
    }
    return null;
  }

  Future<void> _submit() async {
    final photoError = await _validatePendingPhotosBeforeSubmit();
    if (!mounted) return;
    if (photoError != null) {
      _showSnack(message: photoError, ok: false);
      return;
    }
    final confirmed = await _confirmSubmit();
    if (confirmed != true) return;
    await _send(submitForReview: true);
  }

  /// Карточку всё ещё можно править — проверка **после** ожидания:
  /// подтверждения, камеры, выбора файла. Пока обходчик был в диалоге,
  /// [_load] мог получить отказ «нет доступа»: экран под диалогом уже
  /// заперт, но сам диалог остался, и без этой проверки подтверждённое
  /// ушло бы на сервер или — без связи — новой правкой в очередь.
  bool _stillEditable() {
    if (_editable) return true;
    if (_outOfScope && mounted) {
      _showSnack(message: RepairCardStrings.outOfScopeAction, ok: false);
    }
    return false;
  }

  /// [rebased] — повтор после 412, где сдвинулось одно время изменения
  /// ([isSameRepairEditState]): второй раз так же не повторяем.
  Future<void> _send({
    required bool submitForReview,
    bool rebased = false,
  }) async {
    final repair = _repair;
    if (repair == null || _isSaving || _isPhotoBusy) return;
    if (!_stillEditable()) return;
    // Чья правка — в момент нажатия, до первого ожидания (ревью 01.12.2026):
    // принудительный выход и вход другого за время ожидания ETag или запроса
    // не должны сделать правку чужой или задеть правку вошедшего.
    final stamp = GlobalState.dataProvider.queueStamp();
    // Черновик никуда не отправляем: правки ложатся обратно в очередь, а
    // очередь сама решит порядок — создание, фото, потом статус.
    if (_isDraft) {
      await _saveDraft(submitForReview: submitForReview);
      return;
    }
    // В форме расход (из неотправленной правки), а права на ЗИП уже нет:
    // без расхода отправить — потерять его, с расходом — сервер откажет во
    // всей правке. Кладём в очередь как есть: она пометит правку «нет
    // прав», блок «Не отправлено» её покажет, а уйдёт она сама, когда
    // доступ вернут ([SectionAccess.consumptionsBlocked]).
    final provider = GlobalState.dataProvider;
    // Блокируем только локально изменённый расход без права ЗИП: если расход
    // уже лежал на сервере и пользователь его не трогал (менял только
    // комментарий), `PATCH` уйдёт без поля `actual_consumptions`, не затрагивая
    // серверный расход.
    if (provider.sectionAccess.consumptionsBlocked(_consumptions) &&
        !Repair.sameConsumptions(_consumptions, repair.actualConsumptions)) {
      await _queueUpdate(
          submitForReview: submitForReview, clearRejection: true);
      await provider.syncPendingRepairUpdatesFresh();
      if (!mounted) return;
      setState(() {});
      _showSnack(message: repairNoRightsMessage, ok: false);
      return;
    }
    setState(() => _isSaving = true);
    try {
      // ETag карточки ещё грузится (открыли, взяли, сохранили) — ждём его, а
      // не шлём правку без `If-Match`. Не дольше трёх перезагрузок подряд. До
      // того, как собрано тело: оно должно быть из формы на момент отправки.
      for (var i = 0; i < 3; i++) {
        final ready = _baseReady;
        // Ждём, только если основа — карточки: пустая очередь или запись, где
        // остались одни снимки (после онлайн-сохранения, пока ETag грузится).
        if (ready == null || _baseSource() != EditBaseSource.card) break;
        await ready;
        if (identical(ready, _baseReady)) break;
      }
      if (!mounted) return;
      // ETag карточки ушёл в правку, которую очередь уже отправила, — ремонт
      // изменился нашей же правкой: берём ETag заново, иначе 412 на своё.
      if (_pendingUpdate == null && _editBaseSpent) {
        await _refreshEditBase(sentEdit: _spentEdit, allowReload: false);
      }
      // ETag не загрузился (временная ошибка) — ещё одна попытка, сверяясь с
      // ремонтом, по которому заполнена форма. Не вышло и сейчас — правка уйдёт
      // с «неизвестной» основой: сервер ответит 412, и обходчик увидит, что на
      // сервере, а введённое останется в «Не отправлено».
      final shownRepair = _formSource;
      if (_baseSource() == EditBaseSource.card &&
          _editBase?.etag == unknownBaseEtag &&
          shownRepair != null) {
        await _refreshEditBase(shown: shownRepair, allowReload: false);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _isSaving = false);
      _showSnack(message: _messageOf(e), ok: false);
      return;
    }
    if (!mounted) return;
    // На рассмотрение, а снимки правки ещё не ушли (ревью 01.12.2026):
    // прямой PATCH перевёл бы ремонт на рассмотрение раньше кадров, и сервер
    // их уже не принял бы. Отдаём очереди — она отправит сначала снимки,
    // потом поля и статус ([isReadyForPatch]). После ожидания ETag: правка
    // в очереди должна лечь с основой карточки.
    final queued = _pendingUpdate;
    if (submitForReview && queued != null && queued.hasPhotoWork) {
      try {
        await _queueUpdate(submitForReview: true, clearRejection: true);
        await provider.syncPendingRepairUpdatesFresh();
      } catch (e) {
        if (!mounted) return;
        setState(() => _isSaving = false);
        _showSnack(message: _messageOf(e), ok: false);
        return;
      }
      if (!mounted) return;
      final left = _pendingUpdate;
      setState(() => _isSaving = false);
      if (left == null) {
        _showSnack(message: RepairCardStrings.submitted, ok: true);
        _load();
      } else if (!left.isRejected) {
        _showSnack(
          message: RepairCardStrings.queuedSubmitAfterPhotos,
          ok: true,
        );
      }
      // Отказ — причина в блоке «Не отправлено», который уже на экране.
      return;
    }
    // Поколение кэша — до запроса, см. [DataProvider.upsertRepair].
    final generation = GlobalState.dataProvider.cacheGeneration;
    final requestSeq = GlobalState.dataProvider.beginRepairRequest();
    // Ключ и тело — на это нажатие (бэкенд `81f644c`). Ответ не дошёл —
    // правка встаёт в очередь с ними же: если сервер её всё-таки принял,
    // повтор не применит её второй раз и не упрётся в «ремонт не открыт».
    // Тело — после всех ожиданий ETag, прямо перед отправкой: дописанное за
    // эти секунды должно уйти, а не затереться ответом сервера.
    final sent = (
      key: newIdempotencyKey(),
      body: repairUpdateBody(
        comment: _commentController.text.trim(),
        consumptions: GlobalState.dataProvider.sectionAccess
            .consumptionsToSend(_consumptions),
        submitForReview: submitForReview,
      ),
    );
    final base = _baseForEdit();
    // Правка — в очередь **до** запроса, с ключом и телом этого нажатия (ревью
    // 01.12.2026): погибни процесс или смени учётку во время запроса, её
    // довезёт очередь тем же ключом, и сервер не применит её дважды. Прежнее
    // состояние очереди — чтобы вернуть его при окончательном отказе.
    final before = provider.pendingUpdateFor(repair.uuid, stamp: stamp);
    try {
      await _queueUpdate(
        submitForReview: submitForReview,
        clearRejection: true,
        sent: sent,
        stamp: stamp,
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _isSaving = false);
      _showSnack(message: _messageOf(e), ok: false);
      return;
    }
    // Учётка сменилась, пока ждали ETag или писали очередь: прямой запрос
    // ушёл бы с токеном другого. Правка уже в очереди владельца — уйдёт с
    // его входом.
    if (provider.isStaleCacheGeneration(stamp.generation) ||
        provider.queueStamp().owner != stamp.owner) {
      if (mounted) setState(() => _isSaving = false);
      return;
    }
    try {
      final updated = await API().sendRepairUpdate(
        repair.uuid,
        sent.body,
        idempotencyKey: sent.key,
        ifMatch: base.etag,
      );
      await GlobalState.dataProvider.upsertRepair(
        updated,
        generation: generation,
        requestSeq: requestSeq,
      );
      // Ремонт изменился нашей же правкой — следующей нужен новый ETag, и
      // только той версии, что вернул сервер ([_refreshEditBase]).
      _editBase = null;
      unawaited(_refreshEditBase(shown: updated));
      // Поля уехали — но снимки уходят отдельными запросами, и их очередь
      // может быть ещё не разобрана. Удалить запись целиком значило бы стереть
      // файлы кадров, которые сервер ни разу не видел: `deletePendingRepairUpdate`
      // чистит и диск. Поэтому оставляем запись ровно с фотографической
      // работой, а всё остальное приводим к тому, что теперь на сервере.
      await _dropQueuedFieldsKeepingPhotos(
        updated,
        stamp: stamp,
        sentKey: sent.key,
      );
      if (!mounted) return;
      setState(() {
        _applyRepair(updated);
        _isSaving = false;
      });
      _showSnack(
        message: submitForReview
            ? RepairCardStrings.submitted
            : RepairCardStrings.saved,
        ok: true,
      );
    } catch (e) {
      if (!mounted) return;
      // Ремонт изменили после того, как обходчик открыл карточку (412,
      // бэкенд `d22727e`).
      if (e is StaleRevisionException) {
        final state = jsonEncode(e.current);
        // Сдвинулось только время изменения — отправляем на новый ETag
        // молча, один раз.
        if (!rebased && isSameRepairEditState(base.state, e.current)) {
          final existing = provider.pendingUpdateFor(repair.uuid, stamp: stamp);
          if (existing != null) {
            await GlobalState.dataProvider.savePendingRepairUpdate(
              existing.rebased(etag: e.currentEtag, state: state),
            );
          } else {
            _setEditBase((etag: e.currentEtag, state: state));
          }
          if (!mounted) return;
          setState(() => _isSaving = false);
          await _send(submitForReview: submitForReview, rebased: true);
          return;
        }
        // Правку не теряем и не отправляем молча поверх: в «Не отправлено»
        // с тем, что на сервере сейчас, — решает обходчик.
        await _queueUpdate(
          submitForReview: submitForReview,
          stale: e,
          stamp: stamp,
        );
        if (!mounted) return;
        setState(() => _isSaving = false);
        _showSnack(message: RepairCardStrings.changedOnServerSnack, ok: false);
        return;
      }
      // Связи нет — не теряем заполненное, кладём правку в очередь. Форму при
      // этом оставляем как есть: обходчик видит свои цифры, а не серверные.
      if (isRetryableRepairError(e)) {
        // Через общую точку: иначе снятые офлайн снимки, уже лежащие в
        // очереди по этому же ключу, были бы затёрты пустым списком.
        await _queueUpdate(
          submitForReview: submitForReview,
          clearRejection: true,
          sent: sent,
          stamp: stamp,
        );
        if (!mounted) return;
        setState(() => _isSaving = false);
        _showSnack(
          message: submitForReview
              ? RepairCardStrings.queuedSubmit
              : RepairCardStrings.queuedSave,
          ok: true,
        );
        return;
      }
      // Ремонт перенесли на будущее, пока карточка была открыта: заполненное
      // не теряем — в очередь, она отправит правку, когда ремонт начнётся.
      // Карточку перечитываем: плашка «запланирован» и «изменения уйдут,
      // когда он начнётся» должны появиться сразу.
      if (e is RepairNotOpenException && e.isScheduled) {
        await _queueUpdate(
          submitForReview: submitForReview,
          clearRejection: true,
          stamp: stamp,
        );
        if (!mounted) return;
        setState(() => _isSaving = false);
        _showSnack(message: _messageOf(e), ok: true);
        _load();
        return;
      }
      // Окончательный отказ: правка, поставленная в очередь перед запросом,
      // уйти не должна — возвращаем очередь к прежнему состоянию.
      await _restoreQueueAfterRefusal(before, stamp: stamp, sentKey: sent.key);
      if (!mounted) return;
      setState(() => _isSaving = false);
      _showSnack(message: _messageOf(e), ok: false);
      // На рассмотрении или закрыт — показываем ремонт таким, какой он есть.
      if (e is RepairNotOpenException) _load();
    }
  }

  /// Возвращает очередь к состоянию до нажатия [before], если в ней всё ещё
  /// правка с ключом этого нажатия [sentKey]: прямой запрос получил
  /// окончательный отказ, и правка не должна уйти фоновой очередью.
  Future<void> _restoreQueueAfterRefusal(
    PendingRepairUpdate? before, {
    required QueueStamp stamp,
    required String sentKey,
  }) async {
    final provider = GlobalState.dataProvider;
    final key = provider.pendingUpdateKeyFor(widget.repairUuid, stamp: stamp);
    final current =
        key == null ? null : provider.pendingRepairUpdateBox.get(key);
    if (current == null || current.mutationKey != sentKey) return;
    if (before == null) {
      await provider.deletePendingRepairUpdate(
        widget.repairUuid,
        key: key,
        // Снимок, добавленный за время запроса, оставляет запись: его файл
        // есть только на телефоне.
        stillDeletable: (record) =>
            record.mutationKey == sentKey && !record.hasPhotoWork,
      );
      return;
    }
    // Снимки, добавленные за время запроса, — тоже работа владельца.
    await provider.savePendingRepairUpdate(
      before.copyWith(photoPaths: current.photoPaths),
    );
  }

  /// Пишет форму обратно в черновик. При [submitForReview] помечает, что
  /// обходчик уже нажал «Отправить», и уводит в список: карточка черновика
  /// после этого только ждёт связи, править там больше нечего.
  Future<void> _saveDraft({required bool submitForReview}) async {
    final draftLocalId = _draftLocalId;
    if (draftLocalId == null ||
        draftLocalId.isEmpty ||
        _isSaving ||
        _isUnsentBusy ||
        _isPhotoBusy) {
      return;
    }
    setState(() => _isSaving = true);
    final comment = _commentController.text.trim();
    final consumptions = List<RepairConsumption>.from(_consumptions);
    final provider = GlobalState.dataProvider;
    final DraftSaveResult saveResult;
    try {
      saveResult = await provider.saveDraftOrQueueServerUpdate(
        localId: draftLocalId,
        comment: comment,
        consumptions: consumptions,
        submitForReview: submitForReview,
      );
    } catch (e) {
      if (!mounted) return;
      // Ошибка локальной записи Hive: оставляем ввод на экране и возвращаем
      // возможность повторить сохранение.
      setState(() => _isSaving = false);
      _showSnack(message: _messageOf(e), ok: false);
      return;
    }
    if (!mounted) return;
    if (saveResult.outcome == DraftSaveOutcome.draftRemoved) {
      setState(() => _isSaving = false);
      GoRouter.of(context).backOr('/repairs');
      return;
    }
    if (saveResult.outcome == DraftSaveOutcome.queuedForServerRepair) {
      final serverUuid = saveResult.serverUuid!;
      if (submitForReview) {
        try {
          await provider.syncPendingRepairUpdatesFresh();
        } catch (e) {
          if (!mounted) return;
          setState(() => _isSaving = false);
          _showSnack(message: _messageOf(e), ok: false);
          return;
        }
        if (!mounted) return;
      } else {
        unawaited(provider.syncPendingRepairUpdatesFresh());
      }
      final created = provider.repairBox.get(serverUuid);
      GoRouter.of(context).pushReplacement(
        '/repairs/$serverUuid',
        extra: created,
      );
      return;
    }
    if (saveResult.draftLocalId != null &&
        saveResult.draftLocalId != _draftLocalId) {
      _draftLocalId = saveResult.draftLocalId;
    }
    if (submitForReview) {
      // Пытаемся отправить прямо сейчас, а не ждать фонового прохода очереди.
      // Обходчик нажал «Отправить» и должен увидеть исход здесь же — иначе
      // при живой связи карточка закрывалась раньше ответа сервера, и отказ
      // («по этому оборудованию уже есть ремонт») находился потом в списке,
      // без всякой связи с нажатием.
      //
      // Без связи проход отработает вхолостую: ошибка окажется временной,
      // пометки об отказе не появится, и мы уйдём в список — ровно как
      // обещало окно подтверждения.
      try {
        await GlobalState.dataProvider.syncPendingRepairsFresh();
      } catch (e) {
        if (!mounted) return;
        setState(() => _isSaving = false);
        _showSnack(message: _messageOf(e), ok: false);
        return;
      }
      if (!mounted) return;
      final left = _draft;
      if (left != null && left.isRejected) {
        // Сервер отказал по существу. Остаёмся на карточке: под расходом
        // появится блок с действиями — перенести в существующий ремонт или
        // скопировать данные. Причину показываем разово снекбаром: в самом
        // блоке текста нет, а тут обходчик только что нажал кнопку и ждёт
        // ответа именно на неё.
        setState(() {
          _isSaving = false;
          _applyRepair(_draftRepair());
        });
        // Причину не всплываем вовсе: она уже написана в блоке «Не
        // отправлено», который тут же появляется под расходом, и красная
        // плашка поверх него только дублировала текст.
        return;
      }
      GoRouter.of(context).backOr('/repairs');
      return;
    }
    setState(() {
      _isSaving = false;
      _applyRepair(_draftRepair());
    });
    _showSnack(message: RepairCardStrings.queuedSave, ok: true);
  }

  Future<bool?> _confirmSubmit() async {
    final repair = _repair!;
    // Связь проверяем до показа окна: обещание «сохраним на устройстве»
    // должно быть в самом окне, а не всплыть снекбаром после нажатия.
    final offline = !await GlobalState.hasConnectionToServer;
    if (!mounted) return false;
    return showDialog<bool>(
      context: context,
      builder: (ctx) => _SubmitConfirmDialog(
        repairId: repair.id,
        positions: _consumptions.length,
        overNorm: _overNormCount,
        offline: offline,
      ),
    );
  }

  Future<void> _claim() async {
    final repair = _repair;
    final userUuid = GlobalState.authUser?.uuid;
    if (repair == null || userUuid == null || userUuid.isEmpty) return;
    API.retryConnectionNow();
    if (!await GlobalState.hasConnectionToServer) {
      _showSnack(
        message: RepairCardStrings.claimNeedsConnection,
        ok: false,
      );
      return;
    }
    setState(() => _isClaiming = true);
    final generation = GlobalState.dataProvider.cacheGeneration;
    final requestSeq = GlobalState.dataProvider.beginRepairRequest();
    try {
      final updated = await API().claimRepair(repair.uuid, userUuid);
      await GlobalState.dataProvider.upsertRepair(
        updated,
        generation: generation,
        requestSeq: requestSeq,
      );
      // Взятие меняет ответственного — ETag карточки устарел, а правка после
      // него получила бы 412 на собственное изменение.
      unawaited(_refreshEditBase(shown: updated));
      if (!mounted) return;
      setState(() {
        _applyRepair(updated);
        _isClaiming = false;
      });
      _showSnack(message: RepairCardStrings.claimed, ok: true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _isClaiming = false);
      _showSnack(message: _messageOf(e), ok: false);
    }
  }

  /// Добавляет недостающие позиции из состава нормы и **не перезаписывает**
  /// введённые вручную — так требует план: норма только ориентир.
  /// Позиции нормы, которых в расходе ещё нет. Считается и для кнопки
  /// «Заполнить из нормы» — она гаснет, когда добавлять нечего.
  List<RepairConsumption> get _missingNormItems {
    final repair = _repair;
    if (repair == null) return const [];
    final existing = _consumptions.map((item) => item.sparePartUuid).toSet();
    return [
      for (final normItem in repair.normItems)
        if (!existing.contains(normItem.sparePartUuid))
          RepairConsumption(
            sparePartUuid: normItem.sparePartUuid,
            sparePartName: normItem.sparePartName,
            unitName: _unitOf(normItem.sparePartUuid),
            quantity: normItem.quantity,
            normQuantity: normItem.quantity,
          ),
    ];
  }

  /// Расход в том виде, в каком его рисует общая секция.
  ///
  /// Порядок сохраняется один в один, поэтому колбэки секции продолжают
  /// приходить с индексом строки в [_consumptions].
  List<ConsumptionLine> get _consumptionLines => [
        for (final item in _consumptions)
          ConsumptionLine(
            sparePartUuid: item.sparePartUuid,
            sparePartName: item.sparePartName,
            unitName: item.unitName,
            quantity: item.quantity,
            normQuantity: item.normQuantity,
          ),
      ];

  void _fillFromNorm() {
    final added = _missingNormItems;
    if (added.isEmpty) return;
    setState(() {
      _markEdited();
      _consumptions = [..._consumptions, ...added];
    });
  }

  /// Единица измерения из локального справочника ЗИП: в составе нормы сервер
  /// её не присылает (`SparePartSchemaShort` — только uuid и название).
  static String? _unitOf(String sparePartUuid) {
    final part = GlobalState.dataProvider.sparePartByUuid(sparePartUuid);
    final unit = part?.unitLabel ?? '';
    return unit.isEmpty ? null : unit;
  }

  // ── фотографии ────────────────────────────────────────────────────────

  Future<void> _addPhoto() async {
    final repair = _repair;
    // Чей снимок — в момент нажатия, до камеры и записи на диск (ревью
    // 01.12.2026): принудительный выход и вход другого за это время не
    // должны положить кадр в чужую очередь или отправить его чужой сессией.
    final stamp = GlobalState.dataProvider.queueStamp();
    if (repair == null || _isPhotoBusy || !_editable) return;
    if (_photoViews.length >= maxRepairPhotos) {
      _showSnack(
        message:
            'К ремонту можно прикрепить не более $maxRepairPhotos фотографий',
        ok: false,
      );
      return;
    }
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: appBottomSheetConstraints(context),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_camera_outlined),
              title: const Text(RepairCardStrings.photoTakeShot),
              onTap: () => Navigator.of(ctx).pop(ImageSource.camera),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text(RepairCardStrings.photoFromGallery),
              onTap: () => Navigator.of(ctx).pop(ImageSource.gallery),
            ),
          ],
        ),
      ),
    );
    if (source == null || !mounted) return;

    final dp = GlobalState.dataProvider;
    await RepairCameraDraftStore.save(
      dp.stringBox,
      accountScope: dp.activeAccountScope,
      draft: RepairCameraDraft(
        repairUuid: widget.repairUuid,
        draftLocalId: _draftLocalId,
        comment: _commentController.text,
        userEdited: _userEdited,
        consumptions: List<RepairConsumption>.from(_consumptions),
        createdAt: InspectionCameraDraftStore.now(),
      ),
    );
    final XFile? picked;
    try {
      picked = await ImagePicker().pickImage(
        source: source,
        // Сжимаем: снимок нужен для фотофиксации, а не для печати. Серверный
        // предел размера файла не должен быть целевым размером.
        maxWidth: 1600,
        maxHeight: 1600,
        imageQuality: 80,
      );
    } catch (_) {
      if (!mounted) return;
      _showSnack(
        message:
            'Не удалось получить фото — проверьте доступ к камере и галерее.',
        ok: false,
      );
      return;
    } finally {
      await RepairCameraDraftStore.clear(
        dp.stringBox,
        accountScope: dp.activeAccountScope,
      );
    }
    if (picked == null || !mounted) return;
    final Uint8List bytes;
    try {
      bytes = await picked.readAsBytes();
    } catch (e) {
      if (!mounted) return;
      _showSnack(message: _messageOf(e), ok: false);
      return;
    }
    await _attachPhotoBytes(bytes, stamp: stamp);
  }

  /// Восстанавливает несохранённый ввод карточки ремонта и потерянный кадр
  /// камеры, если Android выгрузил Activity/процесс во время съёмки фото (A1).
  Future<void> _restoreRepairCameraDraftIfNeeded() async {
    final dp = GlobalState.dataProvider;
    final draft = RepairCameraDraftStore.load(
      dp.stringBox,
      accountScope: dp.activeAccountScope,
    );
    final draftId = draft?.draftLocalId;
    final resolvedServerUuid = (draftId != null && draftId.isNotEmpty)
        ? (dp.completedDraftServerUuid(draftId) ??
            dp.completedDraftServerUuid(
                PendingRepair.withoutComponentId(draftId)) ??
            dp.completedDraftServerUuid(PendingRepair.withoutNormId(draftId)))
        : null;
    if (draft == null ||
        !draft.matchesCard(
          repairUuid: widget.repairUuid,
          draftLocalId: _draftLocalId,
          resolvedServerUuid: resolvedServerUuid,
        )) {
      return;
    }
    if (draft.userEdited) {
      _commentController.text = draft.comment;
      _consumptions = List<RepairConsumption>.from(draft.consumptions);
      _userEdited = true;
      if (mounted) setState(() {});
    }
    final lost = await InspectionCameraDraftStore.retrieveLostPhotoBytes();
    await RepairCameraDraftStore.clear(
      dp.stringBox,
      accountScope: dp.activeAccountScope,
    );
    if (!mounted) return;
    if (lost.errorMessage != null) {
      _showSnack(message: lost.errorMessage!, ok: false);
      return;
    }
    final bytes = lost.bytes;
    if (bytes == null || bytes.isEmpty) return;
    if (!_isDraft && (_repair == null || _detailsMissing)) {
      await _initialLoadFuture;
      if (!mounted) return;
    }
    await _attachPhotoBytes(bytes, stamp: dp.queueStamp());
  }

  Future<void> _attachPhotoBytes(
    Uint8List bytes, {
    required QueueStamp stamp,
  }) async {
    final repair = _repair;
    if (!mounted || repair == null) return;
    if (_isPhotoBusy || !_stillEditable()) return;
    if (_photoViews.length >= maxRepairPhotos) {
      _showSnack(
        message:
            'К ремонту можно прикрепить не более $maxRepairPhotos фотографий',
        ok: false,
      );
      return;
    }

    bytes = await downscalePhotoIfTooLarge(bytes);
    if (!mounted) return;
    final photoError = validatePhotoBytes(bytes);
    if (photoError != null) {
      _showSnack(message: photoError, ok: false);
      return;
    }

    setState(() => _isPhotoBusy = true);
    // У черновика отправлять снимок некуда — ремонта на сервере ещё нет
    // (п. 4.5.5). Привязываем файл атомарно на уровне DataProvider: если
    // фоновая отправка успела создать ремонт и удалить черновик, пока камера
    // или диск обрабатывали кадр, снимок перейдёт в очередь правок созданного
    // серверного ремонта, а не потеряется.
    final draftLocalId = _draftLocalId;
    if (draftLocalId != null && draftLocalId.isNotEmpty) {
      String? savedPath;
      try {
        savedPath = await RepairPhotoFiles.save(bytes);
        final provider = GlobalState.dataProvider;
        final result = await provider.attachPhotoToPendingRepair(
          draftLocalId,
          savedPath,
        );
        if (result.outcome == DraftPhotoAttachOutcome.draftRemoved) {
          await RepairPhotoFiles.delete(savedPath);
          if (mounted) setState(() => _isPhotoBusy = false);
          return;
        }
        if (!mounted) return;
        if (result.outcome == DraftPhotoAttachOutcome.queuedForServerRepair) {
          final serverUuid = result.serverUuid!;
          unawaited(provider.syncPendingRepairUpdatesFresh());
          setState(() => _isPhotoBusy = false);
          _showSnack(message: RepairCardStrings.photoQueued, ok: true);
          final created = provider.repairBox.get(serverUuid);
          GoRouter.of(context).pushReplacement(
            '/repairs/$serverUuid',
            extra: created,
          );
          return;
        }
        if ((result.serverUuid ?? '').isNotEmpty) {
          unawaited(provider.syncPendingRepairsFresh());
        }
        setState(() {
          if (result.draftLocalId != null &&
              result.draftLocalId != _draftLocalId) {
            _draftLocalId = result.draftLocalId;
            _applyRepair(_draftRepair());
          }
          _isPhotoBusy = false;
        });
        _showSnack(message: RepairCardStrings.photoQueued, ok: true);
      } catch (e) {
        if (savedPath != null &&
            !GlobalState.dataProvider.referencedPhotoPaths
                .contains(savedPath)) {
          await RepairPhotoFiles.delete(savedPath);
        }
        if (!mounted) return;
        setState(() => _isPhotoBusy = false);
        _showSnack(message: _messageOf(e), ok: false);
      }
      return;
    }
    // Кадр — сначала на диск и в очередь правок ремонта, и только потом в
    // запрос (ревью 01.12.2026). Раньше файл появлялся лишь после ошибки:
    // уйди обходчик назад, пока шёл запрос, или погибни процесс — кадр,
    // снятый у станка, пропадал. Теперь его довезёт очередь, а прямая
    // загрузка лишь делает это сразу. Ключ — от содержимого кадра, общий с
    // очередью: отправь кадр обе, сервер вернёт уже сохранённый снимок.
    final String path;
    try {
      path = await RepairPhotoFiles.save(bytes);
      await _queuePhotoChange(addPath: path, stamp: stamp);
    } catch (e) {
      if (!mounted) return;
      setState(() => _isPhotoBusy = false);
      _showSnack(message: _messageOf(e), ok: false);
      return;
    }

    // Сама загрузка — отдельно от перечитывания карточки: снимок, который
    // сервер принял, не должен получить отметку «отклонено» из-за отказа на
    // следующем GET (ремонт тем временем передали другому — 404).
    // Учётка сменилась — прямую загрузку не делаем: кадр уже в очереди
    // владельца и уйдёт с его входом.
    final provider = GlobalState.dataProvider;
    if (provider.isStaleCacheGeneration(stamp.generation) ||
        provider.queueStamp().owner != stamp.owner) {
      if (mounted) setState(() => _isPhotoBusy = false);
      return;
    }
    // Если по ремонту уже есть отложенные удаления снимков (например, в офлайне
    // при лимите 10 фото убрали старые кадры), прямая загрузка обогнала бы их и
    // получила ложный 400 «максимальное число фотографий». Прогоняем через
    // очередь, которая сначала выполняет удаления, а затем загружает новый кадр.
    final queuedUpdate = provider.pendingUpdateFor(repair.uuid, stamp: stamp);
    if (queuedUpdate != null && queuedUpdate.deletedPhotoUuids.isNotEmpty) {
      final wasRejected = queuedUpdate.isRejected;
      try {
        await provider.syncPendingRepairUpdatesFresh();
        if (!mounted) return;
        final after = provider.pendingUpdateFor(repair.uuid, stamp: stamp);
        final rejectedReason = after?.photoErrors[path];
        if (rejectedReason != null) {
          _showSnack(message: rejectedReason, ok: false);
        } else if (!wasRejected &&
            after != null &&
            after.isRejected &&
            (after.lastError ?? '').isNotEmpty) {
          _showSnack(message: after.lastError!, ok: false);
        } else if (after == null || !after.photoPaths.contains(path)) {
          try {
            await _reloadAfterPhotoChange();
          } catch (_) {}
          if (mounted) {
            _showSnack(message: RepairCardStrings.photoAdded, ok: true);
          }
        } else {
          _showSnack(message: RepairCardStrings.photoQueued, ok: true);
        }
      } catch (e) {
        if (mounted) _showSnack(message: _messageOf(e), ok: false);
      } finally {
        if (mounted && _isPhotoBusy) setState(() => _isPhotoBusy = false);
      }
      return;
    }
    Object? uploadError;
    try {
      final uploaded = await API().uploadRepairPhotos(
        repair.uuid,
        [base64Encode(bytes)],
        idempotencyKey: RepairPhotoFiles.idempotencyKey(repair.uuid, bytes),
      );
      final confirmed = uploaded.any(
        (photo) => photo.uuid.isNotEmpty || photo.url.isNotEmpty,
      );
      if (!confirmed) throw const PhotoUploadRejectedException();
    } catch (e) {
      uploadError = e;
    }

    // Итог — отдельно, с занятостью в `finally` (ревью 01.12.2026): сбой
    // локальной записи после принятой сервером загрузки (кончилось место) не
    // должен оставлять карточку запертой. Запись в очереди при этом остаётся —
    // очередь завершит её тем же ключом идемпотентности.
    try {
      await _finishPhotoUpload(repair, path, uploadError, stamp);
    } catch (error) {
      if (mounted) _showSnack(message: _messageOf(error), ok: false);
    } finally {
      if (mounted && _isPhotoBusy) setState(() => _isPhotoBusy = false);
    }
  }

  /// Итог прямой загрузки снимка [path] — для очереди и для экрана.
  Future<void> _finishPhotoUpload(
    Repair repair,
    String path,
    Object? uploadError,
    QueueStamp stamp,
  ) async {
    final provider = GlobalState.dataProvider;
    // Очередь — до проверки `mounted`: итог загрузки обязан дойти до неё и
    // тогда, когда карточку уже закрыли.
    if (uploadError == null) {
      await provider.dropUploadedRepairPhoto(repair.uuid, path, stamp: stamp);
      if (!mounted) return;
      try {
        await _reloadAfterPhotoChange();
      } catch (_) {
        // Снимок уже на сервере — перечитать карточку не вышло, покажет
        // следующая загрузка.
      }
      if (!mounted) return;
      setState(() => _isPhotoBusy = false);
      _showSnack(message: RepairCardStrings.photoAdded, ok: true);
      return;
    }

    final e = uploadError;
    // Сервер отклонил сам снимок (лимит, формат, размер — `400`, `413`,
    // `422`, или пустой `2xx`): как и фоновая очередь, кадр остаётся с
    // причиной по этому файлу — обходчик увидит отказ на миниатюре.
    if (e is PhotoUploadRejectedException || isPhotoRejectedByServer(e)) {
      final reason =
          e is PhotoUploadRejectedException ? e.message : _messageOf(e);
      await provider.markRepairPhotoRejected(
        repair.uuid,
        path,
        reason,
        stamp: stamp,
      );
      if (!mounted) return;
      setState(() => _isPhotoBusy = false);
      _showSnack(message: reason, ok: false);
      return;
    }
    // Связи нет или ремонт перенесли на будущее — кадр уже в очереди и уйдёт
    // сам: со связью или когда ремонт начнётся.
    final scheduled = e is RepairNotOpenException && e.isScheduled;
    if (isRetryableRepairError(e) || scheduled) {
      if (!mounted) return;
      setState(() => _isPhotoBusy = false);
      _showSnack(
        message: scheduled ? _messageOf(e) : RepairCardStrings.photoQueued,
        ok: true,
      );
      if (scheduled) _load();
      return;
    }
    // Ремонт ушёл из работы или доступа нет — снимок сюда уже не попадёт:
    // убираем кадр из очереди, как и прежде, и показываем причину.
    await provider.dropUploadedRepairPhoto(repair.uuid, path, stamp: stamp);
    if (!mounted) return;
    setState(() => _isPhotoBusy = false);
    _showSnack(message: _messageOf(e), ok: false);
    if (e is RepairNotOpenException) _load();
  }

  Future<void> _removePhoto(RepairPhoto photo) async {
    final repair = _repair;
    if (repair == null) return;
    if (!_stillEditable()) return;
    setState(() => _isPhotoBusy = true);
    try {
      await API().deleteRepairPhoto(repair.uuid, photo.uuid);
      await _reloadAfterPhotoChange();
    } catch (e) {
      if (!mounted) return;
      final scheduled = e is RepairNotOpenException && e.isScheduled;
      if (isRetryableRepairError(e) || scheduled) {
        await _queuePhotoChange(deleteUuid: photo.uuid);
        if (!mounted) return;
        setState(() => _isPhotoBusy = false);
        if (scheduled) {
          _showSnack(message: _messageOf(e), ok: true);
          _load();
        }
        return;
      }
      setState(() => _isPhotoBusy = false);
      _showSnack(message: _messageOf(e), ok: false);
      if (e is RepairNotOpenException) _load();
    }
  }

  /// Снятый без связи снимок ждёт отправки прямо в очереди правок этого
  /// ремонта — отдельной очереди для фотографий нет: они всё равно уезжают
  /// вместе с комментарием и расходом, и порядок между ними важен.
  ///
  /// Правка уже стоит в очереди — снимок добавляется в неё, не трогая её
  /// поля (ревью 01.12.2026): несохранённый ввод формы с кнопкой «добавить
  /// фото» в очередь не уходит. Правки нет — новая, только ради снимков
  /// (`photosOnly`).
  Future<void> _queuePhotoChange({
    String? addPath,
    String? deleteUuid,
    QueueStamp? stamp,
  }) async {
    final added = await GlobalState.dataProvider.addPhotoToQueuedRepairUpdate(
      widget.repairUuid,
      addPath: addPath,
      deleteUuid: deleteUuid,
      stamp: stamp,
    );
    if (added) return;
    await _queueUpdate(addPath: addPath, deleteUuid: deleteUuid, stamp: stamp);
  }

  /// Убирает из очереди то, что уже уехало, сохранив незагруженные снимки.
  ///
  /// Полное удаление записи здесь недопустимо: `deletePendingRepairUpdate`
  /// вместе с ней стирает и файлы кадров, а `updateRepair` фотографии не
  /// отправляет — они уходят своими запросами из очереди. Снял снимок без
  /// связи, дождался сети и нажал «Сохранить» раньше очередного прохода —
  /// и кадр пропадал, так и не загрузившись.
  ///
  /// [stamp] и [sentKey] — владелец и ключ отправленной правки (ревью
  /// 01.12.2026): убирается только **та** запись, что ушла этим запросом, —
  /// под ключом её владельца и с тем же ключом отправки. Пока шёл запрос,
  /// мог войти другой, и его правка того же ремонта не должна пострадать.
  Future<void> _dropQueuedFieldsKeepingPhotos(
    Repair updated, {
    QueueStamp? stamp,
    String? sentKey,
  }) async {
    final provider = GlobalState.dataProvider;
    final key = provider.pendingUpdateKeyFor(widget.repairUuid, stamp: stamp);
    final queued =
        key == null ? null : provider.pendingRepairUpdateBox.get(key);
    if (queued == null) return;
    // Правку с тех пор пересохранили — это уже другая версия, её поля ещё
    // не уходили.
    if (sentKey != null && queued.mutationKey != sentKey) return;
    if (!queued.hasPhotoWork) {
      await provider.deletePendingRepairUpdate(
        widget.repairUuid,
        key: key,
        stillDeletable: (current) =>
            !current.hasPhotoWork &&
            (sentKey == null || current.mutationKey == sentKey),
      );
      return;
    }
    final remainingPhotoErrors = <String, String>{
      for (final entry in queued.photoErrors.entries)
        if (queued.photoPaths.contains(entry.key)) entry.key: entry.value,
    };
    var kept = PendingRepairUpdate(
      repairUuid: queued.repairUuid,
      repairId: queued.repairId,
      equipmentName: queued.equipmentName,
      // Поля уже совпадают с сервером — отсчёт конфликта начинаем заново.
      baseStatus: updated.status,
      createdAt: DateTime.now(),
      comment: updated.comment ?? '',
      consumptions: List<RepairConsumption>.from(updated.actualConsumptions),
      submitForReview: false,
      photoPaths: queued.photoPaths,
      deletedPhotoUuids: queued.deletedPhotoUuids,
      photosOnly: true,
      sourceDraftLocalId: queued.sourceDraftLocalId,
      photoErrors: remainingPhotoErrors,
    );
    // Владелец — прежний: запись остаётся правкой того, кто её начал.
    kept
      ..ownerUuid = queued.ownerUuid
      ..ownerServer = queued.ownerServer;
    if (remainingPhotoErrors.isNotEmpty) {
      kept = kept.markRejected(
        reason: remainingPhotoErrors.values.first,
        conflictKind: RepairConflictKind.photosRejected.code,
      );
    }
    await provider.savePendingRepairUpdate(kept);
  }

  /// Единственная точка, где правка существующего ремонта попадает в очередь.
  ///
  /// Раньше их было три, и каждая собирала `PendingRepairUpdate` с нуля. Ключ
  /// бокса — `repairUuid`, то есть запись ровно одна, и сборка «с нуля»
  /// означала перезапись: сохранение без связи теряло уже снятые офлайн
  /// снимки, а добавление снимка сбрасывало неразрешённый конфликт и
  /// подменяло `baseStatus`, на котором этот конфликт и держится.
  ///
  /// [clearRejection] — правка сделана обходчиком осознанно («Сохранить»,
  /// «Отправить»), значит пометку об отказе снимаем и очередь берёт запись
  /// снова. Для работы с фотографиями — нет: снимок к причине отказа
  /// отношения не имеет.
  ///
  /// [sent] — ключ и тело запроса, который уже ушёл из карточки, но ответа
  /// не дождался: очередь повторит его ими же.
  ///
  /// [stale] — сервер ответил 412: ремонт изменили (бэкенд `d22727e`).
  /// Правка ложится отклонённой с тем, что на сервере сейчас, и ждёт решения
  /// обходчика ([RepairConflictKind.changedOnServer]).
  Future<void> _queueUpdate({
    bool? submitForReview,
    String? addPath,
    String? deleteUuid,
    bool clearRejection = false,
    ({String key, String body})? sent,
    StaleRevisionException? stale,
    String? photoRejectedReason,
    QueueStamp? stamp,
  }) async {
    final repair = _repair!;
    final provider = GlobalState.dataProvider;
    // [stamp] — владелец операции, закреплённый до первого ожидания (ревью
    // 01.12.2026): правка ложится к тому, кто её начал, даже если за время
    // записи или запроса вошёл другой.
    final existing = provider.pendingUpdateFor(repair.uuid, stamp: stamp);
    final isPhotoOnlyAction = (addPath != null || deleteUuid != null) &&
        submitForReview == null &&
        !clearRejection &&
        sent == null &&
        stale == null;
    // Изменение снимков само по себе не должно включать отправку PATCH полей:
    // если явной правки формы в очереди не было (или она уже `photosOnly`),
    // сохраняем режим `photosOnly` до явного «Сохранить» / «Отправить».
    final photosOnly =
        isPhotoOnlyAction && (existing == null || existing.photosOnly);
    final comment = _commentController.text.trim();
    final consumptions = List<RepairConsumption>.from(_consumptions);
    final submit = submitForReview ?? existing?.submitForReview ?? false;
    // Форма та же — ключ и тело уже начатой отправки сохраняются
    // ([PendingRepairUpdate.sameFormAs]); поменялась — это новый запрос.
    final sameForm = existing != null &&
        existing.sameFormAs(
          comment: comment,
          consumptions: consumptions,
          submitForReview: submit,
        );
    // Ключ и тело ушедшего запроса [sent] — только если форма с тех пор та
    // же: пока шла отправка, поля можно было поменять, и ключ запроса А на
    // форме Б очередь отправила бы телом А, а Б сочла бы доставленной.
    final sentIsCurrent = sent != null &&
        sent.body ==
            repairUpdateBody(
              comment: comment,
              consumptions: provider.sectionAccess.consumptionsToSend(
                consumptions,
              ),
              submitForReview: submit,
            );
    final base = photosOnly ? (etag: null, state: null) : _baseForEdit();
    final nextPhotoPaths = [
      ...?existing?.photoPaths,
      if (addPath != null &&
          !(existing?.photoPaths.contains(addPath) ?? false))
        addPath,
    ];
    final nextPhotoErrors = <String, String>{
      if (existing != null)
        for (final entry in existing.photoErrors.entries)
          if (nextPhotoPaths.contains(entry.key)) entry.key: entry.value,
      if (addPath != null && photoRejectedReason != null)
        addPath: photoRejectedReason,
    };
    // Если у записи уже стоит конфликт формы (например, 412 `changedOnServer`),
    // отказ отдельного снимка пишется в `photoErrors` и НЕ перетирает
    // `conflictKind` / `lastError` / `serverEtag` / `serverState`.
    final keepExistingFormRejection = photoRejectedReason != null &&
        !clearRejection &&
        stale == null &&
        existing != null &&
        existing.isRejected &&
        existing.kind != RepairConflictKind.photosRejected;
    final queued = PendingRepairUpdate(
      repairUuid: repair.uuid,
      repairId: repair.id,
      equipmentName: repair.equipmentName,
      // Статус, от которого отсчитывается конфликт, задаёт первая правка:
      // именно его обходчик видел, когда начал править.
      baseStatus: existing?.baseStatus ?? repair.status,
      createdAt: existing?.createdAt ?? DateTime.now(),
      // Для `photosOnly` поля формы в PATCH не уходят; при явной правке
      // сохраняем текущие значения из формы.
      comment: photosOnly ? (repair.comment ?? '') : comment,
      consumptions: photosOnly
          ? List<RepairConsumption>.from(repair.actualConsumptions)
          : consumptions,
      submitForReview: photosOnly ? false : submit,
      // Снимки и удаления копятся, а не заменяются.
      photoPaths: nextPhotoPaths,
      deletedPhotoUuids: [
        ...?existing?.deletedPhotoUuids,
        if (deleteUuid != null) deleteUuid,
      ],
      lastError: stale != null
          ? RepairCardStrings.changedOnServerReason
          : keepExistingFormRejection
              ? existing.lastError
              : photoRejectedReason ??
                  (clearRejection
                      ? (nextPhotoErrors.isNotEmpty
                          ? nextPhotoErrors.values.first
                          : null)
                      : existing?.lastError),
      serverStatus: stale != null
          ? _statusOf(stale.current)
          : clearRejection
              ? null
              : existing?.serverStatus,
      conflictKind: stale != null
          ? RepairConflictKind.changedOnServer.code
          : keepExistingFormRejection
              ? existing.conflictKind
              : photoRejectedReason != null
                  ? RepairConflictKind.photosRejected.code
                  : (clearRejection
                      ? (nextPhotoErrors.isNotEmpty
                          ? RepairConflictKind.photosRejected.code
                          : null)
                      : existing?.conflictKind),
      // Отклонённый 412 запрос сервер откатил — ключ и тело соберутся заново.
      mutationKey: photosOnly || stale != null
          ? null
          : sentIsCurrent
              ? sent.key
              : (sameForm ? existing.mutationKey : null),
      requestBody: photosOnly || stale != null
          ? null
          : sentIsCurrent
              ? sent.body
              : (sameForm ? existing.requestBody : null),
      // Основа If-Match: у правки, уже лежащей в очереди, — её собственная.
      baseEtag: base.etag,
      baseState: base.state,
      serverEtag:
          stale?.currentEtag ?? (clearRejection ? null : existing?.serverEtag),
      serverState: stale != null
          ? jsonEncode(stale.current)
          : clearRejection
              ? null
              : existing?.serverState,
      photosOnly: photosOnly,
      sourceDraftLocalId: existing?.sourceDraftLocalId,
      photoErrors: nextPhotoErrors,
    );
    // ETag карточки теперь у правки в очереди ([_editBaseSpent]) — только
    // если запись действительно пошлёт PATCH полей.
    if (!queued.photosOnly) {
      final cardBase = _editBase;
      if (cardBase != null && queued.baseEtag == cardBase.etag) {
        _editBaseSpent = true;
      }
      _spentEdit = queued;
    }
    if (stamp != null) {
      queued
        ..ownerUuid = stamp.owner
        ..ownerServer = stamp.server;
    }
    await provider.savePendingRepairUpdate(queued);
  }

  /// Снимки, ждущие отправки, и uuid'ы удалённых без связи — их прячем.
  PendingRepairUpdate? get _pendingPhotos =>
      GlobalState.dataProvider.pendingUpdateFor(widget.repairUuid);

  /// Что показать в полосе: принятые сервером снимки минус удалённые офлайн,
  /// плюс ещё не отправленные файлы.
  List<RepairPhotoView> get _photoViews {
    // У черновика снимки только локальные — серверных ещё нет.
    // Причина отказа — у каждого кадра своя (`photoErrors`): при нескольких
    // неотправленных снимках обходчик должен видеть, какой заменить.
    final draft = _draft;
    if (draft != null) {
      return [
        for (final path in draft.photoPaths)
          RepairPhotoView.local(path, rejectedReason: draft.photoErrors[path]),
      ];
    }
    final linkedDraft = _linkedDraft;
    final pending = _pendingPhotos;
    final hidden = pending?.deletedPhotoUuids.toSet() ?? const <String>{};
    final shownLocal = <String>{};
    return [
      for (final photo in _repair?.photos ?? const <RepairPhoto>[])
        if (!hidden.contains(photo.uuid)) RepairPhotoView.remote(photo),
      for (final path in linkedDraft?.photoPaths ?? const <String>[])
        if (shownLocal.add(path))
          RepairPhotoView.local(
            path,
            rejectedReason: linkedDraft?.photoErrors[path],
          ),
      for (final path in pending?.photoPaths ?? const <String>[])
        if (shownLocal.add(path))
          RepairPhotoView.local(
            path,
            rejectedReason: pending?.photoErrors[path],
          ),
    ];
  }

  /// Убрать снимок, который ещё не уехал: достаточно вычеркнуть путь и
  /// удалить файл — сервер о нём не знает. Если удалили последний проблемный
  /// снимок из `photosRejected`, автоматически снимаем блокировку и запускаем
  /// отправку оставшихся фото и формы.
  Future<void> _removeLocalPhoto(String path) async {
    if (_isPhotoBusy || !_stillEditable()) return;
    setState(() => _isPhotoBusy = true);
    final provider = GlobalState.dataProvider;
    try {
      final linked = _linkedDraft;
      final draft = _draft ??
          (linked != null && linked.photoPaths.contains(path) ? linked : null);
      if (draft != null) {
        var shouldSync = false;
        await provider.updatePendingRepair(
          draft.localId,
          (current) {
            final nextPaths =
                current.photoPaths.where((item) => item != path).toList();
            var next = current.copyWith(photoPaths: nextPaths);
            if (current.kind == RepairConflictKind.photosRejected) {
              final hadPhotoErrors = current.photoErrors.isNotEmpty;
              if ((hadPhotoErrors && next.photoErrors.isEmpty) ||
                  (!hadPhotoErrors && next.photoPaths.isEmpty)) {
                next = next.clearRejection(clearPhotoErrors: false);
                shouldSync = true;
              } else if (next.photoErrors.isNotEmpty &&
                  current.lastError != next.photoErrors.values.first) {
                next = next.markRejected(
                  reason: next.photoErrors.values.first,
                  conflictKind: RepairConflictKind.photosRejected.code,
                );
              }
            }
            return next;
          },
        );
        if (!provider.referencedPhotoPaths.contains(path)) {
          await RepairPhotoFiles.delete(path);
        }
        if (shouldSync) {
          unawaited(provider.syncPendingRepairsFresh());
        }
        return;
      }
      final existing = provider.pendingUpdateFor(widget.repairUuid);
      if (existing == null) return;
      final left = existing.photoPaths.where((item) => item != path).toList();
      var shouldSync = false;
      if (existing.photosOnly &&
          left.isEmpty &&
          existing.deletedPhotoUuids.isEmpty) {
        await provider.deletePendingRepairUpdate(widget.repairUuid);
      } else {
        var next = existing.copyWith(photoPaths: left);
        if (existing.kind == RepairConflictKind.photosRejected) {
          final hadPhotoErrors = existing.photoErrors.isNotEmpty;
          final serverLocked =
              existing.serverStatus == RepairStatuses.underReview ||
                  existing.serverStatus == RepairStatuses.closed;
          if ((hadPhotoErrors && next.photoErrors.isEmpty) ||
              (!hadPhotoErrors && left.isEmpty && !serverLocked)) {
            next = next.clearRejection(clearPhotoErrors: false);
            shouldSync = true;
          } else if (next.photoErrors.isNotEmpty &&
              existing.lastError != next.photoErrors.values.first) {
            next = next.markRejected(
              reason: next.photoErrors.values.first,
              conflictKind: RepairConflictKind.photosRejected.code,
            );
          }
        }
        await provider.savePendingRepairUpdate(next);
      }
      if (!provider.referencedPhotoPaths.contains(path)) {
        await RepairPhotoFiles.delete(path);
      }
      if (shouldSync) {
        unawaited(provider.syncPendingRepairUpdatesFresh());
      }
    } finally {
      if (mounted) {
        setState(() => _isPhotoBusy = false);
      }
    }
  }

  /// Фотографии живут отдельными запросами, поэтому после их изменения
  /// перечитываем ремонт целиком — иначе список на экране разойдётся с
  /// сервером. Несохранённые правки формы при этом сохраняем.
  Future<void> _reloadAfterPhotoChange() async {
    final comment = _commentController.text;
    final consumptions = _consumptions;
    final generation = GlobalState.dataProvider.cacheGeneration;
    final requestSeq = GlobalState.dataProvider.beginRepairRequest();
    final updated = await API().getRepair(widget.repairUuid);
    await GlobalState.dataProvider.upsertRepair(
      updated,
      generation: generation,
      requestSeq: requestSeq,
    );
    if (!mounted) return;
    setState(() {
      _repair = updated;
      _commentController.text = comment;
      _consumptions = consumptions;
      _isPhotoBusy = false;
    });
  }

  Future<void> _addPosition() async {
    final picked = await showSparePartPicker(
      context,
      alreadyAddedUuids:
          _consumptions.map((item) => item.sparePartUuid).toSet(),
    );
    if (picked == null || !mounted) return;
    // Если позиция есть в норме — подхватываем плановое количество, иначе
    // строка добавленная вручную не показывала бы «Норма N» и отклонение,
    // хотя норма для неё существует.
    double? norm;
    for (final normItem in _repair?.normItems ?? const <RepairNormItem>[]) {
      if (normItem.sparePartUuid == picked.uuid) {
        norm = normItem.quantity;
        break;
      }
    }
    setState(() {
      _markEdited();
      _consumptions = [
        ..._consumptions,
        RepairConsumption(
          sparePartUuid: picked.uuid,
          sparePartName: picked.name,
          unitName: picked.unitLabel.isEmpty ? null : picked.unitLabel,
          quantity: 1,
          normQuantity: norm,
        ),
      ];
    });
  }

  void _changeQuantity(int index, double delta) {
    final next = _consumptions[index].quantity + delta;
    // Граница — «больше нуля», а не «не меньше единицы»: 0,5 литра расхода
    // законны, а «−» на такой позиции раньше просто ничего не делал.
    if (next <= 0) return;
    _setQuantity(index, next);
  }

  /// Ввод количества руками. Ноль и отрицательные не принимаем: сервер
  /// требует `quantity > 0`, а позиция с нулём молча пропала бы при отправке.
  void _setQuantity(int index, double value) {
    value = roundConsumptionQuantity(value);
    if (value <= 0) return;
    final item = _consumptions[index];
    if (item.quantity == value) return;
    setState(() {
      _markEdited();
      _consumptions = [..._consumptions];
      _consumptions[index] = RepairConsumption(
        sparePartUuid: item.sparePartUuid,
        sparePartName: item.sparePartName,
        unitName: item.unitName,
        quantity: value,
        normQuantity: item.normQuantity,
      );
    });
  }

  void _removePosition(int index) {
    setState(() {
      _markEdited();
      _consumptions = [..._consumptions]..removeAt(index);
    });
  }

  /// Текст последней плашки и время показа — чтобы не повторять её.
  String? _lastSnackMessage;
  DateTime? _lastSnackAt;

  /// Одна плашка за раз, без дублей.
  ///
  /// `ScaffoldMessenger` не заменяет показанный снекбар, а ставит новый в
  /// очередь: три вызова подряд — это три показа по очереди, каждый на свои
  /// секунды. При возвращении связи так и получалось: обходчик жмёт
  /// «Повторить», сервер отвечает тем же отказом, и «Для этого оборудования
  /// уже есть ремонт» всплывало столько раз, сколько было нажатий, — уже
  /// после того, как он прочитал сообщение в первый раз.
  ///
  /// Поэтому очередь плашек чистим, а тот же самый текст, если он только что
  /// был на экране, не показываем заново: новое сообщение — новая плашка,
  /// повтор старого — молча.
  void _showSnack({required String message, required bool ok}) {
    if (!mounted) return;
    final now = DateTime.now();
    final isRepeat = message == _lastSnackMessage &&
        _lastSnackAt != null &&
        now.difference(_lastSnackAt!) < _snackRepeatWindow;
    _lastSnackMessage = message;
    _lastSnackAt = now;
    if (isRepeat) return;
    final messenger = ScaffoldMessenger.of(context);
    // Именно `clearSnackBars`, а не `hideCurrentSnackBar`: второй убирает
    // только видимую плашку, а накопившиеся за ней всё равно доиграют.
    messenger.clearSnackBars();
    final cs = Theme.of(context).colorScheme;
    final fg = ok ? cs.onSuccess : cs.onError;
    messenger.showSnackBar(SnackBar(
      content: Row(
        children: [
          Icon(
            ok ? Icons.check_circle_rounded : Icons.error_outline_rounded,
            color: fg,
            size: 18,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style:
                  Theme.of(context).textTheme.bodyMedium?.copyWith(color: fg),
            ),
          ),
        ],
      ),
      backgroundColor: ok ? cs.success : cs.error,
      behavior: SnackBarBehavior.floating,
    ));
  }

  static String _messageOf(Object error) => repairErrorMessage(error);

  // ── разметка ──────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final repair = _repair;

    return Scaffold(
      // Свой AppBar, а не MyAppBar: в заголовке номер ремонта, справа пилюля
      // статуса — общий AppBar ветвится по строке маршрута и таких данных
      // не знает. Так же сделан экран уведомлений.
      appBar: AppBar(
        leading: BackButton(
          // Возврат туда, откуда открыли карточку: список ремонтов, карточка
          // оборудования после скана или уведомление. Список — запасной
          // адрес, когда стек пуст (переход по пуш-уведомлению).
          onPressed: () => GoRouter.of(context).backOr('/repairs'),
        ),
        // У черновика номера нет — сервер выдаст его при создании.
        title: Text(repair == null || repair.id == 0
            ? RepairCardStrings.title
            : RepairCardStrings.titleWithId(repair.id)),
        actions: [
          if (repair != null)
            Padding(
              padding: const EdgeInsets.only(right: AppConstants.spacingMD),
              child: Center(child: RepairStatusPill(status: repair.status)),
            ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _reloadByUser,
        child: _buildBody(cs, repair),
      ),
      bottomNavigationBar: _buildBottomBar(repair),
    );
  }

  /// Неотправленная правка существующего ремонта. У черновика её не бывает:
  /// он сам целиком и есть неотправленное.
  PendingRepairUpdate? get _pendingUpdate =>
      GlobalState.dataProvider.pendingUpdateFor(widget.repairUuid);

  /// Ремонт, занявший оборудование и не давший черновику создаться.
  ///
  /// `null` — либо конфликта не было, либо ремонт чужой: чужие обходчику не
  /// отдают, и в кэше его нет.
  Repair? _blockingRepair(PendingRepair draft) {
    final uuid = draft.conflictRepairUuid;
    if (uuid == null || uuid.isEmpty) return null;
    for (final repair in GlobalState.dataProvider.repairs) {
      if (repair.uuid == uuid) return repair;
    }
    return null;
  }

  /// Вид отказа. У правки он определён очередью в момент отказа, у черновика
  /// выводится здесь.
  ///
  /// Отправной точкой служит сама причина отказа, а не наличие занявшего
  /// ремонта. Раньше вид выводился только из `conflictRepairUuid`, и любой
  /// отказ — сбой сервера, ошибка валидации, приостановленная подписка —
  /// становился «оборудование занято кем-то ещё». А этот вид окончательный,
  /// то есть кнопка «Повторить» исчезала там, где повтор как раз и был
  /// нужен: единственным выходом оставалось удалить черновик.
  RepairConflictKind _conflictKind(
      PendingRepair? draft, PendingRepairUpdate? update) {
    if (update != null) {
      if (update.kind == RepairConflictKind.other &&
          isPermanentRepairReason(update.lastError)) {
        return RepairConflictKind.permanent;
      }
      return update.kind;
    }
    final rejected = draft!;
    return resolveDraftConflictKind(
      rejected,
      blockingRepair: isEquipmentBusyMessage(rejected.lastError)
          ? _blockingRepair(rejected)
          : null,
      currentUserUuid: GlobalState.authUser?.uuid,
    );
  }

  /// Выход из тупика черновика, чей компонент деактивировали или удалили:
  /// сохраняем новый черновик на всё оборудование (с текущими правками
  /// комментария, расхода и всеми снимками) и удаляем старый.
  Future<void> _recreateWithoutComponent() => _recreateDraftReplacement(
        (provider, source) => provider.recreateDraftWithoutComponent(source),
      );

  Future<void> _recreateWithoutNorm() => _recreateDraftReplacement(
        (provider, source) => provider.recreateDraftWithoutNorm(source),
      );

  Future<void> _recreateDraftReplacement(
    Future<PendingRepair?> Function(DataProvider provider, PendingRepair source)
        recreate,
  ) async {
    if (_isUnsentBusy || _isSaving || _isPhotoBusy) return;
    // Перечитываем актуальный черновик из бокса прямо перед заменой: в нём
    // могут быть только что добавленные или удалённые локальные снимки.
    final latest = _draft;
    if (latest == null) return;
    final existingServerUuid = latest.serverUuid ?? '';
    if (existingServerUuid.isNotEmpty) {
      final created = GlobalState.dataProvider.repairBox.get(existingServerUuid);
      GoRouter.of(context).pushReplacement(
        '/repairs/$existingServerUuid',
        extra: created,
      );
      return;
    }
    setState(() => _isUnsentBusy = true);
    API.retryConnectionNow();
    final source = latest.copyWith(
      comment: _commentController.text.trim(),
      consumptions: List<RepairConsumption>.from(_consumptions),
    );
    final provider = GlobalState.dataProvider;
    final PendingRepair? replacement;
    try {
      replacement = await recreate(provider, source);
    } catch (e) {
      if (!mounted) return;
      // Возвращаем управление, не трогая введённый комментарий и расход.
      setState(() => _isUnsentBusy = false);
      _showSnack(message: _messageOf(e), ok: false);
      return;
    }
    if (!mounted) return;
    final router = GoRouter.of(context);
    if (replacement == null) {
      final serverUuid = provider.completedDraftServerUuid(source.localId);
      if (serverUuid != null && serverUuid.isNotEmpty) {
        final created = provider.repairBox.get(serverUuid);
        router.pushReplacement('/repairs/$serverUuid', extra: created);
        return;
      }
      router.backOr('/repairs');
      return;
    }
    final stored = provider.pendingRepairBox.get(replacement.localId);
    if (stored == null) {
      // Новый черновик уже уехал на сервер целиком и стал настоящим ремонтом.
      router.backOr('/repairs');
      return;
    }
    final serverUuid = stored.serverUuid ?? '';
    if (serverUuid.isNotEmpty) {
      // Ремонт на сервере уже создан, а в очереди остались снимки или ожидание
      // даты начала — открываем карточку серверного ремонта, а не «Черновик».
      final created = provider.repairBox.get(serverUuid);
      router.pushReplacement('/repairs/$serverUuid', extra: created);
      return;
    }
    setState(() {
      _draftLocalId = stored.localId;
      _isUnsentBusy = false;
      _applyRepair(_draftRepair());
    });
  }

  /// Переносит данные черновика в уже существующий ремонт.
  ///
  /// Возможно только когда оборудование занял ремонт самого обходчика: чужой
  /// расход подтверждать он не вправе. Уходим сразу в карточку получателя —
  /// дальше работать там; черновика после переноса не существует.
  Future<void> _transferDraft(Repair target) async {
    if (_isUnsentBusy || _isSaving || _isPhotoBusy) return;
    final latest = _draft;
    if (latest == null) return;
    _beginUnsentBusy();
    try {
      await GlobalState.dataProvider.transferDraftToRepair(latest, target);
      if (!mounted) return;
      final router = GoRouter.of(context);
      router.pop();
      router.push('/repairs/${target.uuid}', extra: target);
    } catch (e) {
      if (!mounted) return;
      _endUnsentBusy();
      _showSnack(message: _messageOf(e), ok: false);
    }
  }

  /// Возвращает отправленный черновик в работу.
  ///
  /// «Отправить» без связи — это только пометка в очереди, ремонт никуда ещё
  /// не ушёл. Раз так, снять её должно быть можно: иначе ошибочное нажатие
  /// уезжало бы на сервер при первой же связи, а поправить состав расхода или
  /// комментарий было бы нечем.
  Future<void> _cancelSubmit(PendingRepair draft) async {
    setState(() => _isUnsentBusy = true);
    try {
      await GlobalState.dataProvider.updatePendingRepair(
        draft.localId,
        (current) => current.copyWith(submitForReview: false),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _isUnsentBusy = false);
      _showSnack(message: _messageOf(e), ok: false);
      return;
    }
    if (!mounted) return;
    setState(() {
      _isUnsentBusy = false;
      if (_isDraft) {
        _repair = _draftRepair();
      }
    });
  }

  /// Отправляет неотправленное прямо сейчас, не дожидаясь прохода очереди.
  Future<void> _retryUnsent(
      PendingRepair? draft, PendingRepairUpdate? update) async {
    if (_isUnsentBusy || _isSaving || _isPhotoBusy) return;
    _beginUnsentBusy(
      retrying: true,
      draft: draft,
      update: update,
    );
    final provider = GlobalState.dataProvider;
    try {
      final wantsSubmit =
          draft?.submitForReview ?? update?.submitForReview ?? false;
      if (wantsSubmit) {
        final photoError = await _validatePendingPhotosBeforeSubmit();
        if (!mounted) return;
        if (photoError != null) {
          _endUnsentBusy();
          _showSnack(message: photoError, ok: false);
          return;
        }
      }
      // «Повторить» нажали руками — идём в сеть честно, даже если минуту назад
      // сервер не отвечал.
      API.retryConnectionNow();
      if (draft != null) {
        var targetDraftId = draft.localId;
        if (_isDraft && _editable) {
          final formComment = _commentController.text.trim();
          final formConsumptions = List<RepairConsumption>.from(_consumptions);
          final formChanged = formComment != draft.comment.trim() ||
              !Repair.sameConsumptions(formConsumptions, draft.consumptions);
          if (formChanged) {
            final saved = await provider.saveDraftOrQueueServerUpdate(
              localId: draft.localId,
              comment: formComment,
              consumptions: formConsumptions,
              submitForReview: draft.submitForReview,
            );
            if (!mounted) return;
            if (saved.outcome == DraftSaveOutcome.draftRemoved) {
              _endUnsentBusy();
              GoRouter.of(context).backOr('/repairs');
              return;
            }
            if (saved.outcome == DraftSaveOutcome.queuedForServerRepair) {
              final serverUuid = saved.serverUuid!;
              await provider.syncPendingRepairUpdatesFresh();
              if (!mounted) return;
              final created = provider.repairBox.get(serverUuid);
              GoRouter.of(context).pushReplacement(
                '/repairs/$serverUuid',
                extra: created,
              );
              return;
            }
            if (saved.draftLocalId != null &&
                saved.draftLocalId != _draftLocalId) {
              _draftLocalId = saved.draftLocalId;
              targetDraftId = saved.draftLocalId!;
            }
          }
        }
        await provider.retryPendingRepair(targetDraftId);
        if (!mounted) return;
        if (_isDraft) {
          final left = _draft;
          if (left == null) {
            // Черновик уехал и стал настоящим ремонтом — на этой карточке его
            // больше нет. В списке он уже с сервера.
            GoRouter.of(context).backOr('/repairs');
            return;
          }
          // Об исходе повтора говорит сам блок «Не отправлено»: причина написана
          // в плашке, а набор кнопок под ней меняется по виду отказа. Всплывающей
          // плашки поверх этого не нужно — она повторяла тот же текст.
          _endUnsentBusy();
          return;
        }
        final delivered = _linkedDraft == null;
        _endUnsentBusy();
        if (delivered) {
          await _load();
        }
        return;
      }
      if (update != null && !update.photosOnly && _editable) {
        final formComment = _commentController.text.trim();
        final formConsumptions = List<RepairConsumption>.from(_consumptions);
        final formChanged = formComment != update.comment.trim() ||
            !Repair.sameConsumptions(formConsumptions, update.consumptions);
        if (formChanged) {
          await _queueUpdate(
            submitForReview: update.submitForReview,
            clearRejection: false,
          );
          if (!mounted) return;
        }
      }
      await provider.retryPendingRepairUpdate(widget.repairUuid);
      if (!mounted) return;
      final delivered = _pendingUpdate == null;
      _endUnsentBusy(() {
        // Правка доставлена на сервер: сбрасываем признак несохранённых правок,
        // чтобы `_load()` перечитал актуальный ETag карточки.
        if (delivered) _userEdited = false;
      });
      await _load();
    } catch (e) {
      if (!mounted) return;
      _endUnsentBusy();
      _showSnack(message: _messageOf(e), ok: false);
    }
  }

  /// Правка отклонена 412 и знает, что на сервере сейчас.
  bool _isChangedOnServer(PendingRepairUpdate? update, bool rejected) =>
      update != null &&
      rejected &&
      update.kind == RepairConflictKind.changedOnServer &&
      update.serverEtag != null &&
      update.serverState != null;

  /// «Удалить черновик» / «Удалить неотправленное» прямо из карточки ремонта
  /// (в том числе для привязанного черновика с `serverUuid != null`, который
  /// скрыт из списка черновиков и виден только внутри карточки).
  Future<void> _deleteDraft(PendingRepair draft) async {
    final created = (draft.serverUuid ?? '').isNotEmpty;
    final confirmed = await confirmRepairDelete(
      context,
      title: created
          ? RepairStrings.draftDeleteCreatedTitle
          : RepairStrings.draftDeleteTitle,
      body: created
          ? RepairStrings.draftDeleteCreatedBody(draft.equipmentName)
          : RepairStrings.draftDeleteBody(draft.equipmentName),
      note: created
          ? RepairStrings.draftDeleteCreatedNote
          : RepairStrings.deleteIrreversible,
    );
    if (!confirmed || !mounted) return;
    _beginUnsentBusy();
    try {
      await GlobalState.dataProvider.deletePendingRepair(draft.localId);
      if (!mounted) return;
      if (_isDraft) {
        GoRouter.of(context).backOr('/repairs');
        return;
      }
      _endUnsentBusy();
      await _load();
    } catch (e) {
      if (!mounted) return;
      _endUnsentBusy();
      _showSnack(message: _messageOf(e), ok: false);
    }
  }

  /// «Удалить неотправленное» у правки: сервер её не принял или она застряла
  /// в очереди. С подтверждением — удаляются и файлы неотправленных снимков.
  Future<void> _deleteUnsentUpdate(PendingRepairUpdate update) async {
    final confirmed = await confirmRepairDelete(
      context,
      title: RepairStrings.draftDeleteCreatedTitle,
      body: RepairCardStrings.deleteUnsentBody(update.equipmentName),
      note: RepairStrings.deleteIrreversible,
    );
    if (!confirmed || !mounted) return;
    _beginUnsentBusy();
    try {
      final deleted = await GlobalState.dataProvider
          .deletePendingRepairUpdate(widget.repairUuid);
      if (!mounted) return;
      if (!deleted) {
        _endUnsentBusy();
        _showSnack(
            message: RepairCardStrings.deleteUnsentIncomplete, ok: false);
        await _load();
        return;
      }
      _endUnsentBusy(() {
        // Форма — серверная: своё обходчик только что удалил.
        _userEdited = false;
      });
      await _load();
    } catch (e) {
      if (!mounted) return;
      _endUnsentBusy();
      _showSnack(message: _messageOf(e), ok: false);
    }
  }

  /// «Отправить мою правку» — поверх того, что на сервере сейчас.
  Future<void> _resendMine() async {
    if (_isUnsentBusy || _isSaving || _isPhotoBusy) return;
    final existing = _pendingUpdate;
    _beginUnsentBusy(
      retrying: true,
      update: existing,
    );
    try {
      if (existing?.submitForReview == true) {
        final photoError = await _validatePendingPhotosBeforeSubmit();
        if (!mounted) return;
        if (photoError != null) {
          _endUnsentBusy();
          _showSnack(message: photoError, ok: false);
          return;
        }
      }
      API.retryConnectionNow();
      if (existing != null && !existing.photosOnly && _editable) {
        final formComment = _commentController.text.trim();
        final formConsumptions = List<RepairConsumption>.from(_consumptions);
        final formChanged = formComment != existing.comment.trim() ||
            !Repair.sameConsumptions(formConsumptions, existing.consumptions);
        if (formChanged) {
          await _queueUpdate(
            submitForReview: existing.submitForReview,
            clearRejection: false,
          );
          if (!mounted) return;
        }
      }
      await GlobalState.dataProvider
          .resendRepairUpdateOverServer(widget.repairUuid);
      if (!mounted) return;
      final delivered = _pendingUpdate == null;
      _endUnsentBusy(() {
        if (delivered) _userEdited = false;
      });
      await _load();
    } catch (e) {
      if (!mounted) return;
      _endUnsentBusy();
      _showSnack(message: _messageOf(e), ok: false);
    }
  }

  /// «Отменить мою правку»: в карточке — то, что на сервере. Снимки, ещё не
  /// загруженные, не теряются — их файлы есть только на телефоне; поля
  /// правки приводятся к серверным ([_dropQueuedFieldsKeepingPhotos]), для
  /// этого нужна свежая карточка, а значит связь.
  ///
  /// Если связи нет или сервер не отдал карточку (403/404), не запираем
  /// обходчика в тупике: предлагаем подождать связь (чтобы сохранить фото)
  /// либо удалить неотправленную правку целиком вместе с локальными фото.
  Future<void> _discardMine() async {
    final provider = GlobalState.dataProvider;
    final update = _pendingUpdate;
    if (update == null) return;
    _beginUnsentBusy();
    try {
      if (update.hasPhotoWork) {
        API.retryConnectionNow();
        if (!await GlobalState.hasConnectionToServer) {
          if (!mounted) return;
          _endUnsentBusy();
          await _offerFullDeleteAfterDiscardFailure(update, offline: true);
          return;
        }
        final fresh = await API().getRepair(widget.repairUuid);
        await _dropQueuedFieldsKeepingPhotos(fresh);
      } else {
        final deleted = await provider.deletePendingRepairUpdate(
          widget.repairUuid,
        );
        if (!mounted) return;
        if (!deleted) {
          _endUnsentBusy();
          _showSnack(
            message: RepairCardStrings.deleteUnsentIncomplete,
            ok: false,
          );
          await _load();
          return;
        }
      }
      if (!mounted) return;
      _endUnsentBusy(() {
        // Форма — серверная: своё обходчик только что отменил.
        _userEdited = false;
      });
      await _load();
    } catch (e) {
      if (!mounted) return;
      _endUnsentBusy();
      if (update.hasPhotoWork && (isOfflineError(e) || isRepairOutOfScope(e))) {
        await _offerFullDeleteAfterDiscardFailure(
          update,
          offline: isOfflineError(e),
        );
        return;
      }
      _showSnack(message: _messageOf(e), ok: false);
    }
  }

  /// Диалог выхода из тупика при 412 + локальные фото, когда загрузить
  /// серверный ремонт для сохранения фото нельзя (нет связи либо 403/404).
  Future<void> _offerFullDeleteAfterDiscardFailure(
    PendingRepairUpdate update, {
    required bool offline,
  }) async {
    final confirmed = await showConfirmDialog(
      context,
      icon: offline ? Icons.wifi_off_rounded : Icons.warning_amber_rounded,
      tone: DialogTone.warning,
      title: offline
          ? RepairCardStrings.discardOfflinePhotosTitle
          : RepairCardStrings.discardNoAccessPhotosTitle,
      body: offline
          ? RepairCardStrings.discardOfflinePhotosBody
          : RepairCardStrings.discardNoAccessPhotosBody,
      note: RepairStrings.deleteIrreversible,
      noteTinted: true,
      confirmLabel: RepairCardStrings.discardDeleteAllConfirm,
      confirmIcon: Icons.delete_outline_rounded,
      destructive: true,
      cancelLabel: offline
          ? RepairCardStrings.discardWaitConnection
          : RepairStrings.cancel,
    );
    if (!confirmed || !mounted) return;
    _beginUnsentBusy();
    try {
      final deleted = await GlobalState.dataProvider
          .deletePendingRepairUpdate(widget.repairUuid);
      if (!mounted) return;
      if (!deleted) {
        _endUnsentBusy();
        _showSnack(
          message: RepairCardStrings.deleteUnsentIncomplete,
          ok: false,
        );
        await _load();
        return;
      }
      _endUnsentBusy(() {
        _userEdited = false;
      });
      await _load();
    } catch (e) {
      if (!mounted) return;
      _endUnsentBusy();
      _showSnack(message: _messageOf(e), ok: false);
    }
  }

  /// Блок «Сейчас на сервере» — что изменили, пока карточка была открыта.
  Widget _serverNowBlock(ColorScheme cs, PendingRepairUpdate update) {
    final tt = Theme.of(context).textTheme;
    final snapshot = repairServerSnapshot(update.serverState);
    final status = snapshot?.status;
    final targetPath = snapshot?.targetPath;
    final count = snapshot?.consumptionCount;
    final lines = [
      if (status != null)
        RepairCardStrings.serverNowStatus(RepairStatuses.displayName(status)),
      if (targetPath != null && targetPath.isNotEmpty)
        RepairCardStrings.serverNowComponent(targetPath),
      RepairCardStrings.serverNowComment(snapshot?.comment ?? ''),
      if (count != null) RepairCardStrings.serverNowConsumptions(count),
    ];
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppConstants.spacingMD),
      decoration: BoxDecoration(
        color: cs.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(AppConstants.radiusMD),
        border: Border.all(
          color: cs.outlineVariant,
          width: AppConstants.borderWidthThin,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            RepairCardStrings.serverNowLabel,
            style: tt.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 2),
          for (final line in lines)
            ComponentPathText(
              line,
              style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
            ),
        ],
      ),
    );
  }

  /// Отправленный черновик заблокирован (`_submittedDraft == true`), а из-за
  /// проблемных снимков отправка не пройдёт, пока обходчик не вернётся в
  /// редактирование и не удалит/переснимет кадры (при этом молчаливое удаление
  /// фото без снятия `submitForReview` сразу унесло бы ремонт на рассмотрение
  /// без замены снимка).
  bool _needsReturnToEditing(PendingRepair? draft, bool rejected) =>
      draft != null &&
      draft.submitForReview &&
      (draft.photoErrors.isNotEmpty ||
          (rejected && draft.kind == RepairConflictKind.photosRejected));

  /// Третья кнопка блока — та, что зависит от причины отказа.
  ///
  /// `null` — делать нечего: сервер отказал окончательно, и остаётся только
  /// скопировать данные и удалить. Иначе либо переносим в свой ремонт, либо
  /// возвращаем черновик в редактирование, либо пробуем отправить ещё раз.
  Widget? _unsentPrimaryAction(
      PendingRepair? draft, PendingRepairUpdate? update, bool rejected) {
    final busy = _isUnsentBusy || _isSaving || _isPhotoBusy;
    // Ремонт больше не виден обходчику — повтор отправки упрётся в тот же
    // отказ. Остаются копирование и удаление: накопленное можно забрать.
    if (_outOfScope) return null;
    if (_needsReturnToEditing(draft, rejected)) {
      return ElevatedButton.icon(
        onPressed: busy ? null : () => _cancelSubmit(draft!),
        icon: const AppSvgIcon(AppSvgIcon.editSquare, size: 19),
        label: const Text(RepairCardStrings.returnToEditing),
      );
    }
    if (draft != null && rejected) {
      final kind = _conflictKind(draft, null);
      if (kind.canRecreateWithoutComponent) {
        return ElevatedButton.icon(
          onPressed: busy ? null : _recreateWithoutComponent,
          icon: const Icon(Icons.add_rounded, size: 20),
          label: const Text(ConflictStrings.recreateWithoutComponent),
        );
      }
      if (kind.canRecreateWithoutNorm) {
        return ElevatedButton.icon(
          onPressed: busy ? null : _recreateWithoutNorm,
          icon: const Icon(Icons.add_rounded, size: 20),
          label: const Text(ConflictStrings.recreateWithoutNorm),
        );
      }
      final blocking = _blockingRepair(draft);
      if (kind.canTransfer && blocking != null) {
        return ElevatedButton.icon(
          onPressed: busy ? null : () => _transferDraft(blocking),
          icon: const Icon(Icons.move_down_rounded, size: 20),
          label: Text(ConflictStrings.transferTo(blocking.id)),
        );
      }
    }
    // Ремонт изменили на сервере (412): обходчик видит, что там сейчас, и
    // отправляет свою правку поверх осознанно (решение 22.11).
    if (_isChangedOnServer(update, rejected)) {
      return ElevatedButton.icon(
        onPressed: busy ? null : _resendMine,
        icon: _isUnsentRetrying
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const AppSvgIcon(AppSvgIcon.sendPaperPlane, size: 19),
        label: Text(
          _isUnsentRetrying
              ? ScanConflictStrings.sending
              : RepairCardStrings.sendMine,
        ),
      );
    }
    // Конфликт 412 без полученного снимка/сильного ETag: не запираем в тупик
    // через `isFinal` — оставляем кнопку «Повторить отправку», чтобы перечитать
    // актуальный `edit-state` и показать отличия либо отправить правку.
    final isIncompleteServerConflict = update != null &&
        rejected &&
        update.kind == RepairConflictKind.changedOnServer &&
        !_isChangedOnServer(update, rejected);
    // Окончательный отказ повторять бессмысленно: сервер ответит тем же.
    // Пока связи нет, отказа ещё не было — «повторить» значит «отправить
    // сейчас», не дожидаясь очередного прохода очереди.
    if (rejected &&
        !isIncompleteServerConflict &&
        _conflictKind(draft, update).isFinal) {
      return null;
    }
    return ElevatedButton.icon(
      onPressed: busy ? null : () => _retryUnsent(draft, update),
      icon: _isUnsentRetrying
          ? const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.refresh_rounded, size: 20),
      label: Text(
        _isUnsentRetrying ? ScanConflictStrings.sending : ConflictStrings.retry,
      ),
    );
  }

  /// Кладёт неотправленные данные в буфер обмена.
  ///
  /// Берём из формы, а не из сохранённой записи: обходчик мог только что
  /// дописать комментарий или добавить позицию расхода и ещё не нажать
  /// «Сохранить» — скопировать надо то, что он видит на экране.
  Future<void> _copyUnsent() async {
    // `_repair` подходит и черновику: у него это `PendingRepair.toRepair()`,
    // где уже собраны оборудование, норма, ответственный и даты. Отдельной
    // ветки на черновик не нужно.
    final repair = _repair;
    if (repair == null) return;
    await Clipboard.setData(ClipboardData(
      text: repairClipboardText(
        repair: repair,
        comment: _commentController.text,
        consumptions: _consumptions,
      ),
    ));
    if (!mounted) return;
    _showSnack(message: ConflictStrings.copied, ok: true);
  }

  /// Блок неотправленного — последним в форме, под расходом.
  ///
  /// Раньше на его месте была красная полоса поверх карточки с кнопкой
  /// «Разобраться», уводившей на отдельный экран. Экран показывал те же
  /// комментарий и расход второй раз, а его заголовок настоящую причину не
  /// называл. Теперь здесь только действия: отправить ещё раз или перенести —
  /// и скопировать данные, чтобы передать их администратору.
  ///
  /// Причина отказа показывается здесь же. Прежде её намеренно не выводили —
  /// считалось, что формулировки сервера служебные. На деле их переводит
  /// `repairErrorMessage`, и обходчик получает «Для этого оборудования уже
  /// есть ремонт» или «Недостаточно ЗИП на складе» — то, по чему видно, что
  /// делать. Без этого текста единственным местом, где причина вообще
  /// появлялась, был снекбар после «Повторить», а при окончательном отказе
  /// этой кнопки нет — и ремонт молча не уходил.
  List<Widget> _buildUnsentSection(ColorScheme cs) {
    final tt = Theme.of(context).textTheme;
    final holdSnapshot = _isUnsentBusy && _isUnsentRetrying;
    final draft = holdSnapshot && _frozenUnsentDraft != null
        ? _frozenUnsentDraft
        : _activeDraft;
    final update = draft == null
        ? (holdSnapshot && _frozenUnsentUpdate != null
            ? _frozenUnsentUpdate
            : _pendingUpdate)
        : null;
    if (draft == null && update == null) return const [];
    final rejected = draft?.isRejected ?? update!.isRejected;
    final reason = draft?.lastError ?? update?.lastError;
    final photoErrors =
        draft?.photoErrors ?? update?.photoErrors ?? const <String, String>{};
    final extraPhotoError = photoErrors.isNotEmpty &&
            (!rejected ||
                (draft?.kind ?? update?.kind) !=
                    RepairConflictKind.photosRejected)
        ? photoErrors.values.first
        : null;
    final busy = _isSaving || _isUnsentBusy || _isPhotoBusy;
    final primary = _unsentPrimaryAction(draft, update, rejected);
    return [
      Divider(color: cs.outlineVariant, height: AppConstants.spacingLG * 2),
      _SectionLabel(RepairCardStrings.labelUnsent),
      const SizedBox(height: AppConstants.spacingSM),
      // Отказ — плашкой в цвет ошибки; ожидание связи — обычным пояснением.
      Container(
        width: double.infinity,
        padding: const EdgeInsets.all(AppConstants.spacingMD),
        decoration: BoxDecoration(
          color: rejected
              ? cs.error.withValues(alpha: 0.12)
              : cs.surfaceContainerLowest,
          borderRadius: BorderRadius.circular(AppConstants.radiusMD),
          border: rejected
              ? null
              : Border.all(
                  color: cs.outlineVariant,
                  width: AppConstants.borderWidthThin,
                ),
        ),
        // Без значка: цвет плашки и так отличает отказ от ожидания связи, а
        // текст при этом отбит от краёв одинаково со всех сторон.
        child: Text(
          rejected
              ? (reason ?? RepairCardStrings.unsentRejectedFallback)
              : _submittedDraft
                  ? RepairCardStrings.unsentSubmitted
                  // Правка ремонта, который перенесли на будущее: очередь
                  // ждёт его начала, а не связи.
                  : update != null && (_repair?.isScheduled ?? false)
                      ? RepairCardStrings.unsentWaitsForStart
                      : RepairStrings.draftWaiting,
          style: tt.bodySmall?.copyWith(
            color: rejected ? cs.error : cs.onSurfaceVariant,
          ),
        ),
      ),
      if (extraPhotoError != null) ...[
        const SizedBox(height: AppConstants.spacingSM),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(AppConstants.spacingMD),
          decoration: BoxDecoration(
            color: cs.error.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(AppConstants.radiusMD),
          ),
          child: Text(
            extraPhotoError,
            style: tt.bodySmall?.copyWith(color: cs.error),
          ),
        ),
      ],
      const SizedBox(height: AppConstants.spacingSM),
      // Ремонт изменили на сервере — что там сейчас, прямо под причиной.
      if (_isChangedOnServer(update, rejected)) ...[
        _serverNowBlock(cs, update!),
        const SizedBox(height: AppConstants.spacingSM),
      ],
      // В столбик, а не в строку: подписи со значком в половину ширины не
      // помещаются. Первой — та, что зависит от причины отказа.
      if (primary != null) ...[
        SizedBox(
          width: double.infinity,
          height: AppConstants.buttonHeight,
          child: primary,
        ),
        const SizedBox(height: AppConstants.spacingSM),
      ],
      if (_isChangedOnServer(update, rejected) ||
          (update != null &&
              rejected &&
              update.kind == RepairConflictKind.changedOnServer)) ...[
        SizedBox(
          width: double.infinity,
          height: AppConstants.buttonHeight,
          child: OutlinedButton.icon(
            onPressed: busy ? null : _discardMine,
            icon: AppSvgIcon(AppSvgIcon.undoBack, size: 19, color: cs.onSurface),
            label: const Text(RepairCardStrings.discardMine),
          ),
        ),
        const SizedBox(height: AppConstants.spacingSM),
      ] else if (draft != null) ...[
        SizedBox(
          width: double.infinity,
          height: AppConstants.buttonHeight,
          child: OutlinedButton.icon(
            onPressed: busy ? null : () => _deleteDraft(draft),
            icon: Icon(Icons.delete_outline_rounded, size: 20, color: cs.error),
            label: Text(
              (draft.serverUuid ?? '').isNotEmpty
                  ? RepairCardStrings.deleteUnsent
                  : RepairCardStrings.deleteDraft,
              style: TextStyle(color: cs.error),
            ),
          ),
        ),
        const SizedBox(height: AppConstants.spacingSM),
      ]
      // Удаление правки из «Не отправлено» (и отклонённой, и застрявшей).
      else if (update != null) ...[
        SizedBox(
          width: double.infinity,
          height: AppConstants.buttonHeight,
          child: OutlinedButton.icon(
            onPressed: busy ? null : () => _deleteUnsentUpdate(update),
            icon: Icon(Icons.delete_outline_rounded, size: 20, color: cs.error),
            label: Text(
              RepairCardStrings.deleteUnsent,
              style: TextStyle(color: cs.error),
            ),
          ),
        ),
        const SizedBox(height: AppConstants.spacingSM),
      ],
      // Отмена отправки — только у черновика: у правки существующего ремонта
      // «Отправить» означает смену статуса на сервере, и локально её не
      // отменить. Если кнопка «Вернуть в редактирование» уже поднята наверх
      // как основная, вторую такую же снизу не дублируем.
      if (draft != null &&
          draft.submitForReview &&
          !_needsReturnToEditing(draft, rejected)) ...[
        SizedBox(
          width: double.infinity,
          height: AppConstants.buttonHeight,
          child: OutlinedButton.icon(
            onPressed: busy ? null : () => _cancelSubmit(draft),
            icon: AppSvgIcon(
              rejected ? AppSvgIcon.editSquare : AppSvgIcon.undoBack,
              size: 19,
              color: cs.onSurface,
            ),
            label: Text(
              rejected
                  ? RepairCardStrings.returnToEditing
                  : RepairCardStrings.cancelSubmit,
            ),
          ),
        ),
        const SizedBox(height: AppConstants.spacingSM),
      ],
      SizedBox(
        width: double.infinity,
        height: AppConstants.buttonHeight,
        child: OutlinedButton.icon(
          onPressed: busy ? null : _copyUnsent,
          // Значок чёрным, а не в цвет подписи: копирование — служебное
          // действие, и выделять его наравне с отправкой незачем.
          icon: Icon(Icons.copy_rounded, size: 20, color: cs.onSurface),
          label: const Text(ConflictStrings.copyToClipboard),
        ),
      ),
    ];
  }

  Widget _buildBody(ColorScheme cs, Repair? repair) {
    if (repair == null && _isLoading) {
      return const Column(
        children: [
          LinearProgressIndicator(minHeight: 2),
          Expanded(child: SizedBox.shrink()),
        ],
      );
    }
    // Ремонт больше не виден обходчику. Карточку прячем, только если на ней
    // нет его неотправленной правки: её он должен иметь возможность
    // скопировать или удалить, а блок «Не отправлено» с причиной это даёт.
    if (_outOfScope &&
        GlobalState.dataProvider.pendingUpdateFor(widget.repairUuid) == null &&
        _linkedDraft == null) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          EmptyState(
            icon: Icons.lock_outline_rounded,
            title: RepairCardStrings.outOfScopeTitle,
            hint: RepairCardStrings.outOfScopeHint,
            action: ElevatedButton(
              onPressed: () => GoRouter.of(context).backOr('/repairs'),
              child: const Text(RepairCardStrings.toRepairs),
            ),
          ),
        ],
      );
    }
    if (repair == null) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: const [
          EmptyState(
            icon: Icons.cloud_off_rounded,
            title: RepairCardStrings.loadFailedTitle,
            hint: RepairCardStrings.loadFailedHint,
          ),
        ],
      );
    }

    // Полоса снимков собирается один раз: она нужна и счётчику в заголовке,
    // и самой полосе.
    final photos = _photoViews;

    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(
        AppConstants.spacingMD,
        AppConstants.spacingMD,
        AppConstants.spacingMD,
        AppConstants.spacingXL,
      ),
      children: [
        // Причина, по которой ремонт не уехал, теперь стоит внизу формы —
        // см. [_buildUnsentSection].
        // Показываем и когда карточка не нашлась вовсе (`_failed`), и когда
        // она есть, но неполная. Второе куда коварнее: экран выглядит
        // заполненным, а комментарий, фото и расход пусты — не потому, что их
        // нет, а потому, что список ремонтов их не отдаёт.
        // Пока запрос в пути, плашки нет: подробности ещё могут прийти, а
        // плашка, тут же исчезая, сдвигала всю карточку — это и выглядело
        // как показ другой карточки (замечание 12).
        if (_failed || (!repair.detailsLoaded && !_isLoading)) ...[
          // Без значка и по центру — как остальные полосы про отсутствие связи.
          // Запертая карточка ([_detailsMissing]) говорит, почему заперта.
          // Неотправленная правка карточку не запирает — там прежний текст.
          _Banner(
            text: _detailsMissing && _workAllowed
                ? RepairCardStrings.staleDataLockedBanner
                : RepairCardStrings.staleDataBanner,
          ),
          if (_detailsMissing) ...[
            const SizedBox(height: AppConstants.spacingSM),
            // Потянуть вниз можно и так, но кнопка на виду: без подробностей
            // ремонт не поправить, и обходчик должен сразу видеть, что делать.
            SizedBox(
              width: double.infinity,
              height: AppConstants.buttonHeight,
              child: OutlinedButton.icon(
                onPressed: _reloadByUser,
                icon: const Icon(Icons.refresh_rounded, size: 20),
                label: const Text(RepairCardStrings.retryLoad),
              ),
            ),
          ],
          const SizedBox(height: AppConstants.spacingMD),
        ],
        // Ремонт вне статуса «Открыт» правкам не подлежит — говорим об этом
        // сразу, а не оставляем гадать, почему всё серое.
        // Ремонт больше не виден обходчику, но на карточке его неотправленная
        // правка — поэтому она и не заменена заглушкой. Говорим прямо, почему
        // всё заперто, и что с накопленным можно сделать.
        if (_outOfScope) ...[
          const _Banner(
            text: RepairCardStrings.outOfScopeBanner,
            warning: true,
          ),
          const SizedBox(height: AppConstants.spacingMD),
        ] else if (repair.isScheduled) ...[
          // Запланированный — плашка под карточкой оборудования, как на
          // макете 14d: она про оборудование, а не про запрет правки.
        ] else if (!_workAllowed && !repair.isUnassigned) ...[
          // Без значка: текст занимает всю ширину, и отступы со всех сторон
          // получаются одинаковыми — плашка выглядит ровно.
          //
          // Цвет по статусу: «на рассмотрении» оранжевым — работа сдана, ждём
          // администратора; «закрыт» нейтрально-серым — это уже не
          // предупреждение, а констатация.
          // Открытый, не отправленный и всё же запертый — значит, по роли
          // или ремонт чужой: нейтрально, это не предупреждение о сроках.
          _Banner(
            text: repair.isOpen && !_submittedDraft && _workBlock != null
                ? _workBlock!
                : repair.isClosed
                    ? RepairCardStrings.lockedClosed
                    : RepairCardStrings.lockedUnderReview,
            warning: !repair.isClosed &&
                !(repair.isOpen && !_submittedDraft && _workBlock != null),
          ),
          const SizedBox(height: AppConstants.spacingMD),
        ],
        _EquipmentCard(repair: repair),
        // Запланированный ремонт ещё не начался (макеты 14d, 14d-2). Правка
        // по нему обходчику недоступна — сервер даёт работу только по
        // открытому, — поэтому поля заперты и кнопок нет ([_editable]).
        if (repair.isScheduled && !_outOfScope) ...[
          const SizedBox(height: AppConstants.spacingMD),
          _Banner(
            text: _equipmentBusyByOther(repair)
                ? RepairCardStrings.scheduledBusyByOther
                : RepairCardStrings.scheduledOn(
                    DateFormat('dd.MM.yyyy HH:mm')
                        .format(CompanyTime.of(repair.startedAt)),
                  ),
          ),
        ],
        const SizedBox(height: AppConstants.spacingLG),
        _SectionLabel(RepairCardStrings.labelDetails),
        const SizedBox(height: AppConstants.spacingSM),
        _DetailsGrid(repair: repair),
        if (repair.isUnderReview) ...[
          const SizedBox(height: AppConstants.spacingLG),
          _LockedStartDate(repair: repair),
        ],
        const SizedBox(height: AppConstants.spacingLG),
        if (_detailsPending)
          const _DetailsLoading()
        else ...[
          _SectionLabel(RepairCardStrings.labelComment),
          const SizedBox(height: AppConstants.spacingSM),
          TextField(
            controller: _commentController,
            enabled: _editable,
            minLines: 3,
            maxLines: 6,
            maxLength: _commentLimit,
            onChanged: (_) => setState(_markEdited),
            decoration: const InputDecoration(
              hintText: RepairCardStrings.commentHint,
            ),
          ),
          const SizedBox(height: AppConstants.spacingSM),
          _SectionLabel(
            RepairCardStrings.labelPhotos,
            // Считаем и неотправленные: предел в десять снимков сервер проверяет
            // по факту, и обходчик должен видеть, сколько наберётся после
            // отправки, а не сколько уже доехало.
            trailing: _CountChip(
              count: photos.length,
              total: _PhotoStrip.maxPhotos,
            ),
          ),
          const SizedBox(height: AppConstants.spacingSM),
          _PhotoStrip(
            photos: photos,
            editable: _editable,
            busy: _isPhotoBusy || _isUnsentBusy,
            onAdd: _addPhoto,
            onRemove: (view) {
              final local = view.localPath;
              if (local != null) {
                _removeLocalPhoto(local);
              } else {
                _removePhoto(view.remote!);
              }
            },
          ),
          const SizedBox(height: AppConstants.spacingSM),
          // Разделитель раньше рисовала сама секция расхода. Теперь секция общая
          // с экраном осмотра, где она стоит между другими блоками формы и
          // отбивка сверху не нужна, — поэтому здесь она своя.
          Divider(color: cs.outlineVariant, height: AppConstants.spacingLG * 2),
          SparePartConsumptionSection(
            lines: _consumptionLines,
            // Без права на ЗИП каталог пуст — позицию выбрать не из чего.
            editable: _editable && _canEditConsumption,
            // Ремонт закрыт — значит ЗИП уже списан со склада, и сравнение
            // расхода с остатком дало бы ложную тревогу про позицию, которая
            // как раз этим ремонтом и была списана.
            showStockWarnings: !repair.isClosed,
            // Пустой блок означает разное. Если карточку читали целиком —
            // расхода действительно нет. Если нет (открыли по кэшу без связи, а
            // список расход не отдаёт) — мы просто не знаем, и говорить
            // «списания не будет» нельзя: это и создавало ощущение, что расход
            // пропал.
            //
            // Черновик сюда не попадает: `PendingRepair.toRepair` ставит
            // отметку сам — его расход лежит в очереди целиком.
            emptyNote: _editable && !_canEditConsumption
                ? RepairCardStrings.consumptionNoAccessNote
                : repair.detailsLoaded
                    ? RepairCardStrings.consumptionEmptyNote
                    : RepairCardStrings.consumptionUnknownNote,
            hasNorm: repair.normItems.isNotEmpty,
            // Кнопка гаснет, когда добавлять уже нечего (п. 4.3.9 отчёта):
            // нажимать её ради снекбара «всё добавлено» бессмысленно.
            canFillFromNorm: _missingNormItems.isNotEmpty,
            onAdd: _addPosition,
            onFillFromNorm: _fillFromNorm,
            onChangeQuantity: _changeQuantity,
            onSetQuantity: _setQuantity,
            onRemove: _removePosition,
          ),
        ],
        ..._buildUnsentSection(cs),
        // История изменений (макет 14i) — внизу карточки: точки входа на
        // макете нет, так решено. Только у ремонта на сервере: у черновика
        // истории нет. Экран сам скажет, если связи нет.
        if (repair.id > 0 && repair.uuid.isNotEmpty) ...[
          const SizedBox(height: AppConstants.spacingLG),
          Divider(height: 1, thickness: 0.5, color: cs.outlineVariant),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.history_rounded, color: cs.onSurfaceVariant),
            title: const Text(RepairHistoryStrings.entry),
            trailing:
                Icon(Icons.chevron_right_rounded, color: cs.onSurfaceVariant),
            onTap: () => GoRouter.of(context)
                .push('/repairs/${repair.uuid}/history', extra: repair.id),
          ),
        ],
      ],
    );
  }

  Widget? _buildBottomBar(Repair? repair) {
    if (repair == null) return null;
    // Ремонт вне области обходчика: ни «Взять в работу», ни «Сохранить» и
    // «Отправить» — сервер откажет. Заглушка или блок «Не отправлено» на
    // экране объясняют почему.
    if (_outOfScope) return null;
    if (repair.isUnassigned && repair.isOpen) {
      // Взять ремонт не даёт роль или сервер (ремонт вне области роли) —
      // кнопка остаётся (так видно, что ремонт свободный), но с замком и
      // объясняет, почему не нажимается.
      if (!canClaimRepair(
        repair,
        roleCanWork: GlobalState.dataProvider.sectionAccess.repairWork,
      )) {
        return _BottomBar(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () =>
                    showNoAccessDialog(context, AccessStrings.repairWork),
                icon: const NoAccessIcon(),
                label: const Text(RepairCardStrings.claim),
              ),
            ),
          ],
        );
      }
      return _BottomBar(
        children: [
          Expanded(
            // Без значка — остаётся один текст. Спиннер на время запроса
            // подставляется вместо него, иначе кнопка выглядела бы
            // неотзывчивой: другой обратной связи у неё нет.
            child: ElevatedButton(
              onPressed: _isClaiming ? null : _claim,
              child: _isClaiming
                  ? const _ButtonSpinner()
                  : const Text(RepairCardStrings.claim),
            ),
          ),
        ],
      );
    }
    // Без подробностей панель остаётся, но кнопки заперты ([_detailsMissing]):
    // исчезая на время загрузки, она сдвигала бы карточку при каждом открытии.
    if (!_workAllowed) return null;
    return _BottomBar(
      children: [
        Expanded(
          child: OutlinedButton(
            onPressed: _hasChanges &&
                    !_isSaving &&
                    !_isUnsentBusy &&
                    !_isPhotoBusy &&
                    !_detailsMissing
                ? _save
                : null,
            child: const Text(RepairCardStrings.save),
          ),
        ),
        const SizedBox(width: AppConstants.spacingMD),
        Expanded(
          child: ElevatedButton.icon(
            // Сохранять можно, а отправлять на рассмотрение сервер не даёт —
            // кнопка неактивна, а не ведёт в заведомый отказ.
            onPressed: _isSaving ||
                    _isUnsentBusy ||
                    _isPhotoBusy ||
                    _detailsMissing ||
                    !canSubmitRepair(repair)
                ? null
                : _submit,
            icon: _isSaving
                ? const _ButtonSpinner()
                : const Icon(Icons.send_rounded),
            label: const Text(RepairCardStrings.submit),
          ),
        ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────
// Паспорт оборудования
// ─────────────────────────────────────────────────────────────────────────
class _EquipmentCard extends StatelessWidget {
  final Repair repair;

  const _EquipmentCard({required this.repair});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Card(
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
                borderRadius: BorderRadius.circular(AppConstants.radiusMD),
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
                  Text(
                    repair.equipmentName.isEmpty
                        ? RepairStrings.equipmentUnknown
                        : repair.equipmentName,
                    style:
                        tt.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                  ),
                  if (repair.equipmentTypeModel != null &&
                      repair.equipmentTypeModel!.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      repair.equipmentTypeModel!,
                      style:
                          tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
                    ),
                  ],
                  if ((repair.targetPath ?? '').isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        ComponentKindIcon(
                          kind: repair.targetKind ?? 'node',
                          color: cs.onSurfaceVariant,
                          boxSize: 16,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: ComponentPathText(
                            repair.targetPath!,
                            style: tt.bodySmall?.copyWith(
                              color: cs.onSurface,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────
// Детали ремонта — две колонки, только чтение
// ─────────────────────────────────────────────────────────────────────────
class _DetailsGrid extends StatelessWidget {
  final Repair repair;

  const _DetailsGrid({required this.repair});

  static String _formatDate(DateTime value) =>
      DateFormat('dd.MM.yyyy HH:mm').format(CompanyTime.of(value));

  @override
  Widget build(BuildContext context) {
    // Исполнитель и должность — два разных реквизита, как в админке. Раньше
    // они склеивались в одну строку («тест (не назначен)»), и у свободного
    // ремонта выходило, будто ответственный есть, просто со скобкой.
    final responsible =
        repair.responsibleUserFullname?.trim().isNotEmpty == true
            ? repair.responsibleUserFullname!
            : RepairCardStrings.responsibleNone;
    final role = repair.responsibleRoleName?.trim().isNotEmpty == true
        ? repair.responsibleRoleName!
        : RepairCardStrings.responsibleRoleNone;

    // У открытого ремонта длительность идёт до текущего момента и считается
    // на телефоне, от даты начала: строка сервера застыла бы на синхронизации
    // (см. [Repair.durationAt]). Само поле обновляется раз в минуту —
    // [_DurationField].
    final duration = repair.durationAt(DateTime.now());

    // Порядок: ответственный, должность, норма расхода, дата начала, дата
    // окончания, длительность. Поля, которых у ремонта ещё нет (окончание у
    // открытого, длительность у черновика), просто не показываются — пустая
    // подпись сбивала бы. Раскладываем по два в ряд, добивая непарное пустой
    // ячейкой.
    final fields = <Widget>[
      _Field(
        label: RepairCardStrings.fieldResponsible,
        value: responsible,
      ),
      _Field(
        label: RepairCardStrings.fieldResponsibleRole,
        value: role,
      ),
      _Field(
        label: RepairCardStrings.fieldNorm,
        value: repair.consumptionNormName?.trim().isNotEmpty == true
            ? repair.consumptionNormName!
            : RepairCardStrings.normNotSet,
      ),
      // На рассмотрении дата начала — отдельным блоком с замком под сеткой
      // ([_LockedStartDate], макет 14g).
      if (!repair.isUnderReview)
        _Field(
          label: RepairCardStrings.fieldStartedAt,
          value: _formatDate(repair.startedAt),
        ),
      if (repair.underReviewAt != null)
        _Field(
          label: RepairCardStrings.fieldFinishedAt,
          value: _formatDate(repair.underReviewAt!),
        ),
      if (duration != null && duration.isNotEmpty)
        _DurationField(repair: repair),
    ];

    return Column(
      children: [
        for (var i = 0; i < fields.length; i += 2) ...[
          if (i > 0) const SizedBox(height: AppConstants.spacingMD),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: fields[i]),
              const SizedBox(width: AppConstants.spacingMD),
              Expanded(
                child: i + 1 < fields.length
                    ? fields[i + 1]
                    : const SizedBox.shrink(),
              ),
            ],
          ),
        ],
      ],
    );
  }
}

/// Дата начала ремонта на рассмотрении — с замком и пояснением (макет 14g).
///
/// Пока ремонт на рассмотрении, сервер дату начала менять не даёт («Start
/// date cannot be changed while repair is under review»). Обходчику её не
/// поменять и в других статусах — права на правку ремонта у него нет, — но
/// здесь запрет от самого статуса, и о нём стоит сказать прямо.
class _LockedStartDate extends StatelessWidget {
  final Repair repair;

  const _LockedStartDate({required this.repair});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final start = CompanyTime.of(repair.startedAt);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        _SectionLabel(
          RepairCardStrings.labelStartedAt,
          trailing: Text(
            RepairStrings.timeZone(
              CompanyTime.now().timeZoneOffset,
              zoneName: CompanyTime.zoneName,
            ),
            style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
          ),
        ),
        const SizedBox(height: AppConstants.spacingSM),
        Row(
          children: [
            Expanded(
              child: _LockedValue(DateFormat('dd.MM.yyyy').format(start)),
            ),
            const SizedBox(width: AppConstants.spacingMD),
            Expanded(child: _LockedValue(DateFormat('HH:mm').format(start))),
          ],
        ),
        const SizedBox(height: AppConstants.spacingSM),
        Text(
          RepairCardStrings.startedAtLockedUnderReview,
          style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
        ),
      ],
    );
  }
}

/// Запертое поле: серая заливка, приглушённый текст, замок справа.
class _LockedValue extends StatelessWidget {
  final String value;

  const _LockedValue(this.value);

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Container(
      height: AppConstants.textFieldHeight,
      padding: const EdgeInsets.symmetric(horizontal: AppConstants.spacingMD),
      decoration: BoxDecoration(
        color: cs.surfaceContainer,
        borderRadius: BorderRadius.circular(AppConstants.radiusMD),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              value,
              style: tt.bodyLarge?.copyWith(color: cs.onSurfaceVariant),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          Icon(Icons.lock_outline_rounded,
              size: 20, color: cs.onSurfaceVariant),
        ],
      ),
    );
  }
}

class _Field extends StatelessWidget {
  final String label;
  final String value;

  const _Field({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w600,
            height: 1.3,
            color: cs.onSurface,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          value,
          style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
        ),
      ],
    );
  }
}

/// Поле «Длительность», которое у открытого ремонта идёт само.
///
/// Длительность открытого ремонта — до текущего момента ([Repair.durationAt]),
/// и без таймера застыла бы в открытой карточке: прошла минута, а поле всё
/// показывает «0 мин». Перестраивается только это поле — форма, комментарий
/// и расход ЗИП не трогаются, введённое не сбрасывается.
///
/// Таймер — на рубеж следующей минуты длительности (от [Repair.startedAt]),
/// а не каждые 60 секунд от открытия: значение меняется ровно тогда, когда
/// меняется число минут. Только у открытого ремонта на сервере — у
/// остальных длительность не меняется ([Repair.durationAt] отдаёт строку
/// сервера).
class _DurationField extends StatefulWidget {
  final Repair repair;

  const _DurationField({required this.repair});

  @override
  State<_DurationField> createState() => _DurationFieldState();
}

class _DurationFieldState extends State<_DurationField> {
  Timer? _tick;

  bool get _isLive => widget.repair.isOpen && widget.repair.id > 0;

  @override
  void initState() {
    super.initState();
    _schedule();
  }

  @override
  void didUpdateWidget(covariant _DurationField oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Карточка перестраивается часто — на каждый символ комментария, — а
    // таймер переставляем, только если сменилось то, от чего он зависит:
    // ремонт отправлен на рассмотрение, пришёл с сервера с другой датой
    // начала. Иначе идущий таймер и так верен.
    final before = oldWidget.repair;
    final after = widget.repair;
    if (before.id != after.id ||
        before.status != after.status ||
        before.startedAt != after.startedAt) {
      _schedule();
    }
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  void _schedule() {
    _tick?.cancel();
    _tick = null;
    if (!_isLive) return;
    final elapsed = DateTime.now().difference(widget.repair.startedAt);
    // Часы телефона отстают от сервера — длительность пока ноль; ждём, пока
    // её начало наступит, и ещё минуту.
    final untilNextMinute = elapsed.isNegative
        ? -elapsed + const Duration(minutes: 1)
        : const Duration(minutes: 1) -
            Duration(
              microseconds:
                  elapsed.inMicroseconds % Duration.microsecondsPerMinute,
            );
    _tick = Timer(untilNextMinute, () {
      if (!mounted) return;
      setState(() {});
      _schedule();
    });
  }

  @override
  Widget build(BuildContext context) {
    return _Field(
      label: RepairCardStrings.fieldDuration,
      value: widget.repair.durationAt(DateTime.now()) ?? '',
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────
// Фотографии ремонта
// ─────────────────────────────────────────────────────────────────────────
/// Полоса фотографий ремонта.
///
/// Форма повторяет секцию фото на экране осмотра (`_PhotoStrip` в
/// `result_controls.dart`): пока снимков нет — одна широкая кнопка
/// «Добавить фото» вместо ряда пустых ячеек, дальше — слоты равной высоты
/// 80 px. Так два экрана приложения выглядят одинаково.
/// Снимок в полосе: либо принятый сервером, либо файл на устройстве, ждущий
/// отправки. Полосе нужен один тип — рисуются они одинаково, разница только в
/// источнике картинки и в пометке «ещё не уехал».
class RepairPhotoView {
  final RepairPhoto? remote;
  final String? localPath;

  /// Почему сервер отклонил именно этот неотправленный снимок
  /// (`photoErrors` очереди); `null` — не отклонён.
  final String? rejectedReason;

  const RepairPhotoView.remote(RepairPhoto photo)
      : remote = photo,
        localPath = null,
        rejectedReason = null;

  const RepairPhotoView.local(String path, {this.rejectedReason})
      : remote = null,
        localPath = path;

  bool get isLocal => localPath != null;

  bool get isRejected => rejectedReason != null;

  /// Ключ для списков: у серверного — uuid, у локального — путь к файлу.
  String get key => remote?.uuid ?? localPath!;

  Widget image({BoxFit? fit, required Widget errorIcon}) {
    final path = localPath;
    if (path != null) {
      return Image.file(
        File(path),
        fit: fit,
        errorBuilder: (_, __, ___) => errorIcon,
      );
    }
    return Image.network(
      remote!.url,
      fit: fit,
      errorBuilder: (_, __, ___) => errorIcon,
    );
  }
}

class _PhotoStrip extends StatelessWidget {
  static const int maxPhotos = 10;

  /// Высота полосы — как у осмотра.
  static const double _slotHeight = 80;

  /// Сколько слотов помещается в ряд, чтобы снимки не превращались в марки.
  static const int _slotsPerRow = 3;

  final List<RepairPhotoView> photos;
  final bool editable;
  final bool busy;
  final VoidCallback onAdd;
  final void Function(RepairPhotoView photo) onRemove;

  const _PhotoStrip({
    required this.photos,
    required this.editable,
    required this.busy,
    required this.onAdd,
    required this.onRemove,
  });

  void _openLightbox(BuildContext context, RepairPhotoView photo) {
    final reason = photo.rejectedReason;
    showDialog<void>(
      context: context,
      barrierColor: Colors.black87,
      builder: (ctx) {
        final cs = Theme.of(ctx).colorScheme;
        final tt = Theme.of(ctx).textTheme;
        return Dialog(
          backgroundColor: Colors.transparent,
          insetPadding: const EdgeInsets.all(AppConstants.spacingMD),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Stack(
                  alignment: Alignment.topRight,
                  children: [
                    InteractiveViewer(
                      child: photo.image(
                        errorIcon: const Icon(
                          Icons.broken_image_outlined,
                          size: 64,
                          color: Colors.white70,
                        ),
                      ),
                    ),
                    IconButton(
                      icon:
                          const Icon(Icons.close_rounded, color: Colors.white),
                      tooltip: RepairCardStrings.close,
                      onPressed: () => Navigator.of(ctx).pop(),
                    ),
                  ],
                ),
              ),
              // Почему сервер не принял этот кадр — здесь, а не одной общей
              // строкой на всю очередь.
              if (reason != null) ...[
                const SizedBox(height: AppConstants.spacingSM),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(AppConstants.spacingMD),
                  decoration: BoxDecoration(
                    color: cs.errorContainer,
                    borderRadius: BorderRadius.circular(AppConstants.radiusMD),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        RepairCardStrings.photoRejectedTitle,
                        style: tt.titleSmall?.copyWith(
                          color: cs.onErrorContainer,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        reason,
                        style:
                            tt.bodyMedium?.copyWith(color: cs.onErrorContainer),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;

    if (photos.isEmpty && !editable) {
      return Text(
        RepairCardStrings.photosEmpty,
        style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
      );
    }

    // Пока снимков нет — одна широкая кнопка вместо ряда пустых ячеек:
    // экономнее по месту и понятнее, что делать.
    if (photos.isEmpty) {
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
          onTap: busy ? null : onAdd,
          child: SizedBox(
            height: _slotHeight,
            child: Center(
              child: busy
                  ? SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.5,
                        color: cs.primary,
                      ),
                    )
                  : Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.camera_alt_rounded,
                            color: cs.primary, size: 22),
                        const SizedBox(width: 8),
                        Text(
                          RepairCardStrings.photoAdd,
                          style: tt.titleMedium?.copyWith(
                            color: cs.primary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
            ),
          ),
        ),
      );
    }

    // Снимков может быть до десяти — раскладываем рядами по три, сохраняя
    // высоту слота из осмотра.
    final canAddMore = editable && photos.length < maxPhotos;
    final slots = <Widget>[
      for (final photo in photos)
        _PhotoSlot(
          photo: photo,
          editable: editable,
          busy: busy,
          onPreview: () => _openLightbox(context, photo),
          onRemove: () => onRemove(photo),
        ),
      if (canAddMore) _AddPhotoSlot(busy: busy, onTap: busy ? null : onAdd),
    ];

    return Column(
      children: [
        for (var start = 0; start < slots.length; start += _slotsPerRow) ...[
          if (start > 0) const SizedBox(height: AppConstants.spacingSM),
          SizedBox(
            height: _slotHeight,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = start;
                    i < start + _slotsPerRow && i < slots.length;
                    i++) ...[
                  if (i > start) const SizedBox(width: AppConstants.spacingSM),
                  Expanded(child: slots[i]),
                ],
                // Добиваем неполный ряд пустотой, чтобы последние снимки не
                // растягивались на всю ширину.
                for (var i = slots.length; i < start + _slotsPerRow; i++) ...[
                  const SizedBox(width: AppConstants.spacingSM),
                  const Expanded(child: SizedBox.shrink()),
                ],
              ],
            ),
          ),
        ],
      ],
    );
  }
}

/// Слот с фотографией: тап — просмотр, крестик — удаление.
class _PhotoSlot extends StatelessWidget {
  final RepairPhotoView photo;
  final bool editable;
  final bool busy;
  final VoidCallback onPreview;
  final VoidCallback onRemove;

  const _PhotoSlot({
    required this.photo,
    required this.editable,
    required this.busy,
    required this.onPreview,
    required this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(
          child: Material(
            color: cs.surfaceContainerHigh,
            clipBehavior: Clip.antiAlias,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppConstants.radiusMD),
              // Отклонённый сервером кадр — рамкой в цвет ошибки: среди
              // нескольких неотправленных видно, какой заменить.
              side: photo.isRejected
                  ? BorderSide(color: cs.error, width: 2)
                  : BorderSide(
                      color: cs.outlineVariant,
                      width: AppConstants.borderWidthThin,
                    ),
            ),
            child: InkWell(
              onTap: onPreview,
              child: photo.image(
                fit: BoxFit.cover,
                errorIcon: Icon(
                  Icons.broken_image_outlined,
                  color: cs.onSurfaceVariant,
                ),
              ),
            ),
          ),
        ),
        // Уголок у неотправленного снимка: обходчик должен видеть, что кадр
        // ещё на устройстве, а не на сервере.
        // Отклонённый — значок ошибки вместо «ждёт отправки»: этот кадр сам
        // не уйдёт, причина — в просмотре по тапу.
        if (photo.isLocal)
          Positioned(
            left: 4,
            bottom: 4,
            child: Container(
              padding: const EdgeInsets.all(3),
              decoration: BoxDecoration(
                color: photo.isRejected ? cs.error : Colors.black54,
                shape: BoxShape.circle,
              ),
              child: Icon(
                photo.isRejected
                    ? Icons.error_outline_rounded
                    : Icons.cloud_upload_outlined,
                size: 14,
                color: photo.isRejected ? cs.onError : Colors.white,
              ),
            ),
          ),
        if (editable)
          Positioned(
            top: 4,
            right: 4,
            child: Material(
              color: Colors.black54,
              shape: const CircleBorder(),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: busy ? null : onRemove,
                child: const SizedBox(
                  width: 28,
                  height: 28,
                  child:
                      Icon(Icons.close_rounded, size: 16, color: Colors.white),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Пустой слот «добавить ещё» — той же формы, что и слот со снимком.
class _AddPhotoSlot extends StatelessWidget {
  final bool busy;
  final VoidCallback? onTap;

  const _AddPhotoSlot({required this.busy, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      color: cs.surfaceContainerLow,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppConstants.radiusMD),
        side: BorderSide(
          color: cs.outlineVariant,
          width: AppConstants.borderWidthThin,
        ),
      ),
      child: InkWell(
        onTap: onTap,
        child: Center(
          child: busy
              ? SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.5,
                    color: cs.primary,
                  ),
                )
              : Icon(Icons.add_a_photo_outlined,
                  color: cs.onSurfaceVariant, size: 22),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────
// Диалог «Завершить ремонт»
// ─────────────────────────────────────────────────────────────────────────
/// Диалог подтверждения отправки на рассмотрение — по макету «Рисунок 9».
///
/// Три вида на одном каркасе: со сводкой расхода, без заполненного расхода и
/// без связи. Отличаются значком в шапке, содержимым под подзаголовком и
/// подписью на кнопке действия.
class _SubmitConfirmDialog extends StatelessWidget {
  final int repairId;
  final int positions;
  final int overNorm;

  /// Связи нет: ремонт уйдёт в очередь, а не на сервер. Обещать это можно
  /// только теперь, когда очередь есть (п. 4.3.13 отчёта).
  final bool offline;

  const _SubmitConfirmDialog({
    required this.repairId,
    required this.positions,
    required this.overNorm,
    required this.offline,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    // Без связи сводка всё равно верна — она считается по форме, а не по
    // серверу, поэтому «нет связи» и «расход не заполнен» не спорят друг с
    // другом: значок выбирает офлайн, а плашку снизу — пустой расход.
    final noConsumption = positions == 0;

    return InfoDialog(
      // Зелёная «галочка в круге» либо оранжевая «i», когда расход не
      // заполнен, и облако — без связи.
      icon: offline
          ? Icons.cloud_off_rounded
          : noConsumption
              ? Icons.info_outline_rounded
              : Icons.check_circle_outline_rounded,
      tone: offline || noConsumption ? DialogTone.warning : DialogTone.primary,
      title: RepairCardStrings.finishTitle(repairId),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Название нового статуса — цветом этого статуса, как в макете.
          Text.rich(
            TextSpan(
              style: tt.bodyLarge,
              children: [
                const TextSpan(text: RepairCardStrings.finishBodyPrefix),
                TextSpan(
                  text: RepairCardStrings.finishStatusUnderReview,
                  style: TextStyle(
                    color: cs.warning,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            textAlign: TextAlign.center,
          ),
          if (!noConsumption) ...[
            const SizedBox(height: AppConstants.spacingMD),
            Text(
              RepairCardStrings.finishBodySuffix,
              style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
              textAlign: TextAlign.center,
            ),
          ],
          const SizedBox(height: AppConstants.spacingMD),
          if (offline) ...[
            _Banner(
              text: RepairCardStrings.finishOffline,
              warning: true,
            ),
            const SizedBox(height: AppConstants.spacingSM),
          ],
          if (noConsumption)
            _Banner(
              text: RepairCardStrings.finishNoConsumption,
              warning: true,
            )
          else
            Row(
              children: [
                Expanded(
                  child: _SummaryTile(
                    value: '$positions',
                    caption: RepairCardStrings.finishCaptionPositions,
                  ),
                ),
                const SizedBox(width: AppConstants.spacingSM),
                Expanded(
                  child: _SummaryTile(
                    value: '$overNorm',
                    caption: RepairCardStrings.finishCaptionOverNorm,
                    warning: overNorm > 0,
                  ),
                ),
              ],
            ),
        ],
      ),
      actions: [
        DialogPrimaryButton(
          label: offline
              ? RepairCardStrings.finishAndSave
              : RepairCardStrings.submit,
          icon: offline ? Icons.save_outlined : Icons.send_rounded,
          onPressed: () => Navigator.of(context).pop(true),
        ),
        DialogSecondaryButton(
          label: RepairStrings.cancel,
          onPressed: () => Navigator.of(context).pop(false),
        ),
      ],
    );
  }
}

/// Плитка сводки: крупное число сверху, подпись снизу.
class _SummaryTile extends StatelessWidget {
  final String value;
  final String caption;
  final bool warning;

  const _SummaryTile({
    required this.value,
    required this.caption,
    this.warning = false,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final color = warning ? cs.warning : cs.onSurface;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppConstants.spacingSM,
        vertical: AppConstants.spacingMD,
      ),
      decoration: BoxDecoration(
        color: warning ? cs.warningContainer : cs.surfaceContainer,
        borderRadius: BorderRadius.circular(AppConstants.radiusMD),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            value,
            style: tt.headlineSmall?.copyWith(
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            caption,
            style: tt.bodySmall?.copyWith(
              color: warning ? cs.warning : cs.onSurfaceVariant,
            ),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────
// Мелочи
// ─────────────────────────────────────────────────────────────────────────
class _SectionLabel extends StatelessWidget {
  final String text;

  /// Правый край строки-заголовка: счётчик «0 из 10» у секции фото.
  final Widget? trailing;

  const _SectionLabel(this.text, {this.trailing});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final label = Text(
      text,
      style: tt.labelSmall?.copyWith(
        color: cs.onSurfaceVariant,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.6,
      ),
    );
    if (trailing == null) return label;
    return Row(
      children: [
        Expanded(child: label),
        trailing!,
      ],
    );
  }
}

/// Счётчик «N из M» справа от заголовка секции. Форма и поведение — как в
/// секции фото на экране осмотра (`_CountChip` в `result_controls.dart`):
/// пока ничего не выбрано, серый; появилось хоть одно — зелёный.
class _CountChip extends StatelessWidget {
  final int count;
  final int total;

  const _CountChip({required this.count, required this.total});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Text(
      RepairCardStrings.countOf(count, total),
      style: tt.labelSmall?.copyWith(
        color: count > 0 ? cs.primary : cs.onSurfaceVariant,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.3,
      ),
    );
  }
}

/// Плашка-предупреждение. Значок необязателен: без него текст занимает всю
/// ширину и блок выглядит ровнее — отступы со всех сторон одинаковые.
/// Полоса-пояснение: одна фраза на цветной подложке.
///
/// Всегда без значка и всегда по центру. Значок ничего не добавлял к тексту —
/// он повторял ту же мысль картинкой, — а прижатый влево текст оставлял справа
/// пустое поле, и полоса выглядела перекошенной. Единственное, чем полосы
/// отличаются друг от друга, — цвет: [warning] для того, что требует внимания.
class _Banner extends StatelessWidget {
  final String text;
  final bool warning;

  const _Banner({required this.text, this.warning = false});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final color = warning ? cs.warning : cs.onSurfaceVariant;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppConstants.spacingMD),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(AppConstants.radiusMD),
      ),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: tt.bodySmall?.copyWith(color: color),
      ),
    );
  }
}

/// Липкая нижняя панель — по эталону `_SubmitBar` с экрана результата скана.
class _BottomBar extends StatelessWidget {
  final List<Widget> children;

  const _BottomBar({required this.children});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return SafeArea(
      child: Container(
        padding: const EdgeInsets.symmetric(
          horizontal: AppConstants.spacingMD,
          vertical: 12,
        ),
        decoration: BoxDecoration(
          color: cs.surface,
          border: Border(
            top: BorderSide(color: cs.outlineVariant, width: 0.5),
          ),
        ),
        child: SizedBox(
          height: 56,
          child: Row(children: children),
        ),
      ),
    );
  }
}

class _ButtonSpinner extends StatelessWidget {
  const _ButtonSpinner();

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 22,
      height: 22,
      child: CircularProgressIndicator(
        strokeWidth: 2.5,
        color: Theme.of(context).colorScheme.onPrimary,
      ),
    );
  }
}

/// Место комментария, фото и расхода, пока полная карточка ремонта грузится
/// (см. `_detailsPending`). Один индикатор вместо трёх пустых блоков: они
/// показывали бы «нет комментария» и «нет фото», которых на деле может и не
/// быть, а потом сменялись бы ответом сервера.
class _DetailsLoading extends StatelessWidget {
  const _DetailsLoading();

  @override
  Widget build(BuildContext context) {
    return const Padding(
      padding: EdgeInsets.symmetric(vertical: AppConstants.spacingMD),
      child: LinearProgressIndicator(minHeight: 2),
    );
  }
}

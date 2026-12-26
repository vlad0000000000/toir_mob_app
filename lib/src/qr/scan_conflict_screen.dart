import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../global_state.dart';
import '../../strings.dart';
import '../data/data_provider.dart';
import '../design/app_constants.dart';
import '../design/app_theme.dart';
import '../exceptions/app_exceptions.dart';
import '../http/api.dart';
import '../model/scan.dart';
import '../model/typical_problem.dart';
import '../repairs/repair_delete_dialog.dart';
import '../repairs/spare_part_picker_sheet.dart';
import '../utils/company_time.dart';
import '../utils/offline_error.dart';
import '../utils/photo_validation.dart';
import '../utils/quantity_format.dart';
import '../widgets/app_svg_icon.dart';
import '../widgets/component_path_text.dart';
import '../widgets/photo_viewer_sheet.dart';
import '../widgets/session_sign_out_hold.dart';
import '../widgets/spare_part_consumption.dart';
import 'conflict_detail_widgets.dart';
import 'direction_picker_sheet.dart';
import 'inspection_snapshot.dart';
import 'problem_replacement_sheet.dart';
import 'scan_error_messages.dart';

/// Экран разрешения конфликта при отправке осмотра.
///
/// Открывается, когда сервер отказался принять осмотр по существу — чаще
/// всего потому, что фактического расхода ЗИП не хватило на складе: задачу
/// закрыли в цеху без связи, а к моменту отправки позиции уже разобрали.
///
/// Устроен как `repairs/repair_conflict_screen.dart` и по той же причине
/// открывается через `Navigator.push`, а не `GoRoute`: это модальный тупик,
/// из которого возвращаются назад, а не ветка навигации.
///
/// Автоматически здесь не удаляется ничего: пока обходчик не нажал кнопку,
/// его осмотр лежит на устройстве.
class ScanConflictScreen extends StatefulWidget {
  /// Отклонённый осмотр. Ключ в боксе — `scan.key()`.
  final Scan scan;

  const ScanConflictScreen({super.key, required this.scan});

  @override
  State<ScanConflictScreen> createState() => _ScanConflictScreenState();
}

class _ScanConflictScreenState extends State<ScanConflictScreen>
    with HoldsSessionSignOut<ScanConflictScreen> {
  bool _isBusy = false;
  bool _isDeleting = false;
  bool _isRefreshingTasks = false;
  bool _dataCopied = false;
  Timer? _copiedResetTimer;

  /// Серверный снимок осмотра для ручной сверки при `409
  /// inspection_result_conflict` (бэкенд `188aa07`, M1).
  ServerInspectionSnapshot? _serverSnapshot;
  InspectionComparisonResult? _serverComparison;
  bool _serverSnapshotLoading = false;
  String? _serverSnapshotError;

  /// Снимок состояния конфликта на время запроса: методы повтора сразу
  /// очищают `lastError`, `lastShortages`, `componentUuid` или `usageUpdates`
  /// в Hive до ответа сервера, и без снимка экран во время ожидания слетал бы
  /// на общую заглушку и `genericHint`.
  String? _frozenError;
  String? _frozenErrorCode;
  String? _frozenShortages;
  bool? _frozenInvalidDirection;
  bool? _frozenInvalidProblemReport;
  bool? _frozenComponentRefused;
  bool? _frozenCanResendWithoutUsage;
  bool? _frozenCanResendWithoutFiles;
  bool? _frozenCanResendWithoutFault;

  final ScrollController _scrollController = ScrollController();

  /// Расход, который правит обходчик.
  ///
  /// Отдельно от осмотра в очереди: пока правку не отправили, очередь должна
  /// видеть исходные количества. Заполняется один раз при открытии — экран
  /// перечитывает осмотр из бокса, но набранные позиции при этом обязаны
  /// уцелеть.
  late List<ConsumptionLine> _lines = _consumptionsFromScan();

  /// Количества, с которыми осмотр сейчас лежит в очереди, — чтобы понять,
  /// правил ли обходчик что-нибудь. Пересобираются вместе с [_lines]: после
  /// повторного отказа «исходным» становится уже исправленный расход, иначе
  /// кнопка так и предлагала бы «отправить исправленное», когда исправлять
  /// заново нечего.
  late Map<String, double> _originalQuantities = _quantitiesOf(_lines);

  static Map<String, double> _quantitiesOf(List<ConsumptionLine> lines) => {
        for (final line in lines) line.sparePartUuid: line.quantity,
      };

  /// Расход изменён — значит отправлять надо исправленный, а не тот же самый.
  bool get _hasChanges {
    if (_lines.length != _originalQuantities.length) return true;
    for (final line in _lines) {
      final original = _originalQuantities[line.sparePartUuid];
      if (original == null || original != line.quantity) return true;
    }
    return false;
  }

  /// Правку предлагаем при нехватке на складе и при удалённой/недоступной
  /// позиции ЗИП (`400 "Один или несколько ЗИП не найдены"`): в обоих случаях
  /// обходчик может поправить или убрать проблемную позицию прямо здесь и
  /// отправить осмотр снова.
  bool get _canEditConsumption => _isStockShortage || _isMissingSparePart;

  @override
  void initState() {
    super.initState();
    // Каталог нужен окну выбора позиции: без него «Добавить позицию» открыло
    // бы пустой список. Не ждём — экран рисуется по данным самого осмотра, а
    // каталог понадобится только если обходчик полезет добавлять строку.
    GlobalState.dataProvider.ensureSparePartsLoaded();
    if (_isInspectionResultConflict && (_scan.taskUuid ?? '').isNotEmpty) {
      unawaited(_loadServerSnapshot());
    }
  }

  Future<void> _loadServerSnapshot() async {
    final taskUuid = (_scan.taskUuid ?? '').trim();
    if (taskUuid.isEmpty || _serverSnapshotLoading) return;
    setState(() {
      _serverSnapshotLoading = true;
      _serverSnapshotError = null;
    });
    try {
      final snapshot =
          await GlobalState.dataProvider.api.getInspectionSnapshot(taskUuid);
      if (!mounted) return;
      if (snapshot == null) {
        setState(() {
          _serverSnapshot = null;
          _serverComparison = null;
          _serverSnapshotLoading = false;
          _serverSnapshotError = ScanConflictStrings.serverResultNotFound;
        });
        return;
      }
      final comparison = compareLocalAndServerInspection(
        scan: _scan,
        localPhotos: _photos,
        server: snapshot,
      );
      setState(() {
        _serverSnapshot = snapshot;
        _serverComparison = comparison;
        _serverSnapshotLoading = false;
        _serverSnapshotError = null;
      });
    } on AuthExpiredException {
      if (!mounted) return;
      setState(() {
        _serverSnapshotLoading = false;
        _serverSnapshotError = ScanQueueStrings.errorAuthExpired;
      });
    } on AccessDeniedException {
      if (!mounted) return;
      setState(() {
        _serverSnapshotLoading = false;
        _serverSnapshotError = ScanConflictStrings.serverResultNotFound;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _serverSnapshotLoading = false;
        _serverSnapshotError = isOfflineError(error)
            ? ScanConflictStrings.serverResultOffline
            : ScanConflictStrings.serverResultUnavailable;
      });
    }
  }

  Future<void> _refreshTasks() async {
    if (_isBusy || _isRefreshingTasks) return;
    setState(() => _isRefreshingTasks = true);
    try {
      final dp = GlobalState.dataProvider;
      final pprLoaded = await dp.syncPpr();
      await dp.syncTasks(pprLoaded: pprLoaded);
      if (!mounted) return;
      if (!pprLoaded || dp.tasksSyncFailed) {
        _showSnack(ScanQueueStrings.errorNoConnection, isError: true);
      } else {
        _showSnack(ScanConflictStrings.tasksRefreshed);
      }
    } catch (_) {
      if (!mounted) return;
      _showSnack(ScanQueueStrings.errorNoConnection, isError: true);
    } finally {
      if (mounted) setState(() => _isRefreshingTasks = false);
    }
  }

  @override
  void dispose() {
    _copiedResetTimer?.cancel();
    _scrollController.dispose();
    super.dispose();
  }

  /// Осмотр перечитываем из очереди, а не держим переданный объект.
  ///
  /// После повтора отправки сервер мог отказать заново и с другой причиной —
  /// с копией из аргумента экран показывал бы прежнюю. Если записи в боксе
  /// уже нет (уехала), откатываемся на переданную: экран в этот момент как
  /// раз закрывается, и рисовать пустоту не нужно.
  Scan get _scan =>
      GlobalState.dataProvider.scanBox.get(widget.scan.key()) ?? widget.scan;

  String? get _effectiveError => _isBusy ? _frozenError : _scan.lastError;
  String? get _effectiveErrorCode =>
      _isBusy ? _frozenErrorCode : _scan.lastErrorCode;
  String? get _effectiveShortages =>
      _isBusy ? _frozenShortages : _scan.lastShortages;

  /// Причину прогоняем через словарь переводов: в очереди могла остаться
  /// английская строка сервера, записанная прежней версией приложения.
  String get _reason => scanStoredReason(_effectiveError);

  /// Отказ именно из-за остатков — тогда показываем, чего и сколько не хватает.
  ///
  /// Признаком считаем наличие серверного списка нехватки; текст проверяем
  /// только как запасной вариант — для осмотров, отклонённых до того, как
  /// бэкенд начал отдавать `shortages`.
  bool get _isStockShortage =>
      (_effectiveShortages ?? '').isNotEmpty ||
      _reason == ScanQueueStrings.errorInsufficientStock;

  /// Задачу уже выполнил другой исполнитель — общая задача или задача
  /// направления закрывается один раз. Окончательно: повторять нечего.
  bool get _isClosedByOther => isClosedByOtherReason(_effectiveError);

  /// Задачу взял другой, но ещё не закрыл: её могут переназначить обратно,
  /// поэтому повтор остаётся — в отличие от [_isClosedByOther].
  bool get _isTakenByOther => isTakenByOtherReason(_effectiveError);

  /// Отказ прошлой версии: взял или закрыл — неизвестно. Повтор доступен,
  /// ответ сервера заменит причину точной.
  bool get _isTakenOrClosedLegacy =>
      isTakenOrClosedLegacyReason(_effectiveError);

  /// Задачу сняли на сервере (404): удалили её или оборудование, либо
  /// передали другому направлению. Повтор остаётся — задачу могут вернуть.
  bool get _isWithdrawn => isTaskWithdrawnReason(_effectiveError);

  /// Задачу пропустили: по расписанию выдана следующая (бэкенд `5a789dc`).
  /// Окончательно, как и закрытая другим: снятый экземпляр не вернётся, а
  /// результат на новую задачу не переносим (решение 18.11).
  bool get _isMissed => isTaskMissedReason(_effectiveError);

  /// Проверяющий вернул задачу на доработку ещё раз — прежняя ревизия уже
  /// устарела. Окончательно: повторять бессмысленно.
  bool get _isReworkOutdated => isReworkOutdatedReason(_effectiveError);

  /// Конфликт `Idempotency-Key` с другими данными. Окончательно.
  bool get _isKeyConflict => isKeyConflictReason(_effectiveError);

  /// Конфликт результата закрытия (`409 inspection_result_conflict`, M1):
  /// автоповторы остановлены, нужна сверка с сервером.
  bool get _isInspectionResultConflict =>
      isInspectionResultConflictReason(_effectiveError);

  /// Устаревшая версия задачи (`412 stale_revision`, M1).
  bool get _isStaleRevision => isStaleRevisionScanReason(_effectiveError);

  /// Фотография превышает серверный лимит 10 МБ (`File exceeds 10 MB`).
  bool get _isPhotoTooLarge => isPhotoTooLargeReason(_effectiveError);

  /// Превышен серверный лимит фотографий для задачи по проблеме
  /// (`422 task_photo_limit_exceeded`).
  bool get _isTaskPhotoLimitExceeded =>
      _effectiveErrorCode == taskPhotoLimitExceededCode ||
      _reason == ProblemDirectionStrings.taskPhotoLimitExceededError;

  /// Сервер или локальная проверка отклонили фотографию (размер, пустой файл,
  /// битый кадр, неподдерживаемый формат, превышение лимита фото задачи).
  bool get _isPhotoRefused =>
      isPhotoRefusalReason(_effectiveError) ||
      _effectiveErrorCode == taskPhotoLimitExceededCode;

  /// Одна или несколько позиций ЗИП удалены или не найдены на сервере.
  bool get _isMissingSparePart => isMissingSparePartReason(_effectiveError);

  /// Выбранная типовая неисправность удалена или относится к другому
  /// оборудованию (`404 Fault not found`).
  bool get _isMissingFault => isMissingFaultReason(_effectiveError);

  /// Отказ по направлению задачи «Проблема» (`422 invalid_direction`,
  /// бэкенд `04a8858`): обходчик может выбрать другое направление или отправить
  /// без направления.
  bool get _isInvalidDirection =>
      _isBusy && _frozenInvalidDirection != null
          ? _frozenInvalidDirection!
          : _scan.createProblemTask &&
              isInvalidDirectionConflict(
                errorCode: _effectiveErrorCode,
                storedError: _effectiveError,
              );

  /// Отказ по неисправности задачи «Проблема» (`422 invalid_problem_report`
  /// или `404 Fault not found` на `createProblemTask == true`): отправлять без
  /// неисправности нельзя — нужно выбрать другую активную типовую или
  /// переоформить как «Другое».
  bool get _isInvalidProblemReport =>
      _isBusy && _frozenInvalidProblemReport != null
          ? _frozenInvalidProblemReport!
          : _scan.createProblemTask &&
              (isInvalidProblemReportConflict(
                    errorCode: _effectiveErrorCode,
                    storedError: _effectiveError,
                  ) ||
                  _isMissingFault);

  /// Повторный отказ по компоненту, когда сбросить компонент уже нельзя
  /// (например, `resetComponent == true` или компонент уже `null`).
  bool get _isComponentRefusedFinal =>
      isComponentRefusalReason(_effectiveError) && !_isComponentRefused;

  /// Непустой комментарий, введённый самим обходчиком.
  ///
  /// Исключает автокомментарий осмотра «только наработка» (`Наработка: …`),
  /// который описывает лишь отклонённое показание и без наработки бессмысленен.
  bool get _hasUserComment {
    final trimmed = (_scan.comment ?? '').trim();
    if (trimmed.isEmpty) return false;
    if (trimmed.startsWith('Наработка: ') &&
        ((_scan.usageUpdates ?? '').isNotEmpty ||
            (_scan.usageKeys?.isNotEmpty ?? false))) {
      return false;
    }
    return true;
  }

  /// Повтор ничего не даст — кнопки повтора нет, остаётся удалить.
  bool get _isFinal =>
      _isClosedByOther ||
      _isMissed ||
      _isReworkOutdated ||
      _isKeyConflict ||
      _isInspectionResultConflict ||
      _isStaleRevision ||
      _isComponentRefusedFinal ||
      (_isPhotoRefused && !_canResendWithoutFiles) ||
      (_isMissingFault &&
          !_canResendWithoutFault &&
          !_isInvalidProblemReport);

  /// Отказ по компоненту (бэкенд `c5d685d`): повтор как есть даст тот же
  /// ответ — вместо него «Отправить на всё оборудование» или «на цель
  /// задачи» (решение 02.12.2026, вариант А). Для доработки по задаче без
  /// нового `component_uuid` (старое отключённое уточнение на сервере) сброс
  /// к цели задачи (`reset_component=true`) доступен, пока он ещё не
  /// применялся — то же условие, что в `resendScanWithoutComponent`.
  bool get _isComponentRefused =>
      _isBusy && _frozenComponentRefused != null
          ? _frozenComponentRefused!
          : isComponentRefusalReason(_effectiveError) &&
              (_scan.componentUuid != null ||
                  ((_scan.taskUuid ?? '').isNotEmpty &&
                      _scan.isRework &&
                      !_scan.resetComponent));

  Future<void> _resendWithoutComponent() => _runRetry(
        () => GlobalState.dataProvider.resendScanWithoutComponent(
          widget.scan.key(),
        ),
      );

  /// Отказ из-за фотографии (размер > 10 МБ, формат, пустой или повреждённый
  /// файл), при том что в осмотре есть другие данные (задача, комментарий,
  /// проблема, расход ЗИП или наработка), которые можно отправить без фото.
  bool get _canResendWithoutFiles =>
      _isBusy && _frozenCanResendWithoutFiles != null
          ? _frozenCanResendWithoutFiles!
          : _isPhotoRefused &&
              (_scan.files?.isNotEmpty ?? false) &&
              ((_scan.taskUuid ?? '').isNotEmpty ||
                  _hasUserComment ||
                  (_scan.actualConsumptions ?? '').isNotEmpty ||
                  (_scan.isOtherFault ?? false) ||
                  (_scan.faultUuid ?? '').isNotEmpty ||
                  (_scan.usageUpdates ?? '').isNotEmpty);

  Future<void> _resendWithoutFiles() => _runRetry(
        () => GlobalState.dataProvider.resendScanWithoutFiles(
          widget.scan.key(),
        ),
      );

  Future<void> _pickAnotherDirection() async {
    if (_isBusy) return;
    final dp = GlobalState.dataProvider;
    final rejectedUuid = (_scan.problemDirectionUuid ?? '').trim();
    final selection = await showProblemDirectionPicker(
      context,
      current: null,
      optionsListenable: dp.problemDirections,
      excludedUuids: rejectedUuid.isEmpty ? const {} : {rejectedUuid},
      highlightClearedWhenNull: rejectedUuid.isEmpty,
      onRefresh: API.jwtToken != null ? dp.syncProblemDirections : null,
    );
    if (selection == null || !mounted) return;
    final picked = selection.isCleared ? null : selection.option;
    await _runRetry(
      () => dp.resendScanWithDirection(
        widget.scan.key(),
        directionUuid: picked?.uuid,
        directionName: picked?.name,
      ),
    );
  }

  Future<void> _replaceProblem() async {
    if (_isBusy) return;
    final dp = GlobalState.dataProvider;
    final equipmentUuid = (_scan.equipmentUuid ?? '').trim();
    final rejectedFaultUuid = (_scan.faultUuid ?? '').trim();
    final replacement = await showProblemReplacementSheet(
      context,
      loadProblems: () => [
        for (final problem in dp.typicalProblems)
          if (problem.id != 0 &&
              problem.equipmentUUID == equipmentUuid &&
              problem.uuid != rejectedFaultUuid)
            problem,
      ],
      initialComment: _scan.comment ?? '',
      initialPriority: _scan.priority,
      onRefresh: API.jwtToken != null ? dp.syncTypicalProblems : null,
    );
    if (replacement == null || !mounted) return;
    await _runRetry(
      () => dp.resendScanWithProblem(
        widget.scan.key(),
        faultUuid: replacement.faultUuid,
        faultTitle: replacement.faultTitle,
        isOtherFault: replacement.isOtherFault,
        priority: replacement.priority,
        comment: replacement.comment,
      ),
    );
  }

  /// Отказ из-за удалённой типовой неисправности (`404 Fault not found`),
  /// когда в осмотре есть другие данные, которые можно отправить без неё.
  /// Для задач «Проблема» (`createProblemTask == true`) запрещено: используется
  /// [_isInvalidProblemReport] / [_replaceProblem].
  bool get _canResendWithoutFault =>
      _isBusy && _frozenCanResendWithoutFault != null
          ? _frozenCanResendWithoutFault!
          : !_scan.createProblemTask &&
              _isMissingFault &&
              (_scan.faultUuid ?? '').isNotEmpty &&
              ((_scan.taskUuid ?? '').isNotEmpty ||
                  _hasUserComment ||
                  (_scan.files?.isNotEmpty ?? false) ||
                  (_scan.actualConsumptions ?? '').isNotEmpty ||
                  (_scan.usageUpdates ?? '').isNotEmpty);

  Future<void> _resendWithoutFault() => _runRetry(
        () => GlobalState.dataProvider.resendScanWithoutFault(
          widget.scan.key(),
        ),
      );

  /// Отказ из-за встроенной наработки (`usage_updates`), при том что в осмотре
  /// есть другие данные (задача, комментарий, фото, неисправность или расход
  /// ЗИП), которые можно отправить без наработки, не теряя работу обходчика.
  bool get _canResendWithoutUsage =>
      _isBusy && _frozenCanResendWithoutUsage != null
          ? _frozenCanResendWithoutUsage!
          : (_scan.usageUpdates ?? '').isNotEmpty &&
              isUsageRefusalReason(_effectiveError) &&
              ((_scan.taskUuid ?? '').isNotEmpty ||
                  _hasUserComment ||
                  (_scan.files?.isNotEmpty ?? false) ||
                  (_scan.actualConsumptions ?? '').isNotEmpty ||
                  (_scan.isOtherFault ?? false) ||
                  (_scan.faultUuid ?? '').isNotEmpty);

  Future<void> _resendWithoutUsage() => _runRetry(
        () => GlobalState.dataProvider.resendScanWithoutUsage(
          widget.scan.key(),
        ),
      );

  /// Снимки осмотра. Лежат в записи строками base64 — разбираем один раз на
  /// открытие и перечитываем, если снимок сняли при «Отправить без фото».
  late List<Uint8List> _photos = _decodePhotos();

  List<Uint8List> _decodePhotos() => [
        for (final raw in _scan.files ?? const <String>[])
          if (_decodePhoto(raw) case final bytes?) bytes,
      ];

  static Uint8List? _decodePhoto(String raw) {
    try {
      return base64Decode(raw.contains(',') ? raw.split(',').last : raw);
    } catch (_) {
      return null;
    }
  }

  /// Названия позиций, сохранённые вместе с осмотром. Разбираем один раз на
  /// построение экрана: список короткий, а обращений к нему несколько.
  late final Map<String, String> _names = _parseNames();

  Map<String, String> _parseNames() {
    final raw = _scan.consumptionNames;
    if (raw == null || raw.isEmpty) return const {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const {};
      return {
        for (final entry in decoded.entries)
          if (entry.key is String && entry.value is String)
            entry.key as String: entry.value as String,
      };
    } catch (_) {
      // Строку писало само приложение — сюда можно попасть только при
      // повреждении базы. Экран должен остаться рабочим.
      return const {};
    }
  }

  String? _storedName(String uuid) {
    final name = _names[uuid];
    return (name == null || name.isEmpty) ? null : name;
  }

  String _equipmentName() {
    final uuid = _scan.equipmentUuid;
    if (uuid != null && uuid.isNotEmpty) {
      for (final record in GlobalState.dataProvider.inventoryRecords) {
        if (record.uuid == uuid) return record.name;
      }
    }
    // Оборудование удалили — название, сохранённое вместе с осмотром.
    final stored = _scan.equipmentName;
    if (stored != null && stored.isNotEmpty) return stored;
    return ScanQueueStrings.rejectedUnknownEquipment;
  }

  /// Позиции расхода из осмотра. В очереди они лежат строкой JSON — ровно той,
  /// что уходит на сервер, — поэтому названия и остатки подтягиваем из
  /// локального справочника ЗИП по uuid.
  List<ConsumptionLine> _consumptionsFromScan() {
    final raw = _scan.actualConsumptions;
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return [
        for (final item in decoded)
          if (item is Map<String, dynamic>)
            () {
              final uuid = item['spare_part_uuid'] as String? ?? '';
              final part = GlobalState.dataProvider.sparePartByUuid(uuid);
              return ConsumptionLine(
                sparePartUuid: uuid,
                // Сохранённое имя — первым: справочник мог потерять позицию,
                // если её удалили на сервере, а отказ «на складе 0» ровно об
                // этом обычно и говорит.
                sparePartName: _storedName(uuid) ?? part?.name ?? uuid,
                unitName:
                    (part?.unitLabel ?? '').isEmpty ? null : part!.unitLabel,
                quantity: (item['quantity'] as num?)?.toDouble() ?? 0,
              );
            }(),
      ];
    } catch (_) {
      // Строку собирало само приложение, так что сюда попасть можно только
      // при повреждении базы. Экран должен остаться рабочим: кнопки
      // «повторить» и «удалить» важнее списка позиций.
      return const [];
    }
  }

  /// Чего не хватает: позиция, сколько нужно, сколько есть.
  ///
  /// Числа берём **от сервера** (`shortages` из ответа 409) — он единственный
  /// знает остаток на момент отказа. Названия и единицы подставляем из
  /// локального справочника: в отказе их нет, только uuid.
  ///
  /// Запасной путь — расчёт по локальному справочнику. Нужен для осмотров,
  /// отклонённых до появления серверного формата, и на случай, если тело
  /// отказа пришло без `shortages`. Он менее точен: справочник между
  /// синхронизациями отстаёт.
  List<(String, double, double, String)> _shortages(
    List<ConsumptionLine> consumptions,
  ) {
    final fromServer = _serverShortages(consumptions);
    if (fromServer != null) return fromServer;

    final result = <(String, double, double, String)>[];
    for (final line in consumptions) {
      final part = GlobalState.dataProvider.sparePartByUuid(line.sparePartUuid);
      final available = part?.quantity ?? 0;
      if (line.quantity > available) {
        result.add((
          line.sparePartName,
          line.quantity,
          available,
          part?.unitLabel ?? '',
        ));
      }
    }
    return result;
  }

  /// Нехватка по данным сервера. `null` — их нет, считаем сами.
  List<(String, double, double, String)>? _serverShortages(
    List<ConsumptionLine> consumptions,
  ) {
    final raw = _effectiveShortages;
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List || decoded.isEmpty) return null;
      final names = {
        for (final line in consumptions) line.sparePartUuid: line,
      };
      final rows = <(String, double, double, String)>[
        for (final item in decoded)
          if (item is Map<String, dynamic>)
            () {
              final parsed = InsufficientStockItem.fromJson(item);
              final line = names[parsed.sparePartUuid];
              final part = GlobalState.dataProvider
                  .sparePartByUuid(parsed.sparePartUuid);
              return (
                // Название сервера — первым: оно взято из той же записи
                // склада, по которой он и посчитал нехватку, и приезжает
                // вместе с отказом. Остальные источники остаются запасными:
                // у отказов старого формата поля нет, и сервер может прислать
                // `null`, если позицию удалили между проверкой и ответом.
                parsed.sparePartName.isNotEmpty
                    ? parsed.sparePartName
                    : line?.sparePartName ??
                        _storedName(parsed.sparePartUuid) ??
                        part?.name ??
                        parsed.sparePartUuid,
                // «Нужно» — из текущего списка, а не из отказа: обходчик правит
                // количества прямо здесь, и блок обязан показывать то, что он
                // набрал сейчас. Позиции, которой в списке уже нет, оставляем
                // серверное число — иначе строку нечем подписать.
                line?.quantity ?? parsed.required,
                // «Есть» — только серверное: локальный справочник между
                // синхронизациями отстаёт, а это то самое число, из-за
                // которого отказали.
                parsed.available,
                line?.unitName ?? part?.unitLabel ?? '',
              );
            }(),
      ];
      // Позиции, которых уже хватает, из блока убираем: обходчик уменьшил
      // количество — строка про нехватку обязана исчезнуть, иначе непонятно,
      // что ещё осталось поправить.
      return [
        for (final row in rows)
          if (row.$2 > row.$3) row,
      ];
    } catch (_) {
      return null;
    }
  }

  /// Остатки на складе по uuid — так, как их назвал сервер в отказе.
  ///
  /// Сопоставлять по uuid, а не по названию: названия у позиций повторяются, и
  /// склеить две разные строки расхода в одну было бы легко. Пустая карта —
  /// сервер чисел не прислал, тогда остаток берётся из локального справочника.
  Map<String, double> get _availableByUuid {
    final raw = _effectiveShortages;
    if (raw == null || raw.isEmpty) return const {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const {};
      return {
        for (final item in decoded)
          if (item is Map<String, dynamic>)
            InsufficientStockItem.fromJson(item).sparePartUuid:
                InsufficientStockItem.fromJson(item).available,
      };
    } catch (_) {
      return const {};
    }
  }

  /// Сколько этой позиции есть на складе. Если сервер про неё не сказал —
  /// считаем, что хватает: трогать такую строку незачем.
  double _availableFor(ConsumptionLine line, Map<String, double> available) {
    final fromServer = available[line.sparePartUuid];
    if (fromServer != null) return fromServer;
    if (available.isNotEmpty) return line.quantity;
    return GlobalState.dataProvider
            .sparePartByUuid(line.sparePartUuid)
            ?.quantity ??
        line.quantity;
  }

  String _shortageText(List<(String, double, double, String)> shortages) {
    return [
      _equipmentName(),
      for (final item in shortages)
        ScanConflictStrings.needShortage(
          item.$1,
          _withUnit(item.$2, item.$4),
          _withUnit(item.$3, item.$4),
        ),
    ].join('\n');
  }

  static String _withUnit(double value, String unit) {
    final formatted = formatConsumptionQuantity(value);
    return unit.isEmpty ? formatted : '$formatted $unit';
  }

  void _close() {
    if (Navigator.of(context).canPop()) Navigator.of(context).pop();
  }

  /// Нижняя карточка просмотра снимков (как в разделе «Задачи»): свайп,
  /// зум, лента миниатюр и кнопка «Закрыть».
  void _showPhoto(int initialIndex) {
    showMemoryPhotoViewerSheet(
      context,
      photos: _photos,
      initialIndex: initialIndex,
    );
  }

  Future<void> _copy(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text(ScanConflictStrings.copied)),
    );
  }

  static String _two(int n) => n.toString().padLeft(2, '0');

  DateTime? _scanTimestamp() {
    final raw = (_scan.closedAt ?? '').trim().isNotEmpty
        ? _scan.closedAt!.trim()
        : (_scan.createdAt ?? '').trim();
    if (raw.isEmpty) return null;
    final parsed = DateTime.tryParse(raw);
    if (parsed == null) return null;
    return CompanyTime.of(parsed);
  }

  String? _headerSubtitle() {
    final comp = (_scan.componentPath ?? '').trim();
    final dt = _scanTimestamp();
    if (dt == null) return comp.isEmpty ? null : comp;
    final date = '${_two(dt.day)}.${_two(dt.month)}';
    final time = '${_two(dt.hour)}:${_two(dt.minute)}';
    if (comp.isNotEmpty) return '$comp · $date $time';
    return 'Осмотр от $date · $time';
  }

  /// Читаемые строки встроенной наработки (`Scan.usageUpdates`) по локальному
  /// кэшу оборудования. Никогда не показывает сырой UUID: если параметра уже
  /// нет в кэше, выводит только значение.
  List<String> _usageDisplayLines() {
    final raw = (_scan.usageUpdates ?? '').trim();
    if (raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final dp = GlobalState.dataProvider;
      final result = <String>[];
      for (final item in decoded) {
        if (item is! Map) continue;
        final uuid = (item['usage_parameter_uuid'] ?? '').toString().trim();
        final rawValue = item['current_value'];
        if (rawValue == null) continue;
        final parsedNum = rawValue is num
            ? rawValue.toDouble()
            : double.tryParse(rawValue.toString().replaceAll(',', '.'));
        final valueStr = parsedNum != null
            ? formatQuantity(parsedNum)
            : rawValue.toString().trim();
        if (valueStr.isEmpty) continue;
        final info = uuid.isEmpty
            ? (name: null, shortUnit: null)
            : dp.usageParameterInfo(
                equipmentUuid: _scan.equipmentUuid,
                parameterUuid: uuid,
              );
        final withUnit = (info.shortUnit ?? '').isNotEmpty
            ? '$valueStr ${info.shortUnit}'
            : valueStr;
        result.add(
          (info.name ?? '').isNotEmpty ? '${info.name}: $withUnit' : withUnit,
        );
      }
      return result;
    } catch (_) {
      return const [];
    }
  }

  /// Название выбранной проблемы («Другое» или типовая по кэшу / сохранённому
  /// названию); `null`, если проблема в осмотре не указывалась.
  String? _problemDisplayLabel() {
    if (_scan.isOtherFault == true) return TypicalProblem.other.title;
    final faultUuid = (_scan.faultUuid ?? '').trim();
    if (faultUuid.isEmpty) return null;
    final cached = GlobalState.dataProvider.typicalProblemTitleByUuid(faultUuid);
    if (cached != null && cached.trim().isNotEmpty) return cached.trim();
    final stored = (_scan.faultTitle ?? '').trim();
    if (stored.isNotEmpty) return stored;
    return ScanConflictStrings.unknownTypicalProblem;
  }

  /// Направление задачи «Проблема»; `null` для обычных осмотров без
  /// `createProblemTask`.
  String? _directionDisplayLabel() {
    if (!_scan.createProblemTask) return null;
    final uuid = (_scan.problemDirectionUuid ?? '').trim();
    if (uuid.isEmpty) return ProblemDirectionStrings.notSelected;
    final cached = GlobalState.dataProvider.problemDirectionByUuid(uuid)?.name;
    if (cached != null && cached.trim().isNotEmpty) return cached.trim();
    final stored = (_scan.problemDirectionName ?? '').trim();
    if (stored.isNotEmpty) return stored;
    return ProblemDirectionStrings.directionChangedTitle;
  }

  /// Человекочитаемый приоритет осмотра; `null`, если не задан.
  String? _priorityDisplayLabel() {
    switch ((_scan.priority ?? '').trim().toLowerCase()) {
      case 'low':
        return Strings.low;
      case 'medium':
        return Strings.medium;
      case 'high':
        return Strings.high;
      case 'critical':
        return 'Критический';
      default:
        return null;
    }
  }

  String _inspectionClipboardText() {
    final usageLines = _usageDisplayLines();
    final problemLabel = _problemDisplayLabel();
    final priorityLabel = _priorityDisplayLabel();
    final directionLabel = _directionDisplayLabel();
    final lines = <String>[
      _equipmentName(),
      if ((_scan.componentPath ?? '').trim().isNotEmpty)
        '${InspectionComponentStrings.title}: ${_scan.componentPath!.trim()}',
      if (_scanTimestamp() case final dt?)
        'Время: ${_two(dt.day)}.${_two(dt.month)} ${_two(dt.hour)}:${_two(dt.minute)}',
      if ((_scan.taskTitle ?? '').trim().isNotEmpty)
        '${ScanConflictStrings.taskLabel}: ${_scan.taskTitle!.trim()}',
      if (problemLabel != null)
        '${ScanConflictStrings.problemLabel}: $problemLabel',
      if (priorityLabel != null)
        '${ScanConflictStrings.priorityLabel}: $priorityLabel',
      if (directionLabel != null)
        '${ProblemDirectionStrings.title}: $directionLabel',
      if (usageLines.length == 1)
        '${ScanConflictStrings.usageLabel}: ${usageLines.single}'
      else if (usageLines.length > 1) ...[
        '${ScanConflictStrings.usageLabel}:',
        for (final line in usageLines) '- $line',
      ],
      '${ScanConflictStrings.commentLabel}: '
          '${(_scan.comment ?? '').trim().isEmpty ? ScanConflictStrings.noComment : _scan.comment!.trim()}',
      if (_lines.isEmpty)
        '${ScanConflictStrings.consumptionLabel}: ${ScanConflictStrings.noConsumption}'
      else ...[
        '${ScanConflictStrings.consumptionLabel}:',
        for (final line in _lines)
          '- ${line.sparePartName}: ${_withUnit(line.quantity, line.unitName ?? '')}',
      ],
      'Причина отказа: $_reason',
    ];
    return lines.join('\n');
  }

  Future<void> _copyInspectionData() async {
    await Clipboard.setData(ClipboardData(text: _inspectionClipboardText()));
    if (!mounted) return;
    _copiedResetTimer?.cancel();
    setState(() => _dataCopied = true);
    _copiedResetTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => _dataCopied = false);
    });
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    final cs = Theme.of(context).colorScheme;
    messenger.clearSnackBars();
    messenger.showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 3),
        behavior: SnackBarBehavior.floating,
        backgroundColor: cs.inverseSurface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppConstants.radiusMD),
        ),
        content: Row(
          children: [
            Icon(Icons.check_rounded, size: 18, color: cs.primary),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                ScanConflictStrings.dataCopiedSnack,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w500,
                  height: 1.35,
                  color: cs.onInverseSurface,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _reasonHintText({required bool stockFixed}) => stockFixed
      ? ScanConflictStrings.stockFixedHint
      : _isMissingSparePart
          ? (_hasChanges
              ? ScanConflictStrings.missingSparePartFixedHint
              : ScanConflictStrings.missingSparePartHint)
          : _isClosedByOther
              ? ScanConflictStrings.closedByOtherHint
              : _isTakenByOther
                  ? ScanConflictStrings.takenByOtherHint
                  : _isTakenOrClosedLegacy
                      ? ScanConflictStrings.takenOrClosedHint
                      : isNoRightsReason(_effectiveError)
                          ? ScanConflictStrings.noRightsHint
                          : _isWithdrawn
                              ? ScanConflictStrings.withdrawnHint
                              : _isMissed
                                  ? ScanConflictStrings.missedHint
                                  : _isReworkOutdated
                                      ? ScanConflictStrings.reworkOutdatedHint
                                      : _isKeyConflict
                                          ? ScanConflictStrings.keyConflictHint
                                          : _isInspectionResultConflict
                                              ? (_serverComparison?.isExactMatch == true
                                                  ? ScanConflictStrings
                                                      .resultConflictMatchHint
                                                  : _serverComparison
                                                              ?.hasKnownDifference ==
                                                          true
                                                      ? ScanConflictStrings
                                                          .resultConflictDiffHint
                                                      : ScanConflictStrings
                                                          .resultConflictHint)
                                              : _isStaleRevision
                                                  ? ScanConflictStrings
                                                      .staleRevisionHint
                                                  : _isInvalidDirection
                                                      ? ProblemDirectionStrings
                                                          .invalidDirectionHint
                                                      : _isInvalidProblemReport
                                                          ? ProblemDirectionStrings
                                                              .invalidProblemReportHint
                                                          : _isComponentRefused
                                              ? InspectionComponentStrings
                                                  .refusedHint
                                              : _isComponentRefusedFinal
                                                  ? ScanConflictStrings
                                                      .componentRefusedFinalHint
                                                  : _canResendWithoutFiles
                                                      ? (_isTaskPhotoLimitExceeded
                                                          ? ProblemDirectionStrings
                                                              .taskPhotoLimitExceededWithDataHint
                                                          : _isPhotoTooLarge
                                                              ? ScanConflictStrings
                                                                  .photoTooLargeWithDataHint
                                                              : ScanConflictStrings
                                                                  .photoRefusedWithDataHint)
                                                      : _isPhotoRefused
                                                          ? (_isTaskPhotoLimitExceeded
                                                              ? ProblemDirectionStrings
                                                                  .taskPhotoLimitExceededFinalHint
                                                              : _isPhotoTooLarge
                                                                  ? ScanConflictStrings
                                                                      .photoTooLargeFinalHint
                                                                  : ScanConflictStrings
                                                                      .photoRefusedFinalHint)
                                                          : _canResendWithoutFault
                                                              ? ScanConflictStrings
                                                                  .missingFaultWithDataHint
                                                              : _isMissingFault
                                                                  ? ScanConflictStrings
                                                                      .missingFaultFinalHint
                                                                  : _canResendWithoutUsage
                                                                      ? ScanConflictStrings
                                                                          .usageRefusedHint
                                                                      : ScanConflictStrings
                                                                          .genericHint;

  // ── правка расхода ────────────────────────────────────────────────────

  void _changeQuantity(int index, double delta) {
    final next = _lines[index].quantity + delta;
    if (next <= 0) return;
    _setQuantity(index, next);
  }

  /// Ноль и отрицательные не принимаем — как и в форме осмотра: позиция с
  /// нулём не списалась бы, а в списке выглядела бы заполненной. Убрать
  /// позицию совсем можно корзиной.
  ///
  /// Округление до четырёх знаков — то же, что в карточке ремонта и в форме
  /// осмотра, и по той же причине: шаг счётчика для дробного количества равен
  /// 0,1, а `0.25 - 0.1` в double даёт `0.15000000000000002`. Без округления
  /// это число и печаталось бы на экране, и уходило бы на сервер — причём
  /// именно здесь, где количества правят чаще всего: экран открывается после
  /// отказа по нехватке ЗИП.
  void _setQuantity(int index, double value) {
    value = roundConsumptionQuantity(value);
    if (value <= 0) return;
    final item = _lines[index];
    if (item.quantity == value) return;
    setState(() {
      _lines = [..._lines];
      _lines[index] = ConsumptionLine(
        sparePartUuid: item.sparePartUuid,
        sparePartName: item.sparePartName,
        unitName: item.unitName,
        quantity: value,
        normQuantity: item.normQuantity,
      );
    });
  }

  void _removePosition(int index) {
    setState(() => _lines = [..._lines]..removeAt(index));
  }

  Future<void> _addPosition() async {
    final picked = await showSparePartPicker(
      context,
      alreadyAddedUuids: _lines.map((item) => item.sparePartUuid).toSet(),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _lines = [
        ..._lines,
        ConsumptionLine(
          sparePartUuid: picked.uuid,
          sparePartName: picked.name,
          unitName: picked.unitLabel.isEmpty ? null : picked.unitLabel,
          quantity: 1,
        ),
      ];
    });
  }

  /// Уменьшает всё, чего не хватает, до остатка на складе.
  ///
  /// Числа берём те же, что показаны в списке нехватки, — серверные, если они
  /// пришли с отказом. Нажать одну кнопку вместо перебора счётчиков: обычно
  /// обходчику и нужно ровно это — списать столько, сколько на складе есть.
  ///
  /// Позиции с нулевым остатком убираем: списывать нечего, а строка с нулём на
  /// сервер всё равно не уйдёт.
  void _reduceToAvailable() {
    final available = _availableByUuid;
    final reduced = <ConsumptionLine>[];
    for (final line in _lines) {
      // Остаток считаем один раз на строку: в списочном литерале он выходил
      // трижды — в условии и в обеих ветках тернарника.
      final left = _availableFor(line, available);
      // Нулевой остаток — позицию убираем целиком: списывать нечего, а строка
      // с нулём на сервер всё равно не уйдёт.
      if (left <= 0) continue;
      reduced.add(
        line.quantity <= left
            ? line
            : ConsumptionLine(
                sparePartUuid: line.sparePartUuid,
                sparePartName: line.sparePartName,
                unitName: line.unitName,
                quantity: left,
                normQuantity: line.normQuantity,
              ),
      );
    }
    setState(() => _lines = reduced);
  }

  /// Есть ли что уменьшать — иначе кнопка бессмысленна.
  bool get _canReduce {
    final available = _availableByUuid;
    for (final line in _lines) {
      if (line.quantity > _availableFor(line, available)) return true;
    }
    return false;
  }

  void _showSnack(String message, {bool isError = false}) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    messenger.clearSnackBars();
    messenger.showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 3),
        backgroundColor: isError ? cs.error : null,
        content: Text(
          message,
          style: isError ? tt.bodyMedium?.copyWith(color: cs.onError) : null,
        ),
      ),
    );
  }

  void _scrollToReason() {
    if (!_scrollController.hasClients) return;
    _scrollController.animateTo(
      0,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
  }

  void _freezeConflictSnapshot({required bool deleting}) {
    final invalidDirection = _isInvalidDirection;
    final invalidProblemReport = _isInvalidProblemReport;
    final componentRefused = _isComponentRefused;
    final canResendWithoutUsage = _canResendWithoutUsage;
    final canResendWithoutFiles = _canResendWithoutFiles;
    final canResendWithoutFault = _canResendWithoutFault;
    setState(() {
      _isBusy = true;
      _isDeleting = deleting;
      _frozenError = _scan.lastError;
      _frozenErrorCode = _scan.lastErrorCode;
      _frozenShortages = _scan.lastShortages;
      _frozenInvalidDirection = invalidDirection;
      _frozenInvalidProblemReport = invalidProblemReport;
      _frozenComponentRefused = componentRefused;
      _frozenCanResendWithoutUsage = canResendWithoutUsage;
      _frozenCanResendWithoutFiles = canResendWithoutFiles;
      _frozenCanResendWithoutFault = canResendWithoutFault;
    });
  }

  void _clearBusySnapshot({bool reloadConsumptions = false}) {
    setState(() {
      _isBusy = false;
      _isDeleting = false;
      _frozenError = null;
      _frozenErrorCode = null;
      _frozenShortages = null;
      _frozenInvalidDirection = null;
      _frozenInvalidProblemReport = null;
      _frozenComponentRefused = null;
      _frozenCanResendWithoutUsage = null;
      _frozenCanResendWithoutFiles = null;
      _frozenCanResendWithoutFault = null;
      if (reloadConsumptions) {
        _lines = _consumptionsFromScan();
        _originalQuantities = _quantitiesOf(_lines);
        _photos = _decodePhotos();
      }
    });
  }

  Future<void> _runRetry(Future<ScanRetryOutcome> Function() action) async {
    if (_isBusy) return;
    _freezeConflictSnapshot(deleting: false);
    ScanRetryOutcome? outcome;
    Object? unexpectedError;
    try {
      outcome = await action();
    } catch (error) {
      unexpectedError = error;
    }
    if (!mounted) return;
    if (unexpectedError != null) {
      final left = GlobalState.dataProvider.scanBox.get(widget.scan.key());
      _showSnack(ScanConflictStrings.retryFailed, isError: true);
      if (left == null || !left.isRejected) {
        // Отказ уже снят в Hive — запись ушла в активную очередь, и оставлять
        // экран с пустой причиной нельзя.
        _close();
        return;
      }
      _clearBusySnapshot();
      return;
    }
    _handleRetryOutcome(outcome!);
  }

  /// Отправляет исправленный расход: переписывает позиции в очереди и снимает
  /// отметку об отказе.
  Future<void> _sendEdited() {
    final kept = _lines.where((line) => line.quantity > 0).toList();
    return _runRetry(
      () => GlobalState.dataProvider.retryRejectedScanWithConsumption(
        widget.scan.key(),
        // При первичном закрытии пустой расход не отправляем (`null` — списания
        // не будет). На доработке (`isRework`) отсутствие поля оставило бы на
        // сервере расход прошлой ревизии, поэтому полное удаление позиций
        // передаём явно как `'[]'`, чтобы сервер очистил расход и вернул ЗИП.
        actualConsumptions: kept.isEmpty
            ? (_scan.isRework ? '[]' : null)
            : jsonEncode([
                for (final line in kept)
                  {
                    'spare_part_uuid': line.sparePartUuid,
                    'quantity': line.quantity,
                  },
              ]),
        consumptionNames: kept.isEmpty
            ? null
            : jsonEncode({
                for (final line in kept) line.sparePartUuid: line.sparePartName,
              }),
      ),
    );
  }

  /// Повтор отправки: снимаем отметку об отказе, и очередь берёт осмотр снова.
  ///
  /// Осмысленно ровно после того, как администратор пополнил склад. Если он
  /// этого не сделал, сервер откажет тем же текстом, и экран откроется опять.
  Future<void> _retry() => _runRetry(
        () => GlobalState.dataProvider.retryRejectedScan(widget.scan.key()),
      );

  /// Обрабатывает исход ручного повтора: закрывает экран, когда разбирать
  /// больше нечего, и явно сообщает причину; при повторном отказе остаётся
  /// здесь, прокручивает экран к плашке причины и показывает текст отказа.
  void _handleRetryOutcome(ScanRetryOutcome outcome) {
    switch (outcome) {
      case ScanRetryOutcome.authExpired:
        // Тихо закрываем экран, чтобы освободить `HoldsSessionSignOut` и дать
        // `main.dart` штатно вывести обходчика на экран входа.
        _close();
        return;
      case ScanRetryOutcome.delivered:
        _showSnack(ScanConflictStrings.sentSuccess);
        _close();
        return;
      case ScanRetryOutcome.deferred:
        _showSnack(ScanConflictStrings.deferredOffline);
        _close();
        return;
      case ScanRetryOutcome.waitingForUsage:
        _showSnack(ScanConflictStrings.waitingForUsage);
        _close();
        return;
      case ScanRetryOutcome.rejected:
        _clearBusySnapshot(reloadConsumptions: true);
        _scrollToReason();
        _showSnack(_reason, isError: true);
        return;
      case ScanRetryOutcome.unchanged:
        final left = GlobalState.dataProvider.scanBox.get(widget.scan.key());
        if (left == null || !left.isRejected) {
          _close();
          return;
        }
        _clearBusySnapshot(reloadConsumptions: true);
        return;
    }
  }

  Future<void> _delete() async {
    if (_isBusy) return;
    // Тот же диалог, что у черновика ремонта: значок в красном квадрате,
    // заголовок, что пропадёт, плашка с необратимостью и две кнопки.
    final isExactServerMatch =
        _isInspectionResultConflict && _serverComparison?.isExactMatch == true;
    final confirmed = await confirmRepairDelete(
      context,
      title: isExactServerMatch
          ? ScanConflictStrings.deleteLocalCopyTitle
          : ScanConflictStrings.deleteTitle,
      // Задача у другого исполнителя — «снова станет активной» было бы
      // неправдой.
      body: isExactServerMatch
          ? ScanConflictStrings.resultConflictDeleteMatchBody
          : _isInspectionResultConflict
              ? ScanConflictStrings.resultConflictDeleteDiffBody
              : _isClosedByOther
                  ? ScanConflictStrings.deleteClosedBody
                  : _isTakenByOther || _isTakenOrClosedLegacy
                      ? ScanConflictStrings.deleteTakenBody
                      : _isWithdrawn
                          ? ScanConflictStrings.deleteWithdrawnBody
                          : _isMissed
                              ? ScanConflictStrings.deleteMissedBody
                              : (_scan.taskUuid ?? '').trim().isEmpty
                                  ? ScanConflictStrings.deleteDirectBody
                                  : ScanConflictStrings.deleteBody,
      note: RepairStrings.deleteIrreversible,
    );
    if (!confirmed || !mounted) return;
    _freezeConflictSnapshot(deleting: true);
    try {
      final waitSync =
          await GlobalState.dataProvider.deleteRejectedScan(_scan.key());
      if (!mounted) return;
      // Задачу удаляла прошлая версия — в список её вернёт только
      // синхронизация (ревью 01.12.2026).
      if (waitSync) {
        _showSnack(DialogStrings.tasksReturnAfterSync);
      }
      _close();
    } catch (_) {
      if (!mounted) return;
      _clearBusySnapshot();
      _showSnack(ScanConflictStrings.deleteFailed, isError: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    // Нехватку считаем по правленому списку: обходчик уменьшает количества
    // прямо здесь, и блок «чего не хватает» обязан гаснуть по мере правки —
    // иначе непонятно, достаточно ли уже исправлено.
    final shortages = _isStockShortage
        ? _shortages(_lines)
        : const <(String, double, double, String)>[];

    final headerSub = _headerSubtitle();
    final isLight = Theme.of(context).brightness == Brightness.light;
    final reasonBg =
        isLight ? cs.errorContainer : cs.error.withValues(alpha: 0.16);
    final taskTitle = (_scan.taskTitle ?? '').trim();
    final problemLabel = _problemDisplayLabel();
    final priorityLabel = _priorityDisplayLabel();
    final directionLabel = _directionDisplayLabel();
    final usageLines = _usageDisplayLines();
    final commentText = (_scan.comment ?? '').trim().isEmpty
        ? ScanConflictStrings.noComment
        : _scan.comment!.trim();

    final dataRows = <Widget>[
      if (taskTitle.isNotEmpty)
        _DataFieldRow(
          label: ScanConflictStrings.taskLabel,
          child: Text(
            taskTitle,
            style: TextStyle(
              fontSize: 14,
              height: 1.42,
              fontWeight: FontWeight.w400,
              color: cs.onSurfaceVariant,
            ),
          ),
        ),
      if (problemLabel != null)
        _DataFieldRow(
          label: ScanConflictStrings.problemLabel,
          child: Text(
            problemLabel,
            style: TextStyle(
              fontSize: 14,
              height: 1.42,
              fontWeight: FontWeight.w400,
              color: cs.onSurfaceVariant,
            ),
          ),
        ),
      if (priorityLabel != null)
        _DataFieldRow(
          label: ScanConflictStrings.priorityLabel,
          child: Text(
            priorityLabel,
            style: TextStyle(
              fontSize: 14,
              height: 1.42,
              fontWeight: FontWeight.w400,
              color: cs.onSurfaceVariant,
            ),
          ),
        ),
      if (directionLabel != null)
        _DataFieldRow(
          label: ProblemDirectionStrings.title,
          child: Text(
            directionLabel,
            style: TextStyle(
              fontSize: 14,
              height: 1.42,
              fontWeight: FontWeight.w400,
              color: cs.onSurfaceVariant,
            ),
          ),
        ),
      if (usageLines.isNotEmpty)
        _DataFieldRow(
          label: ScanConflictStrings.usageLabel,
          child: Text(
            usageLines.join('\n'),
            style: TextStyle(
              fontSize: 14,
              height: 1.42,
              fontWeight: FontWeight.w400,
              color: cs.onSurfaceVariant,
            ),
          ),
        ),
      _DataFieldRow(
        label: ScanConflictStrings.commentLabel,
        child: Text(
          commentText,
          style: TextStyle(
            fontSize: 14,
            height: 1.42,
            fontWeight: FontWeight.w400,
            color: cs.onSurfaceVariant,
          ),
        ),
      ),
      if (_photos.isNotEmpty)
        _DataFieldRow(
          label: ScanConflictStrings.photosLabel,
          spacing: 6,
          child: Padding(
            padding: const EdgeInsets.only(top: 2),
            child: () {
              final hasInvalid = _isPhotoRefused &&
                  _photos.any((b) => validatePhotoBytes(b) != null);
              return Wrap(
                spacing: 12,
                runSpacing: 12,
                children: [
                  for (var i = 0; i < _photos.length; i++)
                    () {
                      final bytes = _photos[i];
                      final isFailed = _isPhotoRefused &&
                          (hasInvalid
                              ? validatePhotoBytes(bytes) != null
                              : true);
                      return ConflictPhotoStatusTile(
                        hasError: isFailed,
                        // Осмотр отправляется одним атомарным запросом: при
                        // отказе на сервер не уехало ни одного фото, поэтому
                        // валидным снимкам нельзя показывать зелёное «Загружено».
                        statusLabel: isFailed
                            ? RejectedQueueStrings.repairPhotoFailed
                            : null,
                        onTap: () => _showPhoto(i),
                        image: Image.memory(
                          bytes,
                          fit: BoxFit.cover,
                          cacheWidth: 222,
                          gaplessPlayback: true,
                          errorBuilder: (_, __, ___) => Container(
                            color: cs.surfaceContainerHigh,
                            alignment: Alignment.center,
                            child: Icon(
                              Icons.broken_image_outlined,
                              size: 24,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        ),
                      );
                    }(),
                ],
              );
            }(),
          ),
        ),
      if (taskTitle.isNotEmpty || _lines.isNotEmpty || _canEditConsumption)
        _DataFieldRow(
        label: ScanConflictStrings.consumptionLabel,
        spacing: _lines.isNotEmpty || _canEditConsumption ? 6 : 4,
        child: _canEditConsumption
            ? SparePartConsumptionSection(
                lines: _lines,
                editable: !_isBusy,
                hasNorm: false,
                canFillFromNorm: false,
                showStockWarnings: false,
                writeOffNote: InspectionConsumptionStrings.writeOffNote,
                emptyNote: ScanConflictStrings.noConsumption,
                onAdd: _addPosition,
                onFillFromNorm: () {},
                onChangeQuantity: _changeQuantity,
                onSetQuantity: _setQuantity,
                onRemove: _removePosition,
                secondaryAction: _isStockShortage
                    ? ConsumptionSecondaryAction(
                        icon: Icons.south_rounded,
                        iconAsset: AppSvgIcon.arrowDownFromLine,
                        iconSize: 16,
                        label: ScanConflictStrings.reduceToAvailable,
                        below: true,
                        onPressed:
                            _isBusy || !_canReduce ? null : _reduceToAvailable,
                      )
                    : null,
              )
            : _lines.isEmpty
                ? Text(
                    ScanConflictStrings.noConsumption,
                    style: TextStyle(
                      fontSize: 14,
                      height: 1.42,
                      fontWeight: FontWeight.w400,
                      color: cs.onSurfaceVariant,
                    ),
                  )
                : Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (var i = 0; i < _lines.length; i++) ...[
                          if (i > 0) const SizedBox(height: 8),
                          _ReadOnlyZipCard(
                            name: _lines[i].sparePartName,
                            quantityLabel: _withUnit(
                              _lines[i].quantity,
                              _lines[i].unitName ?? '',
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
      ),
    ];

    return Scaffold(
      appBar: AppBar(
        leading: BackButton(onPressed: _close),
        title: const Text(ScanConflictStrings.title),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Divider(
            height: 1,
            thickness: 1,
            color: cs.outlineVariant,
          ),
        ),
      ),
      body: ListView(
        controller: _scrollController,
        padding: const EdgeInsets.fromLTRB(
          AppConstants.spacingMD,
          AppConstants.spacingMD,
          AppConstants.spacingMD,
          20,
        ),
        children: [
          const _Label(ScanConflictStrings.reasonLabel),
          const SizedBox(height: AppConstants.spacingSM),
          // Объединённая плашка причины отказа и подсказки (по макетам UIFlow).
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            decoration: BoxDecoration(
              color: reasonBg,
              borderRadius: BorderRadius.circular(AppConstants.radiusMD),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _reason,
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                    height: 1.35,
                    color: cs.error,
                  ),
                ),
                if (shortages.isEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    _reasonHintText(
                      stockFixed: _isStockShortage && _hasChanges,
                    ),
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.45,
                      color: cs.error,
                    ),
                  ),
                ],
              ],
            ),
          ),

          // Что просить у администратора. Блок только при нехватке остатков:
          // на прочих отказах пополнять нечего.
          if (shortages.isNotEmpty) ...[
            const SizedBox(height: 20),
            const _Label(ScanConflictStrings.shortageLabel),
            const SizedBox(height: AppConstants.spacingSM),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(AppConstants.spacingMD),
              decoration: BoxDecoration(
                color: cs.warning.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(AppConstants.radiusMD),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    ScanConflictStrings.askAdminTitle,
                    style: tt.bodyMedium?.copyWith(
                      color: cs.warning,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    ScanConflictStrings.askAdminBody,
                    style: tt.bodySmall?.copyWith(color: cs.warning),
                  ),
                  const SizedBox(height: AppConstants.spacingMD),
                  Divider(
                    height: 1,
                    color: cs.warning.withValues(alpha: 0.4),
                  ),
                  const SizedBox(height: AppConstants.spacingMD),
                  Text(
                    ScanConflictStrings.shortageListLabel,
                    style: tt.bodySmall?.copyWith(color: cs.warning),
                  ),
                  const SizedBox(height: AppConstants.spacingXS),
                  for (final item in shortages)
                    Padding(
                      padding:
                          const EdgeInsets.only(bottom: AppConstants.spacingXS),
                      child: Text(
                        ScanConflictStrings.needShortage(
                          item.$1,
                          _withUnit(item.$2, item.$4),
                          _withUnit(item.$3, item.$4),
                        ),
                        style: tt.bodyMedium?.copyWith(color: cs.onSurface),
                      ),
                    ),
                  const SizedBox(height: AppConstants.spacingSM),
                  SizedBox(
                    width: double.infinity,
                    height: AppConstants.buttonHeight,
                    child: OutlinedButton.icon(
                      onPressed: () => _copy(_shortageText(shortages)),
                      icon: Icon(Icons.copy_rounded,
                          size: 20, color: cs.onSurface),
                      label: const Text(ScanConflictStrings.copy),
                    ),
                  ),
                ],
              ),
            ),
          ],

          if (_isInspectionResultConflict &&
              (_scan.taskUuid ?? '').isNotEmpty) ...[
            const SizedBox(height: 20),
            const _Label(ScanConflictStrings.serverResultLabel),
            const SizedBox(height: AppConstants.spacingSM),
            _buildServerComparisonCard(cs),
          ],

          const SizedBox(height: 20),
          const _Label(ScanConflictStrings.dataLabel),
          const SizedBox(height: AppConstants.spacingSM),
          Material(
            color: cs.surfaceContainerLowest,
            clipBehavior: Clip.antiAlias,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppConstants.radiusLG),
              side: BorderSide(color: cs.outlineVariant, width: 1),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Шапка карточки оборудования
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 14,
                  ),
                  decoration: BoxDecoration(
                    color: cs.surfaceContainerLow,
                    border: Border(
                      bottom: BorderSide(color: cs.outlineVariant, width: 1),
                    ),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 44,
                        height: 44,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: cs.surfaceContainerHigh,
                          borderRadius:
                              BorderRadius.circular(AppConstants.radiusMD),
                        ),
                        child: Icon(
                          Icons.precision_manufacturing_outlined,
                          size: 24,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              _equipmentName(),
                              style: TextStyle(
                                fontSize: 15.5,
                                fontWeight: FontWeight.w600,
                                height: 1.3,
                                color: cs.onSurface,
                              ),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            if (headerSub != null) ...[
                              const SizedBox(height: 2),
                              ComponentPathText(
                                headerSub,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  height: 1.3,
                                  color: cs.onSurfaceVariant,
                                ),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                // Строки данных осмотра
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 4,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var i = 0; i < dataRows.length; i++) ...[
                        if (i > 0)
                          Divider(
                            height: 1,
                            thickness: 1,
                            color: cs.surfaceContainer,
                          ),
                        dataRows[i],
                      ],
                    ],
                  ),
                ),
                // Подвал карточки с кнопкой «Скопировать данные осмотра»
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  decoration: BoxDecoration(
                    color: cs.surface,
                    border: Border(
                      top: BorderSide(color: cs.outlineVariant, width: 1),
                    ),
                  ),
                  child: SizedBox(
                    width: double.infinity,
                    height: 44,
                    child: OutlinedButton.icon(
                      onPressed: _copyInspectionData,
                      style: OutlinedButton.styleFrom(
                        backgroundColor: _dataCopied
                            ? cs.primaryContainer
                            : cs.surfaceContainerLowest,
                        foregroundColor: _dataCopied
                            ? cs.onPrimaryContainer
                            : cs.onSurface,
                        iconColor: _dataCopied
                            ? cs.onPrimaryContainer
                            : cs.onSurface,
                        side: BorderSide(
                          color: _dataCopied ? cs.primary : cs.outline,
                          width: 1,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius:
                              BorderRadius.circular(AppConstants.radiusMD),
                        ),
                        textStyle: TextStyle(
                          fontSize: 14,
                          fontWeight:
                              _dataCopied ? FontWeight.w600 : FontWeight.w500,
                        ),
                      ),
                      icon: Icon(
                        _dataCopied
                            ? Icons.check_rounded
                            : Icons.content_copy_rounded,
                        size: 18,
                      ),
                      label: Text(
                        _dataCopied
                            ? ScanConflictStrings.dataCopied
                            : ScanConflictStrings.copyData,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Container(
          padding: const EdgeInsets.fromLTRB(
            AppConstants.spacingMD,
            12,
            AppConstants.spacingMD,
            16,
          ),
          decoration: BoxDecoration(
            color: cs.surface,
            border: Border(
              top: BorderSide(color: cs.outlineVariant, width: 1),
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Задачу закрыл другой или её пропустили — повтор даст тот же
              // отказ, кнопки нет: остаётся только удалить.
              if (_isInvalidDirection) ...[
                ConstrainedBox(
                  constraints: const BoxConstraints(
                    minHeight: 52,
                    minWidth: double.infinity,
                  ),
                  child: ElevatedButton.icon(
                    onPressed: _isBusy ? null : _pickAnotherDirection,
                    icon: _isBusy && !_isDeleting
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.explore_outlined),
                    label: Text(
                      _isBusy && !_isDeleting
                          ? ScanConflictStrings.sending
                          : ProblemDirectionStrings.pickAnotherDirection,
                    ),
                  ),
                ),
                const SizedBox(height: AppConstants.spacingSM),
              ] else if (_isInvalidProblemReport) ...[
                ConstrainedBox(
                  constraints: const BoxConstraints(
                    minHeight: 52,
                    minWidth: double.infinity,
                  ),
                  child: ElevatedButton.icon(
                    onPressed: _isBusy ? null : _replaceProblem,
                    icon: _isBusy && !_isDeleting
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.swap_horiz_rounded),
                    label: Text(
                      _isBusy && !_isDeleting
                          ? ScanConflictStrings.sending
                          : ProblemDirectionStrings.replaceProblem,
                    ),
                  ),
                ),
                const SizedBox(height: AppConstants.spacingSM),
              ] else if (_isComponentRefused) ...[
                ConstrainedBox(
                  constraints: const BoxConstraints(
                    minHeight: 52,
                    minWidth: double.infinity,
                  ),
                  child: ElevatedButton.icon(
                    onPressed: _isBusy ? null : _resendWithoutComponent,
                    icon: _isBusy && !_isDeleting
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.account_tree_outlined),
                    label: Text(
                      _isBusy && !_isDeleting
                          ? ScanConflictStrings.sending
                          : (_scan.taskUuid ?? '').isNotEmpty
                              ? InspectionComponentStrings.sendToTaskTarget
                              : InspectionComponentStrings.sendWithoutComponent,
                    ),
                  ),
                ),
                const SizedBox(height: AppConstants.spacingSM),
              ] else if (_canResendWithoutFiles) ...[
                ConstrainedBox(
                  constraints: const BoxConstraints(
                    minHeight: 52,
                    minWidth: double.infinity,
                  ),
                  child: ElevatedButton.icon(
                    onPressed: _isBusy ? null : _resendWithoutFiles,
                    icon: _isBusy && !_isDeleting
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const AppSvgIcon(AppSvgIcon.sendPaperPlane, size: 19),
                    label: Text(
                      _isBusy && !_isDeleting
                          ? ScanConflictStrings.sending
                          : ScanConflictStrings.sendWithoutFiles,
                    ),
                  ),
                ),
                const SizedBox(height: AppConstants.spacingSM),
              ] else if (_canResendWithoutFault) ...[
                ConstrainedBox(
                  constraints: const BoxConstraints(
                    minHeight: 52,
                    minWidth: double.infinity,
                  ),
                  child: ElevatedButton.icon(
                    onPressed: _isBusy ? null : _resendWithoutFault,
                    icon: _isBusy && !_isDeleting
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const AppSvgIcon(AppSvgIcon.sendPaperPlane, size: 19),
                    label: Text(
                      _isBusy && !_isDeleting
                          ? ScanConflictStrings.sending
                          : ScanConflictStrings.sendWithoutFault,
                    ),
                  ),
                ),
                const SizedBox(height: AppConstants.spacingSM),
              ] else if (_canResendWithoutUsage) ...[
                ConstrainedBox(
                  constraints: const BoxConstraints(
                    minHeight: 52,
                    minWidth: double.infinity,
                  ),
                  child: ElevatedButton.icon(
                    onPressed: _isBusy ? null : _resendWithoutUsage,
                    icon: _isBusy && !_isDeleting
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const AppSvgIcon(AppSvgIcon.sendPaperPlane, size: 19),
                    label: Text(
                      _isBusy && !_isDeleting
                          ? ScanConflictStrings.sending
                          : ScanConflictStrings.sendWithoutUsage,
                    ),
                  ),
                ),
                const SizedBox(height: AppConstants.spacingSM),
              ] else if (_isStaleRevision) ...[
                ConstrainedBox(
                  constraints: const BoxConstraints(
                    minHeight: 52,
                    minWidth: double.infinity,
                  ),
                  child: ElevatedButton.icon(
                    onPressed:
                        _isBusy || _isRefreshingTasks ? null : _refreshTasks,
                    icon: _isRefreshingTasks
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.refresh_rounded),
                    label: Text(
                      _isRefreshingTasks
                          ? ScanConflictStrings.refreshingTasks
                          : ScanConflictStrings.refreshTasks,
                    ),
                  ),
                ),
                const SizedBox(height: AppConstants.spacingSM),
              ] else if (!_isFinal) ...[
                ConstrainedBox(
                  constraints: const BoxConstraints(
                    minHeight: 52,
                    minWidth: double.infinity,
                  ),
                  // Правил расход — отправляем исправленное, не правил —
                  // повторяем прежнее. Разные действия и подписаны по-разному:
                  // повтор без правки при неизменившемся складе даст тот же
                  // отказ, и обходчик должен это понимать до нажатия.
                  child: ElevatedButton.icon(
                    onPressed:
                        _isBusy ? null : (_hasChanges ? _sendEdited : _retry),
                    icon: _isBusy && !_isDeleting
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Icon(
                            _hasChanges
                                ? Icons.check_rounded
                                : Icons.refresh_rounded,
                          ),
                    label: Text(
                      _isBusy && !_isDeleting
                          ? ScanConflictStrings.sending
                          : _hasChanges
                              ? ScanConflictStrings.retryEdited
                              : ScanConflictStrings.retry,
                    ),
                  ),
                ),
                const SizedBox(height: AppConstants.spacingSM),
              ],
              // Заливкой, а не текстом: удаление необратимо, и рядом с
              // зелёной «Повторить отправку» бледная надпись читалась как
              // второстепенная ссылка, а не как опасное действие.
              ConstrainedBox(
                constraints: const BoxConstraints(
                  minHeight: AppConstants.buttonHeight,
                  minWidth: double.infinity,
                ),
                child: ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: cs.error,
                    foregroundColor: cs.onError,
                  ),
                  onPressed: _isBusy ? null : _delete,
                  icon: _isBusy && _isDeleting
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.delete_outline_rounded, size: 20),
                  label: Text(
                    _isInspectionResultConflict &&
                            _serverComparison?.isExactMatch == true
                        ? ScanConflictStrings.deleteLocalCopy
                        : ScanConflictStrings.delete,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _formatServerStatus(String status) {
    switch (status.toLowerCase()) {
      case 'closed':
        return 'Закрыт';
      case 'open':
        return 'Открыт';
      case 'scheduled':
        return 'Запланирован';
      case 'missed':
        return 'Пропущен';
      default:
        return status.isEmpty ? '—' : status;
    }
  }

  String _formatServerDate(DateTime dt) {
    final local = CompanyTime.of(dt);
    return '${_two(local.day)}.${_two(local.month)}.${local.year} '
        '${_two(local.hour)}:${_two(local.minute)}';
  }

  Widget _buildServerComparisonCard(ColorScheme cs) {
    final snapshot = _serverSnapshot;
    final comparison = _serverComparison;
    return Material(
      color: cs.surfaceContainerLowest,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppConstants.radiusLG),
        side: BorderSide(color: cs.outlineVariant, width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_serverSnapshotLoading) ...[
            const LinearProgressIndicator(minHeight: 2),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                ScanConflictStrings.serverResultLoading,
                style: TextStyle(
                  fontSize: 14,
                  color: cs.onSurfaceVariant,
                ),
              ),
            ),
          ] else if (snapshot == null) ...[
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    _serverSnapshotError ??
                        ScanConflictStrings.serverResultUnavailable,
                    style: TextStyle(
                      fontSize: 13.5,
                      height: 1.4,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    onPressed: _loadServerSnapshot,
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: const Text(ScanConflictStrings.refreshServerResult),
                  ),
                ],
              ),
            ),
          ] else ...[
            if (comparison != null) _buildComparisonBanner(cs, comparison),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if ((snapshot.inspectorName ?? '').isNotEmpty) ...[
                    _DataFieldRow(
                      label: ScanConflictStrings.serverInspectorLabel,
                      child: Text(
                        snapshot.inspectorName!,
                        style: TextStyle(
                          fontSize: 14,
                          height: 1.42,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ),
                    Divider(
                      height: 1,
                      thickness: 1,
                      color: cs.surfaceContainer,
                    ),
                  ],
                  _DataFieldRow(
                    label: ScanConflictStrings.serverStatusLabel,
                    child: Text(
                      snapshot.closedAt != null
                          ? '${_formatServerStatus(snapshot.resultStatus)} · '
                              '${_formatServerDate(snapshot.closedAt!)}'
                          : _formatServerStatus(snapshot.resultStatus),
                      style: TextStyle(
                        fontSize: 14,
                        height: 1.42,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ),
                  Divider(
                    height: 1,
                    thickness: 1,
                    color: cs.surfaceContainer,
                  ),
                  _DataFieldRow(
                    label: ScanConflictStrings.commentLabel,
                    child: Text(
                      (snapshot.comment ?? '').trim().isEmpty
                          ? ScanConflictStrings.noComment
                          : snapshot.comment!.trim(),
                      style: TextStyle(
                        fontSize: 14,
                        height: 1.42,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ),
                  Divider(
                    height: 1,
                    thickness: 1,
                    color: cs.surfaceContainer,
                  ),
                  _DataFieldRow(
                    label: ScanConflictStrings.photosLabel,
                    child: Text(
                      ScanConflictStrings.photosCount(snapshot.photos.length),
                      style: TextStyle(
                        fontSize: 14,
                        height: 1.42,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ),
                  Divider(
                    height: 1,
                    thickness: 1,
                    color: cs.surfaceContainer,
                  ),
                  _DataFieldRow(
                    label: ScanConflictStrings.consumptionLabel,
                    child: snapshot.consumptions.isEmpty
                        ? Text(
                            ScanConflictStrings.noConsumption,
                            style: TextStyle(
                              fontSize: 14,
                              height: 1.42,
                              color: cs.onSurfaceVariant,
                            ),
                          )
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              for (var i = 0;
                                  i < snapshot.consumptions.length;
                                  i++) ...[
                                if (i > 0) const SizedBox(height: 8),
                                _ReadOnlyZipCard(
                                  name: snapshot.consumptions[i].sparePartName,
                                  quantityLabel: _withUnit(
                                    snapshot.consumptions[i].quantity,
                                    snapshot.consumptions[i].unitName,
                                  ),
                                ),
                              ],
                            ],
                          ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildComparisonBanner(
    ColorScheme cs,
    InspectionComparisonResult comparison,
  ) {
    final Color bg;
    final Color fg;
    final IconData icon;
    final String title;
    final notes = <String>[];

    if (comparison.isExactMatch) {
      bg = cs.primaryContainer;
      fg = cs.onPrimaryContainer;
      icon = Icons.check_circle_outline_rounded;
      title = ScanConflictStrings.compareMatchBadge;
    } else if (comparison.hasKnownDifference) {
      bg = cs.warning.withValues(alpha: 0.14);
      fg = cs.warning;
      icon = Icons.compare_arrows_rounded;
      title = ScanConflictStrings.compareDiffBadge;
      if (!comparison.commentMatches) {
        notes.add(ScanConflictStrings.compareDiffComment);
      }
      if (!comparison.consumptionMatches) {
        notes.add(ScanConflictStrings.compareDiffConsumption);
      }
      if (comparison.photosMatches == false) {
        notes.add(ScanConflictStrings.compareDiffPhotos);
      } else if (comparison.photosMatches == null) {
        notes.add(
          comparison.hasUndecodableLocalPhotos
              ? ScanConflictStrings.comparePhotosCorruptedNote
              : ScanConflictStrings.comparePhotosManualNote,
        );
      }
      if (comparison.hasUnverifiedUsageUpdates) {
        notes.add(ScanConflictStrings.compareUsageManualNote);
      }
    } else {
      bg = cs.surfaceContainerLow;
      fg = cs.onSurface;
      icon = Icons.help_outline_rounded;
      title = ScanConflictStrings.compareManualBadge;
      if (comparison.photosMatches == null) {
        notes.add(
          comparison.hasUndecodableLocalPhotos
              ? ScanConflictStrings.comparePhotosCorruptedNote
              : ScanConflictStrings.comparePhotosManualNote,
        );
      }
      if (comparison.hasUnverifiedUsageUpdates) {
        notes.add(ScanConflictStrings.compareUsageManualNote);
      }
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: bg,
        border: Border(
          bottom: BorderSide(color: cs.outlineVariant, width: 1),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 18, color: fg),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: fg,
                  ),
                ),
              ),
            ],
          ),
          if (notes.isNotEmpty) ...[
            const SizedBox(height: 4),
            for (final note in notes)
              Text(
                '• $note',
                style: TextStyle(
                  fontSize: 13,
                  height: 1.35,
                  color: fg,
                ),
              ),
          ],
        ],
      ),
    );
  }
}

/// Секционная подпись формы: прописными, с разрядкой — как на макетах UIFlow.
class _Label extends StatelessWidget {
  final String text;

  const _Label(this.text);

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Text(
      text,
      style: TextStyle(
        fontSize: 11.5,
        color: cs.onSurfaceVariant,
        letterSpacing: 0.6,
        fontWeight: FontWeight.w600,
      ),
    );
  }
}

/// Строка поля внутри карточки «Ваши данные»: чёрный полужирный заголовок +
/// содержимое (серое текстовое значение, фото или список ЗИП).
class _DataFieldRow extends StatelessWidget {
  final String label;
  final Widget child;
  final double spacing;

  const _DataFieldRow({
    required this.label,
    required this.child,
    this.spacing = 4,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Column(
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
          SizedBox(height: spacing),
          child,
        ],
      ),
    );
  }
}

/// Карточка позиции расхода ЗИП (1-в-1 с макетом UIFlow и `_NormSparePartCard`).
class _ReadOnlyZipCard extends StatelessWidget {
  final String name;
  final String quantityLabel;

  const _ReadOnlyZipCard({
    required this.name,
    required this.quantityLabel,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: cs.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(AppConstants.radiusMD),
        border: Border.all(color: cs.outlineVariant, width: 1),
      ),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: cs.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(AppConstants.radiusSM),
            ),
            child: SvgPicture.asset(
              'assets/images/spare_part.svg',
              width: 20,
              height: 20,
              colorFilter: ColorFilter.mode(
                cs.onSurfaceVariant,
                BlendMode.srcIn,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              name,
              style: TextStyle(
                fontSize: 14,
                height: 1.3,
                fontWeight: FontWeight.w400,
                color: cs.onSurface,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: 10),
          Container(
            constraints: const BoxConstraints(minWidth: 54, minHeight: 36),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: cs.surfaceContainerLow,
              borderRadius: BorderRadius.circular(AppConstants.radiusFull),
              border: Border.all(color: cs.outlineVariant, width: 1),
            ),
            child: Text(
              quantityLabel,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                color: cs.onSurfaceVariant,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

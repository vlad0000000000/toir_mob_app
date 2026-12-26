import '../../strings.dart';
import '../exceptions/app_exceptions.dart';
import '../utils/offline_error.dart';

/// Человекочитаемая причина, по которой сервер не принял осмотр.
///
/// Сделано по образцу `repairs/repair_error_messages.dart`: бэкенд отвечает
/// вперемешку — отказы по расходу ЗИП уже по-русски («Недостаточно ЗИП на
/// складе: …»), служебные проверки по-английски. Английский обходчику не
/// показываем, русское отдаём как есть.
String scanErrorMessage(Object error) {
  if (error is AuthExpiredException) {
    return ScanQueueStrings.errorAuthExpired;
  }
  // Нехватка ЗИП. Текст сервера здесь **английский** и таким останется: он
  // помечен в `backend/exceptions/common.py` как legacy и стабильный, а
  // локализовать его велено клиенту по `detail_code`. Числа не подставляем —
  // они лежат в `shortages` и показываются отдельным блоком.
  if (error is InsufficientStockException) {
    return ScanQueueStrings.errorInsufficientStock;
  }
  // Отказ по модели доступа — своими словами, а не текстом сервера: по этой
  // строке экран разбора и повтор после смены доступа узнают вид отказа
  // ([isClosedByOtherReason], [isTakenByOtherReason], [isNoRightsReason]).
  if (error is AccessDeniedException) {
    if (error.isClosedByOther) return ScanQueueStrings.errorClosedByOther;
    if (error.isTakenByOther) return ScanQueueStrings.errorTakenByOther;
    if (error.isNoRights) return ScanQueueStrings.errorNoRights;
  }
  if (isOfflineError(error)) {
    return ScanQueueStrings.errorNoConnection;
  }
  // Ключ записи уже ушёл с другим телом (бэкенд `81f644c`): текст сервера
  // говорит про `Idempotency-Key`, обходчику это ни о чём.
  if (error is ServerFailureException && error.isIdempotencyConflict) {
    return ScanQueueStrings.errorKeyConflict;
  }
  // Конфликт закрытия осмотра (409 `inspection_result_conflict`, бэкенд
  // `188aa07`): проверяем строго по коду до текстовых проверок.
  if (error is ServerFailureException && error.isInspectionResultConflict) {
    return ScanQueueStrings.errorInspectionResultConflict;
  }
  // Устаревшая версия задачи (412 `stale_revision`): сохраняем ввод и даём
  // обновить данные.
  if (error is ServerFailureException && error.isStaleRevision) {
    return ScanQueueStrings.errorStaleRevision;
  }
  // Отказ по направлению / неисправности / лимиту фото задачи «Проблема»
  // (бэкенд `04a8858`): проверяем строго по машинному коду до текстовых
  // эвристик.
  if (error is ServerFailureException) {
    if (error.errorCode == invalidDirectionCode) {
      return ProblemDirectionStrings.invalidDirectionError;
    }
    if (error.errorCode == invalidProblemReportCode) {
      return ProblemDirectionStrings.invalidProblemReportError;
    }
    if (error.errorCode == taskPhotoLimitExceededCode) {
      return ProblemDirectionStrings.taskPhotoLimitExceededError;
    }
    final reason = componentRefusalReason(error.errorCode);
    if (reason != null) return reason;
  }
  final raw = _stripExceptionPrefix(error.toString()).trim();
  final translated = _translateKnownScanError(raw);
  if (translated != null) return translated;
  return _looksRussian(raw) ? raw : ScanQueueStrings.errorGeneric;
}

/// Причина отказа для записи в очередь: [scanErrorMessage], кроме снятой
/// задачи ([isTaskWithdrawnError]) — у неё своя причина, по которой экран
/// разбора узнаёт отказ.
///
/// [closesTask] — запись закрывает задачу (`PATCH` по `task_uuid`).
String scanRejectionMessage(Object error, {required bool closesTask}) =>
    isTaskWithdrawnError(error, closesTask: closesTask)
        ? ScanQueueStrings.errorTaskWithdrawn
        : scanErrorMessage(error);

/// Сервер не нашёл задачу, которую закрывает результат: окончательный отказ
/// (бэкенд `29443f3`).
///
/// Снятый экземпляр (удалили задачу или оборудование) и невзятый экземпляр,
/// перенесённый на чужое направление, сервер не видит и отвечает 404 на
/// `PATCH`. Повтор сам по себе не поможет, поэтому запись не крутится в
/// очереди, а ждёт решения обходчика — как другие отказы по существу
/// ([isRetryableScanError] на 404 и так `false`). Данные не теряются: запись
/// с фото остаётся на телефоне.
///
/// Только для закрытия задачи: 404 на прямом осмотре значит «оборудование не
/// найдено», у него своя причина. И не временный сбой: без связи кода ответа
/// нет, 5xx — повтор.
bool isTaskWithdrawnError(Object error, {required bool closesTask}) {
  if (!closesTask) return false;
  if (isInspectionMissedError(error)) return true;
  if (scanErrorStatusCode(error) != 404) return false;
  // 404 на PATCH бывает не только при снятой задаче, но и при удалённой
  // типовой неисправности или удалённом параметре наработки: их нужно
  // обрабатывать отдельно, не маскируя под «задачу сняли».
  final raw = error.toString();
  if (raw.contains('Fault not found') ||
      raw.contains('was not found for inspection equipment')) {
    return false;
  }
  return true;
}

/// Сервер сам сказал, что экземпляр снят как пропущенный (409
/// `inspection_missed`, бэкенд `811c4dc`) — причина известна без второго
/// запроса ([withdrawnTaskReason]).
bool isInspectionMissedError(Object error) =>
    error is ServerFailureException && error.errorCode == inspectionMissedCode;

/// Сохранённая причина — «задачу сняли» ([isTaskWithdrawnError]).
bool isTaskWithdrawnReason(String? stored) =>
    stored == ScanQueueStrings.errorTaskWithdrawn;

/// Причина отказа 404 по задаче — по статусу экземпляра, перечитанного после
/// отказа (`GET /fault_inspections/{uuid}` отдаёт и пропущенные, бэкенд
/// `5a789dc`). `missed` — выдан следующий экземпляр, этот снят
/// ([ScanQueueStrings.errorTaskMissed]); иначе — общая «задачу сняли»: экземпляр
/// не найден (удалён, перенесён на чужое направление) или перечитать не вышло
/// ([refetchedStatus] `null`).
String withdrawnTaskReason(String? refetchedStatus) =>
    refetchedStatus == 'missed'
        ? ScanQueueStrings.errorTaskMissed
        : ScanQueueStrings.errorTaskWithdrawn;

/// Сохранённая причина — «задача пропущена» ([withdrawnTaskReason]).
bool isTaskMissedReason(String? stored) =>
    stored == ScanQueueStrings.errorTaskMissed;

/// Прежняя формулировка конфликта `Idempotency-Key` из словаря переводов.
const String _legacyKeyConflict =
    'Этот осмотр уже был отправлен с другими данными. Сообщите администратору.';

/// Сохранённая причина — устаревшая доработка (`review_revision`). Окончательно.
bool isReworkOutdatedReason(String? stored) =>
    stored != null &&
    scanStoredReason(stored) == ScanQueueStrings.errorReworkOutdated;

/// Сохранённая причина — конфликт `Idempotency-Key` с другими данными. Окончательно.
bool isKeyConflictReason(String? stored) {
  if (stored == null) return false;
  final translated = scanStoredReason(stored);
  return translated == ScanQueueStrings.errorKeyConflict ||
      translated == _legacyKeyConflict;
}

/// Сохранённая причина — конфликт результата закрытия осмотра
/// (`409 inspection_result_conflict`, бэкенд `188aa07`). Автоповторы
/// остановлены, нужна сверка с серверным результатом.
bool isInspectionResultConflictReason(String? stored) {
  if (stored == null) return false;
  return scanStoredReason(stored) ==
      ScanQueueStrings.errorInspectionResultConflict;
}

/// Сохранённая причина — устаревшая версия задачи (`412 stale_revision`).
bool isStaleRevisionScanReason(String? stored) {
  if (stored == null) return false;
  return scanStoredReason(stored) == ScanQueueStrings.errorStaleRevision;
}

/// Сохранённая причина — фотография превышает 10 МБ (`File exceeds 10 MB` /
/// `too large. Maximum size is 10MB`).
bool isPhotoTooLargeReason(String? stored) {
  final text = (stored ?? '').trim();
  if (text.isEmpty) return false;
  final translated = scanStoredReason(text);
  return translated == ScanQueueStrings.errorPhotoTooLarge ||
      text.contains('Фото больше 10 МБ') ||
      translated.contains('Фото больше 10 МБ');
}

/// Сохранённая причина — сервер или локальная проверка отклонили фотографию
/// (размер > 10 МБ, пустой файл, битый base64 или не-изображение): осмотр
/// можно отправить без фотографий, если в нём есть другие данные.
bool isPhotoRefusalReason(String? stored) {
  final text = (stored ?? '').trim();
  if (text.isEmpty) return false;
  if (isPhotoTooLargeReason(text)) return true;
  final translated = scanStoredReason(text);
  if (translated == ScanQueueStrings.errorPhotoInvalidFormat ||
      translated == ScanQueueStrings.errorPhotoEmpty ||
      translated == ProblemDirectionStrings.taskPhotoLimitExceededError) {
    return true;
  }
  return _photoRefusalMarkers.any(
    (marker) => text.contains(marker) || translated.contains(marker),
  );
}

/// Сохранённая причина — одна или несколько позиций ЗИП удалены/не найдены
/// (`400 "Один или несколько ЗИП не найдены"`): обходчик может убрать
/// пропавшую позицию на экране конфликта и отправить исправленный расход.
bool isMissingSparePartReason(String? stored) {
  final text = (stored ?? '').trim();
  if (text.isEmpty) return false;
  final translated = scanStoredReason(text);
  return _missingSparePartMarkers.any(
    (marker) => text.contains(marker) || translated.contains(marker),
  );
}

/// Сохранённая причина — выбранная типовая неисправность удалена или относится
/// к другому оборудованию (`404 Fault not found`): осмотр можно отправить без
/// привязки к типовой неисправности, сохранив остальные данные.
bool isMissingFaultReason(String? stored) {
  final text = (stored ?? '').trim();
  if (text.isEmpty) return false;
  final translated = scanStoredReason(text);
  return text.contains('Fault not found') ||
      text.contains('Fault belongs to another equipment') ||
      translated == 'Типовая неисправность не найдена' ||
      translated == 'Неисправность относится к другому оборудованию';
}

/// Причина отказа, уже лежащая в очереди, — для показа на экране.
///
/// [scanErrorMessage] переводит ошибку в момент отказа, но результат остаётся
/// в Hive навсегда. Осмотры, отклонённые прежними версиями приложения, хранят
/// английский текст сервера, и без этой проверки он доезжал до обходчика как
/// есть («Insufficient spare parts in warehouses»). Прогоняем сохранённое
/// через тот же словарь: непереведённое английское заменяем общей фразой —
/// показать английский хуже, чем показать «сервер не принял осмотр».
String scanStoredReason(String? stored) {
  final raw = _stripExceptionPrefix((stored ?? '').trim()).trim();
  if (raw.isEmpty) return ScanQueueStrings.errorGeneric;
  final translated = _translateKnownScanError(raw);
  if (translated != null) return translated;
  return _looksRussian(raw) ? raw : ScanQueueStrings.errorGeneric;
}

/// Сохранённая причина — «задачу уже выполнил другой исполнитель»: повторять
/// отправку бессмысленно, остаётся удалить запись.
bool isClosedByOtherReason(String? stored) =>
    stored == ScanQueueStrings.errorClosedByOther;

/// Сохранённая причина — «задачу взял в работу другой исполнитель»: задачу
/// ещё могут переназначить обратно, поэтому повтор доступен.
bool isTakenByOtherReason(String? stored) =>
    stored == ScanQueueStrings.errorTakenByOther;

/// Сохранённая прошлой версией причина «взял или закрыл другой» — какой из
/// двух, неизвестно. Не окончательная: повтор доступен, и ответ сервера
/// заменит её точной ([ScanQueueStrings.errorTakenOrClosedLegacy]).
bool isTakenOrClosedLegacyReason(String? stored) =>
    stored == ScanQueueStrings.errorTakenOrClosedLegacy;

/// Сохранённая причина — «нет прав»: запись повторяют, когда доступ меняется
/// (`DataProvider.retryNoRightsRejections`).
bool isNoRightsReason(String? stored) =>
    stored == ScanQueueStrings.errorNoRights;

/// Сохранённая причина — «сервер не нашёл оборудование» (404 на прямом
/// осмотре). На сервере до `06b145f` это чаще был доступ: оборудование в
/// чужом подразделении, а флаг компании «Осмотр без QR» выключен. Включение
/// флага, смена роли и выкладка `06b145f` (новая версия каталога доступа)
/// меняют версию доступа — тогда запись повторяется сама, как и «нет прав»
/// (`DataProvider.retryNoRightsRejections`).
///
/// Через [scanStoredReason]: записи прошлых версий хранят английский текст
/// сервера.
bool isEquipmentNotFoundReason(String? stored) =>
    stored != null &&
    scanStoredReason(stored) == ScanQueueStrings.errorEquipmentNotFound;

/// Машинные коды 422-отказов задачи «Проблема» (бэкенд `04a8858`).
const String invalidDirectionCode = 'invalid_direction';
const String invalidProblemReportCode = 'invalid_problem_report';
const String taskPhotoLimitExceededCode = 'task_photo_limit_exceeded';

/// Отказ по выбранному направлению задачи «Проблема» (`422 invalid_direction`,
/// бэкенд `04a8858`). Первично сверяется по [errorCode], текстовый fallback
/// страхует записи без сохранённого кода.
bool isInvalidDirectionConflict({
  String? errorCode,
  String? storedError,
}) {
  if (errorCode == invalidDirectionCode) return true;
  final text = (storedError ?? '').trim();
  if (text.isEmpty) return false;
  return text == ProblemDirectionStrings.invalidDirectionError ||
      text.contains('Направление не найдено или неактивно');
}

/// Отказ по неисправности при создании задачи «Проблема»
/// (`422 invalid_problem_report`, бэкенд `04a8858`). Первично сверяется по
/// [errorCode], текстовый fallback страхует записи без сохранённого кода.
bool isInvalidProblemReportConflict({
  String? errorCode,
  String? storedError,
}) {
  if (errorCode == invalidProblemReportCode) return true;
  final text = (storedError ?? '').trim();
  if (text.isEmpty) return false;
  return text == ProblemDirectionStrings.invalidProblemReportError ||
      text.contains('Выберите активную неисправность этого оборудования');
}

/// Причина отказа по компоненту по машинному коду; `null` — код не про
/// компонент.
String? componentRefusalReason(String? code) => switch (code) {
      inactiveComponentCode => InspectionComponentStrings.inactive,
      invalidComponentCode => InspectionComponentStrings.invalid,
      componentOutsideTaskTargetCode =>
        InspectionComponentStrings.outsideTaskTarget,
      _ => null,
    };

/// Сохранённая причина — отказ по компоненту.
bool isComponentRefusalReason(String? stored) =>
    stored == InspectionComponentStrings.inactive ||
    stored == InspectionComponentStrings.invalid ||
    stored == InspectionComponentStrings.outsideTaskTarget;

/// Отказ, который сам рассосётся: связи нет или сервер временно недоступен.
///
/// Всё остальное — отказ по существу: осмотр так и будет отклоняться, пока
/// обходчик что-то не изменит, и долбить сервер каждые пять секунд нельзя.
///
/// 5xx считаем временным: это сбой сервера, а не наших данных.
bool isRetryableScanError(Object error) {
  if (isOfflineError(error)) return true;
  // Нет токена — осмотр не виноват. Цикл отправки не запускается без
  // авторизации, но выход мог случиться ровно между проверкой и запросом.
  // Помечать такой осмотр отклонённым нельзя: он уйдёт после входа сам.
  if (error is AuthExpiredException ||
      error.toString().contains(_notAuthenticated)) {
    return true;
  }
  // Нехватка ЗИП сама не рассосётся: пока склад не пополнят, ответ будет тот
  // же. Решение принимает обходчик на экране разрешения конфликта.
  if (error is InsufficientStockException) return false;
  // Конфликт результата закрытия (409 `inspection_result_conflict`) и
  // устаревшая версия (412) требуют сверки человеком — автоповторы запрещены.
  if (error is ServerFailureException &&
      (error.isInspectionResultConflict || error.isStaleRevision)) {
    return false;
  }
  // 409 по ключу события, который сервер ещё обрабатывает: параллельный
  // запрос с тем же ключом пока не завершился. Это не отказ — сервер прямо
  // просит повторить; пометить осмотр отклонённым значило бы бросить его.
  if (error.toString().contains(_keyInProgress)) return true;
  // Тот же отказ в новом формате (бэкенд `81f644c`, наработка):
  // `idempotency_key_in_progress` — [ServerFailureException.isTransient].
  if (error is ServerFailureException && error.isTransient) return true;
  final status = scanErrorStatusCode(error);
  return status != null && (status >= 500 || status == 408 || status == 429);
}

/// Текст, которым методы `API` отвечают на пустой токен.
const String _notAuthenticated = 'Not authenticated';

/// 409 сервера: запрос с этим `Idempotency-Key` ещё выполняется
/// (`backend/services/inspection_operations.py`).
const String _keyInProgress = 'Idempotency-Key is being processed';

/// 410 сервера: событие по этому ключу было принято, но осмотр с тех пор
/// удалили. Повторно сервер его не создаёт.
const String _keyResultDeleted =
    'The inspection for this Idempotency-Key no longer exists';

/// 400 сервера на повтор создания по ключу события
/// (`backend/mappers/fault_inspection.py`): осмотр по оборудованию чужого
/// подразделения создан, но повтор грузит его без допуска к чужому
/// оборудованию, и собрать ответ сервер не может. Тот же текст бывает, если
/// ответ не собрался сразу после создания (там он уходит как 500, и
/// следующий повтор приходит сюда). В обоих случаях осмотр уже на сервере.
///
/// Нужно только серверу до `06b145f`: там повтор отвечает 200 прежним
/// осмотром (п. 8.2 `docs/backend-equipment-scope.md`). Оставлено для
/// совместимости — новому серверу проверка не мешает.
const String _replayEquipmentHidden =
    'is not linked to any equipment or periodic task';

/// Прежняя формулировка [ScanQueueStrings.errorEquipmentNotFound] (до
/// бэкенда `06b145f`). Причина отказа хранится в очереди текстом, поэтому
/// при смене формулировки старая обязана остаться узнаваемой — её переводит
/// словарь ниже. Меняя текст снова, добавьте сюда и нынешний.
const String _legacyEquipmentNotFound =
    'Сервер не нашёл это оборудование: его удалили или оно в другом '
    'подразделении, куда у вас нет доступа. Обратитесь к администратору.';

/// Точный текст сервера для «осмотр уже закрыт»
/// (`backend/crud/fault_inspection.update_inspection_by_uuid`).
const String _inspectionAlreadyClosed = 'Закрытый осмотр нельзя изменить';

/// Отказ, который на самом деле означает успех.
///
/// Осмотр закрывается одним `PATCH`. Если ответ на него потерялся по дороге
/// (обрыв ровно между commit'ом и приёмом ответа), повтор придёт на уже
/// закрытый осмотр, и сервер откажет. Данные при этом на месте — считать это
/// отказом нельзя: обходчик увидел бы ошибку по успешно закрытой задаче.
///
/// Тот же приём, что у удаления снимка ремонта: «на сервере этого уже нет» —
/// цель достигнута.
///
/// Сюда же 410 по ключу события: осмотр сервер когда-то принял, а потом его
/// удалил администратор. Отправлять его заново некуда и незачем — событие
/// доставлено, его судьбой распорядились на сервере.
///
/// И повтор создания осмотра по чужому оборудованию
/// ([_replayEquipmentHidden]): сервер узнал ключ — осмотр создан, отказ
/// только в том, что ответ не собрался.
/// 410 по ключу события: осмотр когда-то приняли, но затем удалили на сервере.
/// Повтор нужно прекратить ([isScanAlreadyDelivered]), но обещать пользователю,
/// что фото и комментарий сейчас доступны на сервере, нельзя.
bool isScanDeletedOnServer(Object error) =>
    error.toString().contains(_keyResultDeleted);

bool isScanAlreadyDelivered(Object error) {
  // 409 `inspection_result_conflict` — сервер НЕ подтвердил совпадение
  // закрытого результата (бэкенд `188aa07`), даже если в тексте упоминается
  // закрытый осмотр. Проверять строго по коду до текстовых эвристик.
  if (error is ServerFailureException && error.isInspectionResultConflict) {
    return false;
  }
  final text = error.toString();
  return text.contains(_inspectionAlreadyClosed) ||
      text.contains(_keyResultDeleted) ||
      text.contains(_replayEquipmentHidden);
}

/// Код ответа, если он был приклеен к тексту ошибки методом `sendScan`.
/// `null` — до сервера не дошли вовсе.
int? scanErrorStatusCode(Object error) {
  // Остальные методы `API` несут код в самом исключении — метка в тексте нужна
  // только `sendScan`, который собирает сообщение сам.
  if (error is ServerFailureException) return error.statusCode;
  final match = RegExp(r'\[HTTP (\d{3})\]').firstMatch(error.toString());
  if (match == null) return null;
  return int.tryParse(match.group(1)!);
}

/// `Exception('текст')` печатается как `Exception: текст`.
String _stripExceptionPrefix(String text) {
  const prefix = 'Exception: ';
  var result = text;
  while (result.startsWith(prefix)) {
    result = result.substring(prefix.length);
  }
  // Метку кода ответа в сообщении для обходчика не показываем — она нужна
  // только для того, чтобы отличить 5xx от 4xx.
  return result.replaceAll(RegExp(r'\s*\[HTTP \d{3}\]'), '');
}

bool _looksRussian(String text) => RegExp('[а-яА-ЯёЁ]').hasMatch(text);

final RegExp _emptyFilePattern = RegExp(r'^File .+ is empty$');

String? _translateKnownScanError(String raw) {
  for (final entry in _translations.entries) {
    if (raw == entry.key || raw.contains(entry.key)) {
      return entry.value;
    }
  }
  if (_emptyFilePattern.hasMatch(raw)) {
    return ScanQueueStrings.errorPhotoEmpty;
  }
  return null;
}

/// Ключи — точные строки из `backend/api/v1/company/fault_inspection.py` и
/// `backend/crud/fault_inspection.py`.
const Map<String, String> _translations = {
  // `InsufficientStockError.detail` из `backend/exceptions/common.py`. Ловится
  // и типом выше — здесь на случай осмотров, отклонённых прежней версией
  // приложения: у них английский текст уже лежит в базе.
  'Insufficient spare parts in warehouses':
      ScanQueueStrings.errorInsufficientStock,
  'Company was not found': 'Компания не найдена',
  'Company is deactivated. Please renew your subscription.':
      'Доступ компании приостановлен. Обратитесь к администратору.',
  'Inspection was not found': 'Задача не найдена — возможно, её удалили',
  'Inspection does not belong to user\'s company':
      'Задача относится к другой компании',
  'Fault not found': 'Типовая неисправность не найдена',
  // Прямой осмотр по оборудованию, которого сервер не видит: удалено, а на
  // сервере до `06b145f` — ещё и чужое подразделение без флага «Осмотр без
  // QR» (`backend/crud/fault_inspection.py`).
  'Equipment not found': ScanQueueStrings.errorEquipmentNotFound,
  // Та же причина прежними словами — так её сохранила в очереди версия
  // `8e742ed`. Без этой строки [isEquipmentNotFoundReason] её не узнавал бы, и
  // осмотр после смены доступа оставался бы отклонённым до ручного повтора.
  _legacyEquipmentNotFound: ScanQueueStrings.errorEquipmentNotFound,
  'Fault belongs to another equipment':
      'Неисправность относится к другому оборудованию',
  'Failed to update inspection': 'Не удалось сохранить осмотр',
  _notAuthenticated: 'Требуется войти в приложение заново',
  // Форма multipart разбирается до схемы: сюда попадает битый JSON расхода.
  'actual_consumptions must be a JSON array':
      'Не удалось передать расход ЗИП. Сообщите администратору.',
  // Наработка: и отдельным запросом, и в составе осмотра
  // (`backend/crud/equipment_usage_parameter.py`,
  // `backend/services/inspection_operations.py`). В составе осмотра отказ
  // откатывает и сам осмотр — текст об этом и говорит.
  'Cannot decrease current_value':
      'Наработка меньше текущей, а уменьшать её запрещено. Удалите запись и '
          'внесите верное показание при следующем сканировании.',
  'was not found for inspection equipment':
      'Параметр наработки не найден у этого оборудования — возможно, его '
          'удалили.',
  'usage_updates requires equipment':
      'Не удалось передать наработку: не указано оборудование.',
  'usage_updates must be a JSON array':
      'Не удалось передать наработку. Сообщите администратору.',
  'no more than 2 decimal places':
      'Наработка указана точнее сотых — сервер её не принял.',
  'A closed inspection cannot accept new usage_updates':
      'Задача уже закрыта — добавить к ней наработку нельзя. Внесите '
          'показание при следующем сканировании.',
  // Доработка возвращённого результата (`update_fault_inspection_endpoint`):
  // пока осмотр ждал связи, проверяющий вернул задачу ещё раз — сданное
  // отвечает на прежний возврат. Машинного кода у отказа нет, узнаём по
  // имени поля в тексте.
  'review_revision': ScanQueueStrings.errorReworkOutdated,
  // Ключ события.
  'Idempotency-Key was already used with a different request':
      _legacyKeyConflict,
  'File exceeds 10 MB': ScanQueueStrings.errorPhotoTooLarge,
  'too large. Maximum size is': ScanQueueStrings.errorPhotoTooLarge,
  'must be an image': ScanQueueStrings.errorPhotoInvalidFormat,
  'One or more spare parts were not found':
      'Часть позиций ЗИП не найдена. Обновите справочник и повторите.',
};

const List<String> _photoRefusalMarkers = [
  'Снимок пустой',
  'Снимок повреждён',
  'повреждён и не может быть отправлен',
  'не является изображением',
  'Файл не является изображением',
];

const List<String> _missingSparePartMarkers = [
  'Один или несколько ЗИП не найдены',
  'Часть позиций ЗИП не найдена',
  'One or more spare parts were not found',
];

const List<String> _usageRefusalMarkers = [
  'Cannot decrease current_value',
  'Наработка меньше текущей',
  'was not found for inspection equipment',
  'Параметр наработки не найден у этого оборудования',
  'usage_updates requires equipment',
  'Не удалось передать наработку',
  'usage_updates must be a JSON array',
  'no more than 2 decimal places',
  'Наработка указана точнее сотых',
  'A closed inspection cannot accept new usage_updates',
  'Задача уже закрыта — добавить к ней наработку нельзя',
];

/// Отказ связан именно с полем наработки (`usage_updates`) внутри осмотра:
/// сам осмотр (фото, комментарий, закрытие задачи, расход ЗИП) можно отправить
/// без наработки.
bool isUsageRefusalReason(String? stored) {
  final text = (stored ?? '').trim();
  if (text.isEmpty) return false;
  final translated = scanStoredReason(text);
  return _usageRefusalMarkers.any(
    (marker) => text.contains(marker) || translated.contains(marker),
  );
}

const List<String> _finalUsageRefusalMarkers = [
  'Cannot decrease current_value',
  'Наработка меньше текущей',
  'was not found for inspection equipment',
  'Параметр наработки не найден у этого оборудования',
  'no more than 2 decimal places',
  'Наработка указана точнее сотых',
  'A closed inspection cannot accept new usage_updates',
  'Задача уже закрыта — добавить к ней наработку нельзя',
];

/// Окончательный отказ отдельной записи наработки — повтор того же числа не
/// поможет (меньше текущего при запрете уменьшения, >2 знаков после запятой,
/// закрытая задача).
bool isFinalUsageRefusalReason(String? stored) {
  final text = (stored ?? '').trim();
  if (text.isEmpty) return false;
  final translated = scanStoredReason(text);
  return _finalUsageRefusalMarkers.any(
    (marker) => text.contains(marker) || translated.contains(marker),
  );
}

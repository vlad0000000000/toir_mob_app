import '../exceptions/app_exceptions.dart';
import '../model/pending_repair.dart';
import '../model/repair.dart';
import '../model/repair_conflict.dart';
import '../utils/offline_error.dart';

/// Человекочитаемое сообщение об ошибке для экранов ремонтов и карточки ЗИП.
///
/// Бэкенд отвечает вперемешку: часть отказов уже по-русски («Обходчик может
/// редактировать только открытый ремонт»), часть — служебными английскими
/// строками из CRUD-слоя («Equipment is already in repair»). Показывать
/// обходчику английский текст нельзя, поэтому переводим известные и
/// оставляем как есть те, что и так на русском.
String repairErrorMessage(Object error) {
  if (error is AuthExpiredException) {
    return 'Сессия истекла. Войдите в приложение заново.';
  }
  if (isOfflineError(error)) {
    return 'Нет связи с сервером. Проверьте интернет и повторите.';
  }
  // Отказ по модели доступа. «Нет прав» — своей строкой: по ней очередь
  // повторит отправку, когда доступ поменяется. «Уже взят» — текстом
  // сервера, он и так по-русски и точнее общей фразы.
  if (error is AccessDeniedException && error.isNoRights) {
    return repairNoRightsMessage;
  }
  // Ремонт ушёл из «Открыт» (409 `repair_not_open`): называем, куда именно —
  // по статусу из ответа, а не сырым «Исполнитель может изменять только
  // открытый ремонт».
  if (error is RepairNotOpenException) {
    return repairNotOpenMessage(error.status);
  }
  // Правка уже уходила с этим ключом, но с другим телом (бэкенд `81f644c`,
  // `idempotency_key_conflict`). Ключ правки меняется вместе с её данными,
  // так что сюда попадает только испорченная запись очереди.
  if (error is ServerFailureException && error.isIdempotencyConflict) {
    return repairKeyConflictMessage;
  }
  if (error is ServerFailureException &&
      error.errorCode == 'repair_photo_batch_changed') {
    return 'Состав фотографий изменился. Проверьте, какие снимки нужно добавить.';
  }
  // Отказы привязки ремонта к компоненту структуры (бэкенд `f4ed865`):
  // сервер отдаёт объект `{"detail": {"code": "inactive_component", ...}}`
  // без русского `message`.
  if (error is ServerFailureException &&
      error.errorCode == inactiveComponentCode) {
    return repairInactiveComponentMessage;
  }
  if (error is ServerFailureException &&
      error.errorCode == invalidComponentCode) {
    return repairInvalidComponentMessage;
  }
  // Страховка перевода нехватки ЗИП: сейчас бэкенд бросает её только при
  // закрытии ремонта администратором, но при будущем расширении обходчик не
  // увидит голого «Не удалось выполнить действие».
  if (error is InsufficientStockException ||
      (error is ServerFailureException &&
          error.errorCode == 'insufficient_stock')) {
    return repairInsufficientStockMessage;
  }
  final raw = _stripExceptionPrefix(error.toString()).trim();
  for (final entry in _translations.entries) {
    if (raw == entry.key || raw.contains(entry.key)) {
      return entry.value;
    }
  }
  if (_emptyFilePattern.hasMatch(raw)) {
    return 'Снимок пустой — переснимите фото.';
  }
  // Уже по-русски — отдаём как есть. Иначе не мучаем пользователя
  // английским и служебными кодами.
  return _looksRussian(raw) ? raw : 'Не удалось выполнить действие';
}

/// `Exception('текст')` печатается как `Exception: текст`.
String _stripExceptionPrefix(String text) {
  const prefix = 'Exception: ';
  var result = text;
  // Отсекаем и вложенные обёртки вида «Exception: Exception: …».
  while (result.startsWith(prefix)) {
    result = result.substring(prefix.length);
  }
  return result;
}

bool _looksRussian(String text) => RegExp('[а-яА-ЯёЁ]').hasMatch(text);

final RegExp _emptyFilePattern = RegExp(r'^File .+ is empty$');

/// Перевод «Equipment is already in repair».
///
/// Единственный отказ создания черновика, который нельзя просто повторить:
/// оборудование занято другим ремонтом, и решать это должен человек —
/// перенести данные в занявший ремонт либо удалить черновик. Все прочие
/// отказы повторять можно и нужно, поэтому карточка отличает их именно по
/// этой строке. Сравниваем с переводом, а не с английским оригиналом, —
/// в очереди хранится уже переведённое сообщение.
const String repairEquipmentBusyMessage =
    'Для этого оборудования уже есть ремонт';

/// Отказ именно про занятое оборудование.
bool isEquipmentBusyMessage(String? reason) =>
    reason != null && reason.contains(repairEquipmentBusyMessage);

/// Отказ «у роли нет права» на действие с ремонтом, его направление или
/// подразделение. Не окончательный: администратор может вернуть доступ, и
/// тогда очередь повторит отправку сама (`DataProvider.retryNoRightsRejections`)
/// — поэтому и признак, и текст свои, а не серверные.
const String repairNoRightsMessage =
    'У вашей роли нет прав на это действие с ремонтом. Данные сохранены и '
    'уйдут, когда администратор вернёт доступ';

/// Правка ремонта уже уходила с тем же ключом, но с другими данными (409
/// `idempotency_key_conflict`, бэкенд `81f644c`). Окончательно.
const String repairKeyConflictMessage =
    'Эта правка уже отправлялась с другими данными. Проверьте карточку '
    'ремонта и внесите изменения заново.';

/// Черновик создания уже отправлялся с другим телом (`Idempotency-Key` занят).
const String repairDraftKeyConflictMessage =
    'Этот черновик уже отправлялся с другими данными — ремонт, вероятно, '
    'уже создан. Проверьте список ремонтов и удалите черновик.';

/// Ремонт, созданный по этому `Idempotency-Key`, уже удалён на сервере.
const String repairCreatedByKeyDeletedMessage =
    'Ремонт по этому черновику уже создан и удалён на сервере. Удалите '
    'черновик или создайте ремонт заново.';

/// Перевод `InsufficientStockError.detail` / `insufficient_stock` для ремонтов.
const String repairInsufficientStockMessage =
    'Недостаточно ЗИП на складе для списания';

/// Окончательный отказ сервера по ключу идемпотентности или удалённому
/// ремонту по ключу — повтор того же запроса никогда не пройдёт.
bool isPermanentRepairError(Object error) {
  if (error is ServerFailureException && error.isIdempotencyConflict) {
    return true;
  }
  final raw = _stripExceptionPrefix(error.toString()).trim();
  return raw.contains(
        'Idempotency-Key was already used with a different request',
      ) ||
      raw.contains(
        'Repair created with this Idempotency-Key was deleted',
      );
}

/// Сохранённый текст причины относится к окончательному отказу
/// ([RepairConflictKind.permanent]). Нужен и для записей, отклонённых до
/// появления `permanent`.
bool isPermanentRepairReason(String? reason) =>
    reason == repairKeyConflictMessage ||
    reason == repairDraftKeyConflictMessage ||
    reason == repairCreatedByKeyDeletedMessage;

/// Выбранный компонент структуры оборудования деактивирован (409
/// `inactive_component`, бэкенд `f4ed865`).
const String repairInactiveComponentMessage =
    'Выбранный компонент деактивирован. Выберите другой компонент или всё '
    'оборудование.';

/// Выбранный компонент не найден у этого оборудования (422
/// `invalid_component`, бэкенд `f4ed865`).
const String repairInvalidComponentMessage =
    'Выбранный компонент не найден у этого оборудования. Выберите другой '
    'компонент или всё оборудование.';

/// Причина отказа черновика в офлайн-очереди, когда выбранный компонент
/// деактивировали или удалили. В черновике сменить компонент нельзя, поэтому
/// честно предлагаем пересоздать на всё оборудование или удалить черновик.
const String repairDraftComponentUnavailableMessage =
    'Компонент больше недоступен. Создайте ремонт на всё оборудование или '
    'удалите черновик.';

/// Причина отказа черновика в офлайн-очереди, когда выбранная норма расхода
/// удалена или больше не относится к этому оборудованию (`400` из
/// `backend/crud/repair.py`). В черновике сменить норму нельзя — предлагаем
/// пересоздать ремонт без нормы расхода или удалить черновик.
const String repairDraftNormUnavailableMessage =
    'Норма расхода больше недоступна для этого оборудования. Создайте ремонт '
    'без нормы расхода или удалите черновик.';

/// Отказ сервера по недоступному компоненту (409 `inactive_component` или
/// 422 `invalid_component`).
bool isComponentUnavailableError(Object error) =>
    error is ServerFailureException &&
    (error.errorCode == inactiveComponentCode ||
        error.errorCode == invalidComponentCode);

/// Отказ сервера по недоступной норме расхода (`400 "Норма расхода не найдена
/// для выбранного оборудования"`).
bool isNormUnavailableError(Object error) {
  final raw = _stripExceptionPrefix(error.toString()).trim();
  return raw.contains('Норма расхода не найдена для выбранного оборудования') ||
      raw.contains('Consumption norm not found');
}

/// Определяет вид и текст отказа черновика создания ремонта для очереди.
///
/// При [hasServerRepair] (`serverUuid != null`) ремонт уже создан на сервере:
/// вид `componentUnavailable`/`normUnavailable` не выставляется, чтобы
/// карточка не предлагала пересоздать второй ремонт.
({RepairConflictKind kind, String reason}) classifyDraftRejection(
  Object error, {
  bool hasServerRepair = false,
}) {
  if (!hasServerRepair && isComponentUnavailableError(error)) {
    return (
      kind: RepairConflictKind.componentUnavailable,
      reason: repairDraftComponentUnavailableMessage,
    );
  }
  if (!hasServerRepair && isNormUnavailableError(error)) {
    return (
      kind: RepairConflictKind.normUnavailable,
      reason: repairDraftNormUnavailableMessage,
    );
  }
  if (isPermanentRepairError(error)) {
    return (
      kind: RepairConflictKind.permanent,
      reason: repairErrorMessage(error),
    );
  }
  return (
    kind: RepairConflictKind.other,
    reason: repairErrorMessage(error),
  );
}

/// Итоговый вид конфликта отклонённого черновика для экрана карточки ремонта.
///
/// Приоритет у сохранённого [PendingRepair.conflictKind] (например,
/// `component_unavailable`): решение выносится в чистую функцию, чтобы его
/// можно было тестировать отдельно от виджетов.
RepairConflictKind resolveDraftConflictKind(
  PendingRepair draft, {
  Repair? blockingRepair,
  String? currentUserUuid,
}) {
  final hasServerRepair = (draft.serverUuid ?? '').isNotEmpty;
  final stored = RepairConflictKind.fromCode(draft.conflictKind);
  if (stored != RepairConflictKind.other) {
    if (hasServerRepair &&
        (stored == RepairConflictKind.componentUnavailable ||
            stored == RepairConflictKind.normUnavailable)) {
      return RepairConflictKind.other;
    }
    return stored;
  }
  if (!hasServerRepair &&
      draft.lastError == repairDraftComponentUnavailableMessage) {
    return RepairConflictKind.componentUnavailable;
  }
  if (!hasServerRepair &&
      (draft.lastError == repairDraftNormUnavailableMessage ||
          isNormUnavailableError(draft.lastError ?? ''))) {
    return RepairConflictKind.normUnavailable;
  }
  if (isPermanentRepairReason(draft.lastError)) {
    return RepairConflictKind.permanent;
  }
  if (!isEquipmentBusyMessage(draft.lastError)) {
    return RepairConflictKind.other;
  }
  if (blockingRepair == null) return RepairConflictKind.equipmentBusyOther;
  final owner = blockingRepair.responsibleUserUuid;
  final mine = currentUserUuid != null &&
      owner != null &&
      owner.isNotEmpty &&
      owner == currentUserUuid;
  return mine
      ? RepairConflictKind.equipmentBusyMine
      : RepairConflictKind.equipmentBusyOther;
}

bool isRepairNoRightsMessage(String? reason) => reason == repairNoRightsMessage;

/// Причина отказа 409 `repair_not_open` — по статусу ремонта на сервере.
/// Доступ на месте, поменялся сам ремонт: правку не отправить, пока он не
/// откроется снова, — а запланированный откроется сам.
String repairNotOpenMessage(String? status) {
  switch (status) {
    case 'scheduled':
      return 'Ремонт перенесён и ещё не начался. Изменения уйдут, когда он '
          'начнётся';
    case 'under_review':
      return 'Ремонт уже на рассмотрении — сейчас его нельзя изменить. '
          'Если ремонт вернут на доработку, повторите отправку; иначе '
          'скопируйте данные и передайте администратору';
    case 'closed':
      return 'Ремонт уже закрыт — изменить его нельзя. Данные можно '
          'скопировать и передать администратору';
  }
  return 'Ремонт уже не открыт — изменить его нельзя';
}

/// Перевод «No access to this repair» — ремонт есть, но обходчику больше не
/// виден: передан другому или ушёл из его направления/подразделения. Текст
/// сервер держит стабильным ради этого признака (`NO_ACCESS_TO_REPAIR` в
/// `backend/security/policies/repairs.py`).
const String repairNoAccessMessage = 'Нет доступа к этому ремонту';

/// Ремонт обходчику больше не виден: нет доступа к нему, нет права на
/// ремонты или его не найти (404 отдаётся и на объект вне области — его
/// существование сервер не раскрывает).
bool isRepairOutOfScope(Object error) {
  if (error is AccessDeniedException) return error.isNoRights;
  if (error is ServerFailureException && error.statusCode == 404) return true;
  return repairErrorMessage(error) == repairNoAccessMessage;
}

/// Точный текст сервера для «ключ идемпотентности ещё обрабатывается»
/// (`backend/crud/repair.create_repair_idempotently`).
const String _idempotencyInFlight =
    'Idempotency key is being processed; retry the request';

/// То же самое, но для загрузки снимка
/// (`backend/crud/repair.reserve_repair_photo_upload_idempotency_key`).
const String _photoIdempotencyInFlight =
    'Photo upload idempotency key is being processed; retry the request';

/// Файловое хранилище (S3) недоступно временно — сервер отвечает 503.
/// В отличие от 404 «Storage is not available», это стоит повторить.
const String _storageTemporarilyUnavailable =
    'Storage is temporarily unavailable';

/// Отказ временный — черновик надо оставить в очереди и повторить, а не
/// показывать обходчику ошибку и не считать попытку неудачной.
///
/// Случаи: связи нет вовсе; сервер или шлюз ответили сбоем (5xx, 408, 429);
/// токена нет; сервер занят обработкой того же самого ключа идемпотентности
/// (наш же предыдущий запрос ещё не закоммитился — отдельно для создания
/// ремонта и для загрузки снимка); файловое хранилище прилегло.
bool isRetryableRepairError(Object error) {
  if (isOfflineError(error)) return true;
  // Сервер ответил, но сбоем своей стороны: 502/503/504 от прокси, когда до
  // бэкенда не достучались, 408 и 429. По существу запрос не отклонён —
  // черновик обязан остаться в очереди, а не превратиться в ошибку на экране.
  if (error is ServerFailureException) return error.isTransient;
  final text = error.toString();
  // Нет токена — черновик не виноват, он уйдёт после входа. Тот же разбор,
  // что и у очереди осмотров (`isRetryableScanError`).
  if (error is AuthExpiredException || text.contains('Not authenticated')) {
    return true;
  }
  return text.contains(_idempotencyInFlight) ||
      text.contains(_photoIdempotencyInFlight) ||
      text.contains(_storageTemporarilyUnavailable);
}

/// Сервер окончательно отклонил **сам снимок** (`400` — лимит снимков,
/// формат, размер; `413`; `422`): повтор того же файла ничего не изменит.
///
/// Файл при этом не выбрасывают — он остаётся в очереди правок с причиной,
/// и обходчик решает: удалить кадр или заменить. Общая классификация для
/// фоновой очереди и прямой загрузки из карточки ремонта.
///
/// Не сюда — отказы, которые не про файл: ремонт ушёл из «Открыт»
/// ([RepairNotOpenException]), нет доступа, работа версии ограничена, 412 —
/// их разбирает вызывающий.
bool isPhotoRejectedByServer(Object error) =>
    error is ServerFailureException &&
    !error.isTransient &&
    error is! RepairNotOpenException &&
    error is! AccessDeniedException &&
    error is! WorkBlockedException &&
    error is! StaleRevisionException;

/// Ключи — точные строки из `backend/api/v1/repair.py` и
/// `backend/crud/repair.py`. При изменении текстов на сервере ломается
/// не логика, а только перевод: непереведённое уйдёт в общий фолбэк.
const Map<String, String> _translations = {
  // Офлайн-очередь: повтор пришёлся ровно на момент, когда первый запрос с тем
  // же Idempotency-Key ещё не закоммитился. Отказ временный.
  _idempotencyInFlight:
      'Ремонт уже отправляется. Повторим через несколько секунд.',
  _photoIdempotencyInFlight:
      'Фотография уже отправляется. Повторим через несколько секунд.',

  // Хранилище файлов (S3). Сервер больше не показывает исходный текст AWS —
  // отдаёт две обобщённые строки: 404 «настроено неверно / нет доступа» и
  // 503 «прилегло, можно повторить».
  'Storage is not available':
      'Хранилище файлов недоступно. Сообщите администратору.',
  _storageTemporarilyUnavailable:
      'Хранилище файлов временно недоступно. Повторим позже.',

  // Повтор загрузки снимка с тем же Idempotency-Key, но с другим содержимым.
  // Отказ окончательный: сервер уже принял по этому ключу другие файлы.
  //
  // Парного «Idempotent photo upload is incomplete» больше нет: если снимок,
  // записанный по ключу, потом удалили, сервер сам сбрасывает резервацию и
  // принимает загрузку заново, а не отвечает вечным 409.
  'Idempotency-Key was already used with a different photo upload':
      'Этот ключ отправки уже использован для другого снимка',

  // Повтор создания с тем же ключом, но другим телом (бэкенд `ec92144`
  // сверяет ключ с телом и автором). Так бывает, когда первый запрос
  // черновика ремонт **уже создал**, ответ потерялся, а тело с тех пор
  // изменилось — или ключ выдан до выкладки, когда сервер тела не хранил.
  //
  // Раньше текст начинался с [repairEquipmentBusyMessage], и очередь искала
  // «занявший» ремонт по оборудованию, чтобы предложить перенос. С
  // параллельными ремонтами (бэкенд `7be3756`) это стало опасно: ремонтов по
  // оборудованию может быть несколько, и найденный мог оказаться чужим —
  // механика вместо электрики. Какой ремонт создал этот черновик, сервер не
  // говорит, поэтому переноса не предлагаем.
  'Idempotency-Key was already used with a different request':
      repairDraftKeyConflictMessage,

  // Доступ и состояние ремонта
  'Repair not found': 'Ремонт не найден',
  'No access to this repair': repairNoAccessMessage,
  'Company was not found': 'Компания не найдена',
  'Company is deactivated. Please renew your subscription.':
      'Доступ компании приостановлен. Обратитесь к администратору.',
  'Closed repair cannot be edited': 'Ремонт закрыт — изменить его нельзя',
  'Closed repair cannot be deleted': 'Закрытый ремонт нельзя удалить',
  'Repair is already closed': 'Ремонт уже закрыт администратором',
  'Repair has already been submitted for review':
      'Ремонт уже отправлен на рассмотрение',
  'Only a repair under review can be closed':
      'Закрыть можно только ремонт на рассмотрении',
  'Only a repair under review can be returned for rework':
      'Вернуть на доработку можно только ремонт на рассмотрении',

  // Запланированные ремонты и мягкое удаление (бэкенд `7be3756`) — тексты
  // как в веб-админке.
  'Start date cannot be changed while repair is under review':
      'Дату начала нельзя изменить, пока ремонт находится на рассмотрении',
  'Scheduled status is managed by the start date':
      'Статус «Запланирован» задаётся датой начала',
  'Cannot refund repair parts without an available warehouse':
      'Не удалось вернуть ЗИП: у позиции нет склада. Укажите склад в '
          'карточке ЗИП',
  // Черновик в очереди: первая отправка ремонт создала, ответ потерялся, а
  // ремонт тем временем удалили. Повтор с тем же ключом сервер не примет
  // никогда — решать обходчику. В вебе текст про окно, здесь — про черновик.
  'Repair created with this Idempotency-Key was deleted':
      repairCreatedByKeyDeletedMessage,
  'Insufficient spare parts in warehouses': repairInsufficientStockMessage,

  // Оборудование и справочники
  'Equipment is already in repair': repairEquipmentBusyMessage,
  'Equipment not found': 'Оборудование не найдено',
  'One or more spare parts were not found':
      'Часть позиций ЗИП не найдена. Обновите справочник и повторите.',
  'Responsible user was not found in this company':
      'Ответственный не найден в компании',
  'Responsible role was not found in this company':
      'Должность не найдена в компании',
  'Repair photo not found': 'Фотография не найдена',
  // Бэкенд `8ad882f`: 400 при отправке невалидной пачки фото ремонта (в том
  // числе с Idempotency-Key) и 502, если ни один снимок не удалось сохранить.
  'No valid repair photos were provided':
      PhotoUploadRejectedException.defaultMessage,
  'No repair photos could be saved':
      'Не удалось сохранить фотографии на сервере. Повторим позже.',
  'File exceeds 10 MB':
      'Фото больше 10 МБ — уменьшите или переснимите его.',
  'too large. Maximum size is':
      'Фото больше 10 МБ — уменьшите или переснимите его.',
  'must be an image': 'Файл не является изображением — переснимите фото.',

  // Даты
  'Completion date cannot be earlier than start date':
      'Дата завершения не может быть раньше даты начала',
  'Review date cannot be earlier than start date':
      'Дата отправки на рассмотрение не может быть раньше даты начала',

  // Общие сбои сервера
  'Failed to create repair': 'Не удалось создать ремонт',
  'Failed to update repair': 'Не удалось сохранить изменения',
  'Failed to delete repair': 'Не удалось удалить ремонт',
  'Failed to upload repair photos': 'Не удалось загрузить фотографии',
  'Failed to delete repair photo': 'Не удалось удалить фотографию',
  'Failed to delete repair photo from storage':
      'Не удалось удалить фотографию из хранилища',
  'Failed to fill actual consumptions from norm':
      'Не удалось заполнить расход из нормы',

  // Клиентские
  'Not authenticated': 'Требуется войти в приложение заново',
};

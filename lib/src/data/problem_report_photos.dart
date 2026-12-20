import '../../strings.dart';
import '../exceptions/app_exceptions.dart';
import '../qr/scan_error_messages.dart';
import '../utils/offline_error.dart';

/// Снимки заявки «Другое» не загрузились — повторить позже или бросить.
///
/// Задача на сервере к этому моменту уже создана, и повтор касается только
/// снимков. Повторяем то, что лечится временем: обрыв связи, сбой сервера,
/// протухший или закрытый доступ (уйдёт после повторного входа). Отказ по
/// существу — бросаем, иначе запись гоняла бы те же кадры по кругу:
/// - 409 — задачу уже взяли в работу, сервер больше не принимает к ней фото
///   сообщения о проблеме;
/// - 403 — у роли нет ни права изменения задач, ни права создания осмотров
///   (или сервер прошлой версии, где фото требовали `tasks.edit`);
/// - 404, 410, 413, 422 — задачи или кадров уже нет, файл не принят.
///
/// Брошенные снимки не пропадают бесследно: те же кадры уходят в осмотре,
/// по которому заявка заведена, — администратор увидит их в истории
/// осмотров.
bool isRetryableProblemPhotoError(Object error) {
  if (error is AuthExpiredException) return true;
  if (error is ServerFailureException) return error.isTransient;
  // Нет токена — обходчик вышел, пока шла заявка. Заявка не виновата: снимки
  // уйдут после входа. Тот же разбор, что у ремонтов (`isRetryableRepairError`).
  if (error.toString().contains('Not authenticated')) return true;
  return isOfflineError(error);
}

/// Создание заявки отклонено так, что повтор ответит тем же — ждать нечего:
/// - 410 — сервер узнал ключ повтора, но созданную по нему задачу уже
///   удалили: заявка была доставлена;
/// - 409 — такая задача уже есть (`PeriodicTaskDuplicateError`) или ключ
///   уже использован с другим телом запроса. Тело у записи от повтора к
///   повтору не меняется, так что второе — запись прошлой версии с ключом,
///   выданным до выкладки сервера.
///
/// 404 сюда не входит — см. [isProblemReportRejected]. Прочие отказы
/// по-прежнему повторяются фоном: бросать запись по отказу, который может
/// пройти, нельзя.
/// Создание отклонено по компоненту (бэкенд `c5d685d`): `409
/// inactive_component`, `422 invalid_component`. Не «урегулировано» (409
/// там — повтор по ключу) и не выбрасывается: ждёт решения обходчика.
bool isProblemReportComponentRefusal(Object error) =>
    error is ServerFailureException && isComponentRefusalCode(error.errorCode);

bool isProblemReportSettled(Object error) =>
    error is ServerFailureException &&
    !error.isTransient &&
    (error.statusCode == 410 || error.statusCode == 409);

/// Создание заявки отклонено по существу: фоновый повтор каждые 120 секунд
/// ответил бы тем же, но бросать запись нельзя — задачи «Проблема» тогда не
/// будет вовсе. Это любой отказ 4xx, кроме временных (408, 429) и уже
/// разобранных в [isProblemReportSettled] (409, 410); 401 сюда не попадает —
/// это [AuthExpiredException], заявка уйдёт после входа. Чаще всего:
/// - 404 — оборудования сервер не видит: удалено, а на сервере до `06b145f`
///   — ещё и чужое подразделение (там к чужому пускали только сам осмотр, не
///   отдельную заявку — п. 8.1 `docs/backend-equipment-scope.md`). Заявки,
///   отклонённые так до выкладки, уйдут сами: выкладка меняет версию доступа,
///   и `retryNoRightsRejections` снимает пометку;
/// - 403 — у роли нет права на заявку;
/// - 400, 422 — сервер не принял данные.
///
/// Раньше отклонённой становилась только заявка с 404, а 403 и 422 тихо
/// повторялись вечно — и «Синхронизировать данные» обещал, что они «уйдут
/// сами». Теперь запись остаётся в очереди с причиной
/// ([PeriodicTaskRequest.rejectedReason], [problemReportRejectionReason]),
/// фон её не трогает, а «Синхронизировать данные», смена доступа и лист на
/// главной пробуют снова.
bool isProblemReportRejected(Object error) {
  if (error is FormatException) return true;
  if (error is! ServerFailureException) return false;
  final status = error.statusCode;
  if (status < 400 || status >= 500) return false;
  return !const {408, 409, 410, 429}.contains(status);
}

/// Прежние формулировки причин отказа заявок, сохранённые в боксе прошлыми
/// версиями — нормализуются в актуальные, чтобы в листе и окне синхронизации
/// не было устаревших формулировок и дублей одной причины.
const Map<String, String> _legacyRejectedReasons = {
  'Сервер не нашёл оборудование — возможно, оно в другом подразделении. '
      'Осмотр отправлен, но задача по проблеме не создана. Повторите '
      '«Синхронизировать данные» позже или сообщите администратору.':
      ProblemReportStrings.rejectedNotFound,
  'Сервер не нашёл оборудование — возможно, его удалили или у вас нет к '
      'нему доступа. Осмотр отправлен, но задача по проблеме не создана. '
      'Повторите «Синхронизировать данные» позже или сообщите администратору.':
      ProblemReportStrings.rejectedNotFound,
  'У вашей роли нет права создавать задачу по проблеме. Осмотр отправлен, '
      'но задача не создана. Обратитесь к руководителю — после смены доступа '
      'заявка уйдёт сама.':
      ProblemReportStrings.rejectedNoRights,
  'Сервер не принял заявку. Осмотр отправлен, но задача по проблеме не '
      'создана. Повторите позже или сообщите администратору.':
      ProblemReportStrings.rejectedOther,
};

/// Причина отказа, уже лежащая в заявке, — для показа.
///
/// Причина хранится в записи текстом ([PeriodicTaskRequest.rejectedReason]).
/// Заявки, отклонённые прошлой версией, несут прежние слова: без перевода лист
/// на главной показывал бы устаревший текст, а окно синхронизации — одну
/// причину двумя пунктами (причины в нём склеиваются по тексту). На повтор
/// текст не влияет: заявки повторяются все.
String problemReportStoredReason(String? stored) {
  final text = (stored ?? '').trim();
  if (text.isEmpty) return ProblemReportStrings.rejectedOther;
  return _legacyRejectedReasons[text] ?? text;
}

/// Причина отказа заявки — для листа на главной и окна синхронизации.
/// Осмотр «Другое» во всех случаях уже на сервере: текст говорит, что не
/// создана только задача для администратора.
String problemReportRejectionReason(Object error) {
  // Отказ по компоненту (бэкенд `c5d685d`) — своей причиной: по ней лист
  // предлагает создать заявку на всё оборудование.
  if (error is ServerFailureException) {
    final reason = componentRefusalReason(error.errorCode);
    if (reason != null) return reason;
  }
  final status = error is ServerFailureException ? error.statusCode : null;
  if (status == 404) return ProblemReportStrings.rejectedNotFound;
  if (status == 403) return ProblemReportStrings.rejectedNoRights;
  if (error is ServerFailureException) {
    final detail = error.message.trim();
    if (detail.isNotEmpty && _looksRussian(detail)) {
      return detail;
    }
  }
  return ProblemReportStrings.rejectedOther;
}

/// Причина отказа загрузки фотографий уже созданной заявки (`serverUuid != null`).
///
/// Фотографии не выбрасываются молча: запись остаётся в «Ошибках отправки» с
/// миниатюрами и понятным объяснением, что сама задача создана, не прикрепились
/// только снимки.
String problemReportPhotoRejectionReason(Object error) {
  if (error is AccessDeniedException && error.isNoRights) {
    return ProblemReportStrings.photoRejectedNoRights;
  }
  final status = error is ServerFailureException ? error.statusCode : null;
  if (status == 403) return ProblemReportStrings.photoRejectedNoRights;
  if (status == 409) return ProblemReportStrings.photoRejectedTaken;
  if (status == 404 || status == 410) {
    return ProblemReportStrings.photoRejectedNotFound;
  }
  final raw = error is ServerFailureException
      ? error.message.trim()
      : error.toString().trim();
  if (status == 413 ||
      raw.contains('File exceeds 10 MB') ||
      raw.contains('too large. Maximum size is') ||
      raw.contains('Фото больше 10 МБ')) {
    return ProblemReportStrings.photoRejectedTooLarge;
  }
  if (raw.contains('must be an image') ||
      RegExp(r'^File .+ is empty$').hasMatch(raw) ||
      raw.contains('повреждён') ||
      raw.contains('не является изображением') ||
      raw.contains('Снимок пустой')) {
    return ProblemReportStrings.photoRejectedInvalidFile;
  }
  if (error is ServerFailureException &&
      raw.isNotEmpty &&
      _looksRussian(raw)) {
    return 'Заявка создана, но фото не прикрепились: $raw';
  }
  return ProblemReportStrings.photoRejectedOther;
}

/// Окончательный отказ загрузки фото к уже созданной заявке: повтор тех же
/// файлов бессмыслен (задачу взяли в работу/удалили, файл > 10 МБ или битый).
/// Отказ по правам (403) и эскалированный 500 сюда не входят — их можно
/// повторить.
bool isFinalProblemPhotoRejectionReason(String? stored) {
  final text = (stored ?? '').trim();
  return text == ProblemReportStrings.photoRejectedTaken ||
      text == ProblemReportStrings.photoRejectedNotFound ||
      text == ProblemReportStrings.photoRejectedTooLarge ||
      text == ProblemReportStrings.photoRejectedInvalidFile;
}

bool _looksRussian(String text) => RegExp('[а-яА-ЯёЁ]').hasMatch(text);

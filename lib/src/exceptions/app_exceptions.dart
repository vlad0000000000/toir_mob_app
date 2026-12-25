import 'dart:convert';

/// Исключение, возникающее когда только обходчик (walker) может авторизироваться
/// Сервер отказал в списании: на складе не хватает ЗИП.
///
/// Отдельный тип, а не разбор текста: с коммита `c6a430a` бэкенд отвечает
/// 409 с машиночитаемым телом — `detail_code: "insufficient_stock"` и списком
/// `shortages` вида `{spare_part_uuid, required, available}`. Числа в `detail`
/// больше не приходят, поэтому экран разрешения конфликта берёт их отсюда.
class InsufficientStockException implements Exception {
  /// Человекочитаемая причина от сервера («Недостаточно ЗИП на складе»).
  final String detail;

  /// Позиции, которых не хватило, — как их видит сервер. Пустой список
  /// возможен: тело могло прийти без `shortages`.
  final List<InsufficientStockItem> shortages;

  InsufficientStockException(this.detail, this.shortages);

  @override
  String toString() => detail;
}

/// Одна строка нехватки: сколько нужно и сколько есть по данным сервера.
class InsufficientStockItem {
  final String sparePartUuid;

  /// Название позиции, как его прислал сервер вместе с отказом.
  ///
  /// Сервер кладёт его в `shortages` (`crud/fault_inspection.py:513`), но
  /// разбор его раньше терял, и экран конфликта искал подпись в четырёх
  /// запасных источниках — вплоть до голого uuid. При этом самое авторитетное
  /// название приезжало прямо в отказе: оно взято из той же записи склада, по
  /// которой сервер и посчитал нехватку.
  ///
  /// Пустая строка — сервер прислал `null` (позицию удалили между проверкой и
  /// формированием ответа) либо это отказ старого формата.
  final String sparePartName;

  final double required;
  final double available;

  const InsufficientStockItem({
    required this.sparePartUuid,
    this.sparePartName = '',
    required this.required,
    required this.available,
  });

  factory InsufficientStockItem.fromJson(Map<String, dynamic> json) {
    double parse(dynamic value) {
      if (value is num) return value.toDouble();
      if (value is String) return double.tryParse(value) ?? 0;
      return 0;
    }

    return InsufficientStockItem(
      sparePartUuid: json['spare_part_uuid'] as String? ?? '',
      sparePartName: json['spare_part_name'] as String? ?? '',
      required: parse(json['required']),
      available: parse(json['available']),
    );
  }

  /// Формат намеренно совпадает с серверным: отказ сохраняется в осмотре
  /// (`Scan.lastShortages`) и разбирается тем же `fromJson`. Название сюда
  /// обязано попасть — иначе оно терялось бы при первой же записи в Hive, и
  /// правка не пережила бы перезапуск приложения.
  Map<String, dynamic> toJson() => {
        'spare_part_uuid': sparePartUuid,
        if (sparePartName.isNotEmpty) 'spare_part_name': sparePartName,
        'required': required,
        'available': available,
      };
}

class WalkerOnlyException implements Exception {
  final String message;
  WalkerOnlyException([this.message = 'Only walkers can login']);

  @override
  String toString() => message;
}

/// Исключение, возникающее при отсутствии соединения с сервером
class NoConnectionException implements Exception {
  final String message;
  NoConnectionException([this.message = 'No connection to server']);

  @override
  String toString() => message;
}

/// Токен доступа истёк или отозван — сервер ответил 401.
///
/// Отдельный тип, а не просто текст ошибки: офлайн-очередь работает в фоне,
/// вне экранов, и по этому исключению она обязана вести себя иначе, чем при
/// обычном отказе — не помечать черновик отклонённым (данные не виноваты) и
/// поднять пометку в интерфейс, чтобы обходчик вошёл заново.
class AuthExpiredException implements Exception {
  final String message;
  AuthExpiredException([this.message = 'Authentication expired']);

  @override
  String toString() => message;
}

/// Работать в приложении нельзя совсем: сервер закрыл доступ на уровне
/// компании или роли. Обходчика не пускают или выводят на экран входа.
///
/// Наследник [AuthExpiredException] намеренно: для очередей отправки это тот
/// же случай — данные не виноваты, помечать их отклонёнными нельзя, они
/// уйдут сами, когда доступ вернут. Все ветки очередей, разбирающие
/// протухший токен, разбирают и это.
///
/// Два вида: [SubscriptionBlockedException] (тариф, компания отключена) и
/// [NoBusinessAccessException] (нет роли, роль отключена, нет компании).
class AccessBlockedException extends AuthExpiredException {
  /// Машиночитаемый `code` отказа — как прислал сервер.
  final String code;

  AccessBlockedException(this.code, String message) : super(message);

  /// Разбирает ответ сервера. `null` — доступ не закрыт целиком: обычный 403
  /// «нет прав на это действие» и прочее идут своим путём.
  ///
  /// По машиночитаемому `code`, а не по тексту `detail`: текст русский и
  /// может меняться, код — нет.
  static AccessBlockedException? fromResponse(int statusCode, String body) {
    return SubscriptionBlockedException.fromResponse(statusCode, body) ??
        NoBusinessAccessException.fromResponse(statusCode, body);
  }

  /// `code` из тела отказа 403. `null` — не 403, не JSON или кода нет.
  static String? _forbiddenCode(int statusCode, String body) {
    if (statusCode != 403) return null;
    try {
      final data = jsonDecode(body);
      if (data is! Map<String, dynamic>) return null;
      final code = data['code'];
      return code is String ? code : null;
    } catch (_) {
      // Тело не JSON — это не наш отказ.
      return null;
    }
  }
}

/// Доступ компании закрыт: истёк тариф или компанию отключили.
///
/// Сервер пускает на вход (200, токены и `access_state` в ответе), но на
/// любой следующий запрос отвечает 403 с `code`: `subscription_expired` или
/// `company_deactivated`. Работа в приложении при этом запрещена — обходчика
/// выводят на экран входа.
class SubscriptionBlockedException extends AccessBlockedException {
  SubscriptionBlockedException(String accessState)
      : super(accessState, 'Subscription blocked: $accessState');

  /// `subscription_expired` или `company_deactivated` — как прислал сервер.
  String get accessState => code;

  /// Состояния доступа, при которых работа запрещена.
  static const Set<String> blockedStates = {
    'subscription_expired',
    'company_deactivated',
  };

  /// Компанию отключил администратор системы, а не просто истёк тариф.
  bool get isDeactivated => accessState == 'company_deactivated';

  /// Разбирает ответ сервера. `null` — это не блокировка по тарифу (обычный
  /// 403 «нет прав» и прочее идут своим путём).
  ///
  /// По машиночитаемому `code`, а не по тексту `detail`: текст русский и
  /// может меняться, код — нет.
  static SubscriptionBlockedException? fromResponse(
      int statusCode, String body) {
    final code = AccessBlockedException._forbiddenCode(statusCode, body);
    return code != null && blockedStates.contains(code)
        ? SubscriptionBlockedException(code)
        : null;
  }
}

/// У обходчика нет бизнес-доступа: роль доступа не назначена, отключена или
/// учётная запись не привязана к компании.
///
/// Сервер пускает на вход и отвечает на `/v1/user/me` (по нему приложение и
/// узнаёт причину заранее — `AccessProfile.blockCode`), но на любой рабочий
/// запрос отвечает 403 с `code` `access_role_missing`,
/// `access_role_inactive` или `company_missing`. Как и с тарифом, работать
/// нельзя, а данные в очереди не виноваты.
class NoBusinessAccessException extends AccessBlockedException {
  NoBusinessAccessException(String code)
      : super(code, 'No business access: $code');

  static const String companyMissing = 'company_missing';
  static const String roleMissing = 'access_role_missing';
  static const String roleInactive = 'access_role_inactive';

  /// Коды, при которых сервер закрывает бизнес-доступ
  /// (`AccessContext.ensure_business_access`).
  static const Set<String> blockedCodes = {
    companyMissing,
    roleMissing,
    roleInactive,
  };

  static NoBusinessAccessException? fromResponse(int statusCode, String body) {
    final code = AccessBlockedException._forbiddenCode(statusCode, body);
    return code != null && blockedCodes.contains(code)
        ? NoBusinessAccessException(code)
        : null;
  }
}

/// Исключение, возникающее при неверном логине или пароле
class InvalidCredentialsException implements Exception {
  final String message;
  InvalidCredentialsException([this.message = 'Invalid login or password']);

  @override
  String toString() => message;
}

/// 409: запрос с этим `Idempotency-Key` ещё выполняется — повторить тем же
/// ключом и телом (бэкенд `81f644c`, `reserve_mutation`).
const String idempotencyKeyInProgressCode = 'idempotency_key_in_progress';

/// 409: этот `Idempotency-Key` уже использован для запроса с другим телом.
const String idempotencyKeyConflictCode = 'idempotency_key_conflict';

/// 409: выбранный компонент (или его родительский блок) деактивирован
/// (`backend/services/component_targets.py`, бэкенд `f4ed865`).
const String inactiveComponentCode = 'inactive_component';

/// 422: выбранный компонент не найден или не принадлежит этому оборудованию.
const String invalidComponentCode = 'invalid_component';

/// 422: компонент вне цели задачи, выданной экземпляру (бэкенд `c5d685d`,
/// `resolve_target`). Цель задачи могли сменить, пока осмотр ждал связи.
const String componentOutsideTaskTargetCode = 'component_outside_task_target';

/// Отказ по компоненту осмотра или заявки — сам не уйдёт: компонент
/// отключили, удалили или он вне цели задачи. Решает обходчик (решение
/// 02.12.2026, вариант А): отправить на всё оборудование или удалить.
bool isComponentRefusalCode(String? code) =>
    code == inactiveComponentCode ||
    code == invalidComponentCode ||
    code == componentOutsideTaskTargetCode;

/// 409 на результат по экземпляру задачи, который сервер снял как
/// пропущенный, выдав по расписанию следующий (бэкенд `811c4dc`). Приходит
/// только на заголовок `X-Inspection-Conflict-Format: 2`; без него и для
/// недоступного экземпляра — прежний 404. Окончательно: результат с фото
/// остаётся на телефоне для разбора.
const String inspectionMissedCode = 'inspection_missed';

/// 409 при закрытии осмотра, когда сервер уже имеет результат и не может
/// подтвердить точное совпадение с отправленной записью (бэкенд `188aa07`):
/// другая сдача, старая запись без хеша закрытия или `usage_updates` на
/// закрытом осмотре. Автоповторы останавливаются, локальные данные и фото
/// сохраняются для сверки с серверным результатом.
const String inspectionResultConflictCode = 'inspection_result_conflict';

/// Машинный код отказа из тела ответа: `code` наверху (так отвечают отказы
/// доступа) или внутри объекта `detail` (бэкенд `81f644c`:
/// `{"detail": {"code", "message"}}`). `null` — кода нет или тело не JSON.
String? serverErrorCode(String body) {
  try {
    final data = jsonDecode(body);
    if (data is! Map) return null;
    final top = data['code'];
    if (top is String && top.isNotEmpty) return top;
    final detail = data['detail'];
    if (detail is Map) {
      final nested = detail['code'];
      if (nested is String && nested.isNotEmpty) return nested;
    }
  } catch (_) {
    // Тело не JSON — кода нет.
  }
  return null;
}

/// Сервер ответил, но отказал. Хранит код ответа — без него отказ «оборудование
/// уже в ремонте» (409, повторять бессмысленно) неотличим от «шлюз не достучался
/// до бэкенда» (502/503/504, повторить обязательно).
///
/// Именно это ломало создание ремонта без связи: телефон в сети, но сервер
/// недоступен — прокси отвечает 502, приложение считало это отказом по делу и
/// показывало «Не удалось создать ремонт», вместо того чтобы положить черновик
/// в очередь.
///
/// [toString] печатается ровно как прежний `Exception(текст)`: переводы ошибок
/// разбирают строку, и менять её формат нельзя.
class ServerFailureException implements Exception {
  final int statusCode;
  final String message;

  /// Машинный код отказа (`code` или `detail.code` в теле, бэкенд `81f644c`).
  /// `null` — сервер его не прислал.
  final String? errorCode;

  ServerFailureException(this.statusCode, this.message, {this.errorCode});

  /// Сбой на стороне сервера или шлюза, а не отказ по существу запроса.
  /// 408 — таймаут запроса, 429 — «слишком часто»: оба лечатся повтором.
  /// И 409 [idempotencyKeyInProgressCode]: запрос с тем же ключом ещё
  /// выполняется, сервер прямо просит повторить.
  bool get isTransient =>
      statusCode >= 500 ||
      statusCode == 408 ||
      statusCode == 429 ||
      errorCode == idempotencyKeyInProgressCode;

  /// Тот же `Idempotency-Key` уже ушёл с другим телом — окончательный отказ.
  bool get isIdempotencyConflict => errorCode == idempotencyKeyConflictCode;

  /// Конфликт закрытия осмотра (`409 inspection_result_conflict`, бэкенд `188aa07`).
  bool get isInspectionResultConflict =>
      errorCode == inspectionResultConflictCode;

  /// Устаревшая ревизия объекта (`412` / `stale_revision`).
  bool get isStaleRevision =>
      statusCode == 412 || errorCode == StaleRevisionException.code;

  @override
  String toString() => 'Exception: $message';
}

/// 412 `stale_revision` (бэкенд `d22727e`): запись изменилась с тех пор, как
/// клиент взял её ETag для `If-Match`. В ответе — актуальное состояние
/// ([current], то же, что отдаёт `edit-state`) и его ETag ([currentEtag]):
/// по ним можно показать, что сейчас на сервере, и отправить правку поверх
/// осознанно.
class StaleRevisionException extends ServerFailureException {
  static const String code = 'stale_revision';

  final Map<String, dynamic> current;
  final String currentEtag;

  StaleRevisionException(String message, this.current, this.currentEtag)
      : super(412, message, errorCode: code);

  /// `null` — не 412 или тело не того вида: такой ответ разбирается как
  /// обычный отказ.
  static StaleRevisionException? fromResponse(
    int statusCode,
    String body, {
    Map<String, String>? headers,
  }) {
    if (statusCode != 412) return null;
    try {
      final data = jsonDecode(body);
      if (data is! Map) return null;
      final detail = data['detail'];
      if (detail is! Map || detail['code'] != code) return null;
      final current = detail['current'];
      final rawEtag = detail['current_etag'];
      final bodyEtag = rawEtag is String ? rawEtag.trim() : '';
      String? headerEtag;
      if (headers != null) {
        String? lookup(String name) {
          final direct = headers[name];
          if (direct != null) return direct;
          for (final entry in headers.entries) {
            if (entry.key.toLowerCase() == name) return entry.value;
          }
          return null;
        }

        bool strong(String? value) {
          if (value == null) return false;
          final t = value.trim();
          return t.length >= 2 &&
              !t.startsWith('W/') &&
              !t.startsWith('w/') &&
              t.startsWith('"') &&
              t.endsWith('"');
        }

        final editTag = lookup('x-edit-etag');
        if (strong(editTag)) {
          headerEtag = editTag!.trim();
        } else {
          final etagHeader = lookup('etag');
          if (strong(etagHeader)) headerEtag = etagHeader!.trim();
        }
      }
      final bodyStrong = bodyEtag.length >= 2 &&
          !bodyEtag.startsWith('W/') &&
          !bodyEtag.startsWith('w/') &&
          bodyEtag.startsWith('"') &&
          bodyEtag.endsWith('"');
      final etag = bodyStrong
          ? bodyEtag
          : (headerEtag ?? (bodyEtag.isNotEmpty ? bodyEtag : ''));
      if (current is! Map || etag.isEmpty) return null;
      final message = detail['message'];
      return StaleRevisionException(
        message is String && message.trim().isNotEmpty ? message : code,
        Map<String, dynamic>.from(current),
        etag,
      );
    } catch (_) {
      return null;
    }
  }
}

/// 426 (бэкенд `811c4dc`): суперадмин вручную ограничил работу этой версии
/// приложения. Сервер так отвечает только на «новую работу» — список
/// плановых задач и взятие ремонта; очередь осмотров, фото и ремонтов
/// принимает. Не выход и не повод чистить данные: сохранённые задачи
/// остаются, плашка на главной просит обновиться.
class WorkBlockedException extends ServerFailureException {
  static const int status = 426;

  WorkBlockedException(String message) : super(status, message);
}

/// Сервер отказал в одной операции по модели доступа: у роли нет права, объект
/// вне направления или подразделения, либо задачу или ремонт уже взял другой
/// исполнитель. Машиночитаемый `code` — из тела ответа 403/409.
///
/// В отличие от [AccessBlockedException], работать в приложении дальше можно —
/// закрыта одна операция. Наследник [ServerFailureException]: код ответа и
/// формат [toString] те же, а 403/409 не «временный сбой», так что разбор
/// очередей по-прежнему считает это отказом по существу, — но по [code]
/// очередь отличает его от прочих отказов и называет причину по-своему.
/// 409 `repair_not_open` (бэкенд `8a88247`): исполнитель правит ремонт не в
/// статусе «Открыт» — его перенесли на будущее, отправили на рассмотрение или
/// закрыли. Сервер шлёт его только на заголовок
/// `X-Repair-Conflict-Format: 2`; без заголовка — прежний 403
/// `permission_denied` с тем же текстом.
///
/// Не «нет прав»: доступ на месте, поменялся ремонт. По [status] очередь
/// решает — ждать начала (`scheduled`) или считать правку конфликтом.
class RepairNotOpenException extends ServerFailureException {
  static const String code = 'repair_not_open';

  /// Текущий статус ремонта на сервере. `null` — сервер его не прислал.
  final String? status;

  RepairNotOpenException(super.statusCode, super.message, this.status);

  bool get isScheduled => status == 'scheduled';

  static RepairNotOpenException? fromResponse(int statusCode, String body) {
    if (statusCode != 409) return null;
    try {
      final data = jsonDecode(body);
      if (data is! Map<String, dynamic> || data['code'] != code) return null;
      final detail = data['detail'];
      final status = data['status'];
      return RepairNotOpenException(
        statusCode,
        detail is String && detail.trim().isNotEmpty ? detail : code,
        status is String ? status : null,
      );
    } catch (_) {
      return null;
    }
  }
}

class AccessDeniedException extends ServerFailureException {
  final String code;

  AccessDeniedException(super.statusCode, this.code, super.message);

  static const String permissionDenied = 'permission_denied';
  static const String directionDenied = 'direction_denied';
  static const String divisionDenied = 'division_denied';
  static const String alreadyTaken = 'already_taken';
  static const String closedByOther = 'inspection_closed_by_other';

  /// Нет права: на действие, на направление или подразделение объекта.
  /// Поправимо — администратор может выдать доступ, и запись уйдёт.
  static const Set<String> noRightsCodes = {
    permissionDenied,
    directionDenied,
    divisionDenied,
  };

  /// Задачу или ремонт уже взял или выполнил другой исполнитель.
  /// Окончательно — сделанное этим обходчиком сервер не примет.
  static const Set<String> takenCodes = {alreadyTaken, closedByOther};

  bool get isNoRights => noRightsCodes.contains(code);

  /// Задача или ремонт у другого исполнителя — взяты или уже закрыты.
  bool get isTakenByOther => takenCodes.contains(code);

  /// Результат уже записан другим исполнителем — окончательно: закрытый
  /// экземпляр не переназначают. В отличие от [alreadyTaken], где задачу
  /// только взяли и её ещё могут вернуть.
  bool get isClosedByOther => code == closedByOther;

  /// Разбирает отказ сервера. `null` — у ответа нет известного `code`: это
  /// обычный отказ, его разбирают как раньше.
  ///
  /// Только 403 и 409: на них сервер и отвечает этими кодами
  /// (`backend/security/errors.py`). Закрытый доступ целиком (тариф, роль)
  /// сюда не попадает — его раньше перехватывает общий клиент.
  static AccessDeniedException? fromResponse(int statusCode, String body) {
    if (statusCode != 403 && statusCode != 409) return null;
    try {
      final data = jsonDecode(body);
      if (data is! Map<String, dynamic>) return null;
      final code = data['code'];
      if (code is! String ||
          !(noRightsCodes.contains(code) || takenCodes.contains(code))) {
        return null;
      }
      final detail = data['detail'];
      return AccessDeniedException(
        statusCode,
        code,
        detail is String && detail.trim().isNotEmpty ? detail : code,
      );
    } catch (_) {
      return null;
    }
  }
}

/// Сервер ответил `2xx` с пустым списком снимков при загрузке с ключом
/// идемпотентности (файл не прошёл серверную валидацию и не сохранился).
class PhotoUploadRejectedException implements Exception {
  static const String defaultMessage =
      'Сервер не принял снимок. Попробуйте снять фото заново или удалить его из очереди.';

  final String message;

  const PhotoUploadRejectedException([this.message = defaultMessage]);

  @override
  String toString() => message;
}

/// Эндпоинт `GET /v1/custom_role/problem-options` отсутствует на сервере
/// (`404` или `405` — старая версия бэкенда без единого создания задач по
/// проблеме).
class ProblemDirectionsUnsupportedException implements Exception {
  final int statusCode;

  const ProblemDirectionsUnsupportedException(this.statusCode);

  @override
  String toString() =>
      'ProblemDirectionsUnsupportedException(statusCode: $statusCode)';
}

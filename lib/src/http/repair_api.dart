part of 'api.dart';

/// Одна страница списка ремонтов — общая структура [SyncPage] с поддержкой
/// курсорной пагинации (`pagination=cursor`, бэкенд `188aa07`, M3) и отката на
/// `skip` для старого сервера.
typedef RepairsPage = SyncPage<Repair>;

/// Заголовок правки ремонта исполнителем (бэкенд `8a88247`): с ним ремонт не
/// в статусе «Открыт» отвечает 409 `repair_not_open` со статусом
/// ([RepairNotOpenException]), без него — 403 «нет прав», и очередь
/// угадывала бы причину, перечитывая ремонт. Сервер прошлой версии заголовок
/// не знает и отвечает по-старому — для него обход в очереди остаётся.
const Map<String, String> _repairConflictFormat = {
  'X-Repair-Conflict-Format': '2',
};

/// Тело `PATCH /v1/repairs/{uuid}` исполнителя — строка JSON.
///
/// Белый список полей для обходчика на сервере — ровно
/// `{status, comment, actual_consumptions}`, любое лишнее поле приведёт к
/// 403. Позиции с нулевым количеством не отправляем: схема требует
/// `quantity > 0`, и такая строка уронила бы весь запрос.
///
/// Строкой, а не объектом: очередь хранит её вместе с `Idempotency-Key` и
/// шлёт повтор байт в байт (`PendingRepairUpdate.requestBody`).
String repairUpdateBody({
  String? comment,
  List<RepairConsumption>? consumptions,
  bool submitForReview = false,
}) =>
    jsonEncode(<String, dynamic>{
      if (comment != null) 'comment': comment,
      if (consumptions != null)
        'actual_consumptions': consumptions
            .where((item) => item.quantity > 0)
            .map((item) => {
                  'spare_part_uuid': item.sparePartUuid,
                  'quantity': item.quantity,
                })
            .toList(),
      if (submitForReview) 'status': RepairStatuses.underReview,
    });

extension RepairApi on API {
  /// Список ремонтов.
  ///
  /// Фильтр «мои» передавать не нужно: для роли «обходчик» сервер сам сужает
  /// выдачу до ремонтов, где пользователь — ответственный **или** где ремонт
  /// назначен на его должность (`access_user_id` / `access_role_id` в
  /// `crud/repair.list_repairs`).
  Future<List<Repair>> getRepairs({
    List<String>? statuses,
    int limit = 100,
    int offset = 0,
  }) async {
    final page = await getRepairsPage(
      statuses: statuses,
      limit: limit,
      offset: offset,
    );
    return page.items;
  }

  /// Страница списка ремонтов.
  ///
  /// С [updatedSince] сервер отдаёт `{items, deleted, sync_until}` — только
  /// изменившееся плюс uuid удалённых. Устроено так же, как у каталога ЗИП,
  /// см. [SparePartApi.getSparePartsPage].
  ///
  /// [statuses] в инкрементальном проходе передавать **не нужно**: закрытый
  /// ремонт должен приехать в `items` со своим новым статусом, чтобы клиент
  /// убрал его из кэша активных. С фильтром он бы просто не пришёл и остался
  /// в кэше открытым навсегда.
  Future<SyncPage<Repair>> getRepairsPage({
    List<String>? statuses,
    int limit = 100,
    int offset = 0,
    DateTime? updatedSince,
    DateTime? syncUntil,
    String? equipmentUuid,
    bool cursorMode = false,
    String? cursor,
  }) async {
    _guardOffline();
    if (API.jwtToken == null) {
      throw Exception('Not authenticated');
    }

    // Статусы уходят повторяющимся параметром (`?status=scheduled&status=open&status=under_review`),
    // и их порядок обязан совпадать на каждой странице с `cursor` (бэкенд
    // `188aa07`, `mobile_sync_page.py:108`, `preserve_filter_order=True`).
    final uri = Uri.parse('${API.baseUrl}/v1/repairs/').replace(
      queryParameters: <String, dynamic>{
        ...syncPageParams(
          limit: limit,
          offset: offset,
          updatedSince: updatedSince,
          syncUntil: syncUntil,
          cursorMode: cursorMode,
          cursor: cursor,
        ),
        if (statuses != null && statuses.isNotEmpty) 'status': statuses,
        // Ремонты одного оборудования — для блока «Незакрытые ремонты по
        // оборудованию» (`repair_unfinished.dart`).
        if (equipmentUuid != null) 'equipment_uuid': equipmentUuid,
      },
    );

    final response = await _client.get(
      uri,
      headers: {
        'Authorization': 'Bearer ${API.jwtToken}',
      },
    ).timeout(API._readTimeout);

    if (response.statusCode == 409) {
      throw SyncBusyException(retryAfter: parseRetryAfter(response.headers));
    }
    if (response.statusCode == 422 && cursor != null) {
      throw const SyncCursorRejected();
    }
    if (response.statusCode != 200 && response.statusCode != 201) {
      // 422 на инкрементальном запросе (без фильтра статусов) означает, что
      // сервер отклонил окно `updated_since` — нужен откат на полный проход.
      // При запросе со списком статусов 422 остаётся `ServerFailureException`,
      // чтобы `_loadActiveRepairsWithCursor` мог откатиться без `scheduled`.
      if ((statuses == null || statuses.isEmpty) &&
          isSyncWindowRejected(
            response.statusCode,
            updatedSince: updatedSince,
            cursor: cursor,
          )) {
        throw const SyncWindowRejected();
      }
      _throwServerError(response, 'Failed to load repairs');
    }
    const utf8Decoder = Utf8Decoder(allowMalformed: true);
    return parseSyncPage(
      jsonDecode(utf8Decoder.convert(response.bodyBytes)),
      Repair.fromJson,
      'Failed to load repairs',
    );
  }

  /// Сверка активных серверных UUID ремонтов (`POST /v1/repairs/reconcile`,
  /// бэкенд `188aa07`, M3).
  ///
  /// Возвращает список `removed_uuids` — ремонты, выбывшие из активного
  /// списка обходчика (переназначенные, закрытые, удалённые).
  /// Возвращает `null`, если старый сервер не знает этот эндпоинт (`404`/`405`)
  /// — вызывающий должен выполнить полную загрузку через `GET`.
  Future<List<String>?> reconcileRepairs(List<String> knownUuids) async {
    _guardOffline();
    if (API.jwtToken == null) {
      throw Exception('Not authenticated');
    }
    final response = await _client
        .post(
          Uri.parse('${API.baseUrl}/v1/repairs/reconcile'),
          headers: {
            'Authorization': 'Bearer ${API.jwtToken}',
            'Content-Type': 'application/json',
            'accept': 'application/json',
          },
          body: jsonEncode({'known_uuids': knownUuids}),
        )
        .timeout(API._readTimeout);

    if (response.statusCode == 404 || response.statusCode == 405) {
      return null;
    }
    if (response.statusCode == 409) {
      throw SyncBusyException(retryAfter: parseRetryAfter(response.headers));
    }
    if (response.statusCode != 200) {
      _throwServerError(
        response,
        'Failed to reconcile repairs: ${response.statusCode}',
      );
    }
    const utf8Decoder = Utf8Decoder(allowMalformed: true);
    final decoded = jsonDecode(utf8Decoder.convert(response.bodyBytes));
    if (decoded is! Map<String, dynamic> ||
        decoded['removed_uuids'] is! List) {
      throw const FormatException('Unexpected reconcile response payload');
    }
    return [
      for (final item in decoded['removed_uuids'] as List<dynamic>)
        if (item is String && item.trim().isNotEmpty) item.trim(),
    ];
  }

  /// Незакрытые ремонты оборудования — подсказка по всем службам,
  /// `GET /v1/company/equipment/{uuid}/unfinished-repairs` (бэкенд
  /// `8a88247`). По дате начала, затем по номеру.
  ///
  /// `null` — сервер прошлой версии, такого адреса у него нет: вызывающий
  /// откатывается на список ремонтов. Отличаем по телу 404: неизвестный
  /// маршрут FastAPI отдаёт без `code`, а «оборудование не найдено» — с
  /// `code: not_found`; тогда подсказывать нечего — пустой список.
  ///
  /// Ремонтов у оборудования единицы — одной страницы в 100 хватает.
  Future<List<UnfinishedRepairHint>?> getEquipmentUnfinishedRepairs(
    String equipmentUuid,
  ) async {
    _guardOffline();
    if (API.jwtToken == null) {
      throw Exception('Not authenticated');
    }
    final uri = Uri.parse(
      '${API.baseUrl}/v1/company/equipment/$equipmentUuid/unfinished-repairs',
    ).replace(queryParameters: const {'skip': '0', 'limit': '100'});
    final response = await _client.get(
      uri,
      headers: {
        'Authorization': 'Bearer ${API.jwtToken}',
      },
    ).timeout(API._readTimeout);

    const utf8Decoder = Utf8Decoder(allowMalformed: true);
    if (response.statusCode == 404) {
      Object? body;
      try {
        body = jsonDecode(utf8Decoder.convert(response.bodyBytes));
      } catch (_) {
        body = null;
      }
      final hasCode = body is Map && body['code'] is String;
      return hasCode ? const [] : null;
    }
    if (response.statusCode != 200) {
      _throwServerError(response, 'Failed to load unfinished repairs');
    }
    final decoded = jsonDecode(utf8Decoder.convert(response.bodyBytes));
    if (decoded is! List) {
      throw Exception('Failed to load unfinished repairs: unexpected payload');
    }
    return [
      for (final json in decoded)
        if (json is Map<String, dynamic>) UnfinishedRepairHint.fromJson(json),
    ];
  }

  /// История ремонта — `GET /v1/repairs/{uuid}/history` (бэкенд `7be3756`):
  /// создание, переносы даты, смены статуса. От старых к новым, как отдаёт
  /// сервер. Только в сети: в кэш не кладётся.
  Future<List<RepairHistoryEntry>> getRepairHistory(String repairUuid) async {
    _guardOffline();
    if (API.jwtToken == null) {
      throw Exception('Not authenticated');
    }

    final response = await _client.get(
      Uri.parse('${API.baseUrl}/v1/repairs/$repairUuid/history'),
      headers: {
        'Authorization': 'Bearer ${API.jwtToken}',
      },
    ).timeout(API._readTimeout);

    if (response.statusCode != 200) {
      _throwServerError(response, 'Не удалось загрузить историю ремонта');
    }
    const utf8Decoder = Utf8Decoder(allowMalformed: true);
    final decoded = jsonDecode(utf8Decoder.convert(response.bodyBytes));
    if (decoded is! List) return const [];
    return [
      for (final item in decoded)
        if (item is Map<String, dynamic>) RepairHistoryEntry.fromJson(item),
    ];
  }

  /// Последние 10 закрытых ремонтов, доступных текущему пользователю.
  /// Отдельный серверный эндпоинт: постранично закрытые не листаются, и в
  /// офлайн-кэш они не попадают.
  Future<List<Repair>> getRecentClosedRepairs() async {
    _guardOffline();
    if (API.jwtToken == null) {
      throw Exception('Not authenticated');
    }

    final response = await _client.get(
      Uri.parse('${API.baseUrl}/v1/repairs/recent-closed'),
      headers: {
        'Authorization': 'Bearer ${API.jwtToken}',
      },
    ).timeout(API._readTimeout);

    if (response.statusCode == 200 || response.statusCode == 201) {
      const utf8Decoder = Utf8Decoder(allowMalformed: true);
      final decodedBytes = utf8Decoder.convert(response.bodyBytes);
      final List<dynamic> data = jsonDecode(decodedBytes);
      return data.map((json) => Repair.fromJson(json)).toList();
    } else {
      throw Exception('Failed to load closed repairs: ${response.statusCode}');
    }
  }

  /// Нормы расхода ЗИП для оборудования.
  ///
  /// Фильтры те же, что использует форма создания ремонта в веб-админке:
  /// конкретное оборудование и назначение «для ремонта». Роль «обходчик» к
  /// эндпоинту допущена, доработок на сервере не требуется.
  /// Нормы расхода компании.
  ///
  /// [equipmentUuid] пустой — берём все: так их выгружает синхронизация в
  /// кэш. Форма создания ремонта передаёт конкретное оборудование, чтобы при
  /// живой связи получить свежий список без лишнего.
  Future<List<ConsumptionNorm>> getConsumptionNorms({
    String equipmentUuid = '',
    String usageType = ConsumptionNorm.repairUsageType,
    int limit = 100,
    int skip = 0,
  }) async {
    _guardOffline();
    if (API.jwtToken == null) {
      throw Exception('Not authenticated');
    }

    final uri = Uri.parse('${API.baseUrl}/v1/company/consumption_norms/')
        .replace(queryParameters: <String, dynamic>{
      'limit': '$limit',
      'skip': '$skip',
      if (equipmentUuid.isNotEmpty) 'equipment_uuid': [equipmentUuid],
      'usage_type': [usageType],
    });

    final response = await _client.get(
      uri,
      headers: {'Authorization': 'Bearer ${API.jwtToken}'},
    ).timeout(API._readTimeout);

    if (response.statusCode == 200 || response.statusCode == 201) {
      const utf8Decoder = Utf8Decoder(allowMalformed: true);
      final decodedBytes = utf8Decoder.convert(response.bodyBytes);
      final List<dynamic> data = jsonDecode(decodedBytes);
      return data.map((json) => ConsumptionNorm.fromJson(json)).toList();
    }
    throw Exception(_serverDetail(
      response,
      'Не удалось загрузить нормы расхода: ${response.statusCode}',
    ));
  }

  /// Создать ремонт по оборудованию.
  ///
  /// `responsible_user_uuid` не передаём: для роли «обходчик» сервер сам
  /// назначает ответственным автора запроса. Состояние «В ремонте»
  /// оборудованию тоже ставит сервер — приложение его не трогает.
  ///
  /// [idempotencyKey] — ключ повторной отправки для офлайн-очереди. Сервер
  /// помнит пару «компания + ключ»: на повтор он возвращает **уже созданный**
  /// ремонт (код 200 вместо 201) и не шлёт уведомление второй раз. Без ключа
  /// поведение прежнее — каждый запрос создаёт новый ремонт.
  ///
  /// Ключ сервер сверяет ещё и с телом запроса: тот же ключ с другим телом —
  /// 409. Поэтому вызывающий шлёт **зафиксированное** тело черновика
  /// (`PendingRepair.freezeCreate`): комментарий и норму — как при первой
  /// отправке, а не как сейчас. Комментарий — здесь, а не отдельной правкой:
  /// на создание хватает права создания ремонтов, а правка требует права
  /// работы над ремонтом.
  Future<Repair> createRepair({
    required String equipmentUuid,
    String? componentUuid,
    String? consumptionNormUuid,
    DateTime? startedAt,
    String? comment,
    String? idempotencyKey,
    bool schedule = false,
  }) async {
    _guardOffline();
    if (API.jwtToken == null) {
      throw Exception('Not authenticated');
    }

    final body = <String, dynamic>{
      'equipment_uuid': equipmentUuid,
      if (componentUuid != null && componentUuid.isNotEmpty)
        'component_uuid': componentUuid,
      if (consumptionNormUuid != null && consumptionNormUuid.isNotEmpty)
        'consumption_norm_uuid': consumptionNormUuid,
      if (startedAt != null) 'started_at': startedAt.toUtc().toIso8601String(),
      if (comment != null && comment.isNotEmpty) 'comment': comment,
      // Явное планирование (бэкенд `7be3756`): без флага сервер будущую дату
      // подменяет на «сейчас» и открывает ремонт сразу. Только `true`, и
      // только когда нужен: `false` и отсутствие поля сервер хэширует для
      // `Idempotency-Key` одинаково, а прошлая версия сервера с его строгой
      // схемой отклонила бы незнакомое поле.
      if (schedule) 'schedule': true,
    };

    final response = await _client
        .post(
          Uri.parse('${API.baseUrl}/v1/repairs/'),
          headers: {
            'Authorization': 'Bearer ${API.jwtToken}',
            'Content-Type': 'application/json',
            if (idempotencyKey != null && idempotencyKey.isNotEmpty)
              'Idempotency-Key': idempotencyKey,
          },
          body: jsonEncode(body),
        )
        .timeout(API._readTimeout);

    if (response.statusCode == 200 || response.statusCode == 201) {
      const utf8Decoder = Utf8Decoder(allowMalformed: true);
      final decodedBytes = utf8Decoder.convert(response.bodyBytes);
      final Map<String, dynamic> data = jsonDecode(decodedBytes);
      return Repair.fromJson(data);
    }
    _throwServerError(
      response,
      'Не удалось создать ремонт: ${response.statusCode}',
    );
  }

  /// Приложить фотографии к ремонту. Снимки приходят сюда base64-строками —
  /// так их отдаёт `image_picker` в остальном приложении.
  ///
  /// Лимит 10 снимков на ремонт проверяет и сервер: он считает уже
  /// сохранённые плюс присланные в этом запросе, поэтому обойти его
  /// несколькими файлами за раз нельзя.
  ///
  /// [idempotencyKey] — ключ повторной отправки. Если ответ на запрос
  /// потерялся (обрыв связи после того, как сервер уже сохранил файл), повтор
  /// с тем же ключом вернёт те же самые снимки, а не создаст дубли. Ключ
  /// обязателен для очереди; из интерактивного экрана его можно не задавать.
  Future<List<RepairPhoto>> uploadRepairPhotos(
    String repairUuid,
    List<String> base64Images, {
    String? idempotencyKey,
  }) async {
    _guardOffline();
    if (API.jwtToken == null) {
      throw Exception('Not authenticated');
    }

    final request = http.MultipartRequest(
      'POST',
      Uri.parse('${API.baseUrl}/v1/repairs/$repairUuid/photos'),
    );
    request.headers['Authorization'] = 'Bearer ${API.jwtToken}';
    request.headers['accept'] = 'application/json';
    request.headers.addAll(_repairConflictFormat);
    // Пустую строку сервер считает ошибкой (400), поэтому заголовок ставим
    // только когда ключ действительно есть.
    if (idempotencyKey != null && idempotencyKey.isNotEmpty) {
      request.headers['Idempotency-Key'] = idempotencyKey;
    }

    String? firstValidationError;
    for (int i = 0; i < base64Images.length; i++) {
      final base64Image = base64Images[i];
      final cleanBase64 =
          base64Image.contains(',') ? base64Image.split(',').last : base64Image;
      try {
        final decoded = base64Decode(cleanBase64);
        final validationError = validatePhotoBytes(decoded);
        if (validationError != null) {
          firstValidationError ??= validationError;
          _apiLog.severe(
            'Невалидное фото ремонта $i: $validationError',
          );
          continue;
        }
        final media = detectPhotoMediaType(decoded);
        request.files.add(http.MultipartFile.fromBytes(
          'files',
          decoded,
          filename: 'repair_photo_$i.${media.extension}',
          contentType: MediaType('image', media.subtype),
        ));
      } catch (e) {
        firstValidationError ??=
            'Снимок повреждён — удалите и переснимите его.';
        _apiLog.severe('Ошибка декодирования фото ремонта $i: $e');
      }
    }
    if (request.files.isEmpty) {
      throw ServerFailureException(
        400,
        firstValidationError ?? 'Нет корректных фотографий для загрузки',
      );
    }

    final streamed = await _client.send(request).timeout(API._uploadTimeout);
    final bodyBytes =
        await streamed.stream.toBytes().timeout(API._uploadTimeout);
    const utf8Decoder = Utf8Decoder(allowMalformed: true);
    final body = utf8Decoder.convert(bodyBytes);

    if (streamed.statusCode == 200 || streamed.statusCode == 201) {
      final List<dynamic> data = jsonDecode(body);
      return data
          .map((json) => RepairPhoto.fromJson(json as Map<String, dynamic>))
          .toList();
    }
    _throwServerError(
      http.Response.bytes(
        bodyBytes,
        streamed.statusCode,
        headers: streamed.headers,
      ),
      'Не удалось загрузить фото: ${streamed.statusCode}',
    );
  }

  Future<void> deleteRepairPhoto(String repairUuid, String photoUuid) async {
    _guardOffline();
    if (API.jwtToken == null) {
      throw Exception('Not authenticated');
    }

    final response = await _client.delete(
      Uri.parse('${API.baseUrl}/v1/repairs/$repairUuid/photos/$photoUuid'),
      headers: {
        'Authorization': 'Bearer ${API.jwtToken}',
        ..._repairConflictFormat,
      },
    ).timeout(API._readTimeout);

    // 204 No Content — штатный успех удаления.
    if (response.statusCode == 204 ||
        response.statusCode == 200 ||
        response.statusCode == 201) {
      return;
    }
    _throwServerError(
      response,
      'Не удалось удалить фото: ${response.statusCode}',
    );
  }

  /// Взять свободный ролевой ремонт на себя.
  ///
  /// Единственное поле запроса — `responsible_user_uuid` со своим uuid:
  /// `_validate_walker_update` на сервере пропускает захват только в таком
  /// виде и только если ремонт открыт, ответственного нет, а должность
  /// ремонта совпадает с должностью пользователя.
  ///
  /// Отказ приходит с русским текстом в `detail` — пробрасываем его наружу,
  /// чтобы экран показал причину, а не код ответа.
  Future<Repair> claimRepair(String repairUuid, String userUuid) async {
    _guardOffline();
    if (API.jwtToken == null) {
      throw Exception('Not authenticated');
    }

    final response = await _client
        .patch(
          Uri.parse('${API.baseUrl}/v1/repairs/$repairUuid'),
          headers: {
            'Authorization': 'Bearer ${API.jwtToken}',
            'Content-Type': 'application/json',
            // Взятие ремонта — запрос, на котором сервер проверяет ручное
            // ограничение работы версии ([API.workHeaders], `811c4dc`).
            ...API.workHeaders(),
          },
          body: jsonEncode({'responsible_user_uuid': userUuid}),
        )
        .timeout(API._readTimeout);

    if (response.statusCode == 200 || response.statusCode == 201) {
      const utf8Decoder = Utf8Decoder(allowMalformed: true);
      final decodedBytes = utf8Decoder.convert(response.bodyBytes);
      final Map<String, dynamic> data = jsonDecode(decodedBytes);
      return Repair.fromJson(data);
    }
    _throwServerError(
      response,
      'Не удалось взять ремонт в работу: ${response.statusCode}',
    );
  }

  /// Сохранить комментарий и фактический расход; при [submitForReview] —
  /// заодно перевести ремонт в «На рассмотрении».
  ///
  /// Белый список полей для обходчика на сервере — ровно
  /// `{status, comment, actual_consumptions}`, любое лишнее поле приведёт к
  /// 403. Позиции с нулевым количеством не отправляем: схема требует
  /// `quantity > 0`, и такая строка уронила бы весь запрос.
  Future<Repair> updateRepair(
    String repairUuid, {
    String? comment,
    List<RepairConsumption>? consumptions,
    bool submitForReview = false,
  }) =>
      sendRepairUpdate(
        repairUuid,
        repairUpdateBody(
          comment: comment,
          consumptions: consumptions,
          submitForReview: submitForReview,
        ),
      );

  /// `PATCH /v1/repairs/{uuid}` с готовым телом [body] (строка JSON,
  /// [repairUpdateBody]) и, если задан, `Idempotency-Key` [idempotencyKey]
  /// (бэкенд `81f644c`). Повтор после потерянного ответа — тем же ключом и
  /// тем же телом: сервер узнаёт его и отвечает прежним результатом, а не
  /// «ремонт не открыт». Другое тело с тем же ключом — 409
  /// `idempotency_key_conflict`.
  ///
  /// [ifMatch] — ETag состояния, которое видел обходчик ([getRepairEditState],
  /// бэкенд `d22727e`): ремонт с тех пор изменили — 412
  /// [StaleRevisionException] с актуальным состоянием. Повтор с тем же
  /// ключом сервер узнаёт раньше, чем сверяет ETag, — дошедшая правка не
  /// упрётся в 412.
  Future<Repair> sendRepairUpdate(
    String repairUuid,
    String body, {
    String? idempotencyKey,
    String? ifMatch,
    void Function(String etag)? onEtag,
  }) async {
    _guardOffline();
    if (API.jwtToken == null) {
      throw Exception('Not authenticated');
    }

    final response = await _client
        .patch(
          Uri.parse('${API.baseUrl}/v1/repairs/$repairUuid'),
          headers: {
            'Authorization': 'Bearer ${API.jwtToken}',
            'Content-Type': 'application/json',
            ..._repairConflictFormat,
            if (idempotencyKey != null) 'Idempotency-Key': idempotencyKey,
            if (ifMatch != null) 'If-Match': ifMatch,
          },
          body: body,
        )
        .timeout(API._readTimeout);

    if (response.statusCode == 200 || response.statusCode == 201) {
      final nextEtag = readStrongEditEtag(response.headers);
      if (nextEtag != null) onEtag?.call(nextEtag);
      const utf8Decoder = Utf8Decoder(allowMalformed: true);
      final decodedBytes = utf8Decoder.convert(response.bodyBytes);
      final Map<String, dynamic> data = jsonDecode(decodedBytes);
      return Repair.fromJson(data);
    }
    _throwServerError(
      response,
      'Не удалось сохранить ремонт: ${response.statusCode}',
    );
  }

  /// Состояние ремонта для правки и его ETag
  /// (`GET /v1/repairs/{uuid}/edit-state`, бэкенд `d22727e`) — для
  /// `If-Match` в [sendRepairUpdate]. [RepairEditBase.state] — тело ответа
  /// строкой JSON: по нему отличаем чужую правку от сдвига одного
  /// `updated_at` ([isSameRepairEditState]). `null` — сервер ETag не дал
  /// (прошлая версия).
  Future<RepairEditBase?> getRepairEditState(String repairUuid) async {
    _guardOffline();
    if (API.jwtToken == null) {
      throw Exception('Not authenticated');
    }
    final response = await _client.get(
      Uri.parse('${API.baseUrl}/v1/repairs/$repairUuid/edit-state'),
      headers: {
        'Authorization': 'Bearer ${API.jwtToken}',
        'Accept': 'application/json',
      },
    ).timeout(API._readTimeout);
    if (response.statusCode == 200) {
      final etag = readStrongEditEtag(response.headers);
      if (etag == null) return null;
      const utf8Decoder = Utf8Decoder(allowMalformed: true);
      return (etag: etag, state: utf8Decoder.convert(response.bodyBytes));
    }
    _throwServerError(response, 'Не удалось получить состояние ремонта');
  }

  /// Карточка ремонта целиком: с комментарием, фактическим расходом и фото —
  /// в списке этих полей нет.
  Future<Repair> getRepair(String repairUuid) async {
    _guardOffline();
    if (API.jwtToken == null) {
      throw Exception('Not authenticated');
    }

    final response = await _client.get(
      Uri.parse('${API.baseUrl}/v1/repairs/$repairUuid'),
      headers: {
        'Authorization': 'Bearer ${API.jwtToken}',
      },
    ).timeout(API._readTimeout);

    if (response.statusCode == 200 || response.statusCode == 201) {
      const utf8Decoder = Utf8Decoder(allowMalformed: true);
      final decodedBytes = utf8Decoder.convert(response.bodyBytes);
      final Map<String, dynamic> data = jsonDecode(decodedBytes);
      return Repair.fromJson(data);
    }
    _throwServerError(
        response, 'Failed to load repair: ${response.statusCode}');
  }
}

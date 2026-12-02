part of 'api.dart';

/// Карточка оборудования и её компоненты строкой JSON из
/// `include=components` (бэкенд `c5d685d`). `components` `null` — сервер
/// массив не прислал.
typedef EquipmentWithComponents = ({
  InventoryRecord record,
  String? components,
});

/// Собирает uuid со всех страниц [loadPage] (страница — сырой JSON-список,
/// аргумент — смещение). Короткая страница — последняя. [maxPages] —
/// предохранитель от бесконечного цикла, если сервер не уважает `skip`.
Future<Set<String>> collectPagedUuids(
  Future<List<dynamic>> Function(int skip) loadPage, {
  int limit = 100,
  int maxPages = 1000,
}) async {
  final result = <String>{};
  for (var page = 0; page < maxPages; page++) {
    final items = await loadPage(page * limit);
    for (final item in items) {
      final uuid = item is Map ? item['uuid'] : null;
      if (uuid is String && uuid.isNotEmpty) result.add(uuid);
    }
    if (items.length < limit) break;
  }
  return result;
}

extension EquipmentApi on API {
  /// uuid списанного оборудования (`archived=true`) — подтверждение удаления
  /// для взятых задач по нему: полный проход справочника `deleted` не
  /// сообщает.
  Future<Set<String>> getArchivedEquipmentUuids({int limit = 100}) async {
    _guardOffline();
    if (API.jwtToken == null) {
      throw Exception('Not authenticated');
    }
    return collectPagedUuids(limit: limit, (skip) async {
      final url = Uri.parse('${API.baseUrl}/v1/company/equipment/').replace(
        queryParameters: {
          'limit': '$limit',
          'skip': '$skip',
          'archived': 'true',
        },
      );
      final response = await _client.get(
        url,
        headers: {'Authorization': 'Bearer ${API.jwtToken}'},
      ).timeout(API._readTimeout);
      if (response.statusCode != 200) {
        throw Exception('Failed to load archived equipment: '
            '${response.statusCode}');
      }
      final data = jsonDecode(utf8.decode(response.bodyBytes));
      if (data is! List) {
        throw const FormatException('Archived equipment is not a list');
      }
      return data;
    });
  }

  /// Активные компоненты структуры оборудования (`include=structure`, бэкенд
  /// `f4ed865`). Нужны форме создания ремонта, чтобы выбрать конкретный блок
  /// или узел.
  ///
  /// Возвращает только компоненты с активной веткой (сам компонент и все
  /// предки активны — иначе сервер вернёт 409 `inactive_component`) и признак
  /// [found] — нашлось ли оборудование со структурой в ответе. Сервер прошлой
  /// версии без `include=structure` отдаст запись без поля `components` или
  /// 422, а оборудование вне списочной области — пустой список: тогда
  /// `found == false`, и о наличии компонентов судить нельзя.
  Future<({List<EquipmentComponentItem> components, bool found})>
      getEquipmentComponents(
    String equipmentUuid,
  ) async {
    _guardOffline();
    if (API.jwtToken == null) {
      throw Exception('Not authenticated');
    }

    final url = Uri.parse('${API.baseUrl}/v1/company/equipment/').replace(
      queryParameters: {
        'equipment_uuids': [equipmentUuid],
        'include': 'structure',
        'limit': '1',
        'skip': '0',
      },
    );

    final response = await _client.get(
      url,
      headers: {'Authorization': 'Bearer ${API.jwtToken}'},
    ).timeout(API._readTimeout);

    if (response.statusCode == 404 || response.statusCode == 422) {
      return (components: const <EquipmentComponentItem>[], found: false);
    }
    if (response.statusCode != 200) {
      _throwServerError(response, 'Не удалось загрузить структуру оборудования');
    }
    const utf8Decoder = Utf8Decoder(allowMalformed: true);
    final decoded = jsonDecode(utf8Decoder.convert(response.bodyBytes));
    if (decoded is! List || decoded.isEmpty) {
      return (components: const <EquipmentComponentItem>[], found: false);
    }
    final first = decoded.first;
    if (first is! Map || first['components'] is! List) {
      return (components: const <EquipmentComponentItem>[], found: false);
    }
    final parsed = <EquipmentComponentItem>[
      for (final raw in first['components'] as List<dynamic>)
        if (EquipmentComponentItem.fromJson(raw) case final item?) item,
    ];
    return (components: activeEquipmentComponents(parsed), found: true);
  }

  Future<List<InventoryRecord>> getEquipment({limit = 10, offset = 0}) async {
    final page = await getEquipmentPage(limit: limit, offset: offset);
    return page.items;
  }

  /// Страница справочника оборудования.
  ///
  /// С [updatedSince] сервер отдаёт не список, а объект
  /// `{items, deleted, sync_until}` — только изменившееся плюс uuid удалённых.
  /// Без него — прежний полный список.
  ///
  /// [syncUntil] задаёт верхнюю границу окна и обязателен со второй страницы:
  /// без него сервер каждый раз брал бы «сейчас», и запись, изменившаяся между
  /// запросами, съехала бы на уже прочитанную страницу — то есть потерялась.
  ///
  /// **Путь со слешем на конце — обязательно.** Роут на бэкенде объявлен как
  /// `/v1/company/equipment/`, и на вариант без слеша FastAPI отвечает 307 на
  /// тот же адрес со слешем. Клиент редирект послушно повторяет, и каждая
  /// страница справочника уходила на сервер дважды: на 5000 единиц
  /// оборудования это полсотни лишних round-trip за каждый проход
  /// синхронизации.
  ///
  /// [cursorMode] — курсорная пагинация (`pagination=cursor`): первая
  /// страница с окном, следующие — по [cursor] из прошлого ответа. По `skip`
  /// удаление записи между страницами сдвигало смещение, и следующая
  /// оказывалась пропущенной до полной сверки. Отклонённый курсор (422) —
  /// [SyncCursorRejected].
  Future<SyncPage<InventoryRecord>> getEquipmentPage({
    int limit = 100,
    int offset = 0,
    DateTime? updatedSince,
    DateTime? syncUntil,
    bool cursorMode = false,
    String? cursor,
  }) async {
    _guardOffline();
    if (API.jwtToken == null) {
      throw Exception('Not authenticated');
    }

    final url = Uri.parse('${API.baseUrl}/v1/company/equipment/').replace(
      queryParameters: syncPageParams(
        limit: limit,
        offset: offset,
        updatedSince: updatedSince,
        syncUntil: syncUntil,
        cursorMode: cursorMode,
        cursor: cursor,
      ),
    );

    final response = await _client.get(
      url,
      headers: {
        'Authorization': 'Bearer ${API.jwtToken}',
      },
    ).timeout(API._readTimeout);

    if (response.statusCode == 422 && cursor != null) {
      throw const SyncCursorRejected();
    }
    if (response.statusCode != 200 && response.statusCode != 201) {
      throw Exception('Failed to load inventory: ${response.statusCode}');
    }
    const utf8Decoder = Utf8Decoder(allowMalformed: true);
    return parseSyncPage(
      jsonDecode(utf8Decoder.convert(response.bodyBytes)),
      InventoryRecord.fromJson,
      'Failed to load inventory',
    );
  }


  /// Окно оборудования вместе с деревом компонентов каждой карточки
  /// (`include=components`, бэкенд `c5d685d`): полное и инкрементальное, тем
  /// же протоколом, что [getEquipmentPage]. У компонента — `uuid`,
  /// `parent_uuid`, `kind`, `name`, `position`, `is_active`, `path`; кода
  /// нет. Отключённые приходят тоже.
  ///
  /// Сервер прошлой версии отвечает 422 на первую страницу —
  /// [IncludeComponentsUnsupported].
  Future<SyncPage<EquipmentWithComponents>> getEquipmentWithComponentsPage({
    int limit = 100,
    int offset = 0,
    DateTime? updatedSince,
    DateTime? syncUntil,
    bool cursorMode = false,
    String? cursor,
  }) async {
    _guardOffline();
    if (API.jwtToken == null) {
      throw Exception('Not authenticated');
    }

    final url = Uri.parse('${API.baseUrl}/v1/company/equipment/').replace(
      queryParameters: {
        ...syncPageParams(
          limit: limit,
          offset: offset,
          updatedSince: updatedSince,
          syncUntil: syncUntil,
          cursorMode: cursorMode,
          cursor: cursor,
        ),
        'include': 'components',
      },
    );

    final response = await _client.get(
      url,
      headers: {
        'Authorization': 'Bearer ${API.jwtToken}',
      },
    ).timeout(API._readTimeout);

    if (response.statusCode == 422 && cursor != null) {
      throw const SyncCursorRejected();
    }
    if (response.statusCode == 422) {
      throw const IncludeComponentsUnsupported();
    }
    if (response.statusCode != 200 && response.statusCode != 201) {
      throw Exception('Failed to load inventory: ${response.statusCode}');
    }
    const utf8Decoder = Utf8Decoder(allowMalformed: true);
    return parseSyncPage(
      jsonDecode(utf8Decoder.convert(response.bodyBytes)),
      (json) => (
        record: InventoryRecord.fromJson(json),
        components: json['components'] is List
            ? jsonEncode(json['components'])
            : null,
      ),
      'Failed to load inventory',
    );
  }
  Future<List<InventoryRecord>> getInventoryRecords(
      {limit = 10, offset = 0}) async {
    _guardOffline();
    if (API.jwtToken == null) {
      throw Exception('Not authenticated');
    }

    final response = await _client.get(
      Uri.parse(
          '${API.baseUrl}/v1/inventory_record/list?limit=${limit}&offset=${offset}'),
      headers: {
        'Authorization': 'Bearer ${API.jwtToken}',
      },
    ).timeout(API._readTimeout);

    if (response.statusCode == 200 || response.statusCode == 201) {
      const utf8Decoder = Utf8Decoder(allowMalformed: true);
      final decodedBytes = utf8Decoder.convert(response.bodyBytes);
      final List<dynamic> data = jsonDecode(decodedBytes);
      return data.map((json) => InventoryRecord.fromJson(json)).toList();
    } else {
      throw Exception('Failed to load inventory: ${response.statusCode}');
    }
  }

  /// Состояния оборудования. [ifNoneMatch] — ETag сохранённых: не менялись —
  /// 304 без тела ([Conditional.notModified]).
  Future<Conditional<EquipmentState>> getEquipmentStates({
    String? ifNoneMatch,
  }) async {
    _guardOffline();
    if (API.jwtToken == null) {
      throw Exception('Not authenticated');
    }

    final response = await _client
        .get(
          Uri.parse('${API.baseUrl}/v1/company/equipment/states'),
          headers: _conditionalHeaders(ifNoneMatch),
        )
        .timeout(API._readTimeout);
    return _conditionalResult(
      response,
      ifNoneMatch,
      EquipmentState.fromJson,
      'Failed to load equipment states',
    );
  }

  /// Единицы наработки. [ifNoneMatch] — как у [getEquipmentStates].
  Future<Conditional<List<UsageUnit>>> getUsageUnitTypes({
    String? ifNoneMatch,
  }) async {
    _guardOffline();
    if (API.jwtToken == null) {
      throw Exception('Not authenticated');
    }

    final response = await _client
        .get(
          Uri.parse('${API.baseUrl}/v1/company/equipment/usage-unit-types'),
          headers: _conditionalHeaders(ifNoneMatch),
        )
        .timeout(API._readTimeout);
    return _conditionalResult(
      response,
      ifNoneMatch,
      (data) => [
        for (final json in data['unit_types'] as List<dynamic>)
          UsageUnit.fromJson(json),
      ],
      'Failed to load usage unit types',
    );
  }

  Future<bool> updateUsageParameter(UsageUpdate usageUpdate) async {
    _guardOffline();
    if (API.jwtToken == null) {
      throw Exception('Not authenticated');
    }

    final url = Uri.parse(
        '${API.baseUrl}/v1/company/equipment/${usageUpdate.equipmentUuid}/usage-parameters/${usageUpdate.usageParameterUuid}');

    final response = await _client
        .patch(
          url,
          headers: {
            'Authorization': 'Bearer ${API.jwtToken}',
            'Content-Type': 'application/json',
            // Только с `current_value` в теле — иначе сервер ответит 400
            // (бэкенд `81f644c`). Тело здесь именно такое.
            if (usageUpdate.eventId != null)
              'Idempotency-Key': usageUpdate.eventId!,
          },
          body: jsonEncode({'current_value': usageUpdate.usageParameterValue}),
        )
        .timeout(API._readTimeout);

    // Сперва код ответа, только потом разбор тела.
    //
    // Раньше `jsonDecode` стоял выше и был типизирован как `Map`: ответ шлюза
    // 502 с HTML-телом или JSON-массив вместо объекта давали `FormatException`
    // или `TypeError` вместо заготовленного сообщения. Для очереди наработки
    // это стало важно с тех пор, как она научилась отличать временный сбой от
    // отказа по существу: нераспознаваемое исключение классифицировать нечем.
    //
    // `_throwServerError` вместо голого `Exception` — по той же причине: он
    // выделяет 401 в `AuthExpiredException` и несёт код ответа в
    // `ServerFailureException`, по которому `isRetryableScanError` и решает,
    // повторять отправку или пометить наработку отклонённой.
    if (response.statusCode != 200 && response.statusCode != 201) {
      _throwServerError(response, 'Не удалось сохранить наработку');
    }

    try {
      final decoded = jsonDecode(response.body);
      return decoded is Map<String, dynamic> && decoded.containsKey('uuid');
    } catch (_) {
      // Успешный код, но тело не разобралось — считаем неудачей: наработка
      // останется в очереди и уйдёт следующим проходом. Так же поступает
      // `sendScan`.
      return false;
    }
  }

  /// Страница помещений **подразделений пользователя**
  /// (`/v1/company/locations/brief`): сервер отдаёт их любой клиентской роли
  /// и сам ограничивает областью — помещениями своих подразделений, а при
  /// «все подразделения» — всеми. По ним мобилка отличает своё оборудование
  /// (подразделение оборудования — подразделение его помещения).
  Future<List<String>> getMyLocationUuids({
    int limit = 100,
    int offset = 0,
  }) async {
    _guardOffline();
    if (API.jwtToken == null) {
      throw Exception('Not authenticated');
    }
    final url = Uri.parse('${API.baseUrl}/v1/company/locations/brief').replace(
      queryParameters: {'limit': '$limit', 'skip': '$offset'},
    );
    final response = await _client.get(
      url,
      headers: {'Authorization': 'Bearer ${API.jwtToken}'},
    ).timeout(API._readTimeout);
    if (response.statusCode != 200) {
      _throwServerError(response, 'Не удалось загрузить помещения');
    }
    const utf8Decoder = Utf8Decoder(allowMalformed: true);
    final data = jsonDecode(utf8Decoder.convert(response.bodyBytes));
    return [
      if (data is List)
        for (final item in data)
          if (item is Map && item['uuid'] is String) item['uuid'] as String,
    ];
  }

  /// Смена одного состояния. [idempotencyKey] — ключ нажатия (бэкенд
  /// `81f644c`): сервер принимает его только у запроса с одним `state`, без
  /// фото, — здесь именно такой.
  Future<bool> updateEquipmentState(
    String equipmentUuid,
    String state, {
    String? idempotencyKey,
  }) async {
    _guardOffline();
    if (API.jwtToken == null) {
      throw Exception('Not authenticated');
    }

    var request = http.MultipartRequest(
      'PATCH',
      Uri.parse('${API.baseUrl}/v1/company/equipment/$equipmentUuid'),
    );

    request.headers['Authorization'] = 'Bearer ${API.jwtToken}';
    request.headers['accept'] = 'application/json';
    if (idempotencyKey != null) {
      request.headers['Idempotency-Key'] = idempotencyKey;
    }
    request.fields['state'] = state;

    try {
      final response = await _client.send(request).timeout(API._readTimeout);

      final responseBody =
          await response.stream.bytesToString().timeout(API._readTimeout);

      if (response.statusCode != 200 && response.statusCode != 201) {
        throw Exception(
            'Failed to update equipment state: ${response.statusCode} - $responseBody');
      }

      return true;
    } catch (e) {
      throw Exception('Failed to update equipment state: $e');
    }
  }
}

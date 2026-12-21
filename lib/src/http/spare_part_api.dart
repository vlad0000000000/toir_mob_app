part of 'api.dart';

/// Одна страница каталога ЗИП — общая структура [SyncPage] с поддержкой
/// курсорной пагинации (`pagination=cursor`, бэкенд `188aa07`, M3) и отката на
/// `skip` для старого сервера.
typedef SparePartsPage = SyncPage<SparePart>;

extension SparePartApi on API {
  /// Справочник ЗИП. Роль «обходчик» допущена к эндпоинту на сервере.
  ///
  /// Фильтры (склад, группа номенклатуры, поиск) сервер тоже умеет, но мы их
  /// не передаём: справочник выкачивается целиком ради офлайна, а экран
  /// фильтрует локально — без сети серверные фильтры всё равно недоступны.
  Future<List<SparePart>> getSpareParts({limit = 100, offset = 0}) async {
    final page = await getSparePartsPage(limit: limit, offset: offset);
    return page.items;
  }

  /// Страница каталога ЗИП в курсорном (`pagination=cursor`) или совместимом
  /// (`skip`) режиме — для `loadSyncWindow` (M3).
  Future<SyncPage<SparePart>> getSparePartsPage({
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

    final url = Uri.parse('${API.baseUrl}/v1/company/spare_parts/').replace(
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

    if (response.statusCode == 409) {
      throw SyncBusyException(retryAfter: parseRetryAfter(response.headers));
    }
    if (response.statusCode == 422 && cursor != null) {
      throw const SyncCursorRejected();
    }
    if (isSyncWindowRejected(
      response.statusCode,
      updatedSince: updatedSince,
      cursor: cursor,
    )) {
      throw const SyncWindowRejected();
    }
    if (response.statusCode != 200 && response.statusCode != 201) {
      _throwServerError(
        response,
        'Failed to load spare parts: ${response.statusCode}',
      );
    }
    const utf8Decoder = Utf8Decoder(allowMalformed: true);
    return parseSyncPage(
      jsonDecode(utf8Decoder.convert(response.bodyBytes)),
      SparePart.fromJson,
      'Failed to load spare parts',
    );
  }

  /// Одна позиция справочника — карточка ЗИП открывается по кэшу, но остаток
  /// перечитывает с сервера: каталог выкачивается раз в минуту, а в карточке
  /// показано крупное число, которому обходчик поверит буквально.
  ///
  /// Ответ (`SparePartDetailSchema`) содержит ещё и вложенную `stock_history`,
  /// но мы её игнорируем: ленты движений в приложении нет.
  Future<SparePart> getSparePart(String uuid) async {
    _guardOffline();
    if (API.jwtToken == null) {
      throw Exception('Not authenticated');
    }

    final response = await _client.get(
      Uri.parse('${API.baseUrl}/v1/company/spare_parts/$uuid'),
      headers: {
        'Authorization': 'Bearer ${API.jwtToken}',
      },
    ).timeout(API._readTimeout);

    if (response.statusCode == 200) {
      const utf8Decoder = Utf8Decoder(allowMalformed: true);
      final decodedBytes = utf8Decoder.convert(response.bodyBytes);
      return SparePart.fromJson(jsonDecode(decodedBytes));
    }
    _throwServerError(
      response,
      'Failed to load spare part: ${response.statusCode}',
    );
  }
}

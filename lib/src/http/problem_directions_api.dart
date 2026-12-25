part of 'api.dart';

extension ProblemDirectionsApi on API {
  /// Загружает список активных направлений компании для сообщения о проблеме
  /// (`GET /v1/custom_role/problem-options`, бэкенд `04a8858`).
  ///
  /// - `200` — актуальный список и `ETag`;
  /// - `304` — список не изменился (`data == null`);
  /// - `404` / `405` — старая версия бэкенда ([ProblemDirectionsUnsupportedException]);
  /// - `403` — нет права `inspection.create` ([AccessDeniedException], не путать
  ///   со старым бэкендом!);
  /// - `401` — сессия истекла ([AuthExpiredException]).
  Future<Conditional<List<ProblemDirectionOption>>> getProblemDirectionOptions({
    String? ifNoneMatch,
  }) async {
    _guardOffline();
    if (API.jwtToken == null) {
      throw Exception('Not authenticated');
    }

    final response = await _client
        .get(
          Uri.parse('${API.baseUrl}/v1/custom_role/problem-options'),
          headers: {
            ..._conditionalHeaders(ifNoneMatch),
            'accept': 'application/json',
          },
        )
        .timeout(API._readTimeout);

    final etag = response.headers['etag'];
    if (response.statusCode == 304) {
      return Conditional<List<ProblemDirectionOption>>(
        null,
        etag ?? ifNoneMatch,
      );
    }
    if (response.statusCode == 200) {
      const utf8Decoder = Utf8Decoder(allowMalformed: true);
      final decoded = jsonDecode(utf8Decoder.convert(response.bodyBytes));
      if (decoded is! List) {
        throw Exception('Некорректный формат списка направлений');
      }
      final items = <ProblemDirectionOption>[
        for (final raw in decoded)
          if (ProblemDirectionOption.tryFromJson(raw) case final option?)
            option,
      ];
      return Conditional<List<ProblemDirectionOption>>(items, etag);
    }
    if (response.statusCode == 401) {
      throw AuthExpiredException();
    }
    if (response.statusCode == 404 || response.statusCode == 405) {
      throw ProblemDirectionsUnsupportedException(response.statusCode);
    }
    if (response.statusCode == 403) {
      const utf8Decoder = Utf8Decoder(allowMalformed: true);
      final body = utf8Decoder.convert(response.bodyBytes);
      final denied = AccessDeniedException.fromResponse(403, body);
      if (denied != null) throw denied;
      throw AccessDeniedException(
        403,
        AccessDeniedException.permissionDenied,
        _detailFromBody(body, 'Нет права на создание осмотров'),
      );
    }
    _throwServerError(
      response,
      'Не удалось загрузить направления: ${response.statusCode}',
    );
  }
}

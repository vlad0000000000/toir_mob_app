part of 'api.dart';

extension NotificationsApi on API {
  Future<NotificationSettings> getNotificationSettings() async {
    _guardOffline();
    if (API.jwtToken == null) {
      throw Exception('Not authenticated');
    }

    final response = await _client.get(
      Uri.parse('${API.baseUrl}/v1/company/notifications/mobile/settings'),
      headers: {
        'Authorization': 'Bearer ${API.jwtToken}',
      },
    ).timeout(API._readTimeout);

    if (response.statusCode == 200 || response.statusCode == 201) {
      const utf8Decoder = Utf8Decoder(allowMalformed: true);
      final decodedBytes = utf8Decoder.convert(response.bodyBytes);
      final Map<String, dynamic> data = jsonDecode(decodedBytes);
      return NotificationSettings.fromJson(data);
    } else {
      throw Exception(
          'Failed to load notification settings: ${response.statusCode}');
    }
  }

  Future<NotificationSettings> patchNotificationSettings(
      Map<String, dynamic> partial) async {
    _guardOffline();
    if (API.jwtToken == null) {
      throw Exception('Not authenticated');
    }

    final response = await _client
        .patch(
          Uri.parse('${API.baseUrl}/v1/company/notifications/mobile/settings'),
          headers: {
            'Authorization': 'Bearer ${API.jwtToken}',
            'Content-Type': 'application/json',
          },
          body: jsonEncode(partial),
        )
        .timeout(API._readTimeout);

    if (response.statusCode == 200 || response.statusCode == 201) {
      const utf8Decoder = Utf8Decoder(allowMalformed: true);
      final decodedBytes = utf8Decoder.convert(response.bodyBytes);
      final Map<String, dynamic> data = jsonDecode(decodedBytes);
      return NotificationSettings.fromJson(data);
    } else {
      throw Exception(
          'Failed to update notification settings: ${response.statusCode}');
    }
  }

  Future<NotificationListResponse> getNotifications({
    int skip = 0,
    int limit = 50,
    List<String>? notificationTypes,
    List<String>? statuses,
    String? equipmentUuid,
    String? priority,
    DateTime? createdFrom,
    DateTime? createdTo,
  }) async {
    _guardOffline();
    if (API.jwtToken == null) {
      throw Exception('Not authenticated');
    }

    final params = <String, String>{
      'skip': skip.toString(),
      'limit': limit.toString(),
    };
    if (notificationTypes != null && notificationTypes.isNotEmpty) {
      params['notification_types'] = notificationTypes.join(',');
    }
    if (statuses != null && statuses.isNotEmpty) {
      params['statuses'] = statuses.join(',');
    }
    if (equipmentUuid != null) {
      params['equipment_uuid'] = equipmentUuid;
    }
    if (priority != null) {
      params['priority'] = priority;
    }
    if (createdFrom != null) {
      params['created_from'] = createdFrom.toUtc().toIso8601String();
    }
    if (createdTo != null) {
      params['created_to'] = createdTo.toUtc().toIso8601String();
    }

    final uri = Uri.parse('${API.baseUrl}/v1/company/notifications/mobile')
        .replace(queryParameters: params);

    final response = await _client.get(
      uri,
      headers: {
        'Authorization': 'Bearer ${API.jwtToken}',
        // Зарегистрированная установка: карточек 1.0 сервер в ленту не кладёт.
        ...API.installationHeaders(),
      },
    ).timeout(API._readTimeout);

    if (response.statusCode == 200 || response.statusCode == 201) {
      const utf8Decoder = Utf8Decoder(allowMalformed: true);
      final decodedBytes = utf8Decoder.convert(response.bodyBytes);
      final Map<String, dynamic> data = jsonDecode(decodedBytes);
      return NotificationListResponse.fromJson(data);
    } else {
      throw Exception('Failed to load notifications: ${response.statusCode}');
    }
  }

  Future<int> markNotificationRead(String notificationUuid) async {
    _guardOffline();
    if (API.jwtToken == null) {
      throw Exception('Not authenticated');
    }

    final response = await _client.post(
      Uri.parse(
          '${API.baseUrl}/v1/company/notifications/mobile/$notificationUuid/read'),
      headers: {
        'Authorization': 'Bearer ${API.jwtToken}',
        ...API.installationHeaders(),
      },
    ).timeout(API._readTimeout);

    if (response.statusCode == 200 || response.statusCode == 201) {
      const utf8Decoder = Utf8Decoder(allowMalformed: true);
      final decodedBytes = utf8Decoder.convert(response.bodyBytes);
      final Map<String, dynamic> data = jsonDecode(decodedBytes);
      return (data['unread_count'] ?? 0) as int;
    }
    // С кодом ответа: по нему служба уведомлений решает, повторить
    // отметку (сбой сервера, протухший токен) или нет (уведомления больше
    // нет — 404).
    _throwServerError(response, 'Не удалось отметить уведомление прочитанным');
  }

  Future<StreamedResponseHandle> openNotificationStream() async {
    _guardOffline();
    final initialToken = API.jwtToken;
    if (initialToken == null || initialToken.isEmpty) {
      throw Exception('Not authenticated');
    }

    if (API.isServerKnownUnreachable) {
      throw const SocketException('Сервер не отвечает, попытка отложена');
    }

    final session = API.accessSession();
    final first = await _sendNotificationStreamAttempt(initialToken);
    if (first.response.statusCode == 200) {
      API.onAuthResponse?.call(200, initialToken, session);
      return first;
    }

    final firstStatus = first.response.statusCode;
    if (firstStatus == 401) {
      first.close();
      final refresher = API.tokenRefresher;
      if (refresher == null) {
        API.onAuthResponse?.call(401, initialToken, session);
        throw AuthExpiredException();
      }
      final outcome = await refresher.freshToken(
        initialToken,
        session: session,
      );
      switch (outcome) {
        case RefreshUnavailable():
          throw const RefreshUnavailableException();
        case RefreshRejected():
          API.onAuthResponse?.call(401, initialToken, session);
          throw AuthExpiredException();
        case RefreshSessionChanged():
          throw AuthExpiredException();
        case RefreshedToken(:final token):
          final second = await _sendNotificationStreamAttempt(token);
          if (second.response.statusCode == 200) {
            API.onAuthResponse?.call(200, token, session);
            return second;
          }
          final secondStatus = second.response.statusCode;
          second.close();
          if (secondStatus == 401) {
            API.onAuthResponse?.call(401, token, session);
            throw AuthExpiredException();
          }
          throw ServerFailureException(
            secondStatus,
            'Failed to open stream: $secondStatus',
          );
      }
    }

    first.close();
    throw ServerFailureException(
      firstStatus,
      'Failed to open stream: $firstStatus',
    );
  }

  Future<StreamedResponseHandle> _sendNotificationStreamAttempt(
    String token,
  ) async {
    final request = http.Request(
      'GET',
      Uri.parse('${API.baseUrl}/v1/company/notifications/mobile/stream'),
    );
    request.headers['Authorization'] = 'Bearer $token';
    request.headers['Accept'] = 'text/event-stream';
    request.headers['Cache-Control'] = 'no-cache';
    // С заголовком установки поток шлёт сигналы `announcements_changed` и
    // `mobile_support_changed` вместо обновления карточек 1.0.
    request.headers.addAll(API.installationHeaders());

    // Поток живёт долго и закрывается своим `StreamedResponseHandle`, поэтому
    // общий клиент ему не подходит — закрытие ручки убило бы и остальные
    // запросы. Но клиент берём тот же по настройкам: попытка соединения
    // сдаётся за три секунды, а не висит до таймаута.
    final client = _newIoClient();
    final http.StreamedResponse response;
    try {
      response = await client.send(request).timeout(API._readTimeout);
    } catch (error) {
      if (isOfflineError(error)) API.markServerUnreachable();
      client.close();
      rethrow;
    }
    API.markServerReachable();
    return StreamedResponseHandle(client: client, response: response);
  }
}

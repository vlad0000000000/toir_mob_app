part of 'api.dart';

/// Заголовки и тело `DELETE /v1/auth/logout/` (бэкенд `8b547e8`): сервер
/// отзывает сессию по `refresh_token` из тела или по Bearer access-токену —
/// шлём оба, что есть. `null` — нет ни одного, отзывать нечем.
({Map<String, String> headers, String? body})? logoutRequest({
  String? refreshToken,
  String? accessToken,
}) {
  final refresh = (refreshToken ?? '').isEmpty ? null : refreshToken;
  final access = (accessToken ?? '').isEmpty ? null : accessToken;
  if (refresh == null && access == null) return null;
  return (
    headers: {
      if (refresh != null) 'Content-Type': 'application/json',
      if (access != null) 'Authorization': 'Bearer $access',
    },
    body: refresh == null ? null : jsonEncode({'refresh_token': refresh}),
  );
}

extension AuthApi on API {
  Future<User> me(String meJWTToken) async {
    _guardOffline();
    final response = await _client.get(
      Uri.parse('${API.baseUrl}/v1/user/me'),
      headers: {
        'Authorization': 'Bearer $meJWTToken',
      },
    ).timeout(API._readTimeout);

    if (response.statusCode == 200 || response.statusCode == 201) {
      const utf8Decoder = Utf8Decoder(allowMalformed: true);
      final decodedBytes = utf8Decoder.convert(response.bodyBytes);
      final Map<String, dynamic> data = jsonDecode(decodedBytes);
      final serverUsername = (data['username'] as String? ?? '').trim();
      User user = User(role: '', username: serverUsername);
      // Профиль — только от сервера с ролями доступа: у него в ответе есть
      // `access_scope`. Сервер прошлой версии этих полей не знает, и разбор
      // такого ответа дал бы «нет компании, нет роли» — обходчика не пустили
      // бы вовсе. Профиль тогда неизвестен (`null`), и приложение работает,
      // как до ролей: ничего не запирает, решает сервер.
      final profile = AccessProfile.fromServer(data);
      user.accessProfile = profile;
      user.companyFlags = CompanyFlags.fromMe(data);
      final scope = data['access_scope'];
      if (scope is Map && scope['company_id'] != null) {
        user.companyId = '${scope['company_id']}';
      }
      // Поля совместимости бэкенд отдаёт как `null`, когда у роли нет
      // направления. Раньше они читались как обязательные: `null` в поле
      // `int` — это `TypeError`, а не `Exception`, мимо всех веток разбора
      // входа, и обходчик без направления видел «не удалось войти».
      user.effectiveRole = data['effective_role'] as String? ?? '';
      user.customRoleId = data['custom_role_id'] as int? ?? -1;
      user.uuid = data['uuid'] as String? ?? '';
      return user;
    }
    // Отказ — через общий разбор: 401 отдельно, у прочих код ответа. По нему
    // вход отличает «сервер ответил отказом» (пускать по локальной записи
    // нельзя) от «сервер не дошёл» (можно).
    _throwServerError(response, 'Не удалось получить данные пользователя');
  }

  Future<Company> getCompany() async {
    _guardOffline();
    if (API.jwtToken == null) {
      throw Exception('Not authenticated');
    }

    final response = await _client.get(
      Uri.parse('${API.baseUrl}/v1/company/me'),
      headers: {
        'Authorization': 'Bearer ${API.jwtToken}',
      },
    ).timeout(API._readTimeout);

    if (response.statusCode == 200 || response.statusCode == 201) {
      const utf8Decoder = Utf8Decoder(allowMalformed: true);
      final decodedBytes = utf8Decoder.convert(response.bodyBytes);
      final Map<String, dynamic> data = jsonDecode(decodedBytes);
      return Company.fromJson(data);
    } else {
      throw Exception('Failed to load company: ${response.statusCode}');
    }
  }

  /// Обменивает [refreshToken] на новую пару токенов (`POST /v1/auth/refresh`).
  ///
  /// `null` — окончательный отказ сервера: 401 «Invalid refresh token» (токен
  /// не подходит), 401 `user_inactive` (учётка отключена), прочие 4xx.
  /// Временный сбой — исключение: обрыв, таймаут, 5xx, 408, 429, неразборчивый
  /// ответ;
  /// [TokenRefresher] тогда сохраняет сессию (`RefreshUnavailable`). Сам этот
  /// запрос обмен не запускает (`shouldRefreshOn401`).
  Future<TokenPair?> refreshTokens(String refreshToken) async {
    _guardOffline();
    final response = await _client
        .post(
          Uri.parse('${API.baseUrl}/v1/auth/refresh'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({'refresh_token': refreshToken}),
        )
        .timeout(API._readTimeout);
    final code = response.statusCode;
    // 408 и 429 — «попробуйте позже», а не отказ в токене.
    if (code >= 400 && code < 500 && code != 408 && code != 429) return null;
    if (code != 200) throw Exception('Refresh failed: $code');
    final data = jsonDecode(utf8.decode(response.bodyBytes));
    final access = data is Map ? data['access_token'] : null;
    final refresh = data is Map ? data['refresh_token'] : null;
    if (access is! String || access.isEmpty) {
      throw const FormatException('Refresh response without access_token');
    }
    if (refresh is! String || refresh.isEmpty) {
      throw const FormatException('Refresh response without refresh_token');
    }
    return TokenPair(access: access, refresh: refresh);
  }

  /// Отзывает сессию на сервере (`DELETE /v1/auth/logout/`, бэкенд
  /// `8b547e8`): после неё ни [refreshToken], ни [accessToken] не примут.
  /// Повтор безопасен, на неизвестный токен сервер тоже отвечает 204.
  ///
  /// Ошибки бросает как есть — глушит вызывающий: выход не должен зависеть
  /// от сети ([signOut] шлёт запрос фоном). Без обоих токенов — ничего.
  Future<void> revokeSession({String? refreshToken, String? accessToken}) async {
    final request = logoutRequest(
      refreshToken: refreshToken,
      accessToken: accessToken,
    );
    if (request == null) return;
    _guardOffline();
    final response = await _client
        .delete(
          Uri.parse('${API.baseUrl}/v1/auth/logout/'),
          headers: request.headers,
          body: request.body,
        )
        .timeout(API._readTimeout);
    if (response.statusCode != 204 && response.statusCode != 200) {
      throw Exception('Logout failed: ${response.statusCode}');
    }
  }

  Future<User> login(String username, String password) async {
    try {
      _guardOffline();
      final response = await _client
          .post(
            Uri.parse('${API.baseUrl}/v1/auth/login'),
            headers: {
              'Content-Type': 'application/json',
            },
            body: jsonEncode({
              'username': username,
              'password': password,
            }),
          )
          .timeout(API._readTimeout);

      if (response.statusCode == 200) {
        final Map<String, dynamic> responseData = jsonDecode(response.body);
        // Сервер пускает на вход и при истёкшем тарифе — токены выдаёт, а
        // состояние доступа кладёт рядом. Работать при нём нельзя: следующий
        // же запрос получит 403. Не пускаем сразу, с понятной причиной.
        final accessState = responseData['access_state'];
        if (accessState is String &&
            SubscriptionBlockedException.blockedStates.contains(accessState)) {
          throw SubscriptionBlockedException(accessState);
        }
        User user = User(role: responseData['role'], username: username);
        user.password = password;
        user.JWTToken = responseData['access_token'];
        user.refreshToken = responseData['refresh_token'] as String?;
        return user;
      } else if (response.statusCode == 401 || response.statusCode == 403) {
        throw InvalidCredentialsException();
      } else {
        throw Exception('Failed to login: ${response.statusCode}');
      }
    } on InvalidCredentialsException {
      rethrow;
    } on NoConnectionException {
      rethrow;
    } on SubscriptionBlockedException {
      rethrow;
    } catch (e) {
      // Разбор обрыва связи здесь был выписан вручную тремя ветками подряд и
      // не знал про `ClientException` — вход без сервера падал не в «нет
      // связи», а в общий «не удалось войти». Признак теперь общий на всё
      // приложение.
      if (isOfflineError(e)) throw NoConnectionException();
      throw Exception('Failed to login: $e');
    }
  }
}

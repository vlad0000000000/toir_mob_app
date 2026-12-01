import 'dart:convert';

/// Субъект (`sub`) JWT [token] — постоянный идентификатор пользователя на
/// сервере (`users.id`, бэкенд `security/sessions.py`). Логин и пароль можно
/// поменять или отдать другому сотруднику, `sub` — нет.
///
/// Подпись не проверяется: токен взят из своей же локальной записи или из
/// ответа на вход, и нужен только для сравнения двух токенов одного сервера.
/// Не разбирается — `null`.
String? jwtSubject(String? token) {
  final parts = (token ?? '').split('.');
  if (parts.length != 3) return null;
  try {
    final payload = jsonDecode(
      utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))),
    );
    if (payload is! Map) return null;
    final sub = payload['sub'];
    if (sub == null) return null;
    final value = '$sub'.trim();
    return value.isEmpty ? null : value;
  } catch (_) {
    return null;
  }
}

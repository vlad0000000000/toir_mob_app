import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:http_parser/http_parser.dart';
import 'package:logging/logging.dart';
import '../../src/model/usage_update.dart';
import '../../global_state.dart';
import '../../strings.dart';
import '../../src/model/access_profile.dart';
import '../../src/model/company.dart';
import '../../src/model/component_target.dart';
import '../../src/model/consumption_norm.dart';
import '../../src/model/inventory_record.dart';
import '../../src/model/mobile_build.dart';
import '../../src/model/notification.dart';
import '../../src/model/notification_settings.dart';
import '../../src/model/periodicity_rule.dart';
import '../../src/model/ppr.dart';
import '../../src/model/problem_direction_option.dart';
import '../../src/model/repair.dart';
import '../../src/model/repair_history.dart';
import '../../src/model/unfinished_repair_hint.dart';
import '../../src/model/scan.dart';
import '../../src/model/spare_part.dart';
import '../../src/model/task.dart';
import '../../src/model/typical_problem.dart';
import '../../src/model/usage_unit.dart';
import '../../src/model/user.dart';
import '../../src/model/equipment_state.dart';
import '../../src/model/periodic_task_request.dart';
import '../exceptions/app_exceptions.dart';
import '../qr/inspection_snapshot.dart';
import '../repairs/repair_edit_base.dart';
import '../utils/offline_error.dart';
import '../utils/photo_validation.dart';
import 'token_refresher.dart';

part 'sync_page.dart';
part 'auth_api.dart';
part 'equipment_api.dart';
part 'task_api.dart';
part 'scan_api.dart';
part 'notifications_api.dart';
part 'spare_part_api.dart';
part 'repair_api.dart';
part 'ppr_api.dart';
part 'mobile_api.dart';
part 'announcements_api.dart';
part 'conditional.dart';
part 'problem_directions_api.dart';

/// Журнал сетевого слоя.
///
/// Пишет только о том, что иначе исчезло бы бесследно, — сейчас это неразбор
/// снимка перед отправкой. Уровень `severe`: в релизной сборке
/// `Logger.root.level` поднят до `Level.WARNING` (`main.dart`), а именно эти
/// сообщения нужны, когда фотография не доехала до администратора.
final _apiLog = Logger('API');

/// Соединение, которое живёт дольше одного запроса и сдаётся быстро.
///
/// Раньше каждый вызов шёл через top-level `http.get/post/...`, а они на каждый
/// запрос поднимают собственный `IOClient` и закрывают его после ответа. Из
/// этого следовали две беды: TCP- и TLS-рукопожатие заново на каждый запрос —
/// и, главное, некуда было поставить `connectionTimeout`. Когда сеть есть, а
/// сервера нет, SYN уходит в пустоту, ошибки не приходит, ОС молча ретраит — и
/// запрос висел до `.timeout()` на самом верху, то есть все 15 секунд. Теперь
/// попытка соединения сдаётся за три.
http.Client _newIoClient() => IOClient(
      HttpClient()
        ..connectionTimeout = const Duration(seconds: 3)
        ..idleTimeout = const Duration(seconds: 20),
    );

/// Клиент обычных запросов: помнит, что сервер только что не отозвался.
///
/// **Через него обязаны идти все запросы приложения.** Top-level `http.get`,
/// `http.post` и им подобные в методах API не место: они поднимают свой
/// клиент, мимо трёхсекундного `connectionTimeout`, и — главное — мимо отметки
/// о недоступности. Пять таких вызовов пережили переход на общий клиент
/// (создание, правка и взятие ремонта, создание заявки, вход) и вели себя
/// заметно: успешный запрос мимо обёртки не снимал отметку, и очередь осмотров
/// ещё полминуты отказывала «по памяти» после того, как сервер уже ответил.
final http.Client _client = _OfflineAwareClient(_newIoClient());

/// Клиент пинга живости. Окно недоступности он обязан игнорировать — иначе
/// выйти из окна было бы нечем.
final http.Client _probeClient = _newIoClient();

/// Обёртка, через которую проходят все запросы приложения.
///
/// Одно место вместо тридцати: отметка о недоступности ставится и снимается
/// здесь, а не в каждом методе API, и заодно накрывает multipart-загрузки,
/// которые идут мимо `get`/`post`.
class _OfflineAwareClient extends http.BaseClient {
  final http.Client _inner;

  _OfflineAwareClient(this._inner);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest original) async {
    if (API.isServerKnownUnreachable) {
      // Тип тот же, что при реальном обрыве: вызывающий код уже кладёт данные
      // в очередь именно по нему, отдельная ветка не нужна.
      throw const SocketException('Сервер не отвечает, попытка отложена');
    }
    // Сессия — на момент отправки, не ответа: ответ может прийти уже после
    // выхода и нового входа, с тем же токеном.
    final session = API.accessSession();
    // На 401 запрос один раз повторяется с обменянным токеном
    // ([sendWithTokenRefresh]); дальше всё — по запросу, получившему ответ.
    final (response, request) = await sendWithTokenRefresh(
      await replayableRequest(original),
      send: _sendOnce,
      refresher: API.tokenRefresher,
      session: session,
    );
    // Принял ли сервер токен — по каждому ответу, а не только в очередях:
    // иначе синхронизация молча падала бы на 401, и «Сессия истекла» не
    // загоралась, пока отправлять нечего (`raisesAuthExpired`).
    API.onAuthResponse?.call(
      response.statusCode,
      _requestToken(request),
      session,
    );
    // Версия доступа приходит заголовком на каждом ответе, и на отказах тоже.
    // Поменялась — администратор изменил роль, права, направление или
    // подразделения: сервер уже отвечает по-новому, и приложение узнаёт об
    // этом с первого же запроса, а не через минуту фоновой синхронизации.
    final accessVersion = response.headers['x-access-version'];
    if (accessVersion != null && accessVersion.isNotEmpty) {
      API.onAccessVersion?.call(accessVersion, _requestToken(request), session);
    }
    if (response.statusCode != 403) return response;
    // Закрытый доступ — истёк тариф, роль сняли или отключили — приходит 403
    // на **любой** запрос. Ловим его здесь, в одном месте, а не в каждом из
    // тридцати методов API. 403 редок, так
    // что прочитать тело заранее дёшево; не наш отказ — отдаём тело дальше
    // нетронутым, вызывающий разберёт его как раньше.
    final bytes = await response.stream.toBytes();
    final blocked = AccessBlockedException.fromResponse(
      response.statusCode,
      utf8.decode(bytes, allowMalformed: true),
    );
    if (blocked != null) {
      // Токен и сессия — того запроса, на который пришёл ответ, а не
      // текущие: ответ мог запоздать и прийти уже в следующей сессии — того
      // же обходчика с тем же токеном или другого.
      API.onAccessBlocked?.call(blocked, _requestToken(request), session);
      throw blocked;
    }
    return http.StreamedResponse(
      Stream.value(bytes),
      response.statusCode,
      contentLength: bytes.length,
      request: response.request,
      headers: response.headers,
      isRedirect: response.isRedirect,
      persistentConnection: response.persistentConnection,
      reasonPhrase: response.reasonPhrase,
    );
  }

  /// Одна отправка: отметка о недоступности ставится и снимается здесь, в
  /// том числе на повторе после обмена токена.
  Future<http.StreamedResponse> _sendOnce(http.BaseRequest request) async {
    if (API.isServerKnownUnreachable) {
      throw const SocketException('Сервер не отвечает, попытка отложена');
    }
    try {
      final response = await _inner.send(request);
      API.markServerReachable();
      return response;
    } catch (error) {
      if (isOfflineError(error)) API.markServerUnreachable();
      rethrow;
    }
  }

  /// JWT, с которым ушёл запрос. `null` — запрос без токена (сам вход).
  static String? _requestToken(http.BaseRequest request) =>
      bearerToken(request);
}

/// Тонкое ядро HTTP-клиента. Методы по доменам вынесены в part-файлы
/// (auth/equipment/task/scan/notifications/spare_part/repair) как extension на [API];
/// вызовы остаются прежними — `api.login(...)`, `api.sendScan(...)` и т.д.
class API {
  /// Базовый адрес бэкенда **без** завершающего слеша.
  ///
  /// Слеш срезаем намеренно: все методы склеивают путь как `'$baseUrl/v1/...'`,
  /// и если он останется, получится `https://host//v1/...`. Бэкенд на двойной
  /// слеш отвечает 404 — то есть отваливается вообще всё, включая `isAlive()`,
  /// и приложение показывает «нет соединения», хотя сервер жив и сеть в
  /// порядке. Диагностируется это плохо, а опечатка в `.env` стоит одного
  /// символа, поэтому чиним на входе, а не в каждом методе.
  static String baseUrl = _normalizeBaseUrl(dotenv.env["API_ENDPOINT"]!);

  static String _normalizeBaseUrl(String value) {
    var result = value.trim();
    while (result.endsWith('/')) {
      result = result.substring(0, result.length - 1);
    }
    return result;
  }

  /// Basic Auth для `/docs` — запасного пинга старого сервера ([isAlive]).
  /// Сервер эти значения не проверяет. Ключи `.env` больше не обязательны:
  /// без них приложение запускается, а когда бэкенд с `/v1/system/ping`
  /// разъедется везде, запасной пинг и эти поля можно убрать.
  static String username = dotenv.env["API_USER"] ?? '';
  static String password = dotenv.env["API_PASSWORD"] ?? '';
  static String basicAuth =
      'Basic ' + base64.encode(utf8.encode('$username:$password'));

  static String? get jwtToken {
    if (GlobalState.authUser == null) {
      return null;
    }
    return GlobalState.authUser!.JWTToken;
  }

  /// Сообщает о закрытом доступе (тариф, роль), замеченном на любом запросе.
  ///
  /// Ставит `main.dart` — там есть и хранилище, и роутер: обходчика выводят
  /// на экран входа. Сам `API` о них знать не должен.
  ///
  /// [requestToken] — токен запроса, получившего отказ (`null` — запрос без
  /// токена, сам вход), [requestSession] — номер сессии входа на момент
  /// отправки ([accessSession]): по ним отличают свою сессию от запоздавшего
  /// ответа прошлой. Одного токена мало — у повторного входа он может
  /// совпасть с прежним.
  static void Function(
    AccessBlockedException blocked,
    String? requestToken,
    int requestSession,
  )? onAccessBlocked;

  /// Сообщает версию доступа (`X-Access-Version`) с ответа на запрос с
  /// токеном [requestToken], отправленный в сессии [requestSession]. Ставит
  /// `main.dart`; сравнивает с профилем и перечитывает доступ
  /// `DataProvider.handleAccessVersion`.
  static void Function(
    String accessVersion,
    String? requestToken,
    int requestSession,
  )? onAccessVersion;

  /// Сообщает код ответа на запрос с токеном [requestToken], отправленный в
  /// сессии [requestSession], — на **каждом** ответе общего клиента. Ставит
  /// `main.dart`: по 401 `DataProvider.handleAuthResponse` поднимает «Сессия
  /// истекла» (снимает её только новый вход).
  static void Function(
    int statusCode,
    String? requestToken,
    int requestSession,
  )? onAuthResponse;

  /// Обмен `refresh_token` при 401 ([TokenRefresher]). Ставит `main.dart`;
  /// без него 401 сразу ведёт в «Сессия истекла», как раньше.
  static TokenRefresher? tokenRefresher;

  /// Номер текущей сессии входа (`DataProvider.startAccessSession`).
  /// Общий клиент запоминает его при отправке запроса и передаёт в
  /// [onAccessBlocked] и [onAccessVersion]. Ставит `main.dart`; без него —
  /// всегда 0, и сессии различаются только по токену.
  static int Function() accessSession = _noAccessSession;

  static int _noAccessSession() => 0;

  /// Заголовок установки приложения (бэкенд `81f644c`).
  static const String installationHeader = 'X-Mobile-Installation-ID';

  /// UUID установки для заголовка [installationHeader] — только когда она
  /// зарегистрирована в текущем аккаунте (`DataProvider.installationHeaderId`).
  /// Ставит `main.dart`; без него заголовка нет, и сервер считает клиента
  /// «Версией 1.0».
  static String? Function() installationId = _noInstallation;

  static String? _noInstallation() => null;

  /// Заголовок установки для запросов ленты уведомлений, SSE и служебных
  /// методов. Пусто — установка ещё не зарегистрирована: без заголовка сервер
  /// отдаёт объявления карточками 1.0, а не теряет их.
  static Map<String, String> installationHeaders() {
    final id = installationId();
    return id == null ? const {} : {installationHeader: id};
  }

  /// Сервер ответил 426 — работа версии ограничена ([WorkBlockedException]).
  /// Ставит `main.dart`: перечитать статус поддержки.
  static void Function()? onWorkBlocked;

  /// Формат конфликтов `PATCH` осмотра: `2` — пропущенный экземпляр кодом
  /// `inspection_missed` (бэкенд `811c4dc`).
  static const String inspectionConflictFormatHeader =
      'X-Inspection-Conflict-Format';

  /// Заголовок фактического номера установленной сборки (бэкенд `811c4dc`).
  static const String buildHeader = 'X-Mobile-Build-Number';

  /// UUID установки **без** оглядки на регистрацию — для рабочих запросов
  /// ([workHeaders]). Ставит `main.dart`.
  static String? Function() rawInstallationId = _noInstallation;

  /// Номер установленной сборки (`MobileBuild.known`). Ставит `main.dart`.
  static int? Function() installedBuild = _noBuild;

  static int? _noBuild() => null;

  /// Заголовки установки и сборки для запросов, на которых сервер проверяет
  /// ручное ограничение работы версии (`require_mobile_work`, бэкенд
  /// `811c4dc`): плановые задачи и взятие ремонта.
  ///
  /// UUID — даже до регистрации. Без заголовка сервер считает обходчика,
  /// заходившего когда-то с 1.0, «Версией 1.0» и при её ограничении отвечает
  /// 426. Незарегистрированную установку или другую сборку (только что
  /// обновили приложение) он не ограничивает. Карточки 1.0 в ленте от этого
  /// заголовка не зависят: лента получает его только после регистрации
  /// ([installationHeaders]).
  static Map<String, String> workHeaders() {
    final id = rawInstallationId();
    final build = installedBuild();
    return {
      if (id != null) installationHeader: id,
      if (id != null && build != null) buildHeader: '$build',
    };
  }

  // Таймауты сетевых запросов
  static const Duration _readTimeout =
      Duration(seconds: 8); // GET и мелкие записи + login
  static const Duration _uploadTimeout =
      Duration(seconds: 60); // multipart с фото
  static const Duration _aliveTimeout =
      Duration(seconds: 5); // ping живости isAlive

  /// Отладочный параметр: при `true` все сетевые запросы имитируют
  /// отсутствие интернета — `isAlive()` возвращает `false`, а остальные
  /// методы бросают [SocketException], как при реальном обрыве связи.
  /// Включается из кода/дебаггера: `API.simulateOffline = true;`.
  static bool simulateOffline = false;

  /// Сколько держим отметку «сервер не отвечает», не трогая сеть.
  ///
  /// Тридцать секунд — компромисс: за это время обходчик успевает сделать
  /// несколько действий подряд, и ни одно из них не упирается в ожидание
  /// соединения, а вернувшуюся связь замечает пинг живости (он окно
  /// игнорирует) или первый запрос после истечения окна.
  static const Duration offlineWindow = Duration(seconds: 30);

  static DateTime? _unreachableUntil;

  /// Сервер только что не отозвался, и ходить в сеть пока незачем.
  ///
  /// Это ответ на «почему офлайн так долго»: без такой отметки каждое
  /// следующее действие заново открывало соединение к недоступному серверу и
  /// ждало таймаута. Здесь отказ выдаётся мгновенно и того же вида, что при
  /// реальном обрыве, — очередь и экраны уже умеют его разбирать.
  static bool get isServerKnownUnreachable {
    final until = _unreachableUntil;
    if (until == null) return false;
    if (DateTime.now().isBefore(until)) return true;
    _unreachableUntil = null;
    return false;
  }

  /// Запрос не доехал до сервера — закрываем сеть на [offlineWindow].
  static void markServerUnreachable() {
    _unreachableUntil = DateTime.now().add(offlineWindow);
  }

  /// Сервер ответил (включая пинг живости). Ставит `main.dart`, чтобы
  /// повторить отложенную регистрацию сборки после старта в офлайне.
  static void Function()? onServerReachable;

  /// Сервер ответил — неважно чем: связь есть, окно снимаем.
  static void markServerReachable() {
    _unreachableUntil = null;
    GlobalState.invalidateConnectionCache();
    onServerReachable?.call();
  }

  /// Забыть отметку недоступности перед действием, которое обходчик запустил
  /// сам: вход, «Синхронизировать данные», «Повторить».
  ///
  /// Он мог только что подключиться к сети, и отвечать ему мгновенным «связи
  /// нет» по памяти полуминутной давности нельзя — на явное действие
  /// приложение обязано честно сходить в сеть.
  static void retryConnectionNow() {
    _unreachableUntil = null;
    GlobalState.invalidateConnectionCache();
  }

  /// Бросает [SocketException], если включена имитация офлайна.
  void _guardOffline() {
    if (simulateOffline) {
      throw const SocketException(
          'Имитация отсутствия интернета (API.simulateOffline)');
    }
  }

  /// Дешёвый пинг живости — единственный способ выйти из окна недоступности,
  /// поэтому идёт мимо него, через [_probeClient]. Ответ сервера снимает окно
  /// сразу: остальные запросы после этого не ждут его истечения.
  ///
  /// Пингуем `GET /v1/system/ping` — ручку, которую сервер держит ровно для
  /// этого: без базы и без авторизации. Раньше пинг шёл на `/docs` —
  /// страницу Swagger, которую на боевом сервере вправе выключить, и тогда
  /// приложение решило бы, что сервера нет, при живом сервере.
  ///
  /// 404 на ping — сервер старой версии, ручки у него ещё нет: тогда прежний
  /// пинг `/docs`. Иначе обновлённое приложение на старом сервере навсегда
  /// считало бы себя офлайн.
  Future<bool> isAlive() async {
    if (simulateOffline) return false;
    try {
      var response = await _probeClient
          .get(Uri.parse('$baseUrl/v1/system/ping'))
          .timeout(_aliveTimeout);
      if (response.statusCode == 404) {
        response = await _probeClient.get(
          Uri.parse('$baseUrl/docs'),
          headers: {'Authorization': basicAuth},
        ).timeout(_aliveTimeout);
      }

      markServerReachable();
      return response.statusCode == 200 || response.statusCode == 201;
    } on Exception catch (error) {
      if (isOfflineError(error)) markServerUnreachable();
      return false;
    }
  }
}

/// Бросает подходящее исключение по неуспешному ответу.
///
/// 401 выделен в отдельный тип: очередь отправки работает в фоне, и разница
/// между «сервер отказал по существу» и «протух токен» для неё
/// принципиальна — во втором случае данные не виноваты и терять их нельзя.
Never _throwServerError(http.Response response, String fallback) {
  if (response.statusCode == 401) {
    throw AuthExpiredException();
  }
  // Работа версии ограничена (бэкенд `811c4dc`) — статус поддержки
  // перечитываем сразу, не дожидаясь сигнала: плашка появится вместе с
  // отказом.
  if (response.statusCode == WorkBlockedException.status) {
    API.onWorkBlocked?.call();
    throw WorkBlockedException(
      _serverDetail(response, MobileSupportStrings.workBlockedShort),
    );
  }
  // Запись изменилась после взятого ETag (`If-Match`, бэкенд `d22727e`) —
  // с актуальным состоянием, чтобы показать его обходчику.
  final stale = StaleRevisionException.fromResponse(
    response.statusCode,
    const Utf8Decoder(allowMalformed: true).convert(response.bodyBytes),
    headers: response.headers,
  );
  if (stale != null) throw stale;
  // Отказ по модели доступа — с машинным кодом: «нет права» поправимо, «уже
  // взял другой» окончательно, и очередь обязана их различать.
  const utf8Decoder = Utf8Decoder(allowMalformed: true);
  final body = utf8Decoder.convert(response.bodyBytes);
  // Ремонт ушёл из «Открыт» — не права, а состояние: свой разбор в очереди.
  final notOpen = RepairNotOpenException.fromResponse(
    response.statusCode,
    body,
  );
  if (notOpen != null) throw notOpen;
  final denied = AccessDeniedException.fromResponse(response.statusCode, body);
  if (denied != null) throw denied;
  // Код ответа тащим дальше: по нему очередь отличает отказ по существу от
  // временного сбоя сервера и решает, повторять отправку или нет.
  throw ServerFailureException(
    response.statusCode,
    _serverDetail(response, fallback),
    errorCode: serverErrorCode(body),
  );
}

/// Достаёт человекочитаемое сообщение из ответа сервера.
///
/// Бэкенд отдаёт осмысленный русский текст в поле `detail` («Оборудование уже
/// в ремонте», «Обходчик может редактировать только открытый ремонт»). Его и
/// показываем обходчику, а код ответа оставляем на случай, когда разобрать
/// тело не удалось.
String _serverDetail(http.Response response, String fallback) {
  const utf8Decoder = Utf8Decoder(allowMalformed: true);
  return _detailFromBody(utf8Decoder.convert(response.bodyBytes), fallback);
}

/// То же самое для уже прочитанного тела — multipart-ответы приходят
/// строкой из `StreamedResponse`, а не как [http.Response].
@visibleForTesting
String parseServerErrorDetail(String body, String fallback) =>
    _detailFromBody(body, fallback);

String _detailFromBody(String body, String fallback) {
  try {
    final data = jsonDecode(body);
    if (data is Map && data['detail'] is String) {
      final detail = data['detail'] as String;
      if (detail.trim().isNotEmpty) return detail;
    }
    // Новые отказы (бэкенд `81f644c`) — объектом: `{"detail": {"code",
    // "message"}}`. Раньше такой ответ давал запасной текст.
    if (data is Map && data['detail'] is Map) {
      final message = (data['detail'] as Map)['message'];
      if (message is String && message.trim().isNotEmpty) return message;
    }
    // Стандартные ошибки валидации FastAPI/Pydantic (422) приходят списком:
    // `{"detail": [{"loc": ["body", "description"], "msg": "..."}]}`.
    if (data is Map && data['detail'] is List) {
      final formatted = _formatValidationDetails(data['detail'] as List);
      if (formatted != null) return formatted;
    }
  } catch (_) {
    // Тело не JSON или без detail — покажем запасной текст.
  }
  return fallback;
}

String? _formatValidationDetails(List<dynamic> items) {
  for (final item in items) {
    if (item is! Map) continue;
    final rawMsg = item['msg'];
    if (rawMsg is! String || rawMsg.trim().isEmpty) continue;
    var msg = rawMsg.trim();
    const valueErrorPrefix = 'Value error, ';
    if (msg.startsWith(valueErrorPrefix)) {
      msg = msg.substring(valueErrorPrefix.length).trim();
    }
    final loc = item['loc'];
    String? field;
    if (loc is List && loc.isNotEmpty) {
      final parts = [
        for (final part in loc)
          if (part != null &&
              part != 'body' &&
              part != 'query' &&
              part != 'path')
            '$part',
      ];
      if (parts.isNotEmpty) {
        field = parts.last;
      }
    }
    return _humanizeValidationFieldError(field, msg);
  }
  return null;
}

String _humanizeValidationFieldError(String? field, String msg) {
  final lower = msg.toLowerCase();
  if (lower.contains('at most 500 characters')) {
    return 'Описание слишком длинное — не более 500 символов';
  }
  if (lower.contains('at most 2000 characters')) {
    return 'Комментарий слишком длинный — не более 2000 символов';
  }
  if (lower.contains('decimal_places') ||
      lower.contains('decimal places') ||
      lower.contains('max_digits') ||
      lower.contains('too many digits')) {
    return 'Некорректное числовое значение (проверьте разрядность и знаки после запятой)';
  }
  if (lower.contains('greater than or equal to 0')) {
    return 'Значение не может быть отрицательным';
  }
  if (lower.contains('field required')) {
    return field == null
        ? 'Не заполнено обязательное поле'
        : 'Не заполнено обязательное поле ($field)';
  }
  return field == null ? msg : '$field: $msg';
}

class StreamedResponseHandle {
  final http.Client client;
  final http.StreamedResponse response;

  StreamedResponseHandle({required this.client, required this.response});

  void close() {
    try {
      client.close();
    } catch (_) {}
  }
}

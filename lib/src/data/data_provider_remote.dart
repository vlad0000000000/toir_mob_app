part of 'data_provider.dart';

/// Предохранитель постраничных загрузок.
///
/// Все циклы ниже выходят по неполной странице. Если сервер начнёт отдавать
/// ровно `limit` записей на каждый запрос — например перестанет учитывать
/// `skip` из-за ошибки в фильтрах, — выхода не будет: цикл продолжит копить
/// ответы в памяти, пока приложение не убьют, и со стороны это выглядит как
/// бесконечная синхронизация без единой ошибки в логе.
///
/// Порог заведомо выше любого реального справочника: он не ограничивает
/// загрузку, а только не даёт зациклиться.
const int _maxPagedItems = 100000;

/// Обрывает загрузку **ошибкой**, если порог достигнут.
///
/// Именно ошибкой, а не тихой остановкой цикла: раньше он просто выходил, и
/// неполная выгрузка дальше записывалась как полная — справочник целиком
/// заменялся урезанным, а у инкрементальных ещё и сдвигалась граница окна,
/// так что недогруженное не пришло бы уже никогда. Ошибку ловит вызывающий
/// `sync*` — и тогда не пишет ничего: остаётся прошлый снимок и прежняя
/// граница, следующий проход повторит окно. Пишет в лог: молчаливый обрыв
/// загрузки диагностировать невозможно.
void _guardPagingLimit(int loaded) {
  if (loaded < _maxPagedItems) return;
  _dataLog.severe('Paging guard: загрузка прервана на $loaded записях — '
      'похоже, сервер не учитывает skip');
  throw StateError('Paging guard: $loaded записей');
}

/// Сетевые загрузки и авторизация (через [API]).
extension DataProviderRemote on DataProvider {
  Future<List<SparePart>> loadAllSpareParts() async {
    int limit = 100;
    int offset = 0;
    List<SparePart> all = [];
    while (true) {
      List<SparePart> notAll =
          await api.getSpareParts(limit: limit, offset: offset);
      for (var sparePart in notAll) {
        all.add(sparePart);
      }
      // Выходим на неполной странице, а не на пустой: иначе цикл всегда
      // делает ещё один — заведомо пустой — запрос просто чтобы узнать, что
      // данные кончились. На шести справочниках это шесть лишних round-trip
      // за каждую синхронизацию.
      if (notAll.length < limit) {
        break;
      }
      offset += limit;
      _guardPagingLimit(offset);
    }
    return all;
  }


  /// Открытые задачи обходчика обоих видов назначения — где он ответственный
  /// и где исполнитель (см. [TaskApi.getCurrentOpenTasks]). Одна задача может
  /// попасть в оба списка — склеиваем по uuid.
  /// Задачи, возвращённые обходчику на доработку (см.
  /// [TaskApi.getReturnedTasks]).
  ///
  /// Только у сервера, который возврат умеет ([returnsSupported]): прошлая
  /// версия `executable_only` не знает и на `status=closed` отдала бы все
  /// закрытые осмотры компании. Признак — блок `company` в `/user/me`: он
  /// появился в той же версии бэкенда. Страница всё же оказалась не из
  /// возвращённых — сервер помечается не умеющим до перезапуска.
  ///
  /// `null` — признак ещё неизвестен (первый проход после запуска: профиль и
  /// задачи грузятся параллельно). Это «не знаю», а не «доработок нет»:
  /// вызывающий оставляет сохранённые, иначе они пропали бы из списка до
  /// следующего прохода.
  Future<List<Task>?> loadReturnedTasks() async {
    if (returnsSupported == null) return null;
    if (returnsSupported == false) return const [];
    const limit = 100;
    var offset = 0;
    final all = <Task>[];
    while (true) {
      final page = await api.getReturnedTasks(limit: limit, offset: offset);
      if (!page.supported) {
        returnsSupported = false;
        return const [];
      }
      all.addAll(page.tasks);
      if (page.fetched < limit) break;
      offset += limit;
      _guardPagingLimit(offset);
    }
    return all;
  }

  Future<List<Task>> loadAllOpenTasks() async {
    final byUuid = <String, Task>{};
    for (final byInspector in const [false, true]) {
      for (final task in await _loadOpenTasks(byInspector: byInspector)) {
        byUuid[task.uuid] = task;
      }
    }
    return byUuid.values.toList();
  }

  Future<List<Task>> _loadOpenTasks({required bool byInspector}) async {
    // 100 — верхний предел сервера. По 50 выходило вдвое больше запросов на
    // тот же объём.
    int limit = 100;
    int offset = 0;
    List<Task> all = [];
    while (true) {
      List<Task> notAll = await api.getCurrentOpenTasks(
        limit: limit,
        offset: offset,
        byInspector: byInspector,
      );
      for (var task in notAll) {
        all.add(task);
      }
      // Выходим на неполной странице, а не на пустой: иначе цикл всегда
      // делает ещё один — заведомо пустой — запрос просто чтобы узнать, что
      // данные кончились. На шести справочниках это шесть лишних round-trip
      // за каждую синхронизацию.
      if (notAll.length < limit) {
        break;
      }
      offset += limit;
      _guardPagingLimit(offset);
    }
    return all;
  }

  Future<List<Task>> loadAllTasks() async {
    // 100 — верхний предел сервера. По 50 выходило вдвое больше запросов на
    // тот же объём.
    int limit = 100;
    int offset = 0;
    List<Task> all = [];
    while (true) {
      final page = await api.getCurrentTasks(limit: limit, offset: offset);
      all.addAll(page.tasks);
      // Выходим на неполной странице, а не на пустой: иначе цикл всегда
      // делает ещё один — заведомо пустой — запрос просто чтобы узнать, что
      // данные кончились. На шести справочниках это шесть лишних round-trip
      // за каждую синхронизацию.
      //
      // Неполная — по тому, сколько **прислал сервер**, а не сколько осталось
      // после отбора на телефоне (окно времени). Раньше одна отсечённая
      // запись на полной странице обрывала загрузку, и задачи со следующих
      // страниц не приезжали вовсе.
      if (page.fetched < limit) {
        break;
      }
      offset += limit;
      _guardPagingLimit(offset);
    }
    return all;
  }

  Future<User?> login(login, password) async {
    final normalizedLogin = '$login'.trim();
    User? currentUser;
    bool apiLoginFailed = false;

    try {
      // Онлайн-вход состоялся, только когда пришёл и `/user/me`: до него нет
      // ни uuid, ни профиля доступа. Поэтому ответ логина держим в своей
      // переменной и в [currentUser] кладём в самом конце. Раньше он попадал
      // туда сразу, и сбой `/me` (503, обрыв) пускал обходчика с пустым uuid
      // мимо всех проверок офлайн-входа — сохранённая блокировка роли не
      // проверялась, а локальная запись затиралась неполной. Теперь сбой
      // `/me` ведёт в обычный офлайн-вход со всеми проверками.
      var loggedIn = await api.login(normalizedLogin, password);
      final currentUserMe = await api.me(loggedIn.JWTToken);
      final serverUsername = currentUserMe.username.trim();
      if (serverUsername.isNotEmpty && serverUsername != loggedIn.username) {
        loggedIn = User(username: serverUsername, role: loggedIn.role)
          ..password = loggedIn.password
          ..JWTToken = loggedIn.JWTToken
          ..refreshToken = loggedIn.refreshToken;
      }
      loggedIn.effectiveRole = currentUserMe.effectiveRole;
      loggedIn.customRoleId = currentUserMe.customRoleId;
      loggedIn.uuid = currentUserMe.uuid;
      loggedIn.companyId = currentUserMe.companyId;
      loggedIn.accessProfile = currentUserMe.accessProfile;
      // Что умеет сервер — до первой синхронизации задач после входа.
      noteServerFeatures(currentUserMe);
      // Роль доступа не назначена или отключена. Сервер пускает на вход и
      // отвечает на `/user/me`, но любой рабочий запрос получит 403 — не
      // пускаем сразу, с понятной причиной, как при истёкшем тарифе. Профиль
      // сохраняем: без него офлайн-вход пустил бы по локальной записи.
      //
      // Только обходчику: остальных ниже не пустит проверка типа учётной
      // записи, и причина «не обходчик» для них точнее.
      final profile = currentUserMe.accessProfile;
      final blockCode = profile?.blockCode;
      if (profile != null && blockCode != null && loggedIn.role == 'walker') {
        await saveAccessProfile(currentUserMe.uuid, profile);
        await rememberAccessBlock(currentUserMe.uuid, blockCode);
        throw NoBusinessAccessException(blockCode);
      }
      currentUser = loggedIn;
    } on InvalidCredentialsException {
      // Сервер вернул, что учетные данные неверны - не проверяем локальных пользователей
      rethrow;
    } on AccessBlockedException catch (e) {
      // Доступ закрыт: тариф или роль. Сервер ответил — значит, это не обрыв
      // связи, и пускать по локальной записи нельзя. Раньше этот ответ
      // попадал в общую ветку ниже и считался сбоем: обходчик входил «как
      // офлайн», а вся очередь потом получала 403. Тариф запоминаем на
      // компанию (роль уже записана в профиль выше) — офлайн-вход до
      // следующего удачного онлайн-входа тоже закрыт.
      if (e is SubscriptionBlockedException) {
        await subscriptionBlocks.block(normalizedLogin, e.accessState);
      }
      rethrow;
    } on NoConnectionException {
      // Нет соединения с сервером - пробуем локальных пользователей
      apiLoginFailed = true;
    } on SocketException catch (_) {
      // Ошибка соединения с сервером - пробуем локальных пользователей
      apiLoginFailed = true;
    } on HttpException catch (_) {
      // Ошибка HTTP соединения - пробуем локальных пользователей
      apiLoginFailed = true;
    } on Exception catch (e) {
      // Сервер дошёл и отказал в данных пользователя (`/user/me`): учётную
      // запись отключили, токен не принят. Это не обрыв связи — по локальной
      // записи пускать нельзя. Сбой самого сервера (5xx) по-прежнему
      // считается недоступностью: проверить вход нечем, офлайн-вход уместен.
      if (e is AuthExpiredException ||
          (e is ServerFailureException && !e.isTransient)) {
        rethrow;
      }
      // Проверяем, не является ли это ошибкой соединения
      if (e.toString().contains('SocketException') ||
          e.toString().contains('Failed host lookup') ||
          e.toString().contains('Connection refused') ||
          e.toString().contains('Network is unreachable') ||
          e.toString().contains('Timeout')) {
        // Ошибка соединения - пробуем локальных пользователей
        apiLoginFailed = true;
      } else {
        // Для других исключений пробуем локальных пользователей
        apiLoginFailed = true;
      }
    }

    // Если API логин не удался из-за отсутствия соединения, пробуем локальных пользователей
    var candidateFromScopedServer = false;
    if (apiLoginFailed && currentUser == null) {
      // Берём только записи логинов (без копии `auth_user`), принадлежащие
      // этому серверу: сначала серверные ключи `srv:<server>|<username>`, затем
      // легаси-ключи `<username>`, не перекрытые серверной записью.
      final byUsername = <String, User>{};
      final scopedUsernames = <String>{};
      for (final entry in userBox.toMap().entries) {
        final key = entry.key.toString();
        if (key == 'auth_user') continue;
        final scoped = parseScopedUserBoxKey(key);
        if (scoped != null) {
          if (isSameServer(stored: scoped.server, current: API.baseUrl)) {
            byUsername[entry.value.username] = entry.value;
            scopedUsernames.add(entry.value.username);
          }
        }
      }
      for (final entry in userBox.toMap().entries) {
        final key = entry.key.toString();
        if (key == 'auth_user' || parseScopedUserBoxKey(key) != null) continue;
        if (isUserOfThisServer(entry.value.username)) {
          byUsername.putIfAbsent(entry.value.username, () => entry.value);
        }
      }
      final serverUsers = byUsername.values.toList();
      // Сначала точное совпадение логина, затем — регистронезависимое
      // (клавиатура Android часто подставляет заглавную первую букву), но
      // только если кандидат на сервере единственный.
      User? candidate;
      for (final user in serverUsers) {
        if (user.username == normalizedLogin) {
          candidate = user;
          break;
        }
      }
      if (candidate == null && normalizedLogin.isNotEmpty) {
        final lower = normalizedLogin.toLowerCase();
        final matches = [
          for (final user in serverUsers)
            if (user.username.trim().toLowerCase() == lower) user,
        ];
        if (matches.length == 1) {
          candidate = matches.single;
        }
      }
      // Последний ответ сервера для этого обходчика — «доступ компании
      // закрыт». Проверяем по каноническому логину кандидата (если он найден),
      // иначе по введённому: при двух компаниях на одном телефоне смена
      // регистра логина разблокированной компании не подхватит чужую блокировку.
      final blockedState =
          subscriptionBlocks.isBlocked(candidate?.username ?? normalizedLogin);
      if (blockedState != null) {
        throw SubscriptionBlockedException(blockedState);
      }
      if (candidate != null && candidate.password == password) {
        currentUser = candidate;
        candidateFromScopedServer = scopedUsernames.contains(candidate.username);
      }

      // Если не нашли локального пользователя, выбрасываем соответствующее исключение
      if (currentUser == null) {
        // Если была ошибка соединения, выбрасываем NoConnectionException
        // так как мы не можем проверить учетные данные на сервере
        throw NoConnectionException();
      }

      // Последний ответ сервера — «роль не назначена» или «роль отключена».
      // Как и с тарифом: без связи не проверить, вернули ли роль, а пустить
      // по локальной записи значило бы обойти блокировку, выключив сеть.
      final blockCode = storedAccessBlock(currentUser.uuid);
      if (blockCode != null && currentUser.role == 'walker') {
        throw NoBusinessAccessException(blockCode);
      }
    }

    // Проверка на роль walker должна быть после успешного логина
    if (currentUser != null) {
      // only walkers allowed
      if (currentUser.role != 'walker') {
        throw WalkerOnlyException();
      }
    }

    if (currentUser != null) {
      // Вошёл другой обходчик — открываем его данные (у каждой учётки свои,
      // [AccountDataStore]) до того, как их увидят экраны, и до первой
      // синхронизации: она должна писать уже в его боксы.
      //
      // Очереди отправки при этом остаются. В них лежит несделанная работа
      // прошлого обходчика, и молча стирать её при чужом входе нельзя.
      // Обратная сторона известна: пока очередь не разобрана, фоновый цикл
      // отправит её под токеном нового пользователя, и сервер запишет осмотры
      // на него. Правильное решение — не пускать чужие записи в отправку, а
      // не удалять их; сделано отдельной задачей.
      final switched = await ensureAccountScope(
        currentUser.uuid,
        username: currentUser.username,
      );
      if (switched) {
        _dataLog.info('Сменился аккаунт — открыты данные его учётки');
      }
      // Сервер подтвердил uuid логина — записи, сделанные этим логином при
      // офлайн-входе без uuid (`login:<логин>`), теперь его (ревью
      // 01.12.2026): иначе они зависли бы в очереди ничьими. Связь — по
      // постоянному id пользователя из токена локальной записи входа, до
      // `addUser`, который её перезапишет.
      if (!apiLoginFailed && currentUser.uuid.trim().isNotEmpty) {
        await adoptLoginQueueRecords(
          currentUser.username,
          currentUser.uuid,
          accessToken: currentUser.JWTToken,
        );
      }

      // Онлайн-вход прошёл — сервер доступ подтвердил: запоминаем компанию
      // логина и снимаем блокировку всей компании (тариф продлили). При
      // офлайн-входе сюда приходим только без блокировки, снимать нечего.
      final companyId = currentUser.companyId;
      if (!apiLoginFailed && companyId != null) {
        await subscriptionBlocks.rememberCompany(
            currentUser.username, companyId);
        await subscriptionBlocks.clearCompany(currentUser.username, companyId);
        if (normalizedLogin != currentUser.username) {
          await subscriptionBlocks.rememberCompany(normalizedLogin, companyId);
          await subscriptionBlocks.clearCompany(normalizedLogin, companyId);
        }
      }
      // Новая сессия — с чистого листа: необработанный сигнал блокировки
      // прошлой сессии к ней не относится, а признак «эту сессию уже
      // обработали» сбрасываем — иначе вход того же пользователя в ту же
      // секунду (токен совпадёт: время в нём с точностью до секунды) оставил
      // бы следующую блокировку без реакции.
      pendingAccessNotice = null;
      pendingSessionNotice = null;
      _blockedSessionToken = null;
      // И ответы профиля, запрошенные прежней сессией, — тоже к ней: ни один
      // не должен лечь поверх профиля, который вход сохранит ниже, даже при
      // совпавшем токене. Сеттер `GlobalState.authUser` сдвинет номер ещё
      // раз, но позже — уже после сохранения.
      startAccessSession();

      // Свежий профиль доступа — до смены пользователя: сеттер
      // `GlobalState.authUser` берёт его отсюда. Офлайн-вход профиль не
      // трогает, остаётся последний известный.
      // Сервер пустил онлайн — запомненная блокировка роли больше не
      // действует (роль вернули).
      if (!apiLoginFailed) await clearAccessBlock(currentUser.uuid);
      final freshProfile = currentUser.accessProfile;
      var accessChanged = false;
      if (!apiLoginFailed && freshProfile != null) {
        final before = storedAccessProfile(currentUser.uuid);
        await saveAccessProfile(currentUser.uuid, freshProfile);
        accessChanged = before != null &&
            before.accessVersion != freshProfile.accessVersion;
      }

      // Сохраняем данные логина только при успешном завершении
      await addUser(currentUser);
      // Чей это вход — чтобы после смены сервера не восстановить сессию и не
      // пустить офлайн по записи прошлого (`data/session_server.dart`). При
      // офлайн-входе по серверной записи (`srv:<server>|<login>`) также
      // обновляем отметку, чтобы `user_server:<login>` и `userBox[login]`
      // оставались согласованы и холодный старт не выкидывал с `serverChanged`.
      if (!apiLoginFailed || candidateFromScopedServer) {
        await rememberUserServer(currentUser.username);
      }
      await rememberAuthUserServer();
      GlobalState.authUser = currentUser;
      // Доступ поменялся с прошлого входа — отклонённое за «нет прав»
      // пробуем отправить заново; фоновая синхронизация этого уже не
      // заметит: она сравнит со свежесохранённым. После установки сессии
      // (ревью 01.12.2026): повтор ищет записи вошедшего, а до неё своими
      // считались бы записи прежнего.
      if (accessChanged) await retryNoRightsRejections();
    }
    return currentUser;
  }
}

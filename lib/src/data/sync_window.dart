import '../http/api.dart';

/// Всё, что сервер сообщил за одно окно справочника.
///
/// [syncUntil] `null` — сервер инкрементальный режим не понял (старый
/// сервер, обычный список): границу сохранять нечем, клиент остаётся на
/// полных проходах.
typedef SyncWindow<T> = ({
  List<T> items,
  Set<String> deleted,
  DateTime? syncUntil,
});

/// Выбирает окно `(since, sync_until]` справочника **целиком** — и только
/// тогда возвращает. Записывать данные и двигать границу вызывающий должен
/// по результату, а не по ходу: оборвись выборка на середине (ошибка сети,
/// предохранитель), неполное окно не должно лечь ни в бокс, ни в границу.
///
/// Сначала курсором (`pagination=cursor`): страницы связаны подписанным
/// курсором, и удаление записи между запросами ничего не сдвигает. По `skip`
/// так случалось: запись выпадала из выборки, смещение уезжало, и следующая
/// за ней оказывалась пропущенной до полной сверки. Конец окна — **только**
/// `next_cursor == null`: пустая страница [SyncPage.items] не конец, сервер
/// может ещё отдавать удаления, у них свой отдельный счёт страниц.
///
/// Сервер курсор не умеет (в ответе нет `next_cursor`) — прежний проход по
/// `skip` с закреплённым `sync_until`.
///
/// [fullPass] `false` — инкрементальный проход: если сервер не понял окна,
/// дальше не качаем — вызывающий перейдёт на полный, и выкачанное здесь
/// всё равно выбросил бы.
///
/// Курсор отклонён (422, [SyncCursorRejected]) — окно начинается заново от
/// [since], один раз; повтор безвреден, записи кладутся по ключу.
///
/// Доступ сменился посреди окна (`resync_required` на продолжении,
/// [SyncAccessChanged]) — тоже заново, один раз. Признак проверяется на
/// **каждой** странице: на продолжении он приходит с `next_cursor: null`, и
/// без проверки обрыв выглядел бы как конец окна.
///
/// [guard] — предохранитель от бесконечной выборки, получает число
/// выбранных записей и бросает, если их подозрительно много.
Future<SyncWindow<T>> loadSyncWindow<T>(
  SyncPageFetch<T> fetch, {
  required DateTime since,
  required bool fullPass,
  required void Function(int loaded) guard,
  int pageSize = 100,
  Future<void> Function()? onAccessChanged,
  Future<void> Function(Duration)? waitForRetry,
  int maxBusyRetries = 2,
}) async {
  var restartAttempts = 0;
  var busyAttempts = 0;
  final waiter = waitForRetry ?? Future<void>.delayed;
  while (true) {
    try {
      return await _loadOnce(
        fetch,
        since,
        fullPass,
        guard,
        pageSize,
        onAccessChanged: onAccessChanged,
      );
    } on SyncCursorRejected {
      if (restartAttempts >= 1) rethrow;
      restartAttempts++;
    } on SyncAccessChanged catch (e) {
      // При смене доступа (`access_changed`) сначала перечитываем профиль
      // прав, затем повторяем окно 1 раз (M3). При `window_changed` просто
      // перезапускаем окно 1 раз. Повторный отказ пробрасываем наружу, не
      // записывая пустой кэш!
      if (e.isAccessChanged && onAccessChanged != null) {
        await onAccessChanged();
      }
      if (restartAttempts >= 1) rethrow;
      restartAttempts++;
    } on SyncBusyException catch (e) {
      // Временный 409 sync_busy: ждём `Retry-After` (по умолчанию 1 с) и
      // повторяем с той же границей `since` (без повторного сдвига курсора).
      if (busyAttempts >= maxBusyRetries) rethrow;
      busyAttempts++;
      await waiter(e.retryAfter ?? const Duration(seconds: 1));
    }
  }
}

Future<SyncWindow<T>> _loadOnce<T>(
  SyncPageFetch<T> fetch,
  DateTime since,
  bool fullPass,
  void Function(int loaded) guard,
  int pageSize, {
  Future<void> Function()? onAccessChanged,
}) async {
  final first = await fetch(
    limit: pageSize,
    offset: 0,
    updatedSince: since,
    cursorMode: true,
  );
  // `resync_required=true` возможен на ЛЮБОЙ странице, включая первую страницу
  // полной загрузки (бэкенд `188aa07`: `access_changed` / `window_changed`).
  // На инкрементальном проходе возвращаем пустую границу (вызывающий уйдёт
  // на полный), а на полном — бросаем [SyncAccessChanged], чтобы ни в коем
  // случае не записать пустой ответ поверх кэша!
  if (first.resyncRequired) {
    if (!fullPass) {
      if ((first.resyncReason == null ||
              first.resyncReason == 'access_changed') &&
          onAccessChanged != null) {
        await onAccessChanged();
      }
      return (items: <T>[], deleted: <String>{}, syncUntil: null);
    }
    throw SyncAccessChanged(reason: first.resyncReason);
  }
  final items = <T>[...first.items];
  final deleted = <String>{...first.deletedUuids};
  guard(items.length + deleted.length);

  if (first.cursorMode) {
    var next = first.nextCursor;
    while (next != null) {
      final page = await fetch(limit: pageSize, cursorMode: true, cursor: next);
      // Доступ сменился посреди окна — дальше страниц не будет, а принять
      // обрыв за конец окна значило бы записать его часть. См. [SyncAccessChanged].
      if (page.resyncRequired) {
        throw SyncAccessChanged(reason: page.resyncReason);
      }
      items.addAll(page.items);
      deleted.addAll(page.deletedUuids);
      guard(items.length + deleted.length);
      next = page.nextCursor;
    }
    return (items: items, deleted: deleted, syncUntil: first.syncUntil);
  }

  if (first.syncUntil == null && !fullPass) {
    return (items: items, deleted: deleted, syncUntil: null);
  }
  if (first.items.length == pageSize) {
    for (var offset = pageSize;; offset += pageSize) {
      final page = await fetch(
        limit: pageSize,
        offset: offset,
        updatedSince: since,
        syncUntil: first.syncUntil,
      );
      if (page.resyncRequired) {
        throw SyncAccessChanged(reason: page.resyncReason);
      }
      items.addAll(page.items);
      deleted.addAll(page.deletedUuids);
      // Предохранитель учитывает и удаления, а не только `offset` (M3).
      guard(items.length + deleted.length);
      if (page.items.length < pageSize) break;
    }
  }
  return (items: items, deleted: deleted, syncUntil: first.syncUntil);
}

part of 'api.dart';

/// Раздел ППР (планово-предупредительный ремонт). У ППР свой набор
/// периодических задач и срок проведения. Мобильному клиенту
/// нужны актуальные (незакрытые) ППР и состав их задач: по ним строится
/// кнопка «ППР» на главном экране, экран задач ППР и группа «ППР» в списке
/// задач оборудования.
extension PprApi on API {
  /// Возвращает актуальные ППР (статусы `QUEUED` и `IN_PROGRESS`) вместе с
  /// UUID входящих в них периодических задач. Учитываются только активные
  /// членства задач в ППР (`active_membership == true`).
  ///
  /// Реализация: сначала список ППР по статусам, затем детали каждого ППР
  /// (список задач возвращается только в детальном ответе). Активных ППР
  /// обычно немного, поэтому N+1 здесь приемлем.
  Future<List<Ppr>> getActivePprs() async {
    _guardOffline();
    if (API.jwtToken == null) {
      throw Exception('Not authenticated');
    }

    const utf8Decoder = Utf8Decoder(allowMalformed: true);

    // Постранично (ревью 01.12.2026): сервер отдаёт не больше 100 за раз, и
    // 101-й ППР со своими осмотрами иначе не попал бы в кэш. Конец — по
    // `X-Total-Count`, а без него — по неполной странице. Сбой любой
    // страницы обрывает всю загрузку: неполный список хуже прежнего снимка.
    const pageSize = 100;
    const maxPages = 50;
    final List<dynamic> pprs = [];
    for (var page = 0; page < maxPages; page++) {
      final listUrl = Uri.parse('${API.baseUrl}/v1/company/ppr/'
          '?limit=$pageSize&skip=${page * pageSize}'
          '&statuses=QUEUED&statuses=IN_PROGRESS');
      final listResponse = await _client.get(
        listUrl,
        headers: {'Authorization': 'Bearer ${API.jwtToken}'},
      ).timeout(API._readTimeout);

      if (listResponse.statusCode != 200 && listResponse.statusCode != 201) {
        throw Exception('Failed to load PPR list: ${listResponse.statusCode}');
      }

      final List<dynamic> items =
          jsonDecode(utf8Decoder.convert(listResponse.bodyBytes));
      pprs.addAll(items);
      final total = int.tryParse(listResponse.headers['x-total-count'] ?? '');
      if (total != null ? pprs.length >= total : items.length < pageSize) {
        break;
      }
      if (items.isEmpty) break;
      if (page == maxPages - 1) {
        throw Exception('PPR list exceeds $maxPages pages');
      }
    }

    final List<Ppr> result = [];
    for (final ppr in pprs) {
      if (ppr is! Map<String, dynamic>) continue;
      final pprUuid = ppr['uuid'] as String?;
      if (pprUuid == null) continue;

      final detailUrl = Uri.parse('${API.baseUrl}/v1/company/ppr/$pprUuid');
      final detailResponse = await _client.get(
        detailUrl,
        headers: {'Authorization': 'Bearer ${API.jwtToken}'},
      ).timeout(API._readTimeout);

      // Детали не отдались — прерываем всю синхронизацию ППР. Пропустить
      // один ППР нельзя: он исчезнет из списков до следующего удачного
      // обхода, а сохранённый прошлый снимок останется целым.
      if (detailResponse.statusCode != 200 &&
          detailResponse.statusCode != 201) {
        throw Exception(
            'Failed to load PPR $pprUuid: ${detailResponse.statusCode}');
      }

      final Map<String, dynamic> detail =
          jsonDecode(utf8Decoder.convert(detailResponse.bodyBytes));
      final List<dynamic> tasks =
          (detail['tasks'] as List<dynamic>?) ?? const [];

      final Set<String> periodicTaskUuids = {};
      final Set<String> inspectionUuids = {};
      final Set<String> completedInspectionUuids = {};
      final List<PprWaitingTask> waitingTasks = [];
      for (final task in tasks) {
        // Ждёт оборудование «В работе» — экземпляра ещё нет (бэкенд
        // `6296b61`). Членство активное, задача входит в ППР.
        final waiting = PprWaitingTask.fromPprTask(task);
        if (waiting != null) waitingTasks.add(waiting);
        // Пропускаем задачи, которые уже не входят в ППР.
        if (task['active_membership'] != true) continue;
        final periodicTask = task['periodic_task'];
        final uuid = periodicTask is Map ? periodicTask['uuid'] : null;
        if (uuid is String && uuid.isNotEmpty) {
          periodicTaskUuids.add(uuid);
        }
        final inspection = task['inspection'];
        final inspectionUuid = inspection is Map ? inspection['uuid'] : null;
        if (inspectionUuid is! String || inspectionUuid.isEmpty) continue;
        // Выполненные задачи ППР нужны для счётчика прогресса, остальные —
        // для показа: осмотр задачи ППР актуален независимо от срока.
        if (task['is_completed'] == true ||
            inspection['result_status'] == 'closed') {
          completedInspectionUuids.add(inspectionUuid);
        } else {
          inspectionUuids.add(inspectionUuid);
        }
      }

      result.add(Ppr.fromListJson(
        ppr,
        periodicTaskUuids,
        inspectionUuids,
        completedInspectionUuids,
        waitingTasks: waitingTasks,
      ));
    }

    return result;
  }
}

import 'dart:convert';
import 'dart:math';

import 'package:hive_ce/hive.dart';
import '../../global_state.dart';
import 'queue_owned.dart';

class Scan implements QueueOwned {
  final List<String>? files;
  final String? periodicTaskUuid;
  final String? equipmentUuid;
  String resultStatus;
  final String? comment;
  final String? faultUuid;
  final bool? isOtherFault;
  final String? taskUuid;
  final String? priority;
  final String? createdAt;
  final String? closedAt;

  /// Фактический расход ЗИП — уже готовая строка JSON
  /// `[{"spare_part_uuid": "...", "quantity": 2}]`, ровно в том виде, в каком
  /// её ждёт `PATCH /v1/company/fault_inspections/{uuid}` (поле формы
  /// `actual_consumptions`).
  ///
  /// Строкой, а не списком объектов: расход собирается один раз при отправке
  /// и больше не редактируется, разбирать его обратно незачем. Заодно это
  /// избавляет от новых Hive-адаптеров.
  ///
  /// Заполняется только для закрываемой периодической задачи, у которой
  /// сервер прислал `spare_part_usage`.
  final String? actualConsumptions;

  /// Названия позиций расхода — строкой JSON `{"<uuid>": "Болт 6009-40"}`.
  ///
  /// Отдельно от [actualConsumptions] и **на сервер не уходит**: тот формат
  /// принадлежит запросу, добавлять в него лишние поля нельзя. Это чисто
  /// клиентская подпись.
  ///
  /// Зачем хранить то, что есть в справочнике: экран разрешения конфликта
  /// открывается и через сутки, и без связи, а позицию к тому моменту могли
  /// удалить на сервере — тогда инкрементальная синхронизация честно убирает
  /// её из каталога, и подпись брать неоткуда. Раньше в этом случае
  /// показывался голый uuid. Причём именно такой отказ («на складе 0») чаще
  /// всего и означает, что позиции больше нет.
  ///
  /// В [key] не входит: ключ обязан оставаться прежним у уже поставленных в
  /// очередь осмотров — по той же причине, что и [actualConsumptions].
  final String? consumptionNames;

  /// Причина, по которой сервер отказался принять осмотр.
  ///
  /// Отличает «сервер ответил и отказал» от «связи нет»: во втором случае
  /// осмотр просто ждёт своей очереди, в первом — повторять бессмысленно,
  /// пока обходчик что-то не изменит. Хранится по-русски, потому что
  /// показывается ему же.
  ///
  /// Не финальное: отметка ставится и снимается очередью на уже лежащей в
  /// боксе записи. В [key] не входит — ключ обязан оставаться прежним, иначе
  /// запись потеряется в боксе.
  String? lastError;

  /// Позиции, которых не хватило на складе, — строкой JSON, как их прислал
  /// сервер (`shortages` из ответа 409).
  ///
  /// Храним вместе с осмотром, а не пересчитываем: экран разрешения конфликта
  /// открывается и через сутки, и без связи, а локальный справочник ЗИП к
  /// тому моменту уже другой. `null` — отказ по другой причине.
  String? lastShortages;

  /// Постоянный идентификатор события — уходит в `Idempotency-Key` при
  /// создании осмотра (POST).
  ///
  /// Не старый хеш содержимого: тот не включает время и компонент, и два
  /// разных осмотра с одинаковым комментарием по тому же оборудованию дают
  /// один ключ. Этот считается один раз при создании и больше не меняется,
  /// поэтому повтор после потерянного ответа сервер узнаёт, а новый осмотр —
  /// нет.
  ///
  /// `null` у записей, поставленных в очередь до его появления: они уходят
  /// без заголовка, как раньше. В [toJson] не входит.
  String? eventId;

  /// Ключи записей наработки ([UsageUpdate.key]), без которых этот осмотр
  /// отправлять нельзя.
  ///
  /// Заполняется у осмотра «только наработка»: его комментарий — показания, и
  /// уйди он раньше, чем сервер их примет, в истории было бы значение,
  /// которого на сервере нет (например, сервер отказал: «меньше прежнего»).
  /// Очередь держит осмотр, пока хоть одна из этих записей лежит в очереди
  /// наработки; удаление отклонённой наработки удаляет и его.
  ///
  /// `null` — ждать нечего. В [key] и [toJson] не входит.
  ///
  /// Только у записей прошлой версии: новые осмотры несут показания в
  /// [usageUpdates] и уходят с ними одним запросом.
  final List<String>? usageKeys;

  /// Наработка, которая уходит **в том же запросе**, что и осмотр, — готовая
  /// строка JSON поля формы `usage_updates`:
  /// `[{"usage_parameter_uuid": "...", "current_value": "1250.00"}]`.
  ///
  /// Сервер применяет её в одной транзакции с осмотром: отклонил наработку
  /// («меньше прежнего») — откатился и осмотр, приняли осмотр — принята и
  /// она. Раньше это были два независимых запроса, и история расходилась с
  /// фактической наработкой. Заполняется у осмотра «только наработка» и у
  /// закрытия задачи ТО — сервер считает следующее ТО от счётчика, и
  /// показание должно лечь до закрытия, в той же транзакции.
  ///
  /// Такую наработку отдельной записью в очередь наработки не кладут.
  /// `null` — наработки в осмотре нет. В [key] не входит.
  final String? usageUpdates;

  /// Повторная сдача результата, возвращённого на доработку: версия
  /// результата (`review.revision`), на которую обходчик отвечает. Уходит
  /// полем формы `review_revision`; без неё сервер доработку не примет, а с
  /// устаревшей (результат вернули ещё раз) — ответит 409.
  ///
  /// `null` — обычное закрытие задачи. В [key] не входит.
  final int? reviewRevision;

  /// Обходчик, поставивший запись в очередь (`uuid` пользователя).
  ///
  /// Очереди переживают смену аккаунта — стирать несделанную работу нельзя, —
  /// и без владельца записи A отправлялись бы с токеном B, а плашки A
  /// показывались бы B. Чужие записи ждут, пока владелец снова войдёт.
  ///
  /// `null` — запись прошлой версии, владельца ей проставляют один раз на
  /// старте ([DataProvider.assignQueueOwners]); не вышло — считается своей.
  /// Не `final`: тот же перенос ставит его на месте. В [key] не входит.
  @override
  String? ownerUuid;

  /// Сервер, на который запись должна уйти (`API.baseUrl` при постановке в
  /// очередь).
  ///
  /// Одного [ownerUuid] мало: если база одного сервера скопирована с другого
  /// (dev — копия прода), uuid обходчика на обоих совпадает, и осмотр,
  /// сделанный для сервера A, после пересборки приложения под сервер B ушёл
  /// бы на B и пропал из очереди. Записи другого сервера ждут, пока
  /// приложение вернут на их сервер (`isQueueOwner`).
  ///
  /// `null` — запись прошлой версии: сервер ей проставляют на старте
  /// ([DataProvider.assignQueueOwners]). Входит в [key] вместе с владельцем.
  @override
  String? ownerServer;

  /// Название задачи и оборудования на момент сохранения — только для
  /// экрана разбора отказа, на сервер не уходят.
  ///
  /// Сервер снимает задачу при удалении её самой или оборудования в вебе
  /// (бэкенд `29443f3`), и отказ 404 приходит, когда ни задачи, ни
  /// оборудования в справочнике уже нет: без сохранённых названий экран
  /// показал бы «Оборудование не указано», и обходчик не понял бы, чей это
  /// результат. `null` — запись прошлой версии. В [key] не входят.
  final String? taskTitle;
  final String? equipmentName;

  /// Закрытие задачи ТО ждёт, пока уйдёт наработка по оборудованию
  /// (`DataProvider.addScan`). Признак записи, а не общая отметка
  /// `maintenance_task_<задача>` (ревью 01.12.2026): общую снимал сброс одного
  /// обходчика и у другого, и его ТО уходило раньше его же показаний.
  ///
  /// `null` — запись прошлой версии: решает прежняя общая отметка. Не
  /// `final`: ставится при постановке в очередь. В [key] не входит.
  bool? waitsForUsage;

  /// Компонент, на котором сделан осмотр (бэкенд `c5d685d`): uuid уходит полем
  /// формы `component_uuid` и в прямом осмотре (`POST`), и в закрытии задачи
  /// (`PATCH`, уточнение внутри цели задачи). `null` — всё оборудование или
  /// цель задачи без уточнения. В [key] не входит: ключ записи в боксе не
  /// меняется.
  final String? componentUuid;

  /// Путь компонента [componentUuid] для показа (`Блок › Узел`).
  final String? componentPath;

  /// Сбросить ранее уточнённый компонент осмотра обратно к цели задачи
  /// (`reset_component=true` в `PATCH /v1/company/fault_inspections/{uuid}`,
  /// бэкенд `c5d685d`). Без этого флага пустой `component_uuid` на доработке
  /// оставляет прежний `target_snapshot` — и, если тот компонент уже отключён,
  /// сервер отвечает `409 inactive_component`. В [key] не входит.
  final bool resetComponent;

  /// Неизменяемый ключ записи в Hive (`event:<eventId>`) для новых осмотров.
  ///
  /// Исключает коллизии двух офлайн-осмотров с одинаковым текстом по разным
  /// компонентам одного станка (или повторных прямых осмотров): раньше оба
  /// давали один `_digest` и второй молча перезаписывал первый. У записей
  /// прошлых версий `null` — для них [key] продолжает возвращать прежний
  /// `_digest`, чтобы их не теряли `delete`, `_rekeyQueues` и отметки
  /// «в полёте». В [toJson] не входит.
  String? storageKey;

  /// Вариант отправки проблемы: `true` — единый `POST /v1/company/fault_inspections/`
  /// с `create_problem_task=true` (бэкенд `04a8858`), `false` — обычный осмотр
  /// или прежний 2-шаговый поток с `PeriodicTaskRequest`. В [key] не входит.
  final bool createProblemTask;

  /// Выбранное направление задачи «Проблема» (`problem_direction_uuid`).
  /// `null` — «Не выбрано» (без направления). Уходит на сервер только при
  /// [createProblemTask] == `true`. В [key] не входит.
  final String? problemDirectionUuid;

  /// Название выбранного направления на момент постановки в очередь — только
  /// для экрана конфликта (`ScanConflictScreen`), на сервер не уходит.
  final String? problemDirectionName;

  /// Машиночитаемый код последнего отказа сервера (`invalid_direction`,
  /// `invalid_problem_report`, `task_photo_limit_exceeded` и др.). Переживает
  /// перезапуск приложения и сбрасывается вместе с [lastError]. На сервер не
  /// уходит, в [key] не входит.
  String? lastErrorCode;

  /// Название выбранной типовой неисправности на момент сохранения — только
  /// для экрана конфликта, если неисправность заархивировали/удалили из кэша.
  /// На сервер не уходит, в [key] не входит.
  final String? faultTitle;

  /// Ключ в Hive, построенный по [eventId] нового осмотра.
  static String storageKeyForEventId(String eventId) => 'event:$eventId';

  /// Повторная сдача возвращённого результата ([reviewRevision]).
  bool get isRework => reviewRevision != null;

  bool get isRejected => (lastError ?? '').isNotEmpty;

  /// Новый [eventId]: 128 случайных бит, hex.
  static String newEventId() {
    final random = Random.secure();
    return [
      for (var i = 0; i < 16; i++)
        random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ].join();
  }

  /// Копия с другим фактическим расходом — для экрана разрешения конфликта.
  ///
  /// Поля расхода объявлены `final`, потому что при обычной жизни осмотра они
  /// не меняются: расход собирают один раз при отправке. Исключение одно —
  /// сервер отказал по нехватке на складе, и обходчик правит количества, чтобы
  /// отправить снова. Через копию, а не через изменяемое поле: так остаётся
  /// видно, что это особый случай, а не рядовая правка.
  ///
  /// Ключ записи при этом **не меняется** — [key] расход не учитывает
  /// намеренно (см. комментарий рядом с ним), поэтому копия ложится в бокс на
  /// место оригинала, а не второй записью.
  ///
  /// Отметки об отказе переносятся как есть: снимать их — дело вызывающего,
  /// он же решает, отправлять осмотр заново или просто сохранить правку.
  Scan copyWithConsumption({
    required String? actualConsumptions,
    required String? consumptionNames,
  }) {
    return Scan(
      files: files,
      periodicTaskUuid: periodicTaskUuid,
      equipmentUuid: equipmentUuid,
      resultStatus: resultStatus,
      comment: comment,
      faultUuid: faultUuid,
      isOtherFault: isOtherFault,
      taskUuid: taskUuid,
      priority: priority,
      createdAt: createdAt,
      closedAt: closedAt,
      actualConsumptions: actualConsumptions,
      consumptionNames: consumptionNames,
      lastError: lastError,
      lastShortages: lastShortages,
      // Та же запись, то же событие: повтор с новым ключом сервер принял бы
      // за новый осмотр.
      eventId: eventId,
      usageKeys: usageKeys,
      usageUpdates: usageUpdates,
      reviewRevision: reviewRevision,
      ownerUuid: ownerUuid,
      ownerServer: ownerServer,
      taskTitle: taskTitle,
      equipmentName: equipmentName,
      waitsForUsage: waitsForUsage,
      componentUuid: componentUuid,
      componentPath: componentPath,
      resetComponent: resetComponent,
      storageKey: storageKey,
      createProblemTask: createProblemTask,
      problemDirectionUuid: problemDirectionUuid,
      problemDirectionName: problemDirectionName,
      lastErrorCode: lastErrorCode,
      faultTitle: faultTitle,
    );
  }

  /// Ключ записи в боксе. Для новых осмотров — неизменяемый [storageKey] на
  /// основе [eventId]; для записей прошлых версий без него — прежний хеш с
  /// владельцем и сервером (чтобы перенос и удаление старых записей не
  /// ломались после обновления).
  String key() {
    final explicit = storageKey;
    if (explicit != null && explicit.isNotEmpty) return explicit;
    return _digest(withOwner: true);
  }

  /// Копия с другими ссылками на наработку — для переноса ключей очереди
  /// (`DataProvider._relinkUsageKeys`). Остальное — как есть, ключ тот же.
  Scan withUsageKeys(List<String>? keys) => Scan(
        files: files,
        periodicTaskUuid: periodicTaskUuid,
        equipmentUuid: equipmentUuid,
        resultStatus: resultStatus,
        comment: comment,
        faultUuid: faultUuid,
        isOtherFault: isOtherFault,
        taskUuid: taskUuid,
        priority: priority,
        createdAt: createdAt,
        closedAt: closedAt,
        actualConsumptions: actualConsumptions,
        consumptionNames: consumptionNames,
        lastError: lastError,
        lastShortages: lastShortages,
        eventId: eventId,
        usageKeys: keys,
        usageUpdates: usageUpdates,
        reviewRevision: reviewRevision,
        ownerUuid: ownerUuid,
        ownerServer: ownerServer,
        taskTitle: taskTitle,
        equipmentName: equipmentName,
        waitsForUsage: waitsForUsage,
        componentUuid: componentUuid,
        componentPath: componentPath,
        resetComponent: resetComponent,
        storageKey: storageKey,
        createProblemTask: createProblemTask,
        problemDirectionUuid: problemDirectionUuid,
        problemDirectionName: problemDirectionName,
        lastErrorCode: lastErrorCode,
        faultTitle: faultTitle,
      );

  /// Копия с компонентом [uuid] (путь [path]); `null` — без компонента.
  /// Форма осмотра ставит выбранный компонент на весь пакет, отказ по
  /// компоненту (бэкенд `c5d685d`: `inactive_component`,
  /// `invalid_component`, `component_outside_task_target`) — снимает его,
  /// когда обходчик выбрал «Отправить на всё оборудование» (у осмотра по
  /// задаче — на цель задачи с `resetComponent: true`). Отметки отказа
  /// переносятся как есть, снимает их вызывающий. Ключ события тот же: после
  /// отказа сервер принимает его с исправленной формой.
  Scan withComponent(
    String? uuid,
    String? path, {
    bool resetComponent = false,
  }) =>
      Scan(
        files: files,
        periodicTaskUuid: periodicTaskUuid,
        equipmentUuid: equipmentUuid,
        resultStatus: resultStatus,
        comment: comment,
        faultUuid: faultUuid,
        isOtherFault: isOtherFault,
        taskUuid: taskUuid,
        priority: priority,
        createdAt: createdAt,
        closedAt: closedAt,
        actualConsumptions: actualConsumptions,
        consumptionNames: consumptionNames,
        lastError: lastError,
        lastShortages: lastShortages,
        eventId: eventId,
        usageKeys: usageKeys,
        usageUpdates: usageUpdates,
        reviewRevision: reviewRevision,
        ownerUuid: ownerUuid,
        ownerServer: ownerServer,
        taskTitle: taskTitle,
        equipmentName: equipmentName,
        waitsForUsage: waitsForUsage,
        componentUuid: uuid,
        componentPath: path,
        resetComponent: uuid == null && resetComponent,
        storageKey: storageKey,
        createProblemTask: createProblemTask,
        problemDirectionUuid: problemDirectionUuid,
        problemDirectionName: problemDirectionName,
        lastErrorCode: lastErrorCode,
        faultTitle: faultTitle,
      );

  /// Копия без встроенного поля `usageUpdates`: используется на экране
  /// конфликта, когда сервер отклонил показание наработки, чтобы отправить сам
  /// осмотр (фото, комментарий, закрытие задачи, расход ЗИП) без потери работы.
  Scan withoutUsageUpdates() => Scan(
        files: files,
        periodicTaskUuid: periodicTaskUuid,
        equipmentUuid: equipmentUuid,
        resultStatus: resultStatus,
        comment: comment,
        faultUuid: faultUuid,
        isOtherFault: isOtherFault,
        taskUuid: taskUuid,
        priority: priority,
        createdAt: createdAt,
        closedAt: closedAt,
        actualConsumptions: actualConsumptions,
        consumptionNames: consumptionNames,
        lastError: lastError,
        lastShortages: lastShortages,
        eventId: eventId,
        usageKeys: usageKeys,
        usageUpdates: null,
        reviewRevision: reviewRevision,
        ownerUuid: ownerUuid,
        ownerServer: ownerServer,
        taskTitle: taskTitle,
        equipmentName: equipmentName,
        waitsForUsage: waitsForUsage,
        componentUuid: componentUuid,
        componentPath: componentPath,
        resetComponent: resetComponent,
        storageKey: storageKey,
        createProblemTask: createProblemTask,
        problemDirectionUuid: problemDirectionUuid,
        problemDirectionName: problemDirectionName,
        lastErrorCode: lastErrorCode,
        faultTitle: faultTitle,
      );

  /// Копия без фотографий (`files: null`) с обязательной фиксацией [storageKey].
  ///
  /// Используется на экране конфликта при отказе сервера по размеру фото
  /// (`File exceeds 10 MB`), чтобы отправить остальной осмотр (задачу,
  /// комментарий, проблему, расход ЗИП или наработку) без потери работы.
  ///
  /// Поле `files` входит в `_digest()`, поэтому для записей без `storageKey`
  /// фиксируем `storageKey: storageKey ?? key()` — иначе изменится `Scan.key()`
  /// и при следующем `_moveScan` в `scanBox` останется дубликат старой записи.
  Scan withoutFiles() => Scan(
        files: null,
        periodicTaskUuid: periodicTaskUuid,
        equipmentUuid: equipmentUuid,
        resultStatus: resultStatus,
        comment: comment,
        faultUuid: faultUuid,
        isOtherFault: isOtherFault,
        taskUuid: taskUuid,
        priority: priority,
        createdAt: createdAt,
        closedAt: closedAt,
        actualConsumptions: actualConsumptions,
        consumptionNames: consumptionNames,
        lastError: lastError,
        lastShortages: lastShortages,
        eventId: eventId,
        usageKeys: usageKeys,
        usageUpdates: usageUpdates,
        reviewRevision: reviewRevision,
        ownerUuid: ownerUuid,
        ownerServer: ownerServer,
        taskTitle: taskTitle,
        equipmentName: equipmentName,
        waitsForUsage: waitsForUsage,
        componentUuid: componentUuid,
        componentPath: componentPath,
        resetComponent: resetComponent,
        storageKey: storageKey ?? key(),
        createProblemTask: createProblemTask,
        problemDirectionUuid: problemDirectionUuid,
        problemDirectionName: problemDirectionName,
        lastErrorCode: lastErrorCode,
        faultTitle: faultTitle,
      );

  /// Копия без привязки к типовой неисправности (`faultUuid: ''`) с
  /// фиксацией [storageKey].
  ///
  /// Используется на экране конфликта при отказе `404 Fault not found` для
  /// обычных/legacy-осмотров без `createProblemTask`: сбрасывает также
  /// `createProblemTask` и направление, чтобы не уйти в `422` на бэкенде.
  Scan withoutFault() => Scan(
        files: files,
        periodicTaskUuid: periodicTaskUuid,
        equipmentUuid: equipmentUuid,
        resultStatus: resultStatus,
        comment: comment,
        faultUuid: '',
        isOtherFault: isOtherFault,
        taskUuid: taskUuid,
        priority: priority,
        createdAt: createdAt,
        closedAt: closedAt,
        actualConsumptions: actualConsumptions,
        consumptionNames: consumptionNames,
        lastError: lastError,
        lastShortages: lastShortages,
        eventId: eventId,
        usageKeys: usageKeys,
        usageUpdates: usageUpdates,
        reviewRevision: reviewRevision,
        ownerUuid: ownerUuid,
        ownerServer: ownerServer,
        taskTitle: taskTitle,
        equipmentName: equipmentName,
        waitsForUsage: waitsForUsage,
        componentUuid: componentUuid,
        componentPath: componentPath,
        resetComponent: resetComponent,
        storageKey: storageKey ?? key(),
        createProblemTask: false,
        problemDirectionUuid: null,
        problemDirectionName: null,
        lastErrorCode: lastErrorCode,
        faultTitle: null,
      );

  /// Копия с другим направлением задачи «Проблема» (или `null` — «без
  /// направления») для разрешения конфликта `422 invalid_direction`.
  ///
  /// Тело запроса меняется, поэтому генерируется **новый [eventId]** (чтобы
  /// исключить `409 idempotency_key_conflict`), а [storageKey] и все вложения
  /// сохраняются, чтобы запись перезаписалась в Hive без дубликата.
  Scan withProblemDirection(String? uuid, String? name) => Scan(
        files: files,
        periodicTaskUuid: periodicTaskUuid,
        equipmentUuid: equipmentUuid,
        resultStatus: resultStatus,
        comment: comment,
        faultUuid: faultUuid,
        isOtherFault: isOtherFault,
        taskUuid: taskUuid,
        priority: priority,
        createdAt: createdAt,
        closedAt: closedAt,
        actualConsumptions: actualConsumptions,
        consumptionNames: consumptionNames,
        lastError: lastError,
        lastShortages: lastShortages,
        eventId: Scan.newEventId(),
        usageKeys: usageKeys,
        usageUpdates: usageUpdates,
        reviewRevision: reviewRevision,
        ownerUuid: ownerUuid,
        ownerServer: ownerServer,
        taskTitle: taskTitle,
        equipmentName: equipmentName,
        waitsForUsage: waitsForUsage,
        componentUuid: componentUuid,
        componentPath: componentPath,
        resetComponent: resetComponent,
        storageKey: storageKey ?? key(),
        createProblemTask: true,
        problemDirectionUuid:
            (uuid ?? '').trim().isEmpty ? null : uuid!.trim(),
        problemDirectionName:
            (uuid ?? '').trim().isEmpty || (name ?? '').trim().isEmpty
                ? null
                : name!.trim(),
        lastErrorCode: lastErrorCode,
        faultTitle: faultTitle,
      );

  /// Копия с заменённой проблемой (другой активной типовой неисправностью или
  /// переводом в «Другое» с приоритетом и комментарием) для разрешения
  /// конфликта `422 invalid_problem_report`.
  ///
  /// Сохраняет [storageKey], вложения, компонент и направление; меняет
  /// [eventId] только для этого изменённого запроса.
  Scan withProblemReplacement({
    required String faultUuid,
    String? faultTitle,
    required bool isOtherFault,
    String? priority,
    String? comment,
  }) =>
      Scan(
        files: files,
        periodicTaskUuid: periodicTaskUuid,
        equipmentUuid: equipmentUuid,
        resultStatus: resultStatus,
        comment: comment ?? this.comment,
        faultUuid: isOtherFault ? '' : faultUuid,
        isOtherFault: isOtherFault,
        taskUuid: taskUuid,
        priority: isOtherFault ? priority : '',
        createdAt: createdAt,
        closedAt: closedAt,
        actualConsumptions: actualConsumptions,
        consumptionNames: consumptionNames,
        lastError: lastError,
        lastShortages: lastShortages,
        eventId: Scan.newEventId(),
        usageKeys: usageKeys,
        usageUpdates: usageUpdates,
        reviewRevision: reviewRevision,
        ownerUuid: ownerUuid,
        ownerServer: ownerServer,
        taskTitle: taskTitle,
        equipmentName: equipmentName,
        waitsForUsage: waitsForUsage,
        componentUuid: componentUuid,
        componentPath: componentPath,
        resetComponent: resetComponent,
        storageKey: storageKey ?? key(),
        createProblemTask: true,
        problemDirectionUuid: problemDirectionUuid,
        problemDirectionName: problemDirectionName,
        lastErrorCode: lastErrorCode,
        faultTitle: isOtherFault ? null : faultTitle,
      );

  /// Копия с ключом события [id] — для записи прошлой версии без [eventId]
  /// перед первой отправкой (ревью 01.12.2026): иначе повтор после
  /// потерянного ответа создал бы второй осмотр. Остальное — как есть, ключ
  /// записи в боксе тот же.
  Scan withEventId(String id) => Scan(
        files: files,
        periodicTaskUuid: periodicTaskUuid,
        equipmentUuid: equipmentUuid,
        resultStatus: resultStatus,
        comment: comment,
        faultUuid: faultUuid,
        isOtherFault: isOtherFault,
        taskUuid: taskUuid,
        priority: priority,
        createdAt: createdAt,
        closedAt: closedAt,
        actualConsumptions: actualConsumptions,
        consumptionNames: consumptionNames,
        lastError: lastError,
        lastShortages: lastShortages,
        eventId: id,
        usageKeys: usageKeys,
        usageUpdates: usageUpdates,
        reviewRevision: reviewRevision,
        ownerUuid: ownerUuid,
        ownerServer: ownerServer,
        taskTitle: taskTitle,
        equipmentName: equipmentName,
        waitsForUsage: waitsForUsage,
        componentUuid: componentUuid,
        componentPath: componentPath,
        resetComponent: resetComponent,
        storageKey: storageKey,
        createProblemTask: createProblemTask,
        problemDirectionUuid: problemDirectionUuid,
        problemDirectionName: problemDirectionName,
        lastErrorCode: lastErrorCode,
        faultTitle: faultTitle,
      );

  /// Ключ, под которым запись лежала до привязки очередей к аккаунту, — без
  /// владельца. По нему перенос на старте находит и долечивает прерванное.
  String legacyKey() => _digest(withOwner: false);

  String _digest({required bool withOwner}) {
    final owner = ownerUuid;
    final server = ownerServer;
    return GlobalState.digest(jsonEncode({
      'files': files,
      'periodic_task_uuid': periodicTaskUuid,
      'equipment_uuid': equipmentUuid,
      'result_status': resultStatus,
      'comment': comment,
      'fault_uuid': faultUuid,
      'task_uuid': taskUuid,
      'priority': priority,
      if (withOwner && owner != null && owner.isNotEmpty) 'owner_uuid': owner,
      // Сервер — тоже: такой же осмотр того же обходчика для другого сервера
      // лёг бы на место этого.
      if (withOwner && server != null && server.isNotEmpty)
        'owner_server': server,
    }));
  }
  // Расход ЗИП в ключ намеренно не входит. Ключ — это идентификатор записи в
  // боксе, и он обязан оставаться прежним у уже поставленных в очередь
  // осмотров: иначе после обновления приложения `scanBox.delete(scan.key())`
  // не нашёл бы старую запись, и осмотр отправлялся бы бесконечно.
  // Схлопывания это не создаёт: `task_uuid` в ключе уже уникален для
  // закрываемой задачи, а у осмотра без задачи расхода не бывает.

  @override
  String toString() {
    return "Scan(resultStatus: $resultStatus, equipmentUuid: $equipmentUuid)";
  }

  Scan(
      {this.files,
      this.periodicTaskUuid,
      this.equipmentUuid,
      required this.resultStatus,
      this.comment,
      this.faultUuid,
      this.isOtherFault,
      this.taskUuid,
      this.priority,
      this.createdAt,
      this.closedAt,
      this.actualConsumptions,
      this.consumptionNames,
      this.lastError,
      this.lastShortages,
      this.eventId,
      this.usageKeys,
      this.usageUpdates,
      this.reviewRevision,
      this.ownerUuid,
      this.ownerServer,
      this.taskTitle,
      this.equipmentName,
      this.waitsForUsage,
      this.componentUuid,
      this.componentPath,
      this.resetComponent = false,
      this.storageKey,
      this.createProblemTask = false,
      this.problemDirectionUuid,
      this.problemDirectionName,
      this.lastErrorCode,
      this.faultTitle});

  Map<String, dynamic> toJson() {
    var result = <String, dynamic>{
      'files': files,
      'periodic_task_uuid': periodicTaskUuid,
      'equipment_uuid': equipmentUuid,
      'result_status': resultStatus,
      'comment': comment,
      'fault_uuid': faultUuid,
      'task_uuid': taskUuid,
      'priority': priority,
      'app_created_at': createdAt,
      'app_closed_at': closedAt,
      // Пустую строку отправлять нельзя: сервер разбирает поле как JSON и
      // на пустом значении ответил бы 422. `sendScan` пустые и так отсеивает.
      'actual_consumptions': actualConsumptions,
      // Строка JSON поля формы. `null` — поля нет вовсе: сервер считает это
      // пустым списком, наработка в осмотре не меняется.
      'usage_updates': usageUpdates,
      // Поля формы — строки: `sendScan` отсеивает всё, что не строка.
      if (reviewRevision != null) 'review_revision': '$reviewRevision',
      // Компонент — только если выбран: без поля сервер оставляет цель задачи
      // (или всё оборудование у прямого осмотра). На доработке явный сброс
      // к цели задачи уходит флагом `reset_component=true`.
      if (componentUuid != null) 'component_uuid': componentUuid,
      if (resetComponent &&
          componentUuid == null &&
          (taskUuid ?? '').isNotEmpty)
        'reset_component': 'true',
      // Единое создание задачи по проблеме (бэкенд `04a8858`): флаг и
      // направление уходят только для нового варианта отправки.
      if (createProblemTask) 'create_problem_task': 'true',
      if (createProblemTask &&
          (problemDirectionUuid ?? '').trim().isNotEmpty)
        'problem_direction_uuid': problemDirectionUuid!.trim(),
    };
    if (isOtherFault == true) {
      result['is_other_fault'] = 'true';
    }
    return result;
  }
}

class ScanAdapter extends TypeAdapter<Scan> {
  @override
  final int typeId = 2;

  @override
  Scan read(BinaryReader reader) {
    var files = (reader.read() as List?)?.cast<String>();
    var periodicTaskUuid = reader.read();
    var equipmentUuid = reader.read();
    var resultStatus = reader.read();
    var comment = reader.read();
    var faultUuid = reader.read();
    var taskUuid = reader.read();
    var priority = reader.read();
    var createdAt = reader.read();
    var closedAt = reader.read();
    bool? isOtherFault;
    try {
      isOtherFault = reader.read();
    } catch (_) {
      isOtherFault = null; // старые записи без поля is_other_fault
    }
    String? actualConsumptions;
    try {
      actualConsumptions = reader.read() as String?;
    } catch (_) {
      actualConsumptions = null; // записи до появления расхода ЗИП
    }
    String? lastError;
    try {
      lastError = reader.read() as String?;
    } catch (_) {
      lastError = null; // записи до появления отметки об отказе
    }
    String? lastShortages;
    try {
      lastShortages = reader.read() as String?;
    } catch (_) {
      lastShortages = null; // записи до появления серверных данных о нехватке
    }
    String? consumptionNames;
    try {
      consumptionNames = reader.read() as String?;
    } catch (_) {
      // Записи до появления названий: подпись возьмётся из справочника, а не
      // найдётся — останется прежний запасной путь.
      consumptionNames = null;
    }
    String? eventId;
    try {
      eventId = reader.read() as String?;
    } catch (_) {
      eventId = null; // записи до появления ключа события — уйдут без него
    }
    List<String>? usageKeys;
    try {
      usageKeys = (reader.read() as List?)?.cast<String>();
    } catch (_) {
      usageKeys = null; // записи до появления связи с наработкой — не ждут
    }
    String? usageUpdates;
    try {
      usageUpdates = reader.read() as String?;
    } catch (_) {
      usageUpdates = null; // записи до атомарной отправки наработки
    }
    int? reviewRevision;
    try {
      reviewRevision = reader.read() as int?;
    } catch (_) {
      reviewRevision = null; // записи до доработки результата — обычные
    }
    String? ownerUuid;
    try {
      ownerUuid = reader.read() as String?;
    } catch (_) {
      ownerUuid = null; // записи до привязки очередей к аккаунту
    }
    String? ownerServer;
    try {
      ownerServer = reader.read() as String?;
    } catch (_) {
      ownerServer = null; // записи до привязки очередей к серверу
    }
    String? taskTitle;
    String? equipmentName;
    try {
      taskTitle = reader.read() as String?;
      equipmentName = reader.read() as String?;
    } catch (_) {
      // Записи до сохранения названий: экран разбора возьмёт название
      // оборудования из справочника.
      taskTitle = null;
      equipmentName = null;
    }
    bool? waitsForUsage;
    try {
      waitsForUsage = reader.read() as bool?;
    } catch (_) {
      waitsForUsage = null; // записи до признака ожидания — по общей отметке
    }
    String? componentUuid;
    String? componentPath;
    try {
      componentUuid = reader.read() as String?;
      componentPath = reader.read() as String?;
    } catch (_) {
      // Записи до компонента в осмотре — на всё оборудование или цель задачи.
      componentUuid = null;
      componentPath = null;
    }
    var resetComponent = false;
    try {
      resetComponent = reader.read() == true;
    } catch (_) {
      resetComponent = false; // записи до явного сброса компонента на доработке
    }
    String? storageKey;
    try {
      storageKey = reader.read() as String?;
    } catch (_) {
      storageKey = null; // записи до неизменяемого ключа на основе eventId
    }
    var createProblemTask = false;
    String? problemDirectionUuid;
    String? problemDirectionName;
    String? lastErrorCode;
    String? faultTitle;
    try {
      createProblemTask = reader.read() == true;
      problemDirectionUuid = reader.read() as String?;
      problemDirectionName = reader.read() as String?;
      lastErrorCode = reader.read() as String?;
      faultTitle = reader.read() as String?;
    } catch (_) {
      // Записи до появления единой задачи по проблеме, направления и кода отказа.
      createProblemTask = false;
      problemDirectionUuid = null;
      problemDirectionName = null;
      lastErrorCode = null;
      faultTitle = null;
    }
    return Scan(
      files: files,
      periodicTaskUuid: periodicTaskUuid,
      equipmentUuid: equipmentUuid,
      resultStatus: resultStatus,
      comment: comment,
      faultUuid: faultUuid,
      taskUuid: taskUuid,
      priority: priority,
      createdAt: createdAt,
      closedAt: closedAt,
      isOtherFault: isOtherFault,
      actualConsumptions: actualConsumptions,
      consumptionNames: consumptionNames,
      lastError: lastError,
      lastShortages: lastShortages,
      eventId: eventId,
      usageKeys: usageKeys,
      usageUpdates: usageUpdates,
      reviewRevision: reviewRevision,
      ownerUuid: ownerUuid,
      ownerServer: ownerServer,
      taskTitle: taskTitle,
      equipmentName: equipmentName,
      waitsForUsage: waitsForUsage,
      componentUuid: componentUuid,
      componentPath: componentPath,
      resetComponent: resetComponent,
      storageKey: storageKey,
      createProblemTask: createProblemTask,
      problemDirectionUuid: problemDirectionUuid,
      problemDirectionName: problemDirectionName,
      lastErrorCode: lastErrorCode,
      faultTitle: faultTitle,
    );
  }

  @override
  void write(BinaryWriter writer, Scan obj) {
    writer.write(obj.files);
    writer.write(obj.periodicTaskUuid);
    writer.write(obj.equipmentUuid);
    writer.write(obj.resultStatus);
    writer.write(obj.comment);
    writer.write(obj.faultUuid);
    writer.write(obj.taskUuid);
    writer.write(obj.priority);
    writer.write(obj.createdAt);
    writer.write(obj.closedAt);
    writer.write(obj.isOtherFault);
    // Новые поля — строго в конец и в этом порядке: read() читает их так же.
    writer.write(obj.actualConsumptions);
    writer.write(obj.lastError);
    writer.write(obj.lastShortages);
    writer.write(obj.consumptionNames);
    writer.write(obj.eventId);
    writer.write(obj.usageKeys);
    writer.write(obj.usageUpdates);
    writer.write(obj.reviewRevision);
    writer.write(obj.ownerUuid);
    writer.write(obj.ownerServer);
    writer.write(obj.taskTitle);
    writer.write(obj.equipmentName);
    writer.write(obj.waitsForUsage);
    writer.write(obj.componentUuid);
    writer.write(obj.componentPath);
    writer.write(obj.resetComponent);
    writer.write(obj.storageKey);
    writer.write(obj.createProblemTask);
    writer.write(obj.problemDirectionUuid);
    writer.write(obj.problemDirectionName);
    writer.write(obj.lastErrorCode);
    writer.write(obj.faultTitle);
  }
}

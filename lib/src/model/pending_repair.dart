import 'dart:convert';

import 'package:hive_ce/hive.dart';

import '../../global_state.dart';
import 'queue_owned.dart';
import 'repair.dart';
import 'repair_conflict.dart';

/// Черновик ремонта — созданный обходчиком, но ещё не принятый сервером.
///
/// Живёт в отдельном боксе `pending_repairs` и уезжает очередью, как осмотры
/// и наработки. Отличие одно, и оно важное: у ремонта есть побочный эффект —
/// сервер переводит оборудование в состояние «В ремонте» и рассылает
/// уведомления. Поэтому повтор отправки обязан быть безопасным, и ключ
/// [localId] уходит в заголовок `Idempotency-Key`: сервер помнит пару
/// «компания + ключ» и на повтор возвращает тот же ремонт с кодом 200 вместо
/// создания второго.
class PendingRepair implements QueueOwned {
  /// Ключ бокса и он же `Idempotency-Key`. Считается один раз при создании
  /// черновика и больше не меняется — иначе повтор превратился бы в новый
  /// ремонт.
  final String localId;

  final String equipmentUuid;

  /// Название оборудования — только для списка черновиков. Сервер его не
  /// принимает: в запросе уходит один `equipment_uuid`.
  final String equipmentName;

  final String? consumptionNormUuid;
  final String? consumptionNormName;
  final DateTime startedAt;
  final String comment;

  /// Когда черновик лёг в очередь. Показывается в списке и участвует в
  /// [localId], чтобы два одинаковых по содержанию ремонта не слиплись в один.
  final DateTime createdAt;

  /// Сколько раз очередь пыталась отправить. Растёт только на настоящих
  /// отказах: когда связи нет, попытки не считаем.
  final int attempts;

  /// Причина последнего отказа сервера, уже по-русски. Пусто — черновик просто
  /// ждёт связи.
  final String? lastError;

  /// Ремонт, из-за которого черновик отклонили: сервер отвечает «Equipment is
  /// already in repair», а какой именно ремонт занял оборудование —
  /// доискивается очередью. Нужен экрану разрешения конфликта, чтобы показать
  /// «Существующий ремонт №N» и предложить перенос.
  final String? conflictRepairUuid;

  /// Фактический расход, введённый до отправки. Заполняется в карточке
  /// черновика — она открывается и без связи (п. 4.5.1) — и целиком уходит в
  /// существующий ремонт при разрешении конфликта.
  final List<RepairConsumption> consumptions;

  /// Ремонт уже создан на сервере, но черновик ещё не доделан — остались
  /// неотправленные снимки. Отправка возобновляется с этого места, повторно
  /// создавать ремонт не нужно.
  final String? serverUuid;

  /// Пути к файлам снимков, ждущих загрузки. Путь исчезает отсюда сразу после
  /// того, как **этот** файл принят сервером: загрузка фотографий не
  /// идемпотентна, и повтор после частичной отправки иначе продублировал бы
  /// уже принятые снимки.
  final List<String> photoPaths;

  /// Обходчик нажал «Отправить на рассмотрение» ещё до того, как ремонт уехал.
  /// Очередь отработает это последним шагом: создание → фото → перевод в
  /// «На рассмотрении» (п. 4.5.4 отчёта).
  final bool submitForReview;

  /// Состав нормы, выбранной при создании. Нужен только карточке черновика —
  /// без него не показать плановые количества и не заполнить расход из нормы,
  /// пока сервер о ремонте не знает.
  final List<RepairNormItem> normItems;

  /// Комментарий, с которым **впервые** ушло создание ремонта. `null` —
  /// создание ещё не отправлялось.
  ///
  /// Сервер сверяет `Idempotency-Key` с телом запроса: повтор с другим телом
  /// — 409. А тело у черновика меняется — обходчик правит комментарий, право
  /// на ЗИП (а с ним норма) может пропасть. Поэтому тело фиксируется при
  /// первой отправке ([freezeCreate]) и все повторы шлют ровно его. Комментарий
  /// в создании нужен: на него хватает права создания, а правка ремонта
  /// требует права работы над ним.
  final String? createComment;

  /// Норма, с которой впервые ушло создание ([createComment]).
  final String? createNormUuid;

  /// Ремонт запланирован: обходчик выбрал дату начала в будущем (бэкенд
  /// `7be3756`). Решается **один раз**, при нажатии «Запланировать», и дальше
  /// не меняется: флаг входит в тело создания под `Idempotency-Key`. Уйдёт
  /// черновик позже выбранного времени — сервер сам откроет ремонт сразу.
  final bool schedule;

  /// Обходчик, поставивший черновик в очередь, — см. [Scan.ownerUuid]. Не
  /// `final`: перенос старых записей ставит его на месте. В [localId] не
  /// входит.
  @override
  String? ownerUuid;

  /// Сервер, на котором черновик должен создать ремонт, — см.
  /// [Scan.ownerServer]. Не `final`: перенос старых записей ставит его на
  /// месте. В [localId] не входит: это `Idempotency-Key`, он не меняется.
  @override
  String? ownerServer;

  /// UUID выбранного компонента оборудования (`component_uuid`, бэкенд
  /// `f4ed865`). `null` — ремонт на всё оборудование либо черновик прошлой
  /// версии. Задаётся один раз при создании и входит в [localId].
  final String? componentUuid;

  /// Путь выбранного компонента строкой (`'Блок › Узел'`) — для показа в
  /// списке и карточке черновика. На сервер не уходит.
  final String? componentPath;

  /// Вид отказа при создании черновика (код из [RepairConflictKind.code]).
  /// Нужен, чтобы карточка отличала окончательные отказы вроде
  /// `component_unavailable` без разбора русского текста ошибки.
  final String? conflictKind;

  /// Тип выбранного компонента (`'block'` или `'node'`) — для иконки в
  /// карточке черновика. На сервер не уходит и в [localId] не входит.
  final String? componentKind;

  /// Причины отказа по конкретным локальным снимкам (`path -> причина`),
  /// например лимит фото на ремонт (`400`) или пустой ответ сервера `2xx []`.
  /// Хранятся отдельно от [conflictKind]/[lastError], чтобы ошибка одного
  /// файла не затирала конфликт формы и снималась при удалении этого фото.
  final Map<String, String> photoErrors;

  PendingRepair({
    required this.localId,
    required this.equipmentUuid,
    required this.equipmentName,
    required this.startedAt,
    required this.createdAt,
    this.consumptionNormUuid,
    this.consumptionNormName,
    this.comment = '',
    this.attempts = 0,
    this.lastError,
    this.conflictRepairUuid,
    this.consumptions = const [],
    this.serverUuid,
    this.photoPaths = const [],
    this.submitForReview = false,
    this.normItems = const [],
    this.createComment,
    this.createNormUuid,
    this.schedule = false,
    this.ownerUuid,
    this.ownerServer,
    this.componentUuid,
    this.componentPath,
    this.conflictKind,
    this.componentKind,
    this.photoErrors = const {},
  });

  /// Тело создания уже зафиксировано — создание отправлялось.
  bool get isCreateFrozen => createComment != null;

  /// Вид отказа при создании или загрузке снимков.
  RepairConflictKind get kind => RepairConflictKind.fromCode(conflictKind);

  /// Черновик запланированного ремонта, чьё время ещё не наступило: он не
  /// держит оборудование «В ремонте» и не запирает смену состояния. Время
  /// прошло, а черновик не уехал — сервер откроет ремонт сразу, и черновик
  /// уже ведёт себя как открытый.
  bool isScheduledAt(DateTime now) => schedule && startedAt.isAfter(now);

  /// Комментарий надо отправить правкой после создания: он изменился с тех
  /// пор, как ушёл в создании.
  ///
  /// Тело не зафиксировано, а ремонт уже создан — черновик прошлой версии:
  /// с каким комментарием ушло создание, неизвестно. «Неизвестно» — не
  /// «пусто»: иначе очищенный обходчиком комментарий считался бы
  /// неизменным, правка не ушла бы, и на сервере остался прежний текст.
  /// Поэтому такой комментарий отправляется всегда — и пустой тоже.
  bool get commentChangedSinceCreate =>
      !isCreateFrozen || comment.trim() != createComment;

  /// Ремонт создан — осталось ли после этого что-то отправлять: снимки, расход,
  /// изменённый комментарий или перевод на рассмотрение. Нет — черновик
  /// выполнен, держать его в очереди незачем.
  bool get hasWorkAfterCreate =>
      photoPaths.isNotEmpty ||
      consumptions.isNotEmpty ||
      submitForReview ||
      commentChangedSinceCreate;

  /// Черновик с зафиксированным телом создания: комментарий — текущий,
  /// норма — [normUuid] (вызывающий решает, можно ли её отправить).
  PendingRepair freezeCreate({String? normUuid}) => PendingRepair(
        localId: localId,
        equipmentUuid: equipmentUuid,
        equipmentName: equipmentName,
        startedAt: startedAt,
        createdAt: createdAt,
        consumptionNormUuid: consumptionNormUuid,
        consumptionNormName: consumptionNormName,
        comment: comment,
        consumptions: consumptions,
        attempts: attempts,
        lastError: lastError,
        conflictRepairUuid: conflictRepairUuid,
        serverUuid: serverUuid,
        photoPaths: photoPaths,
        submitForReview: submitForReview,
        normItems: normItems,
        createComment: comment.trim(),
        createNormUuid: normUuid,
        schedule: schedule,
        ownerUuid: ownerUuid,
        ownerServer: ownerServer,
        componentUuid: componentUuid,
        componentPath: componentPath,
        conflictKind: conflictKind,
        componentKind: componentKind,
        photoErrors: photoErrors,
      );

  /// Новый черновик: ключ идемпотентности выводим из содержимого плюс момента
  /// создания. Тот же приём, что у `Scan.key()`, — двойное нажатие «Создать»
  /// с теми же данными даст один ключ и, значит, один ремонт.
  factory PendingRepair.create({
    required String equipmentUuid,
    required String equipmentName,
    required DateTime startedAt,
    String? consumptionNormUuid,
    String? consumptionNormName,
    String comment = '',
    List<RepairNormItem> normItems = const [],
    bool schedule = false,
    String? componentUuid,
    String? componentPath,
    String? componentKind,
  }) {
    final createdAt = DateTime.now();
    final normalizedComponentUuid =
        componentUuid != null && componentUuid.isNotEmpty
            ? componentUuid
            : null;
    final normalizedComponentPath =
        normalizedComponentUuid != null &&
                componentPath != null &&
                componentPath.isNotEmpty
            ? componentPath
            : null;
    final normalizedComponentKind =
        normalizedComponentUuid != null &&
                componentKind != null &&
                componentKind.isNotEmpty
            ? componentKind
            : null;
    final localId = GlobalState.digest(jsonEncode({
      'equipment_uuid': equipmentUuid,
      'started_at': startedAt.toUtc().toIso8601String(),
      'consumption_norm_uuid': consumptionNormUuid,
      'comment': comment,
      'created_at': createdAt.millisecondsSinceEpoch,
      // Ключ меняется вместе с флагом: сервер хэширует `schedule` в тело
      // под ключом, и запрос с тем же ключом, но другим флагом получил бы
      // 409. Только при `true` — ключ обычного ремонта прежний.
      if (schedule) 'schedule': true,
      // То же для компонента: только когда задан — ключ ремонта на всё
      // оборудование остаётся прежним.
      if (normalizedComponentUuid != null)
        'component_uuid': normalizedComponentUuid,
    }));
    return PendingRepair(
      localId: localId,
      equipmentUuid: equipmentUuid,
      equipmentName: equipmentName,
      startedAt: startedAt,
      createdAt: createdAt,
      consumptionNormUuid: consumptionNormUuid,
      consumptionNormName: consumptionNormName,
      comment: comment,
      normItems: normItems,
      schedule: schedule,
      componentUuid: normalizedComponentUuid,
      componentPath: normalizedComponentPath,
      componentKind: normalizedComponentKind,
    );
  }

  /// Отказ был окончательным (сервер ответил, но отказал), а не «нет связи».
  bool get isRejected => lastError != null && lastError!.isNotEmpty;

  /// Черновик в виде [Repair] — чтобы карточка ремонта работала по нему без
  /// второй, почти такой же реализации.
  ///
  /// `id` нулевой, `uuid` пустой: серверной записи ещё нет, и подделывать её
  /// нельзя. Карточка по этим признакам понимает, что перед ней черновик, —
  /// вместо «Ремонт №128» показывает «Черновик» и сохраняет не на сервер, а
  /// обратно в очередь.
  Repair toRepair({String? responsibleUuid, String? responsibleName}) {
    return Repair(
      id: 0,
      uuid: '',
      // Запланированный, пока его время не наступило, — как и будет на
      // сервере; карточка тогда только для просмотра, как у серверного.
      status: isScheduledAt(DateTime.now())
          ? RepairStatuses.scheduled
          : RepairStatuses.open,
      equipmentUuid: equipmentUuid,
      equipmentName: equipmentName,
      consumptionNormUuid: consumptionNormUuid,
      consumptionNormName: consumptionNormName,
      createdAt: createdAt,
      startedAt: startedAt,
      comment: comment,
      responsibleUserUuid: responsibleUuid,
      responsibleUserFullname: responsibleName,
      actualConsumptions: consumptions,
      normItems: normItems,
      // Черновик лежит в очереди целиком: его расход, комментарий и состав
      // нормы известны без всякой сети. Отметку ставим, чтобы карточка не
      // приняла черновик за наполовину загруженный и не сказала «расход не
      // загружен» про то, что обходчик сам минуту назад и заполнил.
      detailsLoaded: true,
      targetPath: componentPath,
      targetKind: componentKind,
      targetComponentUuid: componentUuid,
    );
  }

  /// Детерминированный ключ (`Idempotency-Key`) для замены черновика
  /// [sourceLocalId] на версию без компонента.
  ///
  /// Не зависит от часов: если приложение упадёт между записью нового черновика
  /// и удалением старого, повторная попытка даст тот же самый ключ, и сервер
  /// не примет дубль ремонта.
  static String withoutComponentId(String sourceLocalId) =>
      GlobalState.digest(jsonEncode({
        'recreated_from': sourceLocalId,
        'without_component': true,
      }));

  /// Тот же черновик, но без привязки к компоненту — на всё оборудование.
  ///
  /// Нужен для выхода из окончательного отказа (`409 inactive_component` /
  /// `422 invalid_component`): выдаёт стабильный новый [localId]
  /// ([withoutComponentId]), сбрасывает отказ и зафиксированное тело
  /// создания, но сохраняет комментарий, расход, норму, дату начала, флаг
  /// «запланировать», снимки и владельца.
  PendingRepair withoutComponent() {
    final nextLocalId = withoutComponentId(localId);
    return PendingRepair(
      localId: nextLocalId,
      equipmentUuid: equipmentUuid,
      equipmentName: equipmentName,
      startedAt: startedAt,
      createdAt: createdAt,
      consumptionNormUuid: consumptionNormUuid,
      consumptionNormName: consumptionNormName,
      comment: comment,
      consumptions: List<RepairConsumption>.from(consumptions),
      attempts: 0,
      lastError: null,
      conflictRepairUuid: null,
      conflictKind: null,
      serverUuid: null,
      photoPaths: List<String>.from(photoPaths),
      submitForReview: submitForReview,
      normItems: List<RepairNormItem>.from(normItems),
      createComment: null,
      createNormUuid: null,
      schedule: schedule,
      ownerUuid: ownerUuid,
      ownerServer: ownerServer,
      componentUuid: null,
      componentPath: null,
      componentKind: null,
    );
  }

  /// Детерминированный ключ (`Idempotency-Key`) для замены черновика
  /// [sourceLocalId] на версию без нормы расхода.
  static String withoutNormId(String sourceLocalId) =>
      GlobalState.digest(jsonEncode({
        'recreated_from': sourceLocalId,
        'without_norm': true,
      }));

  /// Тот же черновик, но без привязки к норме расхода: выход из `400
  /// "Норма расхода не найдена для выбранного оборудования"`. Сохраняет
  /// комментарий, фактический расход, компонент, дату начала, флаг
  /// «запланировать», снимки и владельца.
  PendingRepair withoutNorm() {
    final nextLocalId = withoutNormId(localId);
    return PendingRepair(
      localId: nextLocalId,
      equipmentUuid: equipmentUuid,
      equipmentName: equipmentName,
      startedAt: startedAt,
      createdAt: createdAt,
      consumptionNormUuid: null,
      consumptionNormName: null,
      comment: comment,
      consumptions: List<RepairConsumption>.from(consumptions),
      attempts: 0,
      lastError: null,
      conflictRepairUuid: null,
      conflictKind: null,
      serverUuid: null,
      photoPaths: List<String>.from(photoPaths),
      submitForReview: submitForReview,
      normItems: const [],
      createComment: null,
      createNormUuid: null,
      schedule: schedule,
      ownerUuid: ownerUuid,
      ownerServer: ownerServer,
      componentUuid: componentUuid,
      componentPath: componentPath,
      componentKind: componentKind,
    );
  }

  /// Поля формы совпадают с переданной версией: комментарий, расход и флаг
  /// отправки на проверку. Используется при завершении фоновой отправки, чтобы
  /// не удалить черновик, если обходчик успел сохранить более свежую правку.
  bool sameFormAs({
    required String comment,
    required List<RepairConsumption> consumptions,
    required bool submitForReview,
  }) {
    if (comment.trim() != this.comment.trim() ||
        submitForReview != this.submitForReview) {
      return false;
    }
    if (consumptions.length != this.consumptions.length) return false;
    for (var i = 0; i < consumptions.length; i++) {
      final a = consumptions[i];
      final b = this.consumptions[i];
      if (a.sparePartUuid != b.sparePartUuid ||
          (a.quantity - b.quantity).abs() > 1e-9) {
        return false;
      }
    }
    return true;
  }

  /// Обычная правка черновика. Пометку об отказе **не трогает**: менять её
  /// умеют только [markRejected] и [clearRejection].
  ///
  /// Раньше `lastError` и `conflictRepairUuid` были параметрами этого метода
  /// и сбрасывались, если их не передали. Прочитать это по месту вызова было
  /// невозможно: `draft.copyWith(photoPaths: …)` выглядит как «добавили
  /// снимок», а на деле снимал отказ, и очередь тут же отправляла черновик
  /// заново — получая тот же отказ. Теперь каждый переход назван.
  PendingRepair copyWith({
    int? attempts,
    String? serverUuid,
    List<String>? photoPaths,
    String? comment,
    List<RepairConsumption>? consumptions,
    bool? submitForReview,
    Map<String, String>? photoErrors,
  }) {
    final nextPhotos = photoPaths ?? this.photoPaths;
    final rawErrors = photoErrors ?? this.photoErrors;
    final nextPhotoErrors = rawErrors.isEmpty
        ? const <String, String>{}
        : <String, String>{
            for (final entry in rawErrors.entries)
              if (nextPhotos.contains(entry.key)) entry.key: entry.value,
          };
    return PendingRepair(
      localId: localId,
      equipmentUuid: equipmentUuid,
      equipmentName: equipmentName,
      startedAt: startedAt,
      createdAt: createdAt,
      consumptionNormUuid: consumptionNormUuid,
      consumptionNormName: consumptionNormName,
      comment: comment ?? this.comment,
      consumptions: consumptions ?? this.consumptions,
      attempts: attempts ?? this.attempts,
      lastError: lastError,
      conflictRepairUuid: conflictRepairUuid,
      serverUuid: serverUuid ?? this.serverUuid,
      photoPaths: nextPhotos,
      submitForReview: submitForReview ?? this.submitForReview,
      normItems: normItems,
      createComment: createComment,
      createNormUuid: createNormUuid,
      schedule: schedule,
      ownerUuid: ownerUuid,
      ownerServer: ownerServer,
      componentUuid: componentUuid,
      componentPath: componentPath,
      conflictKind: conflictKind,
      componentKind: componentKind,
      photoErrors: nextPhotoErrors,
    );
  }

  /// Сервер ответил и отказал. Причина — по-русски, [conflictRepairUuid] —
  /// ремонт, занявший оборудование, если его удалось найти (иначе `null`,
  /// и прежнее значение сюда тянуть нельзя: оно от другого отказа),
  /// [conflictKind] — машинный код вида отказа из [RepairConflictKind.code].
  PendingRepair markRejected({
    required String reason,
    String? conflictRepairUuid,
    String? conflictKind,
  }) {
    return PendingRepair(
      localId: localId,
      equipmentUuid: equipmentUuid,
      equipmentName: equipmentName,
      startedAt: startedAt,
      createdAt: createdAt,
      consumptionNormUuid: consumptionNormUuid,
      consumptionNormName: consumptionNormName,
      comment: comment,
      consumptions: consumptions,
      attempts: attempts + 1,
      lastError: reason,
      conflictRepairUuid: conflictRepairUuid,
      serverUuid: serverUuid,
      photoPaths: photoPaths,
      submitForReview: submitForReview,
      normItems: normItems,
      createComment: createComment,
      createNormUuid: createNormUuid,
      schedule: schedule,
      ownerUuid: ownerUuid,
      ownerServer: ownerServer,
      componentUuid: componentUuid,
      componentPath: componentPath,
      conflictKind: conflictKind,
      componentKind: componentKind,
      photoErrors: photoErrors,
    );
  }

  /// Черновик снова готов к отправке: обходчик нажал «Повторить» или изменил
  /// форму. Очередь берёт в работу только черновики без пометки.
  PendingRepair clearRejection({bool clearPhotoErrors = true}) {
    return PendingRepair(
      localId: localId,
      equipmentUuid: equipmentUuid,
      equipmentName: equipmentName,
      startedAt: startedAt,
      createdAt: createdAt,
      consumptionNormUuid: consumptionNormUuid,
      consumptionNormName: consumptionNormName,
      comment: comment,
      consumptions: consumptions,
      attempts: attempts,
      lastError: null,
      conflictRepairUuid: null,
      serverUuid: serverUuid,
      photoPaths: photoPaths,
      submitForReview: submitForReview,
      normItems: normItems,
      createComment: createComment,
      createNormUuid: createNormUuid,
      schedule: schedule,
      ownerUuid: ownerUuid,
      ownerServer: ownerServer,
      componentUuid: componentUuid,
      componentPath: componentPath,
      conflictKind: null,
      componentKind: componentKind,
      photoErrors: clearPhotoErrors ? const {} : photoErrors,
    );
  }
}

/// Адаптер написан руками, как и все в проекте: порядок чтения обязан
/// совпадать с порядком записи, новые поля — только в конец через try/catch.
class PendingRepairAdapter extends TypeAdapter<PendingRepair> {
  @override
  final int typeId = 27;

  @override
  PendingRepair read(BinaryReader reader) {
    // Поля читаем по одному, а не прямо в аргументах конструктора: порядок
    // вычисления именованных аргументов в Dart совпадает с порядком записи,
    // но полагаться на это в формате хранения не стоит. Так же написан
    // `SparePartAdapter`.
    final localId = reader.read();
    final equipmentUuid = reader.read();
    final equipmentName = reader.read();
    final consumptionNormUuid = reader.read();
    final consumptionNormName = reader.read();
    final startedAt = reader.read();
    final comment = reader.read();
    final createdAt = reader.read();
    final attempts = reader.read();
    final lastError = reader.read();
    // Дальше — поля, дописанные в конец после первого выпуска. Их порядок
    // тоже обязан совпадать с порядком записи: первое же чтение за концом
    // записи гасит все следующие.
    final conflictRepairUuid = _readTrailing<String>(reader);
    final consumptions =
        _readTrailing<List<dynamic>>(reader)?.cast<RepairConsumption>() ??
            const <RepairConsumption>[];
    final serverUuid = _readTrailing<String>(reader);
    final photoPaths = _readTrailing<List<dynamic>>(reader)?.cast<String>() ??
        const <String>[];
    final submitForReview = _readTrailing<bool>(reader) ?? false;
    final normItems =
        _readTrailing<List<dynamic>>(reader)?.cast<RepairNormItem>() ??
            const <RepairNormItem>[];
    // Тело создания — у черновиков прошлой версии его нет: зафиксируется
    // при следующей отправке.
    final createComment = _readTrailing<String>(reader);
    final createNormUuid = _readTrailing<String>(reader);
    // Запланированный ремонт — у черновиков прошлой версии флага нет: они
    // создавались только открытыми.
    final schedule = _readTrailing<bool>(reader) ?? false;
    // Владелец — у черновиков до привязки очередей к аккаунту его нет.
    final ownerUuid = _readTrailing<String>(reader);
    // Сервер — у черновиков до привязки очередей к серверу его нет.
    final ownerServer = _readTrailing<String>(reader);
    // Целевой компонент — у черновиков прошлых версий его нет.
    final componentUuid = _readTrailing<String>(reader);
    final componentPath = _readTrailing<String>(reader);
    // Вид отказа — у черновиков прошлых версий его нет.
    final conflictKind = _readTrailing<String>(reader);
    // Тип компонента — у черновиков прошлых версий его нет.
    final componentKind = _readTrailing<String>(reader);
    // Ошибки отдельных снимков — у черновиков прошлых версий их нет.
    final rawPhotoErrors = _readTrailing<Map<dynamic, dynamic>>(reader);
    final photoErrors = rawPhotoErrors == null
        ? const <String, String>{}
        : <String, String>{
            for (final entry in rawPhotoErrors.entries)
              if (entry.key is String && entry.value is String)
                entry.key as String: entry.value as String,
          };
    return PendingRepair(
      localId: localId,
      equipmentUuid: equipmentUuid,
      equipmentName: equipmentName,
      consumptionNormUuid: consumptionNormUuid,
      consumptionNormName: consumptionNormName,
      startedAt: startedAt,
      comment: comment,
      createdAt: createdAt,
      attempts: attempts,
      lastError: lastError,
      conflictRepairUuid: conflictRepairUuid,
      consumptions: consumptions,
      serverUuid: serverUuid,
      photoPaths: photoPaths,
      submitForReview: submitForReview,
      normItems: normItems,
      createComment: createComment,
      createNormUuid: createNormUuid,
      schedule: schedule,
      ownerUuid: ownerUuid,
      ownerServer: ownerServer,
      componentUuid: componentUuid,
      componentPath: componentPath,
      conflictKind: conflictKind,
      componentKind: componentKind,
      photoErrors: photoErrors,
    );
  }

  /// Поля, добавленные после первого выпуска: у черновиков, сохранённых
  /// прежней версией, их в потоке нет.
  static T? _readTrailing<T>(BinaryReader reader) {
    try {
      return reader.read() as T?;
    } catch (_) {
      return null;
    }
  }

  @override
  void write(BinaryWriter writer, PendingRepair obj) {
    writer.write(obj.localId);
    writer.write(obj.equipmentUuid);
    writer.write(obj.equipmentName);
    writer.write(obj.consumptionNormUuid);
    writer.write(obj.consumptionNormName);
    // DateTime Hive умеет сам — так же написан адаптер Repair рядом.
    writer.write(obj.startedAt);
    writer.write(obj.comment);
    writer.write(obj.createdAt);
    writer.write(obj.attempts);
    writer.write(obj.lastError);
    writer.write(obj.conflictRepairUuid);
    writer.write(obj.consumptions);
    writer.write(obj.serverUuid);
    writer.write(obj.photoPaths);
    writer.write(obj.submitForReview);
    writer.write(obj.normItems);
    writer.write(obj.createComment);
    writer.write(obj.createNormUuid);
    writer.write(obj.schedule);
    writer.write(obj.ownerUuid);
    writer.write(obj.ownerServer);
    writer.write(obj.componentUuid);
    writer.write(obj.componentPath);
    writer.write(obj.conflictKind);
    writer.write(obj.componentKind);
    writer.write(obj.photoErrors);
  }
}

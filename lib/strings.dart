import 'src/utils/company_time.dart';
import 'src/utils/search_text.dart';

class Strings {
  static final locale = 'ru';

  static get back {
    return {'ru': 'Назад'}[Strings.locale];
  }

  static get cancel {
    return {'ru': 'Отмена'}[Strings.locale];
  }

  static get qrDetectFailTitle {
    return {'ru': 'Станок не найден'}[Strings.locale];
  }

  static get qrDetectFailDesc {
    return {'ru': 'Проверьте QR код актива'}[Strings.locale];
  }

  static get loginFailTitle {
    return {'ru': 'Не удалось войти'}[Strings.locale];
  }

  static get loginFailDesc {
    return {'ru': 'Проверьте логин и пароль'}[Strings.locale];
  }

  static get walkerOnlyTitle {
    return {'ru': 'Доступ запрещен'}[Strings.locale];
  }

  static get walkerOnlyDesc {
    return {'ru': 'Только обходчик может авторизироваться'}[Strings.locale];
  }

  static get noConnectionTitle {
    return {'ru': 'Нет соединения'}[Strings.locale];
  }

  static get noConnectionDesc {
    return {
      'ru':
          'Не удалось подключиться к серверу. Проверьте подключение к интернету'
    }[Strings.locale];
  }

  static get invalidCredentialsTitle {
    return {'ru': 'Неверные учетные данные'}[Strings.locale];
  }

  static get invalidCredentialsDesc {
    return {'ru': 'Неверный логин или пароль'}[Strings.locale];
  }

  static get understand {
    return {'ru': 'Понятно'}[Strings.locale];
  }

  static get addImage {
    return {'ru': 'Добавить изображение'}[Strings.locale];
  }

  static get checkDescription {
    return {'ru': 'Комментарий'}[Strings.locale];
  }

  static get problemDescription {
    return {'ru': 'Описание проблемы'}[Strings.locale];
  }

  static get finishCheck {
    return {'ru': 'Завершить осмотр'}[Strings.locale];
  }

  static get send {
    return {'ru': 'Отправить'}[Strings.locale];
  }

  static get no {
    return {'ru': 'Нет'}[Strings.locale];
  }

  static get yes {
    return {'ru': 'Да'}[Strings.locale];
  }

  static get areYouSure {
    return {'ru': 'Вы уверены?'}[Strings.locale];
  }

  static get qrResultScreenTitle {
    return {'ru': 'Завершить осмотр'}[Strings.locale];
  }

  static get inputPassword {
    return {'ru': 'Пароль'}[Strings.locale];
  }

  static get inputLogin {
    return {'ru': 'Логин'}[Strings.locale];
  }

  static get logout {
    return {'ru': 'Выйти'}[Strings.locale];
  }

  static get login {
    return {'ru': 'Войти'}[Strings.locale];
  }

  static get passwordHelp {
    return {'ru': 'Пожалуйста, введите ваш пароль'}[Strings.locale];
  }

  static get loginHelp {
    return {'ru': 'Пожалуйста, введите ваш логин'}[Strings.locale];
  }

  static get scanner {
    return {'ru': 'Сканер'}[Strings.locale];
  }

  static get tasks {
    return {'ru': 'Задачи'}[Strings.locale];
  }

  static get sync {
    return {'ru': 'Синхронизировать'}[Strings.locale];
  }

  static get uploadScans {
    return {'ru': 'Синхронизировать осмотры'}[Strings.locale];
  }

  static get syncData {
    return {'ru': 'Синхронизировать данные'}[Strings.locale];
  }

  static get priority {
    return {'ru': 'Приоритет'}[Strings.locale];
  }

  static get low {
    return {'ru': 'Низкий'}[Strings.locale];
  }

  static get medium {
    return {'ru': 'Средний'}[Strings.locale];
  }

  static get high {
    return {'ru': 'Высокий'}[Strings.locale];
  }
}

/// Строки интерфейса ремонтов — общий файл строк (п. 4.6.3 отчёта).
///
/// Отдельный класс, а не продолжение [Strings]: у той исторический стиль —
/// геттеры без типа, отдающие `String?` из карты локалей. Для новых экранов
/// это неудобно (каждое обращение требовало бы `!`), а строки с подстановкой
/// в такой стиль не укладываются вовсе. Здесь — типизированные константы и
/// функции для параметризованных строк.
class RepairStrings {
  RepairStrings._();

  // Общее
  static const String cancel = 'Отмена';
  static const String delete = 'Удалить';
  static const String send = 'Отправить';
  static const String done = 'Готово';
  static const String clearSearch = 'Очистить поиск';
  static const String nothingFound = 'Ничего не найдено';
  static const String noConnection = 'Нет связи с сервером';
  static const String equipmentUnknown = 'Оборудование не указано';

  // Статусы
  static const String statusScheduled = 'Запланирован';
  static const String statusOpen = 'Открыт';
  static const String statusUnderReview = 'На рассмотрении';
  static const String statusClosed = 'Закрыт';
  static const String statusFree = 'Свободен';

  // Список ремонтов
  static const String groupFree = 'СВОБОДНЫЕ — МОЖНО ВЗЯТЬ В РАБОТУ';
  static const String groupMine = 'МОИ РЕМОНТЫ';

  /// Неотправленное, чьей карточки в списке не видно: ремонт вне выбранных
  /// статусов («На рассмотрении», «Закрыт»), не подходит под поиск или его
  /// больше нет у обходчика (удалён, передан другому).
  static const String groupUnsent = 'НЕ ОТПРАВЛЕНО';
  static const String listEmptyTitle = 'Ремонтов нет';
  static const String listEmptyHint =
      'Здесь появятся ремонты, за которые вы отвечаете.';
  static const String listSyncFailedTitle = 'Не удалось загрузить ремонты';
  static const String listSyncFailedHint =
      'Сервер временно занят или недоступен. Потяните вниз или нажмите «Повторить».';
  static const String listEmptyClosedHint = 'Закрытых ремонтов пока не было.';

  // Поиск и фильтр списка
  static const String searchHint = 'Название, модель или серийный номер';
  static const String labelStatus = 'Статус';
  static String showResults(int n) =>
      'Показать $n ${pluralRu(n, 'ремонт', 'ремонта', 'ремонтов')}';
  static const String nothingFoundHint =
      'Измените запрос или выберите другие статусы.';

  // Незакрытые ремонты по оборудованию (макеты 14b, 14h)
  static String unfinishedTitle(int n) =>
      'НЕЗАКРЫТЫЕ РЕМОНТЫ ПО ОБОРУДОВАНИЮ: $n';
  static const String unfinishedOffline =
      'Без связи — показаны только ваши ремонты';

  /// Без связи, а счётчики справочника знают и о ремонтах других служб.
  static String unfinishedOfflineHidden(int n) =>
      'Без связи — показаны только ваши ремонты. Ещё $n '
      '${pluralRu(n, 'ремонт', 'ремонта', 'ремонтов')} других служб — '
      'подробности появятся в сети';
  static String unfinishedStart({
    required int id,
    required bool scheduled,
    required String start,
  }) =>
      '№$id · ${scheduled ? 'Начнётся' : 'Начат'} $start';
  static const String unfinishedNoResponsible = 'ответственный не назначен';

  /// Ремонт другой службы в блоке незакрытых: виден, но карточку не открыть.
  static const String unfinishedNoAccess = 'нет доступа';
  static const String unfinishedNoAccessReason =
      'Ремонт другой службы — открыть его карточку нельзя';

  /// Строка черновика из очереди в блоке незакрытых ремонтов: номера у него
  /// ещё нет.
  static String unfinishedDraftStart({
    required bool scheduled,
    required String start,
  }) =>
      '${scheduled ? 'Начнётся' : 'Начат'} $start';
  static const String unfinishedDraftWaiting = 'Ждёт отправки на сервер';
  static const String unfinishedDraftRejected =
      'Не отправлен — откройте, чтобы разобраться';

  /// Плитка запланированного черновика в списке.
  static String draftStartsAt(String date) => 'Начнётся $date';

  /// Совпадение по времени с другим ремонтом (макет 14c-2) — как в вебе.
  static String sameStartOne({required bool scheduled, required String ref}) =>
      'На это время уже ${scheduled ? 'запланирован' : 'начат'} ремонт $ref';
  static String sameStartMany(String refs) =>
      'На это время уже есть ремонты $refs';

  /// Совпадение по времени с неотправленным черновиком из очереди: номера у
  /// него ещё нет.
  static const String sameStartDraft =
      'На это время уже есть ваш неотправленный ремонт';
  static const String sameStartDraftRef = 'неотправленный черновик';
  static const String sameStartFooter =
      'Предупреждение не мешает сохранить ремонт';

  /// Под кнопкой создания, когда оборудование уже «В ремонте» (макет 14b).
  static const String createFooterBusy =
      'Оборудование уже «В ремонте» — состояние не изменится';
  static const String closedLoadFailed = 'Не удалось загрузить закрытые '
      'ремонты. Проверьте соединение и потяните вниз.';
  static const String listOfflineHint =
      'Показаны данные с последней синхронизации.';

  // Черновики офлайн-очереди
  static const String draftPill = 'Не отправлено';
  static const String draftWaiting =
      'Без связи с сервером ремонт не отправить — уйдёт сам, как только она '
      'появится. Данные можно скопировать и передать администратору.';

  /// По оборудованию уже лежит неотправленный черновик. Показывается и в
  /// карточке скана (при попытке завести ремонт), и в самой форме создания —
  /// текст один, поэтому и константа одна.
  static const String understand = 'Понятно';

  /// Оборудование занято ремонтом другого сотрудника. Такой ремонт приложение
  /// не кэширует — о нём известно только по серверному `has_open_repair`,
  /// поэтому ни номера, ни перехода в карточку предложить нельзя.
  /// Запасная подпись состояния «В ремонте» — если справочник состояний ещё
  /// не загрузился и подставить название оттуда неоткуда.
  static const String equipmentInRepair = 'В ремонте';

  static const String draftDeleteTitle = 'Удалить черновик?';

  static String draftDeleteBody(String equipmentName) =>
      'Ремонт по оборудованию «$equipmentName» не будет создан.';

  /// Черновик, чей ремонт сервер уже принял: не доехали только снимки и
  /// заполненный расход. Говорить «ремонт не будет создан» здесь нельзя —
  /// он создан, и оборудование уже числится в ремонте.
  static const String draftDeleteCreatedTitle = 'Удалить неотправленное?';

  static String draftDeleteCreatedBody(String equipmentName) =>
      'Ремонт по оборудованию «$equipmentName» уже создан на сервере — '
      'удалятся только неотправленные фотографии и расход ЗИП.';

  static const String draftDeleteCreatedNote =
      'Сам ремонт останется открытым, а оборудование — в состоянии «В '
      'ремонте». Закрыть или отменить его может только администратор.';

  /// Последствие удаления — отдельной плашкой в диалоге подтверждения.
  static const String deleteIrreversible =
      'Восстановить данные будет нельзя. Если они ещё нужны — сначала '
      'скопируйте их.';

  // Истёкшая сессия
  static const String authExpiredTitle = 'Сессия истекла';
  static const String authExpiredBody =
      'Неотправленное сохранено на устройстве. Войдите заново — отправка '
      'продолжится сама.';
  static const String authExpiredAction = 'Войти заново';

  // Форма создания
  static const String createTitle = 'Новый ремонт';
  static const String createOfflineHint =
      'Ремонт сохранится на устройстве и отправится, когда связь появится.';
  static const String createEquipmentLocked =
      'Выбрано автоматически при переводе в ремонт';
  static const String labelResponsible = 'ОТВЕТСТВЕННЫЙ';
  static const String responsibleSelf = 'Вы';
  static const String responsibleHint = 'Ремонт оформляется на вас';
  static const String labelNorm = 'НОРМА РАСХОДА ЗИП';
  static const String normNotSet = 'Не задана';
  static const String normHint =
      'Если выбрать норму, плановые количества ЗИП подставятся в ремонт';
  static const String labelComponent = 'КОМПОНЕНТ ОБОРУДОВАНИЯ';
  static const String componentAllEquipment = 'Всё оборудование';
  static const String componentAllEquipmentOption =
      'Всё оборудование (без компонента)';
  static const String componentHint =
      'Необязательно — можно указать конкретный блок или узел';
  static const String componentSheetTitle = 'Компонент оборудования';
  static const String componentSearchHint = 'Поиск по наименованию и коду';
  static const String componentClearTooltip = 'Сбросить компонент';
  static const String componentLoading = 'Загружаем структуру…';
  static const String componentDenied = 'Нет доступа к структуре оборудования';
  static const String componentLoadFailed =
      'Не удалось загрузить структуру оборудования';
  static const String componentEmpty = 'У оборудования нет активных компонентов';
  static const String componentStructureUnavailable =
      'Структура оборудования недоступна';
  static const String componentNothingFound = 'Компоненты не найдены';
  static const String componentRetry = 'Повторить';
  static const String componentUnavailableReset = 'Компонент больше недоступен';
  static String componentExpandTooltip(String name) => 'Раскрыть «$name»';
  static String componentCollapseTooltip(String name) => 'Свернуть «$name»';
  static const String componentKindBlock = 'Блок';
  static const String componentKindNode = 'Узел';
  static const String labelStartedAt = 'ДАТА И ВРЕМЯ НАЧАЛА';
  static const String labelComment = 'КОММЕНТАРИЙ';
  static const String commentHint = 'Опишите планируемые работы…';
  static const String createSubmit = 'Создать ремонт';

  /// Дата начала в будущем — ремонт планируется (макет 14c).
  static const String createSchedule = 'Запланировать';
  static const String createSubmitting = 'Создаём…';

  /// Часовой пояс у даты начала — того времени, что на экране (`CompanyTime`):
  /// [offset] и [zoneName] компании, без пояса компании — телефона. «МСК»
  /// только у самой Москвы: тот же сдвиг бывает и у других поясов.
  static String timeZone(Duration offset, {String? zoneName}) {
    if (offset == const Duration(hours: 3) &&
        (zoneName == null || zoneName == CompanyTime.moscow)) {
      return 'МСК (UTC+3)';
    }
    final sign = offset.isNegative ? '−' : '+';
    final abs = offset.abs();
    final hours = abs.inHours;
    final minutes = abs.inMinutes % 60;
    return minutes == 0
        ? 'UTC$sign$hours'
        : 'UTC$sign$hours:${minutes.toString().padLeft(2, '0')}';
  }

  static const String createFooter =
      'Оборудование перейдёт в состояние «В ремонте»';
  static const String normSheetTitle = 'Норма расхода ЗИП';
  static const String normLoadFailed =
      'Не удалось загрузить нормы расхода. Проверьте соединение.';
  static const String normsEmpty = 'Для этого оборудования нет норм расхода';
  static const String timeSheetTitle = 'Время начала';

  /// Подпись над календарём — в том же виде, что «С даты» и «По дату» в
  /// фильтре периода: строчными, а не капсом секционной подписи формы.
  static const String labelStartedAtField = 'Дата начала';

  static String responsibleYou(String name) => '$name (вы)';

  // Окно выбора ЗИП
  static const String pickerTitle = 'Выбор ЗИП';
  static const String pickerHint = 'Поиск по названию или артикулу';
  static const String pickerAdded = 'Добавлено';
  static const String pickerCatalogEmpty = 'Справочник ЗИП ещё не загружен.';
  static const String pickerRefine = 'Попробуйте изменить запрос.';

  static String pickerAsOf(String freshness) =>
      'Поиск по сохранённому справочнику, остатки $freshness';
}

/// Строки карточки ремонта — продолжение [RepairStrings]; отдельный класс
/// только чтобы список констант оставался обозримым.
class RepairCardStrings {
  RepairCardStrings._();

  // Ремонт изменили на сервере (412 на If-Match, бэкенд `d22727e`).
  static const String changedOnServerReason =
      'Ремонт изменили на сервере после того, как вы открыли карточку. '
      'Ваша правка не отправлена. Проверьте, что там сейчас, и решите, '
      'отправлять ли её.';
  static const String changedOnServerSnack =
      'Ремонт изменили на сервере — правка не отправлена';
  static const String serverNowLabel = 'Сейчас на сервере';
  static String serverNowStatus(String status) => 'Статус: $status';
  static String serverNowComponent(String path) => 'Компонент: $path';
  static String serverNowComment(String comment) =>
      comment.isEmpty ? 'Комментария нет' : 'Комментарий: $comment';
  static String serverNowConsumptions(int count) =>
      count == 0 ? 'Расхода ЗИП нет' : 'Позиций расхода ЗИП: $count';
  static const String sendMine = 'Отправить мою правку';
  static const String discardMine = 'Отменить мою правку';
  static const String discardNeedsConnection =
      'Чтобы отменить правку и загрузить ремонт с сервера, нужна связь';

  /// Удаление правки не завершилось: не удалось убрать исходный черновик, из
  /// которого она перенесена (`deletePendingRepairUpdate` вернул `false`).
  static const String deleteUnsentIncomplete =
      'Удалить правку не получилось — она осталась на телефоне. '
      'Попробуйте ещё раз';

  /// Заголовок над причиной отказа конкретного снимка — в просмотре кадра.
  /// Сама причина — готовая фраза ([PhotoUploadRejectedException] или
  /// перевод ответа сервера) и выводится как есть.
  static const String photoRejectedTitle = 'Снимок не отправлен';

  /// Удаление отклонённой правки существующего ремонта из блока «Не
  /// отправлено»: сервер её не принял, и сама она не уйдёт.
  static const String deleteUnsent = 'Удалить неотправленное';
  static const String deleteDraft = 'Удалить черновик';
  static String deleteUnsentBody(String equipmentName) =>
      'Комментарий, расход ЗИП и снимки этой правки ремонта по оборудованию '
      '«$equipmentName» на сервер не попали и будут удалены с телефона. Сам '
      'ремонт на сервере не изменится.';

  /// Ремонт уже отправлен на проверку, а снимки добавили, пока шла отправка:
  /// «На рассмотрении» сервер их не принимает.
  static const String photosAfterSubmit =
      'Ремонт уже на рассмотрении — снимки, добавленные во время отправки, '
      'сервер не принял. Скопируйте данные или удалите неотправленное.';

  // Карточка
  static const String title = 'Ремонт';
  static const String loadFailedTitle = 'Не удалось загрузить ремонт';

  /// Ремонт есть, но обходчику больше не виден: передан другому или его
  /// доступ поменяли. Не «не загрузился» — повтор тут не поможет.
  static const String outOfScopeTitle = 'Нет доступа к ремонту';
  static const String outOfScopeHint =
      'Ремонт передали другому сотруднику или изменился ваш доступ. Если он '
      'нужен для работы, обратитесь к руководителю.';
  static const String toRepairs = 'К ремонтам';

  /// Плашка на карточке ремонта вне области, когда на ней неотправленная
  /// правка: карточку не прячем, чтобы её можно было забрать.
  static const String outOfScopeBanner =
      'Нет доступа к ремонту — его передали другому сотруднику или изменился '
      'ваш доступ. Неотправленные данные можно скопировать или удалить.';

  /// Действие подтвердили (или сняли кадр), а доступ к ремонту за это время
  /// пропал: ни отправлять, ни класть в очередь уже нельзя.
  static const String outOfScopeAction =
      'Нет доступа к ремонту — изменения не сохранены';
  static const String loadFailedHint = 'Проверьте соединение и потяните вниз.';
  static const String staleDataBanner =
      'Показаны сохранённые данные — подробности не загрузились. Потяните '
      'вниз, чтобы повторить.';

  /// Подробностей нет, и карточка заперта: правка уходит целиком, а пустые
  /// поля затёрли бы сохранённые на сервере комментарий и расход.
  static const String staleDataLockedBanner =
      'Подробности ремонта не загрузились. Править его можно после загрузки, '
      'иначе сохранённые комментарий и расход затрутся.';
  static const String retryLoad = 'Повторить загрузку';
  static const String lockedClosed =
      'Ремонт закрыт — редактирование недоступно';

  /// Формулировка из п. 4.3.14 отчёта: обходчику важно не «нельзя править», а
  /// что ремонт ушёл дальше по процессу и его смотрит человек.
  static const String lockedUnderReview =
      'Ремонт отправлен на рассмотрение, данные проверит администратор';

  /// Запланированный ремонт (макеты 14d, 14d-2) — тексты как в веб-админке.
  static String scheduledOn(String startsAt) =>
      'Ремонт запланирован на $startsAt. До его начала состояние '
      'оборудования не изменится';

  /// Правка ремонта, который перенесли на будущее, пока она ждала в очереди.
  static const String unsentWaitsForStart =
      'Ремонт перенесён на будущее — изменения сохранены и уйдут, когда он '
      'начнётся.';
  static const String scheduledBusyByOther =
      'Этот ремонт ещё не начался. Оборудование находится «В ремонте» по '
      'другому ремонту';

  /// Открытый ремонт заперт ролью доступа: смотреть можно, работать — нет.
  static const String lockedNoAccess =
      'У вашей роли нет доступа к работе с ремонтами — карточку можно только '
      'посмотреть';

  /// Ремонт виден по праву «Ремонты всех исполнителей», но исполнитель —
  /// другой сотрудник: работать над ним может только он.
  static const String lockedNotMine =
      'Ремонт назначен на другого сотрудника — карточку можно только '
      'посмотреть';
  static const String labelDetails = 'ДЕТАЛИ РЕМОНТА';
  static const String labelStartedAt = 'ДАТА НАЧАЛА';

  /// Дата начала ремонта на рассмотрении (макет 14g) — как в вебе.
  static const String startedAtLockedUnderReview =
      'Дату начала нельзя изменить, пока ремонт находится на рассмотрении';
  static const String labelComment = 'КОММЕНТАРИЙ';
  static const String labelPhotos = 'ФОТО';
  static const String labelUnsent = 'НЕ ОТПРАВЛЕНО';

  /// Показывается, если причина отказа почему-то не сохранилась: сам факт
  /// отказа известен по пометке, а текста нет.
  static const String unsentRejectedFallback =
      'Сервер не принял данные. Попробуйте отправить ещё раз или скопируйте '
      'их и передайте администратору.';

  /// Черновик отправлен обходчиком и ждёт связи — править его больше нельзя,
  /// пока отправка не отменена.
  static const String unsentSubmitted =
      'Отправлено на рассмотрение — уйдёт, как только появится связь. Чтобы '
      'снова править, отмените отправку.';
  static const String cancelSubmit = 'Отменить отправку';
  static const String returnToEditing = 'Вернуть в редактирование';
  static const String submittedPhotoErrorHint =
      'Нажмите «Вернуть в редактирование», чтобы удалить или переснять '
      'проблемные фото.';
  static const String discardOfflinePhotosTitle =
      'Нет связи для сохранения фото';
  static const String discardOfflinePhotosBody =
      'Чтобы отменить правку и сохранить неотправленные фото, нужно загрузить '
      'актуальный ремонт с сервера. Без связи можно подождать интернет либо '
      'удалить неотправленную правку целиком вместе с локальными фото.';
  static const String discardNoAccessPhotosTitle =
      'Не удалось загрузить ремонт';
  static const String discardNoAccessPhotosBody =
      'Сервер не отдал актуальный ремонт (нет доступа или ремонт удалён), '
      'поэтому сохранить локальные фото поверх него не получится. Вы можете '
      'оставить запись либо удалить неотправленную правку целиком вместе с '
      'локальными фото.';
  static const String discardDeleteAllConfirm = 'Удалить правку и фото';
  static const String discardWaitConnection = 'Подождать связи';
  static const String commentHint = 'Что было сделано во время ремонта';
  static const String claim = 'Взять в работу';
  static const String save = 'Сохранить';
  static const String submit = 'Отправить';

  static String titleWithId(int id) => 'Ремонт №$id';

  // Реквизиты
  static const String fieldResponsible = 'Ответственный';

  /// Должность, на которую назначен ремонт. Отдельным полем, как в админке:
  /// у ремонта могут быть одновременно и исполнитель, и должность (при
  /// «Взять в работу» сервер должность сохраняет), и склеивать их в одну
  /// строку значило бы прятать одно за другим.
  static const String fieldResponsibleRole = 'Ответственная должность';
  static const String fieldStartedAt = 'Дата начала';
  static const String fieldNorm = 'Норма расхода';
  static const String fieldDuration = 'Длительность';

  /// Момент, когда обходчик закончил работу и отправил ремонт на
  /// рассмотрение. На сервере это `under_review_at`, но для обходчика это
  /// именно окончание его работ — так поле и подписано.
  static const String fieldFinishedAt = 'Дата окончания';
  static const String normNotSet = 'Не задана';
  static const String responsibleNone = 'Не назначен';
  static const String responsibleRoleNone = 'Не назначена';

  // Результаты действий
  static const String submitted = 'Ремонт отправлен на рассмотрение';
  static const String saved = 'Изменения сохранены';
  static const String queuedSubmit =
      'Нет связи. Отправим на рассмотрение, когда она появится';
  static const String queuedSubmitAfterPhotos =
      'Снимки ещё отправляются. На рассмотрение отправим сразу после них';
  static const String queuedSave =
      'Нет связи. Изменения сохранены на устройстве';
  static const String claimNeedsConnection =
      'Чтобы взять ремонт в работу, нужна связь с сервером';
  static const String claimed = 'Ремонт взят в работу';
  static const String normAlreadyFilled = 'Все позиции нормы уже добавлены';
  static const String photoAdded = 'Фото добавлено';
  static const String photoQueued =
      'Нет связи. Фото сохранено и отправится позже';

  // Полоса неотправленного
  static const String unsentSubmitBody =
      'Ремонт уйдёт на рассмотрение, как только появится связь.';
  static const String unsentSaveBody =
      'Сохранены на устройстве и отправятся, как только появится связь.';
  static const String draftWillSubmit =
      'Ремонт создастся и сразу уйдёт на рассмотрение, как только появится '
      'связь.';

  // Фото
  static const String photoTakeShot = 'Сделать фото';
  static const String photoFromGallery = 'Выбрать из галереи';
  static const String photoAdd = 'Добавить фото';
  static const String photosEmpty = 'Фотографии не приложены.';
  static const String close = 'Закрыть';

  // Фактический расход
  static const String consumptionTitle = 'Фактический расход ЗИП';
  static const String consumptionTooltip =
      'Указывать необязательно. Но если хотите, чтобы остатки ЗИП списались '
      'со склада автоматически, — укажите верные значения.';
  static const String consumptionWriteOffNote =
      'Указанные количества спишутся со склада, когда администратор закроет '
      'ремонт.';
  static const String consumptionEmptyNote =
      'Расход не указан — списания со склада не будет.';

  /// Подробности ремонта в этот заход не загрузились, и что записано в
  /// расходе — неизвестно.
  ///
  /// Отдельно от [consumptionEmptyNote] и ровно ради честности: список
  /// ремонтов расход не отдаёт, поэтому пустой блок означал «не знаю», а
  /// подпись утверждала «расхода нет». У ремонта «На рассмотрении» блок ещё и
  /// нередактируем, так что поправить эту «пустоту» обходчик не мог — и
  /// оставался уверен, что расход потерян.
  static const String consumptionUnknownNote =
      'Расход не загружен — нет связи с сервером. Показать его нечем: '
      'подключитесь и потяните карточку вниз.';

  /// Ремонт свой и открыт, но роль не даёт доступа к ЗИП: каталог пуст, и
  /// выбрать позицию не из чего. Расход останется тем, что уже записано.
  static const String consumptionNoAccessNote =
      'У вашей роли нет доступа к ЗИП — расход по ремонту укажет '
      'администратор.';
  static const String addPosition = 'Добавить позицию';
  static const String fillFromNorm = 'Заполнить из нормы';
  static const String removePosition = 'Убрать позицию';

  static String positions(int count) => 'Позиций: $count';

  static String positionsWithOverNorm(int count, int overNorm) =>
      'Позиций: $count · превышений нормы: $overNorm';

  static String norm(String quantity) => 'Норма $quantity';

  static String shortage(String available) =>
      'На складе $available — при закрытии потребуется пополнение';

  static String shortageWithQueued(String available, String queued) =>
      'Доступно $available (ещё $queued в очереди отправки) — при закрытии '
      'потребуется пополнение';

  static const String outOfStock =
      'Нет на складе — списывать будет нечего, потребуется пополнение';

  static String outOfStockWithQueued(String queued) =>
      'Свободного остатка нет (в очереди отправки уже $queued) — потребуется '
      'пополнение';

  // Окно завершения
  static const String finishBodyPrefix = 'Ремонт перейдёт в статус ';
  static const String finishStatusUnderReview = '«На рассмотрении»';
  static const String finishBodySuffix =
      'Отредактировать расход после этого можно только через администратора. '
      'Остатки ЗИП спишутся при закрытии ремонта.';
  static const String finishNoConsumption =
      'Фактический расход не указан — списания ЗИП не будет.';
  static const String finishOffline =
      'Данные сохранены на устройстве и будут отправлены автоматически при '
      'появлении связи.';
  static const String finishAndSave = 'Завершить и сохранить';
  static const String finishCaptionPositions = 'позиции расхода';
  static const String finishCaptionOverNorm = 'превышение нормы';

  static String finishTitle(int repairId) => 'Завершить ремонт №$repairId?';

  static String countOf(int count, int total) => '$count из $total';
}

/// Строки неотправленного в карточке ремонта: причина, по которой ремонт не
/// уехал, и два действия под ней.
///
/// Раньше это был отдельный экран разрешения конфликта. Он показывал
/// комментарий и расход второй раз, поверх той же карточки, а заголовок
/// «Изменения отклонены» настоящую причину не называл. Экран убран, блок
/// переехал вниз формы — часть строк вместе с ним не понадобилась.
class ConflictStrings {
  ConflictStrings._();

  static const String copied = 'Данные скопированы';
  static const String badgeDraft = 'Черновик';

  static const String deleteTitle = 'Удалить мои данные?';
  static const String copyToClipboard = 'Скопировать данные в буфер обмена';
  static const String retry = 'Повторить отправку';

  /// Перенос в уже существующий ремонт — единственный способ не потерять
  /// введённое, когда оборудование занял ремонт самого обходчика.
  static String transferTo(int id) => 'Перенести в ремонт №$id';

  /// Выход из тупика черновика, когда выбранный компонент деактивировали или
  /// удалили: создаём новый черновик на всё оборудование с теми же данными и
  /// снимками.
  static const String recreateWithoutComponent =
      'Создать на всё оборудование';

  /// Замена черновика ремонта после 400 «Норма расхода не найдена для
  /// выбранного оборудования»: создаёт новый черновик без нормы расхода,
  /// сохраняя комментарий, расход, компонент и снимки.
  static const String recreateWithoutNorm = 'Создать без нормы расхода';

  // Текст для буфера обмена. Подписи развёрнутые: сообщение читает не
  // обходчик, а администратор, у которого приложения перед глазами нет.
  static const String clipboardNewRepair = 'Новый ремонт';
  static const String clipboardEquipment = 'Оборудование:';
  static const String clipboardTypeModel = 'Тип/модель:';
  static const String clipboardComponent = 'Компонент:';
  static const String clipboardStatus = 'Статус:';
  static const String clipboardNormItems = 'Состав нормы:';
  static const String clipboardComment = 'Комментарий:';
  static const String clipboardConsumption = 'Фактический расход ЗИП:';
  static const String clipboardStartedAt = 'Дата начала:';
}

/// Строки раздела ЗИП: справочник, фильтры и карточка позиции.
class SparePartStrings {
  SparePartStrings._();

  // Справочник
  static const String searchHint = 'Название или артикул';
  static const String catalogEmptyTitle = 'Справочник ЗИП пуст';
  static const String catalogEmptyHint =
      'Справочник ещё не загружен. Потяните вниз, чтобы синхронизировать.';
  static const String catalogSyncFailedTitle =
      'Не удалось загрузить справочник ЗИП';
  static const String catalogSyncFailedHint =
      'Сервер временно занят или недоступен. Потяните вниз или нажмите «Повторить».';
  static const String nothingFound = 'Ничего не найдено';
  static const String refineHint = 'Измените запрос или сбросьте фильтры.';

  static String stockAsOf(String freshness) => 'Остатки $freshness';

  static const String freshnessJustNow = 'обновлены только что';

  static String freshnessMinutes(int minutes) =>
      'обновлены $minutes ${_minutesWord(minutes)} назад';

  static String freshnessToday(String time) => 'на сегодня $time';

  static String freshnessOn(String date, String time) => 'на $date $time';

  /// Склонение: «1 минуту», «2 минуты», «5 минут».
  static String _minutesWord(int n) {
    final mod10 = n % 10;
    final mod100 = n % 100;
    if (mod10 == 1 && mod100 != 11) return 'минуту';
    if (mod10 >= 2 && mod10 <= 4 && (mod100 < 10 || mod100 >= 20)) {
      return 'минуты';
    }
    return 'минут';
  }

  // Фильтры
  static const String reset = 'Сбросить';
  static const String labelWarehouse = 'СКЛАД';
  static const String labelGroup = 'ГРУППА НОМЕНКЛАТУРЫ';
  static const String labelAvailability = 'НАЛИЧИЕ';
  static const String toggleAll = 'Все';
  static const String toggleInStock = 'В наличии';
  static const String noFacetsInStock =
      'В наличии нет позиций со складом или группой номенклатуры.';
  static const String noFacets =
      'В справочнике нет позиций со складом или группой номенклатуры — '
      'фильтровать нечего.';

  static String showResults(String positions) => 'Показать $positions';

  // Строка справочника
  static String article(String code) => 'Арт. $code · ';

  static String inStock(String quantity) => 'На складе: $quantity';
  static const String stockVerifying = 'Остаток уточняется';

  // Карточка позиции
  static const String cardTitle = 'Позиция ЗИП';
  static const String notFoundTitle = 'Позиция не найдена';
  static const String notFoundHint =
      'Обновите справочник ЗИП и попробуйте снова.';
  static const String retry = 'Повторить';
  static const String currentStock = 'ТЕКУЩИЙ ОСТАТОК';
  static const String availabilityIn = 'В наличии';
  static const String availabilityBelowMinimum = 'Ниже минимума';
  static const String availabilityOut = 'Нет в наличии';
  static const String fieldWarehouse = 'Склад';
  static const String fieldGroup = 'Группа';
  static const String fieldArticle = 'Артикул';
  static const String fieldAccount = 'Счёт учёта';

  static String minimum(String value) => 'минимум $value';

  static String stockNorm(String value) => 'норма $value';

  static const String refreshFailed =
      'Не удалось обновить остатки. Показаны прежние данные.';

  // Выбор периода — общий лист `showDateRangeSheet`, который остался у
  // создания ремонта. Ленты движений ЗИП в приложении нет, её тексты удалены.
  static const String periodFrom = 'С даты';
  static const String periodTo = 'По дату';
  static const String done = 'Готово';
}

/// Тексты раздела фактического расхода ЗИП на экране результата скана.
///
/// Отдельно от [RepairCardStrings]: сам блок общий с карточкой ремонта, но
/// момент списания разный — у ремонта склад уменьшает администратор при
/// закрытии, у осмотра это происходит сразу после отправки.
class InspectionConsumptionStrings {
  static const String writeOffNote =
      'Указанные количества спишутся со склада сразу после отправки осмотра.';
  static const String emptyNote =
      'Расход не указан — списания со склада не будет.';

  static const String confirmEmptyTitle = 'Расход ЗИП не заполнен';
  static const String confirmEmptyBody =
      'Задача закроется, но со склада ничего не спишется. Отправить осмотр '
      'без расхода?';

  /// Тот же смысл, но для нескольких выбранных задач. Отдельный текст нужен,
  /// потому что причина другая: расход не «забыли заполнить» — его негде было
  /// указать, раздел при множественном выборе не показывается. Обходчик должен
  /// понять, что дело в выборе, а не в его невнимательности.
  static const String confirmMultiTaskTitle = 'Расход ЗИП не будет записан';
  static const String confirmMultiTaskBody =
      'Выбрано несколько задач — указать расход по ним нельзя. Задачи '
      'закроются, но со склада ничего не спишется. Отправить осмотр?';

  /// Указано больше, чем есть на складе по локальному справочнику.
  ///
  /// Не запрет, а предупреждение: без сети остатки могли устареть, и
  /// утверждать, что списание не пройдёт, приложение не вправе. Но и молчать
  /// нельзя — раньше обходчик видел красную плашку под расходом, отправлял
  /// осмотр и получал отказ 409, который приходилось разбирать на отдельном
  /// экране.
  static const String confirmShortageTitle = 'На складе меньше, чем указано';

  static String confirmShortageBody(String positions) =>
      'Не хватает: $positions.\n\nПо данным справочника списать столько '
      'нельзя — сервер, скорее всего, отклонит осмотр. Всё равно отправить?';

  /// Одна строка перечня: «Болт 6009-40 (на складе 3 шт)».
  static String shortagePosition(String name, String available) =>
      '$name (на складе $available)';

  static String shortagePositionWithQueued(
    String name,
    String available,
    String queued,
  ) =>
      '$name (доступно $available, ещё $queued в очереди)';

  /// Позиции, которой на складе нет вовсе, остаток не пишем — «на складе 0»
  /// читается хуже, чем прямая формулировка.
  static String shortagePositionEmpty(String name) => '$name (нет на складе)';

  static String shortagePositionEmptyWithQueued(String name, String queued) =>
      '$name (нет свободного остатка, в очереди уже $queued)';
}

/// Тексты очереди отправки осмотров: причины отказа и полоса на главной.
class ScanQueueStrings {
  static const String errorAuthExpired =
      'Сессия истекла. Войдите в приложение заново.';
  static const String errorNoConnection =
      'Нет связи с сервером. Проверьте интернет и повторите.';
  static const String errorGeneric = 'Сервер не принял осмотр';

  /// Доработку сдали на прежний возврат, а проверяющий успел вернуть задачу
  /// ещё раз. Сданное сервер не примет — задача снова в списке с новой
  /// причиной.
  static const String errorReworkOutdated =
      'Задачу вернули на доработку ещё раз — удалите этот осмотр и выполните '
      'задачу заново, с учётом новой причины';

  /// Сервер не видит оборудование осмотра. С бэкенда `06b145f` обходчик с
  /// правом осмотра видит оборудование всей компании, и чаще всего это
  /// значит «удалено». «Нет доступа» остаётся вторым вариантом: сервер
  /// прошлой версии без флага «Осмотр без QR» и роль без права осмотра.
  ///
  /// Текст хранится в очереди как причина отказа и по нему узнаётся
  /// (`isEquipmentNotFoundReason`). Меняя формулировку, прежнюю добавьте в
  /// словарь `scan_error_messages.dart` (`_legacyEquipmentNotFound`).
  static const String errorEquipmentNotFound =
      'Сервер не нашёл это оборудование — возможно, его удалили или у вас нет '
      'к нему доступа. Обратитесь к администратору.';

  /// Перевод `InsufficientStockError.detail` — сервер отдаёт его по-английски
  /// намеренно и локализацию оставляет клиенту.
  static const String errorInsufficientStock =
      'Недостаточно ЗИП на складе для списания';

  /// Задачу **закрыл** другой исполнитель (`inspection_closed_by_other`).
  /// Окончательно — закрытый результат не переназначают, повтор не поможет.
  ///
  /// Эти строки и [errorNoRights] — ещё и признаки вида отказа: в очереди
  /// хранится текст, и экран разбора узнаёт отказ по нему. Менять текст
  /// можно, но тогда записи, отклонённые с прежним, станут «прочими».
  static const String errorClosedByOther =
      'Задачу уже выполнил и закрыл другой исполнитель — ваш результат сервер '
      'не примет';

  /// Причина, которой прошлая версия помечала **оба** конфликта —
  /// `inspection_closed_by_other` и `already_taken`. Новые отказы ею не
  /// помечаются; она только узнаёт записи, уже лежащие в очередях.
  ///
  /// Какой из двух это был, по ней не сказать, поэтому повтор доступен:
  /// закрытую задачу сервер отклонит снова, уже точным кодом, и запись
  /// получит окончательную причину; переназначенную обратно — примет.
  static const String errorTakenOrClosedLegacy =
      'Задачу уже выполнил другой исполнитель — ваш результат сервер не '
      'примет';

  /// Задачу **взял в работу** другой исполнитель, но ещё не закрыл
  /// (`already_taken`). Не окончательно: администратор может переназначить
  /// её обратно, и тогда сохранённый результат примут — повтор доступен.
  static const String errorTakenByOther =
      'Задачу взял в работу другой исполнитель. Если её переназначат на вас, '
      'повторите отправку';

  /// Нет права на действие, направление или подразделение. Поправимо: когда
  /// администратор вернёт доступ, запись уйдёт сама.
  static const String errorNoRights =
      'У вашей роли нет прав на это действие. Запись сохранена и уйдёт, '
      'когда администратор вернёт доступ';

  /// Сервер не нашёл задачу, которую закрывает результат (404, бэкенд
  /// `29443f3`): в вебе удалили задачу или оборудование, а невзятую задачу
  /// перенесли на другое направление. Запись с фото остаётся на телефоне,
  /// пока обходчик сам её не удалит. Признак вида отказа, как и строки выше
  /// (`isTaskWithdrawnReason`).
  /// Экземпляр календарной задачи пропущен: по расписанию выдан следующий, а
  /// этот сервер снял (`missed`, бэкенд `5a789dc`). Окончательно — снятый
  /// экземпляр не вернётся. Признак вида отказа (`isTaskMissedReason`).
  static const String errorTaskMissed =
      'Задача пропущена: по расписанию уже выдана следующая. Результат с фото '
      'сохранён на телефоне';

  static const String errorTaskWithdrawn =
      'Задачу сняли: её или оборудование удалили, либо передали задачу '
      'другому направлению. Результат с фото сохранён на телефоне';

  /// Ключ записи уже использован для запроса с другими данными (409
  /// `idempotency_key_conflict`, бэкенд `81f644c`). Окончательно.
  static const String errorKeyConflict =
      'Эта запись уже отправлялась с другими данными. Удалите её и внесите '
      'заново.';

  /// Конфликт закрытия осмотра (409 `inspection_result_conflict`, бэкенд
  /// `188aa07`): автоповторы остановлены, данные и фото сохранены для сверки.
  static const String errorInspectionResultConflict =
      'Нужна сверка. Ваши данные и фотографии сохранены';

  /// Устаревшая версия задачи (412 `stale_revision`).
  static const String errorStaleRevision =
      'Задача изменилась на сервере — обновите данные и проверьте результат';

  /// Фотография в осмотре превышает серверный лимит 10 МБ (413).
  static const String errorPhotoTooLarge =
      'Фото больше 10 МБ — переснимите его.';

  /// Файл не является поддерживаемым изображением (`file_validation.py`).
  static const String errorPhotoInvalidFormat =
      'Файл не является изображением — переснимите фото.';

  /// Пустой файл изображения (`file_validation.py`).
  static const String errorPhotoEmpty =
      'Снимок пустой — переснимите фото.';

  static const String rejectedTitle = 'Осмотры не отправлены';
  static const String rejectedAction = 'Разобраться';
  static const String rejectedUnknownEquipment = 'Оборудование не указано';

  static String rejectedCount(int count) {
    final mod10 = count % 10;
    final mod100 = count % 100;
    if (mod10 == 1 && mod100 != 11) return '$count осмотр отклонён сервером';
    if (mod10 >= 2 && mod10 <= 4 && (mod100 < 10 || mod100 >= 20)) {
      return '$count осмотра отклонено сервером';
    }
    return '$count осмотров отклонено сервером';
  }
}

/// Тексты отклонённой наработки.
///
/// Отдельно от [ScanQueueStrings]: разбор у них разный. У осмотра есть экран
/// разрешения конфликта — там правят расход ЗИП; наработка это одно число, и
/// сделать с ней можно только два — повторить или выбросить.
class UsageQueueStrings {
  UsageQueueStrings._();

  static const String rejectedTitle = 'Наработка не отправлена';

  static String rejectedCount(int count) {
    final mod10 = count % 10;
    final mod100 = count % 100;
    if (mod10 == 1 && mod100 != 11) return '$count запись отклонена сервером';
    if (mod10 >= 2 && mod10 <= 4 && (mod100 < 10 || mod100 >= 20)) {
      return '$count записи отклонено сервером';
    }
    return '$count записей отклонено сервером';
  }

  static const String sheetTitle = 'Отклонённая наработка';

  /// Пояснение под заголовком. Главное, что должен понять обходчик: задачи
  /// эти записи больше не держат — раньше держали, и в этом был весь ущерб.
  static const String sheetHint =
      'Сервер отказался принять эти показания. Закрытие задач они больше не '
      'задерживают: осмотры уходят своим чередом — кроме осмотра, в котором '
      'вы внесли только наработку: он ждёт её. Повторите отправку, если '
      'причину устранили, либо удалите запись — показание снимется заново при '
      'следующем сканировании.';

  static const String unknownEquipment = 'Оборудование не указано';

  static String value(String value) => 'Показание: $value';

  /// Комментарий осмотра, который создаётся, когда обходчик внёс только
  /// наработку. Без него в истории осмотров была бы пустая запись «Осмотр
  /// оборудования», и не понять, зачем подходили.
  static String inspectionComment(List<String> readings) =>
      'Наработка: ${readings.join(', ')}';

  static const String retry = 'Повторить';
  static const String sentSuccess = 'Показание отправлено';
  static const String copiedSnack = 'Данные показания скопированы в буфер';
  static const String deferredOffline =
      'Нет связи с сервером — показание сохранено в очереди и отправится '
      'автоматически';
  static const String retryFailed =
      'Не удалось повторить отправку. Попробуйте ещё раз.';
  static const String deleteFailed =
      'Не удалось удалить показание. Попробуйте ещё раз.';
  static const String linkedInspectionNote =
      'Связан с ожидающим осмотром («только наработка»)';
  static const String delete = 'Удалить';
  static const String deleteTitle = 'Удалить наработку?';

  /// [withInspection] — к показанию привязан осмотр «только наработка»: он
  /// удалится вместе с ним (см. `DataProvider.deleteRejectedUsage`), и
  /// обходчик должен знать об этом до нажатия.
  static String deleteBody(String equipment, {bool withInspection = false}) =>
      'Показание по «$equipment» будет удалено без отправки на сервер. Снять '
      'его заново можно при следующем сканировании оборудования.'
      '${withInspection ? ' Вместе с ним удалится осмотр, созданный по этому '
          'показанию, и приложенные к нему фото.' : ''}';

  static const String close = 'Закрыть';
}

/// Тексты экрана разрешения конфликта при отправке осмотра.
class ScanConflictStrings {
  static const String title = 'Осмотр не отправлен';
  static const String reasonLabel = 'ПРИЧИНА ОТКАЗА';
  static const String dataLabel = 'ВАШИ ДАННЫЕ';
  static const String shortageLabel = 'ЧЕГО НЕ ХВАТАЕТ НА СКЛАДЕ';
  static const String commentLabel = 'Комментарий';
  static const String consumptionLabel = 'Фактический расход ЗИП';
  static const String noComment = 'Без комментария';
  static const String noConsumption = 'Расход не указан';

  static const String askAdminTitle = 'Обратитесь к администратору';
  static const String askAdminBody =
      'Попросите пополнить остатки на складе. После этого вернитесь сюда и '
      'повторите отправку — осмотр всё это время хранится на устройстве.';
  static const String copy = 'Скопировать список';
  static const String copied = 'Список скопирован';
  static const String copyData = 'Скопировать данные осмотра';
  static const String dataCopied = 'Данные скопированы';
  static const String dataCopiedSnack = 'Данные осмотра скопированы в буфер';

  static const String retry = 'Повторить отправку';
  static const String sending = 'Отправка…';
  static const String sentSuccess = 'Осмотр отправлен';
  static const String deferredOffline =
      'Нет связи с сервером — осмотр сохранён в очереди и отправится '
      'автоматически';
  static const String waitingForUsage =
      'Осмотр сохранён в очереди и отправится после показаний наработки';
  static const String retryFailed =
      'Не удалось повторить отправку. Попробуйте ещё раз.';
  static const String deleteFailed =
      'Не удалось удалить осмотр. Попробуйте ещё раз.';

  /// Заголовок кнопки, когда обходчик поправил количества. Отличается от
  /// [retry] намеренно: «повторить» и «отправить исправленное» — разные
  /// действия, и путать их нельзя. Повтор без правки при неизменившемся складе
  /// даст тот же отказ.
  static const String retryEdited = 'Отправить исправленное';

  /// Уменьшить всё, чего не хватает, до остатка на складе — одним нажатием
  /// вместо перебора счётчиков. Обычно обходчику нужно ровно это.
  static const String reduceToAvailable = 'Уменьшить до остатка';

  /// Отправить осмотр (фото, комментарий, закрытие задачи, расход ЗИП),
  /// отбросив только показание наработки, которое сервер отклонил.
  static const String sendWithoutUsage = 'Отправить без наработки';
  static const String usageRefusedHint =
      'Сервер не принял показание наработки. Вы можете отправить сам осмотр '
      '(фотографии, комментарий и расход ЗИП) без наработки, а верное '
      'показание внести позже.';

  /// Отправить осмотр без фотографий при отказе по размеру файла (> 10 МБ),
  /// если в осмотре есть другие данные.
  static const String sendWithoutFiles = 'Отправить без фото';
  static const String photoTooLargeWithDataHint =
      'Снимок превышает допустимый размер 10 МБ. Можно отправить осмотр без '
      'фото либо удалить его и переснять заново.';
  static const String photoTooLargeFinalHint =
      'Снимок превышает допустимый размер 10 МБ, а других данных в осмотре '
      'нет. Удалите запись и переснимите фото.';
  static const String photoRefusedWithDataHint =
      'Сервер не принял фотографию (превышен размер, повреждён файл или '
      'неподдерживаемый формат). Можно отправить осмотр без фото либо удалить '
      'его и переснять заново.';
  static const String photoRefusedFinalHint =
      'Сервер не принял фотографию, а других данных в осмотре нет. Удалите '
      'запись и переснимите фото.';

  /// Подсказка при отказе 400 «Один или несколько ЗИП не найдены»: позиция
  /// удалена или недоступна в справочнике, её можно убрать из расхода прямо на
  /// экране конфликта.
  static const String missingSparePartHint =
      'Одна или несколько позиций ЗИП удалены или перенесены на сервере. '
      'Удалите недоступную позицию из расхода и нажмите «Отправить '
      'исправленное».';
  static const String missingSparePartFixedHint =
      'Список ЗИП обновлён — нажмите «Отправить исправленное».';

  /// Отправить осмотр без привязки к удалённой типовой неисправности
  /// (`404 Fault not found`), сохранив фото, комментарий, задачу и расход.
  static const String sendWithoutFault = 'Отправить без неисправности';
  static const String missingFaultWithDataHint =
      'Выбранная типовая неисправность удалена на сервере. Можно отправить '
      'осмотр без привязки к ней, сохранив комментарий, фото и остальные '
      'данные.';
  static const String missingFaultFinalHint =
      'Выбранная типовая неисправность удалена на сервере, а других данных в '
      'осмотре нет. Удалите запись и при необходимости создайте новый осмотр.';

  /// Подсказки для окончательных отказов (без кнопки «Повторить отправку»).
  static const String reworkOutdatedHint =
      'Пока осмотр ждал отправки, проверяющий снова вернул задачу на '
      'доработку. Скопируйте важное, удалите этот осмотр и выполните задачу '
      'заново.';
  static const String keyConflictHint =
      'Этот осмотр уже отправлялся на сервер с другими данными. Скопируйте '
      'важное, удалите запись и при необходимости внесите осмотр заново.';
  static const String resultConflictHint =
      'На сервере уже есть результат по этой задаче, и автоматически '
      'подтвердить совпадение не удалось. Сверьте ваши данные с принятым '
      'результатом ниже.';
  static const String resultConflictMatchHint =
      'Принятый на сервере результат совпадает с вашей записью. Можно '
      'подтвердить удаление локальной копии.';
  static const String resultConflictDiffHint =
      'Ваш результат отличается от принятого на сервере. Запись и фотографии '
      'сохранены на телефоне для разбора.';
  static const String staleRevisionHint =
      'Задача изменилась на сервере с момента открытия. Обновите данные, '
      'проверьте актуальное состояние задачи и при необходимости выполните '
      'её заново.';
  static const String serverResultLabel = 'РЕЗУЛЬТАТ НА СЕРВЕРЕ';
  static const String serverResultLoading = 'Загружаем результат с сервера…';
  static const String serverResultOffline =
      'Для загрузки результата с сервера нужна связь. Ваши данные и '
      'фотографии сохранены на телефоне.';
  static const String serverResultUnavailable =
      'Не удалось загрузить результат с сервера. Ваши данные и фотографии '
      'сохранены на телефоне.';
  static const String serverResultNotFound =
      'Задача не найдена на сервере или недоступна по текущим правам. Ваши '
      'данные и фотографии сохранены на телефоне.';
  static const String serverInspectorLabel = 'Исполнитель';
  static const String serverClosedAtLabel = 'Закрыт';
  static const String serverStatusLabel = 'Статус';
  static const String compareMatchBadge = 'Совпадает с сервером';
  static const String compareDiffBadge = 'Есть отличия от сервера';
  static const String compareManualBadge = 'Нужна ручная сверка';
  static const String compareDiffComment = 'Комментарий отличается';
  static const String compareDiffConsumption = 'Расход ЗИП отличается';
  static const String compareDiffPhotos = 'Фотографии отличаются';
  static const String comparePhotosManualNote =
      'Сервер не передал контрольную сумму фото — сверьте снимки вручную';
  static const String comparePhotosCorruptedNote =
      'Часть локальных фотографий повреждена — сверьте снимки вручную';
  static const String compareUsageManualNote =
      'В локальном осмотре есть показания наработки — они не сверяются с сервером автоматически';
  static const String deleteLocalCopy = 'Удалить локальную копию';
  static const String deleteLocalCopyTitle = 'Удалить локальную копию?';
  static const String resultConflictDeleteMatchBody =
      'Ваши данные совпадают с результатом на сервере. Локальная копия будет '
      'удалена с телефона.';
  static const String resultConflictDeleteDiffBody =
      'Ваш результат отличается от принятого на сервере и будет удалён с '
      'телефона безвозвратно. Принятый на сервере результат не изменится.';
  static const String refreshServerResult = 'Повторить загрузку';
  static const String refreshTasks = 'Обновить данные';
  static const String refreshingTasks = 'Обновление…';
  static const String tasksRefreshed = 'Данные обновлены';
  static const String noPhotos = 'Нет фото';
  static String photosCount(int count) =>
      count <= 0 ? noPhotos : '$count шт.';
  static const String componentRefusedFinalHint =
      'Компонент недоступен, и отправить осмотр без него сервер также не '
      'принял. Скопируйте важное для руководителя и удалите осмотр.';

  /// Подсказка после уменьшения расхода ЗИП до остатков на складе.
  static const String stockFixedHint =
      'Количество приведено к остаткам — нажмите «Отправить исправленное».';

  static const String delete = 'Удалить осмотр';
  static const String deleteTitle = 'Удалить осмотр?';
  static const String deleteBody =
      'Данные осмотра будут потеряны безвозвратно, а закрытая им задача снова '
      'станет активной после синхронизации.';

  /// Удаление прямого осмотра без привязанной задачи (включая задачу
  /// «Проблема»): закрывать и возвращать в список задач здесь нечего.
  static const String deleteDirectBody =
      'Данные осмотра и фотографии будут удалены с телефона безвозвратно.';

  /// Удаление осмотра по задаче, которую взял другой исполнитель (или запись
  /// прошлой версии — взял либо закрыл): задача остаётся за ним, активной
  /// у этого обходчика она не станет.
  static const String deleteTakenBody =
      'Данные вашего осмотра будут потеряны безвозвратно. Задача останется у '
      'другого исполнителя.';

  /// Удаление осмотра по задаче, которую уже закрыл другой исполнитель: она
  /// активной не станет, пропадают только данные этого обходчика.
  static const String deleteClosedBody =
      'Данные вашего осмотра будут потеряны безвозвратно. Задача останется '
      'выполненной другим исполнителем.';

  static const String genericHint =
      'Отправку можно повторить — например если причина уже устранена. Если '
      'нет, осмотр придётся удалить и снять заново.';

  /// Задачу сняли на сервере. Её могут вернуть (направление поменяют
  /// обратно) — повтор остаётся; иначе результат придётся удалить, и
  /// обходчик должен успеть передать важное руководителю.
  static const String withdrawnHint =
      'Если задачу вернут вам, нажмите «Повторить отправку». Если нет — '
      'передайте важное из результата руководителю и удалите осмотр. До '
      'этого он с фото хранится на телефоне.';

  /// Удаление результата по снятой задаче: активной она не станет, на
  /// сервере её уже нет.
  static const String deleteWithdrawnBody =
      'Результат с фото будет удалён с телефона безвозвратно. Задачи на '
      'сервере уже нет.';

  /// Задача пропущена — повтор не поможет, кнопки повтора нет (решение
  /// 18.11: результат на новую задачу не переносим).
  static const String missedHint =
      'Эту задачу уже не выполнить: выдана следующая, она в списке задач. '
      'Если в результате есть что-то важное — передайте руководителю, затем '
      'удалите осмотр. До этого он с фото хранится на телефоне.';

  static const String deleteMissedBody =
      'Результат с фото будет удалён с телефона безвозвратно. Пропущенная '
      'задача на сервере уже закрыта для выполнения.';

  static const String photosLabel = 'Фотографии';
  static const String taskLabel = 'Задача';
  static const String usageLabel = 'Наработка';
  static const String problemLabel = 'Проблема';
  static const String priorityLabel = 'Приоритет';
  static const String unknownTypicalProblem = 'Типовая неисправность';

  /// Задачу закрыл другой исполнитель — повтор не поможет, кнопки повтора
  /// нет. Обходчику важно знать, что работа сделана, и что его данные можно
  /// сохранить себе, прежде чем удалить.
  static const String closedByOtherHint =
      'Эту задачу уже выполнил другой исполнитель, она закрыта. Если в вашем '
      'осмотре есть что-то важное — комментарий или расход, — передайте это '
      'руководителю, затем удалите осмотр.';

  /// Задачу взял другой, но не закрыл — её могут вернуть. Осмотр не
  /// удаляем сразу: после переназначения его можно отправить.
  static const String takenByOtherHint =
      'Если задачу переназначат обратно на вас — нажмите «Повторить отправку». '
      'Если нет — скопируйте данные для руководителя и удалите осмотр.';

  /// Отказ, сохранённый прошлой версией: взял задачу другой или уже закрыл —
  /// неизвестно. Повтор и выясняет: сервер ответит точно.
  static const String takenOrClosedHint =
      'Задачу взял в работу или уже выполнил другой исполнитель. Нажмите '
      '«Повторить отправку»: если задачу вернули вам, осмотр уйдёт, если нет — '
      'приложение покажет точную причину.';

  /// У роли нет права — повтор сейчас даст тот же отказ, но запись сама
  /// уйдёт, когда администратор вернёт доступ.
  static const String noRightsHint =
      'Осмотр сохранён на телефоне и уйдёт сам, когда администратор вернёт '
      'доступ. Если доступ уже вернули, повторите отправку.';

  /// Подпись над самим списком нехватки — отделяет его от обращения к
  /// администратору, которое стоит выше.
  static const String shortageListLabel = 'Не хватает';

  static String needShortage(String name, String required, String available) =>
      '$name — нужно $required, на складе $available';

  /// Позиция расхода. Знак «×» — тот же разделитель, что в норме расхода и в
  /// тексте для буфера обмена: список должен читаться одинаково везде.
  static String position(String name, String quantity) => '$name × $quantity';
}

/// Блокировка доступа по тарифу: истёк тариф или компанию отключили.
///
/// Обходчик продлить тариф не может — у него нет ни договора, ни контактов
/// продаж, поэтому текст отправляет к руководителю, а не «продлите подписку».
/// Про очередь сказано отдельно: иначе выход на экран входа выглядел бы как
/// потеря всего, что он успел сделать.
class SubscriptionStrings {
  SubscriptionStrings._();

  static const String expiredTitle = 'Срок действия тарифа истёк';
  static const String deactivatedTitle = 'Доступ компании приостановлен';

  static const String body =
      'Работа в приложении недоступна. Обратитесь к руководителю.';

  /// Плашка под пояснением: данные не пропали.
  static const String dataSafe =
      'Неотправленные осмотры и ремонты сохранены на телефоне. Они уйдут, '
      'когда доступ восстановят и вы войдёте снова.';

  static String title({required bool deactivated}) =>
      deactivated ? deactivatedTitle : expiredTitle;
}

/// Раздел или действие недоступны по роли доступа — замок на плитке, строке
/// или поле и окно с объяснением по нажатию.
///
/// Обходчику роль не поменять, поэтому текст ведёт к руководителю. «К чему
/// нет доступа» — дательным падежом, чтобы встать в одну фразу:
/// «У вашей роли нет доступа к ремонтам».
class AccessStrings {
  AccessStrings._();

  static const String title = 'Нет доступа';

  /// Подпись на месте значения или «Открыть» у запертой плитки.
  static const String locked = 'Нет доступа';

  static String body(String what) => 'У вашей роли нет доступа $what.';

  /// Что делать — в плашке под пояснением, отдельно от самой новости.
  static const String hint =
      'Если доступ нужен для работы, обратитесь к руководителю.';

  static const String scanner = 'к оборудованию';
  static const String tasks = 'к выполнению задач';
  static const String inspection = 'к осмотрам без задачи';
  static const String repairs = 'к ремонтам';
  static const String repairCreate = 'к созданию ремонтов';
  static const String repairWork = 'к работе с ремонтами';
  static const String spareParts = 'к ЗИП';
  static const String notifications = 'к уведомлениям';
  static const String changeState = 'к смене состояния оборудования';
  static const String usage = 'к вводу наработки';
  static const String consumption = 'к расходу ЗИП';
}

/// Истёкшая сессия: сервер больше не принимает вход (401), обходчика выводят
/// на экран входа.
class SessionStrings {
  SessionStrings._();

  static const String title = 'Сессия истекла';

  /// Окно на экране входа.
  static const String body =
      'Сервер больше не принимает ваш вход. Войдите заново.';
  static const String note =
      'Неотправленные осмотры, заявки и ремонты сохранены на телефоне и '
      'уйдут сами после входа.';

  /// Окно на экране входа, когда сохранённую сессию выдал другой сервер.
  static const String serverChangedTitle = 'Сервер изменился';
  static const String serverChangedBody =
      'Приложение подключено к другому серверу, и прежний вход на нём не '
      'действует. Войдите заново.';

  /// Полоса над открытой формой: выход ждёт, пока обходчик с неё уйдёт.
  static const String formBanner =
      'Закончите или закройте форму — затем откроется вход. Отправленное '
      'сохранится на телефоне и уйдёт после входа.';
}

/// Срок выданного задания в строке задачи.
class TaskDeadlineStrings {
  TaskDeadlineStrings._();

  static String due(String date) => 'Срок: $date';
  static String overdue(String date) => 'Просрочено, срок $date';

  /// Строка в карточке задачи: подпись «Срок» стоит над значением.
  static const String cardLabel = 'Срок';
  static String overdueValue(String date) => '$date · просрочено';
}

/// Подписи к задаче в списке по её привязке к направлениям.
class TaskScopeStrings {
  TaskScopeStrings._();

  /// Задача без направления: её может выполнить любой обходчик компании, и
  /// первым её закроет кто-то один — подпись нужна, чтобы это было понятно.
  static const String shared = 'Общая задача';

  /// Разовая задача «Проблема» без направления (`problem_direction_mode == 'none'`).
  static const String notSelected = 'Не выбрано';
}

/// Предупреждение при скане QR оборудования не из подразделений обходчика.
/// Очередь заявок «Проблема» (выбор «Другое» в осмотре).
class ProblemReportStrings {
  ProblemReportStrings._();

  /// Сервер не видит оборудование заявки (404). С бэкенда `06b145f` заявка по
  /// оборудованию всей компании проходит, и 404 чаще значит «удалено»; на
  /// сервере прошлой версии — ещё и чужое подразделение. Статус самого осмотра
  /// здесь не утверждаем — его честно показывает лист/диалог удаления.
  static const String rejectedNotFound =
      'Сервер не нашёл оборудование — возможно, его удалили или у вас нет к '
      'нему доступа. Задача по проблеме не создана. '
      'Повторите «Синхронизировать данные» позже или сообщите администратору.';

  /// 403: у роли нет права на заявку. Уйдёт сама после смены доступа.
  static const String rejectedNoRights =
      'У вашей роли нет права создавать задачу по проблеме. Задача не создана. '
      'Обратитесь к руководителю — после смены доступа заявка уйдёт сама.';

  /// Прочие отказы 4xx (400, 422 и т. п.): сервер не принял данные заявки.
  static const String rejectedOther =
      'Сервер не принял заявку — задача по проблеме не создана. '
      'Повторите позже или сообщите администратору.';

  /// Полоса на главной.
  static const String rejectedTitle = 'Заявка о проблеме не создана';

  static String rejectedCount(int count) {
    final mod10 = count % 10;
    final mod100 = count % 100;
    if (mod10 == 1 && mod100 != 11) return '$count заявка отклонена сервером';
    if (mod10 >= 2 && mod10 <= 4 && (mod100 < 10 || mod100 >= 20)) {
      return '$count заявки отклонено сервером';
    }
    return '$count заявок отклонено сервером';
  }

  static const String sheetTitle = 'Отклонённые заявки о проблеме';

  /// Главное, что должен понять обходчик, когда доставка связанного осмотра
  /// подтверждена: осмотр ушёл, не создана только задача для администратора.
  static const String sheetHint =
      'Осмотры «Другое» по этому оборудованию отправлены, но задача по '
      'проблеме для администратора не создана. Повторите отправку позже или '
      'удалите заявку — комментарий и фото останутся в осмотре.';

  /// Подсказка, когда доставка связанного осмотра на сервер не подтверждена
  /// (например, компонент отключили и сервер отклонил обе записи, либо осмотр
  /// ещё ждёт отправки / удалён из очереди).
  static const String sheetHintUnconfirmed =
      'Задача по проблеме для администратора не создана. Повторите отправку '
      'позже или удалите заявку. Доставка связанного осмотра с комментарием '
      'и фото на сервер не подтверждена.';

  static const String unknownEquipment = 'Оборудование не указано';
  static const String noComment = 'Без комментария';
  static const String retry = 'Повторить';
  static const String copy = 'Скопировать';
  static const String copiedSnack = 'Данные заявки скопированы в буфер';
  static const String sentSuccess = 'Заявка отправлена';
  static const String deferredOffline =
      'Нет связи с сервером — заявка сохранена в очереди и отправится '
      'автоматически';
  static const String retryFailed =
      'Не удалось повторить отправку. Попробуйте ещё раз.';
  static const String deleteFailed =
      'Не удалось удалить заявку. Попробуйте ещё раз.';
  static const String delete = 'Удалить';
  static const String deleteTitle = 'Удалить заявку?';

  static String deleteBody(String equipment) =>
      'Задача по проблеме на «$equipment» не будет создана. Осмотр с '
      'комментарием и фото уже на сервере.';

  static String deleteBodyUnconfirmed(String equipment) =>
      'Задача по проблеме на «$equipment» не будет создана. Доставка '
      'связанного осмотра с комментарием и фото на сервер не подтверждена.';

  /// Заявка создана на сервере (`serverUuid != null`), но фотографии к ней не
  /// прикрепились: запись не удаляется молча, а показывается в «Ошибках
  /// отправки» с миниатюрами и причиной.
  static const String photoRejectedTitle = 'Фото заявки не отправлены';
  static const String photoRejectedTaken =
      'Заявка создана, но фото не прикрепились — задачу уже взяли в работу.';
  static const String photoRejectedNoRights =
      'Заявка создана, но фото не прикрепились — у вашей роли нет прав на '
      'загрузку фото к задаче.';
  static const String photoRejectedNotFound =
      'Заявка создана, но фото не прикрепились — задачу на сервере уже '
      'удалили.';
  static const String photoRejectedTooLarge =
      'Заявка создана, но фото не прикрепились — снимок больше 10 МБ.';
  static const String photoRejectedInvalidFile =
      'Заявка создана, но фото не прикрепились — снимок повреждён или не '
      'является изображением.';
  static const String photoRejectedOther =
      'Заявка создана, но фото к ней не удалось загрузить на сервер.';
  static const String photoRejectedHint =
      'Сама задача по проблеме уже создана на сервере — не загрузились только '
      'прикреплённые снимки. Повторите отправку позже или удалите запись.';
  static const String photoRejectedFinalHint =
      'Сама задача по проблеме уже создана на сервере — повторно прикрепить '
      'эти снимки сервер не позволит. Сохраните важное или удалите запись.';
  static const String deletePhotosOnlyTitle = 'Удалить неотправленные фото?';
  static String deletePhotosOnlyBody(String equipment) =>
      'Сама заявка по «$equipment» уже создана на сервере и останется там. '
      'Будут удалены только неотправленные фотографии из локальной очереди.';

  static const String close = 'Закрыть';
}

/// Общие подписи и тексты окон (`widgets/info_dialog.dart`).
class DialogStrings {
  DialogStrings._();

  static const String understand = 'Понятно';
  static const String cancel = 'Отмена';
  static const String close = 'Закрыть';

  /// Подтверждение отправки осмотра без особых обстоятельств.
  static const String sendInspectionTitle = 'Отправить осмотр?';
  static const String send = 'Отправить';

  static const String logoutTitle = 'Выйти из аккаунта?';
  static const String logout = 'Выйти';

  /// Задачу и проблему одновременно выбрать нельзя — что оставить.
  static const String taskOrProblemTitle = 'Задача или проблема';
  static const String taskOrProblemBody =
      'Нельзя одновременно выбрать задачу и проблему. Что оставить?';
  static const String keepTask = 'Оставить задачу';
  static const String keepProblem = 'Оставить проблему';

  static const String nothingToSendTitle = 'Не отправлено';
  static const String nothingToSendBody =
      'Укажите данные обхода: комментарий, фото, проблему, задачу или наработку.';

  static const String toRepairs = 'К ремонтам';
  static const String repairInProgressTitle = 'Оборудование в ремонте';

  /// Окно по нажатию на «В ремонте» (макет 14h-2): ремонтов может быть
  /// несколько.
  static const String repairsInProgressNote =
      'Состояние вернётся автоматически, когда администратор закроет все '
      'активные ремонты.';
  static const String createRepair = 'Создать ремонт';

  static const String syncNoConnection = 'Отсутствует соединение с сервером';
  static const String syncUnexpectedError =
      'Не удалось завершить синхронизацию. Попробуйте ещё раз.';
  static const String syncAllDone = 'Все данные успешно синхронизированы';
  static const String syncScansDone =
      'Все данные и осмотры успешно синхронизированы';
  static const String syncScansFailedTitle =
      'Не получилось синхронизировать осмотры';
  static const String syncScansFailedBody =
      'Часть осмотров или показаний наработки ещё не отправлена — они уйдут '
      'сами при следующей попытке.';
  static const String syncScansRejectedTitle =
      'Осмотры или наработка не приняты сервером';
  static const String syncScansRejectedBody =
      'Откройте полосу вверху главного экрана, чтобы посмотреть причину, '
      'повторить или удалить запись.';
  static const String syncResolveScans = 'Разобрать осмотры';
  static const String syncResolveProblemReports = 'Разобрать заявки';
  static const String resetScansTitle = 'Сбросить неотправленные осмотры?';
  static String resetScansBody(int count) => count == 1
      ? 'Из очереди будет удалён 1 неотправленный осмотр. Фотографии и '
          'комментарии к нему не восстановятся.'
      : 'Из очереди будут удалены неотправленные осмотры ($count). Фотографии '
          'и комментарии к ним не восстановятся.';
  static const String resetScansConfirm = 'Сбросить';
  static String resetScansBreakdownBody({
    required int waiting,
    required int rejected,
  }) {
    final parts = <String>[
      if (waiting > 0) 'Ждут связи: $waiting',
      if (rejected > 0) 'Отклонены сервером: $rejected',
    ];
    final summary = parts.join(' · ');
    if (waiting > 0 && rejected > 0) {
      return '$summary.\n\n'
          'Осмотры, ждущие связи, отправятся автоматически — их не '
          'обязательно удалять.';
    }
    return '$summary.\n\n'
        'Фотографии и комментарии к удалённым осмотрам не восстановятся.';
  }

  static String resetScansRejectedOnlyConfirm(int count) =>
      'Удалить только отклонённые ($count)';
  static String resetScansAllConfirm(int count) => 'Удалить все ($count)';
  static const String rejectedScansReset = 'Отклонённые осмотры удалены';
  static const String resetScansEmpty = 'Неотправленных осмотров нет';
  /// Освободившихся задач нет в кэше: их удаляла прошлая версия при
  /// постановке осмотра в очередь (ревью 01.12.2026).
  static const String tasksReturnAfterSync =
      'Часть задач вернётся в список только после синхронизации, если они ещё '
      'актуальны, — для этого нужна связь с сервером.';
  static const String syncDataNotLoadedTitle =
      'Не все данные для работы без связи загрузились';

  /// [parts] — что не загрузилось: «оборудование», «задачи».
  static String syncDataNotLoadedBody(List<String> parts) =>
      'Не загрузились: ${parts.join(', ')}. Без связи их на телефоне не '
      'будет — повторите синхронизацию, пока есть сеть.';
  static const String syncDataPartEquipment = 'оборудование';
  static const String syncDataPartTasks = 'задачи';
  static const String syncDataPartSpareParts = 'справочник ЗИП';
  static const String syncDataPartRepairs = 'ремонты';
  static const String syncProblemReportsFailedTitle =
      'Не все заявки о проблеме отправлены';

  /// Только временные сбои (связь, ошибка сервера, ждут повтора): отказы по
  /// существу стали отклонёнными и идут отдельным пунктом с причиной.
  static const String syncProblemReportsFailedBody =
      'Связь с сервером прервалась или он временно не ответил — заявки '
      'уйдут сами при следующей отправке.';

  /// Не ушло сразу несколько видов данных — окно перечисляет все.
  static const String syncSeveralFailedTitle = 'Не всё отправлено';
  static const String syncProblemReportsRejectedTitle =
      'Заявка о проблеме не создана';
  static const String syncRepairsFailedTitle = 'Не все ремонты отправлены';

  /// Ждут отправки — связь, сбой сервера, ремонт ещё не начался. Уйдут сами.
  static const String syncRepairsFailedBody =
      'Изменения уйдут сами, когда будет связь или ремонт начнётся. Они '
      'видны в «Ремонтах», в блоке «Не отправлено».';

  /// Сервер отказал — сами не уйдут, решает обходчик.
  static const String syncRepairsRejectedTitle =
      'Ремонты не приняты сервером';
  static const String syncRepairsRejectedBody =
      'Откройте «Ремонты» — в блоке «Не отправлено» видна причина. Повторите '
      'отправку или удалите запись.';

  /// Кнопка окна синхронизации — перейти к неотправленным ремонтам.
  static const String syncOpenRepairs = 'Открыть ремонты';
  static const String syncGotIt = 'Понятно';
  static const String scansReset = 'Осмотры успешно сброшены';
  static const String infoTitle = 'Информация';

  static const String maxFutureDaysTitle = 'Горизонт показа задач';
  static const String maxFutureDaysHint =
      'Например, 30 (пусто = без ограничения)';
  static const String maxFutureDaysInvalid =
      'Введите целое число дней от 0 до 3650 или оставьте поле пустым';
  static const String save = 'Сохранить';
}

class ForeignEquipmentStrings {
  ForeignEquipmentStrings._();

  static const String title = 'Оборудование другого подразделения';

  static String body(String name, String? location) =>
      '«$name»${location == null || location.isEmpty ? '' : ' ($location)'} '
      'не относится к вашим подразделениям. Осмотр по нему всё равно можно '
      'выполнить и отправить.';

  static const String open = 'Открыть';
  static const String cancel = 'Отмена';
}

/// Фильтр списка оборудования «Осмотр оборудования или ТМЦ».
/// Экран «История ремонта №…» (макет 14i) и вход в него из карточки.
class RepairHistoryStrings {
  RepairHistoryStrings._();

  static String title(int id) => 'История ремонта №$id';
  static const String titleNoId = 'История ремонта';

  /// Пункт внизу карточки ремонта.
  static const String entry = 'История изменений';
  static const String emptyTitle = 'Изменений пока нет';
  static const String emptyHint =
      'Здесь появятся создание ремонта, переносы даты начала и смены статуса.';
  static const String loadFailedTitle = 'Не удалось загрузить историю';
  static const String loadFailedHint =
      'История доступна только в сети. Проверьте соединение и потяните вниз.';

  static const String authorSystem = 'Система';
  static const String authorUnknown = 'Автор неизвестен';

  /// Что произошло — существительным, как в веб-админке: «перенёс /
  /// перенесла» зависят от пола сотрудника, которого мы не знаем.
  static const String actionCreated = 'создание ремонта';
  static const String actionDeleted = 'удаление ремонта';
  static const String actionRescheduled = 'перенос ремонта';

  /// `start_time_corrected` (бэкенд `ca1cc46`): у открытого ремонта начало
  /// было в будущем (спешили часы телефона), и сервер при отправке на
  /// рассмотрение поставил его на текущий момент.
  static const String actionStartTimeCorrected = 'исправление времени начала';
  static const String actionStartedByScheduler = 'запуск по расписанию';
  static const String actionStartedEarly = 'досрочный старт';
  static const String actionSubmitted = 'отправка на рассмотрение';
  static const String actionClosed = 'закрытие ремонта';
  static const String actionReturned = 'возврат на доработку';
  static const String actionStatusChanged = 'смена статуса';

  static const String changeStatus = 'Статус';
  static const String changeStartDate = 'Дата начала';

  /// «1 событие», «3 события», «5 событий».
  static String eventsCount(int count) =>
      '$count ${pluralRu(count, 'событие', 'события', 'событий')}';
}

/// Общие строки поиска и листа «Фильтры» — ЗИП, оборудование, задачи.
class FilterStrings {
  FilterStrings._();

  static const String title = 'Фильтры';
  static const String reset = 'Сбросить';
  static const String nothingFound = 'Ничего не найдено';
  static const String resetFilters = 'Сбросить фильтры';
  static const String clearSearch = 'Очистить поиск';

  /// Кнопка листа, когда число заранее неизвестно — см. `FilterSheet`.
  static const String show = 'Показать';

  static String more(int count) => 'Ещё $count';
}

class EquipmentFilterStrings {
  EquipmentFilterStrings._();

  static const String searchHint = 'Название, модель или серийный номер';

  static const String labelScope = 'Область';
  static const String mine = 'Моё подразделение';
  static const String all = 'Все подразделения';
  static const String labelLocation = 'Местоположение';
  static const String labelState = 'Состояние';
  static const String labelTasks = 'Задачи';
  static const String tasksAll = 'Все';
  static const String tasksActive = 'С активными задачами';

  static String showResults(int n) =>
      'Показать $n ${pluralRu(n, 'единицу', 'единицы', 'единиц')}';

  /// Пусто только из-за области «Моё» — подсказываем, куда переключить.
  static const String emptyMineTitle =
      'В ваших подразделениях оборудования нет';
  static const String emptyMineHint =
      'Переключите область на «Все подразделения», чтобы увидеть '
      'оборудование всей компании.';
  static const String showAllDivisions = 'Показать все подразделения';

  /// Поиск или фильтры ничего не нашли.
  static const String nothingFoundHint =
      'Измените запрос или сбросьте фильтры.';
  static const String nothingFoundMineHint =
      'В ваших подразделениях нет такого оборудования. Измените запрос, '
      'сбросьте фильтры или переключите область на все подразделения.';

  /// В «Моё» пусто, а во всех подразделениях по тому же запросу что-то есть.
  static String foundElsewhere(int n) =>
      'В других подразделениях ${pluralRu(n, 'найдена', 'найдены', 'найдено')} '
      '$n ${pluralRu(n, 'единица', 'единицы', 'единиц')}.';
  static const String searchAllDivisions = 'Искать во всех подразделениях';
}

/// Поиск и фильтр на экране задач оборудования.
class TaskFilterStrings {
  TaskFilterStrings._();

  static const String searchHint = 'Название задачи или компонент';
  static const String blockSearchHint = 'Поиск задачи или узла';
  static const String labelScope = 'Показывать';
  static const String scopeAll = 'Все';
  static const String scopeWholeEquipment = 'На всё оборудование';
  static const String scopeByBlocks = 'По блокам';
  static const String scopeWholeBlock = 'На весь блок';
  static const String scopeByNodes = 'По узлам';
  static const String labelPeriodicity = 'Периодичность';

  /// Чип всех групп ППР: «ППР · Октябрьский ППР» и прочих.
  static const String ppr = 'ППР';

  static String showResults(int n) =>
      'Показать $n ${pluralRu(n, 'задачу', 'задачи', 'задач')}';

  static const String nothingFoundTitle = 'Задачи не найдены';
  static const String nothingFoundHint =
      'По этому оборудованию нет задач по вашему запросу. Измените запрос '
      'или сбросьте фильтры.';
  static const String blockNothingFoundHint =
      'По этому блоку нет задач по вашему запросу. Измените запрос '
      'или сбросьте фильтры.';

  /// Заголовки секций на экране задач оборудования (макет 2) и экране блока
  /// (макет 3).
  static const String wholeEquipmentHeader = 'НА ВСЁ ОБОРУДОВАНИЕ';
  static const String blocksHeader = 'ПО БЛОКАМ';
  static const String wholeBlockHeader = 'НА ВЕСЬ БЛОК';
  static const String nodesHeader = 'ПО УЗЛАМ';

  /// Секция компонента, у задач которого нет подписи пути.
  static const String componentUnnamed = 'Компонент';

  /// Группа назначенных задач (`result_status == 'open'`).
  static const String assignedGroup = 'Назначенные задачи';

  /// Раздел выбранных задач и переключение ветки в окне выбора задач по QR.
  static const String selectedHeader = 'ВЫБРАНО';
  static const String removeSelectedTooltip = 'Снять выбор';
  static const String branchFilterLabel = 'Ветка';
  static const String branchAllEquipment = 'Всё оборудование';
  static const String branchEmptyTitle = 'В этой ветке нет задач';
  static const String branchEmptyHint =
      'Выберите другую ветку или вернитесь ко всему оборудованию.';
  static const String nodeTasksHeader = 'ЗАДАЧИ УЗЛА';
}

/// Строки страничной карточки задачи и просмотра фото (макеты 4 и 5).
class TaskCardStrings {
  TaskCardStrings._();

  static const String titleLabel = 'НАЗВАНИЕ';
  static const String descriptionLabel = 'ОПИСАНИЕ';
  static const String deadlineLabel = 'Срок до';
  static const String lastRunLabel = 'Прошлый осмотр';
  static const String periodicityLabel = 'Периодичность';
  static const String directionLabel = 'Направление';
  static const String priorityLabel = 'Приоритет';
  static const String locationLabel = 'Расположение';
  static const String normLabel = 'НОРМА РАСХОДА ЗИП';
  static const String photosLabel = 'ФОТО';
  static const String photoViewerTitle = 'Фото';
  static const String close = 'Закрыть';
  static const String back = 'Вернуться назад';
  static const String photoLoadFailed = 'Не удалось загрузить фото';
}

/// Взятые задачи по оборудованию, удалённому в вебе (`isTaskEquipmentShown`).
/// Данные учётки на телефоне (решение 30.11.2026): у каждой учётки свои
/// справочники и задачи.
class AccountDataStrings {
  AccountDataStrings._();

  /// Плашка на главной: учётка ни разу не синхронизировалась на телефоне.
  static const String notLoadedTitle = 'Данные учётки ещё не загружены';
  static const String notLoadedBody =
      'На этом телефоне пока нет оборудования и задач вашей учётки. '
      'Подключитесь к сети — синхронизация загрузит их, и дальше можно будет '
      'работать без связи.';

  /// Оборудование есть, а задачи ни разу не загрузились (ревью 01.12.2026).
  /// Задачи есть, но полный набор ни разу не сохранился: не пришёл список
  /// ППР или часть его осмотров (ревью 01.12.2026).
  static const String tasksPartialBody =
      'Задачи вашей учётки загружены не полностью. Подключитесь к сети и '
      'синхронизируйте данные, иначе без связи части задач не будет.';

  static const String tasksNotLoadedBody =
      'Оборудование загружено, а задачи вашей учётки — ещё нет. '
      'Подключитесь к сети и синхронизируйте данные, иначе без связи '
      'список задач будет пустым.';

  /// Сканер: QR оборудования, которого нет в данных телефона.
  static const String unknownEquipment =
      'Этого оборудования нет в данных телефона. Подключитесь к сети и '
      'синхронизируйтесь';
}

class RemovedEquipmentStrings {
  RemovedEquipmentStrings._();

  /// Пометка в строке списка «Задачи».
  static const String label = 'Оборудование удалено';

  /// Название, когда сервер его не прислал (задача без шаблона).
  static const String unknownName = 'Оборудование';

  static const String bannerTitle = 'Оборудование удалено';
  static const String bannerBody =
      'Здесь можно только завершить взятую задачу. Создать ремонт или заявку '
      'по удалённому оборудованию нельзя.';

  /// «Отправить» без выбранной задачи: осмотр по удалённому оборудованию сам
  /// по себе не нужен, сервер его всё же принял бы.
  static const String chooseTaskTitle = 'Выберите задачу';
  static const String chooseTaskBody =
      'По удалённому оборудованию можно только завершить взятую задачу. '
      'Отметьте её в списке задач и отправьте снова.';

  /// То же, когда оборудование удалили, пока осмотр был открыт: экран
  /// обычный, и обходчик ещё не знает об удалении.
  static const String removedWhileOpenTitle = 'Оборудование удалено';
  static const String removedWhileOpenBody =
      'Пока шёл осмотр, оборудование удалили. По нему можно только завершить '
      'взятую задачу: отметьте её и отправьте снова. Проблему и осмотр без '
      'задачи отправить нельзя.';

  /// Показания наработки отдельно от задачи ТО по удалённому оборудованию.
  static const String usageBlockedTitle = 'Наработку не отправить';
  static const String usageBlockedBody =
      'Оборудование удалено — показания наработки по нему больше не '
      'принимаются. Очистите их и отправьте задачу.';
}

/// Задачи, возвращённые проверяющим на доработку.
class ReworkStrings {
  ReworkStrings._();

  /// Группа на экране задач оборудования — первой, выше ППР и периодичностей.
  static const String group = 'На доработку';

  /// Пометка у задачи без карточки на экране задач оборудования.
  static const String badge = 'На доработку';

  static String reason(String comment) => 'Причина: $comment';

  /// Причина возврата в карточке задачи (кнопка «i»).
  static const String reasonLabel = 'Причина возврата';
  static const String reasonEmpty = 'Проверяющий не указал причину';

  static const String returnedByLabel = 'Кто вернул';
  static String returnedBy(String name) => 'Вернул: $name';

  /// Заголовок блока на экране скана.
  static const String sectionTitle = 'Возвращено на доработку';

  static const String previousResult = 'ПРЕЖНИЙ РЕЗУЛЬТАТ';
  static const String previousComment = 'Комментарий';
  static const String previousConsumption = 'Расход ЗИП';
  static const String previousPhotos = 'Фото';
  static const String previousEmpty = 'Прежний результат без комментария, фото '
      'и расхода';

  /// Как поведёт себя расход при повторной сдаче — сервер: не передали —
  /// прежний остаётся, передали — заменяет.
  static const String consumptionHint =
      'Расход указывайте, только если он изменился: указанный заменит прежний, '
      'не указанный — прежний останется.';
}

/// Нет бизнес-доступа: роль доступа не назначена, отключена или учётная
/// запись не привязана к компании.
///
/// Пояснение и плашка — те же, что у тарифа ([SubscriptionStrings.body],
/// [SubscriptionStrings.dataSafe]): обходчику в обоих случаях нужно одно —
/// понять, что работать нельзя, к кому идти и что сделанное не пропало.
/// Отличается только заголовок — по нему руководитель поймёт, что чинить.
class AccessRoleStrings {
  AccessRoleStrings._();

  static const String roleMissingTitle = 'Роль доступа не назначена';
  static const String roleInactiveTitle = 'Роль доступа отключена';
  static const String companyMissingTitle =
      'Учётная запись не привязана к компании';
}

/// Плашка поддержки версии на главной (бэкенд `81f644c`).
///
/// Сервер ничего не блокирует — даже после окончания поддержки приложение
/// работает. Поэтому тексты только предупреждают и зовут обновиться.
class MobileSupportStrings {
  MobileSupportStrings._();

  static const String endingSoonTitle = 'Скоро завершится поддержка версии';
  static const String obsoleteTitle = 'Поддержка версии завершена';

  /// [version] — название версии с сервера, `null` — неизвестно. [date] —
  /// дата окончания, уже в поясе компании и отформатированная.
  static String endingSoonBody(String? version, String? date, bool canUpdate) {
    final which = version == null ? 'вашей версии' : 'версии $version';
    final when = date == null ? 'скоро завершится' : 'завершится $date';
    return 'Поддержка $which $when. '
        '${canUpdate ? 'Обновите приложение в RuStore.' : 'Обновите приложение.'}';
  }

  static String obsoleteBody(String? version, bool canUpdate) {
    final which = version == null ? 'Ваша версия' : 'Версия $version';
    return '$which больше не поддерживается. '
        '${canUpdate ? 'Обновите приложение в RuStore.' : 'Обновите приложение.'}';
  }

  static const String update = 'Обновить в RuStore';
  static const String openFailed = 'Не удалось открыть RuStore';

  /// Работа версии ограничена вручную (`work_blocked`, бэкенд `811c4dc`).
  static const String workBlockedTitle = 'Работа в этой версии ограничена';

  /// Очередь сервер принимает — об этом и говорим: обходчик не должен
  /// бояться, что накопленное пропадёт.
  static String workBlockedBody(bool canUpdate) =>
      'Новые задачи и ремонты не загружаются. Накопленные осмотры и фото '
      'отправятся. '
      '${canUpdate ? 'Обновите приложение в RuStore.' : 'Обновите приложение.'}';

  /// Ответ 426 на загрузку задач или взятие ремонта — когда статуса с
  /// сервера ещё нет; текст сервера тот же по смыслу.
  static const String workBlockedShort =
      'Работа в этой версии ограничена. Обновите приложение через RuStore.';

  /// Кнопка в окне синхронизации.
  static const String openStore = 'Открыть RuStore';
}

/// Задачи ППР, ждущие оборудование «В работе» (бэкенд `6296b61`).
class PprWaitingStrings {
  PprWaitingStrings._();

  static const String sectionLabel = 'ЖДУТ ОБОРУДОВАНИЕ «В РАБОТЕ»';

  /// Подзаголовок ППР: «ждут оборудование: 2».
  static String count(int n) => 'ждут оборудование: $n';

  static const String hint =
      'Задача появится, когда оборудование переведут «В работе». Состояние '
      'можно сменить на экране оборудования после сканирования.';

  static const String unknownEquipment = 'Оборудование';
}

/// Сервисные объявления в «Уведомлениях» (бэкенд `81f644c`).
class AnnouncementStrings {
  AnnouncementStrings._();

  /// Подпись типа над заголовком карточки — как у уведомлений. Те же слова,
  /// что сервер даёт карточкам версии 1.0 (`LEGACY_CARD_LABELS`).
  static String typeLabel(bool release) =>
      release ? 'Обновление приложения' : 'Объявление';

  static const String important = 'Важное';
  static const String statusActive = 'Активно';
  static const String statusExpired = 'Завершено';
  static String version(String version) => 'Версия $version';

  static String visibleFrom(String date) => 'Показывается с $date';
  static String visibleUntil(String date) => 'Показывается до $date';

  /// Персональное удаление обычного объявления (`kind == 'custom'`,
  /// бэкенд `e44b56a`, спецификация 1.1).
  static const String delete = 'Удалить';
  static const String deleting = 'Удаление…';
  static const String deleteHint = 'Объявление исчезнет только у вас';
  static const String deleteQueuedOffline =
      'Нет связи с сервером — объявление скрыто и удалится при появлении связи';
  static const String deleteFailed =
      'Не удалось удалить объявление. Попробуйте ещё раз.';
}

/// Компонент осмотра (бэкенд `c5d685d`): уточнение внутри цели задачи или
/// выбор компонента у прямого осмотра, и отказы по нему в очереди.
class InspectionComponentStrings {
  InspectionComponentStrings._();

  static const String title = 'Компонент';
  static const String wholeEquipment = 'Всё оборудование';
  static const String taskTarget = 'Цель задачи';

  /// Причины отказа по компоненту — сами не уйдут, решает обходчик.
  static const String inactive =
      'Компонент отключили, пока осмотр ждал отправки.';
  static const String invalid =
      'Компонента больше нет в структуре оборудования.';
  static const String outsideTaskTarget =
      'Компонент вне цели задачи — цель задачи изменили.';

  /// Кнопка в разборе отказа (решение 02.12.2026, вариант А).
  static const String sendWithoutComponent = 'Отправить на всё оборудование';
  static const String sendToTaskTarget = 'Отправить на цель задачи';
  static const String createWithoutComponent = 'Создать на всё оборудование';

  /// Подсказка в разборе отклонённого осмотра.
  static const String refusedHint =
      'Отправьте осмотр без компонента или удалите его. Повтор с тем же '
      'компонентом сервер не примет.';

  /// Пока было открыто окно подтверждения отправки, фоновая синхронизация
  /// отключила выбранный компонент или изменила структуру.
  static const String targetChangedTitle = 'Компонент стал недоступен';

  static String targetChangedBody(String path) =>
      'Выбранный компонент «$path» больше недоступен для этой отправки — '
      'структура оборудования обновилась. Проверьте цель осмотра и отправьте '
      'снова.';

  /// Ошибка локальной записи пакета осмотра в Hive.
  static const String saveFailedRetry =
      'Не удалось сохранить осмотр. Нажмите «Отправить» ещё раз.';
}

/// Единая полоса и экран «Ошибки отправки» — сводный разбор отклонённых
/// сервером осмотров, ремонтов, наработки и заявок «Проблема».
class RejectedQueueStrings {
  RejectedQueueStrings._();

  static const String screenTitle = 'Ошибки отправки';

  static const String bannerTitle = 'Не удалось отправить данные';
  static const String bannerSubtitle = 'Нажмите, чтобы посмотреть подробнее';

  static const String tabScans = 'Осмотры';
  static const String tabRepairs = 'Ремонты';
  static const String tabUsage = 'Наработка';
  static const String tabProblemReports = 'Заявки';

  static const String emptyTitle = 'Все записи разобраны';
  static const String emptyHint = 'Отклонённых сервером данных больше нет.';
  static const String backHome = 'На главную';

  /// Кнопка в отчёте ручной синхронизации при наличии отклонённых записей.
  static const String syncResolveAll = 'Разобрать неотправленное';

  static const String repairEditLabel = 'Правка ремонта';

  // Заголовки, подписи и кнопки детальных экранов ошибок отправки
  static const String usageDetailTitle = 'Наработка не отправлена';
  static const String usageDatePrefix = 'Показание от';
  static const String usageParameterLabel = 'Параметр';
  static const String usageEnteredValueLabel = 'Введённое значение';
  static const String usageServerValueLabel = 'Текущее на сервере';
  static const String usageLinkedInspectionLabel = 'Связанный осмотр';
  static const String usageCopyData = 'Скопировать данные';
  static const String usageRetryAction = 'Повторить отправку';
  static const String usageDeleteAction = 'Удалить показание';
  static const String usageFinalTitle = 'Наработка меньше текущей';
  static const String usageFinalHint =
      'Уменьшать показание счётчика запрещено. Удалите эту запись и внесите '
      'верное значение при следующем сканировании оборудования.';
  static const String usageRetryHint =
      'Показание сохранено и не задерживает закрытие других задач. Когда '
      'причина отказа будет устранена, нажмите «Повторить отправку» — либо '
      'удалите запись и снимите показание заново позже.';

  static const String requestDetailTitle = 'Заявка не отправлена';
  static const String requestDatePrefix = 'Заявка от';
  static const String requestDescriptionLabel = 'Описание проблемы';
  static const String requestCopyData = 'Скопировать данные заявки';
  static const String requestDeleteAction = 'Удалить заявку';
  static const String requestTooLongTitle = 'Описание превышает 500 символов';
  static const String requestTooLongHint =
      'Сервер не принял заявку из-за длины текста. Скопируйте описание, '
      'удалите заявку и оформите её заново в более кратком виде или передайте '
      'администратору.';
  static const String requestComponentHint =
      'Задача по проблеме для администратора не создана. Вы можете отправить '
      'заявку на всё оборудование целиком либо скопировать текст и удалить её.';
  static const String requestRetryHint =
      'Задача по проблеме для администратора ещё не создана. Повторите '
      'отправку, когда причина отказа будет устранена, либо скопируйте текст '
      'и удалите заявку.';

  static const String repairDetailTitle = 'Ремонт не отправлен';
  static const String repairDraftBadge = 'Черновик';
  static const String repairDraftDatePrefix = 'Черновик от';
  static const String repairEditDatePrefix = 'Правка от';
  static const String repairServerNowLabel = 'Сейчас на сервере';
  static const String repairYourEditLabel = 'Ваша правка';
  static const String repairStatusLabel = 'Статус';
  static const String repairWorkDescriptionLabel = 'Описание работ';
  static const String repairCopyData = 'Скопировать данные ремонта';
  static const String repairDeleteDraftAction = 'Удалить черновик';
  static const String repairVersionConflictTitle = 'Ремонт изменили на сервере';
  static const String repairVersionConflictHint =
      'Карточку обновили после того, как вы внесли правку. Сверьте данные на '
      'сервере и решите, отправить вашу правку поверх или отменить её.';
  static const String repairShortageTitle = 'На складе недостаточно ЗИП';
  static const String repairShortageHint =
      'Вернитесь к редактированию, чтобы уменьшить расход, либо дождитесь '
      'пополнения склада.';
  static const String repairPhotoErrorTitle = 'Не удалось загрузить фото';
  static const String repairPhotoErrorHint =
      'Вернитесь к редактированию, чтобы переснять или убрать проблемные '
      'снимки, либо удалите черновик.';
  static const String repairPermanentTitle = 'Черновик уже отправлялся';
  static const String repairPermanentHint =
      'Ремонт, вероятно, уже создан на сервере. Проверьте список ремонтов, '
      'при необходимости скопируйте данные и удалите черновик.';
  static const String repairPhotoUploaded = 'Загружено';
  static const String repairPhotoFailed = 'Не загружено';
  static String repairStockAvailable(String amount) => 'На складе $amount';
  static const String repairUpdateSentSuccess = 'Правка ремонта отправлена';
  static const String repairUpdateDeferredOffline =
      'Нет связи с сервером — правка сохранена в очереди и отправится '
      'автоматически';
  static const String repairDraftSentSuccess = 'Ремонт отправлен';
  static const String repairDraftDeferredOffline =
      'Нет связи с сервером — ремонт сохранён в очереди и отправится '
      'автоматически';
  static const String repairDraftCreatedPhotosQueued =
      'Ремонт создан — фото отправятся при появлении связи';
  static String repairTransferredSent(int repairId) =>
      'Данные перенесены в ремонт №$repairId и отправлены';
  static String repairTransferredQueued(int repairId) =>
      'Данные перенесены в ремонт №$repairId и отправятся при появлении связи';
  static const String repairCopiedSnack = 'Данные ремонта скопированы в буфер';
  static const String repairDeleteDraftFailed =
      'Не удалось удалить черновик. Попробуйте ещё раз.';
  static const String repairDiscardUpdateFailed =
      'Не удалось отменить правку. Попробуйте ещё раз.';
}

/// Подписи и сообщения выбора направления и разрешения конфликтов задач по
/// проблеме (бэкенд `04a8858`).
class ProblemDirectionStrings {
  ProblemDirectionStrings._();

  static const String title = 'Направление';
  static const String notSelected = 'Не выбрано';
  static const String notSelectedOption = 'Не выбрано (без направления)';
  static const String noAvailable = 'Нет доступных';
  static const String searchHint = 'Поиск по направлению';
  static const String nothingFound = 'Ничего не найдено';

  static const String directionChangedTitle = 'Направление больше недоступно';
  static String directionChangedBody(String name) =>
      'Направление «$name» отключили или удалили. Выберите другое направление '
      'или отправьте проблему без направления.';

  static const String faultChangedTitle = 'Неисправность больше недоступна';
  static String faultChangedBody(String title) =>
      'Типовую неисправность «$title» отключили или удалили. Выберите другую '
      'неисправность или укажите «Другое».';

  static const String invalidDirectionError =
      'Выбранное направление больше недоступно';
  static const String invalidDirectionHint =
      'Направление отключили или удалили. Выберите другое направление или '
      'отправьте проблему без направления — администратор распределит её сам.';
  static const String pickAnotherDirection = 'Выбрать другое направление';

  static const String invalidProblemReportError =
      'Выбранная неисправность больше недоступна';
  static const String invalidProblemReportHint =
      'Типовую неисправность отключили или удалили. Выберите другую активную '
      'неисправность этого оборудования или переоформите проблему как «Другое» '
      '— комментарий и фото сохранятся.';
  static const String replaceProblem = 'Заменить неисправность';
  static const String replaceProblemOtherTitle = 'Переоформить как «Другое»';
  static const String replaceProblemSaveAndSend = 'Сохранить и отправить';
  static const String taskPhotoLimitExceededError =
      'К задаче можно прикрепить не более 3 фотографий';
  static const String taskPhotoLimitExceededWithDataHint =
      'К задаче по проблеме можно прикрепить не более 3 фотографий. '
      'Можно отправить осмотр без фото либо удалить запись и снять заново.';
  static const String taskPhotoLimitExceededFinalHint =
      'К задаче по проблеме можно прикрепить не более 3 фотографий, а других '
      'данных в осмотре нет. Удалите запись и при необходимости снимите '
      'осмотр заново.';
}

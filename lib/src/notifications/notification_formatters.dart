import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../global_state.dart';
import '../design/app_theme.dart';
import '../model/notification.dart';
import '../utils/company_time.dart';

/// Чистые форматтеры/стили уведомлений. Вынесены из `_NotificationsScreenState`,
/// чтобы и экран, и `NotificationCard` использовали их без cross-class доступа
/// к приватным статикам State.
class NotificationFormatters {
  /// Тег типа уведомления для верхней метки карточки/детали. Для снятия с
  /// осмотра сервер не меняет `notification_type` (остаётся
  /// `assigned_inspection`), а помечает снятие через `status == unassigned`.
  /// Дефолтная метка «Назначение осмотра» тут вводит в заблуждение, поэтому
  /// показываем «Снятие с осмотра».
  ///
  /// Та же история с ремонтами: `repair_assigned` приходит и на «вам назначен»,
  /// и на «свободный, можно взять в работу» — тип один, различается только
  /// заголовок. Без отдельной метки чип «Назначен ремонт» противоречил бы
  /// заголовку свободного ремонта.
  static String typeLabel(AppNotification n) {
    if (n.status == NotificationStatuses.unassigned) {
      return 'Снятие с осмотра';
    }
    if (n.isFreeRepair) {
      return 'Свободный ремонт';
    }
    return NotificationTypes.displayName(n.notificationType);
  }

  /// Статус для отображения. Сервер у некоторых типов (напр. уведомление о
  /// снятии исполнителя с осмотра) присылает статус вне нашего словаря —
  /// тогда показываем Новая/Просмотрена по флагу is_read, чтобы у всех
  /// уведомлений был единый бейдж и цвет (зелёный/голубой), и в списке, и
  /// в карточке.
  static String effectiveStatus(AppNotification n) {
    if (NotificationStatuses.known.contains(n.status)) return n.status;
    return n.isRead
        ? NotificationStatuses.viewed
        : NotificationStatuses.newStatus;
  }

  /// Семантический цвет статуса уведомления, опираясь на ColorScheme
  /// (success / info / error). Контекст обязателен — нужен ColorScheme.
  static Color statusColor(BuildContext context, String status) {
    final cs = Theme.of(context).colorScheme;
    switch (status) {
      case NotificationStatuses.newStatus:
        return cs.primary;
      case NotificationStatuses.viewed:
        return cs.info;
      case NotificationStatuses.completed:
        return cs.success;
      case NotificationStatuses.overdue:
        return cs.error;
    }
    return cs.onSurfaceVariant;
  }

  static String formatDateTime(DateTime utc) {
    final local = CompanyTime.of(utc);
    return DateFormat('dd.MM.yyyy HH:mm').format(local);
  }

  /// Текст сводки по задачам: `Новых`, `Назначенных`, `Просроченных`.
  /// В детальной карточке (`multiline: true`) каждый параметр выводится
  /// с новой строки, в списке — через запятую.
  static String? summaryDescription(AppNotification n, {bool multiline = false}) {
    if (n.notificationType != NotificationTypes.summaryTask) return null;
    final s = n.payload['summary'];
    if (s is! Map) return null;
    final newTasks = (s['new_tasks'] ?? 0) as int;
    final assigned = (s['assigned_inspections'] ?? 0) as int;
    final overdue = (s['overdue_tasks'] ?? 0) as int;
    final sep = multiline ? '\n' : ', ';
    return 'Новых: $newTasks${sep}Назначенных: $assigned${sep}Просроченных: $overdue';
  }

  /// Показывать ли строку «Исполнитель» в карточке и деталях уведомления.
  ///
  /// Скрываем у сводки по задачам и у отцеплённого уведомления о снятии
  /// назначения по проблеме (`problem_unassigned`, бэкенд `04a8858`), где
  /// подстановка собственного направления обходчика вводила бы в заблуждение.
  static bool shouldShowExecutor(AppNotification n) =>
      n.notificationType != NotificationTypes.summaryTask &&
      !n.isDetachedUnassigned;

  static String executorLabel(AppNotification n) {
    if (!shouldShowExecutor(n)) return '';
    // 1) Конкретный человек (исполнитель/ответственный) — топ-приоритет.
    if (n.responsibleUserFullname != null &&
        n.responsibleUserFullname!.isNotEmpty) {
      return 'Исполнитель: ${n.responsibleUserFullname}';
    }
    // 2) Роль / направление из payload. Сервер может класть её в несколько
    // мест в зависимости от типа уведомления — обходим все известные.
    final role = _extractRoleName(n.payload);
    if (role != null && role.isNotEmpty) {
      return 'Исполнитель: $role';
    }
    // Для снятия назначения без явного исполнителя/роли в payload никогда не
    // подставляем собственное направление текущего пользователя.
    if (n.status == NotificationStatuses.unassigned ||
        n.payload['unassigned'] is Map) {
      return '';
    }
    // 3) Фоллбэк — направление текущего пользователя. По ТЗ для «Новой
    // задачи» исполнитель = направление, которому адресовано уведомление;
    // сервер его не возвращает, но уведомление и так доходит только нужному
    // направлению, поэтому безопасно показать своё вместо прочерка.
    //
    // Из профиля доступа, а не из `effectiveRole`: у роли без направления
    // поле совместимости равно техническому типу, и карточка показывала бы
    // «Исполнитель: walker». Профиль неизвестен — прежнее поле, но не тип.
    final profile = GlobalState.dataProvider.accessProfile.value;
    final myDirection = profile != null
        ? profile.direction?.name
        : GlobalState.authUser?.effectiveRole;
    if (myDirection != null &&
        myDirection.isNotEmpty &&
        myDirection != 'walker') {
      return 'Исполнитель: $myDirection';
    }
    return 'Исполнитель: —';
  }

  static String? _extractRoleName(Map<String, dynamic> payload) {
    // Прямые ключи
    final direct = _readName(payload['role']) ??
        _readName(payload['target_role']) ??
        _readName(payload['custom_role']) ??
        _readName(payload['direction']);
    if (direct != null) return direct;

    // Внутри task / inspection
    for (final key in const ['task', 'inspection', 'periodic_task']) {
      final nested = payload[key];
      if (nested is Map<String, dynamic>) {
        final r = _readName(nested['role']) ??
            _readName(nested['custom_role']) ??
            _readName(nested['target_role']) ??
            _readName(nested['direction']);
        if (r != null) return r;
        // Список custom_roles — берём первую с name
        final list = nested['custom_roles'];
        if (list is List) {
          for (final item in list) {
            final n = _readName(item);
            if (n != null) return n;
          }
        }
      }
    }
    return null;
  }

  static String? _readName(dynamic v) {
    if (v == null) return null;
    if (v is String) return v.isEmpty ? null : v;
    if (v is Map) {
      final name = v['name'];
      if (name is String && name.isNotEmpty) return name;
    }
    return null;
  }

  /// Текст описания уведомления для карточки/детального экрана.
  /// Сначала берём `description` от сервера, потом fallback'и в payload —
  /// для `new_task` сервер часто кладёт описание задачи в `payload['task']`.
  static String effectiveDescription(AppNotification n) {
    if (n.description.isNotEmpty) return n.description;
    for (final key in const ['task', 'periodic_task', 'inspection']) {
      final nested = n.payload[key];
      if (nested is Map<String, dynamic>) {
        final d = nested['description'];
        if (d is String && d.isNotEmpty) return d;
      }
    }
    final pd = n.payload['description'];
    if (pd is String && pd.isNotEmpty) return pd;
    return '';
  }

  /// Дата создания связанной сущности (осмотра/задачи) из payload.
  /// Нужно для уведомлений о назначении осмотра — показываем когда сам
  /// осмотр был создан, а не когда мы прислали push.
  static DateTime? sourceCreatedAt(AppNotification n) {
    DateTime? parse(dynamic v) {
      if (v is String && v.isNotEmpty) return DateTime.tryParse(v);
      return null;
    }

    for (final key in const ['inspection', 'task', 'periodic_task']) {
      final nested = n.payload[key];
      if (nested is Map<String, dynamic>) {
        final dt = parse(nested['created_at']) ?? parse(nested['createdAt']);
        if (dt != null) return dt;
      }
    }
    return parse(n.payload['source_created_at']);
  }
}

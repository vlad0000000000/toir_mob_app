import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/settings.dart';
import 'package:qr_scan_industry/src/data/data_provider.dart';
import 'package:qr_scan_industry/src/data/task_visibility.dart';
import 'package:qr_scan_industry/src/design/app_theme.dart';
import 'package:qr_scan_industry/src/http/api.dart';
import 'package:qr_scan_industry/src/model/access_profile.dart';
import 'package:qr_scan_industry/src/model/notification.dart';
import 'package:qr_scan_industry/src/model/periodic_task_models.dart';
import 'package:qr_scan_industry/src/model/periodic_task_request.dart';
import 'package:qr_scan_industry/src/model/scan.dart';
import 'package:qr_scan_industry/src/model/task.dart';
import 'package:qr_scan_industry/src/model/task_access.dart';
import 'package:qr_scan_industry/src/model/user.dart';
import 'package:qr_scan_industry/src/notifications/notification_card.dart';
import 'package:qr_scan_industry/src/notifications/notification_formatters.dart';
import 'package:qr_scan_industry/src/notifications/notifications_screen.dart';
import 'package:qr_scan_industry/src/notifications/notifications_service.dart';
import 'package:qr_scan_industry/src/tasks/periodic_task_card.dart';
import 'package:qr_scan_industry/src/tasks/task_components.dart';
import 'package:qr_scan_industry/strings.dart';

import 'support/test_data_provider.dart';

void main() {
  const dirMech = AccessRef(id: 1, uuid: 'dir-mech', name: 'Механика');
  const dirElec = AccessRef(id: 2, uuid: 'dir-elec', name: 'Электрика');
  const roleRef = AccessRef(id: 10, uuid: 'role-1', name: 'Обходчик');

  AccessProfile profile({
    AccessRef? direction = dirMech,
    bool allDirections = false,
    bool allDivisions = false,
  }) =>
      AccessProfile(
        permissions: {
          Perm.equipmentView,
          Perm.tasksView,
          Perm.tasksExecute,
          if (allDirections) Perm.scopeAllDirections,
          if (allDivisions) Perm.scopeAllDivisions,
        },
        role: roleRef,
        roleActive: true,
        companyId: '1',
        direction: direction,
      );

  group('TaskAccess, isTaskInMyScope и taskScopeLabel (бэкенд 04a8858)', () {
    test('TaskAccess кодирует и декодирует problem_direction_mode и direction без изменения TaskAdapter', () {
      final single = TaskAccess.fromInspectionJson({
        'direction_scope': 'single',
        'problem_direction_mode': 'single',
        'direction': {'id': 1, 'uuid': 'dir-mech', 'name': 'Механика'},
        'directions': [
          {'id': 1, 'uuid': 'dir-mech', 'name': 'Механика'},
        ],
        'allowed_actions': ['execute'],
      });
      expect(single.problemDirectionMode, TaskAccess.problemModeSingle);
      expect(single.direction?.uuid, 'dir-mech');
      expect(single.isShared, isFalse);

      final roundTrippedSingle = TaskAccess.decode(single.encode())!;
      expect(roundTrippedSingle.problemDirectionMode, 'single');
      expect(roundTrippedSingle.direction?.name, 'Механика');

      final none = TaskAccess.fromInspectionJson({
        'direction_scope': 'all',
        'problem_direction_mode': 'none',
        'direction': null,
        'directions': const [],
        'allowed_actions': ['execute'],
      });
      expect(none.problemDirectionMode, TaskAccess.problemModeNone);
      expect(none.isShared, isFalse);

      final roundTrippedNone = TaskAccess.decode(none.encode())!;
      expect(roundTrippedNone.problemDirectionMode, 'none');
      expect(roundTrippedNone.isShared, isFalse);

      final legacyShared = TaskAccess.fromInspectionJson({
        'direction_scope': 'all',
        'directions': const [],
        'allowed_actions': ['execute'],
      });
      expect(legacyShared.problemDirectionMode, isNull);
      expect(legacyShared.isShared, isTrue);
    });

    test('матрица isTaskInMyScope и isScheduledTaskAvailable: allDirections, allDivisions, none, single, execute', () {
      const foreignSingle = TaskAccess(
        directionScope: 'single',
        problemDirectionMode: 'single',
        direction: dirElec,
        directions: [dirElec],
        allowedActions: [TaskAccess.actionExecute],
      );
      const foreignSingleNoExecute = TaskAccess(
        directionScope: 'single',
        problemDirectionMode: 'single',
        direction: dirElec,
        directions: [dirElec],
        allowedActions: [],
      );
      const problemNone = TaskAccess(
        directionScope: TaskAccess.scopeAll,
        problemDirectionMode: TaskAccess.problemModeNone,
        directions: [],
        allowedActions: [TaskAccess.actionExecute],
      );
      const problemNoneAssignedToMe = TaskAccess(
        inspectorUuid: 'user-1',
        directionScope: TaskAccess.scopeAll,
        problemDirectionMode: TaskAccess.problemModeNone,
        directions: [],
        allowedActions: [TaskAccess.actionExecute],
      );

      // Право «Все направления» видит задачи чужого направления, если есть execute.
      expect(
        isScheduledTaskAvailable(
          foreignSingle,
          userUuid: 'user-1',
          profile: profile(direction: dirMech, allDirections: true),
        ),
        isTrue,
      );
      // Но без execute задача всё равно недоступна.
      expect(
        isScheduledTaskAvailable(
          foreignSingleNoExecute,
          userUuid: 'user-1',
          profile: profile(direction: dirMech, allDirections: true),
        ),
        isFalse,
      );
      // Право «Все подразделения» само по себе НЕ открывает чужое направление.
      expect(
        isTaskInMyScope(
          foreignSingle,
          userUuid: 'user-1',
          profile: profile(
            direction: dirMech,
            allDirections: false,
            allDivisions: true,
          ),
        ),
        isFalse,
      );
      // Задача «Проблема» с mode=none НЕ видна даже с allDirections, пока не назначена лично.
      expect(
        isTaskInMyScope(
          problemNone,
          userUuid: 'user-1',
          profile: profile(direction: dirMech, allDirections: true),
        ),
        isFalse,
      );
      expect(
        isTaskInMyScope(
          problemNoneAssignedToMe,
          userUuid: 'user-1',
          profile: profile(direction: dirMech, allDirections: false),
        ),
        isTrue,
      );

      // Право `scope.all_directions` НЕ открывает обычные плановые/ППР задачи
      // чужого направления (только разовые проблемы `problemDirectionMode == single`).
      const foreignRegularPpr = TaskAccess(
        directionScope: 'single',
        problemDirectionMode: null,
        direction: dirElec,
        directions: [dirElec],
        allowedActions: [TaskAccess.actionExecute],
      );
      expect(
        isTaskInMyScope(
          foreignRegularPpr,
          userUuid: 'user-1',
          profile: profile(direction: dirMech, allDirections: true),
        ),
        isFalse,
      );

      // TaskAccess сохраняет priority в JSON для показа в PeriodicTaskCard.
      final withPriority = TaskAccess.fromInspectionJson({
        'direction_scope': 'single',
        'problem_direction_mode': 'single',
        'direction': {'id': 2, 'uuid': 'dir-elec', 'name': 'Электрика'},
        'directions': [
          {'id': 2, 'uuid': 'dir-elec', 'name': 'Электрика'},
        ],
        'priority': 'high',
        'allowed_actions': ['execute'],
      });
      expect(withPriority.priority, 'high');
      expect(TaskAccess.decode(withPriority.encode())?.priority, 'high');
    });

    test('taskScopeLabel: none -> Не выбрано, single -> всегда имя направления, legacy -> прежняя логика', () {
      final mechProfile = profile(direction: dirMech);

      const problemNone = TaskAccess(
        directionScope: TaskAccess.scopeAll,
        problemDirectionMode: TaskAccess.problemModeNone,
      );
      expect(
        taskScopeLabel(
          problemNone,
          profile: mechProfile,
          sharedLabel: TaskScopeStrings.shared,
          notSelectedLabel: TaskScopeStrings.notSelected,
        ),
        TaskScopeStrings.notSelected,
      );

      // Для single-проблемы имя показывается ВСЕГДА, даже если направление своё.
      const ownProblemSingle = TaskAccess(
        directionScope: 'single',
        problemDirectionMode: TaskAccess.problemModeSingle,
        direction: dirMech,
        directions: [dirMech],
      );
      expect(
        taskScopeLabel(
          ownProblemSingle,
          profile: mechProfile,
          sharedLabel: TaskScopeStrings.shared,
        ),
        'Механика',
      );

      // Защита от пустого имени направления.
      const emptyNameSingle = TaskAccess(
        directionScope: 'single',
        problemDirectionMode: TaskAccess.problemModeSingle,
        direction: AccessRef(id: 3, uuid: 'dir-empty', name: '   '),
      );
      expect(
        taskScopeLabel(
          emptyNameSingle,
          profile: mechProfile,
          sharedLabel: TaskScopeStrings.shared,
        ),
        isNull,
      );

      // Старая плановая общая задача -> «Общая задача».
      const legacyShared = TaskAccess(
        directionScope: TaskAccess.scopeAll,
      );
      expect(
        taskScopeLabel(
          legacyShared,
          profile: mechProfile,
          sharedLabel: TaskScopeStrings.shared,
        ),
        TaskScopeStrings.shared,
      );

      // Обычная плановая своего направления -> null.
      const legacyOwn = TaskAccess(
        directionScope: 'single',
        directions: [dirMech],
      );
      expect(
        taskScopeLabel(
          legacyOwn,
          profile: mechProfile,
          sharedLabel: TaskScopeStrings.shared,
        ),
        isNull,
      );
    });
  });

  group('NotificationsService SSE, переподключение и resync_required', () {
    late Directory hiveDir;
    late HttpServer server;
    late String baseUrl;
    late List<({String method, String path, String query})> requests;
    late Future<void> Function(HttpRequest req) handler;

    setUpAll(() {
      TestWidgetsFlutterBinding.ensureInitialized();
      HttpOverrides.global = null;
    });

    setUp(() async {
      NotificationsService.taskSyncDebounceDuration =
          const Duration(milliseconds: 20);
      hiveDir = await Directory.systemTemp.createTemp('notif_task_sync_');
      Hive.init(hiveDir.path);
      requests = [];
      handler = (req) async {
        req.response.statusCode = 200;
        req.response.headers.contentType = ContentType.json;
        if (req.uri.path.contains('/notifications/mobile')) {
          req.response.write(jsonEncode({
            'items': const [],
            'unread_count': 0,
            'total': 0,
          }));
        } else {
          req.response.write(jsonEncode(const []));
        }
        await req.response.close();
      };
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      baseUrl = 'http://127.0.0.1:${server.port}';
      dotenv.testLoad(fileInput: 'API_ENDPOINT=$baseUrl');
      API.baseUrl = baseUrl;
      server.listen((req) async {
        requests.add((
          method: req.method,
          path: req.uri.path,
          query: req.uri.query,
        ));
        await handler(req);
      });

      Hive.registerAdapter(UserAdapter(), override: true);
      Hive.registerAdapter(ScanAdapter(), override: true);
      Hive.registerAdapter(PeriodicTaskRequestAdapter(), override: true);
      Hive.registerAdapter(TaskAdapter(), override: true);
      await signInBeforeProvider();
      final dp = await testDataProvider();
      GlobalState.dataProvider = dp;
      Settings.dataProvider = dp;
      GlobalState.authUser = User(username: 'walker-1', role: 'walker')
        ..uuid = testOwner
        ..JWTToken = 'test-jwt';
      API.retryConnectionNow();
    });

    tearDown(() async {
      NotificationsService.taskSyncDebounceDuration = const Duration(seconds: 1);
      NotificationsService.instance.onLogout();
      await server.close(force: true);
      try {
        GlobalState.authUser = null;
      } catch (_) {}
      await Hive.close();
      if (await hiveDir.exists()) {
        await hiveDir.delete(recursive: true);
      }
    });

    test('shouldSyncTasksForNotificationEvent реагирует на new_task (включая delete без UUID), assigned_inspection и inspection_high_priority, игнорируя read', () {
      expect(
        NotificationsService.shouldSyncTasksForNotificationEvent({
          'action': 'delete',
          'notification_type': 'new_task',
          'notification_uuid': null,
        }),
        isTrue,
      );
      expect(
        NotificationsService.shouldSyncTasksForNotificationEvent({
          'action': 'upsert',
          'notification_type': 'assigned_inspection',
          'notification_uuid': 'n-1',
        }),
        isTrue,
      );
      expect(
        NotificationsService.shouldSyncTasksForNotificationEvent({
          'action': 'upsert',
          'notification_type': 'inspection_high_priority',
          'notification_uuid': 'n-2',
        }),
        isTrue,
      );
      expect(
        NotificationsService.shouldSyncTasksForNotificationEvent({
          'action': 'read',
          'notification_type': 'new_task',
          'notification_uuid': 'n-3',
        }),
        isFalse,
      );
    });

    test('SSE new_task delete без UUID и sse_reconnected обновляют taskBox, не трогая локальные очереди и фото', () async {
      final dp = GlobalState.dataProvider;
      // Кладём в кэш задачу, которую передали другому направлению, и локальный неотправленный осмотр с фото.
      await dp.taskBox.put(
        'task-transferred',
        Task(
          uuid: 'task-transferred',
          comment: 'Старая задача',
          resultStatus: 'scheduled',
          targetType: 'ad_hoc',
          periodicTask: null,
          equipmentUuid: 'eq-1',
          photos: const [],
          roles: const [],
        ),
      );
      await dp.scanBox.put(
        'event:local-1',
        Scan(
          files: const ['cGhvdG8='],
          equipmentUuid: 'eq-1',
          resultStatus: 'closed',
          comment: 'Неотправленный осмотр',
          eventId: 'local-1',
          storageKey: 'event:local-1',
          ownerUuid: testOwner,
          ownerServer: baseUrl,
        ),
      );

      // 0) Первый bootstrap() не вызывает лишний syncTasks() на первом подключении.
      await NotificationsService.instance.bootstrap();
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(
        requests.where((r) => r.path == '/v1/company/fault_inspections/'),
        isEmpty,
      );

      // 1) Событие delete без notification_uuid -> syncTasks удаляет переданную задачу, сохраняя scanBox.
      NotificationsService.instance.handleSseEventForTest(
        'notification',
        jsonEncode({
          'action': 'delete',
          'notification_type': 'new_task',
          'notification_uuid': null,
        }),
      );
      await Future<void>.delayed(const Duration(milliseconds: 120));

      expect(dp.taskBox.containsKey('task-transferred'), isFalse);
      expect(dp.scanBox.get('event:local-1')?.files, const ['cGhvdG8=']);
      final taskFetchesAfterDelete = requests
          .where((r) => r.path == '/v1/company/fault_inspections/')
          .length;
      expect(taskFetchesAfterDelete, greaterThan(0));

      // 2) Сигнал переподключения фонового SSE -> снова перечитывает задачи и ленту.
      requests.clear();
      NotificationsService.instance.handleForegroundDataForTest(
        {'type': 'sse_reconnected'},
      );
      await Future<void>.delayed(const Duration(milliseconds: 120));

      expect(
        requests.any((r) => r.path == '/v1/company/fault_inspections/'),
        isTrue,
      );
      expect(
        requests.any((r) => r.path == '/v1/company/notifications/mobile'),
        isTrue,
      );
      expect(dp.scanBox.containsKey('event:local-1'), isTrue);
    });

    test('resync_required в ответе задач безопасно перечитывает доступ и задачи, сохраняя локальные очереди', () async {
      final dp = GlobalState.dataProvider;
      await dp.scanBox.put(
        'event:local-keep',
        Scan(
          files: const ['cGhvdG8='],
          equipmentUuid: 'eq-1',
          resultStatus: 'closed',
          comment: 'Черновик в очереди',
          eventId: 'local-keep',
          storageKey: 'event:local-keep',
          ownerUuid: testOwner,
          ownerServer: baseUrl,
        ),
      );

      var scheduledCalls = 0;
      handler = (req) async {
        req.response.statusCode = 200;
        req.response.headers.contentType = ContentType.json;
        if (req.uri.path == '/v1/user/me') {
          req.response.write(jsonEncode({
            'id': 1,
            'uuid': testOwner,
            'username': 'walker-1',
            'role': 'walker',
            'company_id': 1,
          }));
        } else if (req.uri.path == '/v1/company/fault_inspections/' &&
            req.uri.queryParameters['status'] == 'scheduled') {
          scheduledCalls++;
          if (scheduledCalls == 1) {
            req.response.write(jsonEncode({
              'resync_required': true,
              'resync_reason': 'access_changed',
            }));
          } else {
            req.response.write(jsonEncode(const []));
          }
        } else {
          req.response.write(jsonEncode(const []));
        }
        await req.response.close();
      };

      await dp.syncTasks();

      expect(scheduledCalls, 2);
      expect(dp.tasksSyncFailed, isFalse);
      expect(dp.scanBox.get('event:local-keep')?.files, const ['cGhvdG8=']);
    });
  });

  group('Уведомления problem_unassigned, new_task и inspection_high_priority', () {
    late Directory hiveDir;

    setUp(() async {
      hiveDir = await Directory.systemTemp.createTemp('notif_ui_');
      Hive.init(hiveDir.path);
    });

    tearDown(() async {
      NotificationsService.instance.onLogout();
      try {
        GlobalState.authUser = null;
      } catch (_) {}
      await Hive.close();
      if (await hiveDir.exists()) {
        await hiveDir.delete(recursive: true);
      }
    });

    Future<DataProvider> initInMemoryProvider(WidgetTester tester) async {
      final dp = (await tester.runAsync(() async {
        Hive.registerAdapter(UserAdapter(), override: true);
        await Hive.openBox<User>('users', bytes: Uint8List(0));
        await Hive.openBox<String>('strings', bytes: Uint8List(0));
        await Hive.openBox<String>('account_state', bytes: Uint8List(0));
        await signInBeforeProvider();
        return testDataProvider();
      }))!;
      GlobalState.dataProvider = dp;
      Settings.dataProvider = dp;
      GlobalState.authUser = User(username: 'walker-1', role: 'walker')
        ..uuid = testOwner;
      dp.accessProfile.value = profile(direction: dirMech);
      return dp;
    }

    testWidgets(
        'problem_unassigned не подставляет своё направление и при тапе не открывает карточку деталей',
        (tester) async {
      await initInMemoryProvider(tester);

      final detached = AppNotification.fromJson({
        'uuid': 'notif-unassigned-1',
        'notification_type': 'assigned_inspection',
        'title': 'Назначение снято',
        'description': 'С вас снято назначение по задаче «Проблема».',
        'status': 'unassigned',
        'is_read': false,
        'created_at': '2026-12-25T10:00:00Z',
        'equipment_uuid': null,
        'inspection_uuid': null,
        'can_open_target': false,
        'payload': {
          'unassigned': {'unassigned_at': '2026-12-25T10:00:00Z'},
        },
      });

      expect(detached.isDetachedUnassigned, isTrue);
      expect(NotificationFormatters.shouldShowExecutor(detached), isFalse);
      expect(NotificationFormatters.executorLabel(detached), isEmpty);

      // Проверяем NotificationCard напрямую: нет текста «Исполнитель» и «Механика».
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(
            body: NotificationCard(notification: detached, onTap: () {}),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Назначение снято'), findsOneWidget);
      expect(find.textContaining('Исполнитель'), findsNothing);
      expect(find.textContaining('Механика'), findsNothing);

      // Проверяем тап в NotificationsScreen: отмечается прочитанным, но шит не открывается.
      final service = NotificationsService.instance;
      service.hasLoadedOnce.value = true;
      service.isLoading.value = false;
      service.notifications.value = [detached];
      service.unreadCount.value = 1;

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: const NotificationsScreen(),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Назначение снято'));
      await tester.pumpAndSettle();

      // Bottom sheet деталей НЕ открылся, статус стал прочитанным.
      expect(find.byType(BottomSheet), findsNothing);
      expect(service.notifications.value.single.isRead, isTrue);
      expect(service.unreadCount.value, 0);

      // Останавливаем таймеры службы до размонтирования дерева виджетов.
      service.dispose();
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets(
        'детальная шторка уведомления показывает оборудование по equipmentName при пустом кэше inventoryRecords',
        (tester) async {
      await initInMemoryProvider(tester);
      API.simulateOffline = true;
      addTearDown(() => API.simulateOffline = false);

      final notif = AppNotification.fromJson({
        'uuid': 'notif-eq-fallback-1',
        'notification_type': 'new_task',
        'title': 'Новая задача: Проблема',
        'description': 'Течь масла на сальнике',
        'status': 'new',
        'is_read': false,
        'created_at': '2026-12-26T12:00:00Z',
        'equipment_uuid': 'eq-foreign-999',
        'equipment_name': 'Станок ТВ-16',
        'can_open_target': true,
      });

      final service = NotificationsService.instance;
      service.onLogout();
      service.hasLoadedOnce.value = true;
      service.isLoading.value = false;
      service.notifications.value = [notif];
      service.unreadCount.value = 1;

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: const NotificationsScreen(),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Новая задача: Проблема'));
      await tester.pumpAndSettle();

      expect(find.byType(BottomSheet), findsOneWidget);
      expect(find.text('ОБОРУДОВАНИЕ'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(BottomSheet),
          matching: find.text('Станок ТВ-16'),
        ),
        findsOneWidget,
      );

      service.onLogout();
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets(
        'NotificationsScreen в офлайне при пустом списке показывает ошибку связи вместо «Уведомлений пока нет»',
        (tester) async {
      await initInMemoryProvider(tester);
      API.simulateOffline = true;
      addTearDown(() => API.simulateOffline = false);

      final service = NotificationsService.instance;
      service.onLogout();
      service.hasLoadedOnce.value = true;
      service.isLoading.value = false;
      service.lastLoadOffline.value = true;
      service.lastLoadFailed.value = true;

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: const NotificationsScreen(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Нет связи с сервером'), findsOneWidget);
      expect(find.text('Повторить'), findsOneWidget);
      expect(find.text('Уведомлений пока нет'), findsNothing);

      service.onLogout();
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets(
        'new_task с payload.direction и inspection_high_priority с payload.target_role показывают направление/роль',
        (tester) async {
      await initInMemoryProvider(tester);

      final newTaskNotif = AppNotification.fromJson({
        'uuid': 'notif-new-task-1',
        'notification_type': 'new_task',
        'title': 'Новая задача: Проблема',
        'description': 'Течь масла\nНаправление: Электрика',
        'status': 'new',
        'is_read': false,
        'created_at': '2026-12-25T10:05:00Z',
        'equipment_uuid': 'eq-1',
        'inspection_uuid': 'insp-1',
        'can_open_target': true,
        'payload': {
          'periodic_task': {'direction_mode': 'single'},
          'direction': {'id': 2, 'uuid': 'dir-elec', 'name': 'Электрика'},
        },
      });
      final highPrioNotif = AppNotification.fromJson({
        'uuid': 'notif-high-1',
        'notification_type': 'inspection_high_priority',
        'title': 'Высокий приоритет',
        'description': 'Перегрев двигателя',
        'status': 'new',
        'is_read': false,
        'created_at': '2026-12-25T10:06:00Z',
        'priority': 'high',
        'priority_display': 'Высокий',
        'target_scope': 'role',
        'equipment_uuid': 'eq-1',
        'inspection_uuid': 'insp-2',
        'can_open_target': true,
        'payload': {
          'target_role': {'id': 2, 'uuid': 'dir-elec', 'name': 'Электрика'},
        },
      });

      expect(
        NotificationFormatters.executorLabel(newTaskNotif),
        'Исполнитель: Электрика',
      );
      expect(
        NotificationFormatters.executorLabel(highPrioNotif),
        'Исполнитель: Электрика',
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(
            body: Column(
              children: [
                NotificationCard(notification: newTaskNotif, onTap: () {}),
                NotificationCard(notification: highPrioNotif, onTap: () {}),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Новая задача: Проблема'), findsOneWidget);
      expect(find.text('Высокий приоритет'), findsOneWidget);
      expect(find.text('Высокий'), findsOneWidget);
      expect(find.textContaining('Исполнитель: Электрика'), findsNWidgets(2));
    });

    testWidgets(
        'NotificationCard показывает название оборудования для «Новая задача: Проблема» и не дублирует его, если оно уже в заголовке',
        (tester) async {
      await initInMemoryProvider(tester);

      final problemNotif = AppNotification.fromJson({
        'uuid': 'notif-eq-1',
        'notification_type': 'new_task',
        'title': 'Новая задача: Проблема',
        'description': 'Неисправность: Течь масла\nНаправление: Электрика',
        'status': 'new',
        'is_read': false,
        'created_at': '2026-12-26T10:00:00Z',
        'equipment_uuid': 'eq-1',
        'equipment_name': 'Компрессор К-100',
        'inspection_uuid': 'insp-1',
        'can_open_target': true,
      });
      final regularNotif = AppNotification.fromJson({
        'uuid': 'notif-eq-2',
        'notification_type': 'new_task',
        'title': 'Насос Н-5: Ежедневный осмотр',
        'description': 'Плановый обход',
        'status': 'new',
        'is_read': false,
        'created_at': '2026-12-26T10:05:00Z',
        'equipment_uuid': 'eq-2',
        'equipment_name': 'Насос Н-5',
        'inspection_uuid': 'insp-2',
        'can_open_target': true,
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(
            body: Column(
              children: [
                NotificationCard(notification: problemNotif, onTap: () {}),
                NotificationCard(notification: regularNotif, onTap: () {}),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Для проблемы equipmentName отображается отдельной строкой.
      expect(find.text('Компрессор К-100'), findsOneWidget);
      // Для обычной задачи, где имя уже в title, дублирующей строки нет.
      expect(find.text('Насос Н-5'), findsNothing);
      expect(find.text('Насос Н-5: Ежедневный осмотр'), findsOneWidget);
    });
  });

  group('Поиск/превью задач «Проблема», PeriodicTaskCard и c6b6022 markRead', () {
    testWidgets(
        'taskMatchesQuery ищет по описанию проблемы, problemTaskPreview убирает дубль направления, а PeriodicTaskCard показывает Направление и Приоритет',
        (tester) async {
      final task = Task(
        uuid: 't-prob-1',
        resultStatus: 'scheduled',
        targetType: 'ad_hoc',
        equipmentUuid: 'eq-1',
        equipmentName: 'Компрессор К-100',
        roles: const [],
        comment: null,
        access: const TaskAccess(
          directionScope: 'single',
          problemDirectionMode: TaskAccess.problemModeSingle,
          direction: dirElec,
          directions: [dirElec],
          priority: 'high',
          allowedActions: [TaskAccess.actionExecute],
        ),
        periodicTask: PeriodicTask(
          id: 1,
          uuid: 'pt-prob-1',
          equipment: Equipment(
            id: 100,
            uuid: 'eq-1',
            name: 'Компрессор К-100',
            typeModel: 'Atlas GA-55',
          ),
          node: null,
          title: 'Проблема',
          description:
              'Неисправность: Течь масла\nКомментарий: Проверить клеммы\nНаправление: Электрика',
          periodicityRule: 'once',
          periodicityRuleDisplay: 'Однократно',
          customRoles: const [],
          nextDueAt: DateTime.utc(2026, 12, 27, 10),
          lastRunAt: null,
          isActive: true,
          createdAt: DateTime.utc(2026, 12, 26, 10),
          updatedAt: DateTime.utc(2026, 12, 26, 10),
        ),
      );

      expect(taskMatchesQuery(task, 'клеммы'), isTrue);
      expect(taskMatchesQuery(task, 'течь масла'), isTrue);
      expect(taskMatchesQuery(task, 'несуществующий'), isFalse);
      expect(
        problemTaskPreview(task, scopeLabel: 'Электрика'),
        'Неисправность: Течь масла · Комментарий: Проверить клеммы',
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(
            body: Builder(
              builder: (ctx) => ElevatedButton(
                onPressed: () => showPeriodicTaskCard(
                  ctx,
                  task.periodicTask!,
                  task: task,
                ),
                child: const Text('OpenTaskCard'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('OpenTaskCard'));
      await tester.pumpAndSettle();

      expect(find.text(TaskCardStrings.directionLabel), findsOneWidget);
      expect(find.text('Электрика'), findsOneWidget);
      expect(find.text(TaskCardStrings.priorityLabel), findsOneWidget);
      expect(find.text('Высокий'), findsOneWidget);
    });

    test(
        'c6b6022: прямой markRead по устаревшему UUID (404) перечитывает ленту и подтягивает перевыпущенное уведомление',
        () async {
      final dir = await Directory.systemTemp.createTemp('notif_404_reissue_');
      Hive.init(dir.path);
      final localServer =
          await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final localBaseUrl = 'http://127.0.0.1:${localServer.port}';
      var getListCalls = 0;
      localServer.listen((req) async {
        final path = req.uri.path;
        if (path == '/v1/company/notifications/mobile/old-uuid/read') {
          req.response.statusCode = 404;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({'detail': 'Notification not found'}));
          await req.response.close();
          return;
        }
        if (path == '/v1/company/notifications/mobile') {
          getListCalls++;
          req.response.statusCode = 200;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({
            'items': [
              {
                'uuid': 'new-reissued-uuid',
                'notification_type': 'new_task',
                'title': 'Новая задача: Проблема',
                'description': 'Вернулась в направление',
                'status': 'new',
                'is_read': false,
                'created_at': '2026-12-26T12:00:00Z',
                'equipment_uuid': 'eq-1',
                'equipment_name': 'Компрессор К-100',
                'inspection_uuid': 'insp-1',
                'can_open_target': true,
              },
            ],
            'unread_count': 1,
            'total': 1,
          }));
          await req.response.close();
          return;
        }
        req.response.statusCode = 200;
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode({}));
        await req.response.close();
      });

      try {
        await signInBeforeProvider();
        final dp = await testDataProvider();
        GlobalState.dataProvider = dp;
        API.baseUrl = localBaseUrl;
        API.retryConnectionNow();
        final user = User(username: 'walker-c6b', role: 'walker')
          ..uuid = testOwner
          ..JWTToken = 'jwt-c6b';
        GlobalState.authUser = user;
        await dp.userBox.put('auth_user', user);

        final service = NotificationsService.instance;
        service.onLogout();
        service.notifications.value = [
          AppNotification.fromJson({
            'uuid': 'old-uuid',
            'notification_type': 'new_task',
            'title': 'Новая задача: Проблема',
            'description': 'Старая доставка',
            'status': 'new',
            'is_read': false,
            'created_at': '2026-12-26T11:00:00Z',
          }),
        ];
        service.unreadCount.value = 1;

        final ok = await service.markRead('old-uuid');
        expect(ok, isFalse);

        // Даём отработать unawaited(refreshList()).
        for (var i = 0; i < 30 && getListCalls == 0; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        await Future<void>.delayed(const Duration(milliseconds: 50));

        expect(getListCalls, greaterThanOrEqualTo(1));
        expect(service.notifications.value.single.uuid, 'new-reissued-uuid');
        expect(service.notifications.value.single.isRead, isFalse);
        expect(service.unreadCount.value, 1);

        service.onLogout();
      } finally {
        await localServer.close(force: true);
        GlobalState.authUser = null;
        await Hive.close();
        if (await dir.exists()) await dir.delete(recursive: true);
      }
    });
  });
}

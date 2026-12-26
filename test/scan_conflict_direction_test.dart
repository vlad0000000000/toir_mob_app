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
import 'package:qr_scan_industry/src/design/app_theme.dart';
import 'package:qr_scan_industry/src/http/api.dart';
import 'package:qr_scan_industry/src/model/inventory_record.dart';
import 'package:qr_scan_industry/src/model/periodic_task_request.dart';
import 'package:qr_scan_industry/src/model/priority.dart';
import 'package:qr_scan_industry/src/model/problem_direction_option.dart';
import 'package:qr_scan_industry/src/model/scan.dart';
import 'package:qr_scan_industry/src/model/typical_problem.dart';
import 'package:qr_scan_industry/src/model/user.dart';
import 'package:qr_scan_industry/src/qr/scan_conflict_screen.dart';
import 'package:qr_scan_industry/src/qr/scan_error_messages.dart';
import 'package:qr_scan_industry/strings.dart';

import 'support/test_data_provider.dart';

// Минимальный валидный 1x1 PNG в base64.
const _pngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';

void main() {
  late Directory hiveDir;
  late HttpServer server;
  late String baseUrl;
  late List<({String method, String path, Map<String, String> headers, String body})>
      requests;
  late Future<void> Function(HttpRequest req, String body) handler;

  const dirMech = ProblemDirectionOption(
    id: 1,
    uuid: 'dir-mech',
    name: 'Механика',
    description: 'Механические узлы',
  );
  const dirElec = ProblemDirectionOption(
    id: 2,
    uuid: 'dir-elec',
    name: 'Электрика',
    description: 'Электрические шкафы',
  );

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    HttpOverrides.global = null;
  });

  Future<void> startServer() async {
    requests = [];
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    baseUrl = 'http://127.0.0.1:${server.port}';
    dotenv.testLoad(fileInput: 'API_ENDPOINT=$baseUrl');
    API.baseUrl = baseUrl;
    server.listen((req) async {
      final rawBytes = <int>[];
      await for (final chunk in req) {
        rawBytes.addAll(chunk);
      }
      final body = const Utf8Decoder(allowMalformed: true).convert(rawBytes);
      final headers = <String, String>{};
      req.headers.forEach((k, v) => headers[k.toLowerCase()] = v.join(', '));
      requests.add((
        method: req.method,
        path: req.uri.path,
        headers: headers,
        body: body,
      ));
      await handler(req, body);
    });
  }

  Future<DataProvider> createProvider({bool withLiveJwt = true}) async {
    dotenv.testLoad(fileInput: 'API_ENDPOINT=$baseUrl');
    Hive.registerAdapter(UserAdapter(), override: true);
    Hive.registerAdapter(ScanAdapter(), override: true);
    Hive.registerAdapter(PeriodicTaskRequestAdapter(), override: true);
    Hive.registerAdapter(TypicalProblemAdapter(), override: true);
    Hive.registerAdapter(InventoryAdapter(), override: true);
    await signInBeforeProvider();
    final dp = await testDataProvider();
    GlobalState.dataProvider = dp;
    Settings.dataProvider = dp;
    if (withLiveJwt) {
      GlobalState.authUser = User(username: 'walker-1', role: 'walker')
        ..uuid = testOwner
        ..JWTToken = 'test-jwt';
    }
    API.retryConnectionNow();
    return dp;
  }

  Future<DataProvider> createInMemoryProvider(WidgetTester tester) async {
    final dp = (await tester.runAsync(() async {
      dotenv.testLoad(fileInput: 'API_ENDPOINT=$baseUrl');
      Hive.registerAdapter(UserAdapter(), override: true);
      Hive.registerAdapter(ScanAdapter(), override: true);
      Hive.registerAdapter(PeriodicTaskRequestAdapter(), override: true);
      Hive.registerAdapter(TypicalProblemAdapter(), override: true);
      Hive.registerAdapter(InventoryAdapter(), override: true);
      await Hive.openBox<User>('users', bytes: Uint8List(0));
      await Hive.openBox<String>('strings', bytes: Uint8List(0));
      await Hive.openBox<Scan>('scans', bytes: Uint8List(0));
      await Hive.openBox<Scan>('pending_scans', bytes: Uint8List(0));
      await Hive.openBox<PeriodicTaskRequest>(
        'periodic_tasks',
        bytes: Uint8List(0),
      );
      await Hive.openBox<PeriodicTaskRequest>(
        'pending_periodic_tasks',
        bytes: Uint8List(0),
      );
      await Hive.openBox<String>('account_state', bytes: Uint8List(0));
      await signInBeforeProvider();
      return testDataProvider();
    }))!;
    GlobalState.dataProvider = dp;
    Settings.dataProvider = dp;
    GlobalState.authUser = User(username: 'walker-1', role: 'walker')
      ..uuid = testOwner;
    return dp;
  }

  setUp(() async {
    hiveDir = await Directory.systemTemp.createTemp('scan_conflict_dir_');
    Hive.init(hiveDir.path);
    handler = (req, body) async {
      req.response.statusCode = 201;
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode({'uuid': 'insp-ok-1'}));
      await req.response.close();
    };
    await startServer();
  });

  tearDown(() async {
    await server.close(force: true);
    try {
      GlobalState.authUser = null;
    } catch (_) {}
    await Hive.close();
    if (await hiveDir.exists()) {
      await hiveDir.delete(recursive: true);
    }
  });

  group('422 invalid_direction и invalid_problem_report в очереди', () {
    test(
        '422 invalid_direction: сохраняет lastErrorCode, замена направления и сброс в null меняют eventId, сохраняют storageKey и фото',
        () async {
      final dp = await createProvider();
      var attempts = 0;
      handler = (req, body) async {
        attempts++;
        if (attempts == 1) {
          req.response.statusCode = 422;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({
            'detail': 'Направление не найдено или неактивно.',
            'code': invalidDirectionCode,
          }));
          await req.response.close();
          return;
        }
        req.response.statusCode = 201;
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode({'uuid': 'insp-dir-ok'}));
        await req.response.close();
      };

      final originalEventId = Scan.newEventId();
      final storageKey = Scan.storageKeyForEventId(originalEventId);
      final scan = Scan(
        files: const [_pngBase64],
        equipmentUuid: 'eq-1',
        resultStatus: 'closed',
        comment: 'Течь сальника',
        faultUuid: 'tp-1',
        faultTitle: 'Течь масла',
        isOtherFault: false,
        eventId: originalEventId,
        storageKey: storageKey,
        ownerUuid: testOwner,
        ownerServer: baseUrl,
        createProblemTask: true,
        problemDirectionUuid: dirMech.uuid,
        problemDirectionName: dirMech.name,
      );
      await dp.scanBox.put(storageKey, scan);

      await dp.syncScansFresh();

      final rejected = dp.scanBox.get(storageKey)!;
      expect(rejected.isRejected, isTrue);
      expect(rejected.lastErrorCode, invalidDirectionCode);
      expect(rejected.lastError, ProblemDirectionStrings.invalidDirectionError);
      expect(
        isInvalidDirectionConflict(
          errorCode: rejected.lastErrorCode,
          storedError: rejected.lastError,
        ),
        isTrue,
      );

      final outcome = await dp.resendScanWithDirection(
        storageKey,
        directionUuid: dirElec.uuid,
        directionName: dirElec.name,
      );
      expect(outcome, ScanRetryOutcome.delivered);
      expect(dp.scanBox.isEmpty, isTrue);

      final posts = requests
          .where((r) => r.method == 'POST' && r.path == '/v1/company/fault_inspections/')
          .toList();
      expect(posts, hasLength(2));
      expect(posts[0].headers['idempotency-key'], originalEventId);
      expect(posts[1].headers['idempotency-key'], isNot(originalEventId));
      expect(posts[1].body, contains('name="problem_direction_uuid"'));
      expect(posts[1].body, contains(dirElec.uuid));
      expect(posts[1].body, contains('name="files"'));
    });

    test(
        'resendScanWithDirection(null) в офлайне сохраняет 1 запись под тем же storageKey после перезапуска Hive и не шлёт problem_direction_uuid при доставке',
        () async {
      final dp = await createProvider();
      final originalEventId = Scan.newEventId();
      final storageKey = Scan.storageKeyForEventId(originalEventId);
      final scan = Scan(
        files: const [_pngBase64],
        equipmentUuid: 'eq-1',
        resultStatus: 'closed',
        comment: 'Вибрация',
        isOtherFault: true,
        priority: 'high',
        eventId: originalEventId,
        storageKey: storageKey,
        ownerUuid: testOwner,
        ownerServer: baseUrl,
        createProblemTask: true,
        problemDirectionUuid: dirMech.uuid,
        problemDirectionName: dirMech.name,
        lastError: ProblemDirectionStrings.invalidDirectionError,
        lastErrorCode: invalidDirectionCode,
      );
      await dp.scanBox.put(storageKey, scan);

      // Закрываем сервер, чтобы имитировать офлайн во время переотправки.
      await server.close(force: true);
      final outcome = await dp.resendScanWithDirection(
        storageKey,
        directionUuid: null,
        directionName: null,
      );
      expect(outcome, ScanRetryOutcome.deferred);
      expect(dp.scanBox.length + dp.scanPendingBox.length, 1);

      // Имитируем перезапуск Hive.
      await Hive.close();
      Hive.init(hiveDir.path);
      await startServer();
      final dp2 = await createProvider();

      expect(dp2.scanBox.length + dp2.scanPendingBox.length, 1);
      final restored =
          (dp2.scanBox.get(storageKey) ?? dp2.scanPendingBox.get(storageKey))!;
      expect(restored.key(), storageKey);
      expect(restored.eventId, isNot(originalEventId));
      expect(restored.problemDirectionUuid, isNull);
      expect(restored.problemDirectionName, isNull);
      expect(restored.files, const [_pngBase64]);
      expect(restored.lastError, isNull);
      expect(restored.lastErrorCode, isNull);

      // Подменяем ownerServer на новый порт для проверки доставки.
      final rebound = Scan(
        files: restored.files,
        equipmentUuid: restored.equipmentUuid,
        resultStatus: restored.resultStatus,
        comment: restored.comment,
        isOtherFault: restored.isOtherFault,
        priority: restored.priority,
        eventId: restored.eventId,
        storageKey: restored.storageKey,
        ownerUuid: testOwner,
        ownerServer: baseUrl,
        createProblemTask: restored.createProblemTask,
        problemDirectionUuid: restored.problemDirectionUuid,
        problemDirectionName: restored.problemDirectionName,
      );
      await dp2.scanPendingBox.delete(storageKey);
      await dp2.scanBox.put(storageKey, rebound);
      await dp2.syncScansFresh();

      expect(dp2.scanBox.isEmpty, isTrue);
      final post = requests.singleWhere(
        (r) => r.method == 'POST' && r.path == '/v1/company/fault_inspections/',
      );
      expect(post.body, contains('name="create_problem_task"'));
      expect(post.body, isNot(contains('name="problem_direction_uuid"')));
    });

    test(
        '422 invalid_problem_report запрещает resendScanWithoutFault, поддерживает замену типовой и перевод в Другое',
        () async {
      final dp = await createProvider();
      final originalEventId = Scan.newEventId();
      final storageKey = Scan.storageKeyForEventId(originalEventId);
      final scan = Scan(
        files: const [_pngBase64],
        equipmentUuid: 'eq-1',
        resultStatus: 'closed',
        comment: '',
        faultUuid: 'tp-archived',
        faultTitle: 'Старая течь',
        isOtherFault: false,
        eventId: originalEventId,
        storageKey: storageKey,
        ownerUuid: testOwner,
        ownerServer: baseUrl,
        createProblemTask: true,
        problemDirectionUuid: dirMech.uuid,
        problemDirectionName: dirMech.name,
        lastError: ProblemDirectionStrings.invalidProblemReportError,
        lastErrorCode: invalidProblemReportCode,
      );
      await dp.scanBox.put(storageKey, scan);

      // Запрещено отправлять createProblemTask без неисправности.
      final forbidden = await dp.resendScanWithoutFault(storageKey);
      expect(forbidden, ScanRetryOutcome.unchanged);
      expect(dp.scanBox.get(storageKey)!.isRejected, isTrue);

      // Перевод в «Другое» с пустым комментарием отклоняется локально.
      final emptyComment = await dp.resendScanWithProblem(
        storageKey,
        faultUuid: '',
        isOtherFault: true,
        priority: 'high',
        comment: '   ',
      );
      expect(emptyComment, ScanRetryOutcome.unchanged);

      // Валидный перевод в «Другое» доставляется с новым eventId и прежними фото/направлением.
      final ok = await dp.resendScanWithProblem(
        storageKey,
        faultUuid: '',
        isOtherFault: true,
        priority: 'high',
        comment: 'Сильный стук в редукторе',
      );
      expect(ok, ScanRetryOutcome.delivered);
      expect(dp.scanBox.isEmpty, isTrue);

      final post = requests.singleWhere(
        (r) => r.method == 'POST' && r.path == '/v1/company/fault_inspections/',
      );
      expect(post.headers['idempotency-key'], isNot(originalEventId));
      expect(post.body, contains('name="is_other_fault"'));
      expect(post.body, contains('name="priority"'));
      expect(post.body, contains('high'));
      expect(post.body, contains('Сильный стук в редукторе'));
      expect(post.body, contains('name="problem_direction_uuid"'));
      expect(post.body, contains(dirMech.uuid));
      expect(post.body, contains('name="files"'));
    });

    test(
        'retryRejectedScan сохраняет eventId и очищает lastErrorCode при повторном отказе другого типа',
        () async {
      final dp = await createProvider();
      handler = (req, body) async {
        req.response.statusCode = 409;
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode({
          'detail': 'Компонент деактивирован',
          'code': 'inactive_component',
        }));
        await req.response.close();
      };

      final originalEventId = Scan.newEventId();
      final storageKey = Scan.storageKeyForEventId(originalEventId);
      await dp.scanBox.put(
        storageKey,
        Scan(
          files: const [],
          equipmentUuid: 'eq-1',
          resultStatus: 'closed',
          comment: 'Комментарий',
          faultUuid: 'tp-1',
          eventId: originalEventId,
          storageKey: storageKey,
          ownerUuid: testOwner,
          ownerServer: baseUrl,
          componentUuid: 'comp-1',
          createProblemTask: true,
          problemDirectionUuid: dirMech.uuid,
          problemDirectionName: dirMech.name,
          lastError: ProblemDirectionStrings.invalidDirectionError,
          lastErrorCode: invalidDirectionCode,
        ),
      );

      final outcome = await dp.retryRejectedScan(storageKey);
      expect(outcome, ScanRetryOutcome.rejected);

      final updated = dp.scanBox.get(storageKey)!;
      expect(updated.eventId, originalEventId);
      expect(updated.lastErrorCode, 'inactive_component');
      expect(
        isInvalidDirectionConflict(
          errorCode: updated.lastErrorCode,
          storedError: updated.lastError,
        ),
        isFalse,
      );
    });

    test(
        'legacy PeriodicTaskRequest с serverUuid != null догружает только фото без повторного POST /periodic_task/',
        () async {
      final dp = await createProvider();
      handler = (req, body) async {
        req.response.statusCode = 200;
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode({'ok': true}));
        await req.response.close();
      };

      final reqItem = PeriodicTaskRequest(
        equipmentUuid: 'eq-1',
        title: 'Проблема',
        description: 'Догрузка фото после обновления',
        periodicityRule: 'once',
        nextDueAt: '2026-12-25T10:00:00Z',
        params: const {'target_type': 'ad_hoc', 'priority': 'high'},
        photos: const [_pngBase64],
        eventId: 'evt-legacy-1',
        serverUuid: 'pt-already-created',
        ownerUuid: testOwner,
        ownerServer: baseUrl,
      );
      await dp.periodicTaskBox.put(reqItem.key(), reqItem);

      await dp.syncPeriodicTasksFresh();

      expect(dp.periodicTaskBox.isEmpty, isTrue);
      expect(
        requests.where((r) => r.path == '/v1/company/periodic_task/'),
        isEmpty,
      );
      final photoPosts = requests
          .where((r) => r.path == '/v1/company/periodic_task/pt-already-created/photos')
          .toList();
      expect(photoPosts, hasLength(1));
      expect(photoPosts.single.headers['idempotency-key'], 'evt-legacy-1:photos');
    });
  });

  group('ScanConflictScreen UI для invalid_direction и invalid_problem_report',
      () {
    testWidgets(
        'invalid_direction показывает строку Направление и кнопку «Выбрать другое направление», исключая отклонённое направление',
        (tester) async {
      final dp = await createInMemoryProvider(tester);
      dp.problemDirections.value = const [dirMech, dirElec];

      final scan = Scan(
        files: const [],
        equipmentUuid: 'eq-1',
        equipmentName: 'Компрессор К-100',
        resultStatus: 'closed',
        comment: 'Течь',
        faultUuid: 'tp-1',
        faultTitle: 'Течь сальника',
        isOtherFault: false,
        eventId: 'evt-ui-1',
        storageKey: 'event:evt-ui-1',
        ownerUuid: testOwner,
        ownerServer: baseUrl,
        createProblemTask: true,
        problemDirectionUuid: dirMech.uuid,
        problemDirectionName: dirMech.name,
        lastError: ProblemDirectionStrings.invalidDirectionError,
        lastErrorCode: invalidDirectionCode,
      );
      await tester.runAsync(() => dp.scanBox.put(scan.key(), scan));

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(
            body: Builder(
              builder: (ctx) => ElevatedButton(
                onPressed: () => Navigator.of(ctx).push(
                  MaterialPageRoute<void>(
                    builder: (_) => ScanConflictScreen(scan: scan),
                  ),
                ),
                child: const Text('OpenConflict'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('OpenConflict'));
      await tester.pumpAndSettle();

      expect(find.text(ProblemDirectionStrings.title), findsOneWidget);
      expect(find.text('Механика'), findsOneWidget);
      expect(find.text('Течь сальника'), findsOneWidget);
      expect(
        find.text(ProblemDirectionStrings.pickAnotherDirection),
        findsOneWidget,
      );

      await tester.tap(find.text(ProblemDirectionStrings.pickAnotherDirection));
      await tester.pumpAndSettle();

      // Отклонённое направление «Механика» исключено из списка пикера.
      expect(find.text(ProblemDirectionStrings.notSelectedOption), findsOneWidget);
      expect(find.text('Электрика'), findsOneWidget);
      expect(find.text('Механика'), findsOneWidget); // только в карточке под шитом
    });

    testWidgets(
        'invalid_problem_report скрывает «Отправить без неисправности», показывает «Заменить неисправность» и валидирует перевод в Другое при пустом комментарии',
        (tester) async {
      final dp = await createInMemoryProvider(tester);
      dp.typicalProblems.add(
        TypicalProblem(
          id: 2,
          uuid: 'tp-active',
          title: 'Перегрев подшипника',
          defaultPriority: 'high',
          equipmentUUID: 'eq-1',
        ),
      );

      final scan = Scan(
        files: const [],
        equipmentUuid: 'eq-1',
        equipmentName: 'Компрессор К-100',
        resultStatus: 'closed',
        comment: '',
        faultUuid: 'tp-deleted',
        faultTitle: 'Архивная течь',
        isOtherFault: false,
        eventId: 'evt-ui-2',
        storageKey: 'event:evt-ui-2',
        ownerUuid: testOwner,
        ownerServer: baseUrl,
        createProblemTask: true,
        problemDirectionUuid: dirMech.uuid,
        problemDirectionName: dirMech.name,
        lastError: ProblemDirectionStrings.invalidProblemReportError,
        lastErrorCode: invalidProblemReportCode,
      );
      await tester.runAsync(() => dp.scanBox.put(scan.key(), scan));

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(
            body: Builder(
              builder: (ctx) => ElevatedButton(
                onPressed: () => Navigator.of(ctx).push(
                  MaterialPageRoute<void>(
                    builder: (_) => ScanConflictScreen(scan: scan),
                  ),
                ),
                child: const Text('OpenConflict'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('OpenConflict'));
      await tester.pumpAndSettle();

      expect(find.text('Архивная течь'), findsOneWidget);
      expect(find.text(ScanConflictStrings.sendWithoutFault), findsNothing);
      expect(
        find.text(ProblemDirectionStrings.replaceProblem),
        findsOneWidget,
      );

      await tester.tap(find.text(ProblemDirectionStrings.replaceProblem));
      await tester.pumpAndSettle();

      expect(find.text('Перегрев подшипника'), findsOneWidget);
      expect(find.text(TypicalProblem.other.title), findsOneWidget);

      // Переходим в «Другое» с пустым исходным комментарием и проверяем валидацию.
      await tester.tap(find.text(TypicalProblem.other.title));
      await tester.pumpAndSettle();

      await tester
          .tap(find.text(ProblemDirectionStrings.replaceProblemSaveAndSend));
      await tester.pumpAndSettle();
      expect(find.text('Выберите приоритет'), findsOneWidget);
      expect(find.text('Укажите описание проблемы'), findsOneWidget);

      // Заполняем приоритет и комментарий.
      await tester.tap(find.text(Priorities.HIGH.name as String));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byType(TextField).last,
        'Посторонний шум двигателя',
      );
      await tester.pump();
      await tester
          .tap(find.text(ProblemDirectionStrings.replaceProblemSaveAndSend));
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pumpAndSettle();

      // Обновлённая запись лежит в очереди (в офлайне без JWT — deferred), с
      // новым eventId и прежним storageKey.
      final updated =
          dp.scanBox.get(scan.key()) ?? dp.scanPendingBox.get(scan.key());
      expect(updated, isNotNull);
      expect(updated!.isOtherFault, isTrue);
      expect(updated.priority, 'high');
      expect(updated.comment, 'Посторонний шум двигателя');
      expect(updated.eventId, isNot('evt-ui-2'));
    });

    testWidgets(
        'task_photo_limit_exceeded предлагает «Отправить без фото» вместо зацикленного «Повторить отправку»',
        (tester) async {
      final dp = await createInMemoryProvider(tester);
      API.simulateOffline = true;
      addTearDown(() => API.simulateOffline = false);
      final scan = Scan(
        files: const [_pngBase64],
        equipmentUuid: 'eq-1',
        equipmentName: 'Компрессор К-100',
        resultStatus: 'closed',
        comment: 'Течь на фланце',
        faultUuid: 'tp-1',
        faultTitle: 'Течь сальника',
        isOtherFault: false,
        eventId: 'evt-photo-limit',
        storageKey: 'event:evt-photo-limit',
        ownerUuid: testOwner,
        ownerServer: baseUrl,
        createProblemTask: true,
        problemDirectionUuid: dirElec.uuid,
        problemDirectionName: dirElec.name,
        lastError: ProblemDirectionStrings.taskPhotoLimitExceededError,
        lastErrorCode: taskPhotoLimitExceededCode,
      );
      await tester.runAsync(() => dp.scanBox.put(scan.key(), scan));

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(
            body: Builder(
              builder: (ctx) => ElevatedButton(
                onPressed: () => Navigator.of(ctx).push(
                  MaterialPageRoute<void>(
                    builder: (_) => ScanConflictScreen(scan: scan),
                  ),
                ),
                child: const Text('OpenConflict'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('OpenConflict'));
      await tester.pumpAndSettle();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();

      expect(
        find.text(ProblemDirectionStrings.taskPhotoLimitExceededError),
        findsOneWidget,
      );
      expect(
        find.text(ProblemDirectionStrings.taskPhotoLimitExceededWithDataHint),
        findsOneWidget,
      );
      expect(
        find.text(ScanConflictStrings.photoRefusedWithDataHint),
        findsNothing,
      );
      expect(find.text(ScanConflictStrings.sendWithoutFiles), findsOneWidget);
      expect(find.text(ScanConflictStrings.retry), findsNothing);

      // При удалении прямого осмотра без задачи диалог не упоминает «закрытую задачу».
      await tester.tap(find.text(ScanConflictStrings.delete));
      await tester.pumpAndSettle();
      expect(find.text(ScanConflictStrings.deleteDirectBody), findsOneWidget);
      expect(find.text(ScanConflictStrings.deleteBody), findsNothing);
    });
  });
}

import 'dart:convert';
import 'dart:io';

import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/settings.dart';
import 'package:qr_scan_industry/src/data/account_data_store.dart';
import 'package:qr_scan_industry/src/data/data_provider.dart';
import 'package:qr_scan_industry/src/data/inspection_submission_journal.dart';
import 'package:qr_scan_industry/src/data/session_server.dart';
import 'package:qr_scan_industry/src/http/api.dart';
import 'package:qr_scan_industry/src/model/consumption_norm.dart';
import 'package:qr_scan_industry/src/model/pending_repair.dart';
import 'package:qr_scan_industry/src/model/pending_repair_update.dart';
import 'package:qr_scan_industry/src/model/periodic_task_request.dart';
import 'package:qr_scan_industry/src/model/repair.dart';
import 'package:qr_scan_industry/src/model/scan.dart';
import 'package:qr_scan_industry/src/model/spare_part.dart';
import 'package:qr_scan_industry/src/model/typical_problem.dart';
import 'package:qr_scan_industry/src/model/usage_update.dart';
import 'package:qr_scan_industry/src/model/user.dart';

import 'support/test_data_provider.dart';

String _jwtWithSub(String sub) {
  String b64(Map<String, dynamic> map) =>
      base64Url.encode(utf8.encode(jsonEncode(map))).replaceAll('=', '');
  return '${b64({'alg': 'HS256'})}.${b64({'sub': sub})}.sig';
}

void main() {
  late Directory dir;
  late String previousBaseUrl;

  setUpAll(() {
    Hive
      ..registerAdapter(UserAdapter(), override: true)
      ..registerAdapter(ScanAdapter(), override: true)
      ..registerAdapter(UsageUpdateAdapter(), override: true)
      ..registerAdapter(PeriodicTaskRequestAdapter(), override: true)
      ..registerAdapter(PendingRepairAdapter(), override: true)
      ..registerAdapter(PendingRepairUpdateAdapter(), override: true)
      ..registerAdapter(RepairConsumptionAdapter(), override: true)
      ..registerAdapter(RepairNormItemAdapter(), override: true)
      ..registerAdapter(TypicalProblemAdapter(), override: true)
      ..registerAdapter(SparePartAdapter(), override: true)
      ..registerAdapter(ConsumptionNormAdapter(), override: true);
  });

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('multi_account_review_fixes');
    Hive.init(dir.path);
    dotenv.testLoad(fileInput: 'API_ENDPOINT=$testServer');
    previousBaseUrl = API.baseUrl;
    API.baseUrl = testServer;
    API.simulateOffline = false;
    API.retryConnectionNow();
  });

  tearDown(() async {
    API.simulateOffline = false;
    API.baseUrl = previousBaseUrl;
    await Hive.close();
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  test('пункт 8: adoptLoginQueueRecords перелинковывает Scan.usageKeys на новый ключ наработки', () async {
    final provider = await testDataProvider();
    GlobalState.dataProvider = provider;
    final token = _jwtWithSub('sub-42');

    await provider.userBox.put(
      'ivanov',
      User(username: 'ivanov', role: 'walker')..JWTToken = token,
    );
    await provider.rememberUserServer('ivanov');

    final usage = UsageUpdate(
      equipmentUuid: 'eq-1',
      usageParameterUuid: 'up-1',
      usageParameterValue: 120.5,
      createdAt: '2026-12-03T10:00:00Z',
    )
      ..ownerUuid = 'login:ivanov'
      ..ownerServer = testServer;
    final oldUsageKey = usage.key();
    await provider.scanUsageBox.put(oldUsageKey, usage);

    final scan = Scan(
      taskUuid: '',
      equipmentUuid: 'eq-1',
      resultStatus: 'closed',
      comment: 'Наработка',
      createdAt: '2026-12-03T10:00:00Z',
      closedAt: '2026-12-03T10:00:00Z',
      eventId: 'ev-1',
      usageKeys: [oldUsageKey],
    )
      ..ownerUuid = 'login:ivanov'
      ..ownerServer = testServer;
    await provider.scanBox.put(scan.key(), scan);

    await provider.adoptLoginQueueRecords(
      'ivanov',
      'uuid-42',
      accessToken: token,
    );

    final adoptedUsage = provider.scanUsageBox.values.single;
    final adoptedScan = provider.scanBox.values.single;
    expect(adoptedUsage.ownerUuid, 'uuid-42');
    expect(adoptedScan.ownerUuid, 'uuid-42');
    expect(adoptedScan.usageKeys, [adoptedUsage.key()]);
    expect(adoptedUsage.key(), isNot(oldUsageKey));
  });

  test('пункт 9: перенос пакета журнала и отметок closed_task_* из login:<name> в <uuid>', () async {
    final provider = await testDataProvider();
    GlobalState.dataProvider = provider;
    final token = _jwtWithSub('sub-99');

    await provider.userBox.put(
      'petrov',
      User(username: 'petrov', role: 'walker')..JWTToken = token,
    );
    await provider.rememberUserServer('petrov');

    await provider.ensureAccountScope('', username: 'petrov');
    await provider.markTaskClosedLocally('t-1', revision: 2);

    final usage = UsageUpdate(
      equipmentUuid: 'eq-2',
      usageParameterUuid: 'up-2',
      usageParameterValue: 50,
      createdAt: '2026-12-03T11:00:00Z',
    )
      ..ownerUuid = 'login:petrov'
      ..ownerServer = testServer;
    final scan = Scan(
      taskUuid: 't-2',
      equipmentUuid: 'eq-2',
      resultStatus: 'closed',
      comment: 'Ок',
      createdAt: '2026-12-03T11:00:00Z',
      closedAt: '2026-12-03T11:00:00Z',
      eventId: 'ev-j-1',
    )
      ..ownerUuid = 'login:petrov'
      ..ownerServer = testServer;
    final bundle = InspectionSubmissionBundle(
      id: 'bundle-login-1',
      ownerUuid: 'login:petrov',
      ownerServer: testServer,
      accountScope: accountScopeId(testServer, 'login:petrov'),
      taskClosedRevisions: const {'t-2': 1},
      usageUpdates: [usage],
      periodicTasks: const [],
      scans: [scan],
    );
    await provider.saveInspectionSubmissionBundle(bundle);

    await provider.ensureAccountScope('uuid-99', username: 'petrov');
    await provider.adoptLoginQueueRecords(
      'petrov',
      'uuid-99',
      accessToken: token,
    );

    expect(provider.isTaskClosedLocally('t-1'), isTrue);
    expect(provider.scanBox.values.single.ownerUuid, 'uuid-99');
    expect(provider.scanUsageBox.values.single.ownerUuid, 'uuid-99');
  });

  test('пункт 10: усыновление при другом регистре/смене логина и хранение по серверу', () async {
    final provider = await testDataProvider();
    GlobalState.dataProvider = provider;
    final token = _jwtWithSub('sub-case');

    await provider.userBox.put(
      'ivanov',
      User(username: 'ivanov', role: 'walker')..JWTToken = token,
    );
    await provider.rememberUserServer('ivanov');
    final scan = Scan(
      taskUuid: '',
      equipmentUuid: 'eq-9',
      resultStatus: 'closed',
      comment: 'Осмотр',
      createdAt: '2026-12-03T12:00:00Z',
      closedAt: '2026-12-03T12:00:00Z',
      eventId: 'ev-case',
    )
      ..ownerUuid = 'login:ivanov'
      ..ownerServer = testServer;
    await provider.scanBox.put(scan.key(), scan);

    await provider.adoptLoginQueueRecords(
      'Ivanov_New',
      'uuid-case',
      accessToken: token,
    );
    expect(provider.scanBox.values.single.ownerUuid, 'uuid-case');
    expect(provider.userBox.containsKey('ivanov'), isFalse);

    API.baseUrl = 'https://server-a.example';
    final userA = User(username: 'admin', role: 'walker')
      ..uuid = 'u-a'
      ..password = 'passA';
    await provider.addUser(userA);
    await provider.rememberUserServer('admin');

    API.baseUrl = 'https://server-b.example';
    final userB = User(username: 'admin', role: 'walker')
      ..uuid = 'u-b'
      ..password = 'passB';
    await provider.addUser(userB);
    await provider.rememberUserServer('admin');

    expect(
      provider.userBox
          .get(scopedUserBoxKey('admin', 'https://server-a.example'))
          ?.uuid,
      'u-a',
    );
    expect(
      provider.userBox
          .get(scopedUserBoxKey('admin', 'https://server-b.example'))
          ?.uuid,
      'u-b',
    );
  });

  test('пункт 11: состояние онбординга изолировано по аккаунтам', () async {
    final provider = await testDataProvider();
    GlobalState.dataProvider = provider;
    Settings.dataProvider = provider;

    await provider.ensureAccountScope('user-a');
    Settings.onboardingInProgress = true;
    Settings.onboardingStep = 3;
    Settings.onboardingCompleted = false;

    await provider.ensureAccountScope('user-b');
    expect(Settings.onboardingInProgress, isFalse);
    expect(Settings.onboardingStep, 0);
    expect(Settings.onboardingCompleted, isFalse);

    Settings.onboardingCompleted = true;
    await provider.ensureAccountScope('user-a');
    expect(Settings.onboardingInProgress, isTrue);
    expect(Settings.onboardingStep, 3);
    expect(Settings.onboardingCompleted, isFalse);
  });

  test('пункт 12: purgeStaleAccounts не удаляет папку учётки с неотправленной очередью', () async {
    final provider = await testDataProvider();
    GlobalState.dataProvider = provider;

    await provider.ensureAccountScope('old-with-queue');
    final queuedScope = provider.activeAccountScope;
    await provider.ensureAccountScope('old-empty');
    final emptyScope = provider.activeAccountScope;
    await provider.ensureAccountScope('current-user');

    final oldDate = DateTime.now()
        .toUtc()
        .subtract(const Duration(days: 60))
        .toIso8601String();
    await provider.stringBox.put(accountSeenKey(queuedScope), oldDate);
    await provider.stringBox.put(accountSeenKey(emptyScope), oldDate);

    final scan = Scan(
      taskUuid: '',
      equipmentUuid: 'eq-1',
      resultStatus: 'closed',
      comment: 'Ждёт отправки',
      createdAt: '2026-12-03T10:00:00Z',
      closedAt: '2026-12-03T10:00:00Z',
      eventId: 'ev-old-q',
    )
      ..ownerUuid = 'old-with-queue'
      ..ownerServer = testServer;
    await provider.scanBox.put(scan.key(), scan);

    final store = AccountDataStore.besides(provider.stringBox);
    final removed = await store.purgeStale(
      stringBox: provider.stringBox,
      activeScope: provider.activeAccountScope,
      now: DateTime.now(),
      protectedScopes: {queuedScope},
    );

    expect(removed, contains(emptyScope));
    expect(removed, isNot(contains(queuedScope)));
    expect(await Directory(store.folderOf(queuedScope)).exists(), isTrue);
    expect(await Directory(store.folderOf(emptyScope)).exists(), isFalse);
  });

  test('пункт 13 и 15: полная синхронизация норм/ЗИП без clear и удаление кэша структуры при 404', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    final serverUrl = 'http://127.0.0.1:${server.port}';
    dotenv.testLoad(fileInput: 'API_ENDPOINT=$serverUrl');
    API.baseUrl = serverUrl;
    API.retryConnectionNow();

    server.listen((req) async {
      await req.drain<void>();
      req.response.headers.contentType = ContentType.json;
      if (req.uri.path == '/v1/company/consumption_norms/') {
        req.response.write(jsonEncode([
          {
            'uuid': 'new-norm',
            'name': 'Новая норма',
            'usage_type': 'repair',
            'items': [],
          }
        ]));
      } else if (req.uri.path == '/v1/company/spare_parts/') {
        req.response.write(jsonEncode({
          'items': [
            {'uuid': 'new-sp', 'name': 'Новая деталь', 'quantity': 5}
          ],
          'deleted_uuids': [],
          'sync_until': '2026-12-03T12:00:00Z',
        }));
      } else {
        req.response.statusCode = 404;
      }
      await req.response.close();
    });

    await signInBeforeProvider();
    final provider = await testDataProvider();
    GlobalState.dataProvider = provider;
    final authUser = provider.userBox.get('auth_user')!..JWTToken = 'tok-1';
    await provider.userBox.put('auth_user', authUser);

    await provider.consumptionNormBox.put(
      'old-norm',
      ConsumptionNorm(
        uuid: 'old-norm',
        name: 'Старая норма',
        usageType: ConsumptionNorm.repairUsageType,
      ),
    );
    await provider.typicalProblemBox.put(
      'old-prob',
      TypicalProblem(
        id: 1,
        uuid: 'old-prob',
        title: 'Старая',
        defaultPriority: 'low',
        equipmentUUID: 'eq-1',
      ),
    );
    await provider.sparePartBox.put(
      'old-sp',
      SparePart(uuid: 'old-sp', name: 'Старая деталь', quantity: 1),
    );

    await provider.syncConsumptionNorms();
    await provider.syncSpareParts();

    expect(provider.consumptionNormBox.keys, ['new-norm']);
    expect(provider.sparePartBox.keys, ['new-sp']);

    final gen = provider.cacheGeneration;
    await provider.cacheEquipmentComponentsRaw(
      'eq-deleted',
      '[{"uuid":"c-1","name":"Узел","is_active":true}]',
      generation: gen,
    );
    expect(provider.cachedEquipmentComponentsRaw('eq-deleted'), isNotNull);
    final removed = await provider.removeCachedEquipmentComponents(
      'eq-deleted',
      generation: gen,
    );
    expect(removed, isTrue);
    expect(provider.cachedEquipmentComponentsRaw('eq-deleted'), isNull);
  });

  test('422 на инкрементальном окне ЗИП с курсором из будущего откатывается на полный проход', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    final serverUrl = 'http://127.0.0.1:${server.port}';
    dotenv.testLoad(fileInput: 'API_ENDPOINT=$serverUrl');
    API.baseUrl = serverUrl;
    API.retryConnectionNow();

    final requestedSince = <String?>[];
    server.listen((req) async {
      await req.drain<void>();
      req.response.headers.contentType = ContentType.json;
      if (req.uri.path == '/v1/company/spare_parts/') {
        final since = req.uri.queryParameters['updated_since'];
        requestedSince.add(since);
        if (since != null && since.startsWith('2026-12-09')) {
          req.response.statusCode = 422;
          req.response.write(jsonEncode({
            'detail': 'sync_until must not precede updated_since',
          }));
        } else {
          req.response.write(jsonEncode({
            'items': [
              {'uuid': 'sp-fresh', 'name': 'Свежий подшипник', 'quantity': 7}
            ],
            'deleted': [],
            'sync_until': '2026-12-03T15:00:00Z',
          }));
        }
      } else {
        req.response.statusCode = 404;
      }
      await req.response.close();
    });

    await signInBeforeProvider();
    final provider = await testDataProvider();
    GlobalState.dataProvider = provider;
    final authUser = provider.userBox.get('auth_user')!..JWTToken = 'tok-1';
    await provider.userBox.put('auth_user', authUser);

    await provider.sparePartBox.put(
      'sp-old',
      SparePart(uuid: 'sp-old', name: 'Старая деталь', quantity: 1),
    );
    await provider.accountStateBox.put(
      'spare_parts_cursor',
      '2026-12-09T12:41:36.828363Z',
    );
    await provider.markSparePartsFullResyncDone();

    final ok = await provider.syncSpareParts();
    expect(ok, isTrue);
    expect(provider.sparePartsSyncFailed, isFalse);
    expect(requestedSince.length, 2);
    expect(requestedSince.first, startsWith('2026-12-09'));
    expect(requestedSince.last, startsWith('1970-01-01'));
    expect(provider.sparePartBox.keys, ['sp-fresh']);
    expect(
      provider.getSparePartsCursor()?.toUtc().toIso8601String(),
      '2026-12-03T15:00:00.000Z',
    );
  });

  test('офлайн-вход на сервере A после онлайн-входа под тем же логином на сервере B сохраняет сервер активной сессии', () async {
    final provider = await testDataProvider();
    GlobalState.dataProvider = provider;

    const serverA = 'http://127.0.0.1:1';
    const serverB = 'https://server-b.example';

    API.baseUrl = serverA;
    final userA = User(username: 'shared_login', role: 'walker')
      ..uuid = 'uuid-a'
      ..password = 'passA'
      ..JWTToken = 'tok-a';
    await provider.addUser(userA);
    await provider.rememberUserServer('shared_login');

    API.baseUrl = serverB;
    final userB = User(username: 'shared_login', role: 'walker')
      ..uuid = 'uuid-b'
      ..password = 'passB'
      ..JWTToken = 'tok-b';
    await provider.addUser(userB);
    await provider.rememberUserServer('shared_login');

    // Возвращаемся на сервер A без сети и входим офлайн.
    API.baseUrl = serverA;
    API.retryConnectionNow();
    final loggedIn = await provider.login('shared_login', 'passA');
    expect(loggedIn?.uuid, 'uuid-a');
    expect(
      isSameServer(stored: provider.authUserServer, current: serverA),
      isTrue,
    );
    expect(provider.isUserOfThisServer('shared_login'), isTrue);
  });

  test('усыновление login:<name> переносит отложенные отметки closed_mark_v1 из stringBox', () async {
    final provider = await testDataProvider();
    GlobalState.dataProvider = provider;

    final token = _jwtWithSub('sub-deferred');
    final legacyUser = User(username: 'sidorov', role: 'walker')
      ..uuid = ''
      ..JWTToken = token;
    await provider.addUser(legacyUser);
    await provider.rememberUserServer('sidorov');

    final loginScope = accountScopeId(testServer, 'login:sidorov');
    final deferredKey = 'closed_mark_v1:$loginScope|task-deferred';
    await provider.stringBox.put(deferredKey, '3');

    await provider.ensureAccountScope('uuid-sidorov', username: 'sidorov');
    await provider.adoptLoginQueueRecords(
      'sidorov',
      'uuid-sidorov',
      accessToken: token,
    );

    expect(provider.stringBox.containsKey(deferredKey), isFalse);
    expect(
      provider.accountStateBox.get('closed_task_task-deferred'),
      'rev:3',
    );
  });

  test('однократная миграция onboardingCompleted из общего stringBox не скрывает обучение у нового обходчика', () async {
    final provider = await testDataProvider();
    GlobalState.dataProvider = provider;
    Settings.dataProvider = provider;

    await provider.ensureAccountScope('first-walker');
    final firstScope = provider.activeAccountScope;

    // Имитируем уже обновлённое устройство, где account_storage_v1 уже стоит,
    // но onboardingCompleted остался лежать в общем stringBox.
    await provider.stringBox.put(AccountDataStore.migrationKey, '1');
    await provider.stringBox.put(AccountDataStore.prefixMigrationKey, '1');
    await provider.stringBox.delete(AccountDataStore.onboardingMigrationKey);
    await provider.stringBox.put('onboardingCompleted', '1');
    await provider.accountStateBox.delete('onboardingCompleted');

    final store = AccountDataStore.besides(provider.stringBox);
    await store.migrateLegacy(
      stringBox: provider.stringBox,
      serverFallback: testServer,
      accountKeys: DataProvider.accountStateKeys,
      accountKeyPrefixes: DataProvider.accountStateKeyPrefixes,
    );

    expect(provider.stringBox.containsKey('onboardingCompleted'), isFalse);
    expect(provider.activeAccountScope, firstScope);
    expect(Settings.onboardingCompleted, isTrue);

    await provider.ensureAccountScope('second-walker');
    expect(Settings.onboardingCompleted, isFalse);
  });
}

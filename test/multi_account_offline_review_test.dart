import 'dart:convert';
import 'dart:io';

import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/src/data/account_data_store.dart';
import 'package:qr_scan_industry/src/data/data_provider.dart';
import 'package:qr_scan_industry/src/exceptions/app_exceptions.dart';
import 'package:qr_scan_industry/src/http/api.dart';
import 'package:qr_scan_industry/src/http/token_refresher.dart';
import 'package:qr_scan_industry/src/login/sign_out.dart';
import 'package:qr_scan_industry/src/model/access_profile.dart';
import 'package:qr_scan_industry/src/model/company.dart';
import 'package:qr_scan_industry/src/model/consumption_norm.dart';
import 'package:qr_scan_industry/src/model/equipment_fault.dart';
import 'package:qr_scan_industry/src/model/equipment_state.dart';
import 'package:qr_scan_industry/src/model/inventory_record.dart';
import 'package:qr_scan_industry/src/model/pending_repair.dart';
import 'package:qr_scan_industry/src/model/pending_repair_update.dart';
import 'package:qr_scan_industry/src/model/periodic_task_models.dart';
import 'package:qr_scan_industry/src/model/periodic_task_request.dart';
import 'package:qr_scan_industry/src/model/periodicity_rule.dart';
import 'package:qr_scan_industry/src/model/repair.dart';
import 'package:qr_scan_industry/src/model/responsible_user.dart';
import 'package:qr_scan_industry/src/model/scan.dart';
import 'package:qr_scan_industry/src/model/session.dart';
import 'package:qr_scan_industry/src/model/spare_part.dart';
import 'package:qr_scan_industry/src/model/task.dart';
import 'package:qr_scan_industry/src/model/typical_problem.dart';
import 'package:qr_scan_industry/src/model/usage_unit.dart';
import 'package:qr_scan_industry/src/model/usage_update.dart';
import 'package:qr_scan_industry/src/model/user.dart';

class _TestServer {
  HttpServer? _server;
  int port = 0;
  int _tokenSeq = 0;

  bool aAllDivisions = false;
  final Map<String, String> tokenOwner = {};
  final Set<String> revokedTokens = {};
  final List<({String owner, String path})> submittedScans = [];

  Future<void> start({int bindPort = 0}) async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, bindPort);
    port = _server!.port;
    _server!.listen(_handle);
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
  }

  String _makeJwt(String sub) {
    final header = base64Url.encode(utf8.encode('{"alg":"HS256"}'));
    final payload = base64Url.encode(
      utf8.encode(jsonEncode({'sub': sub, 'seq': ++_tokenSeq})),
    );
    return '$header.$payload.sig';
  }

  String? _ownerFromRequest(HttpRequest req) {
    final auth = req.headers.value(HttpHeaders.authorizationHeader) ?? '';
    if (!auth.startsWith('Bearer ')) return null;
    final token = auth.substring('Bearer '.length).trim();
    if (revokedTokens.contains(token)) return null;
    return tokenOwner[token];
  }

  Future<void> _sendJson(HttpRequest req, int status, Object? body) async {
    req.response.statusCode = status;
    req.response.headers.contentType = ContentType.json;
    if (body != null) {
      req.response.write(jsonEncode(body));
    }
    await req.response.close();
  }

  Future<void> _handle(HttpRequest req) async {
    final path = req.uri.path;
    final method = req.method;

    if (path == '/v1/system/ping') {
      await _sendJson(req, 200, {'status': 'ok'});
      return;
    }

    if (path == '/v1/auth/login' && method == 'POST') {
      final raw = await utf8.decoder.bind(req).join();
      final data = jsonDecode(raw) as Map<String, dynamic>;
      final username = (data['username'] as String? ?? '').trim().toLowerCase();
      final password = data['password'] as String? ?? '';
      if (username == 'walker_a' && password == 'pass_a') {
        final access = _makeJwt('uuid-a');
        tokenOwner[access] = 'uuid-a';
        await _sendJson(req, 200, {
          'role': 'walker',
          'access_token': access,
          'refresh_token': 'ref-a-$_tokenSeq',
        });
        return;
      }
      if (username == 'walker_b' && password == 'pass_b') {
        final access = _makeJwt('uuid-b');
        tokenOwner[access] = 'uuid-b';
        await _sendJson(req, 200, {
          'role': 'walker',
          'access_token': access,
          'refresh_token': 'ref-b-$_tokenSeq',
        });
        return;
      }
      await _sendJson(req, 401, {'detail': 'Invalid credentials'});
      return;
    }

    if (path == '/v1/auth/logout/' && method == 'DELETE') {
      final auth = req.headers.value(HttpHeaders.authorizationHeader) ?? '';
      if (auth.startsWith('Bearer ')) {
        revokedTokens.add(auth.substring('Bearer '.length).trim());
      }
      req.response.statusCode = 204;
      await req.response.close();
      return;
    }

    if (path == '/v1/auth/refresh' && method == 'POST') {
      await _sendJson(req, 401, {'detail': 'Invalid refresh token'});
      return;
    }

    final owner = _ownerFromRequest(req);
    if (owner == null) {
      await _sendJson(req, 401, {'detail': 'Not authenticated'});
      return;
    }

    if (path == '/v1/user/me') {
      final isA = owner == 'uuid-a';
      await _sendJson(req, 200, {
        'uuid': owner,
        'effective_role': 'walker',
        'custom_role_id': isA ? 10 : 20,
        'access_version': isA ? (aAllDivisions ? 'v-a-all' : 'v-a-div') : 'v-b',
        'access_scope': {'company_id': 1},
        'user_role': {
          'id': isA ? 10 : 20,
          'uuid': isA ? 'role-a' : 'role-b',
          'name': isA ? 'Обходчик Цех 1' : 'Обходчик Цех 2',
          'is_active': true,
        },
        'permissions': [
          Perm.tasksView,
          Perm.tasksExecute,
          Perm.inspectionView,
          Perm.inspectionCreate,
          Perm.equipmentView,
          Perm.pprView,
          Perm.repairView,
          Perm.sparePartsView,
          Perm.companyView,
          if (isA && aAllDivisions) Perm.scopeAllDivisions,
        ],
        'direction': {'id': 1, 'uuid': 'dir-1', 'name': 'Механики'},
        'divisions': [
          {
            'id': isA ? 1 : 2,
            'uuid': isA ? 'div-1' : 'div-2',
            'name': isA ? 'Цех 1' : 'Цех 2',
          },
        ],
        'company': {
          'id': 1,
          'uuid': 'co-1',
          'name': 'Завод Тест',
          'timezone': 'Europe/Moscow',
          'allow_inspection_without_qr': true,
        },
      });
      return;
    }

    if (path == '/v1/company/locations/brief') {
      await _sendJson(req, 200, [
        {'uuid': owner == 'uuid-a' ? 'loc-a' : 'loc-b', 'name': 'Цех'},
      ]);
      return;
    }

    if (path == '/v1/company/equipment/') {
      if (req.uri.queryParameters['archived'] == 'true') {
        await _sendJson(req, 200, []);
        return;
      }
      Map<String, dynamic> eq(int id, String uuid, String name, String loc) => {
            'id': id,
            'uuid': uuid,
            'name': name,
            'type_model': 'M-$id',
            'serial_number': 'SN-$id',
            'location_uuid': loc,
            'location': {'uuid': loc, 'name': loc},
            'state': 'working',
            'usage_parameters': [],
            'maintenance_roles': [],
          };
      final items = owner == 'uuid-a'
          ? [eq(1, 'eq-a1', 'Станок A1', 'loc-a')]
          : [eq(2, 'eq-b1', 'Насос B1', 'loc-b')];
      await _sendJson(req, 200, {
        'items': items,
        'deleted': [],
        'sync_until': '2026-12-01T12:00:00Z',
      });
      return;
    }

    if (path.startsWith('/v1/company/fault_inspections/')) {
      if (method == 'PATCH' || method == 'POST') {
        await req.drain<void>();
        submittedScans.add((owner: owner, path: path));
        final responseUuid =
            method == 'PATCH' ? req.uri.pathSegments.last : 'saved-ok';
        await _sendJson(req, 200, {'uuid': responseUuid});
        return;
      }
      if (req.uri.queryParameters['status'] == 'scheduled') {
        final isA = owner == 'uuid-a';
        final eqUuid = isA ? 'eq-a1' : 'eq-b1';
        final taskUuid = isA ? 'task-a1' : 'task-b1';
        final roleId = isA ? 10 : 20;
        await _sendJson(req, 200, [
          {
            'uuid': taskUuid,
            'result_status': 'scheduled',
            'target_type': 'check',
            'equipment_uuid': eqUuid,
            'created_at': '2026-12-01T08:00:00Z',
            'deadline_at': '2026-12-02T08:00:00Z',
            'periodic_task': {
              'id': roleId,
              'uuid': 'pt-$taskUuid',
              'title': 'Осмотр $taskUuid',
              'description': 'Описание',
              'periodicity_rule': 'daily',
              'periodicity_rule_display': 'Каждый день',
              'is_active': true,
              'is_maintenance': false,
              'template_schedule': {},
              'equipment': {'id': roleId, 'uuid': eqUuid, 'name': eqUuid},
              'custom_roles': [
                {'id': roleId, 'name': 'Role $roleId', 'is_active': true},
              ],
              'photos': [],
            },
            'photos': [],
            'roles': [],
            'access': {
              'allowed_actions': ['execute'],
              'inspector_uuid': null,
              'review_revision': 0,
            },
          },
        ]);
        return;
      }
      await _sendJson(req, 200, []);
      return;
    }

    if (path.contains('spare_parts') ||
        path.contains('repairs') ||
        path.contains('typical_problems')) {
      await _sendJson(req, 200, {
        'items': [],
        'deleted': [],
        'sync_until': '2026-12-01T12:00:00Z',
      });
      return;
    }

    if (path.contains('installations')) {
      await req.drain<void>();
      await _sendJson(req, 200, {'status': 'ok'});
      return;
    }

    await _sendJson(req, 200, []);
  }
}

void _registerAdapters() {
  Hive.registerAdapter(UserAdapter(), override: true);
  Hive.registerAdapter(InventoryAdapter(), override: true);
  Hive.registerAdapter(ScanAdapter(), override: true);
  Hive.registerAdapter(SessionAdapter(), override: true);
  Hive.registerAdapter(TaskAdapter(), override: true);
  Hive.registerAdapter(TypicalProblemAdapter(), override: true);
  Hive.registerAdapter(PeriodicityRuleAdapter(), override: true);
  Hive.registerAdapter(PeriodicTaskAdapter(), override: true);
  Hive.registerAdapter(PeriodicTaskPhotoAdapter(), override: true);
  Hive.registerAdapter(LocationAdapter(), override: true);
  Hive.registerAdapter(EquipmentAdapter(), override: true);
  Hive.registerAdapter(CustomRoleAdapter(), override: true);
  Hive.registerAdapter(UsageUnitAdapter(), override: true);
  Hive.registerAdapter(UsageParameterAdapter(), override: true);
  Hive.registerAdapter(MaintenanceRoleAdapter(), override: true);
  Hive.registerAdapter(UsageUpdateAdapter(), override: true);
  Hive.registerAdapter(CompanyAdapter(), override: true);
  Hive.registerAdapter(ResponsibleUserAdapter(), override: true);
  Hive.registerAdapter(EquipmentFaultAdapter(), override: true);
  Hive.registerAdapter(EquipmentStateAdapter(), override: true);
  Hive.registerAdapter(PeriodicTaskRequestAdapter(), override: true);
  Hive.registerAdapter(SparePartAdapter(), override: true);
  Hive.registerAdapter(RepairAdapter(), override: true);
  Hive.registerAdapter(RepairConsumptionAdapter(), override: true);
  Hive.registerAdapter(RepairPhotoAdapter(), override: true);
  Hive.registerAdapter(RepairNormItemAdapter(), override: true);
  Hive.registerAdapter(ConsumptionNormAdapter(), override: true);
  Hive.registerAdapter(PendingRepairAdapter(), override: true);
  Hive.registerAdapter(PendingRepairUpdateAdapter(), override: true);
}

Future<DataProvider> _openProvider() async {
  final stringBox = await Hive.openBox<String>('strings');
  final accountStore = AccountDataStore.besides(stringBox);
  final accountScope = AccountDataStore.storedScope(stringBox, API.baseUrl);
  final account = await accountStore.open(accountScope);
  final provider = DataProvider(
    api: API(),
    userBox: await Hive.openBox<User>('users'),
    inventoryBox: account.inventory,
    scanBox: await Hive.openBox<Scan>('scans'),
    scanUsageBox: await Hive.openBox<UsageUpdate>('usage_scans'),
    scanPendingBox: await Hive.openBox<Scan>('pending_scans'),
    scanUsagePendingBox: await Hive.openBox<UsageUpdate>('pending_usage_scans'),
    sessionBox: account.sessions,
    usageUnitBox: account.usageUnits,
    typicalProblemBox: account.typicalProblems,
    stringBox: stringBox,
    accountStateBox: account.state,
    periodicityRuleBox: account.periodicityRules,
    taskBox: account.tasks,
    companyBox: account.company,
    equipmentStateBox: account.equipmentStates,
    sparePartBox: account.spareParts,
    repairBox: account.repairs,
    pendingRepairBox: await Hive.openBox<PendingRepair>('pending_repairs'),
    pendingRepairUpdateBox:
        await Hive.openBox<PendingRepairUpdate>('pending_repair_updates'),
    consumptionNormBox: account.consumptionNorms,
    periodicTaskBox: await Hive.openBox<PeriodicTaskRequest>('periodic_tasks'),
    periodicTaskPendingBox:
        await Hive.openBox<PeriodicTaskRequest>('pending_periodic_tasks'),
    activeAccountScope: accountScope,
    accountStore: accountStore,
  );
  await provider.recoverPendingScans();
  await provider.recoverPendingPeriodicTasks();
  await provider.assignQueueOwners();
  GlobalState.dataProvider = provider;

  API.accessSession = () => provider.accessSession;
  API.onAuthResponse = provider.handleAuthResponse;
  API.tokenRefresher = TokenRefresher(
    currentAccess: () => GlobalState.authUser?.JWTToken,
    currentRefresh: () => GlobalState.authUser?.refreshToken,
    currentSession: () => provider.accessSession,
    exchange: provider.api.refreshTokens,
    save: (pair) => provider.saveRefreshedTokens(pair),
  );
  return provider;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  PackageInfo.setMockInitialValues(
    appName: 'Sampo',
    packageName: 'com.sampo.smart',
    version: '1.0.62',
    buildNumber: '62',
    buildSignature: '',
  );

  late Directory dir;
  late _TestServer server;

  setUpAll(_registerAdapters);

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('multi_acc_review_');
    Hive.init(dir.path);
    server = _TestServer();
    await server.start();
    dotenv.testLoad(fileInput: 'API_ENDPOINT=http://127.0.0.1:${server.port}');
    API.baseUrl = 'http://127.0.0.1:${server.port}';
    API.simulateOffline = false;
    API.retryConnectionNow();
  });

  tearDown(() async {
    API.onAuthResponse = null;
    API.tokenRefresher = null;
    await server.stop();
    await Hive.close();
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  });

  test('1, 2, 3, 10: сквозной офлайн-онлайн цикл, мгновенный синк после возврата сети, регистр/пробелы, сброс флагов и files=null', () async {
    var dp = await _openProvider();

    // Онлайн прогрев A и B.
    await dp.login('walker_a', 'pass_a');
    await dp.mainSync();
    await signOut(revokeSession: true);

    await dp.login('walker_b', 'pass_b');
    await dp.mainSync();
    await signOut(revokeSession: true);
    await Future<void>.delayed(const Duration(milliseconds: 150));

    // Уходим в офлайн и фиксируем отрицательный 10-секундный кэш hasConnectionToServer.
    final port = server.port;
    await server.stop();
    API.retryConnectionNow();
    expect(await GlobalState.hasConnectionToServer, isFalse);

    // 3. Флаги сбоя сбрасываются при переключении учётки, а tasksRevision растёт.
    dp.equipmentSyncFailed = true;
    dp.tasksSyncFailed = true;
    final tasksRevBefore = dp.tasksRevision.value;

    // 2. Офлайн-вход под A с заглавной буквой и пробелами по краям.
    API.retryConnectionNow();
    final offA = await dp.login('  Walker_A ', 'pass_a');
    expect(offA, isNotNull);
    expect(offA!.username, 'walker_a');
    expect(offA.uuid, 'uuid-a');
    expect(dp.equipmentSyncFailed, isFalse);
    expect(dp.tasksSyncFailed, isFalse);
    expect(dp.tasksRevision.value, greaterThan(tasksRevBefore));

    // 10. Осмотр с files == null переживает перезапуск Hive без краша ScanAdapter.
    await dp.addScan(Scan(
      files: null,
      equipmentUuid: 'eq-a1',
      taskUuid: 'task-a1',
      resultStatus: 'closed',
      comment: 'Без фото',
      createdAt: '2026-12-01T13:00:00Z',
    ));
    expect(dp.myQueuedScansCount, 1);
    await signOut(revokeSession: true);

    // Офлайн-вход под B и создание своего осмотра.
    API.retryConnectionNow();
    final offB = await dp.login('walker_b', 'pass_b');
    expect(offB, isNotNull);
    expect(dp.myQueuedScansCount, 0);
    await dp.addScan(Scan(
      files: const [],
      equipmentUuid: 'eq-b1',
      taskUuid: 'task-b1',
      resultStatus: 'closed',
      comment: 'Осмотр B',
      createdAt: '2026-12-01T13:05:00Z',
    ));

    // Холодный перезапуск под B с записью Scan(files: null) в scanBox.
    await Hive.close();
    dp = await _openProvider();
    expect(GlobalState.authUser?.uuid, 'uuid-b');
    expect(dp.scanBox.length, 2);

    // 1. Возврат сервера онлайн: сразу после отрицательного кэша hasConnectionToServer
    // syncDataAndScans() должен честно пробить сеть (а не вернуть SyncReport.offline).
    expect(await GlobalState.hasConnectionToServer, isFalse);
    await server.start(bindPort: port);

    final reportImmediate = await dp.syncDataAndScans();
    expect(reportImmediate.noConnection, isFalse);
    expect(dp.authExpired.value, isTrue);
    expect(dp.scanBox.length, 2);
    expect(dp.scanBox.values.every((s) => !s.isRejected), isTrue);

    // Повторный онлайн-вход B и A — каждый отправляет строго свои осмотры.
    await signOut();
    await dp.login('walker_b', 'pass_b');
    final reportB = await dp.syncDataAndScans();
    expect(reportB.scansLeft, isFalse);
    expect(server.submittedScans, [(owner: 'uuid-b', path: '/v1/company/fault_inspections/task-b1')]);

    await signOut(revokeSession: true);
    await dp.login('walker_a', 'pass_a');
    final reportA = await dp.syncDataAndScans();
    expect(reportA.scansLeft, isFalse);
    expect(dp.scanBox, isEmpty);
    expect(server.submittedScans.length, 2);
    expect(server.submittedScans.last, (owner: 'uuid-a', path: '/v1/company/fault_inspections/task-a1'));
  });

  test('2: офлайн-вход с другим регистром соблюдает блокировку тарифа и не угадывает при неоднозначности', () async {
    final dp = await _openProvider();
    await dp.login('walker_a', 'pass_a');
    await signOut(revokeSession: true);
    await dp.subscriptionBlocks.block('walker_a', 'subscription_expired');

    await server.stop();
    API.retryConnectionNow();
    await expectLater(
      () => dp.login('Walker_A', 'pass_a'),
      throwsA(isA<SubscriptionBlockedException>()),
    );

    // Если в локальном userBox два пользователя отличаются только регистром —
    // регистронезависимый матчинг не выбирает случайного.
    await dp.subscriptionBlocks.clearCompany('walker_a', '1');
    await dp.stringBox.delete('subscription_blocked:walker_a');
    final second = User(username: 'WALKER_A', role: 'walker')
      ..password = 'pass_other'
      ..uuid = 'uuid-other';
    await dp.addUser(second);
    await dp.rememberUserServer('WALKER_A');

    API.retryConnectionNow();
    await expectLater(
      () => dp.login('Walker_A', 'pass_a'),
      throwsA(isA<NoConnectionException>()),
    );
  });

  test('4, 5, 8: изоляция retryRejectedScan, восстановление periodicTaskPendingBox и дедупликация myQueuedScansCount', () async {
    final dp = await _openProvider();
    await dp.login('walker_a', 'pass_a');
    final scanA = Scan(
      files: const [],
      equipmentUuid: 'eq-a1',
      taskUuid: 'task-a1',
      resultStatus: 'closed',
      lastError: 'Недостаточно ЗИП',
      ownerUuid: 'uuid-a',
      ownerServer: API.baseUrl,
    );
    await dp.scanBox.put(scanA.key(), scanA);
    // Имитируем дубликат в scanPendingBox в момент прерванного _moveScan.
    final copyInPending = Scan(
      files: const [],
      equipmentUuid: 'eq-a1',
      taskUuid: 'task-a1',
      resultStatus: 'closed',
      ownerUuid: 'uuid-a',
      ownerServer: API.baseUrl,
    );
    await dp.scanPendingBox.put(scanA.key(), copyInPending);

    // 8. Счётчики не удваивают дубликат и не считают отклонённый осмотр активным.
    expect(dp.myQueuedScansCount, 1);
    expect(dp.myPendingScansOnlyCount, 0);

    // 4. Под учёткой B retryRejectedScan и retryRejectedScanWithConsumption не трогают осмотр A.
    await signOut();
    await dp.login('walker_b', 'pass_b');
    await dp.retryRejectedScan(scanA.key());
    expect(dp.scanBox.get(scanA.key())?.isRejected, isTrue);
    await dp.retryRejectedScanWithConsumption(
      scanA.key(),
      actualConsumptions: null,
      consumptionNames: null,
    );
    expect(dp.scanBox.get(scanA.key())?.isRejected, isTrue);

    // 5. recoverPendingPeriodicTasks не затирает отклонённую заявку и сохраняет serverUuid.
    final rejectedReq = PeriodicTaskRequest(
      equipmentUuid: 'eq-b1',
      title: 'Проблема 1',
      description: 'Текст',
      periodicityRule: 'once',
      nextDueAt: '2026-12-01T14:00:00Z',
      params: const {},
      photos: const [],
      ownerUuid: 'uuid-b',
      ownerServer: API.baseUrl,
      rejectedReason: 'Нет прав',
    );
    final stalePendingCopy = PeriodicTaskRequest(
      equipmentUuid: 'eq-b1',
      title: 'Проблема 1',
      description: 'Текст',
      periodicityRule: 'once',
      nextDueAt: '2026-12-01T14:00:00Z',
      params: const {},
      photos: const [],
      ownerUuid: 'uuid-b',
      ownerServer: API.baseUrl,
    );
    await dp.periodicTaskBox.put(rejectedReq.key(), rejectedReq);
    await dp.periodicTaskPendingBox.put(rejectedReq.key(), stalePendingCopy);

    final stuckInFlight = PeriodicTaskRequest(
      equipmentUuid: 'eq-b1',
      title: 'Проблема 2',
      description: 'Текст 2',
      periodicityRule: 'once',
      nextDueAt: '2026-12-01T14:05:00Z',
      params: const {},
      photos: const [],
      ownerUuid: 'uuid-b',
      ownerServer: API.baseUrl,
      serverUuid: 'created-uuid-2',
    );
    await dp.periodicTaskPendingBox.put(stuckInFlight.key(), stuckInFlight);

    await dp.recoverPendingPeriodicTasks();

    expect(dp.periodicTaskPendingBox, isEmpty);
    expect(dp.periodicTaskBox.get(rejectedReq.key())?.isRejected, isTrue);
    expect(dp.periodicTaskBox.get(rejectedReq.key())?.rejectedReason, 'Нет прав');
    expect(
      dp.periodicTaskBox.get(stuckInFlight.key())?.serverUuid,
      'created-uuid-2',
    );
  });

  test('7: в mainSync сужение роли с allDivisions=true на false подгружает myLocationUuids в том же проходе', () async {
    server.aAllDivisions = true;
    final dp = await _openProvider();
    await dp.login('walker_a', 'pass_a');
    await dp.mainSync();
    expect(dp.accessProfile.value?.allDivisions, isTrue);
    expect(dp.myLocationUuids, isNull);

    // Администратор убрал право «Все подразделения» — на следующем mainSync
    // syncMyLocations должен увидеть уже свежий профиль и загрузить помещения сразу.
    server.aAllDivisions = false;
    await dp.mainSync();
    expect(dp.accessProfile.value?.allDivisions, isFalse);
    expect(dp.myLocationUuids, {'loc-a'});
  });

  test('мелкие пункты: две компании и регистр в офлайне, recoverPendingUsageScans и дедупликация счётчиков', () async {
    final dp = await _openProvider();

    // 1. Две компании на одном телефоне: компания 1 заблокирована, компания 2 нет.
    await dp.login('walker_a', 'pass_a');
    await signOut(revokeSession: true);
    await dp.subscriptionBlocks.block('walker_a', 'subscription_expired');

    final company2User = User(username: 'walker_2', role: 'walker')
      ..password = 'pass_2'
      ..uuid = 'uuid-2'
      ..companyId = '2';
    await dp.addUser(company2User);
    await dp.rememberUserServer('walker_2');
    await dp.subscriptionBlocks.rememberCompany('walker_2', '2');
    await dp.subscriptionBlocks.clearCompany('walker_2', '2');

    await server.stop();
    API.retryConnectionNow();
    final offCompany2 = await dp.login('Walker_2', 'pass_2');
    expect(offCompany2, isNotNull);
    expect(offCompany2!.username, 'walker_2');

    // 2 и 3. Дубликат отклонённой наработки + дубликат заявки в pending.
    final rejectedUsage = UsageUpdate(
      equipmentUuid: 'eq-2',
      usageParameterUuid: 'param-1',
      usageParameterValue: 10,
      createdAt: '2026-12-01T14:00:00Z',
      lastError: 'Меньше прежнего',
      ownerUuid: 'uuid-2',
      ownerServer: API.baseUrl,
    );
    final stalePendingUsage = UsageUpdate(
      equipmentUuid: 'eq-2',
      usageParameterUuid: 'param-1',
      usageParameterValue: 10,
      createdAt: '2026-12-01T14:00:00Z',
      ownerUuid: 'uuid-2',
      ownerServer: API.baseUrl,
    );
    await dp.scanUsageBox.put(rejectedUsage.key(), rejectedUsage);
    await dp.scanUsagePendingBox.put(rejectedUsage.key(), stalePendingUsage);

    final stuckUsage = UsageUpdate(
      equipmentUuid: 'eq-2',
      usageParameterUuid: 'param-2',
      usageParameterValue: 20,
      createdAt: '2026-12-01T14:01:00Z',
      ownerUuid: 'uuid-2',
      ownerServer: API.baseUrl,
    );
    await dp.scanUsagePendingBox.put(stuckUsage.key(), stuckUsage);

    final problemDup = PeriodicTaskRequest(
      equipmentUuid: 'eq-2',
      title: 'Течь',
      description: 'Описание',
      periodicityRule: 'once',
      nextDueAt: '2026-12-01T14:00:00Z',
      params: const {},
      photos: const [],
      ownerUuid: 'uuid-2',
      ownerServer: API.baseUrl,
    );
    await dp.periodicTaskBox.put(problemDup.key(), problemDup);
    await dp.periodicTaskPendingBox.put(problemDup.key(), problemDup);

    // Счётчики не удваивают дубликаты и не считают отклонённую наработку активной.
    expect(dp.myQueuedUsageCount, 2);
    expect(dp.myPendingUsageOnlyCount, 1);
    expect(dp.myQueuedProblemReportsCount, 1);

    // recoverPendingUsageScans возвращает зависшую и не затирает отклонённую.
    await dp.recoverPendingUsageScans();
    expect(dp.scanUsagePendingBox, isEmpty);
    expect(dp.scanUsageBox.get(rejectedUsage.key())?.isRejected, isTrue);
    expect(dp.scanUsageBox.containsKey(stuckUsage.key()), isTrue);
  });
}

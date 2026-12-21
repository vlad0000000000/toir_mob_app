import 'dart:convert';
import 'dart:io';

import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/src/data/data_provider.dart';
import 'package:qr_scan_industry/src/http/api.dart';
import 'package:qr_scan_industry/src/model/access_profile.dart';
import 'package:qr_scan_industry/src/model/pending_repair.dart';
import 'package:qr_scan_industry/src/model/pending_repair_update.dart';
import 'package:qr_scan_industry/src/model/repair.dart';
import 'package:qr_scan_industry/src/model/scan.dart';
import 'package:qr_scan_industry/src/model/typical_problem.dart';
import 'package:qr_scan_industry/src/model/user.dart';

import 'support/test_data_provider.dart';

Map<String, dynamic> _repairJson(int idx, {String status = 'open'}) => {
      'id': idx,
      'uuid': 'rep-${idx.toString().padLeft(3, '0')}',
      'status': status,
      'equipment_uuid': 'eq-1',
      'equipment_name': 'Станок $idx',
      'created_at': '2026-12-21T08:00:00Z',
      'started_at': '2026-12-21T08:00:00Z',
    };

void main() {
  late HttpServer server;
  late Future<void> Function(HttpRequest req) handler;
  late Directory tempDir;
  late DataProvider dataProvider;

  setUpAll(() async {
    dotenv.testLoad(fileInput: 'API_ENDPOINT=http://127.0.0.1:1\n');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) => handler(req));
  });

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('m3_repairs_test_');
    Hive.init(tempDir.path);
    Hive.registerAdapter(UserAdapter(), override: true);
    Hive.registerAdapter(RepairAdapter(), override: true);
    Hive.registerAdapter(PendingRepairAdapter(), override: true);
    Hive.registerAdapter(PendingRepairUpdateAdapter(), override: true);
    Hive.registerAdapter(TypicalProblemAdapter(), override: true);
    Hive.registerAdapter(ScanAdapter(), override: true);

    dataProvider = await testDataProvider();
    GlobalState.dataProvider = dataProvider;
    GlobalState.authUser = User(username: 'walker', role: 'user')
      ..uuid = 'u-1'
      ..JWTToken = 'test-token';
    dataProvider.accessProfile.value = const AccessProfile(
      accessVersion: 'v1',
      permissions: {Perm.repairView, Perm.repairExecute},
      role: AccessRef(uuid: 'role-1', name: 'Обходчик'),
      roleActive: true,
      companyId: '1',
    );
    API.baseUrl = 'http://127.0.0.1:${server.port}';
    API.retryConnectionNow();
    API.simulateOffline = false;
    handler = (req) async {
      req.response.statusCode = 404;
      await req.response.close();
    };
  });

  tearDown(() async {
    API.simulateOffline = false;
    await Hive.close();
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  tearDownAll(() async {
    await server.close(force: true);
  });

  group('M3: курсорная пагинация ремонтов и POST /v1/repairs/reconcile', () {
    test('полный проход сохраняет порядок status=scheduled&status=open&status=under_review на каждой странице, а reconcile чистит 2 пакета (100+1) без потери черновиков', () async {
      final getQueries = <String>[];
      final reconcileBatches = <List<String>>[];

      // Кладём локальный черновик и правку — reconcile их трогать не должен.
      final now = DateTime.utc(2026, 12, 21, 9, 0, 0);
      final draft = PendingRepair(
        localId: 'draft-local-1',
        equipmentUuid: 'eq-1',
        equipmentName: 'Станок 1',
        comment: 'Локальный черновик',
        startedAt: now,
        createdAt: now,
        ownerUuid: 'u-1',
        ownerServer: API.baseUrl,
      );
      await dataProvider.pendingRepairBox.put(draft.localId, draft);
      final edit = PendingRepairUpdate(
        repairUuid: 'rep-001',
        repairId: 1,
        equipmentName: 'Станок 1',
        baseStatus: RepairStatuses.open,
        createdAt: now,
        requestBody: '{"comment":"правка"}',
        mutationKey: 'upd-1',
        ownerUuid: 'u-1',
        ownerServer: API.baseUrl,
      );
      await dataProvider.pendingRepairUpdateBox.put('rep-001', edit);

      handler = (req) async {
        final rawBody = await utf8.decoder.bind(req).join();
        if (req.method == 'GET' && req.uri.path.endsWith('/v1/repairs/')) {
          getQueries.add(req.uri.query);
          final cursor = req.uri.queryParameters['cursor'];
          final hasStatus = req.uri.queryParametersAll['status'] != null;
          if (hasStatus) {
            if (cursor == null) {
              req.response
                ..statusCode = 200
                ..headers.contentType = ContentType.json
                ..write(jsonEncode({
                  'items': [for (var i = 1; i <= 100; i++) _repairJson(i)],
                  'deleted': [],
                  'sync_until': '2026-12-21T10:00:00Z',
                  'next_cursor': 'rep-p2',
                }));
              await req.response.close();
              return;
            }
            req.response
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..write(jsonEncode({
                'items': [_repairJson(101)],
                'deleted': [],
                'sync_until': '2026-12-21T10:00:00Z',
                'next_cursor': null,
              }));
            await req.response.close();
            return;
          }
          // Инкрементальный проход без статусов: пустая дельта.
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'items': [],
              'deleted': [],
              'sync_until': '2026-12-21T10:05:00Z',
              'next_cursor': null,
            }));
          await req.response.close();
          return;
        }
        if (req.method == 'POST' &&
            req.uri.path.endsWith('/v1/repairs/reconcile')) {
          final body = jsonDecode(rawBody) as Map<String, dynamic>;
          final batch = (body['known_uuids'] as List).cast<String>();
          reconcileBatches.add(batch);
          final removed = <String>[
            if (batch.contains('rep-001')) 'rep-001',
            if (batch.contains('rep-101')) 'rep-101',
          ];
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'removed_uuids': removed}));
          await req.response.close();
          return;
        }
        req.response.statusCode = 404;
        await req.response.close();
      };

      // 1. Полный проход: 101 ремонт, без лишнего reconcile сразу после него.
      await dataProvider.syncMyRepairs();
      expect(dataProvider.repairs.length, 101);
      expect(reconcileBatches, isEmpty);
      expect(
        getQueries[0],
        contains('status=scheduled&status=open&status=under_review'),
      );
      expect(
        getQueries[1],
        contains('status=scheduled&status=open&status=under_review'),
      );
      expect(getQueries[1], contains('cursor=rep-p2'));

      // 2. Инкрементальный проход -> запускается reconcile (2 пакета: 100 и 1).
      await dataProvider.syncMyRepairs();
      expect(reconcileBatches.length, 2);
      expect(reconcileBatches[0].length, 100);
      expect(reconcileBatches[1].length, 1);
      // Черновик из pendingRepairBox не передавался в known_uuids!
      expect(
        reconcileBatches.expand((b) => b).contains('draft-local-1'),
        isFalse,
      );
      // Выбывшие ремонты исчезли из repairBox, локальные черновики/правки целы.
      expect(dataProvider.repairBox.containsKey('rep-001'), isFalse);
      expect(dataProvider.repairBox.containsKey('rep-101'), isFalse);
      expect(dataProvider.repairs.length, 99);
      expect(dataProvider.pendingRepairBox.containsKey('draft-local-1'), isTrue);
      expect(dataProvider.pendingRepairUpdateBox.containsKey('rep-001'), isTrue);
    });

    test('сбой 2-го пакета reconcile не удаляет результаты 1-го пакета (all-or-nothing)', () async {
      var reconcileCall = 0;
      handler = (req) async {
        final rawBody = await utf8.decoder.bind(req).join();
        if (req.method == 'GET' && req.uri.path.endsWith('/v1/repairs/')) {
          final hasStatus = req.uri.queryParametersAll['status'] != null;
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'items': hasStatus
                  ? [for (var i = 1; i <= 101; i++) _repairJson(i)]
                  : [],
              'deleted': [],
              'sync_until': '2026-12-21T10:00:00Z',
              'next_cursor': null,
            }));
          await req.response.close();
          return;
        }
        if (req.method == 'POST' &&
            req.uri.path.endsWith('/v1/repairs/reconcile')) {
          reconcileCall++;
          if (reconcileCall == 1) {
            final batch =
                ((jsonDecode(rawBody) as Map)['known_uuids'] as List)
                    .cast<String>();
            req.response
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..write(jsonEncode({'removed_uuids': [batch.first]}));
            await req.response.close();
            return;
          }
          req.response.statusCode = 503;
          await req.response.close();
          return;
        }
        req.response.statusCode = 404;
        await req.response.close();
      };

      await dataProvider.syncMyRepairs();
      expect(dataProvider.repairs.length, 101);

      await dataProvider.syncMyRepairs();
      // 2-й пакет упал -> удаление из 1-го пакета не применено!
      expect(reconcileCall, 2);
      expect(dataProvider.repairs.length, 101);
    });

    test('посторонний UUID в ответе reconcile отбрасывает весь ответ', () async {
      handler = (req) async {
        await req.drain<void>();
        if (req.method == 'GET' && req.uri.path.endsWith('/v1/repairs/')) {
          final hasStatus = req.uri.queryParametersAll['status'] != null;
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'items': hasStatus ? [_repairJson(1)] : [],
              'deleted': [],
              'sync_until': '2026-12-21T10:00:00Z',
              'next_cursor': null,
            }));
          await req.response.close();
          return;
        }
        if (req.method == 'POST' &&
            req.uri.path.endsWith('/v1/repairs/reconcile')) {
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'removed_uuids': ['rep-001', 'unknown-foreign-uuid'],
            }));
          await req.response.close();
          return;
        }
        req.response.statusCode = 404;
        await req.response.close();
      };

      await dataProvider.syncMyRepairs();
      await dataProvider.syncMyRepairs();
      expect(dataProvider.repairBox.containsKey('rep-001'), isTrue);
    });

    test('404 и 405 на POST /v1/repairs/reconcile запускают полную загрузку через GET', () async {
      for (final status in [404, 405]) {
        var fullGets = 0;
        handler = (req) async {
          await req.drain<void>();
          if (req.method == 'GET' && req.uri.path.endsWith('/v1/repairs/')) {
            final hasStatus = req.uri.queryParametersAll['status'] != null;
            if (hasStatus) fullGets++;
            req.response
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..write(jsonEncode({
                // После 1-го полного прохода rep-002 исчез с сервера.
                'items': hasStatus
                    ? (fullGets == 1
                        ? [_repairJson(1), _repairJson(2)]
                        : [_repairJson(1)])
                    : [],
                'deleted': [],
                'sync_until': '2026-12-21T10:00:00Z',
                'next_cursor': null,
              }));
            await req.response.close();
            return;
          }
          if (req.method == 'POST' &&
              req.uri.path.endsWith('/v1/repairs/reconcile')) {
            req.response.statusCode = status;
            await req.response.close();
            return;
          }
          req.response.statusCode = 404;
          await req.response.close();
        };

        await dataProvider.syncMyRepairs(forceFull: true);
        expect(dataProvider.repairs.length, 2);

        // Инкрементальный -> reconcile вернул 404/405 -> выполнен полный GET!
        await dataProvider.syncMyRepairs();
        expect(fullGets, 2);
        expect(dataProvider.repairs.length, 1);
        expect(dataProvider.repairBox.containsKey('rep-002'), isFalse);
      }
    });

    test('замена старого UUID неисправности в 1С: каталог обновляется, офлайн-осмотр шлёт исходный faultUuid без подбора по названию', () async {
      await dataProvider.typicalProblemBox.put(
        'fault-old',
        TypicalProblem(
          id: 1,
          uuid: 'fault-old',
          equipmentUUID: 'eq-1',
          title: 'Вибрация подшипника',
          defaultPriority: 'medium',
        ),
      );
      await dataProvider.accountStateBox.put(
        'typical_problems_cursor',
        '2026-12-21T09:00:00Z',
      );
      await dataProvider.markTypicalProblemsFullResyncDone();

      final queuedScan = Scan(
        equipmentUuid: 'eq-1',
        faultUuid: 'fault-old',
        resultStatus: 'closed',
        comment: 'Шумит узел',
        eventId: 'evt-fault-old',
        ownerUuid: 'u-1',
        ownerServer: API.baseUrl,
      );
      await dataProvider.scanBox.put(queuedScan.key(), queuedScan);

      String? sentBody;
      handler = (req) async {
        final body = await utf8.decoder.bind(req).join();
        if (req.uri.path.endsWith('/v1/company/eq_fault/')) {
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'items': [
                {
                  'id': 2,
                  'uuid': 'fault-new',
                  'equipment': {'uuid': 'eq-1'},
                  'title': 'Вибрация подшипника',
                  'default_priority': 'medium',
                },
              ],
              'deleted': [
                {'uuid': 'fault-old', 'deleted_at': '2026-12-21T09:30:00Z'},
              ],
              'sync_until': '2026-12-21T10:00:00Z',
              'next_cursor': null,
            }));
          await req.response.close();
          return;
        }
        if (req.uri.path.endsWith('/v1/company/fault_inspections/')) {
          sentBody = body;
          req.response
            ..statusCode = 404
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'detail': 'Fault not found'}));
          await req.response.close();
          return;
        }
        req.response.statusCode = 404;
        await req.response.close();
      };

      await dataProvider.syncTypicalProblems();
      expect(dataProvider.typicalProblemBox.containsKey('fault-old'), isFalse);
      expect(dataProvider.typicalProblemBox.containsKey('fault-new'), isTrue);

      await dataProvider.syncScans();
      // Офлайн-осмотр отправил именно исходный `fault-old` (не подменил на `fault-new` по названию),
      // а при 404 остался в scanBox для сверки с сохранённым комментарием.
      expect(sentBody, contains('fault-old'));
      expect(sentBody, isNot(contains('fault-new')));
      final kept = dataProvider.scanBox.get(queuedScan.key());
      expect(kept, isNotNull);
      expect(kept!.isRejected, isTrue);
      expect(kept.faultUuid, 'fault-old');
      expect(kept.comment, 'Шумит узел');
    });
  });
}

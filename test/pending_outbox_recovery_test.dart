import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/src/data/cache_box_opener.dart';
import 'package:qr_scan_industry/src/data/data_provider.dart';
import 'package:qr_scan_industry/src/data/repair_photo_files.dart';
import 'package:qr_scan_industry/src/data/repair_photo_quarantine.dart';
import 'package:qr_scan_industry/src/data/serial_lock.dart';
import 'package:qr_scan_industry/src/http/api.dart';
import 'package:qr_scan_industry/src/model/pending_repair.dart';
import 'package:qr_scan_industry/src/model/periodic_task_request.dart';
import 'package:qr_scan_industry/src/model/scan.dart';
import 'package:qr_scan_industry/src/model/usage_update.dart';
import 'package:qr_scan_industry/src/model/user.dart';
import 'package:qr_scan_industry/strings.dart';

import 'support/test_data_provider.dart';

Scan _scan({
  required String taskUuid,
  String ownerUuid = 'user-1',
  String? ownerServer,
}) =>
    Scan(
      taskUuid: taskUuid,
      resultStatus: 'closed',
      taskTitle: 'Осмотр',
      equipmentName: 'Компрессор',
      files: const [],
      comment: 'Ок',
      priority: '',
      equipmentUuid: 'eq-1',
      faultUuid: '',
      closedAt: '2026-12-01T10:00:00Z',
      createdAt: '2026-12-01T10:00:00Z',
      periodicTaskUuid: 'pt-1',
      eventId: 'evt-$taskUuid',
      ownerUuid: ownerUuid,
      ownerServer: ownerServer ?? API.baseUrl,
    );

/// `stringBox`, который перед записью ключа выполняет [beforePut] — чтобы
/// вклиниться ровно в ожидание записи таймстампа в очереди осмотров.
class _HookedStrings implements Box<String> {
  _HookedStrings(this._inner);

  final Box<String> _inner;
  Future<void> Function(dynamic key)? beforePut;

  @override
  Future<void> put(dynamic key, String value) async {
    final hook = beforePut;
    if (hook != null) await hook(key);
    return _inner.put(key, value);
  }

  @override
  Future<void> delete(dynamic key) => _inner.delete(key);

  @override
  Future<void> deleteAll(Iterable<dynamic> keys) => _inner.deleteAll(keys);

  @override
  Future<void> putAll(Map<dynamic, String> entries) => _inner.putAll(entries);

  @override
  bool containsKey(dynamic key) => _inner.containsKey(key);

  @override
  String? get(dynamic key, {String? defaultValue}) =>
      _inner.get(key, defaultValue: defaultValue);

  @override
  Iterable<String> get values => _inner.values;

  @override
  Iterable<dynamic> get keys => _inner.keys;

  @override
  String? get path => _inner.path;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

PeriodicTaskRequest _problemReport({
  required String id,
  String ownerUuid = 'user-1',
  String? ownerServer,
}) =>
    PeriodicTaskRequest(
      equipmentUuid: 'eq-1',
      title: 'Проблема $id',
      description: 'Течь масла',
      periodicityRule: 'once',
      nextDueAt: '2026-12-01T10:00:00Z',
      params: const {},
      photos: const [],
      ownerUuid: ownerUuid,
      ownerServer: ownerServer ?? API.baseUrl,
    );

void main() {
  late Directory dir;
  late HttpServer server;
  late DataProvider provider;
  late String previousBaseUrl;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('pending_outbox_recovery');
    Hive.init(dir.path);
    Hive.registerAdapter(ScanAdapter(), override: true);
    Hive.registerAdapter(UsageUpdateAdapter(), override: true);
    Hive.registerAdapter(PeriodicTaskRequestAdapter(), override: true);
    Hive.registerAdapter(UserAdapter(), override: true);

    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    dotenv.testLoad(fileInput: 'API_ENDPOINT=http://127.0.0.1:${server.port}');
    previousBaseUrl = API.baseUrl;
    API.baseUrl = 'http://127.0.0.1:${server.port}';
    API.retryConnectionNow();

    provider = await testDataProvider();
    GlobalState.dataProvider = provider;
    final user = User(username: 'walker1', role: 'walker')
      ..uuid = 'user-1'
      ..JWTToken = 'jwt-token-1';
    GlobalState.authUser = user;
    await provider.userBox.put('auth_user', user);
    provider.startAccessSession();
  });

  tearDown(() async {
    await server.close(force: true);
    API.baseUrl = previousBaseUrl;
    API.retryConnectionNow();
    GlobalState.authUser = null;
    await Hive.close();
    await dir.delete(recursive: true);
  });

  test(
    'осмотр в scanPendingBox без таймстампа (или с битым) возвращается и уходит',
    () async {
      final paths = <String>[];
      server.listen((req) async {
        await req.drain<void>();
        paths.add(req.uri.path);
        req.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({
            'uuid': req.method == 'PATCH' ? req.uri.pathSegments.last : 'srv-ok',
            'status': 'closed',
          }));
        await req.response.close();
      });

      final noStamp = _scan(taskUuid: 'task-no-stamp');
      final badStamp = _scan(taskUuid: 'task-bad-stamp');
      await provider.scanPendingBox.put(noStamp.key(), noStamp);
      await provider.scanPendingBox.put(badStamp.key(), badStamp);
      await provider.stringBox.put(
        'scan_pending_${badStamp.key()}',
        'not-a-number',
      );

      await provider.syncScans();

      expect(
          paths,
          containsAll([
            '/v1/company/fault_inspections/task-no-stamp',
            '/v1/company/fault_inspections/task-bad-stamp',
          ]));
      expect(provider.scanPendingBox.isEmpty, isTrue);
      expect(provider.scanBox.isEmpty, isTrue);
      expect(
        provider.stringBox.containsKey('scan_pending_${badStamp.key()}'),
        isFalse,
      );
    },
  );

  test(
    'syncScansFresh(requeuePendingNow: true) сразу повторяет мой осмотр в scanPendingBox и не трогает чужой',
    () async {
      final paths = <String>[];
      server.listen((req) async {
        await req.drain<void>();
        paths.add(req.uri.path);
        req.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({
            'uuid': req.method == 'PATCH' ? req.uri.pathSegments.last : 'srv-ok',
            'status': 'closed',
          }));
        await req.response.close();
      });

      final now = DateTime.now().millisecondsSinceEpoch;
      final mine = _scan(taskUuid: 'task-mine-pending', ownerUuid: 'user-1');
      final foreign =
          _scan(taskUuid: 'task-other-pending', ownerUuid: 'user-2');
      await provider.scanPendingBox.put(mine.key(), mine);
      await provider.scanPendingBox.put(foreign.key(), foreign);
      await provider.stringBox.put('scan_pending_${mine.key()}', '$now');
      await provider.stringBox.put('scan_pending_${foreign.key()}', '$now');

      // Обычный фоновый проход уважает 120-секундный таймер.
      await provider.syncScans();
      expect(paths, isEmpty);
      expect(provider.myInFlightScansCount, 1);

      // Ручная синхронизация немедленно повторяет мой осмотр, не трогая чужой.
      await provider.syncScansFresh(requeuePendingNow: true);
      expect(paths, ['/v1/company/fault_inspections/task-mine-pending']);
      expect(provider.scanPendingBox.containsKey(mine.key()), isFalse);
      expect(provider.scanPendingBox.containsKey(foreign.key()), isTrue);
      expect(provider.myInFlightScansCount, 0);
    },
  );

  test(
    'заявка в periodicTaskPendingBox без таймстампа возвращается, а requeuePendingNow обходит 120 с',
    () async {
      var posts = 0;
      server.listen((req) async {
        await req.drain<void>();
        if (req.method == 'POST') {
          posts++;
          req.response
            ..statusCode = 201
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'uuid': 'srv-pt-$posts'}));
          await req.response.close();
          return;
        }
        req.response.statusCode = 404;
        await req.response.close();
      });

      final noStamp = _problemReport(id: 'no-stamp');
      final freshStamp = _problemReport(id: 'fresh-stamp');
      final now = DateTime.now().millisecondsSinceEpoch;
      await provider.periodicTaskPendingBox.put(noStamp.key(), noStamp);
      await provider.periodicTaskPendingBox.put(freshStamp.key(), freshStamp);
      await provider.stringBox.put(
        'periodic_task_pending_${freshStamp.key()}',
        '$now',
      );

      // Фоновый проход возвращает и отправляет только запись без таймстампа.
      await provider.syncPeriodicTasks();
      expect(posts, 1);
      expect(
        provider.periodicTaskPendingBox.containsKey(noStamp.key()),
        isFalse,
      );
      expect(
        provider.periodicTaskPendingBox.containsKey(freshStamp.key()),
        isTrue,
      );

      // Ручной повтор сразу досылает заявку со свежим таймстампом.
      await provider.syncPeriodicTasksFresh(requeuePendingNow: true);
      expect(posts, 2);
      expect(provider.periodicTaskPendingBox.isEmpty, isTrue);
      expect(provider.periodicTaskBox.isEmpty, isTrue);
    },
  );

  test(
    'deleteMyScans чистит scan_pending_* и maintenance_task_*, а myQueuedUsageCount включает pending-бокс',
    () async {
      final mine = _scan(taskUuid: 'task-reset-1', ownerUuid: 'user-1');
      final foreign = _scan(taskUuid: 'task-reset-2', ownerUuid: 'user-2');
      await provider.scanPendingBox.put(mine.key(), mine);
      await provider.scanPendingBox.put(foreign.key(), foreign);
      await provider.stringBox.put('scan_pending_${mine.key()}', '12345');
      await provider.stringBox.put('scan_pending_${foreign.key()}', '12345');
      await provider.stringBox.put('maintenance_task_task-reset-1', '1');
      await provider.stringBox.put('maintenance_task_task-reset-2', '1');

      await provider.deleteMyScans();

      expect(provider.scanPendingBox.containsKey(mine.key()), isFalse);
      expect(provider.scanPendingBox.containsKey(foreign.key()), isTrue);
      expect(
        provider.stringBox.containsKey('scan_pending_${mine.key()}'),
        isFalse,
      );
      expect(
        provider.stringBox.containsKey('scan_pending_${foreign.key()}'),
        isTrue,
      );
      expect(
        provider.stringBox.containsKey('maintenance_task_task-reset-1'),
        isFalse,
      );
      expect(
        provider.stringBox.containsKey('maintenance_task_task-reset-2'),
        isTrue,
      );

      // Наработка в `scanUsagePendingBox` теперь видна в `myQueuedUsageCount`.
      final usage = UsageUpdate(
        usageParameterUuid: 'param-1',
        usageParameterValue: 42,
        equipmentUuid: 'eq-1',
        createdAt: '2026-12-01T10:00:00Z',
        ownerUuid: 'user-1',
        ownerServer: API.baseUrl,
      );
      await provider.scanUsagePendingBox.put(usage.key(), usage);
      expect(provider.myQueuedUsageCount, 1);
      expect(provider.myInFlightUsageCount, 1);
      expect(provider.myPendingUsageOnlyCount, 1);
    },
  );

  test(
    '«Сбросить осмотры» во время уточняющего запроса после 404 — осмотр не '
    'возвращается в очередь',
    () async {
      final scan = _scan(taskUuid: 'task-withdrawn');
      await provider.scanBox.put(scan.key(), scan);
      server.listen((req) async {
        await req.drain<void>();
        if (req.method == 'GET') {
          // Пока очередь уточняет статус снятой задачи, обходчик жмёт
          // «Сбросить осмотры».
          await provider.deleteMyScans();
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'uuid': 'task-withdrawn',
              'result_status': 'missed',
              'target_type': 'periodic',
              'equipment_uuid': 'eq-1',
              'photos': const [],
              'comment': null,
            }));
          await req.response.close();
          return;
        }
        req.response
          ..statusCode = 404
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({'detail': 'Inspection not found'}));
        await req.response.close();
      });

      await provider.syncScans();

      expect(provider.scanBox.isEmpty, isTrue);
      expect(provider.scanPendingBox.isEmpty, isTrue);
      expect(
        provider.stringBox.containsKey('scan_pending_${scan.key()}'),
        isFalse,
      );
    },
  );

  test(
    '«Сбросить осмотры» во время записи таймстампа — осмотр не уходит',
    () async {
      final paths = <String>[];
      server.listen((req) async {
        await req.drain<void>();
        paths.add(req.uri.path);
        req.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({
            'uuid': req.method == 'PATCH' ? req.uri.pathSegments.last : 'srv-ok',
            'status': 'closed',
          }));
        await req.response.close();
      });
      final hooked = _HookedStrings(provider.stringBox);
      final gated = DataProvider(
        api: provider.api,
        userBox: provider.userBox,
        inventoryBox: provider.inventoryBox,
        scanBox: provider.scanBox,
        scanUsageBox: provider.scanUsageBox,
        scanPendingBox: provider.scanPendingBox,
        scanUsagePendingBox: provider.scanUsagePendingBox,
        sessionBox: provider.sessionBox,
        taskBox: provider.taskBox,
        typicalProblemBox: provider.typicalProblemBox,
        periodicityRuleBox: provider.periodicityRuleBox,
        stringBox: hooked,
        accountStateBox: provider.accountStateBox,
        usageUnitBox: provider.usageUnitBox,
        companyBox: provider.companyBox,
        equipmentStateBox: provider.equipmentStateBox,
        sparePartBox: provider.sparePartBox,
        repairBox: provider.repairBox,
        pendingRepairBox: provider.pendingRepairBox,
        pendingRepairUpdateBox: provider.pendingRepairUpdateBox,
        consumptionNormBox: provider.consumptionNormBox,
        periodicTaskBox: provider.periodicTaskBox,
        periodicTaskPendingBox: provider.periodicTaskPendingBox,
      );
      GlobalState.dataProvider = gated;
      gated.startAccessSession();

      final scan = _scan(taskUuid: 'task-reset-race');
      await gated.scanBox.put(scan.key(), scan);
      // Обходчик жмёт «Сбросить осмотры» ровно пока очередь пишет таймстамп:
      // последняя проверка уже позади, перекладка в pending — впереди.
      hooked.beforePut = (key) async {
        if (key.toString().startsWith('scan_pending_')) {
          hooked.beforePut = null;
          await gated.deleteMyScans();
        }
      };

      await gated.syncScans();

      // Сброшенный осмотр не ушёл (не закрыл задачу, не списал ЗИП) и не
      // воскрес ни в одной очереди.
      expect(paths, isEmpty);
      expect(gated.scanBox.isEmpty, isTrue);
      expect(gated.scanPendingBox.isEmpty, isTrue);
      expect(hooked.containsKey('scan_pending_${scan.key()}'), isFalse);
    },
  );

  test(
    '«Сбросить осмотры» одновременно с возвратом «в полёте» в очередь — '
    'осмотр не воскресает (ревью 01.12.2026)',
    () async {
      final paths = <String>[];
      server.listen((req) async {
        await req.drain<void>();
        paths.add(req.uri.path);
        req.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({
            'uuid': req.method == 'PATCH' ? req.uri.pathSegments.last : 'srv-ok',
            'status': 'closed',
          }));
        await req.response.close();
      });
      final scan = _scan(taskUuid: 'task-reset-requeue');
      await provider.scanPendingBox.put(scan.key(), scan);

      // Сброс начат первым; повтор «в полёте» встаёт за ним, а не между
      // очисткой основного бокса и «в полёте».
      final reset = provider.deleteMyScans();
      final requeue = provider.syncScansFresh(requeuePendingNow: true);
      await Future.wait([reset, requeue]);

      expect(paths, isEmpty);
      expect(provider.scanBox.isEmpty, isTrue);
      expect(provider.scanPendingBox.isEmpty, isTrue);
    },
  );

  test('замок очереди выполняет действия строго по одному', () async {
    final lock = SerialLock();
    final log = <String>[];
    Future<void> step(String name) => lock.run(() async {
          log.add('$name+');
          await Future<void>.delayed(const Duration(milliseconds: 5));
          log.add('$name-');
        });

    final failing = lock.run<void>(() async => throw StateError('сбой'));
    await Future.wait([
      step('a'),
      step('b'),
      failing.catchError((_) {}),
    ]);
    await step('c');

    // Ошибка не держит замок, и действия не перемежаются.
    expect(log, ['a+', 'a-', 'b+', 'b-', 'c+', 'c-']);
  });

  test(
    'список ППР забирается постранично до X-Total-Count (ревью 01.12.2026)',
    () async {
      final skips = <String?>[];
      server.listen((req) async {
        await req.drain<void>();
        final path = req.uri.path;
        req.response.headers.contentType = ContentType.json;
        if (path == '/v1/company/ppr/') {
          final skip = int.parse(req.uri.queryParameters['skip'] ?? '0');
          skips.add(req.uri.queryParameters['skip']);
          final count = skip == 0 ? 100 : 1;
          req.response
            ..headers.set('X-Total-Count', '101')
            ..write(jsonEncode([
              for (var i = 0; i < count; i++) {'uuid': 'ppr-${skip + i}'},
            ]));
        } else {
          final uuid = path.split('/').last;
          req.response.write(jsonEncode({
            'uuid': uuid,
            'title': uuid,
            'status': 'IN_PROGRESS',
            'tasks': const [],
          }));
        }
        await req.response.close();
      });

      final pprs = await provider.api.getActivePprs();

      expect(skips, ['0', '100']);
      expect(pprs, hasLength(101));
      expect(pprs.last.uuid, 'ppr-100');
    },
  );

  test(
    'новый осмотр в составе ППР снимает готовность задач до его догрузки '
    '(ревью 01.12.2026)',
    () async {
      server.listen((req) async {
        await req.drain<void>();
        final path = req.uri.path;
        req.response.headers.contentType = ContentType.json;
        if (path == '/v1/company/ppr/') {
          req.response
            ..headers.set('X-Total-Count', '1')
            ..write(jsonEncode([
              {'uuid': 'ppr-1'},
            ]));
        } else if (path == '/v1/company/ppr/ppr-1') {
          req.response.write(jsonEncode({
            'uuid': 'ppr-1',
            'title': 'ППР',
            'status': 'IN_PROGRESS',
            'tasks': [
              {
                'active_membership': true,
                'periodic_task': {'uuid': 'pt-new'},
                'inspection': {
                  'uuid': 'insp-new',
                  'result_status': 'scheduled',
                },
              },
            ],
          }));
        } else {
          req.response.write('[]');
        }
        await req.response.close();
      });
      await provider.accountStateBox.put(DataProvider.tasksSyncedKey, 'x');

      expect(await provider.syncPpr(), isTrue);

      expect(provider.hasTaskData, isFalse);
      expect(
        provider.accountStateBox
            .containsKey(DataProvider.tasksReadinessHoldKey),
        isTrue,
      );
    },
  );

  test(
    'осмотр прошлой версии без ключа события получает его до первой '
    'отправки и хранит для повтора (ревью 01.12.2026)',
    () async {
      final keys = <String?>[];
      server.listen((req) async {
        await req.drain<void>();
        keys.add(req.headers.value('idempotency-key'));
        req.response
          ..statusCode = 503
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({'detail': 'busy'}));
        await req.response.close();
      });
      final legacy = Scan(
        taskUuid: 'task-legacy',
        resultStatus: 'closed',
        files: const [],
        comment: 'Ок',
        priority: '',
        equipmentUuid: 'eq-1',
        faultUuid: '',
        periodicTaskUuid: 'pt-1',
        ownerUuid: 'user-1',
        ownerServer: API.baseUrl,
      );
      await provider.scanBox.put(legacy.key(), legacy);

      await provider.syncScans();

      expect(keys, hasLength(1));
      expect(keys.single, isNotNull);
      final stored = provider.scanBox.get(legacy.key()) ??
          provider.scanPendingBox.get(legacy.key());
      expect(stored?.eventId, keys.single);
    },
  );

  test(
    'отказ по компоненту: осмотр ждёт решения, «на цель задачи» уходит без '
    'component_uuid (решение 02.12.2026, вариант А)',
    () async {
      final bodies = <String>[];
      server.listen((req) async {
        final body = await utf8.decodeStream(req);
        bodies.add(body);
        req.response.headers.contentType = ContentType.json;
        if (bodies.length == 1) {
          req.response
            ..statusCode = 409
            ..write(jsonEncode({
              'detail': {
                'code': 'inactive_component',
                'field': 'component_uuid',
              },
            }));
        } else {
          req.response
            ..statusCode = 200
            ..write(jsonEncode({
            'uuid': req.method == 'PATCH' ? req.uri.pathSegments.last : 'srv-ok',
            'status': 'closed',
          }));
        }
        await req.response.close();
      });
      final scan = _scan(taskUuid: 'task-cmp').withComponent('n-1', 'Привод');
      await provider.scanBox.put(scan.key(), scan);

      await provider.syncScans();

      final rejected = provider.scanBox.get(scan.key())!;
      expect(rejected.lastError, InspectionComponentStrings.inactive);
      expect(bodies.single, contains('component_uuid'));

      await provider.resendScanWithoutComponent(scan.key());

      expect(bodies, hasLength(2));
      expect(bodies.last, isNot(contains('component_uuid')));
      // Первая сдача: уточнения на сервере нет, сброс не нужен — он заставил
      // бы сервер проверить цель выдачи, которую могли отключить.
      expect(bodies.last, isNot(contains('reset_component')));
      expect(provider.scanBox.isEmpty, isTrue);
      expect(provider.scanPendingBox.isEmpty, isTrue);
    },
  );

  test(
    'доработка без нового component_uuid после 409 inactive_component '
    'разблокируется через resendScanWithoutComponent с reset_component=true',
    () async {
      final bodies = <String>[];
      server.listen((req) async {
        final body = await utf8.decoder.bind(req).join();
        bodies.add(body);
        req.response.headers.contentType = ContentType.json;
        if (!body.contains('reset_component')) {
          req.response
            ..statusCode = 409
            ..write(jsonEncode({
              'detail': {
                'code': 'inactive_component',
                'field': 'component_uuid',
              },
            }));
        } else {
          req.response
            ..statusCode = 200
            ..write(jsonEncode({
              'uuid':
                  req.method == 'PATCH' ? req.uri.pathSegments.last : 'srv-rework',
              'status': 'closed',
            }));
        }
        await req.response.close();
      });
      final scan = Scan(
        files: const [],
        equipmentUuid: 'eq-1',
        resultStatus: 'closed',
        taskUuid: 'task-rework',
        comment: 'Исправлено',
        eventId: 'evt-rework',
        reviewRevision: 1,
        ownerUuid: 'user-1',
        ownerServer: API.baseUrl,
      );
      await provider.scanBox.put(scan.key(), scan);

      await provider.syncScans();
      expect(
        provider.scanBox.get(scan.key())?.lastError,
        InspectionComponentStrings.inactive,
      );

      await provider.resendScanWithoutComponent(scan.key());

      expect(bodies, hasLength(2));
      expect(bodies.last, contains('reset_component'));
      expect(provider.scanBox.isEmpty, isTrue);
    },
  );

  test(
    'retryRejectedProblemReports не снимает отказ по компоненту, но снимает '
    'обычные отказы',
    () async {
      final componentRefused = PeriodicTaskRequest(
        equipmentUuid: 'eq-1',
        title: 'Проблема',
        description: 'По узлу',
        periodicityRule: 'once',
        nextDueAt: '2026-12-02T10:00:00Z',
        params: const {'target_type': 'ad_hoc', 'priority': 'high'},
        photos: const [],
        eventId: 'evt-cmp',
        ownerUuid: 'user-1',
        ownerServer: API.baseUrl,
        componentUuid: 'b-1',
        componentPath: 'Привод',
      ).withRejection(InspectionComponentStrings.inactive);
      final accessRefused = PeriodicTaskRequest(
        equipmentUuid: 'eq-2',
        title: 'Проблема',
        description: 'Нет доступа',
        periodicityRule: 'once',
        nextDueAt: '2026-12-02T10:00:00Z',
        params: const {'target_type': 'ad_hoc', 'priority': 'high'},
        photos: const [],
        eventId: 'evt-acc',
        ownerUuid: 'user-1',
        ownerServer: API.baseUrl,
      ).withRejection('Оборудование недоступно');
      await provider.periodicTaskBox.put(componentRefused.key(), componentRefused);
      await provider.periodicTaskBox.put(accessRefused.key(), accessRefused);

      final cleared = await provider.retryRejectedProblemReports();

      expect(cleared, 1);
      expect(
        provider.periodicTaskBox.get(componentRefused.key())?.isRejected,
        isTrue,
      );
      expect(
        provider.periodicTaskBox.get(accessRefused.key())?.isRejected,
        isFalse,
      );
    },
  );

  test(
    'заявка «Проблема», отклонённая по компоненту, не выбрасывается, а ждёт '
    'решения обходчика',
    () async {
      server.listen((req) async {
        await req.drain<void>();
        req.response
          ..statusCode = 409
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({
            'detail': {'code': 'inactive_component', 'field': 'component_uuid'},
          }));
        await req.response.close();
      });
      final report = PeriodicTaskRequest(
        equipmentUuid: 'eq-1',
        title: 'Проблема',
        periodicityRule: 'once',
        nextDueAt: '2026-12-02T10:00:00Z',
        params: const {'target_type': 'ad_hoc', 'priority': 'high'},
        photos: const [],
        eventId: 'evt-r',
        ownerUuid: 'user-1',
        ownerServer: API.baseUrl,
        componentUuid: 'b-1',
        componentPath: 'Привод',
      );
      await provider.periodicTaskBox.put(report.key(), report);

      await provider.syncPeriodicTasks();

      final stored = provider.periodicTaskBox.get(report.key());
      expect(stored, isNotNull);
      expect(stored!.rejectedReason, InspectionComponentStrings.inactive);

      await provider.recreateProblemReportWithoutComponent(report.key());
      final recreated = provider.periodicTaskBox.get(report.key())!;
      expect(recreated.componentUuid, isNull);
      expect(recreated.isRejected, isFalse);
      expect(recreated.createIdempotencyKey, isNot('evt-r'));
    },
  );

  test(
    'подтверждённый deleteMyScans удаляет только свои записи, а завершение '
    'фоновой отправки с 503 не воскрешает удалённый осмотр (A5)',
    () async {
      final requestStarted = Completer<void>();
      final releaseServer = Completer<void>();
      server.listen((req) async {
        await req.drain<void>();
        if (!requestStarted.isCompleted) requestStarted.complete();
        await releaseServer.future;
        req.response
          ..statusCode = 503
          ..write('Service Unavailable');
        await req.response.close();
      });

      final own = _scan(taskUuid: 'task-a5-inflight', ownerUuid: 'user-1');
      final foreign = _scan(taskUuid: 'task-a5-foreign', ownerUuid: 'user-2');
      await provider.scanBox.put(own.key(), own);
      await provider.scanBox.put(foreign.key(), foreign);

      final syncFuture = provider.syncScansFresh();
      await requestStarted.future;
      expect(provider.myInFlightScansCount, 1);

      await provider.deleteMyScans();
      expect(provider.myQueuedScansCount, 0);
      expect(provider.myInFlightScansCount, 0);
      expect(provider.scanBox.containsKey(foreign.key()), isTrue);

      releaseServer.complete();
      await syncFuture;

      expect(provider.myQueuedScansCount, 0);
      expect(provider.myInFlightScansCount, 0);
      expect(provider.scanBox.containsKey(own.key()), isFalse);
      expect(provider.scanPendingBox.containsKey(own.key()), isFalse);
      expect(provider.scanBox.containsKey(foreign.key()), isTrue);
    },
  );

  group('карантин фото ремонтов при восстановлении Hive (A2)', () {
    late Directory hiveDir;
    late Directory photosDir;

    setUp(() async {
      Hive.registerAdapter(PendingRepairAdapter(), override: true);
      hiveDir = await Directory.systemTemp.createTemp('a2_hive_');
      photosDir = await Directory.systemTemp.createTemp('a2_photos_');
      RepairPhotoFiles.dirOverrideForTest = photosDir;
    });

    tearDown(() async {
      RepairPhotoFiles.dirOverrideForTest = null;
      if (await hiveDir.exists()) await hiveDir.delete(recursive: true);
      if (await photosDir.exists()) await photosDir.delete(recursive: true);
      // Внешний tearDown вызывает `GlobalState.authUser = null`, который читает
      // `GlobalState.dataProvider.pendingRepairBox`. Подставляем свежеоткрытый
      // provider с живым боксом.
      if (!provider.pendingRepairBox.isOpen) {
        GlobalState.dataProvider = await testDataProvider();
      }
    });

    test(
      'повреждение pending_repairs не даёт deleteOrphans удалить последний снимок '
      'ни сразу, ни после перезапуска, ни при повторной уборке',
      () async {
        final photoBytes = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 4, 0xFF, 0xD9]);
        final foreignBytes = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 9, 8, 7, 6, 0xFF, 0xD9]);
        final photoPath = await RepairPhotoFiles.save(photoBytes);
        final foreignPhotoPath = await RepairPhotoFiles.save(foreignBytes);

        // Закрываем дефолтный бокс из внешнего setUp, чтобы открыть настоящий
        // файловый бокс pending_repairs в отдельном каталоге.
        if (Hive.isBoxOpen('pending_repairs')) {
          await Hive.box<PendingRepair>('pending_repairs').close();
        }
        final box = await Hive.openBox<PendingRepair>(
          'pending_repairs',
          path: hiveDir.path,
        );
        await box.put(
          'draft-1',
          PendingRepair(
            localId: 'draft-1',
            equipmentUuid: 'eq-1',
            equipmentName: 'Компрессор',
            startedAt: DateTime.utc(2026, 12, 1, 10),
            createdAt: DateTime.utc(2026, 12, 1, 10),
            comment: 'Сальник',
            photoPaths: [photoPath],
            ownerUuid: 'user-1',
            ownerServer: 'https://srv-a.example',
          ),
        );
        await box.close();

        // Портим байт в середине кадра, чтобы запись не прошла CRC и отбросилась.
        final hiveFile = File('${hiveDir.path}${Platform.pathSeparator}pending_repairs.hive');
        final raw = await hiveFile.readAsBytes();
        final corrupted = Uint8List.fromList(raw);
        corrupted[corrupted.length ~/ 2] ^= 0xFF;
        await hiveFile.writeAsBytes(corrupted, flush: true);

        // Восстанавливаем бокс через openGlobalBox с onBeforeRecovery -> карантин.
        // В hive_ce неудачное openBox оставляет неподписанный Completer с
        // HiveError в зоне теста — глушим именно его, как в prod_audit_fixes_test.
        final openedCompleter = Completer<CacheBoxOpenResult<PendingRepair>>();
        runZonedGuarded(
          () async {
            try {
              openedCompleter.complete(
                await openGlobalBox<PendingRepair>(
                  'pending_repairs',
                  path: hiveDir.path,
                  backupDir: hiveDir.path,
                  allowInMemory: false,
                  onBeforeRecovery: (backupPath) =>
                      RepairPhotoQuarantine.activateForBox(
                    boxName: 'pending_repairs',
                    backupPath: backupPath,
                    photosDir: photosDir,
                    accountScope: 'scope-a',
                    serverUrl: 'https://srv-a.example',
                  ),
                ),
              );
            } catch (e, st) {
              if (!openedCompleter.isCompleted) {
                openedCompleter.completeError(e, st);
              }
            }
          },
          (error, stack) {
            if (error is HiveError) return;
            if (!openedCompleter.isCompleted) {
              openedCompleter.completeError(error, stack);
            }
          },
        );
        final opened = await openedCompleter.future;
        expect(opened.hasConfirmedLoss, isTrue);
        expect(opened.box.isEmpty, isTrue);

        // Первая уборка сразу после восстановления — ни один файл не удалён.
        final removedFirst = await RepairPhotoFiles.deleteOrphans(
          {foreignPhotoPath},
          hiveDir: hiveDir.path,
        );
        expect(removedFirst, 0);
        expect(await File(photoPath).exists(), isTrue);
        expect(await File(photoPath).readAsBytes(), photoBytes);
        expect(await File(foreignPhotoPath).exists(), isTrue);

        // Имитация перезапуска: закрываем и заново открываем уже чистый бокс.
        await opened.box.close();
        final reopened = await openGlobalBox<PendingRepair>(
          'pending_repairs',
          path: hiveDir.path,
          backupDir: hiveDir.path,
          allowInMemory: false,
        );
        expect(reopened.hasConfirmedLoss, isFalse);

        // Повторная уборка после перезапуска всё равно удерживает снимок!
        final removedSecond = await RepairPhotoFiles.deleteOrphans(
          {foreignPhotoPath},
          hiveDir: hiveDir.path,
        );
        expect(removedSecond, 0);
        expect(await File(photoPath).exists(), isTrue);
        expect(await File(photoPath).readAsBytes(), photoBytes);

        // Чужой аккаунт или сервер НЕ может завершить карантин и удалить файл.
        final wrongAccountRemoved = await RepairPhotoQuarantine.completeRecovery(
          boxName: 'pending_repairs',
          liveReferencedPaths: {foreignPhotoPath},
          photosDir: photosDir,
          hiveDir: hiveDir.path,
          expectedAccountScope: 'scope-b',
          expectedServerUrl: 'https://srv-a.example',
          removeVerifiedOriginals: true,
        );
        expect(wrongAccountRemoved, 0);
        expect(await File(photoPath).exists(), isTrue);

        // Свой аккаунт и сервер завершает восстановление: копия проверяется по
        // SHA-256, неупомянутый оригинал можно снять, а чужое вложение цело.
        final ownRemoved = await RepairPhotoQuarantine.completeRecovery(
          boxName: 'pending_repairs',
          liveReferencedPaths: {foreignPhotoPath},
          photosDir: photosDir,
          hiveDir: hiveDir.path,
          expectedAccountScope: 'scope-a',
          expectedServerUrl: 'https://srv-a.example',
          removeVerifiedOriginals: true,
        );
        expect(ownRemoved, 1);
        expect(await File(photoPath).exists(), isFalse);
        expect(await File(foreignPhotoPath).exists(), isTrue);
        expect(await File(foreignPhotoPath).readAsBytes(), foreignBytes);
        await reopened.box.close();
      },
    );

    test(
      'прерывание между созданием копии и завершением восстановления удерживает '
      'все оригиналы до штатного завершения',
      () async {
        final photo1Bytes = Uint8List.fromList([0xFF, 0xD8, 11, 22, 33, 0xFF, 0xD9]);
        final photo2Bytes = Uint8List.fromList([0xFF, 0xD8, 44, 55, 66, 0xFF, 0xD9]);
        final photo1 = await RepairPhotoFiles.save(photo1Bytes);
        final photo2 = await RepairPhotoFiles.save(photo2Bytes);

        // Обрыв процесса сразу после копирования первого файла (.pending остался).
        final interrupted = await RepairPhotoQuarantine.activateForBox(
          boxName: 'pending_repairs',
          photosDir: photosDir,
          accountScope: 'scope-a',
          serverUrl: 'https://srv-a.example',
          interruptAfterCopyCountForTest: 1,
        );
        expect(interrupted, isNull);
        expect(
          await RepairPhotoQuarantine.shouldHoldAllExisting(
            photosDir: photosDir,
            hiveDir: hiveDir.path,
          ),
          isTrue,
        );

        // Уборка после прерванного шага не смеет удалить ни первый, ни второй файл.
        final removed = await RepairPhotoFiles.deleteOrphans(
          const <String>{},
          hiveDir: hiveDir.path,
        );
        expect(removed, 0);
        expect(await File(photo1).readAsBytes(), photo1Bytes);
        expect(await File(photo2).readAsBytes(), photo2Bytes);
      },
    );
  });
}

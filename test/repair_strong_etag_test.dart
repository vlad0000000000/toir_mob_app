import 'dart:convert';
import 'dart:io';

import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/src/data/data_provider.dart';
import 'package:qr_scan_industry/src/exceptions/app_exceptions.dart';
import 'package:qr_scan_industry/src/http/api.dart';
import 'package:qr_scan_industry/src/model/pending_repair_update.dart';
import 'package:qr_scan_industry/src/model/repair.dart';
import 'package:qr_scan_industry/src/model/repair_conflict.dart';
import 'package:qr_scan_industry/src/model/user.dart';
import 'package:qr_scan_industry/src/repairs/repair_edit_base.dart';

import 'support/test_data_provider.dart';

void main() {
  group('isStrongEditEtag и readStrongEditEtag (спецификация 1.1)', () {
    test('читает X-Edit-ETag первым даже при ослабленном ETag (gzip)', () {
      expect(
        readStrongEditEtag({
          'etag': 'W/"abc"',
          'x-edit-etag': '"abc"',
        }),
        '"abc"',
      );
      expect(
        readStrongEditEtag({
          'ETag': 'W/"abc"',
          'X-Edit-ETag': '"def"',
        }),
        '"def"',
      );
    });

    test('не снимает префикс W/ и считает слабый ETag отсутствующим', () {
      expect(isStrongEditEtag('W/"abc"'), isFalse);
      expect(isStrongEditEtag('w/"abc"'), isFalse);
      expect(readStrongEditEtag({'etag': 'W/"abc"'}), isNull);
      expect(
        readStrongEditEtag({'x-edit-etag': 'W/"abc"', 'etag': 'W/"abc"'}),
        isNull,
      );
    });

    test('на старом API принимает сильный ETag в кавычках как запасной вариант', () {
      expect(isStrongEditEtag('"abc"'), isTrue);
      expect(readStrongEditEtag({'etag': '"abc"'}), '"abc"');
      expect(readStrongEditEtag({'ETag': ' "legacy" '}), '"legacy"');
    });

    test('отбрасывает пустые и некавычные значения', () {
      expect(isStrongEditEtag(null), isFalse);
      expect(isStrongEditEtag(''), isFalse);
      expect(isStrongEditEtag('abc'), isFalse);
      expect(isStrongEditEtag('"'), isFalse);
      expect(readStrongEditEtag({'x-edit-etag': 'abc'}), isNull);
    });
  });

  group('StaleRevisionException.fromResponse с заголовками X-Edit-ETag', () {
    test('подменяет слабый current_etag сильным X-Edit-ETag из заголовка', () {
      const body = '{"detail":{"code":"stale_revision","message":"Изменено",'
          '"current":{"status":"open","comment":"Админ"},'
          '"current_etag":"W/\\"e2\\""}}';
      final error = StaleRevisionException.fromResponse(
        412,
        body,
        headers: const {'x-edit-etag': '"e2"', 'etag': 'W/"e2"'},
      )!;
      expect(error.currentEtag, '"e2"');
      expect(error.current['comment'], 'Админ');
    });
  });

  group('API + DataProviderOutbox с сильным X-Edit-ETag (loopback HTTP)', () {
    late HttpServer server;
    late Directory hiveDir;
    late Future<void> Function(HttpRequest req) handler;

    setUpAll(() async {
      handler = (req) async {
        req.response.statusCode = 404;
        await req.response.close();
      };
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) => handler(req));
      dotenv.testLoad(
        fileInput: 'API_ENDPOINT=http://127.0.0.1:${server.port}',
      );
    });

    tearDownAll(() async {
      await server.close(force: true);
    });

    setUp(() async {
      hiveDir = await Directory.systemTemp.createTemp('repair_strong_etag_');
      Hive.init(hiveDir.path);
      Hive.registerAdapter(UserAdapter(), override: true);
      Hive.registerAdapter(RepairAdapter(), override: true);
      Hive.registerAdapter(RepairConsumptionAdapter(), override: true);
      Hive.registerAdapter(RepairPhotoAdapter(), override: true);
      Hive.registerAdapter(PendingRepairUpdateAdapter(), override: true);

      handler = (req) async {
        req.response.statusCode = 404;
        await req.response.close();
      };
      await signInBeforeProvider();
      final provider = await testDataProvider();
      GlobalState.dataProvider = provider;
      final user = GlobalState.authUser!..JWTToken = 'test-token';
      await provider.userBox.put('auth_user', user);
      API.retryConnectionNow();
    });

    tearDown(() async {
      await Hive.close();
      if (await hiveDir.exists()) {
        await hiveDir.delete(recursive: true);
      }
    });

    Map<String, dynamic> repairJson({
      String comment = 'Было',
      String status = 'open',
    }) =>
        {
          'id': 7,
          'uuid': 'r-1',
          'status': status,
          'comment': comment,
          'created_at': '2026-12-17T10:00:00Z',
          'updated_at': '2026-12-17T10:00:00Z',
          'equipment': {'id': 1, 'uuid': 'eq-1', 'name': 'Насос'},
          'actual_consumptions': <dynamic>[],
          'photos': <dynamic>[],
        };

    const baseState = '{"uuid":"r-1","updated_at":"2026-12-17T10:00:00Z",'
        '"status":"open","comment":"Было","actual_consumptions":[]}';

    test('getRepairEditState читает X-Edit-ETag и отвергает слабый ETag без него', () async {
      var mode = 'strong';
      handler = (req) async {
        req.response.statusCode = 200;
        req.response.headers.contentType = ContentType.json;
        if (mode == 'strong') {
          req.response.headers.set('ETag', 'W/"abc"');
          req.response.headers.set('X-Edit-ETag', '"abc"');
        } else {
          req.response.headers.set('ETag', 'W/"abc"');
        }
        req.response.write(baseState);
        await req.response.close();
      };

      final strong = await API().getRepairEditState('r-1');
      expect(strong, isNotNull);
      expect(strong!.etag, '"abc"');

      mode = 'weak_only';
      final weakOnly = await API().getRepairEditState('r-1');
      expect(weakOnly, isNull);
    });

    test('sendRepairUpdate передаёт новый сильный X-Edit-ETag в onEtag', () async {
      handler = (req) async {
        req.response.statusCode = 200;
        req.response.headers.contentType = ContentType.json;
        req.response.headers.set('ETag', 'W/"next"');
        req.response.headers.set('X-Edit-ETag', '"next"');
        req.response.write(jsonEncode(repairJson(comment: 'Новое')));
        await req.response.close();
      };

      String? capturedEtag;
      final repair = await API().sendRepairUpdate(
        'r-1',
        '{"comment":"Новое"}',
        ifMatch: '"prev"',
        onEtag: (etag) => capturedEtag = etag,
      );
      expect(repair.comment, 'Новое');
      expect(capturedEtag, '"next"');
    });

    test(
      'старая очередь со слабым W/... при неизменном baseState тихо обновляет тег и отправляет PATCH с сильным If-Match и прежним ключом',
      () async {
        final provider = GlobalState.dataProvider;

        String? receivedIfMatch;
        String? receivedKey;
        var editStateCalls = 0;

        handler = (req) async {
          if (req.method == 'GET' && req.uri.path == '/v1/repairs/r-1/edit-state') {
            editStateCalls++;
            req.response.statusCode = 200;
            req.response.headers.contentType = ContentType.json;
            req.response.headers.set('ETag', 'W/"strong-1"');
            req.response.headers.set('X-Edit-ETag', '"strong-1"');
            req.response.write(baseState);
            await req.response.close();
            return;
          }
          if (req.method == 'PATCH' && req.uri.path == '/v1/repairs/r-1') {
            receivedIfMatch = req.headers.value('if-match');
            receivedKey = req.headers.value('idempotency-key');
            req.response.statusCode = 200;
            req.response.headers.contentType = ContentType.json;
            req.response.headers.set('X-Edit-ETag', '"strong-2"');
            req.response.write(jsonEncode(repairJson(comment: 'Заменил ремень')));
            await req.response.close();
            return;
          }
          req.response.statusCode = 404;
          await req.response.close();
        };

        final pending = PendingRepairUpdate(
          repairUuid: 'r-1',
          repairId: 7,
          equipmentName: 'Насос',
          baseStatus: 'open',
          createdAt: DateTime.utc(2026, 12, 17),
          comment: 'Заменил ремень',
          consumptions: const [],
          ownerUuid: testOwner,
          ownerServer: API.baseUrl,
          mutationKey: 'orig-key-1',
          requestBody: '{"comment":"Заменил ремень"}',
          baseEtag: 'W/"weak-old"',
          baseState: baseState,
        );
        await provider.pendingRepairUpdateBox.put(
          provider.updateKeyOf(pending),
          pending,
        );

        final sent = await provider.syncPendingRepairUpdatesFresh();
        expect(sent, 1);
        expect(editStateCalls, 1);
        expect(receivedIfMatch, '"strong-1"');
        expect(receivedKey, 'orig-key-1');
        expect(provider.pendingUpdateFor('r-1'), isNull);
      },
    );

    test(
      'старая очередь со слабым W/... при изменении на сервере не шлёт PATCH, сохраняет черновик и переводит в конфликт',
      () async {
        final provider = GlobalState.dataProvider;

        var patchCalls = 0;
        const changedState = '{"uuid":"r-1","updated_at":"2026-12-17T11:00:00Z",'
            '"status":"open","comment":"Поправил админ","actual_consumptions":[]}';

        handler = (req) async {
          if (req.method == 'GET' && req.uri.path == '/v1/repairs/r-1/edit-state') {
            req.response.statusCode = 200;
            req.response.headers.contentType = ContentType.json;
            req.response.headers.set('X-Edit-ETag', '"strong-changed"');
            req.response.write(changedState);
            await req.response.close();
            return;
          }
          if (req.method == 'GET' && req.uri.path == '/v1/repairs/r-1') {
            req.response.statusCode = 200;
            req.response.headers.contentType = ContentType.json;
            req.response.write(jsonEncode(repairJson(comment: 'Поправил админ')));
            await req.response.close();
            return;
          }
          if (req.method == 'PATCH') {
            patchCalls++;
          }
          req.response.statusCode = 404;
          await req.response.close();
        };

        final pending = PendingRepairUpdate(
          repairUuid: 'r-1',
          repairId: 7,
          equipmentName: 'Насос',
          baseStatus: 'open',
          createdAt: DateTime.utc(2026, 12, 17),
          comment: 'Моя правка',
          consumptions: const [],
          ownerUuid: testOwner,
          ownerServer: API.baseUrl,
          mutationKey: 'orig-key-2',
          requestBody: '{"comment":"Моя правка"}',
          baseEtag: 'W/"weak-old"',
          baseState: baseState,
        );
        await provider.pendingRepairUpdateBox.put(
          provider.updateKeyOf(pending),
          pending,
        );

        final sent = await provider.syncPendingRepairUpdatesFresh();
        expect(sent, 0);
        expect(patchCalls, 0);
        final stored = provider.pendingUpdateFor('r-1')!;
        expect(stored.isRejected, isTrue);
        expect(stored.kind, RepairConflictKind.changedOnServer);
        expect(stored.serverEtag, '"strong-changed"');
        expect(stored.serverState, changedState);
        expect(stored.comment, 'Моя правка');
      },
    );

    test(
      '412 stale_revision без снимка detail.current перечитывает edit-state, сохраняет черновик и переводит в конфликт',
      () async {
        final provider = GlobalState.dataProvider;

        const changedState = '{"uuid":"r-1","updated_at":"2026-12-17T11:00:00Z",'
            '"status":"open","comment":"Серверная правка","actual_consumptions":[]}';

        handler = (req) async {
          if (req.method == 'PATCH' && req.uri.path == '/v1/repairs/r-1') {
            req.response.statusCode = 412;
            req.response.headers.contentType = ContentType.json;
            req.response.headers.set('X-Edit-ETag', '"strong-412"');
            req.response.write(jsonEncode({
              'detail': {
                'code': 'stale_revision',
                'message': 'Данные изменились.',
              },
            }));
            await req.response.close();
            return;
          }
          if (req.method == 'GET' && req.uri.path == '/v1/repairs/r-1/edit-state') {
            req.response.statusCode = 200;
            req.response.headers.contentType = ContentType.json;
            req.response.headers.set('X-Edit-ETag', '"strong-412"');
            req.response.write(changedState);
            await req.response.close();
            return;
          }
          if (req.method == 'GET' && req.uri.path == '/v1/repairs/r-1') {
            req.response.statusCode = 200;
            req.response.headers.contentType = ContentType.json;
            req.response.write(jsonEncode(repairJson(comment: 'Серверная правка')));
            await req.response.close();
            return;
          }
          req.response.statusCode = 404;
          await req.response.close();
        };

        final pending = PendingRepairUpdate(
          repairUuid: 'r-1',
          repairId: 7,
          equipmentName: 'Насос',
          baseStatus: 'open',
          createdAt: DateTime.utc(2026, 12, 17),
          comment: 'Моя правка',
          consumptions: const [],
          ownerUuid: testOwner,
          ownerServer: API.baseUrl,
          mutationKey: 'orig-key-3',
          requestBody: '{"comment":"Моя правка"}',
          baseEtag: '"strong-old"',
          baseState: baseState,
        );
        await provider.pendingRepairUpdateBox.put(
          provider.updateKeyOf(pending),
          pending,
        );

        final sent = await provider.syncPendingRepairUpdatesFresh();
        expect(sent, 0);
        final stored = provider.pendingUpdateFor('r-1')!;
        expect(stored.isRejected, isTrue);
        expect(stored.kind, RepairConflictKind.changedOnServer);
        expect(stored.baseEtag, '"strong-old"');
        expect(stored.serverEtag, '"strong-412"');
        expect(stored.serverState, changedState);
      },
    );

    test(
      '412 со слабым ETag в ответе атомарно перечитывает edit-state и сохраняет согласованную пару (serverEtag, serverState)',
      () async {
        final provider = GlobalState.dataProvider;

        const freshState = '{"uuid":"r-1","updated_at":"2026-12-17T12:00:00Z",'
            '"status":"open","comment":"Свежая версия из edit-state","actual_consumptions":[]}';

        handler = (req) async {
          if (req.method == 'PATCH' && req.uri.path == '/v1/repairs/r-1') {
            req.response.statusCode = 412;
            req.response.headers.contentType = ContentType.json;
            req.response.headers.set('ETag', 'W/"weak-proxy-412"');
            req.response.write(jsonEncode({
              'detail': {
                'code': 'stale_revision',
                'message': 'Данные изменились.',
                'current_etag': 'W/"weak-proxy-412"',
                'current': {
                  'uuid': 'r-1',
                  'updated_at': '2026-12-17T11:00:00Z',
                  'status': 'open',
                  'comment': 'Устаревшая версия из 412',
                  'actual_consumptions': <dynamic>[],
                },
              },
            }));
            await req.response.close();
            return;
          }
          if (req.method == 'GET' && req.uri.path == '/v1/repairs/r-1/edit-state') {
            req.response.statusCode = 200;
            req.response.headers.contentType = ContentType.json;
            req.response.headers.set('X-Edit-ETag', '"strong-fresh"');
            req.response.write(freshState);
            await req.response.close();
            return;
          }
          if (req.method == 'GET' && req.uri.path == '/v1/repairs/r-1') {
            req.response.statusCode = 200;
            req.response.headers.contentType = ContentType.json;
            req.response.write(
              jsonEncode(repairJson(comment: 'Свежая версия из edit-state')),
            );
            await req.response.close();
            return;
          }
          req.response.statusCode = 404;
          await req.response.close();
        };

        final pending = PendingRepairUpdate(
          repairUuid: 'r-1',
          repairId: 7,
          equipmentName: 'Насос',
          baseStatus: 'open',
          createdAt: DateTime.utc(2026, 12, 17),
          comment: 'Моя правка',
          consumptions: const [],
          ownerUuid: testOwner,
          ownerServer: API.baseUrl,
          mutationKey: 'orig-key-4',
          requestBody: '{"comment":"Моя правка"}',
          baseEtag: '"strong-old"',
          baseState: baseState,
        );
        await provider.pendingRepairUpdateBox.put(
          provider.updateKeyOf(pending),
          pending,
        );

        final sent = await provider.syncPendingRepairUpdatesFresh();
        expect(sent, 0);
        final stored = provider.pendingUpdateFor('r-1')!;
        expect(stored.isRejected, isTrue);
        expect(stored.kind, RepairConflictKind.changedOnServer);
        expect(stored.serverEtag, '"strong-fresh"');
        expect(stored.serverState, freshState);
      },
    );

    test(
      '412 без detail.current при временной ошибке 503 на edit-state оставляет правку в очереди вместо битого конфликта',
      () async {
        final provider = GlobalState.dataProvider;

        handler = (req) async {
          if (req.method == 'PATCH' && req.uri.path == '/v1/repairs/r-1') {
            req.response.statusCode = 412;
            req.response.headers.contentType = ContentType.json;
            req.response.write(jsonEncode({
              'detail': {
                'code': 'stale_revision',
                'message': 'Данные изменились.',
              },
            }));
            await req.response.close();
            return;
          }
          if (req.method == 'GET' && req.uri.path == '/v1/repairs/r-1/edit-state') {
            req.response.statusCode = 503;
            await req.response.close();
            return;
          }
          req.response.statusCode = 404;
          await req.response.close();
        };

        final pending = PendingRepairUpdate(
          repairUuid: 'r-1',
          repairId: 7,
          equipmentName: 'Насос',
          baseStatus: 'open',
          createdAt: DateTime.utc(2026, 12, 17),
          comment: 'Моя правка',
          consumptions: const [],
          ownerUuid: testOwner,
          ownerServer: API.baseUrl,
          mutationKey: 'orig-key-5',
          requestBody: '{"comment":"Моя правка"}',
          baseEtag: '"strong-old"',
          baseState: baseState,
        );
        await provider.pendingRepairUpdateBox.put(
          provider.updateKeyOf(pending),
          pending,
        );

        final sent = await provider.syncPendingRepairUpdatesFresh();
        expect(sent, 0);
        final stored = provider.pendingUpdateFor('r-1')!;
        expect(stored.isRejected, isFalse);
        expect(stored.kind, RepairConflictKind.other);
        expect(stored.serverEtag, isNull);
      },
    );
  });
}

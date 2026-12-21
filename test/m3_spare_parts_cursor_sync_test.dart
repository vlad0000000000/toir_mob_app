import 'dart:convert';
import 'dart:io';

import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/src/data/data_provider.dart';
import 'package:qr_scan_industry/src/http/api.dart';
import 'package:qr_scan_industry/src/model/spare_part.dart';
import 'package:qr_scan_industry/src/model/user.dart';

import 'support/test_data_provider.dart';

Map<String, dynamic> _partJson(int idx, {double qty = 5}) => {
      'uuid': 'sp-${idx.toString().padLeft(3, '0')}',
      'name': 'Деталь ${idx.toString().padLeft(3, '0')}',
      'quantity': qty,
      'unit': {'name': 'Штука', 'short_name': 'шт'},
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
    tempDir = await Directory.systemTemp.createTemp('m3_sp_test_');
    Hive.init(tempDir.path);
    Hive.registerAdapter(UserAdapter(), override: true);
    Hive.registerAdapter(SparePartAdapter(), override: true);

    dataProvider = await testDataProvider();
    GlobalState.dataProvider = dataProvider;
    GlobalState.authUser = User(username: 'walker', role: 'user')
      ..uuid = 'u-1'
      ..JWTToken = 'test-token';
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

  group('M3: курсорная пагинация ЗИП и 3-дневная полная сверка', () {
    test('101 запись + изменение 1-й между страницами -> 101 уникальная актуальная запись + deleted-only страница', () async {
      final seenQueries = <Map<String, String>>[];
      var phase = 'full';

      handler = (req) async {
        seenQueries.add(Map<String, String>.from(req.uri.queryParameters));
        final cursor = req.uri.queryParameters['cursor'];
        if (phase == 'full') {
          if (cursor == null) {
            req.response
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..write(jsonEncode({
                'items': [for (var i = 1; i <= 100; i++) _partJson(i, qty: 5)],
                'deleted': [],
                'sync_until': '2026-12-21T10:00:00Z',
                'next_cursor': 'cur-page-2',
              }));
            await req.response.close();
            return;
          }
          // Вторая страница курсора: 101-я запись + next_cursor=null.
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'items': [_partJson(101, qty: 7)],
              'deleted': [],
              'sync_until': '2026-12-21T10:00:00Z',
              'next_cursor': null,
            }));
          await req.response.close();
          return;
        }

        // Инкрементальная дельта: 1-я запись обновилась, 100-я пришла на
        // второй странице только с deleted (items пустой).
        if (cursor == null) {
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'items': [_partJson(1, qty: 9)],
              'deleted': [],
              'sync_until': '2026-12-21T10:05:00Z',
              'next_cursor': 'delta-del-only',
            }));
          await req.response.close();
          return;
        }
        req.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({
            'items': [],
            'deleted': [
              {'uuid': 'sp-100', 'deleted_at': '2026-12-21T10:04:00Z'},
            ],
            'sync_until': '2026-12-21T10:05:00Z',
            'next_cursor': null,
          }));
        await req.response.close();
      };

      expect(await dataProvider.syncSpareParts(), isTrue);
      expect(dataProvider.spareParts.length, 101);
      expect(dataProvider.sparePartByUuid('sp-101')?.quantity, 7);
      expect(seenQueries[0]['pagination'], 'cursor');
      expect(seenQueries[0]['updated_since'], '1970-01-01T00:00:00.000Z');
      expect(seenQueries[1]['cursor'], 'cur-page-2');
      expect(seenQueries[1].containsKey('skip'), isFalse);

      // Следующий проход — инкрементальный с отступом 5 минут.
      phase = 'delta';
      seenQueries.clear();
      expect(await dataProvider.syncSpareParts(), isTrue);
      expect(seenQueries[0]['updated_since'], '2026-12-21T09:55:00.000Z');
      expect(dataProvider.sparePartByUuid('sp-001')?.quantity, 9);
      expect(dataProvider.sparePartByUuid('sp-100'), isNull);
      expect(dataProvider.spareParts.length, 100);
    });

    test('обрыв на 2-й странице не портит прежний кэш и границу', () async {
      await dataProvider.sparePartBox.put(
        'sp-old',
        SparePart(uuid: 'sp-old', name: 'Старая', quantity: 4),
      );
      await dataProvider.accountStateBox.put(
        'spare_parts_cursor',
        '2026-12-21T09:00:00Z',
      );
      await dataProvider.markSparePartsFullResyncDone();

      handler = (req) async {
        final cursor = req.uri.queryParameters['cursor'];
        if (cursor == null) {
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'items': [_partJson(1, qty: 1)],
              'deleted': [],
              'sync_until': '2026-12-21T10:00:00Z',
              'next_cursor': 'c2',
            }));
          await req.response.close();
          return;
        }
        req.response.statusCode = 500;
        await req.response.close();
      };

      expect(await dataProvider.syncSpareParts(), isFalse);
      expect(dataProvider.sparePartBox.containsKey('sp-old'), isTrue);
      expect(dataProvider.sparePartBox.containsKey('sp-001'), isFalse);
      expect(
        dataProvider.getSparePartsCursor(),
        DateTime.utc(2026, 12, 21, 9, 0, 0),
      );
    });

    test('3-дневная полная сверка срабатывает по сроку и не сдвигается при дельте или ошибке', () async {
      await dataProvider.sparePartBox.put(
        'sp-001',
        SparePart(uuid: 'sp-001', name: 'Деталь 001', quantity: 5),
      );
      await dataProvider.accountStateBox.put(
        'spare_parts_cursor',
        '2026-12-21T09:00:00Z',
      );
      // Ставим дату полной сверки 2 дня назад — ещё рано.
      final twoDaysAgo = DateTime.now()
          .subtract(const Duration(days: 2))
          .millisecondsSinceEpoch
          .toString();
      await dataProvider.accountStateBox
          .put('spare_parts_full_sync_at', twoDaysAgo);
      expect(dataProvider.isSparePartsFullResyncDue, isFalse);

      final seenSince = <String?>[];
      handler = (req) async {
        seenSince.add(req.uri.queryParameters['updated_since']);
        req.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({
            'items': [_partJson(1, qty: 5)],
            'deleted': [],
            'sync_until': '2026-12-21T09:10:00Z',
            'next_cursor': null,
          }));
        await req.response.close();
      };

      // Дельта НЕ сдвигает spare_parts_full_sync_at!
      expect(await dataProvider.syncSpareParts(), isTrue);
      expect(seenSince.single, '2026-12-21T08:55:00.000Z');
      expect(
        dataProvider.accountStateBox.get('spare_parts_full_sync_at'),
        twoDaysAgo,
      );

      // Прошло 4 дня -> обязателен полный проход (`1970-01-01`).
      final fourDaysAgo = DateTime.now()
          .subtract(const Duration(days: 4))
          .millisecondsSinceEpoch
          .toString();
      await dataProvider.accountStateBox
          .put('spare_parts_full_sync_at', fourDaysAgo);
      expect(dataProvider.isSparePartsFullResyncDue, isTrue);

      seenSince.clear();
      expect(await dataProvider.syncSpareParts(), isTrue);
      expect(seenSince.single, '1970-01-01T00:00:00.000Z');
      expect(dataProvider.isSparePartsFullResyncDue, isFalse);
    });
  });
}

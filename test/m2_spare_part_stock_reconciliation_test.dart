import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/src/data/data_provider.dart';
import 'package:qr_scan_industry/src/http/api.dart';
import 'package:qr_scan_industry/src/model/scan.dart';
import 'package:qr_scan_industry/src/model/spare_part.dart';
import 'package:qr_scan_industry/src/model/user.dart';

import 'support/test_data_provider.dart';

Map<String, dynamic> _sparePartJson(String uuid, double qty) => {
      'uuid': uuid,
      'name': 'Подшипник 6205',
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
    tempDir = await Directory.systemTemp.createTemp('m2_stock_test_');
    Hive.init(tempDir.path);
    Hive.registerAdapter(UserAdapter(), override: true);
    Hive.registerAdapter(ScanAdapter(), override: true);
    Hive.registerAdapter(SparePartAdapter(), override: true);

    final sparePartsBox = await Hive.openBox<SparePart>('spare_parts');
    await sparePartsBox.put(
      'sp-1',
      SparePart(uuid: 'sp-1', name: 'Подшипник 6205', quantity: 10),
    );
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

  group('M2: остаток ЗИП без двойного списания и сверка с сервером', () {
    test('Порядок А: потеря ответа -> syncSpareParts (8) -> реплей 200 оставляет 8, а не 6', () async {
      final scan = Scan(
        equipmentUuid: 'eq-1',
        taskUuid: 'task-1',
        resultStatus: 'closed',
        actualConsumptions: jsonEncode([
          {'spare_part_uuid': 'sp-1', 'quantity': 2},
        ]),
        eventId: 'evt-m2-a',
        ownerUuid: 'u-1',
        ownerServer: API.baseUrl,
      );
      // Эмулируем запись, оставшуюся в pending после обрыва ответа.
      await dataProvider.scanPendingBox.put(scan.key(), scan);
      await dataProvider.stringBox.put(
        'scan_pending_${scan.key()}',
        '0',
      );

      var getSparePartCalls = 0;
      handler = (req) async {
        await req.drain<void>();
        if (req.uri.path.endsWith('/v1/company/spare_parts/')) {
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'items': [_sparePartJson('sp-1', 8)],
              'deleted': [],
              'sync_until': '2026-12-21T10:00:00Z',
            }));
          await req.response.close();
          return;
        }
        if (req.uri.path.endsWith('/v1/company/spare_parts/sp-1')) {
          getSparePartCalls++;
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode(_sparePartJson('sp-1', 8)));
          await req.response.close();
          return;
        }
        if (req.uri.path.endsWith('/v1/company/fault_inspections/task-1')) {
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'uuid': 'task-1'}));
          await req.response.close();
          return;
        }
        req.response.statusCode = 404;
        await req.response.close();
      };

      // 1. Сначала каталог принёс 8.
      await dataProvider.syncSpareParts();
      expect(dataProvider.sparePartByUuid('sp-1')?.quantity, 8);

      // 2. Реплей осмотра возвращает 200 — повторного вычитания до 6 быть не должно!
      await dataProvider.syncScansFresh(requeuePendingNow: true);
      await dataProvider.refreshPendingSparePartStocks();

      expect(dataProvider.sparePartByUuid('sp-1')?.quantity, 8);
      expect(dataProvider.isSparePartStockPendingVerification('sp-1'), isFalse);
      expect(getSparePartCalls, greaterThanOrEqualTo(1));
      expect(dataProvider.scanBox.isEmpty, isTrue);
      expect(dataProvider.scanPendingBox.isEmpty, isTrue);
    });

    test('Порядок Б: запоздалая старая страница syncSpareParts (10) не перетирает свежий getSparePart (8)', () async {
      final scan = Scan(
        equipmentUuid: 'eq-1',
        taskUuid: 'task-2',
        resultStatus: 'closed',
        actualConsumptions: jsonEncode([
          {'spare_part_uuid': 'sp-1', 'quantity': 2},
        ]),
        eventId: 'evt-m2-b',
        ownerUuid: 'u-1',
        ownerServer: API.baseUrl,
      );
      await dataProvider.scanPendingBox.put(scan.key(), scan);
      await dataProvider.stringBox.put('scan_pending_${scan.key()}', '0');

      final catalogStarted = Completer<void>();
      final releaseCatalog = Completer<void>();

      handler = (req) async {
        await req.drain<void>();
        if (req.uri.path.endsWith('/v1/company/spare_parts/')) {
          if (!catalogStarted.isCompleted) catalogStarted.complete();
          await releaseCatalog.future;
          // Старая страница каталога ещё содержит 10 (до списания).
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'items': [_sparePartJson('sp-1', 10)],
              'deleted': [],
              'sync_until': '2026-12-21T09:59:00Z',
            }));
          await req.response.close();
          return;
        }
        if (req.uri.path.endsWith('/v1/company/spare_parts/sp-1')) {
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode(_sparePartJson('sp-1', 8)));
          await req.response.close();
          return;
        }
        if (req.uri.path.endsWith('/v1/company/fault_inspections/task-2')) {
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'uuid': 'task-2'}));
          await req.response.close();
          return;
        }
        req.response.statusCode = 404;
        await req.response.close();
      };

      // 1. Запускаем syncSpareParts (запрос ушёл ДО реплея и вернёт старое 10).
      final catalogFuture = dataProvider.syncSpareParts();
      await catalogStarted.future;

      // 2. Пока каталог в полёте, завершается реплей осмотра и getSparePart (8).
      await dataProvider.syncScansFresh(requeuePendingNow: true);
      await dataProvider.refreshPendingSparePartStocks();
      expect(dataProvider.sparePartByUuid('sp-1')?.quantity, 8);

      // 3. Отпускаем старую страницу каталога (10) — она НЕ должна затереть 8!
      releaseCatalog.complete();
      await catalogFuture;
      expect(dataProvider.sparePartByUuid('sp-1')?.quantity, 8);
    });

    test('Перезапуск, недоступность сверки и пустая дельта: статус «Остаток уточняется» держится до ответа и не переотправляет осмотр', () async {
      final scan = Scan(
        equipmentUuid: 'eq-1',
        taskUuid: 'task-3',
        resultStatus: 'closed',
        actualConsumptions: jsonEncode([
          {'spare_part_uuid': 'sp-1', 'quantity': 2},
        ]),
        eventId: 'evt-m2-c',
        ownerUuid: 'u-1',
        ownerServer: API.baseUrl,
      );
      await dataProvider.scanPendingBox.put(scan.key(), scan);
      await dataProvider.stringBox.put('scan_pending_${scan.key()}', '0');

      var scanRequests = 0;
      var stockOnline = false;

      handler = (req) async {
        await req.drain<void>();
        if (req.uri.path.endsWith('/v1/company/fault_inspections/task-3')) {
          scanRequests++;
          // Эмулируем legacy-ответ «Закрытый осмотр нельзя изменить» (isScanAlreadyDelivered).
          req.response
            ..statusCode = 409
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'detail': 'Закрытый осмотр нельзя изменить'}));
          await req.response.close();
          return;
        }
        if (req.uri.path.endsWith('/v1/company/spare_parts/sp-1')) {
          if (!stockOnline) {
            req.response.statusCode = 503;
            await req.response.close();
            return;
          }
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode(_sparePartJson('sp-1', 8)));
          await req.response.close();
          return;
        }
        if (req.uri.path.endsWith('/v1/company/spare_parts/')) {
          // Пустая инкрементальная дельта.
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'items': [],
              'deleted': [],
              'sync_until': '2026-12-21T10:05:00Z',
            }));
          await req.response.close();
          return;
        }
        req.response.statusCode = 404;
        await req.response.close();
      };

      // Ставим сохранённый курсор и свежую дату полной сверки, чтобы следующий
      // syncSpareParts пошёл инкрементально.
      await dataProvider.accountStateBox.put(
        'spare_parts_cursor',
        '2026-12-21T10:00:00Z',
      );
      await dataProvider.markSparePartsFullResyncDone();

      // Холодный старт: recoverPendingScans помечает скан неопределённым.
      await dataProvider.recoverPendingScans();
      expect(dataProvider.isScanOutcomeUncertain(scan.key()), isTrue);

      // Реплей возвращает isScanAlreadyDelivered, но getSparePart падает с 503.
      await dataProvider.syncScans();
      await dataProvider.refreshPendingSparePartStocks();
      expect(scanRequests, 1);
      expect(dataProvider.scanBox.isEmpty, isTrue);
      expect(dataProvider.scanPendingBox.isEmpty, isTrue);
      expect(dataProvider.isSparePartStockPendingVerification('sp-1'), isTrue);
      // Локально списано НЕ было (осталось 10 до ответа сервера).
      expect(dataProvider.sparePartByUuid('sp-1')?.quantity, 10);

      // Эмулируем перезапуск приложения на тех же Hive-боксах.
      final restarted = await testDataProvider();
      GlobalState.dataProvider = restarted;
      expect(restarted.isSparePartStockPendingVerification('sp-1'), isTrue);

      // Возвращаем доступность getSparePart и прогоняем syncSpareParts с пустой дельтой.
      stockOnline = true;
      await restarted.syncSpareParts();

      // Пустая дельта всё равно догнала сверку через getSparePart -> 8, статус снят!
      expect(restarted.sparePartByUuid('sp-1')?.quantity, 8);
      expect(restarted.isSparePartStockPendingVerification('sp-1'), isFalse);
      // Подтверждённый осмотр повторно не отправлялся!
      await restarted.syncScans();
      expect(scanRequests, 1);
    });

    test('Второй независимый расход в очереди учитывается отдельно от первого', () async {
      final secondScan = Scan(
        equipmentUuid: 'eq-2',
        taskUuid: 'task-second',
        resultStatus: 'closed',
        actualConsumptions: jsonEncode([
          {'spare_part_uuid': 'sp-1', 'quantity': 3},
        ]),
        eventId: 'evt-second',
        ownerUuid: 'u-1',
        ownerServer: API.baseUrl,
      );
      await dataProvider.scanBox.put(secondScan.key(), secondScan);
      await dataProvider.applyFreshSparePart(
        SparePart(uuid: 'sp-1', name: 'Подшипник 6205', quantity: 8),
        generation: dataProvider.cacheGeneration,
      );

      final reservations = dataProvider.queuedSparePartReservations();
      expect(dataProvider.sparePartByUuid('sp-1')?.quantity, 8);
      expect(reservations['sp-1'], 3);
    });

    test('refreshPendingSparePartStocks при смене аккаунта запускает сверку для нового аккаунта, не залипая на старом Future', () async {
      final holdAccountA = Completer<void>();
      final accountARequested = Completer<void>();
      var accountBRequested = false;

      handler = (req) async {
        if (req.method == 'GET' && req.uri.path == '/v1/company/spare_parts/sp-1') {
          if (!accountARequested.isCompleted) accountARequested.complete();
          await holdAccountA.future;
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode(_sparePartJson('sp-1', 7)));
          await req.response.close();
          return;
        }
        if (req.method == 'GET' && req.uri.path == '/v1/company/spare_parts/sp-b') {
          accountBRequested = true;
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode(_sparePartJson('sp-b', 4)));
          await req.response.close();
          return;
        }
        req.response.statusCode = 404;
        await req.response.close();
      };

      // Аккаунт A ставит sp-1 на сверку и запускает запрос (подвисает в сети).
      await dataProvider.markSparePartStocksPendingVerification(
        const ['sp-1'],
        generation: dataProvider.cacheGeneration,
      );
      final refreshA = dataProvider.refreshPendingSparePartStocks();
      await accountARequested.future;

      // Переключаемся на аккаунт B, у которого в очереди сверки лежит sp-b.
      await dataProvider.ensureAccountScope('u-2', username: 'walker2');
      GlobalState.authUser = User(username: 'walker2', role: 'user')
        ..uuid = 'u-2'
        ..JWTToken = 'test-token-2';
      await dataProvider.markSparePartStocksPendingVerification(
        const ['sp-b'],
        generation: dataProvider.cacheGeneration,
      );

      // Сверка аккаунта B должна пройти сразу, не дожидаясь и не пропадая из-за A.
      await dataProvider.refreshPendingSparePartStocks();
      expect(accountBRequested, isTrue);
      expect(dataProvider.sparePartByUuid('sp-b')?.quantity, 4);
      expect(dataProvider.isSparePartStockPendingVerification('sp-b'), isFalse);

      // Завершаем зависший запрос аккаунта A — он не должен сломать кэш B.
      holdAccountA.complete();
      await refreshA;
      expect(dataProvider.sparePartByUuid('sp-b')?.quantity, 4);
      expect(dataProvider.sparePartByUuid('sp-1'), isNull);
    });

    test('deleteRejectedScan и deleteMyRejectedScans очищают scan_uncertain_* в stringBox', () async {
      final scan1 = Scan(
        equipmentUuid: 'eq-1',
        taskUuid: 'task-del-1',
        resultStatus: 'closed',
        eventId: 'evt-del-1',
        ownerUuid: 'u-1',
        ownerServer: API.baseUrl,
        lastError: 'inspection_result_conflict',
      );
      final scan2 = Scan(
        equipmentUuid: 'eq-1',
        taskUuid: 'task-del-2',
        resultStatus: 'closed',
        eventId: 'evt-del-2',
        ownerUuid: 'u-1',
        ownerServer: API.baseUrl,
        lastError: 'inspection_result_conflict',
      );
      await dataProvider.scanBox.put(scan1.key(), scan1);
      await dataProvider.scanBox.put(scan2.key(), scan2);
      await dataProvider.markScanOutcomeUncertain(scan1.key());
      await dataProvider.markScanOutcomeUncertain(scan2.key());

      await dataProvider.deleteRejectedScan(scan1.key());
      expect(dataProvider.isScanOutcomeUncertain(scan1.key()), isFalse);
      expect(dataProvider.isScanOutcomeUncertain(scan2.key()), isTrue);

      await dataProvider.deleteMyRejectedScans();
      expect(dataProvider.isScanOutcomeUncertain(scan2.key()), isFalse);
    });
  });
}

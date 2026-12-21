import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/src/data/data_provider.dart';
import 'package:qr_scan_industry/src/data/problem_report_photos.dart';
import 'package:qr_scan_industry/src/exceptions/app_exceptions.dart';
import 'package:qr_scan_industry/src/http/api.dart';
import 'package:qr_scan_industry/src/model/scan.dart';
import 'package:qr_scan_industry/src/model/spare_part.dart';
import 'package:qr_scan_industry/src/model/user.dart';
import 'package:qr_scan_industry/src/qr/inspection_snapshot.dart';
import 'package:qr_scan_industry/src/qr/scan_error_messages.dart';
import 'package:qr_scan_industry/strings.dart';

import 'support/test_data_provider.dart';

/// Минимальный валидный 1x1 PNG (67 байт) для тестов без пережатия.
final Uint8List _samplePng = Uint8List.fromList(const [
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x02, 0x00, 0x00, 0x00, 0x90, 0x77, 0x53,
  0xDE, 0x00, 0x00, 0x00, 0x0C, 0x49, 0x44, 0x41,
  0x54, 0x08, 0xD7, 0x63, 0xF8, 0xCF, 0xC0, 0x00,
  0x00, 0x03, 0x01, 0x01, 0x00, 0x18, 0xDD, 0x8D,
  0xB0, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E,
  0x44, 0xAE, 0x42, 0x60, 0x82,
]);

/// Минимальный JPEG с SOI + EOI.
final Uint8List _sampleJpeg = Uint8List.fromList(const [
  0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46,
  0x49, 0x46, 0x00, 0x01, 0x01, 0x00, 0x00, 0x01,
  0x00, 0x01, 0x00, 0x00, 0xFF, 0xD9,
]);

Future<List<int>> _readBody(HttpRequest req) async {
  final builder = BytesBuilder(copy: false);
  await for (final chunk in req) {
    builder.add(chunk);
  }
  return builder.takeBytes();
}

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
    tempDir = await Directory.systemTemp.createTemp('m1_b15_test_');
    Hive.init(tempDir.path);
    Hive.registerAdapter(UserAdapter(), override: true);
    Hive.registerAdapter(ScanAdapter(), override: true);
    Hive.registerAdapter(SparePartAdapter(), override: true);
    final sparePartsBox = await Hive.openBox<SparePart>('spare_parts');
    await sparePartsBox.put(
      'sp-1',
      SparePart(uuid: 'sp-1', name: 'Подшипник', quantity: 10),
    );
    dataProvider = await testDataProvider();
    GlobalState.dataProvider = dataProvider;
    GlobalState.authUser = User(
      username: 'walker',
      role: 'user',
    )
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

  group('M1: 409 inspection_result_conflict и 412 stale_revision', () {
    test('isScanAlreadyDelivered возвращает false для inspection_result_conflict даже при тексте про закрытый осмотр', () {
      final err = ServerFailureException(
        409,
        'Закрытый осмотр нельзя изменить — нужна сверка',
        errorCode: inspectionResultConflictCode,
      );
      expect(err.isInspectionResultConflict, isTrue);
      expect(isScanAlreadyDelivered(err), isFalse);
      expect(isRetryableScanError(err), isFalse);
      expect(
        scanErrorMessage(err),
        ScanQueueStrings.errorInspectionResultConflict,
      );
      expect(
        isInspectionResultConflictReason(scanErrorMessage(err)),
        isTrue,
      );
    });

    test('412 stale_revision останавливает автоповторы и переводится на русский', () {
      final err = ServerFailureException(
        412,
        'Precondition Failed',
        errorCode: StaleRevisionException.code,
      );
      expect(err.isStaleRevision, isTrue);
      expect(isRetryableScanError(err), isFalse);
      expect(scanErrorMessage(err), ScanQueueStrings.errorStaleRevision);
      expect(isStaleRevisionScanReason(scanErrorMessage(err)), isTrue);
    });

    test('sendScan проверяет непустой uuid и совпадение taskUuid при PATCH', () async {
      final scan = Scan(
        equipmentUuid: 'eq-1',
        taskUuid: 'task-expected',
        resultStatus: 'closed',
        eventId: 'evt-1',
      );

      var replyUuid = 'task-other';
      String? lastMethod;
      String? lastKey;
      handler = (req) async {
        lastMethod = req.method;
        lastKey = req.headers.value('idempotency-key');
        await _readBody(req);
        req.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({'uuid': replyUuid}));
        await req.response.close();
      };

      // 1. Чужой UUID при PATCH -> false (нельзя подтверждать завершение).
      expect(await API().sendScan(scan), isFalse);
      expect(lastMethod, 'PATCH');
      expect(lastKey, 'evt-1');

      // 2. Пустой UUID -> false.
      replyUuid = '';
      expect(await API().sendScan(scan), isFalse);

      // 3. Совпадающий UUID -> true.
      replyUuid = 'task-expected';
      expect(await API().sendScan(scan), isTrue);
    });

    test('sendScan парсит 409 inspection_result_conflict с errorCode', () async {
      final scan = Scan(
        equipmentUuid: 'eq-1',
        taskUuid: 'task-1',
        resultStatus: 'closed',
        eventId: 'evt-conflict',
      );
      handler = (req) async {
        await _readBody(req);
        req.response
          ..statusCode = 409
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({
            'code': 'inspection_result_conflict',
            'detail': 'Закрытый осмотр нельзя изменить',
          }));
        await req.response.close();
      };

      await expectLater(
        API().sendScan(scan),
        throwsA(
          isA<ServerFailureException>()
              .having((e) => e.statusCode, 'statusCode', 409)
              .having((e) => e.isInspectionResultConflict, 'conflict', isTrue),
        ),
      );
    });

    test('getInspectionSnapshot загружает снимок и обрабатывает 401/404', () async {
      final pngSha = sha256.convert(_samplePng).toString();
      handler = (req) async {
        if (req.uri.path.endsWith('/task-1')) {
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'uuid': 'task-1',
              'result_status': 'closed',
              'comment': 'Всё в норме',
              'closed_at': '2026-12-21T09:00:00Z',
              'inspector': {'fullname': 'Иван Петров'},
              'actual_consumptions': [
                {
                  'spare_part': {
                    'uuid': 'sp-1',
                    'name': 'Подшипник',
                    'unit': {'short_name': 'шт'},
                  },
                  'quantity': 2,
                },
              ],
              'photos': [
                {
                  'uuid': 'ph-1',
                  'url': 'https://cdn.test/1.png',
                  'content_sha256': pngSha,
                },
              ],
            }));
          await req.response.close();
          return;
        }
        if (req.uri.path.endsWith('/missing')) {
          req.response
            ..statusCode = 404
            ..write('{"detail": "Not found"}');
          await req.response.close();
          return;
        }
        req.response
          ..statusCode = 401
          ..write('{"detail": "Unauthorized"}');
        await req.response.close();
      };

      final snapshot = await API().getInspectionSnapshot('task-1');
      expect(snapshot, isNotNull);
      expect(snapshot!.inspectorName, 'Иван Петров');
      expect(snapshot.consumptions.single.sparePartUuid, 'sp-1');
      expect(snapshot.consumptions.single.quantity, 2);
      expect(snapshot.photos.single.contentSha256, pngSha);

      expect(await API().getInspectionSnapshot('missing'), isNull);
      await expectLater(
        API().getInspectionSnapshot('unauth'),
        throwsA(isA<AuthExpiredException>()),
      );
    });

    test('compareLocalAndServerInspection точно отличает совпадение, отличие и отсутствие sha256', () {
      final pngSha = sha256.convert(_samplePng).toString();
      final scan = Scan(
        equipmentUuid: 'eq-1',
        taskUuid: 'task-1',
        resultStatus: 'closed',
        comment: '  Проверено  ',
        actualConsumptions: jsonEncode([
          {'spare_part_uuid': 'sp-1', 'quantity': 2.0},
        ]),
        files: [base64Encode(_samplePng)],
      );

      final matching = ServerInspectionSnapshot(
        uuid: 'task-1',
        resultStatus: 'closed',
        comment: 'Проверено',
        consumptions: const [
          ServerInspectionConsumption(
            sparePartUuid: 'sp-1',
            sparePartName: 'Подшипник',
            unitName: 'шт',
            quantity: 2,
          ),
        ],
        photos: [
          ServerInspectionPhoto(
            uuid: 'p1',
            url: 'https://cdn.test/1.png',
            contentSha256: pngSha,
          ),
        ],
      );

      final resMatch = compareLocalAndServerInspection(
        scan: scan,
        localPhotos: [_samplePng],
        server: matching,
      );
      expect(resMatch.isExactMatch, isTrue);
      expect(resMatch.hasKnownDifference, isFalse);

      // Без content_sha256 на старом сервере совпадение не объявляется автоматически.
      final withoutSha = ServerInspectionSnapshot(
        uuid: 'task-1',
        resultStatus: 'closed',
        comment: 'Проверено',
        consumptions: matching.consumptions,
        photos: const [
          ServerInspectionPhoto(uuid: 'p1', url: 'https://cdn.test/1.png'),
        ],
      );
      final resManual = compareLocalAndServerInspection(
        scan: scan,
        localPhotos: [_samplePng],
        server: withoutSha,
      );
      expect(resManual.isExactMatch, isFalse);
      expect(resManual.hasKnownDifference, isFalse);
      expect(resManual.photosMatches, isNull);

      // Отличие комментария и расхода.
      final different = ServerInspectionSnapshot(
        uuid: 'task-1',
        resultStatus: 'closed',
        comment: 'Другой комментарий',
        consumptions: const [],
        photos: matching.photos,
      );
      final resDiff = compareLocalAndServerInspection(
        scan: scan,
        localPhotos: [_samplePng],
        server: different,
      );
      expect(resDiff.isExactMatch, isFalse);
      expect(resDiff.hasKnownDifference, isTrue);
      expect(resDiff.commentMatches, isFalse);
      expect(resDiff.consumptionMatches, isFalse);
      expect(resDiff.photosMatches, isTrue);
    });

    test('syncScans при 409 inspection_result_conflict сохраняет запись и фото, не списывает ЗИП и отправляет следующую запись', () async {
      final conflictScan = Scan(
        equipmentUuid: 'eq-1',
        taskUuid: 'task-conflict',
        resultStatus: 'closed',
        comment: 'Мой результат',
        actualConsumptions: jsonEncode([
          {'spare_part_uuid': 'sp-1', 'quantity': 2},
        ]),
        files: [base64Encode(_samplePng)],
        eventId: 'evt-conflict',
        ownerUuid: 'u-1',
        ownerServer: API.baseUrl,
      );
      final okScan = Scan(
        equipmentUuid: 'eq-2',
        taskUuid: 'task-ok',
        resultStatus: 'closed',
        comment: 'Второй осмотр',
        eventId: 'evt-ok',
        ownerUuid: 'u-1',
        ownerServer: API.baseUrl,
      );
      await dataProvider.scanBox.put(conflictScan.key(), conflictScan);
      await dataProvider.scanBox.put(okScan.key(), okScan);

      handler = (req) async {
        await _readBody(req);
        if (req.uri.path.endsWith('/task-conflict')) {
          req.response
            ..statusCode = 409
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'code': 'inspection_result_conflict',
              'detail': 'Закрытый осмотр нельзя изменить',
            }));
          await req.response.close();
          return;
        }
        if (req.uri.path.endsWith('/task-ok')) {
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'uuid': 'task-ok'}));
          await req.response.close();
          return;
        }
        req.response.statusCode = 404;
        await req.response.close();
      };

      await dataProvider.syncScans();

      // Конфликтная запись осталась в scanBox с фото и понятной причиной;
      // следующая независимая запись уехала; локальный остаток ЗИП не тронут.
      final leftConflict = dataProvider.scanBox.get(conflictScan.key());
      expect(leftConflict, isNotNull);
      expect(leftConflict!.isRejected, isTrue);
      expect(
        leftConflict.lastError,
        ScanQueueStrings.errorInspectionResultConflict,
      );
      expect(leftConflict.files?.length, 1);
      expect(dataProvider.scanBox.get(okScan.key()), isNull);
      expect(dataProvider.sparePartByUuid('sp-1')?.quantity, 10);
    });
  });

  group('B15: сохранность байтов, порядка и 409 idempotency_key_in_progress для фото', () {
    test('uploadPeriodicTaskPhotos передаёт errorCode при 409 idempotency_key_in_progress', () async {
      handler = (req) async {
        expect(req.headers.value('idempotency-key'), 'task-photo-key');
        await _readBody(req);
        req.response
          ..statusCode = 409
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({
            'detail': {
              'code': 'idempotency_key_in_progress',
              'message': 'Request in progress',
            },
          }));
        await req.response.close();
      };

      Object? caught;
      try {
        await API().uploadPeriodicTaskPhotos(
          'task-1',
          [base64Encode(_samplePng)],
          idempotencyKey: 'task-photo-key',
        );
      } catch (e) {
        caught = e;
      }

      expect(caught, isA<ServerFailureException>());
      final failure = caught as ServerFailureException;
      expect(failure.errorCode, idempotencyKeyInProgressCode);
      expect(failure.isTransient, isTrue);
      expect(isRetryableProblemPhotoError(failure), isTrue);
    });

    test('sendScan, uploadPeriodicTaskPhotos и uploadRepairPhotos сохраняют исходные байты, порядок и Idempotency-Key', () async {
      final capturedBodies = <List<int>>[];
      final capturedKeys = <String?>[];

      handler = (req) async {
        capturedBodies.add(await _readBody(req));
        capturedKeys.add(req.headers.value('idempotency-key'));
        if (req.uri.path.contains('/repairs/')) {
          req.response
            ..statusCode = 201
            ..headers.contentType = ContentType.json
            ..write(jsonEncode([
              {'uuid': 'rp-1', 'url': 'https://cdn.test/rp1.png'},
            ]));
          await req.response.close();
          return;
        }
        req.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({'uuid': 'task-1'}));
        await req.response.close();
      };

      final pngB64 = base64Encode(_samplePng);
      final jpegB64 = base64Encode(_sampleJpeg);

      // 1. sendScan с PNG и JPEG в заданном порядке.
      final ok = await API().sendScan(
        Scan(
          equipmentUuid: 'eq-1',
          taskUuid: 'task-1',
          resultStatus: 'closed',
          eventId: 'evt-photos',
          files: [pngB64, jpegB64],
        ),
      );
      expect(ok, isTrue);
      expect(capturedKeys.last, 'evt-photos');
      final scanBody = String.fromCharCodes(capturedBodies.last);
      final idxPng = scanBody.indexOf('filename="image_0.png"');
      final idxJpg = scanBody.indexOf('filename="image_1.jpg"');
      expect(idxPng, greaterThan(-1));
      expect(idxJpg, greaterThan(idxPng));
      expect(_containsSublist(capturedBodies.last, _samplePng), isTrue);
      expect(_containsSublist(capturedBodies.last, _sampleJpeg), isTrue);

      // 2. uploadPeriodicTaskPhotos с PNG и JPEG.
      await API().uploadPeriodicTaskPhotos(
        'task-1',
        [pngB64, jpegB64],
        idempotencyKey: 'pt-photos',
      );
      expect(capturedKeys.last, 'pt-photos');
      final ptBody = String.fromCharCodes(capturedBodies.last);
      expect(ptBody.indexOf('filename="image_0.png"'), greaterThan(-1));
      expect(
        ptBody.indexOf('filename="image_1.jpg"'),
        greaterThan(ptBody.indexOf('filename="image_0.png"')),
      );
      expect(_containsSublist(capturedBodies.last, _samplePng), isTrue);
      expect(_containsSublist(capturedBodies.last, _sampleJpeg), isTrue);

      // 3. uploadRepairPhotos по одному фото с постоянным ключом.
      final uploaded = await API().uploadRepairPhotos(
        'rep-1',
        [pngB64],
        idempotencyKey: 'rep-photo-key',
      );
      expect(uploaded.single.uuid, 'rp-1');
      expect(capturedKeys.last, 'rep-photo-key');
      final repBody = String.fromCharCodes(capturedBodies.last);
      expect(repBody, contains('filename="repair_photo_0.png"'));
      expect(_containsSublist(capturedBodies.last, _samplePng), isTrue);
    });

    test('compareLocalAndServerInspection не считает точным совпадением локальную наработку или битые фото', () {
      const server = ServerInspectionSnapshot(
        uuid: 'task-1',
        resultStatus: 'closed',
        comment: 'Всё проверено',
        consumptions: [],
        photos: [],
      );

      // 1. Есть показания наработки -> не isExactMatch даже при совпадении остальных полей.
      final withUsage = compareLocalAndServerInspection(
        scan: Scan(
          equipmentUuid: 'eq-1',
          taskUuid: 'task-1',
          resultStatus: 'closed',
          comment: 'Всё проверено',
          usageUpdates: jsonEncode([
            {'usage_unit_uuid': 'uu-1', 'value': 125.5},
          ]),
        ),
        localPhotos: const [],
        server: server,
      );
      expect(withUsage.hasUnverifiedUsageUpdates, isTrue);
      expect(withUsage.isExactMatch, isFalse);
      expect(withUsage.hasKnownDifference, isFalse);

      // 2. Пустой JSON-массив наработки -> точное совпадение.
      final emptyUsage = compareLocalAndServerInspection(
        scan: Scan(
          equipmentUuid: 'eq-1',
          taskUuid: 'task-1',
          resultStatus: 'closed',
          comment: 'Всё проверено',
          usageUpdates: '[]',
        ),
        localPhotos: const [],
        server: server,
      );
      expect(emptyUsage.hasUnverifiedUsageUpdates, isFalse);
      expect(emptyUsage.isExactMatch, isTrue);

      // 3. Битое локальное фото против 0 фото на сервере -> photosMatches == false.
      final corruptedVsEmpty = compareLocalAndServerInspection(
        scan: Scan(
          equipmentUuid: 'eq-1',
          taskUuid: 'task-1',
          resultStatus: 'closed',
          comment: 'Всё проверено',
          files: const ['!!!not-valid-base64!!!'],
        ),
        localPhotos: const [],
        server: server,
      );
      expect(corruptedVsEmpty.hasUndecodableLocalPhotos, isTrue);
      expect(corruptedVsEmpty.photosMatches, isFalse);
      expect(corruptedVsEmpty.isExactMatch, isFalse);

      // 4. Битое локальное фото против 1 фото на сервере -> ручная проверка (null).
      final corruptedVsOne = compareLocalAndServerInspection(
        scan: Scan(
          equipmentUuid: 'eq-1',
          taskUuid: 'task-1',
          resultStatus: 'closed',
          comment: 'Всё проверено',
          files: const ['!!!not-valid-base64!!!'],
        ),
        localPhotos: const [],
        server: const ServerInspectionSnapshot(
          uuid: 'task-1',
          resultStatus: 'closed',
          comment: 'Всё проверено',
          photos: [
            ServerInspectionPhoto(
              uuid: 'p-1',
              url: 'https://cdn.test/1.jpg',
              contentSha256: 'abc',
            ),
          ],
        ),
      );
      expect(corruptedVsOne.hasUndecodableLocalPhotos, isTrue);
      expect(corruptedVsOne.photosMatches, isNull);
      expect(corruptedVsOne.isExactMatch, isFalse);
    });
  });
}

bool _containsSublist(List<int> haystack, List<int> needle) {
  if (needle.isEmpty || needle.length > haystack.length) return false;
  for (var i = 0; i <= haystack.length - needle.length; i++) {
    var match = true;
    for (var j = 0; j < needle.length; j++) {
      if (haystack[i + j] != needle[j]) {
        match = false;
        break;
      }
    }
    if (match) return true;
  }
  return false;
}

import 'dart:convert';
import 'dart:io';

import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/settings.dart';
import 'package:qr_scan_industry/src/data/data_provider.dart';
import 'package:qr_scan_industry/src/exceptions/app_exceptions.dart';
import 'package:qr_scan_industry/src/http/api.dart';
import 'package:qr_scan_industry/src/model/pending_repair.dart';
import 'package:qr_scan_industry/src/model/pending_repair_update.dart';
import 'package:qr_scan_industry/src/model/repair.dart';
import 'package:qr_scan_industry/src/model/scan.dart';
import 'package:qr_scan_industry/src/model/user.dart';

import 'support/test_data_provider.dart';

const String _tinyPngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';

String _writeTempPhoto(Directory dir, String name) {
  final file = File('${dir.path}/$name');
  file.writeAsBytesSync(base64Decode(_tinyPngBase64));
  return file.path;
}

Map<String, dynamic> _repairJson({
  required String uuid,
  String status = 'open',
  String comment = 'Комментарий',
}) =>
    {
      'id': 42,
      'uuid': uuid,
      'status': status,
      'equipment': {
        'id': 1,
        'uuid': 'eq-1',
        'name': 'Насос Н-1',
      },
      'started_at': '2026-12-01T08:00:00Z',
      'created_at': '2026-12-01T08:00:00Z',
      'comment': comment,
      'actual_consumptions': const [],
      'photos': const [],
    };

void main() {
  const testOwner = 'user-stage1';

  setUpAll(() {
    dotenv.testLoad(fileInput: 'API_ENDPOINT=http://127.0.0.1:1\n');
    Hive.registerAdapter(UserAdapter(), override: true);
    Hive.registerAdapter(ScanAdapter(), override: true);
    Hive.registerAdapter(RepairAdapter(), override: true);
    Hive.registerAdapter(RepairConsumptionAdapter(), override: true);
    Hive.registerAdapter(RepairPhotoAdapter(), override: true);
    Hive.registerAdapter(RepairNormItemAdapter(), override: true);
    Hive.registerAdapter(PendingRepairAdapter(), override: true);
    Hive.registerAdapter(PendingRepairUpdateAdapter(), override: true);
  });

  group('Этап 1 — офлайн-очереди ремонтов, осмотров и deleteRepairPhoto', () {
    late Directory dir;
    late HttpServer server;
    late String previousBaseUrl;
    var providerOpened = false;

    setUp(() async {
      providerOpened = false;
      dir = await Directory.systemTemp.createTemp('stage1_outbox_');
      Hive.init(dir.path);
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      previousBaseUrl = API.baseUrl;
      API.baseUrl = 'http://127.0.0.1:${server.port}';
      API.retryConnectionNow();
    });

    tearDown(() async {
      await server.close(force: true);
      API.baseUrl = previousBaseUrl;
      API.retryConnectionNow();
      if (providerOpened) {
        GlobalState.authUser = null;
      }
      await Hive.close();
      if (dir.existsSync()) {
        await dir.delete(recursive: true);
      }
    });

    Future<DataProvider> openProvider() async {
      final user = User(username: 'walker', role: 'walker')
        ..uuid = testOwner
        ..JWTToken = 'jwt-$testOwner';
      final userBox = await Hive.openBox<User>('users');
      await userBox.put('auth_user', user);
      final provider = await testDataProvider();
      GlobalState.dataProvider = provider;
      Settings.dataProvider = provider;
      providerOpened = true;
      GlobalState.authUser = user;
      return provider;
    }

    test(
        'удаления фото ремонта выполняются раньше загрузки новых и не ловят '
        'ложный лимит 10 фото', () async {
      var serverPhotosCount = 10;
      final events = <String>[];
      var uploadedSeq = 0;

      server.listen((request) async {
        final path = request.uri.path;
        if (request.method == 'DELETE' && path.contains('/photos/')) {
          final photoUuid = path.split('/').last;
          events.add('DELETE:$photoUuid');
          serverPhotosCount--;
          request.response.statusCode = 204;
          await request.response.close();
          return;
        }
        if (request.method == 'POST' && path.endsWith('/photos')) {
          events.add('POST:photo');
          if (serverPhotosCount >= 10) {
            request.response
              ..statusCode = 400
              ..headers.contentType = ContentType.json
              ..write(jsonEncode({
                'detail':
                    'К ремонту уже прикреплено максимальное число фотографий',
              }));
            await request.response.close();
            return;
          }
          serverPhotosCount++;
          uploadedSeq++;
          request.response
            ..statusCode = 201
            ..headers.contentType = ContentType.json
            ..write(jsonEncode([
              {
                'uuid': 'new-photo-$uploadedSeq',
                'url': 'https://example.com/p$uploadedSeq.jpg',
                'order': serverPhotosCount,
              }
            ]));
          await request.response.close();
          return;
        }
        request.response.statusCode = 404;
        await request.response.close();
      });

      final provider = await openProvider();
      final p1 = _writeTempPhoto(dir, 'new_1.png');
      final p2 = _writeTempPhoto(dir, 'new_2.png');

      final update = PendingRepairUpdate(
        repairUuid: 'rep-10-photos',
        repairId: 42,
        equipmentName: 'Насос Н-1',
        baseStatus: 'open',
        createdAt: DateTime.utc(2026, 12, 20, 10),
        comment: '',
        consumptions: const [],
        submitForReview: false,
        photoPaths: [p1, p2],
        deletedPhotoUuids: const ['old-1', 'old-2'],
        photosOnly: true,
        ownerUuid: testOwner,
        ownerServer: API.baseUrl,
      );
      final updateKey = provider.updateKeyOf(update);
      await provider.pendingRepairUpdateBox.put(updateKey, update);

      final sent = await provider.syncPendingRepairUpdatesFresh();
      expect(sent, 1);
      expect(events, [
        'DELETE:old-1',
        'DELETE:old-2',
        'POST:photo',
        'POST:photo',
      ]);
      expect(serverPhotosCount, 10);
      expect(
        provider.pendingRepairUpdateBox.containsKey(updateKey),
        isFalse,
      );
    });

    test(
        'если удаление фото упало временным 503, загрузка новых фото не '
        'запускается и не ставит ложный photosRejected', () async {
      final events = <String>[];
      server.listen((request) async {
        events.add('${request.method}:${request.uri.path}');
        request.response
          ..statusCode = 503
          ..write('Service Unavailable');
        await request.response.close();
      });

      final provider = await openProvider();
      final p1 = _writeTempPhoto(dir, 'queued_1.png');
      final update = PendingRepairUpdate(
        repairUuid: 'rep-del-503',
        repairId: 42,
        equipmentName: 'Насос Н-1',
        baseStatus: 'open',
        createdAt: DateTime.utc(2026, 12, 20, 10),
        comment: '',
        consumptions: const [],
        submitForReview: false,
        photoPaths: [p1],
        deletedPhotoUuids: const ['old-1'],
        photosOnly: true,
        ownerUuid: testOwner,
        ownerServer: API.baseUrl,
      );
      final updateKey = provider.updateKeyOf(update);
      await provider.pendingRepairUpdateBox.put(updateKey, update);

      await provider.syncPendingRepairUpdatesFresh();

      expect(events, ['DELETE:/v1/repairs/rep-del-503/photos/old-1']);
      final stored = provider.pendingRepairUpdateBox.get(updateKey)!;
      expect(stored.isRejected, isFalse);
      expect(stored.photoErrors, isEmpty);
      expect(stored.photoPaths, [p1]);
      expect(stored.deletedPhotoUuids, ['old-1']);
    });

    test(
        'deleteRepairPhoto типизирует ошибки: 404 «Ремонт не найден» и 400 '
        '«Closed repair» переводят правку в отклонённые, а 404 по фото — успех',
        () async {
      var mode = 'repair_not_found';
      server.listen((request) async {
        if (request.method == 'DELETE') {
          if (mode == 'repair_not_found') {
            request.response
              ..statusCode = 404
              ..headers.contentType = ContentType.json
              ..write(jsonEncode({'detail': 'Repair not found'}));
          } else if (mode == 'closed_repair') {
            request.response
              ..statusCode = 400
              ..headers.contentType = ContentType.json
              ..write(jsonEncode({'detail': 'Closed repair cannot be edited'}));
          } else if (mode == 'photo_not_found') {
            request.response
              ..statusCode = 404
              ..headers.contentType = ContentType.json
              ..write(jsonEncode({'detail': 'Repair photo not found'}));
          }
          await request.response.close();
          return;
        }
        if (request.method == 'GET') {
          request.response
            ..statusCode = 404
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'detail': 'Repair not found'}));
          await request.response.close();
          return;
        }
        request.response.statusCode = 404;
        await request.response.close();
      });

      final provider = await openProvider();

      // 1. 404 «Repair not found» -> сразу isRejected, без вечного цикла.
      final missingUpdate = PendingRepairUpdate(
        repairUuid: 'rep-missing',
        repairId: 10,
        equipmentName: 'Насос Н-1',
        baseStatus: 'open',
        createdAt: DateTime.utc(2026, 12, 20, 10),
        comment: '',
        consumptions: const [],
        submitForReview: false,
        deletedPhotoUuids: const ['p-1'],
        photosOnly: true,
        ownerUuid: testOwner,
        ownerServer: API.baseUrl,
      );
      final missingKey = provider.updateKeyOf(missingUpdate);
      await provider.pendingRepairUpdateBox.put(missingKey, missingUpdate);
      await provider.syncPendingRepairUpdatesFresh();
      final missing = provider.pendingRepairUpdateBox.get(missingKey)!;
      expect(missing.isRejected, isTrue);
      expect(missing.lastError, contains('Ремонт не найден'));
      await provider.pendingRepairUpdateBox.delete(missingKey);

      // 2. 400 «Closed repair cannot be edited» -> isRejected.
      mode = 'closed_repair';
      final closedUpdate = PendingRepairUpdate(
        repairUuid: 'rep-closed',
        repairId: 11,
        equipmentName: 'Насос Н-1',
        baseStatus: 'open',
        createdAt: DateTime.utc(2026, 12, 20, 10),
        comment: '',
        consumptions: const [],
        submitForReview: false,
        deletedPhotoUuids: const ['p-2'],
        photosOnly: true,
        ownerUuid: testOwner,
        ownerServer: API.baseUrl,
      );
      final closedKey = provider.updateKeyOf(closedUpdate);
      await provider.pendingRepairUpdateBox.put(closedKey, closedUpdate);
      await provider.syncPendingRepairUpdatesFresh();
      final closed = provider.pendingRepairUpdateBox.get(closedKey)!;
      expect(closed.isRejected, isTrue);
      expect(closed.lastError, contains('Ремонт закрыт'));
      await provider.pendingRepairUpdateBox.delete(closedKey);

      // 3. 404 «Repair photo not found» -> успех, запись снимается.
      mode = 'photo_not_found';
      final photoGoneUpdate = PendingRepairUpdate(
        repairUuid: 'rep-photo-gone',
        repairId: 12,
        equipmentName: 'Насос Н-1',
        baseStatus: 'open',
        createdAt: DateTime.utc(2026, 12, 20, 10),
        comment: '',
        consumptions: const [],
        submitForReview: false,
        deletedPhotoUuids: const ['p-gone'],
        photosOnly: true,
        ownerUuid: testOwner,
        ownerServer: API.baseUrl,
      );
      final photoGoneKey = provider.updateKeyOf(photoGoneUpdate);
      await provider.pendingRepairUpdateBox.put(photoGoneKey, photoGoneUpdate);
      final sent = await provider.syncPendingRepairUpdatesFresh();
      expect(sent, 1);
      expect(
        provider.pendingRepairUpdateBox.containsKey(photoGoneKey),
        isFalse,
      );
    });

    test('claimRepair и deleteRepairPhoto бросают типизированные исключения',
        () async {
      var mode = 'taken';
      server.listen((request) async {
        if (mode == 'taken') {
          request.response
            ..statusCode = 409
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'code': 'already_taken',
              'detail': 'Ремонт уже взял другой исполнитель',
            }));
        } else if (mode == '503') {
          request.response
            ..statusCode = 503
            ..write('Service Unavailable');
        }
        await request.response.close();
      });

      await openProvider();

      await expectLater(
        API().claimRepair('rep-1', testOwner),
        throwsA(
          isA<AccessDeniedException>()
              .having((e) => e.isTakenByOther, 'isTakenByOther', isTrue),
        ),
      );

      mode = '503';
      await expectLater(
        API().deleteRepairPhoto('rep-1', 'photo-1'),
        throwsA(
          isA<ServerFailureException>()
              .having((e) => e.isTransient, 'isTransient', isTrue),
        ),
      );
    });

    test(
        'syncScans не эскалирует 502, но эскалирует устойчивую 500 за >= 30 '
        'минут и разблокирует порядок наработки по оборудованию', () async {
      var statusCode = 502;
      server.listen((request) async {
        await request.drain<void>();
        if (statusCode != 200) {
          request.response
            ..statusCode = statusCode
            ..write('Server Error');
          await request.response.close();
          return;
        }
        request.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({'uuid': 'insp-1'}));
        await request.response.close();
      });

      final provider = await openProvider();
      var fakeNow = DateTime.utc(2026, 12, 20, 10, 0);
      provider.outboxClock = () => fakeNow;

      final scan = Scan(
        resultStatus: 'closed',
        equipmentUuid: 'eq-1',
        comment: 'ТО со счётчиком',
        createdAt: '2026-12-20T09:00:00Z',
        usageUpdates: jsonEncode([
          {'usage_parameter_uuid': 'p-1', 'current_value': '150.00'},
        ]),
        ownerUuid: testOwner,
        ownerServer: API.baseUrl,
      );
      await provider.scanBox.put(scan.key(), scan);

      // 1. 502 деплоя не эскалирует скан, даже за 60 минут.
      for (var i = 0; i < 6; i++) {
        await provider.syncScansFresh(requeuePendingNow: true);
        fakeNow = fakeNow.add(const Duration(minutes: 10));
        expect(provider.rejectedScansCount.value, 0);
      }
      expect(
        provider.isUsageOrderBlocked(
          (equipmentUuid: 'eq-1', createdAt: '2026-12-20T10:00:00Z'),
          exceptKey: 'later-usage',
        ),
        isTrue,
      );

      // 2. 5 попыток 500 быстрее 30 минут не эскалируют скан.
      statusCode = 500;
      for (var i = 0; i < DataProvider.maxConsecutiveOutboxFailures; i++) {
        await provider.syncScansFresh(requeuePendingNow: true);
        fakeNow = fakeNow.add(const Duration(minutes: 2));
        expect(provider.rejectedScansCount.value, 0);
      }

      // 3. Спустя >= 30 минут следующая 500 эскалирует скан и снимает блок.
      fakeNow = fakeNow.add(const Duration(minutes: 25));
      await provider.syncScansFresh(requeuePendingNow: true);

      final escalated = provider.scanBox.get(scan.key())!;
      expect(escalated.isRejected, isTrue);
      expect(provider.scanPendingBox.containsKey(scan.key()), isFalse);
      expect(provider.rejectedScansCount.value, 1);
      expect(
        provider.isUsageOrderBlocked(
          (equipmentUuid: 'eq-1', createdAt: '2026-12-20T10:00:00Z'),
          exceptKey: 'later-usage',
        ),
        isFalse,
      );

      // 4. Ручной повтор после починки сервера доставляет скан.
      statusCode = 200;
      final outcome = await provider.retryRejectedScan(scan.key());
      expect(outcome, ScanRetryOutcome.delivered);
      expect(provider.scanBox.containsKey(scan.key()), isFalse);
      expect(provider.rejectedScansCount.value, 0);
    });

    test(
        'syncScans эскалирует повторяющийся битый 200-ответ без uuid после >= 5 '
        'попыток и >= 30 минут', () async {
      server.listen((request) async {
        await request.drain<void>();
        request.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write('not-valid-json');
        await request.response.close();
      });

      final provider = await openProvider();
      var fakeNow = DateTime.utc(2026, 12, 20, 10, 0);
      provider.outboxClock = () => fakeNow;

      final scan = Scan(
        resultStatus: 'closed',
        equipmentUuid: 'eq-1',
        comment: 'Проверка ответа',
        createdAt: '2026-12-20T09:00:00Z',
        ownerUuid: testOwner,
        ownerServer: API.baseUrl,
      );
      await provider.scanBox.put(scan.key(), scan);

      for (var i = 0; i < DataProvider.maxConsecutiveOutboxFailures - 1; i++) {
        await provider.syncScansFresh(requeuePendingNow: true);
        fakeNow = fakeNow.add(const Duration(minutes: 5));
        expect(provider.rejectedScansCount.value, 0);
      }
      fakeNow = fakeNow.add(const Duration(minutes: 15));
      await provider.syncScansFresh(requeuePendingNow: true);

      expect(provider.scanBox.get(scan.key())?.isRejected, isTrue);
      expect(provider.rejectedScansCount.value, 1);
    });

    test(
        'syncPendingRepairs и syncPendingRepairUpdates не эскалируют 502, но '
        'эскалируют устойчивую 500 за >= 30 минут', () async {
      var statusCode = 502;
      server.listen((request) async {
        await request.drain<void>();
        if (statusCode != 200) {
          request.response
            ..statusCode = statusCode
            ..write('Server Error');
          await request.response.close();
          return;
        }
        request.response
          ..statusCode = request.method == 'POST' ? 201 : 200
          ..headers.contentType = ContentType.json
          ..write(jsonEncode(_repairJson(uuid: 'rep-ok')));
        await request.response.close();
      });

      final provider = await openProvider();
      var fakeNow = DateTime.utc(2026, 12, 20, 10, 0);
      provider.outboxClock = () => fakeNow;

      final draft = PendingRepair.create(
        equipmentUuid: 'eq-1',
        equipmentName: 'Насос Н-1',
        startedAt: DateTime.utc(2026, 12, 20, 9),
        comment: 'Тест 500 черновика',
      ).freezeCreate()
        ..ownerUuid = testOwner
        ..ownerServer = API.baseUrl;
      await provider.pendingRepairBox.put(draft.localId, draft);

      final update = PendingRepairUpdate(
        repairUuid: 'rep-ok',
        repairId: 42,
        equipmentName: 'Насос Н-1',
        baseStatus: 'open',
        createdAt: DateTime.utc(2026, 12, 20, 9),
        comment: 'Тест 500 правки',
        consumptions: const [],
        submitForReview: false,
        ownerUuid: testOwner,
        ownerServer: API.baseUrl,
      );
      final updateKey = provider.updateKeyOf(update);
      await provider.pendingRepairUpdateBox.put(updateKey, update);

      // 502 не эскалирует ни черновик, ни правку.
      for (var i = 0; i < 6; i++) {
        await provider.syncPendingRepairsFresh();
        await provider.syncPendingRepairUpdatesFresh();
        fakeNow = fakeNow.add(const Duration(minutes: 10));
      }
      expect(provider.pendingRepairBox.get(draft.localId)!.isRejected, isFalse);
      expect(provider.pendingRepairUpdateBox.get(updateKey)!.isRejected, isFalse);

      // 500: 5 попыток за короткое окно -> ещё не отклонённые; спустя >= 30 мин -> да.
      statusCode = 500;
      for (var i = 0; i < DataProvider.maxConsecutiveOutboxFailures; i++) {
        await provider.syncPendingRepairsFresh();
        await provider.syncPendingRepairUpdatesFresh();
        fakeNow = fakeNow.add(const Duration(minutes: 2));
      }
      expect(provider.pendingRepairBox.get(draft.localId)!.isRejected, isFalse);
      expect(provider.pendingRepairUpdateBox.get(updateKey)!.isRejected, isFalse);

      fakeNow = fakeNow.add(const Duration(minutes: 25));
      await provider.syncPendingRepairsFresh();
      await provider.syncPendingRepairUpdatesFresh();

      expect(provider.pendingRepairBox.get(draft.localId)!.isRejected, isTrue);
      expect(provider.pendingRepairUpdateBox.get(updateKey)!.isRejected, isTrue);

      // Ручной повтор после восстановления сервера доставляет оба.
      statusCode = 200;
      await provider.retryPendingRepair(draft.localId);
      await provider.retryPendingRepairUpdate('rep-ok');
      expect(provider.pendingRepairBox.containsKey(draft.localId), isFalse);
      expect(provider.pendingRepairUpdateBox.containsKey(updateKey), isFalse);
    });
  });
}

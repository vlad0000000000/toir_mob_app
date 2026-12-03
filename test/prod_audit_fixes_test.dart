import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/src/data/cache_box_opener.dart';
import 'package:qr_scan_industry/src/data/data_provider.dart';
import 'package:qr_scan_industry/src/data/problem_report_photos.dart';
import 'package:qr_scan_industry/src/data/sync_report.dart';
import 'package:qr_scan_industry/src/exceptions/app_exceptions.dart';
import 'package:qr_scan_industry/src/http/api.dart';
import 'package:qr_scan_industry/src/model/pending_repair.dart';
import 'package:qr_scan_industry/src/model/periodic_task_request.dart';
import 'package:qr_scan_industry/src/model/repair.dart';
import 'package:qr_scan_industry/src/model/scan.dart';
import 'package:qr_scan_industry/src/model/usage_update.dart';
import 'package:qr_scan_industry/src/model/user.dart';
import 'package:qr_scan_industry/src/qr/scan_error_messages.dart';
import 'package:qr_scan_industry/src/repairs/repair_error_messages.dart';
import 'package:qr_scan_industry/strings.dart';

import 'support/test_data_provider.dart';

class _PartialItem {
  const _PartialItem(this.name);
  final String name;
}

class _PartialItemAdapter extends TypeAdapter<_PartialItem> {
  @override
  final int typeId = 201;

  @override
  _PartialItem read(BinaryReader reader) {
    final name = reader.readString();
    if (name.startsWith('broken')) {
      throw const FormatException('corrupt record');
    }
    return _PartialItem(name);
  }

  @override
  void write(BinaryWriter writer, _PartialItem obj) =>
      writer.writeString(obj.name);
}

Future<T> _ignoringOrphanedHiveErrors<T>(Future<T> Function() body) {
  final completer = Completer<T>();
  runZonedGuarded(() async {
    try {
      completer.complete(await body());
    } catch (error, stack) {
      completer.completeError(error, stack);
    }
  }, (error, stack) {});
  return completer.future;
}

void main() {
  group('Исправления аудита мобильного клиента', () {
    late Directory dir;
    late HttpServer server;
    late String previousBaseUrl;
    var providerOpened = false;

    setUpAll(() {
      Hive.registerAdapter(UserAdapter(), override: true);
      Hive.registerAdapter(ScanAdapter(), override: true);
      Hive.registerAdapter(UsageUpdateAdapter(), override: true);
      Hive.registerAdapter(PeriodicTaskRequestAdapter(), override: true);
      Hive.registerAdapter(RepairAdapter(), override: true);
      Hive.registerAdapter(RepairConsumptionAdapter(), override: true);
      Hive.registerAdapter(RepairPhotoAdapter(), override: true);
      Hive.registerAdapter(PendingRepairAdapter(), override: true);
      Hive.registerAdapter(_PartialItemAdapter(), override: true);
    });

    setUp(() async {
      providerOpened = false;
      dir = await Directory.systemTemp.createTemp('prod_audit_fixes_');
      Hive.init(dir.path);
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      dotenv.testLoad(
        fileInput: 'API_ENDPOINT=http://127.0.0.1:${server.port}',
      );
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

    Future<DataProvider> openProvider({String userUuid = testOwner}) async {
      final user = User(username: 'walker-$userUuid', role: 'walker')
        ..uuid = userUuid
        ..JWTToken = 'jwt-$userUuid';
      final userBox = await Hive.openBox<User>('users');
      await userBox.put('auth_user', user);
      final provider = await testDataProvider();
      GlobalState.dataProvider = provider;
      providerOpened = true;
      GlobalState.authUser = user;
      return provider;
    }

    test('openGlobalBox спасает читаемые записи и не роняет старт на битом боксе',
        () async {
      final raw = await Hive.openBox<_PartialItem>('partial_global');
      await raw.put('good', const _PartialItem('ok'));
      await raw.put('bad', const _PartialItem('broken-entry'));
      await raw.close();

      final result = await _ignoringOrphanedHiveErrors(
        () => openGlobalBox<_PartialItem>('partial_global'),
      );
      expect(result.repaired, isTrue);
      expect(result.droppedRecords, 1);
      expect(result.box.get('good')?.name, 'ok');
      expect(result.box.containsKey('bad'), isFalse);

      // Полностью повреждённый файл тоже открывается без исключения.
      final corruptFile = File('${dir.path}/corrupt_global.hive');
      await corruptFile.writeAsBytes(List<int>.filled(64, 0xFF));
      final recovered = await openGlobalBox<String>('corrupt_global');
      expect(recovered.box.isOpen, isTrue);
      await recovered.box.put('k', 'v');
      expect(recovered.box.get('k'), 'v');
    });

    test('isProblemReportRejected считает FormatException отказом', () {
      expect(
        isProblemReportRejected(const FormatException('Unexpected HTML')),
        isTrue,
      );
    });

    test(
        '502/503 деплоя не эскалируют scanUsageBox, а 500 эскалируется '
        'только после >= 5 попыток И >= 30 минут и разблокирует порядок',
        () async {
      var statusCode = 502;
      server.listen((request) async {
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
          ..write('{"uuid":"param-1"}');
        await request.response.close();
      });

      final provider = await openProvider();
      var fakeNow = DateTime.utc(2026, 12, 3, 10, 0);
      provider.outboxClock = () => fakeNow;

      final usage = UsageUpdate(
        usageParameterUuid: 'param-1',
        usageParameterValue: 150,
        equipmentUuid: 'eq-1',
        createdAt: '2026-12-01T10:00:00Z',
        ownerUuid: testOwner,
        ownerServer: API.baseUrl,
      );
      await provider.scanUsageBox.put(usage.key(), usage);

      // 1. Временные 502/503 при деплое никогда не эскалируются — даже за час.
      for (var i = 0; i < 6; i++) {
        await provider.syncUsageScansFresh();
        fakeNow = fakeNow.add(const Duration(minutes: 10));
        expect(provider.scanUsageBox.get(usage.key())!.isRejected, isFalse);
      }
      expect(
        provider.isUsageOrderBlocked(
          (equipmentUuid: 'eq-1', createdAt: '2026-12-01T11:00:00Z'),
          exceptKey: 'later',
        ),
        isTrue,
      );

      // 2. Пять 500 за короткое время (< 30 минут) тоже не эскалируются.
      statusCode = 500;
      for (var i = 0; i < DataProvider.maxConsecutiveOutboxFailures; i++) {
        await provider.syncUsageScansFresh();
        fakeNow = fakeNow.add(const Duration(minutes: 2));
        expect(provider.scanUsageBox.get(usage.key())!.isRejected, isFalse);
      }

      // 3. Спустя >= 30 минут с первой 500 следующая 500 эскалирует запись.
      fakeNow = fakeNow.add(const Duration(minutes: 25));
      await provider.syncUsageScansFresh();
      final escalated = provider.scanUsageBox.get(usage.key())!;
      expect(escalated.isRejected, isTrue);
      expect(provider.rejectedUsageCount.value, 1);
      expect(
        provider.isUsageOrderBlocked(
          (equipmentUuid: 'eq-1', createdAt: '2026-12-01T11:00:00Z'),
          exceptKey: 'later',
        ),
        isFalse,
      );

      // Ручной повтор сбрасывает отказ и доставляет, когда сервер ожил.
      statusCode = 200;
      await provider.retryRejectedUsage(usage.key());
      await provider.syncUsageScansFresh();
      expect(provider.scanUsageBox.containsKey(usage.key()), isFalse);
      expect(provider.rejectedUsageCount.value, 0);
    });

    test(
        '502 деплоя не эскалирует periodicTaskBox, а устойчивая 500 за >= 30 '
        'минут эскалирует заявку в отклонённые', () async {
      var statusCode = 502;
      server.listen((request) async {
        request.response
          ..statusCode = statusCode
          ..write('Error');
        await request.response.close();
      });

      final provider = await openProvider();
      var fakeNow = DateTime.utc(2026, 12, 3, 10, 0);
      provider.outboxClock = () => fakeNow;

      final req = PeriodicTaskRequest(
        equipmentUuid: 'eq-1',
        title: 'Проблема',
        description: 'Течь масла',
        periodicityRule: 'once',
        nextDueAt: '2026-12-01T10:00:00Z',
        params: const {},
        photos: const [],
        ownerUuid: testOwner,
        ownerServer: API.baseUrl,
      );
      await provider.periodicTaskBox.put(req.key(), req);

      // 502 не эскалирует заявку, даже при >= 5 попытках за > 30 минут.
      for (var i = 0; i < 6; i++) {
        await provider.syncPeriodicTasksFresh(requeuePendingNow: true);
        fakeNow = fakeNow.add(const Duration(minutes: 10));
      }
      expect(provider.rejectedProblemReportsCount.value, 0);

      // 500: 5 попыток за 8 минут не эскалируют, затем спустя >= 30 минут — да.
      statusCode = 500;
      for (var i = 0; i < DataProvider.maxConsecutiveOutboxFailures; i++) {
        await provider.syncPeriodicTasksFresh(requeuePendingNow: true);
        fakeNow = fakeNow.add(const Duration(minutes: 2));
      }
      expect(provider.rejectedProblemReportsCount.value, 0);

      fakeNow = fakeNow.add(const Duration(minutes: 25));
      await provider.syncPeriodicTasksFresh(requeuePendingNow: true);

      final stored = provider.periodicTaskBox.get(req.key())!;
      expect(stored.isRejected, isTrue);
      expect(provider.rejectedProblemReportsCount.value, 1);
      expect(provider.periodicTaskPendingBox.containsKey(req.key()), isFalse);
    });

    test(
        'resendScanWithoutUsage убирает usageUpdates и отправляет сам осмотр '
        'с сохранением комментария и eventId', () async {
      var receivedBody = '';
      var receivedRequests = 0;
      server.listen((request) async {
        receivedRequests++;
        receivedBody = await utf8.decoder.bind(request).join();
        request.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write('{"uuid":"insp-1"}');
        await request.response.close();
      });

      final provider = await openProvider();

      final scan = Scan(
        equipmentUuid: 'eq-1',
        taskUuid: 'task-1',
        periodicTaskUuid: 'pt-1',
        resultStatus: 'completed',
        comment: 'Выполнено ТО',
        usageUpdates:
            '[{"usage_parameter_uuid":"p-1","current_value":"10.00"}]',
        lastError: 'Cannot decrease current_value',
        eventId: 'evt-keep-1',
        storageKey: 'scan-key-1',
        ownerUuid: testOwner,
        ownerServer: API.baseUrl,
      );
      expect(isUsageRefusalReason(scan.lastError), isTrue);
      await provider.scanBox.put(scan.key(), scan);
      provider.refreshRejectedScansCount();
      expect(provider.rejectedScansCount.value, 1);

      await provider.resendScanWithoutUsage(scan.key());

      expect(receivedRequests, 1);
      expect(receivedBody, isNot(contains('usage_updates')));
      expect(receivedBody, contains('Выполнено ТО'));
      expect(provider.scanBox.containsKey(scan.key()), isFalse);
      expect(provider.rejectedScansCount.value, 0);
    });

    test(
        '422 на инкрементальной синхронизации ремонтов откатывается на полный '
        'проход, а сбой ремонтов выставляет repairsSyncFailed', () async {
      var incrementalRejectedCount = 0;
      var fullCount = 0;
      var failAllRepairs = false;

      server.listen((request) async {
        final path = request.uri.path;
        if (path == '/v1/repairs/') {
          if (failAllRepairs) {
            request.response
              ..statusCode = 500
              ..write('Server Error');
            await request.response.close();
            return;
          }
          final hasStatuses =
              request.uri.queryParametersAll.containsKey('status');
          if (!hasStatuses &&
              request.uri.queryParameters.containsKey('updated_since')) {
            incrementalRejectedCount++;
            request.response
              ..statusCode = 422
              ..write('{"detail":"Invalid sync window"}');
            await request.response.close();
            return;
          }
          fullCount++;
          request.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'items': [
                {
                  'id': 1,
                  'uuid': 'rep-1',
                  'equipment_uuid': 'eq-1',
                  'equipment_name': 'Насос 1',
                  'status': 'open',
                  'started_at': '2026-12-01T10:00:00Z',
                  'created_at': '2026-12-01T10:00:00Z',
                }
              ],
              'deleted': [],
              'sync_until': '2026-12-03T12:00:00Z',
            }));
          await request.response.close();
          return;
        }
        request.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write('[]');
        await request.response.close();
      });

      final provider = await openProvider();

      // 1-й проход: полный, наполняет repairBox и устанавливает `_repairsCursor`.
      await provider.syncMyRepairs();
      expect(fullCount, 1);
      expect(provider.repairsSyncFailed, isFalse);
      expect(provider.repairBox.containsKey('rep-1'), isTrue);

      // 2-й проход: инкрементальный получает 422 -> откатывается на полный.
      await provider.syncMyRepairs();
      expect(incrementalRejectedCount, 1);
      expect(fullCount, 2);
      expect(provider.repairsSyncFailed, isFalse);

      // 3-й проход: сервер возвращает 500 -> фиксируется `repairsSyncFailed`.
      failAllRepairs = true;
      await provider.syncMyRepairs();
      expect(provider.repairsSyncFailed, isTrue);
    });

    test(
        'deleteRejectedUsage проверяет владельца, удаляет свой связанный '
        'осмотр и освобождает отметку закрытой задачи', () async {
      final provider = await openProvider();

      final foreignUsage = UsageUpdate(
        usageParameterUuid: 'param-foreign',
        usageParameterValue: 50,
        equipmentUuid: 'eq-1',
        createdAt: '2026-12-01T10:00:00Z',
        lastError: 'Cannot decrease current_value',
        ownerUuid: 'user-other',
        ownerServer: API.baseUrl,
      );
      await provider.scanUsageBox.put(foreignUsage.key(), foreignUsage);

      // Чужую наработку удалить нельзя.
      await provider.deleteRejectedUsage(foreignUsage.key());
      expect(provider.scanUsageBox.containsKey(foreignUsage.key()), isTrue);

      // Своя наработка + связанный осмотр по задаче + отметка «закрыл я».
      final ownUsage = UsageUpdate(
        usageParameterUuid: 'param-own',
        usageParameterValue: 50,
        equipmentUuid: 'eq-1',
        createdAt: '2026-12-01T10:05:00Z',
        lastError: 'Cannot decrease current_value',
        ownerUuid: testOwner,
        ownerServer: API.baseUrl,
      );
      await provider.scanUsageBox.put(ownUsage.key(), ownUsage);
      final linkedScan = Scan(
        equipmentUuid: 'eq-1',
        taskUuid: 'task-linked-1',
        resultStatus: 'completed',
        usageKeys: [ownUsage.key()],
        storageKey: 'scan-linked-1',
        ownerUuid: testOwner,
        ownerServer: API.baseUrl,
      );
      await provider.scanBox.put(linkedScan.key(), linkedScan);
      await provider.scanPendingBox.put(linkedScan.key(), linkedScan);
      await provider.stringBox.put('scan_pending_${linkedScan.key()}', '12345');
      await provider.markTaskClosedLocally('task-linked-1');
      expect(provider.isTaskClosedLocally('task-linked-1'), isTrue);

      await provider.deleteRejectedUsage(ownUsage.key());

      expect(provider.scanUsageBox.containsKey(ownUsage.key()), isFalse);
      expect(provider.scanBox.containsKey(linkedScan.key()), isFalse);
      expect(provider.scanPendingBox.containsKey(linkedScan.key()), isFalse);
      expect(
        provider.stringBox.containsKey('scan_pending_${linkedScan.key()}'),
        isFalse,
      );
      expect(provider.isTaskClosedLocally('task-linked-1'), isFalse);
    });

    test('SyncReport проставляет opensProblemReports для отклонённых заявок',
        () {
      const report = SyncReport(
        problemReportReasons: [ProblemReportStrings.rejectedNoRights],
      );
      expect(report.troubles, hasLength(1));
      expect(report.troubles.single.opensProblemReports, isTrue);
      expect(report.troubles.single.rejected, isTrue);
    });

    test('draftForRepair возвращает привязанный черновик с serverUuid',
        () async {
      final provider = await openProvider();

      final draft = PendingRepair(
        localId: 'draft-1',
        equipmentUuid: 'eq-1',
        equipmentName: 'Насос 1',
        startedAt: DateTime.utc(2026, 12, 1),
        createdAt: DateTime.utc(2026, 12, 1),
        serverUuid: 'repair-srv-1',
        lastError: 'Фото не принято',
        ownerUuid: testOwner,
        ownerServer: API.baseUrl,
      );
      await provider.pendingRepairBox.put(draft.localId, draft);

      final found = provider.draftForRepair('repair-srv-1');
      expect(found, isNotNull);
      expect(found!.localId, 'draft-1');
      expect(found.isRejected, isTrue);
    });

    test(
        'repairErrorMessage переводит 400/502 ответы загрузки фото ремонта из '
        'бэкенда 8ad882f', () {
      final invalidBatch = ServerFailureException(
        400,
        'No valid repair photos were provided',
      );
      expect(isPhotoRejectedByServer(invalidBatch), isTrue);
      expect(
        repairErrorMessage(invalidBatch),
        PhotoUploadRejectedException.defaultMessage,
      );

      final storageFailed = ServerFailureException(
        502,
        'No repair photos could be saved',
      );
      expect(isRetryableRepairError(storageFailed), isTrue);
      expect(
        repairErrorMessage(storageFailed),
        'Не удалось сохранить фотографии на сервере. Повторим позже.',
      );
    });
  });
}

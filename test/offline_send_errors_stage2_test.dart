import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/settings.dart';
import 'package:qr_scan_industry/src/data/data_provider.dart';
import 'package:qr_scan_industry/src/data/problem_report_photos.dart';
import 'package:qr_scan_industry/src/exceptions/app_exceptions.dart';
import 'package:qr_scan_industry/src/http/api.dart';
import 'package:qr_scan_industry/src/model/inventory_record.dart';
import 'package:qr_scan_industry/src/model/pending_repair.dart';
import 'package:qr_scan_industry/src/model/pending_repair_update.dart';
import 'package:qr_scan_industry/src/model/periodic_task_request.dart';
import 'package:qr_scan_industry/src/model/repair.dart';
import 'package:qr_scan_industry/src/model/repair_conflict.dart';
import 'package:qr_scan_industry/src/model/scan.dart';
import 'package:qr_scan_industry/src/model/usage_update.dart';
import 'package:qr_scan_industry/src/model/user.dart';
import 'package:qr_scan_industry/src/qr/scan_error_messages.dart';
import 'package:qr_scan_industry/src/repairs/repair_error_messages.dart';
import 'package:qr_scan_industry/src/utils/photo_validation.dart';
import 'package:qr_scan_industry/strings.dart';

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
  String? consumptionNormUuid,
  String? componentUuid,
}) =>
    {
      'id': 88,
      'uuid': uuid,
      'status': 'open',
      'equipment': {
        'id': 1,
        'uuid': 'eq-1',
        'name': 'Насос Н-1',
      },
      'consumption_norm_uuid': consumptionNormUuid,
      'target_component_uuid': componentUuid,
      'started_at': '2026-12-01T08:00:00Z',
      'created_at': '2026-12-01T08:00:00Z',
      'comment': 'Замена уплотнения',
      'actual_consumptions': const [],
      'photos': const [],
    };

void main() {
  const owner = 'user-stage2';

  setUpAll(() {
    dotenv.testLoad(fileInput: 'API_ENDPOINT=http://127.0.0.1:1\n');
    Hive.registerAdapter(UserAdapter(), override: true);
    Hive.registerAdapter(ScanAdapter(), override: true);
    Hive.registerAdapter(UsageUpdateAdapter(), override: true);
    Hive.registerAdapter(PeriodicTaskRequestAdapter(), override: true);
    Hive.registerAdapter(UsageParameterAdapter(), override: true);
    Hive.registerAdapter(RepairAdapter(), override: true);
    Hive.registerAdapter(RepairConsumptionAdapter(), override: true);
    Hive.registerAdapter(RepairPhotoAdapter(), override: true);
    Hive.registerAdapter(RepairNormItemAdapter(), override: true);
    Hive.registerAdapter(PendingRepairAdapter(), override: true);
    Hive.registerAdapter(PendingRepairUpdateAdapter(), override: true);
  });

  group('Этап 2 — чистые проверки валидации, MIME и классификации ошибок', () {
    test('UsageParameter.validate учитывает queued minValue при prohibitDecrease',
        () {
      final param = UsageParameter(
        id: 1,
        uuid: 'up-1',
        unitType: 'hours',
        currentValue: 100,
        prohibitDecrease: true,
        createMaintenanceTasks: false,
        lastMaintenanceValue: null,
        maintenanceInterval: null,
        nextMaintenanceValue: null,
      );

      expect(param.validate('115', minValue: 120), contains('120'));
      expect(param.validate('120', minValue: 120), isNotNull);
      expect(
        param.validate('120', allowCurrentValue: true, minValue: 120),
        isNull,
      );
      expect(param.validate('120.5', minValue: 120), isNull);

      final decreasable = UsageParameter(
        id: 2,
        uuid: 'up-2',
        unitType: 'hours',
        currentValue: 100,
        prohibitDecrease: false,
        createMaintenanceTasks: false,
        lastMaintenanceValue: null,
        maintenanceInterval: null,
        nextMaintenanceValue: null,
      );
      expect(decreasable.validate('80', minValue: 120), isNull);
    });

    test('detectPhotoMediaType распознаёт JPEG/PNG/WebP/GIF/BMP/HEIC/AVIF', () {
      expect(
        detectPhotoMediaType(Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0])),
        (subtype: 'jpeg', extension: 'jpg'),
      );
      expect(
        detectPhotoMediaType(base64Decode(_tinyPngBase64)),
        (subtype: 'png', extension: 'png'),
      );
      expect(
        detectPhotoMediaType(Uint8List.fromList([
          0x52, 0x49, 0x46, 0x46, 0, 0, 0, 0, 0x57, 0x45, 0x42, 0x50,
        ])),
        (subtype: 'webp', extension: 'webp'),
      );
      expect(
        detectPhotoMediaType(Uint8List.fromList([
          0x47, 0x49, 0x46, 0x38, 0x39, 0x61,
        ])),
        (subtype: 'gif', extension: 'gif'),
      );
      expect(
        detectPhotoMediaType(Uint8List.fromList([
          0, 0, 0, 0x18, 0x66, 0x74, 0x79, 0x70, ...'heic'.codeUnits,
        ])),
        (subtype: 'heic', extension: 'heic'),
      );
      expect(
        detectPhotoMediaType(Uint8List.fromList([
          0, 0, 0, 0x18, 0x66, 0x74, 0x79, 0x70, ...'avif'.codeUnits,
        ])),
        (subtype: 'avif', extension: 'avif'),
      );
    });

    test('переводы file_validation.py и isPhotoRefusalReason покрывают все отказы',
        () {
      expect(
        scanErrorMessage(
          ServerFailureException(400, 'File a.jpg too large. Maximum size is 10MB'),
        ),
        ScanQueueStrings.errorPhotoTooLarge,
      );
      expect(
        scanErrorMessage(
          ServerFailureException(400, 'File doc.txt must be an image'),
        ),
        ScanQueueStrings.errorPhotoInvalidFormat,
      );
      expect(
        scanErrorMessage(ServerFailureException(400, 'File empty.png is empty')),
        ScanQueueStrings.errorPhotoEmpty,
      );
      expect(
        repairErrorMessage(
          ServerFailureException(400, 'File doc.txt must be an image'),
        ),
        contains('не является изображением'),
      );
      expect(
        repairErrorMessage(ServerFailureException(400, 'File empty.png is empty')),
        contains('Снимок пустой'),
      );

      expect(isPhotoRefusalReason('File doc.txt must be an image'), isTrue);
      expect(
        isPhotoRefusalReason('Снимок 1 повреждён и не может быть отправлен: x'),
        isTrue,
      );
      expect(isPhotoRefusalReason(ScanQueueStrings.errorPhotoEmpty), isTrue);
      expect(isPhotoRefusalReason('Оборудование не найдено'), isFalse);
    });

    test(
        '404 Fault not found и 404 usage parameter not found не считаются '
        'снятой задачей', () {
      expect(
        isTaskWithdrawnError(
          Exception('Fault not found [HTTP 404]'),
          closesTask: true,
        ),
        isFalse,
      );
      expect(
        isTaskWithdrawnError(
          Exception(
            'Usage parameter up-1 was not found for inspection equipment [HTTP 404]',
          ),
          closesTask: true,
        ),
        isFalse,
      );
      expect(
        isTaskWithdrawnError(
          Exception('Inspection was not found [HTTP 404]'),
          closesTask: true,
        ),
        isTrue,
      );
      expect(isMissingFaultReason('Fault not found'), isTrue);
      expect(isMissingFaultReason('Типовая неисправность не найдена'), isTrue);
      expect(
        isMissingSparePartReason('Один или несколько ЗИП не найдены'),
        isTrue,
      );
      expect(
        isMissingSparePartReason('One or more spare parts were not found'),
        isTrue,
      );
    });

    test('classifyDraftRejection и resolveDraftConflictKind распознают норму', () {
      final err = ServerFailureException(
        400,
        'Норма расхода не найдена для выбранного оборудования',
      );
      final classified = classifyDraftRejection(err);
      expect(classified.kind, RepairConflictKind.normUnavailable);
      expect(classified.reason, repairDraftNormUnavailableMessage);
      expect(classified.kind.canRecreateWithoutNorm, isTrue);

      final draftWithServer = classifyDraftRejection(err, hasServerRepair: true);
      expect(draftWithServer.kind, RepairConflictKind.other);

      final legacyDraft = PendingRepair(
        localId: 'draft-legacy-norm',
        equipmentUuid: 'eq-1',
        equipmentName: 'Насос',
        startedAt: DateTime.utc(2026, 12, 20),
        createdAt: DateTime.utc(2026, 12, 20),
        consumptionNormUuid: 'norm-1',
        lastError: 'Норма расхода не найдена для выбранного оборудования',
      );
      expect(
        resolveDraftConflictKind(legacyDraft),
        RepairConflictKind.normUnavailable,
      );
    });

    test(
        'isProblemReportSettled не считает транзиентный 409 урегулированным, '
        'а 400/422 сохраняет русский текст сервера', () {
      final transient409 = ServerFailureException(
        409,
        'Idempotency key is being processed',
        errorCode: 'idempotency_key_in_progress',
      );
      expect(transient409.isTransient, isTrue);
      expect(isProblemReportSettled(transient409), isFalse);

      expect(
        isProblemReportSettled(ServerFailureException(409, 'duplicate')),
        isTrue,
      );
      expect(
        isProblemReportSettled(ServerFailureException(410, 'deleted')),
        isTrue,
      );
      expect(
        problemReportRejectionReason(
          ServerFailureException(422, 'Описание не может превышать 500 символов'),
        ),
        'Описание не может превышать 500 символов',
      );
      expect(
        problemReportRejectionReason(ServerFailureException(422, 'Bad input')),
        ProblemReportStrings.rejectedOther,
      );
    });
  });

  group('Этап 2 — интеграция с DataProvider и mock HttpServer', () {
    late Directory dir;
    late HttpServer server;
    late String previousBaseUrl;
    var providerOpened = false;

    setUp(() async {
      providerOpened = false;
      dir = await Directory.systemTemp.createTemp('stage2_outbox_');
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
        ..uuid = owner
        ..JWTToken = 'jwt-$owner';
      final userBox = await Hive.openBox<User>('users');
      await userBox.put('auth_user', user);
      final provider = await testDataProvider();
      GlobalState.dataProvider = provider;
      Settings.dataProvider = provider;
      providerOpened = true;
      GlobalState.authUser = user;
      return provider;
    }

    test('queuedUsageBaseline агрегирует очередь наработки и встроенные usageUpdates',
        () async {
      final dp = await openProvider();

      // Неотклонённая запись в scanUsageBox
      final u1 = UsageUpdate(
        equipmentUuid: 'eq-1',
        usageParameterUuid: 'up-1',
        usageParameterValue: 130,
        ownerUuid: owner,
        ownerServer: API.baseUrl,
      );
      await dp.scanUsageBox.put(u1.key(), u1);

      // Отклонённая запись с большим числом — НЕ должна влиять на baseline
      final rejected = UsageUpdate(
        equipmentUuid: 'eq-1',
        usageParameterUuid: 'up-1',
        usageParameterValue: 999,
        lastError: 'Наработка меньше текущей',
        ownerUuid: owner,
        ownerServer: API.baseUrl,
      );
      await dp.scanUsageBox.put('rej-1', rejected);

      // Чужая запись — НЕ должна влиять на baseline
      final foreign = UsageUpdate(
        equipmentUuid: 'eq-1',
        usageParameterUuid: 'up-1',
        usageParameterValue: 500,
        ownerUuid: 'other-user',
        ownerServer: API.baseUrl,
      );
      await dp.scanUsageBox.put('foreign-1', foreign);

      // Встроенная наработка в scanBox с 145
      final scan = Scan(
        resultStatus: 'closed',
        equipmentUuid: 'eq-1',
        comment: 'ТО',
        usageUpdates: jsonEncode([
          {'usage_parameter_uuid': 'up-1', 'current_value': '145.50'},
        ]),
        ownerUuid: owner,
        ownerServer: API.baseUrl,
        storageKey: 'event:u-scan-1',
      );
      await dp.scanBox.put(scan.key(), scan);

      expect(
        dp.queuedUsageBaseline('eq-1', 'up-1', prohibitDecrease: true),
        145.5,
      );
      expect(
        dp.queuedUsageBaseline('eq-1', 'up-other', prohibitDecrease: true),
        isNull,
      );
    });

    test(
        'sendScan отправляет PNG с реальным MIME image/png и .png, а '
        'resendScanWithoutFault снимает faultUuid и доставляет осмотр', () async {
      String? capturedRawBody;
      final seenFaultUuids = <String?>[];

      server.listen((request) async {
        final rawBody = await latin1.decoder.bind(request).join();
        capturedRawBody = rawBody;
        final hasFault = rawBody.contains('name="fault_uuid"');
        seenFaultUuids.add(hasFault ? 'present' : null);
        if (hasFault) {
          request.response
            ..statusCode = 404
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'detail': 'Fault not found'}));
        } else {
          request.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'uuid': 'insp-1'}));
        }
        await request.response.close();
      });

      final dp = await openProvider();
      final scan = Scan(
        resultStatus: 'closed',
        equipmentUuid: 'eq-1',
        equipmentName: 'Насос Н-1',
        comment: 'Шум подшипника',
        faultUuid: 'deleted-fault-uuid',
        files: const [_tinyPngBase64],
        eventId: 'ev-fault-1',
        storageKey: 'event:ev-fault-1',
        ownerUuid: owner,
        ownerServer: API.baseUrl,
      );
      await dp.scanBox.put(scan.key(), scan);

      // Первая отправка получает 404 Fault not found (с PNG content-type)
      await dp.syncScansFresh();
      expect(capturedRawBody, contains('filename="image_0.png"'));
      expect(capturedRawBody, contains('image/png'));

      final rejected = dp.scanBox.get(scan.key());
      expect(rejected, isNotNull);
      expect(rejected!.isRejected, isTrue);
      expect(isMissingFaultReason(rejected.lastError), isTrue);

      // Отправляем без удалённой неисправности — осмотр с фото и комментарием уходит
      final outcome = await dp.resendScanWithoutFault(scan.key());
      expect(outcome, ScanRetryOutcome.delivered);
      expect(dp.scanBox.get(scan.key()), isNull);
      expect(seenFaultUuids, ['present', null]);
    });

    test(
        'recreateDraftWithoutNorm заменяет черновик без нормы расхода, '
        'сохраняя компонент, расход, комментарий и фото, и отправляет его',
        () async {
      final createdBodies = <Map<String, dynamic>>[];
      var uploadedPhotos = 0;

      server.listen((request) async {
        final path = request.uri.path;
        if (request.method == 'POST' && path == '/v1/repairs/') {
          final body =
              jsonDecode(await utf8.decoder.bind(request).join())
                  as Map<String, dynamic>;
          createdBodies.add(body);
          request.response
            ..statusCode = 201
            ..headers.contentType = ContentType.json
            ..write(jsonEncode(_repairJson(
              uuid: 'srv-no-norm',
              componentUuid: body['component_uuid'] as String?,
            )));
          await request.response.close();
          return;
        }
        if (request.method == 'POST' && path == '/v1/repairs/srv-no-norm/photos') {
          await request.drain<void>();
          uploadedPhotos++;
          request.response
            ..statusCode = 201
            ..headers.contentType = ContentType.json
            ..write(jsonEncode([
              {
                'id': 1,
                'uuid': 'ph-1',
                'photo_url': 'https://example.com/1.png',
                'created_at': '2026-12-20T10:00:00Z',
              }
            ]));
          await request.response.close();
          return;
        }
        if (request.method == 'PATCH' && path == '/v1/repairs/srv-no-norm') {
          await request.drain<void>();
          request.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode(_repairJson(uuid: 'srv-no-norm')));
          await request.response.close();
          return;
        }
        request.response.statusCode = 200;
        request.response.write('[]');
        await request.response.close();
      });

      final dp = await openProvider();
      final photoPath = _writeTempPhoto(dir, 'norm_draft.png');
      final draft = PendingRepair(
        localId: 'draft-norm-1',
        equipmentUuid: 'eq-1',
        equipmentName: 'Насос Н-1',
        startedAt: DateTime.utc(2026, 12, 20, 8),
        createdAt: DateTime.utc(2026, 12, 20, 8),
        consumptionNormUuid: 'deleted-norm',
        consumptionNormName: 'Старая норма',
        comment: 'Замена уплотнения',
        componentUuid: 'comp-1',
        componentPath: 'Блок А › Узел 1',
        photoPaths: [photoPath],
        lastError: repairDraftNormUnavailableMessage,
        conflictKind: RepairConflictKind.normUnavailable.code,
        ownerUuid: owner,
        ownerServer: API.baseUrl,
      );
      await dp.pendingRepairBox.put(draft.localId, draft);

      final replacement = await dp.recreateDraftWithoutNorm(draft);
      expect(replacement, isNotNull);
      expect(replacement!.localId, PendingRepair.withoutNormId(draft.localId));
      expect(replacement.consumptionNormUuid, isNull);
      expect(replacement.componentUuid, 'comp-1');
      expect(dp.pendingRepairBox.containsKey(draft.localId), isFalse);
      expect(createdBodies.length, 1);
      expect(createdBodies.single['consumption_norm_uuid'], isNull);
      expect(createdBodies.single['component_uuid'], 'comp-1');
      expect(uploadedPhotos, 1);
    });

    test(
        'syncPeriodicTasks сохраняет отклонённые фото уже созданной заявки в '
        'periodicTaskBox вместо молчаливого удаления (409 final и 403 retryable)',
        () async {
      var photoStatusToReturn = 409;
      String? photoContentType;

      server.listen((request) async {
        final path = request.uri.path;
        if (request.method == 'POST' && path == '/v1/company/periodic_task/') {
          await request.drain<void>();
          request.response
            ..statusCode = 201
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'uuid': 'pt-created-1'}));
          await request.response.close();
          return;
        }
        if (request.method == 'POST' &&
            path == '/v1/company/periodic_task/pt-created-1/photos') {
          final body = await latin1.decoder.bind(request).join();
          photoContentType = body;
          request.response
            ..statusCode = photoStatusToReturn
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'detail': photoStatusToReturn == 409
                  ? 'Task already taken'
                  : 'Forbidden',
              if (photoStatusToReturn == 403) 'detail_code': 'permission_denied',
            }));
          await request.response.close();
          return;
        }
        request.response.statusCode = 200;
        request.response.write('{}');
        await request.response.close();
      });

      final dp = await openProvider();
      final req409 = PeriodicTaskRequest(
        equipmentUuid: 'eq-1',
        title: 'Проблема',
        description: 'Течь масла',
        periodicityRule: 'once',
        nextDueAt: '2026-12-20T10:00:00.000Z',
        params: const {'target_type': 'ad_hoc', 'priority': 'high'},
        photos: const [_tinyPngBase64],
        eventId: 'ev-pt-409',
        ownerUuid: owner,
        ownerServer: API.baseUrl,
      );
      await dp.periodicTaskBox.put(req409.key(), req409);

      await dp.syncPeriodicTasksFresh();

      // Проверяем реальный MIME PNG при загрузке фото заявки
      expect(photoContentType, contains('filename="image_0.png"'));
      expect(photoContentType, contains('image/png'));

      final stored409 = dp.periodicTaskBox.get(req409.key());
      expect(stored409, isNotNull);
      expect(stored409!.serverUuid, 'pt-created-1');
      expect(stored409.isRejected, isTrue);
      expect(stored409.rejectedReason, ProblemReportStrings.photoRejectedTaken);
      expect(
        isFinalProblemPhotoRejectionReason(stored409.rejectedReason),
        isTrue,
      );
      expect(dp.rejectedProblemReportsCount.value, 1);

      // retryRejectedProblemReports не должен сбрасывать финальный 409 по фото
      final clearedFinal = await dp.retryRejectedProblemReports();
      expect(clearedFinal, 0);
      expect(dp.periodicTaskBox.get(req409.key())!.isRejected, isTrue);

      // Теперь 403 (нет прав): сохраняется с photoRejectedNoRights и СБРАСЫВАЕТСЯ при смене прав
      photoStatusToReturn = 403;
      final req403 = PeriodicTaskRequest(
        equipmentUuid: 'eq-1',
        title: 'Проблема',
        description: 'Стук',
        periodicityRule: 'once',
        nextDueAt: '2026-12-20T10:05:00.000Z',
        params: const {'target_type': 'ad_hoc', 'priority': 'high'},
        photos: const [_tinyPngBase64],
        eventId: 'ev-pt-403',
        serverUuid: 'pt-created-1',
        ownerUuid: owner,
        ownerServer: API.baseUrl,
      );
      await dp.periodicTaskBox.put(req403.key(), req403);
      await dp.syncPeriodicTasksFresh();

      final stored403 = dp.periodicTaskBox.get(req403.key());
      expect(stored403, isNotNull);
      expect(stored403!.rejectedReason, ProblemReportStrings.photoRejectedNoRights);
      expect(
        isFinalProblemPhotoRejectionReason(stored403.rejectedReason),
        isFalse,
      );

      final clearedRetryable = await dp.retryRejectedProblemReports();
      expect(clearedRetryable, 1);
      expect(dp.periodicTaskBox.get(req403.key())!.isRejected, isFalse);
      // 409 при этом остался отклонённым
      expect(dp.periodicTaskBox.get(req409.key())!.isRejected, isTrue);
    });
  });
}

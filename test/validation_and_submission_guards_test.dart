import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/src/data/data_provider.dart';
import 'package:qr_scan_industry/src/exceptions/app_exceptions.dart';
import 'package:qr_scan_industry/src/http/api.dart';
import 'package:qr_scan_industry/src/model/access_profile.dart';
import 'package:qr_scan_industry/src/model/company.dart';
import 'package:qr_scan_industry/src/model/consumption_norm.dart';
import 'package:qr_scan_industry/src/model/equipment_state.dart';
import 'package:qr_scan_industry/src/model/inventory_record.dart';
import 'package:qr_scan_industry/src/model/pending_repair.dart';
import 'package:qr_scan_industry/src/model/pending_repair_update.dart';
import 'package:qr_scan_industry/src/model/periodic_task_request.dart';
import 'package:qr_scan_industry/src/model/repair.dart';
import 'package:qr_scan_industry/src/model/scan.dart';
import 'package:qr_scan_industry/src/model/usage_unit.dart';
import 'package:qr_scan_industry/src/model/usage_update.dart';
import 'package:qr_scan_industry/src/model/user.dart';
import 'package:qr_scan_industry/src/qr/result_controls.dart';
import 'package:qr_scan_industry/src/utils/photo_validation.dart';

import 'support/test_data_provider.dart';

Uint8List _validJpegBytes() => Uint8List.fromList([
      0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0x01,
      0xFF, 0xD9,
    ]);

Uint8List _validPngBytes() => Uint8List.fromList([
      0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
    ]);

void main() {
  late Directory dir;
  late String previousBaseUrl;

  setUpAll(() {
    Hive
      ..registerAdapter(UserAdapter(), override: true)
      ..registerAdapter(ScanAdapter(), override: true)
      ..registerAdapter(UsageUpdateAdapter(), override: true)
      ..registerAdapter(PeriodicTaskRequestAdapter(), override: true)
      ..registerAdapter(PendingRepairAdapter(), override: true)
      ..registerAdapter(PendingRepairUpdateAdapter(), override: true)
      ..registerAdapter(RepairAdapter(), override: true)
      ..registerAdapter(RepairConsumptionAdapter(), override: true)
      ..registerAdapter(RepairPhotoAdapter(), override: true)
      ..registerAdapter(RepairNormItemAdapter(), override: true)
      ..registerAdapter(ConsumptionNormAdapter(), override: true)
      ..registerAdapter(UsageParameterAdapter(), override: true)
      ..registerAdapter(MaintenanceRoleAdapter(), override: true)
      ..registerAdapter(UsageUnitAdapter(), override: true)
      ..registerAdapter(EquipmentStateAdapter(), override: true)
      ..registerAdapter(CompanyAdapter(), override: true);
  });

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('validation_guards_test');
    Hive.init(dir.path);
    dotenv.testLoad(fileInput: 'API_ENDPOINT=$testServer');
    previousBaseUrl = API.baseUrl;
    API.baseUrl = testServer;
    API.simulateOffline = false;
    API.retryConnectionNow();
  });

  tearDown(() async {
    API.simulateOffline = false;
    API.baseUrl = previousBaseUrl;
    await Hive.close();
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  group('Валидация фото (пункт 3)', () {
    test('отклоняет пустой буфер, > 10 МБ, битый base64 и не-изображение', () {
      expect(validatePhotoBytes(Uint8List(0)), isNotNull);
      expect(
        validatePhotoBytes(Uint8List(maxUploadPhotoBytes + 1)),
        contains('10 МБ'),
      );
      expect(
        validatePhotoBytes(Uint8List.fromList(utf8.encode('<html>err</html>'))),
        contains('повреждён'),
      );
      expect(
        validateBase64Photo('not-valid-base64!!!', index: 1),
        contains('Снимок 1'),
      );
      expect(validatePhotoBytes(_validJpegBytes()), isNull);
      expect(validatePhotoBytes(_validPngBytes()), isNull);
      expect(
        validateBase64Photos([
          base64Encode(_validJpegBytes()),
          base64Encode(_validPngBytes()),
        ]),
        isNull,
      );
    });

    test('отклоняет MP4/MOV с ftyp и принимает HEIC/AVIF', () {
      Uint8List ftypBox(String brand) => Uint8List.fromList([
            0x00, 0x00, 0x00, 0x18,
            0x66, 0x74, 0x79, 0x70, // ftyp
            ...ascii.encode(brand),
            0x00, 0x00, 0x00, 0x00,
          ]);

      expect(validatePhotoBytes(ftypBox('isom')), isNotNull);
      expect(validatePhotoBytes(ftypBox('mp42')), isNotNull);
      expect(validatePhotoBytes(ftypBox('qt  ')), isNotNull);
      expect(validatePhotoBytes(ftypBox('M4A ')), isNotNull);
      expect(validatePhotoBytes(ftypBox('heic')), isNull);
      expect(validatePhotoBytes(ftypBox('mif1')), isNull);
      expect(validatePhotoBytes(ftypBox('avif')), isNull);
    });

    test('uploadPeriodicTaskPhotos и sendScan отклоняют битое фото', () async {
      await signInBeforeProvider();
      final provider = await testDataProvider();
      GlobalState.dataProvider = provider;

      final api = API();
      final brokenBase64 = base64Encode(utf8.encode('not-an-image-bytes'));
      await expectLater(
        api.uploadPeriodicTaskPhotos(
          'task-uuid-42',
          [brokenBase64],
          idempotencyKey: 'idem-photo-1',
        ),
        throwsA(
          isA<ServerFailureException>()
              .having((e) => e.statusCode, 'statusCode', 400),
        ),
      );
      await expectLater(
        api.sendScan(
          Scan(
            equipmentUuid: 'eq-guid-1',
            resultStatus: 'ok',
            files: [brokenBase64],
          ),
        ),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'message',
            contains('Снимок 1'),
          ),
        ),
      );
    });
  });

  group('Валидация наработки (пункт 4)', () {
    test('проверяет предел Numeric(15, 2), отрицательные числа и prohibitDecrease', () {
      final strict = UsageParameter(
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
      expect(strict.validate('-5', allowCurrentValue: true), isNotNull);
      expect(strict.validate('10000000000000', allowCurrentValue: true), isNotNull);
      expect(strict.validate('1e10', allowCurrentValue: true), isNotNull);
      expect(strict.validate('99.99', allowCurrentValue: true), isNotNull);
      expect(strict.validate('9999999999999.99', allowCurrentValue: true), isNull);

      final allowDecrease = UsageParameter(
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
      expect(allowDecrease.validate('0', allowCurrentValue: true), isNull);
      expect(allowDecrease.validate('50', allowCurrentValue: false), isNull);
      expect(allowDecrease.validate('100', allowCurrentValue: false), isNotNull);
      expect(allowDecrease.validate('-1', allowCurrentValue: true), isNotNull);
    });
  });

  group('Разбор FastAPI 422 detail: List (пункт 6)', () {
    test('извлекает читаемое сообщение из списка ошибок Pydantic', () {
      final body500 = jsonEncode({
        'detail': [
          {
            'loc': ['body', 'description'],
            'msg': 'String should have at most 500 characters',
          }
        ]
      });
      expect(
        parseServerErrorDetail(body500, 'fallback'),
        contains('500 символов'),
      );

      final bodyCustom = jsonEncode({
        'detail': [
          {
            'loc': ['body', 'current_value'],
            'msg': 'Value error, Наработка вне диапазона',
          }
        ]
      });
      expect(
        parseServerErrorDetail(bodyCustom, 'fallback'),
        'current_value: Наработка вне диапазона',
      );
    });
  });

  group('Заявки > 500 символов в retryRejectedProblemReports (пункт 2)', () {
    test('не сбрасывает отказ у заявки с описанием длиннее 500 символов', () async {
      await signInBeforeProvider();
      final provider = await testDataProvider();
      GlobalState.dataProvider = provider;

      final tooLong = PeriodicTaskRequest(
        equipmentUuid: 'eq-1',
        title: 'Проблема',
        description: 'а' * 501,
        periodicityRule: 'once',
        nextDueAt: '2026-12-03T10:00:00Z',
        photos: const [],
        params: const {'target_type': 'ad_hoc', 'priority': 'high'},
        eventId: 'ev-long',
        rejectedReason: 'Описание слишком длинное — не более 500 символов',
      )
        ..ownerUuid = testOwner
        ..ownerServer = testServer;
      final normal = PeriodicTaskRequest(
        equipmentUuid: 'eq-1',
        title: 'Проблема',
        description: 'Шум подшипника',
        periodicityRule: 'once',
        nextDueAt: '2026-12-03T10:00:00Z',
        photos: const [],
        params: const {'target_type': 'ad_hoc', 'priority': 'high'},
        eventId: 'ev-ok',
        rejectedReason: 'Нет доступа',
      )
        ..ownerUuid = testOwner
        ..ownerServer = testServer;

      await provider.periodicTaskBox.put(tooLong.key(), tooLong);
      await provider.periodicTaskBox.put(normal.key(), normal);

      final cleared = await provider.retryRejectedProblemReports();
      expect(cleared, 1);
      expect(provider.periodicTaskBox.get(tooLong.key())!.isRejected, isTrue);
      expect(provider.periodicTaskBox.get(normal.key())!.isRejected, isFalse);
    });
  });

  group('Правка комментария ремонта без права ЗИП при нетронутом расходе (пункт 14)', () {
    test('отправляет PATCH без actual_consumptions, если расход совпадает с серверным', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      final serverUrl = 'http://127.0.0.1:${server.port}';
      dotenv.testLoad(fileInput: 'API_ENDPOINT=$serverUrl');
      API.baseUrl = serverUrl;
      API.retryConnectionNow();

      Map<String, dynamic>? sentBody;
      server.listen((req) async {
        final rawBody = await utf8.decoder.bind(req).join();
        req.response.headers.contentType = ContentType.json;
        if (req.method == 'PATCH' && req.uri.path == '/v1/repairs/rep-1') {
          sentBody = jsonDecode(rawBody) as Map<String, dynamic>;
          req.response.write(jsonEncode({
            'id': 10,
            'uuid': 'rep-1',
            'equipment': {'uuid': 'eq-1', 'name': 'Станок'},
            'status': 'open',
            'created_at': '2026-12-01T00:00:00Z',
            'started_at': '2026-12-01T00:00:00Z',
            'comment': 'Новый комментарий',
            'actual_consumptions': [
              {
                'spare_part': {'uuid': 'sp-1', 'name': 'Болт М10'},
                'quantity': 2,
              }
            ],
            'photos': [],
          }));
        } else {
          req.response.statusCode = 404;
        }
        await req.response.close();
      });

      await signInBeforeProvider();
      final provider = await testDataProvider();
      GlobalState.dataProvider = provider;
      final authUser = provider.userBox.get('auth_user')!..JWTToken = 'tok-1';
      await provider.userBox.put('auth_user', authUser);

      provider.accessProfile.value = const AccessProfile(
        permissions: {Perm.repairView, Perm.repairExecute},
        role: AccessRef(uuid: 'r-1', name: 'Обходчик'),
        roleActive: true,
        companyId: '1',
        accessVersion: '1',
      );

      final serverConsumptions = [
        RepairConsumption(
          sparePartUuid: 'sp-1',
          sparePartName: 'Болт М10',
          quantity: 2,
        ),
      ];
      final serverRepair = Repair(
        id: 10,
        uuid: 'rep-1',
        equipmentUuid: 'eq-1',
        equipmentName: 'Станок',
        status: RepairStatuses.open,
        createdAt: DateTime.utc(2026, 12, 1),
        startedAt: DateTime.utc(2026, 12, 1),
        comment: 'Старый комментарий',
        actualConsumptions: serverConsumptions,
        detailsLoaded: true,
      );
      await provider.repairBox.put(serverRepair.uuid, serverRepair);

      final update = PendingRepairUpdate(
        repairUuid: 'rep-1',
        repairId: 10,
        equipmentName: 'Станок',
        baseStatus: RepairStatuses.open,
        createdAt: DateTime.utc(2026, 12, 2),
        comment: 'Новый комментарий',
        consumptions: serverConsumptions,
        submitForReview: false,
      )
        ..ownerUuid = testOwner
        ..ownerServer = serverUrl;
      await provider.savePendingRepairUpdate(update);

      final sent = await provider.syncPendingRepairUpdates();
      expect(sent, 1);
      expect(sentBody, isNotNull);
      expect(sentBody!['comment'], 'Новый комментарий');
      expect(sentBody!.containsKey('actual_consumptions'), isFalse);
      expect(provider.pendingRepairUpdateBox.isEmpty, isTrue);
    });
  });

  group('Utf16LengthLimitingFormatter — ограничение комментария 500 символами', () {
    const formatter = Utf16LengthLimitingFormatter(problemDescriptionLimit);

    test('не даёт ввести или вставить больше 500 символов', () {
      final atLimit = TextEditingValue(
        text: 'а' * 500,
        selection: const TextSelection.collapsed(offset: 500),
      );
      final typedExtra = TextEditingValue(
        text: '${'а' * 500}б',
        selection: const TextSelection.collapsed(offset: 501),
      );
      final kept = formatter.formatEditUpdate(atLimit, typedExtra);
      expect(kept.text.length, 500);
      expect(kept.text, atLimit.text);

      final pastedLong = TextEditingValue(
        text: 'в' * 700,
        selection: const TextSelection.collapsed(offset: 700),
      );
      final truncated = formatter.formatEditUpdate(
        TextEditingValue.empty,
        pastedLong,
      );
      expect(truncated.text.length, 500);
      expect(truncated.text, 'в' * 500);
    });

    test('учитывает составные эмодзи и не разрывает графему пополам', () {
      // 👨‍🔧 занимает 5 UTF-16 code units (3 Unicode code points).
      final prefix = 'а' * 498;
      final pasted = TextEditingValue(
        text: '$prefix👨‍🔧',
        selection: TextSelection.collapsed(offset: prefix.length + 5),
      );
      final result = formatter.formatEditUpdate(TextEditingValue.empty, pasted);
      expect(result.text.length, lessThanOrEqualTo(500));
      expect(result.text, prefix);
    });
  });
}

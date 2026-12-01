import 'dart:convert';
import 'dart:io';

import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/src/data/data_provider.dart';
import 'package:qr_scan_industry/src/http/api.dart';
import 'package:qr_scan_industry/src/model/equipment_fault.dart';
import 'package:qr_scan_industry/src/model/periodic_task_models.dart';
import 'package:qr_scan_industry/src/model/responsible_user.dart';
import 'package:qr_scan_industry/src/model/scan.dart';
import 'package:qr_scan_industry/src/model/task.dart';
import 'package:qr_scan_industry/src/model/usage_update.dart';
import 'package:qr_scan_industry/src/model/user.dart';

import 'support/test_data_provider.dart';

Map<String, dynamic> _renamedMaintenanceTaskJson({
  String uuid = 'task-to-1',
  String title = 'Смазка подшипника',
  bool isMaintenance = true,
}) =>
    {
      'uuid': uuid,
      'result_status': 'scheduled',
      'target_type': 'periodic',
      'equipment_uuid': 'eq-1',
      'equipment': {'name': 'Компрессор К-101'},
      'comment': null,
      'photos': const <dynamic>[],
      'custom_roles': const <dynamic>[],
      'periodic_task': {
        'id': 42,
        'uuid': 'pt-to-1',
        'equipment': {
          'id': 1,
          'uuid': 'eq-1',
          'name': 'Компрессор К-101',
          'type_model': 'К-101',
        },
        'node': null,
        'title': title,
        'description': 'Регламентная смазка подшипника',
        'periodicity_rule': 'once',
        'periodicity_rule_display': 'По наработке',
        'custom_roles': const <dynamic>[],
        'next_due_at': null,
        'last_run_at': null,
        'is_active': true,
        'created_at': '2026-11-29T08:00:00Z',
        'updated_at': '2026-11-29T08:00:00Z',
        'photos': const <dynamic>[],
        'is_maintenance': isMaintenance,
      },
    };

/// Адаптер формата 1.0.61 (14 полей: без `targetPath` и без `isMaintenance`).
class _LegacyTaskAdapter1061 extends TypeAdapter<Task> {
  @override
  final int typeId = 4;

  @override
  Task read(BinaryReader reader) => throw UnimplementedError();

  @override
  void write(BinaryWriter writer, Task obj) {
    writer.write(obj.uuid);
    writer.write(obj.resultStatus);
    writer.write(obj.targetType);
    writer.write(obj.periodicTask);
    writer.write(obj.equipmentUuid);
    writer.write(obj.roles);
    writer.write(obj.responsibleUser);
    writer.write(obj.comment);
    writer.write(obj.equipmentFault);
    writer.write(obj.photos);
    writer.write(null);
    writer.write(obj.access?.encode());
    writer.write(obj.deadlineAt);
    writer.write(obj.equipmentName);
  }
}

/// Адаптер с `targetPath`, но без `isMaintenance` (15 полей).
class _LegacyTaskAdapterWithTargetPath extends TypeAdapter<Task> {
  @override
  final int typeId = 4;

  @override
  Task read(BinaryReader reader) => throw UnimplementedError();

  @override
  void write(BinaryWriter writer, Task obj) {
    writer.write(obj.uuid);
    writer.write(obj.resultStatus);
    writer.write(obj.targetType);
    writer.write(obj.periodicTask);
    writer.write(obj.equipmentUuid);
    writer.write(obj.roles);
    writer.write(obj.responsibleUser);
    writer.write(obj.comment);
    writer.write(obj.equipmentFault);
    writer.write(obj.photos);
    writer.write(null);
    writer.write(obj.access?.encode());
    writer.write(obj.deadlineAt);
    writer.write(obj.equipmentName);
    writer.write(obj.targetPath);
  }
}

void main() {
  late Directory dir;
  late HttpServer server;
  late DataProvider provider;
  late String previousBaseUrl;

  void registerAdapters() {
    Hive.registerAdapter(TaskAdapter(), override: true);
    Hive.registerAdapter(PeriodicTaskAdapter(), override: true);
    Hive.registerAdapter(EquipmentAdapter(), override: true);
    Hive.registerAdapter(CustomRoleAdapter(), override: true);
    Hive.registerAdapter(PeriodicTaskPhotoAdapter(), override: true);
    Hive.registerAdapter(ResponsibleUserAdapter(), override: true);
    Hive.registerAdapter(EquipmentFaultAdapter(), override: true);
    Hive.registerAdapter(ScanAdapter(), override: true);
    Hive.registerAdapter(UsageUpdateAdapter(), override: true);
    Hive.registerAdapter(UserAdapter(), override: true);
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('maintenance_task_cache');
    Hive.init(dir.path);
    registerAdapters();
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

  group('TaskAdapter — сохранение is_maintenance', () {
    test('переименованное ТО сохраняет isMaintenance после перезапуска Hive',
        () async {
      final task = Task.fromJson(_renamedMaintenanceTaskJson(
        title: 'Смазка подшипника',
        isMaintenance: true,
      ));
      expect(task.periodicTask?.isMaintenance, isTrue);

      await provider.taskBox.put(task.uuid, task);
      // Имитируем полный перезапуск приложения без сети.
      await Hive.close();
      provider = await testDataProvider();
      GlobalState.dataProvider = provider;

      final restored = provider.taskBox.get(task.uuid);
      expect(restored, isNotNull);
      expect(restored!.periodicTask?.title, 'Смазка подшипника');
      expect(restored.periodicTask?.isMaintenance, isTrue);
      expect(provider.isMaintenanceTask(restored), isTrue);
    });

    test('обычная периодическая задача и задача без шаблона сохраняются чисто',
        () async {
      final regular = Task.fromJson(_renamedMaintenanceTaskJson(
        uuid: 'task-regular',
        title: 'Осмотр корпуса',
        isMaintenance: false,
      ));
      final adhoc = Task(
        uuid: 'task-adhoc',
        resultStatus: 'open',
        targetType: 'equipment',
        periodicTask: null,
        equipmentUuid: 'eq-1',
        roles: const [],
        comment: null,
      );

      await provider.taskBox.put(regular.uuid, regular);
      await provider.taskBox.put(adhoc.uuid, adhoc);
      await Hive.close();
      provider = await testDataProvider();
      GlobalState.dataProvider = provider;

      final restoredRegular = provider.taskBox.get(regular.uuid)!;
      final restoredAdhoc = provider.taskBox.get(adhoc.uuid)!;
      expect(restoredRegular.periodicTask?.isMaintenance, isFalse);
      expect(provider.isMaintenanceTask(restoredRegular), isFalse);
      expect(restoredAdhoc.periodicTask, isNull);
      expect(provider.isMaintenanceTask(restoredAdhoc), isFalse);
    });

    test(
      'явное is_maintenance: false сильнее заголовка — и после перезапуска',
      () async {
        // Обычная задача, в названии которой есть «Техническое
        // обслуживание»: сервер сказал «не ТО» — ждать наработку ей незачем
        // (ревью 01.12.2026).
        final task = Task.fromJson(_renamedMaintenanceTaskJson(
          uuid: 'task-titled',
          title: 'Техническое обслуживание: осмотр кожуха',
          isMaintenance: false,
        ));
        expect(provider.isMaintenanceTask(task), isFalse);

        await provider.taskBox.put(task.uuid, task);
        await Hive.close();
        provider = await testDataProvider();
        GlobalState.dataProvider = provider;

        expect(provider.isMaintenanceTask(provider.taskBox.get(task.uuid)),
            isFalse);
      },
    );

    test('без поля is_maintenance — прежний разбор по заголовку', () async {
      final json = _renamedMaintenanceTaskJson(
        uuid: 'task-old-server',
        title: 'Техническое обслуживание насоса',
      );
      (json['periodic_task'] as Map).remove('is_maintenance');
      final task = Task.fromJson(json);
      expect(task.periodicTask?.maintenanceKnown, isFalse);
      expect(provider.isMaintenanceTask(task), isTrue);

      await provider.taskBox.put(task.uuid, task);
      await Hive.close();
      provider = await testDataProvider();
      GlobalState.dataProvider = provider;

      final restored = provider.taskBox.get(task.uuid)!;
      // В кэш не записалось ложное «нет»: признак по-прежнему неизвестен.
      expect(restored.periodicTask?.maintenanceKnown, isFalse);
      expect(provider.isMaintenanceTask(restored), isTrue);
    });

    test('совместимо с кэшем 1.0.61 и форматом без isMaintenance', () async {
      final legacyByTitle = Task.fromJson(_renamedMaintenanceTaskJson(
        uuid: 'task-legacy-1061',
        title: 'Техническое обслуживание 10 м/ч',
        isMaintenance: true,
      ));
      final legacyWithTarget = Task.fromJson(_renamedMaintenanceTaskJson(
        uuid: 'task-legacy-target',
        title: 'Смазка подшипника',
        isMaintenance: true,
      ));

      // Пишем в формате 1.0.61 (14 полей) и формате с targetPath (15 полей)
      // в отдельные боксы, чтобы проверка шла через настоящий TaskAdapter.read.
      await Hive.close();
      Hive.registerAdapter(_LegacyTaskAdapter1061(), override: true);
      var box1061 = await Hive.openBox<Task>('tasks_legacy_1061');
      await box1061.put(legacyByTitle.uuid, legacyByTitle);
      await box1061.close();

      Hive.registerAdapter(_LegacyTaskAdapterWithTargetPath(), override: true);
      var boxWithTarget = await Hive.openBox<Task>('tasks_legacy_target');
      await boxWithTarget.put(legacyWithTarget.uuid, legacyWithTarget);
      await boxWithTarget.close();

      // Переоткрываем актуальным TaskAdapter: без падений и без сдвига полей.
      Hive.registerAdapter(TaskAdapter(), override: true);
      provider = await testDataProvider();
      GlobalState.dataProvider = provider;
      box1061 = await Hive.openBox<Task>('tasks_legacy_1061');
      boxWithTarget = await Hive.openBox<Task>('tasks_legacy_target');

      final restored1061 = box1061.get('task-legacy-1061')!;
      expect(restored1061.equipmentName, 'Компрессор К-101');
      expect(restored1061.periodicTask?.isMaintenance, isFalse);
      // Запасной разбор по заголовку продолжает работать для старого кэша.
      expect(provider.isMaintenanceTask(restored1061), isTrue);

      final restoredWithTarget = boxWithTarget.get('task-legacy-target')!;
      expect(restoredWithTarget.equipmentName, 'Компрессор К-101');
      expect(restoredWithTarget.periodicTask?.title, 'Смазка подшипника');
      expect(restoredWithTarget.periodicTask?.isMaintenance, isFalse);
    });

    test(
      'после перезапуска без сети закрытие переименованного ТО уходит одним PATCH с фото и usage_updates без отдельного запроса наработки',
      () async {
        final requests = <({String method, String path, String body})>[];
        server.listen((req) async {
          final bytes = await req.fold<List<int>>(
            <int>[],
            (acc, chunk) => acc..addAll(chunk),
          );
          final body = utf8.decode(bytes, allowMalformed: true);
          requests.add((
            method: req.method,
            path: req.uri.path,
            body: body,
          ));
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(
                jsonEncode({'uuid': 'task-to-renamed', 'status': 'closed'}));
          await req.response.close();
        });

        // 1. Синхронизируем переименованное ТО «Смазка подшипника».
        final syncedTask = Task.fromJson(_renamedMaintenanceTaskJson(
          uuid: 'task-to-renamed',
          title: 'Смазка подшипника',
          isMaintenance: true,
        ));
        await provider.taskBox.put(syncedTask.uuid, syncedTask);

        // 2. Закрываем и заново открываем приложение без сети.
        await Hive.close();
        provider = await testDataProvider();
        GlobalState.dataProvider = provider;

        final cachedTask = provider.taskBox.get('task-to-renamed')!;
        expect(provider.isMaintenanceTask(cachedTask), isTrue);

        // 3. Закрываем ТО с 1 фото и показанием 37 м/ч (как в QrResultScreen).
        final usageScans = [
          UsageUpdate(
            usageParameterUuid: 'param-mh-1',
            usageParameterValue: 37,
            equipmentUuid: 'eq-1',
            createdAt: '2026-11-30T07:00:00Z',
          ),
        ];
        final usagePayload = usageUpdatesPayload(usageScans);
        final carriesUsage =
            usagePayload != null && provider.isMaintenanceTask(cachedTask);
        expect(carriesUsage, isTrue);

        final fakeJpegBase64 = base64Encode(const [0xFF, 0xD8, 0xFF, 0xD9]);
        final scan = Scan(
          taskUuid: cachedTask.uuid,
          resultStatus: 'closed',
          taskTitle: cachedTask.periodicTask?.title,
          equipmentName: 'Компрессор К-101',
          files: [fakeJpegBase64],
          comment: '',
          priority: '',
          equipmentUuid: 'eq-1',
          faultUuid: '',
          closedAt: '2026-11-30T07:00:00Z',
          createdAt: '2026-11-30T07:00:00Z',
          periodicTaskUuid: cachedTask.periodicTask!.uuid,
          eventId: Scan.newEventId(),
          usageUpdates: carriesUsage ? usagePayload : null,
        );
        final separateUsage =
            scan.usageUpdates != null ? const <UsageUpdate>[] : usageScans;

        await provider.addScan(scan);
        for (final usage in separateUsage) {
          await provider.addUsageScan(usage);
        }

        // Отдельная наработка в очередь НЕ попала — показание едет внутри ТО.
        expect(provider.scanUsageBox.isEmpty, isTrue);
        expect(provider.scanBox.length, 1);

        // 4. Включаем сеть и запускаем автоматическую отправку обеих очередей.
        await provider.syncUsageScans();
        await provider.syncScans();

        // Ушёл ровно один PATCH закрытия с 1 фото и usage_updates = 37.00.
        expect(requests, hasLength(1));
        final sent = requests.single;
        expect(sent.method, 'PATCH');
        expect(sent.path, '/v1/company/fault_inspections/task-to-renamed');
        expect(
          sent.body,
          contains(
            '[{"usage_parameter_uuid":"param-mh-1","current_value":"37.00"}]',
          ),
        );
        expect(sent.body, contains('filename="image_0.jpg"'));
        expect(
          RegExp(r'filename="image_\d+\.jpg"').allMatches(sent.body),
          hasLength(1),
        );
        expect(provider.scanBox.isEmpty, isTrue);
        expect(provider.scanUsageBox.isEmpty, isTrue);
      },
    );
  });
}

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hive_ce/hive.dart';
import 'package:provider/provider.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/settings.dart';
import 'package:qr_scan_industry/src/data/data_provider.dart';
import 'package:qr_scan_industry/src/http/api.dart';
import 'package:qr_scan_industry/src/model/access_profile.dart';
import 'package:qr_scan_industry/src/model/company.dart';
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
import 'package:qr_scan_industry/src/qr/qr_result_screen.dart';

import 'support/test_data_provider.dart';

InventoryRecord _machine({
  String uuid = 'eq-1',
  String state = 'working',
  List<UsageParameter> usageParameters = const [],
}) =>
    InventoryRecord(
      id: 1,
      uuid: uuid,
      name: 'Станок ЧПУ-1',
      serialNumber: 'SN-100',
      description: 'Описание',
      typeModel: 'M-1',
      location: 'Цех 1',
      imageData: '',
      state: state,
      usageParameters: usageParameters,
    );

void main() {
  late Directory dir;
  late String previousBaseUrl;

  Future<DataProvider> createProvider(WidgetTester tester) async {
    final p = (await tester.runAsync(() async {
      await signInBeforeProvider();
      // В testWidgets боксы, в которые пишет UI из зоны FakeAsync, открываем
      // в памяти — иначе файловые записи Hive блокируют Hive.close() в tearDown.
      await Hive.openBox<String>('strings', bytes: Uint8List(0));
      await Hive.openBox<Scan>('scans', bytes: Uint8List(0));
      await Hive.openBox<UsageUpdate>('usage_scans', bytes: Uint8List(0));
      await Hive.openBox<String>('account_state', bytes: Uint8List(0));
      return testDataProvider();
    }))!;
    GlobalState.dataProvider = p;
    Settings.dataProvider = p;
    return p;
  }

  Widget wrap(DataProvider provider, Widget child) {
    final router = GoRouter(
      initialLocation: '/qr_result',
      routes: [
        GoRoute(path: '/qr_result', builder: (_, __) => child),
        GoRoute(
          path: '/qr_scanner',
          builder: (_, __) => const Scaffold(body: Text('scanner')),
        ),
      ],
    );
    addTearDown(router.dispose);
    return Provider<DataProvider>.value(
      value: provider,
      child: MaterialApp.router(routerConfig: router),
    );
  }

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
      ..registerAdapter(UsageParameterAdapter(), override: true)
      ..registerAdapter(MaintenanceRoleAdapter(), override: true)
      ..registerAdapter(UsageUnitAdapter(), override: true)
      ..registerAdapter(EquipmentStateAdapter(), override: true)
      ..registerAdapter(CompanyAdapter(), override: true);
  });

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('qr_result_validation_widget');
    Hive.init(dir.path);
    dotenv.testLoad(fileInput: 'API_ENDPOINT=$testServer');
    previousBaseUrl = API.baseUrl;
    API.baseUrl = testServer;
    API.simulateOffline = true;
    API.markServerUnreachable();
  });

  tearDown(() async {
    API.simulateOffline = false;
    API.retryConnectionNow();
    API.baseUrl = previousBaseUrl;
    GlobalState.authUser = null;
    await Hive.close();
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  testWidgets(
    'пункт 7: открытие карточки с черновиком ремонта в очереди не роняет build и не показывает диалог',
    (tester) async {
      final provider = await createProvider(tester);
      await tester.runAsync(() async {
        await provider.equipmentStateBox.put(
          'states',
          EquipmentState(states: {'working': 'В работе', 'in_repair': 'В ремонте'}),
        );
        final draft = PendingRepair(
          localId: 'draft-1',
          equipmentUuid: 'eq-1',
          equipmentName: 'Станок ЧПУ-1',
          startedAt: DateTime.now().subtract(const Duration(minutes: 5)),
          createdAt: DateTime.now(),
        )
          ..ownerUuid = testOwner
          ..ownerServer = testServer;
        await provider.addPendingRepair(draft);
      });

      await tester.pumpWidget(
        wrap(
          provider,
          QRResultScreen(
            _machine(state: 'working'),
            openDateTime: '2026-12-03T10:00:00Z',
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byType(Dialog), findsNothing);
    },
  );

  testWidgets(
    'пункт 1: без права inspection.create комментарий без задачи не попадает в scanBox',
    (tester) async {
      final provider = await createProvider(tester);
      provider.accessProfile.value = const AccessProfile(
        permissions: {
          Perm.equipmentView,
          Perm.tasksExecute,
          Perm.usageParametersRecord,
        },
        role: AccessRef(uuid: 'r-1', name: 'Исполнитель'),
        roleActive: true,
        companyId: '1',
        accessVersion: '1',
      );

      await tester.pumpWidget(
        wrap(
          provider,
          QRResultScreen(
            _machine(),
            openDateTime: '2026-12-03T10:00:00Z',
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextFormField).first, 'Проверка шума');
      await tester.tap(find.text('Отправить'));
      await tester.pumpAndSettle();

      expect(provider.scanBox.isEmpty, isTrue);
      expect(find.byType(Dialog), findsOneWidget);
    },
  );

  testWidgets(
    'пункт 5: комментарий из одних пробелов не создаёт пустой осмотр',
    (tester) async {
      final provider = await createProvider(tester);
      await tester.pumpWidget(
        wrap(
          provider,
          QRResultScreen(
            _machine(),
            openDateTime: '2026-12-03T10:00:00Z',
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextFormField).first, '     ');
      await tester.tap(find.text('Отправить'));
      await tester.pumpAndSettle();

      expect(provider.scanBox.isEmpty, isTrue);
    },
  );

  testWidgets(
    'пункт 4: невалидный ввод в раскрытом поле наработки блокирует отправку',
    (tester) async {
      final provider = await createProvider(tester);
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

      await tester.pumpWidget(
        wrap(
          provider,
          QRResultScreen(
            _machine(usageParameters: [param]),
            openDateTime: '2026-12-03T10:00:00Z',
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('hours'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField).first, '50');
      await tester.tap(find.text('Отправить'));
      await tester.pumpAndSettle();

      expect(provider.scanBox.isEmpty, isTrue);
      expect(provider.scanUsageBox.isEmpty, isTrue);
      expect(find.text('Проверьте показания счётчиков'), findsOneWidget);
    },
  );

  testWidgets(
    'пункт 1 и 4: без inspection.create валидная наработка без нажатия галочки уходит в scanUsageBox, а не в scanBox',
    (tester) async {
      final provider = await createProvider(tester);
      provider.accessProfile.value = const AccessProfile(
        permissions: {
          Perm.equipmentView,
          Perm.tasksExecute,
          Perm.usageParametersRecord,
        },
        role: AccessRef(uuid: 'r-1', name: 'Исполнитель'),
        roleActive: true,
        companyId: '1',
        accessVersion: '1',
      );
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

      await tester.pumpWidget(
        wrap(
          provider,
          QRResultScreen(
            _machine(usageParameters: [param]),
            openDateTime: '2026-12-03T10:00:00Z',
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('hours'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField).first, '125');
      await tester.pump();
      await tester.tap(find.text('Отправить'));
      await tester.pumpAndSettle();

      expect(find.text('Отправить осмотр?'), findsOneWidget);
      await tester.tap(find.text('Отправить').last);
      await tester.pumpAndSettle();

      expect(provider.scanBox.isEmpty, isTrue);
      expect(provider.scanUsageBox.length, 1);
      expect(provider.scanUsageBox.values.single.usageParameterValue, 125);
    },
  );
}

import 'dart:convert';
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
import 'package:qr_scan_industry/src/model/inventory_record.dart';
import 'package:qr_scan_industry/src/model/pending_repair.dart';
import 'package:qr_scan_industry/src/model/pending_repair_update.dart';
import 'package:qr_scan_industry/src/model/periodic_task_request.dart';
import 'package:qr_scan_industry/src/model/repair.dart';
import 'package:qr_scan_industry/src/model/repair_conflict.dart';
import 'package:qr_scan_industry/src/model/scan.dart';
import 'package:qr_scan_industry/src/model/spare_part.dart';
import 'package:qr_scan_industry/src/model/usage_unit.dart';
import 'package:qr_scan_industry/src/model/usage_update.dart';
import 'package:qr_scan_industry/src/model/user.dart';
import 'package:qr_scan_industry/src/qr/problem_report_conflict_screen.dart';
import 'package:qr_scan_industry/src/qr/qr_result_screen.dart';
import 'package:qr_scan_industry/src/qr/result_controls.dart';
import 'package:qr_scan_industry/src/qr/scan_conflict_screen.dart';
import 'package:qr_scan_industry/src/repairs/repair_conflict_screen.dart';
import 'package:qr_scan_industry/src/repairs/repair_error_messages.dart';
import 'package:qr_scan_industry/strings.dart';

import 'support/test_data_provider.dart';

const String _tinyPngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';

InventoryRecord _machine({
  String uuid = 'eq-1',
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
      state: 'working',
      usageParameters: usageParameters,
    );

void main() {
  const owner = 'user-stage2-ui';

  setUpAll(() {
    dotenv.testLoad(fileInput: 'API_ENDPOINT=$testServer\n');
    Hive.registerAdapter(UserAdapter(), override: true);
    Hive.registerAdapter(ScanAdapter(), override: true);
    Hive.registerAdapter(UsageUpdateAdapter(), override: true);
    Hive.registerAdapter(UsageUnitAdapter(), override: true);
    Hive.registerAdapter(PeriodicTaskRequestAdapter(), override: true);
    Hive.registerAdapter(UsageParameterAdapter(), override: true);
    Hive.registerAdapter(SparePartAdapter(), override: true);
    Hive.registerAdapter(RepairAdapter(), override: true);
    Hive.registerAdapter(RepairConsumptionAdapter(), override: true);
    Hive.registerAdapter(RepairPhotoAdapter(), override: true);
    Hive.registerAdapter(RepairNormItemAdapter(), override: true);
    Hive.registerAdapter(PendingRepairAdapter(), override: true);
    Hive.registerAdapter(PendingRepairUpdateAdapter(), override: true);
  });

  group('Этап 2 — UI: форматтер наработки, осмотр с фото и экраны конфликтов', () {
    late Directory dir;
    var providerOpened = false;

    setUp(() async {
      providerOpened = false;
      dir = await Directory.systemTemp.createTemp('stage2_ui_');
      Hive.init(dir.path);
      API.baseUrl = testServer;
      API.simulateOffline = true;
      API.markServerUnreachable();
    });

    tearDown(() async {
      API.simulateOffline = false;
      API.retryConnectionNow();
      if (providerOpened) {
        GlobalState.authUser = null;
      }
      await Hive.close();
      if (dir.existsSync()) {
        await dir.delete(recursive: true);
      }
    });

    Future<DataProvider> initUiProvider(WidgetTester tester) async {
      final dp = (await tester.runAsync(() async {
        final user = User(username: 'walker', role: 'walker')
          ..uuid = owner
          ..JWTToken = 'jwt-$owner';
        final userBox = await Hive.openBox<User>('users');
        await userBox.put('auth_user', user);
        await Hive.openBox<String>('strings', bytes: Uint8List(0));
        await Hive.openBox<Scan>('scans', bytes: Uint8List(0));
        await Hive.openBox<UsageUpdate>('usage_scans', bytes: Uint8List(0));
        await Hive.openBox<String>('account_state', bytes: Uint8List(0));
        final provider = await testDataProvider();
        GlobalState.dataProvider = provider;
        Settings.dataProvider = provider;
        providerOpened = true;
        GlobalState.authUser = user;
        return provider;
      }))!;
      return dp;
    }

    Widget wrapRouter(DataProvider provider, Widget child) {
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

    test('UsageInputFormatter ограничивает символы, 13 целых и 2 дробных знака',
        () {
      const formatter = UsageInputFormatter();
      TextEditingValue apply(String oldText, String newText) =>
          formatter.formatEditUpdate(
            TextEditingValue(text: oldText),
            TextEditingValue(
              text: newText,
              selection: TextSelection.collapsed(offset: newText.length),
            ),
          );

      expect(apply('', '1250,5').text, '1250,5');
      expect(apply('1250,5', '1250,56').text, '1250,56');
      expect(apply('1250,56', '1250,567').text, '1250,56');
      expect(apply('', '12345678901234').text, '1234567890123');
      expect(apply('', '-12ab3.4.5').text, '123.45');
    });

    testWidgets(
        'QRResultScreen показывает queued baseline наработки и блокирует '
        'значение ниже очереди при prohibitDecrease', (tester) async {
      tester.view.physicalSize = const Size(420, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final dp = await initUiProvider(tester);
      final queued = UsageUpdate(
        equipmentUuid: 'eq-1',
        usageParameterUuid: 'up-1',
        usageParameterValue: 125,
        ownerUuid: owner,
        ownerServer: API.baseUrl,
      );
      await tester.runAsync(() => dp.scanUsageBox.put(queued.key(), queued));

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
        wrapRouter(
          dp,
          QRResultScreen(
            _machine(usageParameters: [param]),
            openDateTime: '2026-12-20T10:00:00Z',
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('hours'));
      await tester.pumpAndSettle();

      expect(find.textContaining('в очереди: 125'), findsOneWidget);

      final fields = find.byType(TextFormField);
      await tester.enterText(fields.last, '120');
      await tester.pump();
      await tester.tap(find.byIcon(Icons.check_rounded));
      await tester.pumpAndSettle();

      expect(find.textContaining('125'), findsWidgets);
    });

    testWidgets(
        'QRResultScreen разрешает прямой осмотр только с фото без комментария',
        (tester) async {
      tester.view.physicalSize = const Size(420, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final dp = await initUiProvider(tester);
      final pngBytes = base64Decode(_tinyPngBase64);

      await tester.pumpWidget(
        wrapRouter(
          dp,
          QRResultScreen(
            _machine(),
            openDateTime: '2026-12-20T10:00:00Z',
            photoBytesPicker: () async => pngBytes,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Прикрепляем фото
      final addPhotoButton = find.text('Добавить фото');
      await tester.ensureVisible(addPhotoButton);
      await tester.tap(addPhotoButton);
      await tester.pumpAndSettle();

      // Нажимаем «Отправить» без комментария/задачи/проблемы/наработки
      final sendButton = find.text(Strings.send);
      await tester.ensureVisible(sendButton);
      await tester.tap(sendButton);
      await tester.pumpAndSettle();

      // Открывается подтверждение отправки, а НЕ диалог «Не отправлено»
      expect(find.text(DialogStrings.nothingToSendTitle), findsNothing);
      expect(find.text(DialogStrings.sendInspectionTitle), findsOneWidget);
    });

    testWidgets(
        'ScanConflictScreen при 400 удалённого ЗИП включает редактирование '
        'расхода без «Уменьшить до остатка»', (tester) async {
      tester.view.physicalSize = const Size(420, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final dp = await initUiProvider(tester);
      final scan = Scan(
        resultStatus: 'closed',
        taskUuid: 'task-1',
        taskTitle: 'ТО-1',
        equipmentUuid: 'eq-1',
        equipmentName: 'Насос Н-1',
        comment: 'Выполнено',
        actualConsumptions: jsonEncode([
          {'spare_part_uuid': 'sp-deleted', 'quantity': 2},
        ]),
        consumptionNames: jsonEncode({'sp-deleted': 'Фильтр старый'}),
        lastError: 'Один или несколько ЗИП не найдены',
        storageKey: 'event:scan-missing-sp',
        ownerUuid: owner,
        ownerServer: API.baseUrl,
      );
      await tester.runAsync(() => dp.scanBox.put(scan.key(), scan));

      await tester.pumpWidget(MaterialApp(home: ScanConflictScreen(scan: scan)));
      await tester.pumpAndSettle();

      expect(find.text(ScanConflictStrings.missingSparePartHint), findsOneWidget);
      expect(find.text(ScanConflictStrings.reduceToAvailable), findsNothing);
      expect(find.byTooltip(RepairCardStrings.removePosition), findsOneWidget);

      await tester.tap(find.byTooltip(RepairCardStrings.removePosition));
      await tester.pumpAndSettle();

      expect(find.text(ScanConflictStrings.retryEdited), findsOneWidget);
    });

    testWidgets(
        'ScanConflictScreen при 404 Fault not found показывает «Отправить без '
        'неисправности» при наличии данных и скрывает повтор без них',
        (tester) async {
      tester.view.physicalSize = const Size(420, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final dp = await initUiProvider(tester);
      final scanWithComment = Scan(
        resultStatus: 'closed',
        equipmentUuid: 'eq-1',
        equipmentName: 'Насос Н-1',
        comment: 'Вибрация корпуса',
        faultUuid: 'deleted-fault',
        lastError: 'Типовая неисправность не найдена',
        storageKey: 'event:scan-fault-with-comment',
        ownerUuid: owner,
        ownerServer: API.baseUrl,
      );
      await tester.runAsync(
        () => dp.scanBox.put(scanWithComment.key(), scanWithComment),
      );

      await tester.pumpWidget(
        MaterialApp(home: ScanConflictScreen(scan: scanWithComment)),
      );
      await tester.pumpAndSettle();

      expect(find.text(ScanConflictStrings.sendWithoutFault), findsOneWidget);
      expect(
        find.text(ScanConflictStrings.missingFaultWithDataHint),
        findsOneWidget,
      );

      final faultOnly = Scan(
        resultStatus: 'closed',
        equipmentUuid: 'eq-1',
        equipmentName: 'Насос Н-1',
        comment: '',
        faultUuid: 'deleted-fault',
        lastError: 'Типовая неисправность не найдена',
        storageKey: 'event:scan-fault-only',
        ownerUuid: owner,
        ownerServer: API.baseUrl,
      );
      await tester.runAsync(() => dp.scanBox.put(faultOnly.key(), faultOnly));

      await tester.pumpWidget(
        MaterialApp(home: ScanConflictScreen(scan: faultOnly)),
      );
      await tester.pumpAndSettle();

      expect(find.text(ScanConflictStrings.sendWithoutFault), findsNothing);
      expect(find.text(ScanConflictStrings.retry), findsNothing);
      expect(
        find.text(ScanConflictStrings.missingFaultFinalHint),
        findsOneWidget,
      );
    });

    testWidgets(
        'ScanConflictScreen при отказе формата фото предлагает «Отправить без фото»',
        (tester) async {
      tester.view.physicalSize = const Size(420, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final dp = await initUiProvider(tester);
      final scan = Scan(
        resultStatus: 'closed',
        equipmentUuid: 'eq-1',
        equipmentName: 'Насос Н-1',
        comment: 'Проверен уровень масла',
        files: const [_tinyPngBase64],
        lastError: 'File doc.txt must be an image',
        storageKey: 'event:scan-bad-photo',
        ownerUuid: owner,
        ownerServer: API.baseUrl,
      );
      await tester.runAsync(() => dp.scanBox.put(scan.key(), scan));

      await tester.pumpWidget(MaterialApp(home: ScanConflictScreen(scan: scan)));
      await tester.pumpAndSettle();

      expect(find.text(ScanConflictStrings.sendWithoutFiles), findsOneWidget);
      expect(
        find.text(ScanConflictStrings.photoRefusedWithDataHint),
        findsOneWidget,
      );
    });

    testWidgets(
        'RepairConflictScreen при normUnavailable показывает «Создать без нормы расхода»',
        (tester) async {
      tester.view.physicalSize = const Size(420, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final dp = await initUiProvider(tester);
      final draft = PendingRepair(
        localId: 'draft-norm-ui',
        equipmentUuid: 'eq-1',
        equipmentName: 'Насос Н-1',
        startedAt: DateTime.utc(2026, 12, 20),
        createdAt: DateTime.utc(2026, 12, 20),
        consumptionNormUuid: 'norm-1',
        lastError: repairDraftNormUnavailableMessage,
        conflictKind: RepairConflictKind.normUnavailable.code,
        ownerUuid: owner,
        ownerServer: API.baseUrl,
      );
      await tester.runAsync(() => dp.pendingRepairBox.put(draft.localId, draft));

      await tester.pumpWidget(
        MaterialApp(home: RepairConflictScreen.draft(draft)),
      );
      await tester.pumpAndSettle();

      expect(find.text(ConflictStrings.recreateWithoutNorm), findsOneWidget);
      expect(
        find.text(RejectedQueueStrings.repairDeleteDraftAction),
        findsOneWidget,
      );
    });

    testWidgets(
        'ProblemReportConflictScreen при serverUuid != null различает '
        'финальный 409 и повторяемый 403 по фото', (tester) async {
      tester.view.physicalSize = const Size(420, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final dp = await initUiProvider(tester);
      final task409 = PeriodicTaskRequest(
        equipmentUuid: 'eq-1',
        title: 'Проблема',
        description: 'Течь масла',
        periodicityRule: 'once',
        nextDueAt: '2026-12-20T10:00:00.000Z',
        params: const {'target_type': 'ad_hoc', 'priority': 'high'},
        photos: const [_tinyPngBase64],
        eventId: 'ev-ui-409',
        serverUuid: 'srv-pt-1',
        rejectedReason: ProblemReportStrings.photoRejectedTaken,
        ownerUuid: owner,
        ownerServer: API.baseUrl,
      );
      await tester.runAsync(
        () => dp.periodicTaskBox.put(task409.key(), task409),
      );

      await tester.pumpWidget(
        MaterialApp(home: ProblemReportConflictScreen(task: task409)),
      );
      await tester.pumpAndSettle();

      expect(find.text(ProblemReportStrings.photoRejectedTitle), findsOneWidget);
      expect(find.text(ProblemReportStrings.photoRejectedTaken), findsOneWidget);
      expect(
        find.text(ProblemReportStrings.photoRejectedFinalHint),
        findsOneWidget,
      );
      expect(find.text(RejectedQueueStrings.repairPhotoFailed), findsOneWidget);
      expect(find.text(RejectedQueueStrings.usageRetryAction), findsNothing);

      final task403 = PeriodicTaskRequest(
        equipmentUuid: 'eq-1',
        title: 'Проблема',
        description: 'Течь масла',
        periodicityRule: 'once',
        nextDueAt: '2026-12-20T10:10:00.000Z',
        params: const {'target_type': 'ad_hoc', 'priority': 'high'},
        photos: const [_tinyPngBase64],
        eventId: 'ev-ui-403',
        serverUuid: 'srv-pt-2',
        rejectedReason: ProblemReportStrings.photoRejectedNoRights,
        ownerUuid: owner,
        ownerServer: API.baseUrl,
      );
      await tester.runAsync(
        () => dp.periodicTaskBox.put(task403.key(), task403),
      );

      await tester.pumpWidget(
        MaterialApp(home: ProblemReportConflictScreen(task: task403)),
      );
      await tester.pumpAndSettle();

      expect(
        find.text(ProblemReportStrings.photoRejectedNoRights),
        findsOneWidget,
      );
      expect(find.text(ProblemReportStrings.photoRejectedHint), findsOneWidget);
      expect(find.text(RejectedQueueStrings.usageRetryAction), findsOneWidget);
    });
  });
}

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/settings.dart';
import 'package:qr_scan_industry/src/data/data_provider.dart';
import 'package:qr_scan_industry/src/http/api.dart';
import 'package:qr_scan_industry/src/model/component_target.dart';
import 'package:qr_scan_industry/src/model/inventory_record.dart';
import 'package:qr_scan_industry/src/model/pending_repair.dart';
import 'package:qr_scan_industry/src/model/pending_repair_update.dart';
import 'package:qr_scan_industry/src/model/periodic_task_models.dart';
import 'package:qr_scan_industry/src/model/periodic_task_request.dart';
import 'package:qr_scan_industry/src/model/repair.dart';
import 'package:qr_scan_industry/src/model/repair_conflict.dart';
import 'package:qr_scan_industry/src/model/spare_part.dart';
import 'package:qr_scan_industry/src/model/usage_update.dart';
import 'package:qr_scan_industry/src/model/user.dart';
import 'package:qr_scan_industry/src/qr/conflict_detail_widgets.dart';
import 'package:qr_scan_industry/src/qr/problem_report_conflict_screen.dart';
import 'package:qr_scan_industry/src/qr/usage_conflict_screen.dart';
import 'package:qr_scan_industry/src/repairs/equipment_component_picker.dart';
import 'package:qr_scan_industry/src/repairs/repair_conflict_screen.dart';
import 'package:qr_scan_industry/src/repairs/repair_error_messages.dart';
import 'package:qr_scan_industry/src/repairs/spare_part_picker_sheet.dart';
import 'package:qr_scan_industry/src/tasks/periodic_task_card.dart';
import 'package:qr_scan_industry/strings.dart';

import 'support/test_data_provider.dart';

void main() {
  const owner = 'user-r2-ui';

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    HttpOverrides.global = null;
    dotenv.testLoad(fileInput: 'API_ENDPOINT=$testServer\n');
    Hive.registerAdapter(UserAdapter(), override: true);
    Hive.registerAdapter(PeriodicTaskRequestAdapter(), override: true);
    Hive.registerAdapter(UsageUpdateAdapter(), override: true);
    Hive.registerAdapter(SparePartAdapter(), override: true);
    Hive.registerAdapter(RepairAdapter(), override: true);
    Hive.registerAdapter(RepairConsumptionAdapter(), override: true);
    Hive.registerAdapter(RepairPhotoAdapter(), override: true);
    Hive.registerAdapter(RepairNormItemAdapter(), override: true);
    Hive.registerAdapter(PendingRepairAdapter(), override: true);
    Hive.registerAdapter(PendingRepairUpdateAdapter(), override: true);
  });

  group('Глубокое ревью (раунд 2) — UI пикера и RepairConflictScreen', () {
    late Directory dir;
    late String previousBaseUrl;
    var providerOpened = false;

    String? lastClipboardText;

    setUp(() async {
      providerOpened = false;
      lastClipboardText = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          final args = call.arguments as Map<dynamic, dynamic>?;
          lastClipboardText = args?['text'] as String?;
        }
        return null;
      });
      HttpOverrides.global = null;
      dir = await Directory.systemTemp.createTemp('deep_review_r2_ui_');
      Hive.init(dir.path);
      previousBaseUrl = API.baseUrl;
      API.baseUrl = testServer;
      API.simulateOffline = false;
      API.retryConnectionNow();
    });

    tearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
      API.baseUrl = previousBaseUrl;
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

    Future<DataProvider> initProvider(WidgetTester tester) async {
      final dp = (await tester.runAsync(() async {
        final user = User(username: 'walker', role: 'walker')
          ..uuid = owner
          ..JWTToken = 'jwt-$owner';
        final userBox =
            await Hive.openBox<User>('users', bytes: Uint8List(0));
        await userBox.put('auth_user', user);
        await Hive.openBox<String>('strings', bytes: Uint8List(0));
        await Hive.openBox<String>('account_state', bytes: Uint8List(0));
        await Hive.openBox<InventoryRecord>('inventory', bytes: Uint8List(0));
        await Hive.openBox<SparePart>('spare_parts', bytes: Uint8List(0));
        await Hive.openBox<UsageUpdate>('usage_scans', bytes: Uint8List(0));
        await Hive.openBox<PeriodicTaskRequest>(
          'periodic_tasks',
          bytes: Uint8List(0),
        );
        await Hive.openBox<Repair>('repairs', bytes: Uint8List(0));
        await Hive.openBox<PendingRepair>(
          'pending_repairs',
          bytes: Uint8List(0),
        );
        await Hive.openBox<PendingRepairUpdate>(
          'pending_repair_updates',
          bytes: Uint8List(0),
        );
        final provider = await testDataProvider();
        GlobalState.dataProvider = provider;
        Settings.dataProvider = provider;
        providerOpened = true;
        GlobalState.authUser = user;
        return provider;
      }))!;
      return dp;
    }

    testWidgets(
      'EquipmentComponentPickerSheet при сбросе selectedUuidListenable в null '
      'переводит подсветку на пункт сброса даже при переданном selectedUuid',
      (tester) async {
        const comp = EquipmentComponentItem(
          uuid: 'comp-a',
          name: 'Двигатель А',
          kind: 'block',
          isActive: true,
        );
        final loadState = ValueNotifier(
          EquipmentComponentsLoadState.ready(const [comp], found: true),
        );
        final selectedUuid = ValueNotifier<String?>('comp-a');
        addTearDown(() {
          loadState.dispose();
          selectedUuid.dispose();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: EquipmentComponentPickerSheet(
                loadState: loadState,
                selectedUuid: 'comp-a',
                selectedUuidListenable: selectedUuid,
                onRetry: () {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final engineRow = find.ancestor(
          of: find.text('Двигатель А'),
          matching: find.byType(InkWell),
        );
        final resetRow = find.ancestor(
          of: find.text('Всё оборудование (без компонента)'),
          matching: find.byType(InkWell),
        );
        expect(
          find.descendant(
            of: engineRow,
            matching: find.byIcon(Icons.check_rounded),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: resetRow,
            matching: find.byIcon(Icons.check_rounded),
          ),
          findsNothing,
        );

        selectedUuid.value = null;
        await tester.pumpAndSettle();

        expect(
          find.descendant(
            of: engineRow,
            matching: find.byIcon(Icons.check_rounded),
          ),
          findsNothing,
        );
        expect(
          find.descendant(
            of: resetRow,
            matching: find.byIcon(Icons.check_rounded),
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'RepairConflictScreen: повтор правки в офлайне показывает сообщение '
      'об очереди, а не «Осмотр отправлен»',
      (tester) async {
        final dp = await initProvider(tester);
        API.simulateOffline = true;
        API.markServerUnreachable();

        final update = PendingRepairUpdate(
          repairUuid: 'rep-offline',
          repairId: 12,
          equipmentName: 'Компрессор К-2',
          baseStatus: 'open',
          createdAt: DateTime.utc(2026, 12, 20, 10),
          comment: 'Подтяжка ремня',
          consumptions: const [],
          lastError: 'Временный отказ',
          conflictKind: RepairConflictKind.other.code,
          ownerUuid: owner,
          ownerServer: API.baseUrl,
        );
        await tester.runAsync(() => dp.savePendingRepairUpdate(update));

        await tester.pumpWidget(
          MaterialApp(
            home: RepairConflictScreen.update(update),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text(RejectedQueueStrings.usageRetryAction));
        await tester.pumpAndSettle();

        expect(find.text(ScanConflictStrings.sentSuccess), findsNothing);
        expect(
          find.text(RejectedQueueStrings.repairUpdateDeferredOffline),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'RepairConflictScreen: успешная отправка правки показывает '
      '«Правка ремонта отправлена», а не «Осмотр отправлен»',
      (tester) async {
        final server = (await tester.runAsync(() async {
          final s = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          s.listen((req) async {
            req.response.persistentConnection = false;
            if (req.method == 'PATCH' &&
                req.uri.path == '/v1/repairs/rep-ok') {
              req.response.statusCode = 200;
              req.response.headers.contentType = ContentType.json;
              req.response.write(jsonEncode({
                'id': 15,
                'uuid': 'rep-ok',
                'status': 'open',
                'equipment': {'id': 1, 'uuid': 'eq-1', 'name': 'Станок 1'},
                'started_at': '2026-12-20T08:00:00Z',
                'created_at': '2026-12-20T08:00:00Z',
                'comment': 'Готово',
                'actual_consumptions': const [],
                'photos': const [],
              }));
            } else {
              req.response.statusCode = 404;
            }
            await req.response.close();
          });
          return s;
        }))!;
        addTearDown(() => server.close(force: true));
        API.baseUrl = 'http://127.0.0.1:${server.port}';

        final dp = await initProvider(tester);
        final update = PendingRepairUpdate(
          repairUuid: 'rep-ok',
          repairId: 15,
          equipmentName: 'Станок 1',
          baseStatus: 'open',
          createdAt: DateTime.utc(2026, 12, 20, 10),
          comment: 'Готово',
          consumptions: const [],
          lastError: 'Временный отказ',
          conflictKind: RepairConflictKind.other.code,
          ownerUuid: owner,
          ownerServer: API.baseUrl,
        );
        await tester.runAsync(() => dp.savePendingRepairUpdate(update));

        await tester.pumpWidget(
          MaterialApp(
            home: RepairConflictScreen.update(update),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text(RejectedQueueStrings.usageRetryAction));
        for (var i = 0; i < 15 && dp.pendingUpdateFor('rep-ok') != null; i++) {
          await tester.pump();
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
        }
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(
          dp.pendingUpdateFor('rep-ok'),
          isNull,
          reason:
              'lastError=${dp.pendingUpdateFor('rep-ok')?.lastError}',
        );
        expect(find.text(ScanConflictStrings.sentSuccess), findsNothing);
        expect(
          find.text(RejectedQueueStrings.repairUpdateSentSuccess),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'RepairConflictScreen: старые черновики без conflictKind получают '
      '«Создать на всё оборудование» и «Перенести в ремонт №…», а при '
      'serverUuid != null пересоздание не предлагается',
      (tester) async {
        final dp = await initProvider(tester);
        final legacyCompDraft = PendingRepair(
          localId: 'draft-legacy-comp',
          equipmentUuid: 'eq-1',
          equipmentName: 'Насос 1',
          componentUuid: 'comp-1',
          componentPath: 'Блок 1 > Узел 1',
          startedAt: DateTime.utc(2026, 12, 20, 9),
          createdAt: DateTime.utc(2026, 12, 20, 9),
          comment: 'Ремонт узла',
          consumptions: const [],
          lastError: repairDraftComponentUnavailableMessage,
          conflictKind: null,
          ownerUuid: owner,
          ownerServer: API.baseUrl,
        );
        await tester.runAsync(
          () => dp.pendingRepairBox.put(legacyCompDraft.localId, legacyCompDraft),
        );

        await tester.pumpWidget(
          MaterialApp(home: RepairConflictScreen.draft(legacyCompDraft)),
        );
        await tester.pumpAndSettle();

        expect(
          find.text(InspectionComponentStrings.createWithoutComponent),
          findsOneWidget,
        );

        final alreadyCreated = PendingRepair(
          localId: 'draft-created-comp',
          equipmentUuid: 'eq-1',
          equipmentName: 'Насос 1',
          serverUuid: 'srv-existing',
          startedAt: DateTime.utc(2026, 12, 20, 9),
          createdAt: DateTime.utc(2026, 12, 20, 9),
          comment: 'Ремонт',
          consumptions: const [],
          lastError: repairDraftComponentUnavailableMessage,
          conflictKind: RepairConflictKind.componentUnavailable.code,
          ownerUuid: owner,
          ownerServer: API.baseUrl,
        );
        await tester.runAsync(
          () => dp.pendingRepairBox.put(alreadyCreated.localId, alreadyCreated),
        );

        await tester.pumpWidget(
          MaterialApp(home: RepairConflictScreen.draft(alreadyCreated)),
        );
        await tester.pumpAndSettle();

        expect(
          find.text(InspectionComponentStrings.createWithoutComponent),
          findsNothing,
        );

        final blockingRepair = Repair(
          id: 91,
          uuid: 'rep-mine-91',
          status: 'open',
          equipmentUuid: 'eq-1',
          equipmentName: 'Насос 1',
          responsibleUserUuid: owner,
          startedAt: DateTime.utc(2026, 12, 20, 8),
          createdAt: DateTime.utc(2026, 12, 20, 8),
        );
        final legacyBusyDraft = PendingRepair(
          localId: 'draft-legacy-busy',
          equipmentUuid: 'eq-1',
          equipmentName: 'Насос 1',
          startedAt: DateTime.utc(2026, 12, 20, 9),
          createdAt: DateTime.utc(2026, 12, 20, 9),
          comment: 'Мой черновик',
          consumptions: const [],
          lastError: repairEquipmentBusyMessage,
          conflictRepairUuid: blockingRepair.uuid,
          conflictKind: null,
          ownerUuid: owner,
          ownerServer: API.baseUrl,
        );
        await tester.runAsync(() async {
          await dp.repairBox.put(blockingRepair.uuid, blockingRepair);
          await dp.pendingRepairBox
              .put(legacyBusyDraft.localId, legacyBusyDraft);
        });

        await tester.pumpWidget(
          MaterialApp(home: RepairConflictScreen.draft(legacyBusyDraft)),
        );
        await tester.pumpAndSettle();

        expect(
          find.text(ConflictStrings.transferTo(91)),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'RepairConflictScreen: пересоздание без компонента переключает экран '
      'на новый отказ (например, по норме), не закрываясь молча',
      (tester) async {
        final server = (await tester.runAsync(() async {
          final s = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          s.listen((req) async {
            req.response.persistentConnection = false;
            if (req.method == 'POST' && req.uri.path == '/v1/repairs/') {
              req.response.statusCode = 400;
              req.response.headers.contentType = ContentType.json;
              req.response.write(jsonEncode({
                'detail':
                    'Норма расхода не найдена для выбранного оборудования',
              }));
            } else {
              req.response.statusCode = 404;
            }
            await req.response.close();
          });
          return s;
        }))!;
        addTearDown(() => server.close(force: true));
        API.baseUrl = 'http://127.0.0.1:${server.port}';

        final dp = await initProvider(tester);
        final draft = PendingRepair(
          localId: 'draft-chain',
          equipmentUuid: 'eq-1',
          equipmentName: 'Станок 5',
          componentUuid: 'comp-dead',
          componentPath: 'Узел 1',
          consumptionNormUuid: 'norm-dead',
          startedAt: DateTime.utc(2026, 12, 20, 9),
          createdAt: DateTime.utc(2026, 12, 20, 9),
          comment: 'Замена',
          consumptions: const [],
          lastError: repairDraftComponentUnavailableMessage,
          conflictKind: RepairConflictKind.componentUnavailable.code,
          ownerUuid: owner,
          ownerServer: API.baseUrl,
        );
        await tester.runAsync(
          () => dp.pendingRepairBox.put(draft.localId, draft),
        );

        await tester.pumpWidget(
          MaterialApp(home: RepairConflictScreen.draft(draft)),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.text(InspectionComponentStrings.createWithoutComponent),
        );
        final replacementId = PendingRepair.withoutComponentId(draft.localId);
        for (var i = 0;
            i < 15 &&
                !(dp.pendingRepairBox.get(replacementId)?.isRejected ?? false);
            i++) {
          await tester.pump();
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
        }
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(
          dp.pendingRepairBox.get(replacementId)?.lastError,
          isNotNull,
          reason: 'replacement=${dp.pendingRepairBox.get(replacementId)}',
        );
        expect(find.byType(RepairConflictScreen), findsOneWidget);
        expect(find.text(ConflictStrings.recreateWithoutNorm), findsOneWidget);
      },
    );

    testWidgets(
      'showPeriodicTaskCard: просмотрщик фото не падает с ArgumentError на '
      'низком экране 360x420',
      (tester) async {
        tester.view.physicalSize = const Size(360, 420);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final pt = PeriodicTask(
          id: 1,
          uuid: 'pt-small',
          title: 'Осмотр подшипника',
          description: 'Проверить люфт',
          periodicityRule: 'day',
          periodicityRuleDisplay: 'Ежедневно',
          equipment: Equipment(
            id: 1,
            uuid: 'eq-1',
            name: 'Станок 1',
            typeModel: 'M-1',
          ),
          customRoles: [CustomRole(id: 1, name: 'walker', isActive: true)],
          isActive: true,
          nextDueAt: DateTime.utc(2026, 12, 20, 12),
          createdAt: DateTime.utc(2026, 12, 1),
          photos: [
            PeriodicTaskPhoto(
              id: 1,
              uuid: 'ph-1',
              url: 'https://example.invalid/1.jpg',
              order: 0,
            ),
          ],
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (ctx) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () => showPeriodicTaskCard(
                      ctx,
                      pt,
                      imageBuilder: (_, __, ___) => const SizedBox.expand(),
                    ),
                    child: const Text('Открыть'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Открыть'));
        await tester.pumpAndSettle();

        final thumb = find.byKey(const ValueKey('task_photo_thumb_0'));
        await tester.ensureVisible(thumb);
        await tester.tap(thumb);
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('task_sheet_photo')), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'ProblemReportConflictScreen: битое фото не падает, копирование '
      'показывает «Данные скопированы», а revision перестраивает подсказку',
      (tester) async {
        tester.view.physicalSize = const Size(420, 1100);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final dp = await initProvider(tester);
        final invalidPhotoBase64 = base64Encode(const <int>[1, 2, 3, 4, 5]);
        final task = PeriodicTaskRequest(
          equipmentUuid: 'eq-1',
          title: 'Проблема',
          description: 'Посторонний шум',
          periodicityRule: 'once',
          nextDueAt: '2026-12-20T10:00:00.000Z',
          params: const {'target_type': 'ad_hoc', 'priority': 'high'},
          photos: [invalidPhotoBase64],
          eventId: 'ev-broken-photo',
          ownerUuid: owner,
          ownerServer: API.baseUrl,
        ).withRejection('Сервер не принял заявку');
        await tester.runAsync(() => dp.periodicTaskBox.put(task.key(), task));

        await tester.pumpWidget(
          MaterialApp(home: ProblemReportConflictScreen(task: task)),
        );
        await tester.pumpAndSettle();

        expect(find.byIcon(Icons.broken_image_outlined), findsOneWidget);
        expect(find.text(RejectedQueueStrings.requestRetryHint), findsOneWidget);
        expect(tester.takeException(), isNull);

        // Копирование использует «Данные скопированы», не «Список скопирован».
        await tester.tap(find.text(RejectedQueueStrings.requestCopyData));
        await tester.pumpAndSettle();
        expect(lastClipboardText, contains('Посторонний шум'));
        expect(find.text(ScanConflictStrings.dataCopied), findsOneWidget);
        expect(find.text(ScanConflictStrings.copied), findsNothing);

        // Фоновая доставка связанного осмотра обновляет экран реактивно.
        await tester.runAsync(
          () => dp.periodicTaskBox.put(task.key(), task.withLinkedScanDelivered()),
        );
        dp.rejectedProblemReportsRevision.value++;
        await tester.pumpAndSettle();

        expect(find.text(ProblemReportStrings.sheetHint), findsOneWidget);
        // Сбрасываем 2-секундный таймер кнопки копирования до конца теста.
        await tester.pump(const Duration(seconds: 3));
      },
    );

    testWidgets(
      'RepairConflictScreen: реактивно обновляется по repairsRevision и '
      'показывает «Данные скопированы» при копировании',
      (tester) async {
        tester.view.physicalSize = const Size(420, 1100);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final dp = await initProvider(tester);
        final draft = PendingRepair(
          localId: 'draft-reactive',
          equipmentUuid: 'eq-1',
          equipmentName: 'Насос Н-5',
          startedAt: DateTime.utc(2026, 12, 20, 9),
          createdAt: DateTime.utc(2026, 12, 20, 9),
          comment: 'Утечка',
          consumptions: const [],
          lastError: repairEquipmentBusyMessage,
          conflictRepairUuid: 'rep-mine-88',
          conflictKind: null,
          ownerUuid: owner,
          ownerServer: API.baseUrl,
        );
        await tester.runAsync(
          () => dp.pendingRepairBox.put(draft.localId, draft),
        );

        await tester.pumpWidget(
          MaterialApp(home: RepairConflictScreen.draft(draft)),
        );
        await tester.pumpAndSettle();

        expect(find.text(ConflictStrings.transferTo(88)), findsNothing);

        // В фоне подгрузился свой блокирующий ремонт.
        final blocking = Repair(
          id: 88,
          uuid: 'rep-mine-88',
          status: 'open',
          equipmentUuid: 'eq-1',
          equipmentName: 'Насос Н-5',
          responsibleUserUuid: owner,
          startedAt: DateTime.utc(2026, 12, 20, 8),
          createdAt: DateTime.utc(2026, 12, 20, 8),
        );
        await tester.runAsync(() => dp.repairBox.put(blocking.uuid, blocking));
        dp.repairsRevision.value++;
        await tester.pumpAndSettle();

        expect(find.text(ConflictStrings.transferTo(88)), findsOneWidget);

        // Копирование показывает «Данные скопированы» и «Данные ремонта…».
        await tester.tap(find.text(RejectedQueueStrings.repairCopyData));
        await tester.pumpAndSettle();
        expect(find.text(ScanConflictStrings.dataCopied), findsOneWidget);
        expect(find.text(RejectedQueueStrings.repairCopiedSnack), findsOneWidget);
        expect(find.text(ScanConflictStrings.copied), findsNothing);
        await tester.pump(const Duration(seconds: 3));
      },
    );

    testWidgets(
      'UsageConflictScreen: копирование показывает «Данные скопированы» и '
      'снекбар для показания',
      (tester) async {
        tester.view.physicalSize = const Size(420, 1100);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final dp = await initProvider(tester);
        API.simulateOffline = true;
        API.markServerUnreachable();
        final usage = UsageUpdate(
          equipmentUuid: 'eq-1',
          usageParameterUuid: 'param-1',
          usageParameterValue: 120.5,
          createdAt: '2026-12-20T10:00:00.000Z',
          lastError: 'Временная ошибка',
          ownerUuid: owner,
          ownerServer: API.baseUrl,
        );
        await tester.runAsync(() => dp.scanUsageBox.put(usage.key(), usage));

        await tester.pumpWidget(
          MaterialApp(home: UsageConflictScreen(usage: usage)),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text(RejectedQueueStrings.usageCopyData));
        await tester.pumpAndSettle();

        expect(find.text(ScanConflictStrings.dataCopied), findsOneWidget);
        expect(find.text(UsageQueueStrings.copiedSnack), findsOneWidget);
        expect(find.text(ScanConflictStrings.copied), findsNothing);
        await tester.pump(const Duration(seconds: 3));
      },
    );

    testWidgets(
      'showSparePartPicker не переполняется на компактном экране 360x480 '
      'с высокой клавиатурой',
      (tester) async {
        tester.view.physicalSize = const Size(360, 480);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await initProvider(tester);

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (ctx) => MediaQuery(
                data: MediaQuery.of(ctx).copyWith(
                  viewInsets: const EdgeInsets.only(bottom: 300),
                ),
                child: Scaffold(
                  body: Center(
                    child: ElevatedButton(
                      onPressed: () => showSparePartPicker(
                        ctx,
                        alreadyAddedUuids: const {},
                      ),
                      child: const Text('Выбрать ЗИП'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Выбрать ЗИП'));
        await tester.pumpAndSettle();

        expect(find.byType(TextField), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'ConflictPrimaryButton и ConflictDangerButton расширяются по высоте при '
      'масштабе шрифта 1.5x и длинной русской подписи',
      (tester) async {
        tester.view.physicalSize = const Size(300, 600);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: const MediaQueryData(
                size: Size(300, 600),
                textScaler: TextScaler.linear(1.5),
              ),
              child: Scaffold(
                bottomNavigationBar: ConflictBottomBar(
                  children: [
                    ConflictPrimaryButton(
                      label: InspectionComponentStrings.createWithoutComponent,
                      icon: Icons.add_rounded,
                      onPressed: () {},
                    ),
                    ConflictDangerButton(
                      label: RejectedQueueStrings.repairDeleteDraftAction,
                      onPressed: () {},
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final primarySize =
            tester.getSize(find.byType(ConflictPrimaryButton));
        expect(primarySize.height, greaterThanOrEqualTo(52));
        expect(tester.takeException(), isNull);
      },
    );
  });
}

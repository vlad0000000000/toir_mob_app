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
import 'package:qr_scan_industry/src/model/scan.dart';
import 'package:qr_scan_industry/src/model/task.dart';
import 'package:qr_scan_industry/src/model/user.dart';
import 'package:qr_scan_industry/src/notifications/notifications_service.dart';
import 'package:qr_scan_industry/src/qr/qa_actions.dart';
import 'package:qr_scan_industry/strings.dart';

import 'support/test_data_provider.dart';

Scan _scan({
  required String taskUuid,
  required String ownerUuid,
  String? server,
}) =>
    Scan(
      taskUuid: taskUuid,
      resultStatus: 'closed',
      taskTitle: 'Осмотр $taskUuid',
      equipmentName: 'Компрессор',
      files: const [],
      comment: 'Ок',
      priority: '',
      equipmentUuid: 'eq-1',
      faultUuid: '',
      closedAt: '2026-12-01T10:00:00Z',
      createdAt: '2026-12-01T10:00:00Z',
      periodicTaskUuid: 'pt-1',
      eventId: 'evt-$taskUuid-$ownerUuid',
      ownerUuid: ownerUuid,
      ownerServer: server ?? API.baseUrl,
    );

void main() {
  late Directory dir;
  late String previousBaseUrl;

  setUpAll(() {
    Hive
      ..registerAdapter(UserAdapter(), override: true)
      ..registerAdapter(ScanAdapter(), override: true)
      ..registerAdapter(TaskAdapter(), override: true);
  });

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('reset_scans_a5_');
    Hive.init(dir.path);
    dotenv.testLoad(fileInput: 'API_ENDPOINT=http://127.0.0.1:9');
    previousBaseUrl = API.baseUrl;
    API.baseUrl = 'http://127.0.0.1:9';
    API.retryConnectionNow();
  });

  tearDown(() async {
    NotificationsService.instance.onLogout();
    API.baseUrl = previousBaseUrl;
    API.retryConnectionNow();
    GlobalState.authUser = null;
    await Hive.close();
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  Future<DataProvider> setupWidgetProvider(WidgetTester tester) async {
    final dp = (await tester.runAsync(() async {
      await signInBeforeProvider(uuid: 'user-a');
      await Hive.openBox<String>('strings', bytes: Uint8List(0));
      await Hive.openBox<String>('account_state', bytes: Uint8List(0));
      await Hive.openBox<Scan>('scans', bytes: Uint8List(0));
      await Hive.openBox<Scan>('pending_scans', bytes: Uint8List(0));
      await Hive.openBox<Task>('tasks', bytes: Uint8List(0));
      return testDataProvider();
    }))!;
    GlobalState.dataProvider = dp;
    Settings.dataProvider = dp;
    return dp;
  }

  Widget wrapHome(DataProvider dp) {
    final router = GoRouter(
      initialLocation: '/actions',
      routes: [
        GoRoute(
          path: '/actions',
          builder: (_, __) => const QRActions(),
        ),
      ],
    );
    addTearDown(() {
      NotificationsService.instance.onLogout();
      router.dispose();
    });
    return Provider<DataProvider>.value(
      value: dp,
      child: MaterialApp.router(routerConfig: router),
    );
  }

  Future<void> openResetDialog(WidgetTester tester) async {
    final serviceTile = find.text('Сервис');
    await tester.scrollUntilVisible(serviceTile, 200);
    await tester.ensureVisible(serviceTile);
    await tester.pumpAndSettle();
    await tester.tap(serviceTile);
    await tester.pumpAndSettle();

    final resetBtn = find.text('Сбросить осмотры');
    await tester.scrollUntilVisible(resetBtn, 200);
    await tester.ensureVisible(resetBtn);
    await tester.pumpAndSettle();
    await tester.tap(resetBtn);
    await tester.pumpAndSettle();
  }

  testWidgets('состояние 0: пустая очередь показывает инфо-окно без удаления',
      (tester) async {
    final dp = await setupWidgetProvider(tester);
    await tester.pumpWidget(wrapHome(dp));
    await tester.pumpAndSettle();

    await openResetDialog(tester);

    expect(find.text(DialogStrings.resetScansEmpty), findsOneWidget);
    expect(find.text(DialogStrings.resetScansConfirm), findsNothing);
    NotificationsService.instance.onLogout();
  });

  testWidgets(
    'состояние 1 + Отмена: показывает подтверждение и сохраняет запись при отмене',
    (tester) async {
      final dp = await setupWidgetProvider(tester);
      final own = _scan(taskUuid: 'task-1', ownerUuid: 'user-a');
      await tester.runAsync(() => dp.scanBox.put(own.key(), own));

      await tester.pumpWidget(wrapHome(dp));
      await tester.pumpAndSettle();

      await openResetDialog(tester);

      expect(find.text(DialogStrings.resetScansTitle), findsOneWidget);
      expect(find.text(DialogStrings.resetScansBody(1)), findsOneWidget);

      await tester.tap(find.text(RepairStrings.cancel));
      await tester.pumpAndSettle();

      expect(dp.myQueuedScansCount, 1);
      expect(dp.scanBox.containsKey(own.key()), isTrue);
      NotificationsService.instance.onLogout();
    },
  );

  testWidgets(
    'подтверждение удаляет только свои записи (включая в отправке) и не трогает чужие',
    (tester) async {
      final dp = await setupWidgetProvider(tester);
      final ownQueued = _scan(taskUuid: 'task-q', ownerUuid: 'user-a');
      final ownInFlight = _scan(taskUuid: 'task-f', ownerUuid: 'user-a');
      final foreign = _scan(taskUuid: 'task-other', ownerUuid: 'user-b');
      await tester.runAsync(() async {
        await dp.scanBox.put(ownQueued.key(), ownQueued);
        await dp.scanPendingBox.put(ownInFlight.key(), ownInFlight);
        await dp.scanBox.put(foreign.key(), foreign);
      });

      await tester.pumpWidget(wrapHome(dp));
      await tester.pumpAndSettle();

      await openResetDialog(tester);

      expect(find.text(DialogStrings.resetScansTitle), findsOneWidget);
      expect(find.text(DialogStrings.resetScansBody(2)), findsOneWidget);

      await tester.tap(find.text(DialogStrings.resetScansConfirm));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();

      expect(find.text(DialogStrings.scansReset), findsOneWidget);
      expect(dp.myQueuedScansCount, 0);
      expect(dp.myInFlightScansCount, 0);
      expect(dp.scanBox.containsKey(ownQueued.key()), isFalse);
      expect(dp.scanPendingBox.containsKey(ownInFlight.key()), isFalse);
      expect(dp.scanBox.containsKey(foreign.key()), isTrue);
      NotificationsService.instance.onLogout();
    },
  );
}

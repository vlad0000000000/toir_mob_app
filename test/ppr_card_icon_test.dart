import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hive_ce/hive.dart';
import 'package:provider/provider.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/settings.dart';
import 'package:qr_scan_industry/src/data/data_provider.dart';
import 'package:qr_scan_industry/src/design/app_theme.dart';
import 'package:qr_scan_industry/src/http/api.dart';
import 'package:qr_scan_industry/src/model/ppr.dart';
import 'package:qr_scan_industry/src/model/scan.dart';
import 'package:qr_scan_industry/src/model/task.dart';
import 'package:qr_scan_industry/src/model/user.dart';
import 'package:qr_scan_industry/src/notifications/notifications_service.dart';
import 'package:qr_scan_industry/src/qr/qa_actions.dart';

import 'support/test_data_provider.dart';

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
    dir = await Directory.systemTemp.createTemp('ppr_card_icon_');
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

  testWidgets(
      'карточка ППР на главном экране использует SVG-иконку ppr.svg из админки',
      (tester) async {
    final dp = (await tester.runAsync(() async {
      await signInBeforeProvider(uuid: 'user-ppr');
      await Hive.openBox<String>('strings', bytes: Uint8List(0));
      await Hive.openBox<String>('account_state', bytes: Uint8List(0));
      await Hive.openBox<Scan>('scans', bytes: Uint8List(0));
      await Hive.openBox<Scan>('pending_scans', bytes: Uint8List(0));
      await Hive.openBox<Task>('tasks', bytes: Uint8List(0));
      final provider = await testDataProvider();
      provider.setActivePprs(const [
        Ppr(
          uuid: 'ppr-1',
          title: 'Плановый ППР',
          status: Ppr.statusInProgress,
          periodicTaskUuids: {'pt-1'},
          waitingTasks: [
            PprWaitingTask(periodicTaskUuid: 'pt-1', title: 'Задача 1'),
          ],
        ),
      ]);
      return provider;
    }))!;
    GlobalState.dataProvider = dp;
    Settings.dataProvider = dp;

    final router = GoRouter(
      initialLocation: '/actions',
      routes: [
        GoRoute(
          path: '/actions',
          builder: (_, __) => const QRActions(),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      Provider<DataProvider>.value(
        value: dp,
        child: MaterialApp.router(
          theme: AppTheme.lightTheme,
          routerConfig: router,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Иконка «Ремонты» не менялась.
    final repairsLabel = find.text('Ремонты');
    await tester.scrollUntilVisible(repairsLabel, 200);
    await tester.pumpAndSettle();
    final repairsCard = find
        .ancestor(of: repairsLabel, matching: find.byType(Material))
        .first;
    expect(
      find.descendant(
        of: repairsCard,
        matching: find.byIcon(Icons.handyman_outlined),
      ),
      findsOneWidget,
    );

    final pprLabel = find.text('ППР');
    await tester.scrollUntilVisible(pprLabel, 200);
    await tester.pumpAndSettle();
    expect(pprLabel, findsOneWidget);

    final pprCard =
        find.ancestor(of: pprLabel, matching: find.byType(Material)).first;
    final svgFinder =
        find.descendant(of: pprCard, matching: find.byType(SvgPicture));
    expect(svgFinder, findsOneWidget);
    final svg = tester.widget<SvgPicture>(svgFinder);
    expect(
      (svg.bytesLoader as SvgAssetLoader).assetName,
      'assets/images/ppr.svg',
    );
    expect(
      find.descendant(
        of: pprCard,
        matching: find.byIcon(Icons.event_repeat_rounded),
      ),
      findsNothing,
    );

    NotificationsService.instance.onLogout();
    await tester.pump();
  });
}

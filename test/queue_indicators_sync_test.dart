import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hive_ce/hive.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/settings.dart';
import 'package:qr_scan_industry/src/data/data_provider.dart';
import 'package:qr_scan_industry/src/data/inspection_submission_journal.dart';
import 'package:qr_scan_industry/src/http/api.dart';
import 'package:qr_scan_industry/src/model/scan.dart';
import 'package:qr_scan_industry/src/model/user.dart';
import 'package:qr_scan_industry/src/notifications/notifications_service.dart';
import 'package:qr_scan_industry/src/qr/qa_actions.dart';
import 'package:qr_scan_industry/strings.dart';

import 'support/test_data_provider.dart';

Scan _scan(String taskUuid, {String ownerUuid = 'user-a'}) => Scan(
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
      eventId: 'evt-$taskUuid',
      ownerUuid: ownerUuid,
      ownerServer: API.baseUrl,
    );

void main() {
  late Directory dir;
  late String previousBaseUrl;

  setUpAll(() {
    Hive
      ..registerAdapter(UserAdapter(), override: true)
      ..registerAdapter(ScanAdapter(), override: true);
  });

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('queue_indicators_a6_');
    Hive.init(dir.path);
    dotenv.testLoad(fileInput: 'API_ENDPOINT=http://127.0.0.1:9');
    previousBaseUrl = API.baseUrl;
    API.baseUrl = 'http://127.0.0.1:9';
    API.retryConnectionNow();
    PackageInfo.setMockInitialValues(
      appName: 'Sampo',
      packageName: 'local.sampo.test',
      version: '1.1.1',
      buildNumber: '1101',
      buildSignature: '',
    );
  });

  tearDown(() async {
    API.simulateOffline = false;
    NotificationsService.instance.onLogout();
    API.baseUrl = previousBaseUrl;
    API.retryConnectionNow();
    GlobalState.authUser = null;
    await Hive.close();
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  test(
    'единый источник queueIndicators и нижняя строка GlobalState.debug '
    'синхронно отражают добавление, переход в отправку, отказ сети и подтверждение',
    () async {
      await signInBeforeProvider(uuid: 'user-a');
      final dp = await testDataProvider();
      GlobalState.dataProvider = dp;

      final history = <QueueIndicatorsSnapshot>[];
      void listener() => history.add(dp.queueIndicators.value);
      dp.queueIndicators.addListener(listener);
      addTearDown(() => dp.queueIndicators.removeListener(listener));

      expect(dp.queueIndicators.value.scansTotal, 0);
      expect(GlobalState.debug.value, contains('Осмотров не отправлено: 0'));

      // 1. Добавление осмотра в очередь.
      final s = _scan('task-1');
      await dp.scanBox.put(s.key(), s);
      await Future<void>.delayed(Duration.zero);
      expect(dp.queueIndicators.value.scansTotal, 1);
      expect(dp.queueIndicators.value.scansInFlight, 0);
      expect(GlobalState.debug.value, contains('Осмотров не отправлено: 1'));

      // 2. Переход «в полёт» (scanPendingBox) — общий счётчик не проседает до 0!
      await dp.scanPendingBox.put(s.key(), s);
      await dp.scanBox.delete(s.key());
      await Future<void>.delayed(Duration.zero);
      expect(dp.queueIndicators.value.scansTotal, 1);
      expect(dp.queueIndicators.value.scansInFlight, 1);
      expect(GlobalState.debug.value, contains('Осмотров не отправлено: 1'));

      // 3. Отказ сети — возврат из pending в scanBox.
      await dp.scanBox.put(s.key(), s);
      await dp.scanPendingBox.delete(s.key());
      await Future<void>.delayed(Duration.zero);
      expect(dp.queueIndicators.value.scansTotal, 1);
      expect(dp.queueIndicators.value.scansInFlight, 0);
      expect(GlobalState.debug.value, contains('Осмотров не отправлено: 1'));

      // 4. Подтверждение доставки сервером — запись удаляется, оба индикатора = 0.
      await dp.scanBox.delete(s.key());
      await Future<void>.delayed(Duration.zero);
      expect(dp.queueIndicators.value.scansTotal, 0);
      expect(dp.queueIndicators.value.scansInFlight, 0);
      expect(GlobalState.debug.value, contains('Осмотров не отправлено: 0'));
      expect(history, isNotEmpty);
    },
  );

  testWidgets(
    'открытый диалог «Сервис → Информация» и нижняя строка обновляются без '
    'повторного входа в раздел',
    (tester) async {
      final dp = (await tester.runAsync(() async {
        await signInBeforeProvider(uuid: 'user-a');
        await Hive.openBox<String>('strings', bytes: Uint8List(0));
        await Hive.openBox<String>('account_state', bytes: Uint8List(0));
        await Hive.openBox<Scan>('scans', bytes: Uint8List(0));
        await Hive.openBox<Scan>('pending_scans', bytes: Uint8List(0));
        return testDataProvider();
      }))!;
      GlobalState.dataProvider = dp;
      Settings.dataProvider = dp;
      API.simulateOffline = true;

      final router = GoRouter(
        initialLocation: '/actions',
        routes: [
          GoRoute(
            path: '/actions',
            builder: (_, __) => Column(
              children: [
                const Expanded(child: QRActions()),
                ValueListenableBuilder<String>(
                  valueListenable: GlobalState.debug,
                  builder: (_, text, __) => Text(
                    text,
                    key: const Key('bottom_debug_bar'),
                  ),
                ),
              ],
            ),
          ),
        ],
      );
      addTearDown(() {
        NotificationsService.instance.onLogout();
        router.dispose();
      });

      await tester.pumpWidget(
        Provider<DataProvider>.value(
          value: dp,
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.pumpAndSettle();

      // Разворачиваем «Сервис» и открываем «Информация».
      final serviceTile = find.text('Сервис');
      await tester.scrollUntilVisible(serviceTile, 200);
      await tester.ensureVisible(serviceTile);
      await tester.pumpAndSettle();
      await tester.tap(serviceTile);
      await tester.pumpAndSettle();

      final infoBtn = find.text(DialogStrings.infoTitle);
      await tester.scrollUntilVisible(infoBtn, 200);
      await tester.ensureVisible(infoBtn);
      await tester.pumpAndSettle();
      await tester.tap(infoBtn);
      await tester.pumpAndSettle();

      expect(
        find.textContaining('Осмотров не отправлено: 0', findRichText: true),
        findsAtLeastNWidgets(2),
      );

      // Добавляем осмотр при УЖЕ открытом окне «Информация»!
      final s = _scan('task-live');
      await tester.runAsync(() => dp.scanBox.put(s.key(), s));
      await tester.pumpAndSettle();

      expect(
        find.textContaining('Осмотров не отправлено: 1', findRichText: true),
        findsAtLeastNWidgets(2),
      );

      // Переход «в полёт» — открытое окно сразу показывает расшифровку «ждут повтора: 1»,
      // а нижняя строка продолжает показывать 1.
      await tester.runAsync(() async {
        await dp.scanPendingBox.put(s.key(), s);
        await dp.scanBox.delete(s.key());
      });
      await tester.pumpAndSettle();

      expect(
        find.textContaining(
          'Осмотров не отправлено: 1 (ждут повтора: 1)',
          findRichText: true,
        ),
        findsOneWidget,
      );
      expect(GlobalState.debug.value, contains('Осмотров не отправлено: 1'));

      // Подтверждение доставки — оба индикатора синхронно возвращаются к 0.
      await tester.runAsync(() => dp.scanPendingBox.delete(s.key()));
      await tester.pumpAndSettle();

      expect(
        find.textContaining('Осмотров не отправлено: 0', findRichText: true),
        findsAtLeastNWidgets(2),
      );
      NotificationsService.instance.onLogout();
    },
  );

  test(
    'queueIndicators учитывает staged-осмотры из журнала пакетов и не считает '
    'отклонённые дубликаты в pending как inFlight (A6)',
    () async {
      await signInBeforeProvider(uuid: 'user-a');
      final dp = await testDataProvider();
      GlobalState.dataProvider = dp;

      // 1. Staged-осмотр в журнале пакетов (ещё не разложен в scanBox).
      final stagedScan = _scan('task-staged');
      final bundle = InspectionSubmissionBundle(
        id: 'bundle-1',
        ownerUuid: 'user-a',
        ownerServer: API.baseUrl,
        usageUpdates: const [],
        periodicTasks: const [],
        scans: [stagedScan],
      );
      await dp.stringBox.put(bundle.storageKey, bundle.encode());
      await Future<void>.delayed(Duration.zero);
      expect(dp.queueIndicators.value.scansTotal, 1);

      await dp.stringBox.delete(bundle.storageKey);
      await Future<void>.delayed(Duration.zero);
      expect(dp.queueIndicators.value.scansTotal, 0);

      // 2. Дубликат ключа: в scanBox запись уже отклонена, а в scanPendingBox
      //    ещё лежит старая копия -> scansInFlight == 0, scansRejected == 1.
      final rejected = _scan('task-rej')..lastError = 'Недостаточно ЗИП';
      await dp.scanBox.put(rejected.key(), rejected);
      await dp.scanPendingBox.put(rejected.key(), _scan('task-rej'));
      await Future<void>.delayed(Duration.zero);

      expect(dp.queueIndicators.value.scansTotal, 1);
      expect(dp.queueIndicators.value.scansRejected, 1);
      expect(dp.queueIndicators.value.scansInFlight, 0);
      expect(dp.queueIndicators.value.scansTotal - dp.queueIndicators.value.scansRejected, 0);
    },
  );
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/src/data/data_provider.dart';
import 'package:qr_scan_industry/src/http/api.dart';
import 'package:qr_scan_industry/src/model/pending_repair_update.dart';
import 'package:qr_scan_industry/src/model/repair.dart';
import 'package:qr_scan_industry/src/model/scan.dart';
import 'package:qr_scan_industry/src/model/user.dart';
import 'package:qr_scan_industry/src/qr/scan_conflict_screen.dart';
import 'package:qr_scan_industry/strings.dart';

import 'support/test_data_provider.dart';

/// Возвращает настоящий `HttpClient` даже внутри `testWidgets` (где
/// `TestWidgetsFlutterBinding` подменяет `HttpOverrides` на заглушку 400).
class _RealHttpOverrides extends HttpOverrides {}

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    HttpOverrides.global = _RealHttpOverrides();
    Hive.registerAdapter(UserAdapter(), override: true);
    Hive.registerAdapter(ScanAdapter(), override: true);
    Hive.registerAdapter(RepairAdapter(), override: true);
    Hive.registerAdapter(RepairConsumptionAdapter(), override: true);
    Hive.registerAdapter(RepairPhotoAdapter(), override: true);
    Hive.registerAdapter(PendingRepairUpdateAdapter(), override: true);
  });

  group('Надёжность ручного повтора очередей', () {
    late Directory dir;
    late HttpServer server;
    late String previousBaseUrl;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('manual_retry_outbox');
      Hive.init(dir.path);
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      dotenv.testLoad(
        fileInput: 'API_ENDPOINT=http://127.0.0.1:${server.port}',
      );
      previousBaseUrl = API.baseUrl;
      API.baseUrl = 'http://127.0.0.1:${server.port}';
      API.simulateOffline = false;
      API.retryConnectionNow();
    });

    tearDown(() async {
      API.simulateOffline = false;
      API.retryConnectionNow();
      API.baseUrl = previousBaseUrl;
      await server.close(force: true).timeout(const Duration(seconds: 2));
      await Hive.close().timeout(const Duration(seconds: 2));
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    });

    Future<DataProvider> openProvider() async {
      final user = User(username: 'walker1', role: 'walker')
        ..uuid = testOwner
        ..JWTToken = 'jwt-$testOwner';
      final userBox = await Hive.openBox<User>('users');
      await userBox.put('auth_user', user);
      final provider = await testDataProvider();
      GlobalState.dataProvider = provider;
      GlobalState.authUser = user;
      return provider;
    }

    Scan makeRejectedScan({
      required String key,
      String taskUuid = 'task-1',
      String? lastError = ScanQueueStrings.errorTakenByOther,
    }) =>
        Scan(
          files: const [],
          equipmentUuid: 'eq-1',
          equipmentName: 'Линия увлажнения',
          taskUuid: taskUuid,
          taskTitle: 'Осмотр линии',
          resultStatus: 'closed',
          comment: 'осмотрен',
          lastError: lastError,
          eventId: 'ev-$key',
          storageKey: key,
          ownerUuid: testOwner,
          ownerServer: API.baseUrl,
        );

    test(
      'retryRejectedScan сбрасывает 30-секундное окно недоступности и доставляет осмотр',
      () async {
        server.listen((req) async {
          await req.drain<void>();
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'uuid': req.uri.pathSegments.last}));
          await req.response.close();
        });

        final provider = await openProvider();
        final scan = makeRejectedScan(key: 'scan-offline-window');
        await provider.scanBox.put(scan.key(), scan);

        // Сервер «недавно не отвечал» — ручной повтор обязан пробить окно.
        API.markServerUnreachable();
        expect(API.isServerKnownUnreachable, isTrue);

        final outcome = await provider.retryRejectedScan(scan.key());
        expect(outcome, ScanRetryOutcome.delivered);
        expect(API.isServerKnownUnreachable, isFalse);
        expect(provider.scanBox.containsKey(scan.key()), isFalse);
        expect(provider.scanPendingBox.containsKey(scan.key()), isFalse);
      },
    );

    test(
      'retryRejectedScan возвращает rejected при повторном отказе и deferred при обрыве связи',
      () async {
        server.listen((req) async {
          await req.drain<void>();
          req.response
            ..statusCode = 403
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'code': 'already_taken',
              'detail': 'Task is taken by another executor',
            }));
          await req.response.close();
        });

        final provider = await openProvider();
        final scan = makeRejectedScan(key: 'scan-re-rejected');
        await provider.scanBox.put(scan.key(), scan);

        final rejectedOutcome = await provider.retryRejectedScan(scan.key());
        expect(rejectedOutcome, ScanRetryOutcome.rejected);
        expect(
          provider.scanBox.get(scan.key())?.lastError,
          ScanQueueStrings.errorTakenByOther,
        );

        API.simulateOffline = true;
        final deferredOutcome = await provider.retryRejectedScan(scan.key());
        expect(deferredOutcome, ScanRetryOutcome.deferred);
        expect(provider.scanBox.containsKey(scan.key()), isFalse);
        expect(provider.scanPendingBox.containsKey(scan.key()), isTrue);
      },
    );

    test(
      'syncScansFresh(requeueKey: keyA) возвращает из pending только keyA и не трогает таймер keyB',
      () async {
        final hitTasks = <String>[];
        server.listen((req) async {
          await req.drain<void>();
          hitTasks.add(req.uri.path);
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'uuid': req.uri.pathSegments.last}));
          await req.response.close();
        });

        final provider = await openProvider();
        final scanA = makeRejectedScan(
          key: 'scan-a',
          taskUuid: 'task-a',
          lastError: null,
        );
        final scanB = makeRejectedScan(
          key: 'scan-b',
          taskUuid: 'task-b',
          lastError: null,
        );
        final recentTs = DateTime.now().millisecondsSinceEpoch.toString();
        await provider.scanPendingBox.put(scanA.key(), scanA);
        await provider.stringBox.put('scan_pending_${scanA.key()}', recentTs);
        await provider.scanPendingBox.put(scanB.key(), scanB);
        await provider.stringBox.put('scan_pending_${scanB.key()}', recentTs);

        await provider.syncScansFresh(requeueKey: scanA.key());

        expect(hitTasks, ['/v1/company/fault_inspections/task-a']);
        expect(provider.scanPendingBox.containsKey(scanA.key()), isFalse);
        expect(provider.scanPendingBox.containsKey(scanB.key()), isTrue);
      },
    );

    test(
      'retryNoRightsRejections чистит устаревший дубликат в scanPendingBox под замком',
      () async {
        final provider = await openProvider();
        final scan = makeRejectedScan(
          key: 'scan-no-rights',
          lastError: ScanQueueStrings.errorNoRights,
        );
        final stalePending = makeRejectedScan(
          key: 'scan-no-rights',
          lastError: null,
        );
        await provider.scanBox.put(scan.key(), scan);
        await provider.scanPendingBox.put(scan.key(), stalePending);
        await provider.stringBox.put('scan_pending_${scan.key()}', '123');

        final cleared = await provider.retryNoRightsRejections();
        expect(cleared, 1);
        expect(provider.scanBox.get(scan.key())?.isRejected, isFalse);
        expect(provider.scanPendingBox.containsKey(scan.key()), isFalse);
        expect(
          provider.stringBox.containsKey('scan_pending_${scan.key()}'),
          isFalse,
        );
      },
    );

    test(
      'syncPendingRepairUpdatesFresh не теряет правку, если в этот момент уже идёт фоновый проход',
      () async {
        final firstPatchStarted = Completer<void>();
        final releaseFirstPatch = Completer<void>();
        final patchedRepairs = <String>[];

        server.listen((req) async {
          await req.drain<void>();
          final path = req.uri.path;
          if (req.method == 'PATCH' && path.endsWith('/r-1')) {
            patchedRepairs.add('r-1');
            if (!firstPatchStarted.isCompleted) firstPatchStarted.complete();
            await releaseFirstPatch.future;
          } else if (req.method == 'PATCH' && path.endsWith('/r-2')) {
            patchedRepairs.add('r-2');
          }
          final uuid = path.endsWith('/r-2') ? 'r-2' : 'r-1';
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'uuid': uuid,
              'id': uuid == 'r-2' ? 2 : 1,
              'equipment_uuid': 'eq-1',
              'equipment_name': 'Насос',
              'status': 'open',
              'started_at': '2026-12-01T10:00:00Z',
              'comment': 'ok',
              'actual_consumptions': const [],
              'photos': const [],
            }));
          await req.response.close();
        });

        final provider = await openProvider();
        final update1 = PendingRepairUpdate(
          repairUuid: 'r-1',
          repairId: 1,
          equipmentName: 'Насос 1',
          baseStatus: RepairStatuses.open,
          createdAt: DateTime.utc(2026, 12, 1, 10),
          comment: 'первая правка',
          ownerUuid: testOwner,
          ownerServer: API.baseUrl,
        );
        final update2 = PendingRepairUpdate(
          repairUuid: 'r-2',
          repairId: 2,
          equipmentName: 'Насос 2',
          baseStatus: RepairStatuses.open,
          createdAt: DateTime.utc(2026, 12, 1, 11),
          comment: 'вторая правка',
          ownerUuid: testOwner,
          ownerServer: API.baseUrl,
        ).markRejected(reason: 'Временный отказ');

        await provider.pendingRepairUpdateBox.put(
          provider.updateKeyOf(update1),
          update1,
        );
        await provider.pendingRepairUpdateBox.put(
          provider.updateKeyOf(update2),
          update2,
        );

        // Запускаем фоновый проход: он берёт r-1 и пропускает отклонённый r-2.
        final backgroundPass = provider.syncPendingRepairUpdates();
        await firstPatchStarted.future;

        // Во время идущего фона пользователь жмёт «Повторить» по r-2.
        final manualRetry = provider.retryPendingRepairUpdate('r-2');

        releaseFirstPatch.complete();
        await Future.wait([backgroundPass, manualRetry]);

        expect(patchedRepairs, ['r-1', 'r-2']);
        expect(provider.pendingUpdateFor('r-1'), isNull);
        expect(provider.pendingUpdateFor('r-2'), isNull);
      },
    );
  });

  group('ScanConflictScreen widget reliability', () {
    late Directory dir;
    late HttpServer server;
    late String previousBaseUrl;
    late Future<void> Function(HttpRequest req) onRequest;
    Completer<void>? activeGate;

    setUp(() async {
      final previousOverrides = HttpOverrides.current;
      HttpOverrides.global = _RealHttpOverrides();
      dir = await Directory.systemTemp.createTemp('scan_conflict_widget');
      Hive.init(dir.path);
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      onRequest = (req) async {
        await req.drain<void>();
        req.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write(jsonEncode(const <dynamic>[]));
        await req.response.close();
      };
      server.listen((req) => onRequest(req));
      dotenv.testLoad(
        fileInput: 'API_ENDPOINT=http://127.0.0.1:${server.port}',
      );
      previousBaseUrl = API.baseUrl;
      API.baseUrl = 'http://127.0.0.1:${server.port}';
      API.simulateOffline = false;
      API.retryConnectionNow();
      // Открываем рабочие боксы в памяти (`bytes: Uint8List(0)`): в `testWidgets`
      // запись в файловый бокс Hive из `FakeAsync` может задерживать `Hive.close()`.
      await Hive.openBox<Scan>('scans', bytes: Uint8List(0));
      await Hive.openBox<Scan>('pending_scans', bytes: Uint8List(0));
      await Hive.openBox<String>('strings', bytes: Uint8List(0));
      await Hive.openBox<String>('account_state', bytes: Uint8List(0));
      await Hive.openBox<User>('users', bytes: Uint8List(0));
      // Прогреваем ленивый `API._client` в корневой зоне до входа в `FakeAsync`.
      try {
        await API().getEquipmentComponents('__warmup__');
      } catch (_) {} finally {
        HttpOverrides.global = previousOverrides;
      }
      API.retryConnectionNow();
    });

    tearDown(() async {
      if (activeGate != null && !activeGate!.isCompleted) {
        activeGate!.complete();
      }
      activeGate = null;
      await server.close(force: true);
      API.simulateOffline = false;
      API.retryConnectionNow();
      API.baseUrl = previousBaseUrl;
      await Hive.close();
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    });

    Future<(DataProvider, Scan)> seedAndOpen(
      WidgetTester tester, {
      required Scan scan,
    }) async {
      final provider = await tester.runAsync(() async {
        final user = User(username: 'walker1', role: 'walker')
          ..uuid = testOwner
          ..JWTToken = 'jwt-$testOwner';
        final userBox = await Hive.openBox<User>('users');
        await userBox.put('auth_user', user);
        final dp = await testDataProvider();
        GlobalState.dataProvider = dp;
        GlobalState.authUser = user;
        await dp.scanBox.put(scan.key(), scan);
        return dp;
      });

      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => ScanConflictScreen(scan: scan),
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      return (provider!, scan);
    }

    Scan makeConflictScan(String key) => Scan(
          files: const [],
          equipmentUuid: 'eq-1',
          equipmentName: 'Линия системы увлажнения воздуха ЦМ',
          taskUuid: 'task-1',
          taskTitle: 'Осмотр линии на герметичность',
          resultStatus: 'closed',
          comment: 'осмотрен',
          lastError: ScanQueueStrings.errorTakenByOther,
          eventId: 'ev-$key',
          storageKey: key,
          ownerUuid: testOwner,
          ownerServer: API.baseUrl,
        );

    testWidgets(
      'во время повтора удерживает исходную причину, показывает спиннер, а при повторном отказе возвращает кнопки и показывает снекбар',
      (tester) async {
        final requestArrived = Completer<void>();
        final releaseResponse = Completer<void>();
        activeGate = releaseResponse;
        final previousOverrides = HttpOverrides.current;
        HttpOverrides.global = _RealHttpOverrides();
        addTearDown(() => HttpOverrides.global = previousOverrides);

        onRequest = (req) async {
          await req.drain<void>();
          if (!req.uri.path.contains('/fault_inspections/')) {
            req.response
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..write(jsonEncode(const <dynamic>[]));
            await req.response.close();
            return;
          }
          if (!requestArrived.isCompleted) requestArrived.complete();
          await releaseResponse.future;
          req.response
            ..statusCode = 403
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'code': 'already_taken',
              'detail': 'Task is taken by another executor',
            }));
          await req.response.close();
        };

        addTearDown(() {
          if (!releaseResponse.isCompleted) releaseResponse.complete();
        });

        await seedAndOpen(tester, scan: makeConflictScan('ui-retry-1'));

        expect(find.text(ScanConflictStrings.takenByOtherHint), findsOneWidget);
        expect(find.text(ScanConflictStrings.genericHint), findsNothing);

        await tester.tap(find.text(ScanConflictStrings.retry));
        for (var i = 0; i < 50 && !requestArrived.isCompleted; i++) {
          await tester.pump();
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
        }
        expect(requestArrived.isCompleted, isTrue);
        await tester.pump();

        // Пока запрос летит, lastError в Hive уже null, но экран НЕ прыгает на
        // genericHint и показывает явный индикатор отправки.
        expect(find.text(ScanConflictStrings.takenByOtherHint), findsOneWidget);
        expect(find.text(ScanConflictStrings.genericHint), findsNothing);
        expect(find.text(ScanConflictStrings.sending), findsOneWidget);
        expect(find.byType(CircularProgressIndicator), findsOneWidget);

        releaseResponse.complete();
        for (var i = 0; i < 50; i++) {
          await tester.pump();
          if (find.text(ScanConflictStrings.retry).evaluate().isNotEmpty) break;
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
        }
        await tester.pumpAndSettle();

        // После повторного отказа остаёмся на экране, кнопки снова активны,
        // причина видна и в плашке, и в снекбаре.
        expect(find.byType(ScanConflictScreen), findsOneWidget);
        expect(find.text(ScanConflictStrings.retry), findsOneWidget);
        expect(find.text(ScanConflictStrings.sending), findsNothing);
        expect(
          find.text(ScanQueueStrings.errorTakenByOther),
          findsNWidgets(2),
        );
        // Сбрасываем 20-секундный idleTimeout keep-alive таймер HttpClient в FakeAsync.
        await tester.pump(const Duration(seconds: 25));
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
      },
    );

    testWidgets(
      'при отсутствии связи закрывает экран конфликта и показывает пояснение про очередь',
      (tester) async {
        API.simulateOffline = true;
        await seedAndOpen(tester, scan: makeConflictScan('ui-retry-offline'));

        await tester.runAsync(() async {
          await tester.tap(find.text(ScanConflictStrings.retry));
          await Future<void>.delayed(const Duration(milliseconds: 200));
        });
        await tester.pumpAndSettle();

        expect(find.byType(ScanConflictScreen), findsNothing);
        expect(find.text(ScanConflictStrings.deferredOffline), findsOneWidget);
      },
    );
  });
}

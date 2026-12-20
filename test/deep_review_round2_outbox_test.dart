import 'dart:convert';
import 'dart:io';

import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/settings.dart';
import 'package:qr_scan_industry/src/data/data_provider.dart';
import 'package:qr_scan_industry/src/http/api.dart';
import 'package:qr_scan_industry/src/model/pending_repair.dart';
import 'package:qr_scan_industry/src/model/pending_repair_update.dart';
import 'package:qr_scan_industry/src/model/periodic_task_request.dart';
import 'package:qr_scan_industry/src/model/repair.dart';
import 'package:qr_scan_industry/src/model/repair_conflict.dart';
import 'package:qr_scan_industry/src/model/user.dart';
import 'package:qr_scan_industry/src/repairs/repair_error_messages.dart';
import 'package:qr_scan_industry/strings.dart';

import 'support/test_data_provider.dart';

void main() {
  const owner = 'user-r2-outbox';

  setUpAll(() {
    dotenv.testLoad(fileInput: 'API_ENDPOINT=http://127.0.0.1:1\n');
    Hive.registerAdapter(UserAdapter(), override: true);
    Hive.registerAdapter(PeriodicTaskRequestAdapter(), override: true);
    Hive.registerAdapter(RepairAdapter(), override: true);
    Hive.registerAdapter(RepairConsumptionAdapter(), override: true);
    Hive.registerAdapter(RepairPhotoAdapter(), override: true);
    Hive.registerAdapter(RepairNormItemAdapter(), override: true);
    Hive.registerAdapter(PendingRepairAdapter(), override: true);
    Hive.registerAdapter(PendingRepairUpdateAdapter(), override: true);
  });

  group('Глубокое ревью (раунд 2) — очереди и классификация конфликтов', () {
    late Directory dir;
    late HttpServer server;
    late String previousBaseUrl;
    var providerOpened = false;

    setUp(() async {
      providerOpened = false;
      dir = await Directory.systemTemp.createTemp('deep_review_r2_outbox_');
      Hive.init(dir.path);
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      previousBaseUrl = API.baseUrl;
      API.baseUrl = 'http://127.0.0.1:${server.port}';
      API.simulateOffline = false;
      API.retryConnectionNow();
    });

    tearDown(() async {
      await server.close(force: true);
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

    Future<DataProvider> initProvider() async {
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

    test(
      'syncPeriodicTasks и retryRejectedProblemReportNow при 401 возвращают '
      'заявку в основной бокс и поднимают authExpired',
      () async {
        server.listen((req) async {
          req.response.statusCode = 401;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({'detail': 'Token expired'}));
          await req.response.close();
        });

        final dp = await initProvider();
        final reqTask = PeriodicTaskRequest(
          equipmentUuid: 'eq-1',
          title: 'Проблема',
          description: 'Течь масла',
          periodicityRule: 'once',
          nextDueAt: '2026-12-20T10:00:00.000Z',
          params: const {'target_type': 'ad_hoc', 'priority': 'high'},
          photos: const [],
          eventId: 'ev-401',
          ownerUuid: owner,
          ownerServer: API.baseUrl,
        ).withRejection('Прежний отказ');
        await dp.periodicTaskBox.put(reqTask.key(), reqTask);

        final outcome = await dp.retryRejectedProblemReportNow(reqTask.key());

        expect(outcome, QueueRetryOutcome.authExpired);
        expect(dp.authExpired.value, isTrue);
        expect(dp.periodicTaskPendingBox.containsKey(reqTask.key()), isFalse);
        final saved = dp.periodicTaskBox.get(reqTask.key());
        expect(saved, isNotNull);
        expect(saved!.isRejected, isFalse);
        expect(
          dp.stringBox.containsKey('periodic_task_pending_${reqTask.key()}'),
          isFalse,
        );
      },
    );

    test(
      'resendRepairUpdateOverServer при 401 на getRepairEditState поднимает '
      'authExpired без неперехваченного исключения',
      () async {
        server.listen((req) async {
          req.response.statusCode = 401;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({'detail': 'Token expired'}));
          await req.response.close();
        });

        final dp = await initProvider();
        final update = PendingRepairUpdate(
          repairUuid: 'rep-401',
          repairId: 77,
          equipmentName: 'Насос Н-1',
          baseStatus: 'open',
          createdAt: DateTime.utc(2026, 12, 20, 10),
          comment: 'Замена сальника',
          consumptions: const [],
          lastError: RepairCardStrings.changedOnServerReason,
          conflictKind: RepairConflictKind.changedOnServer.code,
          serverEtag: 'W/"weak-old"',
          serverState: null,
          ownerUuid: owner,
          ownerServer: API.baseUrl,
        );
        await dp.savePendingRepairUpdate(update);

        await dp.resendRepairUpdateOverServer('rep-401');

        expect(dp.authExpired.value, isTrue);
      },
    );

    test(
      'resolveDraftConflictKind не возвращает componentUnavailable/normUnavailable '
      'для черновика с заполненным serverUuid',
      () {
        final createdComp = PendingRepair(
          localId: 'd-1',
          equipmentUuid: 'eq-1',
          equipmentName: 'Станок 1',
          serverUuid: 'srv-1',
          startedAt: DateTime.utc(2026, 12, 20),
          createdAt: DateTime.utc(2026, 12, 20),
          lastError: repairDraftComponentUnavailableMessage,
          conflictKind: RepairConflictKind.componentUnavailable.code,
        );
        final createdNorm = PendingRepair(
          localId: 'd-2',
          equipmentUuid: 'eq-1',
          equipmentName: 'Станок 1',
          serverUuid: 'srv-2',
          startedAt: DateTime.utc(2026, 12, 20),
          createdAt: DateTime.utc(2026, 12, 20),
          lastError: repairDraftNormUnavailableMessage,
          conflictKind: null,
        );
        expect(
          resolveDraftConflictKind(createdComp),
          RepairConflictKind.other,
        );
        expect(
          resolveDraftConflictKind(createdNorm),
          RepairConflictKind.other,
        );
      },
    );
  });
}

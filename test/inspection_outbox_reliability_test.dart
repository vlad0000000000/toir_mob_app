import 'dart:convert';
import 'dart:io';

import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/src/data/data_provider.dart';
import 'package:qr_scan_industry/src/data/inspection_submission_journal.dart';
import 'package:qr_scan_industry/src/data/problem_report_photos.dart';
import 'package:qr_scan_industry/src/http/api.dart';
import 'package:qr_scan_industry/src/model/periodic_task_request.dart';
import 'package:qr_scan_industry/src/model/scan.dart';
import 'package:qr_scan_industry/src/model/task.dart';
import 'package:qr_scan_industry/src/model/task_access.dart';
import 'package:qr_scan_industry/src/model/usage_update.dart';
import 'package:qr_scan_industry/src/model/user.dart';
import 'package:qr_scan_industry/src/qr/scan_error_messages.dart';
import 'package:qr_scan_industry/strings.dart';

import 'support/test_data_provider.dart';

/// Обёртка над реальным `Box<String>`, позволяющая управлять сбоем `delete`
/// записи журнала пакета (для проверки удержания `_stagingQueueKeys` и
/// продолжения пакета при синхронизации).
class _FlakyJournalDeleteBox implements Box<String> {
  final Box<String> _inner;
  bool failDelete = true;

  _FlakyJournalDeleteBox(this._inner);

  @override
  Future<void> delete(dynamic key) async {
    if (failDelete &&
        key is String &&
        key.startsWith(inspectionSubmissionBundlePrefix)) {
      throw const FileSystemException('Simulated Hive delete failure');
    }
    return _inner.delete(key);
  }

  @override
  bool containsKey(dynamic key) => _inner.containsKey(key);

  @override
  String? get(dynamic key, {String? defaultValue}) =>
      _inner.get(key, defaultValue: defaultValue);

  @override
  Iterable<dynamic> get keys => _inner.keys;

  @override
  Future<void> put(dynamic key, String value) => _inner.put(key, value);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Обёртка над `accountStateBox`, падающая один раз при записи `closed_task_`.
class _FailOnceClosedMarkBox implements Box<String> {
  final Box<String> _inner;
  bool failClosedMarkPut = true;

  _FailOnceClosedMarkBox(this._inner);

  @override
  Future<void> put(dynamic key, String value) async {
    if (failClosedMarkPut &&
        key is String &&
        key.startsWith('closed_task_')) {
      failClosedMarkPut = false;
      throw const FileSystemException('Simulated accountStateBox put failure');
    }
    return _inner.put(key, value);
  }

  @override
  Future<void> delete(dynamic key) => _inner.delete(key);

  @override
  bool containsKey(dynamic key) => _inner.containsKey(key);

  @override
  String? get(dynamic key, {String? defaultValue}) =>
      _inner.get(key, defaultValue: defaultValue);

  @override
  Iterable<dynamic> get keys => _inner.keys;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('Устойчивость очереди осмотров (пункты 1, 2 и 6)', () {
    late Directory dir;
    late HttpServer server;
    late String previousBaseUrl;

    setUpAll(() {
      Hive.registerAdapter(UserAdapter(), override: true);
      Hive.registerAdapter(ScanAdapter(), override: true);
      Hive.registerAdapter(UsageUpdateAdapter(), override: true);
      Hive.registerAdapter(PeriodicTaskRequestAdapter(), override: true);
      Hive.registerAdapter(TaskAdapter(), override: true);
    });

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('inspection_reliability');
      Hive.init(dir.path);
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      dotenv.testLoad(
        fileInput: 'API_ENDPOINT=http://127.0.0.1:${server.port}',
      );
      previousBaseUrl = API.baseUrl;
      API.baseUrl = 'http://127.0.0.1:${server.port}';
      API.retryConnectionNow();
    });

    tearDown(() async {
      await server.close(force: true);
      API.baseUrl = previousBaseUrl;
      API.retryConnectionNow();
      GlobalState.authUser = null;
      await Hive.close();
      await dir.delete(recursive: true);
    });

    Future<DataProvider> openProvider({
      String userUuid = testOwner,
      String username = 'walker1',
    }) async {
      final user = User(username: username, role: 'walker')
        ..uuid = userUuid
        ..JWTToken = 'jwt-$userUuid';
      final userBox = await Hive.openBox<User>('users');
      await userBox.put('auth_user', user);
      final provider = await testDataProvider();
      GlobalState.dataProvider = provider;
      GlobalState.authUser = user;
      return provider;
    }

    test(
      'два офлайн-осмотра разных компонентов с одинаковым комментарием '
      'не затирают друг друга, переживают перезапуск и каждый уходит один раз '
      'даже при потере ответа',
      () async {
        final acceptedByKey = <String, String>{};
        var firstRequestDropped = false;
        var totalAttempts = 0;

        server.listen((req) async {
          final body = await utf8.decoder.bind(req).join();
          req.response.headers.contentType = ContentType.json;
          if (req.uri.path == '/v1/company/fault_inspections/' &&
              req.method == 'POST') {
            totalAttempts++;
            final idemp = req.headers.value('idempotency-key') ?? '';
            // Имитируем потерю ответа сервера на самой первой попытке:
            // сервер уже зафиксировал событие по Idempotency-Key, но ответ
            // оборвался на сети.
            acceptedByKey.putIfAbsent(idemp, () => body);
            if (!firstRequestDropped) {
              firstRequestDropped = true;
              req.response
                ..statusCode = 502
                ..write('{"detail":"bad gateway"}');
              await req.response.close();
              return;
            }
            req.response
              ..statusCode = 200
              ..write('{"uuid":"insp-$idemp"}');
            await req.response.close();
            return;
          }
          req.response
            ..statusCode = 200
            ..write('[]');
          await req.response.close();
        });

        var provider = await openProvider();
        final engineScan = Scan(
          files: const [],
          equipmentUuid: 'eq-1',
          resultStatus: 'closed',
          comment: 'Проверено',
          faultUuid: '',
          periodicTaskUuid: '',
          taskUuid: '',
          componentUuid: 'c-engine',
          componentPath: 'Двигатель',
          eventId: Scan.newEventId(),
        );
        final gearboxScan = Scan(
          files: const [],
          equipmentUuid: 'eq-1',
          resultStatus: 'closed',
          comment: 'Проверено',
          faultUuid: '',
          periodicTaskUuid: '',
          taskUuid: '',
          componentUuid: 'c-gearbox',
          componentPath: 'Редуктор',
          eventId: Scan.newEventId(),
        );

        await provider.addScan(engineScan);
        await provider.addScan(gearboxScan);

        expect(engineScan.key(), isNot(gearboxScan.key()));
        expect(provider.scanBox.length, 2);

        // Холодный перезапуск Hive: оба осмотра и их неизменяемые ключи целы.
        await Hive.close();
        provider = await openProvider();
        expect(provider.scanBox.length, 2);
        expect(
          provider.scanBox.values.map((s) => s.componentUuid).toSet(),
          {'c-engine', 'c-gearbox'},
        );

        // Первый проход: один осмотр получает 502 (уходит в pending), второй 200.
        await provider.syncScansFresh();
        expect(provider.scanBox.length, 0);
        expect(provider.scanPendingBox.length, 1);

        // Повторная отправка после возврата из pending: сервер дедуплицирует
        // по тому же Idempotency-Key и подтверждает доставку.
        await provider.syncScansFresh(requeuePendingNow: true);
        expect(provider.scanBox.isEmpty, isTrue);
        expect(provider.scanPendingBox.isEmpty, isTrue);
        expect(totalAttempts, 3);
        expect(acceptedByKey.length, 2);
        expect(
          acceptedByKey.keys.toSet(),
          {engineScan.eventId, gearboxScan.eventId},
        );
        expect(
          acceptedByKey.values.any((b) => b.contains('c-engine')),
          isTrue,
        );
        expect(
          acceptedByKey.values.any((b) => b.contains('c-gearbox')),
          isTrue,
        );
      },
    );

    test(
      'старые записи Scan без storageKey сохраняют прежний ключ Hive и '
      'корректно отправляются',
      () async {
        final receivedEventIds = <String>[];
        server.listen((req) async {
          await req.drain<void>();
          req.response.headers.contentType = ContentType.json;
          if (req.uri.path == '/v1/company/fault_inspections/' &&
              req.method == 'POST') {
            receivedEventIds.add(req.headers.value('idempotency-key') ?? '');
            req.response
              ..statusCode = 200
              ..write('{"uuid":"insp-legacy"}');
            await req.response.close();
            return;
          }
          req.response.write('[]');
          await req.response.close();
        });

        final provider = await openProvider();
        final legacy = Scan(
          files: const [],
          equipmentUuid: 'eq-1',
          resultStatus: 'closed',
          comment: 'Старый осмотр',
          faultUuid: '',
          periodicTaskUuid: '',
          taskUuid: '',
          ownerUuid: testOwner,
          ownerServer: API.baseUrl,
        );
        final legacyKey = legacy.key();
        // Кладём напрямую в бокс, как это делала прошлая версия без storageKey.
        await provider.scanBox.put(legacyKey, legacy);

        await provider.syncScansFresh();

        expect(provider.scanBox.isEmpty, isTrue);
        expect(provider.scanPendingBox.isEmpty, isTrue);
        expect(receivedEventIds, hasLength(1));
        expect(receivedEventIds.single, isNotEmpty);
      },
    );

    test(
      'пакет «Другое» + наработка дораскладывается после обрыва процесса '
      'посреди сохранения без дублей',
      () async {
        var provider = await openProvider();
        final stamp = provider.queueStamp();
        final scanEventId = Scan.newEventId();
        final usage = UsageUpdate(
          usageParameterUuid: 'param-1',
          usageParameterValue: 120.5,
          equipmentUuid: 'eq-1',
          createdAt: '2026-12-03T10:00:00Z',
        );
        final scan = Scan(
          files: const ['photo-1.jpg'],
          equipmentUuid: 'eq-1',
          resultStatus: 'closed',
          comment: 'Шум подшипника',
          priority: 'high',
          faultUuid: '',
          isOtherFault: true,
          periodicTaskUuid: '',
          taskUuid: '',
          componentUuid: 'c-1',
          componentPath: 'Привод › Подшипник',
          eventId: scanEventId,
        );
        final periodicTask = PeriodicTaskRequest(
          equipmentUuid: 'eq-1',
          title: 'Проблема',
          description: 'Шум подшипника',
          periodicityRule: 'once',
          nextDueAt: '2026-12-03T10:00:00.000Z',
          params: const {'target_type': 'ad_hoc', 'priority': 'high'},
          photos: const ['photo-1.jpg'],
          eventId: Scan.newEventId(),
          componentUuid: 'c-1',
          componentPath: 'Привод › Подшипник',
          linkedScanEventId: scanEventId,
        );

        final bundle = provider.prepareInspectionSubmissionBundle(
          usageUpdates: [usage],
          periodicTasks: [periodicTask],
          scans: [scan],
          stamp: stamp,
        );
        // Пишем пакет в журнал и имитируем убийство процесса сразу после
        // записи заявки «Проблема», до записи осмотра и наработки.
        await provider.saveInspectionSubmissionBundle(bundle);
        await provider.addPeriodicTask(periodicTask, stamp: stamp);

        expect(provider.periodicTaskBox.length, 1);
        expect(provider.scanBox.isEmpty, isTrue);
        expect(provider.scanUsageBox.isEmpty, isTrue);
        expect(provider.stringBox.containsKey(bundle.storageKey), isTrue);

        // Холодный перезапуск и восстановление на старте.
        await Hive.close();
        provider = await openProvider();
        final recovered = await provider.recoverPendingInspectionSubmissions();

        expect(recovered, 1);
        expect(provider.periodicTaskBox.length, 1);
        expect(provider.scanBox.length, 1);
        expect(provider.scanUsageBox.length, 1);
        expect(provider.stringBox.containsKey(bundle.storageKey), isFalse);

        final restoredScan = provider.scanBox.values.single;
        expect(restoredScan.eventId, scanEventId);
        expect(restoredScan.storageKey, Scan.storageKeyForEventId(scanEventId));
        expect(restoredScan.componentUuid, 'c-1');
        expect(restoredScan.files, ['photo-1.jpg']);

        final restoredTask = provider.periodicTaskBox.values.single;
        expect(restoredTask.linkedScanEventId, scanEventId);
        expect(restoredTask.linkedScanDelivered, isFalse);

        // Повторный вызов идемпотентен.
        expect(await provider.recoverPendingInspectionSubmissions(), 0);
        expect(provider.periodicTaskBox.length, 1);
        expect(provider.scanBox.length, 1);
        expect(provider.scanUsageBox.length, 1);
      },
    );

    test(
      'подтверждённая доставка осмотра «Другое» отмечает linkedScanDelivered '
      'в связанной заявке и переживает перезапуск',
      () async {
        server.listen((req) async {
          await req.drain<void>();
          req.response.headers.contentType = ContentType.json;
          if (req.uri.path == '/v1/company/fault_inspections/' &&
              req.method == 'POST') {
            req.response
              ..statusCode = 200
              ..write('{"uuid":"insp-1"}');
            await req.response.close();
            return;
          }
          req.response.write('[]');
          await req.response.close();
        });

        var provider = await openProvider();
        final scanEventId = Scan.newEventId();
        final report = PeriodicTaskRequest(
          equipmentUuid: 'eq-1',
          title: 'Проблема',
          description: 'Течь',
          periodicityRule: 'once',
          nextDueAt: '2026-12-03T10:00:00.000Z',
          params: const {'target_type': 'ad_hoc', 'priority': 'high'},
          photos: const [],
          eventId: Scan.newEventId(),
          componentUuid: 'c-1',
          linkedScanEventId: scanEventId,
        ).withRejection('Компонент отключили');

        await provider.enqueueInspectionSubmission(
          usageUpdates: const [],
          periodicTasks: [report],
          scans: [
            Scan(
              files: const [],
              equipmentUuid: 'eq-1',
              resultStatus: 'closed',
              comment: 'Течь',
              faultUuid: '',
              periodicTaskUuid: '',
              taskUuid: '',
              eventId: scanEventId,
            ),
          ],
        );

        expect(
          provider.periodicTaskBox.values.single.linkedScanDelivered,
          isFalse,
        );

        final revBefore = provider.rejectedProblemReportsRevision.value;
        await provider.syncScansFresh();

        expect(provider.scanBox.isEmpty, isTrue);
        expect(
          provider.periodicTaskBox.values.single.linkedScanDelivered,
          isTrue,
        );
        expect(
          provider.rejectedProblemReportsRevision.value,
          greaterThan(revBefore),
        );

        // Переживает перезапуск Hive.
        await Hive.close();
        provider = await openProvider();
        expect(
          provider.periodicTaskBox.values.single.linkedScanDelivered,
          isTrue,
        );
      },
    );

    test(
      'восстановление журнала дописывает недостающие записи, но не затирает '
      'уже отклонённый осмотр или запись в pending',
      () async {
        var provider = await openProvider();
        final stamp = provider.queueStamp();
        final scanEventId = Scan.newEventId();
        final scan = Scan(
          files: const [],
          equipmentUuid: 'eq-1',
          resultStatus: 'closed',
          comment: 'Проблема на узле',
          faultUuid: '',
          periodicTaskUuid: '',
          taskUuid: '',
          componentUuid: 'c-1',
          eventId: scanEventId,
        );
        final periodicTask = PeriodicTaskRequest(
          equipmentUuid: 'eq-1',
          title: 'Проблема',
          description: 'Проблема на узле',
          periodicityRule: 'once',
          nextDueAt: '2026-12-03T10:00:00.000Z',
          params: const {'target_type': 'ad_hoc', 'priority': 'high'},
          photos: const [],
          eventId: Scan.newEventId(),
          componentUuid: 'c-1',
          linkedScanEventId: scanEventId,
        );

        final bundle = provider.prepareInspectionSubmissionBundle(
          usageUpdates: const [],
          periodicTasks: [periodicTask],
          scans: [scan],
          stamp: stamp,
        );
        await provider.saveInspectionSubmissionBundle(bundle);
        // Имитируем, что осмотр уже попал в бокс и получил отказ от сервера,
        // а заявка ещё не успела записаться до падения процесса.
        final rejectedCopy = scan.withComponent(scan.componentUuid, null)
          ..lastError = InspectionComponentStrings.inactive;
        await provider.scanBox.put(rejectedCopy.key(), rejectedCopy);

        await Hive.close();
        provider = await openProvider();
        expect(await provider.recoverPendingInspectionSubmissions(), 1);

        // Заявка дописана, а причина отказа у осмотра сохранена!
        expect(provider.periodicTaskBox.length, 1);
        expect(provider.scanBox.length, 1);
        expect(
          provider.scanBox.get(rejectedCopy.key())?.lastError,
          InspectionComponentStrings.inactive,
        );
      },
    );

    test(
      'ответ 410 прекращает повтор осмотра, но не помечает linkedScanDelivered, '
      'а тексты ProblemReportStrings не обещают отправленный осмотр',
      () async {
        server.listen((req) async {
          await req.drain<void>();
          req.response.headers.contentType = ContentType.json;
          if (req.uri.path == '/v1/company/fault_inspections/' &&
              req.method == 'POST') {
            req.response
              ..statusCode = 410
              ..write(jsonEncode({
                'detail':
                    'The inspection for this Idempotency-Key no longer exists',
              }));
            await req.response.close();
            return;
          }
          req.response.write('[]');
          await req.response.close();
        });

        final provider = await openProvider();
        final scanEventId = Scan.newEventId();
        final report = PeriodicTaskRequest(
          equipmentUuid: 'eq-1',
          title: 'Проблема',
          description: 'Удалённый осмотр',
          periodicityRule: 'once',
          nextDueAt: '2026-12-03T10:00:00.000Z',
          params: const {'target_type': 'ad_hoc', 'priority': 'high'},
          photos: const [],
          eventId: Scan.newEventId(),
          linkedScanEventId: scanEventId,
        ).withRejection(ProblemReportStrings.rejectedNotFound);

        await provider.enqueueInspectionSubmission(
          usageUpdates: const [],
          periodicTasks: [report],
          scans: [
            Scan(
              files: const [],
              equipmentUuid: 'eq-1',
              resultStatus: 'closed',
              comment: 'Удалённый осмотр',
              faultUuid: '',
              periodicTaskUuid: '',
              taskUuid: '',
              eventId: scanEventId,
            ),
          ],
        );

        await provider.syncScansFresh();

        // Повтор прекращён (осмотр убран из очереди), но linkedScanDelivered
        // остаётся false, потому что на сервере осмотр уже удалён (410).
        expect(provider.scanBox.isEmpty, isTrue);
        expect(provider.scanPendingBox.isEmpty, isTrue);
        expect(
          provider.periodicTaskBox.values.single.linkedScanDelivered,
          isFalse,
        );
        expect(
          isScanDeletedOnServer(
            'The inspection for this Idempotency-Key no longer exists',
          ),
          isTrue,
        );

        // Тексты отказов 404/403/4xx не обещают отправку осмотра без проверки,
        // а старые сохранённые строки нормализуются в актуальные.
        expect(
          ProblemReportStrings.rejectedNotFound,
          isNot(contains('Осмотр отправлен')),
        );
        expect(
          ProblemReportStrings.rejectedNoRights,
          isNot(contains('Осмотр отправлен')),
        );
        expect(
          ProblemReportStrings.rejectedOther,
          isNot(contains('Осмотр отправлен')),
        );
        expect(
          problemReportStoredReason(
            'У вашей роли нет права создавать задачу по проблеме. Осмотр '
            'отправлен, но задача не создана. Обратитесь к руководителю — '
            'после смены доступа заявка уйдёт сама.',
          ),
          ProblemReportStrings.rejectedNoRights,
        );
      },
    );

    test(
      'ошибка удаления записи журнала удерживает пакет в staging, а после '
      'восстановления диска синхронизация продолжает тот же пакет без перезапуска',
      () async {
        final sentEventIds = <String>[];
        server.listen((req) async {
          await req.drain<void>();
          req.response.headers.contentType = ContentType.json;
          if (req.uri.path == '/v1/company/fault_inspections/' &&
              req.method == 'POST') {
            sentEventIds.add(req.headers.value('idempotency-key') ?? '');
            req.response
              ..statusCode = 200
              ..write('{"uuid":"insp-1"}');
            await req.response.close();
            return;
          }
          req.response.write('[]');
          await req.response.close();
        });

        final user = User(username: 'walker1', role: 'walker')
          ..uuid = testOwner
          ..JWTToken = 'jwt-$testOwner';
        final userBox = await Hive.openBox<User>('users');
        await userBox.put('auth_user', user);
        final rawStrings = await Hive.openBox<String>('strings');
        final flakyStrings = _FlakyJournalDeleteBox(rawStrings);
        final provider = await testDataProvider(stringBox: flakyStrings);
        GlobalState.dataProvider = provider;
        GlobalState.authUser = user;

        final stamp = provider.queueStamp();
        final scan = Scan(
          files: const [],
          equipmentUuid: 'eq-1',
          resultStatus: 'closed',
          comment: 'Прямой осмотр',
          faultUuid: '',
          periodicTaskUuid: '',
          taskUuid: '',
          eventId: Scan.newEventId(),
        );
        final bundle = provider.prepareInspectionSubmissionBundle(
          usageUpdates: const [],
          periodicTasks: const [],
          scans: [scan],
          stamp: stamp,
        );

        await expectLater(
          provider.enqueuePreparedInspectionSubmission(bundle, stamp: stamp),
          throwsA(isA<FileSystemException>()),
        );

        // Пока ошибка удаления журнала сохраняется, синхронизация не падает
        // и не отправляет заблокированный пакет.
        expect(provider.scanBox.length, 1);
        expect(rawStrings.containsKey(bundle.storageKey), isTrue);
        expect(provider.isQueueKeyStaged(scan.key()), isTrue);
        await provider.syncScansFresh();
        expect(sentEventIds, isEmpty);

        // Как только временная ошибка Hive прошла (обходчик уже вышел из формы
        // и нажал «Синхронизировать данные»), очередь сама дораскладывает
        // пакет с тем же eventId и отправляет его без перезапуска приложения.
        flakyStrings.failDelete = false;
        await provider.syncScansFresh();
        expect(rawStrings.containsKey(bundle.storageKey), isFalse);
        expect(provider.isQueueKeyStaged(scan.key()), isFalse);
        expect(sentEventIds, [scan.eventId]);
        expect(provider.scanBox.isEmpty, isTrue);
      },
    );

    test(
      '«Сбросить осмотры» отменяет осмотр и в журнале пакетов, не давая '
      'перезапуску вернуть его в очередь, но сохраняет наработку и заявку',
      () async {
        var provider = await openProvider();
        final stamp = provider.queueStamp();
        final scanEventId = Scan.newEventId();
        final usage = UsageUpdate(
          usageParameterUuid: 'param-1',
          usageParameterValue: 500,
          equipmentUuid: 'eq-1',
          createdAt: '2026-12-03T11:00:00Z',
        );
        final periodicTask = PeriodicTaskRequest(
          equipmentUuid: 'eq-1',
          title: 'Проблема',
          description: 'Течь',
          periodicityRule: 'once',
          nextDueAt: '2026-12-03T11:00:00.000Z',
          params: const {'target_type': 'ad_hoc', 'priority': 'high'},
          photos: const [],
          eventId: Scan.newEventId(),
          linkedScanEventId: scanEventId,
        );
        final scan = Scan(
          files: const [],
          equipmentUuid: 'eq-1',
          resultStatus: 'closed',
          comment: 'Течь',
          faultUuid: '',
          periodicTaskUuid: 'pt-1',
          taskUuid: 't-reset',
          eventId: scanEventId,
        );
        final bundle = provider.prepareInspectionSubmissionBundle(
          usageUpdates: [usage],
          periodicTasks: [periodicTask],
          scans: [scan],
          stamp: stamp,
        );
        await provider.saveInspectionSubmissionBundle(bundle);
        await provider.addScan(scan, stamp: stamp);

        // Обходчик нажимает «Сбросить осмотры», пока пакет ещё в журнале.
        await provider.deleteMyScans();
        expect(provider.scanBox.isEmpty, isTrue);
        expect(provider.isTaskClosedLocally('t-reset'), isFalse);

        // Холодный перезапуск и восстановление журнала: удалённый осмотр
        // НЕ возвращается, а наработка и заявка пакета восстанавливаются.
        await Hive.close();
        provider = await openProvider();
        await provider.recoverPendingInspectionSubmissions();
        expect(provider.scanBox.isEmpty, isTrue);
        expect(provider.isTaskClosedLocally('t-reset'), isFalse);
        expect(provider.scanUsageBox.length, 1);
        expect(provider.periodicTaskBox.length, 1);
      },
    );

    test(
      'ошибка записи accountStateBox в markTaskClosedLocally не оставляет '
      'отметку только в памяти и повтор корректно сохраняет её на диск',
      () async {
        final user = User(username: 'walker1', role: 'walker')
          ..uuid = testOwner
          ..JWTToken = 'jwt-$testOwner';
        final userBox = await Hive.openBox<User>('users');
        await userBox.put('auth_user', user);
        final rawAccountState = await Hive.openBox<String>('account_state');
        final flakyState = _FailOnceClosedMarkBox(rawAccountState);
        var provider = await testDataProvider(accountStateBox: flakyState);
        GlobalState.dataProvider = provider;
        GlobalState.authUser = user;

        final stamp = provider.queueStamp();
        final taskScan = Scan(
          files: const [],
          equipmentUuid: 'eq-1',
          resultStatus: 'closed',
          comment: 'Выполнено',
          faultUuid: '',
          periodicTaskUuid: 'pt-1',
          taskUuid: 't-closed-fail',
          reviewRevision: 2,
          eventId: Scan.newEventId(),
        );
        final bundle = provider.prepareInspectionSubmissionBundle(
          usageUpdates: const [],
          periodicTasks: const [],
          scans: [taskScan],
          stamp: stamp,
        );

        // Первая попытка падает на записи отметки в accountStateBox.
        await expectLater(
          provider.enqueuePreparedInspectionSubmission(bundle, stamp: stamp),
          throwsA(isA<FileSystemException>()),
        );
        const access = TaskAccess(returned: true, reviewRevision: 2);
        // Отметка не должна считаться записанной только в памяти!
        expect(
          provider.isTaskClosedLocally('t-closed-fail', access: access),
          isFalse,
        );
        expect(
          rawAccountState.containsKey('closed_task_t-closed-fail'),
          isFalse,
        );

        // Повтор того же пакета записывает отметку на диск и удаляет журнал.
        await provider.enqueuePreparedInspectionSubmission(
          bundle,
          stamp: stamp,
          onlyIfMissing: true,
        );
        expect(
          provider.isTaskClosedLocally('t-closed-fail', access: access),
          isTrue,
        );
        expect(
          rawAccountState.containsKey('closed_task_t-closed-fail'),
          isTrue,
        );

        // Холодный перезапуск без сети подтверждает сохранность отметки на диске.
        await Hive.close();
        provider = await openProvider();
        expect(
          provider.isTaskClosedLocally('t-closed-fail', access: access),
          isTrue,
        );
      },
    );

    test(
      'восстановление журнала дописывает отсутствующую отметку «закрыл я» '
      'для задачи, даже если сам осмотр уже лежит в очереди, и откладывает '
      'отметку для закрытой учётки',
      () async {
        server.listen((req) async {
          await req.drain<void>();
          req.response.headers.contentType = ContentType.json;
          if (req.uri.path == '/v1/company/fault_inspections/t-rework' &&
              req.method == 'PATCH') {
            req.response
              ..statusCode = 200
              ..write('{"uuid":"t-rework"}');
            await req.response.close();
            return;
          }
          req.response.write('[]');
          await req.response.close();
        });

        var provider = await openProvider();
        final stamp = provider.queueStamp();
        final reworkScan = Scan(
          files: const [],
          equipmentUuid: 'eq-1',
          resultStatus: 'closed',
          comment: 'Исправлено',
          faultUuid: '',
          periodicTaskUuid: 'pt-1',
          taskUuid: 't-rework',
          reviewRevision: 3,
          eventId: Scan.newEventId(),
        );
        final bundle = provider.prepareInspectionSubmissionBundle(
          usageUpdates: const [],
          periodicTasks: const [],
          scans: [reworkScan],
          stamp: stamp,
        );
        await provider.saveInspectionSubmissionBundle(bundle);

        // Имитируем остановку строго между `scanBox.put` и
        // `markTaskClosedLocally`: осмотр уже в боксе (и даже с отказом),
        // а локальной отметки закрытия ещё нет.
        final queuedScan = reworkScan.withComponent(null, null)
          ..lastError = 'Временный отказ';
        await provider.scanBox.put(queuedScan.key(), queuedScan);
        const access = TaskAccess(returned: true, reviewRevision: 3);
        expect(
          provider.isTaskClosedLocally('t-rework', access: access),
          isFalse,
        );

        // Холодный перезапуск под тем же владельцем: отметка дописана,
        // а состояние самого осмотра (`lastError`) не перезаписано!
        await Hive.close();
        provider = await openProvider();
        expect(await provider.recoverPendingInspectionSubmissions(), 1);
        expect(
          provider.scanBox.get(queuedScan.key())?.lastError,
          'Временный отказ',
        );
        expect(
          provider.isTaskClosedLocally('t-rework', access: access),
          isTrue,
        );

        // После снятия отказа и отправки осмотра он исчезает из очереди,
        // а на холодном старте без сети задача остаётся скрыта отметкой.
        await provider.retryRejectedScan(queuedScan.key());
        expect(provider.scanBox.isEmpty, isTrue);

        await Hive.close();
        provider = await openProvider();
        expect(
          provider.isTaskClosedLocally('t-rework', access: access),
          isTrue,
        );
      },
    );
  });
}

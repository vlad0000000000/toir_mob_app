import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:qr_scan_industry/src/data/data_provider.dart';
import 'package:qr_scan_industry/src/data/problem_report_photos.dart';
import 'package:qr_scan_industry/src/model/periodic_task_request.dart';
import 'package:qr_scan_industry/strings.dart';

import 'support/test_data_provider.dart';

PeriodicTaskRequest _request(String description) => PeriodicTaskRequest(
      equipmentUuid: 'eq-1',
      title: 'Проблема',
      description: description,
      periodicityRule: 'once',
      nextDueAt: '2026-10-23T10:00:00.000Z',
      params: const {'target_type': 'ad_hoc', 'priority': 'high'},
      photos: const [],
      eventId: 'ev-$description',
      ownerUuid: testOwner,
      ownerServer: testServer,
    );

/// Кладёт заявки в бокс до создания провайдера — как после перезапуска.
Future<void> _seed(List<PeriodicTaskRequest> requests) async {
  final box = await Hive.openBox<PeriodicTaskRequest>('periodic_tasks');
  for (final request in requests) {
    await box.put(request.key(), request);
  }
}

void main() {
  late Directory dir;

  setUpAll(() {
    Hive.registerAdapter(PeriodicTaskRequestAdapter(), override: true);
  });

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('rejected_reports');
    Hive.init(dir.path);
    await signInBeforeProvider();
  });

  tearDown(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  test('при запуске счётчик видит отклонённые, но не обычные заявки', () async {
    await _seed([
      _request('течь').withRejection('нет оборудования'),
      _request('шум'),
    ]);
    final provider = await testDataProvider();

    expect(provider.rejectedProblemReportsCount.value, 1);
    expect(provider.rejectedProblemReports.single.description, 'течь');
  });

  test('повтор снимает пометку и счётчик, запись остаётся в очереди', () async {
    final rejected = _request('течь').withRejection('нет оборудования');
    await _seed([rejected]);
    final provider = await testDataProvider();

    await provider.retryRejectedProblemReport(rejected.key());

    expect(provider.rejectedProblemReportsCount.value, 0);
    expect(provider.periodicTaskBox.get(rejected.key())!.isRejected, isFalse);
  });

  test('ручная синхронизация и смена доступа снимают все пометки', () async {
    await _seed([
      _request('течь').withRejection('нет оборудования'),
      _request('шум').withRejection('нет оборудования'),
    ]);
    final provider = await testDataProvider();

    expect(await provider.retryRejectedProblemReports(), 2);
    expect(provider.rejectedProblemReportsCount.value, 0);
  });

  test('удаление убирает заявку и пометку', () async {
    final rejected = _request('течь').withRejection('нет оборудования');
    await _seed([rejected]);
    final provider = await testDataProvider();

    await provider.deleteRejectedProblemReport(rejected.key());

    expect(provider.periodicTaskBox.isEmpty, isTrue);
    expect(provider.rejectedProblemReportsCount.value, 0);
  });

  test('прежний текст причины нормализуется к актуальной формулировке',
      () async {
    const legacy =
        'Сервер не нашёл оборудование — возможно, оно в другом подразделении. '
        'Осмотр отправлен, но задача по проблеме не создана. Повторите '
        '«Синхронизировать данные» позже или сообщите администратору.';
    final old = _request('старая').withRejection(legacy);
    final fresh =
        _request('новая').withRejection(ProblemReportStrings.rejectedNotFound);
    await _seed([old, fresh]);
    final provider = await testDataProvider();

    expect(
      {
        for (final task in provider.rejectedProblemReports)
          problemReportStoredReason(task.rejectedReason),
      },
      {ProblemReportStrings.rejectedNotFound},
    );
  });
}

@Tags(['e2e', 'e2e_inspections', 'e2e_tasks', 'e2e_offline', 'e2e_notifications'])
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qr_scan_industry/src/data/data_provider.dart';
import 'package:qr_scan_industry/src/model/periodic_task_request.dart';
import 'package:qr_scan_industry/src/model/priority.dart';
import 'package:qr_scan_industry/src/model/problem_direction_option.dart';
import 'package:qr_scan_industry/src/model/scan.dart';
import 'package:qr_scan_industry/src/model/typical_problem.dart';
import 'package:qr_scan_industry/src/notifications/notifications_screen.dart';
import 'package:qr_scan_industry/src/notifications/notifications_service.dart';
import 'package:qr_scan_industry/src/qr/qa_actions.dart';
import 'package:qr_scan_industry/src/qr/qr_result_screen.dart';
import 'package:qr_scan_industry/src/qr/scan_conflict_screen.dart';
import 'package:qr_scan_industry/src/qr/scan_error_messages.dart';
import 'package:qr_scan_industry/src/tasks/equipment_detail_screen.dart';
import 'package:qr_scan_industry/src/tasks/equipment_list_screen.dart';
import 'package:qr_scan_industry/strings.dart';

import 'support/e2e_app_harness.dart';
import 'support/fake_sampo_backend.dart';

void main() {
  final pngBase64 = base64Encode(FakeSampoBackend.validPngBytes);

  Map<String, dynamic> compressorEquipment() => FakeSampoBackend.equipmentJson(
        id: 100,
        uuid: 'eq-comp-100',
        name: 'Компрессор К-100',
        typeModel: 'Atlas GA-55',
        serialNumber: 'SN-100',
      );

  Map<String, dynamic> oilLeakFault() => FakeSampoBackend.typicalProblemJson(
        id: 501,
        uuid: 'tp-oil-leak',
        title: 'Течь масла на сальнике',
        defaultPriority: 'medium',
        equipmentUuid: 'eq-comp-100',
      );

  Map<String, dynamic> bearingHeatFault() => FakeSampoBackend.typicalProblemJson(
        id: 502,
        uuid: 'tp-bearing-heat',
        title: 'Перегрев подшипника',
        defaultPriority: 'high',
        equipmentUuid: 'eq-comp-100',
      );

  Future<void> openEquipmentInspection(
    WidgetTester tester,
    E2EAppHarness harness,
  ) async {
    harness.router.go('/problems');
    await harness.waitUntilFound(tester, find.byType(EquipmentListScreen));
    await harness.waitUntilFound(tester, find.text('Компрессор К-100'));
    await tester.tap(find.text('Компрессор К-100'));
    await harness.waitUntilFound(tester, find.byType(QRResultScreen));
  }

  Future<void> confirmSendInspection(
    WidgetTester tester,
    E2EAppHarness harness,
  ) async {
    await tester.tap(find.text('Отправить'));
    await harness.waitUntilFound(
      tester,
      find.text(DialogStrings.sendInspectionTitle),
    );
    await tester.tap(
      find.descendant(
        of: find.byType(Dialog),
        matching: find.text(RepairStrings.send),
      ),
    );
    await harness.waitUntilGone(tester, find.byType(QRResultScreen));
  }

  void pushConflictScreen(WidgetTester tester, Scan scan) {
    final ctx = tester.element(find.byType(Scaffold).first);
    Navigator.of(ctx).push(
      MaterialPageRoute<void>(
        builder: (_) => ScanConflictScreen(scan: scan),
      ),
    );
  }

  group('Этап 6. E2E задачи по проблеме с направлением (бэкенд 04a8858)', () {
    testWidgets(
      '1. Онлайн: типовая + направление -> единый POST, задача с problem_direction_mode=single и подписью direction.name',
      (tester) async {
        await E2EAppHarness.run(
          tester,
          configureBackend: (backend) {
            backend.equipment = [compressorEquipment()];
            backend.typicalProblems = [oilLeakFault()];
          },
          (harness) async {
            await harness.signInDirectly(tester);
            await harness.pumpApp(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));
            await harness.waitForNetworkIdle(tester);

            expect(
              harness.dataProvider.problemDirectionsSupport.value,
              ProblemDirectionsSupport.supported,
            );

            await openEquipmentInspection(tester, harness);

            await tester.tap(find.text('Проблема'));
            await harness.waitUntilFound(
              tester,
              find.text('Течь масла на сальнике'),
            );
            await tester.pump(const Duration(milliseconds: 300));
            await tester.tap(find.text('Течь масла на сальнике').last);
            await harness.pumpFrames(tester, count: 4);

            await tester.tap(find.text(ProblemDirectionStrings.title));
            await harness.waitUntilFound(tester, find.text('Электрика'));
            await tester.pump(const Duration(milliseconds: 300));
            await tester.tap(find.text('Электрика').last);
            await harness.pumpFrames(tester, count: 4);

            await confirmSendInspection(tester, harness);
            await harness.awaitAsync(tester, harness.dataProvider.syncScans());
            await harness.waitForNetworkIdle(tester);

            expect(
              harness.backend.requestsFor(
                '/v1/company/periodic_task/',
                method: 'POST',
              ),
              isEmpty,
            );
            final postScans = harness.backend.requestsFor(
              '/v1/company/fault_inspections/',
              method: 'POST',
            );
            expect(postScans, hasLength(1));
            expect(postScans.single.multipartFields['create_problem_task'], 'true');
            expect(postScans.single.multipartFields['fault_uuid'], 'tp-oil-leak');
            expect(
              postScans.single.multipartFields['problem_direction_uuid'],
              'dir-elec-2',
            );

            await harness.awaitAsync(tester, harness.dataProvider.syncTasks());
            harness.router.go('/tasks');
            await harness.waitForCondition(
              tester,
              () => harness.router.location == '/tasks',
            );
            await harness.pumpFrames(tester, count: 4);
            await harness.waitUntilFound(tester, find.byType(EquipmentListScreen));
            await tester.tap(find.text('Компрессор К-100'));
            await harness.waitUntilFound(
              tester,
              find.byType(EquipmentDetailScreen),
            );
            await harness.waitUntilFound(tester, find.text('Однократно'));
            await tester.tap(find.text('Однократно'));
            await harness.waitUntilFound(tester, find.text('Электрика'));
          },
        );
      },
    );

    testWidgets(
      '2. Онлайн: Другое + Высокий + фото + комментарий + направление -> единый POST без PeriodicTaskRequest; приходят new_task и inspection_high_priority',
      (tester) async {
        await E2EAppHarness.run(
          tester,
          configureBackend: (backend) {
            backend.equipment = [compressorEquipment()];
          },
          (harness) async {
            await harness.mockImagePickerBytes([FakeSampoBackend.validPngBytes]);
            await harness.signInDirectly(tester);
            await harness.pumpApp(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));
            await harness.waitForNetworkIdle(tester);

            await openEquipmentInspection(tester, harness);

            await tester.tap(find.text('Проблема'));
            await harness.waitUntilFound(tester, find.text(TypicalProblem.other.title));
            await tester.pump(const Duration(milliseconds: 300));
            await tester.tap(find.text(TypicalProblem.other.title).last);
            await harness.pumpFrames(tester, count: 4);

            await tester.tap(find.text('Приоритет'));
            await harness.waitUntilFound(
              tester,
              find.text(Priorities.HIGH.name as String),
            );
            await tester.pump(const Duration(milliseconds: 300));
            await tester.tap(find.text(Priorities.HIGH.name as String).last);
            await harness.pumpFrames(tester, count: 4);

            await tester.tap(find.text(ProblemDirectionStrings.title));
            await harness.waitUntilFound(tester, find.text('Механика'));
            await tester.pump(const Duration(milliseconds: 300));
            await tester.tap(find.text('Механика').last);
            await harness.pumpFrames(tester, count: 4);

            // Добавляем фото (через фейковый ImagePicker).
            final photoSlot = find.text('Добавить фото');
            await tester.ensureVisible(photoSlot);
            await tester.tap(photoSlot);
            await harness.pumpFrames(tester, count: 8);

            final descField = find.byType(TextField).first;
            await tester.ensureVisible(descField);
            await tester.enterText(descField, 'Сильная вибрация редуктора');
            await harness.pumpFrames(tester, count: 2);

            await confirmSendInspection(tester, harness);
            await harness.awaitAsync(tester, harness.dataProvider.syncScans());
            await harness.waitForNetworkIdle(tester);

            expect(harness.dataProvider.periodicTaskBox.isEmpty, isTrue);
            expect(
              harness.backend.requestsFor(
                '/v1/company/periodic_task/',
                method: 'POST',
              ),
              isEmpty,
            );
            final post = harness.backend
                .requestsFor('/v1/company/fault_inspections/', method: 'POST')
                .single;
            expect(post.multipartFields['create_problem_task'], 'true');
            expect(post.multipartFields['is_other_fault'], 'true');
            expect(post.multipartFields['priority'], 'high');
            expect(post.multipartFields['problem_direction_uuid'], 'dir-mech-1');
            expect(post.multipartFiles, hasLength(1));

            // Проверяем центр уведомлений: приходят и new_task, и inspection_high_priority.
            harness.router.go('/notifications');
            await harness.waitUntilFound(tester, find.byType(NotificationsScreen));
            await harness.waitUntilFound(tester, find.text('Новая задача: Проблема'));
            await harness.waitUntilFound(
              tester,
              find.text('Высокий приоритет: Компрессор К-100'),
            );
          },
        );
      },
    );

    testWidgets(
      '3. Онлайн: Другое + Не выбрано -> единый POST без problem_direction_uuid; подпись Не выбрано vs Общая задача',
      (tester) async {
        await E2EAppHarness.run(
          tester,
          configureBackend: (backend) {
            backend.equipment = [compressorEquipment()];
            backend.tasks = [
              FakeSampoBackend.taskJson(
                uuid: 'task-legacy-shared',
                periodicTaskUuid: 'pt-legacy-shared',
                periodicTaskId: 700,
                title: 'Плановый обход (общий)',
                equipmentUuid: 'eq-comp-100',
                equipmentId: 100,
                equipmentName: 'Компрессор К-100',
                directionScope: 'all',
                problemDirectionMode: null,
              ),
            ];
          },
          (harness) async {
            await harness.signInDirectly(tester);
            await harness.pumpApp(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));
            await harness.waitForNetworkIdle(tester);

            await openEquipmentInspection(tester, harness);

            await tester.tap(find.text('Проблема'));
            await harness.waitUntilFound(tester, find.text(TypicalProblem.other.title));
            await tester.pump(const Duration(milliseconds: 300));
            await tester.tap(find.text(TypicalProblem.other.title).last);
            await harness.pumpFrames(tester, count: 4);

            await tester.tap(find.text('Приоритет'));
            await harness.waitUntilFound(
              tester,
              find.text(Priorities.MEDIUM.name as String),
            );
            await tester.pump(const Duration(milliseconds: 300));
            await tester.tap(find.text(Priorities.MEDIUM.name as String).last);
            await harness.pumpFrames(tester, count: 4);

            final descField = find.byType(TextField).first;
            await tester.ensureVisible(descField);
            await tester.enterText(descField, 'Шум клапана без направления');
            await harness.pumpFrames(tester, count: 2);

            await confirmSendInspection(tester, harness);
            await harness.awaitAsync(tester, harness.dataProvider.syncScans());
            await harness.waitForNetworkIdle(tester);

            final post = harness.backend
                .requestsFor('/v1/company/fault_inspections/', method: 'POST')
                .single;
            expect(post.multipartFields['create_problem_task'], 'true');
            expect(
              post.multipartFields.containsKey('problem_direction_uuid'),
              isFalse,
            );

            // Администратор назначает задачу «без направления» текущему обходчику.
            final createdProblem = harness.backend.tasks.singleWhere(
              (t) => t['problem_direction_mode'] == 'none',
            );
            createdProblem['result_status'] = 'open';
            createdProblem['inspector'] = {'uuid': 'walker-1'};
            createdProblem['responsible_user'] = {
              'id': 1,
              'uuid': 'walker-1',
              'fullname': 'Иванов Иван',
            };

            await harness.awaitAsync(tester, harness.dataProvider.syncTasks());
            final machineTasks =
                harness.dataProvider.getTasksForMachine('eq-comp-100');
            final problemTask = machineTasks
                .singleWhere((t) => t.access?.problemDirectionMode == 'none');
            final sharedTask =
                machineTasks.singleWhere((t) => t.uuid == 'task-legacy-shared');
            expect(
              harness.dataProvider.taskScopeLabelFor(problemTask),
              TaskScopeStrings.notSelected,
            );
            expect(
              harness.dataProvider.taskScopeLabelFor(sharedTask),
              TaskScopeStrings.shared,
            );

            harness.router.go('/tasks');
            await harness.waitForCondition(
              tester,
              () => harness.router.location == '/tasks',
            );
            await harness.pumpFrames(tester, count: 4);
            await harness.waitUntilFound(tester, find.byType(EquipmentListScreen));
            await tester.tap(find.text('Компрессор К-100'));
            await harness.waitUntilFound(
              tester,
              find.byType(EquipmentDetailScreen),
            );
            // Проверяем подписи в списке задач оборудования.
            await harness.waitUntilFound(tester, find.text('Ежедневно'));
            await tester.tap(find.text('Ежедневно'));
            await harness.waitUntilFound(tester, find.text(TaskScopeStrings.shared));
          },
        );
      },
    );

    testWidgets(
      '4. Офлайн-конфликт 422 invalid_direction -> замена на «Не выбрано» с новым eventId, тем же storageKey и фото',
      (tester) async {
        await E2EAppHarness.run(
          tester,
          configureBackend: (backend) {
            backend.equipment = [compressorEquipment()];
            backend.typicalProblems = [oilLeakFault()];
          },
          (harness) async {
            await harness.signInDirectly(tester);
            await harness.pumpApp(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));
            await harness.waitForNetworkIdle(tester);

            // Удаляем направление dir-elec-2 на сервере -> 422 invalid_direction.
            harness.backend.problemDirectionOptions = [
              {
                'id': 10,
                'uuid': 'dir-mech-1',
                'name': 'Механика',
                'description': 'Механические узлы',
              },
            ];

            final originalEventId = Scan.newEventId();
            final storageKey = Scan.storageKeyForEventId(originalEventId);
            final scan = Scan(
              files: [pngBase64],
              equipmentUuid: 'eq-comp-100',
              equipmentName: 'Компрессор К-100',
              resultStatus: 'closed',
              comment: 'Течь масла',
              faultUuid: 'tp-oil-leak',
              faultTitle: 'Течь масла на сальнике',
              isOtherFault: false,
              eventId: originalEventId,
              storageKey: storageKey,
              ownerUuid: 'walker-1',
              ownerServer: harness.backend.baseUrl,
              createProblemTask: true,
              problemDirectionUuid: 'dir-elec-2',
              problemDirectionName: 'Электрика',
            );
            await harness.awaitAsync(
              tester,
              harness.dataProvider.scanBox.put(storageKey, scan),
            );
            await harness.awaitAsync(tester, harness.dataProvider.syncScansFresh());

            final rejected = harness.dataProvider.scanBox.get(storageKey)!;
            expect(rejected.lastErrorCode, invalidDirectionCode);

            pushConflictScreen(tester, rejected);
            await harness.waitUntilFound(tester, find.byType(ScanConflictScreen));
            await harness.waitUntilFound(
              tester,
              find.text(ProblemDirectionStrings.pickAnotherDirection),
            );

            await tester.tap(find.text(ProblemDirectionStrings.pickAnotherDirection));
            await harness.waitUntilFound(
              tester,
              find.text(ProblemDirectionStrings.notSelectedOption),
            );
            await tester.pump(const Duration(milliseconds: 300));
            await tester.tap(find.text(ProblemDirectionStrings.notSelectedOption));
            await harness.waitUntilGone(tester, find.byType(ScanConflictScreen));
            await harness.waitForNetworkIdle(tester);

            expect(harness.dataProvider.scanBox.isEmpty, isTrue);
            final posts = harness.backend.requestsFor(
              '/v1/company/fault_inspections/',
              method: 'POST',
            );
            expect(posts, hasLength(2));
            expect(posts[0].header('idempotency-key'), originalEventId);
            expect(posts[1].header('idempotency-key'), isNot(originalEventId));
            expect(
              posts[1].multipartFields.containsKey('problem_direction_uuid'),
              isFalse,
            );
            expect(posts[1].multipartFiles, hasLength(1));
          },
        );
      },
    );

    testWidgets(
      '5. Офлайн-конфликт 422 invalid_problem_report -> перевод в Другое с пустым исходным комментарием, новым eventId и сохранением фото/направления',
      (tester) async {
        await E2EAppHarness.run(
          tester,
          configureBackend: (backend) {
            backend.equipment = [compressorEquipment()];
            backend.typicalProblems = [bearingHeatFault()];
          },
          (harness) async {
            await harness.signInDirectly(tester);
            await harness.pumpApp(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));
            await harness.waitForNetworkIdle(tester);

            final originalEventId = Scan.newEventId();
            final storageKey = Scan.storageKeyForEventId(originalEventId);
            final scan = Scan(
              files: [pngBase64],
              equipmentUuid: 'eq-comp-100',
              equipmentName: 'Компрессор К-100',
              resultStatus: 'closed',
              comment: '',
              faultUuid: 'tp-archived-old',
              faultTitle: 'Архивная течь сальника',
              isOtherFault: false,
              eventId: originalEventId,
              storageKey: storageKey,
              ownerUuid: 'walker-1',
              ownerServer: harness.backend.baseUrl,
              createProblemTask: true,
              problemDirectionUuid: 'dir-mech-1',
              problemDirectionName: 'Механика',
            );
            await harness.awaitAsync(
              tester,
              harness.dataProvider.scanBox.put(storageKey, scan),
            );
            await harness.awaitAsync(tester, harness.dataProvider.syncScansFresh());

            final rejected = harness.dataProvider.scanBox.get(storageKey)!;
            expect(rejected.lastErrorCode, invalidProblemReportCode);

            pushConflictScreen(tester, rejected);
            await harness.waitUntilFound(tester, find.byType(ScanConflictScreen));
            expect(find.text('Архивная течь сальника'), findsOneWidget);
            expect(find.text(ScanConflictStrings.sendWithoutFault), findsNothing);

            await tester.tap(find.text(ProblemDirectionStrings.replaceProblem));
            await harness.waitUntilFound(tester, find.text(TypicalProblem.other.title));
            await tester.pump(const Duration(milliseconds: 300));
            await tester.tap(find.text(TypicalProblem.other.title));
            await harness.waitUntilFound(
              tester,
              find.text(ProblemDirectionStrings.replaceProblemSaveAndSend),
            );

            await tester.tap(find.text(Priorities.HIGH.name as String));
            await harness.pumpFrames(tester, count: 2);
            await tester.enterText(
              find.byType(TextField).last,
              'Повышенная вибрация на валу',
            );
            await harness.pumpFrames(tester, count: 2);
            await tester.tap(
              find.text(ProblemDirectionStrings.replaceProblemSaveAndSend),
            );
            await harness.waitUntilGone(tester, find.byType(ScanConflictScreen));
            await harness.waitForNetworkIdle(tester);

            expect(harness.dataProvider.scanBox.isEmpty, isTrue);
            final posts = harness.backend.requestsFor(
              '/v1/company/fault_inspections/',
              method: 'POST',
            );
            expect(posts, hasLength(2));
            expect(posts[1].header('idempotency-key'), isNot(originalEventId));
            expect(posts[1].multipartFields['is_other_fault'], 'true');
            expect(posts[1].multipartFields['priority'], 'high');
            expect(
              posts[1].multipartFields['comment'],
              'Повышенная вибрация на валу',
            );
            expect(posts[1].multipartFields['problem_direction_uuid'], 'dir-mech-1');
            expect(posts[1].multipartFiles, hasLength(1));
          },
        );
      },
    );

    testWidgets(
      '6. Старый сервер (404 /problem-options): 2-шаговый поток POST /periodic_task/ и догрузка только фото у legacy serverUuid != null',
      (tester) async {
        await E2EAppHarness.run(
          tester,
          configureBackend: (backend) {
            backend.problemDirectionOptionsSupported = false;
            backend.equipment = [compressorEquipment()];
          },
          (harness) async {
            await harness.signInDirectly(tester);
            await harness.pumpApp(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));
            await harness.waitForNetworkIdle(tester);

            expect(
              harness.dataProvider.problemDirectionsSupport.value,
              ProblemDirectionsSupport.unsupported,
            );

            await openEquipmentInspection(tester, harness);
            await tester.tap(find.text('Проблема'));
            await harness.waitUntilFound(tester, find.text(TypicalProblem.other.title));
            await tester.pump(const Duration(milliseconds: 300));
            await tester.tap(find.text(TypicalProblem.other.title).last);
            await harness.pumpFrames(tester, count: 4);

            expect(find.text(ProblemDirectionStrings.title), findsNothing);

            await tester.tap(find.text('Приоритет'));
            await harness.waitUntilFound(
              tester,
              find.text(Priorities.HIGH.name as String),
            );
            await tester.pump(const Duration(milliseconds: 300));
            await tester.tap(find.text(Priorities.HIGH.name as String).last);
            await harness.pumpFrames(tester, count: 4);

            final descField = find.byType(TextField).first;
            await tester.ensureVisible(descField);
            await tester.enterText(descField, 'Legacy проблема');
            await harness.pumpFrames(tester, count: 2);

            await confirmSendInspection(tester, harness);
            await harness.awaitAsync(
              tester,
              harness.dataProvider.syncPeriodicTasksFresh(),
            );
            await harness.awaitAsync(tester, harness.dataProvider.syncScansFresh());
            await harness.waitForNetworkIdle(tester);

            expect(
              harness.backend.requestsFor(
                '/v1/company/periodic_task/',
                method: 'POST',
              ),
              hasLength(1),
            );
            final scanPost = harness.backend
                .requestsFor('/v1/company/fault_inspections/', method: 'POST')
                .single;
            expect(
              scanPost.multipartFields.containsKey('create_problem_task'),
              isFalse,
            );

            // Начатая до обновления заявка с serverUuid != null догружает только фото.
            harness.backend.requests.clear();
            final partial = PeriodicTaskRequest(
              equipmentUuid: 'eq-comp-100',
              title: 'Проблема',
              description: 'Догрузка фото',
              periodicityRule: 'once',
              nextDueAt: '2026-12-25T10:00:00Z',
              params: const {'target_type': 'ad_hoc', 'priority': 'high'},
              photos: [pngBase64],
              eventId: 'evt-pre-update',
              serverUuid: 'pt-pre-update-1',
              ownerUuid: 'walker-1',
              ownerServer: harness.backend.baseUrl,
            );
            await harness.awaitAsync(
              tester,
              harness.dataProvider.periodicTaskBox.put(partial.key(), partial),
            );
            await harness.awaitAsync(
              tester,
              harness.dataProvider.syncPeriodicTasksFresh(),
            );
            await harness.waitForNetworkIdle(tester);

            expect(
              harness.backend.requestsFor(
                '/v1/company/periodic_task/',
                method: 'POST',
              ),
              isEmpty,
            );
            expect(
              harness.backend.requestsFor(
                '/v1/company/periodic_task/pt-pre-update-1/photos',
                method: 'POST',
              ),
              hasLength(1),
            );
          },
        );
      },
    );

    testWidgets(
      '7. Передача задачи А->Б: SSE delete без UUID убирает задачу с телефона А (сохраняя очередь), allDirections видит её один раз, problem_unassigned не открывает карточку',
      (tester) async {
        final prevDebounce = NotificationsService.taskSyncDebounceDuration;
        NotificationsService.taskSyncDebounceDuration =
            const Duration(milliseconds: 20);
        addTearDown(
          () => NotificationsService.taskSyncDebounceDuration = prevDebounce,
        );

        await E2EAppHarness.run(
          tester,
          configureBackend: (backend) {
            backend.notificationSettings['realtime_enabled'] = true;
            backend.equipment = [compressorEquipment()];
            backend.tasks = [
              FakeSampoBackend.taskJson(
                uuid: 'task-move-ab',
                periodicTaskUuid: 'pt-move-ab',
                periodicTaskId: 901,
                title: 'Проблема на механике',
                equipmentUuid: 'eq-comp-100',
                equipmentId: 100,
                equipmentName: 'Компрессор К-100',
                periodicityRule: 'once',
                targetType: 'ad_hoc',
                directionScope: 'single',
                problemDirectionMode: 'single',
                direction: const {
                  'id': 10,
                  'uuid': 'dir-mech-1',
                  'name': 'Механика',
                },
                directions: const [
                  {'id': 10, 'uuid': 'dir-mech-1', 'name': 'Механика'},
                ],
              ),
            ];
            backend.notifications = [
              FakeSampoBackend.notificationJson(
                uuid: 'notif-problem-unassigned',
                notificationType: 'assigned_inspection',
                title: 'Назначение снято',
                description: 'С вас снято назначение по задаче «Проблема».',
                status: 'unassigned',
                isRead: false,
                equipmentUuid: null,
                inspectionUuid: null,
                canOpenTarget: false,
                targetScope: 'user',
                payload: const {
                  'unassigned': {'unassigned_at': '2026-12-25T10:00:00Z'},
                },
              ),
            ];
          },
          (harness) async {
            await harness.signInDirectly(tester);
            await harness.pumpApp(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));
            await harness.waitForNetworkIdle(tester);

            final localKey = 'event:local-keep-sse';
            await harness.awaitAsync(
              tester,
              harness.dataProvider.scanBox.put(
                localKey,
                Scan(
                  files: [pngBase64],
                  equipmentUuid: 'eq-comp-100',
                  resultStatus: 'closed',
                  comment: 'Неотправленный осмотр',
                  eventId: 'local-keep-sse',
                  storageKey: localKey,
                  ownerUuid: 'walker-1',
                  ownerServer: harness.backend.baseUrl,
                ),
              ),
            );

            // Обходчик с scope.all_directions видит задачу ровно один раз.
            expect(
              harness.dataProvider.taskBox.containsKey('task-move-ab'),
              isTrue,
            );
            expect(
              harness.dataProvider
                  .getTasksForMachine('eq-comp-100')
                  .where((t) => t.uuid == 'task-move-ab')
                  .length,
              1,
            );

            // Запускаем поток уведомлений и эмулируем передачу задачи из А в Б:
            // задача ушла с телефона А, приходит SSE delete без notification_uuid.
            await harness.awaitAsync(
              tester,
              NotificationsService.instance.bootstrap(),
            );
            await harness.waitForCondition(
              tester,
              () => harness.backend.sseClientCount >= 1,
            );
            harness.backend.tasks.clear();
            harness.backend.emitSseEvent('notification', {
              'action': 'delete',
              'notification_type': 'new_task',
              'notification_uuid': null,
            });
            await harness.waitForCondition(
              tester,
              () => !harness.dataProvider.taskBox.containsKey('task-move-ab'),
              reason: 'SSE delete без UUID должен перечитать задачи и убрать задачу с телефона А',
            );
            expect(
              harness.dataProvider.scanBox.get(localKey)?.files,
              [pngBase64],
            );

            // Открываем уведомления: problem_unassigned не показывает «Исполнитель»
            // и по тапу только отмечается прочитанным без открытия шита.
            harness.router.go('/notifications');
            await harness.waitUntilFound(tester, find.byType(NotificationsScreen));
            await harness.waitUntilFound(tester, find.text('Назначение снято'));
            expect(find.textContaining('Исполнитель'), findsNothing);

            await tester.tap(find.text('Назначение снято'));
            await harness.pumpFrames(tester, count: 6);
            expect(find.byType(BottomSheet), findsNothing);
            expect(
              NotificationsService.instance.notifications.value
                  .singleWhere((n) => n.uuid == 'notif-problem-unassigned')
                  .isRead,
              isTrue,
            );
          },
        );
      },
    );
  });
}

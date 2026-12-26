@Tags(['e2e', 'e2e_inspections', 'e2e_tasks', 'e2e_offline', 'e2e_notifications'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qr_scan_industry/src/data/data_provider.dart';
import 'package:qr_scan_industry/src/model/access_profile.dart';
import 'package:qr_scan_industry/src/model/priority.dart';
import 'package:qr_scan_industry/src/model/problem_direction_option.dart';
import 'package:qr_scan_industry/src/model/typical_problem.dart';
import 'package:qr_scan_industry/src/notifications/notification_card.dart';
import 'package:qr_scan_industry/src/notifications/notifications_screen.dart';
import 'package:qr_scan_industry/src/notifications/notifications_service.dart';
import 'package:qr_scan_industry/src/qr/qa_actions.dart';
import 'package:qr_scan_industry/src/qr/qr_result_screen.dart';
import 'package:qr_scan_industry/src/tasks/equipment_detail_screen.dart';
import 'package:qr_scan_industry/src/tasks/equipment_list_screen.dart';
import 'package:qr_scan_industry/src/login/login_screen.dart';
import 'package:qr_scan_industry/strings.dart';

import 'support/e2e_app_harness.dart';
import 'support/fake_sampo_backend.dart';

void main() {
  const dirMech = {
    'id': 10,
    'uuid': 'dir-mech-1',
    'name': 'Механика',
    'description': 'Насосы и приводы',
  };
  const dirElec = {
    'id': 20,
    'uuid': 'dir-elec-2',
    'name': 'Электрика',
    'description': 'Щиты и силовые кабели',
  };
  const dirKip = {
    'id': 30,
    'uuid': 'dir-kip-3',
    'name': 'КИПиА',
    'description': 'Датчики и автоматика',
  };

  Set<String> narrowWalkerPermissions() => {
        Perm.tasksView,
        Perm.tasksExecute,
        Perm.inspectionView,
        Perm.inspectionCreate,
        Perm.equipmentView,
        Perm.equipmentChangeState,
        Perm.usageParametersRecord,
        Perm.pprView,
        Perm.repairView,
        Perm.repairCreate,
        Perm.repairExecute,
        Perm.sparePartsView,
        Perm.notificationsView,
        Perm.companyView,
        Perm.scopeAllDivisions,
      };

  void seedMultiUsers(FakeSampoBackend backend) {
    backend.enforceDirectionScoping = true;
    backend.addUser(
      FakeBackendUser(
        username: 'mech_a',
        password: 'password123',
        uuid: 'walker-mech-a',
        fullName: 'Механиков Алексей',
        roleUuid: 'role-mech',
        roleName: 'Обходчик Механика',
        directionUuid: 'dir-mech-1',
        directionName: 'Механика',
        customRoleId: 10,
        permissions: narrowWalkerPermissions(),
      ),
    );
    backend.addUser(
      FakeBackendUser(
        username: 'elec_b',
        password: 'password123',
        uuid: 'walker-elec-b',
        fullName: 'Электриков Борис',
        roleUuid: 'role-elec',
        roleName: 'Обходчик Электрика',
        directionUuid: 'dir-elec-2',
        directionName: 'Электрика',
        customRoleId: 20,
        permissions: narrowWalkerPermissions(),
      ),
    );
    backend.addUser(
      FakeBackendUser(
        username: 'elec_b2',
        password: 'password123',
        uuid: 'walker-elec-b2',
        fullName: 'Электриков Виктор',
        roleUuid: 'role-elec',
        roleName: 'Обходчик Электрика',
        directionUuid: 'dir-elec-2',
        directionName: 'Электрика',
        customRoleId: 20,
        permissions: narrowWalkerPermissions(),
      ),
    );
    backend.addUser(
      FakeBackendUser(
        username: 'all_dir_c',
        password: 'password123',
        uuid: 'walker-all-c',
        fullName: 'Старший Денис',
        roleUuid: 'role-all',
        roleName: 'Старший обходчик',
        directionUuid: 'dir-mech-1',
        directionName: 'Механика',
        customRoleId: 10,
        permissions: {
          ...narrowWalkerPermissions(),
          Perm.scopeAllDirections,
        },
      ),
    );
    backend.problemDirectionOptions = [
      Map<String, dynamic>.from(dirMech),
      Map<String, dynamic>.from(dirElec),
      Map<String, dynamic>.from(dirKip),
    ];
    backend.equipment = [
      FakeSampoBackend.equipmentJson(
        id: 100,
        uuid: 'eq-comp-100',
        name: 'Компрессор К-100',
        typeModel: 'Atlas GA-55',
        serialNumber: 'SN-100',
      ),
    ];
    backend.typicalProblems = [
      FakeSampoBackend.typicalProblemJson(
        id: 501,
        uuid: 'tp-oil-leak',
        title: 'Течь масла на сальнике',
        defaultPriority: 'high',
        equipmentUuid: 'eq-comp-100',
      ),
      FakeSampoBackend.typicalProblemJson(
        id: 502,
        uuid: 'tp-bearing-heat',
        title: 'Перегрев подшипника',
        defaultPriority: 'medium',
        equipmentUuid: 'eq-comp-100',
      ),
    ];
  }

  Future<void> switchAccount(
    WidgetTester tester,
    E2EAppHarness harness, {
    required String username,
  }) async {
    harness.router.go('/');
    await harness.waitUntilFound(tester, find.byType(QRActions));
    await harness.pumpFrames(tester, count: 4);
    if (find.text('Показать').evaluate().isNotEmpty) {
      await tester.ensureVisible(find.text('Показать'));
      await tester.tap(find.text('Показать'));
      await harness.pumpFrames(tester, count: 4);
    }
    await tester.ensureVisible(find.text(Strings.logout));
    await tester.tap(find.text(Strings.logout));
    await harness.waitUntilFound(
      tester,
      find.text(DialogStrings.logoutTitle),
    );
    await tester.tap(
      find.descendant(
        of: find.byType(Dialog),
        matching: find.text(DialogStrings.logout),
      ),
    );
    await harness.waitUntilFound(tester, find.byType(LoginScreen));
    await harness.waitForNetworkIdle(tester);
    await harness.submitLoginForm(
      tester,
      username: username,
      password: 'password123',
    );
    await harness.waitUntilFound(tester, find.byType(QRActions));
    await harness.waitForNetworkIdle(tester);
  }

  Future<void> openEquipmentInspection(
    WidgetTester tester,
    E2EAppHarness harness,
  ) async {
    final machine = harness.dataProvider.inventoryRecords
        .firstWhere((r) => r.uuid == 'eq-comp-100');
    harness.router.push('/qr_result', extra: machine);
    await harness.waitUntilFound(tester, find.byType(QRResultScreen));
    await harness.pumpFrames(tester, count: 6);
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
        matching: find.text(DialogStrings.send),
      ),
    );
    await harness.waitUntilGone(tester, find.byType(QRResultScreen));
  }

  group('Мультиаккаунтные E2E-сценарии задачи «Проблема» по направлению', () {
    testWidgets(
      '1. Механик A -> Электрик B: изоляция, оборудование в NotificationCard, превью в списке, закрытие B и чистота у B2',
      (tester) async {
        await E2EAppHarness.run(
          tester,
          seedDefaultWalker: false,
          configureBackend: seedMultiUsers,
          (harness) async {
            await harness.signInDirectly(tester, username: 'mech_a');
            await harness.pumpApp(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));
            await harness.waitForNetworkIdle(tester);

            await openEquipmentInspection(tester, harness);
            await tester.tap(find.text('Проблема'));
            await harness.waitUntilFound(tester, find.text('Течь масла на сальнике'));
            await tester.pump(const Duration(milliseconds: 300));
            await tester.tap(find.text('Течь масла на сальнике'));
            await harness.pumpFrames(tester, count: 4);

            await tester.tap(find.text(ProblemDirectionStrings.title));
            await harness.waitUntilFound(tester, find.text('Электрика'));
            await tester.pump(const Duration(milliseconds: 300));
            await tester.tap(find.text('Электрика'));
            await harness.pumpFrames(tester, count: 4);

            final descField = find.byType(TextField).first;
            await tester.ensureVisible(descField);
            await tester.enterText(descField, 'Проверить клеммы насоса');
            await harness.pumpFrames(tester, count: 2);

            await confirmSendInspection(tester, harness);
            await harness.awaitAsync(tester, harness.dataProvider.syncScansFresh());
            await harness.waitForNetworkIdle(tester);

            // У Механика A задача чужого направления не появляется.
            expect(
              harness.dataProvider.getTasksForMachine('eq-comp-100'),
              isEmpty,
            );
            await harness.awaitAsync(
              tester,
              NotificationsService.instance.refreshList(),
            );
            expect(NotificationsService.instance.notifications.value, isEmpty);

            // Электрик B видит задачу, уведомление с названием станка и закрывает её.
            await switchAccount(tester, harness, username: 'elec_b');
            final elecTasks =
                harness.dataProvider.getTasksForMachine('eq-comp-100');
            expect(elecTasks, hasLength(1));
            expect(
              harness.dataProvider.taskScopeLabelFor(elecTasks.single),
              'Электрика',
            );

            await harness.awaitAsync(
              tester,
              NotificationsService.instance.refreshList(),
            );
            expect(NotificationsService.instance.notifications.value, hasLength(2));
            harness.router.go('/notifications');
            await harness.waitUntilFound(tester, find.byType(NotificationsScreen));
            await harness.waitUntilFound(tester, find.text('Новая задача: Проблема'));
            final newTaskCard = find.ancestor(
              of: find.text('Новая задача: Проблема'),
              matching: find.byType(NotificationCard),
            );
            expect(
              find.descendant(
                of: newTaskCard,
                matching: find.text('Компрессор К-100'),
              ),
              findsOneWidget,
            );

            // Электрик B закрывает задачу через форму осмотра.
            await openEquipmentInspection(tester, harness);
            if (find.text('Однократно').evaluate().isEmpty) {
              await tester.tap(find.text('Задачи'));
              await harness.waitUntilFound(tester, find.text('Однократно'));
            }
            await tester.pump(const Duration(milliseconds: 400));
            await tester.ensureVisible(find.text('Однократно').last);
            await tester.tap(find.text('Однократно').last);
            await harness.waitUntilFound(
              tester,
              find.textContaining('Проверить клеммы насоса'),
            );
            await tester.tap(find.textContaining('Проверить клеммы насоса').last);
            await harness.pumpFrames(tester, count: 2);
            await tester.tap(find.widgetWithText(FilledButton, 'Выбрать'));
            await harness.waitUntilGone(tester, find.byType(EquipmentDetailScreen));
            await harness.pumpFrames(tester, count: 4);
            await confirmSendInspection(tester, harness);
            await harness.awaitAsync(tester, harness.dataProvider.syncScansFresh());
            await harness.awaitAsync(tester, harness.dataProvider.syncTasks());
            await harness.waitForNetworkIdle(tester);

            expect(
              harness.dataProvider.getTasksForMachine('eq-comp-100'),
              isEmpty,
            );

            // У второго Электрика B2 закрытая задача также отсутствует.
            await switchAccount(tester, harness, username: 'elec_b2');
            expect(
              harness.dataProvider.getTasksForMachine('eq-comp-100'),
              isEmpty,
            );
          },
        );
      },
    );

    testWidgets(
      '2. Офлайн-проблема на СВОЁ направление: syncScansFresh автоматически подтягивает созданную задачу в taskBox',
      (tester) async {
        await E2EAppHarness.run(
          tester,
          seedDefaultWalker: false,
          configureBackend: seedMultiUsers,
          (harness) async {
            await harness.signInDirectly(tester, username: 'mech_a');
            await harness.pumpApp(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));
            await harness.waitForNetworkIdle(tester);

            harness.goOffline();
            await openEquipmentInspection(tester, harness);
            await tester.tap(find.text('Проблема'));
            await harness.waitUntilFound(tester, find.text('Течь масла на сальнике'));
            await tester.pump(const Duration(milliseconds: 300));
            await tester.tap(find.text('Течь масла на сальнике'));
            await harness.pumpFrames(tester, count: 4);

            await tester.tap(find.text(ProblemDirectionStrings.title));
            await harness.waitUntilFound(tester, find.text('Механика'));
            await tester.pump(const Duration(milliseconds: 300));
            await tester.tap(find.text('Механика'));
            await harness.pumpFrames(tester, count: 4);

            await confirmSendInspection(tester, harness);
            await harness.pumpFrames(tester, count: 4);

            // Возврат сети и только syncScansFresh() (без ручного syncTasks/SSE).
            harness.goOnline();
            await harness.awaitAsync(tester, harness.dataProvider.syncScansFresh());
            await harness.waitForNetworkIdle(tester);

            expect(harness.dataProvider.scanBox.isEmpty, isTrue);
            final visible =
                harness.dataProvider.getTasksForMachine('eq-comp-100');
            expect(visible, hasLength(1));
            expect(
              harness.dataProvider.taskScopeLabelFor(visible.single),
              'Механика',
            );
          },
        );
      },
    );

    testWidgets(
      '3. Проблема «Не выбрано» (none): создаётся в open, скрыта от A/B/allDirections C -> после назначения видна только B',
      (tester) async {
        await E2EAppHarness.run(
          tester,
          seedDefaultWalker: false,
          configureBackend: seedMultiUsers,
          (harness) async {
            await harness.signInDirectly(tester, username: 'mech_a');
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

            final descField = find.byType(TextField).first;
            await tester.ensureVisible(descField);
            await tester.enterText(descField, 'Шум подшипника без направления');
            await harness.pumpFrames(tester, count: 2);

            await confirmSendInspection(tester, harness);
            await harness.awaitAsync(tester, harness.dataProvider.syncScansFresh());
            await harness.waitForNetworkIdle(tester);

            expect(harness.backend.tasks, hasLength(1));
            expect(harness.backend.tasks.single['result_status'], 'open');
            expect(harness.backend.tasks.single['problem_direction_mode'], 'none');

            expect(harness.dataProvider.getTasksForMachine('eq-comp-100'), isEmpty);

            await switchAccount(tester, harness, username: 'elec_b');
            expect(harness.dataProvider.getTasksForMachine('eq-comp-100'), isEmpty);

            await switchAccount(tester, harness, username: 'all_dir_c');
            expect(harness.dataProvider.getTasksForMachine('eq-comp-100'), isEmpty);

            // Админ назначает ответственным Электрика B.
            harness.backend.tasks.single['responsible_user'] = {
              'id': 202,
              'uuid': 'walker-elec-b',
              'fullname': 'Электриков Борис',
            };
            harness.backend.tasks.single['allowed_actions'] = ['execute', 'edit'];

            await switchAccount(tester, harness, username: 'elec_b');
            final assigned =
                harness.dataProvider.getTasksForMachine('eq-comp-100');
            expect(assigned, hasLength(1));
            expect(
              harness.dataProvider.taskScopeLabelFor(assigned.single),
              TaskScopeStrings.notSelected,
            );
          },
        );
      },
    );

    testWidgets(
      '4. allDirections C не видит обычную ППР-задачу чужого направления, но видит разовую проблему чужого направления',
      (tester) async {
        await E2EAppHarness.run(
          tester,
          seedDefaultWalker: false,
          configureBackend: (backend) {
            seedMultiUsers(backend);
            backend.tasks.addAll([
              FakeSampoBackend.taskJson(
                uuid: 'ppr-elec-task-1',
                periodicTaskUuid: 'pt-ppr-elec-1',
                periodicTaskId: 8001,
                title: 'Протяжка клемм (ППР Электрика)',
                equipmentUuid: 'eq-comp-100',
                equipmentId: 100,
                equipmentName: 'Компрессор К-100',
                taskKind: 'ppr',
                periodicityRule: 'once',
                directionScope: 'single',
                problemDirectionMode: null,
                direction: dirElec,
                directions: const [dirElec],
                allowedActions: const ['execute', 'take'],
              ),
              FakeSampoBackend.taskJson(
                uuid: 'problem-elec-task-1',
                periodicTaskUuid: 'pt-problem-elec-1',
                periodicTaskId: 8002,
                title: 'Проблема',
                description: 'Искрение пускателя',
                equipmentUuid: 'eq-comp-100',
                equipmentId: 100,
                equipmentName: 'Компрессор К-100',
                periodicityRule: 'once',
                targetType: 'ad_hoc',
                directionScope: 'single',
                problemDirectionMode: 'single',
                direction: dirElec,
                directions: const [dirElec],
                allowedActions: const ['execute', 'take'],
              ),
            ]);
            backend.pprs = [
              FakeSampoBackend.pprJson(
                uuid: 'ppr-1',
                title: 'ППР Зима',
                tasks: [
                  FakeSampoBackend.pprTaskJson(
                    periodicTaskUuid: 'pt-ppr-elec-1',
                    title: 'Протяжка клемм (ППР Электрика)',
                    equipmentName: 'Компрессор К-100',
                    inspectionUuid: 'ppr-elec-task-1',
                  ),
                ],
              ),
            ];
          },
          (harness) async {
            await harness.signInDirectly(tester, username: 'all_dir_c');
            await harness.pumpApp(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));
            await harness.waitForNetworkIdle(tester);

            final visible =
                harness.dataProvider.getTasksForMachine('eq-comp-100');
            expect(visible.any((t) => t.uuid == 'ppr-elec-task-1'), isFalse);
            expect(visible.any((t) => t.uuid == 'problem-elec-task-1'), isTrue);
          },
        );
      },
    );

    testWidgets(
      '5. Переключение Другое+Приоритет -> Задача -> снятие Задачи сбрасывает приоритет и позволяет отправить обычный осмотр',
      (tester) async {
        await E2EAppHarness.run(
          tester,
          seedDefaultWalker: false,
          configureBackend: (backend) {
            seedMultiUsers(backend);
            backend.tasks.add(
              FakeSampoBackend.taskJson(
                uuid: 'mech-daily-1',
                periodicTaskUuid: 'pt-mech-daily-1',
                periodicTaskId: 8003,
                title: 'Ежедневный осмотр механика',
                equipmentUuid: 'eq-comp-100',
                equipmentId: 100,
                equipmentName: 'Компрессор К-100',
                directionScope: 'single',
                direction: dirMech,
                directions: const [dirMech],
              ),
            );
          },
          (harness) async {
            await harness.signInDirectly(tester, username: 'mech_a');
            await harness.pumpApp(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));
            await harness.waitForNetworkIdle(tester);

            await openEquipmentInspection(tester, harness);
            if (find.widgetWithText(FilledButton, 'Выбрать').evaluate().isNotEmpty) {
              await tester.tap(find.widgetWithText(FilledButton, 'Выбрать'));
              await harness.waitUntilGone(tester, find.byType(EquipmentDetailScreen));
              await harness.pumpFrames(tester, count: 4);
            }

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

            // Переключаемся на задачу -> подтверждаем «Оставить задачу».
            await tester.tap(find.text('Задачи'));
            await harness.waitUntilFound(tester, find.text('Ежедневно'));
            await tester.pump(const Duration(milliseconds: 400));
            await tester.ensureVisible(find.text('Ежедневно').last);
            await tester.tap(find.text('Ежедневно').last);
            await harness.waitUntilFound(tester, find.text('Ежедневный осмотр механика'));
            await tester.pump(const Duration(milliseconds: 250));
            await tester.tap(find.text('Ежедневный осмотр механика').last);
            await harness.waitUntilFound(tester, find.text(DialogStrings.taskOrProblemTitle));
            await tester.pump(const Duration(milliseconds: 250));
            await tester.tap(find.text(DialogStrings.keepTask));
            await harness.pumpFrames(tester, count: 4);
            await tester.tap(find.widgetWithText(FilledButton, 'Выбрать'));
            await harness.waitUntilGone(tester, find.byType(EquipmentDetailScreen));
            await harness.pumpFrames(tester, count: 4);

            // Снимаем задачу обратно.
            await tester.tap(find.text('Задачи'));
            await harness.waitUntilFound(tester, find.text('Ежедневно'));
            await tester.pump(const Duration(milliseconds: 400));
            await tester.ensureVisible(find.text('Ежедневно').last);
            await tester.tap(find.text('Ежедневно').last);
            await harness.waitUntilFound(tester, find.text('Ежедневный осмотр механика'));
            await tester.pump(const Duration(milliseconds: 250));
            await tester.tap(find.text('Ежедневный осмотр механика').last);
            await harness.pumpFrames(tester, count: 2);
            await tester.tap(find.widgetWithText(FilledButton, 'Выбрать'));
            await harness.waitUntilGone(tester, find.byType(EquipmentDetailScreen));
            await harness.pumpFrames(tester, count: 4);

            // Вводим обычный комментарий и отправляем — форма НЕ падает в «Нечего отправлять».
            final descField = find.byType(TextField).first;
            await tester.ensureVisible(descField);
            await tester.enterText(descField, 'Обычный осмотр без проблемы');
            await harness.pumpFrames(tester, count: 2);

            await confirmSendInspection(tester, harness);
            await harness.awaitAsync(tester, harness.dataProvider.syncScansFresh());
            await harness.waitForNetworkIdle(tester);

            final posts = harness.backend
                .requestsFor('/v1/company/fault_inspections/', method: 'POST');
            expect(posts, hasLength(1));
            expect(posts.single.multipartFields['comment'], 'Обычный осмотр без проблемы');
            expect(posts.single.multipartFields.containsKey('create_problem_task'), isFalse);
          },
        );
      },
    );

    testWidgets(
      '6. Общее устройство: изоляция офлайн-очереди A от B + наследование server capability при 503 у нового аккаунта B',
      (tester) async {
        var failOptionsForB = false;
        await E2EAppHarness.run(
          tester,
          seedDefaultWalker: false,
          configureBackend: (backend) {
            seedMultiUsers(backend);
            backend.onRequest = (req) async {
              if (failOptionsForB &&
                  req.method == 'GET' &&
                  req.path == '/v1/custom_role/problem-options') {
                return FakeHttpResponse.json(503, {'detail': 'Temporary error'});
              }
              return null;
            };
          },
          (harness) async {
            await harness.signInDirectly(tester, username: 'mech_a');
            await harness.pumpApp(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));
            await harness.waitForNetworkIdle(tester);

            // Механик A создаёт офлайн-проблему для Электрики.
            harness.goOffline();
            await openEquipmentInspection(tester, harness);
            await tester.tap(find.text('Проблема'));
            await harness.waitUntilFound(tester, find.text('Течь масла на сальнике'));
            await tester.pump(const Duration(milliseconds: 300));
            await tester.tap(find.text('Течь масла на сальнике'));
            await harness.pumpFrames(tester, count: 4);

            await tester.tap(find.text(ProblemDirectionStrings.title));
            await harness.waitUntilFound(tester, find.text('Электрика'));
            await tester.pump(const Duration(milliseconds: 300));
            await tester.tap(find.text('Электрика'));
            await harness.pumpFrames(tester, count: 4);

            await confirmSendInspection(tester, harness);
            await harness.pumpFrames(tester, count: 4);
            expect(harness.dataProvider.myQueuedScansCount, 1);

            // Входит новый аккаунт Электрик B при временном 503 на /problem-options.
            harness.goOnline();
            failOptionsForB = true;
            await switchAccount(tester, harness, username: 'elec_b');

            // 1) Очередь A полностью изолирована от B и не отправлена токеном B.
            expect(harness.dataProvider.myQueuedScansCount, 0);
            expect(harness.backend.tasks, isEmpty);

            // 2) Capability сервера (supported) унаследована от A: B шлёт единый POST 04a8858.
            expect(
              harness.dataProvider.problemDirectionsSupport.value,
              ProblemDirectionsSupport.supported,
            );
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

            final descField = find.byType(TextField).first;
            await tester.ensureVisible(descField);
            await tester.enterText(descField, 'Проблема B при 503 справочника');
            await harness.pumpFrames(tester, count: 2);

            await confirmSendInspection(tester, harness);
            await harness.awaitAsync(tester, harness.dataProvider.syncScansFresh());
            await harness.waitForNetworkIdle(tester);

            expect(harness.dataProvider.periodicTaskBox.isEmpty, isTrue);
            expect(
              harness.backend
                  .requestsFor('/v1/company/periodic_task/', method: 'POST'),
              isEmpty,
            );
            final bPosts = harness.backend
                .requestsFor('/v1/company/fault_inspections/', method: 'POST');
            expect(bPosts, hasLength(1));
            expect(bPosts.single.multipartFields['create_problem_task'], 'true');

            // 3) Механик A возвращается онлайн -> его офлайн-задача уходит и видна Электрику B.
            failOptionsForB = false;
            await switchAccount(tester, harness, username: 'mech_a');
            await harness.awaitAsync(tester, harness.dataProvider.syncScansFresh());
            await harness.waitForNetworkIdle(tester);
            expect(harness.dataProvider.scanBox.isEmpty, isTrue);

            await switchAccount(tester, harness, username: 'elec_b');
            final bTasks =
                harness.dataProvider.getTasksForMachine('eq-comp-100');
            expect(bTasks, hasLength(1));
            expect(
              bTasks.single.periodicTask?.description,
              contains('Течь масла на сальнике'),
            );
          },
        );
      },
    );

    testWidgets(
      '7. Две проблемы на одном станке отличимы в списке и находятся поиском по тексту описания',
      (tester) async {
        await E2EAppHarness.run(
          tester,
          seedDefaultWalker: false,
          configureBackend: (backend) {
            seedMultiUsers(backend);
            backend.tasks.addAll([
              FakeSampoBackend.taskJson(
                uuid: 'prob-1',
                periodicTaskUuid: 'pt-prob-1',
                periodicTaskId: 9001,
                title: 'Проблема',
                description: 'Неисправность: Течь масла на сальнике',
                priority: 'high',
                equipmentUuid: 'eq-comp-100',
                equipmentId: 100,
                equipmentName: 'Компрессор К-100',
                periodicityRule: 'once',
                targetType: 'ad_hoc',
                directionScope: 'single',
                problemDirectionMode: 'single',
                direction: dirElec,
                directions: const [dirElec],
              ),
              FakeSampoBackend.taskJson(
                uuid: 'prob-2',
                periodicTaskUuid: 'pt-prob-2',
                periodicTaskId: 9002,
                title: 'Проблема',
                description: 'Перегрев силового кабеля на щите',
                priority: 'medium',
                equipmentUuid: 'eq-comp-100',
                equipmentId: 100,
                equipmentName: 'Компрессор К-100',
                periodicityRule: 'once',
                targetType: 'ad_hoc',
                directionScope: 'single',
                problemDirectionMode: 'single',
                direction: dirElec,
                directions: const [dirElec],
              ),
            ]);
          },
          (harness) async {
            await harness.signInDirectly(tester, username: 'elec_b');
            await harness.pumpApp(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));
            await harness.waitForNetworkIdle(tester);

            harness.router.go('/tasks');
            await harness.waitUntilFound(tester, find.byType(EquipmentListScreen));
            await tester.tap(find.text('Компрессор К-100'));
            await harness.waitUntilFound(
              tester,
              find.byType(EquipmentDetailScreen),
            );
            await harness.waitUntilFound(tester, find.text('Однократно'));
            await tester.tap(find.text('Однократно'));
            await harness.pumpFrames(tester, count: 4);

            // Обе задачи отличимы по превью описания.
            expect(find.textContaining('Течь масла на сальнике'), findsOneWidget);
            expect(find.textContaining('Перегрев силового кабеля'), findsOneWidget);

            // Поиск по тексту описания оставляет только нужную проблему.
            final searchField = find.byType(TextField).first;
            await tester.enterText(searchField, 'кабеля');
            await harness.waitUntilGone(
              tester,
              find.textContaining('Течь масла на сальнике'),
            );
            expect(find.textContaining('Перегрев силового кабеля'), findsOneWidget);
            expect(find.textContaining('Течь масла на сальнике'), findsNothing);
          },
        );
      },
    );
  });
}

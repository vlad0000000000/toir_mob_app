@Tags(['e2e', 'e2e_repairs', 'e2e_spare_parts'])
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qr_scan_industry/src/design/app_theme.dart';
import 'package:qr_scan_industry/src/http/api.dart';
import 'package:qr_scan_industry/src/repairs/create_repair_screen.dart';
import 'package:qr_scan_industry/src/repairs/repair_detail_screen.dart';
import 'package:qr_scan_industry/src/repairs/repair_history_screen.dart';
import 'package:qr_scan_industry/src/repairs/repairs_list_screen.dart';
import 'package:qr_scan_industry/src/qr/qa_actions.dart';
import 'package:qr_scan_industry/src/spare_parts/spare_part_detail_screen.dart';
import 'package:qr_scan_industry/src/spare_parts/spare_parts_screen.dart';
import 'package:qr_scan_industry/src/widgets/filter_controls.dart';
import 'package:qr_scan_industry/src/widgets/spare_part_row.dart';
import 'package:qr_scan_industry/strings.dart';

import 'support/e2e_app_harness.dart';
import 'support/fake_sampo_backend.dart';

Future<void> _scrollTo(
  WidgetTester tester,
  Finder target, {
  required Type screen,
  double delta = 250,
}) async {
  await E2EAppHarness.dismissSnackBars(tester);
  final scrollable = find
      .descendant(
        of: find.byType(screen),
        matching: find.byWidgetPredicate(
          (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
        ),
      )
      .first;
  if (target.evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      target,
      delta,
      scrollable: scrollable,
      maxScrolls: 15,
    );
  }
  await tester.ensureVisible(target.first);
  await tester.pump(const Duration(milliseconds: 50));
}

void main() {
  group('Этап 4. Ремонты и каталог ЗИП', () {
    testWidgets(
      '1a. Список ремонтов: бейдж на главной, фильтрация статусов (включая закрытые) и поиск',
      (tester) async {
        await E2EAppHarness.run(
          tester,
          configureBackend: (backend) {
            backend.equipment = [
              FakeSampoBackend.equipmentJson(
                id: 101,
                uuid: 'eq-rep-1',
                name: 'Компрессор винтовой КВ-10',
                typeModel: 'КВ-10',
                serialNumber: 'SN-101',
              ),
              FakeSampoBackend.equipmentJson(
                id: 102,
                uuid: 'eq-rep-2',
                name: 'Токарный станок 16К20',
                typeModel: '16К20',
                serialNumber: 'SN-102',
              ),
              FakeSampoBackend.equipmentJson(
                id: 103,
                uuid: 'eq-rep-3',
                name: 'Кран-балка КБ-5',
                typeModel: 'КБ-5',
                serialNumber: 'SN-103',
              ),
              FakeSampoBackend.equipmentJson(
                id: 104,
                uuid: 'eq-rep-4',
                name: 'Насос подпиточный НП-4',
                typeModel: 'НП-4',
                serialNumber: 'SN-104',
              ),
            ];
            backend.repairs = [
              FakeSampoBackend.repairJson(
                id: 201,
                uuid: 'rep-open-1',
                equipmentUuid: 'eq-rep-1',
                equipmentName: 'Компрессор винтовой КВ-10',
                status: 'open',
                responsibleUserUuid: 'walker-1',
                responsibleUserFullname: 'Иванов Иван',
              ),
              FakeSampoBackend.repairJson(
                id: 202,
                uuid: 'rep-sched-2',
                equipmentUuid: 'eq-rep-2',
                equipmentName: 'Токарный станок 16К20',
                status: 'scheduled',
                startedAt: DateTime.now()
                    .toUtc()
                    .add(const Duration(days: 2))
                    .toIso8601String(),
                responsibleUserUuid: 'walker-1',
                responsibleUserFullname: 'Иванов Иван',
              ),
              FakeSampoBackend.repairJson(
                id: 203,
                uuid: 'rep-review-3',
                equipmentUuid: 'eq-rep-3',
                equipmentName: 'Кран-балка КБ-5',
                status: 'under_review',
                underReviewAt: DateTime.now().toUtc().toIso8601String(),
                responsibleUserUuid: 'walker-1',
                responsibleUserFullname: 'Иванов Иван',
                allowedActions: const [],
              ),
            ];
            backend.recentClosedRepairs = [
              FakeSampoBackend.repairJson(
                id: 204,
                uuid: 'rep-closed-4',
                equipmentUuid: 'eq-rep-4',
                equipmentName: 'Насос подпиточный НП-4',
                status: 'closed',
                completedAt: DateTime.now().toUtc().toIso8601String(),
                responsibleUserUuid: 'walker-1',
                responsibleUserFullname: 'Иванов Иван',
                allowedActions: const [],
              ),
            ];
          },
          (harness) async {
            await harness.signInDirectly(tester);
            await harness.pumpApp(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));
            await harness.waitForNetworkIdle(tester);

            // На главной есть плитка «Ремонты» с бейджем активных ремонтов (open + scheduled = 2).
            expect(find.text('Ремонты'), findsOneWidget);
            expect(harness.dataProvider.activeRepairsCount.value, 2);
            expect(find.text('2'), findsWidgets);
            await tester.tap(find.text('Ремонты'));
            await harness.waitUntilFound(
              tester,
              find.byType(RepairsListScreen),
            );

            // По умолчанию активны «Запланирован» и «Открыт».
            expect(find.text('Компрессор винтовой КВ-10'), findsOneWidget);
            expect(find.text('Токарный станок 16К20'), findsOneWidget);
            expect(find.text('Кран-балка КБ-5'), findsNothing);
            expect(find.text('Насос подпиточный НП-4'), findsNothing);

            // Открываем лист фильтров и добавляем «На рассмотрении» и «Закрыт».
            await tester.tap(find.byType(FilterButton));
            await harness.waitUntilFound(
              tester,
              find.text(RepairStrings.statusUnderReview),
            );
            await tester.pump(const Duration(milliseconds: 400));
            await tester.tap(find.text(RepairStrings.statusUnderReview));
            await tester.pump();
            await tester.tap(find.text(RepairStrings.statusClosed));
            await tester.pump();
            await tester.tap(find.text(FilterStrings.show));
            await tester.pump(const Duration(milliseconds: 400));
            await harness.waitForNetworkIdle(tester);

            await harness.waitUntilFound(
              tester,
              find.text('Насос подпиточный НП-4'),
            );
            await _scrollTo(
              tester,
              find.text('Кран-балка КБ-5'),
              screen: RepairsListScreen,
            );
            expect(find.text('Кран-балка КБ-5'), findsOneWidget);
            expect(
              harness.backend.requestsFor(
                '/v1/repairs/recent-closed',
                method: 'GET',
              ),
              isNotEmpty,
            );

            // Поиск фильтрует ремонты по названию оборудования (с debounce 250 мс).
            await tester.enterText(find.byType(TextField), 'Кран-балка');
            await tester.pump(const Duration(milliseconds: 400));
            await harness.waitUntilGone(
              tester,
              find.text('Компрессор винтовой КВ-10'),
            );
            expect(find.text('Кран-балка КБ-5'), findsOneWidget);
          },
        );
      },
    );

    testWidgets(
      '1b. Ошибка первичной синхронизации ремонтов показывает экран ошибки с «Повторить» вместо ложного пустого списка',
      (tester) async {
        await E2EAppHarness.run(
          tester,
          configureBackend: (backend) {
            backend.repairs = [
              FakeSampoBackend.repairJson(
                id: 210,
                uuid: 'rep-retry-1',
                equipmentUuid: 'eq-retry-1',
                equipmentName: 'Пресс кривошипный ПК-50',
                status: 'open',
                responsibleUserUuid: 'walker-1',
              ),
            ];
            // Роняем первичные запросы /v1/repairs/ (mainSync + первый вход на экран).
            for (var i = 0; i < 2; i++) {
              backend.enqueueResponse(
                '/v1/repairs/',
                FakeHttpResponse.json(503, {'detail': 'Service unavailable'}),
                method: 'GET',
              );
            }
          },
          (harness) async {
            await harness.signInDirectly(tester);
            await harness.pumpApp(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));
            await harness.waitForNetworkIdle(tester);

            await tester.tap(find.text('Ремонты'));
            await harness.waitUntilFound(
              tester,
              find.byType(RepairsListScreen),
            );
            await harness.waitForNetworkIdle(tester);

            await harness.waitUntilFound(
              tester,
              find.text(RepairStrings.listSyncFailedTitle),
              reason:
                  'При ошибке первичной загрузки ремонтов должен показываться экран ошибки, а не «Ремонтов нет»',
            );
            expect(find.text(RepairStrings.listEmptyTitle), findsNothing);

            // Очищаем оставшиеся сбои (если были) и нажимаем «Повторить».
            await tester.tap(find.text(SparePartStrings.retry));
            await harness.waitForNetworkIdle(tester);
            // Если 503 ещё оставался в очереди — жмём ещё раз, пока не дойдём до 200.
            if (find.text(RepairStrings.listSyncFailedTitle).evaluate().isNotEmpty) {
              await tester.tap(find.text(SparePartStrings.retry));
              await harness.waitForNetworkIdle(tester);
            }

            await harness.waitUntilFound(
              tester,
              find.text('Пресс кривошипный ПК-50'),
            );
            expect(find.text(RepairStrings.listSyncFailedTitle), findsNothing);
          },
        );
      },
    );

    testWidgets(
      '2. Полный жизненный цикл ремонта онлайн: создание с компонентом и нормой, расход, ETag If-Match, фото, отправка на рассмотрение и история',
      (tester) async {
        await E2EAppHarness.run(
          tester,
          configureBackend: (backend) {
            backend.equipment = [
              FakeSampoBackend.equipmentJson(
                id: 300,
                uuid: 'eq-life-300',
                name: 'Станок расточной РТ-300',
                components: [
                  FakeSampoBackend.componentJson(
                    uuid: 'comp-spindle-block',
                    name: 'Шпиндельный узел',
                    kind: 'block',
                    path: ['Шпиндельный узел'],
                  ),
                  FakeSampoBackend.componentJson(
                    uuid: 'comp-bearing-node',
                    name: 'Опора шпинделя',
                    kind: 'node',
                    parentUuid: 'comp-spindle-block',
                    path: ['Шпиндельный узел', 'Опора шпинделя'],
                  ),
                ],
              ),
            ];
            backend.spareParts = [
              FakeSampoBackend.sparePartJson(
                uuid: 'sp-bearing-1',
                name: 'Подшипник 6205-2RS',
                quantity: 12,
                minimumStock: 3,
                stockNorm: 10,
              ),
            ];
            backend.consumptionNorms = [
              FakeSampoBackend.consumptionNormJson(
                uuid: 'norm-spindle-1',
                name: 'Норма замены подшипника шпинделя',
                equipmentUuid: 'eq-life-300',
                items: [
                  {
                    'spare_part': {
                      'uuid': 'sp-bearing-1',
                      'name': 'Подшипник 6205-2RS',
                    },
                    'quantity': '2.00',
                  },
                ],
              ),
            ];
          },
          (harness) async {
            await harness.signInDirectly(tester);
            await harness.awaitAsync(
              tester,
              harness.mockImagePickerBytes([FakeSampoBackend.validPngBytes]),
            );
            await harness.awaitAsync(
              tester,
              harness.dataProvider.cacheEquipmentComponentsRaw(
                'eq-life-300',
                jsonEncode(harness.backend.equipment.first['components']),
                generation: harness.dataProvider.cacheGeneration,
              ),
            );
            await harness.pumpApp(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));
            await harness.waitForNetworkIdle(tester);

            final machine = harness.dataProvider.inventoryRecords
                .firstWhere((e) => e.uuid == 'eq-life-300');
            harness.router.push('/repair_create', extra: machine);
            await harness.waitUntilFound(
              tester,
              find.byType(CreateRepairScreen),
            );
            await harness.waitForNetworkIdle(tester);

            // 1. Выбираем компонент «Опора шпинделя».
            await tester.tap(find.text(RepairStrings.componentAllEquipment));
            await harness.waitUntilFound(tester, find.text('Опора шпинделя'));
            await tester.pump(const Duration(milliseconds: 400));
            await tester.tap(find.text('Опора шпинделя'));
            await tester.pump(const Duration(milliseconds: 400));

            // 2. Выбираем норму расхода.
            await tester.ensureVisible(find.text(RepairStrings.normNotSet));
            await tester.tap(find.text(RepairStrings.normNotSet));
            await harness.waitUntilFound(
              tester,
              find.text('Норма замены подшипника шпинделя'),
            );
            await tester.pump(const Duration(milliseconds: 400));
            await tester.tap(find.text('Норма замены подшипника шпинделя'));
            await tester.pump(const Duration(milliseconds: 400));

            // 3. Вводим начальный комментарий и создаём ремонт.
            final createComment = find.descendant(
              of: find.byType(CreateRepairScreen),
              matching: find.byType(TextField),
            );
            await tester.ensureVisible(createComment);
            await tester.enterText(createComment, 'Люфт опоры шпинделя');

            final createBtn = find.text(RepairStrings.createSubmit);
            await tester.ensureVisible(createBtn);
            await tester.tap(createBtn);

            // Автоматический переход на карточку созданного ремонта.
            await harness.waitUntilFound(
              tester,
              find.byType(RepairDetailScreen),
            );
            await harness.waitForNetworkIdle(tester);

            final postReqs = harness.backend.requestsFor(
              '/v1/repairs/',
              method: 'POST',
            );
            expect(postReqs.length, 1);
            expect(postReqs.single.header('idempotency-key'), isNotEmpty);
            final postBody = postReqs.single.jsonBody as Map<String, dynamic>;
            expect(postBody['equipment_uuid'], 'eq-life-300');
            expect(postBody['component_uuid'], 'comp-bearing-node');
            expect(postBody['consumption_norm_uuid'], 'norm-spindle-1');
            expect(postBody['comment'], 'Люфт опоры шпинделя');

            final createdUuid = harness.backend.repairs.single['uuid'] as String;

            // 4. В карточке ремонта заполняем расход из нормы и обновляем комментарий.
            final fillNormBtn = find.text(RepairCardStrings.fillFromNorm);
            await _scrollTo(tester, fillNormBtn, screen: RepairDetailScreen);
            await tester.tap(fillNormBtn);
            await harness.waitUntilFound(
              tester,
              find.text('Подшипник 6205-2RS'),
            );

            final detailComment = find.descendant(
              of: find.byType(RepairDetailScreen),
              matching: find.byWidgetPredicate(
                (w) =>
                    w is TextField &&
                    w.decoration?.hintText == RepairCardStrings.commentHint,
              ),
            );
            await _scrollTo(
              tester,
              detailComment,
              screen: RepairDetailScreen,
              delta: -250,
            );
            await tester.enterText(
              detailComment,
              'Подшипник 6205-2RS заменён, проверка пройдена',
            );
            await harness.pumpFrames(tester, count: 2);

            // 5. Нажимаем «Сохранить» -> проверяем PATCH с If-Match (сильный ETag).
            await tester.tap(find.text(RepairCardStrings.save));
            await harness.waitForCondition(
              tester,
              () => harness.backend
                  .requestsFor('/v1/repairs/$createdUuid', method: 'PATCH')
                  .isNotEmpty,
              reason:
                  'Сохранение ремонта должно отправить PATCH /v1/repairs/{uuid}',
            );
            await harness.waitForNetworkIdle(tester);
            await harness.pumpFrames(tester, count: 4);

            final patchReqsAfterSave = harness.backend.requestsFor(
              '/v1/repairs/$createdUuid',
              method: 'PATCH',
            );
            expect(patchReqsAfterSave.length, 1);
            expect(
              patchReqsAfterSave.single.header('if-match'),
              '"rep-$createdUuid-v1"',
              reason: 'PATCH правки ремонта обязан нести сильный ETag в If-Match',
            );
            expect(
              patchReqsAfterSave.single.header('idempotency-key'),
              isNotEmpty,
            );
            final saveBody =
                patchReqsAfterSave.single.jsonBody as Map<String, dynamic>;
            expect(
              saveBody['comment'],
              'Подшипник 6205-2RS заменён, проверка пройдена',
            );
            expect(
              (saveBody['actual_consumptions'] as List).length,
              1,
            );

            // 6. Прикрепляем фото (через замоканный image_picker) -> POST /photos.
            final addPhotoBtn = find.text(RepairCardStrings.photoAdd);
            await _scrollTo(tester, addPhotoBtn, screen: RepairDetailScreen);
            await tester.tap(addPhotoBtn);
            await harness.waitUntilFound(
              tester,
              find.text(RepairCardStrings.photoFromGallery),
            );
            await tester.pump(const Duration(milliseconds: 400));
            await tester.tap(find.text(RepairCardStrings.photoFromGallery));
            await harness.waitUntilFound(
              tester,
              find.text(RepairCardStrings.photoAdded),
            );
            await harness.waitForNetworkIdle(tester);

            final photoReqs = harness.backend.requestsFor(
              '/v1/repairs/$createdUuid/photos',
              method: 'POST',
            );
            expect(photoReqs.length, 1);
            expect(photoReqs.single.multipartFiles.length, 1);
            expect(
              photoReqs.single.multipartFiles.single.bytes,
              FakeSampoBackend.validPngBytes,
            );

            // 7. Отправляем ремонт «На рассмотрение» и подтверждаем в диалоге.
            await E2EAppHarness.dismissSnackBars(tester);
            await tester.tap(find.text(RepairCardStrings.submit));
            await harness.waitUntilFound(tester, find.byType(Dialog));
            await tester.tap(
              find.descendant(
                of: find.byType(Dialog),
                matching: find.text(RepairCardStrings.submit),
              ),
            );
            await harness.waitUntilGone(tester, find.byType(Dialog));
            await harness.waitForCondition(
              tester,
              () =>
                  harness.backend
                      .requestsFor('/v1/repairs/$createdUuid', method: 'PATCH')
                      .length >=
                  2,
              reason:
                  'Отправка ремонта на рассмотрение должна выполнить второй PATCH',
            );
            await harness.waitForNetworkIdle(tester);
            await E2EAppHarness.dismissSnackBars(tester);

            // Баннер режима проверки находится в верхней части ListView.
            await _scrollTo(
              tester,
              find.text(RepairCardStrings.lockedUnderReview),
              screen: RepairDetailScreen,
              delta: -250,
            );
            expect(
              find.text(RepairCardStrings.lockedUnderReview),
              findsOneWidget,
              reason:
                  'После отправки на рассмотрение карточка должна перейти в режим проверки',
            );
            final patchReqsAfterSubmit = harness.backend.requestsFor(
              '/v1/repairs/$createdUuid',
              method: 'PATCH',
            );
            expect(patchReqsAfterSubmit.length, 2);
            expect(
              patchReqsAfterSubmit.last.header('if-match'),
              '"rep-$createdUuid-v2"',
            );
            expect(
              (patchReqsAfterSubmit.last.jsonBody as Map)['status'],
              'under_review',
            );

            // 8. Открываем «История изменений» -> RepairHistoryScreen показывает события.
            final historyEntry = find.text(RepairHistoryStrings.entry);
            await _scrollTo(tester, historyEntry, screen: RepairDetailScreen);
            await tester.tap(historyEntry);
            await harness.waitUntilFound(
              tester,
              find.byType(RepairHistoryScreen),
            );
            await harness.waitForNetworkIdle(tester);
            await harness.waitUntilFound(
              tester,
              find.text(RepairHistoryStrings.eventsCount(2)),
            );
            expect(
              find.textContaining(
                RepairHistoryStrings.actionCreated,
                findRichText: true,
              ),
              findsOneWidget,
            );
            expect(
              find.textContaining(
                RepairHistoryStrings.actionSubmitted,
                findRichText: true,
              ),
              findsOneWidget,
            );
          },
        );
      },
    );

    testWidgets(
      '3. Свободный ремонт должности берётся в работу, а чужой ремонт открывается только для просмотра',
      (tester) async {
        await E2EAppHarness.run(
          tester,
          configureBackend: (backend) {
            backend.repairs = [
              FakeSampoBackend.repairJson(
                id: 401,
                uuid: 'rep-free-role',
                equipmentUuid: 'eq-401',
                equipmentName: 'Редуктор цилиндрический Ц2У',
                status: 'open',
                responsibleUserUuid: null,
                responsibleRoleUuid: 'role-walker-1',
                responsibleRoleName: 'Обходчик',
                allowedActions: const ['claim'],
              ),
              FakeSampoBackend.repairJson(
                id: 402,
                uuid: 'rep-other-user',
                equipmentUuid: 'eq-402',
                equipmentName: 'Пила ленточная ПЛ-2',
                status: 'open',
                responsibleUserUuid: 'walker-other-99',
                responsibleUserFullname: 'Петров Пётр',
                allowedActions: const [],
              ),
            ];
          },
          (harness) async {
            await harness.signInDirectly(tester);
            await harness.pumpApp(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));
            await harness.waitForNetworkIdle(tester);

            // Часть 1: свободный ремонт -> «Взять в работу» -> редактируемый режим.
            harness.router.push('/repairs/rep-free-role');
            await harness.waitUntilFound(
              tester,
              find.byType(RepairDetailScreen),
            );
            await harness.waitForNetworkIdle(tester);

            await harness.waitUntilFound(
              tester,
              find.text(RepairCardStrings.claim),
            );
            expect(find.text(RepairCardStrings.save), findsNothing);

            await tester.tap(find.text(RepairCardStrings.claim));
            await harness.waitForNetworkIdle(tester);
            await harness.waitUntilFound(
              tester,
              find.text(RepairCardStrings.save),
              reason:
                  'После взятия в работу должны открыться кнопки редактирования',
            );
            expect(find.text(RepairCardStrings.submit), findsOneWidget);

            final claimReqs = harness.backend.requestsFor(
              '/v1/repairs/rep-free-role',
              method: 'PATCH',
            );
            expect(claimReqs.length, 1);
            expect(
              claimReqs.single.jsonBody,
              {'responsible_user_uuid': 'walker-1'},
            );

            // Часть 2: чужой ремонт -> плашка «только просмотр», кнопок правки нет.
            harness.router.push('/repairs/rep-other-user');
            await harness.waitForNetworkIdle(tester);
            await harness.waitUntilFound(
              tester,
              find.text(RepairCardStrings.lockedNotMine),
              reason:
                  'Чужой ремонт должен показывать плашку «только просмотр»',
            );
            expect(find.text(RepairCardStrings.claim), findsNothing);
            expect(find.text(RepairCardStrings.save), findsNothing);
            expect(find.text(RepairCardStrings.submit), findsNothing);
          },
        );
      },
    );

    testWidgets(
      '4. Офлайн-черновик ремонта: создание без связи, правка и фото в /repair_draft/:localId и бесшовная подмена на серверный UUID',
      (tester) async {
        await E2EAppHarness.run(
          tester,
          configureBackend: (backend) {
            backend.equipment = [
              FakeSampoBackend.equipmentJson(
                id: 500,
                uuid: 'eq-off-500',
                name: 'Дробилка молотковая ДМ-500',
              ),
            ];
          },
          (harness) async {
            await harness.signInDirectly(tester);
            await harness.awaitAsync(
              tester,
              harness.mockImagePickerBytes([FakeSampoBackend.validPngBytesAlt]),
            );
            await harness.pumpApp(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));
            await harness.waitForNetworkIdle(tester);

            // Переводим клиент в офлайн.
            API.simulateOffline = true;
            final machine = harness.dataProvider.inventoryRecords
                .firstWhere((e) => e.uuid == 'eq-off-500');
            harness.router.push('/repair_create', extra: machine);
            await harness.waitUntilFound(
              tester,
              find.byType(CreateRepairScreen),
            );

            final createComment = find.descendant(
              of: find.byType(CreateRepairScreen),
              matching: find.byType(TextField),
            );
            await _scrollTo(tester, createComment, screen: CreateRepairScreen);
            await tester.enterText(createComment, 'Офлайн-черновик ремонта');

            final createBtn = find.text(RepairStrings.createSubmit);
            await _scrollTo(tester, createBtn, screen: CreateRepairScreen);
            await tester.tap(createBtn);

            // Без связи черновик сохраняется в pendingRepairBox, открывается список.
            await harness.waitUntilFound(
              tester,
              find.byType(RepairsListScreen),
            );
            expect(harness.dataProvider.pendingRepairs.length, 1);
            expect(
              harness.backend.requestsFor('/v1/repairs/', method: 'POST'),
              isEmpty,
            );
            expect(find.text('Дробилка молотковая ДМ-500'), findsOneWidget);

            // Открываем черновик (/repair_draft/:localId), правим комментарий и добавляем фото.
            await tester.tap(find.text('Дробилка молотковая ДМ-500'));
            await harness.waitUntilFound(
              tester,
              find.byType(RepairDetailScreen),
            );
            expect(harness.router.routeInformationProvider.value.uri.path, startsWith('/repair_draft/'));

            final draftComment = find.descendant(
              of: find.byType(RepairDetailScreen),
              matching: find.byWidgetPredicate(
                (w) =>
                    w is TextField &&
                    w.decoration?.hintText == RepairCardStrings.commentHint,
              ),
            );
            await _scrollTo(tester, draftComment, screen: RepairDetailScreen);
            await tester.enterText(
              draftComment,
              'Офлайн-черновик + доп. осмотр молотков',
            );
            await tester.pump();
            await tester.tap(find.text(RepairCardStrings.save));
            await harness.waitUntilFound(
              tester,
              find.text(RepairCardStrings.queuedSave),
            );

            final addPhotoBtn = find.text(RepairCardStrings.photoAdd);
            await _scrollTo(tester, addPhotoBtn, screen: RepairDetailScreen);
            await tester.tap(addPhotoBtn);
            await harness.waitUntilFound(
              tester,
              find.text(RepairCardStrings.photoFromGallery),
            );
            await tester.pump(const Duration(milliseconds: 400));
            await tester.tap(find.text(RepairCardStrings.photoFromGallery));
            await harness.waitUntilFound(
              tester,
              find.text(RepairCardStrings.photoQueued),
            );
            expect(
              harness.dataProvider.pendingRepairs.single.photoPaths.length,
              1,
            );

            // Возвращаем связь и нажимаем «Повторить отправку» прямо на карточке черновика:
            // экран сам создаст ремонт, загрузит фото, дошлёт правку и бесшовно
            // переключится с /repair_draft/:localId на /repairs/:uuid.
            API.simulateOffline = false;
            API.retryConnectionNow();
            final retryBtn = find.text('Повторить отправку');
            await _scrollTo(tester, retryBtn, screen: RepairDetailScreen);
            await tester.tap(retryBtn);

            // После успешной синхронизации черновика экран возвращается в список
            // ремонтов, где вместо черновика уже лежит серверный ремонт №1001.
            await harness.waitUntilFound(
              tester,
              find.byType(RepairsListScreen),
            );
            await harness.waitForNetworkIdle(tester);
            await harness.waitUntilFound(
              tester,
              find.textContaining('№1001'),
            );
            expect(find.text(RepairStrings.draftPill), findsNothing);
            expect(find.text('Дробилка молотковая ДМ-500'), findsOneWidget);

            // На сервере создан ровно 1 ремонт, фото загружено, правка применена,
            // черновик очищен без дублей.
            final postReqs = harness.backend.requestsFor(
              '/v1/repairs/',
              method: 'POST',
            );
            expect(postReqs.length, 1);
            expect(harness.backend.repairs.length, 1);
            final serverUuid = harness.backend.repairs.single['uuid'] as String;
            final photoReqs = harness.backend.requestsFor(
              '/v1/repairs/$serverUuid/photos',
              method: 'POST',
            );
            expect(photoReqs.length, 1);
            expect(
              photoReqs.single.multipartFiles.single.bytes,
              FakeSampoBackend.validPngBytesAlt,
            );
            expect(harness.dataProvider.pendingRepairs, isEmpty);
            expect(
              harness.backend.repairs.single['comment'],
              'Офлайн-черновик + доп. осмотр молотков',
            );

            // Открываем ремонт из списка -> попадаем уже на серверный /repairs/:uuid.
            await tester.tap(find.text('Дробилка молотковая ДМ-500'));
            await harness.waitUntilFound(
              tester,
              find.byType(RepairDetailScreen),
            );
            await harness.waitForNetworkIdle(tester);
            expect(
              harness.router.routeInformationProvider.value.uri.path,
              '/repairs/$serverUuid',
            );
            expect(
              find.text(RepairCardStrings.titleWithId(1001)),
              findsOneWidget,
            );
          },
        );
      },
    );

    testWidgets(
      '5a. Каталог ЗИП: ошибка первичной загрузки с «Повторить», курсорная пагинация >100 позиций, поиск и индикаторы остатков',
      (tester) async {
        await E2EAppHarness.run(
          tester,
          configureBackend: (backend) {
            backend.spareParts = [
              FakeSampoBackend.sparePartJson(
                uuid: 'sp-zero',
                name: 'Адаптер нулевой А-0',
                supplierCode: 'ART-000',
                quantity: 0,
                minimumStock: 2,
                stockNorm: 10,
              ),
              FakeSampoBackend.sparePartJson(
                uuid: 'sp-low',
                name: 'Болт критический М12',
                supplierCode: 'ART-LOW',
                quantity: 1,
                minimumStock: 5,
                stockNorm: 20,
              ),
              FakeSampoBackend.sparePartJson(
                uuid: 'sp-below-norm',
                name: 'Вал промежуточный ВП-10',
                supplierCode: 'ART-WARN',
                quantity: 10,
                minimumStock: 5,
                stockNorm: 20,
              ),
              FakeSampoBackend.sparePartJson(
                uuid: 'sp-ok',
                name: 'Втулка бронзовая ВБ-40',
                supplierCode: 'ART-OK',
                quantity: 25,
                minimumStock: 5,
                stockNorm: 20,
              ),
              for (var i = 5; i <= 125; i++)
                FakeSampoBackend.sparePartJson(
                  uuid: 'sp-item-$i',
                  name: 'Деталь складская №$i',
                  supplierCode: 'ART-$i',
                  quantity: 15,
                  minimumStock: 2,
                  stockNorm: 10,
                ),
            ];
            // Роняем первичные запросы каталога ЗИП (mainSync + первый вход).
            for (var i = 0; i < 3; i++) {
              backend.enqueueResponse(
                '/v1/company/spare_parts/',
                FakeHttpResponse.json(503, {'detail': 'Busy'}),
                method: 'GET',
              );
            }
          },
          (harness) async {
            await harness.signInDirectly(tester);
            await harness.pumpApp(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));
            await harness.waitForNetworkIdle(tester);

            await tester.tap(find.text('ЗИП'));
            await harness.waitUntilFound(tester, find.byType(SparePartsScreen));
            await harness.waitForNetworkIdle(tester);

            await harness.waitUntilFound(
              tester,
              find.text(SparePartStrings.catalogSyncFailedTitle),
              reason:
                  'При сбое первичной загрузки каталога ЗИП должен показываться экран ошибки с кнопкой «Повторить»',
            );

            // Повторяем загрузку (снимая возможный остаток 503 в очереди).
            for (var attempt = 0; attempt < 3; attempt++) {
              if (find
                  .text(SparePartStrings.catalogSyncFailedTitle)
                  .evaluate()
                  .isEmpty) {
                break;
              }
              await tester.tap(find.text(SparePartStrings.retry));
              await harness.waitForNetworkIdle(tester);
              await harness.pumpFrames(tester, count: 4);
            }

            await harness.waitUntilFound(
              tester,
              find.text('Адаптер нулевой А-0'),
            );
            // Проверяем цветовые индикаторы всех 4 уровней остатка в строках SparePartRow.
            final cs = Theme.of(
              tester.element(find.byType(SparePartsScreen)),
            ).colorScheme;
            Color? stockColorFor(String name) {
              final row = find.ancestor(
                of: find.text(name),
                matching: find.byType(SparePartRow),
              );
              final richText = tester.widget<Text>(
                find.descendant(
                  of: row,
                  matching: find.byWidgetPredicate(
                    (w) => w is Text && w.textSpan != null,
                  ),
                ),
              );
              final rootSpan = richText.textSpan! as TextSpan;
              final stockSpan = rootSpan.children!.last as TextSpan;
              return stockSpan.style?.color;
            }

            expect(stockColorFor('Адаптер нулевой А-0'), cs.error);
            expect(stockColorFor('Болт критический М12'), cs.error);
            expect(stockColorFor('Вал промежуточный ВП-10'), cs.warning);
            expect(stockColorFor('Втулка бронзовая ВБ-40'), isNull);

            // Курсорная пагинация выкачала все 125 позиций за 2 страницы (100 + 25).
            expect(harness.dataProvider.spareParts.length, 125);
            final sparePartGets = harness.backend.requestsFor(
              '/v1/company/spare_parts/',
              method: 'GET',
            );
            expect(
              sparePartGets.any(
                (r) => r.queryParametersAll['cursor']?.firstOrNull == 'offset:100',
              ),
              isTrue,
              reason: 'Каталог >100 позиций обязан грузиться второй страницей по cursor',
            );

            // Поиск находит позицию из второй страницы (>100).
            await tester.enterText(find.byType(TextField), 'Деталь складская №125');
            await tester.pump(const Duration(milliseconds: 300));
            await harness.waitUntilFound(
              tester,
              find.text('Деталь складская №125'),
            );
            expect(find.text('Адаптер нулевой А-0'), findsNothing);
          },
        );
      },
    );

    testWidgets(
      '5b. Карточка ЗИП: плашка «Остаток уточняется» (очередь сверки M2) и перечитывание актуального остатка GET /spare_parts/{uuid}',
      (tester) async {
        await E2EAppHarness.run(
          tester,
          configureBackend: (backend) {
            backend.spareParts = [
              FakeSampoBackend.sparePartJson(
                uuid: 'sp-m2-verify',
                name: 'Ремень приводной SPA-1250',
                supplierCode: 'SPA-1250',
                quantity: 10,
                minimumStock: 3,
                stockNorm: 12,
              ),
            ];
          },
          (harness) async {
            await harness.signInDirectly(tester);
            await harness.pumpApp(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));
            await harness.waitForNetworkIdle(tester);

            // Помечаем позицию в очереди сверки M2 и в офлайне открываем карточку:
            // видна плашка «Остаток уточняется» и кэшированное значение 10.
            await harness.awaitAsync(
              tester,
              harness.dataProvider.markSparePartStocksPendingVerification(
                const ['sp-m2-verify'],
                generation: harness.dataProvider.cacheGeneration,
              ),
            );
            API.simulateOffline = true;

            await tester.tap(find.text('ЗИП'));
            await harness.waitUntilFound(tester, find.byType(SparePartsScreen));
            await harness.waitUntilFound(
              tester,
              find.text('Ремень приводной SPA-1250'),
            );
            await tester.tap(find.text('Ремень приводной SPA-1250'));
            await harness.waitUntilFound(
              tester,
              find.byType(SparePartDetailScreen),
            );
            await harness.waitUntilFound(
              tester,
              find.text(SparePartStrings.stockVerifying),
              reason:
                  'Пока позиция в очереди сверки M2, в карточке должна быть плашка «Остаток уточняется»',
            );
            expect(find.text('10'), findsOneWidget);

            // На сервере остаток уже стал 7; возвращаем связь и выполняем сверку M2.
            harness.backend.spareParts.first['quantity'] = '7.00';
            API.simulateOffline = false;
            API.retryConnectionNow();
            await harness.awaitAsync(
              tester,
              harness.dataProvider.refreshPendingSparePartStocks(),
            );
            await harness.waitForNetworkIdle(tester);
            await harness.pumpFrames(tester, count: 4);

            // Запрос GET /v1/company/spare_parts/sp-m2-verify обновил остаток до 7
            // и снял плашку «Остаток уточняется».
            expect(
              harness.backend.requestsFor(
                '/v1/company/spare_parts/sp-m2-verify',
                method: 'GET',
              ),
              isNotEmpty,
            );
            await harness.waitUntilGone(
              tester,
              find.text(SparePartStrings.stockVerifying),
            );
            expect(find.text('7'), findsOneWidget);
          },
        );
      },
    );
  });
}

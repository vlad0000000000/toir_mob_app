@Tags(['e2e', 'e2e_offline'])
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/src/data/data_provider.dart';
import 'package:qr_scan_industry/src/model/pending_repair.dart';
import 'package:qr_scan_industry/src/model/pending_repair_update.dart';
import 'package:qr_scan_industry/src/model/periodic_task_request.dart';
import 'package:qr_scan_industry/src/model/scan.dart';
import 'package:qr_scan_industry/src/model/usage_update.dart';
import 'package:qr_scan_industry/src/qr/problem_report_conflict_screen.dart';
import 'package:qr_scan_industry/src/qr/qa_actions.dart';
import 'package:qr_scan_industry/src/qr/rejected_queue_screen.dart';
import 'package:qr_scan_industry/src/qr/scan_conflict_screen.dart';
import 'package:qr_scan_industry/src/qr/usage_conflict_screen.dart';
import 'package:qr_scan_industry/src/repairs/repair_conflict_screen.dart';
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
  group('Этап 5. Офлайн-режим, конфликты отправки и M2-восстановление', () {
    testWidgets(
      '1. Полный офлайн-обход, холодный перезапуск и автоматическая досылка всех 4 очередей без дублей',
      (tester) async {
        await E2EAppHarness.run(
          tester,
          configureBackend: (backend) {
            backend.equipment = [
              FakeSampoBackend.equipmentJson(
                id: 1,
                uuid: 'eq-off-1',
                name: 'Компрессор К-1',
                usageParameters: [
                  FakeSampoBackend.usageParameterJson(
                    id: 11,
                    uuid: 'up-off-1',
                    currentValue: 100,
                  ),
                ],
              ),
            ];
            backend.spareParts = [
              FakeSampoBackend.sparePartJson(
                uuid: 'sp-off-1',
                name: 'Фильтр Ф-1',
                quantity: 10,
              ),
            ];
            backend.tasks = [
              FakeSampoBackend.taskJson(
                uuid: 'task-off-1',
                periodicTaskUuid: 'pt-off-1',
                periodicTaskId: 101,
                title: 'Ежедневный обход К-1',
                equipmentUuid: 'eq-off-1',
                equipmentId: 1,
                equipmentName: 'Компрессор К-1',
                sparePartUsage: {
                  'mode': 'norm',
                  'planned_consumptions': [
                    {
                      'spare_part': {'uuid': 'sp-off-1', 'name': 'Фильтр Ф-1'},
                      'quantity': '2.00',
                    },
                  ],
                  'actual_consumptions': const <dynamic>[],
                },
              ),
            ];
          },
          (harness) async {
            await harness.signInDirectly(tester);
            await harness.pumpApp(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));
            await harness.waitForNetworkIdle(tester);

            // Переходим в офлайн и кладём работу во все 4 очереди.
            harness.goOffline();
            final dp = harness.dataProvider;
            final now = DateTime.now().toUtc().toIso8601String();
            final ownerUuid = GlobalState.authUser!.uuid;
            final ownerServer = harness.backend.baseUrl;

            await harness.awaitAsync(
              tester,
              dp.addScan(
                Scan(
                  taskUuid: 'task-off-1',
                  periodicTaskUuid: 'pt-off-1',
                  equipmentUuid: 'eq-off-1',
                  equipmentName: 'Компрессор К-1',
                  taskTitle: 'Ежедневный обход К-1',
                  resultStatus: 'closed',
                  comment: 'Офлайн-закрытие задачи',
                  createdAt: now,
                  closedAt: now,
                  eventId: 'evt-scan-off-1',
                  actualConsumptions: jsonEncode([
                    {'spare_part_uuid': 'sp-off-1', 'quantity': 2},
                  ]),
                  ownerUuid: ownerUuid,
                  ownerServer: ownerServer,
                ),
              ),
            );
            await harness.awaitAsync(
              tester,
              dp.addUsageScan(
                UsageUpdate(
                  equipmentUuid: 'eq-off-1',
                  usageParameterUuid: 'up-off-1',
                  usageParameterValue: 115.0,
                  createdAt: now,
                  ownerUuid: ownerUuid,
                  ownerServer: ownerServer,
                ),
              ),
            );
            await harness.awaitAsync(
              tester,
              dp.addPeriodicTask(
                PeriodicTaskRequest(
                  equipmentUuid: 'eq-off-1',
                  title: 'Проблема',
                  description: 'Течь масла в офлайне',
                  periodicityRule: 'once',
                  nextDueAt: now,
                  photos: const [],
                  params: const {'target_type': 'ad_hoc'},
                  eventId: 'evt-pt-off-1',
                  ownerUuid: ownerUuid,
                  ownerServer: ownerServer,
                ),
              ),
            );
            await harness.awaitAsync(
              tester,
              dp.addPendingRepair(
                PendingRepair(
                  localId: 'draft-off-1',
                  equipmentUuid: 'eq-off-1',
                  equipmentName: 'Компрессор К-1',
                  startedAt: DateTime.now().toUtc(),
                  createdAt: DateTime.now().toUtc(),
                  comment: 'Офлайн-ремонт К-1',
                  createComment: 'Офлайн-ремонт К-1',
                  ownerUuid: ownerUuid,
                  ownerServer: ownerServer,
                ),
              ),
            );

            // Задача скрыта локальной отметкой, все 4 записи лежат в Hive.
            expect(dp.getTasksForMachine('eq-off-1'), isEmpty);
            expect(dp.scanBox.length, 1);
            expect(dp.scanUsageBox.length, 1);
            expect(dp.periodicTaskBox.length, 1);
            expect(dp.pendingRepairs.length, 1);

            // Холодный перезапуск в офлайне -> все 4 очереди и скрытие задачи сохранились.
            await harness.reopenColdStart(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));

            final dpAfter = harness.dataProvider;
            expect(dpAfter.getTasksForMachine('eq-off-1'), isEmpty);
            expect(dpAfter.scanBox.length, 1);
            expect(dpAfter.scanUsageBox.length, 1);
            expect(dpAfter.periodicTaskBox.length, 1);
            expect(dpAfter.pendingRepairs.length, 1);

            // Возвращаем связь -> единый оркестратор syncDataAndScans() досылает все 4 очереди без дублей.
            harness.goOnline();
            await harness.awaitAsync(tester, dpAfter.syncDataAndScans());
            await harness.waitForNetworkIdle(tester);

            expect(
              harness.backend.requestsFor(
                '/v1/company/fault_inspections/task-off-1',
                method: 'PATCH',
              ).length,
              1,
            );
            expect(
              harness.backend.requestsFor(
                '/v1/company/equipment/eq-off-1/usage-parameters/up-off-1',
                method: 'PATCH',
              ).length,
              1,
            );
            expect(
              harness.backend.requestsFor(
                '/v1/company/periodic_task/',
                method: 'POST',
              ).length,
              1,
            );
            expect(
              harness.backend.requestsFor('/v1/repairs/', method: 'POST').length,
              1,
            );
            expect(dpAfter.scanBox.isEmpty, isTrue);
            expect(dpAfter.scanUsageBox.isEmpty, isTrue);
            expect(dpAfter.periodicTaskBox.isEmpty, isTrue);
            expect(dpAfter.pendingRepairs, isEmpty);
          },
        );
      },
    );

    testWidgets(
      '2a. ScanConflictScreen: 409 insufficient_stock -> PhotoViewerSheet (не Dialog), «Уменьшить до остатка» и «Отправить исправленное»',
      (tester) async {
        await E2EAppHarness.run(
          tester,
          configureBackend: (backend) {
            backend.equipment = [
              FakeSampoBackend.equipmentJson(
                id: 20,
                uuid: 'eq-stock-20',
                name: 'Насос НШ-20',
              ),
            ];
            backend.spareParts = [
              FakeSampoBackend.sparePartJson(
                uuid: 'sp-seal-20',
                name: 'Сальник вала С-20',
                quantity: 2,
              ),
            ];
            backend.tasks = [
              FakeSampoBackend.taskJson(
                uuid: 'task-stock-20',
                periodicTaskUuid: 'pt-stock-20',
                periodicTaskId: 201,
                title: 'Замена сальников НШ-20',
                equipmentUuid: 'eq-stock-20',
                equipmentId: 20,
                equipmentName: 'Насос НШ-20',
              ),
            ];
            // Первая попытка PATCH возвращает 409 insufficient_stock (нужно 5, есть 2).
            backend.enqueueResponse(
              '/v1/company/fault_inspections/task-stock-20',
              FakeHttpResponse.json(409, {
                'detail': 'Недостаточно ЗИП на складе',
                'detail_code': 'insufficient_stock',
                'shortages': [
                  {
                    'spare_part_uuid': 'sp-seal-20',
                    'spare_part_name': 'Сальник вала С-20',
                    'required': '5.00',
                    'available': '2.00',
                  },
                ],
              }),
              method: 'PATCH',
            );
          },
          (harness) async {
            await harness.signInDirectly(tester);
            await harness.pumpApp(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));
            await harness.waitForNetworkIdle(tester);

            final now = DateTime.now().toUtc().toIso8601String();
            await harness.awaitAsync(
              tester,
              harness.dataProvider.addScan(
                Scan(
                  taskUuid: 'task-stock-20',
                  periodicTaskUuid: 'pt-stock-20',
                  equipmentUuid: 'eq-stock-20',
                  equipmentName: 'Насос НШ-20',
                  taskTitle: 'Замена сальников НШ-20',
                  resultStatus: 'closed',
                  comment: 'Заменены сальники',
                  files: [
                    base64Encode(FakeSampoBackend.validPngBytes),
                    base64Encode(FakeSampoBackend.validPngBytesAlt),
                  ],
                  actualConsumptions: jsonEncode([
                    {'spare_part_uuid': 'sp-seal-20', 'quantity': 5},
                  ]),
                  consumptionNames: jsonEncode({
                    'sp-seal-20': 'Сальник вала С-20',
                  }),
                  createdAt: now,
                  closedAt: now,
                  eventId: 'evt-stock-20',
                  ownerUuid: GlobalState.authUser!.uuid,
                  ownerServer: harness.backend.baseUrl,
                ),
              ),
            );
            await harness.awaitAsync(tester, harness.dataProvider.syncScans());
            await harness.waitForNetworkIdle(tester);
            await harness.pumpFrames(tester, count: 4);

            // На главной видна плашка «Не удалось отправить данные» -> открываем экран ошибок.
            await harness.waitUntilFound(
              tester,
              find.text(RejectedQueueStrings.bannerTitle),
            );
            await tester.tap(find.text(RejectedQueueStrings.bannerTitle));
            await harness.waitUntilFound(
              tester,
              find.byType(RejectedQueueScreen),
            );
            await tester.tap(find.text('Насос НШ-20'));
            await harness.waitUntilFound(
              tester,
              find.byType(ScanConflictScreen),
            );

            // Проверяем просмотр фото: тап открывает нижнюю карточку PhotoViewerSheet (НЕ Dialog).
            final photoTiles = find.descendant(
              of: find.byType(ScanConflictScreen),
              matching: find.byType(Image),
            );
            await _scrollTo(tester, photoTiles, screen: ScanConflictScreen);
            await tester.tap(photoTiles.first);
            await harness.waitUntilFound(
              tester,
              find.byKey(const ValueKey('photo_viewer_sheet')),
              reason:
                  'Просмотр фото из карточки конфликта обязан открываться в PhotoViewerSheet',
            );
            expect(find.byType(Dialog), findsNothing);
            await harness.waitUntilFound(tester, find.text('1 / 2'));
            await tester.pump(const Duration(milliseconds: 400));
            await tester.tap(find.byKey(const ValueKey('photo_viewer_thumb_1')));
            await harness.waitUntilFound(tester, find.text('2 / 2'));
            await tester.tap(find.text(TaskCardStrings.close));
            await harness.waitUntilGone(
              tester,
              find.byKey(const ValueKey('photo_viewer_sheet')),
            );
            await tester.pump(const Duration(milliseconds: 400));

            // Проверяем симметричность выравнивания кнопок «Добавить позицию» и «Уменьшить до остатка».
            final addPosText = find.text(RepairCardStrings.addPosition);
            final reduceBtn = find.text(ScanConflictStrings.reduceToAvailable);
            await _scrollTo(tester, reduceBtn, screen: ScanConflictScreen);
            expect(addPosText, findsOneWidget);
            expect(reduceBtn, findsOneWidget);
            expect(
              tester.getTopLeft(addPosText).dx,
              closeTo(tester.getTopLeft(reduceBtn).dx, 0.5),
              reason:
                  'Подписи «Добавить позицию» и «Уменьшить до остатка» должны начинаться на одной вертикальной линии',
            );
            final addPosBtn = find.ancestor(
              of: addPosText,
              matching: find.byType(InkWell),
            ).first;
            final reduceActionBtn = find.ancestor(
              of: reduceBtn,
              matching: find.byType(InkWell),
            ).first;
            final addPosIcon = find.descendant(
              of: addPosBtn,
              matching: find.byIcon(Icons.add_rounded),
            );
            final reduceIcon = find.descendant(
              of: reduceActionBtn,
              matching: find.byType(SvgPicture),
            );
            expect(
              tester.getCenter(addPosIcon).dx,
              closeTo(tester.getCenter(reduceIcon).dx, 0.5),
              reason:
                  'Иконки кнопок «Добавить позицию» и «Уменьшить до остатка» должны быть выровнены по одной вертикальной оси',
            );

            // Нажимаем «Уменьшить до остатка» -> «Отправить исправленное».
            await tester.tap(reduceBtn);
            await harness.waitUntilFound(
              tester,
              find.text(ScanConflictStrings.retryEdited),
            );
            await tester.tap(find.text(ScanConflictStrings.retryEdited));
            await harness.waitUntilGone(
              tester,
              find.byType(ScanConflictScreen),
            );
            await harness.waitForNetworkIdle(tester);

            // Повторный PATCH ушёл с уменьшенным количеством (2) и запись очистилась.
            final patchReqs = harness.backend.requestsFor(
              '/v1/company/fault_inspections/task-stock-20',
              method: 'PATCH',
            );
            expect(patchReqs.length, 2);
            final sentConsumptions = jsonDecode(
              patchReqs.last.multipartFields['actual_consumptions']!,
            ) as List;
            expect(sentConsumptions.single['quantity'], 2);
            expect(harness.dataProvider.scanBox.isEmpty, isTrue);
          },
        );
      },
    );

    testWidgets(
      '2b. ScanConflictScreen: 409 inspection_result_conflict (M1) — отличия, точное совпадение с удалением и ручная сверка при usageUpdates',
      (tester) async {
        final photoSha = sha256.convert(FakeSampoBackend.validPngBytes).toString();
        await E2EAppHarness.run(
          tester,
          configureBackend: (backend) {
            backend.equipment = [
              FakeSampoBackend.equipmentJson(
                id: 21,
                uuid: 'eq-m1-21',
                name: 'Станок М1-21',
              ),
            ];
            // Серверные снимки для 3 задач.
            backend.tasks = [
              {
                ...FakeSampoBackend.taskJson(
                  uuid: 'task-m1-diff',
                  periodicTaskUuid: 'pt-m1-1',
                  periodicTaskId: 211,
                  title: 'Осмотр M1 отличие',
                  equipmentUuid: 'eq-m1-21',
                  equipmentId: 21,
                  equipmentName: 'Станок М1-21',
                  resultStatus: 'closed',
                ),
                'comment': 'Другой комментарий на сервере',
                'actual_consumptions': const <dynamic>[],
                'photos': const <dynamic>[],
              },
              {
                ...FakeSampoBackend.taskJson(
                  uuid: 'task-m1-match',
                  periodicTaskUuid: 'pt-m1-2',
                  periodicTaskId: 212,
                  title: 'Осмотр M1 совпадение',
                  equipmentUuid: 'eq-m1-21',
                  equipmentId: 21,
                  equipmentName: 'Станок М1-21',
                  resultStatus: 'closed',
                ),
                'comment': 'Идентичный результат',
                'actual_consumptions': const <dynamic>[],
                'photos': [
                  {
                    'uuid': 'ph-m1-1',
                    'url': '${backend.baseUrl}/test-assets/photo1.png',
                    'content_sha256': photoSha,
                  },
                ],
              },
              {
                ...FakeSampoBackend.taskJson(
                  uuid: 'task-m1-usage',
                  periodicTaskUuid: 'pt-m1-3',
                  periodicTaskId: 213,
                  title: 'Осмотр M1 с наработкой',
                  equipmentUuid: 'eq-m1-21',
                  equipmentId: 21,
                  equipmentName: 'Станок М1-21',
                  resultStatus: 'closed',
                ),
                'comment': 'Идентичный текст с наработкой',
                'actual_consumptions': const <dynamic>[],
                'photos': const <dynamic>[],
              },
            ];
            for (final uuid in ['task-m1-diff', 'task-m1-match', 'task-m1-usage']) {
              backend.enqueueResponse(
                '/v1/company/fault_inspections/$uuid',
                FakeHttpResponse.json(409, {
                  'code': 'inspection_result_conflict',
                  'detail': 'Inspection already closed with result conflict',
                }),
                method: 'PATCH',
              );
            }
          },
          (harness) async {
            await harness.signInDirectly(tester);
            await harness.pumpApp(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));
            await harness.waitForNetworkIdle(tester);

            final dp = harness.dataProvider;
            final now = DateTime.now().toUtc().toIso8601String();
            final ownerUuid = GlobalState.authUser!.uuid;
            final ownerServer = harness.backend.baseUrl;

            final scanDiff = Scan(
              taskUuid: 'task-m1-diff',
              periodicTaskUuid: 'pt-m1-1',
              equipmentUuid: 'eq-m1-21',
              equipmentName: 'Станок М1-21',
              taskTitle: 'Осмотр M1 отличие',
              resultStatus: 'closed',
              comment: 'Локальный комментарий',
              createdAt: now,
              closedAt: now,
              eventId: 'evt-m1-diff',
              ownerUuid: ownerUuid,
              ownerServer: ownerServer,
            );
            final scanMatch = Scan(
              taskUuid: 'task-m1-match',
              periodicTaskUuid: 'pt-m1-2',
              equipmentUuid: 'eq-m1-21',
              equipmentName: 'Станок М1-21',
              taskTitle: 'Осмотр M1 совпадение',
              resultStatus: 'closed',
              comment: 'Идентичный результат',
              files: [base64Encode(FakeSampoBackend.validPngBytes)],
              createdAt: now,
              closedAt: now,
              eventId: 'evt-m1-match',
              ownerUuid: ownerUuid,
              ownerServer: ownerServer,
            );
            final scanUsage = Scan(
              taskUuid: 'task-m1-usage',
              periodicTaskUuid: 'pt-m1-3',
              equipmentUuid: 'eq-m1-21',
              equipmentName: 'Станок М1-21',
              taskTitle: 'Осмотр M1 с наработкой',
              resultStatus: 'closed',
              comment: 'Идентичный текст с наработкой',
              usageUpdates: jsonEncode([
                {'usage_parameter_uuid': 'up-1', 'current_value': '150.00'},
              ]),
              createdAt: now,
              closedAt: now,
              eventId: 'evt-m1-usage',
              ownerUuid: ownerUuid,
              ownerServer: ownerServer,
            );

            for (final s in [scanDiff, scanMatch, scanUsage]) {
              await harness.awaitAsync(tester, dp.addScan(s));
            }
            await harness.awaitAsync(tester, dp.syncScans());
            await harness.waitForNetworkIdle(tester);

            // 1. Кейс отличий -> бейдж «Есть отличия от сервера», локальная копия сохраняется.
            Navigator.of(tester.element(find.byType(QRActions))).push(
              MaterialPageRoute<void>(
                builder: (_) => ScanConflictScreen(
                  scan: dp.scanBox.get(scanDiff.key())!,
                ),
              ),
            );
            await harness.waitUntilFound(
              tester,
              find.text(ScanConflictStrings.compareDiffBadge),
            );
            expect(find.text(ScanConflictStrings.compareMatchBadge), findsNothing);
            expect(dp.scanBox.get(scanDiff.key()), isNotNull);
            Navigator.of(tester.element(find.byType(ScanConflictScreen))).pop();
            await harness.waitUntilGone(tester, find.byType(ScanConflictScreen));

            // 2. Кейс точного совпадения -> бейдж «Совпадает с сервером» -> удаление локальной копии.
            Navigator.of(tester.element(find.byType(QRActions))).push(
              MaterialPageRoute<void>(
                builder: (_) => ScanConflictScreen(
                  scan: dp.scanBox.get(scanMatch.key())!,
                ),
              ),
            );
            await harness.waitUntilFound(
              tester,
              find.text(ScanConflictStrings.compareMatchBadge),
            );
            await tester.tap(find.text(ScanConflictStrings.deleteLocalCopy));
            await harness.waitUntilFound(
              tester,
              find.text(ScanConflictStrings.deleteLocalCopyTitle),
            );
            await tester.tap(
              find.descendant(
                of: find.byType(Dialog),
                matching: find.text(RepairStrings.delete),
              ),
            );
            await harness.waitUntilGone(tester, find.byType(ScanConflictScreen));
            expect(dp.scanBox.get(scanMatch.key()), isNull);

            // 3. Кейс с usageUpdates -> точное совпадение НЕ выставляется (ручная сверка).
            Navigator.of(tester.element(find.byType(QRActions))).push(
              MaterialPageRoute<void>(
                builder: (_) => ScanConflictScreen(
                  scan: dp.scanBox.get(scanUsage.key())!,
                ),
              ),
            );
            await harness.waitUntilFound(
              tester,
              find.text(ScanConflictStrings.compareManualBadge),
              reason:
                  'При наличии usageUpdates автоматическое совпадение не должно выставляться',
            );
            expect(find.text(ScanConflictStrings.compareMatchBadge), findsNothing);
            expect(
              find.textContaining(ScanConflictStrings.compareUsageManualNote),
              findsOneWidget,
            );
          },
        );
      },
    );

    testWidgets(
      '2c. ScanConflictScreen: 412 stale_revision (M1) — «Обновить данные» в офлайне даёт ошибку, в онлайне обновляет задачи',
      (tester) async {
        await E2EAppHarness.run(
          tester,
          configureBackend: (backend) {
            backend.equipment = [
              FakeSampoBackend.equipmentJson(
                id: 22,
                uuid: 'eq-stale-22',
                name: 'Печь ПТ-22',
              ),
            ];
            backend.enqueueResponse(
              '/v1/company/fault_inspections/task-stale-22',
              FakeHttpResponse.json(412, {
                'code': 'stale_revision',
                'detail': 'Task revision is stale',
              }),
              method: 'PATCH',
            );
          },
          (harness) async {
            await harness.signInDirectly(tester);
            await harness.pumpApp(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));
            await harness.waitForNetworkIdle(tester);

            final now = DateTime.now().toUtc().toIso8601String();
            final scan = Scan(
              taskUuid: 'task-stale-22',
              periodicTaskUuid: 'pt-stale-22',
              equipmentUuid: 'eq-stale-22',
              equipmentName: 'Печь ПТ-22',
              taskTitle: 'Проверка термопары',
              resultStatus: 'closed',
              comment: 'Проверено',
              reviewRevision: 1,
              createdAt: now,
              closedAt: now,
              eventId: 'evt-stale-22',
              ownerUuid: GlobalState.authUser!.uuid,
              ownerServer: harness.backend.baseUrl,
            );
            await harness.awaitAsync(tester, harness.dataProvider.addScan(scan));
            await harness.awaitAsync(tester, harness.dataProvider.syncScans());
            await harness.waitForNetworkIdle(tester);

            Navigator.of(tester.element(find.byType(QRActions))).push(
              MaterialPageRoute<void>(
                builder: (_) => ScanConflictScreen(
                  scan: harness.dataProvider.scanBox.get(scan.key())!,
                ),
              ),
            );
            await harness.waitUntilFound(
              tester,
              find.text(ScanConflictStrings.refreshTasks),
            );

            // В офлайне «Обновить данные» не ходит в сеть и показывает ошибку.
            final beforeCount = harness.backend
                .requestsFor('/v1/company/fault_inspections/', method: 'GET')
                .length;
            harness.goOffline();
            await tester.tap(find.text(ScanConflictStrings.refreshTasks));
            await harness.pumpFrames(tester, count: 4);
            expect(
              harness.backend
                  .requestsFor('/v1/company/fault_inspections/', method: 'GET')
                  .length,
              beforeCount,
            );
            expect(find.text(ScanConflictStrings.tasksRefreshed), findsNothing);

            // В онлайне «Обновить данные» обновляет список задач и показывает подтверждение.
            harness.goOnline();
            await tester.tap(find.text(ScanConflictStrings.refreshTasks));
            await harness.waitUntilFound(
              tester,
              find.text(ScanConflictStrings.tasksRefreshed),
            );
            expect(
              harness.backend
                  .requestsFor('/v1/company/fault_inspections/', method: 'GET')
                  .length,
              greaterThan(beforeCount),
            );
          },
        );
      },
    );

    testWidgets(
      '2d. ScanConflictScreen: 409 inactive_component -> «Отправить на цель задачи» и «Отправить на всё оборудование»',
      (tester) async {
        await E2EAppHarness.run(
          tester,
          configureBackend: (backend) {
            backend.equipment = [
              FakeSampoBackend.equipmentJson(
                id: 23,
                uuid: 'eq-comp-23',
                name: 'Смеситель СМ-23',
              ),
            ];
            backend.enqueueResponse(
              '/v1/company/fault_inspections/task-comp-23',
              FakeHttpResponse.json(409, {
                'code': 'inactive_component',
                'detail': 'Component is inactive',
              }),
              method: 'PATCH',
            );
            backend.enqueueResponse(
              '/v1/company/fault_inspections/',
              FakeHttpResponse.json(409, {
                'code': 'inactive_component',
                'detail': 'Component is inactive',
              }),
              method: 'POST',
            );
          },
          (harness) async {
            await harness.signInDirectly(tester);
            await harness.pumpApp(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));
            await harness.waitForNetworkIdle(tester);

            final dp = harness.dataProvider;
            final now = DateTime.now().toUtc().toIso8601String();
            final ownerUuid = GlobalState.authUser!.uuid;
            final ownerServer = harness.backend.baseUrl;

            final taskScan = Scan(
              taskUuid: 'task-comp-23',
              periodicTaskUuid: 'pt-comp-23',
              equipmentUuid: 'eq-comp-23',
              equipmentName: 'Смеситель СМ-23',
              taskTitle: 'Осмотр лопастей',
              resultStatus: 'closed',
              comment: 'Узел отключён',
              componentUuid: 'comp-disabled-1',
              componentPath: 'Привод › Старый узел',
              createdAt: now,
              closedAt: now,
              eventId: 'evt-comp-task-23',
              ownerUuid: ownerUuid,
              ownerServer: ownerServer,
            );
            final directScan = Scan(
              equipmentUuid: 'eq-comp-23',
              equipmentName: 'Смеситель СМ-23',
              resultStatus: 'closed',
              comment: 'Прямой осмотр',
              componentUuid: 'comp-disabled-2',
              componentPath: 'Корпус › Крышка',
              createdAt: now,
              closedAt: now,
              eventId: 'evt-comp-direct-23',
              ownerUuid: ownerUuid,
              ownerServer: ownerServer,
            );
            await harness.awaitAsync(tester, dp.addScan(taskScan));
            await harness.awaitAsync(tester, dp.addScan(directScan));
            await harness.awaitAsync(tester, dp.syncScans());
            await harness.waitForNetworkIdle(tester);

            // 1. Задача с отключённым компонентом -> «Отправить на цель задачи».
            Navigator.of(tester.element(find.byType(QRActions))).push(
              MaterialPageRoute<void>(
                builder: (_) => ScanConflictScreen(
                  scan: dp.scanBox.get(taskScan.key())!,
                ),
              ),
            );
            await harness.waitUntilFound(
              tester,
              find.text(InspectionComponentStrings.sendToTaskTarget),
            );
            await tester.tap(
              find.text(InspectionComponentStrings.sendToTaskTarget),
            );
            await harness.waitUntilGone(tester, find.byType(ScanConflictScreen));
            await harness.waitForNetworkIdle(tester);

            final taskPatches = harness.backend.requestsFor(
              '/v1/company/fault_inspections/task-comp-23',
              method: 'PATCH',
            );
            expect(taskPatches.length, 2);
            expect(taskPatches.last.multipartFields['component_uuid'], isNull);

            // 2. Прямой осмотр с отключённым компонентом -> «Отправить на всё оборудование».
            Navigator.of(tester.element(find.byType(QRActions))).push(
              MaterialPageRoute<void>(
                builder: (_) => ScanConflictScreen(
                  scan: dp.scanBox.get(directScan.key())!,
                ),
              ),
            );
            await harness.waitUntilFound(
              tester,
              find.text(InspectionComponentStrings.sendWithoutComponent),
            );
            await tester.tap(
              find.text(InspectionComponentStrings.sendWithoutComponent),
            );
            await harness.waitUntilGone(tester, find.byType(ScanConflictScreen));
            await harness.waitForNetworkIdle(tester);

            final directPosts = harness.backend.requestsFor(
              '/v1/company/fault_inspections/',
              method: 'POST',
            );
            expect(directPosts.length, 2);
            expect(directPosts.last.multipartFields['component_uuid'], isNull);
            expect(dp.scanBox.isEmpty, isTrue);
          },
        );
      },
    );

    testWidgets(
      '2e. ScanConflictScreen: 404 Fault not found -> «Отправить без неисправности» и отклонённая наработка -> «Отправить без наработки»',
      (tester) async {
        await E2EAppHarness.run(
          tester,
          configureBackend: (backend) {
            backend.equipment = [
              FakeSampoBackend.equipmentJson(
                id: 24,
                uuid: 'eq-fu-24',
                name: 'Мельница МШ-24',
              ),
            ];
            backend.enqueueResponse(
              '/v1/company/fault_inspections/',
              FakeHttpResponse.json(404, {'detail': 'Fault not found'}),
              method: 'POST',
            );
            backend.enqueueResponse(
              '/v1/company/fault_inspections/task-usage-24',
              FakeHttpResponse.json(400, {
                'detail': 'usage_updates must be a JSON array',
              }),
              method: 'PATCH',
            );
          },
          (harness) async {
            await harness.signInDirectly(tester);
            await harness.pumpApp(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));
            await harness.waitForNetworkIdle(tester);

            final dp = harness.dataProvider;
            final now = DateTime.now().toUtc().toIso8601String();
            final ownerUuid = GlobalState.authUser!.uuid;
            final ownerServer = harness.backend.baseUrl;

            final faultScan = Scan(
              equipmentUuid: 'eq-fu-24',
              equipmentName: 'Мельница МШ-24',
              resultStatus: 'closed',
              faultUuid: 'fault-deleted-1',
              comment: 'Вибрация корпуса',
              createdAt: now,
              closedAt: now,
              eventId: 'evt-fault-24',
              ownerUuid: ownerUuid,
              ownerServer: ownerServer,
            );
            final usageScan = Scan(
              taskUuid: 'task-usage-24',
              periodicTaskUuid: 'pt-usage-24',
              equipmentUuid: 'eq-fu-24',
              equipmentName: 'Мельница МШ-24',
              taskTitle: 'Плановый осмотр МШ-24',
              resultStatus: 'closed',
              comment: 'Осмотр выполнен',
              usageUpdates: jsonEncode([
                {'usage_parameter_uuid': 'up-bad', 'current_value': '50.00'},
              ]),
              createdAt: now,
              closedAt: now,
              eventId: 'evt-usage-24',
              ownerUuid: ownerUuid,
              ownerServer: ownerServer,
            );
            await harness.awaitAsync(tester, dp.addScan(faultScan));
            await harness.awaitAsync(tester, dp.addScan(usageScan));
            await harness.awaitAsync(tester, dp.syncScans());
            await harness.waitForNetworkIdle(tester);

            // 1. Удалённая типовая неисправность -> «Отправить без неисправности».
            Navigator.of(tester.element(find.byType(QRActions))).push(
              MaterialPageRoute<void>(
                builder: (_) => ScanConflictScreen(
                  scan: dp.scanBox.get(faultScan.key())!,
                ),
              ),
            );
            await harness.waitUntilFound(
              tester,
              find.text(ScanConflictStrings.sendWithoutFault),
            );
            await tester.tap(find.text(ScanConflictStrings.sendWithoutFault));
            await harness.waitUntilGone(tester, find.byType(ScanConflictScreen));
            await harness.waitForNetworkIdle(tester);

            final postReqs = harness.backend.requestsFor(
              '/v1/company/fault_inspections/',
              method: 'POST',
            );
            expect(postReqs.length, 2);
            expect(postReqs.last.multipartFields['fault_uuid'], isNull);

            // 2. Отклонённая встроенная наработка -> «Отправить без наработки».
            Navigator.of(tester.element(find.byType(QRActions))).push(
              MaterialPageRoute<void>(
                builder: (_) => ScanConflictScreen(
                  scan: dp.scanBox.get(usageScan.key())!,
                ),
              ),
            );
            await harness.waitUntilFound(
              tester,
              find.text(ScanConflictStrings.sendWithoutUsage),
            );
            await tester.tap(find.text(ScanConflictStrings.sendWithoutUsage));
            await harness.waitUntilGone(tester, find.byType(ScanConflictScreen));
            await harness.waitForNetworkIdle(tester);

            final patchReqs = harness.backend.requestsFor(
              '/v1/company/fault_inspections/task-usage-24',
              method: 'PATCH',
            );
            expect(patchReqs.length, 2);
            expect(patchReqs.last.multipartFields['usage_updates'], isNull);
            expect(dp.scanBox.isEmpty, isTrue);
          },
        );
      },
    );

    testWidgets(
      '3a. RepairConflictScreen (черновики): занято моим ремонтом -> перенос, недоступный компонент -> без компонента, удалённая норма -> без нормы',
      (tester) async {
        await E2EAppHarness.run(
          tester,
          configureBackend: (backend) {
            backend.equipment = [
              FakeSampoBackend.equipmentJson(
                id: 30,
                uuid: 'eq-rc-busy',
                name: 'Кран занятый КЗ-30',
              ),
              FakeSampoBackend.equipmentJson(
                id: 31,
                uuid: 'eq-rc-comp',
                name: 'Станок компонентный СК-31',
              ),
              FakeSampoBackend.equipmentJson(
                id: 32,
                uuid: 'eq-rc-norm',
                name: 'Насос нормовый НН-32',
              ),
            ];
            backend.repairs = [
              FakeSampoBackend.repairJson(
                id: 300,
                uuid: 'rep-existing-300',
                equipmentUuid: 'eq-rc-busy',
                equipmentName: 'Кран занятый КЗ-30',
                status: 'open',
                comment: 'Начальный ремонт',
                responsibleUserUuid: 'walker-1',
                responsibleUserFullname: 'Иванов Иван',
              ),
            ];
            // 3 отказа на POST /v1/repairs/ по порядку черновиков.
            backend.enqueueResponse(
              '/v1/repairs/',
              FakeHttpResponse.json(409, {
                'detail': 'Equipment is already in repair',
              }),
              method: 'POST',
            );
            backend.enqueueResponse(
              '/v1/repairs/',
              FakeHttpResponse.json(409, {
                'code': 'inactive_component',
                'detail': 'Component is inactive',
              }),
              method: 'POST',
            );
            backend.enqueueResponse(
              '/v1/repairs/',
              FakeHttpResponse.json(400, {
                'detail': 'Consumption norm not found',
              }),
              method: 'POST',
            );
          },
          (harness) async {
            await harness.signInDirectly(tester);
            await harness.pumpApp(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));
            await harness.waitForNetworkIdle(tester);

            final dp = harness.dataProvider;
            final ownerUuid = GlobalState.authUser!.uuid;
            final ownerServer = harness.backend.baseUrl;
            final t0 = DateTime.now().toUtc();

            final draftBusy = PendingRepair(
              localId: 'draft-busy-1',
              equipmentUuid: 'eq-rc-busy',
              equipmentName: 'Кран занятый КЗ-30',
              startedAt: t0,
              createdAt: t0,
              comment: 'Перенесённый комментарий',
              createComment: 'Перенесённый комментарий',
              ownerUuid: ownerUuid,
              ownerServer: ownerServer,
            );
            final draftComp = PendingRepair(
              localId: 'draft-comp-2',
              equipmentUuid: 'eq-rc-comp',
              equipmentName: 'Станок компонентный СК-31',
              componentUuid: 'comp-gone',
              componentPath: 'Блок › Старый узел',
              startedAt: t0.add(const Duration(seconds: 1)),
              createdAt: t0.add(const Duration(seconds: 1)),
              comment: 'Ремонт без компонента',
              createComment: 'Ремонт без компонента',
              ownerUuid: ownerUuid,
              ownerServer: ownerServer,
            );
            final draftNorm = PendingRepair(
              localId: 'draft-norm-3',
              equipmentUuid: 'eq-rc-norm',
              equipmentName: 'Насос нормовый НН-32',
              consumptionNormUuid: 'norm-deleted',
              consumptionNormName: 'Удалённая норма',
              createNormUuid: 'norm-deleted',
              startedAt: t0.add(const Duration(seconds: 2)),
              createdAt: t0.add(const Duration(seconds: 2)),
              comment: 'Ремонт без нормы',
              createComment: 'Ремонт без нормы',
              ownerUuid: ownerUuid,
              ownerServer: ownerServer,
            );
            for (final d in [draftBusy, draftComp, draftNorm]) {
              await harness.awaitAsync(tester, dp.addPendingRepair(d));
            }
            await harness.awaitAsync(tester, dp.syncPendingRepairsFresh());
            await harness.waitForNetworkIdle(tester);

            // 1. Оборудование занято моим ремонтом №300 -> «Перенести в ремонт №300».
            Navigator.of(tester.element(find.byType(QRActions))).push(
              MaterialPageRoute<void>(
                builder: (_) => RepairConflictScreen.draft(
                  dp.pendingRepairBox.get('draft-busy-1')!,
                ),
              ),
            );
            await harness.waitUntilFound(
              tester,
              find.text(ConflictStrings.transferTo(300)),
            );
            await tester.tap(find.text(ConflictStrings.transferTo(300)));
            await harness.waitUntilGone(
              tester,
              find.byType(RepairConflictScreen),
            );
            await harness.waitForNetworkIdle(tester);
            expect(dp.pendingRepairBox.get('draft-busy-1'), isNull);
            expect(
              harness.backend.repairs
                  .firstWhere((r) => r['uuid'] == 'rep-existing-300')['comment'],
              contains('Перенесённый комментарий'),
            );

            // 2. Недоступный компонент -> «Создать на всё оборудование».
            Navigator.of(tester.element(find.byType(QRActions))).push(
              MaterialPageRoute<void>(
                builder: (_) => RepairConflictScreen.draft(
                  dp.pendingRepairBox.get('draft-comp-2')!,
                ),
              ),
            );
            await harness.waitUntilFound(
              tester,
              find.text(InspectionComponentStrings.createWithoutComponent),
            );
            await tester.tap(
              find.text(InspectionComponentStrings.createWithoutComponent),
            );
            await harness.waitUntilGone(
              tester,
              find.byType(RepairConflictScreen),
            );
            await harness.waitForNetworkIdle(tester);
            expect(dp.pendingRepairBox.get('draft-comp-2'), isNull);
            final compCreated = harness.backend.repairs.where(
              (r) => (r['equipment'] as Map)['uuid'] == 'eq-rc-comp',
            );
            expect(compCreated.length, 1);
            expect(compCreated.single['target'], isNull);

            // 3. Удалённая норма -> «Создать без нормы расхода».
            Navigator.of(tester.element(find.byType(QRActions))).push(
              MaterialPageRoute<void>(
                builder: (_) => RepairConflictScreen.draft(
                  dp.pendingRepairBox.get('draft-norm-3')!,
                ),
              ),
            );
            await harness.waitUntilFound(
              tester,
              find.text(ConflictStrings.recreateWithoutNorm),
            );
            await tester.tap(find.text(ConflictStrings.recreateWithoutNorm));
            await harness.waitUntilGone(
              tester,
              find.byType(RepairConflictScreen),
            );
            await harness.waitForNetworkIdle(tester);
            expect(dp.pendingRepairBox.get('draft-norm-3'), isNull);
            final normCreated = harness.backend.repairs.where(
              (r) => (r['equipment'] as Map)['uuid'] == 'eq-rc-norm',
            );
            expect(normCreated.length, 1);
            expect(normCreated.single['consumption_norm'], isNull);
          },
        );
      },
    );

    testWidgets(
      '3b. RepairConflictScreen (правки): 412 stale_revision -> сравнение с сервером, «Отправить мою правку» (с новым ETag) и «Отменить мою правку»',
      (tester) async {
        await E2EAppHarness.run(
          tester,
          configureBackend: (backend) {
            backend.repairs = [
              FakeSampoBackend.repairJson(
                id: 310,
                uuid: 'rep-etag-310',
                equipmentUuid: 'eq-etag-310',
                equipmentName: 'Пресс ETag-310',
                status: 'open',
                comment: 'Серверный комментарий v2',
                responsibleUserUuid: 'walker-1',
              ),
              FakeSampoBackend.repairJson(
                id: 311,
                uuid: 'rep-etag-311',
                equipmentUuid: 'eq-etag-311',
                equipmentName: 'Пресс ETag-311',
                status: 'open',
                comment: 'Серверный комментарий 311 v2',
                responsibleUserUuid: 'walker-1',
              ),
            ];
            // Двигаем версии на сервере до v2, а правки несут устаревший v1 -> 412.
            backend.bumpRepairVersion('rep-etag-310');
            backend.bumpRepairVersion('rep-etag-311');
          },
          (harness) async {
            await harness.signInDirectly(tester);
            await harness.pumpApp(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));
            await harness.waitForNetworkIdle(tester);

            final dp = harness.dataProvider;
            final ownerUuid = GlobalState.authUser!.uuid;
            final ownerServer = harness.backend.baseUrl;
            final now = DateTime.now().toUtc();

            await harness.awaitAsync(
              tester,
              dp.savePendingRepairUpdate(
                PendingRepairUpdate(
                  repairUuid: 'rep-etag-310',
                  repairId: 310,
                  equipmentName: 'Пресс ETag-310',
                  comment: 'Моя правка поверх v2',
                  consumptions: const [],
                  submitForReview: false,
                  baseStatus: 'open',
                  createdAt: now,
                  baseEtag: '"rep-rep-etag-310-v1"',
                  ownerUuid: ownerUuid,
                  ownerServer: ownerServer,
                ),
              ),
            );
            await harness.awaitAsync(
              tester,
              dp.savePendingRepairUpdate(
                PendingRepairUpdate(
                  repairUuid: 'rep-etag-311',
                  repairId: 311,
                  equipmentName: 'Пресс ETag-311',
                  comment: 'Отменяемая правка',
                  consumptions: const [],
                  submitForReview: false,
                  baseStatus: 'open',
                  createdAt: now,
                  baseEtag: '"rep-rep-etag-311-v1"',
                  ownerUuid: ownerUuid,
                  ownerServer: ownerServer,
                ),
              ),
            );
            await harness.awaitAsync(
              tester,
              dp.syncPendingRepairUpdatesFresh(),
            );
            await harness.waitForNetworkIdle(tester);

            // 1. Открываем конфликт 412 для №310 -> видны оба блока -> «Отправить мою правку».
            Navigator.of(tester.element(find.byType(QRActions))).push(
              MaterialPageRoute<void>(
                builder: (_) => RepairConflictScreen.update(
                  dp.pendingUpdateFor('rep-etag-310')!,
                ),
              ),
            );
            await harness.waitUntilFound(
              tester,
              find.text(RejectedQueueStrings.repairServerNowLabel.toUpperCase()),
            );
            expect(find.text('Серверный комментарий v2'), findsOneWidget);
            expect(find.text('Моя правка поверх v2'), findsOneWidget);

            await tester.tap(find.text(RepairCardStrings.sendMine));
            await harness.waitUntilGone(
              tester,
              find.byType(RepairConflictScreen),
            );
            await harness.waitForNetworkIdle(tester);

            final patch310 = harness.backend.requestsFor(
              '/v1/repairs/rep-etag-310',
              method: 'PATCH',
            );
            expect(patch310.length, 2);
            expect(patch310.first.header('if-match'), '"rep-rep-etag-310-v1"');
            expect(patch310.last.header('if-match'), '"rep-rep-etag-310-v2"');
            expect(
              harness.backend.repairs
                  .firstWhere((r) => r['uuid'] == 'rep-etag-310')['comment'],
              'Моя правка поверх v2',
            );
            expect(dp.pendingUpdateFor('rep-etag-310'), isNull);

            // 2. Открываем конфликт 412 для №311 -> «Отменить мою правку».
            Navigator.of(tester.element(find.byType(QRActions))).push(
              MaterialPageRoute<void>(
                builder: (_) => RepairConflictScreen.update(
                  dp.pendingUpdateFor('rep-etag-311')!,
                ),
              ),
            );
            await harness.waitUntilFound(
              tester,
              find.text(RepairCardStrings.discardMine),
            );
            await tester.tap(find.text(RepairCardStrings.discardMine));
            await harness.waitUntilFound(tester, find.byType(Dialog));
            await tester.tap(
              find.descendant(
                of: find.byType(Dialog),
                matching: find.text(RepairStrings.delete),
              ),
            );
            await harness.waitUntilGone(
              tester,
              find.byType(RepairConflictScreen),
            );
            await harness.waitForNetworkIdle(tester);
            expect(dp.pendingUpdateFor('rep-etag-311'), isNull);
            expect(
              harness.backend.repairs
                  .firstWhere((r) => r['uuid'] == 'rep-etag-311')['comment'],
              'Серверный комментарий 311 v2',
            );
          },
        );
      },
    );

    testWidgets(
      '3c. RepairConflictScreen: окончательные отказы (repairClosed, repairReassigned) без кнопки повтора и чистое удаление без тупика',
      (tester) async {
        await E2EAppHarness.run(
          tester,
          configureBackend: (backend) {
            backend.repairs = [
              FakeSampoBackend.repairJson(
                id: 320,
                uuid: 'rep-closed-320',
                equipmentUuid: 'eq-320',
                equipmentName: 'Токарный закрытый Т-320',
                status: 'open',
                responsibleUserUuid: 'walker-1',
              ),
              FakeSampoBackend.repairJson(
                id: 321,
                uuid: 'rep-reass-321',
                equipmentUuid: 'eq-321',
                equipmentName: 'Фрезер переназначенный Ф-321',
                status: 'open',
                responsibleUserUuid: 'walker-1',
              ),
            ];
            backend.enqueueResponse(
              '/v1/repairs/rep-closed-320',
              FakeHttpResponse.json(409, {
                'code': 'repair_not_open',
                'status': 'closed',
                'detail': 'Repair is closed',
              }),
              method: 'PATCH',
            );
            backend.enqueueResponse(
              '/v1/repairs/rep-reass-321',
              FakeHttpResponse.json(403, {
                'detail': 'You do not have permission to edit this repair',
              }),
              method: 'PATCH',
            );
          },
          (harness) async {
            await harness.signInDirectly(tester);
            await harness.pumpApp(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));
            await harness.waitForNetworkIdle(tester);

            final dp = harness.dataProvider;
            final ownerUuid = GlobalState.authUser!.uuid;
            final ownerServer = harness.backend.baseUrl;
            final now = DateTime.now().toUtc();

            await harness.awaitAsync(
              tester,
              dp.savePendingRepairUpdate(
                PendingRepairUpdate(
                  repairUuid: 'rep-closed-320',
                  repairId: 320,
                  equipmentName: 'Токарный закрытый Т-320',
                  comment: 'Опоздавшая правка',
                  consumptions: const [],
                  submitForReview: false,
                  baseStatus: 'open',
                  createdAt: now,
                  ownerUuid: ownerUuid,
                  ownerServer: ownerServer,
                ),
              ),
            );
            await harness.awaitAsync(
              tester,
              dp.savePendingRepairUpdate(
                PendingRepairUpdate(
                  repairUuid: 'rep-reass-321',
                  repairId: 321,
                  equipmentName: 'Фрезер переназначенный Ф-321',
                  comment: 'Правка после передачи другому',
                  consumptions: const [],
                  submitForReview: false,
                  baseStatus: 'open',
                  createdAt: now,
                  ownerUuid: ownerUuid,
                  ownerServer: ownerServer,
                ),
              ),
            );
            // На сервере ремонт №321 уже переназначен другому исполнителю:
            // после 403 на PATCH клиент перечитывает GET /v1/repairs/rep-reass-321,
            // видит другого ответственного и классифицирует конфликт как repairReassigned.
            harness.backend.repairs
                .firstWhere((r) => r['uuid'] == 'rep-reass-321')['responsible_user'] = {
              'uuid': 'walker-other-2',
              'fullname': 'Сидоров Сидор',
            };
            await harness.awaitAsync(
              tester,
              dp.syncPendingRepairUpdatesFresh(),
            );
            await harness.waitForNetworkIdle(tester);

            for (final uuid in ['rep-closed-320', 'rep-reass-321']) {
              Navigator.of(tester.element(find.byType(QRActions))).push(
                MaterialPageRoute<void>(
                  builder: (_) => RepairConflictScreen.update(
                    dp.pendingUpdateFor(uuid)!,
                  ),
                ),
              );
              await harness.waitUntilFound(
                tester,
                find.byType(RepairConflictScreen),
              );
              // Окончательный отказ: нет ни «Повторить отправку», ни «Отправить мою правку».
              expect(find.text(ScanConflictStrings.retry), findsNothing);
              expect(find.text(RepairCardStrings.sendMine), findsNothing);
              expect(find.text(RepairCardStrings.discardMine), findsOneWidget);

              await tester.tap(find.text(RepairCardStrings.discardMine));
              await harness.waitUntilFound(tester, find.byType(Dialog));
              await tester.tap(
                find.descendant(
                  of: find.byType(Dialog),
                  matching: find.text(RepairStrings.delete),
                ),
              );
              await harness.waitUntilGone(
                tester,
                find.byType(RepairConflictScreen),
              );
              expect(dp.pendingUpdateFor(uuid), isNull);
            }
          },
        );
      },
    );

    testWidgets(
      '4. UsageConflictScreen (окончательный отказ vs «нет прав») и ProblemReportConflictScreen (компонент и дозагрузка фото при serverUuid != null)',
      (tester) async {
        await E2EAppHarness.run(
          tester,
          configureBackend: (backend) {
            backend.equipment = [
              FakeSampoBackend.equipmentJson(
                id: 40,
                uuid: 'eq-up-40',
                name: 'Генератор Г-40',
                usageParameters: [
                  FakeSampoBackend.usageParameterJson(
                    id: 401,
                    uuid: 'up-final-40',
                    currentValue: 500,
                  ),
                  FakeSampoBackend.usageParameterJson(
                    id: 402,
                    uuid: 'up-retry-40',
                    currentValue: 100,
                  ),
                ],
              ),
            ];
            backend.enqueueResponse(
              '/v1/company/equipment/eq-up-40/usage-parameters/up-final-40',
              FakeHttpResponse.json(400, {
                'detail': 'Cannot decrease current_value',
              }),
              method: 'PATCH',
            );
            backend.enqueueResponse(
              '/v1/company/equipment/eq-up-40/usage-parameters/up-retry-40',
              FakeHttpResponse.json(403, {'detail': 'Permission denied'}),
              method: 'PATCH',
            );
            backend.enqueueResponse(
              '/v1/company/periodic_task/',
              FakeHttpResponse.json(409, {
                'code': 'inactive_component',
                'detail': 'Component is inactive',
              }),
              method: 'POST',
            );
          },
          (harness) async {
            await harness.signInDirectly(tester);
            await harness.pumpApp(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));
            await harness.waitForNetworkIdle(tester);

            final dp = harness.dataProvider;
            final ownerUuid = GlobalState.authUser!.uuid;
            final ownerServer = harness.backend.baseUrl;
            final now = DateTime.now().toUtc().toIso8601String();

            // 1. UsageConflictScreen: окончательный отказ (меньше текущей) и «нет прав» (повтор).
            final usageFinal = UsageUpdate(
              equipmentUuid: 'eq-up-40',
              usageParameterUuid: 'up-final-40',
              usageParameterValue: 450,
              createdAt: now,
              ownerUuid: ownerUuid,
              ownerServer: ownerServer,
            );
            final usageRetry = UsageUpdate(
              equipmentUuid: 'eq-up-40',
              usageParameterUuid: 'up-retry-40',
              usageParameterValue: 120,
              createdAt: now,
              ownerUuid: ownerUuid,
              ownerServer: ownerServer,
            );
            await harness.awaitAsync(tester, dp.addUsageScan(usageFinal));
            await harness.awaitAsync(tester, dp.addUsageScan(usageRetry));
            await harness.awaitAsync(tester, dp.syncUsageScans());
            await harness.waitForNetworkIdle(tester);

            // Окончательный отказ: нет кнопки повтора, удаляем запись.
            Navigator.of(tester.element(find.byType(QRActions))).push(
              MaterialPageRoute<void>(
                builder: (_) => UsageConflictScreen(
                  usage: dp.scanUsageBox.get(usageFinal.key())!,
                ),
              ),
            );
            await harness.waitUntilFound(
              tester,
              find.byType(UsageConflictScreen),
            );
            expect(find.text(RejectedQueueStrings.usageRetryAction), findsNothing);
            await tester.tap(find.text(RejectedQueueStrings.usageDeleteAction));
            await harness.waitUntilFound(tester, find.byType(Dialog));
            await tester.tap(
              find.descendant(
                of: find.byType(Dialog),
                matching: find.text(RepairStrings.delete),
              ),
            );
            await harness.waitUntilGone(tester, find.byType(UsageConflictScreen));
            expect(dp.scanUsageBox.get(usageFinal.key()), isNull);

            // «Нет прав»: кнопка повтора есть -> повтор доставляет PATCH.
            Navigator.of(tester.element(find.byType(QRActions))).push(
              MaterialPageRoute<void>(
                builder: (_) => UsageConflictScreen(
                  usage: dp.scanUsageBox.get(usageRetry.key())!,
                ),
              ),
            );
            await harness.waitUntilFound(
              tester,
              find.text(RejectedQueueStrings.usageRetryAction),
            );
            await tester.tap(find.text(RejectedQueueStrings.usageRetryAction));
            await harness.waitUntilGone(tester, find.byType(UsageConflictScreen));
            await harness.waitForNetworkIdle(tester);
            expect(dp.scanUsageBox.get(usageRetry.key()), isNull);

            // 2. ProblemReportConflictScreen: отключённый компонент -> «Создать на всё оборудование».
            final prComp = PeriodicTaskRequest(
              equipmentUuid: 'eq-up-40',
              title: 'Проблема',
              description: 'Течь прокладки',
              periodicityRule: 'once',
              nextDueAt: now,
              photos: const [],
              params: const {'target_type': 'ad_hoc'},
              componentUuid: 'comp-off-40',
              componentPath: 'Блок › Прокладка',
              eventId: 'evt-pr-comp-40',
              ownerUuid: ownerUuid,
              ownerServer: ownerServer,
            );
            await harness.awaitAsync(tester, dp.addPeriodicTask(prComp));
            await harness.awaitAsync(tester, dp.syncPeriodicTasks());
            await harness.waitForNetworkIdle(tester);

            Navigator.of(tester.element(find.byType(QRActions))).push(
              MaterialPageRoute<void>(
                builder: (_) => ProblemReportConflictScreen(
                  task: dp.periodicTaskBox.get(prComp.key())!,
                ),
              ),
            );
            await harness.waitUntilFound(
              tester,
              find.text(InspectionComponentStrings.createWithoutComponent),
            );
            await tester.tap(
              find.text(InspectionComponentStrings.createWithoutComponent),
            );
            await harness.waitUntilGone(
              tester,
              find.byType(ProblemReportConflictScreen),
            );
            await harness.waitForNetworkIdle(tester);
            expect(dp.periodicTaskBox.get(prComp.key()), isNull);

            // 3. ProblemReportConflictScreen: дозагрузка фото при уже созданной заявке (serverUuid != null).
            final prPhoto = PeriodicTaskRequest(
              equipmentUuid: 'eq-up-40',
              title: 'Проблема',
              description: 'Трещина кожуха',
              periodicityRule: 'once',
              nextDueAt: now,
              photos: [base64Encode(FakeSampoBackend.validPngBytes)],
              params: const {'target_type': 'ad_hoc'},
              eventId: 'evt-pr-photo-40',
              serverUuid: 'pt-already-created-40',
              rejectedReason: 'Не удалось загрузить фото на сервер',
              ownerUuid: ownerUuid,
              ownerServer: ownerServer,
            );
            await harness.awaitAsync(
              tester,
              dp.periodicTaskBox.put(prPhoto.key(), prPhoto),
            );
            final createCallsBefore = harness.backend
                .requestsFor('/v1/company/periodic_task/', method: 'POST')
                .length;

            Navigator.of(tester.element(find.byType(QRActions))).push(
              MaterialPageRoute<void>(
                builder: (_) => ProblemReportConflictScreen(
                  task: dp.periodicTaskBox.get(prPhoto.key())!,
                ),
              ),
            );
            await harness.waitUntilFound(
              tester,
              find.text(RejectedQueueStrings.usageRetryAction),
            );
            await tester.tap(find.text(RejectedQueueStrings.usageRetryAction));
            await harness.waitUntilGone(
              tester,
              find.byType(ProblemReportConflictScreen),
            );
            await harness.waitForNetworkIdle(tester);

            // Новую заявку POST /periodic_task/ НЕ создавали — догрузили только фото!
            expect(
              harness.backend
                  .requestsFor('/v1/company/periodic_task/', method: 'POST')
                  .length,
              createCallsBefore,
            );
            expect(
              harness.backend
                  .requestsFor(
                    '/v1/company/periodic_task/pt-already-created-40/photos',
                    method: 'POST',
                  )
                  .length,
              1,
            );
            expect(dp.periodicTaskBox.get(prPhoto.key()), isNull);
          },
        );
      },
    );

    testWidgets(
      '5. M2-защита от двойного списания ЗИП: recoverPendingScans -> повтор 200 без повторного вычитания и очистка scan_uncertain_* при удалении',
      (tester) async {
        await E2EAppHarness.run(
          tester,
          configureBackend: (backend) {
            backend.equipment = [
              FakeSampoBackend.equipmentJson(
                id: 50,
                uuid: 'eq-m2-50',
                name: 'Станция смазки М2-50',
              ),
            ];
            // Сервер уже списал 2 шт (на сервере сейчас 8.00).
            backend.spareParts = [
              FakeSampoBackend.sparePartJson(
                uuid: 'sp-m2-oil',
                name: 'Масло гидравлическое МГ-46',
                quantity: 8,
              ),
            ];
            backend.tasks = [
              FakeSampoBackend.taskJson(
                uuid: 'task-m2-50',
                periodicTaskUuid: 'pt-m2-50',
                periodicTaskId: 501,
                title: 'Долив масла М2',
                equipmentUuid: 'eq-m2-50',
                equipmentId: 50,
                equipmentName: 'Станция смазки М2-50',
              ),
            ];
          },
          (harness) async {
            await harness.signInDirectly(tester);
            await harness.pumpApp(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));
            await harness.waitForNetworkIdle(tester);

            final dp = harness.dataProvider;
            final ownerUuid = GlobalState.authUser!.uuid;
            final ownerServer = harness.backend.baseUrl;
            final now = DateTime.now().toUtc().toIso8601String();

            // 1. Имитируем обрыв ответа: осмотр завис в scanPendingBox с расходом 2 шт,
            //    на сервере остаток уже 8 (а после повторного 200 НЕ должен вычесться до 6!).
            final uncertainScan = Scan(
              taskUuid: 'task-m2-50',
              periodicTaskUuid: 'pt-m2-50',
              equipmentUuid: 'eq-m2-50',
              equipmentName: 'Станция смазки М2-50',
              taskTitle: 'Долив масла М2',
              resultStatus: 'closed',
              comment: 'Обрыв ответа при отправке',
              actualConsumptions: jsonEncode([
                {'spare_part_uuid': 'sp-m2-oil', 'quantity': 2},
              ]),
              createdAt: now,
              closedAt: now,
              eventId: 'evt-m2-uncertain-50',
              ownerUuid: ownerUuid,
              ownerServer: ownerServer,
            );
            final key = uncertainScan.key();
            await harness.awaitAsync(
              tester,
              dp.scanPendingBox.put(key, uncertainScan),
            );
            await harness.awaitAsync(
              tester,
              dp.stringBox.put('scan_pending_$key', now),
            );

            // На повтор PATCH с тем же Idempotency-Key сервер идемпотентно отвечает 200
            // БЕЗ повторного списания со склада (остаток остаётся 8.00).
            harness.backend.enqueueResponse(
              '/v1/company/fault_inspections/task-m2-50',
              FakeHttpResponse.json(200, {
                'uuid': 'task-m2-50',
                'result_status': 'closed',
              }),
              method: 'PATCH',
            );

            // Холодный перезапуск -> recoverPendingScans() переносит осмотр в scanBox
            // и ставит флаг scan_uncertain_<key>.
            harness.goOffline();
            await harness.reopenColdStart(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));

            final dp2 = harness.dataProvider;
            expect(dp2.scanPendingBox.get(key), isNull);
            expect(dp2.scanBox.get(key), isNotNull);
            expect(dp2.stringBox.containsKey('scan_uncertain_$key'), isTrue);

            // Возвращаем сеть -> повтор получает 200 -> остаток НЕ уходит в 6,
            // перечитывается с сервера GET /v1/company/spare_parts/sp-m2-oil и остаётся 8.
            harness.goOnline();
            await harness.awaitAsync(tester, dp2.syncScans());
            await harness.waitForNetworkIdle(tester);
            await harness.awaitAsync(
              tester,
              dp2.refreshPendingSparePartStocks(),
            );
            await harness.waitForNetworkIdle(tester);

            expect(
              dp2.sparePartByUuid('sp-m2-oil')?.quantity,
              closeTo(8.0, 0.01),
              reason:
                  'При повторе неопределённого осмотра M2 не должна списывать остаток ЗИП повторно',
            );
            expect(
              harness.backend.requestsFor(
                '/v1/company/spare_parts/sp-m2-oil',
                method: 'GET',
              ),
              isNotEmpty,
            );
            expect(dp2.stringBox.containsKey('scan_uncertain_$key'), isFalse);

            // 2. Ручное удаление отклонённого осмотра также очищает scan_uncertain_*.
            final rejectedUncertain = Scan(
              taskUuid: 'task-m2-del',
              periodicTaskUuid: 'pt-m2-del',
              equipmentUuid: 'eq-m2-50',
              equipmentName: 'Станция смазки М2-50',
              resultStatus: 'closed',
              comment: 'Удаляемый осмотр',
              lastError: 'Задача уже закрыта другим исполнителем',
              createdAt: now,
              closedAt: now,
              eventId: 'evt-m2-del',
              ownerUuid: ownerUuid,
              ownerServer: ownerServer,
            );
            final delKey = rejectedUncertain.key();
            await harness.awaitAsync(
              tester,
              dp2.scanBox.put(delKey, rejectedUncertain),
            );
            await harness.awaitAsync(
              tester,
              dp2.stringBox.put('scan_uncertain_$delKey', '1'),
            );
            expect(dp2.stringBox.containsKey('scan_uncertain_$delKey'), isTrue);

            await harness.awaitAsync(tester, dp2.deleteRejectedScan(delKey));
            expect(dp2.scanBox.get(delKey), isNull);
            expect(dp2.stringBox.containsKey('scan_uncertain_$delKey'), isFalse);
          },
        );
      },
    );

    testWidgets(
      '6. Многовкладочный RejectedQueueScreen: все 4 вкладки, переключение и переход в детальные экраны конфликтов',
      (tester) async {
        await E2EAppHarness.run(
          tester,
          configureBackend: (backend) {
            backend.equipment = [
              FakeSampoBackend.equipmentJson(
                id: 60,
                uuid: 'eq-tabs-60',
                name: 'Станция многовкладочная СМ-60',
                usageParameters: [
                  FakeSampoBackend.usageParameterJson(
                    id: 601,
                    uuid: 'up-tabs-60',
                    unitType: 'hours',
                    currentValue: 100.0,
                  ),
                ],
              ),
            ];
          },
          (harness) async {
            await harness.signInDirectly(tester);
            final dp = harness.dataProvider;
            final now = DateTime.now().toUtc().toIso8601String();
            final ownerUuid = GlobalState.authUser!.uuid;
            final ownerServer = harness.backend.baseUrl;

            // Кладём по 1 отклонённой записи во все 4 очереди.
            await harness.awaitAsync(
              tester,
              dp.scanBox.put(
                'tabs-rejected-scan',
                Scan(
                  equipmentUuid: 'eq-tabs-60',
                  equipmentName: 'Станция многовкладочная СМ-60',
                  resultStatus: 'closed',
                  comment: 'Отклонённый осмотр во вкладке',
                  lastError: 'Осмотр отклонён сервером',
                  createdAt: now,
                  closedAt: now,
                  ownerUuid: ownerUuid,
                  ownerServer: ownerServer,
                ),
              ),
            );
            await harness.awaitAsync(
              tester,
              dp.addPendingRepair(
                PendingRepair(
                  localId: 'tabs-rejected-repair',
                  equipmentUuid: 'eq-tabs-60',
                  equipmentName: 'Станция многовкладочная СМ-60',
                  startedAt: DateTime.now().toUtc(),
                  createdAt: DateTime.now().toUtc(),
                  comment: 'Отклонённый черновик ремонта',
                  createComment: 'Отклонённый черновик ремонта',
                  lastError: 'Компонент отключён',
                  ownerUuid: ownerUuid,
                  ownerServer: ownerServer,
                ),
              ),
            );
            await harness.awaitAsync(
              tester,
              dp.scanUsageBox.put(
                'tabs-rejected-usage',
                UsageUpdate(
                  equipmentUuid: 'eq-tabs-60',
                  usageParameterUuid: 'up-tabs-60',
                  usageParameterValue: 90.0,
                  createdAt: now,
                  lastError: 'Значение меньше текущего',
                  ownerUuid: ownerUuid,
                  ownerServer: ownerServer,
                ),
              ),
            );
            await harness.awaitAsync(
              tester,
              dp.periodicTaskBox.put(
                'tabs-rejected-report',
                PeriodicTaskRequest(
                  equipmentUuid: 'eq-tabs-60',
                  title: 'Проблема СМ-60',
                  description: 'Отклонённая заявка СМ-60',
                  periodicityRule: 'once',
                  nextDueAt: now,
                  photos: const [],
                  params: const {'target_type': 'ad_hoc'},
                  rejectedReason: 'Компонент недоступен',
                  ownerUuid: ownerUuid,
                  ownerServer: ownerServer,
                ),
              ),
            );
            dp.refreshRejectedScansCount();
            dp.refreshRejectedRepairsCount();
            dp.refreshRejectedUsageCount();
            dp.refreshRejectedProblemReportsCount();

            await harness.pumpApp(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));

            // На главной видна единая плашка «Не удалось отправить данные» (без счётчиков).
            await harness.waitUntilFound(
              tester,
              find.text(RejectedQueueStrings.bannerTitle),
            );
            await tester.tap(find.text(RejectedQueueStrings.bannerTitle));
            await harness.waitUntilFound(
              tester,
              find.byType(RejectedQueueScreen),
            );

            // Все 4 вкладки отображаются без счётчиков.
            expect(find.text(RejectedQueueStrings.tabScans), findsOneWidget);
            expect(find.text(RejectedQueueStrings.tabRepairs), findsOneWidget);
            expect(find.text(RejectedQueueStrings.tabUsage), findsOneWidget);
            expect(
              find.text(RejectedQueueStrings.tabProblemReports),
              findsOneWidget,
            );

            // 1. Вкладка «Осмотры» -> ScanConflictScreen -> назад.
            await tester.tap(find.text('Станция многовкладочная СМ-60').first);
            await harness.waitUntilFound(
              tester,
              find.byType(ScanConflictScreen),
            );
            await tester.tap(find.byType(BackButton));
            await harness.waitUntilFound(
              tester,
              find.byType(RejectedQueueScreen),
            );

            // 2. Вкладка «Ремонты» -> RepairConflictScreen -> назад.
            await tester.tap(find.text(RejectedQueueStrings.tabRepairs));
            await harness.pumpFrames(tester, count: 3);
            await tester.tap(find.text('Станция многовкладочная СМ-60').first);
            await harness.waitUntilFound(
              tester,
              find.byType(RepairConflictScreen),
            );
            await tester.tap(find.byType(BackButton));
            await harness.waitUntilFound(
              tester,
              find.byType(RejectedQueueScreen),
            );

            // 3. Вкладка «Наработка» -> UsageConflictScreen -> назад.
            await tester.tap(find.text(RejectedQueueStrings.tabUsage));
            await harness.pumpFrames(tester, count: 3);
            await tester.tap(find.text('Станция многовкладочная СМ-60').first);
            await harness.waitUntilFound(
              tester,
              find.byType(UsageConflictScreen),
            );
            await tester.tap(find.byType(BackButton));
            await harness.waitUntilFound(
              tester,
              find.byType(RejectedQueueScreen),
            );

            // 4. Вкладка «Заявки» -> ProblemReportConflictScreen -> назад.
            await tester.tap(find.text(RejectedQueueStrings.tabProblemReports));
            await harness.pumpFrames(tester, count: 3);
            await tester.tap(find.text('Станция многовкладочная СМ-60').first);
            await harness.waitUntilFound(
              tester,
              find.byType(ProblemReportConflictScreen),
            );
            await tester.tap(find.byType(BackButton));
            await harness.waitUntilFound(
              tester,
              find.byType(RejectedQueueScreen),
            );
          },
        );
      },
    );
  });
}

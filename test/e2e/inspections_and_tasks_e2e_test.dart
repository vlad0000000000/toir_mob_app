@Tags(['e2e', 'e2e_inspections', 'e2e_tasks'])
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/src/data/data_provider.dart';
import 'package:qr_scan_industry/src/exceptions/app_exceptions.dart';
import 'package:qr_scan_industry/src/http/api.dart';
import 'package:qr_scan_industry/src/model/access_profile.dart';
import 'package:qr_scan_industry/src/model/inventory_record.dart';
import 'package:qr_scan_industry/src/model/periodic_task_request.dart';
import 'package:qr_scan_industry/src/model/priority.dart';
import 'package:qr_scan_industry/src/model/scan.dart';
import 'package:qr_scan_industry/src/model/usage_update.dart';
import 'package:qr_scan_industry/src/qr/qa_actions.dart';
import 'package:qr_scan_industry/src/qr/qr_result_screen.dart';
import 'package:qr_scan_industry/src/tasks/block_tasks_screen.dart';
import 'package:qr_scan_industry/src/tasks/equipment_detail_screen.dart';
import 'package:qr_scan_industry/src/tasks/equipment_list_screen.dart';
import 'package:qr_scan_industry/src/tasks/ppr_list_screen.dart';
import 'package:qr_scan_industry/src/tasks/removed_equipment_banner.dart';
import 'package:qr_scan_industry/src/tasks/task_components.dart';
import 'package:qr_scan_industry/src/utils/company_time.dart';
import 'package:qr_scan_industry/strings.dart';

import 'support/e2e_app_harness.dart';
import 'support/fake_sampo_backend.dart';

void main() {
  group('Этап 3. Задачи, ППР, осмотр оборудования, компоненты и наработка', () {
    testWidgets(
      '1. Просмотр задач, поиск, иерархия блока и просмотр фото в карточке задачи',
      (tester) async {
        await E2EAppHarness.run(
          tester,
          configureBackend: (backend) {
            final photo1Url = '${backend.baseUrl}/test-assets/photo1.png';
            final photo2Url = '${backend.baseUrl}/test-assets/photo_alt.png';
            backend.equipment = [
              FakeSampoBackend.equipmentJson(
                id: 1,
                uuid: 'eq-mill-1',
                name: 'Станок фрезерный 6Р12',
                serialNumber: 'FR-612',
              ),
              FakeSampoBackend.equipmentJson(
                id: 2,
                uuid: 'eq-pump-2',
                name: 'Насос центробежный НЦС',
                serialNumber: 'PUMP-02',
              ),
            ];
            final nodeTarget = {
              'kind': 'node',
              'equipment_uuid': 'eq-mill-1',
              'component_uuid': 'comp-node-1',
              'path': ['Система смазки', 'Масляный насос'],
              'path_uuids': ['comp-block-1', 'comp-node-1'],
            };
            backend.tasks = [
              FakeSampoBackend.taskJson(
                uuid: 'task-mill-1',
                periodicTaskUuid: 'pt-mill-1',
                periodicTaskId: 101,
                title: 'Проверить давление масла',
                description: 'Убедиться, что стрелка в зелёной зоне',
                equipmentUuid: 'eq-mill-1',
                equipmentId: 1,
                equipmentName: 'Станок фрезерный 6Р12',
                target: nodeTarget,
                issuedTarget: nodeTarget,
                periodicTaskPhotos: [
                  {'id': 1, 'uuid': 'ph-1', 'url': photo1Url, 'order': 0},
                  {'id': 2, 'uuid': 'ph-2', 'url': photo2Url, 'order': 1},
                ],
              ),
              FakeSampoBackend.taskJson(
                uuid: 'task-pump-1',
                periodicTaskUuid: 'pt-pump-1',
                periodicTaskId: 102,
                title: 'Осмотр сальников насоса',
                equipmentUuid: 'eq-pump-2',
                equipmentId: 2,
                equipmentName: 'Насос центробежный НЦС',
              ),
            ];
          },
          (harness) async {
            await harness.signInDirectly(tester);
            await harness.pumpApp(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));
            await harness.waitForNetworkIdle(tester);

            // Главная -> «Задачи»
            await tester.tap(find.text(Strings.tasks));
            await harness.waitUntilFound(
              tester,
              find.byType(EquipmentListScreen),
            );
            expect(find.text('Станок фрезерный 6Р12'), findsOneWidget);
            expect(find.text('Насос центробежный НЦС'), findsOneWidget);

            // Поиск оборудования фильтрует список (с учётом debounce 250–300 мс)
            final searchField = find.byType(TextField);
            expect(searchField, findsOneWidget);
            await tester.enterText(searchField, 'фрезерный');
            await tester.pump(const Duration(milliseconds: 400));
            await harness.waitUntilGone(
              tester,
              find.text('Насос центробежный НЦС'),
            );
            expect(find.text('Станок фрезерный 6Р12'), findsOneWidget);

            // Переход в карточку оборудования -> блок «Система смазки»
            await tester.tap(find.text('Станок фрезерный 6Р12'));
            await harness.waitUntilFound(
              tester,
              find.byType(EquipmentDetailScreen),
            );
            await harness.waitUntilFound(tester, find.text('Система смазки'));

            await tester.tap(find.text('Система смазки'));
            await harness.waitUntilFound(tester, find.byType(BlockTasksScreen));
            // В экране блока аккордеоны узлов и периодичностей по умолчанию свёрнуты.
            await harness.waitUntilFound(tester, find.text('Масляный насос'));
            await tester.tap(find.text('Масляный насос'));
            await harness.waitUntilFound(tester, find.text('Ежедневно'));
            await tester.tap(find.text('Ежедневно'));
            await harness.waitUntilFound(
              tester,
              find.text('Проверить давление масла'),
            );
            expect(find.text('Проверить давление масла'), findsOneWidget);

            // Открываем карточку периодической задачи и просматриваем фото
            await tester.tap(find.text('Проверить давление масла'));
            await harness.waitUntilFound(
              tester,
              find.text('Убедиться, что стрелка в зелёной зоне'),
            );
            await tester.pump(const Duration(milliseconds: 400));

            // Тап по первой миниатюре открывает просмотр фото с лентой миниатюр
            final networkImages = find.byType(Image);
            await tester.ensureVisible(networkImages.first);
            await tester.tap(networkImages.first);
            await harness.waitUntilFound(tester, find.text('1 / 2'));
            expect(find.text(TaskCardStrings.back), findsOneWidget);

            // Переключение на второе фото в ленте миниатюр
            final secondThumb = find.byKey(const ValueKey('photo_strip_thumb_1'));
            await harness.waitUntilFound(tester, secondThumb);
            await tester.tap(secondThumb);
            await harness.waitUntilFound(tester, find.text('2 / 2'));

            // «Вернуться назад» -> возврат на карточку задачи -> «Закрыть»
            await tester.tap(find.text(TaskCardStrings.back));
            await harness.waitUntilFound(
              tester,
              find.text('Убедиться, что стрелка в зелёной зоне'),
            );
            await tester.pump(const Duration(milliseconds: 400));
            await tester.tap(find.text(TaskCardStrings.close));
            await harness.waitUntilGone(
              tester,
              find.text('Убедиться, что стрелка в зелёной зоне'),
            );

            // Навигация «Назад» по всей цепочке обратно на /actions без ошибок
            await tester.tap(find.byType(BackButton));
            await harness.waitUntilFound(
              tester,
              find.byType(EquipmentDetailScreen),
            );
            await tester.tap(find.byType(BackButton));
            await harness.waitUntilFound(
              tester,
              find.byType(EquipmentListScreen),
            );
            await tester.tap(find.byType(BackButton));
            await harness.waitUntilFound(tester, find.byType(QRActions));
          },
        );
      },
    );

    testWidgets(
      '2. Раздел ППР: отображение плитки и списка ППР, переход в оборудование (?from=ppr) и возврат',
      (tester) async {
        await E2EAppHarness.run(
          tester,
          configureBackend: (backend) {
            backend.equipment = [
              FakeSampoBackend.equipmentJson(
                id: 20,
                uuid: 'eq-comp-20',
                name: 'Компрессор ВП-20',
              ),
            ];
            final pprTask = FakeSampoBackend.taskJson(
              uuid: 'task-ppr-1',
              periodicTaskUuid: 'pt-ppr-1',
              periodicTaskId: 201,
              title: 'Замена воздушного фильтра ППР',
              description: 'Снять старый фильтр и установить новый по регламенту',
              equipmentUuid: 'eq-comp-20',
              equipmentId: 20,
              equipmentName: 'Компрессор ВП-20',
            );
            backend.tasks = [pprTask];
            backend.pprs = [
              FakeSampoBackend.pprJson(
                uuid: 'ppr-1',
                title: 'Плановый ППР цеха 1',
                status: 'IN_PROGRESS',
                tasks: [
                  {
                    'active_membership': true,
                    'is_completed': false,
                    'periodic_task': {'uuid': 'pt-ppr-1'},
                    'inspection': {
                      'uuid': 'task-ppr-1',
                      'result_status': 'scheduled',
                    },
                  },
                ],
              ),
            ];
          },
          (harness) async {
            await harness.signInDirectly(tester);
            await harness.pumpApp(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));
            await harness.waitForNetworkIdle(tester);

            // На главной появилась кнопка «ППР»
            final pprTile = find.text('ППР');
            await harness.waitUntilFound(tester, pprTile);
            await tester.ensureVisible(pprTile);
            await tester.tap(pprTile);

            await harness.waitUntilFound(tester, find.byType(PprListScreen));
            expect(find.text('Плановый ППР цеха 1'), findsOneWidget);
            expect(find.text('Замена воздушного фильтра ППР'), findsOneWidget);

            // Тап по задаче в списке ППР сразу открывает карточку оборудования с ?from=ppr.
            await tester.tap(find.text('Замена воздушного фильтра ППР'));
            await harness.waitUntilFound(
              tester,
              find.byType(EquipmentDetailScreen),
            );
            expect(harness.router.location, contains('from=ppr'));
            expect(find.text('ППР · Плановый ППР цеха 1'), findsOneWidget);

            // Раскрываем группу ППР и открываем карточку задачи.
            await tester.tap(find.text('ППР · Плановый ППР цеха 1'));
            await harness.waitUntilFound(
              tester,
              find.text('Замена воздушного фильтра ППР'),
            );
            await tester.tap(find.text('Замена воздушного фильтра ППР'));
            await harness.waitUntilFound(
              tester,
              find.text('Снять старый фильтр и установить новый по регламенту'),
            );
            await tester.pump(const Duration(milliseconds: 400));
            await tester.tap(find.text(TaskCardStrings.close));
            await harness.waitUntilGone(
              tester,
              find.text('Снять старый фильтр и установить новый по регламенту'),
            );

            // Кнопка «Назад» из /details/:id?from=ppr возвращает на /ppr, затем на /actions.
            await tester.tap(find.byType(BackButton));
            await harness.waitUntilFound(tester, find.byType(PprListScreen));
            await tester.tap(find.byType(BackButton));
            await harness.waitUntilFound(tester, find.byType(QRActions));
          },
        );
      },
    );

    testWidgets(
      '3. Закрытие плановой задачи: скрытие поля компонента по задаче на узел, уточнение компонента, фото, ЗИП, наработка и контракт PATCH',
      (tester) async {
        await E2EAppHarness.run(
          tester,
          configureBackend: (backend) {
            backend.equipment = [
              FakeSampoBackend.equipmentJson(
                id: 30,
                uuid: 'eq-press-30',
                name: 'Пресс гидравлический ПГ-100',
                usageParameters: [
                  FakeSampoBackend.usageParameterJson(
                    id: 301,
                    uuid: 'up-press-hours',
                    unitType: 'hours',
                    currentValue: 100.0,
                    prohibitDecrease: true,
                  ),
                ],
                components: [
                  FakeSampoBackend.componentJson(
                    uuid: 'comp-hyd-block',
                    name: 'Гидросистема',
                    kind: 'block',
                    code: 'ГС-01',
                    path: ['Гидросистема'],
                  ),
                  FakeSampoBackend.componentJson(
                    uuid: 'comp-hyd-pump',
                    name: 'Насос высокого давления',
                    kind: 'node',
                    parentUuid: 'comp-hyd-block',
                    code: 'НВД-01',
                    path: ['Гидросистема', 'Насос высокого давления'],
                  ),
                ],
              ),
            ];
            backend.spareParts = [
              FakeSampoBackend.sparePartJson(
                uuid: 'sp-filter-1',
                name: 'Фильтр масляный ФМ-10',
                quantity: 10.0,
                unitName: 'шт',
              ),
            ];
            final blockTarget = {
              'kind': 'block',
              'equipment_uuid': 'eq-press-30',
              'component_uuid': 'comp-hyd-block',
              'path': ['Гидросистема'],
              'path_uuids': ['comp-hyd-block'],
            };
            final nodeTarget = {
              'kind': 'node',
              'equipment_uuid': 'eq-press-30',
              'component_uuid': 'comp-hyd-pump',
              'path': ['Гидросистема', 'Насос высокого давления'],
              'path_uuids': ['comp-hyd-block', 'comp-hyd-pump'],
            };
            final wholeTarget = {
              'kind': 'equipment',
              'equipment_uuid': 'eq-press-30',
              'component_uuid': null,
              'path': const <String>[],
              'path_uuids': const <String>[],
            };
            backend.tasks = [
              FakeSampoBackend.taskJson(
                uuid: 'task-block-fixed',
                periodicTaskUuid: 'pt-block-fixed',
                periodicTaskId: 300,
                title: 'Осмотр гидросистемы целиком',
                periodicityRule: 'weekly',
                periodicityRuleDisplay: 'Еженедельно',
                equipmentUuid: 'eq-press-30',
                equipmentId: 30,
                equipmentName: 'Пресс гидравлический ПГ-100',
                target: blockTarget,
                issuedTarget: blockTarget,
              ),
              FakeSampoBackend.taskJson(
                uuid: 'task-node-fixed',
                periodicTaskUuid: 'pt-node-fixed',
                periodicTaskId: 301,
                title: 'Проверка сальника НВД',
                equipmentUuid: 'eq-press-30',
                equipmentId: 30,
                equipmentName: 'Пресс гидравлический ПГ-100',
                target: nodeTarget,
                issuedTarget: nodeTarget,
              ),
              FakeSampoBackend.taskJson(
                uuid: 'task-whole-eq',
                periodicTaskUuid: 'pt-whole-eq',
                periodicTaskId: 302,
                title: 'Плановый осмотр пресса с заменой фильтра',
                equipmentUuid: 'eq-press-30',
                equipmentId: 30,
                equipmentName: 'Пресс гидравлический ПГ-100',
                target: wholeTarget,
                issuedTarget: wholeTarget,
                isMaintenance: true,
                sparePartUsage: {
                  'mode': 'norm',
                  'planned_consumptions': [
                    {
                      'spare_part': {
                        'uuid': 'sp-filter-1',
                        'name': 'Фильтр масляный ФМ-10',
                      },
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

            final machine = harness.dataProvider.inventoryRecords
                .firstWhere((e) => e.uuid == 'eq-press-30');
            var pickIndex = 0;
            final photoSequence = [
              Uint8List.fromList(FakeSampoBackend.validPngBytes),
              Uint8List.fromList(FakeSampoBackend.validPngBytesAlt),
            ];

            // Открываем форму осмотра с подменённым источником байтов камеры.
            Navigator.of(tester.element(find.byType(QRActions))).push(
              MaterialPageRoute<void>(
                builder: (_) => QRResultScreen(
                  machine,
                  openDateTime: DateTime.now().toUtc().toIso8601String(),
                  photoBytesPicker: () async {
                    if (pickIndex >= photoSequence.length) return null;
                    return photoSequence[pickIndex++];
                  },
                ),
              ),
            );
            await harness.waitUntilFound(tester, find.byType(QRResultScreen));

            // 1. По умолчанию поле «Компонент» видно (структура загрузилась через mainSync).
            expect(find.text(InspectionComponentStrings.title), findsOneWidget);

            // 1б. Выбираем вручную узел, затем выбираем задачу на блок (`kind: 'block'`):
            // поле «Компонент» должно скрыться, а ручной выбор — сброситься, чтобы
            // не перекрыть цель задачи на блок.
            await tester.tap(find.text(InspectionComponentStrings.title));
            await harness.waitUntilFound(
              tester,
              find.text('Насос высокого давления'),
            );
            await tester.pump(const Duration(milliseconds: 400));
            await tester.tap(find.text('Насос высокого давления'));
            await tester.pump(const Duration(milliseconds: 400));

            final tasksRow = find.descendant(
              of: find.byType(QRResultScreen),
              matching: find.text('Задачи'),
            );
            await tester.tap(tasksRow);
            await harness.waitUntilFound(
              tester,
              find.byType(EquipmentDetailScreen),
            );
            await tester.pump(const Duration(milliseconds: 400));
            final blockInSheet = find.descendant(
              of: find.byType(EquipmentDetailScreen),
              matching: find.text('Гидросистема'),
            );
            await harness.waitUntilFound(tester, blockInSheet);
            await tester.tap(blockInSheet);
            await harness.waitUntilFound(tester, find.text('Еженедельно'));
            await tester.tap(find.text('Еженедельно'));
            await harness.waitUntilFound(
              tester,
              find.text('Осмотр гидросистемы целиком'),
            );
            await tester.tap(find.text('Осмотр гидросистемы целиком'));
            await harness.pumpFrames(tester, count: 2);
            await tester.tap(find.widgetWithText(FilledButton, 'Выбрать'));
            await harness.waitUntilGone(
              tester,
              find.byType(EquipmentDetailScreen),
            );
            await tester.pump(const Duration(milliseconds: 400));
            await harness.waitUntilGone(
              tester,
              find.text(InspectionComponentStrings.title),
              reason:
                  'При выборе задачи на блок поле выбора компонента должно скрываться',
            );

            // 2. Выбор задачи на конкретный узел также скрывает поле «Компонент».
            await tester.tap(tasksRow);
            await harness.waitUntilFound(
              tester,
              find.byTooltip(TaskFilterStrings.removeSelectedTooltip),
            );
            await tester.pump(const Duration(milliseconds: 400));
            await tester.tap(
              find.byTooltip(TaskFilterStrings.removeSelectedTooltip),
            );
            await harness.pumpFrames(tester, count: 2);
            await tester.tap(find.text('Гидросистема'));
            // Внутри блока узел и периодичность по умолчанию свёрнуты.
            await harness.waitUntilFound(
              tester,
              find.text('Насос высокого давления'),
            );
            await tester.tap(find.text('Насос высокого давления'));
            await harness.waitUntilFound(tester, find.text('Ежедневно'));
            await tester.tap(find.text('Ежедневно'));
            await harness.waitUntilFound(
              tester,
              find.text('Проверка сальника НВД'),
            );
            await tester.tap(find.text('Проверка сальника НВД'));
            await harness.pumpFrames(tester, count: 2);
            await tester.tap(find.widgetWithText(FilledButton, 'Выбрать'));
            await harness.waitUntilGone(
              tester,
              find.byType(EquipmentDetailScreen),
            );
            await tester.pump(const Duration(milliseconds: 400));
            await harness.waitUntilGone(
              tester,
              find.text(InspectionComponentStrings.title),
              reason:
                  'При выборе задачи на конкретный компонент поле выбора компонента должно скрываться',
            );

            // 3. Переключаемся на задачу на всё оборудование -> поле «Компонент» возвращается.
            await tester.tap(tasksRow);
            await harness.waitUntilFound(tester, find.text('Ежедневно'));
            await tester.pump(const Duration(milliseconds: 400));
            // Снимаем выбранную задачу на узел через кнопку закрытия в секции «Выбрано»
            // и выбираем задачу на всё оборудование.
            await tester.tap(
              find.byTooltip(TaskFilterStrings.removeSelectedTooltip),
            );
            await harness.pumpFrames(tester, count: 2);
            await tester.tap(find.text('Ежедневно'));
            await harness.waitUntilFound(
              tester,
              find.text('Плановый осмотр пресса с заменой фильтра'),
            );
            await tester.tap(
              find.text('Плановый осмотр пресса с заменой фильтра'),
            );
            await harness.pumpFrames(tester, count: 2);
            await tester.tap(find.widgetWithText(FilledButton, 'Выбрать'));
            await harness.waitUntilGone(
              tester,
              find.byType(EquipmentDetailScreen),
            );
            await tester.pump(const Duration(milliseconds: 400));
            await harness.waitUntilFound(
              tester,
              find.text(InspectionComponentStrings.title),
            );

            // 4. Уточняем компонент до узла «Насос высокого давления».
            await tester.tap(find.text(InspectionComponentStrings.title));
            await harness.waitUntilFound(
              tester,
              find.text('Насос высокого давления'),
            );
            await tester.pump(const Duration(milliseconds: 400));
            await tester.tap(find.text('Насос высокого давления'));
            await harness.pumpFrames(tester, count: 3);

            // 5. Заполняем расход ЗИП из нормы («Заполнить по норме» -> 2 шт фильтра).
            final fillFromPlan = find.text(RepairCardStrings.fillFromNorm);
            await tester.ensureVisible(fillFromPlan);
            await tester.tap(fillFromPlan);
            await harness.waitUntilFound(
              tester,
              find.text('Фильтр масляный ФМ-10'),
            );

            // 6. Вводим комментарий.
            final commentField = find.descendant(
              of: find.byType(QRResultScreen),
              matching: find.byType(TextField),
            ).first;
            await tester.ensureVisible(commentField);
            await tester.enterText(
              commentField,
              'Фильтр заменён, давление в норме',
            );

            // 7. Прикрепляем 2 фотографии (проверим байты и порядок на бэкенде).
            final addPhotoBtn = find.text('Добавить фото');
            await tester.ensureVisible(addPhotoBtn);
            await tester.tap(addPhotoBtn);
            await harness.waitUntilFound(
              tester,
              find.byIcon(Icons.add_a_photo_outlined),
            );
            final secondPhotoSlot = find.byIcon(Icons.add_a_photo_outlined).first;
            await tester.ensureVisible(secondPhotoSlot);
            await tester.tap(secondPhotoSlot);
            await harness.waitUntilFound(tester, find.text('2 из 3'));

            // 8. Вводим показание наработки 125.5.
            final usageRow = find.text('Моточасы');
            await tester.ensureVisible(usageRow);
            await tester.tap(usageRow);
            await harness.pumpFrames(tester, count: 2);
            final usageInput = find.descendant(
              of: find.byType(QRResultScreen),
              matching: find.byWidgetPredicate(
                (w) =>
                    w is TextField &&
                    w.decoration?.labelText == 'Новое значение',
              ),
            );
            expect(usageInput, findsOneWidget);
            await tester.enterText(usageInput, '125.5');
            await harness.pumpFrames(tester, count: 2);

            // 9. Нажимаем «Отправить», проверяем защиту от повторного клика (`isSubmitting`)
            // на нижней кнопке формы и подтверждаем отправку.
            final sendBtn = find.text('Отправить');
            await tester.tap(sendBtn);
            await harness.waitUntilFound(
              tester,
              find.text(DialogStrings.sendInspectionTitle),
            );
            final formSubmitButton = tester.widget<ElevatedButton>(
              find.descendant(
                of: find.byType(QRResultScreen),
                matching: find.bySubtype<ElevatedButton>(),
              ).last,
            );
            expect(
              formSubmitButton.onPressed,
              isNull,
              reason:
                  'Во время отправки/подтверждения кнопка формы должна быть заблокирована (isSubmitting)',
            );
            await tester.tap(
              find.descendant(
                of: find.byType(Dialog),
                matching: find.text(RepairStrings.send),
              ),
            );
            await harness.waitUntilGone(tester, find.byType(QRResultScreen));

            // 10. Дожидаемся синхронизации очередей и проверяем строгий HTTP-контракт.
            await harness.awaitAsync(
              tester,
              harness.dataProvider.syncUsageScans(),
            );
            await harness.awaitAsync(
              tester,
              harness.dataProvider.syncScans(),
            );
            await harness.waitForNetworkIdle(tester);

            final patchReqs = harness.backend.requestsFor(
              '/v1/company/fault_inspections/task-whole-eq',
              method: 'PATCH',
            );
            expect(patchReqs.length, 1);
            final req = patchReqs.single;
            expect(
              req.header('idempotency-key'),
              isNotNull,
              reason: 'PATCH осмотра обязан нести Idempotency-Key',
            );
            expect(req.header('idempotency-key')!.trim(), isNotEmpty);
            expect(req.multipartFields['component_uuid'], 'comp-hyd-pump');
            expect(
              req.multipartFields['comment'],
              'Фильтр заменён, давление в норме',
            );
            final actualConsumptions =
                jsonDecode(req.multipartFields['actual_consumptions']!) as List;
            expect(actualConsumptions.length, 1);
            expect(actualConsumptions.first['spare_part_uuid'], 'sp-filter-1');
            expect(actualConsumptions.first['quantity'], 2);

            // Проверяем транзакционную наработку usage_updates внутри PATCH ТО-задачи
            // (без отдельного PATCH /usage-parameters/).
            expect(
              req.multipartFields['usage_updates'],
              isNotNull,
              reason: 'Для ТО-задачи наработка должна уйти внутри usage_updates',
            );
            final usageUpdates =
                jsonDecode(req.multipartFields['usage_updates']!) as List;
            expect(usageUpdates.length, 1);
            expect(usageUpdates.first['usage_parameter_uuid'], 'up-press-hours');
            expect(
              double.parse('${usageUpdates.first['current_value']}'),
              closeTo(125.5, 0.01),
            );
            final usageReqs = harness.backend.requestsFor(
              '/v1/company/equipment/eq-press-30/usage-parameters/up-press-hours',
              method: 'PATCH',
            );
            expect(
              usageReqs,
              isEmpty,
              reason: 'При встроенной наработке отдельный PATCH параметра не нужен',
            );
            final serverUsageVal = (harness.backend.equipment.first[
                'usage_parameters'] as List).first['current_value'];
            expect(double.parse('$serverUsageVal'), closeTo(125.5, 0.01));

            // Проверяем байты и порядок 2 загруженных фотографий.
            final files = req.multipartFiles;
            expect(files.length, 2);
            expect(files[0].bytes, equals(FakeSampoBackend.validPngBytes));
            expect(files[1].bytes, equals(FakeSampoBackend.validPngBytesAlt));

            // Проверяем кэш: задача исчезла из активных, остаток ЗИП уменьшился с 10 до 8.
            await harness.awaitAsync(tester, harness.dataProvider.mainSync());
            expect(
              harness.dataProvider
                  .getTasksForMachine('eq-press-30')
                  .map((t) => t.uuid),
              isNot(contains('task-whole-eq')),
            );
            expect(
              harness.dataProvider.sparePartByUuid('sp-filter-1')?.quantity,
              closeTo(8.0, 0.01),
            );
          },
        );
      },
    );

    testWidgets(
      '4. Прямой осмотр без QR (/problems -> /qr_result_problems): взаимоисключение задача↔проблема, валидация «Другое» и создание заявки',
      (tester) async {
        await E2EAppHarness.run(
          tester,
          configureBackend: (backend) {
            backend.allowRequestsWithoutQr = true;
            backend.equipment = [
              FakeSampoBackend.equipmentJson(
                id: 40,
                uuid: 'eq-conv-40',
                name: 'Конвейер ленточный КЛ-40',
              ),
            ];
            backend.tasks = [
              FakeSampoBackend.taskJson(
                uuid: 'task-conv-1',
                periodicTaskUuid: 'pt-conv-1',
                periodicTaskId: 401,
                title: 'Осмотр роликов конвейера',
                equipmentUuid: 'eq-conv-40',
                equipmentId: 40,
                equipmentName: 'Конвейер ленточный КЛ-40',
              ),
            ];
            backend.typicalProblems = [
              FakeSampoBackend.typicalProblemJson(
                id: 1,
                uuid: 'tp-belt',
                title: 'Проскальзывание ленты',
                equipmentUuid: 'eq-conv-40',
              ),
            ];
          },
          (harness) async {
            await harness.signInDirectly(tester);
            await harness.pumpApp(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));
            await harness.waitForNetworkIdle(tester);

            // Главная -> «Осмотр оборудования или ТМЦ» -> /problems -> выбор станка -> /qr_result_problems
            final noQrTile = find.text('Осмотр оборудования или ТМЦ');
            await tester.ensureVisible(noQrTile);
            await tester.tap(noQrTile);
            await harness.waitUntilFound(
              tester,
              find.byType(EquipmentListScreen),
            );
            expect(harness.router.location, '/problems');

            await tester.tap(find.text('Конвейер ленточный КЛ-40'));
            await harness.waitUntilFound(tester, find.byType(QRResultScreen));
            expect(harness.router.location, '/qr_result_problems');

            // 1. Взаимоисключение «задача ↔ проблема»: выбираем задачу, затем «Другое» -> диалог конфликта.
            await tester.tap(find.text('Задачи'));
            await harness.waitUntilFound(tester, find.text('Ежедневно'));
            await tester.pump(const Duration(milliseconds: 400));
            await tester.tap(find.text('Ежедневно'));
            await harness.waitUntilFound(
              tester,
              find.text('Осмотр роликов конвейера'),
            );
            await tester.tap(find.text('Осмотр роликов конвейера'));
            await harness.pumpFrames(tester, count: 2);
            await tester.tap(find.widgetWithText(FilledButton, 'Выбрать'));
            await harness.waitUntilGone(
              tester,
              find.byType(EquipmentDetailScreen),
            );
            await tester.pump(const Duration(milliseconds: 400));
            await harness.waitUntilFound(tester, find.text('1 выбрано'));

            await tester.tap(find.text('Проблема'));
            await harness.waitUntilFound(tester, find.text('Другое'));
            await tester.pump(const Duration(milliseconds: 400));
            await tester.tap(find.text('Другое'));

            // Появился диалог конфликта: подтверждаем выбор проблемы (задача сбрасывается).
            await harness.waitUntilFound(
              tester,
              find.text(DialogStrings.taskOrProblemTitle),
              reason:
                  'При выборе проблемы поверх выбранной задачи должен открыться диалог взаимоисключения',
            );
            await tester.tap(find.text(DialogStrings.keepProblem));
            await harness.waitUntilGone(
              tester,
              find.text(DialogStrings.taskOrProblemTitle),
            );
            // Даём нижней шторке проблем доехать вниз до закрытия.
            await tester.pump(const Duration(milliseconds: 400));
            expect(find.text('1 выбрано'), findsNothing);
            expect(find.text('Другое'), findsOneWidget);

            // 2. Валидация «Другое»: без комментария и приоритета отправка блокируется.
            await tester.tap(find.text('Отправить'));
            await harness.pumpFrames(tester, count: 3);
            expect(find.byType(QRResultScreen), findsOneWidget);
            expect(
              harness.backend.requestsFor('/v1/company/fault_inspections/', method: 'POST'),
              isEmpty,
            );

            // 3. Выбираем приоритет и заполняем описание проблемы -> отправляем.
            await tester.tap(find.text('Приоритет'));
            await harness.waitUntilFound(
              tester,
              find.text(Priorities.HIGH.name as String),
            );
            await tester.pump(const Duration(milliseconds: 400));
            await tester.tap(find.text(Priorities.HIGH.name as String).last);
            await tester.pump(const Duration(milliseconds: 400));

            final descField = find.byType(TextField).first;
            await tester.ensureVisible(descField);
            await tester.enterText(descField, 'Посторонний шум в редукторе');
            await harness.pumpFrames(tester, count: 2);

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

            // 4. Синхронизируем очередь -> при подтверждённом `/problem-options`
            // проблема «Другое» уходит единым POST `/fault_inspections/` с
            // `create_problem_task=true`, без отдельного POST `/periodic_task/`.
            await harness.awaitAsync(
              tester,
              harness.dataProvider.syncScans(),
            );
            await harness.waitForNetworkIdle(tester);

            expect(
              harness.backend.requestsFor(
                '/v1/company/periodic_task/',
                method: 'POST',
              ),
              isEmpty,
              reason:
                  'На сервере 04a8858 проблема «Другое» создаётся единым осмотром без POST /periodic_task/',
            );
            final postScans = harness.backend.requestsFor(
              '/v1/company/fault_inspections/',
              method: 'POST',
            );
            expect(postScans, isNotEmpty);
            expect(postScans.first.multipartFields['create_problem_task'], 'true');
            expect(postScans.first.multipartFields['is_other_fault'], 'true');
            expect(postScans.first.multipartFields['priority'], 'high');
            expect(
              postScans.first.multipartFields['comment'],
              'Посторонний шум в редукторе',
            );
          },
        );
      },
    );

    testWidgets(
      '5. Осмотр только с наработкой: prohibitDecrease учитывает офлайн-очередь, валидное показание уходит на сервер',
      (tester) async {
        await E2EAppHarness.run(
          tester,
          configureBackend: (backend) {
            backend.equipment = [
              FakeSampoBackend.equipmentJson(
                id: 50,
                uuid: 'eq-gen-50',
                name: 'Генератор ДГУ-50',
                usageParameters: [
                  FakeSampoBackend.usageParameterJson(
                    id: 501,
                    uuid: 'up-gen-hours',
                    unitType: 'hours',
                    currentValue: 200.0,
                    prohibitDecrease: true,
                  ),
                ],
              ),
            ];
          },
          (harness) async {
            await harness.signInDirectly(tester);
            await harness.pumpApp(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));
            await harness.waitForNetworkIdle(tester);

            // Переводим клиент в офлайн и кладём в локальную очередь наработки
            // показание 210.0 (> серверных 200.0): на сервере при этом ещё 200.0.
            API.simulateOffline = true;
            await harness.awaitAsync(
              tester,
              harness.dataProvider.addUsageScan(
                UsageUpdate(
                  equipmentUuid: 'eq-gen-50',
                  usageParameterUuid: 'up-gen-hours',
                  usageParameterValue: 210.0,
                  createdAt: DateTime.now().toUtc().toIso8601String(),
                  ownerUuid: GlobalState.authUser!.uuid,
                  ownerServer: harness.backend.baseUrl,
                ),
              ),
            );
            expect(
              double.parse(
                '${(harness.backend.equipment.first['usage_parameters'] as List).first['current_value']}',
              ),
              closeTo(200.0, 0.01),
            );

            final machine = harness.dataProvider.inventoryRecords
                .firstWhere((e) => e.uuid == 'eq-gen-50');
            harness.router.push('/qr_result', extra: machine);
            await harness.waitUntilFound(tester, find.byType(QRResultScreen));

            // Вводим 205 (больше серверного 200, но меньше 210 из офлайн-очереди) -> запрет!
            await tester.tap(find.text('Моточасы'));
            await harness.pumpFrames(tester, count: 2);
            final usageInput = find.descendant(
              of: find.byType(QRResultScreen),
              matching: find.byWidgetPredicate(
                (w) =>
                    w is TextField &&
                    w.decoration?.labelText == 'Новое значение',
              ),
            );
            await tester.enterText(usageInput, '205');
            await harness.pumpFrames(tester, count: 2);

            await tester.tap(find.text('Отправить'));
            await harness.waitUntilFound(
              tester,
              find.text('Проверьте показания счётчиков'),
              reason:
                  'prohibitDecrease обязан учитывать значение 210 из офлайн-очереди',
            );
            await tester.tap(find.text(DialogStrings.understand));
            await harness.waitUntilGone(
              tester,
              find.text('Проверьте показания счётчиков'),
            );

            // Возвращаем сеть, вводим корректное 220 -> отправляем -> подтверждаем.
            API.simulateOffline = false;
            API.retryConnectionNow();
            await tester.enterText(usageInput, '220');
            await harness.pumpFrames(tester, count: 2);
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

            // Досылаем очередь наработки и осмотров -> проверяем значение 220 на сервере.
            await harness.awaitAsync(
              tester,
              harness.dataProvider.syncUsageScans(),
            );
            await harness.awaitAsync(
              tester,
              harness.dataProvider.syncScans(),
            );
            await harness.waitForNetworkIdle(tester);

            final usageReqs = harness.backend.requestsFor(
              '/v1/company/equipment/eq-gen-50/usage-parameters/up-gen-hours',
              method: 'PATCH',
            );
            final postScans = harness.backend.requestsFor(
              '/v1/company/fault_inspections/',
              method: 'POST',
            );
            expect(
              postScans,
              hasLength(1),
              reason:
                  'С правом inspection.create наработка должна уйти внутри POST осмотра',
            );
            // Отдельный PATCH параметра пришёл только от ранее посеянной офлайн-записи
            // (200.0), а новое показание 220.0 ушло строго внутри POST осмотра.
            expect(
              usageReqs.every((r) {
                final body = r.jsonBody as Map<String, dynamic>?;
                return double.tryParse('${body?['current_value']}') != 220.0;
              }),
              isTrue,
              reason:
                  'Показание 220.0 должно уйти внутри usage_updates осмотра, а не отдельным PATCH',
            );
            final postedUsageRaw =
                postScans.single.multipartFields['usage_updates'];
            expect(postedUsageRaw, isNotNull);
            final postedUsage = jsonDecode(postedUsageRaw!) as List;
            expect(postedUsage, hasLength(1));
            expect(postedUsage.single['usage_parameter_uuid'], 'up-gen-hours');
            expect(
              double.parse('${postedUsage.single['current_value']}'),
              closeTo(220.0, 0.01),
            );
            final currentServerVal = (harness.backend.equipment.first[
                'usage_parameters'] as List).first['current_value'];
            expect(double.parse('$currentServerVal'), closeTo(220.0, 0.01));
          },
        );
      },
    );

    testWidgets(
      '6a. Смена состояния оборудования через чип состояния и запрет без права equipment.change_state',
      (tester) async {
        // Часть 1: с правом equipment.change_state смена состояния уходит PATCH-запросом.
        await E2EAppHarness.run(
          tester,
          configureBackend: (backend) {
            backend.equipment = [
              FakeSampoBackend.equipmentJson(
                id: 60,
                uuid: 'eq-state-60',
                name: 'Вентилятор ВР-60',
                state: 'in_operation',
              ),
            ];
          },
          (harness) async {
            await harness.signInDirectly(tester);
            await harness.pumpApp(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));
            await harness.waitForNetworkIdle(tester);

            final machine = harness.dataProvider.inventoryRecords
                .firstWhere((e) => e.uuid == 'eq-state-60');
            harness.router.push('/qr_result', extra: machine);
            await harness.waitUntilFound(tester, find.byType(QRResultScreen));
            expect(find.text('В работе'), findsOneWidget);

            await tester.tap(find.text('В работе'));
            await harness.waitUntilFound(tester, find.text('Остановлено'));
            // Даём анимации нижней шторки доехать в пределы экрана перед тапом.
            await harness.pumpFrames(tester, count: 15);
            await tester.tap(find.text('Остановлено'));
            await harness.waitUntilGone(tester, find.text('В работе'));
            await harness.waitUntilFound(tester, find.text('Остановлено'));
            await harness.waitForNetworkIdle(tester);

            final patchReqs = harness.backend.requestsFor(
              '/v1/company/equipment/eq-state-60',
              method: 'PATCH',
            );
            expect(patchReqs.length, 1);
            expect(patchReqs.single.multipartFields['state'], 'stopped');

            // Серверный отказ 403 при смене состояния пробрасывается
            // типизированно и показывает русский detail от сервера, а не
            // заглатывается в общий Exception.
            await E2EAppHarness.dismissSnackBars(tester);
            await tester.pump(const Duration(milliseconds: 400));
            harness.backend.enqueueResponse(
              '/v1/company/equipment/eq-state-60',
              FakeHttpResponse.json(403, {
                'code': 'permission_denied',
                'detail': 'Смена состояния запрещена администратором',
              }),
              method: 'PATCH',
            );
            await tester.tap(find.text('Остановлено'));
            await harness.waitUntilFound(tester, find.text('В работе'));
            await harness.pumpFrames(tester, count: 15);
            await tester.tap(find.text('В работе'));
            await harness.waitUntilFound(
              tester,
              find.text('Смена состояния запрещена администратором'),
            );
            await harness.waitUntilGone(tester, find.text('В работе'));
            expect(find.text('Остановлено'), findsOneWidget);
          },
        );

        // Часть 2: без права equipment.change_state чип открывает диалог «Нет доступа».
        await E2EAppHarness.run(
          tester,
          configureBackend: (backend) {
            // SectionAccess.changeState допускает как equipment.change_state,
            // так и полное equipment.edit — убираем оба права.
            backend.usersByUsername['walker1']!.permissions
              ..remove(Perm.equipmentChangeState)
              ..remove(Perm.equipmentEdit);
            backend.equipment = [
              FakeSampoBackend.equipmentJson(
                id: 61,
                uuid: 'eq-state-61',
                name: 'Вентилятор ВР-61',
                state: 'in_operation',
              ),
            ];
          },
          (harness) async {
            await harness.signInDirectly(tester);
            await harness.pumpApp(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));
            await harness.waitForNetworkIdle(tester);

            final machine = harness.dataProvider.inventoryRecords
                .firstWhere((e) => e.uuid == 'eq-state-61');
            harness.router.push('/qr_result', extra: machine);
            await harness.waitUntilFound(tester, find.byType(QRResultScreen));

            // При наличии repair.create список состояний открывается (чтобы можно
            // было перевести в ремонт), но выбор обычного состояния («Остановлено»)
            // без equipment.change_state / equipment.edit блокируется диалогом.
            await tester.tap(find.text('В работе'));
            await harness.waitUntilFound(tester, find.text('Остановлено'));
            await tester.pump(const Duration(milliseconds: 400));
            await tester.tap(find.text('Остановлено'));
            await harness.waitUntilFound(
              tester,
              find.text(AccessStrings.title),
              reason:
                  'Без права equipment.change_state смена состояния должна блокироваться диалогом «Нет доступа»',
            );
            expect(
              harness.backend.requestsFor(
                '/v1/company/equipment/eq-state-61',
                method: 'PATCH',
              ),
              isEmpty,
            );
          },
        );
      },
    );

    testWidgets(
      '6b. Взятая задача по удалённому оборудованию (/qr_result_removed) завершается без ошибок',
      (tester) async {
        await E2EAppHarness.run(
          tester,
          configureBackend: (backend) {
            // Каталог оборудования пуст, сервер подтверждает удаление через archived=true,
            // но у обходчика осталась взятая им задача.
            backend.equipment = [];
            backend.archivedEquipmentUuids = ['eq-deleted-99'];
            backend.tasks = [
              FakeSampoBackend.taskJson(
                uuid: 'task-removed-1',
                periodicTaskUuid: 'pt-removed-1',
                periodicTaskId: 601,
                title: 'Завершить осмотр списанного пресса',
                equipmentUuid: 'eq-deleted-99',
                equipmentId: 99,
                equipmentName: 'Списанный пресс ПС-99',
                resultStatus: 'open',
                inspectorUuid: 'walker-1',
                allowedActions: const ['execute'],
              ),
            ];
          },
          (harness) async {
            await harness.signInDirectly(tester);
            await harness.pumpApp(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));
            await harness.waitForNetworkIdle(tester);

            const removedMachine = InventoryRecord(
              id: 0,
              uuid: 'eq-deleted-99',
              name: 'Списанный пресс ПС-99',
              typeModel: null,
              serialNumber: null,
            );
            harness.router.push('/qr_result_removed', extra: removedMachine);
            await harness.waitUntilFound(tester, find.byType(QRResultScreen));

            // Виден баннер удалённого оборудования, строки «Проблема» нет.
            expect(find.byType(RemovedEquipmentBanner), findsOneWidget);
            expect(find.text('Проблема'), findsNothing);

            // Выбираем взятую задачу (resultStatus=open -> группа «Назначенные»),
            // добавляем комментарий и отправляем.
            await tester.tap(find.text('Задачи'));
            await harness.waitUntilFound(
              tester,
              find.text(TaskFilterStrings.assignedGroup),
            );
            await tester.pump(const Duration(milliseconds: 400));
            await tester.tap(find.text(TaskFilterStrings.assignedGroup));
            await harness.waitUntilFound(
              tester,
              find.text('Завершить осмотр списанного пресса'),
            );
            await tester.tap(find.text('Завершить осмотр списанного пресса'));
            await harness.pumpFrames(tester, count: 2);
            await tester.tap(find.widgetWithText(FilledButton, 'Выбрать'));
            await harness.waitUntilGone(
              tester,
              find.byType(EquipmentDetailScreen),
            );
            await tester.pump(const Duration(milliseconds: 400));
            await harness.waitUntilFound(tester, find.text('1 выбрано'));

            final commentField = find.byType(TextField).first;
            await tester.ensureVisible(commentField);
            await tester.enterText(commentField, 'Задача закрыта корректно');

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

            await harness.awaitAsync(tester, harness.dataProvider.syncScans());
            await harness.waitForNetworkIdle(tester);

            final patchReqs = harness.backend.requestsFor(
              '/v1/company/fault_inspections/task-removed-1',
              method: 'PATCH',
            );
            expect(patchReqs.length, 1);
            expect(
              patchReqs.single.multipartFields['comment'],
              'Задача закрыта корректно',
            );
          },
        );
      },
    );

    testWidgets(
      '7a. Произвольная периодичность (custom, 3 days): порядок группы, фильтр, карточка, холодный рестарт Hive и осмотр',
      (tester) async {
        await E2EAppHarness.run(
          tester,
          configureBackend: (backend) {
            backend.equipment = [
              FakeSampoBackend.equipmentJson(
                id: 71,
                uuid: 'eq-custom-71',
                name: 'Компрессор винтовой КВ-71',
                serialNumber: 'KV-71',
                components: [
                  FakeSampoBackend.componentJson(
                    uuid: 'comp-block-71',
                    name: 'Охлаждение',
                    kind: 'block',
                    code: 'ОХ-01',
                    path: ['Охлаждение'],
                  ),
                ],
              ),
            ];
            final wholeTarget = {
              'kind': 'equipment',
              'equipment_uuid': 'eq-custom-71',
              'component_uuid': null,
              'path': const <String>[],
              'path_uuids': const <String>[],
            };
            backend.tasks = [
              FakeSampoBackend.taskJson(
                uuid: 'task-daily-71',
                periodicTaskUuid: 'pt-daily-71',
                periodicTaskId: 710,
                title: 'Ежедневная проверка давления',
                equipmentUuid: 'eq-custom-71',
                equipmentId: 71,
                equipmentName: 'Компрессор винтовой КВ-71',
                periodicityRule: 'daily',
                target: wholeTarget,
                issuedTarget: wholeTarget,
              ),
              FakeSampoBackend.taskJson(
                uuid: 'task-custom-71',
                periodicTaskUuid: 'pt-custom-71',
                periodicTaskId: 711,
                title: 'Продувка теплообменника каждые 3 дня',
                description: 'Продуть соты сжатым воздухом',
                equipmentUuid: 'eq-custom-71',
                equipmentId: 71,
                equipmentName: 'Компрессор винтовой КВ-71',
                periodicityRule: 'custom',
                intervalValue: 3,
                intervalUnit: 'days',
                scheduleAnchorAt: '2026-12-14T05:00:00Z',
                isMaintenance: true,
                target: wholeTarget,
                issuedTarget: wholeTarget,
              ),
            ];
          },
          (harness) async {
            await harness.signInDirectly(tester);
            await harness.pumpApp(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));
            await harness.waitForNetworkIdle(tester);

            // Справочник periodicity-rules реально наполнен без 'custom'.
            expect(harness.dataProvider.periodicityRuleBox.values, isNotEmpty);
            expect(
              harness.dataProvider.periodicityRuleBox.values
                  .any((r) => r.value == 'custom'),
              isFalse,
            );
            expect(
              harness.dataProvider.periodRealName('custom'),
              'По интервалу',
            );
            expect(harness.dataProvider.periodRealName('daily'), 'Ежедневно');

            // Повторный syncPeriodicityRules отправляет If-None-Match (ETag) и
            // корректно принимает 304 Not Modified, сохраняя справочник.
            await harness.awaitAsync(
              tester,
              harness.dataProvider.syncPeriodicityRules(),
            );
            final rulesReqs = harness.backend.requestsFor(
              '/v1/company/periodic_task/periodicity-rules',
              method: 'GET',
            );
            expect(rulesReqs.length, greaterThanOrEqualTo(2));
            expect(
              rulesReqs.last.header('if-none-match'),
              isNotNull,
              reason: 'Повторный запрос правил должен нести If-None-Match',
            );
            expect(harness.dataProvider.periodicityRules, hasLength(13));

            // Контракт 422 invalid_problem_report: сервер отдаёт code в теле,
            // клиент разбирает его в ServerFailureException.errorCode.
            ServerFailureException? forgedProblemError;
            try {
              await harness.awaitAsync(
                tester,
                harness.dataProvider.api.createPeriodicTask(
                  PeriodicTaskRequest(
                    equipmentUuid: 'eq-custom-71',
                    title: 'Проблема',
                    description: 'Подделка под custom',
                    periodicityRule: 'custom',
                    nextDueAt: '2026-12-23T08:00:00Z',
                    params: const {'target_type': 'ad_hoc', 'priority': 'high'},
                    photos: null,
                    eventId: 'ev-forged-71',
                  ),
                ),
              );
            } on ServerFailureException catch (e) {
              forgedProblemError = e;
            }
            expect(forgedProblemError, isNotNull);
            expect(forgedProblemError!.statusCode, 422);
            expect(forgedProblemError.errorCode, 'invalid_problem_report');

            // Открываем задачи оборудования: «Ежедневно» выше «Каждые 3 дн.».
            harness.router.push('/details/71');
            await harness.waitUntilFound(
              tester,
              find.byType(EquipmentDetailScreen),
            );
            await harness.waitUntilFound(tester, find.text('Ежедневно'));
            await harness.waitUntilFound(tester, find.text('Каждые 3 дн.'));
            expect(
              tester.getTopLeft(find.text('Ежедневно')).dy,
              lessThan(tester.getTopLeft(find.text('Каждые 3 дн.')).dy),
              reason:
                  'Произвольный интервал «Каждые 3 дн.» должен идти после стандартной группы «Ежедневно»',
            );

            // Проверяем фильтр по периодичности «Каждые 3 дн.».
            await tester.tap(find.byIcon(Icons.tune_rounded));
            await harness.waitUntilFound(tester, find.byType(TaskFilterSheet));
            await tester.pump(const Duration(milliseconds: 400));
            final customChip = find.descendant(
              of: find.byType(TaskFilterSheet),
              matching: find.text('Каждые 3 дн.'),
            );
            expect(customChip, findsOneWidget);
            await tester.tap(customChip);
            await harness.pumpFrames(tester, count: 2);
            await tester.tap(
              find.descendant(
                of: find.byType(TaskFilterSheet),
                matching: find.byType(ElevatedButton),
              ),
            );
            await harness.waitUntilGone(tester, find.byType(TaskFilterSheet));
            await tester.pump(const Duration(milliseconds: 400));
            expect(find.text('Ежедневно'), findsNothing);
            expect(
              find.text('Продувка теплообменника каждые 3 дня'),
              findsOneWidget,
            );

            // Открываем карточку задачи и проверяем «Каждые 3 дн.».
            await tester.tap(find.text('Продувка теплообменника каждые 3 дня'));
            await harness.waitUntilFound(
              tester,
              find.text('Продуть соты сжатым воздухом'),
            );
            expect(
              find.descendant(
                of: find.byKey(const ValueKey('task_sheet_details')),
                matching: find.text('Каждые 3 дн.'),
              ),
              findsOneWidget,
            );
            await tester.pump(const Duration(milliseconds: 400));
            await tester.tap(find.text(TaskCardStrings.close));
            await harness.waitUntilGone(
              tester,
              find.byKey(const ValueKey('task_sheet_details')),
            );

            // Холодный рестарт из Hive: scheduleMeta + issued_target + isMaintenance сохранены.
            await harness.reopenColdStart(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));
            await harness.waitForNetworkIdle(tester);

            final restored = harness.dataProvider.taskBox.get('task-custom-71');
            expect(restored, isNotNull);
            expect(restored!.issuedTargetKind, 'equipment');
            expect(restored.periodicTask!.isMaintenance, isTrue);
            expect(restored.periodicTask!.intervalValue, 3);
            expect(restored.periodicTask!.intervalUnit, 'days');
            expect(
              restored.periodicTask!.scheduleAnchorAt,
              DateTime.utc(2026, 12, 14, 5),
            );
            expect(
              restored.periodicTask!.resolvedPeriodicityDisplay,
              'Каждые 3 дн.',
            );

            // Проходим осмотр по custom-задаче через QRResultScreen -> PATCH.
            final machine = harness.dataProvider.inventoryRecords
                .firstWhere((e) => e.uuid == 'eq-custom-71');
            harness.router.push('/qr_result', extra: machine);
            await harness.waitUntilFound(tester, find.byType(QRResultScreen));
            await tester.tap(find.text('Задачи'));
            await harness.waitUntilFound(tester, find.text('Каждые 3 дн.'));
            await tester.pump(const Duration(milliseconds: 400));
            await tester.tap(find.text('Каждые 3 дн.'));
            await harness.waitUntilFound(
              tester,
              find.text('Продувка теплообменника каждые 3 дня'),
            );
            await tester.tap(find.text('Продувка теплообменника каждые 3 дня'));
            await harness.pumpFrames(tester, count: 2);
            await tester.tap(find.widgetWithText(FilledButton, 'Выбрать'));
            await harness.waitUntilGone(
              tester,
              find.byType(EquipmentDetailScreen),
            );
            await tester.pump(const Duration(milliseconds: 400));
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
            await harness.awaitAsync(tester, harness.dataProvider.syncScans());
            await harness.waitForNetworkIdle(tester);

            expect(
              harness.backend
                  .requestsFor(
                    '/v1/company/fault_inspections/task-custom-71',
                    method: 'PATCH',
                  )
                  .length,
              1,
            );
          },
        );
      },
    );

    testWidgets(
      '7b. ППР-шаблон (task_kind=ppr, «Для ППР»): скрыт вне активного ППР, виден в активном ППР и закрывается через PATCH',
      (tester) async {
        await E2EAppHarness.run(
          tester,
          configureBackend: (backend) {
            backend.equipment = [
              FakeSampoBackend.equipmentJson(
                id: 72,
                uuid: 'eq-ppr-tpl-72',
                name: 'Станок токарный СТ-72',
                serialNumber: 'ST-72',
              ),
            ];
            backend.tasks = [
              FakeSampoBackend.taskJson(
                uuid: 'task-ppr-orphan-72',
                periodicTaskUuid: 'pt-ppr-orphan-72',
                periodicTaskId: 720,
                title: 'Скрытый шаблон ППР вне активного ППР',
                equipmentUuid: 'eq-ppr-tpl-72',
                equipmentId: 72,
                equipmentName: 'Станок токарный СТ-72',
                periodicityRule: 'once',
                taskKind: 'ppr',
              ),
              FakeSampoBackend.taskJson(
                uuid: 'task-ppr-active-72',
                periodicTaskUuid: 'pt-ppr-active-72',
                periodicTaskId: 721,
                title: 'Ревизия шпинделя по шаблону ППР',
                description: 'Проверить биение шпинделя на холостом ходу',
                equipmentUuid: 'eq-ppr-tpl-72',
                equipmentId: 72,
                equipmentName: 'Станок токарный СТ-72',
                periodicityRule: 'once',
                taskKind: 'ppr',
              ),
            ];
            backend.pprs = [
              FakeSampoBackend.pprJson(
                uuid: 'ppr-tpl-72',
                title: 'ППР сменный №1',
                status: 'IN_PROGRESS',
                tasks: [
                  FakeSampoBackend.pprTaskJson(
                    periodicTaskUuid: 'pt-ppr-active-72',
                    title: 'Ревизия шпинделя по шаблону ППР',
                    equipmentName: 'Станок токарный СТ-72',
                    inspectionUuid: 'task-ppr-active-72',
                    taskKind: 'ppr',
                    periodicityRule: 'once',
                  ),
                ],
              ),
            ];
          },
          (harness) async {
            await harness.signInDirectly(tester);
            await harness.pumpApp(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));
            await harness.waitForNetworkIdle(tester);

            // Вне активного ППР orphan-шаблон не попадает в доступные задачи.
            expect(
              harness.dataProvider
                  .getTasksForMachine('eq-ppr-tpl-72')
                  .map((t) => t.uuid)
                  .toList(),
              ['task-ppr-active-72'],
            );

            // В PprListScreen виден только активный ППР-шаблон.
            await tester.tap(find.text('ППР'));
            await harness.waitUntilFound(tester, find.byType(PprListScreen));
            expect(find.text('ППР сменный №1'), findsOneWidget);
            expect(
              find.text('Ревизия шпинделя по шаблону ППР'),
              findsOneWidget,
            );
            expect(
              find.text('Скрытый шаблон ППР вне активного ППР'),
              findsNothing,
            );

            // Переходим в оборудование -> группа «ППР · ППР сменный №1» -> карточка показывает «Для ППР».
            await tester.tap(find.text('Ревизия шпинделя по шаблону ППР'));
            await harness.waitUntilFound(
              tester,
              find.byType(EquipmentDetailScreen),
            );
            expect(find.text('ППР · ППР сменный №1'), findsOneWidget);
            expect(find.text('Однократно'), findsNothing);
            expect(find.text('Для ППР'), findsNothing);

            await tester.tap(find.text('ППР · ППР сменный №1'));
            await harness.waitUntilFound(
              tester,
              find.text('Ревизия шпинделя по шаблону ППР'),
            );
            await tester.tap(find.text('Ревизия шпинделя по шаблону ППР'));
            await harness.waitUntilFound(
              tester,
              find.byKey(const ValueKey('task_sheet_details')),
            );
            expect(
              find.descendant(
                of: find.byKey(const ValueKey('task_sheet_details')),
                matching: find.text('Для ППР'),
              ),
              findsOneWidget,
            );
            await tester.pump(const Duration(milliseconds: 400));
            await tester.tap(find.text(TaskCardStrings.close));
            await harness.waitUntilGone(
              tester,
              find.byKey(const ValueKey('task_sheet_details')),
            );

            // Закрываем задачу ППР через QRResultScreen -> PATCH.
            final machine = harness.dataProvider.inventoryRecords
                .firstWhere((e) => e.uuid == 'eq-ppr-tpl-72');
            harness.router.push('/qr_result', extra: machine);
            await harness.waitUntilFound(tester, find.byType(QRResultScreen));
            await tester.tap(find.text('Задачи'));
            await harness.waitUntilFound(
              tester,
              find.text('ППР · ППР сменный №1'),
            );
            await tester.pump(const Duration(milliseconds: 400));
            await tester.tap(find.text('ППР · ППР сменный №1'));
            await harness.waitUntilFound(
              tester,
              find.text('Ревизия шпинделя по шаблону ППР'),
            );
            await tester.tap(find.text('Ревизия шпинделя по шаблону ППР'));
            await harness.pumpFrames(tester, count: 2);
            await tester.tap(find.widgetWithText(FilledButton, 'Выбрать'));
            await harness.waitUntilGone(
              tester,
              find.byType(EquipmentDetailScreen),
            );
            await tester.pump(const Duration(milliseconds: 400));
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
            await harness.awaitAsync(tester, harness.dataProvider.syncScans());
            await harness.waitForNetworkIdle(tester);

            expect(
              harness.backend
                  .requestsFor(
                    '/v1/company/fault_inspections/task-ppr-active-72',
                    method: 'PATCH',
                  )
                  .length,
              1,
            );

            // Контракт бэкенда (`crud/fault_inspection.py:924`): прямой POST по
            // periodic_task_uuid шаблона ППР обязан получать 404.
            ServerFailureException? pprPostError;
            try {
              await harness.awaitAsync(
                tester,
                harness.dataProvider.api.sendScan(
                  Scan(
                    periodicTaskUuid: 'pt-ppr-orphan-72',
                    resultStatus: 'closed',
                    comment: 'Попытка прямого POST по шаблону ППР',
                  ),
                ),
              );
            } on ServerFailureException catch (e) {
              pprPostError = e;
            }
            expect(pprPostError, isNotNull);
            expect(pprPostError!.statusCode, 404);
            expect(pprPostError.message, 'Periodic task was not found');
          },
        );
      },
    );

    testWidgets(
      '7c. Сменный deadline_at отображается в поясе компании и обновляется в кэше и UI после syncTasks()',
      (tester) async {
        await E2EAppHarness.run(
          tester,
          configureBackend: (backend) {
            backend.companyTimezone = 'Europe/Moscow';
            backend.equipment = [
              FakeSampoBackend.equipmentJson(
                id: 73,
                uuid: 'eq-shift-73',
                name: 'Печь термическая ПТ-73',
                serialNumber: 'PT-73',
              ),
            ];
            final firstDeadline = DateTime.now()
                .toUtc()
                .add(const Duration(days: 2))
                .copyWith(hour: 15, minute: 0, second: 0, millisecond: 0, microsecond: 0);
            backend.tasks = [
              FakeSampoBackend.taskJson(
                uuid: 'task-shift-73',
                periodicTaskUuid: 'pt-shift-73',
                periodicTaskId: 730,
                title: 'Контроль температуры в смену',
                equipmentUuid: 'eq-shift-73',
                equipmentId: 73,
                equipmentName: 'Печь термическая ПТ-73',
                periodicityRule: 'custom',
                intervalValue: 4,
                intervalUnit: 'hours',
                deadlineAt: firstDeadline.toIso8601String(),
                nextDueAt: firstDeadline.toIso8601String(),
              ),
            ];
          },
          (harness) async {
            await harness.signInDirectly(tester);
            await harness.pumpApp(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));
            await harness.waitForNetworkIdle(tester);

            final initialDeadlineUtc = DateTime.parse(
              harness.backend.tasks.single['deadline_at'] as String,
            );
            final initialLocal = CompanyTime.of(initialDeadlineUtc);
            final expectedInitial =
                '${initialLocal.day.toString().padLeft(2, '0')}.'
                '${initialLocal.month.toString().padLeft(2, '0')}.'
                '${initialLocal.year} '
                '${initialLocal.hour.toString().padLeft(2, '0')}:'
                '${initialLocal.minute.toString().padLeft(2, '0')}';

            harness.router.push('/details/73');
            await harness.waitUntilFound(
              tester,
              find.byType(EquipmentDetailScreen),
            );
            await harness.waitUntilFound(tester, find.text('Каждые 4 ч'));
            await tester.tap(find.text('Каждые 4 ч'));
            await harness.waitUntilFound(
              tester,
              find.text('Контроль температуры в смену'),
            );
            await tester.tap(find.text('Контроль температуры в смену'));
            await harness.waitUntilFound(
              tester,
              find.byKey(const ValueKey('task_sheet_details')),
            );
            expect(find.text(expectedInitial), findsOneWidget);
            await tester.pump(const Duration(milliseconds: 400));
            await tester.tap(find.text(TaskCardStrings.close));
            await harness.waitUntilGone(
              tester,
              find.byKey(const ValueKey('task_sheet_details')),
            );

            // Сервер перевыдал/обновил сменный срок (+3 часа) и schedule_revision.
            final updatedDeadlineUtc =
                initialDeadlineUtc.add(const Duration(hours: 3));
            final updatedLocal = CompanyTime.of(updatedDeadlineUtc);
            final expectedUpdated =
                '${updatedLocal.day.toString().padLeft(2, '0')}.'
                '${updatedLocal.month.toString().padLeft(2, '0')}.'
                '${updatedLocal.year} '
                '${updatedLocal.hour.toString().padLeft(2, '0')}:'
                '${updatedLocal.minute.toString().padLeft(2, '0')}';

            harness.backend.tasks.single['deadline_at'] =
                updatedDeadlineUtc.toIso8601String();
            final pt = harness.backend.tasks.single['periodic_task']
                as Map<String, dynamic>;
            pt['next_due_at'] = updatedDeadlineUtc.toIso8601String();
            pt['schedule_revision'] = 1;

            final revBefore = harness.dataProvider.tasksRevision.value;
            await harness.awaitAsync(tester, harness.dataProvider.syncTasks());
            await harness.waitForNetworkIdle(tester);
            await harness.pumpFrames(tester, count: 3);

            expect(
              harness.dataProvider.tasksRevision.value,
              greaterThan(revBefore),
            );
            expect(
              harness.dataProvider.taskBox.get('task-shift-73')!.deadlineAt,
              updatedDeadlineUtc,
            );
            expect(
              harness.dataProvider.taskBox
                  .get('task-shift-73')!
                  .periodicTask!
                  .nextDueAt,
              updatedDeadlineUtc,
            );

            // Повторно открываем карточку задачи -> UI показывает новый срок смены.
            await tester.tap(find.text('Контроль температуры в смену'));
            await harness.waitUntilFound(
              tester,
              find.byKey(const ValueKey('task_sheet_details')),
            );
            expect(find.text(expectedUpdated), findsOneWidget);
            expect(find.text(expectedInitial), findsNothing);
          },
        );
      },
    );

    testWidgets(
      '7d. Обходчик без права ppr.view видит и закрывает выданную задачу ППР («Для ППР» выше «Каждые 8 часов» и custom)',
      (tester) async {
        await E2EAppHarness.run(
          tester,
          configureBackend: (backend) {
            backend.usersByUsername['walker1']!.permissions.remove(Perm.pprView);
            backend.equipment = [
              FakeSampoBackend.equipmentJson(
                id: 74,
                uuid: 'eq-ppr-no-view-74',
                name: 'Компрессор КП-74',
                serialNumber: 'KP-74',
              ),
            ];
            backend.tasks = [
              FakeSampoBackend.taskJson(
                uuid: 'task-2h-74',
                periodicTaskUuid: 'pt-2h-74',
                periodicTaskId: 740,
                title: 'Контроль давления каждые 2 часа',
                equipmentUuid: 'eq-ppr-no-view-74',
                equipmentId: 74,
                equipmentName: 'Компрессор КП-74',
                periodicityRule: 'custom',
                intervalValue: 2,
                intervalUnit: 'hours',
              ),
              FakeSampoBackend.taskJson(
                uuid: 'task-8h-74',
                periodicTaskUuid: 'pt-8h-74',
                periodicTaskId: 741,
                title: 'Проверка масла каждые 8 часов',
                equipmentUuid: 'eq-ppr-no-view-74',
                equipmentId: 74,
                equipmentName: 'Компрессор КП-74',
                periodicityRule: 'eight_hours',
              ),
              FakeSampoBackend.taskJson(
                uuid: 'task-ppr-no-view-74',
                periodicTaskUuid: 'pt-ppr-no-view-74',
                periodicTaskId: 742,
                title: 'Протяжка крепежа по ППР',
                equipmentUuid: 'eq-ppr-no-view-74',
                equipmentId: 74,
                equipmentName: 'Компрессор КП-74',
                periodicityRule: 'once',
                taskKind: 'ppr',
              ),
            ];
            backend.pprs = [
              FakeSampoBackend.pprJson(
                uuid: 'ppr-no-view-74',
                title: 'ППР без ppr.view',
                status: 'IN_PROGRESS',
                tasks: [
                  FakeSampoBackend.pprTaskJson(
                    periodicTaskUuid: 'pt-ppr-no-view-74',
                    title: 'Протяжка крепежа по ППР',
                    equipmentName: 'Компрессор КП-74',
                    inspectionUuid: 'task-ppr-no-view-74',
                    taskKind: 'ppr',
                    periodicityRule: 'once',
                  ),
                ],
              ),
            ];
          },
          (harness) async {
            await harness.signInDirectly(tester);
            await harness.pumpApp(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));
            await harness.waitForNetworkIdle(tester);

            // Раздел ППР скрыт и `/v1/company/ppr/` не запрашивался.
            expect(harness.dataProvider.activePprs, isEmpty);
            expect(
              harness.backend.requestsFor('/v1/company/ppr/', method: 'GET'),
              isEmpty,
            );
            expect(find.text('ППР'), findsNothing);

            // Но выданная задача ППР видна в оборудовании, и порядок групп
            // соблюдён: «Для ППР» < «Каждые 8 часов» < «Каждые 2 ч».
            harness.router.push('/details/74');
            await harness.waitUntilFound(
              tester,
              find.byType(EquipmentDetailScreen),
            );
            await harness.waitUntilFound(tester, find.text('Для ППР'));
            await harness.waitUntilFound(tester, find.text('Каждые 8 часов'));
            await harness.waitUntilFound(tester, find.text('Каждые 2 ч'));

            final pprY = tester.getTopLeft(find.text('Для ППР')).dy;
            final eightHoursY =
                tester.getTopLeft(find.text('Каждые 8 часов')).dy;
            final custom2hY = tester.getTopLeft(find.text('Каждые 2 ч')).dy;
            expect(pprY, lessThan(eightHoursY));
            expect(eightHoursY, lessThan(custom2hY));

            // Задача ППР выбирается в QRResultScreen и закрывается через PATCH.
            final machine = harness.dataProvider.inventoryRecords
                .firstWhere((e) => e.uuid == 'eq-ppr-no-view-74');
            harness.router.push('/qr_result', extra: machine);
            await harness.waitUntilFound(tester, find.byType(QRResultScreen));
            await tester.tap(find.text('Задачи'));
            await harness.waitUntilFound(tester, find.text('Для ППР'));
            await tester.pump(const Duration(milliseconds: 400));
            await tester.tap(find.text('Для ППР'));
            await harness.waitUntilFound(
              tester,
              find.text('Протяжка крепежа по ППР'),
            );
            await tester.tap(find.text('Протяжка крепежа по ППР'));
            await harness.pumpFrames(tester, count: 2);
            await tester.tap(find.widgetWithText(FilledButton, 'Выбрать'));
            await harness.waitUntilGone(
              tester,
              find.byType(EquipmentDetailScreen),
            );
            await tester.pump(const Duration(milliseconds: 400));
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
            await harness.awaitAsync(tester, harness.dataProvider.syncScans());
            await harness.waitForNetworkIdle(tester);

            expect(
              harness.backend
                  .requestsFor(
                    '/v1/company/fault_inspections/task-ppr-no-view-74',
                    method: 'PATCH',
                  )
                  .length,
              1,
            );
          },
        );
      },
    );
  });
}

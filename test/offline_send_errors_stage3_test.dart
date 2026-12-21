import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/settings.dart';
import 'package:qr_scan_industry/src/data/data_provider.dart';
import 'package:qr_scan_industry/src/http/api.dart';
import 'package:qr_scan_industry/src/model/access_profile.dart';
import 'package:qr_scan_industry/src/model/pending_repair.dart';
import 'package:qr_scan_industry/src/model/pending_repair_update.dart';
import 'package:qr_scan_industry/src/model/repair.dart';
import 'package:qr_scan_industry/src/model/repair_conflict.dart';
import 'package:qr_scan_industry/src/model/scan.dart';
import 'package:qr_scan_industry/src/model/spare_part.dart';
import 'package:qr_scan_industry/src/model/usage_update.dart';
import 'package:qr_scan_industry/src/model/user.dart';
import 'package:qr_scan_industry/src/qr/scan_error_messages.dart';
import 'package:qr_scan_industry/src/qr/usage_conflict_screen.dart';
import 'package:qr_scan_industry/src/repairs/repair_conflict_screen.dart';
import 'package:qr_scan_industry/src/repairs/repair_error_messages.dart';
import 'package:qr_scan_industry/src/widgets/app_svg_icon.dart';
import 'package:qr_scan_industry/src/widgets/spare_part_consumption.dart';
import 'package:qr_scan_industry/strings.dart';

import 'support/test_data_provider.dart';

void main() {
  const owner = 'user-stage3';

  setUpAll(() {
    dotenv.testLoad(fileInput: 'API_ENDPOINT=$testServer\n');
    Hive.registerAdapter(UserAdapter(), override: true);
    Hive.registerAdapter(ScanAdapter(), override: true);
    Hive.registerAdapter(UsageUpdateAdapter(), override: true);
    Hive.registerAdapter(SparePartAdapter(), override: true);
    Hive.registerAdapter(RepairAdapter(), override: true);
    Hive.registerAdapter(RepairConsumptionAdapter(), override: true);
    Hive.registerAdapter(RepairPhotoAdapter(), override: true);
    Hive.registerAdapter(RepairNormItemAdapter(), override: true);
    Hive.registerAdapter(PendingRepairAdapter(), override: true);
    Hive.registerAdapter(PendingRepairUpdateAdapter(), override: true);
  });

  group('Этап 3 — офлайн-резерв ЗИП и классификация прав / наработки', () {
    late Directory dir;
    var providerOpened = false;

    setUp(() async {
      providerOpened = false;
      dir = await Directory.systemTemp.createTemp('stage3_test_');
      Hive.init(dir.path);
      API.baseUrl = testServer;
      API.simulateOffline = true;
      API.markServerUnreachable();
    });

    tearDown(() async {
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

    Future<DataProvider> openProvider({
      List<SparePart> spareParts = const [],
      AccessProfile? accessProfile,
    }) async {
      final user = User(username: 'walker', role: 'walker')
        ..uuid = owner
        ..JWTToken = 'jwt-$owner';
      final userBox = await Hive.openBox<User>('users');
      await userBox.put('auth_user', user);
      if (spareParts.isNotEmpty) {
        final spBox = await Hive.openBox<SparePart>('spare_parts');
        for (final part in spareParts) {
          await spBox.put(part.uuid, part);
        }
      }
      final provider = await testDataProvider();
      GlobalState.dataProvider = provider;
      Settings.dataProvider = provider;
      providerOpened = true;
      GlobalState.authUser = user;
      if (accessProfile != null) {
        provider.accessProfile.value = accessProfile;
      }
      return provider;
    }

    test(
        'queuedSparePartReservations и consumptionShortages учитывают '
        'офлайн-очередь, дедуплицируют pending и игнорируют чужие/доработки/отклонённые',
        () async {
      final dp = await openProvider(
        spareParts: [
          SparePart(
            uuid: 'sp-1',
            name: 'Фильтр масляный',
            unitName: 'шт',
            quantity: 5,
          ),
        ],
      );

      // 1. Первичный осмотр в scanBox: резервирует 2 шт
      final s1 = Scan(
        resultStatus: 'closed',
        taskUuid: 'task-1',
        equipmentUuid: 'eq-1',
        actualConsumptions: jsonEncode([
          {'spare_part_uuid': 'sp-1', 'quantity': 2},
        ]),
        storageKey: 'event:s1',
        ownerUuid: owner,
        ownerServer: API.baseUrl,
      );
      await dp.scanBox.put(s1.key(), s1);
      // Дубль того же ключа на стыке перекладки в scanPendingBox — не должен удваиваться!
      await dp.scanPendingBox.put(s1.key(), s1);

      // 2. Второй первичный осмотр в scanPendingBox: резервирует ещё 1 шт (итого 3 шт)
      final s2 = Scan(
        resultStatus: 'closed',
        taskUuid: 'task-2',
        equipmentUuid: 'eq-2',
        actualConsumptions: jsonEncode([
          {'spare_part_uuid': 'sp-1', 'quantity': 1},
        ]),
        storageKey: 'event:s2',
        ownerUuid: owner,
        ownerServer: API.baseUrl,
      );
      await dp.scanPendingBox.put(s2.key(), s2);

      // 3. Отклонённый осмотр — НЕ резервирует
      final rejected = Scan(
        resultStatus: 'closed',
        taskUuid: 'task-3',
        equipmentUuid: 'eq-3',
        actualConsumptions: jsonEncode([
          {'spare_part_uuid': 'sp-1', 'quantity': 10},
        ]),
        lastError: 'Недостаточно ЗИП',
        storageKey: 'event:s3',
        ownerUuid: owner,
        ownerServer: API.baseUrl,
      );
      await dp.scanBox.put(rejected.key(), rejected);

      // 4. Доработка (isRework == true) — НЕ резервирует повторно
      final rework = Scan(
        resultStatus: 'closed',
        taskUuid: 'task-4',
        equipmentUuid: 'eq-4',
        reviewRevision: 2,
        actualConsumptions: jsonEncode([
          {'spare_part_uuid': 'sp-1', 'quantity': 10},
        ]),
        storageKey: 'event:s4',
        ownerUuid: owner,
        ownerServer: API.baseUrl,
      );
      await dp.scanBox.put(rework.key(), rework);

      // 5. Чужой осмотр — НЕ резервирует
      final foreign = Scan(
        resultStatus: 'closed',
        taskUuid: 'task-5',
        equipmentUuid: 'eq-5',
        actualConsumptions: jsonEncode([
          {'spare_part_uuid': 'sp-1', 'quantity': 10},
        ]),
        storageKey: 'event:s5',
        ownerUuid: 'other-user',
        ownerServer: API.baseUrl,
      );
      await dp.scanBox.put(foreign.key(), foreign);

      expect(dp.queuedSparePartReservations(), {'sp-1': 3.0});

      // На складе 5, в очереди 3 -> свободно 2. Запрос 2 шт проходит без нехватки.
      expect(
        consumptionShortages([
          const ConsumptionLine(
            sparePartUuid: 'sp-1',
            sparePartName: 'Фильтр масляный',
            unitName: 'шт',
            quantity: 2,
          ),
        ]),
        isEmpty,
      );

      // Запрос 3 шт даёт нехватку: доступно 2, в очереди 3.
      final shortages = consumptionShortages([
        const ConsumptionLine(
          sparePartUuid: 'sp-1',
          sparePartName: 'Фильтр масляный',
          unitName: 'шт',
          quantity: 3,
        ),
      ]);
      expect(shortages.length, 1);
      expect(shortages.single.available, 2.0);
      expect(shortages.single.queuedReserved, 3.0);
      expect(shortages.single.hasQueuedReservation, isTrue);
      expect(shortages.single.availableLabel, '2 шт');
      expect(shortages.single.queuedReservedLabel, '3 шт');
    });

    testWidgets(
        'SparePartConsumptionSection показывает предупреждение с учётом очереди',
        (tester) async {
      final dp = (await tester.runAsync(() => openProvider(
            spareParts: [
              SparePart(
                uuid: 'sp-1',
                name: 'Фильтр масляный',
                unitName: 'шт',
                quantity: 5,
              ),
            ],
          )))!;

      final queuedScan = Scan(
        resultStatus: 'closed',
        taskUuid: 'task-1',
        equipmentUuid: 'eq-1',
        actualConsumptions: jsonEncode([
          {'spare_part_uuid': 'sp-1', 'quantity': 3},
        ]),
        storageKey: 'event:ui-q1',
        ownerUuid: owner,
        ownerServer: API.baseUrl,
      );
      await tester.runAsync(() => dp.scanBox.put(queuedScan.key(), queuedScan));

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: SparePartConsumptionSection(
                lines: const [
                  ConsumptionLine(
                    sparePartUuid: 'sp-1',
                    sparePartName: 'Фильтр масляный',
                    unitName: 'шт',
                    quantity: 3,
                  ),
                ],
                editable: true,
                hasNorm: false,
                canFillFromNorm: false,
                onAdd: () {},
                onFillFromNorm: () {},
                onChangeQuantity: (_, __) {},
                onSetQuantity: (_, __) {},
                onRemove: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.text(RepairCardStrings.shortageWithQueued('2 шт', '3 шт')),
        findsOneWidget,
      );
    });

    testWidgets(
        'Кнопки «Добавить позицию» и «Уменьшить до остатка» выровнены по одной вертикальной оси и линии текста',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: SparePartConsumptionSection(
                lines: const [],
                editable: true,
                hasNorm: false,
                canFillFromNorm: false,
                showStockWarnings: false,
                onAdd: () {},
                onFillFromNorm: () {},
                onChangeQuantity: (_, __) {},
                onSetQuantity: (_, __) {},
                onRemove: (_) {},
                secondaryAction: ConsumptionSecondaryAction(
                  icon: Icons.south_rounded,
                  iconAsset: AppSvgIcon.arrowDownFromLine,
                  iconSize: 16,
                  label: ScanConflictStrings.reduceToAvailable,
                  below: true,
                  onPressed: () {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final addIconCenter =
          tester.getCenter(find.byIcon(Icons.add_rounded)).dx;
      final reduceIconCenter = tester.getCenter(find.byType(AppSvgIcon)).dx;
      final addLabelLeft =
          tester.getTopLeft(find.text(RepairCardStrings.addPosition)).dx;
      final reduceLabelLeft = tester
          .getTopLeft(find.text(ScanConflictStrings.reduceToAvailable))
          .dx;

      expect(reduceIconCenter, addIconCenter);
      expect(reduceLabelLeft, addLabelLeft);
    });

    testWidgets(
        'consumptionsBlocked ставит RepairConflictKind.noRights, корректно '
        'отображается на RepairConflictScreen и снимается при возврате прав',
        (tester) async {
      tester.view.physicalSize = const Size(420, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final dp = (await tester.runAsync(() async {
        API.simulateOffline = false;
        API.retryConnectionNow();
        return openProvider(
          accessProfile: const AccessProfile(
            permissions: {Perm.repairExecute, Perm.repairCreate},
            role: AccessRef(id: 1, uuid: 'role-1', name: 'Обходчик'),
            roleActive: true,
            companyId: 'comp-1',
            accessVersion: 'v1',
          ),
        );
      }))!;

      final update = PendingRepairUpdate(
        repairUuid: 'rep-nr-1',
        repairId: 15,
        equipmentName: 'Компрессор К-1',
        baseStatus: 'open',
        createdAt: DateTime.utc(2026, 12, 20, 10),
        comment: 'Заменён ремень',
        consumptions: [
          RepairConsumption(
            sparePartUuid: 'sp-1',
            sparePartName: 'Ремень А-1000',
            quantity: 1,
          ),
        ],
        submitForReview: false,
        ownerUuid: owner,
        ownerServer: API.baseUrl,
      );
      final draft = PendingRepair(
        localId: 'draft-nr-1',
        equipmentUuid: 'eq-1',
        equipmentName: 'Насос Н-1',
        startedAt: DateTime.utc(2026, 12, 20, 9),
        createdAt: DateTime.utc(2026, 12, 20, 9),
        serverUuid: 'rep-srv-1',
        comment: 'Ремонт',
        consumptions: [
          RepairConsumption(
            sparePartUuid: 'sp-1',
            sparePartName: 'Ремень А-1000',
            quantity: 1,
          ),
        ],
        ownerUuid: owner,
        ownerServer: API.baseUrl,
      );

      await tester.runAsync(() async {
        await dp.pendingRepairUpdateBox.put(dp.updateKeyOf(update), update);
        await dp.pendingRepairBox.put(draft.localId, draft);
        await dp.syncPendingRepairUpdatesFresh();
        await dp.syncPendingRepairsFresh();
      });

      final rejectedUpdate = dp.pendingRepairUpdateBox.get(dp.updateKeyOf(update))!;
      expect(rejectedUpdate.isRejected, isTrue);
      expect(rejectedUpdate.kind, RepairConflictKind.noRights);
      expect(rejectedUpdate.lastError, repairNoRightsMessage);

      final rejectedDraft = dp.pendingRepairBox.get(draft.localId)!;
      expect(rejectedDraft.isRejected, isTrue);
      expect(rejectedDraft.kind, RepairConflictKind.noRights);
      expect(rejectedDraft.lastError, repairNoRightsMessage);

      await tester.pumpWidget(
        MaterialApp(home: RepairConflictScreen.update(rejectedUpdate)),
      );
      await tester.pumpAndSettle();

      expect(find.text('Нет прав на это действие с ремонтом'), findsOneWidget);
      expect(find.textContaining('когда администратор вернёт доступ'), findsOneWidget);

      // При возврате прав retryNoRightsRejections снимает отказ с обеих записей
      final cleared = (await tester.runAsync(() => dp.retryNoRightsRejections()))!;
      expect(cleared, 2);
      expect(
        dp.pendingRepairUpdateBox.get(dp.updateKeyOf(update))!.isRejected,
        isFalse,
      );
      expect(dp.pendingRepairBox.get(draft.localId)!.isRejected, isFalse);
    });

    testWidgets(
        'удалённый параметр наработки считается финальным отказом и скрывает '
        'кнопку повтора на UsageConflictScreen', (tester) async {
      tester.view.physicalSize = const Size(420, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      expect(
        isFinalUsageRefusalReason(
          'Usage parameter up-1 was not found for inspection equipment',
        ),
        isTrue,
      );
      expect(
        isFinalUsageRefusalReason(
          'Параметр наработки не найден у этого оборудования — возможно, его удалили.',
        ),
        isTrue,
      );

      final dp = (await tester.runAsync(() => openProvider()))!;
      final usage = UsageUpdate(
        equipmentUuid: 'eq-1',
        usageParameterUuid: 'up-deleted',
        usageParameterValue: 150,
        lastError:
            'Параметр наработки не найден у этого оборудования — возможно, его удалили.',
        ownerUuid: owner,
        ownerServer: API.baseUrl,
      );
      await tester.runAsync(() => dp.scanUsageBox.put(usage.key(), usage));

      await tester.pumpWidget(MaterialApp(home: UsageConflictScreen(usage: usage)));
      await tester.pumpAndSettle();

      expect(find.textContaining('счётчик удалён у оборудования'), findsOneWidget);
      expect(find.text(RejectedQueueStrings.usageRetryAction), findsNothing);
      expect(find.text(RejectedQueueStrings.usageDeleteAction), findsOneWidget);
    });
  });
}

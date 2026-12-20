import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hive_ce/hive.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/settings.dart';
import 'package:qr_scan_industry/src/data/data_provider.dart';
import 'package:qr_scan_industry/src/data/repair_photo_files.dart';
import 'package:qr_scan_industry/src/exceptions/app_exceptions.dart';
import 'package:qr_scan_industry/src/http/api.dart';
import 'package:qr_scan_industry/src/model/pending_repair.dart';
import 'package:qr_scan_industry/src/model/pending_repair_update.dart';
import 'package:qr_scan_industry/src/model/repair.dart';
import 'package:qr_scan_industry/src/model/repair_conflict.dart';
import 'package:qr_scan_industry/src/repairs/repair_detail_screen.dart';
import 'package:qr_scan_industry/src/repairs/repair_error_messages.dart';
import 'package:qr_scan_industry/strings.dart';

import 'support/test_data_provider.dart';

const String _tinyPngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';

String _writeTempPhoto(Directory dir, String name) {
  final file = File('${dir.path}/$name');
  file.writeAsBytesSync(base64Decode(_tinyPngBase64));
  return file.path;
}

void main() {
  group('RepairConflictKind.permanent и сообщения об ошибках', () {
    test('permanent — окончательный отказ и стабильно читается по коду', () {
      expect(RepairConflictKind.permanent.isFinal, isTrue);
      expect(
        RepairConflictKind.fromCode('permanent'),
        RepairConflictKind.permanent,
      );
    });

    test('classifyDraftRejection помечает конфликты ключей как permanent', () {
      final cases = <Object>[
        ServerFailureException(
          409,
          'conflict',
          errorCode: idempotencyKeyConflictCode,
        ),
        Exception('Idempotency-Key was already used with a different request'),
        Exception('Repair created with this Idempotency-Key was deleted'),
      ];
      for (final error in cases) {
        final classified = classifyDraftRejection(error);
        expect(classified.kind, RepairConflictKind.permanent, reason: '$error');
        expect(classified.kind.isFinal, isTrue, reason: '$error');
      }
    });

    test('resolveDraftConflictKind узнаёт прежние записи без conflictKind', () {
      final legacyDraft = PendingRepair(
        localId: 'draft-legacy',
        equipmentUuid: 'eq-1',
        equipmentName: 'Насос Н-1',
        startedAt: DateTime.utc(2026, 12, 20, 10),
        createdAt: DateTime.utc(2026, 12, 20, 10),
        lastError: repairCreatedByKeyDeletedMessage,
        conflictKind: null,
      );
      expect(
        resolveDraftConflictKind(legacyDraft),
        RepairConflictKind.permanent,
      );
    });

    test('repairErrorMessage переводит insufficient_stock без правки Hive', () {
      expect(
        repairErrorMessage(InsufficientStockException('short', const [])),
        repairInsufficientStockMessage,
      );
      expect(
        repairErrorMessage(
          ServerFailureException(
            409,
            'Insufficient spare parts in warehouses',
            errorCode: 'insufficient_stock',
          ),
        ),
        repairInsufficientStockMessage,
      );
      expect(
        repairErrorMessage(
          Exception('Insufficient spare parts in warehouses'),
        ),
        repairInsufficientStockMessage,
      );
    });

    test('repairNotOpenMessage(under_review) согласован с кнопкой повтора', () {
      final msg = repairNotOpenMessage('under_review');
      expect(msg, contains('на рассмотрении'));
      expect(msg, contains('повторите отправку'));
    });
  });

  group('RepairDetailScreen — выход из тупиков Этапа 3', () {
    late Directory dir;

    setUpAll(() {
      Hive.registerAdapter(RepairAdapter(), override: true);
      Hive.registerAdapter(RepairConsumptionAdapter(), override: true);
      Hive.registerAdapter(RepairPhotoAdapter(), override: true);
      Hive.registerAdapter(RepairNormItemAdapter(), override: true);
      Hive.registerAdapter(PendingRepairAdapter(), override: true);
      Hive.registerAdapter(PendingRepairUpdateAdapter(), override: true);
    });

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('repair_stage3');
      RepairPhotoFiles.dirOverrideForTest = dir;
      Hive.init(dir.path);
      API.simulateOffline = true;
      await signInBeforeProvider();
    });

    tearDown(() async {
      API.simulateOffline = false;
      RepairPhotoFiles.dirOverrideForTest = null;
      PaintingBinding.instance.imageCache.clear();
      await Hive.close();
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    });

    testWidgets(
      'окончательный отказ (permanent) на черновике скрывает кнопку «Повторить отправку»',
      (tester) async {
        tester.view.physicalSize = const Size(420, 1400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final draft = PendingRepair(
          localId: 'draft-perm',
          equipmentUuid: 'eq-1',
          equipmentName: 'Пресс П-10',
          startedAt: DateTime.utc(2026, 12, 20, 9),
          createdAt: DateTime.utc(2026, 12, 20, 9),
          lastError: repairDraftKeyConflictMessage,
          conflictKind: RepairConflictKind.permanent.code,
          ownerUuid: testOwner,
          ownerServer: testServer,
        );

        final dp = (await tester.runAsync(() async {
          await Hive.openBox<String>('strings', bytes: Uint8List(0));
          await Hive.openBox<String>('account_state', bytes: Uint8List(0));
          final box = await Hive.openBox<PendingRepair>(
            'pending_repairs',
            bytes: Uint8List(0),
          );
          await box.put(draft.localId, draft);
          return testDataProvider();
        }))!;
        GlobalState.dataProvider = dp;
        Settings.dataProvider = dp;

        await tester.pumpWidget(
          MaterialApp(
            home: RepairDetailScreen(
              repairUuid: '',
              draftLocalId: draft.localId,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text(repairDraftKeyConflictMessage), findsOneWidget);
        expect(find.text(ConflictStrings.retry), findsNothing);
        expect(find.text(RepairCardStrings.deleteDraft), findsOneWidget);
      },
    );

    testWidgets(
      'отправленный черновик с photoErrors поднимает «Вернуть в редактирование» и разблокирует форму',
      (tester) async {
        tester.view.physicalSize = const Size(420, 1400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final photoPath = _writeTempPhoto(dir, 'draft_bad.png');
        final draft = PendingRepair(
          localId: 'draft-photo-err',
          equipmentUuid: 'eq-1',
          equipmentName: 'Компрессор К-2',
          startedAt: DateTime.utc(2026, 12, 20, 9),
          createdAt: DateTime.utc(2026, 12, 20, 9),
          submitForReview: true,
          photoPaths: [photoPath],
          photoErrors: {
            photoPath: 'Фото больше 10 МБ',
          },
          lastError: 'Фото больше 10 МБ',
          conflictKind: RepairConflictKind.photosRejected.code,
          ownerUuid: testOwner,
          ownerServer: testServer,
        );

        final dp = (await tester.runAsync(() async {
          await Hive.openBox<String>('strings', bytes: Uint8List(0));
          await Hive.openBox<String>('account_state', bytes: Uint8List(0));
          final box = await Hive.openBox<PendingRepair>(
            'pending_repairs',
            bytes: Uint8List(0),
          );
          await box.put(draft.localId, draft);
          return testDataProvider();
        }))!;
        GlobalState.dataProvider = dp;
        Settings.dataProvider = dp;

        await tester.pumpWidget(
          MaterialApp(
            home: RepairDetailScreen(
              repairUuid: '',
              draftLocalId: draft.localId,
            ),
          ),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump(const Duration(milliseconds: 100));

        // Главная кнопка — «Вернуть в редактирование», без дубля «Отменить отправку».
        final returnBtn = find.text(RepairCardStrings.returnToEditing);
        expect(returnBtn, findsOneWidget);
        expect(find.text(RepairCardStrings.cancelSubmit), findsNothing);

        await tester.tap(returnBtn);
        for (var i = 0; i < 20; i++) {
          await tester.pump();
          if (dp.pendingRepairBox.get(draft.localId)?.submitForReview ==
              false) {
            break;
          }
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
        }
        await tester.pump(const Duration(milliseconds: 100));

        // Черновик остался в боксе, но submitForReview снят — форма разблокирована.
        final updated = dp.pendingRepairBox.get(draft.localId);
        expect(updated, isNotNull);
        expect(updated!.submitForReview, isFalse);
        expect(updated.photoErrors, isNotEmpty);
        expect(find.text(RepairCardStrings.returnToEditing), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets(
      '412 changedOnServer + локальные фото в офлайне предлагает удалить правку вместе с фото',
      (tester) async {
        tester.view.physicalSize = const Size(420, 1400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        const repairUuid = 'rep-412-offline';
        final repair = Repair(
          id: 77,
          uuid: repairUuid,
          status: 'open',
          equipmentUuid: 'eq-1',
          equipmentName: 'Станок ЧПУ-3',
          createdAt: DateTime.utc(2026, 12, 20, 8),
          startedAt: DateTime.utc(2026, 12, 20, 8),
          comment: 'Серверный комментарий',
          detailsLoaded: true,
        );
        final localPhotoPath = _writeTempPhoto(dir, 'local_412.png');
        final update = PendingRepairUpdate(
          repairUuid: repairUuid,
          repairId: 77,
          equipmentName: 'Станок ЧПУ-3',
          baseStatus: 'open',
          createdAt: DateTime.utc(2026, 12, 20, 10),
          comment: 'Моя офлайн-правка',
          photoPaths: [localPhotoPath],
          lastError: RepairCardStrings.changedOnServerReason,
          conflictKind: RepairConflictKind.changedOnServer.code,
          serverEtag: '"etag-2"',
          serverState: jsonEncode({
            'status': 'open',
            'comment': 'Правка администратора',
          }),
          ownerUuid: testOwner,
          ownerServer: testServer,
        );

        final dp = (await tester.runAsync(() async {
          await Hive.openBox<String>('strings', bytes: Uint8List(0));
          await Hive.openBox<String>('account_state', bytes: Uint8List(0));
          final repairsBox =
              await Hive.openBox<Repair>('repairs', bytes: Uint8List(0));
          await repairsBox.put(repair.uuid, repair);
          final updatesBox = await Hive.openBox<PendingRepairUpdate>(
            'pending_repair_updates',
            bytes: Uint8List(0),
          );
          await updatesBox.put(
            pendingRepairUpdateKey(repairUuid, testOwner, testServer),
            update,
          );
          return testDataProvider();
        }))!;
        GlobalState.dataProvider = dp;
        Settings.dataProvider = dp;

        final router = GoRouter(
          initialLocation: '/repairs/$repairUuid',
          routes: [
            GoRoute(
              path: '/repairs/:uuid',
              builder: (_, __) => RepairDetailScreen(
                repairUuid: repairUuid,
                initial: repair,
              ),
            ),
          ],
        );
        addTearDown(router.dispose);

        await tester.pumpWidget(MaterialApp.router(routerConfig: router));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump(const Duration(milliseconds: 100));

        // Нажимаем «Отменить мою правку» без связи.
        final discardBtn = find.text(RepairCardStrings.discardMine);
        expect(discardBtn, findsOneWidget);
        await tester.tap(discardBtn);
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 200));

        // Вместо тупикового снекбара открыт диалог с выбором «Удалить правку и фото».
        expect(
          find.text(RepairCardStrings.discardOfflinePhotosTitle),
          findsOneWidget,
        );
        expect(
          find.text(RepairCardStrings.discardWaitConnection),
          findsOneWidget,
        );

        await tester.tap(find.text(RepairCardStrings.discardDeleteAllConfirm));
        for (var i = 0; i < 20; i++) {
          await tester.pump();
          if (dp.pendingUpdateFor(repairUuid) == null) break;
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
        }
        await tester.pump(const Duration(milliseconds: 100));

        expect(dp.pendingUpdateFor(repairUuid), isNull);
        expect(dp.rejectedRepairsCount.value, 0);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  });
}

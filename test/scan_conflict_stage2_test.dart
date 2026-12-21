import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/settings.dart';
import 'package:qr_scan_industry/src/data/data_provider.dart';
import 'package:qr_scan_industry/src/http/api.dart';
import 'package:qr_scan_industry/src/model/scan.dart';
import 'package:qr_scan_industry/src/model/spare_part.dart';
import 'package:qr_scan_industry/src/qr/scan_conflict_screen.dart';
import 'package:qr_scan_industry/strings.dart';

import 'support/test_data_provider.dart';

// Валидный 1×1 PNG в base64 для тестов с фотографией.
const String _tinyPngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';

void main() {
  late Directory dir;

  setUpAll(() {
    Hive.registerAdapter(ScanAdapter(), override: true);
    Hive.registerAdapter(SparePartAdapter(), override: true);
  });

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('scan_conflict_stage2');
    Hive.init(dir.path);
    API.simulateOffline = true;
    await signInBeforeProvider();
  });

  tearDown(() async {
    API.simulateOffline = false;
    await Hive.close();
    await dir.delete(recursive: true);
  });

  test(
    'Scan.withoutFiles фиксирует storageKey для старых записей без него и не плодит дубликаты в scanBox',
    () async {
      final original = Scan(
        equipmentUuid: 'eq-1',
        equipmentName: 'Компрессор К-1',
        resultStatus: 'closed',
        comment: 'Течь масла',
        files: const [_tinyPngBase64],
        lastError: ScanQueueStrings.errorPhotoTooLarge,
        ownerUuid: testOwner,
        ownerServer: testServer,
        // Явно без storageKey — имитируем запись прошлой версии.
        storageKey: null,
      );
      final oldKey = original.key();
      final stripped = original.withoutFiles();

      expect(stripped.files, isNull);
      expect(stripped.storageKey, oldKey);
      expect(stripped.key(), oldKey);

      final scanBox = await Hive.openBox<Scan>('scans');
      await scanBox.put(oldKey, original);
      final dp = await testDataProvider();
      GlobalState.dataProvider = dp;
      Settings.dataProvider = dp;

      final outcome = await dp.resendScanWithoutFiles(oldKey);
      // Офлайн-режим: `_moveScan` переносит запись под тем же `oldKey` без
      // дубликата в `scanBox` + `scanPendingBox`.
      expect(outcome, ScanRetryOutcome.deferred);
      expect(dp.scanBox.length + dp.scanPendingBox.length, 1);
      final stored = dp.scanBox.get(oldKey) ?? dp.scanPendingBox.get(oldKey);
      expect(stored, isNotNull);
      expect(stored!.files, isNull);
      expect(stored.isRejected, isFalse);
      expect(stored.key(), oldKey);
    },
  );

  Future<void> pumpConflict(
    WidgetTester tester,
    Scan scan, {
    List<SparePart> spareParts = const [],
  }) async {
    final dp = (await tester.runAsync(() async {
      final scanBox = await Hive.openBox<Scan>('scans');
      await scanBox.put(scan.key(), scan);
      if (spareParts.isNotEmpty) {
        final spBox = await Hive.openBox<SparePart>('spare_parts');
        for (final part in spareParts) {
          await spBox.put(part.uuid, part);
        }
      }
      return testDataProvider();
    }))!;
    GlobalState.dataProvider = dp;
    Settings.dataProvider = dp;

    await tester.pumpWidget(MaterialApp(home: ScanConflictScreen(scan: scan)));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'окончательные отказы (errorReworkOutdated, errorKeyConflict, повторный отказ по компоненту) не показывают кнопку повтора',
    (tester) async {
      final finalCases = <(String, Scan, String)>[
        (
          'errorReworkOutdated',
          Scan(
            equipmentUuid: 'eq-1',
            equipmentName: 'Агрегат 1',
            taskUuid: 'task-1',
            resultStatus: 'done',
            comment: 'Сделано',
            lastError: ScanQueueStrings.errorReworkOutdated,
            ownerUuid: testOwner,
            ownerServer: testServer,
          ),
          ScanConflictStrings.reworkOutdatedHint,
        ),
        (
          'errorKeyConflict',
          Scan(
            equipmentUuid: 'eq-1',
            equipmentName: 'Агрегат 2',
            resultStatus: 'closed',
            comment: 'Сделано',
            lastError: ScanQueueStrings.errorKeyConflict,
            ownerUuid: testOwner,
            ownerServer: testServer,
          ),
          ScanConflictStrings.keyConflictHint,
        ),
        (
          'repeated inactive_component after resetComponent',
          Scan(
            equipmentUuid: 'eq-1',
            equipmentName: 'Агрегат 3',
            taskUuid: 'task-3',
            reviewRevision: 2,
            resetComponent: true,
            componentUuid: null,
            resultStatus: 'done',
            comment: 'Доработка',
            lastError: InspectionComponentStrings.inactive,
            ownerUuid: testOwner,
            ownerServer: testServer,
          ),
          ScanConflictStrings.componentRefusedFinalHint,
        ),
      ];

      for (final (label, scan, expectedHint) in finalCases) {
        await pumpConflict(tester, scan);
        expect(find.text(ScanConflictStrings.retry), findsNothing,
            reason: label);
        expect(find.text(ScanConflictStrings.sendWithoutFiles), findsNothing,
            reason: label);
        expect(find.text(expectedHint), findsOneWidget, reason: label);
        expect(find.text(ScanConflictStrings.delete), findsOneWidget,
            reason: label);
      }
    },
  );

  testWidgets(
    'File exceeds 10 MB: при наличии комментария показывает «Отправить без фото», без других данных — окончательный отказ',
    (tester) async {
      final withComment = Scan(
        equipmentUuid: 'eq-1',
        equipmentName: 'Станок С-1',
        resultStatus: 'closed',
        comment: 'Проверено, всё в норме',
        files: const [_tinyPngBase64],
        lastError: ScanQueueStrings.errorPhotoTooLarge,
        ownerUuid: testOwner,
        ownerServer: testServer,
      );
      await pumpConflict(tester, withComment);

      expect(find.text(ScanConflictStrings.sendWithoutFiles), findsOneWidget);
      expect(find.text(ScanConflictStrings.retry), findsNothing);
      expect(
        find.text(ScanConflictStrings.photoTooLargeWithDataHint),
        findsOneWidget,
      );

      // Только фото без других данных — окончательный отказ, кнопки отправки нет.
      final photoOnly = Scan(
        equipmentUuid: 'eq-2',
        equipmentName: 'Станок С-2',
        resultStatus: 'closed',
        comment: '',
        files: const [_tinyPngBase64],
        lastError: ScanQueueStrings.errorPhotoTooLarge,
        ownerUuid: testOwner,
        ownerServer: testServer,
      );
      await pumpConflict(tester, photoOnly);

      expect(find.text(ScanConflictStrings.sendWithoutFiles), findsNothing);
      expect(find.text(ScanConflictStrings.retry), findsNothing);
      expect(
        find.text(ScanConflictStrings.photoTooLargeFinalHint),
        findsOneWidget,
      );
      expect(find.text(ScanConflictStrings.delete), findsOneWidget);
    },
  );

  testWidgets(
    '«Отправить без наработки» доступна при пользовательском комментарии, но не при автокомментарии «Наработка: …»',
    (tester) async {
      const usageJson =
          '[{"usage_parameter_uuid":"u-1","current_value":"10.00"}]';
      const usageError =
          'Наработка меньше текущей, а уменьшать её запрещено. Удалите запись и '
          'внесите верное показание при следующем сканировании.';

      final withUserComment = Scan(
        equipmentUuid: 'eq-1',
        equipmentName: 'Насос Н-1',
        resultStatus: 'closed',
        comment: 'Есть шум в подшипнике',
        usageUpdates: usageJson,
        lastError: usageError,
        ownerUuid: testOwner,
        ownerServer: testServer,
      );
      await pumpConflict(tester, withUserComment);
      expect(find.text(ScanConflictStrings.sendWithoutUsage), findsOneWidget);

      final autoUsageOnly = Scan(
        equipmentUuid: 'eq-2',
        equipmentName: 'Насос Н-2',
        resultStatus: 'closed',
        comment: 'Наработка: 10 м/ч',
        usageUpdates: usageJson,
        lastError: usageError,
        ownerUuid: testOwner,
        ownerServer: testServer,
      );
      await pumpConflict(tester, autoUsageOnly);
      expect(find.text(ScanConflictStrings.sendWithoutUsage), findsNothing);
    },
  );

  testWidgets(
    'после уменьшения расхода ЗИП до остатка показывается подсказка «Отправить исправленное», а не genericHint',
    (tester) async {
      tester.view.physicalSize = const Size(420, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final scan = Scan(
        equipmentUuid: 'eq-1',
        equipmentName: 'Конвейер КЛ-800',
        taskUuid: 'task-1',
        taskTitle: 'Замена болтов',
        resultStatus: 'done',
        comment: 'Заменено',
        actualConsumptions: jsonEncode([
          {'spare_part_uuid': 'sp-1', 'quantity': 5.0},
        ]),
        consumptionNames: jsonEncode({'sp-1': 'Болт М12'}),
        lastError: ScanQueueStrings.errorInsufficientStock,
        lastShortages: jsonEncode([
          {
            'spare_part_uuid': 'sp-1',
            'spare_part_name': 'Болт М12',
            'required': 5.0,
            'available': 2.0,
          },
        ]),
        ownerUuid: testOwner,
        ownerServer: testServer,
      );
      await pumpConflict(tester, scan);

      await tester.tap(find.text(ScanConflictStrings.reduceToAvailable));
      await tester.pumpAndSettle();

      expect(find.text(ScanConflictStrings.stockFixedHint), findsOneWidget);
      expect(find.text(ScanConflictStrings.genericHint), findsNothing);
      expect(find.text(ScanConflictStrings.retryEdited), findsOneWidget);
    },
  );

  testWidgets(
    'тап по фото на ScanConflictScreen открывает нижнюю карточку просмотра как в «Задачах»',
    (tester) async {
      tester.view.physicalSize = const Size(420, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      const pngB64 =
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==';
      final scan = Scan(
        equipmentUuid: 'eq-1',
        equipmentName: 'Конвейер КЛ-800',
        taskUuid: 'task-photo-sheet',
        taskTitle: 'Осмотр с фото',
        resultStatus: 'done',
        comment: 'Проверено',
        files: const [pngB64, pngB64],
        lastError: ScanQueueStrings.errorTakenByOther,
        ownerUuid: testOwner,
        ownerServer: testServer,
      );
      await pumpConflict(tester, scan);

      await tester.tap(find.byType(Image).first);
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('photo_viewer_sheet')), findsOneWidget);
      expect(find.byType(Dialog), findsNothing);
      expect(find.text(TaskCardStrings.photoViewerTitle), findsOneWidget);
      expect(find.text('1 / 2'), findsOneWidget);
      expect(find.byKey(const ValueKey('photo_viewer_thumb_1')), findsOneWidget);
      expect(find.byType(InteractiveViewer), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('photo_viewer_thumb_1')));
      await tester.pumpAndSettle();
      expect(find.text('2 / 2'), findsOneWidget);

      await tester.tap(find.text(TaskCardStrings.close));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('photo_viewer_sheet')), findsNothing);
    },
  );
}

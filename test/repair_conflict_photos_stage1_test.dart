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
import 'package:qr_scan_industry/src/model/pending_repair.dart';
import 'package:qr_scan_industry/src/model/pending_repair_update.dart';
import 'package:qr_scan_industry/src/model/repair.dart';
import 'package:qr_scan_industry/src/model/repair_conflict.dart';
import 'package:qr_scan_industry/src/model/user.dart';
import 'package:qr_scan_industry/src/repairs/repair_conflict_screen.dart';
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
  const testOwner = 'user-stage1-ui';

  setUpAll(() {
    dotenv.testLoad(fileInput: 'API_ENDPOINT=http://127.0.0.1:1\n');
    Hive.registerAdapter(UserAdapter(), override: true);
    Hive.registerAdapter(RepairAdapter(), override: true);
    Hive.registerAdapter(RepairConsumptionAdapter(), override: true);
    Hive.registerAdapter(RepairPhotoAdapter(), override: true);
    Hive.registerAdapter(RepairNormItemAdapter(), override: true);
    Hive.registerAdapter(PendingRepairAdapter(), override: true);
    Hive.registerAdapter(PendingRepairUpdateAdapter(), override: true);
  });

  group('Этап 1 — RepairConflictScreen при photosRejected', () {
    late Directory dir;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('stage1_ui_');
      Hive.init(dir.path);
    });

    tearDown(() async {
      GlobalState.authUser = null;
      await Hive.close();
      if (dir.existsSync()) {
        await dir.delete(recursive: true);
      }
    });

    Future<DataProvider> initUiProvider(WidgetTester tester) async {
      final dp = (await tester.runAsync(() async {
        final user = User(username: 'walker', role: 'walker')
          ..uuid = testOwner
          ..JWTToken = 'jwt-$testOwner';
        final userBox = await Hive.openBox<User>('users');
        await userBox.put('auth_user', user);
        final provider = await testDataProvider();
        GlobalState.dataProvider = provider;
        Settings.dataProvider = provider;
        GlobalState.authUser = user;
        return provider;
      }))!;
      return dp;
    }

    testWidgets(
        'правка открытого ремонта с photosRejected и photoErrors показывает '
        'кнопку «Вернуть в редактирование»', (tester) async {
      tester.view.physicalSize = const Size(420, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final dp = await initUiProvider(tester);
      final photoPath = _writeTempPhoto(dir, 'bad_update.png');
      final update = PendingRepairUpdate(
        repairUuid: 'rep-photo-err',
        repairId: 77,
        equipmentName: 'Компрессор К-2',
        baseStatus: 'open',
        createdAt: DateTime.utc(2026, 12, 20, 9),
        comment: 'Заменили сальник',
        consumptions: const [],
        submitForReview: false,
        photoPaths: [photoPath],
        photoErrors: {photoPath: 'Фото больше 10 МБ'},
        lastError: 'Фото больше 10 МБ',
        conflictKind: RepairConflictKind.photosRejected.code,
        ownerUuid: testOwner,
        ownerServer: API.baseUrl,
      );
      await tester.runAsync(
        () => dp.pendingRepairUpdateBox.put(dp.updateKeyOf(update), update),
      );

      await tester.pumpWidget(
        MaterialApp(home: RepairConflictScreen.update(update)),
      );
      await tester.pumpAndSettle();

      expect(find.text(RepairCardStrings.returnToEditing), findsOneWidget);
      expect(find.text(RepairCardStrings.discardMine), findsOneWidget);
      expect(find.textContaining('переснять или удалить'), findsOneWidget);
    });

    testWidgets(
        'поздние фото (photosRejected без photoErrors, ремонт на рассмотрении) '
        'остаются невосстановимыми без кнопки редактирования', (tester) async {
      tester.view.physicalSize = const Size(420, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final dp = await initUiProvider(tester);
      final photoPath = _writeTempPhoto(dir, 'late_photo.png');
      final update = PendingRepairUpdate(
        repairUuid: 'rep-late-photo',
        repairId: 78,
        equipmentName: 'Компрессор К-2',
        baseStatus: 'open',
        createdAt: DateTime.utc(2026, 12, 20, 9),
        comment: '',
        consumptions: const [],
        submitForReview: false,
        photoPaths: [photoPath],
        photosOnly: true,
        serverStatus: RepairStatuses.underReview,
        lastError: RepairCardStrings.photosAfterSubmit,
        conflictKind: RepairConflictKind.photosRejected.code,
        ownerUuid: testOwner,
        ownerServer: API.baseUrl,
      );
      await tester.runAsync(
        () => dp.pendingRepairUpdateBox.put(dp.updateKeyOf(update), update),
      );

      await tester.pumpWidget(
        MaterialApp(home: RepairConflictScreen.update(update)),
      );
      await tester.pumpAndSettle();

      expect(find.text(RepairCardStrings.returnToEditing), findsNothing);
      expect(find.text(RepairCardStrings.discardMine), findsOneWidget);
    });

    testWidgets(
        'созданный черновик (serverUuid != null) с photosRejected и photoErrors '
        'показывает «Вернуть в редактирование»', (tester) async {
      tester.view.physicalSize = const Size(420, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final dp = await initUiProvider(tester);
      final photoPath = _writeTempPhoto(dir, 'draft_bad.png');
      final draft = PendingRepair(
        localId: 'draft-created-photo-err',
        serverUuid: 'rep-created-1',
        equipmentUuid: 'eq-1',
        equipmentName: 'Компрессор К-2',
        startedAt: DateTime.utc(2026, 12, 20, 9),
        createdAt: DateTime.utc(2026, 12, 20, 9),
        photoPaths: [photoPath],
        photoErrors: {photoPath: 'Фото больше 10 МБ'},
        lastError: 'Фото больше 10 МБ',
        conflictKind: RepairConflictKind.photosRejected.code,
        ownerUuid: testOwner,
        ownerServer: API.baseUrl,
      );
      await tester.runAsync(
        () => dp.pendingRepairBox.put(draft.localId, draft),
      );

      await tester.pumpWidget(
        MaterialApp(home: RepairConflictScreen.draft(draft)),
      );
      await tester.pumpAndSettle();

      expect(find.text(RepairCardStrings.returnToEditing), findsOneWidget);
      expect(
        find.text(RejectedQueueStrings.repairDeleteDraftAction),
        findsOneWidget,
      );
      expect(
        find.text(RejectedQueueStrings.repairPhotoErrorHint),
        findsOneWidget,
      );
    });
  });
}

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/main.dart' as app;
import 'package:qr_scan_industry/settings.dart';
import 'package:qr_scan_industry/src/data/data_provider.dart';
import 'package:qr_scan_industry/src/data/hive_storage_location.dart';
import 'package:qr_scan_industry/src/data/repair_photo_files.dart';
import 'package:qr_scan_industry/src/http/api.dart';
import 'package:qr_scan_industry/src/login/login_screen.dart';
import 'package:qr_scan_industry/src/model/scan.dart';
import 'package:qr_scan_industry/src/qr/qa_actions.dart';
import 'package:qr_scan_industry/src/qr/qr_result_screen.dart';
import 'package:qr_scan_industry/src/qr/rejected_queue_screen.dart';
import 'package:qr_scan_industry/src/qr/scan_conflict_screen.dart';
import 'package:qr_scan_industry/src/tasks/tasks.dart';
import 'package:qr_scan_industry/strings.dart';

import '../test/e2e/support/fake_sampo_backend.dart';

/// Объединённый быстрый Android smoke-пробег (одна сборка APK на 5 ключевых
/// нативных сценариев):
/// 1. Старт приложения, .env / PackageInfo / HiveStorageLocation, вход.
/// 2. Задачи -> карточка задачи -> осмотр /qr_result -> отправка на сервер.
/// 3. Реальная файловая система Android: сохранение фото ремонта в `repair_photos/`.
/// 4. Офлайн-осмотр -> Hive outbox -> возврат связи -> досылка очереди.
/// 5. Экран «Ошибки отправки» -> ScanConflictScreen -> PhotoViewerSheet.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Android core smoke: 5 ключевых сценариев на реальном окружении', (
    tester,
  ) async {
    // 1. Проверка .env, PackageInfo и стабильного каталога HiveStorageLocation.
    final package = await PackageInfo.fromPlatform();
    await dotenv.load();
    expect(package.packageName, 'local.sampo.mobile.integration');
    expect(dotenv.env['API_ENDPOINT'], 'http://127.0.0.1');

    final hivePath = await HiveStorageLocation.resolve(package);
    expect(Directory(hivePath).existsSync(), isTrue);

    final backend = await FakeSampoBackend.start();
    backend.equipment = [
      FakeSampoBackend.equipmentJson(
        id: 1,
        uuid: 'eq-smoke-1',
        name: 'Компрессор Android Smoke',
        typeModel: 'К-100',
      ),
    ];
    backend.tasks = [
      FakeSampoBackend.taskJson(
        uuid: 'task-smoke-1',
        periodicTaskUuid: 'pt-smoke-1',
        periodicTaskId: 11,
        title: 'Сменный осмотр компрессора',
        equipmentUuid: 'eq-smoke-1',
        equipmentId: 1,
        equipmentName: 'Компрессор Android Smoke',
      ),
    ];
    addTearDown(() async {
      API.simulateOffline = false;
      await backend.close();
    });

    API.baseUrl = backend.baseUrl;
    API.simulateOffline = false;
    API.retryConnectionNow();

    await app.main();
    await tester.pumpAndSettle();

    // Пропускаем онбординг на тестовом устройстве и отключаем фоновый сервис.
    Settings.onboardingCompleted = true;
    Settings.pushEnabled = false;

    // Выполняем вход через настоящий UI LoginScreen.
    final loginScreen = find.byType(LoginScreen);
    expect(loginScreen, findsOneWidget);
    final fields = find.descendant(
      of: loginScreen,
      matching: find.byType(TextFormField),
    );
    await tester.enterText(fields.first, 'walker1');
    await tester.enterText(fields.last, 'password123');
    final submit = find.widgetWithText(ElevatedButton, Strings.login);
    await tester.ensureVisible(submit);
    await tester.tap(submit);
    await _waitFor(
      tester,
      find.byType(QRActions),
      timeout: const Duration(seconds: 20),
    );

    // 2. Просмотр задач -> карточка оборудования -> открытие осмотра /qr_result -> отправка.
    await tester.tap(find.text(Strings.tasks));
    await _waitFor(tester, find.byType(EquipmentListScreen));
    await _waitFor(tester, find.text('Компрессор Android Smoke'));
    await tester.tap(find.text('Компрессор Android Smoke'));
    await _waitFor(tester, find.byType(EquipmentDetailScreen));
    await _waitFor(tester, find.text('Сменный осмотр компрессора'));

    // Возвращаемся на главную и открываем карточку осмотра /qr_result.
    await tester.tap(find.byType(BackButton));
    await _waitFor(tester, find.byType(EquipmentListScreen));
    await tester.tap(find.byType(BackButton));
    await _waitFor(tester, find.byType(QRActions));

    final machine = GlobalState.dataProvider.inventoryRecords.firstWhere(
      (e) => e.uuid == 'eq-smoke-1',
    );
    Navigator.of(tester.element(find.byType(QRActions))).push(
      PageRouteBuilder<void>(
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        pageBuilder: (_, __, ___) => QRResultScreen(
          machine,
          openDateTime: DateTime.now().toUtc().toIso8601String(),
        ),
      ),
    );
    await _waitFor(tester, find.byType(QRResultScreen));

    final commentField = find.byType(TextField).last;
    await tester.ensureVisible(commentField);
    await tester.enterText(commentField, 'Android smoke осмотр');
    final sendBtn = find.text('Отправить');
    await tester.ensureVisible(sendBtn);
    await tester.tap(sendBtn);
    await _waitFor(tester, find.text('Отправить осмотр?'));
    await tester.tap(find.text('Отправить').last);
    await _waitFor(tester, find.byType(QRActions));

    await GlobalState.dataProvider.syncScans();
    await _waitForCondition(
      tester,
      () => backend
          .requestsFor('/v1/company/fault_inspections/', method: 'POST')
          .isNotEmpty,
      reason: 'Ожидалась отправка осмотра на локальный сервер',
    );

    // 3. Проверка реальной файловой системы Android: сохранение фото в repair_photos/.
    final savedPhotoPath = await RepairPhotoFiles.save(
      Uint8List.fromList(FakeSampoBackend.validPngBytes),
    );
    expect(savedPhotoPath, contains('repair_photos'));
    final savedPhotoFile = File(savedPhotoPath);
    expect(savedPhotoFile.existsSync(), isTrue);
    expect(savedPhotoFile.lengthSync(), greaterThan(0));
    await RepairPhotoFiles.delete(savedPhotoPath);

    // 4. Офлайн-осмотр -> сохранение в Hive -> возврат связи -> досылка очереди.
    final dp = GlobalState.dataProvider;
    final postsBeforeOffline = backend
        .requestsFor('/v1/company/fault_inspections/', method: 'POST')
        .length;
    API.simulateOffline = true;
    final offlineScan = Scan(
      equipmentUuid: 'eq-smoke-1',
      resultStatus: 'closed',
      comment: 'Офлайн-осмотр на Android',
      ownerUuid: GlobalState.authUser?.uuid,
      ownerServer: backend.baseUrl,
      equipmentName: 'Компрессор Android Smoke',
    );
    await dp.addScan(offlineScan);
    expect(dp.scanBox.containsKey(offlineScan.key()), isTrue);

    API.simulateOffline = false;
    API.retryConnectionNow();
    await dp.syncScans();
    await _waitForCondition(
      tester,
      () =>
          backend
              .requestsFor('/v1/company/fault_inspections/', method: 'POST')
              .length >
          postsBeforeOffline,
      reason: 'Офлайн-осмотр должен уйти на сервер после возврата связи',
    );
    expect(dp.scanBox.containsKey(offlineScan.key()), isFalse);

    // 5. Экран «Ошибки отправки» -> ScanConflictScreen -> PhotoViewerSheet.
    final rejectedScan = Scan(
      equipmentUuid: 'eq-smoke-1',
      resultStatus: 'closed',
      comment: 'Отклонённый осмотр с фото',
      files: [base64Encode(FakeSampoBackend.validPngBytes)],
      lastError: 'Осмотр отклонён сервером',
      ownerUuid: GlobalState.authUser?.uuid,
      ownerServer: backend.baseUrl,
      equipmentName: 'Компрессор Android Smoke',
    );
    await dp.scanBox.put(rejectedScan.key(), rejectedScan);
    dp.refreshRejectedScansCount();
    await tester.pumpAndSettle();

    await _waitFor(tester, find.text(RejectedQueueStrings.bannerTitle));
    await tester.tap(find.text(RejectedQueueStrings.bannerTitle));
    await _waitFor(tester, find.byType(RejectedQueueScreen));
    await tester.tap(find.text('Компрессор Android Smoke'));
    await _waitFor(tester, find.byType(ScanConflictScreen));

    final photoTile = find
        .descendant(
          of: find.byType(ScanConflictScreen),
          matching: find.byType(Image),
        )
        .first;
    await tester.ensureVisible(photoTile);
    await tester.tap(photoTile);
    await _waitFor(tester, find.byKey(const ValueKey('photo_viewer_sheet')));
    expect(find.byType(Dialog), findsNothing);
  });
}

Future<void> _waitFor(
  WidgetTester tester,
  Finder finder, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  final watch = Stopwatch()..start();
  while (finder.evaluate().isEmpty && watch.elapsed < timeout) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(finder, findsAtLeastNWidgets(1));
  await tester.pumpAndSettle();
}

Future<void> _waitForCondition(
  WidgetTester tester,
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 10),
  String? reason,
}) async {
  final watch = Stopwatch()..start();
  while (!predicate() && watch.elapsed < timeout) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(predicate(), isTrue, reason: reason);
}

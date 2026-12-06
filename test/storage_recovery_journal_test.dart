import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:qr_scan_industry/src/data/cache_box_opener.dart';
import 'package:qr_scan_industry/src/data/repair_photo_files.dart';
import 'package:qr_scan_industry/src/data/repair_photo_quarantine.dart';
import 'package:qr_scan_industry/src/data/storage_recovery_journal.dart';
import 'package:qr_scan_industry/src/model/pending_repair.dart';
import 'package:qr_scan_industry/src/model/scan.dart';

import 'support/test_data_provider.dart';

Future<T> _ignoringOrphanedHiveErrors<T>(Future<T> Function() body) {
  final completer = Completer<T>();
  runZonedGuarded(() async {
    try {
      completer.complete(await body());
    } catch (error, stack) {
      if (!completer.isCompleted) completer.completeError(error, stack);
    }
  }, (error, stack) {});
  return completer.future;
}

Scan _scan(String taskUuid, {String comment = 'Ок'}) => Scan(
      taskUuid: taskUuid,
      resultStatus: 'closed',
      taskTitle: 'Осмотр $taskUuid',
      equipmentName: 'Насос',
      files: const [],
      comment: comment,
      priority: '',
      equipmentUuid: 'eq-1',
      faultUuid: '',
      closedAt: '2026-12-01T10:00:00Z',
      createdAt: '2026-12-01T10:00:00Z',
      periodicTaskUuid: 'pt-1',
      eventId: 'evt-$taskUuid',
      ownerUuid: 'user-1',
      ownerServer: testServer,
    );

void main() {
  late Directory hiveDir;
  late Directory photosDir;

  setUpAll(() {
    Hive
      ..registerAdapter(ScanAdapter(), override: true)
      ..registerAdapter(PendingRepairAdapter(), override: true);
  });

  setUp(() async {
    hiveDir = await Directory.systemTemp.createTemp('a3_recovery_hive_');
    photosDir = await Directory.systemTemp.createTemp('a3_recovery_photos_');
    Hive.init(hiveDir.path);
    RepairPhotoFiles.dirOverrideForTest = photosDir;
  });

  tearDown(() async {
    RepairPhotoFiles.dirOverrideForTest = null;
    await Hive.close();
    if (await hiveDir.exists()) await hiveDir.delete(recursive: true);
    if (await photosDir.exists()) await photosDir.delete(recursive: true);
  });

  test(
    'предупреждение о потере переживает перезапуск и пересоздание provider без '
    'дублей, сохраняет целые строки и исчезает только после подтверждения',
    () async {
      // Создаём две записи в `scans`: первая целая, вторую портим в файле.
      final box = await Hive.openBox<Scan>('scans');
      await box.put('k1', _scan('t-good', comment: 'Целая запись'));
      await box.put('k2', _scan('t-bad', comment: 'Повреждённая запись'));
      await box.close();

      final file = File('${hiveDir.path}${Platform.pathSeparator}scans.hive');
      final bytes = Uint8List.fromList(await file.readAsBytes());
      // Портим байт во второй половине файла (второй кадр), оставляя первый целым.
      bytes[bytes.length - 12] ^= 0xFF;
      await file.writeAsBytes(bytes, flush: true);

      // Первый запуск: восстановление с записью события до модификации бокса.
      String? pendingId;
      final opened = await _ignoringOrphanedHiveErrors(
        () => openGlobalBox<Scan>(
          'scans',
          backupDir: hiveDir.path,
          allowInMemory: false,
          onBeforeRecovery: (backupPath) async {
            final ev = await StorageRecoveryJournal.recordPendingBeforeRecovery(
              boxName: 'scans',
              storageArea: 'осмотры',
              backupPath: backupPath,
              hiveDir: hiveDir.path,
            );
            pendingId = ev.id;
          },
        ),
      );
      await StorageRecoveryJournal.finalizeAfterOpen(
        boxName: 'scans',
        storageArea: 'осмотры',
        result: opened,
        pendingEventId: pendingId,
        hiveDir: hiveDir.path,
      );
      expect(opened.hasConfirmedLoss, isTrue);
      // Целая первая запись сохранена!
      expect(opened.box.get('k1')?.comment, 'Целая запись');

      final provider1 = await testDataProvider();
      await StorageRecoveryJournal.syncMirrors(
        hiveDir: hiveDir.path,
        stringBox: provider1.stringBox,
      );
      final events1 = StorageRecoveryJournal.loadUnacknowledged(
        hiveDir: hiveDir.path,
        stringBox: provider1.stringBox,
      );
      expect(events1, hasLength(1));
      expect(events1.single.storageArea, 'осмотры');

      // Перезапуск без подтверждения: закрываем Hive, открываем заново и
      // пересоздаём provider — бокс уже «чистый», но предупреждение остаётся
      // и не дублируется!
      await Hive.close();
      Hive.init(hiveDir.path);
      final reopened = await openGlobalBox<Scan>(
        'scans',
        backupDir: hiveDir.path,
        allowInMemory: false,
      );
      expect(reopened.hasConfirmedLoss, isFalse);
      expect(reopened.box.get('k1')?.comment, 'Целая запись');
      await StorageRecoveryJournal.finalizeAfterOpen(
        boxName: 'scans',
        storageArea: 'осмотры',
        result: reopened,
        hiveDir: hiveDir.path,
      );

      final provider2 = await testDataProvider();
      final events2 = StorageRecoveryJournal.loadUnacknowledged(
        hiveDir: hiveDir.path,
        stringBox: provider2.stringBox,
      );
      expect(events2, hasLength(1));
      expect(events2.single.id, events1.single.id);
      expect(
        StorageRecoveryJournal.formatNotice(events2),
        contains('осмотры'),
      );

      // Явное подтверждение пользователем.
      await StorageRecoveryJournal.acknowledge(
        events2.map((e) => e.id),
        hiveDir: hiveDir.path,
        stringBox: provider2.stringBox,
      );

      // Третий перезапуск после подтверждения: предупреждения больше нет.
      await Hive.close();
      Hive.init(hiveDir.path);
      final provider3 = await testDataProvider();
      expect(
        StorageRecoveryJournal.loadUnacknowledged(
          hiveDir: hiveDir.path,
          stringBox: provider3.stringBox,
        ),
        isEmpty,
      );
    },
  );

  test(
    'прерванный запуск сохраняет предупреждение, а его подтверждение НЕ снимает '
    'карантин вложений A2',
    () async {
      final photoBytes = Uint8List.fromList([0xFF, 0xD8, 1, 2, 3, 0xFF, 0xD9]);
      final photoPath = await RepairPhotoFiles.save(photoBytes);

      // Имитация обрыва сразу после onBeforeRecovery (до finalizeAfterOpen).
      final ev = await StorageRecoveryJournal.recordPendingBeforeRecovery(
        boxName: 'pending_repairs',
        storageArea: 'черновики ремонтов',
        backupPath: '${hiveDir.path}${Platform.pathSeparator}pending_repairs.corrupt_1.hive.bak',
        hiveDir: hiveDir.path,
      );
      await RepairPhotoQuarantine.activateForBox(
        boxName: 'pending_repairs',
        photosDir: photosDir,
        accountScope: 'scope-a',
        serverUrl: testServer,
      );

      // После «прерванного запуска» событие видно и формирует предупреждение.
      final unacked = StorageRecoveryJournal.loadUnacknowledged(
        hiveDir: hiveDir.path,
      );
      expect(unacked, hasLength(1));
      expect(unacked.single.id, ev.id);
      expect(unacked.single.pendingInFlight, isTrue);

      // Пользователь подтверждает предупреждение A3.
      await StorageRecoveryJournal.acknowledge(
        [ev.id],
        hiveDir: hiveDir.path,
      );
      expect(
        StorageRecoveryJournal.loadUnacknowledged(hiveDir: hiveDir.path),
        isEmpty,
      );

      // Карантин A2 обязан остаться активным — deleteOrphans не удаляет фото!
      expect(
        await RepairPhotoQuarantine.shouldHoldAllExisting(
          photosDir: photosDir,
          hiveDir: hiveDir.path,
        ),
        isTrue,
      );
      expect(
        await RepairPhotoFiles.deleteOrphans(
          const <String>{},
          hiveDir: hiveDir.path,
        ),
        0,
      );
      expect(await File(photoPath).readAsBytes(), photoBytes);
    },
  );

  test(
    'после finalizeAfterOpen снимки инцидента остаются защищены, а новые '
    'посторонние осиротевшие снимки снова убираются deleteOrphans (A2)',
    () async {
      final incidentBytes = Uint8List.fromList([0xFF, 0xD8, 9, 8, 7, 0xFF, 0xD9]);
      final incidentPhoto = await RepairPhotoFiles.save(incidentBytes);
      final backupFile = File(
        '${hiveDir.path}${Platform.pathSeparator}pending_repairs.corrupt_42.hive.bak',
      );
      await backupFile.writeAsString('corrupt bytes with $incidentPhoto', flush: true);

      await RepairPhotoQuarantine.activateForBox(
        boxName: 'pending_repairs',
        backupPath: backupFile.path,
        photosDir: photosDir,
        accountScope: null,
        serverUrl: testServer,
      );
      await RepairPhotoQuarantine.finalizeAfterOpen(
        boxName: 'pending_repairs',
        hasConfirmedLoss: true,
        backupPath: backupFile.path,
        photosDir: photosDir,
      );

      // После инцидента появился новый осиротевший снимок (не из карантина).
      final laterOrphanBytes =
          Uint8List.fromList([0xFF, 0xD8, 4, 5, 6, 0xFF, 0xD9]);
      final laterOrphan = await RepairPhotoFiles.save(laterOrphanBytes);

      expect(
        await RepairPhotoQuarantine.shouldHoldAllExisting(
          photosDir: photosDir,
          hiveDir: hiveDir.path,
        ),
        isFalse,
      );
      final removed = await RepairPhotoFiles.deleteOrphans(
        const <String>{},
        hiveDir: hiveDir.path,
      );
      expect(removed, 1);
      // Новый несвязанный сирота удалён, а снимок инцидента цел!
      expect(await File(laterOrphan).exists(), isFalse);
      expect(await File(incidentPhoto).readAsBytes(), incidentBytes);

      // Повторный здоровый запуск (hasConfirmedLoss: false, backupPath: null)
      // НЕ должен удалять уже финализированный манифест карантина!
      await RepairPhotoQuarantine.finalizeAfterOpen(
        boxName: 'pending_repairs',
        hasConfirmedLoss: false,
        backupPath: null,
        photosDir: photosDir,
      );
      final persisted = await RepairPhotoQuarantine.readEntry(
        'pending_repairs',
        photosDir: photosDir,
      );
      expect(persisted, isNotNull);
      expect(persisted!.holdAllExisting, isFalse);
      expect(
        await RepairPhotoQuarantine.shouldHoldAllExisting(
          photosDir: photosDir,
          hiveDir: hiveDir.path,
        ),
        isFalse,
      );
      expect(
        await RepairPhotoFiles.deleteOrphans(
          const <String>{},
          hiveDir: hiveDir.path,
        ),
        0,
      );
      expect(await File(incidentPhoto).readAsBytes(), incidentBytes);
    },
  );

  test(
    'завершение пересборки через __restore_done переносит метаданные потерь и '
    'снимает ложный pendingInFlight при 0 потерях (A3)',
    () async {
      // Имитируем прерванный запуск: временный __restore и __restore_done уже
      // записаны на диск с 0 потерь, а pendingInFlight остался в журнале.
      final restoreBox = await Hive.openBox<Scan>('scans__restore');
      await restoreBox.put('k1', _scan('t-ok'));
      await restoreBox.close();
      final doneBox = await Hive.openBox<String>('scans__restore_done');
      await doneBox.put('done', '1');
      await doneBox.put('dropped', '0');
      await doneBox.put('truncated', '0');
      await doneBox.close();

      await StorageRecoveryJournal.recordPendingBeforeRecovery(
        boxName: 'scans',
        storageArea: 'осмотры',
        backupPath: '${hiveDir.path}${Platform.pathSeparator}scans.corrupt_1.hive.bak',
        hiveDir: hiveDir.path,
      );
      expect(
        StorageRecoveryJournal.loadUnacknowledged(hiveDir: hiveDir.path),
        hasLength(1),
      );

      final result = await openGlobalBox<Scan>(
        'scans',
        backupDir: hiveDir.path,
        allowInMemory: false,
      );
      expect(result.repaired, isTrue);
      expect(result.hasConfirmedLoss, isFalse);
      await StorageRecoveryJournal.finalizeAfterOpen(
        boxName: 'scans',
        storageArea: 'осмотры',
        result: result,
        hiveDir: hiveDir.path,
      );
      expect(
        StorageRecoveryJournal.loadUnacknowledged(hiveDir: hiveDir.path),
        isEmpty,
      );
    },
  );
}

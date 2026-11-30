import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:qr_scan_industry/src/model/pending_repair_update.dart';
import 'package:qr_scan_industry/src/model/repair.dart';
import 'package:qr_scan_industry/src/model/repair_conflict.dart';

/// Переходы состояния неотправленной правки ремонта.
///
/// Ключ бокса — `repairUuid`, то есть запись по ремонту ровно одна, и любая
/// перезапись «с нуля» стирала бы то, что уже накопилось. Раньше `copyWith`
/// вдобавок сбрасывал пометку об отказе, если её не передали, — и работа с
/// фотографиями снимала неразрешённый конфликт.
void main() {
  PendingRepairUpdate rejected() => PendingRepairUpdate(
        repairUuid: 'r-1',
        repairId: 128,
        equipmentName: 'Насос',
        baseStatus: 'open',
        createdAt: DateTime.utc(2026, 8, 18, 10),
        comment: 'заменил подшипник',
        submitForReview: true,
        lastError: 'Ремонт уже закрыт',
        serverStatus: 'closed',
        conflictKind: RepairConflictKind.repairClosed.code,
        photoPaths: const ['a.jpg'],
        deletedPhotoUuids: const ['p-1'],
        ownerUuid: 'user-1',
        ownerServer: 'https://a.example',
      );

  group('copyWith', () {
    test('не снимает пометку об отказе и не теряет конфликт', () {
      final next = rejected().copyWith(photoPaths: const ['a.jpg', 'b.jpg']);

      expect(next.isRejected, isTrue);
      expect(next.lastError, 'Ремонт уже закрыт');
      expect(next.serverStatus, 'closed');
      expect(next.kind, RepairConflictKind.repairClosed);
      expect(next.photoPaths, ['a.jpg', 'b.jpg']);
      expect(next.deletedPhotoUuids, ['p-1']);
      expect(next.ownerUuid, 'user-1');
      expect(next.ownerServer, 'https://a.example');
    });

    test('не трогает то, что не передали', () {
      final next = rejected().copyWith(comment: 'дописал');

      expect(next.comment, 'дописал');
      expect(next.submitForReview, isTrue);
      expect(next.baseStatus, 'open');
    });
  });

  group('markRejected', () {
    test('ставит причину и вид конфликта', () {
      final next = rejected().clearRejection().markRejected(
            reason: 'Нет доступа к этому ремонту',
            serverStatus: 'open',
            conflictKind: RepairConflictKind.repairReassigned.code,
          );

      expect(next.isRejected, isTrue);
      expect(next.kind, RepairConflictKind.repairReassigned);
      expect(next.photoPaths, ['a.jpg']);
      expect(next.ownerUuid, 'user-1');
      expect(next.ownerServer, 'https://a.example');
    });
  });

  group('clearRejection', () {
    test('снимает отказ, оставляя фотографическую работу', () {
      final next = rejected().clearRejection();

      expect(next.isRejected, isFalse);
      expect(next.serverStatus, isNull);
      expect(next.kind, RepairConflictKind.other);
      expect(next.photoPaths, ['a.jpg']);
      expect(next.deletedPhotoUuids, ['p-1']);
      expect(next.hasPhotoWork, isTrue);
    });
  });

  group('isStatusConflict', () {
    test('расхождение статусов и есть конфликт', () {
      expect(rejected().isStatusConflict, isTrue);
      // baseStatus задаётся первой правкой; подмена его свежим серверным
      // статусом стирала бы сам признак.
      expect(rejected().clearRejection().isStatusConflict, isFalse);
    });
  });

  group('photosOnly', () {
    test('сохраняется при изменении фото и сбрасывается при правке формы', () {
      final onlyPhotos = PendingRepairUpdate(
        repairUuid: 'r-2',
        repairId: 129,
        equipmentName: 'Компрессор',
        baseStatus: 'open',
        createdAt: DateTime.utc(2026, 11, 29, 10),
        photoPaths: const ['p1.jpg'],
        photosOnly: true,
      );

      final withAnotherPhoto =
          onlyPhotos.copyWith(photoPaths: const ['p1.jpg', 'p2.jpg']);
      expect(withAnotherPhoto.photosOnly, isTrue);

      final withComment = withAnotherPhoto.copyWith(comment: 'Новый текст');
      expect(withComment.photosOnly, isFalse);
    });

    test('переживает запись в Hive и читается как false для старых записей',
        () async {
      final dir = await Directory.systemTemp.createTemp('pru_photos_only');
      Hive.init(dir.path);
      Hive.registerAdapter(PendingRepairUpdateAdapter(), override: true);
      Hive.registerAdapter(RepairConsumptionAdapter(), override: true);
      try {
        final box = await Hive.openBox<PendingRepairUpdate>('pru_test');
        final item = PendingRepairUpdate(
          repairUuid: 'r-3',
          repairId: 130,
          equipmentName: 'Насос',
          baseStatus: 'open',
          createdAt: DateTime.utc(2026, 11, 29, 12),
          photoPaths: const ['p1.jpg'],
          photosOnly: true,
          sourceDraftLocalId: 'draft-src-1',
          photoErrors: const {'p1.jpg': 'Максимум 10 фотографий'},
        );
        await box.put(item.repairUuid, item);
        await box.close();

        final reopened = await Hive.openBox<PendingRepairUpdate>('pru_test');
        final restored = reopened.get('r-3');
        expect(restored, isNotNull);
        expect(restored!.photosOnly, isTrue);
        expect(restored.sourceDraftLocalId, 'draft-src-1');
        expect(restored.photoPaths, ['p1.jpg']);
        expect(restored.photoErrors, {'p1.jpg': 'Максимум 10 фотографий'});
        // Удаление проблемного пути автоматически очищает его ошибку.
        expect(restored.copyWith(photoPaths: const []).photoErrors, isEmpty);
        // `rebased` и `clearRejection(clearPhotoErrors: false)` сохраняют
        // ошибки оставшихся фото.
        expect(
          restored.rebased(etag: '"e2"', state: '{}').photoErrors,
          {'p1.jpg': 'Максимум 10 фотографий'},
        );
        expect(
          restored.clearRejection(clearPhotoErrors: false).photoErrors,
          {'p1.jpg': 'Максимум 10 фотографий'},
        );
      } finally {
        await Hive.close();
        await dir.delete(recursive: true);
      }
    });
  });
}

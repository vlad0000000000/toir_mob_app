import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/src/data/cache_box_opener.dart';
import 'package:qr_scan_industry/src/data/conditional_cache.dart';
import 'package:qr_scan_industry/src/data/data_provider.dart';
import 'package:qr_scan_industry/src/model/inventory_record.dart';

import 'support/test_data_provider.dart';

/// Запись, которую адаптер пишет без ошибок, а прочитать не может, если её
/// имя начинается с `broken` — так выглядит запись, сохранённая форматом,
/// который текущая версия приложения не понимает.
class _Item {
  const _Item(this.name);
  final String name;
}

class _ItemAdapter extends TypeAdapter<_Item> {
  @override
  final int typeId = 200;

  @override
  _Item read(BinaryReader reader) {
    final name = reader.readString();
    if (name.startsWith('broken')) {
      throw const FormatException('нечитаемая запись');
    }
    return _Item(name);
  }

  @override
  void write(BinaryWriter writer, _Item obj) => writer.writeString(obj.name);
}

/// Hive, у которого основной файл бокса [failName] не открывается (пока
/// [armed]): так выглядит сбой пересборки уже после удаления основного файла.
class _FailMainOpenHive implements HiveInterface {
  _FailMainOpenHive(this.failName);

  final String failName;
  bool armed = true;

  @override
  Future<Box<E>> openBox<E>(
    String name, {
    HiveCipher? encryptionCipher,
    KeyComparator? keyComparator,
    CompactionStrategy? compactionStrategy,
    bool crashRecovery = true,
    String? path,
    Uint8List? bytes,
    String? collection,
    @Deprecated('Use encryptionCipher instead') List<int>? encryptionKey,
  }) {
    if (armed && name == failName && bytes == null) {
      throw const FileSystemException('No space left on device');
    }
    return Hive.openBox<E>(
      name,
      path: path,
      crashRecovery: crashRecovery,
      bytes: bytes,
    );
  }

  @override
  bool isBoxOpen(String name) => Hive.isBoxOpen(name);

  @override
  LazyBox<E> lazyBox<E>(String name) => Hive.lazyBox<E>(name);

  @override
  Box<E> box<E>(String name) => Hive.box<E>(name);

  @override
  Future<bool> boxExists(String name, {String? path}) =>
      Hive.boxExists(name, path: path);

  @override
  Future<void> deleteBoxFromDisk(String name, {String? path}) =>
      Hive.deleteBoxFromDisk(name, path: path);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

/// Hive, у которого кончилось место: временный бокс пересборки не пишется.
class _NoSpaceHive implements HiveInterface {
  @override
  Future<Box<E>> openBox<E>(
    String name, {
    HiveCipher? encryptionCipher,
    KeyComparator? keyComparator,
    CompactionStrategy? compactionStrategy,
    bool crashRecovery = true,
    String? path,
    Uint8List? bytes,
    String? collection,
    @Deprecated('Use encryptionCipher instead') List<int>? encryptionKey,
  }) {
    if (name.endsWith('__restore')) {
      throw const FileSystemException('No space left on device');
    }
    return Hive.openBox<E>(
      name,
      path: path,
      crashRecovery: crashRecovery,
      bytes: bytes,
    );
  }

  @override
  Future<LazyBox<E>> openLazyBox<E>(
    String name, {
    HiveCipher? encryptionCipher,
    KeyComparator? keyComparator,
    CompactionStrategy? compactionStrategy,
    bool crashRecovery = true,
    String? path,
    String? collection,
    @Deprecated('Use encryptionCipher instead') List<int>? encryptionKey,
  }) =>
      Hive.openLazyBox<E>(name, path: path, crashRecovery: crashRecovery);

  @override
  bool isBoxOpen(String name) => Hive.isBoxOpen(name);

  @override
  LazyBox<E> lazyBox<E>(String name) => Hive.lazyBox<E>(name);

  @override
  Box<E> box<E>(String name) => Hive.box<E>(name);

  @override
  Future<bool> boxExists(String name, {String? path}) =>
      Hive.boxExists(name, path: path);

  @override
  Future<void> deleteBoxFromDisk(String name, {String? path}) =>
      Hive.deleteBoxFromDisk(name, path: path);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

/// Hive, у которого не открывается ленивый бокс, — чтобы проверить последний
/// рубеж: пересоздание пустым.
class _NoLazyHive implements HiveInterface {
  @override
  Future<Box<E>> openBox<E>(
    String name, {
    HiveCipher? encryptionCipher,
    KeyComparator? keyComparator,
    CompactionStrategy? compactionStrategy,
    bool crashRecovery = true,
    String? path,
    Uint8List? bytes,
    String? collection,
    @Deprecated('Use encryptionCipher instead') List<int>? encryptionKey,
  }) =>
      Hive.openBox<E>(
        name,
        path: path,
        crashRecovery: crashRecovery,
        bytes: bytes,
      );

  @override
  Future<LazyBox<E>> openLazyBox<E>(
    String name, {
    HiveCipher? encryptionCipher,
    KeyComparator? keyComparator,
    CompactionStrategy? compactionStrategy,
    bool crashRecovery = true,
    String? path,
    String? collection,
    @Deprecated('Use encryptionCipher instead') List<int>? encryptionKey,
  }) =>
      throw HiveError('ленивый бокс недоступен');

  @override
  bool isBoxOpen(String name) => Hive.isBoxOpen(name);

  @override
  LazyBox<E> lazyBox<E>(String name) => Hive.lazyBox<E>(name);

  @override
  Box<E> box<E>(String name) => Hive.box<E>(name);

  @override
  Future<bool> boxExists(String name, {String? path}) =>
      Hive.boxExists(name, path: path);

  @override
  Future<void> deleteBoxFromDisk(String name, {String? path}) =>
      Hive.deleteBoxFromDisk(name, path: path);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

/// Выполняет [body], не давая тестовой зоне упасть на «осиротевшей» ошибке
/// Hive.
///
/// При неудачном `openBox` Hive завершает ошибкой ещё и внутренний `Future`
/// (`_openingBoxes`), который никто не слушает, — это необработанная ошибка
/// зоны, а не сбой открытия. Ошибки самого [body] возвращаются как обычно.
Future<T> _ignoringOrphanedHiveErrors<T>(Future<T> Function() body) {
  final completer = Completer<T>();
  runZonedGuarded(() async {
    try {
      completer.complete(await body());
    } catch (error, stack) {
      completer.completeError(error, stack);
    }
  }, (error, stack) {});
  return completer.future;
}

void main() {
  late Directory dir;

  setUpAll(() {
    Hive.registerAdapter(_ItemAdapter(), override: true);
    Hive.registerAdapter(InventoryAdapter(), override: true);
    Hive.registerAdapter(UsageParameterAdapter(), override: true);
    Hive.registerAdapter(MaintenanceRoleAdapter(), override: true);
  });

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('cache_box_opener');
    Hive.init(dir.path);
  });

  tearDown(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  /// Кладёт записи [names] в бокс `items` и закрывает его, как перед
  /// перезапуском приложения.
  Future<void> seed(List<String> names) async {
    final box = await Hive.openBox<_Item>('items');
    await box.putAll({for (final name in names) name: _Item(name)});
    await box.close();
  }

  group('openCacheBox', () {
    test('читаемый бокс открывается как есть', () async {
      await seed(['a', 'b']);

      final result = await openCacheBox<_Item>('items');

      expect(result.droppedRecords, 0);
      expect(result.recreated, isFalse);
      expect(result.lostRecords, isFalse);
      expect(result.box.keys, unorderedEquals(['a', 'b']));
    });

    test(
      'одна нечитаемая запись выбрасывается, остальные сохраняются',
      () async {
        await seed(['a', 'broken-1', 'b', 'c']);
        // Обычное открытие на таком боксе падает целиком — от этого и
        // защищаемся.
        await _ignoringOrphanedHiveErrors(
          () => expectLater(Hive.openBox<_Item>('items'), throwsA(anything)),
        );

        final result = await _ignoringOrphanedHiveErrors(
          () => openCacheBox<_Item>('items'),
        );

        expect(result.droppedRecords, 1);
        expect(result.recreated, isFalse);
        expect(result.lostRecords, isTrue);
        expect(result.box.keys, unorderedEquals(['a', 'b', 'c']));
        expect(result.box.get('b')!.name, 'b');
      },
    );

    test('после спасения бокс снова открывается обычным образом', () async {
      await seed(['a', 'broken-1', 'broken-2', 'b']);
      final result = await _ignoringOrphanedHiveErrors(
        () => openCacheBox<_Item>('items'),
      );
      expect(result.droppedRecords, 2);
      await result.box.close();

      // Нечитаемые записи удалены из файла (сжатие), а не только помечены
      // удалёнными: иначе следующий запуск снова упал бы на них.
      final reopened = await Hive.openBox<_Item>('items');
      expect(reopened.keys, unorderedEquals(['a', 'b']));
    });

    test('все записи нечитаемы — бокс пуст, но не пересоздан', () async {
      await seed(['broken-1', 'broken-2']);

      final result = await _ignoringOrphanedHiveErrors(
        () => openCacheBox<_Item>('items'),
      );

      expect(result.droppedRecords, 2);
      expect(result.recreated, isFalse);
      expect(result.box.isEmpty, isTrue);
    });

    test(
      'справочник оборудования: целые записи переживают соседство с битой',
      () async {
        InventoryRecord record(String uuid) => InventoryRecord(
              id: uuid.hashCode,
              uuid: uuid,
              name: 'Насос $uuid',
              typeModel: 'НЦ-1',
              serialNumber: 'SN-$uuid',
              location: 'Цех 1',
              usageParameters: [
                UsageParameter(
                  id: 1,
                  uuid: 'param-$uuid',
                  unitType: 'hours',
                  currentValue: 12.5,
                  prohibitDecrease: true,
                  createMaintenanceTasks: true,
                  lastMaintenanceValue: 10,
                  maintenanceInterval: 250,
                  nextMaintenanceValue: 260,
                  maintenanceRole: const MaintenanceRole(
                    uuid: 'role-1',
                    name: 'Механик',
                  ),
                ),
              ],
              locationUuid: 'loc-1',
              divisionUuid: 'div-1',
            );
        // Запись чужого формата под ключом справочника — то, что текущая
        // версия прочитать не может.
        final raw = await Hive.openBox<dynamic>('inventory');
        await raw.putAll({
          'eq-1': record('eq-1'),
          'eq-bad': const _Item('broken-format'),
          'eq-2': record('eq-2'),
        });
        await raw.close();

        final result = await _ignoringOrphanedHiveErrors(
          () => openCacheBox<InventoryRecord>('inventory'),
        );

        expect(result.droppedRecords, 1);
        expect(result.box.keys, unorderedEquals(['eq-1', 'eq-2']));
        final kept = result.box.get('eq-2')!;
        expect(kept.serialNumber, 'SN-eq-2');
        expect(kept.divisionUuid, 'div-1');
        expect(kept.usageParameters.single.maintenanceRole!.name, 'Механик');
      },
    );

    test(
      'повреждённый фрейм не проглатывается молча: отметка — до правки файла, '
      'читаемое до повреждения сохранено',
      () async {
        await seed(['a', 'b', 'c']);
        final file = File('${dir.path}/items.hive');
        final bytes = await file.readAsBytes();
        // Портим байт в середине файла — внутри записи «b»: контрольная
        // сумма фрейма не сойдётся.
        bytes[bytes.length ~/ 2] ^= 0xFF;
        await file.writeAsBytes(bytes, flush: true);

        int? sizeWhenMarked;
        final result = await _ignoringOrphanedHiveErrors(
          () => openCacheBox<_Item>(
            'items',
            beforeRepair: () async => sizeWhenMarked = file.lengthSync(),
          ),
        );

        // С настройкой по умолчанию Hive обрезал бы файл и открыл его как
        // целый — без признака потери. Здесь потеря видна, а отметка полной
        // синхронизации стоит до того, как файл тронут.
        expect(sizeWhenMarked, bytes.length);
        expect(result.lostRecords, isTrue);
        expect(result.box.containsKey('a'), isTrue);
        expect(result.box.containsKey('b'), isFalse);
        await result.box.close();
        final reopened =
            await Hive.openBox<_Item>('items', crashRecovery: false);
        expect(reopened.containsKey('a'), isTrue);
      },
    );

    test('оборванная пересборка прошлого запуска завершается', () async {
      await seed(['broken-1']);
      // Временный бокс записан целиком (есть отметка), исходный ещё не
      // наполнен — так выглядит гибель процесса посреди пересборки.
      final restore = await Hive.openBox<_Item>('items__restore');
      await restore.putAll({'a': const _Item('a'), 'b': const _Item('b')});
      await restore.close();
      final done = await Hive.openBox<String>('items__restore_done');
      await done.put('done', '1');
      await done.close();

      final result = await openCacheBox<_Item>('items');

      expect(result.lostRecords, isTrue);
      expect(result.box.keys, unorderedEquals(['a', 'b']));
      expect(await Hive.boxExists('items__restore'), isFalse);
      expect(await Hive.boxExists('items__restore_done'), isFalse);
    });

    test(
      'сбой долечивания после удаления основного файла — записи копии в '
      'памяти, неполный основной не принят за готовый',
      () async {
        await seed(['stale']);
        final restore = await Hive.openBox<_Item>('items__restore');
        await restore.putAll({'a': const _Item('a'), 'b': const _Item('b')});
        await restore.close();
        final done = await Hive.openBox<String>('items__restore_done');
        await done.put('done', '1');
        await done.close();

        final failing = _FailMainOpenHive('items');
        final result = await _ignoringOrphanedHiveErrors(
          () => openCacheBox<_Item>('items', hive: failing),
        );

        // Основной файл удалён, а наполнить не вышло: записи — из копии в
        // памяти, копия и отметка остаются для следующего запуска.
        expect(result.inMemory, isTrue);
        expect(result.lostRecords, isTrue);
        expect(result.box.keys, unorderedEquals(['a', 'b']));
        expect(await Hive.boxExists('items__restore'), isTrue);
        expect(await Hive.boxExists('items__restore_done'), isTrue);
        await result.box.close();

        // Следующий запуск долечивает пересборку.
        final next = await openCacheBox<_Item>('items');
        expect(next.box.keys, unorderedEquals(['a', 'b']));
        expect(await Hive.boxExists('items__restore'), isFalse);
      },
    );

    test('отметка не записалась — файл не тронут, записи в памяти', () async {
      await seed(['a', 'broken-1', 'b']);
      final file = File('${dir.path}/items.hive');
      final before = await file.readAsBytes();

      final result = await _ignoringOrphanedHiveErrors(
        () => openCacheBox<_Item>(
          'items',
          beforeRepair: () async => throw const FileSystemException('full'),
        ),
      );

      expect(result.inMemory, isTrue);
      expect(result.box.keys, unorderedEquals(['a', 'b']));
      expect(await file.readAsBytes(), before);
    });

    test('обрывок временного бокса выбрасывается, исходный цел', () async {
      await seed(['a', 'b']);
      // Отметки готовности нет — процесс погиб, пока писался временный.
      final restore = await Hive.openBox<_Item>('items__restore');
      await restore.put('a', const _Item('a'));
      await restore.close();

      final result = await openCacheBox<_Item>('items');

      expect(result.lostRecords, isFalse);
      expect(result.box.keys, unorderedEquals(['a', 'b']));
      expect(await Hive.boxExists('items__restore'), isFalse);
    });

    test(
      'нет места на пересборку — читаемое открыто в памяти, файл не тронут',
      () async {
        await seed(['a', 'broken-1', 'b']);
        final file = File('${dir.path}/items.hive');
        final before = await file.readAsBytes();

        final result = await _ignoringOrphanedHiveErrors(
          () => openCacheBox<_Item>('items', hive: _NoSpaceHive()),
        );

        expect(result.inMemory, isTrue);
        expect(result.lostRecords, isTrue);
        expect(result.box.keys, unorderedEquals(['a', 'b']));
        // Исходный файл со всеми записями на месте — следующий запуск
        // попробует снова, а не останется без справочника.
        expect(await file.readAsBytes(), before);
      },
    );

    test(
      'отметка готовности есть, а копии нет — основной бокс цел '
      '(ревью 01.12.2026)',
      () async {
        await seed(['a', 'b']);
        final done = await Hive.openBox<String>('items__restore_done');
        await done.put('done', '1');
        await done.close();

        final result = await _ignoringOrphanedHiveErrors(
          () => openCacheBox<_Item>('items'),
        );

        expect(result.inMemory, isFalse);
        expect(result.box.keys, unorderedEquals(['a', 'b']));
        // Основной мог остаться неполным — к полной синхронизации.
        expect(result.lostRecords, isTrue);
        expect(await Hive.boxExists('items__restore_done'), isFalse);
      },
    );

    test(
      'копия не читается целиком — основной бокс цел, копия выброшена '
      '(ревью 01.12.2026)',
      () async {
        await seed(['a', 'b']);
        final restore = await Hive.openBox<_Item>('items__restore');
        await restore.putAll({
          'c': const _Item('c'),
          'broken-1': const _Item('broken-1'),
        });
        await restore.close();
        final done = await Hive.openBox<String>('items__restore_done');
        await done.put('done', '1');
        await done.close();

        final result = await _ignoringOrphanedHiveErrors(
          () => openCacheBox<_Item>('items'),
        );

        expect(result.box.keys, unorderedEquals(['a', 'b']));
        expect(result.lostRecords, isTrue);
        expect(await Hive.boxExists('items__restore'), isFalse);
        expect(await Hive.boxExists('items__restore_done'), isFalse);
      },
    );
    test('спасти не удалось — бокс пересоздаётся пустым', () async {
      await seed(['a', 'broken-1']);

      final result = await _ignoringOrphanedHiveErrors(
        () => openCacheBox<_Item>('items', hive: _NoLazyHive()),
      );

      expect(result.recreated, isTrue);
      expect(result.lostRecords, isTrue);
      expect(result.box.isEmpty, isTrue);
    });
  });

  group('resyncRecoveredCacheBoxes', () {
    test(
      'справочникам с потерянными записями — полная синхронизация',
      () async {
        final provider = await testDataProvider();
        GlobalState.dataProvider = provider;
        for (final key in lookupEtagKeys) {
          await provider.accountStateBox.put(key, '"etag"');
        }

        await provider.resyncRecoveredCacheBoxes([
          'inventory',
          'typical_problems',
          'spare_parts',
          'equipment_states',
          'usage_units',
          'periodicity_rules',
        ]);

        expect(provider.isEquipmentWriteIncomplete, isTrue);
        expect(provider.isTypicalProblemsWriteIncomplete, isTrue);
        expect(provider.isSparePartsWriteIncomplete, isTrue);
        for (final key in lookupEtagKeys) {
          expect(provider.accountStateBox.containsKey(key), isFalse,
              reason: key);
        }
      },
    );

    test(
      'отметку на диск не записать — запуск не падает, полный проход по '
      'отметке в памяти до записи справочника (ревью 01.12.2026)',
      () async {
        final provider = await testDataProvider();
        GlobalState.dataProvider = provider;
        await provider.accountStateBox.put(lookupEtagKeys.first, '"etag"');
        // Бокс отметок закрыт — запись в него бросает, как при нехватке
        // места.
        await provider.accountStateBox.close();

        await provider.resyncRecoveredCacheBoxes(
          const ['inventory', 'typical_problems', 'spare_parts'],
        );

        expect(provider.isEquipmentWriteIncomplete, isTrue);
        expect(provider.isTypicalProblemsWriteIncomplete, isTrue);
        expect(provider.isSparePartsWriteIncomplete, isTrue);
      },
    );

    test(
      'сохранённый ETag справочника с потерями не отправляется, пока '
      'справочник не записан заново (ревью 01.12.2026)',
      () async {
        final provider = await testDataProvider();
        GlobalState.dataProvider = provider;
        await provider.accountStateBox.put('etag_equipment_states', '"e1"');
        await provider.accountStateBox.put('etag_usage_unit_types', '"u1"');

        await provider.resyncRecoveredCacheBoxes(const ['equipment_states']);
        // Отметку на диске снимает и следующая запись ETag — а условный
        // запрос всё равно уходит без него, пока справочник не записан.
        await provider.accountStateBox.put('etag_equipment_states', '"e2"');

        expect(
          provider.storedEtagFor('etag_equipment_states', 'equipment_states'),
          isNull,
        );
        expect(
          provider.storedEtagFor('etag_usage_unit_types', 'usage_units'),
          '"u1"',
        );
      },
    );

    test('полная запись справочника снимает отметку сеанса', () async {
      final provider = await testDataProvider();
      GlobalState.dataProvider = provider;

      await provider.resyncRecoveredCacheBoxes(const ['inventory']);
      await provider.markEquipmentWriteFinished();

      expect(provider.isEquipmentWriteIncomplete, isFalse);
    });

    test(
      'справочник в памяти: полный проход сеанса не снимает отметку на '
      'диске, ETag — только в памяти (ревью 01.12.2026)',
      () async {
        final provider = await testDataProvider();
        GlobalState.dataProvider = provider;

        await provider.resyncRecoveredCacheBoxes(
          const ['inventory', 'equipment_states'],
          inMemory: const ['inventory', 'equipment_states'],
        );
        expect(provider.isEquipmentWriteIncomplete, isTrue);

        await provider.markEquipmentWriteFinished();
        // В этом сеансе бокс полон — дальше дельта.
        expect(provider.isEquipmentWriteIncomplete, isFalse);
        // На диске файл неполный — следующий запуск сделает полный проход.
        expect(
          provider.accountStateBox.get('equipment_write_in_progress'),
          '1',
        );

        await provider.saveLookupEtag(
          'etag_equipment_states',
          'equipment_states',
          '"s1"',
        );
        expect(
          provider.storedEtagFor('etag_equipment_states', 'equipment_states'),
          '"s1"',
        );
        expect(
          provider.accountStateBox.containsKey('etag_equipment_states'),
          isFalse,
        );
      },
    );

    test('справочник на диске: ETag записывается, отметка сеанса снята',
        () async {
      final provider = await testDataProvider();
      GlobalState.dataProvider = provider;
      await provider.resyncRecoveredCacheBoxes(const ['usage_units']);

      await provider.saveLookupEtag(
        'etag_usage_unit_types',
        'usage_units',
        '"u2"',
      );

      expect(provider.accountStateBox.get('etag_usage_unit_types'), '"u2"');
      expect(
        provider.storedEtagFor('etag_usage_unit_types', 'usage_units'),
        '"u2"',
      );
    });

    test('задачи загружены — отдельно от оборудования (ревью 01.12.2026)',
        () async {
      final provider = await testDataProvider();
      GlobalState.dataProvider = provider;
      await provider.accountStateBox.put('equipment_full_sync_at', 'x');

      expect(provider.hasAccountData, isTrue);
      expect(provider.hasTaskData, isFalse);

      // Честно пустой ответ задач — тоже загружены.
      await provider.accountStateBox.put(DataProvider.tasksSyncedKey, 'x');
      expect(provider.hasTaskData, isTrue);
    });
    test('остальные справочники и пустой список ничего не трогают', () async {
      final provider = await testDataProvider();
      GlobalState.dataProvider = provider;
      for (final key in lookupEtagKeys) {
        await provider.accountStateBox.put(key, '"etag"');
      }

      await provider.resyncRecoveredCacheBoxes(['tasks', 'repairs']);
      await provider.resyncRecoveredCacheBoxes(const []);

      expect(provider.isEquipmentWriteIncomplete, isFalse);
      expect(provider.isTypicalProblemsWriteIncomplete, isFalse);
      expect(provider.isSparePartsWriteIncomplete, isFalse);
      for (final key in lookupEtagKeys) {
        expect(provider.accountStateBox.get(key), '"etag"', reason: key);
      }
    });
  });
}

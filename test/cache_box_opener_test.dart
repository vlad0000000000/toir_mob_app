import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/src/data/cache_box_opener.dart';
import 'package:qr_scan_industry/src/data/conditional_cache.dart';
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
      Hive.openBox<E>(name, path: path);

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

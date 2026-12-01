import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/src/data/account_data_store.dart';
import 'package:qr_scan_industry/src/data/data_provider.dart';
import 'package:qr_scan_industry/src/http/api.dart';
import 'package:qr_scan_industry/src/model/inventory_record.dart';
import 'package:qr_scan_industry/src/model/scan.dart';

import 'support/test_data_provider.dart';

/// Данные учёток на одном телефоне (решение 30.11.2026,
/// `docs/mobile-plan-components-accounts.md`, задача 3).
///
/// Сценарий из жалобы: обходчики по очереди входят на общем телефоне без
/// связи. Раньше вход другого обходчика стирал справочники, и без сети у него
/// не было ни оборудования, ни задач — сканер молчал на любой QR. Теперь у
/// каждой учётки свои данные, а смена учётки — переключение, не очистка.
InventoryRecord _equipment(String uuid) => InventoryRecord(
      id: uuid.hashCode,
      uuid: uuid,
      name: 'Оборудование $uuid',
      typeModel: null,
      serialNumber: null,
    );

/// Hive, у которого первое обычное открытие боксов [failOnce] падает (как на
/// нечитаемом файле), а временные копии для [noSpace] не создаются (как без
/// места). Остальное — настоящий Hive.
class _FlakyHive implements HiveInterface {
  _FlakyHive({required this.failOnce, required this.noSpace});

  final Set<String> failOnce;
  final Set<String> noSpace;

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
    if (bytes == null && failOnce.remove(name)) {
      throw const FormatException('нечитаемый файл');
    }
    if (noSpace.contains(name)) {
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

void main() {
  late Directory dir;

  setUpAll(() {
    Hive.registerAdapter(InventoryAdapter(), override: true);
    Hive.registerAdapter(UsageParameterAdapter(), override: true);
    Hive.registerAdapter(MaintenanceRoleAdapter(), override: true);
    Hive.registerAdapter(ScanAdapter(), override: true);
  });

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('account_scope');
    Hive.init(dir.path);
  });

  tearDown(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  group('accountScopeId', () {
    test('тот же uuid на другом сервере — другая учётка', () {
      expect(
        accountScopeId('https://a.example', 'user-1'),
        isNot(accountScopeId('https://b.example', 'user-1')),
      );
    });

    test('адрес сервера сравнивается без регистра и концевых слешей', () {
      expect(
        accountScopeId('https://A.example/', 'user-1'),
        accountScopeId('https://a.example', 'user-1'),
      );
    });
  });

  group('AccountDataStore', () {
    test(
      'бокс отметок открыт в памяти — файл справочника не переписывается '
      '(ревью 01.12.2026)',
      () async {
        final seedStore = AccountDataStore(dir.path);
        final seeded = await seedStore.open('scope-a');
        await seeded.inventory.put('eq-1', _equipment('eq-1'));
        await seeded.state.put('equipment_cursor', '2026-11-30T00:00:00Z');
        await seeded.close();
        final file =
            File('${seedStore.folderOf('scope-a')}/inventory_scope-a.hive');
        final before = await file.readAsBytes();

        // Бокс отметок не открылся и переписать его негде — он в памяти.
        // Справочник оборудования тоже не открылся с первого раза.
        final hive = _FlakyHive(
          failOnce: {'account_state_scope-a', 'inventory_scope-a'},
          noSpace: {'account_state_scope-a__restore'},
        );
        final boxes =
            await AccountDataStore(dir.path, hive: hive).open('scope-a');

        expect(boxes.inventory.keys, ['eq-1']);
        expect(boxes.recovered, contains('inventory'));
        // Справочник открыт в памяти: запись в него файл не меняет, и
        // следующий запуск снова не поверит ему без полного прохода.
        await boxes.inventory.put('eq-2', _equipment('eq-2'));
        expect(await file.readAsBytes(), before);
        await boxes.close();
      },
    );

    test('боксы учётки — в своей папке и с ключом учётки в имени', () async {
      final store = AccountDataStore(dir.path);
      final boxes = await store.open('scope-a');
      await boxes.inventory.put('eq-1', _equipment('eq-1'));
      await boxes.state.put('equipment_cursor', '2026-11-30T00:00:00Z');
      await boxes.close();

      expect(
        File('${store.folderOf('scope-a')}/inventory_scope-a.hive')
            .existsSync(),
        isTrue,
      );
      final reopened = await store.open('scope-a');
      expect(reopened.inventory.keys, ['eq-1']);
      expect(reopened.state.get('equipment_cursor'), isNotNull);
      await reopened.close();
    });

    test(
      'перенос прошлой версии: общие боксы и отметки — в учётку, чьи они',
      () async {
        final strings = await Hive.openBox<String>('strings');
        await strings.put('account_scope', 'user-1');
        await strings.put('account_scope_server', 'https://a.example');
        await strings.put('equipment_cursor', '2026-11-29T00:00:00Z');
        await strings.put('themeId', 'dark');
        final legacy = await Hive.openBox<InventoryRecord>('inventory');
        await legacy.put('eq-1', _equipment('eq-1'));
        await legacy.close();

        final store = AccountDataStore.besides(strings);
        await store.migrateLegacy(
          stringBox: strings,
          serverFallback: 'https://other.example',
          accountKeys: DataProvider.accountStateKeys,
        );

        final scope = accountScopeId('https://a.example', 'user-1');
        expect(File('${dir.path}/inventory.hive').existsSync(), isFalse);
        final boxes = await store.open(scope);
        expect(boxes.inventory.keys, ['eq-1']);
        expect(boxes.state.get('equipment_cursor'), '2026-11-29T00:00:00Z');
        // Ключ учётки ушёл из общих, настройка устройства осталась.
        expect(strings.containsKey('equipment_cursor'), isFalse);
        expect(strings.get('themeId'), 'dark');
        // Перенесённая учётка не считается давней сразу после обновления.
        expect(strings.get(accountSeenKey(scope)), isNotNull);
        await boxes.close();

        // Повторный запуск ничего не трогает.
        await store.migrateLegacy(
          stringBox: strings,
          serverFallback: 'https://other.example',
          accountKeys: DataProvider.accountStateKeys,
        );
        final again = await store.open(scope);
        expect(again.inventory.keys, ['eq-1']);
        await again.close();
      },
    );

    test('перенос без отметки учётки — в папку «без учётки»', () async {
      final strings = await Hive.openBox<String>('strings');
      final legacy = await Hive.openBox<InventoryRecord>('inventory');
      await legacy.put('eq-1', _equipment('eq-1'));
      await legacy.close();

      final store = AccountDataStore.besides(strings);
      await store.migrateLegacy(
        stringBox: strings,
        serverFallback: 'https://a.example',
        accountKeys: DataProvider.accountStateKeys,
      );

      expect(
        AccountDataStore.storedScope(strings, 'https://a.example'),
        noAccountScope,
      );
      final boxes = await store.open(noAccountScope);
      expect(boxes.inventory.keys, ['eq-1']);
      await boxes.close();
    });

    test(
      'давние учётки удаляются, текущая и недавние — нет',
      () async {
        final strings = await Hive.openBox<String>('strings');
        // Папки учёток — от прошлых запусков: открытые в этой сессии очистка
        // не трогает, поэтому создаём их отдельным хранилищем.
        final previousSession = AccountDataStore(dir.path);
        for (final scope in ['old', 'recent', 'active', 'unknown']) {
          await (await previousSession.open(scope)).close();
        }
        final now = DateTime.utc(2026, 11, 30);
        String ago(int days) =>
            now.subtract(Duration(days: days)).toIso8601String();
        await strings.put(accountSeenKey('old'), ago(31));
        await strings.put(accountSeenKey('recent'), ago(29));
        await strings.put(accountSeenKey('active'), ago(90));

        final store = AccountDataStore(dir.path);
        final removed = await store.purgeStale(
          stringBox: strings,
          activeScope: 'active',
          now: now,
        );

        expect(removed, ['old']);
        expect(Directory(store.folderOf('old')).existsSync(), isFalse);
        expect(strings.containsKey(accountSeenKey('old')), isFalse);
        expect(Directory(store.folderOf('recent')).existsSync(), isTrue);
        expect(Directory(store.folderOf('active')).existsSync(), isTrue);
        // Учётке без отметки отсчёт начинается сейчас.
        expect(Directory(store.folderOf('unknown')).existsSync(), isTrue);
        expect(strings.get(accountSeenKey('unknown')), now.toIso8601String());
      },
    );
  });

  group('DataProvider.ensureAccountScope', () {
    test(
      'обходчики по очереди: у каждого свои данные, очереди общие',
      () async {
        final provider = await testDataProvider();
        GlobalState.dataProvider = provider;

        expect(await provider.ensureAccountScope('user-a'), isTrue);
        await provider.inventoryBox.put('eq-a', _equipment('eq-a'));
        await provider.accountStateBox.put('equipment_cursor', 'a');
        provider.updateInventoryRecords();
        await provider.scanBox.put(
          'scan-a',
          Scan(
              resultStatus: 'closed',
              equipmentUuid: 'eq-a',
              ownerUuid: 'user-a'),
        );

        // Вошёл Б — справочник чистый, но данные А не стёрты.
        expect(await provider.ensureAccountScope('user-b'), isTrue);
        expect(provider.inventoryRecords, isEmpty);
        expect(provider.accountStateBox.get('equipment_cursor'), isNull);
        await provider.inventoryBox.put('eq-b', _equipment('eq-b'));
        provider.updateInventoryRecords();
        // Очередь отправки общая — запись А на месте.
        expect(provider.scanBox.containsKey('scan-a'), isTrue);

        // Вернулся А без связи — его справочник и отметки на месте.
        expect(await provider.ensureAccountScope('user-a'), isTrue);
        expect(provider.inventoryRecords.map((r) => r.uuid), ['eq-a']);
        expect(provider.accountStateBox.get('equipment_cursor'), 'a');

        // Тот же обходчик — ничего не переключается.
        expect(await provider.ensureAccountScope('user-a'), isFalse);
        expect(
          provider.activeAccountScope,
          accountScopeId(API.baseUrl, 'user-a'),
        );
      },
    );

    test('ответ синхронизации прежней учётки в новую не пишется', () async {
      final provider = await testDataProvider();
      GlobalState.dataProvider = provider;
      await provider.ensureAccountScope('user-a');
      final generation = provider.cacheGeneration;

      await provider.ensureAccountScope('user-b');

      expect(provider.isStaleCacheGeneration(generation), isTrue);
    });

    test('учётка без данных на телефоне видна до первой синхронизации',
        () async {
      final provider = await testDataProvider();
      GlobalState.dataProvider = provider;
      await provider.ensureAccountScope('user-a');
      expect(provider.hasAccountData, isFalse);

      // Дата общего прохода пишется и тогда, когда загрузка оборудования
      // упала, — по ней плашку не снимаем (ревью 01.12.2026).
      await provider.saveLastSyncDate();
      expect(provider.hasAccountData, isFalse);

      // Полный проход справочника записан целиком — данные есть, даже если
      // справочник честно пуст.
      await provider.markEquipmentFullResyncDone();
      expect(provider.hasAccountData, isTrue);

      // Другая учётка, ни разу не синхронизированная здесь, — снова пусто.
      await provider.ensureAccountScope('user-b');
      expect(provider.hasAccountData, isFalse);
    });

    test('ни uuid, ни логина — данные не переключаются', () async {
      final provider = await testDataProvider();
      GlobalState.dataProvider = provider;
      await provider.ensureAccountScope('user-a');
      final scope = provider.activeAccountScope;

      expect(await provider.ensureAccountScope(''), isFalse);
      expect(await provider.ensureAccountScope(null), isFalse);
      expect(provider.activeAccountScope, scope);
    });

    test(
      'офлайн-вход без uuid после другого обходчика — свои пустые данные, '
      'чужие осмотры не видны и не сбрасываются',
      () async {
        final provider = await testDataProvider();
        GlobalState.dataProvider = provider;
        await provider.ensureAccountScope('user-a');
        await provider.inventoryBox.put('eq-a', _equipment('eq-a'));
        provider.updateInventoryRecords();
        final scanA = Scan(
          resultStatus: 'closed',
          equipmentUuid: 'eq-a',
          ownerUuid: 'user-a',
          ownerServer: API.baseUrl,
        );
        await provider.scanBox.put(scanA.key(), scanA);
        final scopeA = provider.activeAccountScope;

        // Б входит без сети по записи прошлой версии — uuid неизвестен.
        expect(
          await provider.ensureAccountScope('', username: 'old-walker'),
          isTrue,
        );
        expect(provider.activeAccountScope, isNot(scopeA));
        expect(provider.inventoryRecords, isEmpty);
        // Запись А с владельцем — не его: не видна и не сбрасывается.
        expect(provider.isMine(scanA), isFalse);
        await provider.deleteMyScans();
        expect(provider.scanBox.containsKey(scanA.key()), isTrue);

        // Перезапуск откроет его же папку, а не данные А.
        expect(
          AccountDataStore.storedScope(provider.stringBox, API.baseUrl),
          provider.activeAccountScope,
        );
      },
    );
  });
}

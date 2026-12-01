import 'dart:io';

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
        final store = AccountDataStore(dir.path);
        for (final scope in ['old', 'recent', 'active', 'unknown']) {
          await (await store.open(scope)).close();
        }
        final now = DateTime.utc(2026, 11, 30);
        String ago(int days) =>
            now.subtract(Duration(days: days)).toIso8601String();
        await strings.put(accountSeenKey('old'), ago(31));
        await strings.put(accountSeenKey('recent'), ago(29));
        await strings.put(accountSeenKey('active'), ago(90));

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

      await provider.saveLastSyncDate();
      expect(provider.hasAccountData, isTrue);

      // Другая учётка, ни разу не синхронизированная здесь, — снова пусто.
      await provider.ensureAccountScope('user-b');
      expect(provider.hasAccountData, isFalse);
    });

    test('неизвестный uuid — данные не переключаются', () async {
      final provider = await testDataProvider();
      GlobalState.dataProvider = provider;
      await provider.ensureAccountScope('user-a');
      final scope = provider.activeAccountScope;

      expect(await provider.ensureAccountScope(''), isFalse);
      expect(await provider.ensureAccountScope(null), isFalse);
      expect(provider.activeAccountScope, scope);
    });
  });
}

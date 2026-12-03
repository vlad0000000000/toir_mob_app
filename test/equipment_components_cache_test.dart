import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/src/data/account_data_store.dart';
import 'package:qr_scan_industry/src/data/data_provider.dart';
import 'package:qr_scan_industry/src/http/api.dart';
import 'package:qr_scan_industry/src/model/component_target.dart';
import 'package:qr_scan_industry/src/model/inventory_record.dart';
import 'package:qr_scan_industry/src/model/user.dart';

import 'support/test_data_provider.dart';

/// Кэш структуры оборудования (`include=components`, бэкенд `c5d685d`):
/// компонент выбирают у станка, часто без связи.
Map<String, dynamic> _equipment(
        String uuid, List<Map<String, dynamic>> parts) =>
    {
      'id': uuid.hashCode,
      'uuid': uuid,
      'name': 'Станок $uuid',
      'type_model': 'M',
      'serial_number': 'SN',
      'usage_parameters': <dynamic>[],
      'maintenance_roles': <dynamic>[],
      'components': parts,
    };

Map<String, dynamic> _part(
  String uuid,
  String name, {
  String? parent,
  String kind = 'block',
  bool active = true,
}) =>
    {
      'uuid': uuid,
      'parent_uuid': parent,
      'kind': kind,
      'name': name,
      'position': 0,
      'is_active': active,
      'path': [name],
    };

void main() {
  group('decodeEquipmentComponents', () {
    test('разбирает массив и пропускает мусор', () {
      final parts = decodeEquipmentComponents(jsonEncode([
        _part('b-1', 'Привод'),
        {'uuid': '', 'name': 'без uuid'},
        'строка',
      ]));
      expect(parts.map((p) => p.uuid), ['b-1']);
    });

    test('пусто и нечитаемо — пустой список', () {
      expect(decodeEquipmentComponents(null), isEmpty);
      expect(decodeEquipmentComponents('{не json'), isEmpty);
    });
  });

  group('синхронизация оборудования со структурой', () {
    late Directory dir;
    late HttpServer server;
    late DataProvider provider;
    late String previousBaseUrl;
    final includes = <String?>[];
    var unsupported = false;
    var otherValidationError = false;
    var items = <Map<String, dynamic>>[];
    var deleted = <String>[];
    List<List<Map<String, dynamic>>>? pagedItems;
    Completer<void>? page2Gate;
    Completer<void>? page2Reached;

    setUp(() async {
      includes.clear();
      unsupported = false;
      otherValidationError = false;
      pagedItems = null;
      page2Gate = null;
      page2Reached = null;
      dir = await Directory.systemTemp.createTemp('equipment_components');
      Hive.init(dir.path);
      Hive.registerAdapter(UserAdapter(), override: true);
      Hive.registerAdapter(InventoryAdapter(), override: true);
      Hive.registerAdapter(UsageParameterAdapter(), override: true);
      Hive.registerAdapter(MaintenanceRoleAdapter(), override: true);
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      dotenv.testLoad(
        fileInput: 'API_ENDPOINT=http://127.0.0.1:${server.port}',
      );
      previousBaseUrl = API.baseUrl;
      API.baseUrl = 'http://127.0.0.1:${server.port}';
      API.retryConnectionNow();
      server.listen((req) async {
        await req.drain<void>();
        req.response.headers.contentType = ContentType.json;
        final params = req.uri.queryParameters;
        if (req.uri.path == '/v1/company/equipment/' &&
            params['archived'] != 'true') {
          includes.add(params['include']);
          if (params['include'] == 'structure') {
            // Данные редактора: строка синхронизации плюс код, права и
            // счётчики (`ComponentRow`).
            req.response.write(jsonEncode([
              {
                ...items.first,
                'components': [
                  for (final part in items.first['components'] as List)
                    {
                      ...part as Map<String, dynamic>,
                      'code': 'K-${part['uuid']}',
                      'description': null,
                      'can_delete': false,
                      'can_deactivate': false,
                      'delete_blocked_reason': 'no_permission',
                      'deactivate_blocked_reason': 'no_permission',
                      'direct_task_count': 0,
                    },
                ],
              },
            ]));
          } else if (params['include'] == 'components' && unsupported) {
            req.response
              ..statusCode = 422
              ..write(jsonEncode({'detail': 'include'}));
          } else if (otherValidationError) {
            req.response
              ..statusCode = 422
              ..write(jsonEncode({
                'detail': [
                  {
                    'loc': ['query', 'updated_since'],
                    'msg': 'invalid datetime',
                  }
                ],
              }));
          } else {
            final pages = pagedItems;
            if (pages != null) {
              final cursorParam = params['cursor'];
              final pageIndex = cursorParam == null ? 0 : int.parse(cursorParam);
              if (pageIndex == 1) {
                if (page2Reached != null && !page2Reached!.isCompleted) {
                  page2Reached!.complete();
                }
                if (page2Gate != null) {
                  await page2Gate!.future;
                }
              }
              final pageItems = pages[pageIndex];
              final hasNext = pageIndex + 1 < pages.length;
              req.response.write(jsonEncode({
                'items': [
                  for (final item in pageItems)
                    if (params['include'] == 'components')
                      item
                    else
                      {...item}..remove('components'),
                ],
                'deleted': const <dynamic>[],
                'next_cursor': hasNext ? '${pageIndex + 1}' : null,
                'sync_until': '2026-12-02T12:00:00Z',
              }));
            } else {
              req.response.write(jsonEncode({
                'items': [
                  for (final item in items)
                    if (params['include'] == 'components')
                      item
                    else
                      {...item}..remove('components'),
                ],
                'deleted': [
                  for (final uuid in deleted) {'uuid': uuid},
                ],
                'sync_until': '2026-12-02T12:00:00Z',
              }));
            }
          }
        } else {
          req.response.write('[]');
        }
        await req.response.close();
      });

      provider = await testDataProvider();
      GlobalState.dataProvider = provider;
      final user = User(username: 'walker1', role: 'walker')
        ..uuid = 'user-1'
        ..JWTToken = 'jwt-token-1';
      GlobalState.authUser = user;
      await provider.userBox.put('auth_user', user);
    });

    tearDown(() async {
      await server.close(force: true);
      API.baseUrl = previousBaseUrl;
      API.retryConnectionNow();
      GlobalState.authUser = null;
      await Hive.close();
      await dir.delete(recursive: true);
    });

    test('полный проход кладёт структуру каждой карточки', () async {
      items = [
        _equipment('eq-1', [
          _part('b-1', 'Привод'),
          _part('b-2', 'Рама', active: false),
        ]),
        _equipment('eq-2', []),
      ];
      deleted = [];

      await provider.syncInventory();

      expect(includes.first, 'components');
      expect(
        provider.cachedEquipmentComponents('eq-1')?.map((p) => p.uuid),
        ['b-1', 'b-2'],
      );
      expect(provider.cachedEquipmentComponents('eq-2'), isEmpty);
      expect(provider.cachedEquipmentComponents('eq-x'), isNull);
      expect(provider.equipmentComponentsMissing, isFalse);
    });

    test(
      'инкрементальный проход заменяет структуру пришедших карточек и '
      'убирает удалённые',
      () async {
        items = [
          _equipment('eq-1', [_part('b-1', 'Привод')]),
          _equipment('eq-2', [_part('b-9', 'Насос')]),
        ];
        deleted = [];
        await provider.syncInventory();

        items = [
          _equipment('eq-1', [_part('b-1', 'Привод'), _part('b-3', 'Новый')]),
        ];
        deleted = ['eq-2'];
        await provider.syncInventory();

        expect(
          provider.cachedEquipmentComponents('eq-1')?.map((p) => p.uuid),
          ['b-1', 'b-3'],
        );
        expect(provider.cachedEquipmentComponents('eq-2'), isNull);
      },
    );

    test(
      'сервер не знает include=components — оборудование без структуры, '
      'без повторных попыток в сеансе',
      () async {
        unsupported = true;
        items = [
          _equipment('eq-1', [_part('b-1', 'Привод')]),
        ];
        deleted = [];

        await provider.syncInventory();
        await provider.syncInventory();

        expect(provider.inventoryRecords.map((r) => r.uuid), ['eq-1']);
        expect(provider.equipmentComponentsUnsupported, isTrue);
        expect(provider.cachedEquipmentComponents('eq-1'), isNull);
        expect(
            includes.where((include) => include == 'components'), hasLength(1));
      },
    );

    test(
      'структура ни разу не загружалась — следующий проход полный',
      () async {
        await provider.accountStateBox
            .put('equipment_cursor', '2026-12-01T00:00:00Z');
        await provider.inventoryBox.put(
          'eq-old',
          const InventoryRecord(
            id: 1,
            uuid: 'eq-old',
            name: 'Старое',
            typeModel: null,
            serialNumber: null,
          ),
        );
        expect(provider.equipmentComponentsMissing, isTrue);
        items = [
          _equipment('eq-1', [_part('b-1', 'Привод')]),
        ];
        deleted = [];

        await provider.syncInventory();

        // Полный проход заменил справочник целиком.
        expect(provider.inventoryRecords.map((r) => r.uuid), ['eq-1']);
        expect(provider.equipmentComponentsMissing, isFalse);
      },
    );

    test(
      '422 по другому параметру не отключает include=components',
      () async {
        otherValidationError = true;
        await provider.syncInventory();
        expect(provider.equipmentComponentsUnsupported, isFalse);
      },
    );

    test(
      'equipment_components в памяти не пишет дисковую отметку, но завершает '
      'полный проход в текущем сеансе',
      () async {
        await provider.resyncRecoveredCacheBoxes(
          const [],
          inMemory: const [AccountDataStore.equipmentComponentsBox],
        );
        expect(provider.isEquipmentWriteIncomplete, isTrue);
        expect(provider.equipmentComponentsMissing, isTrue);

        items = [
          _equipment('eq-1', [_part('b-1', 'Привод')]),
        ];
        deleted = [];
        await provider.syncInventory();

        // В текущем сеансе структура загружена и не гоняет повторный полный проход.
        expect(provider.equipmentComponentsMissing, isFalse);
        expect(provider.isEquipmentWriteIncomplete, isFalse);
        // На диске отметки готовности нет, а незавершённая запись сохранена
        // до следующего холодного старта.
        expect(provider.accountStateBox.containsKey('equipment_components_at'),
            isFalse);
        expect(provider.accountStateBox.get('equipment_write_in_progress'), '1');
      },
    );

    test(
      'cacheEquipmentComponentsRaw обновляет кэш и двигает inventoryRevision',
      () async {
        final before = provider.inventoryRevision.value;
        await provider.cacheEquipmentComponentsRaw(
          'eq-1',
          jsonEncode([_part('b-1', 'Привод')]),
          generation: provider.cacheGeneration,
        );
        expect(
          provider.cachedEquipmentComponents('eq-1')?.map((p) => p.uuid),
          ['b-1'],
        );
        expect(provider.inventoryRevision.value, before + 1);
      },
    );

    test(
      'структура формы ремонта: коды — в ответе, в кэш — ровно строка '
      'синхронизации, повторная запись не двигает inventoryRevision',
      () async {
        items = [
          _equipment('eq-1', [_part('b-1', 'Привод')]),
        ];
        deleted = [];
        await provider.syncInventory();
        final synced = provider.equipmentComponentBox!.get('eq-1');

        final result = await API().getEquipmentComponents('eq-1');

        expect(result.components.single.code, 'K-b-1');
        expect(result.rawJson, synced);
        final before = provider.inventoryRevision.value;
        await provider.cacheEquipmentComponentsRaw(
          'eq-1',
          result.rawJson!,
          generation: provider.cacheGeneration,
        );
        expect(provider.inventoryRevision.value, before);
      },
    );

    test(
      'полный проход обновляет структуру без clear(), удаляет исчезнувшие '
      'карточки и при незавершённой записи сохраняет прошлый снимок',
      () async {
        items = [
          _equipment('eq-1', [_part('b-1', 'Привод')]),
          _equipment('eq-old', [_part('b-old', 'Старый блок')]),
        ];
        deleted = [];
        await provider.syncInventory();
        expect(provider.cachedEquipmentComponents('eq-1')?.single.uuid, 'b-1');
        expect(
          provider.cachedEquipmentComponents('eq-old')?.single.uuid,
          'b-old',
        );

        // Имитируем остановку следующего полного прохода после
        // markEquipmentWriteStarted() до обновления структуры: прошлый снимок
        // не стёрт, и после холодного офлайн-старта структура доступна.
        await provider.markEquipmentWriteStarted();
        await Hive.close();
        provider = await testDataProvider();
        GlobalState.dataProvider = provider;
        expect(provider.isEquipmentWriteIncomplete, isTrue);
        expect(provider.cachedEquipmentComponents('eq-1')?.single.uuid, 'b-1');

        // Завершённый полный проход обновляет eq-1 и удаляет исчезнувший eq-old.
        items = [
          _equipment('eq-1', [_part('b-2', 'Новый привод')]),
        ];
        await provider.syncInventory();
        expect(provider.isEquipmentWriteIncomplete, isFalse);
        expect(provider.cachedEquipmentComponents('eq-1')?.single.uuid, 'b-2');
        expect(provider.cachedEquipmentComponents('eq-old'), isNull);
      },
    );

    test(
      'задержавшаяся вторая страница синхронизации не затирает более свежую '
      'структуру из cacheEquipmentComponentsRaw',
      () async {
        page2Gate = Completer<void>();
        page2Reached = Completer<void>();
        pagedItems = [
          [
            _equipment('eq-1', [
              _part('b-1', 'Привод'),
              _part('n-1', 'Узел', parent: 'b-1', kind: 'node', active: true),
            ]),
          ],
          [
            _equipment('eq-2', [_part('b-2', 'Корпус')]),
          ],
        ];

        final syncFuture = provider.syncInventory();
        await page2Reached!.future;

        // Пока грузится 2-я страница, экран ремонта получил свежую карточку
        // eq-1, где узел n-1 уже деактивирован.
        final freshRaw = jsonEncode([
          _part('b-1', 'Привод'),
          _part('n-1', 'Узел', parent: 'b-1', kind: 'node', active: false),
        ]);
        final reqSeq = provider.beginEquipmentStructureWindow();
        try {
          await provider.cacheEquipmentComponentsRaw(
            'eq-1',
            freshRaw,
            generation: provider.cacheGeneration,
            requestSeq: reqSeq,
          );
        } finally {
          provider.endEquipmentStructureWindow(reqSeq);
        }

        page2Gate!.complete();
        await syncFuture;

        // У eq-1 осталась свежая структура (n-1 неактивен), а eq-2 дописался.
        final eq1Parts = provider.cachedEquipmentComponents('eq-1')!;
        expect(
          eq1Parts.firstWhere((p) => p.uuid == 'n-1').isActive,
          isFalse,
        );
        expect(provider.cachedEquipmentComponents('eq-2')?.single.uuid, 'b-2');
      },
    );

    test(
      'полный проход обновляет inventoryBox без clear(), убирает устаревшие '
      'ключи и при незавершённой записи сохраняет справочник офлайн',
      () async {
        items = [
          _equipment('eq-1', [_part('b-1', 'Привод')]),
          _equipment('eq-old', [_part('b-old', 'Старый блок')]),
        ];
        deleted = [];
        await provider.syncInventory();
        expect(provider.inventoryBox.containsKey('eq-1'), isTrue);
        expect(provider.inventoryBox.containsKey('eq-old'), isTrue);
        expect(provider.hasAccountData, isTrue);

        // Старый числовой ключ из прошлой версии тоже должен убираться при
        // завершении полного прохода без промежуточной очистки бокса.
        await provider.inventoryBox.put(
          999,
          const InventoryRecord(
            id: 999,
            uuid: 'eq-legacy',
            name: 'Старый ключ',
            typeModel: 'M',
            serialNumber: 'SN',
          ),
        );

        // Имитируем остановку полного прохода после markEquipmentWriteStarted():
        // справочник не стёрт, и после холодного офлайн-старта eq-1 доступен.
        await provider.markEquipmentWriteStarted();
        await Hive.close();
        provider = await testDataProvider();
        GlobalState.dataProvider = provider;
        expect(provider.isEquipmentWriteIncomplete, isTrue);
        expect(
          provider.inventoryRecords.any((r) => r.uuid == 'eq-1'),
          isTrue,
        );
        expect(provider.hasAccountData, isTrue);

        // А если справочник реально пуст при незавершённой записи, старая
        // отметка equipment_full_sync_at не скрывает отсутствие данных.
        await provider.inventoryBox.clear();
        expect(provider.hasAccountData, isFalse);

        // Завершённый полный проход восстанавливает eq-1 и удаляет eq-old и 999.
        items = [
          _equipment('eq-1', [_part('b-2', 'Новый привод')]),
        ];
        await provider.syncInventory();
        expect(provider.isEquipmentWriteIncomplete, isFalse);
        expect(provider.inventoryBox.keys.toList(), ['eq-1']);
        expect(provider.hasAccountData, isTrue);
      },
    );
  });
}

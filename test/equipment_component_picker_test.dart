import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/src/design/app_theme.dart';
import 'package:qr_scan_industry/src/http/api.dart';
import 'package:qr_scan_industry/src/model/component_target.dart';
import 'package:qr_scan_industry/src/model/inventory_record.dart';
import 'package:qr_scan_industry/src/model/user.dart';
import 'package:qr_scan_industry/src/repairs/create_repair_screen.dart';
import 'package:qr_scan_industry/src/repairs/equipment_component_picker.dart';
import 'package:qr_scan_industry/src/widgets/component_path_text.dart';
import 'package:qr_scan_industry/strings.dart';

import 'support/test_data_provider.dart';

const _blockDrive = EquipmentComponentItem(
  uuid: 'b-drive',
  kind: 'block',
  name: 'Привод',
  code: 'DRIVE',
  position: 1,
  isActive: true,
  path: ['Привод'],
);

const _nodeDrum = EquipmentComponentItem(
  uuid: 'n-drum',
  parentUuid: 'b-drive',
  kind: 'node',
  name: 'Натяжной барабан НБ-1',
  code: 'NB-1',
  position: 1,
  isActive: true,
  path: ['Привод', 'Натяжной барабан НБ-1'],
);

const _nodeRoller = EquipmentComponentItem(
  uuid: 'n-roller',
  parentUuid: 'b-drive',
  kind: 'node',
  name: 'Ролик опорный',
  code: 'ROL-2',
  position: 2,
  isActive: true,
  path: ['Привод', 'Ролик опорный'],
);

Widget _wrap(Widget child, {double width = 360}) {
  return MaterialApp(
    theme: AppTheme.lightTheme,
    home: MediaQuery(
      data: MediaQueryData(size: Size(width, 800)),
      child: Scaffold(
        body: SizedBox(width: width, child: child),
      ),
    ),
  );
}

void main() {
  group('EquipmentComponentField', () {
    testWidgets('показывает «Всё оборудование» и иконку куба по умолчанию',
        (tester) async {
      await tester.pumpWidget(_wrap(
        EquipmentComponentField(
          component: null,
          isLoading: false,
          onTap: () {},
        ),
      ));

      expect(find.text(RepairStrings.componentAllEquipment), findsOneWidget);
      expect(find.byType(SvgPicture), findsOneWidget);
      expect(find.byIcon(Icons.close_rounded), findsNothing);
    });

    testWidgets('показывает квадрат для блока, круг для узла и сброс',
        (tester) async {
      var cleared = false;
      await tester.pumpWidget(_wrap(
        EquipmentComponentField(
          component: _blockDrive,
          isLoading: false,
          onTap: () {},
          onClear: () => cleared = true,
        ),
      ));

      expect(
          find.byIcon(Icons.check_box_outline_blank_rounded), findsOneWidget);
      expect(find.text('Привод', findRichText: true), findsOneWidget);

      await tester.tap(find.byTooltip(RepairStrings.componentClearTooltip));
      expect(cleared, isTrue);

      await tester.pumpWidget(_wrap(
        EquipmentComponentField(
          component: _nodeDrum,
          isLoading: false,
          onTap: () {},
          onClear: () {},
        ),
      ));

      expect(find.byIcon(Icons.radio_button_unchecked_rounded), findsOneWidget);
      expect(find.byType(ComponentPathChevron), findsOneWidget);
      expect(find.textContaining('Привод', findRichText: true), findsOneWidget);
      expect(
        find.textContaining('Натяжной барабан НБ-1', findRichText: true),
        findsOneWidget,
      );
    });
  });

  group('EquipmentComponentPickerSheet', () {
    testWidgets('отображает дерево с иконками, сворачиванием и поиском',
        (tester) async {
      final state = ValueNotifier<EquipmentComponentsLoadState>(
        const EquipmentComponentsLoadState.ready([
          _blockDrive,
          _nodeDrum,
          _nodeRoller,
        ]),
      );
      addTearDown(state.dispose);

      await tester.pumpWidget(_wrap(
        EquipmentComponentPickerSheet(
          loadState: state,
          selectedUuid: null,
          onRetry: () {},
        ),
      ));

      expect(
          find.text(RepairStrings.componentAllEquipmentOption), findsOneWidget);
      expect(find.byType(SvgPicture), findsOneWidget);
      expect(
          find.byIcon(Icons.check_box_outline_blank_rounded), findsOneWidget);
      expect(
          find.byIcon(Icons.radio_button_unchecked_rounded), findsNWidgets(2));
      expect(find.text('Привод  DRIVE', findRichText: true), findsOneWidget);
      expect(
        find.text('Натяжной барабан НБ-1  NB-1', findRichText: true),
        findsOneWidget,
      );

      // Сворачиваем блок — дочерние узлы скрываются.
      await tester.tap(find.byIcon(Icons.keyboard_arrow_down_rounded));
      await tester.pump();
      expect(
        find.text('Натяжной барабан НБ-1  NB-1', findRichText: true),
        findsNothing,
      );
      expect(find.byIcon(Icons.keyboard_arrow_right_rounded), findsOneWidget);

      // Поиск по коду автоматически раскрывает нужную ветку.
      await tester.enterText(find.byType(TextField), 'rol-2');
      await tester.pump();
      expect(find.text('Привод  DRIVE', findRichText: true), findsOneWidget);
      expect(
        find.text('Ролик опорный  ROL-2', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.text('Натяжной барабан НБ-1  NB-1', findRichText: true),
        findsNothing,
      );

      // Несуществующий запрос — сообщение «Компоненты не найдены».
      await tester.enterText(find.byType(TextField), 'нет-такого');
      await tester.pump();
      expect(find.text(RepairStrings.componentNothingFound), findsOneWidget);
    });

    testWidgets('передаёт выбранный компонент и «Всё оборудование» при клике',
        (tester) async {
      final state = ValueNotifier<EquipmentComponentsLoadState>(
        const EquipmentComponentsLoadState.ready([_blockDrive, _nodeDrum]),
      );
      addTearDown(state.dispose);

      EquipmentComponentChoice? result;
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.lightTheme,
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () async {
                result = await showEquipmentComponentPicker(
                  context,
                  loadState: state,
                  selectedUuid: _blockDrive.uuid,
                  onRetry: () {},
                );
              },
              child: const Text('Открыть'),
            ),
          ),
        ),
      ));

      await tester.tap(find.text('Открыть'));
      await tester.pumpAndSettle();

      await tester
          .tap(find.text('Натяжной барабан НБ-1  NB-1', findRichText: true));
      await tester.pumpAndSettle();
      expect(result?.component?.uuid, _nodeDrum.uuid);

      await tester.tap(find.text('Открыть'));
      await tester.pumpAndSettle();

      await tester.tap(find.text(RepairStrings.componentAllEquipmentOption));
      await tester.pumpAndSettle();
      expect(result, isNotNull);
      expect(result!.component, isNull);
    });

    testWidgets('показывает состояния загрузки, пусто, 403 и ошибки с повтором',
        (tester) async {
      var retried = 0;
      final state = ValueNotifier<EquipmentComponentsLoadState>(
        const EquipmentComponentsLoadState.loading(),
      );
      addTearDown(state.dispose);

      await tester.pumpWidget(_wrap(
        EquipmentComponentPickerSheet(
          loadState: state,
          selectedUuid: null,
          onRetry: () => retried++,
        ),
      ));

      expect(find.text(RepairStrings.componentLoading), findsOneWidget);

      state.value = const EquipmentComponentsLoadState.denied();
      await tester.pump();
      expect(find.text(RepairStrings.componentDenied), findsOneWidget);

      state.value = const EquipmentComponentsLoadState.error('Сбой сети');
      await tester.pump();
      expect(find.text('Сбой сети'), findsOneWidget);
      await tester.tap(find.text(RepairStrings.componentRetry));
      expect(retried, 1);

      state.value = const EquipmentComponentsLoadState.ready([]);
      await tester.pump();
      expect(find.text(RepairStrings.componentEmpty), findsOneWidget);
      // При пустой структуре «Всё оборудование» всё равно доступно.
      expect(
        find.text(RepairStrings.componentAllEquipmentOption),
        findsOneWidget,
      );

      state.value = const EquipmentComponentsLoadState.ready([], found: false);
      await tester.pump();
      expect(
        find.text(RepairStrings.componentStructureUnavailable),
        findsOneWidget,
      );
    });

    testWidgets('обновляет подсветку выбора при сбросе через listenable',
        (tester) async {
      final state = ValueNotifier<EquipmentComponentsLoadState>(
        const EquipmentComponentsLoadState.ready([_blockDrive, _nodeDrum]),
      );
      final selectedUuid = ValueNotifier<String?>(_nodeDrum.uuid);
      addTearDown(state.dispose);
      addTearDown(selectedUuid.dispose);

      await tester.pumpWidget(_wrap(
        EquipmentComponentPickerSheet(
          loadState: state,
          selectedUuidListenable: selectedUuid,
          onRetry: () {},
        ),
      ));

      expect(find.byIcon(Icons.check_rounded), findsOneWidget);
      selectedUuid.value = null;
      await tester.pump();
      expect(find.byIcon(Icons.check_rounded), findsOneWidget);
    });

    testWidgets(
      'поддерживает кастомную подпись пункта сброса и автообновление при открытии без кнопки refresh',
      (tester) async {
        final state = ValueNotifier<EquipmentComponentsLoadState>(
          const EquipmentComponentsLoadState.ready([_blockDrive, _nodeDrum]),
        );
        final refreshing = ValueNotifier<bool>(true);
        addTearDown(state.dispose);
        addTearDown(refreshing.dispose);
        var refreshCalls = 0;

        await tester.pumpWidget(_wrap(
          EquipmentComponentPickerSheet(
            loadState: state,
            isRefreshing: refreshing,
            resetOptionLabel: 'Цель задачи',
            onOpenRefresh: () => refreshCalls++,
            onRetry: () {},
          ),
        ));

        expect(find.text('Цель задачи'), findsOneWidget);
        expect(
          find.text(RepairStrings.componentAllEquipmentOption),
          findsNothing,
        );
        expect(find.byIcon(Icons.refresh_rounded), findsNothing);
        await tester.pump();
        expect(refreshCalls, 1);
        expect(find.byType(LinearProgressIndicator), findsOneWidget);
      },
    );

    testWidgets(
      'регрессия: закрытие шторки с открытой клавиатурой не роняет Overlay на disposed ValueNotifier и _dependents.isEmpty',
      (tester) async {
        var disposedCount = 0;
        EquipmentComponentChoice? picked;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () async {
                    final loadState = ValueNotifier(
                      const EquipmentComponentsLoadState.ready(
                        [_blockDrive, _nodeDrum],
                        found: true,
                      ),
                    );
                    final isRefreshing = ValueNotifier<bool>(false);
                    picked = await showEquipmentComponentPicker(
                      context,
                      loadState: loadState,
                      isRefreshing: isRefreshing,
                      onRetry: () {},
                      onDisposed: () {
                        disposedCount++;
                        loadState.dispose();
                        isRefreshing.dispose();
                      },
                    );
                  },
                  child: const Text('open_picker'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('open_picker'));
        await tester.pumpAndSettle();

        // Открываем клавиатуру (поиск внутри шторки).
        await tester.tap(find.byType(TextField));
        tester.view.viewInsets = const FakeViewPadding(bottom: 300);
        addTearDown(tester.view.resetViewInsets);
        await tester.pumpAndSettle();

        // Выбираем компонент — шторка начинает анимацию закрытия.
        await tester.tap(find.textContaining(_blockDrive.name));
        await tester.pump(const Duration(milliseconds: 50));
        expect(picked?.component?.uuid, _blockDrive.uuid);
        // Пока шторка ещё в анимации закрытия, нотификаторы не освобождены.
        expect(disposedCount, 0);

        // Клавиатура сворачивается прямо во время анимации закрытия шторки.
        tester.view.viewInsets = FakeViewPadding.zero;
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(disposedCount, 1);
      },
    );
  });

  group('CreateRepairScreen — фоновое обновление и сохранение кодов', () {
    late Directory dir;
    late HttpServer server;
    late String previousBaseUrl;

    late Completer<void> gate;
    late Completer<void> structureRequested;

    setUp(() async {
      gate = Completer<void>();
      structureRequested = Completer<void>();
      dir = await Directory.systemTemp.createTemp('create_repair_components');
      Hive.init(dir.path);
      Hive.registerAdapter(UserAdapter(), override: true);
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        await req.drain<void>();
        req.response.persistentConnection = false;
        req.response.headers.contentType = ContentType.json;
        if (req.uri.path == '/v1/company/equipment/' &&
            req.uri.queryParameters['include'] == 'structure' &&
            req.uri.queryParameters['equipment_uuids'] == 'eq-1') {
          if (!structureRequested.isCompleted) {
            structureRequested.complete();
          }
          await gate.future;
          req.response.write(jsonEncode([
            {
              'id': 1,
              'uuid': 'eq-1',
              'name': 'Станок 1',
              'components': [
                {
                  'uuid': 'b-1',
                  'parent_uuid': null,
                  'kind': 'block',
                  'name': 'Привод',
                  'code': 'K-B1',
                  'position': 0,
                  'is_active': true,
                  'path': ['Привод'],
                },
                {
                  'uuid': 'n-1',
                  'parent_uuid': 'b-1',
                  'kind': 'node',
                  'name': 'Новый узел',
                  'code': 'K-N1',
                  'position': 0,
                  'is_active': true,
                  'path': ['Привод', 'Новый узел'],
                },
              ],
            },
          ]));
        } else {
          req.response.write('[]');
        }
        await req.response.close();
      });
      dotenv.testLoad(
        fileInput: 'API_ENDPOINT=http://127.0.0.1:${server.port}',
      );
      previousBaseUrl = API.baseUrl;
      API.baseUrl = 'http://127.0.0.1:${server.port}';
      API.retryConnectionNow();
      // Открываем бокс структуры в памяти: в `testWidgets` запись в файловый
      // бокс Hive из зоны `FakeAsync` может задерживать `Hive.close()`.
      await Hive.openBox<String>('equipment_components', bytes: Uint8List(0));
      final p = await testDataProvider();
      GlobalState.dataProvider = p;
      final user = User(username: 'walker1', role: 'walker')
        ..uuid = 'user-1'
        ..JWTToken = 'jwt-token-1';
      GlobalState.authUser = user;
      await p.userBox.put('auth_user', user);
      await p.equipmentComponentBox!.put(
        'eq-1',
        jsonEncode([
          {
            'uuid': 'b-1',
            'parent_uuid': null,
            'kind': 'block',
            'name': 'Привод',
            'position': 0,
            'is_active': true,
            'path': ['Привод'],
          },
        ]),
      );
      // Инициализируем ленивый `API._client` в корневой зоне до входа в
      // `FakeAsync` виджет-теста, чтобы `HttpClient` не привязывался к ней.
      final previousOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      try {
        await API().getEquipmentComponents('__warmup__');
      } finally {
        HttpOverrides.global = previousOverrides;
      }
      API.retryConnectionNow();
    });

    tearDown(() async {
      if (!gate.isCompleted) gate.complete();
      await server.close(force: true);
      API.baseUrl = previousBaseUrl;
      API.retryConnectionNow();
      GlobalState.authUser = null;
      await GlobalState.dataProvider.userBox.flush();
      await Hive.close();
      await dir.delete(recursive: true);
    });

    testWidgets(
      'чужой inventoryRevision не отменяет silentRefresh, а офлайн-откат '
      'кнопки «Обновить» сохраняет загруженные коды компонентов',
      (tester) async {
        // TestWidgetsFlutterBinding ставит свой HttpOverrides после setUp —
        // сбрасываем его внутри тела testWidgets.
        final previousOverrides = HttpOverrides.current;
        HttpOverrides.global = null;
        addTearDown(() => HttpOverrides.global = previousOverrides);

        final provider = GlobalState.dataProvider;

        const equipment = InventoryRecord(
          id: 1,
          uuid: 'eq-1',
          name: 'Станок 1',
          typeModel: 'M1',
          serialNumber: 'S1',
        );

        await tester.pumpWidget(MaterialApp(
          theme: AppTheme.lightTheme,
          home: const CreateRepairScreen(equipment: equipment),
        ));

        // В testWidgets `IOClient.send` чередует реальный ввод-вывод с
        // микрозадачами зоны `FakeAsync`, поэтому дожидаемся запроса короткими
        // шагами `runAsync` + `pump`.
        for (var i = 0; i < 40 && !structureRequested.isCompleted; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)),
          );
          await tester.pump();
        }
        expect(structureRequested.isCompleted, isTrue);

        // Пока летит `silentRefresh`, приходит чужое событие `inventoryRevision`
        // (структура `eq-1` в кэше не менялась).
        provider.inventoryRevision.value++;
        await tester.pump();

        // Отпускаем ответ сервера: он НЕ должен быть отброшен.
        gate.complete();
        for (var i = 0; i < 40; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)),
          );
          await tester.pump();
          if (provider.cachedEquipmentComponentsRaw('eq-1')?.contains('n-1') ==
              true) {
            break;
          }
        }
        expect(
          provider.cachedEquipmentComponentsRaw('eq-1'),
          contains('n-1'),
        );
        await tester.pump(const Duration(milliseconds: 300));

        // Открываем шторку выбора компонента: видны новый узел и коды.
        await tester.ensureVisible(find.byType(EquipmentComponentField));
        await tester.pump();
        await tester.tap(find.byType(EquipmentComponentField));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        expect(find.byType(EquipmentComponentPickerSheet), findsOneWidget);
        expect(find.byIcon(Icons.refresh_rounded), findsNothing);
        // Даём автообновлению при открытии шторки завершиться до закрытия.
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump();
        expect(find.textContaining('Новый узел'), findsOneWidget);
        expect(find.textContaining('K-B1'), findsOneWidget);
        expect(find.textContaining('K-N1'), findsOneWidget);

        // Имитируем пропажу сети и повторно открываем шторку: автообновление
        // при открытии не ломает кэш и сохраняет показанные коды.
        Navigator.of(tester.element(find.byType(EquipmentComponentPickerSheet)))
            .pop();
        await tester.pumpAndSettle();
        API.simulateOffline = true;
        addTearDown(() => API.simulateOffline = false);
        await tester.tap(find.byType(EquipmentComponentField));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        expect(find.textContaining('Новый узел'), findsOneWidget);
        expect(find.textContaining('K-B1'), findsOneWidget);
        expect(find.textContaining('K-N1'), findsOneWidget);

        await tester.pumpWidget(const SizedBox());
        await tester.pump();
        // Даём асинхронной записи `equipmentComponentBox.put` из зоны
        // `FakeAsync` освободить файловый замок Hive до `tearDown`.
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
      },
    );

    testWidgets(
      'устаревший ответ ручного «Обновить» не показывает отключённый узел '
      'поверх более свежего кэша синхронизации',
      (tester) async {
        final previousOverrides = HttpOverrides.current;
        HttpOverrides.global = null;
        addTearDown(() => HttpOverrides.global = previousOverrides);

        final provider = GlobalState.dataProvider;
        // Очищаем кэш, чтобы открытие экрана пошло через состояние loading
        // (как при ручном «Обновить» или пустом кэше).
        await tester.runAsync(
          () => provider.equipmentComponentBox!.delete('eq-1'),
        );

        const equipment = InventoryRecord(
          id: 1,
          uuid: 'eq-1',
          name: 'Станок 1',
          typeModel: 'M1',
          serialNumber: 'S1',
        );

        await tester.pumpWidget(MaterialApp(
          theme: AppTheme.lightTheme,
          home: const CreateRepairScreen(equipment: equipment),
        ));

        for (var i = 0; i < 40 && !structureRequested.isCompleted; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)),
          );
          await tester.pump();
        }
        expect(structureRequested.isCompleted, isTrue);

        // Пока форма ждёт ответ `include=structure` (в состоянии loading),
        // приходит более свежий проход синхронизации: узел `n-1` деактивирован,
        // а появился активный `n-2` («Свежий узел»).
        final fresherRaw = jsonEncode([
          {
            'uuid': 'b-1',
            'parent_uuid': null,
            'kind': 'block',
            'name': 'Привод',
            'position': 0,
            'is_active': true,
            'path': ['Привод'],
          },
          {
            'uuid': 'n-1',
            'parent_uuid': 'b-1',
            'kind': 'node',
            'name': 'Новый узел',
            'position': 0,
            'is_active': false,
            'path': ['Привод', 'Новый узел'],
          },
          {
            'uuid': 'n-2',
            'parent_uuid': 'b-1',
            'kind': 'node',
            'name': 'Свежий узел',
            'position': 1,
            'is_active': true,
            'path': ['Привод', 'Свежий узел'],
          },
        ]);
        await tester.runAsync(() async {
          final syncSeq = provider.beginEquipmentStructureWindow();
          try {
            await provider.cacheEquipmentComponentsRaw(
              'eq-1',
              fresherRaw,
              generation: provider.cacheGeneration,
              requestSeq: syncSeq,
            );
          } finally {
            provider.endEquipmentStructureWindow(syncSeq);
          }
        });
        await tester.pump();

        // Открываем шторку, пока форма ещё в состоянии `loading`, затем
        // отпускаем задержавшийся старый ответ (где `n-1` ещё активен):
        // форма должна отбросить его и показать свежее дерево из кэша.
        await tester.ensureVisible(find.byType(EquipmentComponentField));
        await tester.pump();
        await tester.tap(find.byType(EquipmentComponentField));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.byType(EquipmentComponentPickerSheet), findsOneWidget);

        gate.complete();
        for (var i = 0; i < 40; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)),
          );
          await tester.pump();
          if (find.textContaining('Свежий узел').evaluate().isNotEmpty) {
            break;
          }
        }

        expect(find.textContaining('Свежий узел'), findsOneWidget);
        expect(find.textContaining('Новый узел'), findsNothing);

        await tester.pumpWidget(const SizedBox());
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
      },
    );
  });
}

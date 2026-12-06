import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hive_ce/hive.dart';
import 'package:provider/provider.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/settings.dart';
import 'package:qr_scan_industry/src/data/data_provider.dart';
import 'package:qr_scan_industry/src/http/api.dart';
import 'package:qr_scan_industry/src/model/inventory_record.dart';
import 'package:qr_scan_industry/src/model/scan.dart';
import 'package:qr_scan_industry/src/model/user.dart';
import 'package:qr_scan_industry/src/qr/qr_result_screen.dart';

import 'support/test_data_provider.dart';

final Uint8List _tinyPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);

InventoryRecord _machine() => const InventoryRecord(
      id: 7,
      uuid: 'eq-photo-7',
      name: 'Насос №7',
      typeModel: 'P-7',
      serialNumber: 'SN-7',
      state: 'working',
    );

void main() {
  late Directory dir;
  late String previousBaseUrl;

  setUpAll(() {
    Hive
      ..registerAdapter(UserAdapter(), override: true)
      ..registerAdapter(ScanAdapter(), override: true)
      ..registerAdapter(InventoryAdapter(), override: true)
      ..registerAdapter(UsageParameterAdapter(), override: true);
  });

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('photo_counter_a7_');
    Hive.init(dir.path);
    dotenv.testLoad(fileInput: 'API_ENDPOINT=http://127.0.0.1:9');
    previousBaseUrl = API.baseUrl;
    API.baseUrl = 'http://127.0.0.1:9';
    API.simulateOffline = true;
  });

  tearDown(() async {
    API.simulateOffline = false;
    API.baseUrl = previousBaseUrl;
    GlobalState.authUser = null;
    await Hive.close();
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  testWidgets(
    'счётчик фото синхронно обновляется с миниатюрами: 0 → 1 → 2 → 1 и отмена пикера (A7)',
    (tester) async {
      final machine = _machine();
      final dp = (await tester.runAsync(() async {
        await signInBeforeProvider(uuid: 'user-a');
        await Hive.openBox<String>('strings', bytes: Uint8List(0));
        await Hive.openBox<String>('account_state', bytes: Uint8List(0));
        await Hive.openBox<Scan>('scans', bytes: Uint8List(0));
        await Hive.openBox<InventoryRecord>('inventory', bytes: Uint8List(0));
        final provider = await testDataProvider();
        await provider.inventoryBox.put(machine.uuid, machine);
        return provider;
      }))!;
      GlobalState.dataProvider = dp;
      Settings.dataProvider = dp;

      // Последовательность ответов подменённого picker:
      // 1) отмена (null) -> остаётся 0 из 3
      // 2) снимок 1 -> 1 из 3
      // 3) отмена (null) -> остаётся 1 из 3
      // 4) снимок 2 -> 2 из 3
      final responses = <Uint8List?>[null, _tinyPng, null, _tinyPng];
      var callIdx = 0;

      final router = GoRouter(
        initialLocation: '/qr_result',
        routes: [
          GoRoute(
            path: '/qr_result',
            builder: (_, __) => QRResultScreen(
              machine,
              openDateTime: '2026-12-06T10:00:00Z',
              photoBytesPicker: () async {
                if (callIdx >= responses.length) return null;
                return responses[callIdx++];
              },
            ),
          ),
        ],
      );
      addTearDown(router.dispose);

      await tester.pumpWidget(
        Provider<DataProvider>.value(
          value: dp,
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.pumpAndSettle();

      // Прокручиваем к секции «Фото».
      final addPhotoBtn = find.text('Добавить фото');
      await tester.ensureVisible(addPhotoBtn);
      await tester.pumpAndSettle();

      expect(find.text('0 из 3'), findsOneWidget);
      expect(find.byType(Image), findsNothing);

      // 1. Отмена выбора фото: остаётся 0 из 3.
      await tester.tap(addPhotoBtn);
      await tester.pumpAndSettle();
      expect(find.text('0 из 3'), findsOneWidget);
      expect(find.byType(Image), findsNothing);

      // 2. Переход 0 → 1: миниатюра и подпись «1 из 3» появляются вместе.
      await tester.tap(addPhotoBtn);
      await tester.pumpAndSettle();
      expect(find.text('1 из 3'), findsOneWidget);
      expect(find.text('0 из 3'), findsNothing);
      expect(find.byType(Image), findsOneWidget);

      // 3. Отмена на втором слоте: остаётся 1 из 3.
      final emptySlot = find.byIcon(Icons.add_a_photo_outlined).first;
      await tester.tap(emptySlot);
      await tester.pumpAndSettle();
      expect(find.text('1 из 3'), findsOneWidget);
      expect(find.byType(Image), findsOneWidget);

      // 4. Переход 1 → 2: две миниатюры и «2 из 3».
      await tester.tap(find.byIcon(Icons.add_a_photo_outlined).first);
      await tester.pumpAndSettle();
      expect(find.text('2 из 3'), findsOneWidget);
      expect(find.byType(Image), findsNWidgets(2));

      // 5. Переход 2 → 1 (удаление через превью): одна миниатюра и «1 из 3».
      await tester.tap(find.byType(Image).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Удалить'));
      await tester.pumpAndSettle();
      expect(find.text('1 из 3'), findsOneWidget);
      expect(find.byType(Image), findsOneWidget);
    },
  );
}

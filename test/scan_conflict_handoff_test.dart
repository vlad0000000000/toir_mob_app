import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/src/design/app_theme.dart';
import 'package:qr_scan_industry/src/http/api.dart';
import 'package:qr_scan_industry/src/model/scan.dart';
import 'package:qr_scan_industry/src/model/spare_part.dart';
import 'package:qr_scan_industry/src/model/user.dart';
import 'package:qr_scan_industry/src/qr/scan_conflict_screen.dart';
import 'package:qr_scan_industry/strings.dart';

import 'support/test_data_provider.dart';

/// Минимальный валидный 1×1 PNG для рендера превью фотографий в тесте.
final String _tinyPngBase64 = base64Encode(const <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
  0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
  0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
  0x42, 0x60, 0x82,
]);

void main() {
  late Directory dir;
  late String previousBaseUrl;
  String? clipboardText;

  setUpAll(() {
    Hive
      ..registerAdapter(UserAdapter(), override: true)
      ..registerAdapter(ScanAdapter(), override: true)
      ..registerAdapter(SparePartAdapter(), override: true);
  });

  setUp(() async {
    clipboardText = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        final args = call.arguments as Map<dynamic, dynamic>?;
        clipboardText = args?['text'] as String?;
        return null;
      }
      return null;
    });

    dir = await Directory.systemTemp.createTemp('scan_conflict_handoff_');
    Hive.init(dir.path);
    dotenv.testLoad(fileInput: 'API_ENDPOINT=http://127.0.0.1:9');
    previousBaseUrl = API.baseUrl;
    API.baseUrl = 'http://127.0.0.1:9';
    API.retryConnectionNow();
    await Hive.openBox<Scan>('scans', bytes: Uint8List(0));
    await Hive.openBox<Scan>('pending_scans', bytes: Uint8List(0));
    await Hive.openBox<String>('strings', bytes: Uint8List(0));
    await Hive.openBox<String>('account_state', bytes: Uint8List(0));
    await Hive.openBox<User>('users', bytes: Uint8List(0));
    await Hive.openBox<SparePart>('spare_parts', bytes: Uint8List(0));
    await signInBeforeProvider(uuid: 'user-1');
    GlobalState.dataProvider = await testDataProvider();
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
    API.baseUrl = previousBaseUrl;
    GlobalState.authUser = null;
    await Hive.close();
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  testWidgets(
      'основной вид и копирование: единая плашка причины, карточка данных, смена кнопки и снекбар',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final scan = Scan(
      taskUuid: 'task-1',
      resultStatus: 'closed',
      taskTitle: 'ТЕСТ2',
      equipmentName: 'Конвейер ленточный КЛ-800',
      files: const [],
      comment: 'uuu',
      priority: '',
      equipmentUuid: 'eq-1',
      faultUuid: '',
      closedAt: '2026-12-20T08:40:00Z',
      createdAt: '2026-12-20T08:40:00Z',
      periodicTaskUuid: 'pt-1',
      eventId: 'evt-1',
      ownerUuid: 'user-1',
      ownerServer: API.baseUrl,
      lastError: ScanQueueStrings.errorTakenByOther,
    );
    await tester.runAsync(
      () => GlobalState.dataProvider.scanBox.put(scan.key(), scan),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: ScanConflictScreen(scan: scan),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text(ScanConflictStrings.title), findsOneWidget);
    expect(find.text(ScanConflictStrings.reasonLabel), findsOneWidget);
    expect(find.text(ScanQueueStrings.errorTakenByOther), findsOneWidget);
    expect(find.text(ScanConflictStrings.takenByOtherHint), findsOneWidget);
    expect(find.text('Конвейер ленточный КЛ-800'), findsOneWidget);
    expect(find.textContaining('Осмотр от 20.12'), findsOneWidget);
    expect(find.text(ScanConflictStrings.taskLabel), findsOneWidget);
    expect(find.text('ТЕСТ2'), findsOneWidget);
    expect(find.text(ScanConflictStrings.commentLabel), findsOneWidget);
    expect(find.text('uuu'), findsOneWidget);
    expect(find.text(ScanConflictStrings.consumptionLabel), findsOneWidget);
    expect(find.text(ScanConflictStrings.noConsumption), findsOneWidget);
    expect(find.text(ScanConflictStrings.copyData), findsOneWidget);

    await tester.ensureVisible(find.text(ScanConflictStrings.copyData));
    await tester.pumpAndSettle();
    await tester.tap(find.text(ScanConflictStrings.copyData));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text(ScanConflictStrings.dataCopied), findsOneWidget);
    expect(find.text(ScanConflictStrings.dataCopiedSnack), findsOneWidget);
    expect(clipboardText, contains('Конвейер ленточный КЛ-800'));
    expect(clipboardText, contains('ТЕСТ2'));
    expect(clipboardText, contains('uuu'));

    // Проматываем 3-секундный таймер сброса состояния кнопки «Данные скопированы».
    await tester.pump(const Duration(seconds: 4));
    expect(find.text(ScanConflictStrings.copyData), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'полные данные: компонент в подзаголовке, фотографии 68×68 и карточки расхода ЗИП',
      (tester) async {
    tester.view.physicalSize = const Size(390, 1060);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.runAsync(() async {
      final spBox = Hive.box<SparePart>('spare_parts');
      await spBox.put(
        'sp-1',
        SparePart(
          uuid: 'sp-1',
          name: 'Смазка Литол-24',
          unitName: 'кг',
          quantity: 5,
        ),
      );
      await spBox.put(
        'sp-2',
        SparePart(
          uuid: 'sp-2',
          name: 'Болт М10×30 оцинк.',
          unitName: 'шт',
          quantity: 10,
        ),
      );
      GlobalState.dataProvider = await testDataProvider();
    });

    final scan = Scan(
      taskUuid: 'task-2',
      resultStatus: 'closed',
      taskTitle: 'Проверка подшипникового узла и смазка',
      equipmentName: 'Конвейер ленточный КЛ-800',
      componentPath: 'Приводной барабан ПБ-1',
      files: [_tinyPngBase64, _tinyPngBase64],
      comment: 'Выявлен лёгкий нагрев правого подшипника (64 °C).',
      priority: '',
      equipmentUuid: 'eq-1',
      faultUuid: '',
      closedAt: '2026-12-20T08:40:00Z',
      createdAt: '2026-12-20T08:40:00Z',
      periodicTaskUuid: 'pt-2',
      eventId: 'evt-2',
      ownerUuid: 'user-1',
      ownerServer: API.baseUrl,
      lastError: ScanQueueStrings.errorTakenByOther,
      actualConsumptions: jsonEncode([
        {'spare_part_uuid': 'sp-1', 'quantity': 0.4},
        {'spare_part_uuid': 'sp-2', 'quantity': 2},
      ]),
      consumptionNames: jsonEncode({
        'sp-1': 'Смазка Литол-24',
        'sp-2': 'Болт М10×30 оцинк.',
      }),
    );
    await tester.runAsync(
      () => GlobalState.dataProvider.scanBox.put(scan.key(), scan),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: ScanConflictScreen(scan: scan),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('Приводной барабан ПБ-1 · 20.12'), findsOneWidget);
    expect(find.text(ScanConflictStrings.photosLabel), findsOneWidget);
    expect(find.byType(Image), findsNWidgets(2));
    expect(find.text('Смазка Литол-24'), findsOneWidget);
    expect(find.text('0,4 кг'), findsOneWidget);
    expect(find.text('Болт М10×30 оцинк.'), findsOneWidget);
    expect(find.text('2 шт'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hive_ce/hive.dart';
import 'package:provider/provider.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/settings.dart';
import 'package:qr_scan_industry/src/data/data_provider.dart';
import 'package:qr_scan_industry/src/design/app_theme.dart';
import 'package:qr_scan_industry/src/model/access_profile.dart';
import 'package:qr_scan_industry/src/model/inventory_record.dart';
import 'package:qr_scan_industry/src/model/periodic_task_request.dart';
import 'package:qr_scan_industry/src/model/priority.dart';
import 'package:qr_scan_industry/src/model/problem_direction_option.dart';
import 'package:qr_scan_industry/src/model/scan.dart';
import 'package:qr_scan_industry/src/model/typical_problem.dart';
import 'package:qr_scan_industry/src/model/usage_update.dart';
import 'package:qr_scan_industry/src/qr/direction_picker_sheet.dart';
import 'package:qr_scan_industry/src/qr/inspection_camera_draft.dart';
import 'package:qr_scan_industry/src/qr/problem_replacement_sheet.dart';
import 'package:qr_scan_industry/src/qr/qr_result_screen.dart';
import 'package:qr_scan_industry/src/qr/result_controls.dart';
import 'package:qr_scan_industry/src/tasks/tasks.dart';
import 'package:qr_scan_industry/src/utils/any_controller.dart';
import 'package:qr_scan_industry/src/widgets/select_image_button.dart';
import 'package:qr_scan_industry/src/widgets/spare_part_consumption.dart';
import 'package:qr_scan_industry/strings.dart';

import 'support/test_data_provider.dart';

void main() {
  late Directory hiveDir;

  const dirMech = ProblemDirectionOption(
    id: 1,
    uuid: 'dir-mech',
    name: 'Механика',
    description: 'Ремонт и обслуживание механических узлов',
  );
  const dirElec = ProblemDirectionOption(
    id: 2,
    uuid: 'dir-elec',
    name: 'Электрика',
    description: 'Шкафы управления и кабельные линии',
  );

  const machine = InventoryRecord(
    id: 100,
    uuid: 'eq-100',
    name: 'Компрессор К-100',
    typeModel: 'Atlas GA-55',
    serialNumber: 'SN-100',
    state: 'working',
  );

  bool providerOpened = false;

  Future<DataProvider> createProvider(WidgetTester tester) async {
    final dp = (await tester.runAsync(() async {
      Hive.registerAdapter(ScanAdapter(), override: true);
      Hive.registerAdapter(PeriodicTaskRequestAdapter(), override: true);
      Hive.registerAdapter(TypicalProblemAdapter(), override: true);
      Hive.registerAdapter(InventoryAdapter(), override: true);
      await Hive.openBox<String>('strings', bytes: Uint8List(0));
      await Hive.openBox<Scan>('scans', bytes: Uint8List(0));
      await Hive.openBox<Scan>('pending_scans', bytes: Uint8List(0));
      await Hive.openBox<PeriodicTaskRequest>(
        'periodic_tasks',
        bytes: Uint8List(0),
      );
      await Hive.openBox<PeriodicTaskRequest>(
        'pending_periodic_tasks',
        bytes: Uint8List(0),
      );
      await Hive.openBox<String>('account_state', bytes: Uint8List(0));
      await signInBeforeProvider();
      final p = await testDataProvider();
      await p.typicalProblemBox.put(
        'tp-1',
        TypicalProblem(
          id: 1,
          uuid: 'tp-1',
          title: 'Течь масла на сальнике',
          defaultPriority: 'medium',
          equipmentUUID: machine.uuid,
        ),
      );
      p.typicalProblems.addAll(p.typicalProblemBox.values);
      return p;
    }))!;
    providerOpened = true;
    GlobalState.dataProvider = dp;
    Settings.dataProvider = dp;
    dp.accessProfile.value = const AccessProfile(
      permissions: {
        Perm.equipmentView,
        Perm.tasksView,
        Perm.tasksExecute,
        Perm.inspectionCreate,
      },
      role: AccessRef(id: 1, uuid: 'role-1', name: 'Обходчик'),
      roleActive: true,
      companyId: '1',
    );
    return dp;
  }

  setUp(() async {
    providerOpened = false;
    InspectionCameraDraftStore.lostPhotoBytesReaderOverride = () async => null;
    hiveDir = await Directory.systemTemp.createTemp('problem_dir_ui_');
    Hive.init(hiveDir.path);
  });

  tearDown(() async {
    InspectionCameraDraftStore.lostPhotoBytesReaderOverride = null;
    if (providerOpened) {
      GlobalState.authUser = null;
    }
    await Hive.close();
    if (await hiveDir.exists()) {
      await hiveDir.delete(recursive: true);
    }
  });

  Widget wrapQrScreen(DataProvider dp, GoRouter router) {
    return Provider<DataProvider>.value(
      value: dp,
      child: MaterialApp.router(
        theme: AppTheme.lightTheme,
        routerConfig: router,
      ),
    );
  }

  GoRouter makeRouter() => GoRouter(
        initialLocation: '/qr_result',
        routes: [
          GoRoute(
            path: '/qr_scanner',
            builder: (_, __) => const Scaffold(body: Text('Scanner')),
          ),
          GoRoute(
            path: '/qr_result',
            builder: (_, __) => const QRResultScreen(
              machine,
              openDateTime: '2026-12-25T10:00:00Z',
            ),
          ),
        ],
      );

  testWidgets(
      'ResultControls: строка Направление скрыта при unknown/unsupported, показывается для типовой и Другое при supported на 360px без overflow',
      (tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final dp = await createProvider(tester);
    final problemController = AnyController<TypicalProblem>();
    final priorityController = AnyController<Priority>();
    final directionController = AnyController<ProblemDirectionOption>();

    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.lightTheme,
      home: Scaffold(
        body: SingleChildScrollView(
          child: ResultControls(
            machine: machine,
            descController: TextEditingController(),
            imageData1Controller: SelectImageButtonController(),
            imageData2Controller: SelectImageButtonController(),
            imageData3Controller: SelectImageButtonController(),
            priorityController: priorityController,
            problemController: problemController,
            directionController: directionController,
            equipmentDetailController: EquipmentDetailController(),
            usageController: AnyController<List<UsageUpdate>>(),
            consumptionController: AnyController<List<ConsumptionLine>>(),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text(ProblemDirectionStrings.title), findsNothing);

    problemController.value = dp.typicalProblems.single;
    await tester.pumpAndSettle();
    expect(find.text(ProblemDirectionStrings.title), findsNothing);

    dp.problemDirectionsSupport.value = ProblemDirectionsSupport.supported;
    dp.problemDirections.value = const [];
    await tester.pumpAndSettle();
    expect(find.text(ProblemDirectionStrings.title), findsOneWidget);
    expect(find.text(ProblemDirectionStrings.noAvailable), findsOneWidget);

    // Даже при пустом списке направлений строка кликабельна: открывается шторка
    // с вариантом «Не выбрано» и возможностью обновить справочник.
    await tester.tap(find.text(ProblemDirectionStrings.title));
    await tester.pumpAndSettle();
    expect(find.text(ProblemDirectionStrings.notSelectedOption), findsOneWidget);
    await tester.tap(find.text(ProblemDirectionStrings.notSelectedOption));
    await tester.pumpAndSettle();

    dp.problemDirections.value = const [dirMech, dirElec];
    await tester.pumpAndSettle();
    expect(find.text(ProblemDirectionStrings.notSelected), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text(ProblemDirectionStrings.title));
    await tester.pumpAndSettle();
    expect(find.text(ProblemDirectionStrings.notSelectedOption), findsOneWidget);
    expect(find.text('Механика'), findsOneWidget);
    expect(find.text('Электрика'), findsOneWidget);

    await tester.enterText(find.byType(TextField).last, 'электр');
    await tester.pumpAndSettle();
    expect(find.text('Электрика'), findsOneWidget);
    expect(find.text('Механика'), findsNothing);

    await tester.tap(find.text('Электрика'));
    await tester.pumpAndSettle();
    expect(directionController.value, dirElec);
    expect(find.text('Электрика'), findsOneWidget);

    problemController.value = TypicalProblem.other;
    await tester.pumpAndSettle();
    final probY = tester.getTopLeft(find.text('Проблема')).dy;
    final prioY = tester.getTopLeft(find.text('Приоритет')).dy;
    final dirY =
        tester.getTopLeft(find.text(ProblemDirectionStrings.title)).dy;
    expect(probY, lessThan(prioY));
    expect(prioY, lessThan(dirY));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'DirectionPickerSheet возвращает cleared при выборе «Не выбрано (без направления)»',
      (tester) async {
    ProblemDirectionSelection? result;
    final listenable = ValueNotifier<List<ProblemDirectionOption>>(
      const [dirMech, dirElec],
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: Scaffold(
          body: Builder(
            builder: (ctx) => ElevatedButton(
              onPressed: () async {
                result = await showProblemDirectionPicker(
                  ctx,
                  current: dirMech,
                  optionsListenable: listenable,
                );
              },
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(ProblemDirectionStrings.notSelectedOption));
    await tester.pumpAndSettle();
    expect(result, isNotNull);
    expect(result!.isCleared, isTrue);
    expect(result!.option, isNull);
  });

  testWidgets(
      'DirectionPickerSheet использует штатное поле поиска, скрывает описания и выравнивает иконку с названием по одной линии',
      (tester) async {
    final listenable = ValueNotifier<List<ProblemDirectionOption>>(
      const [dirMech, dirElec],
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: Scaffold(
          body: Builder(
            builder: (ctx) => ElevatedButton(
              onPressed: () => showProblemDirectionPicker(
                ctx,
                current: dirMech,
                optionsListenable: listenable,
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    // Поле поиска наследует InputDecorationTheme (как в выборе компонента).
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.decoration?.fillColor, isNull);
    expect(field.decoration?.isDense, isNull);
    final prefixIcon = field.decoration?.prefixIcon as Icon?;
    expect(prefixIcon?.icon, Icons.search_rounded);
    expect(prefixIcon?.size, isNull);

    // Описания направлений не отображаются.
    expect(find.text('Механика'), findsOneWidget);
    expect(find.text('Электрика'), findsOneWidget);
    expect(find.text(dirMech.description!), findsNothing);
    expect(find.text(dirElec.description!), findsNothing);

    // Иконка направления и его название выровнены на одной горизонтальной оси.
    final exploreIcons = find.byIcon(Icons.explore_outlined);
    expect(exploreIcons, findsNWidgets(2));
    final firstIconCenterY = tester.getCenter(exploreIcons.first).dy;
    final firstTextCenterY = tester.getCenter(find.text('Механика')).dy;
    expect((firstIconCenterY - firstTextCenterY).abs(), lessThanOrEqualTo(2.0));

    // Поиск фильтрует только по названию, а не по скрытому описанию.
    await tester.enterText(find.byType(TextField), 'кабельные');
    await tester.pumpAndSettle();
    expect(find.text(ProblemDirectionStrings.nothingFound), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'Электр');
    await tester.pumpAndSettle();
    expect(find.text('Электрика'), findsOneWidget);
    expect(find.text('Механика'), findsNothing);
  });

  testWidgets(
      'ProblemReplacementSheet применяет нижний SafeArea при системном отступе',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(360, 740),
            padding: EdgeInsets.only(bottom: 34),
          ),
          child: Scaffold(
            body: Builder(
              builder: (ctx) => ElevatedButton(
                onPressed: () => showProblemReplacementSheet(
                  ctx,
                  loadProblems: () => const [],
                  initialComment: 'Шум подшипника',
                ),
                child: const Text('OpenReplacement'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('OpenReplacement'));
    await tester.pumpAndSettle();

    final safeArea = tester.widget<SafeArea>(
      find.descendant(
        of: find.byType(BottomSheet),
        matching: find.byType(SafeArea),
      ),
    );
    expect(safeArea.top, isFalse);
    expect(safeArea.bottom, isTrue);
  });

  testWidgets(
      'QRResultScreen сохраняет направление при переключении типовая <-> Другое, сбрасывает при снятии проблемы и восстанавливает из черновика камеры',
      (tester) async {
    final dp = await createProvider(tester);
    dp.problemDirectionsSupport.value = ProblemDirectionsSupport.supported;
    dp.problemDirections.value = const [dirMech, dirElec];

    await tester.runAsync(() => InspectionCameraDraftStore.save(
          dp.stringBox,
          accountScope: dp.activeAccountScope,
          draft: InspectionCameraDraft(
            equipmentUuid: machine.uuid,
            comment: 'Течь обнаружена',
            photos: const ['', '', ''],
            targetSlot: 0,
            problemKind: 'uuid',
            problemUuid: 'tp-1',
            problemDirectionUuid: dirMech.uuid,
            problemDirectionName: dirMech.name,
            createdAt: DateTime.now(),
          ),
        ));

    final router = makeRouter();
    addTearDown(router.dispose);
    await tester.pumpWidget(wrapQrScreen(dp, router));
    await tester.pumpAndSettle();

    expect(find.text('Течь масла на сальнике'), findsOneWidget);
    expect(find.text('Механика'), findsOneWidget);

    await tester.tap(find.text('Проблема'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Другое'));
    await tester.pumpAndSettle();
    expect(find.text('Механика'), findsOneWidget);

    await tester.tap(find.text('Проблема'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(TypicalProblem.empty.title));
    await tester.pumpAndSettle();
    expect(find.text(ProblemDirectionStrings.title), findsNothing);

    await tester.tap(find.text('Проблема'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Течь масла на сальнике'));
    await tester.pumpAndSettle();
    expect(find.text(ProblemDirectionStrings.notSelected), findsOneWidget);
  });

  testWidgets(
      'QRResultScreen при supported отправляет Другое единым Scan с createProblemTask=true и без PeriodicTaskRequest',
      (tester) async {
    final dp = await createProvider(tester);
    dp.problemDirectionsSupport.value = ProblemDirectionsSupport.supported;
    dp.problemDirections.value = const [dirMech, dirElec];

    final router = makeRouter();
    addTearDown(router.dispose);
    await tester.pumpWidget(wrapQrScreen(dp, router));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Проблема'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Другое'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Приоритет'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(Priorities.HIGH.name as String));
    await tester.pumpAndSettle();

    await tester.tap(find.text(ProblemDirectionStrings.title));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Механика'));
    await tester.pumpAndSettle();

    final descField = find.byType(TextFormField).first;
    await tester.ensureVisible(descField);
    await tester.enterText(descField, 'Вибрация подшипника');
    await tester.pump();

    await tester.tap(find.text('Отправить'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(DialogStrings.send).last);
    await tester.pumpAndSettle();

    expect(dp.periodicTaskBox.isEmpty, isTrue);
    expect(dp.scanBox.length, 1);
    final scan = dp.scanBox.values.single;
    expect(scan.resultStatus, 'closed');
    expect(scan.isOtherFault, isTrue);
    expect(scan.priority, 'high');
    expect(scan.comment, 'Вибрация подшипника');
    expect(scan.createProblemTask, isTrue);
    expect(scan.problemDirectionUuid, 'dir-mech');
    expect(scan.problemDirectionName, 'Механика');
  });

  testWidgets(
      'QRResultScreen при unsupported использует прежний 2-шаговый поток с PeriodicTaskRequest',
      (tester) async {
    final dp = await createProvider(tester);
    dp.problemDirectionsSupport.value = ProblemDirectionsSupport.unsupported;
    dp.problemDirections.value = const [];

    final router = makeRouter();
    addTearDown(router.dispose);
    await tester.pumpWidget(wrapQrScreen(dp, router));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Проблема'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Другое'));
    await tester.pumpAndSettle();
    expect(find.text(ProblemDirectionStrings.title), findsNothing);

    await tester.tap(find.text('Приоритет'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(Priorities.HIGH.name as String));
    await tester.pumpAndSettle();

    final descField = find.byType(TextFormField).first;
    await tester.ensureVisible(descField);
    await tester.enterText(descField, 'Старый сервер');
    await tester.pump();

    await tester.tap(find.text('Отправить'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(DialogStrings.send).last);
    await tester.pumpAndSettle();

    expect(dp.scanBox.length, 1);
    expect(dp.scanBox.values.single.createProblemTask, isFalse);
    expect(dp.periodicTaskBox.length, 1);
    expect(dp.periodicTaskBox.values.single.description, 'Старый сервер');
  });

  testWidgets(
      'QRResultScreen останавливает отправку, если выбранное направление отключили в фоне пока открыт диалог подтверждения',
      (tester) async {
    final dp = await createProvider(tester);
    dp.problemDirectionsSupport.value = ProblemDirectionsSupport.supported;
    dp.problemDirections.value = const [dirMech, dirElec];

    final router = makeRouter();
    addTearDown(router.dispose);
    await tester.pumpWidget(wrapQrScreen(dp, router));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Проблема'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Течь масла на сальнике'));
    await tester.pumpAndSettle();

    await tester.tap(find.text(ProblemDirectionStrings.title));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Механика'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Отправить'));
    await tester.pumpAndSettle();

    dp.problemDirections.value = const [dirElec];
    await tester.pump();

    await tester.tap(find.text(DialogStrings.send).last);
    await tester.pumpAndSettle();

    // Если в фоне отключили последнее активное направление (список стал пуст),
    // отправка тоже останавливается с предупреждением.
    await tester.tap(find.text('Понятно'));
    await tester.pumpAndSettle();

    dp.problemDirections.value = const [dirMech];
    await tester.pumpAndSettle();
    await tester.tap(find.text(ProblemDirectionStrings.title));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Механика'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Отправить'));
    await tester.pumpAndSettle();

    dp.problemDirections.value = const [];
    await tester.pump();

    await tester.tap(find.text(DialogStrings.send).last);
    await tester.pumpAndSettle();

    expect(
      find.text(ProblemDirectionStrings.directionChangedTitle),
      findsOneWidget,
    );
    expect(dp.scanBox.isEmpty, isTrue);
  });
}

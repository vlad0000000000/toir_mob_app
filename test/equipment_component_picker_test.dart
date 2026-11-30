import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qr_scan_industry/src/design/app_theme.dart';
import 'package:qr_scan_industry/src/model/component_target.dart';
import 'package:qr_scan_industry/src/repairs/equipment_component_picker.dart';
import 'package:qr_scan_industry/strings.dart';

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
      expect(
        find.text('Привод › Натяжной барабан НБ-1', findRichText: true),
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
  });
}

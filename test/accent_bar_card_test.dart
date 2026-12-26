import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hive_ce/hive.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/src/design/app_theme.dart';
import 'package:qr_scan_industry/src/model/announcement.dart';
import 'package:qr_scan_industry/src/model/equipment_fault.dart';
import 'package:qr_scan_industry/src/model/inventory_record.dart';
import 'package:qr_scan_industry/src/model/notification.dart';
import 'package:qr_scan_industry/src/model/periodic_task_models.dart';
import 'package:qr_scan_industry/src/model/ppr.dart';
import 'package:qr_scan_industry/src/model/responsible_user.dart';
import 'package:qr_scan_industry/src/model/task.dart';
import 'package:qr_scan_industry/src/model/task_access.dart';
import 'package:qr_scan_industry/src/model/user.dart';
import 'package:qr_scan_industry/src/notifications/announcement_card.dart';
import 'package:qr_scan_industry/src/notifications/notification_card.dart';
import 'package:qr_scan_industry/src/tasks/periodic_task_card.dart';
import 'package:qr_scan_industry/src/tasks/ppr_list_screen.dart';
import 'package:qr_scan_industry/src/tasks/task_components.dart';
import 'package:qr_scan_industry/src/tasks/task_models.dart';
import 'package:qr_scan_industry/src/widgets/accent_bar_card.dart';

import 'support/test_data_provider.dart';

void main() {
  group('AccentBarCard — геометрия, цвета и темы', () {
    testWidgets(
      'активная карточка: рамка 1px, стандартный радиус 16px, полоса 4px внутри',
      (tester) async {
        var tapped = false;
        final theme = AppTheme.lightTheme;
        final cs = theme.colorScheme;

        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: Padding(
                padding: const EdgeInsets.all(14),
                child: AccentBarCard(
                  accentColor: cs.error,
                  onTap: () => tapped = true,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 12,
                  ),
                  child: const Text('Высокий приоритет'),
                ),
              ),
            ),
          ),
        );

        final outerBox = tester.widget<DecoratedBox>(
          find
              .descendant(
                of: find.byType(AccentBarCard),
                matching: find.byType(DecoratedBox),
              )
              .first,
        );
        final decoration = outerBox.decoration as BoxDecoration;
        expect(decoration.color, cs.outlineVariant);
        expect(decoration.borderRadius, BorderRadius.circular(16.0));

        final clip = tester.widget<ClipRRect>(
          find.descendant(
            of: find.byType(AccentBarCard),
            matching: find.byType(ClipRRect),
          ),
        );
        expect(clip.borderRadius, BorderRadius.circular(15.0));

        final surface = tester.widget<Material>(
          find
              .descendant(
                of: find.byType(ClipRRect),
                matching: find.byType(Material),
              )
              .first,
        );
        expect(surface.color, cs.surfaceContainerLowest);

        final barPositioned = tester.widget<Positioned>(
          find.descendant(
            of: find.byType(AccentBarCard),
            matching: find.byType(Positioned),
          ),
        );
        expect(barPositioned.left, 0);
        expect(barPositioned.top, 0);
        expect(barPositioned.bottom, 0);
        expect(barPositioned.width, 4.0);

        final barBox = tester.widget<ColoredBox>(
          find.descendant(
            of: find.byType(Positioned),
            matching: find.byType(ColoredBox),
          ),
        );
        expect(barBox.color, cs.error);

        final cardRect = tester.getRect(find.byType(AccentBarCard));
        final barRect = tester.getRect(find.byWidget(barBox));
        expect(barRect.width, closeTo(4.0, 0.01));
        expect(barRect.left - cardRect.left, closeTo(1.0, 0.01));
        expect(barRect.top - cardRect.top, closeTo(1.0, 0.01));
        expect(cardRect.bottom - barRect.bottom, closeTo(1.0, 0.01));

        await tester.tap(find.byType(AccentBarCard));
        expect(tapped, isTrue);
      },
    );

    testWidgets(
      'приглушённое состояние (muted: true) использует surfaceContainerLow и outlineVariant',
      (tester) async {
        final theme = AppTheme.lightTheme;
        final cs = theme.colorScheme;

        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: AccentBarCard(
                accentColor: cs.info,
                muted: true,
                child: const Text('Прочитано'),
              ),
            ),
          ),
        );

        final outerBox = tester.widget<DecoratedBox>(
          find
              .descendant(
                of: find.byType(AccentBarCard),
                matching: find.byType(DecoratedBox),
              )
              .first,
        );
        final decoration = outerBox.decoration as BoxDecoration;
        expect(decoration.color, cs.outlineVariant);

        final surface = tester.widget<Material>(
          find
              .descendant(
                of: find.byType(ClipRRect),
                matching: find.byType(Material),
              )
              .first,
        );
        expect(surface.color, cs.surfaceContainerLow);
      },
    );

    testWidgets(
      'полупрозрачные фон и рамка смешиваются с cs.surface без просвечивания',
      (tester) async {
        final theme = AppTheme.darkTheme;
        final cs = theme.colorScheme;

        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: AccentBarCard(
                accentColor: cs.warning,
                backgroundColor: cs.warning.withValues(alpha: 0.14),
                borderColor: cs.warning.withValues(alpha: 0.35),
                child: const Text('Тёмная тема'),
              ),
            ),
          ),
        );

        final outerBox = tester.widget<DecoratedBox>(
          find
              .descendant(
                of: find.byType(AccentBarCard),
                matching: find.byType(DecoratedBox),
              )
              .first,
        );
        final decoration = outerBox.decoration as BoxDecoration;
        expect(decoration.color?.a, 1.0);

        final surface = tester.widget<Material>(
          find
              .descendant(
                of: find.byType(ClipRRect),
                matching: find.byType(Material),
              )
              .first,
        );
        expect(surface.color?.a, 1.0);
      },
    );

    testWidgets(
      'accentColor == null скрывает полосу и сохраняет рамку',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.lightTheme,
            home: const Scaffold(
              body: AccentBarCard(
                accentColor: null,
                child: Text('Без полосы'),
              ),
            ),
          ),
        );

        expect(
          find.descendant(
            of: find.byType(AccentBarCard),
            matching: find.byType(Positioned),
          ),
          findsNothing,
        );
        expect(find.text('Без полосы'), findsOneWidget);
      },
    );
  });

  group('Мигрированные карточки используют AccentBarCard без переполнений (360px)', () {
    late Directory dir;
    late bool prevAllowSync;

    setUp(() async {
      prevAllowSync = GlobalState.allowSyncMainOnce;
      GlobalState.allowSyncMainOnce = false;
      dir = await Directory.systemTemp.createTemp('accent_bar_cards');
      Hive.init(dir.path);
      Hive.registerAdapter(TaskAdapter(), override: true);
      Hive.registerAdapter(PeriodicTaskAdapter(), override: true);
      Hive.registerAdapter(EquipmentAdapter(), override: true);
      Hive.registerAdapter(CustomRoleAdapter(), override: true);
      Hive.registerAdapter(PeriodicTaskPhotoAdapter(), override: true);
      Hive.registerAdapter(ResponsibleUserAdapter(), override: true);
      Hive.registerAdapter(EquipmentFaultAdapter(), override: true);
      Hive.registerAdapter(UserAdapter(), override: true);
      Hive.registerAdapter(InventoryAdapter(), override: true);
      Hive.registerAdapter(UsageParameterAdapter(), override: true);
      Hive.registerAdapter(MaintenanceRoleAdapter(), override: true);
      final inventoryBox = await Hive.openBox<InventoryRecord>('inventory');
      await inventoryBox.put(
        'eq-1',
        const InventoryRecord(
          id: 1,
          uuid: 'eq-1',
          name: 'Компрессор К-101',
          typeModel: 'К-101',
          serialNumber: 'SN-101',
        ),
      );
      final provider = await testDataProvider();
      GlobalState.dataProvider = provider;
      final user = User(username: 'walker', role: 'walker')..uuid = 'user-1';
      GlobalState.authUser = user;
      await provider.userBox.put('auth_user', user);
    });

    tearDown(() async {
      GlobalState.allowSyncMainOnce = prevAllowSync;
      GlobalState.authUser = null;
      await Hive.close();
      await dir.delete(recursive: true);
    });

    testWidgets(
      'NotificationCard и AnnouncementCard на 360px при 1.3x шрифте',
      (tester) async {
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1.0;
        tester.platformDispatcher.textScaleFactorTestValue = 1.3;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

        final notification = AppNotification.fromJson({
          'uuid': 'n-1',
          'notification_type': NotificationTypes.inspectionHighPriority,
          'title': 'Осмотр с высоким приоритетом',
          'description': 'Компрессор винтовой К-101 · повышенная вибрация',
          'status': NotificationStatuses.newStatus,
          'is_read': false,
          'priority': 'high',
          'priority_display': 'Высокий',
          'created_at': '2026-12-26T17:49:00Z',
          'payload': const {
            'executor_label': 'Исполнитель: Инженеры',
          },
        });
        final announcement = Announcement(
          uuid: 'a-1',
          title: 'Плановые работы на подстанции №2',
          body:
              '28.12 с 09:00 до 12:00 возможна кратковременная остановка линии',
          importance: 'important',
          kind: 'custom',
          visibleFrom: DateTime.utc(2026, 12, 26, 6),
          visibleUntil: DateTime.utc(2026, 12, 28, 15),
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.lightTheme,
            home: Scaffold(
              body: ListView(
                padding: const EdgeInsets.all(12),
                children: [
                  NotificationCard(notification: notification, onTap: () {}),
                  const SizedBox(height: 10),
                  AnnouncementCard(announcement: announcement),
                ],
              ),
            ),
          ),
        );

        expect(find.byType(AccentBarCard), findsNWidgets(2));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'TaskPeriodAccordionCard (обычная и nested), _ReworkBlock и _PprCard используют AccentBarCard',
      (tester) async {
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final pt = PeriodicTask.fromJson({
          'id': 1,
          'uuid': 'pt-1',
          'equipment': {'id': 1, 'uuid': 'eq-1', 'name': 'Компрессор К-101'},
          'title': 'Проверить уровень масла',
          'periodicity_rule': 'day',
          'periodicity_rule_display': 'Ежедневно',
          'custom_roles': <dynamic>[],
          'is_active': true,
        });
        final task = Task(
          uuid: 't-1',
          resultStatus: 'scheduled',
          targetType: 'periodic',
          periodicTask: pt,
          equipmentUuid: 'eq-1',
          equipmentName: 'Компрессор К-101',
          roles: const ['walker'],
          comment: null,
          access: const TaskAccess(
            inspectorUuid: 'user-1',
            returned: true,
            returnComment: 'Не приложено фото манометра',
            returnedBy: 'Иванов И. И.',
            allowedActions: ['execute'],
          ),
        );
        final checklist = Checklist('Ежедневно', [task]);
        var expanded = true;

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.lightTheme,
            home: StatefulBuilder(
              builder: (context, setState) => Scaffold(
                body: ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    TaskPeriodAccordionCard(
                      checklist: checklist,
                      expanded: expanded,
                      onToggle: () => setState(() => expanded = !expanded),
                    ),
                    const SizedBox(height: 10),
                    TaskPeriodAccordionCard(
                      checklist: checklist,
                      nested: true,
                      expanded: false,
                      onToggle: () {},
                    ),
                    const SizedBox(height: 10),
                    Builder(
                      builder: (ctx) => ElevatedButton(
                        onPressed: () => showPeriodicTaskCard(
                          ctx,
                          pt,
                          rework: task.access,
                          task: task,
                        ),
                        child: const Text('Открыть карточку'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

        final cards = tester
            .widgetList<AccentBarCard>(find.byType(AccentBarCard))
            .toList();
        expect(cards, hasLength(2));
        expect(cards[0].borderRadius, 16.0);
        expect(cards[1].borderRadius, 14.0);
        expect(tester.takeException(), isNull);

        await tester.tap(find.text('Открыть карточку'));
        await tester.pumpAndSettle();

        // Две карточки на экране + карточка _ReworkBlock (радиус 14px) в bottom sheet.
        final withSheet = tester
            .widgetList<AccentBarCard>(find.byType(AccentBarCard))
            .toList();
        expect(withSheet, hasLength(3));
        expect(withSheet[2].borderRadius, 14.0);
        expect(tester.takeException(), isNull);

        // Проверяем PprListScreen (_PprCard -> AccentBarCard с pprGroupColor).
        final provider = GlobalState.dataProvider;
        await tester.runAsync(() => provider.taskBox.put(task.uuid, task));
        provider.setActivePprs([
          const Ppr(
            uuid: 'ppr-1',
            title: 'ППР Декабрь',
            status: Ppr.statusInProgress,
            periodicTaskUuids: {'pt-1'},
            inspectionUuids: {'t-1'},
          ),
        ]);

        final pprRouter = GoRouter(
          initialLocation: '/ppr',
          routes: [
            GoRoute(
              path: '/ppr',
              builder: (_, __) => const PprListScreen(),
            ),
          ],
        );
        await tester.pumpWidget(
          MaterialApp.router(
            theme: AppTheme.lightTheme,
            routerConfig: pprRouter,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(AccentBarCard), findsOneWidget);
        final pprCard = tester.widget<AccentBarCard>(find.byType(AccentBarCard));
        expect(pprCard.accentColor, pprGroupColor);
        expect(tester.takeException(), isNull);
      },
    );
  });
}

@Tags(['e2e', 'e2e_notifications'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/settings.dart';
import 'package:qr_scan_industry/src/data/mobile_installation.dart';
import 'package:qr_scan_industry/src/model/access_profile.dart';
import 'package:qr_scan_industry/src/model/notification.dart';
import 'package:qr_scan_industry/src/model/scan.dart';
import 'package:qr_scan_industry/src/notifications/announcements_service.dart';
import 'package:qr_scan_industry/src/notifications/notifications_screen.dart';
import 'package:qr_scan_industry/src/notifications/notifications_service.dart';
import 'package:qr_scan_industry/src/notifications/notifications_settings_screen.dart';
import 'package:qr_scan_industry/src/notifications/pending_reads.dart';
import 'package:qr_scan_industry/src/qr/qa_actions.dart';
import 'package:qr_scan_industry/src/repairs/repair_detail_screen.dart';
import 'package:qr_scan_industry/src/repairs/repairs_list_screen.dart';
import 'package:qr_scan_industry/src/widgets/no_access.dart';
import 'package:qr_scan_industry/strings.dart';

import 'support/e2e_app_harness.dart';
import 'support/fake_sampo_backend.dart';

/// Прокручивает основной вертикальный скролл на главном экране (не затрагивая
/// горизонтальные текстовые поля).
Future<void> _scrollDownTo(WidgetTester tester, Finder target) async {
  final verticalScroll = find.byWidgetPredicate(
    (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
  );
  await tester.scrollUntilVisible(
    target,
    240,
    scrollable: verticalScroll.first,
  );
  await tester.pump(const Duration(milliseconds: 150));
}

void main() {
  testWidgets(
    'NotificationsScreen: загрузка, фильтр «Скрыть прочитанные», отметка прочитанным, переход в ремонт и бейдж на главной',
    (tester) async {
      await E2EAppHarness.run(
        tester,
        configureBackend: (backend) {
          backend.equipment = [
            FakeSampoBackend.equipmentJson(
              id: 1,
              uuid: 'eq-1',
              name: 'Насос ЦНС-180',
              typeModel: 'ЦНС-180',
            ),
          ];
          backend.tasks = [
            FakeSampoBackend.taskJson(
              uuid: 'task-insp-1',
              periodicTaskUuid: 'pt-1',
              periodicTaskId: 10,
              title: 'Проверка сальников насоса',
              equipmentUuid: 'eq-1',
              equipmentId: 1,
              equipmentName: 'Насос ЦНС-180',
            ),
          ];
          backend.repairs = [
            FakeSampoBackend.repairJson(
              id: 501,
              uuid: 'rep-501',
              equipmentUuid: 'eq-1',
              equipmentName: 'Насос ЦНС-180',
              comment: 'Течь корпуса',
              responsibleUserUuid: 'walker-1',
            ),
          ];
          final now = DateTime.now().toUtc();
          backend.notifications = [
            FakeSampoBackend.notificationJson(
              uuid: 'notif-repair-1',
              notificationType: NotificationTypes.repairAssigned,
              title: 'Вам назначен ремонт: Насос ЦНС-180',
              description: 'Необходимо устранить течь корпуса',
              createdAt: now.toIso8601String(),
              equipmentUuid: 'eq-1',
              equipmentName: 'Насос ЦНС-180',
              payload: {
                'repair': {'uuid': 'rep-501'},
                'responsible_user': {
                  'uuid': 'walker-1',
                  'fullname': 'Иванов Иван',
                },
              },
            ),
            FakeSampoBackend.notificationJson(
              uuid: 'notif-task-1',
              notificationType: NotificationTypes.assignedInspection,
              title: 'Назначен осмотр насоса',
              description: 'Проверить сальники перед сменой',
              createdAt:
                  now.subtract(const Duration(minutes: 5)).toIso8601String(),
              equipmentUuid: 'eq-1',
              equipmentName: 'Насос ЦНС-180',
              inspectionUuid: 'task-insp-1',
              priority: 'high',
              priorityDisplay: 'Высокий',
            ),
            FakeSampoBackend.notificationJson(
              uuid: 'notif-read-1',
              notificationType: NotificationTypes.newTask,
              title: 'Старое прочитанное уведомление',
              description: 'Уже просмотрено ранее',
              status: NotificationStatuses.viewed,
              isRead: true,
              readAt:
                  now.subtract(const Duration(hours: 1)).toIso8601String(),
              createdAt:
                  now.subtract(const Duration(hours: 2)).toIso8601String(),
            ),
          ];
        },
        (harness) async {
          await harness.signInDirectly(tester);
          await harness.pumpApp(tester);
          await harness.waitUntilFound(tester, find.byType(QRActions));

          // Бейдж на главной подтягивается при bootstrap() на QRActions.
          await harness.waitUntilFound(tester, find.text('2 новых'));

          // Переходим в центр уведомлений.
          await tester.tap(find.text('Уведомления'));
          await harness.waitUntilFound(tester, find.byType(NotificationsScreen));
          await harness.waitUntilFound(
            tester,
            find.text('Старое прочитанное уведомление'),
          );
          expect(find.text('2 новых'), findsOneWidget);
          expect(find.text('Вам назначен ремонт: Насос ЦНС-180'), findsOneWidget);
          expect(find.text('Назначен осмотр насоса'), findsOneWidget);

          // Включаем фильтр «Скрыть прочитанные» — прочитанная карточка скрывается.
          await tester.tap(find.byType(Switch));
          await harness.pumpFrames(tester, count: 4);
          expect(find.text('Старое прочитанное уведомление'), findsNothing);
          expect(Settings.notificationsHideRead, isTrue);

          // Тап по уведомлению задачи отмечает его прочитанным и открывает
          // шторку с данными задачи и оборудования.
          await tester.tap(find.text('Назначен осмотр насоса'));
          await tester.pump(const Duration(milliseconds: 400));
          await harness.waitUntilFound(
            tester,
            find.text('Проверка сальников насоса'),
          );
          expect(find.text('ЗАДАЧА'), findsOneWidget);
          expect(find.text('ОБОРУДОВАНИЕ'), findsOneWidget);
          expect(find.text('Просмотрена'), findsOneWidget);

          await harness.waitForCondition(
            tester,
            () => harness.backend
                .requestsFor(
                  '/v1/company/notifications/mobile/notif-task-1/read',
                  method: 'POST',
                )
                .isNotEmpty,
            reason: 'Ожидался POST /read для уведомления о задаче',
          );

          // Закрываем шторку — из-за активного «Скрыть прочитанные» карточка
          // задачи исчезла, остался 1 новый элемент.
          Navigator.of(tester.element(find.text('ЗАДАЧА'))).pop();
          await harness.waitUntilGone(
            tester,
            find.text('Назначен осмотр насоса'),
          );
          expect(find.text('1 новых'), findsOneWidget);

          // Тап по уведомлению ремонта отмечает его прочитанным и переводит
          // напрямую в карточку ремонта /repairs/rep-501.
          await tester.tap(find.text('Вам назначен ремонт: Насос ЦНС-180'));
          await harness.waitUntilFound(tester, find.byType(RepairDetailScreen));
          await harness.waitUntilFound(tester, find.text('Ремонт №501'));
          await harness.waitForCondition(
            tester,
            () => harness.backend
                .requestsFor(
                  '/v1/company/notifications/mobile/notif-repair-1/read',
                  method: 'POST',
                )
                .isNotEmpty,
            reason: 'Ожидался POST /read для уведомления о ремонте',
          );

          // Возвращаемся в уведомления -> видим «Все прочитаны» и пустое
          // состояние с активным фильтром «Скрыть прочитанные».
          await tester.tap(find.byType(BackButton));
          await harness.waitUntilFound(tester, find.byType(NotificationsScreen));
          await harness.waitUntilFound(tester, find.text('Все прочитаны'));
          await harness.waitUntilFound(tester, find.text('Всё прочитано'));

          // Возвращаемся на главную -> бейдж уведомлений обновился до «Нет новых».
          await tester.tap(find.byType(BackButton));
          await harness.waitUntilFound(tester, find.byType(QRActions));
          expect(find.text('Нет новых'), findsOneWidget);
        },
      );
    },
  );

  testWidgets(
    'Офлайн-отметка прочитанным сохраняется в pending_reads, переживает холодный рестарт и досылается онлайн',
    (tester) async {
      await E2EAppHarness.run(
        tester,
        configureBackend: (backend) {
          backend.notifications = [
            FakeSampoBackend.notificationJson(
              uuid: 'notif-offline-1',
              notificationType: NotificationTypes.newTask,
              title: 'Новое задание в офлайне',
              description: 'Проверить давление масла',
            ),
          ];
        },
        (harness) async {
          await harness.signInDirectly(tester);
          await harness.pumpApp(tester);
          await harness.waitUntilFound(tester, find.text('1 новых'));

          await tester.tap(find.text('Уведомления'));
          await harness.waitUntilFound(
            tester,
            find.text('Новое задание в офлайне'),
          );
          await harness.waitForNetworkIdle(tester);

          // Уходим в офлайн и отмечаем уведомление прочитанным.
          harness.goOffline();
          await tester.tap(find.text('Новое задание в офлайне'));
          await tester.pump(const Duration(milliseconds: 400));
          await harness.waitUntilFound(tester, find.text('Просмотрена'));

          // На сервере отметки ещё нет, но в локальном stringBox лежит pending_reads.
          expect(
            harness.backend.requestsFor(
              '/v1/company/notifications/mobile/notif-offline-1/read',
              method: 'POST',
            ),
            isEmpty,
          );
          final storageKey = pendingReadKey(
            GlobalState.authUser!.username,
            harness.backend.baseUrl,
          );
          await harness.waitForCondition(
            tester,
            () => (harness.dataProvider.stringBox.get(storageKey) ?? '')
                .contains('notif-offline-1'),
            reason:
                'Отметка должна сохраниться на диск в pending_reads '
                '(user=${GlobalState.authUser?.username}, '
                'keys=${harness.dataProvider.stringBox.keys.whereType<String>().where((k) => k.contains("pending")).toList()})',
          );
          expect(NotificationsService.instance.unreadCount.value, 0);

          // Холодный перезапуск приложения при вернувшейся связи.
          harness.goOnline();
          await harness.reopenColdStart(tester);
          await harness.waitUntilFound(tester, find.byType(QRActions));

          // При bootstrap() pending_reads поднимается с диска и досылается на сервер.
          await harness.waitForCondition(
            tester,
            () => harness.backend
                .requestsFor(
                  '/v1/company/notifications/mobile/notif-offline-1/read',
                  method: 'POST',
                )
                .isNotEmpty,
            reason:
                'После холодного старта и возврата связи pending_reads должен дослаться',
          );
          await harness.waitForCondition(
            tester,
            () => harness.dataProvider.stringBox.get(storageKey) == null,
            reason: 'После подтверждения сервером очередь pending_reads очищается',
          );
          expect(find.text('Нет новых'), findsOneWidget);
        },
      );
    },
  );

  testWidgets(
    'Настройки уведомлений: экран NotificationsSettingsScreen, PATCH настроек, включение SSE и сохранение состояния',
    (tester) async {
      await E2EAppHarness.run(
        tester,
        configureBackend: (backend) {
          backend.notificationSettings['realtime_enabled'] = false;
        },
        (harness) async {
          await harness.signInDirectly(tester);
          await harness.pumpApp(tester);
          await harness.waitUntilFound(tester, find.byType(QRActions));

          // Открываем «Уведомления» -> «Настройки уведомлений».
          await tester.tap(find.text('Уведомления'));
          await harness.waitUntilFound(tester, find.byType(NotificationsScreen));
          await tester.tap(find.byTooltip('Настройки уведомлений'));
          await harness.waitUntilFound(
            tester,
            find.byType(NotificationsSettingsScreen),
          );
          expect(find.text('Настройки уведомлений'), findsOneWidget);

          // При выключенном realtime_enabled SSE-поток ещё не открыт.
          expect(harness.backend.sseClientCount, 0);

          // Отправляем частичный PATCH через NotificationsService.updateSettings:
          // включаем realtime_enabled, отключаем new_task, задаём горизонт 7 дней.
          await harness.awaitAsync(
            tester,
            NotificationsService.instance.updateSettings({
              'realtime_enabled': true,
              'max_future_days': 7,
              'type_preferences': {'new_task': false},
            }),
          );

          final patchReqs = harness.backend.requestsFor(
            '/v1/company/notifications/mobile/settings',
            method: 'PATCH',
          );
          expect(patchReqs, hasLength(1));
          final body = patchReqs.single.jsonBody as Map<String, dynamic>;
          expect(body['realtime_enabled'], isTrue);
          expect(body['max_future_days'], 7);
          expect((body['type_preferences'] as Map)['new_task'], isFalse);

          // Локальное состояние обновилось, а включение realtime_enabled открыло SSE.
          final saved = NotificationsService.instance.settings.value;
          expect(saved.realtimeEnabled, isTrue);
          expect(saved.maxFutureDays, 7);
          expect(saved.typePreferences[NotificationTypes.newTask], isFalse);
          expect(
            saved.typePreferences[NotificationTypes.repairAssigned],
            isTrue,
          );
          await harness.waitForCondition(
            tester,
            () => harness.backend.sseClientCount == 1,
            reason: 'Включение realtime_enabled должно открыть SSE-поток',
          );

          // Возвращаемся назад в ленту уведомлений.
          await tester.tap(find.byType(BackButton));
          await harness.waitUntilFound(tester, find.byType(NotificationsScreen));

          // Повторный bootstrap подтягивает сохранённые на сервере настройки.
          await harness.awaitAsync(
            tester,
            NotificationsService.instance.bootstrap(),
          );
          expect(NotificationsService.instance.settings.value.maxFutureDays, 7);
          expect(
            NotificationsService.instance.settings.value
                .typePreferences[NotificationTypes.newTask],
            isFalse,
          );
        },
      );
    },
  );

  testWidgets(
    'SSE-поток (M4): 401 при открытии потока запускает /v1/auth/refresh и повторно открывает поток с новым токеном',
    (tester) async {
      await E2EAppHarness.run(
        tester,
        configureBackend: (backend) {
          backend.notificationSettings['realtime_enabled'] = true;
        },
        (harness) async {
          await harness.signInDirectly(tester);
          final oldAccess = GlobalState.authUser!.JWTToken;

          // Первая попытка открытия SSE-потока получает 401.
          harness.backend.enqueueResponse(
            '/v1/company/notifications/mobile/stream',
            FakeHttpResponse.json(401, {'detail': 'Access token expired'}),
            method: 'GET',
          );

          await harness.pumpApp(tester);
          await harness.waitUntilFound(tester, find.byType(QRActions));

          // Ожидаем: 1-я попытка stream -> 401 -> POST /v1/auth/refresh -> 2-я попытка stream -> 200.
          await harness.waitForCondition(
            tester,
            () => harness.backend.sseClientCount == 1,
            reason: 'После refresh SSE-поток должен успешно переподключиться',
          );

          final refreshReqs =
              harness.backend.requestsFor('/v1/auth/refresh', method: 'POST');
          expect(refreshReqs, hasLength(1));

          final streamReqs = harness.backend.requestsFor(
            '/v1/company/notifications/mobile/stream',
            method: 'GET',
          );
          expect(streamReqs.length, greaterThanOrEqualTo(2));
          expect(streamReqs[0].header('authorization'), 'Bearer $oldAccess');
          final newAccess = GlobalState.authUser!.JWTToken;
          expect(newAccess, isNot(equals(oldAccess)));
          expect(streamReqs[1].header('authorization'), 'Bearer $newAccess');
        },
      );
    },
  );

  testWidgets(
    'SSE-поток (M4): сигналы equipment_changed, repair_changed, access_changed, announcements_changed и mobile_support_changed обновляют UI',
    (tester) async {
      await E2EAppHarness.run(
        tester,
        configureBackend: (backend) {
          backend.notificationSettings['realtime_enabled'] = true;
          backend.equipment = [
            FakeSampoBackend.equipmentJson(
              id: 1,
              uuid: 'eq-sse-1',
              name: 'Компрессор К-50',
              state: 'in_operation',
            ),
          ];
          backend.repairs = [
            FakeSampoBackend.repairJson(
              id: 701,
              uuid: 'rep-sse-1',
              equipmentUuid: 'eq-sse-1',
              equipmentName: 'Компрессор К-50',
              responsibleUserUuid: 'walker-1',
            ),
          ];
        },
        (harness) async {
          await harness.signInDirectly(tester);
          await harness.pumpApp(tester);
          await harness.waitUntilFound(tester, find.byType(QRActions));
          await harness.waitForCondition(
            tester,
            () => harness.backend.sseClientCount == 1,
            reason: 'SSE-поток должен подключиться при realtime_enabled=true',
          );
          await harness.waitForNetworkIdle(tester);

          // 1. equipment_changed — локально обновляет состояние оборудования и счётчик ремонтов.
          harness.backend.emitSseEvent('equipment_changed', {
            'equipment_uuid': 'eq-sse-1',
            'state': 'in_repair',
            'unfinished_repairs_counts': {'open': 1, 'under_review': 0},
          });
          await harness.waitForCondition(
            tester,
            () => harness.dataProvider.inventoryRecords
                .any((e) => e.uuid == 'eq-sse-1' && e.state == 'in_repair'),
            reason: 'equipment_changed должен обновить state оборудования в кэше',
          );

          // 2. repair_changed — после 1с склейки перечитывает ремонты и обновляет бейдж (1 -> 2).
          expect(harness.dataProvider.activeRepairsCount.value, 1);
          harness.backend.repairs.add(
            FakeSampoBackend.repairJson(
              id: 702,
              uuid: 'rep-sse-2',
              equipmentUuid: 'eq-sse-1',
              equipmentName: 'Компрессор К-50',
              responsibleUserUuid: 'walker-1',
            ),
          );
          harness.backend.emitSseEvent('repair_changed', {'action': 'created'});
          await harness.waitForCondition(
            tester,
            () => harness.dataProvider.activeRepairsCount.value == 2,
            step: const Duration(milliseconds: 100),
            reason: 'repair_changed должен обновить список ремонтов и счётчик',
          );
          expect(find.text('2'), findsWidgets);

          // 3. announcements_changed — перечитывает объявления и увеличивает бейдж уведомлений.
          harness.backend.announcements.add(
            FakeSampoBackend.announcementJson(
              uuid: 'ann-sse-1',
              title: 'Плановые работы на сервере',
              body: 'Сегодня в 22:00 возможен кратковременный перерыв.',
              importance: 'important',
            ),
          );
          harness.backend.emitSseEvent('announcements_changed', {});
          await harness.waitForCondition(
            tester,
            () => AnnouncementsService.instance.current.value
                .any((a) => a.uuid == 'ann-sse-1'),
            reason: 'announcements_changed должен подгрузить новое объявление',
          );
          await harness.waitUntilFound(tester, find.text('1 новых'));

          // 4. mobile_support_changed — перечитывает статус поддержки и рисует SupportStatusBanner.
          harness.backend.mobileSupportStatus = {
            'status': 'ending_soon',
            'version_name': '1.0.0',
            'support_ends_at': DateTime.now()
                .toUtc()
                .add(const Duration(days: 3))
                .toIso8601String(),
            'update_url': 'https://www.rustore.ru/catalog/app/local.sampo',
            'work_blocked': false,
          };
          harness.backend.emitSseEvent('mobile_support_changed', {});
          await harness.waitUntilFound(
            tester,
            find.text(MobileSupportStrings.endingSoonTitle),
          );
          expect(find.text(MobileSupportStrings.update), findsOneWidget);

          // 5. notification с action=access_changed — перечитывает /v1/user/me и
          // запирает плитку «ЗИП» замком без перезапуска приложения.
          expect(find.byType(NoAccessIcon), findsNothing);
          final walker = harness.backend.usersByUsername['walker1']!;
          walker.permissions.remove(Perm.sparePartsView);
          walker.accessVersion = 'v2';
          harness.backend.emitSseEvent('notification', {
            'action': 'access_changed',
          });
          await harness.waitForCondition(
            tester,
            () => !harness.dataProvider.sectionAccess.spareParts,
            step: const Duration(milliseconds: 100),
            reason:
                'access_changed должен перечитать профиль доступа и отозвать право ЗИП',
          );
          await harness.waitUntilFound(tester, find.byType(NoAccessIcon));
        },
      );
    },
  );

  testWidgets(
    'Объявления: показ важного и релизного объявления, прочтение (PUT /read) и скрытие (DELETE 204)',
    (tester) async {
      await E2EAppHarness.run(
        tester,
        configureBackend: (backend) {
          backend.announcements = [
            FakeSampoBackend.announcementJson(
              uuid: 'ann-important-1',
              title: 'Важное сообщение цеха',
              body: 'Перед началом смены проверьте манометры.',
              importance: 'important',
              kind: 'custom',
            ),
            FakeSampoBackend.announcementJson(
              uuid: 'ann-release-1',
              title: 'Вышла версия 2.0',
              body: 'Добавлена поддержка новых датчиков.',
              importance: 'normal',
              kind: 'release',
              targetVersion: '2.0.0',
              updateUrl: 'https://www.rustore.ru/catalog/app/local.sampo',
            ),
          ];
        },
        (harness) async {
          await harness.signInDirectly(tester);
          await harness.pumpApp(tester);
          await harness.waitUntilFound(tester, find.byType(QRActions));

          // Оба непрочитанных объявления отражены в бейдже «Уведомления» на главной.
          await harness.waitUntilFound(tester, find.text('2 новых'));

          await tester.tap(find.text('Уведомления'));
          await harness.waitUntilFound(tester, find.byType(NotificationsScreen));
          await harness.waitUntilFound(
            tester,
            find.text('Важное сообщение цеха'),
          );
          expect(find.text('Вышла версия 2.0'), findsOneWidget);
          expect(find.text(AnnouncementStrings.important), findsOneWidget);
          expect(find.text(AnnouncementStrings.version('2.0.0')), findsOneWidget);

          // Открываем важное обычное объявление: сразу отмечается прочитанным
          // (PUT /read) и показывает кнопку «Удалить объявление».
          await tester.tap(find.text('Важное сообщение цеха'));
          await tester.pump(const Duration(milliseconds: 400));
          await harness.waitUntilFound(
            tester,
            find.text(AnnouncementStrings.delete),
          );
          await harness.waitForCondition(
            tester,
            () => harness.backend
                .requestsFor(
                  '/v1/system/announcements/ann-important-1/read',
                  method: 'PUT',
                )
                .isNotEmpty,
            reason: 'Открытие объявления должно отправить PUT /read',
          );

          // Скрываем (удаляем) обычное объявление -> DELETE 204, шторка закрывается,
          // карточка пропадает из списка.
          final deleteBtn = find.text(AnnouncementStrings.delete);
          await tester.ensureVisible(deleteBtn);
          await tester.pump(const Duration(milliseconds: 200));
          await tester.tap(deleteBtn);
          await tester.pump(const Duration(milliseconds: 400));
          await harness.waitForCondition(
            tester,
            () => harness.backend
                .requestsFor(
                  '/v1/system/announcements/ann-important-1',
                  method: 'DELETE',
                )
                .isNotEmpty,
            reason: 'Кнопка удаления должна отправить DELETE объявления',
          );
          await harness.waitUntilGone(
            tester,
            find.text('Важное сообщение цеха'),
          );
          expect(find.text('1 новых'), findsOneWidget);

          // Открываем релизное объявление: есть кнопка обновления, но кнопки удаления нет.
          await tester.tap(find.text('Вышла версия 2.0'));
          await tester.pump(const Duration(milliseconds: 400));
          await harness.waitUntilFound(
            tester,
            find.text(MobileSupportStrings.update),
          );
          expect(find.text(AnnouncementStrings.delete), findsNothing);
          await harness.waitForCondition(
            tester,
            () => harness.backend
                .requestsFor(
                  '/v1/system/announcements/ann-release-1/read',
                  method: 'PUT',
                )
                .isNotEmpty,
            reason: 'Открытие релизного объявления должно отправить PUT /read',
          );

          // Закрываем шторку -> на экране уведомлений и на главной «Нет новых».
          Navigator.of(
            tester.element(find.text(MobileSupportStrings.update)),
          ).pop();
          await tester.pump(const Duration(milliseconds: 400));
          expect(find.text('Все прочитаны'), findsOneWidget);

          await tester.tap(find.byType(BackButton));
          await harness.waitUntilFound(tester, find.byType(QRActions));
          expect(find.text('Нет новых'), findsOneWidget);
        },
      );
    },
  );

  testWidgets(
    'Объявления (офлайн): удаление в офлайне сохраняется в _pendingDelete, переживает холодный рестарт и досылает DELETE онлайн',
    (tester) async {
      await E2EAppHarness.run(
        tester,
        configureBackend: (backend) {
          backend.announcements = [
            FakeSampoBackend.announcementJson(
              uuid: 'ann-offline-del-1',
              title: 'Офлайн-объявление к удалению',
              body: 'Сообщение для проверки отложенного удаления.',
              importance: 'important',
              kind: 'custom',
            ),
          ];
        },
        (harness) async {
          await harness.signInDirectly(tester);
          await harness.pumpApp(tester);
          await harness.waitUntilFound(tester, find.text('1 новых'));

          await tester.tap(find.text('Уведомления'));
          await harness.waitUntilFound(tester, find.byType(NotificationsScreen));
          await harness.waitUntilFound(
            tester,
            find.text('Офлайн-объявление к удалению'),
          );
          await harness.waitForNetworkIdle(tester);

          // Уходим в офлайн и удаляем объявление из карточки.
          harness.goOffline();
          await tester.tap(find.text('Офлайн-объявление к удалению'));
          await tester.pump(const Duration(milliseconds: 400));
          final deleteBtn = find.text(AnnouncementStrings.delete);
          await harness.waitUntilFound(tester, deleteBtn);
          await tester.ensureVisible(deleteBtn);
          await tester.pump(const Duration(milliseconds: 200));
          await tester.tap(deleteBtn);
          await tester.pump(const Duration(milliseconds: 400));

          // Карточка скрылась сразу, DELETE ещё не уходил, очередь сохранилась на диске.
          await harness.waitUntilGone(
            tester,
            find.text('Офлайн-объявление к удалению'),
          );
          expect(
            harness.backend.requestsFor(
              '/v1/system/announcements/ann-offline-del-1',
              method: 'DELETE',
            ),
            isEmpty,
          );
          final companyScope = '${harness.dataProvider.company?.id ?? ''}';
          final delKey = announcementDeletesKey(
            GlobalState.authUser!.uuid,
            harness.backend.baseUrl,
            companyScope: companyScope,
          );
          await harness.waitForCondition(
            tester,
            () => (harness.dataProvider.stringBox.get(delKey) ?? '')
                .contains('ann-offline-del-1'),
            reason:
                'Офлайн-удаление объявления должно сохраниться в stringBox ($delKey)',
          );

          // Возвращаем связь и выполняем холодный перезапуск.
          harness.goOnline();
          await harness.reopenColdStart(tester);
          await harness.waitUntilFound(tester, find.byType(QRActions));

          // При старте очередь _pendingDelete поднимается с диска и досылает DELETE.
          await harness.waitForCondition(
            tester,
            () => harness.backend
                .requestsFor(
                  '/v1/system/announcements/ann-offline-del-1',
                  method: 'DELETE',
                )
                .isNotEmpty,
            reason:
                'После холодного старта и возврата связи ожидался DELETE объявления',
          );
          await harness.waitForCondition(
            tester,
            () => harness.dataProvider.stringBox.get(delKey) == null,
            reason: 'После подтверждения 204 очередь удалений должна очиститься',
          );
          expect(harness.backend.announcements, isEmpty);
          expect(find.text('Нет новых'), findsOneWidget);
        },
      );
    },
  );

  testWidgets(
    'Сервис → Синхронизировать данные: 409 sync_busy (Retry-After), resync_required на 1-й странице и честный итог',
    (tester) async {
      await E2EAppHarness.run(
        tester,
        configureBackend: (backend) {
          backend.equipment = [
            FakeSampoBackend.equipmentJson(
              id: 1,
              uuid: 'eq-sync-1',
              name: 'Пресс П-10',
            ),
          ];
          backend.spareParts = [
            FakeSampoBackend.sparePartJson(
              uuid: 'sp-sync-1',
              name: 'Ремень приводной',
              quantity: 5,
            ),
          ];
        },
        (harness) async {
          await harness.signInDirectly(tester);
          await harness.pumpApp(tester);
          await harness.waitUntilFound(tester, find.byType(QRActions));
          await harness.waitForNetworkIdle(tester);

          // Подготавливаем изменения на сервере и инъекции протокольных ответов:
          // 1. На ЗИП отдаём 409 sync_busy с Retry-After: 1 — клиент должен
          //    подождать и успешно догрузить обновлённый остаток.
          harness.backend.spareParts[0]['quantity'] = '12.00';
          harness.backend.enqueueResponse(
            '/v1/company/spare_parts/',
            FakeHttpResponse.json(
              409,
              {'code': 'sync_busy', 'detail': 'Sync window busy'},
              headers: const {'retry-after': '1'},
            ),
            method: 'GET',
          );

          // 2. На оборудовании отдаём resync_required на первой странице
          //    инкрементального окна (access_changed), затем resync_required
          //    на первой странице полного окна (window_changed), и только на
          //    третьем запросе — реальные данные с новым станком.
          harness.backend.equipment.add(
            FakeSampoBackend.equipmentJson(
              id: 2,
              uuid: 'eq-sync-2',
              name: 'Станок ЧПУ-2',
            ),
          );
          harness.backend.enqueueResponse(
            '/v1/company/equipment/',
            FakeHttpResponse.json(200, {
              'items': const <dynamic>[],
              'deleted': const <dynamic>[],
              'sync_until': null,
              'next_cursor': null,
              'resync_required': true,
              'reason': 'access_changed',
            }),
            method: 'GET',
          );
          harness.backend.enqueueResponse(
            '/v1/company/equipment/',
            FakeHttpResponse.json(200, {
              'items': const <dynamic>[],
              'deleted': const <dynamic>[],
              'sync_until': null,
              'next_cursor': null,
              'resync_required': true,
              'reason': 'window_changed',
            }),
            method: 'GET',
          );

          final meCountBefore = harness.backend
              .requestsFor('/v1/user/me', method: 'GET')
              .length;
          final eqCountBefore = harness.backend
              .requestsFor('/v1/company/equipment/', method: 'GET')
              .length;
          final spCountBefore = harness.backend
              .requestsFor('/v1/company/spare_parts/', method: 'GET')
              .length;

          // Раскрываем блок «Сервис» и нажимаем «Синхронизировать данные».
          await _scrollDownTo(tester, find.text('Сервис'));
          await tester.tap(find.text('Сервис'));
          await harness.pumpFrames(tester, count: 6);
          await _scrollDownTo(tester, find.text(Strings.syncData));
          await tester.tap(find.text(Strings.syncData));

          // Ждём диалог честного итога (прокачка тиков прокрутит Retry-After 1с).
          await harness.waitUntilFound(
            tester,
            find.text(DialogStrings.syncAllDone),
          );

          // Проверяем, что обе защиты отработали без потери данных:
          final eqCountAfter = harness.backend
              .requestsFor('/v1/company/equipment/', method: 'GET')
              .length;
          final spCountAfter = harness.backend
              .requestsFor('/v1/company/spare_parts/', method: 'GET')
              .length;
          final meCountAfter = harness.backend
              .requestsFor('/v1/user/me', method: 'GET')
              .length;

          expect(
            eqCountAfter - eqCountBefore,
            greaterThanOrEqualTo(3),
            reason:
                'Ожидались: incremental resync_required -> full resync_required -> успешный полный проход',
          );
          expect(
            spCountAfter - spCountBefore,
            greaterThanOrEqualTo(2),
            reason: 'Ожидался повтор запроса ЗИП после 409 sync_busy',
          );
          expect(
            meCountAfter,
            greaterThan(meCountBefore),
            reason: 'access_changed должен перечитать профиль /v1/user/me',
          );
          expect(
            harness.dataProvider.inventoryRecords
                .any((e) => e.uuid == 'eq-sync-2'),
            isTrue,
          );
          expect(
            harness.dataProvider.spareParts
                .firstWhere((s) => s.uuid == 'sp-sync-1')
                .quantity,
            closeTo(12.0, 0.01),
          );

          // Закрываем диалог успеха.
          await tester.tap(find.text(DialogStrings.understand));
          await harness.pumpFrames(tester, count: 4);

          // Проверяем честный итог при наличии отклонённого осмотра в очереди:
          // вместо «успешно» показывается диалог об отказе с переходом в разбор.
          await harness.awaitAsync(
            tester,
            harness.dataProvider.scanBox.put(
              'rejected-scan-sync-check',
              Scan(
                equipmentUuid: 'eq-sync-1',
                resultStatus: 'closed',
                comment: 'Проблемный осмотр',
                lastError: 'Осмотр отклонён сервером',
                ownerUuid: 'walker-1',
                ownerServer: harness.backend.baseUrl,
              ),
            ),
          );
          harness.dataProvider.refreshRejectedScansCount();
          await harness.pumpFrames(tester, count: 3);

          await _scrollDownTo(tester, find.text(Strings.syncData));
          await tester.tap(find.text(Strings.syncData));
          await harness.waitUntilFound(
            tester,
            find.text(DialogStrings.syncScansRejectedTitle),
          );
          expect(find.text(RejectedQueueStrings.syncResolveAll), findsOneWidget);
          expect(find.text(DialogStrings.syncAllDone), findsNothing);
        },
      );
    },
  );

  testWidgets(
    'Сверка ремонтов POST /v1/repairs/reconcile: переназначенный в вебе ремонт исчезает без перезапуска приложения',
    (tester) async {
      await E2EAppHarness.run(
        tester,
        configureBackend: (backend) {
          backend.equipment = [
            FakeSampoBackend.equipmentJson(
              id: 1,
              uuid: 'eq-rec-1',
              name: 'Конвейер Л-1',
            ),
          ];
          backend.repairs = [
            FakeSampoBackend.repairJson(
              id: 801,
              uuid: 'rep-keep-1',
              equipmentUuid: 'eq-rec-1',
              equipmentName: 'Конвейер Л-1',
              comment: 'Остаётся за мной',
              responsibleUserUuid: 'walker-1',
            ),
            FakeSampoBackend.repairJson(
              id: 802,
              uuid: 'rep-reassigned-2',
              equipmentUuid: 'eq-rec-1',
              equipmentName: 'Конвейер Л-1',
              comment: 'Переназначат другому',
              responsibleUserUuid: 'walker-1',
            ),
          ];
        },
        (harness) async {
          await harness.signInDirectly(tester);
          await harness.pumpApp(tester);
          await harness.waitUntilFound(tester, find.byType(QRActions));
          await harness.waitForNetworkIdle(tester);

          // После первого полного прохода оба ремонта в кэше, на плитке бейдж «2».
          expect(harness.dataProvider.activeRepairsCount.value, 2);

          // В вебе ремонт №802 переназначили другому обходчику: он просто
          // пропадает из нашей выдачи (без попадания в `deleted`).
          harness.backend.repairs
              .removeWhere((r) => r['uuid'] == 'rep-reassigned-2');

          // Запускаем «Сервис → Синхронизировать данные» — пойдёт инкрементальный
          // проход ремонтов + POST /v1/repairs/reconcile.
          await _scrollDownTo(tester, find.text('Сервис'));
          await tester.tap(find.text('Сервис'));
          await harness.pumpFrames(tester, count: 6);
          await _scrollDownTo(tester, find.text(Strings.syncData));
          await tester.tap(find.text(Strings.syncData));
          await harness.waitUntilFound(
            tester,
            find.text(DialogStrings.syncAllDone),
          );
          await tester.tap(find.text(DialogStrings.understand));
          await harness.pumpFrames(tester, count: 4);

          // Проверяем, что reconcile действительно вызвался и удалил rep-reassigned-2.
          final reconcileReqs = harness.backend
              .requestsFor('/v1/repairs/reconcile', method: 'POST');
          expect(reconcileReqs, isNotEmpty);
          final sentKnown =
              (reconcileReqs.last.jsonBody as Map)['known_uuids'] as List;
          expect(sentKnown, containsAll(['rep-keep-1', 'rep-reassigned-2']));
          expect(harness.dataProvider.activeRepairsCount.value, 1);

          // Открываем раздел «Ремонты» — в списке только №801, №802 исчез.
          await tester.drag(
            find.byWidgetPredicate(
              (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
            ).first,
            const Offset(0, 400),
          );
          await harness.pumpFrames(tester, count: 4);
          await tester.tap(find.text('Ремонты'));
          await harness.waitUntilFound(tester, find.byType(RepairsListScreen));
          expect(find.textContaining('801'), findsWidgets);
          expect(find.textContaining('802'), findsNothing);
        },
      );
    },
  );
}

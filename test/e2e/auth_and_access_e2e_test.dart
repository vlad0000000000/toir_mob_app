@Tags(['e2e', 'e2e_auth', 'e2e_access'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/settings.dart';
import 'package:qr_scan_industry/src/data/data_provider.dart';
import 'package:qr_scan_industry/src/http/api.dart';
import 'package:qr_scan_industry/src/model/access_profile.dart';
import 'package:qr_scan_industry/src/model/scan.dart';
import 'package:qr_scan_industry/src/login/login_screen.dart';
import 'package:qr_scan_industry/src/onboarding/onboarding_welcome_screen.dart';
import 'package:qr_scan_industry/src/qr/qa_actions.dart';
import 'package:qr_scan_industry/src/qr/qr_result_screen.dart';
import 'package:qr_scan_industry/src/widgets/no_access.dart';
import 'package:qr_scan_industry/src/widgets/session_expired_strip.dart';
import 'package:qr_scan_industry/strings.dart';

import 'support/e2e_app_harness.dart';
import 'support/fake_sampo_backend.dart';

void main() {
  group('Этап 2. Вход, сессия, права роли, мультикаунт и блокировки', () {
    testWidgets(
      '1. Гость перенаправляется на /login с защищённых маршрутов (/tasks, /repairs, /actions), но /knowledge_base не редиректит',
      (tester) async {
        for (final protectedPath in const ['/tasks', '/repairs', '/actions']) {
          await E2EAppHarness.run(
            tester,
            initialLocation: protectedPath,
            (harness) async {
              await harness.pumpApp(tester);
              await harness.waitUntilFound(
                tester,
                find.byType(LoginScreen),
                reason:
                    'Неавторизованный переход на $protectedPath должен вести на /login',
              );
              expect(harness.router.location, '/login');
            },
          );
        }

        // Проверяем публичный маршрут /knowledge_base через реальный parser +
        // redirect GoRouter (без поднятия платформенного Android WebView).
        await E2EAppHarness.run(tester, (harness) async {
          await harness.pumpApp(tester);
          await harness.waitUntilFound(tester, find.byType(LoginScreen));
          final parser = harness.router.routeInformationParser;
          final ctx = tester.element(find.byType(LoginScreen));
          final publicMatch = await parser.parseRouteInformationWithDependencies(
            RouteInformation(uri: Uri.parse('/knowledge_base')),
            ctx,
          );
          final protectedMatch =
              await parser.parseRouteInformationWithDependencies(
            RouteInformation(uri: Uri.parse('/tasks')),
            ctx,
          );
          expect(publicMatch.uri.path, '/knowledge_base');
          expect(protectedMatch.uri.path, '/login');
        });
      },
    );

    testWidgets(
      '2. Отказ во входе (401) без refresh -> кнопка разблокируется -> повторный вход открывает /actions',
      (tester) async {
        await E2EAppHarness.run(tester, (harness) async {
          await harness.pumpApp(tester);
          await harness.submitLoginForm(
            tester,
            username: 'walker1',
            password: 'wrong-password',
          );

          await harness.waitUntilFound(
            tester,
            find.text(Strings.invalidCredentialsTitle),
          );
          expect(
            harness.backend.requestsFor('/v1/auth/login', method: 'POST').length,
            1,
          );
          expect(harness.backend.requestsFor('/v1/auth/refresh'), isEmpty);

          await tester.tap(find.text(DialogStrings.understand));
          await harness.waitUntilGone(
            tester,
            find.text(Strings.invalidCredentialsTitle),
          );

          // Кнопка входа снова активна, повторный вход успешен.
          final submitButton = tester.widget<ElevatedButton>(
            find.widgetWithText(ElevatedButton, Strings.login),
          );
          expect(submitButton.onPressed, isNotNull);

          await harness.submitLoginForm(
            tester,
            username: 'walker1',
            password: 'password123',
          );
          await harness.waitUntilFound(tester, find.byType(QRActions));
          expect(GlobalState.isAuthorized, isTrue);
          expect(GlobalState.authUser?.username, 'walker1');
        });
      },
    );

    testWidgets(
      '3. Первый вход ведёт на онбординг, пропуск открывает /actions и сохраняется после холодного перезапуска',
      (tester) async {
        await E2EAppHarness.run(
          tester,
          onboardingCompleted: false,
          (harness) async {
            await harness.pumpApp(tester);
            await harness.submitLoginForm(
              tester,
              username: 'walker1',
              password: 'password123',
            );

            await harness.waitUntilFound(
              tester,
              find.byType(OnboardingWelcomeScreen),
              reason:
                  'При onboardingCompleted == false вход должен вести на /onboarding',
            );

            final skipButton = find.text('Пропустить');
            await tester.ensureVisible(skipButton);
            await tester.tap(skipButton);

            await harness.waitUntilFound(
              tester,
              find.byType(QRActions),
              reason: 'После пропуска онбординга должна открыться главная /actions',
            );
            expect(Settings.onboardingCompleted, isTrue);

            // Холодный перезапуск на том же каталоге Hive: сразу /actions.
            await harness.reopenColdStart(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));
            expect(find.byType(OnboardingWelcomeScreen), findsNothing);
            expect(Settings.onboardingCompleted, isTrue);
          },
        );
      },
    );

    testWidgets(
      '4. Вход под ролью admin отклоняется (WalkerOnlyException) и не пускает на /actions',
      (tester) async {
        await E2EAppHarness.run(
          tester,
          configureBackend: (backend) {
            backend.addUser(
              FakeBackendUser(
                uuid: 'admin-1',
                username: 'admin1',
                password: 'password123',
                baseRole: 'admin',
                fullName: 'Администратор',
              ),
            );
          },
          (harness) async {
            await harness.pumpApp(tester);
            await harness.submitLoginForm(
              tester,
              username: 'admin1',
              password: 'password123',
            );

            await harness.waitUntilFound(
              tester,
              find.text(Strings.walkerOnlyTitle),
              reason: 'Роль admin должна получить диалог «Доступ запрещен»',
            );
            expect(GlobalState.isAuthorized, isFalse);
            expect(find.byType(QRActions), findsNothing);
            expect(find.byType(LoginScreen), findsOneWidget);
          },
        );
      },
    );

    testWidgets(
      '5a. Протухший access_token прозрачно обновляется через POST /v1/auth/refresh и повторяет запрос без выхода',
      (tester) async {
        await E2EAppHarness.run(
          tester,
          configureBackend: (backend) {
            backend.equipment = [
              FakeSampoBackend.equipmentJson(
                id: 1,
                uuid: 'eq-refresh-1',
                name: 'Станок ЧПУ-1',
              ),
            ];
          },
          (harness) async {
            await harness.signInDirectly(tester);
            await harness.pumpApp(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));
            await harness.waitForNetworkIdle(tester);

            final oldAccess = GlobalState.authUser!.JWTToken;
            final oldRefresh = GlobalState.authUser!.refreshToken;
            expect(oldRefresh, isNotNull);

            // Аннулируем только access_token (refresh остаётся живым).
            harness.backend.expireAllAccessTokens();

            await harness.awaitAsync(tester, harness.dataProvider.mainSync());
            await harness.waitForNetworkIdle(tester);

            expect(
              harness.backend.requestsFor('/v1/auth/refresh', method: 'POST'),
              isNotEmpty,
              reason: 'При 401 клиент должен обменять refresh_token',
            );
            expect(GlobalState.isAuthorized, isTrue);
            expect(GlobalState.authUser!.JWTToken, isNot(oldAccess));
            expect(GlobalState.authUser!.refreshToken, isNot(oldRefresh));
            expect(find.byType(QRActions), findsOneWidget);
            expect(find.byType(LoginScreen), findsNothing);
          },
        );
      },
    );

    testWidgets(
      '5b. Отказ refresh на главной немедленно переводит на /login с окном «Сессия истекла» и подставленным логином',
      (tester) async {
        await E2EAppHarness.run(tester, (harness) async {
          await harness.signInDirectly(tester);
          await harness.pumpApp(tester);
          await harness.waitUntilFound(tester, find.byType(QRActions));
          await harness.waitForNetworkIdle(tester);

          // Аннулируем и access, и refresh -> RefreshRejected.
          harness.backend.expireAllAccessTokens();
          harness.backend.revokeAllRefreshTokens();

          // Запускаем рабочий запрос (синхронизацию), который получит 401 -> 401 refresh.
          await harness.awaitAsync(tester, harness.dataProvider.mainSync());

          await harness.waitUntilFound(
            tester,
            find.byType(LoginScreen),
            reason: 'После RefreshRejected на главной должен произойти выход на /login',
          );
          await harness.waitUntilFound(
            tester,
            find.text(SessionStrings.title),
            reason: 'На экране входа должно показаться окно «Сессия истекла»',
          );
          expect(GlobalState.isAuthorized, isFalse);

          // Проверяем, что логин walker1 автоматически подставлен в поле.
          final loginField = tester.widget<TextFormField>(
            find
                .descendant(
                  of: find.byType(LoginScreen),
                  matching: find.byType(TextFormField),
                )
                .first,
          );
          expect(loginField.controller?.text, 'walker1');
        });
      },
    );

    testWidgets(
      '5c. Отказ refresh при открытой форме осмотра удерживает экран с SessionExpiredStrip и выводит на /login после закрытия формы',
      (tester) async {
        await E2EAppHarness.run(
          tester,
          configureBackend: (backend) {
            backend.equipment = [
              FakeSampoBackend.equipmentJson(
                id: 10,
                uuid: 'eq-hold-1',
                name: 'Насос ЦНС-60',
              ),
            ];
          },
          (harness) async {
            await harness.signInDirectly(tester);
            await harness.pumpApp(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));
            await harness.waitForNetworkIdle(tester);

            final machine = harness.dataProvider.inventoryRecords.first;
            // Открываем форму осмотра (/qr_result), которая держит HoldsSessionSignOut.
            harness.router.push('/qr_result', extra: machine);
            await harness.waitUntilFound(tester, find.byType(QRResultScreen));
            expect(harness.dataProvider.sessionSignOutHolds.value, 1);

            // Сессия умирает на сервере.
            harness.backend.expireAllAccessTokens();
            harness.backend.revokeAllRefreshTokens();

            await harness.awaitAsync(tester, harness.dataProvider.mainSync());
            await harness.pumpFrames(tester, count: 4);

            // Пока форма открыта, пользователя НЕ выкидывают, сверху видна полоса.
            expect(GlobalState.isAuthorized, isTrue);
            expect(find.byType(QRResultScreen), findsOneWidget);
            expect(find.byType(LoginScreen), findsNothing);
            await harness.waitUntilFound(
              tester,
              find.byType(SessionExpiredStrip),
            );
            expect(find.text(SessionStrings.title), findsOneWidget);
            expect(find.text(SessionStrings.formBanner), findsOneWidget);

            // Сохраняем офлайн-осмотр в очередь, чтобы убедиться, что данные не теряются.
            final localScan = Scan(
              equipmentUuid: machine.uuid,
              resultStatus: 'closed',
              comment: 'Осмотр при истёкшей сессии',
              createdAt: DateTime.now().toUtc().toIso8601String(),
              ownerUuid: GlobalState.authUser!.uuid,
              ownerServer: harness.backend.baseUrl,
            );
            await harness.awaitAsync(
              tester,
              harness.dataProvider.addScan(localScan),
            );
            expect(harness.dataProvider.scanBox.length, 1);

            // Закрываем форму -> удержание снимается -> автоматический выход на /login.
            harness.router.pop();
            await harness.waitUntilFound(
              tester,
              find.byType(LoginScreen),
              reason:
                  'После закрытия формы удержание должно сняться и перевести на /login',
            );
            await harness.waitUntilFound(
              tester,
              find.text(SessionStrings.title),
            );
            expect(GlobalState.isAuthorized, isFalse);
            expect(
              harness.dataProvider.scanBox.length,
              1,
              reason: 'Неотправленный осмотр должен остаться в очереди',
            );
          },
        );
      },
    );

    testWidgets(
      '6a. Блокировка по тарифу (403 subscription_expired) выводит на /login и запрещает офлайн-вход',
      (tester) async {
        await E2EAppHarness.run(tester, (harness) async {
          await harness.signInDirectly(tester);
          await harness.pumpApp(tester);
          await harness.waitUntilFound(tester, find.byType(QRActions));
          await harness.waitForNetworkIdle(tester);

          // Сервер отвечает 403 subscription_expired на следующий запрос.
          harness.backend.enqueueResponse(
            '/v1/company/equipment/',
            FakeHttpResponse.json(403, {
              'code': 'subscription_expired',
              'detail': 'Срок тарифа истёк',
            }),
            method: 'GET',
          );

          await harness.awaitAsync(
            tester,
            harness.dataProvider.syncInventory(),
          );

          await harness.waitUntilFound(
            tester,
            find.byType(LoginScreen),
            reason: 'При 403 subscription_expired должен произойти выход на /login',
          );
          await harness.waitUntilFound(
            tester,
            find.text(SubscriptionStrings.title(deactivated: false)),
          );
          expect(GlobalState.isAuthorized, isFalse);

          await tester.tap(find.text(DialogStrings.understand));
          await harness.waitUntilGone(
            tester,
            find.text(SubscriptionStrings.title(deactivated: false)),
          );

          // Выключаем сеть: офлайн-вход также заблокирован по тарифу!
          harness.goOffline();
          await harness.submitLoginForm(
            tester,
            username: 'walker1',
            password: 'password123',
          );
          await harness.waitUntilFound(
            tester,
            find.text(SubscriptionStrings.title(deactivated: false)),
            reason: 'После 403 subscription_expired офлайн-вход должен быть закрыт',
          );
          expect(GlobalState.isAuthorized, isFalse);
        });
      },
    );

    testWidgets(
      '6b. Отключённая роль (access_role_inactive) блокирует вход онлайн и офлайн',
      (tester) async {
        await E2EAppHarness.run(tester, (harness) async {
          // Сначала обходчик входит один раз, чтобы в Hive сохранилась локальная запись.
          await harness.signInDirectly(tester);
          await harness.pumpApp(tester);
          await harness.waitUntilFound(tester, find.byType(QRActions));
          await harness.waitForNetworkIdle(tester);

          // Во время работы администратор отключает роль обходчика -> 403 access_role_inactive.
          harness.backend.usersByUsername['walker1']!.roleActive = false;
          harness.backend.enqueueResponse(
            '/v1/company/equipment/',
            FakeHttpResponse.json(403, {
              'code': 'access_role_inactive',
              'detail': 'Роль доступа отключена',
            }),
            method: 'GET',
          );

          await harness.awaitAsync(
            tester,
            harness.dataProvider.syncInventory(),
          );
          await harness.waitUntilFound(tester, find.byType(LoginScreen));
          await harness.waitUntilFound(
            tester,
            find.text(AccessRoleStrings.roleInactiveTitle),
          );
          await tester.tap(find.text(DialogStrings.understand));
          await harness.waitUntilGone(
            tester,
            find.text(AccessRoleStrings.roleInactiveTitle),
          );

          // Пробуем войти в офлайне — роль отключена, вход запрещён.
          harness.goOffline();
          await harness.submitLoginForm(
            tester,
            username: 'walker1',
            password: 'password123',
          );
          await harness.waitUntilFound(
            tester,
            find.text(AccessRoleStrings.roleInactiveTitle),
            reason: 'С отключённой ролью офлайн-вход должен быть запрещён',
          );
          expect(GlobalState.isAuthorized, isFalse);
        });
      },
    );

    testWidgets(
      '6c. Статус поддержки версии (ending_soon -> 426 work_blocked) обновляет плашку на главной',
      (tester) async {
        final endsAt = DateTime.now()
            .toUtc()
            .add(const Duration(days: 5))
            .toIso8601String();
        await E2EAppHarness.run(
          tester,
          configureBackend: (backend) {
            backend.mobileSupportStatus = {
              'status': 'ending_soon',
              'version_name': '1.0.0',
              'support_ends_at': endsAt,
              'update_url':
                  'https://www.rustore.ru/catalog/app/pakgroup.qr.scanner.prod',
              'work_blocked': false,
            };
          },
          (harness) async {
            await harness.signInDirectly(tester);
            await harness.pumpApp(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));

            // Регистрация установки/статуса подгружает ending_soon -> видна плашка.
            await harness.awaitAsync(
              tester,
              harness.dataProvider.refreshSupportStatus(),
            );
            await harness.waitUntilFound(
              tester,
              find.text(MobileSupportStrings.endingSoonTitle),
              reason:
                  'При status=ending_soon на главной должна отображаться предупреждающая плашка',
            );
            expect(find.text(MobileSupportStrings.update), findsOneWidget);

            // Теперь сервер ограничивает работу версии (work_blocked=true) и
            // возвращает 426 на рабочий запрос -> onWorkBlocked обновляет статус.
            harness.backend.mobileSupportStatus = {
              'status': 'obsolete',
              'version_name': '1.0.0',
              'support_ends_at': endsAt,
              'update_url':
                  'https://www.rustore.ru/catalog/app/pakgroup.qr.scanner.prod',
              'work_blocked': true,
            };
            harness.backend.enqueueResponse(
              '/v1/company/fault_inspections/',
              FakeHttpResponse.json(426, {
                'detail': 'Работа этой версии ограничена',
              }),
              method: 'GET',
            );

            try {
              await harness.awaitAsync(
                tester,
                harness.dataProvider.api.getCurrentTasks(),
              );
            } catch (_) {
              // Ожидаем WorkBlockedException, который триггерит API.onWorkBlocked.
            }

            await harness.waitUntilFound(
              tester,
              find.text(MobileSupportStrings.workBlockedTitle),
              reason:
                  'После ответа 426 на главной должна появиться красная плашка ограничения работы',
            );
          },
        );
      },
    );

    testWidgets(
      '7. Права роли (SectionAccess): замок и диалог «Нет доступа», снятие замка на лету по X-Access-Version',
      (tester) async {
        await E2EAppHarness.run(
          tester,
          configureBackend: (backend) {
            final restricted = FakeBackendUser.defaultWalkerPermissions()
              ..remove(Perm.repairView)
              ..remove(Perm.repairCreate)
              ..remove(Perm.repairExecute)
              ..remove(Perm.sparePartsView);
            backend.usersByUsername['walker1']!
              ..permissions = restricted
              ..accessVersion = 'v1';
          },
          (harness) async {
            await harness.signInDirectly(tester);
            await harness.pumpApp(tester);
            await harness.waitUntilFound(tester, find.byType(QRActions));
            await harness.waitForNetworkIdle(tester);

            // Плитки «Ремонты» и «ЗИП» заперты замками (минимум 2 NoAccessIcon).
            expect(find.byType(NoAccessIcon), findsNWidgets(2));

            // Нажатие на «Ремонты» открывает диалог «Нет доступа», на /repairs не уходим.
            await tester.tap(find.text('Ремонты'));
            await harness.waitUntilFound(
              tester,
              find.text(AccessStrings.title),
            );
            expect(
              find.text(AccessStrings.body(AccessStrings.repairs)),
              findsOneWidget,
            );
            expect(harness.router.location, '/actions');

            await tester.tap(find.text(DialogStrings.understand));
            await harness.waitUntilGone(tester, find.text(AccessStrings.title));

            // Администратор в вебе выдаёт права на ремонты и ЗИП и меняет access_version.
            final user = harness.backend.usersByUsername['walker1']!;
            user.permissions.addAll([Perm.repairView, Perm.sparePartsView]);
            user.accessVersion = 'v2';

            final meBefore =
                harness.backend.requestsFor('/v1/user/me', method: 'GET').length;

            // Любой ответ с X-Access-Version: v2 запускает фоновую перечитку /v1/user/me.
            await harness.awaitAsync(
              tester,
              harness.dataProvider.api.getEquipmentStates(),
            );

            await harness.waitUntilGone(
              tester,
              find.byType(NoAccessIcon),
              reason:
                  'После смены X-Access-Version замки должны сняться на главной без перезахода',
            );
            // Даём 1–2 кадра, чтобы refreshAccess() перешёл от syncAccessProfile()
            // к mainSyncFresh(), и присоединяемся к уже идущему проходу до его завершения.
            await harness.pumpFrames(tester, count: 3);
            await harness.awaitAsync(tester, harness.dataProvider.mainSync());
            await harness.waitForNetworkIdle(tester);
            expect(
              harness.backend.requestsFor('/v1/user/me', method: 'GET').length,
              greaterThan(meBefore),
            );
          },
        );
      },
    );

    testWidgets(
      '8a. Мультикаунт: два обходчика на одном устройстве не смешивают кэш и офлайн-очереди',
      (tester) async {
        await E2EAppHarness.run(
          tester,
          seedDefaultWalker: false,
          configureBackend: (backend) {
            backend.addUser(
              FakeBackendUser(
                uuid: 'walker-a',
                username: 'walkerA',
                password: 'passA',
                fullName: 'Обходчик А',
              ),
            );
            backend.addUser(
              FakeBackendUser(
                uuid: 'walker-b',
                username: 'walkerB',
                password: 'passB',
                fullName: 'Обходчик Б',
              ),
            );
            backend.equipment = [
              FakeSampoBackend.equipmentJson(
                id: 101,
                uuid: 'eq-a',
                name: 'Станок Обходчика А',
              ),
            ];
          },
          (harness) async {
            await harness.pumpApp(tester);

            // 1. Вход под walkerA -> загружается оборудование eq-a.
            await harness.submitLoginForm(
              tester,
              username: 'walkerA',
              password: 'passA',
            );
            await harness.waitUntilFound(tester, find.byType(QRActions));
            await harness.waitForNetworkIdle(tester);
            expect(
              harness.dataProvider.inventoryRecords.map((e) => e.uuid),
              contains('eq-a'),
            );

            // 2. В офлайне сохраняем осмотр walkerA.
            harness.goOffline();
            await harness.awaitAsync(
              tester,
              harness.dataProvider.addScan(
                Scan(
                  equipmentUuid: 'eq-a',
                  resultStatus: 'closed',
                  comment: 'Офлайн осмотр А',
                  createdAt: DateTime.now().toUtc().toIso8601String(),
                  ownerUuid: 'walker-a',
                  ownerServer: harness.backend.baseUrl,
                ),
              ),
            );
            expect(harness.dataProvider.scanBox.length, 1);

            // 3. Выходим через кнопку «Выйти» в AppBar (возвращаем сеть, чтобы проверить DELETE /logout).
            harness.goOnline();
            await tester.tap(find.text(Strings.logout));
            await harness.waitUntilFound(
              tester,
              find.text(DialogStrings.logoutTitle),
            );
            await tester.tap(
              find.descendant(
                of: find.byType(Dialog),
                matching: find.text(DialogStrings.logout),
              ),
            );
            await harness.waitUntilFound(tester, find.byType(LoginScreen));
            await harness.waitForNetworkIdle(tester);
            expect(
              harness.backend.requestsFor('/v1/auth/logout/', method: 'DELETE'),
              isNotEmpty,
            );

            // 4. Входим под walkerB с другим списком оборудования eq-b.
            harness.backend.equipment = [
              FakeSampoBackend.equipmentJson(
                id: 202,
                uuid: 'eq-b',
                name: 'Компрессор Обходчика Б',
              ),
            ];
            await harness.submitLoginForm(
              tester,
              username: 'walkerB',
              password: 'passB',
            );
            await harness.waitUntilFound(tester, find.byType(QRActions));
            await harness.waitForNetworkIdle(tester);

            // У walkerB свой справочник (только eq-b) и чужой осмотр А не отправляется!
            final bUuids =
                harness.dataProvider.inventoryRecords.map((e) => e.uuid).toList();
            expect(bUuids, equals(['eq-b']));
            await harness.awaitAsync(tester, harness.dataProvider.syncScans());
            expect(
              harness.backend
                  .requestsFor('/v1/company/fault_inspections/', method: 'POST'),
              isEmpty,
              reason: 'Очередь walkerA не должна отправляться под токеном walkerB',
            );
            expect(harness.dataProvider.scanBox.length, 1);

            // 5. Выход из walkerB -> уходим в офлайн -> вход обратно в walkerA без сети.
            await tester.tap(find.text(Strings.logout));
            await harness.waitUntilFound(
              tester,
              find.text(DialogStrings.logoutTitle),
            );
            await tester.tap(
              find.descendant(
                of: find.byType(Dialog),
                matching: find.text(DialogStrings.logout),
              ),
            );
            await harness.waitUntilFound(tester, find.byType(LoginScreen));
            await harness.waitForNetworkIdle(tester);

            harness.goOffline();
            await harness.submitLoginForm(
              tester,
              username: 'walkerA',
              password: 'passA',
            );
            await harness.waitUntilFound(tester, find.byType(QRActions));

            // У walkerA восстановились и его оборудование eq-a, и его осмотр в очереди.
            expect(
              harness.dataProvider.inventoryRecords.map((e) => e.uuid),
              contains('eq-a'),
            );
            expect(
              harness.dataProvider.inventoryRecords.map((e) => e.uuid),
              isNot(contains('eq-b')),
            );
            final ownScans = harness.dataProvider.scanBox.values
                .where(harness.dataProvider.isMine)
                .toList();
            expect(ownScans.length, 1);
            expect(ownScans.first.comment, 'Офлайн осмотр А');
          },
        );
      },
    );

    testWidgets(
      '8b. Смена сервера (API.baseUrl) сбрасывает сессию другого сервера на старте с окном «Сервер изменился»',
      (tester) async {
        await E2EAppHarness.run(tester, (harness) async {
          await harness.signInDirectly(tester);
          await harness.pumpApp(tester);
          await harness.waitUntilFound(tester, find.byType(QRActions));
          await harness.waitForNetworkIdle(tester);

          // Холодный перезапуск с другим адресом сервера.
          await harness.reopenColdStart(
            tester,
            overrideBaseUrl: 'http://127.0.0.1:65432',
          );

          await harness.waitUntilFound(
            tester,
            find.byType(LoginScreen),
            reason: 'При смене сервера сохранённая сессия должна сбрасываться',
          );
          await harness.waitUntilFound(
            tester,
            find.text(SessionStrings.serverChangedTitle),
          );
          expect(GlobalState.isAuthorized, isFalse);

          final loginField = tester.widget<TextFormField>(
            find
                .descendant(
                  of: find.byType(LoginScreen),
                  matching: find.byType(TextFormField),
                )
                .first,
          );
          expect(loginField.controller?.text, 'walker1');
        });
      },
    );
  });
}

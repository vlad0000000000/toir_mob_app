import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/main.dart' as app;
import 'package:qr_scan_industry/settings.dart';
import 'package:qr_scan_industry/src/http/api.dart';
import 'package:qr_scan_industry/src/login/login_screen.dart';
import 'package:qr_scan_industry/src/notifications/announcements_service.dart';
import 'package:qr_scan_industry/src/notifications/notifications_service.dart';
import 'package:qr_scan_industry/src/qr/qa_actions.dart';
import 'package:qr_scan_industry/strings.dart';

import '../test/e2e/support/fake_sampo_backend.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Экран входа показывает отказ 401, позволяет повторить попытку и после успеха открывает главный экран',
    (tester) async {
      final package = await PackageInfo.fromPlatform();
      await dotenv.load();
      expect(package.packageName, 'local.sampo.mobile.integration');
      expect(dotenv.env['API_ENDPOINT'], 'http://127.0.0.1');

      final savedErrorWidgetBuilder = ErrorWidget.builder;
      final savedOnError = FlutterError.onError;
      final savedPlatformOnError = PlatformDispatcher.instance.onError;
      final backend = await FakeSampoBackend.start();
      addTearDown(() async {
        API.simulateOffline = false;
        GlobalState.dataProvider.stopSyncing();
        NotificationsService.instance.onLogout();
        AnnouncementsService.instance.onLogout();
        await backend.close();
      });
      try {
        API.baseUrl = backend.baseUrl;
        API.simulateOffline = false;
        API.retryConnectionNow();

        await app.main();
        await _waitFor(tester, find.byType(LoginScreen));

        // Пропускаем онбординг именно в персональном accountStateBox учётки walker-1
        // и отключаем фоновый push-сервис, чтобы на Android 13+ не вылезал системный
        // диалог POST_NOTIFICATIONS.
        await GlobalState.dataProvider.ensureAccountScope(
          'walker-1',
          username: 'walker1',
        );
        Settings.onboardingCompleted = true;
        await GlobalState.dataProvider.ensureAccountScope(null);
        Settings.pushEnabled = false;

        final screen = find.byType(LoginScreen);
        expect(screen, findsOneWidget);
        final fields = find.descendant(
          of: screen,
          matching: find.byType(TextFormField),
        );
        final submit = find.widgetWithText(ElevatedButton, Strings.login);
        final rejection = find.text(Strings.invalidCredentialsTitle);
        expect(fields, findsNWidgets(2));

        // 1. Неверные учётные данные -> 401 -> диалог отказа.
        await tester.enterText(fields.first, 'walker1');
        await tester.enterText(fields.last, 'wrong-password');
        await tester.ensureVisible(submit);
        await tester.tap(submit);
        await _waitFor(tester, rejection);

        await tester.tap(find.text(DialogStrings.understand));
        await _waitForGone(tester, rejection);
        await _waitForGone(tester, find.byType(Dialog));
        // Во время запроса 401 поле пароля переходило в `enabled: false` и
        // закрывало TextInputConnection, но `binding.focusedEditable` в Flutter
        // кэширует прежний EditableTextState и при повторном `enterText` в то же
        // поле не вызывает `requestKeyboard()`. Сбрасываем кэш фокуса перед вводом.
        FocusManager.instance.primaryFocus?.unfocus();
        tester.binding.focusedEditable = null;
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(rejection, findsNothing);
        expect(screen, findsOneWidget);
        expect(tester.widget<ElevatedButton>(submit).onPressed, isNotNull);

        // 2. Повтор с верным паролем -> успешный вход и переход на QRActions.
        await tester.enterText(fields.last, 'password123');
        await tester.pump(const Duration(milliseconds: 200));
        final passwordEditable = tester.widget<EditableText>(
          find.descendant(
            of: fields.last,
            matching: find.byType(EditableText),
          ),
        );
        expect(passwordEditable.controller.text, 'password123');
        // Закрываем системную клавиатуру Android, чтобы она не перекрывала кнопку входа.
        FocusManager.instance.primaryFocus?.unfocus();
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        await tester.ensureVisible(submit);
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tap(submit);

        // Если для учётки включён онбординг — завершаем его, иначе сразу QRActions.
        await _waitFor(
          tester,
          find.byType(QRActions),
          timeout: const Duration(seconds: 20),
        );
        expect(
          backend.requestsFor('/v1/auth/login', method: 'POST').length,
          greaterThanOrEqualTo(2),
        );
      } finally {
        // `app.main()` вызывает `_installErrorHandlers()`, меняя `ErrorWidget.builder`
        // и обработчики ошибок. Восстанавливаем их внутри тела теста (до
        // `_verifyErrorWidgetBuilderUnset`, который выполняется раньше `addTearDown`).
        ErrorWidget.builder = savedErrorWidgetBuilder;
        FlutterError.onError = savedOnError;
        PlatformDispatcher.instance.onError = savedPlatformOnError;
      }
    },
  );
}

Future<void> _waitFor(
  WidgetTester tester,
  Finder finder, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  final watch = Stopwatch()..start();
  while (finder.evaluate().isEmpty && watch.elapsed < timeout) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(finder, findsAtLeastNWidgets(1));
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _waitForGone(
  WidgetTester tester,
  Finder finder, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  final watch = Stopwatch()..start();
  while (finder.evaluate().isNotEmpty && watch.elapsed < timeout) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(finder, findsNothing);
}

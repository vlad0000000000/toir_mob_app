@Tags(['e2e', 'e2e_auth'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/src/login/login_screen.dart';
import 'package:qr_scan_industry/src/qr/qa_actions.dart';
import 'package:qr_scan_industry/strings.dart';

import 'support/e2e_app_harness.dart';

void main() {
  testWidgets(
    'Дымовой E2E каркаса: редирект гостя -> отказ 401 -> успешный вход -> главная -> холодный перезапуск',
    (tester) async {
      await E2EAppHarness.run(tester, (harness) async {
        await harness.pumpApp(tester);

        // 1. Неавторизованный пользователь попадает на экран входа через реальный GoRouter.
        await harness.waitUntilFound(
          tester,
          find.byType(LoginScreen),
          reason: 'Гость должен быть перенаправлен на LoginScreen',
        );

        final fields = find.descendant(
          of: find.byType(LoginScreen),
          matching: find.byType(TextFormField),
        );
        final submit = find.widgetWithText(ElevatedButton, Strings.login);
        expect(fields, findsNWidgets(2));

        // 2. Неверный пароль -> диалог отказа, refresh не вызывается.
        await tester.enterText(fields.first, 'walker1');
        await tester.enterText(fields.last, 'wrong-password');
        await tester.ensureVisible(submit);
        await tester.tap(submit);

        await harness.waitUntilFound(
          tester,
          find.text(Strings.invalidCredentialsTitle),
          reason: 'После 401 должен показаться диалог неверных учётных данных',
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

        // 3. Повтор с верным паролем -> вход, mainSync и переход на главную (/actions).
        await tester.enterText(fields.last, 'password123');
        await tester.ensureVisible(submit);
        await tester.tap(submit);

        await harness.waitUntilFound(
          tester,
          find.byType(QRActions),
          reason: 'После успешного входа должен открыться главный хаб /actions',
        );
        expect(GlobalState.isAuthorized, isTrue);
        expect(GlobalState.authUser?.username, 'walker1');
        expect(
          harness.backend.requestsFor('/v1/user/me', method: 'GET'),
          isNotEmpty,
        );
        expect(
          harness.backend.requestsFor('/v1/company/equipment/', method: 'GET'),
          isNotEmpty,
        );

        // 4. Холодный перезапуск на том же Hive сохраняет сессию и сразу открывает /actions.
        await harness.reopenColdStart(tester);
        await harness.waitUntilFound(
          tester,
          find.byType(QRActions),
          reason:
              'После холодного старта сохранённая сессия должна вести сразу на /actions',
        );
        expect(GlobalState.authUser?.username, 'walker1');
      });
    },
  );
}

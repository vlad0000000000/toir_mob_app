import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:qr_scan_industry/main.dart' as app;
import 'package:qr_scan_industry/src/http/api.dart';
import 'package:qr_scan_industry/src/login/login_screen.dart';
import 'package:qr_scan_industry/strings.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Экран входа показывает отказ и позволяет повторить попытку', (
    tester,
  ) async {
    final package = await PackageInfo.fromPlatform();
    await dotenv.load();
    expect(package.packageName, 'local.sampo.mobile.integration');
    expect(dotenv.env['API_ENDPOINT'], 'http://127.0.0.1');

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final attempts = <Object?>[];
    server.listen((request) async {
      if (request.method == 'POST' && request.uri.path == '/v1/auth/login') {
        attempts.add(jsonDecode(await utf8.decoder.bind(request).join()));
        request.response.statusCode = HttpStatus.unauthorized;
      } else if (request.uri.path == '/v1/system/ping') {
        request.response.statusCode = HttpStatus.ok;
      } else {
        request.response.statusCode = HttpStatus.notFound;
      }
      await request.response.close();
    });
    API.baseUrl = 'http://127.0.0.1:${server.port}';

    await app.main();
    await tester.pumpAndSettle();

    final screen = find.byType(LoginScreen);
    expect(screen, findsOneWidget);
    final fields = find.descendant(
      of: screen,
      matching: find.byType(TextFormField),
    );
    final submit = find.widgetWithText(ElevatedButton, Strings.login);
    final rejection = find.text(Strings.invalidCredentialsTitle);
    expect(fields, findsNWidgets(2));
    await tester.enterText(fields.first, 'test-walker');
    await tester.enterText(fields.last, 'wrong-password');

    await tester.ensureVisible(submit);
    await tester.tap(submit);
    await _waitFor(tester, rejection);
    expect(attempts, [
      {'username': 'test-walker', 'password': 'wrong-password'},
    ]);

    await tester.tap(find.text(DialogStrings.understand));
    await tester.pumpAndSettle();
    expect(rejection, findsNothing);
    expect(screen, findsOneWidget);
    expect(tester.widget<ElevatedButton>(submit).onPressed, isNotNull);
    await tester.ensureVisible(submit);
    await tester.tap(submit);
    await _waitFor(tester, rejection);
    expect(attempts, [
      {'username': 'test-walker', 'password': 'wrong-password'},
      {'username': 'test-walker', 'password': 'wrong-password'},
    ]);
  });
}

Future<void> _waitFor(WidgetTester tester, Finder finder) async {
  final timeout = Stopwatch()..start();
  while (finder.evaluate().isEmpty && timeout.elapsed.inSeconds < 10) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(finder, findsOneWidget);
  await tester.pumpAndSettle();
}

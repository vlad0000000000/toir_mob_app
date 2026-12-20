import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:qr_scan_industry/main.dart';
import 'package:qr_scan_industry/src/utils/go_router_ext.dart';

void main() {
  testWidgets(
    'AppRenderErrorFallback рендерится без MaterialApp/Theme и реагирует на кнопку «На главную»',
    (tester) async {
      var tapped = 0;
      await tester.pumpWidget(
        AppRenderErrorFallback(onGoHome: () => tapped++),
      );

      expect(find.text('Не удалось отобразить экран'), findsOneWidget);
      expect(find.text('На главную'), findsOneWidget);
      await tester.tap(find.text('На главную'));
      expect(tapped, 1);
    },
  );

  testWidgets(
    'clearStackAndNavigate с state.pageKey чисто закрывает стек вместе с pageless-экраном',
    (tester) async {
      final router = GoRouter(
        initialLocation: '/actions',
        routes: [
          GoRoute(
            path: '/actions',
            pageBuilder: (context, state) => NoTransitionPage<void>(
              key: state.pageKey,
              child: Builder(
                builder: (ctx) => Scaffold(
                  body: ElevatedButton(
                    onPressed: () => GoRouter.of(ctx).push('/queue'),
                    child: const Text('open_queue'),
                  ),
                ),
              ),
            ),
          ),
          GoRoute(
            path: '/queue',
            pageBuilder: (context, state) => NoTransitionPage<void>(
              key: state.pageKey,
              child: Builder(
                builder: (ctx) => Scaffold(
                  body: ElevatedButton(
                    onPressed: () {
                      Navigator.of(ctx).push(
                        PageRouteBuilder<void>(
                          transitionDuration: Duration.zero,
                          reverseTransitionDuration: Duration.zero,
                          pageBuilder: (_, __, ___) => Builder(
                            builder: (c2) => Scaffold(
                              body: ElevatedButton(
                                onPressed: () => GoRouter.of(c2)
                                    .clearStackAndNavigate('/login'),
                                child: const Text('logout'),
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                    child: const Text('open_pageless'),
                  ),
                ),
              ),
            ),
          ),
          GoRoute(
            path: '/login',
            pageBuilder: (context, state) => NoTransitionPage<void>(
              key: state.pageKey,
              child: const Scaffold(body: Center(child: Text('LoginScreen'))),
            ),
          ),
        ],
      );
      addTearDown(router.dispose);

      await tester.pumpWidget(
        MaterialApp.router(
          routeInformationProvider: router.routeInformationProvider,
          routeInformationParser: router.routeInformationParser,
          routerDelegate: router.routerDelegate,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('open_queue'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('open_pageless'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('logout'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('LoginScreen'), findsOneWidget);
      expect(find.text('open_pageless'), findsNothing);
      expect(router.canPop(), isFalse);
    },
  );
}

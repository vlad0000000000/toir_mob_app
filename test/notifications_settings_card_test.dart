import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qr_scan_industry/src/design/app_theme.dart';
import 'package:qr_scan_industry/src/notifications/notifications_settings_screen.dart';

void main() {
  testWidgets(
    'NotificationStatusCard на ширине 360px и шрифте 1.3x размещает кнопку ниже '
    'и оставляет заголовку ту же ширину, что у карточек без кнопки',
    (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var tapped = false;

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(360, 800),
              textScaler: TextScaler.linear(1.3),
            ),
            child: Scaffold(
              body: ListView(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                children: [
                  const NotificationStatusCard(
                    ok: true,
                    title: 'Разрешение на уведомления',
                    subtitle: 'Разрешены',
                  ),
                  NotificationStatusCard(
                    ok: false,
                    warning: true,
                    title: 'Игнорировать оптимизацию батареи',
                    subtitle: 'Система может убивать сервис',
                    action: FilledButton.tonal(
                      onPressed: () => tapped = true,
                      style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(44),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 10,
                        ),
                      ),
                      child: const Text('Разрешить'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      final plainTitleFinder = find.text('Разрешение на уведомления');
      final titleFinder = find.text('Игнорировать оптимизацию батареи');
      final subtitleFinder = find.text('Система может убивать сервис');
      final buttonFinder = find.widgetWithText(FilledButton, 'Разрешить');

      expect(plainTitleFinder, findsOneWidget);
      expect(titleFinder, findsOneWidget);
      expect(subtitleFinder, findsOneWidget);
      expect(buttonFinder, findsOneWidget);

      final plainTitleRect = tester.getRect(plainTitleFinder);
      final titleRect = tester.getRect(titleFinder);
      final subtitleRect = tester.getRect(subtitleFinder);
      final buttonRect = tester.getRect(buttonFinder);

      // Заголовок карточки с кнопкой получает ровно ту же ширину, что и карточка
      // без кнопки (кнопка не сжимает текст по горизонтали).
      expect(titleRect.width, closeTo(plainTitleRect.width, 0.5));
      expect(titleRect.width, greaterThanOrEqualTo(220));
      // Кнопка вынесена отдельной строкой ниже подзаголовка и растянута по ширине карточки.
      expect(buttonRect.top, greaterThanOrEqualTo(subtitleRect.bottom));
      expect(buttonRect.width, greaterThanOrEqualTo(280));

      await tester.tap(buttonFinder);
      await tester.pump();
      expect(tapped, isTrue);
    },
  );
}

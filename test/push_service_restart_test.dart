import 'dart:ui' show AppLifecycleState;

import 'package:flutter_test/flutter_test.dart';
import 'package:qr_scan_industry/src/notifications/push/push_notifications_controller.dart';

/// Фоновый сервис уведомлений, поднятый Android после обновления сборки,
/// держит адрес и токен прошлой: такой нужно перезапустить с текущими
/// (стенд 05.11 — SSE ходил на адрес dev-сервера).
void main() {
  const url = 'http://127.0.0.1:8000';
  const jwt = 'token-a';

  bool needs({String? savedUrl = url, String? savedJwt = jwt}) =>
      pushServiceNeedsRestart(
        savedUrl: savedUrl,
        savedJwt: savedJwt,
        currentUrl: url,
        currentJwt: jwt,
      );

  test('адрес и токен совпадают — не трогаем', () {
    expect(needs(), isFalse);
  });

  test('адрес прошлой сборки — перезапуск', () {
    expect(needs(savedUrl: 'https://toir-api-dev.example.com'), isTrue);
  });

  test('токен прошлой сессии — перезапуск', () {
    expect(needs(savedJwt: 'token-old'), isTrue);
  });

  test('данных нет — перезапуск: сервис их сохранит', () {
    expect(needs(savedUrl: null), isTrue);
    expect(needs(savedJwt: null), isTrue);
  });

  test('пробелы по краям не считаются отличием', () {
    expect(needs(savedUrl: ' $url ', savedJwt: '$jwt\n'), isFalse);
  });

  group('отложенный старт и восстановление после отказа ОС (A8)', () {
    test('старт разрешён только в resumed (или до первого события цикла)', () {
      expect(canStartPushForegroundService(AppLifecycleState.resumed), isTrue);
      expect(canStartPushForegroundService(null), isTrue);
      expect(canStartPushForegroundService(AppLifecycleState.inactive), isFalse);
      expect(canStartPushForegroundService(AppLifecycleState.hidden), isFalse);
      expect(canStartPushForegroundService(AppLifecycleState.paused), isFalse);
      expect(canStartPushForegroundService(AppLifecycleState.detached), isFalse);
    });

    test(
      'в фоновом состоянии старт откладывается без вызова ОС и выполняется '
      'при переходе в resumed',
      () async {
        final coordinator = PushServiceStartCoordinator();
        var nativeCalls = 0;

        coordinator.updateLifecycleState(AppLifecycleState.paused);
        final deferred = await coordinator.runGuardedStart(() async {
          nativeCalls++;
          return true;
        });
        expect(deferred, isFalse);
        expect(nativeCalls, 0);
        expect(coordinator.deferredStartPending, isTrue);

        // Возвращаемся на передний план — повторный старт проходит и снимает флаг.
        coordinator.updateLifecycleState(AppLifecycleState.resumed);
        final resumed = await coordinator.runGuardedStart(() async {
          nativeCalls++;
          return true;
        });
        expect(resumed, isTrue);
        expect(nativeCalls, 1);
        expect(coordinator.deferredStartPending, isFalse);
      },
    );

    test(
      'исключение или отказ ОС при старте не роняют приложение и позволяют '
      'восстановиться следующей попыткой',
      () async {
        final coordinator = PushServiceStartCoordinator()
          ..updateLifecycleState(AppLifecycleState.resumed);

        // 1. ОС бросила ForegroundServiceStartNotAllowedException.
        final thrownOk = await coordinator.runGuardedStart(() async {
          throw Exception('ForegroundServiceStartNotAllowedException');
        });
        expect(thrownOk, isFalse);
        expect(coordinator.deferredStartPending, isTrue);
        expect(coordinator.lastStartError, isNotNull);

        // 2. ОС вернула отказ без исключения (ServiceRequestFailure).
        final refusedOk = await coordinator.runGuardedStart(() async => false);
        expect(refusedOk, isFalse);
        expect(coordinator.deferredStartPending, isTrue);

        // 3. Следующий старт успешен — ошибка и флаг сброшены.
        final recoveredOk = await coordinator.runGuardedStart(() async => true);
        expect(recoveredOk, isTrue);
        expect(coordinator.deferredStartPending, isFalse);
        expect(coordinator.lastStartError, isNull);
      },
    );

    test('clearDeferred (при stop/выходе) отменяет отложенный старт', () async {
      final coordinator = PushServiceStartCoordinator()
        ..updateLifecycleState(AppLifecycleState.paused);
      await coordinator.runGuardedStart(() async => true);
      expect(coordinator.deferredStartPending, isTrue);

      coordinator.clearDeferred();
      expect(coordinator.deferredStartPending, isFalse);
      expect(coordinator.lastStartError, isNull);
    });

    test(
      'waitForResumed дожидается перехода из inactive в resumed после '
      'системного диалога разрешения (A8)',
      () async {
        final coordinator = PushServiceStartCoordinator()
          ..updateLifecycleState(AppLifecycleState.inactive);

        Future<void>.delayed(const Duration(milliseconds: 20), () {
          coordinator.updateLifecycleState(AppLifecycleState.resumed);
        });

        final becameResumed = await coordinator.waitForResumed(
          timeout: const Duration(milliseconds: 300),
        );
        expect(becameResumed, isTrue);

        var started = false;
        final ok = await coordinator.runGuardedStart(() async {
          started = true;
          return true;
        });
        expect(ok, isTrue);
        expect(started, isTrue);
        expect(coordinator.deferredStartPending, isFalse);
      },
    );
  });
}

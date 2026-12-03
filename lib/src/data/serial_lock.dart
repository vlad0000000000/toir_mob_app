import 'dart:async';

/// Асинхронный замок: действия, запущенные через [run], выполняются строго
/// по очереди, даже если внутри у них `await`. Ошибка действия замок не
/// держит — следующее начнётся.
///
/// Не реентерабелен: [run] изнутри другого [run] того же замка повиснет.
class SerialLock {
  Future<void>? _tail;

  Future<T> run<T>(Future<T> Function() action) {
    final previous = _tail;
    final done = Completer<void>();
    _tail = done.future;
    final future = previous == null
        ? Future<T>.sync(action)
        : previous.then((_) => action());
    return future.whenComplete(() {
      if (identical(_tail, done.future)) _tail = null;
      done.complete();
    });
  }
}

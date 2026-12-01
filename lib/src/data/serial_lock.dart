import 'dart:async';

/// Асинхронный замок: действия, запущенные через [run], выполняются строго
/// по очереди, даже если внутри у них `await`. Ошибка действия замок не
/// держит — следующее начнётся.
///
/// Не реентерабелен: [run] изнутри другого [run] того же замка повиснет.
class SerialLock {
  Future<void> _tail = Future<void>.value();

  Future<T> run<T>(Future<T> Function() action) {
    final previous = _tail;
    final done = Completer<void>();
    _tail = done.future;
    return previous.then((_) => action()).whenComplete(done.complete);
  }
}

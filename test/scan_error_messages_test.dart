import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:qr_scan_industry/src/exceptions/app_exceptions.dart';
import 'package:qr_scan_industry/src/model/task.dart';
import 'package:qr_scan_industry/src/qr/scan_error_messages.dart';
import 'package:qr_scan_industry/strings.dart';

/// Классификация отказов очереди осмотров.
///
/// Ошибиться здесь дорого: если временный сбой принять за окончательный
/// отказ, осмотр перестанет отправляться сам и обходчик потеряет данные
/// обхода. Обратная ошибка дешевле, но приводит к бесконечным повторам.
void main() {
  group('isRetryableScanError', () {
    test('обрыв связи — повторяем', () {
      expect(
        isRetryableScanError(const SocketException('no route')),
        isTrue,
      );
      expect(
        isRetryableScanError(Exception('Failed host lookup: api')),
        isTrue,
      );
      expect(isRetryableScanError(Exception('TimeoutException after 15s')),
          isTrue);
    });

    test('нет токена — повторяем, а не помечаем отказом', () {
      // Цикл отправки крутится и после выхода из аккаунта. Если счесть это
      // отказом сервера, осмотр получит пометку и больше не уйдёт сам.
      expect(isRetryableScanError(Exception('Not authenticated')), isTrue);
      expect(isRetryableScanError(AuthExpiredException()), isTrue);
    });

    test('сбой сервера (5xx) и временные 408/429 — повторяем', () {
      expect(
        isRetryableScanError(Exception('Внутренняя ошибка [HTTP 500]')),
        isTrue,
      );
      expect(
        isRetryableScanError(Exception('Request Timeout [HTTP 408]')),
        isTrue,
      );
      expect(
        isRetryableScanError(Exception('Too Many Requests [HTTP 429]')),
        isTrue,
      );
    });

    test('отказ по существу (4xx) — не повторяем', () {
      expect(
        isRetryableScanError(Exception('Задача не найдена [HTTP 404]')),
        isFalse,
      );
    });

    test('нехватка ЗИП — не повторяем: сама не рассосётся', () {
      expect(
        isRetryableScanError(
          InsufficientStockException('Недостаточно ЗИП на складе', const []),
        ),
        isFalse,
      );
    });

    test('ключ события ещё обрабатывается (409) — повторяем', () {
      // Параллельный запрос с тем же ключом не завершился: сервер просит
      // повторить, это не отказ.
      expect(
        isRetryableScanError(
            Exception('Idempotency-Key is being processed; retry the request '
                '[HTTP 409]')),
        isTrue,
      );
    });

    test('ключ с другим запросом (409) — отказ, не повторяем', () {
      expect(
        isRetryableScanError(Exception(
            'Idempotency-Key was already used with a different request '
            '[HTTP 409]')),
        isFalse,
      );
    });
  });

  group('scanErrorMessage', () {
    test('английский текст сервера переводится', () {
      expect(
        scanErrorMessage(Exception('Inspection was not found [HTTP 404]')),
        'Задача не найдена — возможно, её удалили',
      );
    });

    test('русский текст сервера отдаётся как есть, без метки кода', () {
      expect(
        scanErrorMessage(
            Exception('Закрытый осмотр нельзя изменить [HTTP 400]')),
        'Закрытый осмотр нельзя изменить',
      );
    });

    test('непереведённый английский уходит в общий фолбэк', () {
      expect(
        scanErrorMessage(Exception('Something went sideways [HTTP 418]')),
        'Сервер не принял осмотр',
      );
    });

    test('нехватка ЗИП — своя формулировка, а не текст сервера', () {
      // Сервер отдаёт `detail` по-английски и локализацию оставляет клиенту,
      // поэтому текст берётся из строк приложения, а не из исключения.
      expect(
        scanErrorMessage(
          InsufficientStockException(
              'Insufficient spare parts in warehouses', const []),
        ),
        ScanQueueStrings.errorInsufficientStock,
      );
    });

    test('английская причина из старой очереди переводится при показе', () {
      expect(
        scanStoredReason('Insufficient spare parts in warehouses'),
        ScanQueueStrings.errorInsufficientStock,
      );
    });

    test('непереведённое английское в очереди заменяется общей фразой', () {
      expect(scanStoredReason('Something odd'), 'Сервер не принял осмотр');
    });

    test('русская причина из очереди отдаётся как есть', () {
      expect(scanStoredReason('Задача не найдена'), 'Задача не найдена');
    });
  });

  group('isEquipmentNotFoundReason', () {
    test('«оборудование не найдено» — повтор при смене доступа', () {
      // Причина обычно в доступе (чужое подразделение без флага «Осмотр без
      // QR»), а флаг и роль меняют версию доступа.
      expect(isEquipmentNotFoundReason(ScanQueueStrings.errorEquipmentNotFound),
          isTrue);
      // Записи прошлых версий хранят английский текст сервера.
      expect(isEquipmentNotFoundReason('Equipment not found'), isTrue);
    });

    test('прочие причины и пусто — нет', () {
      expect(
          isEquipmentNotFoundReason(ScanQueueStrings.errorNoRights), isFalse);
      expect(isEquipmentNotFoundReason(null), isFalse);
    });
  });

  group('isScanAlreadyDelivered', () {
    test('«осмотр уже закрыт» — это успех, а не отказ', () {
      // Ответ на успешный PATCH мог потеряться: повтор приходит на уже
      // закрытый осмотр. Данные на месте, помечать отказом нельзя.
      expect(
        isScanAlreadyDelivered(
            Exception('Закрытый осмотр нельзя изменить [HTTP 400]')),
        isTrue,
      );
    });

    test('прочие отказы успехом не считаются', () {
      expect(
        isScanAlreadyDelivered(Exception('Задача не найдена [HTTP 404]')),
        isFalse,
      );
    });

    test('410 по ключу события — доставлено: осмотр удалили на сервере', () {
      expect(
        isScanAlreadyDelivered(Exception(
            'The inspection for this Idempotency-Key no longer exists '
            '[HTTP 410]')),
        isTrue,
      );
    });

    test('повтор по ключу не собрал ответ по чужому оборудованию — доставлено',
        () {
      // Осмотр создан, а повтор с тем же ключом грузит его без допуска к
      // оборудованию чужого подразделения — сервер отвечает 400.
      expect(
        isScanAlreadyDelivered(Exception(
            'Inspection 0b6f2c1e-0000-4000-8000-000000000000 is not linked '
            'to any equipment or periodic task. [HTTP 400]')),
        isTrue,
      );
    });
  });

  group('оборудование не найдено', () {
    test('прямой осмотр по невидимому оборудованию — по-русски', () {
      expect(
        scanErrorMessage(Exception('Equipment not found [HTTP 404]')),
        ScanQueueStrings.errorEquipmentNotFound,
      );
      expect(scanStoredReason('Equipment not found'),
          ScanQueueStrings.errorEquipmentNotFound);
    });

    test('такой отказ не повторяется сам', () {
      expect(isRetryableScanError(Exception('Equipment not found [HTTP 404]')),
          isFalse);
    });
  });

  group('отказы по наработке в составе осмотра', () {
    test('уменьшение запрещено — по-русски', () {
      final message = scanErrorMessage(Exception(
          'Cannot decrease current_value when prohibit_decrease is True '
          '[HTTP 400]'));
      expect(message, contains('уменьшать её запрещено'));
    });

    test('чужой параметр — по-русски, без uuid', () {
      final message = scanErrorMessage(Exception(
          'Usage parameter 00000000-0000-0000-0000-000000000001 was not found '
          'for inspection equipment [HTTP 404]'));
      expect(message, contains('Параметр наработки не найден'));
      expect(message, isNot(contains('0000')));
    });

    test('закрытый осмотр не принимает наработку', () {
      final message = scanErrorMessage(Exception(
          'A closed inspection cannot accept new usage_updates [HTTP 409]'));
      expect(message, contains('Задача уже закрыта'));
    });
  });

  group('scanErrorStatusCode', () {
    test('код вынимается из метки', () {
      expect(scanErrorStatusCode(Exception('текст [HTTP 409]')), 409);
    });

    test('до сервера не дошли — кода нет', () {
      expect(scanErrorStatusCode(const SocketException('no route')), isNull);
    });
  });

  group('снятая задача (404 на закрытие, бэкенд 29443f3)', () {
    final notFound = Exception('Осмотр не найден. [HTTP 404]');

    test('404 на закрытие задачи — задачу сняли, отказ окончательный', () {
      expect(isTaskWithdrawnError(notFound, closesTask: true), isTrue);
      expect(isRetryableScanError(notFound), isFalse);
      expect(
        scanRejectionMessage(notFound, closesTask: true),
        ScanQueueStrings.errorTaskWithdrawn,
      );
      expect(
        isTaskWithdrawnReason(scanRejectionMessage(notFound, closesTask: true)),
        isTrue,
      );
    });

    test('404 на прямой осмотр — не снятая задача, а своя причина', () {
      final equipmentGone = Exception('Equipment not found [HTTP 404]');
      expect(isTaskWithdrawnError(equipmentGone, closesTask: false), isFalse);
      expect(
        scanRejectionMessage(equipmentGone, closesTask: false),
        ScanQueueStrings.errorEquipmentNotFound,
      );
    });

    test('временные сбои — не снятая задача, повтор', () {
      final offline = const SocketException('no route');
      final serverDown = Exception('Bad gateway [HTTP 502]');
      expect(isTaskWithdrawnError(offline, closesTask: true), isFalse);
      expect(isTaskWithdrawnError(serverDown, closesTask: true), isFalse);
      expect(isRetryableScanError(offline), isTrue);
      expect(isRetryableScanError(serverDown), isTrue);
    });

    test('другие отказы на закрытие задачи — прежние причины', () {
      final closed = Exception('Закрытый осмотр нельзя изменить [HTTP 400]');
      expect(isTaskWithdrawnError(closed, closesTask: true), isFalse);
      expect(isTaskWithdrawnReason(ScanQueueStrings.errorGeneric), isFalse);
    });
  });

  group('коды отказов осмотра (бэкенд 811c4dc)', () {
    ServerFailureException failure(String code) => ServerFailureException(
          409,
          'Осмотр снят как пропущенный. Сохраните результат и фотографии.',
          errorCode: code,
        );

    test('409 inspection_missed — задача снята, причина без перечитывания', () {
      final missed = failure(inspectionMissedCode);
      expect(isInspectionMissedError(missed), isTrue);
      expect(isTaskWithdrawnError(missed, closesTask: true), isTrue);
      // Окончательно: запись с фото ждёт решения обходчика.
      expect(isRetryableScanError(missed), isFalse);
      expect(isScanAlreadyDelivered(missed), isFalse);
      expect(
        scanRejectionMessage(missed, closesTask: true),
        ScanQueueStrings.errorTaskWithdrawn,
      );
    });

    test('прочие отказы и 404 — не «пропущена»', () {
      expect(isInspectionMissedError(failure('already_taken')), isFalse);
      expect(
        isInspectionMissedError(
            ServerFailureException(404, 'Осмотр не найден.')),
        isFalse,
      );
    });

    test('ключ события ещё выполняется — повтор, ушёл с другим телом — нет',
        () {
      final inProgress = ServerFailureException(
        409,
        'Idempotency-Key is being processed; retry the request',
        errorCode: idempotencyKeyInProgressCode,
      );
      expect(isRetryableScanError(inProgress), isTrue);
      final conflict = ServerFailureException(
        409,
        'Idempotency-Key was already used with a different request',
        errorCode: idempotencyKeyConflictCode,
      );
      expect(isRetryableScanError(conflict), isFalse);
      expect(scanErrorMessage(conflict), ScanQueueStrings.errorKeyConflict);
    });

    test('код наверху и внутри detail разбирается одинаково', () {
      expect(
        serverErrorCode('{"code":"inspection_missed","detail":"x"}'),
        inspectionMissedCode,
      );
      expect(
        serverErrorCode(
            '{"detail":{"code":"idempotency_key_conflict","message":"x"}}'),
        idempotencyKeyConflictCode,
      );
      expect(serverErrorCode('{"detail":"Закрытый осмотр нельзя изменить"}'),
          isNull);
    });
  });

  group('пропущенная задача (бэкенд 5a789dc)', () {
    test('перечитанный экземпляр пропущен — своя причина', () {
      final reason = withdrawnTaskReason('missed');
      expect(reason, ScanQueueStrings.errorTaskMissed);
      expect(isTaskMissedReason(reason), isTrue);
      expect(isTaskWithdrawnReason(reason), isFalse);
    });

    test('не найден, другой статус или перечитать не вышло — «сняли»', () {
      for (final status in [null, 'scheduled', 'open', 'closed']) {
        final reason = withdrawnTaskReason(status);
        expect(reason, ScanQueueStrings.errorTaskWithdrawn, reason: '$status');
        expect(isTaskMissedReason(reason), isFalse);
      }
    });

    test('причина по-русски доходит до экрана как есть', () {
      expect(
        scanStoredReason(ScanQueueStrings.errorTaskMissed),
        ScanQueueStrings.errorTaskMissed,
      );
    });

    test('экземпляр со статусом missed разбирается', () {
      final task = Task.fromJson({
        'uuid': 't-1',
        'result_status': 'missed',
        'target_type': 'periodic',
        'equipment_uuid': 'eq-1',
        'photos': <dynamic>[],
        'cancelled_at': '2026-11-16T09:00:00Z',
        'cancel_reason': 'superseded',
      });
      expect(task.resultStatus, 'missed');
    });
  });
}

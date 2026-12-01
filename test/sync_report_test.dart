import 'package:flutter_test/flutter_test.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/src/data/sync_report.dart';
import 'package:qr_scan_industry/src/notifications/max_future_days.dart';
import 'package:qr_scan_industry/strings.dart';

void main() {
  group('итог ручной синхронизации', () {
    test('всё ушло — бед нет', () {
      expect(const SyncReport(scansWereQueued: true).troubles, isEmpty);
      expect(const SyncReport(scansWereQueued: true).sentNote, isNull);
    });

    group('ограничение работы версии (811c4dc)', () {
      final store = Uri.parse('https://www.rustore.ru/catalog/app/x');

      test('первым пунктом, с кнопкой RuStore, и итог отправки отдельно', () {
        final report = SyncReport(
          scansWereQueued: true,
          workBlocked: true,
          storeUri: store,
        );
        final trouble = report.troubles.single;
        expect(trouble.title, MobileSupportStrings.workBlockedTitle);
        expect(trouble.rejected, isTrue);
        expect(trouble.opensStore, isTrue);
        // Признак, а не текст заголовка.
        expect(trouble.isWorkBlocked, isTrue);
        expect(report.sentNote, DialogStrings.syncScansDone);
      });

      test('без ссылки — без кнопки, очередь пуста — «все данные»', () {
        const report = SyncReport(workBlocked: true);
        expect(report.troubles.single.opensStore, isFalse);
        expect(report.sentNote, DialogStrings.syncAllDone);
      });

      test('не всё ушло — строки «отправлено» нет, беды перечислены', () {
        final report = SyncReport(
          scansWereQueued: true,
          scansLeft: true,
          workBlocked: true,
          storeUri: store,
        );
        expect(
            report.troubles.first.title, MobileSupportStrings.workBlockedTitle);
        expect(report.troubles, hasLength(2));
        expect(report.troubles.last.isWorkBlocked, isFalse);
        expect(report.sentNote, isNull);
      });
    });

    test('несколько бед — перечислены все, отказы сервера первыми', () {
      // Раньше окно называло только первую по порядку «ремонты → осмотры →
      // заявки», и застрявшие заявки при застрявших осмотрах не упоминались.
      const report = SyncReport(
        scansWereQueued: true,
        scansLeft: true,
        repairsLeft: true,
        problemReportsLeft: true,
        problemReportReasons: [
          ProblemReportStrings.rejectedNotFound,
          ProblemReportStrings.rejectedNoRights,
        ],
      );

      final troubles = report.troubles;

      expect(troubles.map((t) => t.title), [
        DialogStrings.syncProblemReportsRejectedTitle,
        DialogStrings.syncProblemReportsRejectedTitle,
        DialogStrings.syncRepairsFailedTitle,
        DialogStrings.syncScansFailedTitle,
        DialogStrings.syncProblemReportsFailedTitle,
      ]);
      expect(troubles.take(2).every((t) => t.rejected), isTrue);
      expect(troubles.skip(2).any((t) => t.rejected), isFalse);
      expect(troubles.first.body, ProblemReportStrings.rejectedNotFound);
    });

    test('временный сбой заявок — не отказ: «уйдут сами»', () {
      final troubles = const SyncReport(problemReportsLeft: true).troubles;

      expect(troubles.single.rejected, isFalse);
      expect(troubles.single.body, DialogStrings.syncProblemReportsFailedBody);
    });

    test('отклонённые осмотры идут отдельной бедой с opensScans и выше временных',
        () {
      const report = SyncReport(
        scansWereQueued: true,
        scansRejected: true,
        scansLeft: true,
        repairsRejected: true,
        repairsLeft: true,
      );

      final troubles = report.troubles;
      expect(troubles.map((t) => t.title), [
        DialogStrings.syncRepairsRejectedTitle,
        DialogStrings.syncScansRejectedTitle,
        DialogStrings.syncRepairsFailedTitle,
        DialogStrings.syncScansFailedTitle,
      ]);
      expect(troubles[1].rejected, isTrue);
      expect(troubles[1].opensScans, isTrue);
      expect(troubles[3].rejected, isFalse);
      expect(troubles[3].opensScans, isFalse);
    });

    test('formatQueueSummary показывает расшифровку только при ненулевых деталях',
        () {
      expect(GlobalState.formatQueueSummary(0), '0');
      expect(GlobalState.formatQueueSummary(2), '2');
      expect(
        GlobalState.formatQueueSummary(1, inFlight: 1),
        '1 (ждут повтора: 1)',
      );
      expect(
        GlobalState.formatQueueSummary(2, rejected: 1),
        '2 (отклонено сервером: 1)',
      );
      expect(
        GlobalState.formatQueueSummary(3, inFlight: 1, rejected: 2),
        '3 (ждут повтора: 1, отклонено сервером: 2)',
      );
    });
  });

  group('горизонт показа задач', () {
    test('пусто — без ограничения', () {
      expect(parseMaxFutureDays('  '), (valid: true, value: null));
    });

    test('целое от 0 до предела — принимается', () {
      expect(parseMaxFutureDays('0'), (valid: true, value: 0));
      expect(parseMaxFutureDays(' 30 '), (valid: true, value: 30));
      expect(parseMaxFutureDays('$maxFutureDaysLimit'),
          (valid: true, value: maxFutureDaysLimit));
    });

    test('мусор, отрицательное, дробное, слишком большое — не сохраняется', () {
      // Раньше такой ввод уходил как null и молча сбрасывал горизонт.
      for (final input in [
        'abc',
        '-5',
        '1.5',
        '${maxFutureDaysLimit + 1}',
      ]) {
        expect(parseMaxFutureDays(input).valid, isFalse, reason: input);
      }
    });
  });
}

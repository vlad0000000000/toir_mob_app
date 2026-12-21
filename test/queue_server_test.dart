import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/src/data/data_provider.dart';
import 'package:qr_scan_industry/src/data/repair_photo_files.dart';
import 'package:qr_scan_industry/src/http/api.dart';
import 'package:qr_scan_industry/src/model/access_profile.dart';
import 'package:qr_scan_industry/src/model/pending_repair.dart';
import 'package:qr_scan_industry/src/model/scan.dart';
import 'package:qr_scan_industry/src/model/task.dart';
import 'package:qr_scan_industry/src/model/task_access.dart';
import 'package:qr_scan_industry/src/model/usage_update.dart';
import 'package:qr_scan_industry/src/model/user.dart';

import 'support/test_data_provider.dart';

/// Очереди привязаны к паре «сервер + пользователь» (ревью P1): если база
/// стенда — копия другой (dev — копия прода), uuid обходчика на обоих
/// совпадает, и без сервера осмотр, сделанный для A, после пересборки
/// приложения под B ушёл бы на B и пропал из очереди, а кэш справочников A
/// остался бы на экране.
void main() {
  const serverA = 'https://a.example';

  /// JWT с субъектом [sub] — подпись не проверяется.
  String jwt(String sub) {
    final payload = base64Url
        .encode(utf8.encode(jsonEncode({'sub': sub})))
        .replaceAll('=', '');
    return 'h.$payload.s';
  }

  Scan scan({
    String? owner = 'user-1',
    String? server,
    String task = 'task-1',
  }) =>
      Scan(
        equipmentUuid: 'eq-1',
        resultStatus: 'closed',
        taskUuid: task,
        comment: 'осмотр',
        ownerUuid: owner,
        ownerServer: server,
      );

  group('isQueueOwner — сервер', () {
    test('запись другого сервера не своя, даже у того же uuid', () {
      expect(
        isQueueOwner('user-1', 'user-1',
            ownerServer: serverA, currentServer: testServer),
        isFalse,
      );
    });

    test('запись другого сервера не своя и без владельца', () {
      expect(
        isQueueOwner(null, 'user-1',
            ownerServer: serverA, currentServer: testServer),
        isFalse,
      );
    });

    test('тот же сервер — решает владелец', () {
      expect(
        isQueueOwner('user-1', 'user-1',
            ownerServer: testServer, currentServer: testServer),
        isTrue,
      );
      expect(
        isQueueOwner('user-2', 'user-1',
            ownerServer: testServer, currentServer: testServer),
        isFalse,
      );
    });

    test('слеш на конце и регистр — тот же сервер', () {
      expect(
        isQueueOwner('user-1', 'user-1',
            ownerServer: 'HTTPS://A.example/', currentServer: serverA),
        isTrue,
      );
    });

    test('сервер у записи не проставлен — по серверу не судим', () {
      expect(
        isQueueOwner('user-1', 'user-1', currentServer: testServer),
        isTrue,
      );
    });
  });

  group('ключи записей', () {
    test('осмотр для другого сервера не ложится на место этого', () {
      expect(
          scan(server: serverA).key(), isNot(scan(server: testServer).key()));
    });

    test('прежний ключ (без владельца) от сервера не зависит', () {
      expect(scan(server: serverA).legacyKey(),
          scan(server: testServer).legacyKey());
    });

    test('наработка: ключ с сервером, прежние — без него', () {
      UsageUpdate usage(String server) => UsageUpdate(
            usageParameterUuid: 'p-1',
            usageParameterValue: 10,
            equipmentUuid: 'eq-1',
            ownerUuid: 'user-1',
            ownerServer: server,
          );
      expect(usage(serverA).key(), isNot(usage(testServer).key()));
      expect(usage(serverA).ownerOnlyKey(), usage(testServer).ownerOnlyKey());
      expect(usage(serverA).legacyKey(), usage(testServer).legacyKey());
    });

    test('правка ремонта: ремонт, владелец и сервер', () {
      expect(pendingRepairUpdateKey('r-1', 'user-1', serverA),
          isNot(pendingRepairUpdateKey('r-1', 'user-1', testServer)));
      expect(pendingRepairUpdateKey('r-1', 'user-1', 'HTTPS://A.example/'),
          pendingRepairUpdateKey('r-1', 'user-1', serverA));
      expect(pendingRepairUpdateKey('r-1', 'user-1'), 'r-1@user-1');
      expect(pendingRepairUpdateKey('r-1', null, serverA), 'r-1');
    });
  });

  group('на устройстве', () {
    late Directory dir;

    setUpAll(() {
      Hive.registerAdapter(ScanAdapter(), override: true);
      Hive.registerAdapter(UsageUpdateAdapter(), override: true);
      Hive.registerAdapter(UserAdapter(), override: true);
      Hive.registerAdapter(TaskAdapter(), override: true);
    });

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('queue_server');
      Hive.init(dir.path);
    });

    tearDown(() async {
      await Hive.close();
      await dir.delete(recursive: true);
    });

    test('осмотр другого сервера не считается и ждёт своего сервера', () async {
      final foreign = scan(server: serverA);
      final own = scan(server: testServer);
      final box = await Hive.openBox<Scan>('scans');
      await box.put(foreign.key(), foreign);
      await box.put(own.key(), own);
      final provider = await testDataProvider();
      // Вошёл владелец записей: у неизвестного (без uuid) своими считаются
      // только записи без владельца (ревью 01.12.2026).
      await provider.userBox.put(
        'auth_user',
        User(username: 'walker1', role: 'walker')..uuid = 'user-1',
      );

      expect(provider.scanBox.length, 2);
      expect(provider.myQueuedScansCount, 1);
      expect(provider.isMine(foreign), isFalse);
      expect(provider.isMine(own), isTrue);
    });

    test('запись прошлой версии получает сервер прошлого входа', () async {
      final old = scan(owner: null);
      final box = await Hive.openBox<Scan>('scans');
      await box.put(old.legacyKey(), old);
      final provider = await testDataProvider();
      await provider.stringBox.put('account_scope', 'user-1');
      await provider.stringBox.put('account_scope_server', serverA);

      await provider.assignQueueOwners();

      final stored = provider.scanBox.values.single;
      expect(stored.ownerUuid, 'user-1');
      expect(stored.ownerServer, serverA);
      // Перенесена под ключ с владельцем и сервером.
      expect(provider.scanBox.keys.single, stored.key());
      expect(provider.myQueuedScansCount, 0);
    });

    test(
      'сервера прошлого входа нет — запись получает текущий, владельца — '
      'сохранённой сессии',
      () async {
        final old = scan(owner: null);
        final box = await Hive.openBox<Scan>('scans');
        await box.put(old.legacyKey(), old);
        await signInBeforeProvider();
        final provider = await testDataProvider();

        await provider.assignQueueOwners();

        final stored = provider.scanBox.values.single;
        expect(stored.ownerServer, testServer);
        expect(stored.ownerUuid, testOwner);
        expect(provider.myQueuedScansCount, 1);
      },
    );

    test(
      'запись без владельца ничья: её не считает, не отправит и не сбросит '
      'вошедший (ревью 01.12.2026)',
      () async {
        // Пустая строка — тоже «нет владельца»: миграция её проставит, а
        // без отметки прошлого входа и сессии запись останется ничьей.
        final legacyEmpty = scan(owner: '');
        final box = await Hive.openBox<Scan>('scans');
        await box.put(legacyEmpty.legacyKey(), legacyEmpty);
        final provider = await testDataProvider();
        await provider.assignQueueOwners();
        await provider.userBox.put(
          'auth_user',
          User(username: 'walker2', role: 'walker')..uuid = 'user-2',
        );

        expect(provider.isMine(provider.scanBox.values.single), isFalse);
        expect(provider.myQueuedScansCount, 0);
        await provider.deleteMyScans();
        expect(provider.scanBox.length, 1);
      },
    );

    test(
      'владельцы проставляются один раз: бесхозная запись не достаётся '
      'вошедшему между запусками (ревью 01.12.2026)',
      () async {
        final old = scan(owner: null);
        final box = await Hive.openBox<Scan>('scans');
        await box.put(old.legacyKey(), old);
        final provider = await testDataProvider();
        // Первый запуск после обновления: ни отметки входа, ни сессии.
        await provider.assignQueueOwners();
        // Между запусками вошёл другой обходчик.
        await provider.stringBox.put('account_scope', 'user-2');
        await provider.stringBox.put('account_scope_server', testServer);

        await provider.assignQueueOwners();

        final stored = provider.scanBox.values.single;
        expect(stored.ownerUuid, isNull);
        expect(stored.ownerServer, testServer);
      },
    );

    test(
      'записи офлайн-входа без uuid переходят на uuid после онлайн-входа '
      'того же логина и того же сервера (ревью 01.12.2026)',
      () async {
        final provider = await testDataProvider();
        final mine =
            scan(owner: 'login:walker1', server: testServer, task: 'task-m');
        final otherServer =
            scan(owner: 'login:walker1', server: serverA, task: 'task-a');
        final otherLogin =
            scan(owner: 'login:walker2', server: testServer, task: 'task-o');
        for (final s in [mine, otherServer, otherLogin]) {
          await provider.scanBox.put(s.key(), s);
        }
        final pending =
            scan(owner: 'login:walker1', server: testServer, task: 'task-p');
        await provider.scanPendingBox.put(pending.key(), pending);
        await provider.stringBox.put('scan_pending_${pending.key()}', '1');
        // Запись в боксе — тот же объект: ключ до переноса запоминаем сейчас.
        final pendingKey = pending.key();
        final eventId = mine.eventId;

        // Локальная запись входа прошлой версии: без uuid, с токеном того же
        // пользователя сервера (`sub`), пароль не важен.
        await provider.userBox.put(
          'walker1',
          User(username: 'walker1', role: 'walker')..JWTToken = jwt('42'),
        );

        // Осмотр «в ожидании повтора» (запрос уже завершён) переносится
        // сразу, без холодного старта.
        await provider.adoptLoginQueueRecords(
          'walker1',
          'user-1',
          accessToken: jwt('42'),
        );

        final byTask = {
          for (final box in [provider.scanBox, provider.scanPendingBox])
            for (final entry in box.toMap().entries)
              entry.value.taskUuid: entry,
        };
        expect(byTask.length, 4);
        for (final task in ['task-m', 'task-p']) {
          final entry = byTask[task]!;
          expect(entry.value.ownerUuid, 'user-1', reason: task);
          // Под ключом нового владельца, ключ идемпотентности тот же.
          expect(entry.key, entry.value.key(), reason: task);
        }
        expect(byTask['task-m']!.value.eventId, eventId);
        // Отметка «в полёте» переехала вместе с записью.
        final moved = byTask['task-p']!.value;
        expect(provider.stringBox.get('scan_pending_${moved.key()}'), '1');
        expect(
          provider.stringBox.containsKey('scan_pending_$pendingKey'),
          isFalse,
        );
        expect(byTask['task-a']!.value.ownerUuid, 'login:walker1');
        expect(byTask['task-o']!.value.ownerUuid, 'login:walker2');
      },
    );

    test(
      'запись в полёте переносится, как только отправка закончилась, — без '
      'холодного старта (ревью 01.12.2026)',
      () async {
        final provider = await testDataProvider();
        final flying =
            scan(owner: 'login:walker1', server: testServer, task: 'task-f');
        final flyingKey = flying.key();
        await provider.scanPendingBox.put(flyingKey, flying);
        await provider.userBox.put(
          'walker1',
          User(username: 'walker1', role: 'walker')..JWTToken = jwt('42'),
        );
        provider.inFlightQueueKeys.add(flyingKey);

        await provider.adoptLoginQueueRecords(
          'walker1',
          'user-1',
          accessToken: jwt('42'),
        );
        // Отправка держит ключ — запись не тронута.
        expect(
            provider.scanPendingBox.get(flyingKey)?.ownerUuid, 'login:walker1');

        // Ответ обработан — следующий проход очереди осмотров доделывает.
        provider.inFlightQueueKeys.remove(flyingKey);
        await provider.resumeQueueAdoptions();

        final moved = provider.scanPendingBox.values.single;
        expect(moved.ownerUuid, 'user-1');
        expect(provider.scanPendingBox.keys.single, moved.key());
        // Перенос завершён и забыт.
        expect(
          provider.stringBox.keys
              .where((key) => '$key'.startsWith('queue_adopt_v2:')),
          isEmpty,
        );
      },
    );
    test(
      'другой пользователь сервера или нет токена — записи логина не '
      'переносятся: логин и пароль могли отдать другому (ревью 01.12.2026)',
      () async {
        final provider = await testDataProvider();
        final old =
            scan(owner: 'login:walker1', server: testServer, task: 'task-m');
        await provider.scanBox.put(old.key(), old);
        await provider.userBox.put(
          'walker1',
          User(username: 'walker1', role: 'walker')
            ..password = 'pw'
            ..JWTToken = jwt('42'),
        );

        // Тот же логин и пароль, но другой пользователь сервера.
        await provider.adoptLoginQueueRecords(
          'walker1',
          'user-2',
          accessToken: jwt('77'),
        );
        await provider.assignQueueOwners();
        expect(provider.scanBox.values.single.ownerUuid, 'login:walker1');

        // Токена в локальной записи нет — связь не установить.
        await provider.userBox.put(
          'walker1',
          User(username: 'walker1', role: 'walker')..password = 'pw',
        );
        await provider.adoptLoginQueueRecords(
          'walker1',
          'user-1',
          accessToken: jwt('42'),
        );
        expect(provider.scanBox.values.single.ownerUuid, 'login:walker1');
      },
    );

    test(
      'сохранение осмотра держит владельца и учётку начала сохранения '
      '(ревью 01.12.2026)',
      () async {
        await signInBeforeProvider();
        final provider = await testDataProvider();
        final task = Task(
          uuid: 'task-s',
          resultStatus: 'open',
          targetType: 'periodic',
          periodicTask: null,
          equipmentUuid: 'eq-1',
          roles: const [],
          comment: null,
        );
        await provider.taskBox.put(task.uuid, task);
        final stamp = provider.queueStamp();
        // Посреди сохранения: принудительный выход и смена учётки.
        await provider.userBox.delete('auth_user');
        final stale = (
          owner: stamp.owner,
          server: stamp.server,
          generation: stamp.generation + 1,
        );

        final saved = scan(owner: null, server: null, task: 'task-s');
        await provider.addScan(saved, stamp: stale);

        expect(saved.ownerUuid, testOwner);
        expect(saved.ownerServer, testServer);
        // Задачи и отметки текущей (чужой) учётки не тронуты.
        expect(provider.taskBox.containsKey('task-s'), isTrue);
        expect(provider.isTaskClosedLocally('task-s'), isFalse);
      },
    );

    test(
      'сброс осмотров и удаление отклонённого снимают отметку «закрыл я» '
      '(ревью 01.12.2026)',
      () async {
        await signInBeforeProvider();
        final provider = await testDataProvider();
        final reset = scan(server: testServer, task: 'task-1');
        await provider.addScan(reset);
        expect(provider.isTaskClosedLocally('task-1'), isTrue);

        await provider.deleteMyScans();
        expect(provider.isTaskClosedLocally('task-1'), isFalse);

        // По задаче остался другой мой осмотр — отметка остаётся.
        final second = Scan(
          equipmentUuid: 'eq-2',
          resultStatus: 'closed',
          taskUuid: 'task-3',
          comment: 'второй осмотр',
          ownerUuid: testOwner,
          ownerServer: testServer,
        );
        await provider.addScan(second);

        final rejected = scan(server: testServer, task: 'task-3')
          ..lastError = 'отказ';
        await provider.addScan(rejected);
        expect(provider.isTaskClosedLocally('task-3'), isTrue);
        await provider.deleteRejectedScan(rejected.key());
        expect(provider.isTaskClosedLocally('task-3'), isTrue);
        await provider.scanBox.delete(second.key());
        final last = scan(server: testServer, task: 'task-4')
          ..lastError = 'отказ';
        await provider.addScan(last);
        await provider.deleteRejectedScan(last.key());
        expect(provider.isTaskClosedLocally('task-4'), isFalse);
      },
    );

    test(
      'сохранённый осмотр прячет задачу, а не удаляет: сброс без связи сразу '
      'возвращает её в список (ревью 01.12.2026)',
      () async {
        await signInBeforeProvider();
        final provider = await testDataProvider();
        final task = Task(
          uuid: 'task-back',
          resultStatus: 'open',
          targetType: 'periodic',
          periodicTask: null,
          equipmentUuid: 'eq-1',
          roles: const [],
          comment: null,
        );
        await provider.taskBox.put(task.uuid, task);

        await provider.addScan(scan(server: testServer, task: 'task-back'));
        expect(provider.taskBox.containsKey('task-back'), isTrue);
        expect(provider.isTaskHiddenByQueuedScan(task), isTrue);
        expect(provider.isTaskClosedLocally('task-back'), isTrue);

        // Задача в кэше — ждать синхронизации не нужно.
        expect(await provider.deleteMyScans(), 0);
        provider.invalidateScanTaskCache();
        expect(provider.isTaskHiddenByQueuedScan(task), isFalse);
        expect(provider.isTaskClosedLocally('task-back'), isFalse);
        expect(provider.taskBox.containsKey('task-back'), isTrue);
      },
    );

    test(
      'признак «ждать наработку» — в записи и переживает перезапуск; общую '
      'отметку прошлой версии сброс одного не снимает у другого '
      '(ревью 01.12.2026)',
      () async {
        await signInBeforeProvider();
        var provider = await testDataProvider();
        // Адаптер ждёт список файлов (у записи из формы он есть всегда).
        final waiting = Scan(
          files: const [],
          equipmentUuid: 'eq-1',
          resultStatus: 'closed',
          taskUuid: 'task-to',
          comment: 'ТО',
          ownerUuid: testOwner,
          ownerServer: testServer,
        )..waitsForUsage = true;
        await provider.scanBox.put(waiting.key(), waiting);
        await Hive.close();
        provider = await testDataProvider();
        expect(provider.scanBox.get(waiting.key())!.waitsForUsage, isTrue);

        // Запись прошлой версии другого обходчика по той же задаче держит
        // общую отметку.
        final colleague =
            scan(owner: 'user-2', server: testServer, task: 'task-to');
        await provider.scanBox.put(colleague.key(), colleague);
        await provider.stringBox.put('maintenance_task_task-to', '1');

        await provider.deleteMyScans();

        expect(provider.scanBox.length, 1);
        expect(provider.stringBox.get('maintenance_task_task-to'), '1');
      },
    );

    test(
      'задачу удаляла прошлая версия — удаление осмотра говорит, что вернёт '
      'её только синхронизация (ревью 01.12.2026)',
      () async {
        await signInBeforeProvider();
        final provider = await testDataProvider();
        // Осмотр и отметка прошлой версии, задачи в кэше уже нет.
        final old = scan(server: testServer, task: 'task-gone')
          ..lastError = 'отказ';
        await provider.scanBox.put(old.key(), old);
        await provider.markTaskClosedLocally('task-gone');

        expect(await provider.deleteRejectedScan(old.key()), isTrue);
        expect(provider.isTaskClosedLocally('task-gone'), isFalse);

        final reset = scan(server: testServer, task: 'task-gone-2');
        await provider.scanBox.put(reset.key(), reset);
        await provider.markTaskClosedLocally('task-gone-2');
        expect(await provider.deleteMyScans(), 1);
      },
    );

    test(
      'перенос промежуточной сборки (по логину и паролю) не доделывается — '
      'записи остаются ничьими (ревью 01.12.2026)',
      () async {
        final provider = await testDataProvider();
        final old =
            scan(owner: 'login:walker1', server: testServer, task: 'task-v1');
        await provider.scanBox.put(old.key(), old);
        await provider.stringBox
            .put('queue_adopt_v1:$testServer|walker1', 'user-1');

        await provider.assignQueueOwners();

        expect(provider.scanBox.values.single.ownerUuid, 'login:walker1');
        expect(
          provider.stringBox.keys
              .where((key) => '$key'.startsWith('queue_adopt_v1:')),
          isEmpty,
        );
      },
    );

    test(
      'готовность задач — только по полному проходу; кэш прошлой версии '
      'считается готовым один раз (ревью 01.12.2026)',
      () async {
        final provider = await testDataProvider();
        final task = Task(
          uuid: 'task-r1',
          resultStatus: 'open',
          targetType: 'periodic',
          periodicTask: null,
          equipmentUuid: 'eq-1',
          roles: const [],
          comment: null,
        );
        await provider.taskBox.put(task.uuid, task);
        // Непустой ящик сам по себе — не готовность: набор мог прийти частично.
        expect(provider.hasTaskData, isFalse);

        // Первый запуск после обновления: кэш прошлой версии — готов.
        await provider.trustLegacyTaskCache();
        expect(provider.hasTaskData, isTrue);

        // Дальше — только полный проход.
        await provider.accountStateBox.delete(DataProvider.tasksSyncedKey);
        await provider.trustLegacyTaskCache();
        expect(provider.hasTaskData, isFalse);
      },
    );

    test(
      'сброс осмотров удаляет записи того, кто нажал, даже если до замка '
      'вошёл другой (ревью 01.12.2026)',
      () async {
        await signInBeforeProvider();
        final provider = await testDataProvider();
        final a = scan(server: testServer, task: 'task-a1');
        final b = scan(owner: 'user-2', server: testServer, task: 'task-b1');
        await provider.scanBox.put(a.key(), a);
        await provider.scanBox.put(b.key(), b);

        // Нажали «Сбросить осмотры» под A; до начала сброса — принудительный
        // выход и вход B.
        final reset = provider.deleteMyScans();
        await provider.userBox.put(
          'auth_user',
          User(username: 'walker2', role: 'walker')..uuid = 'user-2',
        );
        await reset;

        expect(provider.scanBox.keys, [b.key()]);
      },
    );

    test(
      'удалённой прошлой версией задачи нет в кэше — подсказка и без '
      'отметки «закрыл я» (ревью 01.12.2026)',
      () async {
        await signInBeforeProvider();
        final provider = await testDataProvider();
        final old = scan(server: testServer, task: 'task-nomark')
          ..lastError = 'отказ';
        await provider.scanBox.put(old.key(), old);

        expect(await provider.deleteRejectedScan(old.key()), isTrue);
      },
    );

    test(
      'без права ppr.view раздел ППР неприменим: прежний снимок снят, сеть '
      'не нужна (ревью 01.12.2026)',
      () async {
        final provider = await testDataProvider();
        provider.accessProfile.value = AccessProfile(
          permissions: const {'tasks.view', 'tasks.execute'},
          role: const AccessRef(id: 7, uuid: 'role', name: 'Обходчик'),
          roleActive: true,
          companyId: '1',
        );
        await provider.accountStateBox.put(DataProvider.pprCacheKey, '[]');

        expect(await provider.syncPpr(), isTrue);
        expect(provider.activePprs, isEmpty);
        expect(
          provider.accountStateBox.containsKey(DataProvider.pprCacheKey),
          isFalse,
        );
      },
    );

    test(
      'ящик задач восстановлен с потерями — готовность снята и кэш прошлой '
      'версии ей не доверяется (ревью 01.12.2026)',
      () async {
        final provider = await testDataProvider();
        await provider.taskBox.put(
          'task-x',
          Task(
            uuid: 'task-x',
            resultStatus: 'open',
            targetType: 'periodic',
            periodicTask: null,
            equipmentUuid: 'eq-1',
            roles: const [],
            comment: null,
          ),
        );
        await provider.accountStateBox.put(DataProvider.tasksSyncedKey, 'x');

        await provider.resyncRecoveredCacheBoxes(const ['tasks']);
        await provider.trustLegacyTaskCache();

        expect(provider.hasTaskData, isFalse);
      },
    );
    test('вход тем же uuid на другом сервере сбрасывает кэш', () async {
      final provider = await testDataProvider();
      await provider.stringBox.put('account_scope', 'user-1');
      await provider.stringBox.put('account_scope_server', serverA);

      expect(await provider.ensureAccountScope('user-1'), isTrue);
      expect(provider.stringBox.get('account_scope_server'), testServer);
    });

    test('тот же uuid и сервер — кэш остаётся', () async {
      final provider = await testDataProvider();
      await provider.stringBox.put('account_scope', 'user-1');
      await provider.stringBox.put('account_scope_server', testServer);

      expect(await provider.ensureAccountScope('user-1'), isFalse);
    });

    test('кэш прошлой версии без сервера — свой, сервер запоминается',
        () async {
      final provider = await testDataProvider();
      await provider.stringBox.put('account_scope', 'user-1');

      expect(await provider.ensureAccountScope('user-1'), isFalse);
      expect(provider.stringBox.get('account_scope_server'), testServer);
    });

    test(
        'задачу прячут неотправленные осмотры этого сервера — и коллег, '
        'но не другого сервера', () async {
      final box = await Hive.openBox<Scan>('scans');
      final pending = await Hive.openBox<Scan>('pending_scans');
      // Копия базы: та же задача, осмотр сделан для сервера A.
      final foreign = scan(server: serverA, task: 'task-a');
      // Коллега на этом же сервере закрыл задачу без связи.
      final colleague =
          scan(owner: 'user-2', server: testServer, task: 'task-c');
      // Мой осмотр «в полёте».
      final mine = scan(server: testServer, task: 'task-m');
      // Ничья запись и отклонённый осмотр коллеги сами не уйдут — задачу не
      // держат (ревью 01.12.2026).
      final legacy = scan(owner: null, task: 'task-l');
      final rejected = scan(owner: 'user-3', server: testServer, task: 'task-r')
        ..lastError = 'нет прав';
      await box.put(rejected.key(), rejected);
      // Владелец не подтверждён сервером (вход без uuid) — тоже не уйдёт.
      final unconfirmed =
          scan(owner: 'login:walker9', server: testServer, task: 'task-u');
      await box.put(unconfirmed.key(), unconfirmed);
      await box.put(foreign.key(), foreign);
      await box.put(colleague.key(), colleague);
      await pending.put(mine.key(), mine);
      await box.put(legacy.key(), legacy);
      final provider = await testDataProvider();

      expect(provider.scannedTaskUuids, {'task-c', 'task-m'});
    });

    test(
      'задачу, переназначенную на вошедшего, осмотр коллеги не прячет '
      '(ревью 01.12.2026)',
      () async {
        final box = await Hive.openBox<Scan>('scans');
        // А выполнил осмотр без сети, администратор переназначил ещё
        // открытую задачу на вошедшего user-1.
        final colleague =
            scan(owner: 'user-2', server: testServer, task: 'task-r');
        await box.put(colleague.key(), colleague);
        await signInBeforeProvider();
        final provider = await testDataProvider();

        Task task(String uuid, String? inspector) => Task(
              uuid: uuid,
              resultStatus: 'open',
              targetType: 'periodic',
              periodicTask: null,
              equipmentUuid: 'eq-1',
              roles: const [],
              comment: null,
              access: TaskAccess(inspectorUuid: inspector),
            );

        expect(provider.isTaskHiddenByQueuedScan(task('task-r', testOwner)),
            isFalse);
        // Не назначена лично — по-прежнему прячется: её закрыл коллега.
        expect(provider.isTaskHiddenByQueuedScan(task('task-r', null)), isTrue);
        expect(provider.isTaskHiddenByQueuedScan(task('task-r', 'user-3')),
            isTrue);
      },
    );
  });

  group('isQueueRecordForServer', () {
    test('запись другого сервера — нет', () {
      expect(isQueueRecordForServer(serverA, testServer), isFalse);
    });

    test('этого сервера, без сервера или текущий неизвестен — да', () {
      expect(isQueueRecordForServer(testServer, testServer), isTrue);
      expect(isQueueRecordForServer(null, testServer), isTrue);
      expect(isQueueRecordForServer(serverA, null), isTrue);
    });
  });

  group('миграция бесхозной очереди (A4)', () {
    late Directory dir;
    late Directory photosDir;
    late String previousBaseUrl;

    setUpAll(() {
      Hive
        ..registerAdapter(ScanAdapter(), override: true)
        ..registerAdapter(UsageUpdateAdapter(), override: true)
        ..registerAdapter(UserAdapter(), override: true)
        ..registerAdapter(PendingRepairAdapter(), override: true);
    });

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('queue_a4_hive_');
      photosDir = await Directory.systemTemp.createTemp('queue_a4_photos_');
      Hive.init(dir.path);
      RepairPhotoFiles.dirOverrideForTest = photosDir;
      previousBaseUrl = API.baseUrl;
      dotenv.testLoad(fileInput: 'API_ENDPOINT=$testServer');
      API.baseUrl = testServer;
      API.retryConnectionNow();
    });

    tearDown(() async {
      RepairPhotoFiles.dirOverrideForTest = null;
      API.baseUrl = previousBaseUrl;
      API.retryConnectionNow();
      GlobalState.authUser = null;
      await Hive.close();
      if (await dir.exists()) await dir.delete(recursive: true);
      if (await photosDir.exists()) await photosDir.delete(recursive: true);
    });

    test(
      'анонимные записи и их фото переживают закрытие/открытие Hive, повторный '
      'backfill, вход чужого B, сброс чужим, смену сервера и уходят одним '
      'событием после явного подтверждения владельцем A',
      () async {
        final photoBytes = Uint8List.fromList([0xFF, 0xD8, 1, 2, 3, 4, 0xFF, 0xD9]);
        final photoPath = await RepairPhotoFiles.save(photoBytes);

        // Полностью обезличенные записи прошлой версии (без auth_user и account_scope).
        final legacyScan = Scan(
          equipmentUuid: 'eq-1',
          resultStatus: 'closed',
          taskUuid: 'task-legacy-1',
          comment: 'Старый осмотр',
          eventId: 'evt-legacy-1',
          ownerUuid: null,
          ownerServer: null,
        );
        final legacyDraft = PendingRepair(
          localId: 'draft-legacy-1',
          equipmentUuid: 'eq-1',
          equipmentName: 'Насос',
          startedAt: DateTime.utc(2026, 12, 1, 9),
          createdAt: DateTime.utc(2026, 12, 1, 9),
          comment: 'Старый черновик',
          photoPaths: [photoPath],
          ownerUuid: null,
          ownerServer: null,
        );

        var provider = await testDataProvider();
        GlobalState.dataProvider = provider;
        await provider.scanBox.put(legacyScan.legacyKey(), legacyScan);
        await provider.pendingRepairBox.put(legacyDraft.localId, legacyDraft);

        // Первый backfill после обновления.
        await provider.assignQueueOwners();
        expect(provider.unownedLegacyQueueSummary().requiresRecovery, isTrue);
        expect(provider.unownedLegacyQueueSummary().total, 2);
        expect(provider.unownedLegacyQueueCount.value, 2);

        // Уборка фото не удаляет снимок бесхозного черновика.
        expect(
          await RepairPhotoFiles.deleteOrphans(provider.referencedPhotoPaths),
          0,
        );
        expect(await File(photoPath).readAsBytes(), photoBytes);

        // Физическое закрытие и повторное открытие Hive + повторный backfill.
        await Hive.close();
        Hive.init(dir.path);
        provider = await testDataProvider();
        GlobalState.dataProvider = provider;
        await provider.assignQueueOwners();
        expect(provider.scanBox.length, 1);
        expect(provider.pendingRepairBox.length, 1);
        expect(provider.unownedLegacyQueueCount.value, 2);

        // Вход пользователя B сам по себе НЕ присваивает анонимные записи.
        final userB = User(username: 'walkerB', role: 'walker')
          ..uuid = 'user-b'
          ..JWTToken = jwt('user-b');
        GlobalState.authUser = userB;
        await provider.userBox.put('auth_user', userB);
        await provider.adoptLoginQueueRecords(
          'walkerB',
          'user-b',
          accessToken: userB.JWTToken,
        );
        expect(provider.myQueuedScansCount, 0);
        expect(provider.unownedLegacyQueueCount.value, 2);

        // Сброс осмотров чужим пользователем B НЕ удаляет бесхозный осмотр.
        await provider.deleteMyScans();
        expect(provider.scanBox.length, 1);
        expect(provider.unownedLegacyQueueCount.value, 2);

        // Переключение на другой сервер: записи testServer недоступны для захвата.
        API.baseUrl = serverA;
        expect(provider.unownedLegacyQueueSummary().total, 0);
        expect(
          await provider.claimUnownedLegacyQueueRecords(confirmedByUser: true),
          0,
        );
        expect(provider.unownedLegacyQueueSummary(server: testServer).total, 2);

        // Возвращаемся на testServer (с локальным HTTP-сервером для проверки
        // однократной отправки) и входим под A.
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        final sentEventIds = <String>[];
        server.listen((req) async {
          final body = await utf8.decoder.bind(req).join();
          final idemp = req.headers.value('idempotency-key');
          if (idemp != null && idemp.isNotEmpty) {
            sentEventIds.add(idemp);
          } else if (body.contains('evt-legacy-1')) {
            sentEventIds.add('evt-legacy-1');
          }
          final responseUuid = req.method == 'PATCH' &&
                  req.uri.path.contains('/fault_inspections/')
              ? req.uri.pathSegments.last
              : 'srv-1';
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'uuid': responseUuid, 'status': 'closed'}));
          await req.response.close();
        });
        final liveUrl = 'http://127.0.0.1:${server.port}';
        // Приводим сервер записи к liveUrl для реальной отправки.
        final storedScan = provider.scanBox.values.single;
        storedScan.ownerServer = liveUrl;
        await provider.scanBox.put(provider.scanBox.keys.single, storedScan);
        final storedDraft = provider.pendingRepairBox.values.single;
        storedDraft.ownerServer = liveUrl;
        await provider.pendingRepairBox.put(storedDraft.localId, storedDraft);
        API.baseUrl = liveUrl;

        final userA = User(username: 'walkerA', role: 'walker')
          ..uuid = 'user-a'
          ..JWTToken = jwt('user-a');
        GlobalState.authUser = userA;
        await provider.userBox.put('auth_user', userA);
        provider.startAccessSession();

        // Без явного подтверждения восстановление ничего не привязывает.
        expect(
          await provider.claimUnownedLegacyQueueRecords(confirmedByUser: false),
          0,
        );
        expect(provider.unownedLegacyQueueCount.value, 2);

        // После явного подтверждения A записи привязаны идемпотентно.
        final claimed = await provider.claimUnownedLegacyQueueRecords(
          confirmedByUser: true,
        );
        expect(claimed, 2);
        expect(provider.unownedLegacyQueueCount.value, 0);
        expect(provider.myQueuedScansCount, 1);
        expect(
          await provider.claimUnownedLegacyQueueRecords(confirmedByUser: true),
          0,
        );
        // Файл снимка по-прежнему на месте и ссылается из черновика A.
        expect(await File(photoPath).readAsBytes(), photoBytes);
        expect(provider.pendingRepairBox.values.single.ownerUuid, 'user-a');
        expect(provider.pendingRepairBox.values.single.photoPaths, [photoPath]);

        // Отправка уходит ровно одним событием с исходным eventId.
        await provider.syncScansFresh();
        expect(sentEventIds, ['evt-legacy-1']);
        expect(provider.myQueuedScansCount, 0);
      },
    );

    test(
      'достоверная связь по единственному профилю с тем же JWT sub привязывает '
      'идемпотентно, а при двух профилях A/B — оставляет на подтверждение',
      () async {
        // 1. Один профиль на сервере, JWT sub совпадает -> автоматическая привязка.
        final provider1 = await testDataProvider();
        GlobalState.dataProvider = provider1;
        await provider1.userBox.put(
          'walkerA',
          User(username: 'walkerA', role: 'walker')..JWTToken = jwt('user-a'),
        );
        await provider1.scanBox.put(
          'legacy-1',
          scan(owner: null, server: testServer, task: 'task-rel-1'),
        );
        await provider1.assignQueueOwners();
        expect(provider1.unownedLegacyQueueCount.value, 1);

        await provider1.adoptLoginQueueRecords(
          'walkerA',
          'user-a',
          accessToken: jwt('user-a'),
        );
        expect(provider1.unownedLegacyQueueCount.value, 0);
        expect(provider1.scanBox.values.single.ownerUuid, 'user-a');

        // 2. Два профиля на сервере (A и B) -> неоднозначность, вход A НЕ
        //    привязывает анонимную запись без подтверждения.
        await provider1.scanBox.clear();
        await provider1.userBox.put(
          'walkerB',
          User(username: 'walkerB', role: 'walker')..JWTToken = jwt('user-b'),
        );
        await provider1.scanBox.put(
          'legacy-2',
          scan(owner: null, server: testServer, task: 'task-amb-2'),
        );
        provider1.refreshUnownedLegacyQueueCount();
        expect(provider1.unownedLegacyQueueCount.value, 1);

        await provider1.adoptLoginQueueRecords(
          'walkerA',
          'user-a',
          accessToken: jwt('user-a'),
        );
        expect(provider1.unownedLegacyQueueCount.value, 1);
        expect(provider1.scanBox.values.single.ownerUuid, isNull);
      },
    );

    test(
      'повторный вход чужого пользователя B после сохранения его профиля в '
      'userBox НЕ присваивает бесхозные записи без подтверждения',
      () async {
        final provider = await testDataProvider();
        GlobalState.dataProvider = provider;
        await provider.scanBox.put(
          'legacy-anon',
          scan(owner: null, server: testServer, task: 'task-anon-relogin'),
        );
        await provider.assignQueueOwners();
        expect(provider.unownedLegacyQueueCount.value, 1);

        final userB = User(username: 'walkerB', role: 'walker')
          ..uuid = 'user-b'
          ..JWTToken = jwt('user-b');

        // 1-й вход B: userBox пуст -> записи остаются бесхозными, addUser
        // сохраняет профиль B (с непустым uuid) в userBox.
        await provider.adoptLoginQueueRecords(
          userB.username,
          userB.uuid,
          accessToken: userB.JWTToken,
        );
        await provider.addUser(userB);
        GlobalState.authUser = userB;
        expect(provider.unownedLegacyQueueCount.value, 1);
        expect(provider.scanBox.values.single.ownerUuid, isNull);

        // Выход и 2-й вход B: в userBox ровно один профиль B, но с uuid —
        // записи по-прежнему НЕ привязываются автоматически.
        await provider.userBox.delete('auth_user');
        GlobalState.authUser = null;
        await provider.adoptLoginQueueRecords(
          userB.username,
          userB.uuid,
          accessToken: userB.JWTToken,
        );
        expect(provider.unownedLegacyQueueCount.value, 1);
        expect(provider.scanBox.values.single.ownerUuid, isNull);
      },
    );
  });
}

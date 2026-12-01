import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:qr_scan_industry/src/data/data_provider.dart';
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

        await provider.adoptLoginQueueRecords('walker1', 'user-1');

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
      // Запись прошлой версии без сервера — считается своего.
      final legacy = scan(owner: null, task: 'task-l');
      await box.put(foreign.key(), foreign);
      await box.put(colleague.key(), colleague);
      await pending.put(mine.key(), mine);
      await box.put(legacy.key(), legacy);
      final provider = await testDataProvider();

      expect(provider.scannedTaskUuids, {'task-c', 'task-m', 'task-l'});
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
}

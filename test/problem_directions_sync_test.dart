import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:qr_scan_industry/global_state.dart';
import 'package:qr_scan_industry/src/data/data_provider.dart';
import 'package:qr_scan_industry/src/http/api.dart';
import 'package:qr_scan_industry/src/model/access_profile.dart';
import 'package:qr_scan_industry/src/model/problem_direction_option.dart';
import 'package:qr_scan_industry/src/model/user.dart';

import 'support/test_data_provider.dart';

void main() {
  late Directory hiveDir;
  late DataProvider dp;
  late HttpServer server;
  late Future<void> Function(HttpRequest request) handler;

  AccessProfile profileWithInspection({bool allowInspection = true}) =>
      AccessProfile(
        permissions: {
          Perm.equipmentView,
          Perm.tasksView,
          if (allowInspection) Perm.inspectionCreate,
        },
        role: const AccessRef(id: 1, uuid: 'role-1', name: 'Обходчик'),
        roleActive: true,
        companyId: '1',
      );

  setUp(() async {
    hiveDir = await Directory.systemTemp.createTemp('problem_dir_sync_');
    Hive.init(hiveDir.path);
    await signInBeforeProvider();
    dp = await testDataProvider();
    GlobalState.dataProvider = dp;
    final user = User(username: 'walker-1', role: 'walker')
      ..uuid = testOwner
      ..JWTToken = 'test-jwt';
    GlobalState.authUser = user;
    await dp.userBox.put('auth_user', user);
    dp.accessProfile.value = profileWithInspection();

    handler = (req) async {
      req.response.statusCode = 404;
      await req.response.close();
    };
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) => handler(req));
    API.baseUrl = 'http://127.0.0.1:${server.port}';
    API.retryConnectionNow();
  });

  tearDown(() async {
    await server.close(force: true);
    GlobalState.authUser = null;
    await Hive.close();
    if (await hiveDir.exists()) {
      await hiveDir.delete(recursive: true);
    }
  });

  test(
      'до первого ответа сервера статус unknown и problemDirectionsSupported == false',
      () {
    expect(dp.problemDirectionsSupport.value, ProblemDirectionsSupport.unknown);
    expect(dp.problemDirectionsSupported, isFalse);
    expect(dp.problemDirections.value, isEmpty);
  });

  test(
      '200 OK кэширует список и ETag, а 304 Not Modified сохраняет кэш и статус supported',
      () async {
    var calls = 0;
    String? sentIfNoneMatch;
    handler = (request) async {
      expect(request.uri.path, '/v1/custom_role/problem-options');
      calls++;
      sentIfNoneMatch = request.headers.value('if-none-match');
      if (calls == 1) {
        request.response.statusCode = 200;
        request.response.headers
            .set('content-type', 'application/json; charset=utf-8');
        request.response.headers.set('etag', '"v1-dirs"');
        request.response.add(utf8.encode(jsonEncode([
          {
            'id': 10,
            'uuid': 'dir-mech',
            'name': 'Механика',
            'description': 'Узлы и приводы',
          },
          {
            'id': 20,
            'uuid': 'dir-elec',
            'name': 'Электрика',
            'description': null,
          },
        ])));
        await request.response.close();
        return;
      }
      request.response.statusCode = 304;
      request.response.headers.set('etag', '"v1-dirs"');
      await request.response.close();
    };

    await dp.syncProblemDirections();
    expect(
      dp.problemDirectionsSupport.value,
      ProblemDirectionsSupport.supported,
    );
    expect(dp.problemDirectionsSupported, isTrue);
    expect(
      dp.problemDirections.value.map((d) => d.uuid),
      ['dir-mech', 'dir-elec'],
    );
    expect(dp.problemDirectionByUuid('dir-mech')?.description, 'Узлы и приводы');
    expect(sentIfNoneMatch, isNull);

    // Повторный проход шлёт If-None-Match и на 304 сохраняет кэш.
    await dp.syncProblemDirections();
    expect(calls, 2);
    expect(sentIfNoneMatch, '"v1-dirs"');
    expect(dp.problemDirections.value.length, 2);
    expect(dp.problemDirectionsSupported, isTrue);

    // Перезапуск провайдера с тем же accountStateBox восстанавливает кэш офлайн.
    final reopened = await testDataProvider(
      stringBox: dp.stringBox,
      accountStateBox: dp.accountStateBox,
    );
    expect(reopened.problemDirectionsSupported, isTrue);
    expect(
      reopened.problemDirections.value.map((d) => d.name),
      ['Механика', 'Электрика'],
    );
  });

  test(
      '404/405 переводят в unsupported и кэшируются на сессию, а forceProbe возвращает supported после обновления сервера',
      () async {
    var status = 404;
    var calls = 0;
    handler = (request) async {
      calls++;
      if (status == 404 || status == 405) {
        request.response.statusCode = status;
        request.response.write('{"detail":"Not Found"}');
        await request.response.close();
        return;
      }
      request.response.statusCode = 200;
      request.response.headers
          .set('content-type', 'application/json; charset=utf-8');
      request.response.headers.set('etag', '"v2"');
      request.response.add(utf8.encode(jsonEncode([
        {'id': 1, 'uuid': 'dir-1', 'name': 'КИПиА'},
      ])));
      await request.response.close();
    };

    await dp.syncProblemDirections();
    expect(
      dp.problemDirectionsSupport.value,
      ProblemDirectionsSupport.unsupported,
    );
    expect(dp.problemDirectionsSupported, isFalse);
    expect(dp.problemDirections.value, isEmpty);
    expect(calls, 1);

    // Фоновый вызов без forceProbe в той же сессии не спамит 404.
    await dp.syncProblemDirections();
    expect(calls, 1);

    // 405 также трактуется как unsupported.
    status = 405;
    await dp.syncProblemDirections(forceProbe: true);
    expect(calls, 2);
    expect(
      dp.problemDirectionsSupport.value,
      ProblemDirectionsSupport.unsupported,
    );

    // Сервер обновился -> forceProbe возвращает supported.
    status = 200;
    await dp.syncProblemDirections(forceProbe: true);
    expect(calls, 3);
    expect(dp.problemDirectionsSupported, isTrue);
    expect(dp.problemDirections.value.single.name, 'КИПиА');
  });

  test('403 не выставляет unsupported и не ломает статус сервера', () async {
    var forbidden = false;
    handler = (request) async {
      if (forbidden) {
        request.response.statusCode = 403;
        request.response.headers
            .set('content-type', 'application/json; charset=utf-8');
        request.response.add(utf8.encode(jsonEncode({
          'code': 'permission_denied',
          'detail': 'Недостаточно прав',
        })));
        await request.response.close();
        return;
      }
      request.response.statusCode = 200;
      request.response.headers
          .set('content-type', 'application/json; charset=utf-8');
      request.response.add(utf8.encode(jsonEncode([
        {'id': 1, 'uuid': 'dir-1', 'name': 'Механика'},
      ])));
      await request.response.close();
    };

    await dp.syncProblemDirections();
    expect(dp.problemDirectionsSupported, isTrue);

    forbidden = true;
    await dp.syncProblemDirections(forceProbe: true);
    expect(dp.problemDirections.value, isEmpty);
    expect(
      dp.problemDirectionsSupport.value,
      ProblemDirectionsSupport.supported,
    );
  });

  test('сетевая ошибка и 500 сохраняют текущий кэш и статус', () async {
    var fail = false;
    handler = (request) async {
      if (fail) {
        request.response.statusCode = 500;
        request.response.write('{"detail":"Internal Server Error"}');
        await request.response.close();
        return;
      }
      request.response.statusCode = 200;
      request.response.headers
          .set('content-type', 'application/json; charset=utf-8');
      request.response.headers.set('etag', '"v5"');
      request.response.add(utf8.encode(jsonEncode([
        {'id': 5, 'uuid': 'dir-5', 'name': 'Технология'},
      ])));
      await request.response.close();
    };

    await dp.syncProblemDirections();
    expect(dp.problemDirectionsSupported, isTrue);
    expect(dp.problemDirections.value.single.uuid, 'dir-5');

    fail = true;
    await dp.syncProblemDirections();
    expect(dp.problemDirectionsSupported, isTrue);
    expect(dp.problemDirections.value.single.uuid, 'dir-5');
  });

  test('clearCachedData очищает направления и сбрасывает статус в unknown',
      () async {
    handler = (request) async {
      request.response.statusCode = 200;
      request.response.headers
          .set('content-type', 'application/json; charset=utf-8');
      request.response.add(utf8.encode(jsonEncode([
        {'id': 1, 'uuid': 'dir-1', 'name': 'Механика'},
      ])));
      await request.response.close();
    };

    await dp.syncProblemDirections();
    expect(dp.problemDirectionsSupported, isTrue);
    expect(dp.problemDirections.value, isNotEmpty);

    await dp.clearCachedData();
    expect(dp.problemDirectionsSupport.value, ProblemDirectionsSupport.unknown);
    expect(dp.problemDirectionsSupported, isFalse);
    expect(dp.problemDirections.value, isEmpty);
  });

  test('ensureProblemDirectionsLoaded подтягивает направления при unknown',
      () async {
    var calls = 0;
    handler = (request) async {
      calls++;
      request.response.statusCode = 200;
      request.response.headers
          .set('content-type', 'application/json; charset=utf-8');
      request.response.add(utf8.encode(jsonEncode([
        {'id': 7, 'uuid': 'dir-7', 'name': 'Гидравлика'},
      ])));
      await request.response.close();
    };

    await dp.ensureProblemDirectionsLoaded();
    expect(calls, 1);
    expect(dp.problemDirectionsSupported, isTrue);
    expect(dp.problemDirections.value.single.name, 'Гидравлика');

    // Повторный вызов при уже заполненном кэше и supported не делает лишний запрос.
    await dp.ensureProblemDirectionsLoaded();
    expect(calls, 1);
  });

  test(
      '403 и снятие права inspection очищают кэш направлений в accountStateBox (не всплывает после перезапуска)',
      () async {
    var forbidden = false;
    handler = (request) async {
      if (forbidden) {
        request.response.statusCode = 403;
        request.response.headers
            .set('content-type', 'application/json; charset=utf-8');
        request.response.add(utf8.encode(jsonEncode({
          'code': 'permission_denied',
          'detail': 'Недостаточно прав',
        })));
        await request.response.close();
        return;
      }
      request.response.statusCode = 200;
      request.response.headers
          .set('content-type', 'application/json; charset=utf-8');
      request.response.headers.set('etag', '"v-perm"');
      request.response.add(utf8.encode(jsonEncode([
        {'id': 1, 'uuid': 'dir-1', 'name': 'Механика'},
      ])));
      await request.response.close();
    };

    await dp.syncProblemDirections();
    expect(dp.problemDirections.value, hasLength(1));

    // 403 стирает кэш и ETag на диске, а не только в памяти.
    forbidden = true;
    await dp.syncProblemDirections(forceProbe: true);
    expect(dp.problemDirections.value, isEmpty);
    final after403 = await testDataProvider(
      stringBox: dp.stringBox,
      accountStateBox: dp.accountStateBox,
    );
    expect(after403.problemDirections.value, isEmpty);

    // Восстанавливаем кэш и проверяем снятие sectionAccess.inspection.
    forbidden = false;
    await dp.syncProblemDirections(forceProbe: true);
    expect(dp.problemDirections.value, hasLength(1));

    dp.accessProfile.value = profileWithInspection(allowInspection: false);
    await dp.syncProblemDirections();
    expect(dp.problemDirections.value, isEmpty);
    final afterRevoke = await testDataProvider(
      stringBox: dp.stringBox,
      accountStateBox: dp.accountStateBox,
    );
    expect(afterRevoke.problemDirections.value, isEmpty);
  });

  test(
      'capability сервера по API.baseUrl наследуется новым аккаунтом с пустым accountStateBox',
      () async {
    handler = (request) async {
      request.response.statusCode = 200;
      request.response.headers
          .set('content-type', 'application/json; charset=utf-8');
      request.response.add(utf8.encode(jsonEncode([
        {'id': 1, 'uuid': 'dir-1', 'name': 'Механика'},
      ])));
      await request.response.close();
    };

    await dp.syncProblemDirections();
    expect(dp.problemDirectionsSupported, isTrue);

    // Новый аккаунт на том же устройстве: accountStateBox пуст, stringBox общий.
    final freshAccountBox = await Hive.openBox<String>('account_state_user_b');
    final newAccountProvider = await testDataProvider(
      stringBox: dp.stringBox,
      accountStateBox: freshAccountBox,
    );
    expect(
      newAccountProvider.problemDirectionsSupport.value,
      ProblemDirectionsSupport.supported,
    );
    expect(newAccountProvider.problemDirectionsSupported, isTrue);
    expect(newAccountProvider.problemDirections.value, isEmpty);
  });
}

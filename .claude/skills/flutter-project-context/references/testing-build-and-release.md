# Тесты, сборка и релиз

## Версии

| Что | Версия |
|---|---|
| Flutter | **3.29.0** stable |
| Dart | 3.7.0 |
| JDK | **17 — обязательно** (Gradle 8.x поддерживает Java ≤ 20, JDK 21 ломает сборку) |
| AGP / Kotlin | 8.1.1 / 2.1.10 |
| compileSdk / NDK | 35 / 26.3.11579264 |
| Пакет Dart | `qr_scan_industry` |

Версия приложения берётся **из `.env`**, а не из `pubspec.yaml` (там `0.0.1+2`,
и оно ни на что не влияет).

---

## Обязательная подготовка

### 1. `.env` в корне

Без него **не собирается ничего**, включая debug: Gradle читает его на этапе
конфигурации, Dart — на старте приложения.

```
API_ENDPOINT=<url бэкенда, без слеша на конце>
API_USER=<необязательно>
API_PASSWORD=<необязательно>
APP_TITLE=<заголовок>
APP_ID=<applicationId>
APP_VERSION_CODE=<целое>
APP_VERSION_NAME=<x.y.z>
SIGN_STORE_FILE=<имя keystore относительно android/app/>
SIGN_STORE_PASS=  SIGN_KEY_ALIAS=  SIGN_KEY_PASS=
```

`API_USER`/`API_PASSWORD` необязательны: они уходят в Basic Auth только
запасному пингу `/docs` старого сервера (`isAlive()`), и бэкенд их не
проверяет. Основной пинг — `/v1/system/ping`, без авторизации. Раз `.env` едет
в APK, лишнего туда лучше не класть — когда бэкенд с ping будет везде, ключи и
запасной пинг можно убрать.

**Без кавычек вокруг значений** — файл парсится и как `.env`, и как
`java.util.Properties`.

Файл в `.gitignore` и вне индекса git, но объявлен ассетом и **попадает в APK**
— не клади туда лишнего.

Слеш на конце `API_ENDPOINT` больше не фатален (`API.baseUrl` его срезает), но
писать адрес без слеша правильнее.

### 2. Keystore

`signingConfigs.release` создаётся **безусловно** на этапе конфигурации — файл
`android/app/${SIGN_STORE_FILE}` должен существовать даже для debug-сборки. В
git keystore не попадает (`android/.gitignore`: `**/*.keystore`, `**/*.jks`),
каждый разработчик заводит свой:

```bash
keytool -genkeypair -v -keystore android/app/<SIGN_STORE_FILE> \
  -alias <SIGN_KEY_ALIAS> -keyalg RSA -keysize 2048 -validity 10000 \
  -dname "CN=Sampo Smart, O=Sampo, C=RU"
```

Пароли — **из своего `.env`**, иначе Gradle не откроет хранилище. Реальные
значения в документацию не выписывай.

**Свой ключ ≠ релизный.** APK, подписанный другим ключом, не установится поверх
существующего (`INSTALL_FAILED_UPDATE_INCOMPATIBLE`) и не годится для
публикации. Для распространения нужен настоящий keystore.

### 3. `android/local.properties`

Пути к Flutter и Android SDK. Не в git, но обязателен —
`settings.gradle` содержит `assert flutterSdkPath != null`.

---

## Интеграционный тест Android

Из корня проекта, когда эмулятор Android запущен и виден в `adb devices`:

```powershell
# Запустить все integration_test/*_test.dart (с кэшированием stage для ускорения повторных запусков)
.\integration_test\run_android.ps1 -DeviceId emulator-5554 -KeepStage

# Запустить объединённый 5-шаговый smoke-пробег (одна сборка APK)
.\integration_test\run_android.ps1 -DeviceId emulator-5554 -TestFile integration_test/core_smoke_test.dart -KeepStage

# Статическая проверка integration_test/ без эмулятора
.\integration_test\run_android.ps1 -AnalyzeOnly -Offline
```

Скрипт собирает изолированную копию с отдельным Android ID (`local.sampo.mobile.integration`), фиктивным `.env` и временным подключением `integration_test` в `pubspec.yaml` копии (основной `pubspec.yaml` не трогается, чтобы `kxml2` / `androidx.test` не утекали в release APK).

Состав Android smoke-тестов:
- `integration_test/login_test.dart` — проверка `.env`/`PackageInfo`, отказ 401, повторная отправка и успешный вход на `QRActions` через локальный `FakeSampoBackend`.
- `integration_test/core_smoke_test.dart` — 5 ключевых сценариев в одной сборке APK: старт + `HiveStorageLocation` + вход; задачи → карточка осмотра → отправка; сохранение реального файла фото в `repair_photos/` на Android; офлайн-осмотр → Hive outbox → досылка; экран «Ошибки отправки» → `ScanConflictScreen` → `PhotoViewerSheet`.

Параметры: `-TestFile <path>`, `-KeepStage` (переиспользование `$TEMP\sampo-int-stage` и кэша Gradle), `-Offline` (`flutter pub get --offline`), `-AnalyzeOnly`.

---

## Команды

```bash
flutter pub get
flutter run -d <device-id>
flutter build apk --release        # → build/app/outputs/flutter-apk/
docker compose up                  # контейнерная сборка → ./build_output
```

**`.env` читается только при старте** — после правки нужен полный перезапуск,
hot reload не поможет. Это же касается APK: `.env` лежит внутри ассетов, так что
правка конфига требует пересборки.

### Статический анализ

```bash
flutter analyze --no-pub --no-fatal-infos
```

**Эталон — 87 замечаний уровня `info`, ни одного `warning` или `error`.**

До августа 2026 эталоном было «ровно 1 предупреждение» — `include_file_not_found`
на пакет `analysis_defaults`, которого не было в зависимостях. Пока оно висело,
правила линтера не применялись вообще. Теперь подключён `flutter_lints`, и
оставшиеся замечания — это код, написанный до включения правил.

Сверяйся по уровню, а не по числу: **любой `warning` или `error` — регрессия**
(`--no-fatal-infos` завершает команду с кодом `0`, если есть только `info`, и с
кодом `1` при появлении любого `warning`/`error`).

### Форматирование

```bash
dart format lib/src/путь/к/файлу.dart      # только файлы, которые правишь
```

**Не запускай `dart format lib`** — 28 из 147 файлов `lib`+`test` не
отформатированы, массовый прогон утопит содержательный диф в косметике.

### Единый раннер проверок (`scripts/mobile_check.ps1`)

Аналог `scripts/e54.py` на бэкенде для повседневной разработки и предрелизной проверки:

```powershell
# Автовыбор тестов по git diff относительно origin/toir-prod + flutter analyze
.\scripts\mobile_check.ps1 -Area auto

# Быстрый прогон конкретной области при разработке (без анализатора)
.\scripts\mobile_check.ps1 -Area repairs -SkipAnalyze
.\scripts\mobile_check.ps1 -Area offline -SkipAnalyze

# Полный прогон всех E2E-тестов Уровня 2 (~15–20 с)
.\scripts\mobile_check.ps1 -Area e2e

# Полный прогон: flutter analyze + все unit/widget + все E2E
.\scripts\mobile_check.ps1 -Area all

# E2E + Android smoke на эмуляторе
.\scripts\mobile_check.ps1 -Area e2e -WithAndroid -DeviceId emulator-5554
```

Доступные значения `-Area`: `auto`, `auth`, `inspections`, `tasks`, `repairs`,
`spare_parts`, `offline`, `notifications`, `e2e`, `unit`, `all`.

### Тесты

`flutter test --timeout=30s` **зелёный: 1275 тестов в 122 файлах** (1228 unit/widget
в 116 файлах + 47 сквозных E2E-тестов Уровня 2 в 6 файлах `test/e2e/`).

#### Уровень 1 — Unit и widget тесты (`test/*_test.dart`)

Проверяют чистую логику, Hive-адаптеры, классификацию отказов, виджеты и методы
`DataProvider` поверх временного Hive (`test/support/test_data_provider.dart`).
Причина отказа хранится в очереди **текстом** и по нему узнаётся
(`isNoRightsReason`, `isEquipmentNotFoundReason`): меняя формулировку в
`strings.dart`, прежнюю добавляйте в словарь `scan_error_messages.dart`, иначе
записи, сохранённые прошлой версией, перестанут узнаваться
(`_legacyEquipmentNotFound`, тест — `retry_on_access_change_test`). То же у
заявок «Проблема»: `problemReportStoredReason` переводит прежний текст
`_legacyRejectedNotFound` при показе (на повтор текст заявок не влияет).
Покрыто то, где ошибка тихая и дорогая:

- **симметричность Hive-адаптеров** — `repair_adapter_test`,
  `pending_repair_adapter_test`, `scan_adapter_test` (защищает от потери данных
  пользователей; у `Scan` проверено и чтение записи прошлой версии без поздних полей);
- разбор отказов сервера — `scan_error_messages_test`,
  `repair_error_messages_test`, `insufficient_stock_item_test`;
- поведение записей очереди при отказе — `pending_repair_test`,
  `pending_repair_update_test`, `usage_update_rejection_test`;
- расход ЗИП — `spare_part_usage_test`, `consumption_quantity_test`,
  `consumption_write_off_test`, `quantity_input_formatter_test`;
- каталог ЗИП — `spare_part_sort_test`, `spare_part_stock_level_test`;
- уведомления, объявления, синхронизация и M1–M4 контракты.

#### Уровень 2 — Сквозные E2E-тесты приложения (`test/e2e/`)

Поднимают настоящее дерево `MyApp`, `GoRouter`, `DataProvider` поверх временного
Hive и локальный stateful HTTP/SSE-сервер `FakeSampoBackend` (`127.0.0.1:0`) через
`E2EAppHarness` (`test/e2e/support/`) — работают за ~15 секунд без эмулятора:

- `smoke_harness_test.dart` (`e2e`) — дымовая проверка каркаса и холодного старта;
- `auth_and_access_e2e_test.dart` (`e2e_auth`, `e2e_access`) — вход, 401/refresh,
  RBAC/замки, отзыв прав, мультикаунт и смена сервера;
- `inspections_and_tasks_e2e_test.dart` (`e2e_inspections`, `e2e_tasks`) — задачи,
  ППР, осмотр с компонентами/фото/ЗИП/наработкой, смена состояния, удалённое оборудование;
- `repairs_and_spare_parts_e2e_test.dart` (`e2e_repairs`, `e2e_spare_parts`) — ремонты,
  взятие в работу, правка с `If-Match`/412, фото, история, каталог ЗИП с курсором >100;
- `offline_and_conflicts_e2e_test.dart` (`e2e_offline`) — офлайн-обход всех 4 очередей,
  холодный перезапуск, экраны конфликтов (`ScanConflictScreen`, `RepairConflictScreen`,
  `UsageConflictScreen`, `ProblemReportConflictScreen`, `PhotoViewerSheet`) и M2-восстановление;
- `notifications_and_sync_e2e_test.dart` (`e2e_notifications`) — лента уведомлений,
  офлайн `pending_reads`, настройки, SSE M4 (`401` refresh + 5 живых сигналов),
  объявления (`PUT /read`, `DELETE 204`), ручная синхронизация (`409 sync_busy`,
  `resync_required`) и `POST /v1/repairs/reconcile`.

**Правило при разработке новых фич и фиксов:** если меняется пользовательский
сценарий, экран, маршрут или контракт API — добавляй или обновляй E2E-сценарий
в соответствующем файле `test/e2e/` и прогоняй `.\scripts\mobile_check.ps1`.

Названия тестов пишутся **по-русски**.

В `testWidgets` время фейковое: запись в Hive (`box.put`) внутри теста не
завершится, и тест висит до таймаута. Настоящий ввод-вывод — в
`tester.runAsync(...)` (или через `E2EAppHarness.awaitAsync` / `waitForCondition`).
Запускать с `--timeout=30s`, чтобы зависший тест падал, а не держал прогон.

### Кодогенерация

Не нужна и **запрещена**: `build_runner` не подключён, все `TypeAdapter`
рукописные. Запуск перезапишет их и **сломает данные на устройствах**.

---

## Установка на устройство

```bash
adb install -r build/app/outputs/flutter-apk/app-release.apk
adb shell monkey -p <APP_ID> -c android.intent.category.LAUNCHER 1
adb logcat | grep -iE "flutter|Push|NotifTask"
```

`-r` работает, только если установленная сборка подписана **тем же** ключом.
Иначе нужен `adb uninstall <APP_ID>` — а это стирает базу Hive вместе со всем
неотправленным. Перед удалением проверь отладочную полосу и «Сервис →
Информация».

Локальный бэкенд с эмулятора: `http://10.0.2.2:8000` (`10.0.2.2` — алиас
хоста). Учти, что release-сборка блокирует cleartext HTTP: в манифесте нет ни
`usesCleartextTraffic`, ни network-security-config.

---

## Флейворы, CI, релиз

**Флейворов нет**, `--dart-define` не используется. Переключение окружения —
правка `API_ENDPOINT` и перезапуск.

**GitHub Actions CI** — `.github/workflows/mobile-checks.yml` (запуск на
`pull_request`, `push` и `workflow_dispatch` на `ubuntu-latest`, Flutter `3.29.0`,
JDK 17). В раннере создаются синтетический `.env` и временный `keytool` keystore
(без реальных секретов), после чего выполняются:
1. `flutter analyze --no-pub --no-fatal-infos` (0 `warning`/`error`);
2. `flutter test --timeout=30s` (все unit/widget + все E2E Уровня 2);
3. `flutter build apk --debug --no-pub`;
4. `cd android && ./gradlew verifyReleaseRuntimeClasspath`.

**Ветка** — `toir-prod` (она же `origin/HEAD`); работа по фичам ведётся в
`feature/*`.

**Коммиты** — Conventional Commits, префиксы `feat`, `fix`, `refactor`, `ui`,
`design`, `docs`, `chore`. Ранние (`updates`, `clean`, `fixes and other`) —
легаси, не повторять.

**Shorebird (code push)** — `shorebird.yaml`, `auto_update` не отключён, файл в
assets. Вероятно, поэтому самообновление через `UpdateManager` и выключено.
CLI не автоматизирован.

---

## Файлы, которые нельзя править вручную

`GeneratedPluginRegistrant.*`, `ios/Flutter/Generated.*`, `.flutter-plugins*`,
`.dart_tool/`, `build/`, `android/.gradle/`, `.metadata`,
`android/local.properties`, keystore-файлы. `pubspec.lock` — только через
`flutter pub`.

## Править осторожно

| Путь | Риск |
|---|---|
| `.env` | Правка `SIGN_*` ломает сборку; `.env` едет в APK |
| `main.dart` (регистрация адаптеров, открытие боксов) | Пропущенный `registerAdapter` = падение при чтении бокса |
| `model/*.dart` (`read`/`write`) | Несимметричное изменение = потеря данных пользователей |
| `android/app/build.gradle` | Читает `.env` на этапе конфигурации |
| `pubspec.yaml`, секция `assets` | `.env` и `shorebird.yaml` должны там остаться |

---

## Ограничения инструментария

1. **Линтер применяется** (`flutter_lints`), но 87 замечаний `info` — это
   наследство кода, написанного до его включения; ориентир для нового кода —
   форма соседнего плюс отсутствие новых `warning` и `error`.
2. **Форматирование не соблюдено** примерно в пятой части файлов.
3. **Зависимости устарели:** `143 packages have newer versions`, есть
   discontinued-пакет и security advisory. Не обновляй без отдельной задачи:
   `go_router` 8.x удаляет `GoRouter.location`, который используется в
   `app_bar.dart` и `qr_result_screen.dart`.
4. **`mobile_scanner` — beta-версия в проде.**
5. **`flutter_localizations` подключить нельзя** — требует intl 0.19, а
   понижение с 0.20 ломает сборку Flutter. Отсюда самописные листы выбора даты
   и времени.
6. **iOS не проверяется** — нет macOS-окружения, в `ios/` лежат чужие
   Firebase-конфиги.

---

## Поддержание тестового покрытия

При добавлении новых экранов, маршрутов, контрактов API или исправлении регрессий:
1. Пиши/обновляй чистые unit-тесты для парсеров, моделей и адаптеров Hive (`test/*_test.dart`).
2. Добавляй сквозной сценарий в профильный файл `test/e2e/*_test.dart` (и при необходимости новые ручки в `FakeSampoBackend`).
3. Если меняется нативная Android-часть (камера, файловая система, `HiveStorageLocation`, `.env`/Gradle) — дополняй `integration_test/core_smoke_test.dart` и прогоняй на эмуляторе.

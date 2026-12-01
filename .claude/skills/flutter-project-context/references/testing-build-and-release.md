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
.\integration_test\run_android.ps1 -DeviceId emulator-5554
```

Скрипт собирает временную копию с отдельным Android ID и фиктивным `.env`.
Тест запускает приложение, проверяет отказ во входе и повторную отправку
формы через локальный HTTP-сервер внутри эмулятора. Для разрешения Dart-зависимостей из кэша доступен `-Offline`.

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
flutter analyze
```

**Эталон — 94 замечания уровня `info`, ни одного `warning` или `error`.**

До августа 2026 эталоном было «ровно 1 предупреждение» — `include_file_not_found`
на пакет `analysis_defaults`, которого не было в зависимостях. Пока оно висело,
правила линтера не применялись вообще. Теперь подключён `flutter_lints`, и
оставшиеся замечания — это код, написанный до включения правил.

Сверяйся по уровню, а не по числу: **любой `warning` или `error` — регрессия**.
Число `info` будет меняться при каждой правке, и гнаться за ним не нужно.

### Форматирование

```bash
dart format lib/src/путь/к/файлу.dart      # только файлы, которые правишь
```

**Не запускай `dart format lib`** — 28 из 147 файлов `lib`+`test` не
отформатированы, массовый прогон утопит содержательный диф в косметике.

### Тесты

`flutter test` **зелёный, 531 тест в 51 файле** — и должен таким оставаться.
Пустой шаблон `test/widget_test.dart` (закомментированный, без `main()`, из-за
которого падал весь прогон) удалён.

Основа — unit-тесты на чистую логику; моков и integration нет. Есть и
widget-тесты окон и листов на маленьком экране с крупным шрифтом
(`info_dialog_test`, `rework_card_test`, `help_link_test`,
`rejected_problem_reports_test` — лист открывается через настоящий
`showAppModalSheet`). Методы `DataProvider` проверяются на настоящем объекте
поверх Hive во временном каталоге — помощник `test/support/test_data_provider.dart`
(`testDataProvider()`; адаптеры регистрирует сам тест, только для боксов, в
которые пишет): `rejected_problem_reports_test`, `retry_on_access_change_test`.
Причина отказа хранится в очереди **текстом** и по нему узнаётся
(`isNoRightsReason`, `isEquipmentNotFoundReason`): меняя формулировку в
`strings.dart`, прежнюю добавляйте в словарь `scan_error_messages.dart`, иначе
записи, сохранённые прошлой версией, перестанут узнаваться
(`_legacyEquipmentNotFound`, тест — `retry_on_access_change_test`). То же у
заявок «Проблема»: `problemReportStoredReason` переводит прежний текст
`_legacyRejectedNotFound` при показе (на повтор текст заявок не влияет).
Покрыто то, где ошибка тихая и дорогая:

- **симметричность Hive-адаптеров** — `repair_adapter_test`,
  `pending_repair_adapter_test`, `scan_adapter_test` (самое ценное для этого
  проекта: защищает от потери данных пользователей; у `Scan` проверено и
  чтение записи прошлой версии без поздних полей);
- разбор отказов сервера — `scan_error_messages_test`,
  `repair_error_messages_test`, `insufficient_stock_item_test`;
- поведение записей очереди при отказе — `pending_repair_test`,
  `pending_repair_update_test`, `usage_update_rejection_test`;
- расход ЗИП — `spare_part_usage_test`, `consumption_quantity_test`,
  `consumption_write_off_test`, `quantity_input_formatter_test`;
- каталог ЗИП — `spare_part_sort_test`, `spare_part_stock_level_test`;
- прочее — `offline_window_test` (окно недоступности), `feature_flags_test`
  (флаг ППР), `repair_clipboard_test`, `repair_details_merge_test`,
  `account_scope_test`.

Названия тестов пишутся **по-русски**.

В `testWidgets` время фейковое: запись в Hive (`box.put`) внутри теста не
завершится, и тест висит до таймаута. Настоящий ввод-вывод — в
`tester.runAsync(...)` или в `setUp`. Запускать с `--timeout`, чтобы зависший
тест падал, а не держал прогон.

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

**CI нет.** Ни GitHub Actions, ни GitLab CI, ни fastlane. Все проверки локально.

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

1. **Линтер применяется** (`flutter_lints`), но 94 замечания `info` — это
   наследство кода, написанного до его включения; ориентир для нового кода —
   форма соседнего плюс отсутствие новых `warning`.
2. **Форматирование не соблюдено** примерно в пятой части файлов.
4. **CI отсутствует.**
5. **Зависимости устарели:** `143 packages have newer versions`, есть
   discontinued-пакет и security advisory. Не обновляй без отдельной задачи:
   `go_router` 8.x удаляет `GoRouter.location`, который используется в
   `app_bar.dart` и `qr_result_screen.dart`.
6. **`mobile_scanner` — beta-версия в проде.**
7. **`flutter_localizations` подключить нельзя** — требует intl 0.19, а
   понижение с 0.20 ломает сборку Flutter. Отсюда самописные листы выбора даты
   и времени.
8. **iOS не проверяется** — нет macOS-окружения, в `ios/` лежат чужие
   Firebase-конфиги.

---

## Что ещё стоит покрыть

Реалистично покрывается без рефакторинга: `SseLineParser.handleLine`,
`applyEquipmentFilter`, `NotificationFormatters.*`, `*.fromJson` моделей,
`UsageParameter.validate`, симметричность **остальных** Hive-адаптеров (сейчас
покрыты только `Repair` и `PendingRepair`) и разбор ответа ППР
(`Ppr.fromListJson` / `fromJson` — снимок ездит через `stringBox` строкой).

Покрыть **нельзя** без изменения архитектуры всё, что ходит через `API`:
статические поля, точки внедрения клиента нет. Общий `http.Client` в `api.dart`
приватный и создаётся на месте — подменить его в тесте нечем. Widget-тесты
экранов требуют почти полного `main()`.

# CLAUDE.md

Guidance for Claude Code when working in `sampo_smart_mobile` — the Flutter app
(package `qr_scan_industry`) of the Sampo Smart / ТОиР system.

## Flutter project context

For every task involving this application, load and follow the
`flutter-project-context` skill before planning or editing.

Use the skill as the index of project architecture, functionality, code
conventions, and UX/UI patterns. Read only the reference files relevant to the
task, then verify the current implementation in the repository.

When a completed task intentionally changes stable project knowledge, update the
affected skill references (see `references/maintenance-guide.md`).

Skill location: `.claude/skills/flutter-project-context/`

## Non-negotiables

These break user data or the build if ignored. Full detail lives in the skill.

- **`.env` in the project root is mandatory** — read both by Dart
  (`lib/main.dart`) and by Gradle (`android/app/build.gradle`, at configuration
  time). Without it, and without the keystore it references, even a debug build
  fails. Values must not be quoted.
- **Hive adapters are hand-written, no codegen.** `read()` must mirror `write()`
  field-for-field. Add new fields only at the end, guarded by `try/catch` on
  read — **and only to a top-level object**, one stored in a box on its own. A
  nested object (`PeriodicTask` inside `Task`, `RepairPhoto` inside `Repair`)
  shares the parent's byte stream: the extra `read()` never hits end-of-record,
  it swallows the parent's next field, `Hive.openBox` then throws while parsing,
  and the app hangs on the splash screen forever. Never change an existing
  field's type. Never reuse a `typeId`.
- **The Hive storage path no longer depends on the app version** — it is an md5
  of appName|packageName, computed by `HiveStorageLocation.resolve`. Do not put
  the version back into it: that is what used to wipe unsent inspections on
  every release.
- **Do not run `build_runner`** — it would overwrite the hand-written adapters.
- **Do not run `dart format` over the whole project** — 28 of 147 files in
  `lib`+`test` are currently unformatted. Format only the files you touch.
- **No screen-to-screen page transition animations.** All page navigation in the
  mobile app must redraw seamlessly and instantly — never use animated slide or
  fade page transitions (`GoRoute` must return `NoTransitionPage`, imperative
  `Navigator.push` must use `PageRouteBuilder` with `Duration.zero`, and
  `AppTheme` enforces a zero-transition `PageTransitionsTheme`).
- **Every network call goes through the shared `_client` in `api.dart`**, never
  top-level `http.get/post`: outside it there is no 3-second `connectionTimeout`
  and no server-unreachable window (`API.isServerKnownUnreachable`).
  The one exception is the background push isolate
  (`notifications/push/notifications_task_handler.dart`): it runs apart from
  the main isolate, has no `API`, token refresher or `GlobalState`, and talks to
  the server with its own `http` calls (SSE stream, notification list,
  announcements). Every such call there must carry an explicit `.timeout(...)`.

## Commands

```bash
flutter pub get
flutter analyze --no-pub --no-fatal-infos   # baseline: 85 infos, 0 warnings/errors; any warning/error is a regression
flutter test --timeout=30s                  # baseline: green, 1294 tests in 124 files (1241 unit/widget + 53 E2E)
flutter run -d <device>
```

Unified verification runner (Windows PowerShell, mirrors backend `scripts/e54.py`):

```powershell
.\scripts\mobile_check.ps1 -Area auto                              # analyze + tests for files changed vs origin/toir-prod
.\scripts\mobile_check.ps1 -Area e2e                               # analyze + all 53 Level-2 E2E tests (~15–20s)
.\scripts\mobile_check.ps1 -Area all                               # analyze + full 1294-test suite
.\scripts\mobile_check.ps1 -Area e2e -WithAndroid -DeviceId emulator-5554  # + Android emulator smoke
```

Android emulator smoke tests (isolated staging copy so `integration_test` / `kxml2` never leak into `pubspec.yaml` or release APK):

```powershell
.\integration_test\run_android.ps1 -DeviceId emulator-5554 -KeepStage
.\integration_test\run_android.ps1 -DeviceId emulator-5554 -TestFile integration_test/core_smoke_test.dart -KeepStage
.\integration_test\run_android.ps1 -AnalyzeOnly -Offline
```

`flutter test` is green and must stay green — **124 suites** under `test/` (118 unit/widget suites + 6 full-app Level-2 E2E suites under `test/e2e/`):

- **Unit & widget suites (`test/*_test.dart`)**: symmetry of the `Repair`, `PendingRepair`, `Scan`, and other Hive adapters, outbox error classification, spare-part consumption/write-off, insufficient-stock payloads, catalogue sorting/stock levels, PPR rules, notifications/announcements, and responsive modal/dialog widgets.
- **Level-2 full-app E2E suites (`test/e2e/*_test.dart`, tags `e2e`, `e2e_auth`, `e2e_access`, `e2e_inspections`, `e2e_tasks`, `e2e_repairs`, `e2e_spare_parts`, `e2e_offline`, `e2e_notifications`)**: run real `MyApp`, `GoRouter`, `DataProvider` + temp-dir Hive, and stateful `FakeSampoBackend` (`127.0.0.1:0`) via `E2EAppHarness` without needing an Android emulator — covering auth/RBAC/multi-account/blocks, tasks/PPR/inspections/components/usage, repairs/photos/ETag/spare parts, offline outbox queues/cold restart/all send-conflict screens/M2 stock recovery, and notifications/announcements/SSE M4/manual sync/repairs reconcile.
- **Level-3 Android emulator smoke (`integration_test/login_test.dart`, `integration_test/core_smoke_test.dart`)**: runs real Android APK, `.env`, `PackageInfo`, `HiveStorageLocation`, and `repair_photos/` filesystem.
- **GitHub Actions CI (`.github/workflows/mobile-checks.yml`)**: runs `flutter analyze --no-pub --no-fatal-infos`, isolated `integration_test/` analysis, `flutter test --timeout=30s`, `flutter build apk --debug`, and `./gradlew verifyReleaseRuntimeClasspath` on `ubuntu-latest` (Flutter 3.29.0, JDK 17) with synthetic CI `.env` and temporary `keytool` keystore.

**Development rule for new features & bug fixes:**
1. During development, run `.\scripts\mobile_check.ps1 -Area <domain> -SkipAnalyze` (or `-Area auto`) for fast regression checks.
2. When adding a new user flow, route, API contract, or fixing a user-facing bug, add or extend a scenario in the corresponding `test/e2e/*_test.dart` suite (plus focused unit tests for pure logic).
3. Before finishing a feature or preparing a release, run `.\scripts\mobile_check.ps1 -Area all` (and `-WithAndroid` when touching native Android, Hive storage paths, camera/files, or `.env`/Gradle).

The analyzer only started applying rules in August 2026 — the remaining 85 `info` findings pre-date that fix; keep `warning` and `error` at zero.

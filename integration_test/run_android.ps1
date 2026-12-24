param(
    [string] $DeviceId = '',

    # Конкретный файл интеграционного теста (например `integration_test/core_smoke_test.dart`).
    # Если не указан — запускаются все `integration_test/*_test.dart`.
    [string] $TestFile = '',

    # Сохраняет и переиспользует временный каталог stage с кэшем Gradle/Dart
    # (ускоряет повторные прогоны на эмуляторе в 2-3 раза).
    [switch] $KeepStage,

    [switch] $Offline,

    # Только собрать stage, выполнить `flutter pub get` и `flutter analyze integration_test/`
    # без запуска эмулятора и сборки APK.
    [switch] $AnalyzeOnly
)

$ErrorActionPreference = 'Stop'

if (-not $AnalyzeOnly) {
    if (-not $DeviceId) {
        throw 'Укажите -DeviceId emulator-XXXX (или используйте -AnalyzeOnly для статической проверки)'
    }
    if ($DeviceId -notmatch '^emulator-[0-9]+$') {
        throw "Недопустимый DeviceId '$DeviceId': для безопасности допускаются только эмуляторы (emulator-XXXX)"
    }
}

$project = Split-Path -Parent $PSScriptRoot
$temp = [System.IO.Path]::GetFullPath([System.IO.Path]::GetTempPath())

if ($KeepStage) {
    $stage = Join-Path $temp 'sampo-int-stage'
    if (-not (Test-Path -LiteralPath $stage)) {
        New-Item -ItemType Directory -Path $stage | Out-Null
    }
    Write-Host "Кэшируемая изолированная сборка (-KeepStage): $stage"
} else {
    $stage = Join-Path $temp ('sampo-int-{0:N}' -f [guid]::NewGuid())
    New-Item -ItemType Directory -Path $stage | Out-Null
    Write-Host "Изолированная сборка: $stage"
}

function Sync-StageFolder {
    param([string] $RelativePath)
    $src = Join-Path $project $RelativePath
    $dst = Join-Path $stage $RelativePath
    $mode = if ($KeepStage) { '/MIR' } else { '/E' }
    robocopy $src $dst $mode /R:1 /W:1 /NJH /NJS /NDL /NFL /NP /XJ | Out-Host
    if ($LASTEXITCODE -ge 8) { throw "Не удалось скопировать $RelativePath" }
}

function Resolve-TestFiles {
    if ($TestFile) {
        $normalized = $TestFile.Replace('\', '/')
        if (-not $normalized.StartsWith('integration_test/')) {
            $normalized = "integration_test/$normalized"
        }
        $fullPath = Join-Path $project $normalized
        if (-not (Test-Path -LiteralPath $fullPath)) {
            throw "Файл интеграционного теста не найден: $normalized"
        }
        return @($normalized)
    }
    $files = Get-ChildItem -LiteralPath (Join-Path $project 'integration_test') -Filter '*_test.dart' |
        Sort-Object Name |
        ForEach-Object { "integration_test/$($_.Name)" }
    if (-not $files -or $files.Count -eq 0) {
        throw 'В каталоге integration_test/ не найдено файлов *_test.dart'
    }
    return @($files)
}

$testTargets = Resolve-TestFiles
$passed = $false
Push-Location $stage
try {
    foreach ($folder in 'lib', 'assets', 'android/gradle', 'android/app/src', 'integration_test') {
        Sync-StageFolder -RelativePath $folder
    }
    # Копируем FakeSampoBackend без E2EAppHarness (чтобы не тянуть зависимости unit-тестов).
    $fakeSupportDir = Join-Path $stage 'test/e2e/support'
    if (-not (Test-Path -LiteralPath $fakeSupportDir)) {
        New-Item -ItemType Directory -Path $fakeSupportDir -Force | Out-Null
    }
    Copy-Item -LiteralPath (Join-Path $project 'test/e2e/support/fake_sampo_backend.dart') `
        -Destination (Join-Path $fakeSupportDir 'fake_sampo_backend.dart') -Force

    foreach ($file in 'pubspec.yaml', 'pubspec.lock', 'analysis_options.yaml',
        'android/build.gradle', 'android/settings.gradle', 'android/gradle.properties',
        'android/app/build.gradle') {
        $dstFile = Join-Path $stage $file
        $dstParent = Split-Path -Parent $dstFile
        if (-not (Test-Path -LiteralPath $dstParent)) {
            New-Item -ItemType Directory -Path $dstParent -Force | Out-Null
        }
        Copy-Item -LiteralPath (Join-Path $project $file) -Destination $dstFile -Force
    }
    # gradlew / gradlew.bat перечислены в android/.gitignore: на свежем клоне их нет,
    # и `flutter build apk` внутри stage создаст их сам.
    foreach ($wrapper in 'android/gradlew', 'android/gradlew.bat') {
        $srcWrapper = Join-Path $project $wrapper
        if (Test-Path -LiteralPath $srcWrapper) {
            Copy-Item -LiteralPath $srcWrapper -Destination (Join-Path $stage $wrapper) -Force
        }
    }

    # Подключаем integration_test только в изолированной тестовой сборке:
    # в основном pubspec.yaml его нет, чтобы плагин и kxml2 не попадали в release APK.
    $pubspecPath = Join-Path $stage 'pubspec.yaml'
    $pubspecText = Get-Content -LiteralPath $pubspecPath -Raw -Encoding UTF8
    if ($pubspecText -notmatch '(?m)^\s*integration_test\s*:') {
        $pubspecText = [regex]::Replace(
            $pubspecText,
            '(?m)^(dev_dependencies:\s*\r?\n)',
            "`$1  integration_test:`n    sdk: flutter`n",
            1
        )
        [System.IO.File]::WriteAllText($pubspecPath, $pubspecText, (New-Object System.Text.UTF8Encoding($false)))
    }

    # Фиксируем динамические версии (1.2+, 3.2+) из Flutter-плагина integration_test
    # только в копии android/build.gradle внутри stage: иначе Gradle на каждой сборке
    # запрашивает maven-metadata.xml с dl.google.com и падает при недоступности сети
    # даже когда артефакты уже есть в локальном кэше.
    $stageBuildGradle = Join-Path $stage 'android/build.gradle'
    $gradlePinBlock = @'

// Added by integration_test/run_android.ps1 (stage only): avoid dynamic '+' metadata lookups.
allprojects {
    configurations.configureEach {
        resolutionStrategy.eachDependency { details ->
            if (details.requested.group == 'androidx.test' &&
                (details.requested.name == 'runner' || details.requested.name == 'rules') &&
                details.requested.version == '1.2+') {
                details.useVersion('1.2.0')
            }
            if (details.requested.group == 'androidx.test.espresso' &&
                details.requested.name == 'espresso-core' &&
                details.requested.version == '3.2+') {
                details.useVersion('3.2.0')
            }
        }
    }
}
'@
    Add-Content -LiteralPath $stageBuildGradle -Value $gradlePinBlock -Encoding ascii

    # При -AnalyzeOnly убираем исключение integration_test/** из stage analysis_options.yaml,
    # чтобы анализатор проверил все файлы в integration_test/.
    if ($AnalyzeOnly) {
        $analysisPath = Join-Path $stage 'analysis_options.yaml'
        $analysisText = Get-Content -LiteralPath $analysisPath -Raw -Encoding UTF8
        $analysisText = [regex]::Replace($analysisText, '(?m)^\s*-\s*integration_test/\*\*\s*\r?\n?', '')
        [System.IO.File]::WriteAllText($analysisPath, $analysisText, (New-Object System.Text.UTF8Encoding($false)))
    }

    @'
API_ENDPOINT=http://127.0.0.1
APP_TITLE=Sampo integration test
APP_ID=local.sampo.mobile.integration
APP_VERSION_CODE=1
APP_VERSION_NAME=1.0.0
SIGN_STORE_FILE=integration-unused.jks
SIGN_STORE_PASS=unused
SIGN_KEY_ALIAS=unused
SIGN_KEY_PASS=unused
'@ | Set-Content -LiteralPath '.env' -Encoding ascii

    if ($Offline) { flutter pub get --offline } else { flutter pub get }
    if ($LASTEXITCODE -ne 0) { throw 'Не удалось разрешить зависимости Flutter' }

    if ($AnalyzeOnly) {
        Write-Host 'Статический анализ integration_test/...'
        flutter analyze --no-pub --no-fatal-infos integration_test/
        if ($LASTEXITCODE -ne 0) { throw 'Статический анализ integration_test/ выявил ошибки или предупреждения' }
        $passed = $true
        return
    }

    $abi = adb -s $DeviceId shell getprop ro.product.cpu.abi
    if ($LASTEXITCODE -ne 0) { throw "Не удалось подключиться к $DeviceId" }
    $platform = switch ($abi.Trim()) {
        'x86_64' { 'android-x64' }
        'arm64-v8a' { 'android-arm64' }
        default { throw "Неподдерживаемая архитектура эмулятора: $abi" }
    }

    function Clear-IntegrationAppData {
        # В Windows PowerShell 5.1 перенаправление `2>$null` при $ErrorActionPreference='Stop'
        # роняет скрипт на любой записи в stderr (например, если пакет ещё не установлен).
        $prevEap = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try {
            $installed = @(& adb -s $DeviceId shell pm list packages local.sampo.mobile.integration 2>&1 | ForEach-Object { $_.ToString() })
            if ($LASTEXITCODE -eq 0 -and ($installed -join "`n") -match 'package:local\.sampo\.mobile\.integration') {
                & adb -s $DeviceId shell pm clear local.sampo.mobile.integration 2>&1 | Out-Null
            }
        } finally {
            $ErrorActionPreference = $prevEap
        }
    }

    $bootstrapApk = Join-Path $stage 'build/app/outputs/flutter-apk/app-debug.apk'
    Write-Host "Запуск Android интеграционных тестов ($($testTargets.Count) шт.): $($testTargets -join ', ')"
    foreach ($test in $testTargets) {
        Write-Host "`n=== Android integration test: $test ==="
        # Очищаем Hive/SharedPreferences пакета перед каждым тестом, чтобы предыдущий
        # тест (например, core_smoke_test) не оставил авторизованную сессию следующему.
        Clear-IntegrationAppData
        # Из готового APK Flutter читает фактический APP_ID (из .env) для запуска и удаления.
        # Если APK уже собран в -KeepStage или на предыдущем тесте, повторно собирать его
        # перед `flutter test` не нужно (`flutter test` всё равно пересоберёт target).
        if (-not (Test-Path -LiteralPath $bootstrapApk)) {
            flutter build apk --debug --no-pub --target $test --target-platform $platform
            if ($LASTEXITCODE -ne 0) { throw "Не удалось собрать тестовый APK для $test" }
        }
        flutter test $test -d $DeviceId --no-pub
        if ($LASTEXITCODE -ne 0) { throw "Интеграционный тест Android завершился с ошибкой: $test" }
    }
    $passed = $true
}
finally {
    Pop-Location
    if ($passed -and -not $KeepStage) {
        $resolvedStage = (Resolve-Path -LiteralPath $stage).Path
        $tempPrefix = $temp.TrimEnd([IO.Path]::DirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
        if ($resolvedStage.StartsWith($tempPrefix, [StringComparison]::OrdinalIgnoreCase) -and
            (Split-Path -Leaf $resolvedStage) -match '^sampo-int-[0-9a-f]{32}$') {
            # У Android-плагинов (flutter_inappwebview_android) пути в build/
            # превышают 260 символов, поэтому Remove-Item на Windows PS 5.1
            # падает без префикса \\?\. Оборачиваем в Continue, чтобы stderr от rmdir
            # при кратковременной блокировке файла не кидал NativeCommandError.
            $prevCleanupEap = $ErrorActionPreference
            $ErrorActionPreference = 'Continue'
            try {
                cmd /c "rmdir /s /q `"\\?\$resolvedStage`"" 2>&1 | Out-Null
            } finally {
                $ErrorActionPreference = $prevCleanupEap
            }
            if (Test-Path -LiteralPath $resolvedStage) {
                Remove-Item -LiteralPath $resolvedStage -Recurse -Force -ErrorAction Continue
            }
        }
    }
}

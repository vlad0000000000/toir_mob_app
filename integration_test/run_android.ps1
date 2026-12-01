param(
    [Parameter(Mandatory)]
    [ValidatePattern('^emulator-[0-9]+$')]
    [string] $DeviceId,

    [switch] $Offline
)

$ErrorActionPreference = 'Stop'
$project = Split-Path -Parent $PSScriptRoot
$temp = [System.IO.Path]::GetFullPath([System.IO.Path]::GetTempPath())
$stage = Join-Path $temp ('sampo-int-{0:N}' -f [guid]::NewGuid())
New-Item -ItemType Directory -Path $stage | Out-Null
Write-Host "Изолированная сборка: $stage"

$passed = $false
Push-Location $stage
try {
    foreach ($folder in 'lib', 'assets', 'android/gradle', 'android/app/src', 'integration_test') {
        robocopy (Join-Path $project $folder) (Join-Path $stage $folder) /E /R:1 /W:1 /NJH /NJS /NDL /NFL /NP /XJ | Out-Host
        if ($LASTEXITCODE -ge 8) { throw "Не удалось скопировать $folder" }
    }
    foreach ($file in 'pubspec.yaml', 'pubspec.lock', 'android/build.gradle',
        'android/settings.gradle', 'android/gradle.properties', 'android/gradlew',
        'android/gradlew.bat', 'android/app/build.gradle') {
        Copy-Item -LiteralPath (Join-Path $project $file) -Destination (Join-Path $stage $file)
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
    'app_id: integration-test-only' | Set-Content -LiteralPath 'shorebird.yaml' -Encoding ascii

    if ($Offline) { flutter pub get --offline } else { flutter pub get }
    if ($LASTEXITCODE -ne 0) { throw 'Не удалось разрешить зависимости Flutter' }
    $abi = adb -s $DeviceId shell getprop ro.product.cpu.abi
    if ($LASTEXITCODE -ne 0) { throw "Не удалось подключиться к $DeviceId" }
    $platform = switch ($abi.Trim()) {
        'x86_64' { 'android-x64' }
        'arm64-v8a' { 'android-arm64' }
        default { throw "Неподдерживаемая архитектура эмулятора: $abi" }
    }

    $test = 'integration_test/login_test.dart'
    # Из готового APK Flutter читает фактический ID для запуска и удаления.
    flutter build apk --debug --no-pub --target $test --target-platform $platform
    if ($LASTEXITCODE -ne 0) { throw 'Не удалось собрать тестовый APK' }
    flutter test $test -d $DeviceId --no-pub
    if ($LASTEXITCODE -ne 0) { throw 'Интеграционный тест Android завершился с ошибкой' }
    $passed = $true
}
finally {
    Pop-Location
    if ($passed) {
        $resolvedStage = (Resolve-Path -LiteralPath $stage).Path
        $tempPrefix = $temp.TrimEnd([IO.Path]::DirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
        if ($resolvedStage.StartsWith($tempPrefix, [StringComparison]::OrdinalIgnoreCase) -and
            (Split-Path -Leaf $resolvedStage) -match '^sampo-int-[0-9a-f]{32}$') {
            Remove-Item -LiteralPath $resolvedStage -Recurse -Force -ErrorAction Continue
        }
    }
}

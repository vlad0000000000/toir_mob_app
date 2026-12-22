param(
    [ValidateSet(
        'auto',
        'auth',
        'inspections',
        'tasks',
        'repairs',
        'spare_parts',
        'offline',
        'notifications',
        'e2e',
        'unit',
        'all'
    )]
    [string] $Area = 'auto',

    # Базовая git-ссылка для -Area auto (по умолчанию origin/toir-prod).
    [string] $Base = 'origin/toir-prod',

    # Дополнительно прогнать Android smoke-тест на запущенном эмуляторе.
    [switch] $WithAndroid,

    # Идентификатор Android-эмулятора (обязателен при -WithAndroid).
    [string] $DeviceId = '',

    # Файл Android integration_test при -WithAndroid (по умолчанию объединённый core_smoke_test.dart).
    [string] $AndroidTestFile = 'integration_test/core_smoke_test.dart',

    # Пропустить flutter analyze (для быстрых итераций во время отладки).
    [switch] $SkipAnalyze,

    # Базовый таймаут одного теста в flutter test (секунды).
    # Примечание: в dart_test.yaml для тега `e2e` задано `timeout: 2x`,
    # поэтому при значении 30s E2E-тесты фактически получают 60s.
    [int] $TimeoutSeconds = 30
)

$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
$totalWatch = [System.Diagnostics.Stopwatch]::StartNew()

if ($WithAndroid -and -not $DeviceId) {
    throw 'При использовании -WithAndroid необходимо указать -DeviceId emulator-XXXX'
}

function Invoke-NativeCapture {
    param(
        [string] $Command,
        [string[]] $Arguments
    )
    # В Windows PowerShell 5.1 перенаправление `2>&1` при $ErrorActionPreference='Stop'
    # превращает любую запись в stderr (например «87 issues found.» от flutter analyze)
    # в terminating NativeCommandError даже при exit code 0.
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $lines = @(& $Command @Arguments 2>&1 | ForEach-Object { $_.ToString() })
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $prevEap
    }
    return @{
        Lines    = $lines
        ExitCode = $code
    }
}

function Get-ChangedFiles {
    param([string] $BaseRef)
    $changed = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)

    $resolvedRef = $null
    $candidates = @($BaseRef)
    if ($BaseRef -eq 'origin/toir-prod') {
        $candidates += 'toir-prod'
    }
    foreach ($candidate in $candidates) {
        $verify = Invoke-NativeCapture -Command 'git' -Arguments @('rev-parse', '--verify', '--quiet', $candidate)
        if ($verify.ExitCode -eq 0) {
            $resolvedRef = $candidate
            break
        }
    }

    if ($resolvedRef) {
        $diffRes = Invoke-NativeCapture -Command 'git' -Arguments @('diff', '--name-only', "$resolvedRef...HEAD")
        if ($diffRes.ExitCode -eq 0) {
            foreach ($line in $diffRes.Lines) {
                $trimmed = $line.Trim()
                if ($trimmed) { [void]$changed.Add($trimmed.Replace('\', '/')) }
            }
        }
    }

    $statusRes = Invoke-NativeCapture -Command 'git' -Arguments @('status', '--porcelain')
    if ($statusRes.ExitCode -eq 0) {
        foreach ($line in $statusRes.Lines) {
            if ($line.Length -lt 4) { continue }
            $pathPart = $line.Substring(3).Trim()
            if ($pathPart -match ' -> ') {
                $pathPart = ($pathPart -split ' -> ')[-1].Trim()
            }
            $pathPart = $pathPart.Trim('"').Replace('\', '/')
            if ($pathPart) { [void]$changed.Add($pathPart) }
        }
    }

    return @{
        Files       = @($changed)
        ResolvedRef = $resolvedRef
    }
}

function Resolve-AutoSelection {
    param([string[]] $Files)

    $tags = New-Object 'System.Collections.Generic.HashSet[string]'
    $unitTargets = New-Object 'System.Collections.Generic.HashSet[string]'
    $runAllE2e = $false
    $runAndroidAnalyze = $false

    foreach ($file in $Files) {
        if ($file -match '^integration_test/') {
            $runAndroidAnalyze = $true
            continue
        }
        if ($file -match '^test/[^/]+_test\.dart$' -and (Test-Path -LiteralPath (Join-Path $projectRoot $file))) {
            [void]$unitTargets.Add($file)
            continue
        }
        if ($file -match '^test/e2e/support/' -or
            $file -eq 'lib/main.dart' -or
            $file -eq 'lib/global_state.dart' -or
            $file -eq 'lib/strings.dart' -or
            $file -eq 'lib/settings.dart' -or
            $file -eq 'lib/src/http/api.dart' -or
            $file -eq 'lib/src/data/data_provider.dart' -or
            $file -eq 'lib/src/data/data_provider_sync.dart' -or
            $file -eq 'lib/src/qr/qa_actions.dart' -or
            $file -match '^lib/src/(design|widgets|app_bar|utils)/' -or
            $file -match '^lib/src/data/(account_data_store|hive_storage_location|repair_photo_files|session_server|mobile_installation|inspection_submission_journal)' -or
            $file -eq 'pubspec.yaml') {
            $runAllE2e = $true
            continue
        }

        $matchedKnown = $false
        if ($file -match '^test/e2e/auth_and_access_e2e_test\.dart$' -or
            $file -match '^lib/src/login/' -or
            $file -match '^lib/src/model/access_profile' -or
            $file -match '^lib/src/data/access_session' -or
            $file -match '^lib/src/http/(auth_api|token_refresher)') {
            [void]$tags.Add('e2e_auth')
            [void]$tags.Add('e2e_access')
            $matchedKnown = $true
        }
        if ($file -match '^test/e2e/inspections_and_tasks_e2e_test\.dart$' -or
            $file -match '^lib/src/(tasks|ppr)/' -or
            $file -match '^lib/src/http/(task_api|scan_api|ppr_api|equipment_api)' -or
            ($file -match '^lib/src/qr/' -and $file -notmatch 'rejected_|conflict')) {
            [void]$tags.Add('e2e_inspections')
            [void]$tags.Add('e2e_tasks')
            if ($file -eq 'lib/src/qr/qr_result_screen.dart') {
                # На QRResultScreen завязан сценарий 5c (HoldsSessionSignOut) из e2e_auth.
                [void]$tags.Add('e2e_auth')
            }
            $matchedKnown = $true
        }
        if ($file -match '^test/e2e/repairs_and_spare_parts_e2e_test\.dart$') {
            [void]$tags.Add('e2e_repairs')
            [void]$tags.Add('e2e_spare_parts')
            $matchedKnown = $true
        }
        if ($file -match '^lib/src/repairs/' -or
            $file -match '^lib/src/http/repair_api') {
            [void]$tags.Add('e2e_repairs')
            $matchedKnown = $true
        }
        if ($file -match '^lib/src/spare_parts/' -or
            $file -match '^lib/src/http/spare_part_api') {
            [void]$tags.Add('e2e_spare_parts')
            $matchedKnown = $true
        }
        if ($file -match '^test/e2e/offline_and_conflicts_e2e_test\.dart$' -or
            $file -match '^lib/src/data/data_provider_outbox' -or
            $file -match '^lib/src/qr/(rejected_|scan_conflict|usage_conflict|problem_report_conflict)' -or
            $file -match '^lib/src/repairs/repair_conflict' -or
            $file -match '^lib/src/model/(scan|pending_)') {
            [void]$tags.Add('e2e_offline')
            $matchedKnown = $true
        }
        if ($file -match '^test/e2e/notifications_and_sync_e2e_test\.dart$' -or
            $file -match '^lib/src/notifications/' -or
            $file -match '^lib/src/data/sync_window' -or
            $file -match '^lib/src/http/(notifications_api|announcements_api|sync_page|mobile_api)') {
            [void]$tags.Add('e2e_notifications')
            $matchedKnown = $true
        }
        # Безопасный fallback: любой нераспознанный Dart-файл из lib/ запускает полный E2E.
        if (-not $matchedKnown -and $file -match '^lib/.*\.dart$') {
            $runAllE2e = $true
        }
    }

    return @{
        RunAllE2e         = $runAllE2e
        RunAndroidAnalyze = $runAndroidAnalyze
        Tags              = @($tags)
        UnitTargets       = @($unitTargets)
    }
}

function Invoke-FlutterTestStep {
    param(
        [string] $Label,
        [string[]] $Arguments
    )
    Write-Host "`n--- $Label ---" -ForegroundColor Cyan
    Write-Host "flutter $($Arguments -join ' ')" -ForegroundColor DarkGray
    $stepWatch = [System.Diagnostics.Stopwatch]::StartNew()
    $res = Invoke-NativeCapture -Command 'flutter' -Arguments $Arguments
    $output = $res.Lines
    $exitCode = $res.ExitCode
    $stepWatch.Stop()

    $passedCount = 0
    $skippedCount = 0
    $failedCount = 0
    foreach ($text in $output) {
        Write-Host $text
        if ($text -match '\+(\d+)(?:\s+~(\d+))?(?:\s+-(\d+))?:') {
            $passedCount = [int]$Matches[1]
            if ($Matches[2]) { $skippedCount = [int]$Matches[2] }
            if ($Matches[3]) { $failedCount = [int]$Matches[3] }
        }
    }
    if ($exitCode -ne 0) {
        throw "Шаг '$Label' завершился с ошибкой (exit=$exitCode, passed=$passedCount, skipped=$skippedCount, failed=$failedCount)"
    }
    return @{
        Label   = $Label
        Passed  = $passedCount
        Skipped = $skippedCount
        Seconds = [math]::Round($stepWatch.Elapsed.TotalSeconds, 1)
    }
}

$analyzeStatus = 'пропущен (-SkipAnalyze)'
$testSummaries = New-Object 'System.Collections.Generic.List[hashtable]'

Push-Location $projectRoot
try {
    # 1. Статический анализ: 0 error, 0 warning (исторические info не блокируют).
    if (-not $SkipAnalyze) {
        Write-Host "`n=== 1. Статический анализ (flutter analyze) ===" -ForegroundColor Cyan
        $analyzeWatch = [System.Diagnostics.Stopwatch]::StartNew()
        $analyzeRes = Invoke-NativeCapture -Command 'flutter' -Arguments @('analyze', '--no-pub', '--no-fatal-infos')
        $analyzeOutput = $analyzeRes.Lines
        $analyzeExit = $analyzeRes.ExitCode
        $analyzeWatch.Stop()

        $errorLines = New-Object 'System.Collections.Generic.List[string]'
        $warningLines = New-Object 'System.Collections.Generic.List[string]'
        $infoCount = 0

        foreach ($line in $analyzeOutput) {
            $text = [string]$line
            if ($text -match '^\s*error\s+-') {
                $errorLines.Add($text)
            } elseif ($text -match '^\s*warning\s+-') {
                $warningLines.Add($text)
            } elseif ($text -match '^\s*info\s+-') {
                $infoCount++
            }
        }

        if ($errorLines.Count -gt 0 -or $warningLines.Count -gt 0 -or $analyzeExit -ne 0) {
            foreach ($err in $errorLines) { Write-Host $err -ForegroundColor Red }
            foreach ($warn in $warningLines) { Write-Host $warn -ForegroundColor Yellow }
            if ($errorLines.Count -eq 0 -and $warningLines.Count -eq 0) {
                foreach ($line in $analyzeOutput) { Write-Host ([string]$line) }
            }
            throw "flutter analyze провален: errors=$($errorLines.Count), warnings=$($warningLines.Count), info=$infoCount"
        }

        $analyzeSec = [math]::Round($analyzeWatch.Elapsed.TotalSeconds, 1)
        $analyzeStatus = "OK (0 error, 0 warning, $infoCount info, ${analyzeSec}s)"
        Write-Host "Анализатор: $analyzeStatus" -ForegroundColor Green
    }

    # 2. Выбор и запуск тестов.
    $timeoutArg = "--timeout=$($TimeoutSeconds)s"
    Write-Host "`n=== 2. Прогон тестов (Area=$Area) ===" -ForegroundColor Cyan

    switch ($Area) {
        'all' {
            $testSummaries.Add((Invoke-FlutterTestStep -Label 'Все тесты (unit + widget + E2E)' -Arguments @('test', $timeoutArg)))
        }
        'unit' {
            $testSummaries.Add((Invoke-FlutterTestStep -Label 'Unit и widget тесты (без E2E)' -Arguments @('test', '-x', 'e2e', $timeoutArg)))
        }
        'e2e' {
            $testSummaries.Add((Invoke-FlutterTestStep -Label 'Все E2E-тесты (Уровень 2)' -Arguments @('test', 'test/e2e', '-t', 'e2e', $timeoutArg)))
        }
        'auth' {
            $testSummaries.Add((Invoke-FlutterTestStep -Label 'E2E: auth & access' -Arguments @('test', 'test/e2e', '-t', 'e2e_auth || e2e_access', $timeoutArg)))
        }
        'inspections' {
            $testSummaries.Add((Invoke-FlutterTestStep -Label 'E2E: inspections & tasks' -Arguments @('test', 'test/e2e', '-t', 'e2e_inspections', $timeoutArg)))
        }
        'tasks' {
            $testSummaries.Add((Invoke-FlutterTestStep -Label 'E2E: tasks & PPR' -Arguments @('test', 'test/e2e', '-t', 'e2e_tasks', $timeoutArg)))
        }
        'repairs' {
            $testSummaries.Add((Invoke-FlutterTestStep -Label 'E2E: repairs' -Arguments @('test', 'test/e2e', '-t', 'e2e_repairs', $timeoutArg)))
        }
        'spare_parts' {
            $testSummaries.Add((Invoke-FlutterTestStep -Label 'E2E: spare parts' -Arguments @('test', 'test/e2e', '-t', 'e2e_spare_parts', $timeoutArg)))
        }
        'offline' {
            $testSummaries.Add((Invoke-FlutterTestStep -Label 'E2E: offline & conflicts' -Arguments @('test', 'test/e2e', '-t', 'e2e_offline', $timeoutArg)))
        }
        'notifications' {
            $testSummaries.Add((Invoke-FlutterTestStep -Label 'E2E: notifications, SSE & sync' -Arguments @('test', 'test/e2e', '-t', 'e2e_notifications', $timeoutArg)))
        }
        'auto' {
            $changedInfo = Get-ChangedFiles -BaseRef $Base
            $changed = $changedInfo.Files
            $resolvedBase = $changedInfo.ResolvedRef
            $sel = Resolve-AutoSelection -Files $changed
            if ($resolvedBase) {
                Write-Host "Изменено файлов относительно '$resolvedBase': $($changed.Count)"
            } else {
                Write-Host "ВНИМАНИЕ: базовая ветка '$Base' не найдена -> запускаем полный E2E для надёжности." -ForegroundColor Yellow
                $sel.RunAllE2e = $true
            }

            if ($sel.UnitTargets.Count -gt 0) {
                $unitArgs = @('test') + $sel.UnitTargets + @($timeoutArg)
                $testSummaries.Add((Invoke-FlutterTestStep -Label "Целевые unit-тесты ($($sel.UnitTargets.Count) файлов)" -Arguments $unitArgs))
            }

            $willRunAndroidAnalyze = $sel.RunAndroidAnalyze -and -not $WithAndroid -and -not $SkipAnalyze
            if ($sel.RunAllE2e) {
                $testSummaries.Add((Invoke-FlutterTestStep -Label 'E2E (затронуты общие модули -> полный E2E)' -Arguments @('test', 'test/e2e', '-t', 'e2e', $timeoutArg)))
            } elseif ($sel.Tags.Count -gt 0) {
                $tagExpr = ($sel.Tags | Sort-Object) -join ' || '
                $testSummaries.Add((Invoke-FlutterTestStep -Label "Целевые E2E ($tagExpr)" -Arguments @('test', 'test/e2e', '-t', $tagExpr, $timeoutArg)))
            } elseif ($sel.UnitTargets.Count -eq 0 -and -not $willRunAndroidAnalyze) {
                $testSummaries.Add((Invoke-FlutterTestStep -Label 'Дымовой E2E каркаса (значимых Dart-правок не найдено)' -Arguments @('test', 'test/e2e/smoke_harness_test.dart', $timeoutArg)))
            }

            if ($willRunAndroidAnalyze) {
                Write-Host "`n--- Статический анализ integration_test/ (затронуты файлы integration_test/) ---" -ForegroundColor Cyan
                $runAndroid = Join-Path $projectRoot 'integration_test/run_android.ps1'
                & $runAndroid -AnalyzeOnly -Offline
                if ($LASTEXITCODE -ne 0) {
                    throw "Статический анализ integration_test/ завершился с ошибкой (exit=$LASTEXITCODE)"
                }
            }
        }
    }

    # 3. Опциональный прогон на Android-эмуляторе.
    $androidStatus = 'не запускался'
    if ($WithAndroid) {
        Write-Host "`n=== 3. Android integration_test ($DeviceId) ===" -ForegroundColor Cyan
        $androidWatch = [System.Diagnostics.Stopwatch]::StartNew()
        $runAndroid = Join-Path $projectRoot 'integration_test/run_android.ps1'
        & $runAndroid -DeviceId $DeviceId -TestFile $AndroidTestFile -KeepStage
        if ($LASTEXITCODE -ne 0) {
            throw "Android integration_test завершился с ошибкой (exit=$LASTEXITCODE)"
        }
        $androidWatch.Stop()
        $androidSec = [math]::Round($androidWatch.Elapsed.TotalSeconds, 1)
        $androidStatus = "OK ($AndroidTestFile, ${androidSec}s)"
    }

    $totalWatch.Stop()
    $totalPassed = 0
    foreach ($s in $testSummaries) { $totalPassed += $s.Passed }

    Write-Host "`n================ СВОДКА MOBILE CHECK ================" -ForegroundColor Green
    Write-Host "Область:      $Area"
    Write-Host "Анализатор:   $analyzeStatus"
    foreach ($s in $testSummaries) {
        $skipSuffix = if ($s.Skipped -gt 0) { ", ~$($s.Skipped) skipped" } else { '' }
        Write-Host "Тесты:        $($s.Label) -> +$($s.Passed)$skipSuffix ($($s.Seconds)s)"
    }
    Write-Host "Android:      $androidStatus"
    Write-Host "Всего:        +$totalPassed тестов за $([math]::Round($totalWatch.Elapsed.TotalSeconds, 1))s"
    Write-Host "=====================================================" -ForegroundColor Green
}
finally {
    Pop-Location
}

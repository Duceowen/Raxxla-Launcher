[CmdletBinding()]
param(
    [string]$ConfigPath = (Join-Path $env:LOCALAPPDATA 'Raxxla\config.json'),
    [switch]$Apply
)

$ErrorActionPreference = 'Continue'
$logDir = Join-Path $env:LOCALAPPDATA 'Raxxla\logs'
[IO.Directory]::CreateDirectory($logDir) | Out-Null
$log = Join-Path $logDir ('preflight-' + (Get-Date -Format 'yyyyMMdd') + '.log')
function Log([string]$s) { Add-Content -LiteralPath $log -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + ' ' + $s) }

$updates = @()
Log 'BEGIN portable preflight'
try {
    if (-not (Test-Path -LiteralPath $ConfigPath)) { throw 'Config not found.' }
    $config = Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json
    $toolsDir = $PSScriptRoot
    $uiUpdater = Join-Path $toolsDir 'Update-EDHMUI.ps1'
    $migotoUpdater = Join-Path $toolsDir 'Update-EDHM2DMigoto.ps1'
    $uiDir = [string]$config.settings.edhm_ui_dir
    $gameDir = [string]$config.settings.edhm_game_dir
    if (-not $gameDir) { $gameDir = [string]$config.settings.game_dir }
    $policy = [string]$config.settings.update_policy

    if ((Test-Path -LiteralPath $uiUpdater) -and $uiDir) {
        $uiLog = Join-Path $logDir ('edhm-ui-update-' + (Get-Date -Format 'yyyyMMdd') + '.log')
        $before = if (Test-Path $uiLog) { @(Get-Content $uiLog).Count } else { 0 }
        if ($Apply) { & $uiUpdater -InstallDir $uiDir -Apply } else { & $uiUpdater -InstallDir $uiDir }
        $new = if (Test-Path $uiLog) { @(Get-Content $uiLog | Select-Object -Skip $before) } else { @() }
        if ($new -match 'UPDATE_AVAILABLE=') { Log 'EDHM UI: update available'; $updates += 'EDHM UI' } else { Log 'EDHM UI: up to date' }
    }

    if ((Test-Path -LiteralPath $migotoUpdater) -and $gameDir) {
        $mLog = Join-Path $logDir ('edhm2dmigoto-update-' + (Get-Date -Format 'yyyyMMdd') + '.log')
        $before = if (Test-Path $mLog) { @(Get-Content $mLog).Count } else { 0 }
        if ($Apply) { & $migotoUpdater -GameDir $gameDir -Apply } else { & $migotoUpdater -GameDir $gameDir }
        $new = if (Test-Path $mLog) { @(Get-Content $mLog | Select-Object -Skip $before) } else { @() }
        if ($new -match 'UPDATE_AVAILABLE=') { Log 'EDHM_2DMigoto: update available'; $updates += 'EDHM 2DMigoto' } else { Log 'EDHM_2DMigoto: up to date' }
    }
} catch { Log ('ERROR: ' + $_.Exception.Message) }

$status = [pscustomobject]@{ Checked = (Get-Date -Format 'o'); Policy = $policy; Updates = $updates }
$status | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $logDir 'update-status.json') -Encoding UTF8
if ($updates.Count) { Log ('UPDATE SUMMARY: ' + ($updates -join '; ')) } else { Log 'UPDATE SUMMARY: everything up to date' }
Log 'DONE'

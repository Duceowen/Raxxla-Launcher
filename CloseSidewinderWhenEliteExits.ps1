[CmdletBinding()]
param(
    [string]$Pids = '',
    [string]$RestoreEdmcFrom = '',
    [string]$EdmcLive = '',
    [string]$ProfilePath = '',
    [string]$MainBackup = ''
)
$ErrorActionPreference = 'SilentlyContinue'
$targets = @()
foreach ($value in ($Pids -split ',')) { if ($value -match '^\d+$') { $targets += [int]$value } }
if (-not $targets.Count -and -not $RestoreEdmcFrom -and -not $ProfilePath) { return }

$logDir = Join-Path $PSScriptRoot 'logs'
[IO.Directory]::CreateDirectory($logDir) | Out-Null
$log = Join-Path $logDir ('sidewinder-close-' + (Get-Date -Format 'yyyyMMdd') + '.log')
function Log([string]$s) { Add-Content -LiteralPath $log -Encoding UTF8 -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + ' ' + $s) }

Log ('Watcher started for pids: ' + ($targets -join ','))

# Wait for the game to appear, then for it to exit.
$deadline = (Get-Date).AddMinutes(10)
while ((Get-Date) -lt $deadline) {
    if (Get-Process EliteDangerous64 -ErrorAction SilentlyContinue) { break }
    Start-Sleep -Seconds 2
}
if ((Get-Date) -ge $deadline) { Log 'Game did not start within 10 minutes; closing session apps.' }
else {
    Log 'Game started; waiting for exit.'
    while (Get-Process EliteDangerous64 -ErrorAction SilentlyContinue) { Start-Sleep -Seconds 3 }
    Log 'Game exited.'
    # Give Steam/launchers time to settle naturally. Do not kill MinEdLauncher;
    # killing it can poison Steam's running state.
    $settleDeadline = (Get-Date).AddSeconds(90)
    while ((Get-Date) -lt $settleDeadline) {
        $lingering = @(Get-Process EliteDangerous64,EDLaunch,MinEdLauncher -ErrorAction SilentlyContinue)
        if (-not $lingering.Count) { break }
        Log ('Waiting for lingering game/launcher processes: ' + (($lingering | Select-Object -ExpandProperty ProcessName -Unique) -join ', '))
        Start-Sleep -Seconds 5
    }
    $lingering = @(Get-Process EliteDangerous64,EDLaunch,MinEdLauncher -ErrorAction SilentlyContinue)
    if ($lingering.Count) {
        Log ('WARNING: lingering game/launcher processes after 90s: ' + (($lingering | Select-Object -ExpandProperty ProcessName -Unique) -join ', '))
    } else {
        Log 'No lingering Elite/EDLaunch/MinEdLauncher processes detected.'
    }
}

# Stop lingering EliteLaunch helpers that should not outlive the game session.
try {
    $okb = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object { $_.CommandLine -match 'OKB-KeyCycle\.ps1' })
    foreach ($p in $okb) {
        Log ('Stopping lingering helper pid ' + $p.ProcessId + ' (' + $p.Name + ') OKB-KeyCycle')
        Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue
    }
} catch { Log ('WARNING: helper cleanup failed: ' + $_.Exception.Message) }

foreach ($id in $targets) {
    $proc = Get-Process -Id $id -ErrorAction SilentlyContinue
    if ($proc) {
        Log ('Closing pid ' + $id + ' (' + $proc.ProcessName + ')')
        try { [void]$proc.CloseMainWindow() } catch {}
        Start-Sleep -Milliseconds 1000
        $proc = Get-Process -Id $id -ErrorAction SilentlyContinue
        if ($proc) { Stop-Process -Id $id -Force -ErrorAction SilentlyContinue }
    }
}
if ($ProfilePath -and $MainBackup) {
    try {
        . (Join-Path $PSScriptRoot 'RaxxlaProfileManager.ps1')
        $cfg = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'RaxxlaConfig.json') -Raw | ConvertFrom-Json
        Restore-RaxxlaProfile -ProfilePath $ProfilePath -MainBackup $MainBackup -Config $cfg
        Log ('Restored EDMC profile ' + $ProfilePath + ' and main snapshot ' + $MainBackup)
    } catch { Log ('WARNING: EDMC profile restore failed: ' + $_.Exception.Message) }
}
elseif ($RestoreEdmcFrom -and $EdmcLive -and (Test-Path -LiteralPath $RestoreEdmcFrom)) {
    try {
        Copy-Item -LiteralPath $RestoreEdmcFrom -Destination $EdmcLive -Force
        Log ('Restored EDMC config from ' + $RestoreEdmcFrom)
    } catch { Log ('WARNING: EDMC config restore failed: ' + $_.Exception.Message) }
}

Log 'Watcher done.'

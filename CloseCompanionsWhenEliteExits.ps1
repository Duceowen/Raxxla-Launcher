[CmdletBinding()]
param(
    [string]$Pids = '',
    [int]$GameAppearTimeoutSec = 600,
    [int]$GameGoneSec = 20,
    [int]$GracefulCloseSec = 20,
    [switch]$DotSourceOnly
)
$ErrorActionPreference = 'SilentlyContinue'
$base = $PSScriptRoot
. (Join-Path $base 'RaxxlaHealth.ps1')
$logDir = Join-Path $base 'logs'
[IO.Directory]::CreateDirectory($logDir) | Out-Null
$log = Join-Path $logDir ('companions-' + (Get-Date -Format 'yyyyMMdd') + '.log')
function Log([string]$s) { Add-Content -LiteralPath $log -Encoding UTF8 -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + ' ' + $s) }

function Close-RaxxlaCompanion([object]$Target, [int]$GraceSec, [string]$ObsLogDir = '') {
    # Asks one companion to close. Returns $null when it is gone, or a sentence for the popup when it is still open.
    $p = Get-Process -Id $Target.Id -ErrorAction SilentlyContinue
    if (-not $p -or -not (Test-RaxxlaSameProcess $Target.Id $Target.Start)) { Log ('pid ' + $Target.Id + ' already closed.'); return $null }
    $r = Stop-RaxxlaProcess -ProcessId $Target.Id -StartTime $Target.Start -GraceSec $GraceSec
    if ($r -ne 'still-open') { Log ('pid ' + $Target.Id + ' (' + $Target.Name + ') closed.'); return $null }

    if ($Target.Name -ne 'obs64') {
        Log ('pid ' + $Target.Id + ' (' + $Target.Name + ') is still open; it may be waiting on a save prompt. Not forced.')
        return ($Target.Name + ' did not close. It may be waiting on a save prompt.')
    }

    # OBS ignores the close request when an error box is up or its graphics are stuck (for example after a
    # graphics driver reset). Force it only when its log shows nothing that could be lost.
    $h = Get-RaxxlaObsHealth $p $ObsLogDir
    if ($h.Problems.Count) { Log ('OBS problems: ' + ($h.Problems -join ' | ')) }
    if (-not $h.LogRead) {
        Log 'OBS did not close, and its log could not be read to check for a recording. Not forced.'
        return 'OBS did not close, and Raxxla could not check whether it is recording, so it left OBS open.'
    }
    if ($h.Busy) {
        Log ('OBS did not close and is still ' + $h.BusyWhat + '. Not forced.')
        return ('OBS did not close. It is still ' + $h.BusyWhat + ', so Raxxla left it open.')
    }
    Log ('OBS did not close; nothing is recording, streaming or saving a replay (log ' + $h.LogPath + '). Force-closing it.')
    $r = Stop-RaxxlaProcess -ProcessId $Target.Id -StartTime $Target.Start -GraceSec 0 -AllowForce
    if ($r -ne 'still-open') { Log 'OBS force-closed.'; return $null }
    Log 'WARNING: OBS is still running after force-close.'
    return 'OBS did not close, even when forced. Close it in Task Manager.'
}

if ($DotSourceOnly) { return }

$targets = @()
foreach ($v in ($Pids -split ',')) {
    if ($v -notmatch '^\d+$') { continue }
    $p = Get-Process -Id ([int]$v) -ErrorAction SilentlyContinue
    if (-not $p) { continue }
    $start = $null
    try { $start = $p.StartTime } catch {}
    $targets += [pscustomobject]@{ Id = [int]$v; Name = $p.ProcessName; Start = $start }
}
if (-not $targets.Count) { return }
$gameNames = @('EliteDangerous64','EDLaunch','MinEdLauncher')
Log ('Watching companion pids: ' + (($targets | ForEach-Object { [string]$_.Id + ' ' + $_.Name }) -join ', '))

$deadline = (Get-Date).AddSeconds($GameAppearTimeoutSec)
while ((Get-Date) -lt $deadline -and -not (Get-Process -Name $gameNames -ErrorAction SilentlyContinue)) { Start-Sleep -Seconds 2 }
if (-not (Get-Process -Name $gameNames -ErrorAction SilentlyContinue)) { Log 'Elite did not start; companion tools left open.'; return }
Log 'Elite started.'

$goneSince = $null
while ($true) {
    if (Get-Process -Name $gameNames -ErrorAction SilentlyContinue) { $goneSince = $null }
    elseif ($null -eq $goneSince) { $goneSince = Get-Date }
    elseif (((Get-Date) - $goneSince).TotalSeconds -ge $GameGoneSec) { break }
    Start-Sleep -Seconds 2
}
Log 'Elite exited; asking companion tools to close.'

$leftOpen = @()
foreach ($t in $targets) {
    $msg = Close-RaxxlaCompanion $t $GracefulCloseSec
    if ($msg) { $leftOpen += $msg }
}
if ($leftOpen.Count) {
    Log ('Telling the user: ' + ($leftOpen -join ' | '))
    [void](Show-RaxxlaPopup ("After Elite exited:`n`n- " + ($leftOpen -join "`n- ")))
}
Log 'Watcher done.'

[CmdletBinding()]
param(
    [string]$Pids = '',
    [int]$GameAppearTimeoutSec = 600,
    [int]$GameGoneSec = 20,
    [int]$GracefulCloseSec = 20
)
$ErrorActionPreference = 'SilentlyContinue'
$base = $PSScriptRoot
$logDir = Join-Path $base 'logs'
[IO.Directory]::CreateDirectory($logDir) | Out-Null
$log = Join-Path $logDir ('companions-' + (Get-Date -Format 'yyyyMMdd') + '.log')
function Log([string]$s) { Add-Content -LiteralPath $log -Encoding UTF8 -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + ' ' + $s) }

$targets = @()
foreach ($v in ($Pids -split ',')) { if ($v -match '^\d+$') { $targets += [int]$v } }
if (-not $targets.Count) { return }
$gameNames = @('EliteDangerous64','EDLaunch','MinEdLauncher')
Log ('Watching companion pids: ' + ($targets -join ','))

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
Log 'Elite exited; asking companion tools to close (nothing is force-killed).'

foreach ($id in $targets) {
    $p = Get-Process -Id $id -ErrorAction SilentlyContinue
    if (-not $p) { Log ('pid ' + $id + ' already closed.'); continue }
    & (Join-Path $env:SystemRoot 'System32\taskkill.exe') /PID $id 2>&1 | Out-Null
    $waitUntil = (Get-Date).AddSeconds($GracefulCloseSec)
    while ((Get-Date) -lt $waitUntil -and (Get-Process -Id $id -ErrorAction SilentlyContinue)) { Start-Sleep -Seconds 1 }
    if (Get-Process -Id $id -ErrorAction SilentlyContinue) {
        Log ('pid ' + $id + ' (' + $p.ProcessName + ') is still open; it may be waiting on a save prompt. Close it manually.')
    } else {
        Log ('pid ' + $id + ' (' + $p.ProcessName + ') closed.')
    }
}
Log 'Watcher done.'

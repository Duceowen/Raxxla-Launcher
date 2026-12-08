# Checks the companion health and close logic without touching real tools.
# Run: powershell -NoProfile -ExecutionPolicy Bypass -File tests\Test-RaxxlaHealth.ps1
# Uses fake OBS logs in %TEMP% and hidden stand-in powershell processes in place of OBS.
$ErrorActionPreference = 'Stop'
$env:RAXXLA_NO_POPUP = '1'
$root = Split-Path -Parent $PSScriptRoot
$script:fails = 0
function Check([string]$name, [bool]$ok, [string]$detail = '') {
    if ($ok) { Write-Output ('PASS  ' + $name) } else { $script:fails++; Write-Output ('FAIL  ' + $name + '  ' + $detail) }
}

# 1. Every script parses in Windows PowerShell.
foreach ($f in @(Get-ChildItem -LiteralPath $root -Filter '*.ps1' -File)) {
    $tokens = $null; $errors = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$tokens, [ref]$errors)
    Check ('parses: ' + $f.Name) ($errors.Count -eq 0) (($errors | ForEach-Object { $_.Message }) -join '; ')
}

. (Join-Path $root 'RaxxlaHealth.ps1')
. (Join-Path $root 'CloseCompanionsWhenEliteExits.ps1') -DotSourceOnly
# The watcher runs with SilentlyContinue; test under Stop, as the launcher does.
$ErrorActionPreference = 'Stop'

$dir = Join-Path $env:TEMP ('raxxla-test-' + [guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($dir) | Out-Null
function Write-FakeLog([string]$Path, [string[]]$Lines) {
    $t = 0
    $out = foreach ($l in $Lines) { $t++; ('12:00:{0:00}.000: {1}' -f ($t % 60), $l) }
    [IO.File]::WriteAllLines($Path, [string[]]$out)
}

# 2. Reading what OBS is doing from its log.
$p1 = Join-Path $dir 'a.txt'
Write-FakeLog $p1 @('==== Startup complete ====', '==== Replay Buffer Start ====', "[texture-amf-h264: 'rec'] amf_encode_tex: SubmitInput timed out: AMF_INPUT_FULL", "Error encoding with encoder 'rec'", '==== Replay Buffer Stop ====', 'gs_texture_open_shared (D3D11): Failed to open shared 2D texture (887A0005)', '  Device Removed Reason: 887A0007')
$s = Read-RaxxlaObsLog $p1
Check 'log: read' $s.Read
Check 'log: encoder and device errors counted' ($s.GpuErrors -eq 3) ('got ' + $s.GpuErrors)
Check 'log: replay buffer stopped' (-not $s.ReplayBuffer)
Check 'log: not busy' (-not ($s.Recording -or $s.Streaming -or $s.SavingReplay))

$p2 = Join-Path $dir 'b.txt'
Write-FakeLog $p2 @('==== Replay Buffer Start ====', '==== Recording Start ====', 'Saving replay buffer due to hotkey')
$s = Read-RaxxlaObsLog $p2
Check 'log: recording seen' $s.Recording
Check 'log: replay save in progress seen' $s.SavingReplay
Check 'log: clean log has no graphics errors' ($s.GpuErrors -eq 0)

$p3 = Join-Path $dir 'c.txt'
Write-FakeLog $p3 @('==== Recording Start ====', 'Saving replay buffer due to hotkey', "[ffmpeg muxer: 'Replay Buffer'] Wrote replay buffer to 'x.mkv'", '==== Recording Stop ====', '==== Streaming Start ====', '==== Shutting down ====')
$s = Read-RaxxlaObsLog $p3
Check 'log: stop/wrote/shutdown clear busy flags' (-not ($s.Recording -or $s.Streaming -or $s.SavingReplay))

# A log OBS still has open for writing must still be readable.
$fs = [IO.File]::Open($p2, 'Open', 'ReadWrite', 'ReadWrite')
try { $s = Read-RaxxlaObsLog $p2; Check 'log: readable while held open' $s.Read } finally { $fs.Dispose() }
Check 'log: missing file is not read' (-not (Read-RaxxlaObsLog (Join-Path $dir 'none.txt')).Read)

# 3. Stand-in processes. Each one gives up its console window, so a polite taskkill has nothing to
#    close and it stays running, the way OBS did when it ignored the close request.
$standInCode = 'Add-Type -Name W -Namespace RaxxlaTest -MemberDefinition ''[DllImport("kernel32.dll")] public static extern bool FreeConsole();''; [void][RaxxlaTest.W]::FreeConsole(); Start-Sleep 120'
$standInArgs = '-NoProfile -EncodedCommand ' + [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($standInCode))
function Start-StandIn {
    $p = Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList $standInArgs -WindowStyle Hidden -PassThru
    Start-Sleep -Seconds 4
    return (Get-Process -Id $p.Id)
}
function New-LogFor([System.Diagnostics.Process]$P, [string]$Sub, [string[]]$Lines) {
    $d = Join-Path $dir $Sub
    [IO.Directory]::CreateDirectory($d) | Out-Null
    Write-FakeLog (Join-Path $d ($P.StartTime.ToString('yyyy-MM-dd HH-mm-ss') + '.txt')) $Lines
    Write-FakeLog (Join-Path $d '2020-01-01 00-00-00.txt') @('==== Recording Start ====')
    return $d
}

$a = Start-StandIn
$d = New-LogFor $a 'pick' @('==== Startup complete ====')
Check 'log file: picks the log named for this start' ((Split-Path -Leaf (Get-RaxxlaObsLogFile $a $d)) -eq ($a.StartTime.ToString('yyyy-MM-dd HH-mm-ss') + '.txt'))
Check 'stop: polite close only -> still-open' ((Stop-RaxxlaProcess -ProcessId $a.Id -StartTime $a.StartTime -GraceSec 2) -eq 'still-open')
Check 'stop: wrong start time is never touched' ((Stop-RaxxlaProcess -ProcessId $a.Id -StartTime ([datetime]'2001-01-01') -GraceSec 1 -AllowForce) -eq 'gone')
Check 'stop: still alive after wrong-start call' ([bool](Get-Process -Id $a.Id -ErrorAction SilentlyContinue))
Check 'stop: force when allowed -> forced' ((Stop-RaxxlaProcess -ProcessId $a.Id -StartTime $a.StartTime -GraceSec 1 -AllowForce) -eq 'forced')

# 4. The close watcher's decisions for OBS.
$b = Start-StandIn
$d = New-LogFor $b 'broken' @('==== Replay Buffer Start ====', "Error encoding with encoder 'rec'", '==== Replay Buffer Stop ====')
$msg = Close-RaxxlaCompanion ([pscustomobject]@{ Id = $b.Id; Name = 'obs64'; Start = $b.StartTime }) 2 $d
Check 'watcher: stuck OBS with nothing to lose is force-closed' (($null -eq $msg) -and -not (Get-Process -Id $b.Id -ErrorAction SilentlyContinue)) ([string]$msg)

$c = Start-StandIn
$d = New-LogFor $c 'recording' @('==== Replay Buffer Start ====', '==== Recording Start ====')
$msg = Close-RaxxlaCompanion ([pscustomobject]@{ Id = $c.Id; Name = 'obs64'; Start = $c.StartTime }) 2 $d
Check 'watcher: recording OBS is left open with a message' (($msg -match 'recording') -and [bool](Get-Process -Id $c.Id -ErrorAction SilentlyContinue)) ([string]$msg)
Stop-Process -Id $c.Id -Force

$e = Start-StandIn
$d = Join-Path $dir 'nolog'; [IO.Directory]::CreateDirectory($d) | Out-Null
$msg = Close-RaxxlaCompanion ([pscustomobject]@{ Id = $e.Id; Name = 'obs64'; Start = $e.StartTime }) 2 $d
Check 'watcher: OBS with no readable log is not forced' (($msg -match 'could not check') -and [bool](Get-Process -Id $e.Id -ErrorAction SilentlyContinue)) ([string]$msg)
Stop-Process -Id $e.Id -Force

$f = Start-StandIn
$msg = Close-RaxxlaCompanion ([pscustomobject]@{ Id = $f.Id; Name = 'SomeTool'; Start = $f.StartTime }) 2 $dir
Check 'watcher: other tools are never forced' (($msg -match 'did not close') -and [bool](Get-Process -Id $f.Id -ErrorAction SilentlyContinue)) ([string]$msg)
$msg = Close-RaxxlaCompanion ([pscustomobject]@{ Id = $f.Id; Name = 'SomeTool'; Start = ([datetime]'2001-01-01') }) 2 $dir
Check 'watcher: reused pid is treated as already closed' (($null -eq $msg) -and [bool](Get-Process -Id $f.Id -ErrorAction SilentlyContinue))
Stop-Process -Id $f.Id -Force

$g = Start-StandIn
Check 'hung: a windowless process counts as responding' (-not (Test-RaxxlaHung $g.Id 1))
Stop-Process -Id $g.Id -Force

Check 'popup: suppressed in tests, Yes/No answers No' ((Show-RaxxlaPopup 'test' -YesNo) -eq 'No')
Check 'gpu resets: none in the future' (@(Get-RaxxlaGpuResets (Get-Date).AddDays(1)).Count -eq 0)

Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
Write-Output ''
if ($script:fails) { Write-Output ($script:fails.ToString() + ' FAILED'); exit 1 } else { Write-Output 'ALL PASSED'; exit 0 }

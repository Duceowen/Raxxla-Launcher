[CmdletBinding()]
param(
    [string]$Account = 'REDACTED_ACCOUNT (main)',
    [ValidateSet('Sticks','Pad','KeyboardMouse','Auto')][string]$Mode = 'Sticks',
    [switch]$NoGame
)
$ErrorActionPreference = 'Stop'
$base = $PSScriptRoot
$psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$logDir = Join-Path $base 'logs'
[IO.Directory]::CreateDirectory($logDir) | Out-Null
$log = Join-Path $logDir ('vr-cockpit-' + (Get-Date -Format 'yyyyMMdd') + '.log')
function Log([string]$s) { Add-Content -LiteralPath $log -Encoding UTF8 -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + ' ' + $s) }

$owned = @()
function Start-Owned([string]$exe, [string]$arguments, [string]$processName, [string]$workingDirectory) {
    if (-not (Test-Path -LiteralPath $exe)) { Log ('Missing: ' + $exe); return }
    if (Get-Process -Name $processName -ErrorAction SilentlyContinue) {
        Log ($processName + ' already running; left as is.')
        return
    }
    $p = Start-Process -FilePath $exe -ArgumentList $arguments -WorkingDirectory $workingDirectory -WindowStyle Hidden -PassThru
    if ($p) {
        $script:owned += $p.Id
        Log ('Started ' + $processName + ' pid=' + $p.Id)
    } else { Log ('Started ' + $processName + ' (pid not captured)') }
}

Log 'BEGIN VR cockpit'

# Discord: keep rendering while Elite covers it.
$discord = @(Get-ChildItem "$env:LOCALAPPDATA\Discord" -Filter 'Discord.exe' -Recurse -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1)
if ($discord.Count) {
    Start-Owned $discord[0].FullName '--process-start-args=--disable-backgrounding-occluded-windows' 'Discord' (Split-Path $discord[0].FullName)
} else { Log 'Discord not found.' }

# OBS: isolated scene collection; existing scenes/settings untouched.
$obs = 'C:\Program Files (x86)\Steam\steamapps\common\OBS Studio\bin\64bit\obs64.exe'
Start-Owned $obs '--collection Elite_VR_DeskCam --minimize-to-tray' 'obs64' (Split-Path $obs)

# Borderless desk camera window for OpenKneeboard to capture.
$ffplay = 'C:\pinokio\bin\miniforge\Library\bin\ffplay.exe'
Start-Owned $ffplay '-f dshow -video_size 1920x1080 -framerate 30 -i video="REDACTED_WEBCAM" -vf hflip -noborder -x 640 -y 360 -window_title "Raxxla DeskCam"' 'ffplay' (Split-Path $ffplay)

# OpenKneeboard starts from its non-elevated logon task. It refuses to run elevated.
if (Get-Process OpenKneeboardApp -ErrorAction SilentlyContinue) {
    Log 'OpenKneeboard already running.'
} else {
    try {
        $okTaskName = @('Raxxla OpenKneeboard Autostart', 'Raxla OpenKneeboard Autostart') |
            Where-Object { Get-ScheduledTask -TaskName $_ -ErrorAction SilentlyContinue } |
            Select-Object -First 1
        if (-not $okTaskName) { throw 'OpenKneeboard scheduled task not found.' }
        $okTask = Get-ScheduledTask -TaskName $okTaskName -ErrorAction Stop
        if ($okTask.Principal.RunLevel -ne 'Limited') {
            Log ('WARNING: OpenKneeboard task run level is ' + $okTask.Principal.RunLevel + ', expected Limited. Not starting it elevated.')
        } else {
            Start-ScheduledTask -TaskName $okTaskName -ErrorAction Stop
            Log ('Triggered non-elevated OpenKneeboard task (' + $okTaskName + ').')
        }
    } catch { Log ('WARNING: OpenKneeboard task could not start: ' + $_.Exception.Message) }
}

# Keyboard bridge for the HOTAS buttons mapped to ' and v.
$keyCycle = Join-Path $base 'OKB-KeyCycle.ps1'
if (Test-Path -LiteralPath $keyCycle) {
    $existing = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object { $_.CommandLine -match 'OKB-KeyCycle.ps1' -and $_.ProcessId -ne $PID })
    if (-not $existing.Count) {
        Start-Process -FilePath $psExe -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-File',('"'+$keyCycle+'"')) -WindowStyle Hidden | Out-Null
        Log 'Started OpenKneeboard key cycler.'
    }
}

if (-not $NoGame) {
    $raxxla = Join-Path $base 'RaxxlaLauncher.ps1'
    & $raxxla -Account $Account -Mode $Mode -View VR -Instances 1 2>&1 | ForEach-Object { Log $_ }
}

if ($owned.Count) {
    $watcher = Join-Path $base 'CloseSidewinderWhenEliteExits.ps1'
    $a = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $watcher + '" -Pids "' + ($owned -join ',') + '"'
    Start-Process -FilePath $psExe -ArgumentList $a -WindowStyle Hidden | Out-Null
    Log ('Watcher for session pids: ' + ($owned -join ','))
}
Log 'DONE'

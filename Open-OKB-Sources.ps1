[CmdletBinding()]
param([switch]$NoDeskCam)

$ErrorActionPreference = 'Continue'
$logDir = Join-Path $PSScriptRoot 'logs'
[IO.Directory]::CreateDirectory($logDir) | Out-Null
$log = Join-Path $logDir ('okb-sources-' + (Get-Date -Format 'yyyyMMdd') + '.log')
function Log([string]$s) { Add-Content -LiteralPath $log -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + ' ' + $s) }

Log 'BEGIN OKB sources'

$firefox = @(
    'C:\Program Files\Mozilla Firefox\firefox.exe',
    'C:\Program Files (x86)\Mozilla Firefox\firefox.exe',
    (Join-Path $env:LOCALAPPDATA 'Mozilla Firefox\firefox.exe')
) | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
if ($firefox) {
    Start-Process -FilePath $firefox -ArgumentList '-new-window','https://inara.cz/' | Out-Null
    Log 'Opened Firefox: Inara'
} else { Log 'Firefox not found' }

$discord = @(
    (Join-Path $env:LOCALAPPDATA 'Discord\Discord.exe'),
    'C:\Program Files\Discord\Discord.exe'
) | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
if ($discord) {
    if (-not (Get-Process -Name Discord -ErrorAction SilentlyContinue)) {
        Start-Process -FilePath $discord -ArgumentList '--processStart','Discord.exe' | Out-Null
        Log 'Started Discord'
    } else { Log 'Discord already running' }
} else { Log 'Discord not found' }

if (-not $NoDeskCam) {
    $ffplayCmd = Get-Command ffplay -ErrorAction SilentlyContinue
    $ffplay = if ($ffplayCmd) { $ffplayCmd.Source } else { @(
        'C:\Program Files\ffmpeg\bin\ffplay.exe',
        (Join-Path $env:LOCALAPPDATA 'Programs\ffmpeg\bin\ffplay.exe')
    ) | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1 }
    if ($ffplay) {
        if (-not (Get-Process -Name ffplay -ErrorAction SilentlyContinue)) {
            $argsLine = '-f dshow -video_size 1920x1080 -framerate 30 -i video="REDACTED_WEBCAM" -vf hflip -noborder -x 640 -y 360 -window_title "Raxxla DeskCam"'
            Start-Process -FilePath $ffplay -ArgumentList $argsLine | Out-Null
            Log 'Started Raxxla DeskCam'
        } else { Log 'DeskCam already running' }
    } else { Log 'ffplay not found' }
}

Log 'Salty popout must be opened from EDMC manually.'
Log 'DONE'

[CmdletBinding()]
param(
    [string]$GameDir = '',
    [switch]$Apply,
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
$logDir = Join-Path $env:LOCALAPPDATA 'Raxxla\logs'
[IO.Directory]::CreateDirectory($logDir) | Out-Null
$log = Join-Path $logDir ('edhm2dmigoto-update-' + (Get-Date -Format 'yyyyMMdd') + '.log')
function Log([string]$s) { Add-Content -LiteralPath $log -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + ' ' + $s) }

if (-not $GameDir) {
    $steam = (Get-ItemProperty 'HKCU:\Software\Valve\Steam' -ErrorAction SilentlyContinue).SteamPath
    $candidates = @()
    if ($steam) { $candidates += (Join-Path $steam 'steamapps\common\Elite Dangerous\Products\elite-dangerous-odyssey-64') }
    $candidates += 'C:\Program Files (x86)\Steam\steamapps\common\Elite Dangerous\Products\elite-dangerous-odyssey-64'
    foreach ($d in (Get-PSDrive -PSProvider FileSystem -ErrorAction SilentlyContinue)) {
        $candidates += (Join-Path $d.Root 'SteamLibrary\steamapps\common\Elite Dangerous\Products\elite-dangerous-odyssey-64')
    }
    $GameDir = @($candidates | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1)[0]
}
if ($GameDir -and (Test-Path -LiteralPath (Join-Path $GameDir 'Products\elite-dangerous-odyssey-64'))) {
    $GameDir = Join-Path $GameDir 'Products\elite-dangerous-odyssey-64'
}
if (-not $GameDir) { throw 'Elite product directory not found. Pass -GameDir.' }

$target = Join-Path $GameDir 'd3d11_edhm.dll'
$headers = @{ 'User-Agent' = 'Raxxla-EDHM2DMigoto-Updater' }
$token = $env:GITHUB_TOKEN
if ($token) { $headers.Authorization = 'Bearer ' + $token }

try {
    Log 'BEGIN EDHM_2DMigoto update check'
    $release = Invoke-RestMethod -Uri 'https://api.github.com/repos/Fenris159/EDHM_2DMigoto/releases/latest' -Headers $headers -TimeoutSec 30
    $asset = @($release.assets | Where-Object { $_.name -eq 'd3d11_edhm.dll' } | Select-Object -First 1)
    if (-not $asset.Count) { throw 'Latest release has no d3d11_edhm.dll asset.' }
    $asset = $asset[0]
    $expected = ([string]$asset.digest -replace '^sha256:', '').ToUpperInvariant()
    if (-not $expected -or $expected.Length -ne 64) { throw 'Could not read upstream SHA256 digest.' }

    $localHash = if (Test-Path -LiteralPath $target) { (Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash.ToUpperInvariant() } else { '' }
    Log ('TAG=' + $release.tag_name)
    Log ('LOCAL=' + $localHash)
    Log ('LATEST=' + $expected)

    if ($localHash -eq $expected) { Log 'UP_TO_DATE'; return }

    Log ('UPDATE_AVAILABLE=' + $release.tag_name)
    if (-not $Apply) { Log ('DOWNLOAD=' + $asset.browser_download_url); return }

    $running = @(Get-Process EliteDangerous64, EDLaunch, MinEdLauncher -ErrorAction SilentlyContinue)
    if ($running.Count -and -not $Force) { throw 'Elite is running. Close it before updating EDHM.' }

    $tmp = Join-Path $env:TEMP ('edhm2dmigoto-' + $release.tag_name + '-' + [guid]::NewGuid().ToString('N'))
    [IO.Directory]::CreateDirectory($tmp) | Out-Null
    $download = Join-Path $tmp 'd3d11_edhm.dll'
    Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $download -Headers $headers -TimeoutSec 300
    $downloadedHash = (Get-FileHash -LiteralPath $download -Algorithm SHA256).Hash.ToUpperInvariant()
    if ($downloadedHash -ne $expected) { throw ('SHA256 mismatch: got ' + $downloadedHash + ', expected ' + $expected) }

    $backupDir = Join-Path $env:LOCALAPPDATA ('Raxxla\backups\edhm2dmigoto\' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
    [IO.Directory]::CreateDirectory($backupDir) | Out-Null
    if (Test-Path -LiteralPath $target) { Copy-Item -LiteralPath $target -Destination (Join-Path $backupDir 'd3d11_edhm.dll') -Force }
    Copy-Item -LiteralPath $download -Destination $target -Force
    Log ('UPDATED_TO=' + $release.tag_name)
    Log ('BACKUP=' + $backupDir)
    Log 'SUCCESS'
} catch { Log ('ERROR: ' + $_.Exception.Message); exit 1 }

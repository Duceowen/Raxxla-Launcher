[CmdletBinding()]
param(
    [string]$InstallDir = (Join-Path $env:LOCALAPPDATA 'EDHM-UI-V3'),
    [switch]$Apply,
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
$logDir = Join-Path $env:LOCALAPPDATA 'Raxxla\logs'
[IO.Directory]::CreateDirectory($logDir) | Out-Null
$log = Join-Path $logDir ('edhm-ui-update-' + (Get-Date -Format 'yyyyMMdd') + '.log')
function Log([string]$s) { Add-Content -LiteralPath $log -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + ' ' + $s) }

$headers = @{ 'User-Agent' = 'Raxxla-EDHMUI-Updater' }
$token = $env:GITHUB_TOKEN
if ($token) { $headers.Authorization = 'Bearer ' + $token }

function Get-LocalVersion([string]$Dir) {
    $exe = Join-Path $Dir 'EDHM-UI-V3.exe'
    if (-not (Test-Path -LiteralPath $exe)) { return '' }
    $v = (Get-Item -LiteralPath $exe).VersionInfo.ProductVersion
    if ($v) { return $v.Trim() }
    $vfile = Join-Path $Dir 'version'
    if (Test-Path -LiteralPath $vfile) { return (Get-Content -LiteralPath $vfile -TotalCount 1).Trim() }
    return ''
}

try {
    Log 'BEGIN EDHM UI update check'
    $local = Get-LocalVersion $InstallDir
    $release = Invoke-RestMethod -Uri 'https://api.github.com/repos/BlueMystical/EDHM_UI/releases/latest' -Headers $headers -TimeoutSec 30
    $tagVersion = ([string]$release.tag_name -replace '^v', '').Trim()
    $asset = @($release.assets | Where-Object { $_.name -eq 'edhm-ui-v3-windows-x64.exe' } | Select-Object -First 1)
    if (-not $asset.Count) { throw 'Latest release has no Windows x64 installer.' }
    $asset = $asset[0]
    $expected = ([string]$asset.digest -replace '^sha256:', '').ToUpperInvariant()
    if (-not $expected -or $expected.Length -ne 64) { throw 'Could not read upstream SHA256 digest.' }

    Log ('LOCAL=' + $local)
    Log ('LATEST=' + $tagVersion)
    if ($local -eq $tagVersion) { Log 'UP_TO_DATE'; return }

    Log ('UPDATE_AVAILABLE=' + $release.tag_name)
    Log ('DOWNLOAD=' + $asset.browser_download_url)
    if (-not $Apply) { return }

    $running = @(Get-Process -Name 'EDHM-UI-V3' -ErrorAction SilentlyContinue)
    if ($running.Count -and -not $Force) { throw 'EDHM UI is running. Close it before updating.' }

    $tmp = Join-Path $env:TEMP ('edhm-ui-' + $release.tag_name + '-' + [guid]::NewGuid().ToString('N'))
    [IO.Directory]::CreateDirectory($tmp) | Out-Null
    $installer = Join-Path $tmp 'edhm-ui-v3-windows-x64.exe'
    Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $installer -Headers $headers -TimeoutSec 600
    $downloadedHash = (Get-FileHash -LiteralPath $installer -Algorithm SHA256).Hash.ToUpperInvariant()
    if ($downloadedHash -ne $expected) { throw ('SHA256 mismatch: got ' + $downloadedHash + ', expected ' + $expected) }

    $backupDir = Join-Path $env:LOCALAPPDATA ('Raxxla\backups\edhm-ui\' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
    [IO.Directory]::CreateDirectory($backupDir) | Out-Null
    $exe = Join-Path $InstallDir 'EDHM-UI-V3.exe'
    if (Test-Path -LiteralPath $exe) { Copy-Item -LiteralPath $exe -Destination (Join-Path $backupDir 'EDHM-UI-V3.exe') -Force }
    $vfile = Join-Path $InstallDir 'version'
    if (Test-Path -LiteralPath $vfile) { Copy-Item -LiteralPath $vfile -Destination (Join-Path $backupDir 'version') -Force }

    $p = Start-Process -FilePath $installer -ArgumentList '--silent' -Wait -PassThru
    Log ('INSTALLER_EXIT=' + $p.ExitCode)
    $newVersion = Get-LocalVersion $InstallDir
    Log ('AFTER=' + $newVersion)
    if ($newVersion -ne $tagVersion) { throw ('Version still ' + $newVersion + ' after installer; expected ' + $tagVersion) }
    Log ('UPDATED_TO=' + $release.tag_name)
    Log ('BACKUP=' + $backupDir)
    Log 'SUCCESS'
} catch { Log ('ERROR: ' + $_.Exception.Message); exit 1 }

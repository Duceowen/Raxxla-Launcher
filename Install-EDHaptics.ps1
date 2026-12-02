[CmdletBinding()]
param(
    [string]$GameDir = ''
)

$ErrorActionPreference = 'Stop'
$log = Join-Path $env:LOCALAPPDATA 'EliteLaunch\logs\haptics-install.log'
[IO.Directory]::CreateDirectory((Split-Path -Parent $log)) | Out-Null
function Log([string]$message) {
    Add-Content -LiteralPath $log -Encoding UTF8 -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + ' ' + $message)
}
function Get-Sha256Hex([string]$path) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [IO.File]::ReadAllBytes($path)
        return ([BitConverter]::ToString($sha.ComputeHash($bytes)) -replace '-', '')
    } finally { $sha.Dispose() }
}

if (Get-Process EliteDangerous64 -ErrorAction SilentlyContinue) {
    $message = 'Elite is running. Close the game, then install EDHaptics again.'
    Log $message
    throw $message
}

if (-not $GameDir) {
    $configPath = Join-Path $PSScriptRoot 'RaxxlaConfig.json'
    if (Test-Path -LiteralPath $configPath) {
        $config = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json
        $GameDir = [string]$config.settings.game_dir
    }
}
if (-not $GameDir -or -not (Test-Path -LiteralPath $GameDir)) {
    $message = 'Game directory not found. Pass -GameDir with the Elite Dangerous game folder.'
    Log $message
    throw $message
}

$source = Join-Path $env:LOCALAPPDATA 'EliteLaunch\staging\ed-haptics-0.8.0-preview.1\payload'
if (-not (Test-Path -LiteralPath $source)) {
    $message = 'EDHaptics payload is missing from the staging folder; nothing was installed.'
    Log $message
    throw $message
}

$files = @('dinput8.dll', 'GameInputRedist.dll', 'GameInputRawInputProxy.exe', 'ed-onfoot-haptics.ini')
$existing = @($files | Where-Object { Test-Path -LiteralPath (Join-Path $GameDir $_) })
if ($existing.Count) {
    $message = 'EDHaptics is already installed; existing files were left untouched: ' + ($existing -join ', ')
    Log $message
    Write-Output $message
    return
}

foreach ($file in $files) {
    $from = Join-Path $source $file
    $to = Join-Path $GameDir $file
    if (-not (Test-Path -LiteralPath $from)) { throw ('Missing payload file: ' + $file) }
    Copy-Item -LiteralPath $from -Destination $to -Force
    Log ('copied ' + $file + ' sha256=' + (Get-Sha256Hex $to))
}
$files | Set-Content -LiteralPath (Join-Path $env:LOCALAPPDATA 'EliteLaunch\staging\haptics-installed-files.txt') -Encoding ASCII
$done = 'DONE: EDHaptics 0.8.0-preview.1 installed to ' + $GameDir
Log $done
Write-Output $done

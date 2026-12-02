[CmdletBinding()]
param(
    [string]$InstallDir = (Join-Path $env:LOCALAPPDATA 'Raxxla-Full')
)

$ErrorActionPreference = 'Stop'
$setup = Join-Path $PSScriptRoot 'Setup-Raxxla.ps1'
if (-not (Test-Path -LiteralPath $setup)) { throw 'Setup-Raxxla.ps1 was not found next to Create-Shortcuts.ps1.' }
& $setup -InstallDir $InstallDir -ShortcutsOnly

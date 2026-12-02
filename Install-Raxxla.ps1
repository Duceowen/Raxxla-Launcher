[CmdletBinding()]
param([switch]$NoDesktopShortcut)

$ErrorActionPreference = 'Stop'
$source = $PSScriptRoot
$target = Join-Path $env:LOCALAPPDATA 'Raxxla'
[IO.Directory]::CreateDirectory($target) | Out-Null
[IO.Directory]::CreateDirectory((Join-Path $target 'logs')) | Out-Null
[IO.Directory]::CreateDirectory((Join-Path $target 'tools')) | Out-Null

Copy-Item -LiteralPath (Join-Path $source 'Raxxla.ps1') -Destination (Join-Path $target 'Raxxla.ps1') -Force
Copy-Item -LiteralPath (Join-Path $source 'README.md') -Destination (Join-Path $target 'README.md') -Force -ErrorAction SilentlyContinue
Get-ChildItem -LiteralPath (Join-Path $source 'tools') -File -ErrorAction SilentlyContinue | ForEach-Object {
    Copy-Item -LiteralPath $_.FullName -Destination (Join-Path $target 'tools') -Force
}

Write-Host ('Installed to ' + $target)

if (-not $NoDesktopShortcut) {
    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $link = Join-Path ([Environment]::GetFolderPath('Desktop')) 'Raxxla.lnk'
    $w = New-Object -ComObject WScript.Shell
    $s = $w.CreateShortcut($link)
    $s.TargetPath = $ps
    $s.Arguments = '-NoProfile -ExecutionPolicy Bypass -File "' + (Join-Path $target 'Raxxla.ps1') + '"'
    $s.WorkingDirectory = $target
    $s.Description = 'Raxxla Launcher'
    $s.Save()
    Write-Host ('Shortcut: ' + $link)
}

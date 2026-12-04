$ErrorActionPreference = 'SilentlyContinue'
$exe = 'C:\Program Files\OpenKneeboard\bin\OpenKneeboardApp.exe'
$existing = @(Get-Process -Name 'OpenKneeboardApp' -ErrorAction SilentlyContinue)
if ($existing.Count -gt 0) { exit 0 }
Start-Process -FilePath $exe | Out-Null

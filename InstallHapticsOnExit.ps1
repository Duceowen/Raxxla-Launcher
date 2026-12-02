$log="$env:LOCALAPPDATA\EliteLaunch\logs\haptics-install.log"
New-Item -ItemType Directory -Force (Split-Path $log) | Out-Null
function L($t){ "$(Get-Date -f 'yyyy-MM-dd HH:mm:ss') $t" | Add-Content $log }
$g='D:\SteamLibrary\steamapps\common\Elite Dangerous\Products\elite-dangerous-odyssey-64'
$src="$env:LOCALAPPDATA\EliteLaunch\staging\ed-haptics-0.8.0-preview.1\payload"
L "waiting for Elite to close"
while(Get-Process EliteDangerous64 -ea 0){ Start-Sleep 5 }
Start-Sleep 10
if(Get-Process EliteDangerous64 -ea 0){ L "Elite restarted, aborting"; exit }
$files='dinput8.dll','GameInputRedist.dll','GameInputRawInputProxy.exe','ed-onfoot-haptics.ini'
$exist=$files | ? { Test-Path "$g\$_" }
if($exist){ L "ABORT: already present: $exist"; exit }
foreach($f in $files){ Copy-Item "$src\$f" "$g\$f"; L "copied $f $((Get-FileHash "$g\$f").Hash)" }
$files | Set-Content "$env:LOCALAPPDATA\EliteLaunch\staging\haptics-installed-files.txt"
L "DONE haptics 0.8.0-preview.1 installed"

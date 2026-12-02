# Runs every time min-ed-launcher starts the game (desktop shortcut, Steam, or Steam Link in the headset).
# Starts TARGET, EDMC and OBS if they aren't already running, then spawns a hidden watcher
# that closes OBS (only if started here) and EDMC once the game has exited and clips have saved.
$ErrorActionPreference='Continue'
$base=$PSScriptRoot
$config=Get-Content -LiteralPath (Join-Path $base 'config.json') -Raw | ConvertFrom-Json
$logDir=Join-Path $base 'logs'
[IO.Directory]::CreateDirectory($logDir)|Out-Null
$log=Join-Path $logDir ('launch-'+(Get-Date -Format 'yyyyMMdd')+'.log')
$script:log=$log
function Log([string]$s){try{Add-Content -LiteralPath $script:log -Encoding UTF8 -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss zzz')+' Prep: '+$s)}catch{}}
$psExe=Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$vr=[bool](Get-Process vrserver,vrmonitor -ErrorAction SilentlyContinue)
Log ('Game start hook from min-ed-launcher. SteamVR running: '+$vr)

# Per-mode graphics profile FIRST: min-ed-launcher starts the game right after starting this script
# (gameStartDelay in min-ed-launcher\settings.json gives this a head start). Refuses if the game is already running.
try{
    $gfx=& (Join-Path $base 'Set-EliteGraphicsProfile.ps1') -Mode auto -Caller 'Prep'
    if($gfx){Log ('Graphics profile step: '+$gfx.Status+' ('+$gfx.Mode+')')}
}catch{Log ('WARNING: graphics profile step failed: '+$_.Exception.Message)}

# TARGET
try{
    if(-not (Get-Process TARGETGUI -ErrorAction SilentlyContinue)){
        Log ('Starting TARGET profile: '+$config.TargetProfile)
        Start-Process -FilePath $config.TargetGui -ArgumentList ('-r "'+$config.TargetProfile+'"') -WorkingDirectory $config.TargetWorkingDirectory
    }else{Log 'TARGET already running.'}
}catch{Log ('WARNING: TARGET start failed: '+$_.Exception.Message)}

# Standalone mode stays off until Desktop+ is proven as the VR overlay path.
# $enableModernOverlayStandaloneForVr defaults to false so VR does not auto-enable the fullscreen click-through window.
$enableModernOverlayStandaloneForVr=$true
try{
    . (Join-Path $base 'Set-ModernOverlayStandalone.ps1')
    Set-ModernOverlayStandalone -Enabled ($enableModernOverlayStandaloneForVr -and $vr) -Logger { param($s) Log $s }
}catch{Log ('WARNING: could not set Modern Overlay standalone_mode: '+$_.Exception.Message)}

# EDMC
try{
    $edmcExe='C:\Program Files (x86)\EDMarketConnector\EDMarketConnector.exe'
    if(-not (Get-Process EDMarketConnector -ErrorAction SilentlyContinue)){
        if(Test-Path -LiteralPath $edmcExe){Log 'Starting EDMC.'; Start-Process -FilePath $edmcExe -WorkingDirectory (Split-Path $edmcExe)}
        else{Log ('WARNING: EDMC not found at '+$edmcExe)}
    }else{Log 'EDMC already running.'}
}catch{Log ('WARNING: EDMC start failed: '+$_.Exception.Message)}

# OBS
$obsPid=0
try{
    $obsExe='C:\Program Files (x86)\Steam\steamapps\common\OBS Studio\bin\64bit\obs64.exe'
    if(Get-Process obs64 -ErrorAction SilentlyContinue){Log 'OBS already running; leaving it as is.'}
    elseif(Test-Path -LiteralPath $obsExe){
        try{ $ui=Join-Path $env:APPDATA 'obs-studio\user.ini'; if(Test-Path -LiteralPath $ui){ $t=Get-Content -LiteralPath $ui -Raw; if($t -match 'ConfirmOnExit=true'){ Set-Content -LiteralPath $ui -Value ($t -replace 'ConfirmOnExit=true','ConfirmOnExit=false') -NoNewline -Encoding UTF8; Log 'Turned off OBS ConfirmOnExit.' } } }catch{ Log ('WARNING: could not update OBS ConfirmOnExit: '+$_.Exception.Message) }
        try{ $wsj=Join-Path $env:APPDATA 'obs-studio\plugin_config\obs-websocket\config.json'; $toml=Join-Path $env:LOCALAPPDATA 'EDMarketConnector\config.toml'; if((Test-Path -LiteralPath $wsj) -and (Test-Path -LiteralPath $toml)){ $pl=(Get-Content -LiteralPath $toml | Where-Object { $_ -match 'edmc_pvp_bot\.obs\.password|obs\.password' } | Select-Object -First 1); if($pl -and $pl -match '=\s*"(.+)"'){ $want=$Matches[1]; $ws=Get-Content -LiteralPath $wsj -Raw | ConvertFrom-Json; if($ws.server_password -cne $want){ Copy-Item -LiteralPath $wsj -Destination ($wsj+'.prev') -Force; $ws.server_password=$want; [IO.File]::WriteAllText($wsj,($ws | ConvertTo-Json -Depth 5),(New-Object Text.UTF8Encoding($false))); Log 'Synced OBS WebSocket password to the PvP Bot setting.' } } } }catch{ Log ('WARNING: OBS WebSocket password sync failed: '+$_.Exception.Message) }
        if($vr){ $obsProfile='Elite VR 16x9'; $obsColl='Elite VR' }else{ $obsProfile='Untitled'; $obsColl='Untitled' }
        Log ('Starting OBS with replay buffer. Profile: '+$obsProfile+', scenes: '+$obsColl)
        $p=Start-Process -FilePath $obsExe -ArgumentList '--startreplaybuffer','--minimize-to-tray','--disable-shutdown-check','--profile',('"'+$obsProfile+'"'),'--collection',('"'+$obsColl+'"') -WorkingDirectory (Split-Path $obsExe) -PassThru
        if($p){
            $obsPid=$p.Id
            Log ('Started OBS pid='+$obsPid)
            try{
                $p.Refresh()
                $owned=@{pid=$p.Id; processName='obs64'; startTicks=$p.StartTime.Ticks; startTime=$p.StartTime.ToString('o'); source='prep'}
                [IO.File]::WriteAllText((Join-Path $base 'obs-owned.json'),($owned|ConvertTo-Json),(New-Object Text.UTF8Encoding($false)))
                Log ('Wrote obs-owned.json for pid='+$obsPid)
            }catch{Log ('WARNING: could not write obs-owned.json: '+$_.Exception.Message)}
        }
    }else{Log ('WARNING: OBS not found at '+$obsExe)}
}catch{Log ('WARNING: OBS start failed: '+$_.Exception.Message)}

# Watcher: closes OBS (if started here) and EDMC after the game exits. Only one watcher ever handles EDMC.
try{
    $watcherPath=Join-Path $base 'CloseObsWhenEliteExits.ps1'
    $a='-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "'+$watcherPath+'" -ObsPid '+$obsPid+' -CloseEdmc'
    Start-Process -FilePath $psExe -ArgumentList $a -WindowStyle Hidden | Out-Null
    Log 'Spawned hidden close watcher.'
}catch{Log ('WARNING: watcher spawn failed: '+$_.Exception.Message)}

# Memory watcher start removed 2026-11-15 so it does not run during play. EliteMemWatch.ps1 is still in this folder if needed later.

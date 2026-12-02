[CmdletBinding()]
param(
    [int]$ObsPid=0,
    [switch]$CloseEdmc,
    [int]$EdmcGraceSec=45,
    [string]$ExpectedProcessName='obs64',
    [string]$GameProcess='EliteDangerous64',
    [string]$LauncherProcesses='EDLaunch,MinEdLauncher',
    [int]$GameAppearTimeoutSec=180,
    [int]$GameGoneSec=15,
    [int]$PostExitWaitSec=10,
    [int]$FfmpegWaitSec=60,
    [int]$GracefulCloseSec=20,
    [string]$FfmpegProcess='ffmpeg',
    [switch]$DotSourceOnly
)
$ErrorActionPreference='Stop'
$base=$PSScriptRoot
if([string]::IsNullOrWhiteSpace($base)){ $base=Split-Path -Parent $MyInvocation.MyCommand.Path }
$logDir=Join-Path $base 'logs'
[IO.Directory]::CreateDirectory($logDir)|Out-Null
$script:OwnedObsStatePath=Join-Path $base 'obs-owned.json'
function Log([string]$s){
    try{
        $log=Join-Path $logDir ('launch-'+(Get-Date -Format 'yyyyMMdd')+'.log')
        Add-Content -LiteralPath $log -Encoding UTF8 -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss zzz')+' Session-close: '+$s)
    }catch{}
}
function Get-AliveProcess([int]$processId,$startTime,[string]$name){
    $p=Get-Process -Id $processId -ErrorAction SilentlyContinue
    if($null -eq $p){return $null}
    if($p.ProcessName -ne $name){return $null}
    if($p.StartTime -ne $startTime){return $null}
    return $p
}
function Get-NamedProcesses([string[]]$names){
    $clean=@($names | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | ForEach-Object { $_.Trim() })
    if(-not $clean.Count){return @()}
    return @(Get-Process -Name $clean -ErrorAction SilentlyContinue)
}
function Get-VisibleWindowTitles([int]$processId){
    # Do not use Add-Type: hidden watchers failed to compile/load a temp DLL under %TEMP%.
    # Process.MainWindowTitle is enough to detect a leftover ConfirmOnExit-style dialog.
    $titles=@()
    try{
        $p=Get-Process -Id $processId -ErrorAction SilentlyContinue
        if($p -and $p.MainWindowHandle -ne [IntPtr]::Zero -and -not [string]::IsNullOrWhiteSpace($p.MainWindowTitle)){
            $titles+=[string]$p.MainWindowTitle
        }
    }catch{Log ('Window title check failed: '+$_.Exception.Message)}
    return @($titles)
}
function Initialize-UiaAssemblies{
    if($script:UiaReady){return $true}
    if($script:UiaFailed){return $false}
    try{
        $token='31bf3856ad364e35'
        [void][Reflection.Assembly]::Load("UIAutomationClient, Version=4.0.0.0, Culture=neutral, PublicKeyToken=$token")
        [void][Reflection.Assembly]::Load("UIAutomationTypes, Version=4.0.0.0, Culture=neutral, PublicKeyToken=$token")
        $script:UiaReady=$true
        return $true
    }catch{
        $script:UiaFailed=$true
        Log ('UI Automation load failed: '+$_.Exception.Message)
        return $false
    }
}
function Get-ProcessTopLevelWindows([int]$processId,[switch]$IncludeOffscreen){
    $result=@()
    if(-not (Initialize-UiaAssemblies)){return $result}
    try{
        $root=[System.Windows.Automation.AutomationElement]::RootElement
        $cond=New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ProcessIdProperty,$processId)
        $found=$root.FindAll([System.Windows.Automation.TreeScope]::Children,$cond)
        foreach($el in $found){
            $name=''
            $offscreen=$false
            try{$name=[string]$el.Current.Name}catch{}
            try{$offscreen=[bool]$el.Current.IsOffscreen}catch{}
            if(-not $IncludeOffscreen -and $offscreen){continue}
            $result+=[pscustomobject]@{
                Name=$name
                IsOffscreen=$offscreen
                Element=$el
            }
        }
    }catch{Log ('Window enumeration failed for pid '+$processId+': '+$_.Exception.Message)}
    return @($result)
}
function Format-ProcessWindowList([int]$processId){
    $wins=@(Get-ProcessTopLevelWindows $processId -IncludeOffscreen)
    if(-not $wins.Count){return '(no top-level windows enumerated)'}
    $parts=@()
    foreach($w in $wins){
        $t=if([string]::IsNullOrWhiteSpace($w.Name)){'(untitled)'}else{[string]$w.Name}
        if($w.IsOffscreen){ $t=$t+' [offscreen]' }
        $parts+=$t
    }
    return ($parts -join '; ')
}
function Close-ProcessTopLevelWindows([int]$processId,[string[]]$ExcludeTitles){
    $closed=@()
    $wins=@(Get-ProcessTopLevelWindows $processId)
    if(-not $wins.Count){return $closed}
    $exclude=@()
    if($ExcludeTitles){ $exclude=@($ExcludeTitles | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | ForEach-Object { $_.Trim() }) }
    foreach($w in $wins){
        $title=if($null -eq $w.Name){''}else{[string]$w.Name}
        $trimmed=$title.Trim()
        $skip=$false
        foreach($x in $exclude){
            if([string]::Equals($trimmed,$x,[StringComparison]::OrdinalIgnoreCase)){ $skip=$true; break }
        }
        if($skip){continue}
        $label=if([string]::IsNullOrWhiteSpace($trimmed)){'(untitled)'}else{$trimmed}
        try{
            $pattern=$null
            $ok=$w.Element.TryGetCurrentPattern([System.Windows.Automation.WindowPattern]::Pattern,[ref]$pattern)
            if($ok -and $pattern){
                $pattern.Close()
                $closed+=$label
                Log ('Closed plugin/top-level window on pid '+$processId+': '+$label)
            }else{
                Log ('Window on pid '+$processId+' has no WindowPattern; leaving it: '+$label)
            }
        }catch{Log ('Failed to close window on pid '+$processId+' ('+$label+'): '+$_.Exception.Message)}
    }
    return @($closed)
}
function Read-OwnedObsState{
    if(-not (Test-Path -LiteralPath $script:OwnedObsStatePath)){return $null}
    try{ return (Get-Content -LiteralPath $script:OwnedObsStatePath -Raw | ConvertFrom-Json) }
    catch{ Log ('WARNING: could not read obs-owned.json: '+$_.Exception.Message); return $null }
}
function Clear-OwnedObsState([int]$processId){
    $st=Read-OwnedObsState
    if($null -eq $st){return}
    try{
        if([int]$st.pid -eq $processId){
            Remove-Item -LiteralPath $script:OwnedObsStatePath -Force
            Log ('Cleared obs-owned.json for pid='+$processId)
        }
    }catch{Log ('WARNING: could not clear obs-owned.json: '+$_.Exception.Message)}
}
function Test-OwnedObsMatches($state,[string]$name){
    if($null -eq $state -or -not $state.pid){return $null}
    $p=Get-Process -Id ([int]$state.pid) -ErrorAction SilentlyContinue
    if($null -eq $p){return $null}
    if($p.ProcessName -ne $name){return $null}
    if($state.PSObject.Properties['startTicks'] -and $state.startTicks){
        if([int64]$p.StartTime.Ticks -ne [int64]$state.startTicks){return $null}
    }elseif($state.PSObject.Properties['startTime'] -and $state.startTime){
        $want=[datetime]::Parse($state.startTime, $null, [Globalization.DateTimeStyles]::RoundtripKind)
        if($p.StartTime -ne $want){return $null}
    }else{return $null}
    return $p
}
function Invoke-TaskKill([int]$processId,[switch]$Force){
    $exe=Join-Path $env:SystemRoot 'System32\taskkill.exe'
    $argList=@()
    if($Force){ $argList+='/F' }
    $argList+='/PID'
    $argList+=[string]$processId
    $out=$null
    $code=-1
    try{
        $out=& $exe @argList 2>&1
        $code=$LASTEXITCODE
    }catch{
        $out=$_.Exception.Message
        $code=-1
    }
    $label=if($Force){'taskkill /F'}else{'taskkill'}
    Log ($label+': exit='+$code+' output='+((($out)|Out-String).Trim()))
    return $code
}
function Test-ObsStillOurs([int]$processId,$startTime,[string]$name){
    return $null -ne (Get-AliveProcess $processId $startTime $name)
}
function Close-WatchedObs([int]$processId,$startTime,[string]$name,[int]$graceSec){
    if(-not (Test-ObsStillOurs $processId $startTime $name)){
        Log ('OBS pid '+$processId+' already exited before close.')
        Clear-OwnedObsState $processId
        return 'already-exited'
    }
    $proc=Get-AliveProcess $processId $startTime $name
    if($proc){
        try{
            $cmw=$proc.CloseMainWindow()
            Log ('CloseMainWindow for OBS pid '+$processId+' returned '+$cmw)
        }catch{Log ('CloseMainWindow failed: '+$_.Exception.Message)}
    }
    Log ('Sending graceful WM_CLOSE to OBS pid '+$processId+' (taskkill without /F).')
    Invoke-TaskKill $processId | Out-Null
    $sentSecond=$false
    $deadline=(Get-Date).AddSeconds($graceSec)
    while((Get-Date) -lt $deadline){
        Start-Sleep -Seconds 1
        if(-not (Test-ObsStillOurs $processId $startTime $name)){
            Log 'OBS exited after graceful close.'
            Clear-OwnedObsState $processId
            return 'graceful'
        }
        $wins=@(Get-VisibleWindowTitles $processId)
        if(-not $sentSecond -and $wins.Count -eq 0){
            Log 'OBS still running with no visible main window; sending a second WM_CLOSE (tray close).'
            Invoke-TaskKill $processId | Out-Null
            $sentSecond=$true
        }
    }
    if(-not (Test-ObsStillOurs $processId $startTime $name)){
        Log 'OBS exited after graceful close.'
        Clear-OwnedObsState $processId
        return 'graceful'
    }
    $wins=@(Get-VisibleWindowTitles $processId)
    if($wins.Count -gt 0){
        Log ('OBS still running with visible window(s); not force-killing (possible ConfirmOnExit dialog): '+($wins -join '; '))
        return 'confirm-or-visible'
    }
    Log 'OBS still running with no visible windows after graceful wait; force-killing as last resort.'
    Invoke-TaskKill $processId -Force | Out-Null
    Start-Sleep -Seconds 2
    if(Test-ObsStillOurs $processId $startTime $name){
        Log 'WARNING: OBS still running after force kill.'
        return 'force-failed'
    }
    Log 'OBS exited after force kill.'
    Clear-OwnedObsState $processId
    return 'forced'
}

function Close-EdmcOnce([System.Diagnostics.Process]$p){
    $closed=@(Close-ProcessTopLevelWindows $p.Id -ExcludeTitles @('E:D Market Connector'))
    if($closed.Count){
        Log ('Closed '+$closed.Count+' EDMC plugin window(s) on pid '+$p.Id+': '+($closed -join '; '))
    }else{
        Log ('No visible EDMC plugin windows to close on pid '+$p.Id+'.')
    }
    Start-Sleep -Seconds 2
    $alive=Get-Process -Id $p.Id -ErrorAction SilentlyContinue
    if($null -eq $alive){return}
    try{
        $cmw=$alive.CloseMainWindow()
        Log ('CloseMainWindow for EDMC pid '+$p.Id+' returned '+$cmw)
    }catch{Log ('CloseMainWindow for EDMC pid '+$p.Id+' failed: '+$_.Exception.Message)}
    Log ('Sending graceful close to EDMC pid '+$p.Id+' (taskkill without /F).')
    Invoke-TaskKill $p.Id | Out-Null
}
function Wait-EdmcExit([int]$seconds){
    $dl=(Get-Date).AddSeconds($seconds)
    while((Get-Date) -lt $dl){
        Start-Sleep -Seconds 1
        if(-not (Get-Process EDMarketConnector -ErrorAction SilentlyContinue)){return $true}
    }
    return -not [bool](Get-Process EDMarketConnector -ErrorAction SilentlyContinue)
}
function Close-Edmc([int]$graceSec){
    # $graceSec kept for caller compatibility. Close now uses a 20s wait, one retry, then up to 30s more.
    $e=@(Get-Process EDMarketConnector -ErrorAction SilentlyContinue)
    if(-not $e.Count){Log 'EDMC not running; nothing to close.'; return}
    foreach($p in $e){
        Log ('Closing EDMC plugin windows first for pid '+$p.Id+'.')
        Close-EdmcOnce $p
    }
    if(Wait-EdmcExit 20){Log 'EDMC exited cleanly.'; return}
    Log 'EDMC still running after 20s; retrying plugin-window close and main-window close once.'
    $e=@(Get-Process EDMarketConnector -ErrorAction SilentlyContinue)
    foreach($p in $e){ Close-EdmcOnce $p }
    if(Wait-EdmcExit 30){Log 'EDMC exited cleanly.'; return}
    $left=@(Get-Process EDMarketConnector -ErrorAction SilentlyContinue)
    $detail=($left | ForEach-Object { 'pid '+$_.Id+': '+(Format-ProcessWindowList $_.Id) }) -join ' | '
    Log ('WARNING: EDMC still running after graceful close; leaving it open (never force-killed, so plugin data stays safe). Still open: '+$detail)
}
function Test-KeepWatching{
    if($script:haveObs -and -not (Test-ObsStillOurs $ObsPid $script:obsStart $ExpectedProcessName)){
        $script:haveObs=$false
        Log 'OBS exited on its own.'
        Clear-OwnedObsState $ObsPid
    }
    return ($script:haveObs -or $script:CloseEdmc -or $script:SaveGfx)
}
function Get-ObservedVrMode{
    if(($script:VrSamples+$script:FlatSamples) -eq 0){return 'unknown'}
    if($script:FlatSamples -eq 0){return 'vr'}
    if($script:VrSamples -eq 0){return 'flat'}
    return 'mixed'
}
function Invoke-GfxSaveBack{
    # Copy the live graphics files back into the profile named in gfx-active.json (Set-EliteGraphicsProfile.ps1 -SaveBack).
    if(-not $script:SaveGfx){return}
    $script:SaveGfx=$false
    $observed=Get-ObservedVrMode
    try{
        $gr=& $script:GfxScript -SaveBack -ObservedMode $observed -Caller 'Session-close'
        $st=if($gr){[string]$gr.Status}else{'(no result)'}
        Log ('Graphics save-back result: '+$st+' (SteamVR while game ran: '+$observed+'; samples vr='+$script:VrSamples+' flat='+$script:FlatSamples+')')
    }catch{Log ('WARNING: graphics save-back failed: '+$_.Exception.Message)}
}

if($DotSourceOnly){ return }

$launcherNames=@($LauncherProcesses -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
$script:haveObs=($ObsPid -gt 0)
$script:obsStart=$null
$script:CloseEdmc=[bool]$CloseEdmc
$edmcMutex=$null
if($script:CloseEdmc){
    $created=$false
    $edmcMutex=New-Object System.Threading.Mutex($true,'Local\EliteLaunchEdmcCloseWatcher',[ref]$created)
    if(-not $created){Log 'Another watcher already handles closing EDMC; this one will not.'; $script:CloseEdmc=$false; $edmcMutex.Dispose(); $edmcMutex=$null}
}
# Graphics save-back: only one watcher saves the live graphics files back into the active profile after the game exits.
$script:SaveGfx=$false
$script:VrSamples=0
$script:FlatSamples=0
$script:GfxScript=Join-Path $base 'Set-EliteGraphicsProfile.ps1'
$gfxMutex=$null
try{
    $gfxActivePath=Join-Path $base 'gfx-active.json'
    if((Test-Path -LiteralPath $script:GfxScript) -and (Test-Path -LiteralPath $gfxActivePath)){
        $gfxActive=Get-Content -LiteralPath $gfxActivePath -Raw | ConvertFrom-Json
        if(([string]$gfxActive.mode -in @('vr','flat')) -and [string]$gfxActive.state -eq 'applied'){
            $gfxCreated=$false
            $gfxMutex=New-Object System.Threading.Mutex($true,'Local\EliteLaunchGfxSaveBackWatcher',[ref]$gfxCreated)
            if($gfxCreated){$script:SaveGfx=$true}
            else{Log 'Another watcher already handles graphics save-back; this one will not.'; $gfxMutex.Dispose(); $gfxMutex=$null}
        }
    }
}catch{Log ('WARNING: graphics save-back setup failed: '+$_.Exception.Message)}

try{
    if($script:haveObs){
        $obs=Get-Process -Id $ObsPid -ErrorAction SilentlyContinue
        if($null -eq $obs){Log ('OBS pid '+$ObsPid+' not running at watcher start.'); $script:haveObs=$false}
        elseif($obs.ProcessName -ne $ExpectedProcessName){Log ('Refusing to watch pid '+$ObsPid+' named '+$obs.ProcessName+' (expected '+$ExpectedProcessName+').'); $script:haveObs=$false}
        else{$script:obsStart=$obs.StartTime; Log ('Watching OBS pid='+$ObsPid+' start='+$script:obsStart.ToString('yyyy-MM-dd HH:mm:ss'))}
    }
    if(-not $script:haveObs){
        $owned=Read-OwnedObsState
        $matched=Test-OwnedObsMatches $owned $ExpectedProcessName
        if($matched){
            $ObsPid=[int]$owned.pid
            $script:haveObs=$true
            $script:obsStart=$matched.StartTime
            Log ('Loaded leftover OBS from obs-owned.json: pid='+$ObsPid+' start='+$script:obsStart.ToString('yyyy-MM-dd HH:mm:ss'))
        }elseif($owned -and $owned.pid){
            Log ('obs-owned.json pid '+$owned.pid+' is not a matching running '+$ExpectedProcessName+'; leaving it alone.')
        }
    }
    if(-not ($script:haveObs -or $script:CloseEdmc -or $script:SaveGfx)){Log 'Nothing to watch; exiting.'; exit 0}
    Log ('Watcher started: closeObs='+$script:haveObs+' closeEdmc='+$script:CloseEdmc+' saveGfx='+$script:SaveGfx+' game='+$GameProcess)

    :session while($true){
        $appearDeadline=(Get-Date).AddSeconds($GameAppearTimeoutSec)
        $sawGame=$false
        while((Get-Date) -lt $appearDeadline){
            if(-not (Test-KeepWatching)){Log 'Nothing left to watch; watcher done.'; exit 0}
            if(Get-NamedProcesses @($GameProcess)){$sawGame=$true;break}
            Start-Sleep -Seconds 1
        }
        if(-not $sawGame){Log ('Game process '+$GameProcess+' did not appear within '+$GameAppearTimeoutSec+'s; leaving everything running.'); exit 0}
        Log ('Game process '+$GameProcess+' observed; waiting until it has been gone for '+$GameGoneSec+'s.')

        $goneStart=$null
        while($true){
            if(-not (Test-KeepWatching)){Log 'Nothing left to watch; watcher done.'; exit 0}
            $gameOn=[bool](Get-NamedProcesses @($GameProcess))
            if($gameOn){
                if($null -ne $goneStart){Log ('Game relaunch detected; resetting '+$GameGoneSec+'s exit timer.'); $script:VrSamples=0; $script:FlatSamples=0}
                $goneStart=$null
                if(Get-Process vrserver,vrmonitor -ErrorAction SilentlyContinue){$script:VrSamples++}else{$script:FlatSamples++}
            }else{
                if($null -eq $goneStart){$goneStart=Get-Date}
                elseif(((Get-Date)-$goneStart).TotalSeconds -ge $GameGoneSec){break}
            }
            Start-Sleep -Seconds 1
        }
        Log ('Game gone for '+$GameGoneSec+'s. Waiting '+$PostExitWaitSec+'s for an in-progress replay save to finish.')
        Start-Sleep -Seconds $PostExitWaitSec
        $ffDeadline=(Get-Date).AddSeconds($FfmpegWaitSec)
        while((Get-Date) -lt $ffDeadline){
            $ff=@(Get-NamedProcesses @($FfmpegProcess))
            if(-not $ff.Count){break}
            Log ('ffmpeg still running (pid '+(($ff.Id)-join ',')+'); delaying close.')
            Start-Sleep -Seconds 2
        }
        if(Get-NamedProcesses @($FfmpegProcess)){Log ('WARNING: ffmpeg still running after '+$FfmpegWaitSec+'s; closing anyway.')}
        if(Get-NamedProcesses @($GameProcess)){Log 'Game came back during the post-exit wait; not closing yet.'; $script:VrSamples=0; $script:FlatSamples=0; continue session}
        Invoke-GfxSaveBack

        if($script:haveObs -and (Test-KeepWatching) -and $script:haveObs){
            $result=Close-WatchedObs $ObsPid $script:obsStart $ExpectedProcessName $GracefulCloseSec
            Log ('OBS close result: '+$result)
        }
        if($script:CloseEdmc){Close-Edmc $EdmcGraceSec}
        exit 0
    }
}catch{
    Log ('ERROR: '+$_.Exception.Message)
    exit 1
}finally{
    if($edmcMutex){ try{ $edmcMutex.Dispose() }catch{} }
    if($gfxMutex){ try{ $gfxMutex.Dispose() }catch{} }
}


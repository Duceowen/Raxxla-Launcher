# Per-mode Elite Dangerous graphics profiles (VR vs flat).
#
# Apply (default): run BEFORE the game starts. Copies the chosen profile's files from
#   %LOCALAPPDATA%\EliteLaunch\gfx-profiles\<vr|flat> into the game's Options\Graphics folder.
#   -Mode auto picks vr when SteamVR (vrserver or vrmonitor) is running, flat otherwise
#   (same rule as Set-ModernOverlayStandalone in EliteLaunch.ps1 / EliteSessionPrep.ps1).
#   Live files are backed up to backups\gfx\<timestamp> first (last 10 kept), and the applied
#   mode is recorded in gfx-active.json.
# SaveBack (-SaveBack): run AFTER the game exits (CloseObsWhenEliteExits.ps1 does this). Copies
#   the live files back into the profile named in gfx-active.json so in-game tweaks stick to
#   that mode. Previous profile files go to backups\gfx-saveback\<timestamp> (last 10 kept).
#
# Never touches anything while EliteDangerous64.exe is running. No Add-Type.
# Examples:
#   & .\Set-EliteGraphicsProfile.ps1                    # auto apply
#   & .\Set-EliteGraphicsProfile.ps1 -Mode flat -DryRun # show what would happen, change nothing
#   & .\Set-EliteGraphicsProfile.ps1 -SaveBack -ObservedMode vr
[CmdletBinding()]
param(
    [ValidateSet('auto','vr','flat')][string]$Mode='auto',
    [switch]$SaveBack,
    # What the exit watcher saw while the game ran: vr = SteamVR the whole time, flat = never, mixed, unknown.
    [ValidateSet('unknown','vr','flat','mixed')][string]$ObservedMode='unknown',
    [switch]$DryRun,
    [string]$Caller='manual',
    # Testing only: sandbox folder with Graphics\ and gfx-profiles\ inside; real files and the real game check are not used.
    [string]$TestRoot
)
$ErrorActionPreference='Stop'
$base=$PSScriptRoot
if([string]::IsNullOrWhiteSpace($base)){ $base=Split-Path -Parent $MyInvocation.MyCommand.Path }
$logDir=Join-Path $base 'logs'
[IO.Directory]::CreateDirectory($logDir)|Out-Null
$gfxFiles=@('Custom.4.4.fxcfg','Settings.xml','DisplaySettings.xml')
$graphicsDir=Join-Path $env:LOCALAPPDATA 'Frontier Developments\Elite Dangerous\Options\Graphics'
$profileRoot=Join-Path $base 'gfx-profiles'
$activePath=Join-Path $base 'gfx-active.json'
$applyBackupRoot=Join-Path $base 'backups\gfx'
$saveBackupRoot=Join-Path $base 'backups\gfx-saveback'
$keepBackups=10
$gameProcessName='EliteDangerous64'
if($TestRoot){
    $base=$TestRoot; $logDir=Join-Path $TestRoot 'logs'; [IO.Directory]::CreateDirectory($logDir)|Out-Null
    $graphicsDir=Join-Path $TestRoot 'Graphics'; $profileRoot=Join-Path $TestRoot 'gfx-profiles'; $activePath=Join-Path $TestRoot 'gfx-active.json'
    $applyBackupRoot=Join-Path $TestRoot 'backups\gfx'; $saveBackupRoot=Join-Path $TestRoot 'backups\gfx-saveback'
    $gameProcessName=if($env:GFX_TEST_GAME){$env:GFX_TEST_GAME}else{'__no_such_game_process__'}
}
$utf8=New-Object Text.UTF8Encoding($false)

function Log([string]$s){
    try{
        $log=Join-Path $logDir ('launch-'+(Get-Date -Format 'yyyyMMdd')+'.log')
        $prefix=if($DryRun){' Gfx: ['+$Caller+'] DRY RUN: '}else{' Gfx: ['+$Caller+'] '}
        Add-Content -LiteralPath $log -Encoding UTF8 -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss zzz')+$prefix+$s)
    }catch{}
}
function Out-Result([string]$status,[string]$detail){
    Log $detail
    return [pscustomobject]@{Status=$status;Detail=$detail;Mode=$script:resolvedMode;DryRun=[bool]$DryRun}
}
function Test-GameRunning{ return [bool](Get-Process $gameProcessName -ErrorAction SilentlyContinue) }
function Test-SteamVrRunning{ return [bool](Get-Process vrserver,vrmonitor -ErrorAction SilentlyContinue) }
function Test-XmlFile([string]$path){
    # Elite's graphics files (including .fxcfg) are small XML documents. Parse safely to catch truncated/corrupt files.
    try{
        $info=New-Object IO.FileInfo($path)
        if(-not $info.Exists -or $info.Length -le 0){return $false}
        $settings=New-Object System.Xml.XmlReaderSettings
        $settings.DtdProcessing=[System.Xml.DtdProcessing]::Prohibit
        $settings.XmlResolver=$null
        $reader=[System.Xml.XmlReader]::Create($path,$settings)
        try{ while($reader.Read()){} }finally{ $reader.Dispose() }
        return $true
    }catch{ return $false }
}
function Get-Hash([string]$path){
    if(-not [IO.File]::Exists($path)){return ''}
    return (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
}
function Read-Active{
    if(-not [IO.File]::Exists($activePath)){return $null}
    try{ return (Get-Content -LiteralPath $activePath -Raw | ConvertFrom-Json) }
    catch{ Log ('WARNING: could not read gfx-active.json: '+$_.Exception.Message); return $null }
}
function Write-Active($obj){
    $tmp=$activePath+'.tmp-'+[guid]::NewGuid().ToString('N')
    try{
        [IO.File]::WriteAllText($tmp,($obj|ConvertTo-Json),$utf8)
        if([IO.File]::Exists($activePath)){ [IO.File]::Replace($tmp,$activePath,[NullString]::Value) }else{ [IO.File]::Move($tmp,$activePath) }
    }finally{ if([IO.File]::Exists($tmp)){ [IO.File]::Delete($tmp) } }
}
function Copy-FileAtomic([string]$from,[string]$to){
    $tmp=$to+'.gfxnew-'+[guid]::NewGuid().ToString('N')
    try{
        [IO.File]::Copy($from,$tmp,$true)
        if([IO.File]::Exists($to)){ [IO.File]::Replace($tmp,$to,[NullString]::Value) }else{ [IO.File]::Move($tmp,$to) }
    }finally{ if([IO.File]::Exists($tmp)){ [IO.File]::Delete($tmp) } }
    if((Get-Hash $from) -ne (Get-Hash $to)){ throw ('Hash verification failed after copying '+$from+' -> '+$to) }
}
function Backup-Files([string]$fromDir,[string]$root,[string]$label){
    [IO.Directory]::CreateDirectory($root)|Out-Null
    $dest=Join-Path $root ((Get-Date -Format 'yyyyMMdd-HHmmss-fff')+'-'+$label)
    [IO.Directory]::CreateDirectory($dest)|Out-Null
    foreach($f in $gfxFiles){
        $src=Join-Path $fromDir $f
        if([IO.File]::Exists($src)){ [IO.File]::Copy($src,(Join-Path $dest $f),$false) }
    }
    # Keep only the newest $keepBackups timestamped folders in this root.
    $old=@(Get-ChildItem -LiteralPath $root -Directory | Where-Object { $_.Name -match '^\d{8}-\d{6}-\d{3}-' } | Sort-Object Name -Descending | Select-Object -Skip $keepBackups)
    foreach($o in $old){ try{ Remove-Item -LiteralPath $o.FullName -Recurse -Force; Log ('Pruned old backup '+$o.FullName) }catch{ Log ('WARNING: could not prune '+$o.FullName+': '+$_.Exception.Message) } }
    return $dest
}
function Get-DiffFiles([string]$dirA,[string]$dirB){
    return @($gfxFiles | Where-Object { (Get-Hash (Join-Path $dirA $_)) -ne (Get-Hash (Join-Path $dirB $_)) })
}
function Invoke-SaveBack([string]$observed,[string]$reason){
    # Copies the live files into the profile recorded in gfx-active.json. Returns a status string.
    $active=Read-Active
    if($null -eq $active){ Log 'Save-back skipped: gfx-active.json missing.'; return 'no-record' }
    $recorded=[string]$active.mode
    if($recorded -notin @('vr','flat')){ Log ('Save-back skipped: gfx-active.json names no valid mode ('+$recorded+').'); return 'no-record' }
    $state=[string]$active.state
    if($state -ne 'applied'){ Log ('Save-back skipped: gfx-active.json state is "'+$state+'" (only "applied" is saved back).'); return 'not-pending' }
    # Settings.xml has StereoscopicMode, but it is 0 in both of this PC's VR and flat profiles (ED-UP/SteamVR drive VR),
    # so it can't tell the modes apart. Use what the exit watcher saw instead: SteamVR running while the game ran.
    if(($recorded -eq 'vr' -and $observed -eq 'flat') -or ($recorded -eq 'flat' -and $observed -eq 'vr')){
        $msg='Save-back skipped: gfx-active.json says '+$recorded+' but SteamVR state while the game ran says '+$observed+'. Profiles left unchanged; live files kept as-is.'
        Log $msg
        if(-not $DryRun){ $active.state='skipped-mismatch'; $active | Add-Member -NotePropertyName savedAt -NotePropertyValue (Get-Date -Format 'o') -Force; $active | Add-Member -NotePropertyName note -NotePropertyValue $msg -Force; Write-Active $active }
        return 'skipped-mismatch'
    }
    if($observed -eq 'mixed'){ Log ('Note: SteamVR was running only part of the time the game ran; saving to recorded mode '+$recorded+'.') }
    $profileDir=Join-Path $profileRoot $recorded
    foreach($f in $gfxFiles){
        if(-not (Test-XmlFile (Join-Path $graphicsDir $f))){ Log ('Save-back skipped: live '+$f+' is missing or not valid XML; profile '+$recorded+' left unchanged.'); return 'invalid-live' }
    }
    $diff=@(Get-DiffFiles $graphicsDir $profileDir)
    if(-not $diff.Count){
        Log ('Save-back ('+$reason+'): live files already match the '+$recorded+' profile; nothing to save.')
    }elseif($DryRun){
        Log ('Would save live '+($diff -join ', ')+' into the '+$recorded+' profile ('+$reason+').')
        return 'would-save'
    }else{
        $bk=Backup-Files $profileDir $saveBackupRoot ($recorded+'-before-saveback')
        Log ('Backed up '+$recorded+' profile to '+$bk)
        foreach($f in $diff){ Copy-FileAtomic (Join-Path $graphicsDir $f) (Join-Path $profileDir $f) }
        Log ('Saved live '+($diff -join ', ')+' into the '+$recorded+' profile ('+$reason+').')
    }
    if(-not $DryRun){
        $active.state='saved'
        $active | Add-Member -NotePropertyName savedAt -NotePropertyValue (Get-Date -Format 'o') -Force
        $active | Add-Member -NotePropertyName savedBy -NotePropertyValue $Caller -Force
        Write-Active $active
    }
    return 'saved'
}

$script:resolvedMode=$null
$mutex=$null;$locked=$false
try{
    $mutex=New-Object System.Threading.Mutex($false,"Local\EliteLaunchGfxProfile-$env:USERNAME")
    try{ $locked=$mutex.WaitOne(15000) }catch [System.Threading.AbandonedMutexException]{ $locked=$true }
    if(-not $locked){ return (Out-Result 'busy' 'Another graphics-profile run is in progress; doing nothing.') }

    if(Test-GameRunning){
        $what=if($SaveBack){'save-back'}else{'profile swap'}
        return (Out-Result 'game-running' ('EliteDangerous64 is running; refusing '+$what+'. Graphics files left unchanged.'))
    }

    if($SaveBack){
        $r=Invoke-SaveBack $ObservedMode 'after game exit'
        $a=Read-Active
        if($a){ $script:resolvedMode=[string]$a.mode }
        return [pscustomobject]@{Status=$r;Detail='save-back';Mode=$script:resolvedMode;DryRun=[bool]$DryRun}
    }

    $vrNow=Test-SteamVrRunning
    $script:resolvedMode=if($Mode -eq 'auto'){ if($vrNow){'vr'}else{'flat'} }else{ $Mode }
    Log ('Apply requested: Mode='+$Mode+' SteamVR running='+$vrNow+' -> '+$script:resolvedMode)

    $profileDir=Join-Path $profileRoot $script:resolvedMode
    foreach($f in $gfxFiles){
        if(-not (Test-XmlFile (Join-Path $profileDir $f))){ return (Out-Result 'bad-profile' ('WARNING: profile '+$script:resolvedMode+' file '+$f+' is missing or not valid XML; graphics files left unchanged.')) }
    }
    if(-not [IO.Directory]::Exists($graphicsDir)){ return (Out-Result 'no-graphics-dir' ('WARNING: Graphics folder not found: '+$graphicsDir)) }

    # If the last session's exit watcher never saved back (crash, reboot, quick relaunch), save now so tweaks aren't lost.
    $prev=Read-Active
    if($prev -and [string]$prev.state -eq 'applied' -and [string]$prev.mode -in @('vr','flat')){
        Log ('Previous apply ('+$prev.mode+') was not saved back yet; saving live files to it before switching.')
        [void](Invoke-SaveBack 'unknown' 'pre-apply catch-up')
    }

    $diff=@(Get-DiffFiles $profileDir $graphicsDir)
    if(-not $diff.Count){
        $detail='Live graphics files already match the '+$script:resolvedMode+' profile; no copy needed.'
        $status='already-active'
    }elseif($DryRun){
        return (Out-Result 'would-apply' ('Would back up live files and copy '+($diff -join ', ')+' from the '+$script:resolvedMode+' profile.'))
    }else{
        if(Test-GameRunning){ return (Out-Result 'game-running' 'EliteDangerous64 started during the check; refusing profile swap.') }
        $bk=Backup-Files $graphicsDir $applyBackupRoot ('live-before-'+$script:resolvedMode)
        Log ('Backed up live graphics files to '+$bk)
        foreach($f in $diff){ Copy-FileAtomic (Join-Path $profileDir $f) (Join-Path $graphicsDir $f) }
        $detail='Applied '+$script:resolvedMode+' graphics profile: copied '+($diff -join ', ')+'.'
        $status='applied'
    }
    if($DryRun){ return (Out-Result $status $detail) }
    Write-Active ([pscustomobject]@{mode=$script:resolvedMode;state='applied';appliedAt=(Get-Date -Format 'o');appliedBy=$Caller;steamVrAtApply=$vrNow})
    return (Out-Result $status ($detail+' Recorded mode in gfx-active.json.'))
}catch{
    return (Out-Result 'error' ('WARNING: graphics profile step failed: '+$_.Exception.Message))
}finally{
    if($locked -and $mutex){ try{ $mutex.ReleaseMutex() }catch{} }
    if($mutex){ $mutex.Dispose() }
}
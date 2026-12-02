[CmdletBinding()]
param(
    [switch]$DryRun,
    [switch]$DetectOnly,
    [switch]$PrepareOnly,
    [ValidateSet('Auto','Pad','Sticks','KeyboardMouse')][string]$Controller='Auto',
    [int]$ControllerEvidenceMaxAgeSeconds=120,
    [switch]$ShowErrors
)
$ErrorActionPreference='Stop'
$base=$PSScriptRoot
$configPath=Join-Path $base 'config.json'
$config=Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json
$logDir=Join-Path $base 'logs'
[IO.Directory]::CreateDirectory($logDir)|Out-Null
$log=Join-Path $logDir ('launch-'+(Get-Date -Format 'yyyyMMdd')+'.log')
$script:log=$log
function Log([string]$s){Add-Content -LiteralPath $script:log -Encoding UTF8 -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss zzz')+' '+$s)}
function Assert-GameClosed {
    $running=@(Get-Process EliteDangerous64,EDLaunch,MinEdLauncher -ErrorAction SilentlyContinue)
    if($running.Count){throw ('Refusing binding changes: game/launcher is running: '+(($running.ProcessName|Sort-Object -Unique)-join ', '))}
}
function Load-Xml([string]$path){
    $d=New-Object System.Xml.XmlDocument
    $d.PreserveWhitespace=$true
    $d.XmlResolver=$null
    $settings=New-Object System.Xml.XmlReaderSettings
    $settings.DtdProcessing=[System.Xml.DtdProcessing]::Prohibit
    $settings.XmlResolver=$null
    $reader=[System.Xml.XmlReader]::Create($path,$settings)
    try{$d.Load($reader)}finally{$reader.Dispose()}
    if($d.DocumentElement.Name -ne 'Root'){throw ('Not an Elite binds document: '+$path)}
    return ,$d
}
function Is-GamePadDevice([string]$device){return $device -match '^(?:GamePad$|28DE)'}
function Has-GamePad($node){
    foreach($attribute in $node.SelectNodes('.//@*')){
        if($attribute.Name -ieq 'Device' -and (Is-GamePadDevice $attribute.Value)){return $true}
    }
    return $false
}
function Node-Signature($node){
    if($null -eq $node){return '<absent>'}
    $doc=New-Object Xml.XmlDocument
    $doc.XmlResolver=$null;$doc.PreserveWhitespace=$false
    $doc.LoadXml($node.OuterXml)
    return $doc.DocumentElement.OuterXml
}
function Merge-Common($source,$other,$previousSource){
    # Persist dynamic gamepad block classification across later removals, so
    # deleting a pad-only binding cannot wipe a sticks-only keyboard fallback.
    $protected=New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    foreach($name in @($config.VariantSpecificBlocks)+@($state.ProtectedBlocks)){
        if(-not [string]::IsNullOrWhiteSpace([string]$name)){[void]$protected.Add([string]$name)}
    }
    foreach($doc in @($source,$other,$previousSource)){
        foreach($node in $doc.DocumentElement.ChildNodes){
            if($node.NodeType -eq [Xml.XmlNodeType]::Element -and (Has-GamePad $node)){[void]$protected.Add($node.Name)}
        }
    }
    $script:SyncProtectedBlocks=@($protected|Sort-Object)
    $merged=$source.CloneNode($true)
    $counts=@{}
    foreach($node in @($merged.DocumentElement.ChildNodes)){
        if($node.NodeType -ne [Xml.XmlNodeType]::Element){continue}
        $tag=$node.Name
        if(-not $counts.ContainsKey($tag)){$counts[$tag]=0}
        $index=$counts[$tag];$counts[$tag]++
        if($protected.Contains($tag)){
            $matching=@($other.DocumentElement.ChildNodes|Where-Object {$_.NodeType -eq [Xml.XmlNodeType]::Element -and $_.Name -ceq $tag})
            $previous=@($previousSource.DocumentElement.ChildNodes|Where-Object {$_.NodeType -eq [Xml.XmlNodeType]::Element -and $_.Name -ceq $tag})
            if($index -lt $matching.Count){
                $replacement=$merged.ImportNode($matching[$index],$true)
                # Copy changed common keyboard/mouse/joystick slots inside a
                # protected block, never gamepad slots or gamepad modifiers.
                foreach($slot in @('Primary','Secondary')){
                    $incoming=$node.SelectSingleNode($slot)
                    $outgoing=$replacement.SelectSingleNode($slot)
                    $old=$null
                    if($index -lt $previous.Count){$old=$previous[$index].SelectSingleNode($slot)}
                    if($null -eq $incoming -or $null -eq $outgoing){continue}
                    if((Has-GamePad $incoming) -or (Has-GamePad $outgoing) -or ($null -ne $old -and (Has-GamePad $old))){continue}
                    if((Node-Signature $incoming) -ceq (Node-Signature $old)){continue}
                    if($incoming.GetAttribute('Device') -eq '{NoDevice}' -and (Node-Signature $outgoing) -cne (Node-Signature $old)){continue}
                    [void]$replacement.ReplaceChild($merged.ImportNode($incoming,$true),$outgoing)
                    Log ('Synced common non-gamepad slot: '+$tag+'/'+$slot)
                }
                [void]$merged.DocumentElement.ReplaceChild($replacement,$node)
            }else{[void]$merged.DocumentElement.RemoveChild($node)}
        }
    }
    $seen=@{}
    foreach($node in $other.DocumentElement.ChildNodes){
        if($node.NodeType -ne [Xml.XmlNodeType]::Element){continue}
        $tag=$node.Name
        if(-not $seen.ContainsKey($tag)){$seen[$tag]=0}
        $index=$seen[$tag];$seen[$tag]++
        if($protected.Contains($tag) -and (-not $counts.ContainsKey($tag) -or $index -ge $counts[$tag])){
            [void]$merged.DocumentElement.AppendChild($merged.ImportNode($node,$true))
        }
    }
    return ,$merged
}

function Assert-Variant($doc,[string]$kind){
    if($kind -eq 'Sticks' -and (Has-GamePad $doc)){throw 'Sticks variant contains a GamePad or 28DE* device, including a modifier; refusing to install.'}
    if($doc.DocumentElement.GetAttribute('PresetName') -ne 'Custom'){throw 'PresetName must remain Custom.'}
}
function Atomic-Copy([string]$from,[string]$to){
    $temp=$to+'.new-'+[guid]::NewGuid().ToString('N')
    try{
        [IO.File]::Copy($from,$temp,$false)
        if([IO.File]::Exists($to)){
            $history=Join-Path $base 'history'
            [IO.Directory]::CreateDirectory($history)|Out-Null
            $previous=Join-Path $history ((Get-Date -Format 'yyyyMMdd-HHmmss-fff')+'-atomic-'+[guid]::NewGuid().ToString('N')+'.bak')
            [IO.File]::Replace($temp,$to,$previous,$true)
            Log ('Atomic replacement backup: '+$previous)
        }else{[IO.File]::Move($temp,$to)}
    }finally{if([IO.File]::Exists($temp)){[IO.File]::Delete($temp)}}
}
function Save-Xml($doc,[string]$path){
    $temp=$path+'.xml-'+[guid]::NewGuid().ToString('N')
    $settings=New-Object System.Xml.XmlWriterSettings
    $settings.Encoding=New-Object System.Text.UTF8Encoding($false)
    $settings.NewLineChars="`r`n"
    $settings.NewLineHandling=[System.Xml.NewLineHandling]::Replace
    $settings.Indent=$false
    $writer=[System.Xml.XmlWriter]::Create($temp,$settings)
    try{$doc.Save($writer)}finally{$writer.Dispose()}
    try{Atomic-Copy $temp $path}finally{[IO.File]::Delete($temp)}
}
function Normalized($doc){
    $n=New-Object System.Xml.XmlDocument
    $n.XmlResolver=$null
    $n.PreserveWhitespace=$false
    $n.LoadXml($doc.OuterXml)
    return $n.DocumentElement.OuterXml
}
function Archive([string]$path,[string]$label){
    if(Test-Path -LiteralPath $path){
        $dir=Join-Path $base 'history'
        [IO.Directory]::CreateDirectory($dir)|Out-Null
        $dest=Join-Path $dir ((Get-Date -Format 'yyyyMMdd-HHmmss-fff')+'-'+$label+'-'+[guid]::NewGuid().ToString('N').Substring(0,6)+'.bak')
        [IO.File]::Copy($path,$dest,$false)
        Log ('Archived '+$path+' -> '+$dest)
    }
}
function Get-XInput {
    if(-not ('EliteLaunch.XInput' -as [type])){
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace EliteLaunch {
 public static class XInput {
  [DllImport("xinput1_4.dll", EntryPoint="XInputGetState")] static extern uint State14(uint i, IntPtr state);
  [DllImport("xinput1_3.dll", EntryPoint="XInputGetState")] static extern uint State13(uint i, IntPtr state);
  [DllImport("xinput9_1_0.dll", EntryPoint="XInputGetState")] static extern uint State91(uint i, IntPtr state);
  public static string Backend = "";
  public static uint Check(uint i) {
   IntPtr state = Marshal.AllocHGlobal(64);
   try {
    try { uint result=State14(i,state); Backend="xinput1_4"; return result; }
    catch(DllNotFoundException) {} catch(EntryPointNotFoundException) {}
    try { uint result=State13(i,state); Backend="xinput1_3"; return result; }
    catch(DllNotFoundException) {} catch(EntryPointNotFoundException) {}
    uint last=State91(i,state); Backend="xinput9_1_0"; return last;
   } finally { Marshal.FreeHGlobal(state); }
  }
 }
}
'@
    }
    $slots=@();$status=@()
    foreach($i in 0..3){
        $code=[EliteLaunch.XInput]::Check([uint32]$i)
        $status+=('slot'+$i+'='+$code)
        if($code -eq 0){$slots+=$i}elseif($code -ne 1167){throw ('Unexpected XInput error '+$code+' at slot '+$i)}
    }
    Log ('XInput '+[EliteLaunch.XInput]::Backend+' '+($status -join ' '))
    return $slots
}
function Test-ControllerPowerOff([string]$line){
    return $line -cmatch '\b(?:RSSI|pkts)\b.*\bDisconnect \([^\r\n)]+\)\s*$'
}
function Read-ControllerTail([string]$path){
    # Read-only, bounded tail. Steam may keep the file open or rotate it.
    $share=[IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete
    $stream=[IO.File]::Open($path,[IO.FileMode]::Open,[IO.FileAccess]::Read,$share)
    try{
        $length=$stream.Length
        $start=[Math]::Max(0,$length-131072)
        [void]$stream.Seek($start,[IO.SeekOrigin]::Begin)
        $buffer=New-Object byte[] ([int]($length-$start))
        $read=0
        while($read -lt $buffer.Length){
            $n=$stream.Read($buffer,$read,$buffer.Length-$read)
            if($n -eq 0){break};$read+=$n
        }
        $text=[Text.Encoding]::UTF8.GetString($buffer,0,$read)
        if($start -gt 0){$newline=$text.IndexOf("`n");if($newline -ge 0){$text=$text.Substring($newline+1)}else{$text=''}}
        # Ignore an incomplete trailing line; it may still be being written.
        if(-not $text.EndsWith("`n")){$end=$text.LastIndexOf("`n");if($end -ge 0){$text=$text.Substring(0,$end+1)}else{$text=''}}
        $rssi=$null;$disconnect=$null;$connect=$null
        foreach($line in ($text -split "`n")){
            if($line -notmatch '^\[(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2})\]'){continue}
            $stamp=[datetime]::MinValue
            if(-not [datetime]::TryParseExact($Matches[1],'yyyy-MM-dd HH:mm:ss',[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::AssumeLocal,[ref]$stamp)){continue}
            if($line -match '(?i)\bRSSI\b'){
                if($null -eq $rssi -or $stamp -gt $rssi){$rssi=$stamp}
            }
            if(($line -match '(?i)RSSI' -and $line -notmatch '(?i)Disconnect') -or $line -match '(?i)Auto-Registering controller|BYieldingRegisterSteamController'){
                if($null -eq $connect -or $stamp -gt $connect){$connect=$stamp}
            }
            if(Test-ControllerPowerOff $line){
                if($null -eq $disconnect -or $stamp -gt $disconnect){$disconnect=$stamp}
            }
        }
        return [pscustomobject]@{Length=$length;LastRssi=$rssi;LastConnect=$connect;LastDisconnect=$disconnect;LastWrite=[IO.File]::GetLastWriteTime($path);Path=$path}
    }finally{$stream.Dispose()}
}
function Evaluate-ControllerSession($snapshot,[datetime]$steamStart,[int]$maxAgeSeconds){
    $connected=$false
    $now=Get-Date
    if($null -eq $snapshot.LastConnect){$reason='No connect evidence in bounded Steam log tail'}
    elseif($snapshot.LastConnect -le $steamStart){$reason='Connect evidence is not after current Steam process start'}
    elseif($null -ne $snapshot.LastDisconnect -and $snapshot.LastConnect -le $snapshot.LastDisconnect){$reason='Disconnect is at or after newest connect evidence'}
    elseif(($now-$snapshot.LastConnect).TotalSeconds -gt $maxAgeSeconds){$reason='Connect evidence is stale ('+[int](($now-$snapshot.LastConnect).TotalSeconds)+'s old; max '+$maxAgeSeconds+'s)'}
    else{$connected=$true;$reason='Fresh connect evidence after current Steam start and newer than Disconnect'}
    return [pscustomobject]@{Connected=$connected;Reason=$reason}
}
function Get-ControllerDetection {
    $slots=@()
    try{$slots=@(Get-XInput)}catch{Log ('XInput probe failed; trying read-only Steam log: '+$_.Exception.Message)}
    $answer=[pscustomobject]@{Connected=($slots.Count -gt 0);Slots=$slots;Reason='';LastRssi=$null;LastConnect=$null;LastDisconnect=$null;SteamStart=$null;RssiAge=$null;LogAge=$null;LogGrew=$false}
    if($answer.Connected){$answer.Reason='XInput connected'}
    $process=@(Get-Process steam -ErrorAction SilentlyContinue | Sort-Object StartTime | Select-Object -First 1)
    if(-not $process.Count){
        if(-not $answer.Connected){$answer.Reason='Steam is not running and XInput is disconnected'}
        return $answer
    }
    try{
        $answer.SteamStart=$process[0].StartTime
        $processId=$process[0].Id
        $steamPath=(Get-ItemProperty -LiteralPath 'HKCU:\Software\Valve\Steam' -Name SteamPath).SteamPath
        if([string]::IsNullOrWhiteSpace($steamPath)){throw 'SteamPath registry value is empty'}
        $path=Join-Path $steamPath 'logs\controller.txt'
        if(-not [IO.File]::Exists($path)){
            if(-not $answer.Connected){$answer.Reason='Steam controller log is missing'}
            return $answer
        }
        # If the file is replaced while sampling, do not accept a partial/new log.
        $creation=[IO.File]::GetCreationTimeUtc($path)
        $snapshot=Read-ControllerTail $path
        $current=Get-Process -Id $processId -ErrorAction SilentlyContinue
        if($null -eq $current -or $current.StartTime -ne $answer.SteamStart){throw 'Steam session changed while reading log'}
        if(-not [IO.File]::Exists($path) -or [IO.File]::GetCreationTimeUtc($path) -ne $creation){throw 'Steam log rotated while reading'}
        $answer.LastRssi=$snapshot.LastRssi;$answer.LastConnect=$snapshot.LastConnect;$answer.LastDisconnect=$snapshot.LastDisconnect
        if($null -ne $snapshot.LastRssi){$answer.RssiAge=((Get-Date)-$snapshot.LastRssi).TotalSeconds}
        $answer.LogAge=((Get-Date)-$snapshot.LastWrite).TotalSeconds
        $result=Evaluate-ControllerSession $snapshot $answer.SteamStart $ControllerEvidenceMaxAgeSeconds
        if($result.Connected -and ($null -eq $snapshot.LastRssi -or $null -eq $answer.RssiAge -or $answer.RssiAge -gt $ControllerEvidenceMaxAgeSeconds)){
            $result.Connected=$false
            $result.Reason='Steam controller RSSI is stale or missing'
        }
        if($result.Connected -and ($null -eq $answer.LogAge -or $answer.LogAge -gt $ControllerEvidenceMaxAgeSeconds)){
            $result.Connected=$false
            $result.Reason='Steam controller log is stale'
        }
        if(-not $answer.Connected){$answer.Connected=$result.Connected;$answer.Reason=$result.Reason}
    }catch{
        Log ('Read-only Steam log probe failed: '+$_.Exception.Message)
        if(-not $answer.Connected){$answer.Reason='Steam controller log unavailable, rotated, or session unreadable'}
    }
    return $answer
}
function Format-DetectionTime($value){
    if($null -eq $value){return 'NONE'}
    $zone=if([TimeZoneInfo]::Local.IsDaylightSavingTime([datetime]$value)){'PDT'}else{'PST'}
    return ([datetime]$value).ToString('yyyy-MM-dd HH:mm:ss')+' '+$zone
}
function Format-DetectionAge($value){
    if($null -eq $value){return 'NA'}
    return ([double]$value).ToString('F1',[Globalization.CultureInfo]::InvariantCulture)
}

$mutex=$null;$locked=$false
try{
    Log ('BEGIN DryRun='+$DryRun+' DetectOnly='+$DetectOnly+' PrepareOnly='+$PrepareOnly+' Controller='+$Controller)
    $detection=Get-ControllerDetection
    $slots=@($detection.Slots)
    $detected=[bool]$detection.Connected
    $selection=if($detected){'PAD'}else{'STICKS'}
    $details=@(
        ('XINPUT_CONNECTED='+($slots.Count -gt 0)+' SLOTS='+($slots -join ',')),
        ('DETECTED='+$selection+' REASON='+$detection.Reason),
        ('LAST_CONNECT='+(Format-DetectionTime $detection.LastConnect)+' LAST_DISCONNECT='+(Format-DetectionTime $detection.LastDisconnect)),
        ('STEAM_START='+(Format-DetectionTime $detection.SteamStart)+' LAST_RSSI='+(Format-DetectionTime $detection.LastRssi)),
        ('RSSI_AGE_SECONDS='+(Format-DetectionAge $detection.RssiAge)+' LOG_AGE_SECONDS='+(Format-DetectionAge $detection.LogAge))
    )
    foreach($detail in $details){Write-Output $detail;Log $detail}
    if($DetectOnly){Log 'Detection only; no binding files or launch state changed.';return}
    $mutex=New-Object System.Threading.Mutex($false,"Local\EliteLaunchBindings-$env:USERNAME")
    $locked=$mutex.WaitOne(0)
    if(-not $locked){throw 'Another Elite launch wrapper is already running.'}
    Assert-GameClosed
    $chosen=if($Controller -eq 'Auto'){if($detected){'Pad'}else{'Sticks'}}else{$Controller}
    $skipBinds=($chosen -eq 'KeyboardMouse')
    if($skipBinds){Log 'Keyboard/mouse mode: live binds left untouched; no controller profile installed.'}
    if($Controller -ne 'Auto'){Log ('MANUAL controller override: '+$chosen)}
    Log ('Chosen variant: '+$chosen)
    if(-not $skipBinds){
    $markerPath=Join-Path $base 'state.json'
    if(-not (Test-Path -LiteralPath $markerPath)){throw 'Variant marker missing; refusing to guess which live edits to import.'}
    $state=Get-Content -LiteralPath $markerPath -Raw | ConvertFrom-Json
    $previous=[string]$state.LastInstalled
    if($previous -notin @('Pad','Sticks')){throw 'Invalid marker variant.'}
    $paths=@{Pad=[string]$config.PadVariant;Sticks=[string]$config.SticksVariant}
    $live=[string]$config.LiveBindings
    $liveDoc=Load-Xml $live
    Assert-Variant $liveDoc $previous
    $padDoc=Load-Xml $paths.Pad;Assert-Variant $padDoc 'Pad'
    $sticksDoc=Load-Xml $paths.Sticks;Assert-Variant $sticksDoc 'Sticks'
    $previousSourceDoc=Load-Xml $paths[$previous]
    $lastHash=(Get-FileHash -LiteralPath $paths[$previous] -Algorithm SHA256).Hash
    $liveHash=(Get-FileHash -LiteralPath $live -Algorithm SHA256).Hash
    if($lastHash -ne $liveHash){
        Archive $paths[$previous] ('master-'+$previous)
        Atomic-Copy $live $paths[$previous]
        Log ('Synced live edits into '+$previous+' master.')
    }else{Log ('Live matches '+$previous+' master; no edits to import.')}
    $other=if($previous -eq 'Pad'){'Sticks'}else{'Pad'}
    $otherDoc=Load-Xml $paths[$other]
    $merged=Merge-Common $liveDoc $otherDoc $previousSourceDoc
    Assert-Variant $merged $other
    if((Normalized $merged) -cne (Normalized $otherDoc)){
        Archive $paths[$other] ('master-'+$other)
        Save-Xml $merged $paths[$other]
        Log ('Propagated common XML blocks from '+$previous+' into '+$other+'. Variant-specific and gamepad blocks retained separately.')
    }else{Log 'Common XML blocks already synchronized.'}
    $chosenDoc=Load-Xml $paths[$chosen]
    Assert-Variant $chosenDoc $chosen
    Assert-GameClosed
    if((Get-FileHash -LiteralPath $live -Algorithm SHA256).Hash -ne $liveHash){throw 'Live bindings changed during sync; refusing to overwrite.'}
    $chosenHash=(Get-FileHash -LiteralPath $paths[$chosen] -Algorithm SHA256).Hash
    if($chosenHash -ne $liveHash){Archive $live 'live-before-swap';Atomic-Copy $paths[$chosen] $live}
    $verify=Load-Xml $live;Assert-Variant $verify $chosen
    if((Get-FileHash -LiteralPath $live -Algorithm SHA256).Hash -ne $chosenHash){throw 'Installed file failed hash verification.'}
    $stateOut=@{LastInstalled=$chosen;InstalledHash=$chosenHash;Updated=(Get-Date -Format 'o');ProtectedBlocks=$script:SyncProtectedBlocks}
    $markerTemp=Join-Path $base ('state-'+[guid]::NewGuid().ToString('N')+'.tmp')
    try{
        [IO.File]::WriteAllText($markerTemp,($stateOut|ConvertTo-Json),(New-Object Text.UTF8Encoding($false)))
        Atomic-Copy $markerTemp $markerPath
    }finally{if([IO.File]::Exists($markerTemp)){[IO.File]::Delete($markerTemp)}}
    Log ('Installed '+$chosen+'; verified SHA256='+$chosenHash+'; marker saved.')
    Write-Output ('SELECTED='+$chosen+' LIVE_SHA256='+$chosenHash)
    }
    if($DryRun){Log 'DRY RUN: variant installed; TARGET and game launch skipped.';return}
    if((-not $skipBinds) -and (-not (Get-Process TARGETGUI -ErrorAction SilentlyContinue))){
        Log ('Starting TARGET profile: '+$config.TargetProfile)
        Start-Process -FilePath $config.TargetGui -ArgumentList ('-r "'+$config.TargetProfile+'"') -WorkingDirectory $config.TargetWorkingDirectory
        Log 'Waiting 5 seconds for TARGET virtual-device initialization.'
        Start-Sleep -Seconds 5
    }else{Log 'TARGETGUI already running; leaving its current profile unchanged; skipping 5 second wait.'}
    # Per-mode graphics profile: VR profile when SteamVR (vrserver/vrmonitor) is running, flat otherwise.
    # Runs before Steam starts the game; Set-EliteGraphicsProfile.ps1 refuses to touch anything if the game is already running.
    try{
        $gfx=& (Join-Path $base 'Set-EliteGraphicsProfile.ps1') -Mode auto -Caller 'EliteLaunch'
        if($gfx){Log ('Graphics profile step: '+$gfx.Status+' ('+$gfx.Mode+')')}
    }catch{Log ('WARNING: graphics profile step failed: '+$_.Exception.Message)}
    # Standalone mode stays off until Desktop+ is proven as the VR overlay path.
    # $enableModernOverlayStandaloneForVr defaults to false so VR does not auto-enable the fullscreen click-through window.
    try{
        $vr=[bool](Get-Process vrserver,vrmonitor -ErrorAction SilentlyContinue)
        $enableModernOverlayStandaloneForVr=$true
        . (Join-Path $base 'Set-ModernOverlayStandalone.ps1')
        Set-ModernOverlayStandalone -Enabled ($enableModernOverlayStandaloneForVr -and $vr) -Logger { param($s) Log $s }
    }catch{Log ('WARNING: could not set Modern Overlay standalone_mode: '+$_.Exception.Message)}
    # Start OBS minimized with the replay buffer running (non-fatal).
    # If this session starts OBS, also spawn a hidden watcher that closes it after Elite exits.
    try{
        $obsExe='C:\Program Files (x86)\Steam\steamapps\common\OBS Studio\bin\64bit\obs64.exe'
        $watcherPath=Join-Path $base 'CloseObsWhenEliteExits.ps1'
        $psExe=Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        if(Get-Process obs64 -ErrorAction SilentlyContinue){
            Log 'OBS already running; leaving it as is.'
            if(Test-Path -LiteralPath $watcherPath){
                $watcherArgs='-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "'+$watcherPath+'" -ObsPid 0'
                Start-Process -FilePath $psExe -ArgumentList $watcherArgs -WindowStyle Hidden | Out-Null
                Log 'Spawned hidden watcher; it will close leftover owned OBS from obs-owned.json if that pid is still ours.'
            }else{Log ('WARNING: OBS close watcher missing: '+$watcherPath)}
        }
        elseif(Test-Path -LiteralPath $obsExe){
            Log 'Starting OBS with replay buffer (minimized to tray).'
            # OBS isn't running here, so turn off its exit confirmation so the auto-close isn't blocked.
            try{ $ui=Join-Path $env:APPDATA 'obs-studio\user.ini'; if(Test-Path -LiteralPath $ui){ $t=Get-Content -LiteralPath $ui -Raw; if($t -match 'ConfirmOnExit=true'){ Set-Content -LiteralPath $ui -Value ($t -replace 'ConfirmOnExit=true','ConfirmOnExit=false') -NoNewline -Encoding UTF8; Log 'Turned off OBS ConfirmOnExit.' } } }catch{ Log ('WARNING: could not update OBS ConfirmOnExit: '+$_.Exception.Message) }
            # Keep OBS's WebSocket password matching the one saved in EDMC's PvP Bot settings (OBS isn't running yet, so this sticks).
            try{ $wsj=Join-Path $env:APPDATA 'obs-studio\plugin_config\obs-websocket\config.json'; $toml=Join-Path $env:LOCALAPPDATA 'EDMarketConnector\config.toml'; if((Test-Path -LiteralPath $wsj) -and (Test-Path -LiteralPath $toml)){ $pl=(Get-Content -LiteralPath $toml | Where-Object { $_ -match 'edmc_pvp_bot\.obs\.password|obs\.password' } | Select-Object -First 1); if($pl -and $pl -match '=\s*"(.+)"'){ $want=$Matches[1]; $ws=Get-Content -LiteralPath $wsj -Raw | ConvertFrom-Json; if($ws.server_password -cne $want){ Copy-Item -LiteralPath $wsj -Destination ($wsj+'.prev') -Force; $ws.server_password=$want; [IO.File]::WriteAllText($wsj,($ws | ConvertTo-Json -Depth 5),(New-Object Text.UTF8Encoding($false))); Log 'Synced OBS WebSocket password to the PvP Bot setting.' } } } }catch{ Log ('WARNING: OBS WebSocket password sync failed: '+$_.Exception.Message) }
            # SteamVR already running means a VR session: use the 16:9 profile and scenes; otherwise the ultrawide ones. Named every time so OBS never sticks on the wrong one.
            if(Get-Process vrserver,vrmonitor -ErrorAction SilentlyContinue){ $obsProfile='Elite VR 16x9'; $obsColl='Elite VR' }else{ $obsProfile='Untitled'; $obsColl='Untitled' }
            Log ('OBS profile: '+$obsProfile+', scenes: '+$obsColl)
            $obsProc=Start-Process -FilePath $obsExe -ArgumentList '--startreplaybuffer','--minimize-to-tray','--disable-shutdown-check','--profile',('"'+$obsProfile+'"'),'--collection',('"'+$obsColl+'"') -WorkingDirectory (Split-Path $obsExe) -PassThru
            if($obsProc){
                Log ('Started OBS pid='+$obsProc.Id)
                try{
                    $obsProc.Refresh()
                    $owned=@{pid=$obsProc.Id; processName='obs64'; startTicks=$obsProc.StartTime.Ticks; startTime=$obsProc.StartTime.ToString('o'); source='EliteLaunch'}
                    [IO.File]::WriteAllText((Join-Path $base 'obs-owned.json'),($owned|ConvertTo-Json),(New-Object Text.UTF8Encoding($false)))
                    Log ('Wrote obs-owned.json for pid='+$obsProc.Id)
                }catch{Log ('WARNING: could not write obs-owned.json: '+$_.Exception.Message)}
                if(Test-Path -LiteralPath $watcherPath){
                    $watcherArgs='-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "'+$watcherPath+'" -ObsPid '+$obsProc.Id
                    Start-Process -FilePath $psExe -ArgumentList $watcherArgs -WindowStyle Hidden | Out-Null
                    Log 'Spawned hidden watcher to close OBS when Elite exits.'
                }else{Log ('WARNING: OBS close watcher missing: '+$watcherPath)}
            }else{Log 'WARNING: OBS Start-Process returned no process object.'}
        }else{Log ('WARNING: OBS not found at '+$obsExe)}
    }catch{Log ('WARNING: OBS start failed: '+$_.Exception.Message)}
    # Memory watcher start removed 2026-11-15 so it does not run during play. EliteMemWatch.ps1 is still in this folder if needed later.
    # Start the dashboard stack for this session (non-fatal). HWiNFO is handled
    # by the elevated "Sidewinder HWiNFO Autostart" scheduled task, so it is not
    # started here. EDMC and Command Center are closed by the hidden watcher.
    try {
        $sessionPids = @()
        $sessionApps = @(
            @{ Name='EDMC'; Exe='C:\Program Files (x86)\EDMarketConnector\EDMarketConnector.exe'; Proc='EDMarketConnector' },
            @{ Name='Command Center'; Exe=(Join-Path $env:USERPROFILE 'Documents\Sidewinder Command Center\sidewinder-command-center.exe'); Proc='sidewinder-command-center' }
        )
        foreach ($app in $sessionApps) {
            $existing = @(Get-Process -Name $app.Proc -ErrorAction SilentlyContinue)
            if ($existing.Count) {
                Log ($app.Name + ' already running; leaving it as is.')
            } elseif (Test-Path -LiteralPath $app.Exe) {
                $proc = Start-Process -FilePath $app.Exe -WorkingDirectory (Split-Path -Parent $app.Exe) -PassThru
                if ($proc) { $sessionPids += $proc.Id; Log ('Started ' + $app.Name + ' pid=' + $proc.Id) }
            } else { Log ('WARNING: ' + $app.Name + ' not found at ' + $app.Exe) }
        }
        if ($sessionPids.Count) {
            $watcherPath = Join-Path $base 'CloseSidewinderWhenEliteExits.ps1'
            if (Test-Path -LiteralPath $watcherPath) {
                $psExeLocal=Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
                $watcherArgs='-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $watcherPath + '" -Pids ' + ($sessionPids -join ',')
                Start-Process -FilePath $psExeLocal -ArgumentList $watcherArgs -WindowStyle Hidden | Out-Null
                Log ('Spawned hidden watcher for session pids: ' + ($sessionPids -join ','))
            }
        }
    } catch { Log ('WARNING: dashboard session start failed: ' + $_.Exception.Message) }
    Assert-GameClosed
    if($PrepareOnly){Log 'PREPARE ONLY: bindings and TARGET prepared; caller must launch the game command.';return}
    Log ('Launching existing Steam route: '+$config.GameTarget+' '+$config.GameArguments)
    Start-Process -FilePath $config.GameTarget -ArgumentList $config.GameArguments -WorkingDirectory $config.GameWorkingDirectory
    # Keep concurrent shortcut invocations out while Steam starts the game/launcher.
    $deadline=(Get-Date).AddSeconds(90)
    while((Get-Date) -lt $deadline){
        if(Get-Process EliteDangerous64,EDLaunch,MinEdLauncher -ErrorAction SilentlyContinue){Log 'Game/launcher process observed; wrapper complete.';break}
        Start-Sleep -Seconds 1
    }
    if((Get-Date) -ge $deadline){Log 'WARNING: no game/launcher process observed within 90 seconds. Check Steam.'}
}catch{
    Log ('ERROR: '+$_.Exception.Message)
    Write-Error -Message $_.Exception.Message -ErrorAction Continue
    if($ShowErrors){
        try{Add-Type -AssemblyName PresentationFramework;[void][Windows.MessageBox]::Show(($_.Exception.Message+"`n`nLog: "+$log),'Elite launch stopped')}catch{}
    }
    exit 1
}finally{
    if($locked -and $mutex){$mutex.ReleaseMutex()}
    if($mutex){$mutex.Dispose()}
}

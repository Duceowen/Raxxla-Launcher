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
function Evaluate-ControllerSession($snapshot,[datetime]$steamStart){
    $connected=$false
    if($null -eq $snapshot.LastConnect){$reason='No connect evidence in bounded Steam log tail'}
    elseif($snapshot.LastConnect -le $steamStart){$reason='Connect evidence is not after current Steam process start'}
    elseif($null -ne $snapshot.LastDisconnect -and $snapshot.LastConnect -le $snapshot.LastDisconnect){$reason='Disconnect is at or after newest connect evidence'}
    else{$connected=$true;$reason='Connect evidence after current Steam start and newer than Disconnect'}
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
        $result=Evaluate-ControllerSession $snapshot $answer.SteamStart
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

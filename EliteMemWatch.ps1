# EliteMemWatch.ps1 - low-overhead memory logger for Elite Dangerous sessions (leak tracking for ED-UP devs).
# Read-only: never touches game files, never kills anything, no Add-Type. One instance at a time (mutex).
# Output: memlogs\mem-<start>.csv (every 30 s), meta-<start>.json, summary-<start>.md (on game exit). Keeps last 30 sessions.
# Re-summarize an existing log: EliteMemWatch.ps1 -SummarizeCsv <path to mem-*.csv>
param([int]$WaitSeconds=180,[int]$IntervalSec=30,[string]$SummarizeCsv='',[int]$Keep=30)
$ErrorActionPreference='SilentlyContinue'
$base=$PSScriptRoot; if(-not $base){$base=Join-Path $env:LOCALAPPDATA 'EliteLaunch'}
$memDir=Join-Path $base 'memlogs'; [IO.Directory]::CreateDirectory($memDir)|Out-Null
$gameDir='D:\SteamLibrary\steamapps\common\Elite Dangerous\Products\elite-dangerous-odyssey-64'
$jDir=Join-Path $env:USERPROFILE 'Saved Games\Frontier Developments\Elite Dangerous'
$d3dLog=Join-Path $gameDir 'd3d11_log.txt'; $crumbs=Join-Path $gameDir 'edvr_breadcrumbs.txt'
$launchLog=Join-Path $base ('logs\launch-'+(Get-Date -Format 'yyyyMMdd')+'.log')
$utf8=New-Object Text.UTF8Encoding($false)
function Log([string]$s){try{Add-Content -LiteralPath $launchLog -Encoding UTF8 -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss zzz')+' MemWatch: '+$s)}catch{}}
$cols='t,min,privMB,wsMB,virtMB,hnd,thr,sysComGB,sysLimGB,gpuDedMB,gpuShMB,vr,ev,sys,stn,evN,evs,d3dRel,d3dKey,edvr,edmcMB,ovlMB,obsMB'

# Read bytes appended to a file since $state.pos (shared read; caps at last 2 MB). Resets if file shrank.
function Get-Len([string]$path){ try{ $fs=[IO.File]::Open($path,'Open','Read','ReadWrite,Delete'); try{$fs.Length}finally{$fs.Dispose()} }catch{0} }
function Read-New([string]$path,$state){
    try{
        $fs=[IO.File]::Open($path,'Open','Read','ReadWrite,Delete')
        try{
            $len=$fs.Length
            if($len -lt $state.pos){ if($state.skipOnShrink){$state.pos=$len; return ''}else{$state.pos=0} }
            if($len -eq $state.pos){return ''}
            $start=[math]::Max($state.pos,$len-2MB)
            $fs.Position=$start; $buf=New-Object byte[] ($len-$start); $n=$fs.Read($buf,0,$buf.Length)
            $state.pos=$start+$n
            return $utf8.GetString($buf,0,$n)
        }finally{$fs.Dispose()}
    }catch{return ''}
}
function Clean([string]$s){ if($null -eq $s){return ''}; return ($s -replace '[,"\r\n]',' ').Trim() }
function FileVer([string]$p){ try{ $v=(Get-Item -LiteralPath $p).VersionInfo; if($v.ProductVersion){$v.ProductVersion.Trim()}else{$v.FileVersion} }catch{''} }

function Fit($xs,$ys,$idx){ $v=@($idx|?{$ys[$_] -ne $null}); if($v.Count -lt 3){return @(0,0)}; $mx=($v|%{$xs[$_]}|measure -Average).Average; $my=($v|%{$ys[$_]}|measure -Average).Average; $a=0;$b=0;$c=0; foreach($i in $v){$a+=($xs[$i]-$mx)*($ys[$i]-$my);$b+=($xs[$i]-$mx)*($xs[$i]-$mx);$c+=($ys[$i]-$my)*($ys[$i]-$my)}; if($b -le 0){return @(0,0)}; return @(($a/$b*60),$(if($c -gt 0){($a*$a)/($b*$c)}else{0})) }
function Write-Summary([string]$csv){
    $stamp=[IO.Path]::GetFileNameWithoutExtension($csv) -replace '^mem-',''
    $metaPath=Join-Path (Split-Path $csv) ('meta-'+$stamp+'.json'); $sumPath=Join-Path (Split-Path $csv) ('summary-'+$stamp+'.md')
    $meta=$null; if(Test-Path -LiteralPath $metaPath){$meta=Get-Content -LiteralPath $metaPath -Raw | ConvertFrom-Json}
    $rows=@(Import-Csv -LiteralPath $csv)
    if($rows.Count -lt 2){ [IO.File]::WriteAllText($sumPath,"VERDICT: inconclusive (fewer than 2 samples)`n",$utf8); return }
    $x=@($rows|%{[double]$_.min}); $y=@($rows|%{[double]$_.privMB})
    $idx=@(0..($rows.Count-1) | ?{$x[$_] -ge ($x[0]+10)}); $fitNote='fit excludes first 10 min (load)'
    if($idx.Count -lt 6){$idx=@(0..($rows.Count-1)); $fitNote='fit uses all samples'}
    $mx=($idx|%{$x[$_]}|measure -Average).Average; $my=($idx|%{$y[$_]}|measure -Average).Average
    $sxy=0;$sxx=0;$syy=0; foreach($i in $idx){$sxy+=($x[$i]-$mx)*($y[$i]-$my);$sxx+=($x[$i]-$mx)*($x[$i]-$mx);$syy+=($y[$i]-$my)*($y[$i]-$my)}
    $slope=if($sxx -gt 0){$sxy/$sxx*60}else{0}; $r2=if($sxx -gt 0 -and $syy -gt 0){($sxy*$sxy)/($sxx*$syy)}else{0}
    $dur=$x[-1]-$x[0]; $peak=($y|measure -Maximum).Maximum; $peakRow=$rows[[array]::IndexOf($y,$peak)]
    $verdict=if($dur -lt 20){'inconclusive (short)'}elseif($slope -gt 150 -and $r2 -gt 0.6){'yes'}elseif($slope -gt 50){'possible'}else{'no'}
    $end=if($meta -and $meta.end){$meta.end}else{'unknown'}
    $L=New-Object Collections.Generic.List[string]
    $L.Add(('VERDICT: leak={0} rate={1:N0}MB/h r2={2:N2} peakPriv={3:N0}MB start={4:N0}MB end={5:N0}MB exit={6}' -f $verdict,$slope,$r2,$peak,$y[0],$y[-1],$end))
    $L.Add('')
    $L.Add('session: '+$stamp)
    if($meta){ $L.Add('game: '+$meta.game); $L.Add('edup: '+$meta.edup); $L.Add('edhm: '+$meta.edhm); $L.Add('gpu: '+$meta.gpu); $L.Add('pid: '+$meta.pid); $L.Add('watchStartMin: '+$x[0]) }
    $vrN=@($rows|?{$_.vr -eq '1'}).Count; $mode=if($vrN -eq 0){'flat'}elseif($vrN -eq $rows.Count){'vr'}else{'mixed('+$vrN+'/'+$rows.Count+' vr)'}
    $L.Add('mode: '+$mode); $L.Add(('durMin: {0:N0} (samples {1}, every {2}s)' -f $dur,$rows.Count,$(if($meta){$meta.interval}else{30})))
    $gy=@($rows|%{if($_.gpuDedMB -ne ''){[double]$_.gpuDedMB}else{$null}}); $cy=@(for($i=0;$i -lt $rows.Count;$i++){if($gy[$i] -ne $null){$y[$i]-$gy[$i]}else{$null}})
    $fg=Fit $x $gy $idx; $fc=Fit $x $cy $idx
    $L.Add(('split: gpuDed {0:N0}MB/h (r2 {1:N2}) | cpuSide=priv-gpuDed {2:N0}MB/h (r2 {3:N2})' -f $fg[0],$fg[1],$fc[0],$fc[1]))
    $L.Add('fit: '+$fitNote); $L.Add(('peakAt: {0} min={1}' -f $peakRow.t,$peakRow.min))
    $sysPeak=($rows|%{[double]$_.sysComGB}|measure -Maximum).Maximum; $L.Add(('sysCommitPeakGB: {0} of {1}' -f $sysPeak,$rows[-1].sysLimGB))
    $L.Add(('otherMB start>end: edmc {0}>{1} ovl {2}>{3} obs {4}>{5}' -f $rows[0].edmcMB,$rows[-1].edmcMB,$rows[0].ovlMB,$rows[-1].ovlMB,$rows[0].obsMB,$rows[-1].obsMB))
    $L.Add('')
    $L.Add('| t | min | privMB | cpuMB | gpuDedMB | comGB | ev |'); $L.Add('|---|---|---|---|---|---|---|')
    $step=[math]::Max(1,[math]::Ceiling($rows.Count/20)); $pick=@(for($i=0;$i -lt $rows.Count;$i+=$step){$i}); if($pick[-1] -ne $rows.Count-1){$pick+=($rows.Count-1)}
    foreach($i in $pick){$r=$rows[$i]; $cpu=if($r.gpuDedMB -ne ''){[int]$r.privMB-[int]$r.gpuDedMB}else{''}; $L.Add(('| {0} | {1} | {2} | {3} | {4} | {5} | {6} |' -f $r.t,$r.min,$r.privMB,$cpu,$r.gpuDedMB,$r.sysComGB,$r.ev))}
    $L.Add('')
    $winN=[math]::Max(2,[int](300/$(if($meta){[int]$meta.interval}else{30})))
    $wins=@(); for($i=0;$i+$winN -lt $rows.Count;$i++){ $wins+=[pscustomobject]@{i=$i;d=$y[$i+$winN]-$y[$i]} }
    $chosen=@(); foreach($w in ($wins|sort d -Descending)){ if($chosen.Count -ge 5 -or $w.d -le 0){break}; if(-not ($chosen|?{[math]::Abs($_.i-$w.i) -lt $winN})){$chosen+=$w} }
    $L.Add('top growth windows (5 min):')
    if(-not $chosen){$L.Add('- none (no growth)')}
    foreach($w in $chosen){
        $seg=$rows[($w.i+1)..($w.i+$winN)]; $agg=@{}
        foreach($r in $seg){ foreach($kv in ($r.evs -split ';')){ if($kv -match '^(.+):(\d+)$'){ $agg[$matches[1]]=[int]$agg[$matches[1]]+[int]$matches[2] } } }
        $evTxt=(($agg.GetEnumerator()|sort Value -Descending|select -First 6|%{$_.Key+':'+$_.Value}) -join ' '); if(-not $evTxt){$evTxt='(no journal events)'}
        $places=(($seg|%{$_.sys}|?{$_}|select -Unique) -join '/'); $stn=(($seg|%{$_.stn}|?{$_}|select -Unique) -join '/')
        $rel=($seg|%{[int]$_.d3dRel}|measure -Sum).Sum; $vrw=@($seg|?{$_.vr -eq '1'}).Count
        $L.Add(('- {0}-{1} +{2:N0}MB | {3} | sys={4} stn={5} d3dRel={6} vr={7}/{8}' -f $rows[$w.i].t,$rows[$w.i+$winN].t,$w.d,$evTxt,$places,$stn,$rel,$vrw,$seg.Count))
    }
    $L.Add('')
    $L.Add('exit:')
    if($meta -and $meta.exitInfo){ foreach($e in @($meta.exitInfo)){$L.Add('- '+$e)} }else{$L.Add('- (no exit info; watcher stopped early or still running)')}
    $L.Add('')
    $L.Add('files:'); $L.Add('- csv: '+$csv); $L.Add('- meta: '+$metaPath)
    $L.Add('- cols: '+$cols)
    [IO.File]::WriteAllText($sumPath,(($L|select -First 60) -join "`n")+"`n",$utf8)
    return $sumPath
}

if($SummarizeCsv){ Write-Summary $SummarizeCsv; return }

$mutex=New-Object Threading.Mutex($false,"Local\EliteMemWatch-$env:USERNAME")
$got=$false; try{$got=$mutex.WaitOne(0)}catch [Threading.AbandonedMutexException]{$got=$true}
if(-not $got){ Log 'another MemWatch already running; exiting.'; return }
try{
    $deadline=(Get-Date).AddSeconds($WaitSeconds); $g=$null
    while(-not $g -and (Get-Date) -lt $deadline){ $g=Get-Process EliteDangerous64 | select -First 1; if(-not $g){Start-Sleep -Seconds 2} }
    if(-not $g){ Log ('game not seen within '+$WaitSeconds+'s; exiting.'); return }
    $gs=$g.StartTime; $gpid=$g.Id; $stamp=$gs.ToString('yyyyMMdd-HHmmss')
    $csv=Join-Path $memDir ('mem-'+$stamp+'.csv'); $metaPath=Join-Path $memDir ('meta-'+$stamp+'.json')
    if(-not (Test-Path -LiteralPath $csv)){ [IO.File]::WriteAllText($csv,$cols+"`r`n",$utf8) }
    $gameVer=''; try{ $gameVer=((Get-Content -LiteralPath (Join-Path $gameDir 'VersionInfo.txt') -Raw | ConvertFrom-Json).Version) }catch{}
    $gpu=(Get-CimInstance Win32_VideoController | ?{$_.Name -notmatch 'Basic|Virtual|Parsec'} | %{$_.Name+' drv '+$_.DriverVersion}) -join '; '
    $meta=[ordered]@{pid=$gpid;gameStart=$gs.ToString('o');watchStart=(Get-Date).ToString('o');interval=$IntervalSec;game=$gameVer;edup=(FileVer (Join-Path $gameDir 'd3d11.dll'));edhm=('EDHM_2DMigoto '+(FileVer (Join-Path $gameDir 'd3d11_edhm.dll')));gpu=$gpu;end=$null;exitInfo=$null}
    [IO.File]::WriteAllText($metaPath,($meta|ConvertTo-Json),$utf8)
    Log ('watching pid='+$gpid+' start='+$gs.ToString('HH:mm:ss')+' csv='+$csv)

    $jState=@{pos=0}; $jFile=$null; $dState=@{pos=0;skipOnShrink=$true}; $cState=@{pos=0;skipOnShrink=$true}
    $dState.pos=Get-Len $d3dLog
    $cState.pos=Get-Len $crumbs
    $lastEv='';$sys='';$stn='';$ovlPids=@();$n=0;$crumbCrash=@()
    while($true){
        $g=Get-Process -Id $gpid; if(-not $g -or $g.HasExited){break}
        $now=Get-Date
        # journal: newest file for this session; first pass reads the whole file so system/station are known
        $jf=Get-ChildItem -LiteralPath $jDir -Filter 'Journal*.log' | ?{$_.LastWriteTime -ge $gs.AddMinutes(-1)} | sort LastWriteTime -Descending | select -First 1
        if($jf -and ($null -eq $jFile -or $jf.FullName -ne $jFile)){ $jFile=$jf.FullName; $jState.pos=0 }
        $evN=0; $evAgg=@{}
        if($jFile){
            $txt=Read-New $jFile $jState
            if($txt){ foreach($line in ($txt -split "`n")){
                if($line -match '"event":"([^"]+)"'){ $e=$matches[1]; $evN++; $evAgg[$e]=[int]$evAgg[$e]+1; $lastEv=$e
                    if($line -match '"StarSystem":"([^"]*)"'){$sys=$matches[1]}
                    if(($e -eq 'Docked' -or ($e -eq 'Location' -and $line -match '"Docked":true')) -and $line -match '"StationName":"([^"]*)"'){$stn=$matches[1]}
                    if($e -in 'Undocked','FSDJump','SupercruiseEntry','CarrierJump'){ if($e -ne 'CarrierJump'){$stn=''} } } } }
            if($n -eq 0){ $evN=0; $evAgg=@{} }  # first pass = backlog, not "since last sample"
        }
        $evs=(($evAgg.GetEnumerator()|sort Value -Descending|select -First 8|%{(Clean $_.Key)+':'+$_.Value}) -join ';')
        # 3DMigoto/EDHM log: config reloads and key toggles since last sample
        $d3dRel=0;$d3dKey=0; $dt=Read-New $d3dLog $dState
        if($dt){ $d3dRel=([regex]::Matches($dt,'Reloaded config')).Count; $d3dKey=([regex]::Matches($dt,'User key (de)?activation')).Count }
        # ED-UP breadcrumbs: notable lines (exceptions, attach/exit, reset/error) since last sample
        $edvr=0; $ct=Read-New $crumbs $cState
        if($ct){ foreach($line in ($ct -split "`n")){ if($line -match 'UNHANDLED|crash: thread|DllMain|process exit|reset|lost|error|fail'){ $edvr++; if($line -match 'UNHANDLED|crash: (thread|unwind frame=0x0)'){$crumbCrash+=(($line -replace '^\d+ ','').Trim())} } } }
        $os=Get-CimInstance Win32_OperatingSystem -Property TotalVirtualMemorySize,FreeVirtualMemory
        $comGB=[math]::Round(($os.TotalVirtualMemorySize-$os.FreeVirtualMemory)/1MB,2); $limGB=[math]::Round($os.TotalVirtualMemorySize/1MB,2)
        $ded='';$sh=''
        try{ $cs=(Get-Counter -Counter @("\GPU Process Memory(pid_$($gpid)_*)\Dedicated Usage","\GPU Process Memory(pid_$($gpid)_*)\Shared Usage") -ErrorAction Stop).CounterSamples
             $ded=[math]::Round((($cs|?{$_.Path -match 'dedicated usage$'}|measure CookedValue -Sum).Sum)/1MB); $sh=[math]::Round((($cs|?{$_.Path -match 'shared usage$'}|measure CookedValue -Sum).Sum)/1MB) }catch{}
        $vr=if(Get-Process vrserver,vrmonitor){1}else{0}
        $edmc=Get-Process EDMarketConnector | select -First 1; $obs=Get-Process obs64 | select -First 1
        if(($n % 10) -eq 0 -or -not $ovlPids -or -not (Get-Process -Id $ovlPids)){ $ovlPids=@(Get-CimInstance Win32_Process -Filter "Name='python.exe' OR Name='pythonw.exe'" -Property ProcessId,CommandLine | ?{$_.CommandLine -match 'ModernOverlay|overlay_client|EDMCModernOverlay'} | %{[int]$_.ProcessId}) }
        $ovl=if($ovlPids){[math]::Round(((Get-Process -Id $ovlPids | measure PrivateMemorySize64 -Sum).Sum)/1MB)}else{''}
        $row=@($now.ToString('HH:mm:ss'),[math]::Round(($now-$gs).TotalMinutes,1),[math]::Round($g.PrivateMemorySize64/1MB),[math]::Round($g.WorkingSet64/1MB),[math]::Round($g.VirtualMemorySize64/1MB),$g.HandleCount,$g.Threads.Count,$comGB,$limGB,$ded,$sh,$vr,(Clean $lastEv),(Clean $sys),(Clean $stn),$evN,$evs,$d3dRel,$d3dKey,$edvr,$(if($edmc){[math]::Round($edmc.PrivateMemorySize64/1MB)}else{''}),$ovl,$(if($obs){[math]::Round($obs.PrivateMemorySize64/1MB)}else{''})) -join ','
        try{[IO.File]::AppendAllText($csv,$row+"`r`n",$utf8)}catch{}
        $n++
        # sleep in short steps so exit is noticed quickly
        $until=$now.AddSeconds($IntervalSec); while((Get-Date) -lt $until){ if(-not (Get-Process -Id $gpid)){break}; Start-Sleep -Seconds 2 }
    }
    $endT=Get-Date
    Start-Sleep -Seconds 8   # let WER write its event
    $info=@(); $crashed=$false
    $wer=Get-WinEvent -FilterHashtable @{LogName='Application';Id=1000;StartTime=$gs} -MaxEvents 20 | ?{$_.Message -match 'EliteDangerous64' -and $_.TimeCreated -ge $endT.AddMinutes(-3)} | select -First 1
    if($wer){ $crashed=$true; $p=$wer.Properties; $info+=('crash: '+$wer.TimeCreated.ToString('HH:mm:ss')+' module='+$p[3].Value+' ver='+$p[4].Value+' code=0x'+$p[6].Value+' offset=0x'+(([string]$p[7].Value) -replace '^0x','').TrimStart('0')) }
    $dmp=Get-ChildItem -LiteralPath (Join-Path $env:LOCALAPPDATA 'CrashDumps') -Filter ('EliteDangerous64.exe.'+$gpid+'.dmp'); if($dmp){$info+=('dump: '+$dmp.FullName+' ('+[math]::Round($dmp.Length/1MB,1)+' MB)')}
    $pop=Get-WinEvent -FilterHashtable @{LogName='System';ProviderName='Application Popup';Id=26;StartTime=$gs} | ?{$_.Message -match 'virtual memory'}
    foreach($e in $pop){$info+=('lowVirtualMemoryPopup: '+$e.TimeCreated.ToString('HH:mm:ss'))}
    foreach($c in ($crumbCrash|select -First 4)){$info+=('edup-breadcrumb: '+$c)}
    $info+=('lastJournalEvent: '+$lastEv)
    $kind=if(-not $crashed){'clean'}elseif($lastEv -eq 'Shutdown'){'crash-after-Shutdown'}else{'crash'}
    $meta.end=$kind; $meta.endTime=$endT.ToString('o'); $meta.exitInfo=$info
    [IO.File]::WriteAllText($metaPath,($meta|ConvertTo-Json -Depth 4),$utf8)
    $s=Write-Summary $csv
    Log ('game exited ('+$kind+'); summary '+$s)
    # retention: keep the newest $Keep sessions
    $old=Get-ChildItem -LiteralPath $memDir -Filter 'mem-*.csv' | sort Name -Descending | select -Skip $Keep
    foreach($o in $old){ $st=$o.BaseName -replace '^mem-',''; foreach($f in @($o.FullName,(Join-Path $memDir ('meta-'+$st+'.json')),(Join-Path $memDir ('summary-'+$st+'.md')))){ Remove-Item -LiteralPath $f -Force } }
}finally{ try{$mutex.ReleaseMutex()}catch{}; $mutex.Dispose() }

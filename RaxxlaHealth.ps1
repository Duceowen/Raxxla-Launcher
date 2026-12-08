# Shared health checks for companion tools. Dot-source this file; it only defines functions.
# Used by RaxxlaLauncher.ps1 (before launch, on tools that are already running) and by
# CloseCompanionsWhenEliteExits.ps1 (after Elite exits, on tools that will not close).
#
# Nothing here closes a tool on its own. The callers decide, and they only force-close OBS
# when its log shows it is not recording, streaming or saving a replay.

$script:RaxxlaGpuErrorPattern = 'Device Removed Reason|failed to open shared handle|SubmitInput timed out|Error encoding with encoder|Device Remove/Reset'

function Get-RaxxlaObsLogDir([string]$ObsExe) {
    # Portable OBS keeps its settings next to the install; a normal install keeps them in %APPDATA%.
    if ($ObsExe) {
        try {
            $root = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $ObsExe))
            foreach ($m in @('portable_mode', 'portable_mode.txt', 'obs_portable_mode', 'obs_portable_mode.txt')) {
                if (Test-Path -LiteralPath (Join-Path $root $m)) { return (Join-Path $root 'config\obs-studio\logs') }
            }
        } catch {}
    }
    return (Join-Path $env:APPDATA 'obs-studio\logs')
}

function Get-RaxxlaObsLogFile([System.Diagnostics.Process]$Process, [string]$LogDir = '') {
    # OBS names each log after the moment it started, so pick the log whose name is closest to the process start.
    $exe = $null
    try { $exe = $Process.Path } catch {}
    $dir = if ($LogDir) { $LogDir } else { Get-RaxxlaObsLogDir $exe }
    if (-not (Test-Path -LiteralPath $dir)) { return $null }
    $files = @(Get-ChildItem -LiteralPath $dir -Filter '*.txt' -File -ErrorAction SilentlyContinue)
    if (-not $files.Count) { return $null }
    $start = $null
    try { $start = $Process.StartTime } catch {}
    if (-not $start) { return ($files | Sort-Object LastWriteTime -Descending | Select-Object -First 1).FullName }
    $best = $null
    $bestGap = [double]::MaxValue
    foreach ($f in $files) {
        $m = [regex]::Match($f.BaseName, '^(\d{4}-\d{2}-\d{2} \d{2}-\d{2}-\d{2})')
        if (-not $m.Success) { continue }
        $t = [datetime]::ParseExact($m.Groups[1].Value, 'yyyy-MM-dd HH-mm-ss', [Globalization.CultureInfo]::InvariantCulture)
        $gap = [Math]::Abs(($t - $start).TotalSeconds)
        if ($gap -lt $bestGap) { $bestGap = $gap; $best = $f }
    }
    if ($best -and $bestGap -le 300) { return $best.FullName }
    $recent = @($files | Where-Object { $_.LastWriteTime -ge $start } | Sort-Object LastWriteTime -Descending | Select-Object -First 1)
    if ($recent.Count) { return $recent[0].FullName }
    return $null
}

function Read-RaxxlaObsLog([string]$Path) {
    # Reads the log OBS is still writing (shared read) and works out what OBS is doing right now.
    $r = [pscustomobject]@{
        Path = $Path; Read = $false
        Recording = $false; Streaming = $false; ReplayBuffer = $false; SavingReplay = $false
        GpuErrors = 0; FirstGpuError = ''
    }
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return $r }
    $fs = $null
    $sr = $null
    try {
        $fs = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
        $sr = New-Object IO.StreamReader($fs)
        $gpu = New-Object Text.RegularExpressions.Regex($script:RaxxlaGpuErrorPattern)
        while ($null -ne ($line = $sr.ReadLine())) {
            if ($line.Contains('==== Recording Start')) { $r.Recording = $true }
            elseif ($line.Contains('==== Recording Stop')) { $r.Recording = $false }
            elseif ($line.Contains('==== Streaming Start')) { $r.Streaming = $true }
            elseif ($line.Contains('==== Streaming Stop')) { $r.Streaming = $false }
            elseif ($line.Contains('==== Replay Buffer Start')) { $r.ReplayBuffer = $true }
            elseif ($line.Contains('==== Replay Buffer Stop')) { $r.ReplayBuffer = $false; $r.SavingReplay = $false }
            elseif ($line.Contains('Saving replay buffer')) { $r.SavingReplay = $true }
            elseif ($line.Contains('Wrote replay buffer')) { $r.SavingReplay = $false }
            elseif ($line.Contains('==== Shutting down')) { $r.Recording = $false; $r.Streaming = $false; $r.ReplayBuffer = $false; $r.SavingReplay = $false }
            if ($gpu.IsMatch($line)) {
                $r.GpuErrors++
                if (-not $r.FirstGpuError) { $r.FirstGpuError = $line.Trim() }
            }
        }
        $r.Read = $true
    } catch {
        $r.Read = $false
    } finally {
        if ($sr) { $sr.Dispose() }
        if ($fs) { $fs.Dispose() }
    }
    return $r
}

function Get-RaxxlaGpuResets([datetime]$Since) {
    # Windows files a Kernel_141 / Kernel_117 (and similar) report each time it resets a hung graphics driver.
    $found = @()
    foreach ($d in @((Join-Path $env:ProgramData 'Microsoft\Windows\WER\ReportArchive'), (Join-Path $env:ProgramData 'Microsoft\Windows\WER\ReportQueue'))) {
        if (-not (Test-Path -LiteralPath $d)) { continue }
        foreach ($f in @(Get-ChildItem -LiteralPath $d -Directory -Filter 'Kernel_*' -ErrorAction SilentlyContinue)) {
            if ($f.Name -match '^Kernel_(117|141|1a8|1b8)_' -and $f.CreationTime -gt $Since) { $found += $f.CreationTime }
        }
    }
    # A reset usually files two reports seconds apart; count them once.
    $resets = @()
    foreach ($t in @($found | Sort-Object)) {
        if (-not $resets.Count -or ($t - $resets[-1]).TotalSeconds -gt 60) { $resets += $t }
    }
    return @($resets)
}

function Test-RaxxlaHung([int]$ProcessId, [int]$Seconds = 6) {
    # True only when the tool's window stays "Not Responding" for the whole check. Tray-only tools count as responding.
    $deadline = (Get-Date).AddSeconds($Seconds)
    do {
        $p = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
        if (-not $p) { return $false }
        if ($p.Responding) { return $false }
        Start-Sleep -Milliseconds 500
    } while ((Get-Date) -lt $deadline)
    return $true
}

function Get-RaxxlaObsHealth([System.Diagnostics.Process]$Process, [string]$LogDir = '', [int]$HungSeconds = 4) {
    $h = [pscustomobject]@{ Healthy = $true; LogRead = $false; Busy = $false; BusyWhat = ''; Problems = @(); LogPath = $null }
    $st = Read-RaxxlaObsLog (Get-RaxxlaObsLogFile $Process $LogDir)
    $h.LogPath = $st.Path
    $h.LogRead = $st.Read
    $busy = @()
    if ($st.Recording) { $busy += 'recording' }
    if ($st.Streaming) { $busy += 'streaming' }
    if ($st.SavingReplay) { $busy += 'saving a replay' }
    if ($busy.Count) { $h.Busy = $true; $h.BusyWhat = ($busy -join ' and ') }
    $problems = @()
    if ($st.GpuErrors -gt 0) { $problems += ('its log has ' + $st.GpuErrors + ' graphics errors, first: ' + $st.FirstGpuError) }
    $start = $null
    try { $start = $Process.StartTime } catch {}
    if ($start) {
        $resets = @(Get-RaxxlaGpuResets $start)
        if ($resets.Count) { $problems += ('Windows reset the graphics driver after OBS started (' + (($resets | ForEach-Object { $_.ToString('MMM d h:mm tt') }) -join ', ') + ')') }
    }
    if ($HungSeconds -gt 0 -and (Test-RaxxlaHung $Process.Id $HungSeconds)) { $problems += 'it is not responding' }
    $h.Problems = @($problems)
    if ($problems.Count) { $h.Healthy = $false }
    return $h
}

function Invoke-RaxxlaTaskKill([int]$ProcessId, [switch]$Force) {
    $exe = Join-Path $env:SystemRoot 'System32\taskkill.exe'
    $a = @()
    if ($Force) { $a += '/F' }
    $a += '/PID'
    $a += [string]$ProcessId
    # taskkill writes to stderr when a tool refuses a polite close; under 'Stop' Windows PowerShell would throw on that.
    $ErrorActionPreference = 'Continue'
    try { & $exe @a 2>&1 | Out-Null } catch {}
}

function Test-RaxxlaSameProcess([int]$ProcessId, $StartTime) {
    # Guards against Windows reusing a process id for something else.
    $p = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
    if (-not $p) { return $false }
    if ($null -eq $StartTime) { return $true }
    try { return ($p.StartTime -eq $StartTime) } catch { return $false }
}

function Stop-RaxxlaProcess([int]$ProcessId, $StartTime = $null, [int]$GraceSec = 20, [switch]$AllowForce) {
    # Returns gone (already exited), closed (closed when asked), forced, or still-open.
    if (-not (Test-RaxxlaSameProcess $ProcessId $StartTime)) { return 'gone' }
    if ($GraceSec -gt 0) {
        Invoke-RaxxlaTaskKill $ProcessId
        $deadline = (Get-Date).AddSeconds($GraceSec)
        $second = (Get-Date).AddSeconds([Math]::Max(1, [int]($GraceSec / 2)))
        $sentSecond = $false
        while ((Get-Date) -lt $deadline) {
            Start-Sleep -Milliseconds 500
            if (-not (Test-RaxxlaSameProcess $ProcessId $StartTime)) { return 'closed' }
            if (-not $sentSecond -and (Get-Date) -ge $second) { Invoke-RaxxlaTaskKill $ProcessId; $sentSecond = $true }
        }
    }
    if (-not $AllowForce) { return 'still-open' }
    Invoke-RaxxlaTaskKill $ProcessId -Force
    $deadline = (Get-Date).AddSeconds(5)
    while ((Get-Date) -lt $deadline) {
        if (-not (Test-RaxxlaSameProcess $ProcessId $StartTime)) { return 'forced' }
        Start-Sleep -Milliseconds 250
    }
    return 'still-open'
}

function Show-RaxxlaPopup([string]$Text, [switch]$YesNo) {
    # A top-most message box, so it shows even from the hidden close watcher.
    # Set RAXXLA_NO_POPUP=1 to skip it (tests); YesNo then answers No, the safe choice.
    if ($env:RAXXLA_NO_POPUP -eq '1') { if ($YesNo) { return 'No' } else { return 'OK' } }
    try {
        Add-Type -AssemblyName System.Windows.Forms
        $buttons = if ($YesNo) { [System.Windows.Forms.MessageBoxButtons]::YesNo } else { [System.Windows.Forms.MessageBoxButtons]::OK }
        $answer = [System.Windows.Forms.MessageBox]::Show($Text, 'Raxxla', $buttons, [System.Windows.Forms.MessageBoxIcon]::Warning,
            [System.Windows.Forms.MessageBoxDefaultButton]::Button1, [System.Windows.Forms.MessageBoxOptions]::DefaultDesktopOnly)
        return [string]$answer
    } catch {
        if ($YesNo) { return 'No' } else { return 'OK' }
    }
}

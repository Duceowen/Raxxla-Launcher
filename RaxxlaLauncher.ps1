[CmdletBinding()]
param(
    [switch]$DetectOnly,
    [switch]$UpdateOnly,
    [switch]$NoUpdate,
    [switch]$Gui,
    [ValidateSet('Auto','Pad','Sticks','KeyboardMouse')][string]$Mode = 'Auto',
    [ValidateSet('Auto','Flat','VR')][string]$View = 'Auto',
    [ValidateSet('Steam','Epic','Frontier')][string]$Store = 'Steam',
    [string]$Account = '',
    [ValidateRange(1,4)][int]$Instances = 1,
    [ValidateSet('Minimal','Core','Exploration','SRV','VR','EDCoPilot','Custom')][string]$Preset = 'Minimal',
    [string[]]$Tools = @(),
    [switch]$NoTools
)
$ErrorActionPreference = 'Stop'
$base = $PSScriptRoot
$launcher = Join-Path $base 'EliteLaunch.ps1'
$configPath = Join-Path $base 'RaxxlaConfig.json'
$config = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json

function Ensure-RaxxlaConfigDefaults {
    param([object]$Cfg, [string]$Path)
    $changed = $false
    if (-not $Cfg.settings) { $Cfg | Add-Member -NotePropertyName settings -NotePropertyValue ([pscustomobject]@{}) -Force; $changed = $true }
    $s = $Cfg.settings
    $defaults = @{
        last_account = [string]($Cfg.accounts | Select-Object -First 1 -ExpandProperty name)
        last_mode = 'Auto'
        last_view = 'Auto'
        last_store = 'Steam'
        last_instances = 1
        selected_tools = @()
        launch_order = @($Cfg.accounts | ForEach-Object { [string]$_.name })
        update_policy = 'off'
        obs_scene = ''
        obs_scene_collection = ''
        skip_intro_videos = $false
        edup_install_prompted = $false
        edup_tuning_profile = ''
        edup_default_tuning_applied = $false
        edup_performance_prompted = $false
        edmc_sandbox_mode = $true
    }
    foreach ($k in $defaults.Keys) {
        if (-not ($s.PSObject.Properties.Name -contains $k)) {
            $s | Add-Member -NotePropertyName $k -NotePropertyValue $defaults[$k] -Force
            $changed = $true
        }
    }
    # Normalize store values
    foreach ($a in @($Cfg.accounts)) {
        if (-not ($a.PSObject.Properties.Name -contains 'store') -or [string]::IsNullOrWhiteSpace([string]$a.store)) {
            $a | Add-Member -NotePropertyName store -NotePropertyValue 'Steam' -Force; $changed = $true
        }
        if (-not ($a.PSObject.Properties.Name -contains 'priority')) {
            $a | Add-Member -NotePropertyName priority -NotePropertyValue 100 -Force; $changed = $true
        }
    }
    # Migrate away from removed OKB/HWiNFO artifacts
    if ($Cfg.tools) {
        $before = @($Cfg.tools).Count
        $Cfg.tools = @($Cfg.tools | Where-Object { $_.name -notin @('OpenKneeboard','HWiNFO','HWiNFO64') })
        if (@($Cfg.tools).Count -ne $before) { $changed = $true }
    }
    if ($Cfg.presets) {
        foreach ($p in @($Cfg.presets.PSObject.Properties)) {
            $arr = @($p.Value)
            $filtered = @($arr | Where-Object { $_ -notin @('OpenKneeboard','HWiNFO','HWiNFO64') })
            if ($filtered.Count -ne $arr.Count) { $p.Value = $filtered; $changed = $true }
        }
    }
    if ($changed) {
        [IO.File]::WriteAllText($Path, ($Cfg | ConvertTo-Json -Depth 12), (New-Object Text.UTF8Encoding($false)))
    }
    return $Cfg
}

function Save-RaxxlaGuiSettings([hashtable]$Values) {
    foreach ($k in $Values.Keys) {
        $config.settings | Add-Member -NotePropertyName $k -NotePropertyValue $Values[$k] -Force
    }
    [IO.File]::WriteAllText($configPath, ($config | ConvertTo-Json -Depth 12), (New-Object Text.UTF8Encoding($false)))
}

$config = Ensure-RaxxlaConfigDefaults -Cfg $config -Path $configPath
$settings = $config.settings
$edup = $settings.edup_exe
$gameDir = $settings.game_dir
$edmcRoot = $settings.edmc_root
$edmcExe = $settings.edmc_exe
$obsExe = $settings.obs_exe
$ccExe = $settings.command_center
$psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$watcherPath = Join-Path $base 'CloseSidewinderWhenEliteExits.ps1'
$overlayHelper = Join-Path $base 'Set-ModernOverlayStandalone.ps1'
. (Join-Path $base 'RaxxlaProfileManager.ps1')

$logDir = Join-Path $base 'logs'
[IO.Directory]::CreateDirectory($logDir) | Out-Null
$log = Join-Path $logDir ('raxxla-' + (Get-Date -Format 'yyyyMMdd') + '.log')
function Log([string]$s) { Add-Content -LiteralPath $log -Encoding UTF8 -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + ' ' + $s) }

function Test-XInput {
    if (-not ('Raxxla.XInput' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace Raxxla {
  public static class XInput {
    [DllImport("xinput1_4.dll", EntryPoint="XInputGetState")] static extern uint S14(uint i, IntPtr state);
    [DllImport("xinput1_3.dll", EntryPoint="XInputGetState")] static extern uint S13(uint i, IntPtr state);
    [DllImport("xinput9_1_0.dll", EntryPoint="XInputGetState")] static extern uint S91(uint i, IntPtr state);
    public static uint Check(uint i) {
      IntPtr state = Marshal.AllocHGlobal(64);
      try {
        try { return S14(i, state); } catch (DllNotFoundException) {} catch (EntryPointNotFoundException) {}
        try { return S13(i, state); } catch (DllNotFoundException) {} catch (EntryPointNotFoundException) {}
        return S91(i, state);
      } finally { Marshal.FreeHGlobal(state); }
    }
  }
}
'@
    }
    $slots = @()
    foreach ($i in 0..3) { if ([Raxxla.XInput]::Check([uint32]$i) -eq 0) { $slots += $i } }
    return $slots
}

function Test-FlightSticks {
    $devices = @(Get-PnpDevice -Class HIDClass -PresentOnly -ErrorAction SilentlyContinue | Where-Object {
        $_.InstanceId -match 'VID_044F|VID_06A3|VID_046D' -or
        $_.FriendlyName -match 'joystick|flightstick|throttle|hotas|stick'
    })
    $target = @(Get-Process TARGETGUI -ErrorAction SilentlyContinue)
    return (@($devices).Count -gt 0) -or (@($target).Count -gt 0)
}

function Parse-EdUpTag([string]$tag) {
    if ($tag -match '^v?(\d+)\.(\d+)\.(\d+)(?:[-.]?(rc|beta)\.?(\d+))?') {
        $rank = 3
        if ($Matches[4] -eq 'rc') { $rank = 2 } elseif ($Matches[4] -eq 'beta') { $rank = 1 }
        $num = 0
        if ($Matches[5]) { $num = [int]$Matches[5] }
        return [pscustomobject]@{ Tag=$tag; Major=[int]$Matches[1]; Minor=[int]$Matches[2]; Patch=[int]$Matches[3]; Rank=$rank; Num=$num }
    }
    return $null
}

function Get-CurrentEdUpVersion {
    try {
        $ini = Join-Path (Split-Path -Parent $edup) 'launcher.ini'
        $hash = ((Get-Content -LiteralPath $ini | Where-Object { $_ -match '^current_manifest=' } | Select-Object -First 1) -replace '^current_manifest=','')
        if (-not $hash) { return $null }
        $manifest = Join-Path (Split-Path -Parent $edup) ('manifests\' + $hash + '.json')
        if (-not (Test-Path -LiteralPath $manifest)) { return $null }
        $j = Get-Content -LiteralPath $manifest -Raw | ConvertFrom-Json
        return Parse-EdUpTag ([string]$j.version)
    } catch { return $null }
}

function Get-NewestEdUpRelease {
    try {
        $releases = Invoke-RestMethod -Uri 'https://api.github.com/repos/characterecho-sean/ed-unofficial-patch/releases?per_page=30' -Headers @{ 'User-Agent'='RaxxlaLauncher' } -TimeoutSec 25
        $parsed = @()
        foreach ($r in @($releases)) {
            if ($r.draft) { continue }
            $v = Parse-EdUpTag ([string]$r.tag_name)
            if (-not $v) { continue }
            $zip = @($r.assets | Where-Object { $_.name -match '\.zip$' } | Select-Object -First 1)
            $v | Add-Member -NotePropertyName ZipUrl -NotePropertyValue $(if ($zip.Count) { $zip[0].browser_download_url } else { '' })
            $v | Add-Member -NotePropertyName ReleaseTag -NotePropertyValue ([string]$r.tag_name)
            $parsed += $v
        }
        return ($parsed | Sort-Object Major,Minor,Patch,Rank,Num -Descending | Select-Object -First 1)
    } catch { Log ('WARNING: GitHub release check failed: ' + $_.Exception.Message); return $null }
}

function Test-Newer([object]$newest, [object]$current) {
    if (-not $newest) { return $false }
    if (-not $current) { return $true }
    foreach ($field in @('Major','Minor','Patch','Rank','Num')) {
        $a = [int]$newest.$field; $b = [int]$current.$field
        if ($a -gt $b) { return $true }
        if ($a -lt $b) { return $false }
    }
    return $false
}

function Apply-EdUpPayload([object]$release) {
    if (-not $release.ZipUrl) { throw 'Newest release has no zip asset.' }
    $tmp = Join-Path $env:TEMP ('raxxla-edup-' + [guid]::NewGuid().ToString('N'))
    [IO.Directory]::CreateDirectory($tmp) | Out-Null
    $zip = Join-Path $tmp 'edup.zip'
    Invoke-WebRequest -Uri $release.ZipUrl -OutFile $zip -Headers @{ 'User-Agent'='RaxxlaLauncher' } -TimeoutSec 300
    $seven = 'C:\pinokio\bin\miniforge\Library\bin\7z.exe'
    if (-not (Test-Path -LiteralPath $seven)) { $seven = '7z' }
    & $seven x $zip ('-o' + $tmp) -y | Out-Null
    $payload = @(Get-ChildItem -LiteralPath $tmp -Directory | Where-Object { $_.Name -match '^ed-up-' } | Select-Object -First 1)
    if (-not $payload.Count) { throw 'Could not find unpacked ed-up payload.' }
    Log ('Installing ED-UP payload ' + $release.ReleaseTag)
    & $edup --channel rc --payload $payload[0].FullName --install --dir $gameDir --store steam --scope both 2>&1 | ForEach-Object { Log ('ED-UP: ' + $_) }
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

function Invoke-EdUpUpdate {
    if (-not (Test-Path -LiteralPath $edup)) { return }
    try {
        $check = (& $edup --channel rc --check-update 2>&1 | Out-String).Trim()
        Log ('ED-UP rc check: ' + ($check -replace "`r?`n", ' | '))
        if ($check -notmatch 'up to date' -and $check -match 'update available') {
            & $edup --channel rc --update --install --dir $gameDir --store steam --scope both 2>&1 | ForEach-Object { Log ('ED-UP: ' + $_) }
        }
        $current = Get-CurrentEdUpVersion
        $newest = Get-NewestEdUpRelease
        if ($current) { Log ('ED-UP installed=' + $current.Tag) }
        if ($newest) {
            Log ('ED-UP newest=' + $newest.ReleaseTag)
            if (Test-Newer $newest $current) { Apply-EdUpPayload $newest }
        }
    } catch { Log ('WARNING: ED-UP update failed: ' + $_.Exception.Message) }
}

function Get-RaxxlaMoviesDir([string]$GameDir) {
    if ([string]::IsNullOrWhiteSpace($GameDir)) { return $null }
    foreach ($c in @(
        (Join-Path $GameDir 'Products\elite-dangerous-odyssey-64\Movies'),
        (Join-Path $GameDir 'Products\elite-dangerous-64\Movies')
    )) { if (Test-Path -LiteralPath $c) { return $c } }
    return $null
}

function Set-RaxxlaIntroVideosSkip([bool]$Enable, [string]$GameDir) {
    $movies = Get-RaxxlaMoviesDir $GameDir
    if (-not $movies) { Log 'SKIP-VIDEOS: Movies dir not found; skipped.'; return }
    $targets = @('FrontEnd0.webm','FrontEnd1.webm','FrontEndA.webm','Ident_Frontier_Arena.webm','Ident_Frontier_EliteHorizons.webm','Ident_Frontier_EliteNeutral.webm','intro_temp.webm','SalvationFinale.webm','TWStargoid.webm','UPDATE_14_INTRO.webm')
    foreach ($t in $targets) {
        $p = Join-Path $movies $t
        $bak = $p + '.raxxla_skip'
        if ($Enable) {
            if (Test-Path -LiteralPath $p) { try { Move-Item -LiteralPath $p -Destination $bak -Force; Log ('SKIP-VIDEOS: disabled ' + $t) } catch { Log ('SKIP-VIDEOS WARN: ' + $_.Exception.Message) } }
        } else {
            if ((Test-Path -LiteralPath $bak) -and -not (Test-Path -LiteralPath $p)) { try { Move-Item -LiteralPath $bak -Destination $p -Force; Log ('SKIP-VIDEOS: restored ' + $t) } catch { Log ('SKIP-VIDEOS WARN: ' + $_.Exception.Message) } }
        }
    }
}

function Apply-RaxxlaEdUpDefaultTuning([string]$GameDir, [switch]$Force) {
    try {
        $s = $config.settings
        $applied = $false
        if ($s.PSObject.Properties['edup_default_tuning_applied']) { $applied = [bool]$s.edup_default_tuning_applied }
        if ($applied -and -not $Force) { Log 'ED-UP performance tuning already applied; leaving user settings alone.'; return }
        $default = Join-Path $base 'defaults\edup\edup-flat.ini'
        $targetDir = Join-Path $env:LOCALAPPDATA 'EDUP\elite-dangerous-odyssey-64-steam'
        $target = Join-Path $targetDir 'edup-flat.ini'
        if (Test-Path -LiteralPath $default) {
            [IO.Directory]::CreateDirectory($targetDir) | Out-Null
            Copy-Item -LiteralPath $default -Destination $target -Force
            Log 'Applied Raxxla ED-UP performance tuning profile (edup-flat.ini).'
        }
        $gfxDir = Join-Path $env:LOCALAPPDATA 'Frontier Developments\Elite Dangerous\Options\Graphics'
        $fxcfg = Join-Path $gfxDir 'Custom.4.4.fxcfg'
        if (Test-Path -LiteralPath $fxcfg) {
            $xml = [IO.File]::ReadAllText($fxcfg)
            $xml2 = [regex]::Replace($xml, '<SSAAMultiplier>[^<]+</SSAAMultiplier>', '<SSAAMultiplier>0.850000</SSAAMultiplier>')
            if ($xml2 -ne $xml) { [IO.File]::WriteAllText($fxcfg, $xml2, (New-Object Text.UTF8Encoding($false))); Log 'Set SSAAMultiplier=0.85 in Custom.4.4.fxcfg' }
        }
        $s | Add-Member -NotePropertyName edup_default_tuning_applied -NotePropertyValue $true -Force
        [IO.File]::WriteAllText($configPath, ($config | ConvertTo-Json -Depth 12), (New-Object Text.UTF8Encoding($false)))
    } catch { Log ('ED-UP default tuning apply failed: ' + $_.Exception.Message) }
}

function Ensure-EdUpEdhmChain([string]$GameDir) {
    try {
        if (-not $GameDir -or -not (Test-Path -LiteralPath $GameDir)) { return }
        $edhmDll = Join-Path $GameDir 'd3d11_edhm.dll'
        if (-not (Test-Path -LiteralPath $edhmDll)) { return }

        $targets = @()
        # Game dir: edup.ini (flat/fallback) and edvr.ini (VR)
        foreach ($n in @('edup.ini','edvr.ini','edup-flat.ini')) {
            $p = Join-Path $GameDir $n
            if (Test-Path -LiteralPath $p) { $targets += $p }
        }
        # Local ED-UP profile dirs (%LOCALAPPDATA%\EDUP\*\edup*.ini)
        $edupLocal = Join-Path $env:LOCALAPPDATA 'EDUP'
        if (Test-Path -LiteralPath $edupLocal) {
            Get-ChildItem -LiteralPath $edupLocal -Directory -ErrorAction SilentlyContinue | ForEach-Object {
                foreach ($n in @('edup.ini','edup-flat.ini','edvr.ini')) {
                    $p = Join-Path $_.FullName $n
                    if (Test-Path -LiteralPath $p) { $targets += $p }
                }
            }
        }

        $targets = @($targets | Select-Object -Unique)
        foreach ($path in $targets) {
            $text = [IO.File]::ReadAllText($path)
            # Only touch files that have a real_dll setting (ED-UP inis)
            if ($text -notmatch '(?m)^\s*real_dll\s*=') { continue }
            if ($text -match '(?m)^\s*real_dll\s*=\s*d3d11_edhm\.dll\s*$') { continue }

            $wasRO = (Get-Item -LiteralPath $path).IsReadOnly
            if ($wasRO) { Set-ItemProperty -LiteralPath $path -Name IsReadOnly -Value $false }
            $new = [regex]::Replace($text, '(?m)^(\s*real_dll\s*=\s*).*$','${1}d3d11_edhm.dll')
            if ($new -ne $text) {
                [IO.File]::WriteAllText($path, $new, (New-Object Text.UTF8Encoding($false)))
                Log ('ED-UP EDHM chain enforced: ' + $path)
            }
            if ($wasRO) { Set-ItemProperty -LiteralPath $path -Name IsReadOnly -Value $true }
        }
    } catch { Log ('ED-UP EDHM chain check failed: ' + $_.Exception.Message) }
}

function Ensure-EdUpInstalledOrPrompt {
    $s = $config.settings
    $prompted = $false
    if ($s.PSObject.Properties['edup_install_prompted']) { $prompted = [bool]$s.edup_install_prompted }
    $perfPrompted = $false
    if ($s.PSObject.Properties['edup_performance_prompted']) { $perfPrompted = [bool]$s.edup_performance_prompted }
    $perfApplied = $false
    if ($s.PSObject.Properties['edup_default_tuning_applied']) { $perfApplied = [bool]$s.edup_default_tuning_applied }

    if (Test-Path -LiteralPath $edup) {
        if (-not $perfPrompted -and -not $perfApplied) {
            try {
                Add-Type -AssemblyName System.Windows.Forms | Out-Null
                $msg = "ED-UP detected.`n`nApply Raxxla Performance Mode once?`n`nThis sets ED-UP FPS tuning profile + in-game Supersampling 0.85. It is a one-time setup; your settings won't be changed again unless you choose to."
                $res = [System.Windows.Forms.MessageBox]::Show($msg, 'ED-UP Performance Mode', 'YesNo', 'Question')
                $s | Add-Member -NotePropertyName edup_performance_prompted -NotePropertyValue $true -Force
                [IO.File]::WriteAllText($configPath, ($config | ConvertTo-Json -Depth 12), (New-Object Text.UTF8Encoding($false)))
                if ($res -eq 'Yes') { Apply-RaxxlaEdUpDefaultTuning $gameDir }
            } catch { Log ('ED-UP performance prompt failed: ' + $_.Exception.Message) }
        }
        return $true
    }

    if ($prompted) { return $false }
    try {
        Add-Type -AssemblyName System.Windows.Forms | Out-Null
        $msg = "ED-UP is not installed.`n`nED-UP can improve Elite Dangerous visuals and, with proper tuning, can help performance/FPS.`n`nRaxxla includes an optional Performance Mode profile (ED-UP tuning + Supersampling 0.85). Apply it?`n`nYes = apply Performance Mode now (one-time). No = leave settings as-is. Cancel = learn about ED-UP."
        $res = [System.Windows.Forms.MessageBox]::Show($msg, 'ED-UP / Performance Mode', 'YesNoCancel', 'Question')
        $s | Add-Member -NotePropertyName edup_install_prompted -NotePropertyValue $true -Force
        [IO.File]::WriteAllText($configPath, ($config | ConvertTo-Json -Depth 12), (New-Object Text.UTF8Encoding($false)))
        if ($res -eq 'Yes') { Apply-RaxxlaEdUpDefaultTuning $gameDir }
        elseif ($res -eq 'Cancel') { Start-Process 'https://github.com/ED-UP/ED-UP' | Out-Null }
    } catch { Log ('ED-UP prompt failed: ' + $_.Exception.Message) }
    return $false
}

function Invoke-RaxxlaPreflight([switch]$Apply) {
    $preflight = [string]$config.settings.preflight_script
    if (-not $preflight -or -not (Test-Path -LiteralPath $preflight)) {
        Log 'Preflight update script not configured or missing; skipped.'
        return
    }
    $roots = @()
    $primary = Join-Path ([string]$config.settings.edmc_root) 'plugins'
    if (Test-Path -LiteralPath $primary) { $roots += $primary }
    foreach ($i in 1..4) {
        $rp = 'C:\Users\REDACTED_USER' + $i + '\AppData\Local\EDMarketConnector\plugins'
        if (Test-Path -LiteralPath $rp) { $roots += $rp }
    }
    try {
        $cfgPath = Join-Path $base 'RaxxlaConfig.json'
        if ($Apply) { & $preflight -PluginRoots $roots -SkipEdup -Quiet -ApplyUpdates -ConfigPath $cfgPath }
        else { & $preflight -PluginRoots $roots -SkipEdup -Quiet -ConfigPath $cfgPath }
        $statusFile = Join-Path (Split-Path -Parent $preflight) 'logs\update-status.json'
        if (Test-Path -LiteralPath $statusFile) {
            $status = Get-Content -LiteralPath $statusFile -Raw | ConvertFrom-Json
            Log ('Preflight update check: ' + $status.Count + ' update(s) found')
        }
    } catch { Log ('WARNING: preflight update check failed: ' + $_.Exception.Message) }
}

function Get-RaxxlaPresetTools([string]$Name) {
    if ($Name -eq 'Custom' -and $Tools.Count) { return @($Tools) }
    $prop = $config.presets.PSObject.Properties[$Name]
    if ($prop) { return @($prop.Value) }
    return @()
}

function Initialize-ObsSettings {
    try {
        $ui = Join-Path $env:APPDATA 'obs-studio\user.ini'
        if (Test-Path -LiteralPath $ui) {
            $text = Get-Content -LiteralPath $ui -Raw
            if ($text -match 'ConfirmOnExit=true') {
                Set-Content -LiteralPath $ui -Value ($text -replace 'ConfirmOnExit=true','ConfirmOnExit=false') -NoNewline -Encoding UTF8
                Log 'Turned off OBS ConfirmOnExit.'
            }
        }
        $wsJson = Join-Path $env:APPDATA 'obs-studio\plugin_config\obs-websocket\config.json'
        $edmcToml = Join-Path $env:LOCALAPPDATA 'EDMarketConnector\config.toml'
        if ((Test-Path -LiteralPath $wsJson) -and (Test-Path -LiteralPath $edmcToml)) {
            $line = Get-Content -LiteralPath $edmcToml | Where-Object { $_ -match 'edmc_pvp_bot\.obs\.password|obs\.password' } | Select-Object -First 1
            if ($line -and $line -match '=\s*"(.+)"') {
                $wanted = $Matches[1]
                $ws = Get-Content -LiteralPath $wsJson -Raw | ConvertFrom-Json
                if ($ws.server_password -cne $wanted) {
                    Copy-Item -LiteralPath $wsJson -Destination ($wsJson + '.prev') -Force
                    $ws.server_password = $wanted
                    [IO.File]::WriteAllText($wsJson, ($ws | ConvertTo-Json -Depth 5), (New-Object Text.UTF8Encoding($false)))
                    Log 'Synced OBS WebSocket password to the PvP Bot setting.'
                }
            }
        }
    } catch { Log ('WARNING: OBS settings prep failed: ' + $_.Exception.Message) }
}

function Test-RaxxlaUnhealthyProcess([string]$ProcName) {
    $procs = @(Get-Process -Name $ProcName -ErrorAction SilentlyContinue)
    if (-not $procs.Count) { return @() }
    $closed = @()
    foreach ($p in $procs) {
        $title = [string]$p.MainWindowTitle
        if ($ProcName -eq 'obs64' -and $title -match 'Error|Crash|Safe Mode') {
            Log ('OBS is stuck on "' + $title + '"; closing it so it can restart cleanly.')
            try { [void]$p.CloseMainWindow() } catch {}
            Start-Sleep -Milliseconds 800
            if (-not $p.HasExited) { try { $p.Kill() } catch {} }
            $closed += $p
        }
    }
    return $closed
}

function Invoke-ObsCrashRecovery {
    # OBS can show a crash-recovery dialog after an unclean exit. Choose
    # "Run in Normal Mode" so the replay buffer is actually started.
    try {
        Add-Type -AssemblyName UIAutomationClient
        Add-Type -AssemblyName UIAutomationTypes
        $obs = @(Get-Process -Name obs64 -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowTitle -match 'Crash Detected|Error' })
        if (-not $obs.Count) { return }
        $root = [System.Windows.Automation.AutomationElement]::FromHandle($obs[0].MainWindowHandle)
        $cond = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::NameProperty, 'Run in Normal Mode')
        $button = $root.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $cond)
        if ($button) {
            $invoke = $button.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern)
            $invoke.Invoke()
            Log 'Dismissed OBS crash recovery with Run in Normal Mode.'
        }
    } catch { Log ('WARNING: could not dismiss OBS crash recovery: ' + $_.Exception.Message) }
}

function Start-RaxxlaTools([string[]]$SelectedTools, [string]$JournalDir, [string]$EdmcSandboxLocalAppData='') {
    if ($NoTools) { Log 'Companion tool launching disabled.'; return }
    $names = @($SelectedTools | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
    if (-not $names.Count) { Log 'No companion tools selected.'; return }
    Log ('Companions: ' + ($names -join ', '))

    if ($JournalDir) { $env:RAXXLA_JOURNAL_DIR = $JournalDir }
    $firefox = [string]$settings.firefox_exe
    foreach ($toolName in $names) {
        $tool = @($config.tools | Where-Object { $_.name -eq $toolName } | Select-Object -First 1)
        if (-not $tool.Count) { Log ('WARNING: tool not configured: ' + $toolName); continue }
        $tool = $tool[0]
        $type = [string]$tool.type
        $path = [string]$tool.path
        $argsLine = [string]$tool.args
        $workDir = [string]$tool.workdir
        $url = [string]$tool.url

        if ($type -eq 'install') {
            if (-not (Test-Path -LiteralPath $path)) {
                Log ('SKIP: ' + $toolName + ' installer not found: ' + $path)
                continue
            }
            try {
                & $path 2>&1 | ForEach-Object { Log ($toolName + ': ' + $_) }
                Log ('Installed/checked ' + $toolName)
            } catch {
                Log ('WARNING: ' + $toolName + ' install failed: ' + $_.Exception.Message)
            }
            continue
        }

        if ($type -eq 'url') {
            if (-not (Test-Path -LiteralPath $firefox)) { Log ('WARNING: Firefox not found for ' + $toolName); continue }
            try {
                Start-Process -FilePath $firefox -ArgumentList @('-new-tab', $url) | Out-Null
                Log ('Opened web tool ' + $toolName + ': ' + $url)
            } catch { Log ('WARNING: failed to open ' + $toolName + ': ' + $_.Exception.Message) }
            continue
        }

        if (-not $path -or -not (Test-Path -LiteralPath $path)) {
            if ($url) { Log ('SKIP: ' + $toolName + ' is not installed. Download: ' + $url) } else { Log ('SKIP: ' + $toolName + ' path missing: ' + $path) }
            continue
        }

        if ($toolName -eq 'EDHM' -and $Instances -gt 1) {
            Log 'SKIP: EDHM is single-session only; not launching for multi-instance.'
            continue
        }

        $procName = [IO.Path]::GetFileNameWithoutExtension($path)
        Test-RaxxlaUnhealthyProcess $procName | Out-Null
        if (Get-Process -Name $procName -ErrorAction SilentlyContinue) {
            Log ($toolName + ' already running; skipped.')
            continue
        }
        if ($toolName -eq 'OBS') {
            Initialize-ObsSettings
            $obsScene = ''
            $obsCollection = ''
            if ($config.settings.PSObject.Properties['obs_scene']) { $obsScene = [string]$config.settings.obs_scene }
            if ($config.settings.PSObject.Properties['obs_scene_collection']) { $obsCollection = [string]$config.settings.obs_scene_collection }
            if ($obsCollection -and $argsLine -notmatch '(?i)(^|\s)--collection(\s|$)') { $argsLine = ($argsLine + ' --collection "' + $obsCollection.Replace('"','') + '"').Trim() }
            if ($obsScene -and $argsLine -notmatch '(?i)(^|\s)--scene(\s|$)') { $argsLine = ($argsLine + ' --scene "' + $obsScene.Replace('"','') + '"').Trim() }
        }

        try {
            if ($toolName -eq 'EDMC' -and $EdmcSandboxLocalAppData) {
                $psi = New-Object System.Diagnostics.ProcessStartInfo
                $psi.FileName = $path
                if ($workDir -and (Test-Path -LiteralPath $workDir)) { $psi.WorkingDirectory = $workDir } else { $psi.WorkingDirectory = Split-Path -Parent $path }
                if ($argsLine) { $psi.Arguments = $argsLine }
                $psi.UseShellExecute = $false
                $psi.EnvironmentVariables['LOCALAPPDATA'] = $EdmcSandboxLocalAppData
                $p = [System.Diagnostics.Process]::Start($psi)
            } elseif ($type -eq 'app') {
                $p = Start-Process -FilePath $path -PassThru
            } elseif ($workDir -and (Test-Path -LiteralPath $workDir)) {
                $p = Start-Process -FilePath $path -ArgumentList $argsLine -WorkingDirectory $workDir -PassThru
            } elseif ($argsLine) {
                $p = Start-Process -FilePath $path -ArgumentList $argsLine -PassThru
            } else {
                $p = Start-Process -FilePath $path -PassThru
            }
            if ($p) { Log ('Started ' + $toolName + ' pid=' + $p.Id) } else { Log ('Started ' + $toolName + ' (pid unknown)') }
            if ($toolName -eq 'OBS') {
                Start-Sleep -Seconds 4
                Invoke-ObsCrashRecovery
            }
        } catch { Log ('WARNING: failed to start ' + $toolName + ': ' + $_.Exception.Message) }
    }
}

function Invoke-UpdateCenter([string]$Mode, [string[]]$Targets) {
    Add-Type -AssemblyName System.Windows.Forms
    $preflight = Join-Path $base 'tools\preflight_updates.ps1'
    $statusFile = Join-Path $logDir 'update-status.json'
    $summary = New-Object System.Collections.Generic.List[string]
    $summary.Add(('Mode: ' + $Mode.ToUpper()))
    $summary.Add(('Targets: ' + (($Targets -join ', '))))
    $summary.Add('')
    if ($Mode -eq 'apply' -and ($Targets -contains 'ED-UP')) {
        try { Invoke-EdUpUpdate; $summary.Add('[ED-UP] apply/check completed (see log).') } catch { $summary.Add('[ED-UP] ERROR: ' + $_.Exception.Message) }
    }
    $otherTargets = @($Targets | Where-Object { $_ -ne 'ED-UP' })
    if ($otherTargets.Count) {
        if (-not (Test-Path -LiteralPath $preflight)) {
            $summary.Add('[preflight] missing: ' + $preflight)
        } else {
            $argsLine = @('-Quiet','-Only',($otherTargets -join ','),'-ConfigPath',(Join-Path $base 'RaxxlaConfig.json'))
            if ($Mode -eq 'apply') { $argsLine += '-ApplyUpdates' }
            try {
                & $preflight @argsLine | Out-Null
                if (Test-Path -LiteralPath $statusFile) {
                    $status = Get-Content -LiteralPath $statusFile -Raw | ConvertFrom-Json
                    $checked = [string]$status.Checked
                    if ($checked) { $summary.Add('Last checked: ' + $checked) }
                    $updates = @($status.Updates)
                    if ($updates.Count) {
                        $summary.Add('Updates/issues found:')
                        foreach ($u in $updates) { $summary.Add(' - ' + [string]$u) }
                    } else {
                        $summary.Add('No updates found for selected targets.')
                    }
                } else {
                    $summary.Add('No update-status.json was written.')
                }
            } catch {
                $summary.Add('[preflight] ERROR: ' + $_.Exception.Message)
            }
        }
    }
    if (-not $Targets.Count) { $summary.Add('No targets selected.') }
    $summary.Add('')
    $summary.Add('Log: ' + (Join-Path $logDir ('preflight-updates-' + (Get-Date -Format 'yyyyMMdd') + '.log')))
    return ($summary -join "`r`n")
}

function Show-RaxxlaUpdatesForm {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    $script:UpdateMode = 'check'
    $script:UpdateTargets = @()

    $form = New-Object System.Windows.Forms.Form
    Style-RaxxlaDialog $form 'Raxxla - Updates' 700 520
    $font = New-Object System.Drawing.Font('Segoe UI', 9.5)
    $fontSmall = New-Object System.Drawing.Font('Segoe UI', 8.5)
    $clrInput = [System.Drawing.Color]::FromArgb(14,20,26)
    $clrText = [System.Drawing.Color]::FromArgb(225,235,230)
    $clrMuted = [System.Drawing.Color]::FromArgb(150,170,160)
    $clrBtn = [System.Drawing.Color]::FromArgb(28,40,36)
    $clrBorder = [System.Drawing.Color]::FromArgb(55,75,65)
    $clrAccent2 = [System.Drawing.Color]::FromArgb(45,160,95)

    $note = New-Object System.Windows.Forms.Label
    $note.Text = "Select targets, then Check or Apply. Apply is only safe for verified updaters (ED-UP/EDHM/UI where supported). EDMC plugins and most companion apps are check-only."
    $note.Left=20; $note.Top=14; $note.Width=660; $note.Height=34; $note.Font=$fontSmall; $note.ForeColor=$clrMuted
    $form.Controls.Add($note)

    $list = New-Object System.Windows.Forms.CheckedListBox
    $list.Left=20; $list.Top=54; $list.Width=300; $list.Height=220; $list.Font=$font; $list.CheckOnClick=$true; $list.BackColor=$clrInput; $list.ForeColor=$clrText; $list.BorderStyle='FixedSingle'
    foreach($i in @('ED-UP','EDMC plugins','EDHM UI','EDHM 2DMigoto','Companion apps')){ [void]$list.Items.Add($i); $list.SetItemChecked($list.Items.Count-1, $true) }
    $form.Controls.Add($list)

    $statusBox = New-Object System.Windows.Forms.TextBox
    $statusBox.Left=330; $statusBox.Top=54; $statusBox.Width=350; $statusBox.Height=220; $statusBox.Multiline=$true; $statusBox.ScrollBars='Vertical'; $statusBox.ReadOnly=$true; $statusBox.Font=$font
    $statusBox.BackColor = $clrInput; $statusBox.BorderStyle='FixedSingle'
    $statusBox.ForeColor = $clrText
    $statusFile = Join-Path $logDir 'update-status.json'
    if (Test-Path -LiteralPath $statusFile) {
        try {
            $s = Get-Content -LiteralPath $statusFile -Raw | ConvertFrom-Json
            $statusBox.Text = "Last checked: $($s.Checked)`r`nUpdates: $(@($s.Updates).Count)`r`n" + ((@($s.Updates) | ForEach-Object { ' - ' + $_ }) -join "`r`n")
        } catch { $statusBox.Text = 'Could not read previous update status.' }
    } else {
        $statusBox.Text = 'No previous update check found.'
    }
    $form.Controls.Add($statusBox)

    $logBox = New-Object System.Windows.Forms.TextBox
    $logBox.Left=20; $logBox.Top=286; $logBox.Width=660; $logBox.Height=170; $logBox.Multiline=$true; $logBox.ScrollBars='Both'; $logBox.ReadOnly=$true; $logBox.Font=$font
    $logBox.BackColor = $clrInput; $logBox.BorderStyle='FixedSingle'
    $logBox.ForeColor = $clrText
    $logBox.Text = 'Ready.'
    $form.Controls.Add($logBox)

    $check = New-Object System.Windows.Forms.Button
    $check.Text='CHECK'; $check.Left=20; $check.Top=468; $check.Width=110; $check.Height=38; $check.Font=$font; $check.FlatStyle='Flat'; $check.BackColor=$clrBtn; $check.ForeColor=$clrText; $check.FlatAppearance.BorderColor=$clrBorder
    $check.add_Click({
        $targets=@(); for($i=0;$i -lt $list.Items.Count;$i++){ if($list.GetItemChecked($i)){ $targets += [string]$list.Items[$i] } }
        $logBox.Text = 'Checking...'; $form.Refresh()
        $result = Invoke-UpdateCenter 'check' $targets
        $logBox.Text = $result
        $statusFile2 = Join-Path $logDir 'update-status.json'
        if (Test-Path -LiteralPath $statusFile2) {
            try { $s = Get-Content -LiteralPath $statusFile2 -Raw | ConvertFrom-Json; $statusBox.Text = "Last checked: $($s.Checked)`r`nUpdates: $(@($s.Updates).Count)`r`n" + ((@($s.Updates) | ForEach-Object { ' - ' + $_ }) -join "`r`n") } catch {}
        }
    })
    $apply = New-Object System.Windows.Forms.Button
    $apply.Text='APPLY SAFE'; $apply.Left=140; $apply.Top=468; $apply.Width=130; $apply.Height=38; $apply.Font=$font; $apply.FlatStyle='Flat'; $apply.BackColor=[System.Drawing.Color]::FromArgb(28,90,55); $apply.ForeColor=[System.Drawing.Color]::White; $apply.FlatAppearance.BorderColor=$clrAccent2
    $apply.add_Click({
        $targets=@(); for($i=0;$i -lt $list.Items.Count;$i++){ if($list.GetItemChecked($i)){ $targets += [string]$list.Items[$i] } }
        $confirm = [Windows.Forms.MessageBox]::Show("Apply safe updates for:`n`n$($targets -join ', ')`n`nEDMC plugins and most companion apps are check-only.", 'Raxxla Updates', [Windows.Forms.MessageBoxButtons]::OKCancel, [Windows.Forms.MessageBoxIcon]::Warning)
        if ($confirm -ne [Windows.Forms.DialogResult]::OK) { return }
        $logBox.Text = 'Applying safe updates...'; $form.Refresh()
        $result = Invoke-UpdateCenter 'apply' $targets
        $logBox.Text = $result
        $statusFile2 = Join-Path $logDir 'update-status.json'
        if (Test-Path -LiteralPath $statusFile2) {
            try { $s = Get-Content -LiteralPath $statusFile2 -Raw | ConvertFrom-Json; $statusBox.Text = "Last checked: $($s.Checked)`r`nUpdates: $(@($s.Updates).Count)`r`n" + ((@($s.Updates) | ForEach-Object { ' - ' + $_ }) -join "`r`n") } catch {}
        }
    })
    $openLog = New-Object System.Windows.Forms.Button
    $openLog.Text='OPEN LOG'; $openLog.Left=280; $openLog.Top=468; $openLog.Width=110; $openLog.Height=38; $openLog.Font=$font; $openLog.FlatStyle='Flat'; $openLog.BackColor=$clrBtn; $openLog.ForeColor=$clrText; $openLog.FlatAppearance.BorderColor=$clrBorder
    $openLog.add_Click({ $p = Join-Path $logDir ('preflight-updates-' + (Get-Date -Format 'yyyyMMdd') + '.log'); if (Test-Path -LiteralPath $p) { Start-Process notepad.exe -ArgumentList ('"' + $p + '"') } else { [Windows.Forms.MessageBox]::Show('No log file yet.', 'Raxxla Updates') } })
    $close = New-Object System.Windows.Forms.Button
    $close.Text='CLOSE'; $close.Left=570; $close.Top=468; $close.Width=110; $close.Height=38; $close.Font=$font; $close.FlatStyle='Flat'; $close.BackColor=$clrBtn; $close.ForeColor=$clrText; $close.FlatAppearance.BorderColor=$clrBorder
    $close.add_Click({ $form.Close() })
    $form.Controls.AddRange(@($check,$apply,$openLog,$close))
    [void]$form.ShowDialog()
    $form.Dispose()
}


function Show-RaxxlaAccountsForm {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    $f = New-Object System.Windows.Forms.Form
    Style-RaxxlaDialog $f 'Raxxla Accounts / Launch Targets' 740 380
    $font = New-Object System.Drawing.Font('Segoe UI', 9.5)
    $clrInput=[System.Drawing.Color]::FromArgb(14,20,26); $clrText=[System.Drawing.Color]::FromArgb(225,235,230); $clrMuted=[System.Drawing.Color]::FromArgb(150,170,160); $clrBtn=[System.Drawing.Color]::FromArgb(28,40,36); $clrBorder=[System.Drawing.Color]::FromArgb(55,75,65)

    $list = New-Object System.Windows.Forms.ListBox
    $list.Left=16; $list.Top=16; $list.Width=220; $list.Height=300; $list.Font=$font
    $list.BackColor=$clrInput; $list.ForeColor=$clrText; $list.BorderStyle='FixedSingle'
    $f.Controls.Add($list)

    $fields = @{}
    $y = 16
    foreach ($label in @('Name','Store','Launcher','Arguments')) {
        $l = New-Object System.Windows.Forms.Label; $l.Text=$label; $l.Left=250; $l.Top=($y+3); $l.Width=90; $l.Font=$font; $l.ForeColor=$clrMuted; $f.Controls.Add($l)
        if ($label -eq 'Store') {
            $c = New-Object System.Windows.Forms.ComboBox; $c.Left=340; $c.Top=$y; $c.Width=380; $c.DropDownStyle='DropDownList'; $c.Font=$font
            $c.BackColor=$clrInput; $c.ForeColor=$clrText; $c.FlatStyle='Flat'
            foreach($i in @('Steam','Epic','Frontier','Microsoft Store')){ [void]$c.Items.Add($i) }; $c.SelectedIndex=0
            $f.Controls.Add($c); $fields[$label]=$c; $y += 36
        } else {
            $t = New-Object System.Windows.Forms.TextBox; $t.Left=340; $t.Top=$y; $t.Width=380; $t.Font=$font
            $t.BackColor=$clrInput; $t.ForeColor=$clrText; $t.BorderStyle='FixedSingle'
            $f.Controls.Add($t); $fields[$label]=$t; $y += 36
        }
    }

    $refresh = {
        $list.Items.Clear()
        foreach ($a in @($config.accounts)) { [void]$list.Items.Add([string]$a.name) }
        if ($list.Items.Count -gt 0 -and $list.SelectedIndex -lt 0) { $list.SelectedIndex = 0 }
    }
    $loadSelected = {
        $i = $list.SelectedIndex; if ($i -lt 0) { return }
        $a = $config.accounts[$i]
        $fields['Name'].Text = [string]$a.name
        $store = [string]$a.store; if (@('Steam','Epic','Frontier','Microsoft Store') -contains $store) { $fields['Store'].SelectedItem = $store } else { $fields['Store'].SelectedIndex = 0 }
        $fields['Launcher'].Text = [string]$a.launcher
        $fields['Arguments'].Text = [string]$a.arguments
    }
    $list.add_SelectedIndexChanged($loadSelected)

    $saveBtn = New-Object System.Windows.Forms.Button; $saveBtn.Text='SAVE'; $saveBtn.Left=340; $saveBtn.Top=170; $saveBtn.Width=90; $saveBtn.Height=36; $saveBtn.Font=$font; $saveBtn.FlatStyle='Flat'; $saveBtn.BackColor=[System.Drawing.Color]::FromArgb(28,90,55); $saveBtn.ForeColor=[System.Drawing.Color]::White; $saveBtn.FlatAppearance.BorderColor=[System.Drawing.Color]::FromArgb(45,160,95)
    $saveBtn.add_Click({
        $i = $list.SelectedIndex; if ($i -lt 0) { return }
        $a = $config.accounts[$i]
        $a.name = [string]$fields['Name'].Text
        $a.store = [string]$fields['Store'].SelectedItem
        $a.launcher = [string]$fields['Launcher'].Text
        $a.arguments = [string]$fields['Arguments'].Text
        [IO.File]::WriteAllText($configPath, ($config | ConvertTo-Json -Depth 12), (New-Object Text.UTF8Encoding($false)))
        & $refresh; $list.SelectedIndex = [Math]::Min($i, $list.Items.Count-1); & $loadSelected
    })
    $f.Controls.Add($saveBtn)

    $addBtn = New-Object System.Windows.Forms.Button; $addBtn.Text='ADD'; $addBtn.Left=440; $addBtn.Top=170; $addBtn.Width=90; $addBtn.Height=36; $addBtn.Font=$font; $addBtn.FlatStyle='Flat'; $addBtn.BackColor=$clrBtn; $addBtn.ForeColor=$clrText; $addBtn.FlatAppearance.BorderColor=$clrBorder
    $addBtn.add_Click({
        $new = [pscustomobject]@{ name='New Account'; store='Steam'; launcher=''; arguments='/edo /autorun /autoquit'; edmc_profile=''; journal_dir=''; priority=100 }
        $config.accounts += $new
        [IO.File]::WriteAllText($configPath, ($config | ConvertTo-Json -Depth 12), (New-Object Text.UTF8Encoding($false)))
        & $refresh; $list.SelectedIndex = $list.Items.Count-1
    })
    $f.Controls.Add($addBtn)

    $removeBtn = New-Object System.Windows.Forms.Button; $removeBtn.Text='REMOVE'; $removeBtn.Left=540; $removeBtn.Top=170; $removeBtn.Width=90; $removeBtn.Height=36; $removeBtn.Font=$font; $removeBtn.FlatStyle='Flat'; $removeBtn.BackColor=[System.Drawing.Color]::FromArgb(60,30,30); $removeBtn.ForeColor=$clrText; $removeBtn.FlatAppearance.BorderColor=[System.Drawing.Color]::FromArgb(140,70,70)
    $removeBtn.add_Click({
        $i = $list.SelectedIndex; if ($i -lt 0 -or $config.accounts.Count -le 1) { return }
        $name = [string]$config.accounts[$i].name
        $config.accounts = @($config.accounts | Where-Object { $_.name -ne $name })
        [IO.File]::WriteAllText($configPath, ($config | ConvertTo-Json -Depth 12), (New-Object Text.UTF8Encoding($false)))
        & $refresh
    })
    $f.Controls.Add($removeBtn)

    $close = New-Object System.Windows.Forms.Button; $close.Text='CLOSE'; $close.Left=640; $close.Top=170; $close.Width=80; $close.Height=36; $close.Font=$font; $close.FlatStyle='Flat'; $close.BackColor=$clrBtn; $close.ForeColor=$clrText; $close.FlatAppearance.BorderColor=$clrBorder; $close.add_Click({ $f.Close() }); $f.Controls.Add($close)

    $help = New-Object System.Windows.Forms.Label
    $help.Left=250; $help.Top=220; $help.Width=470; $help.Height=90; $help.Font=$font; $help.ForeColor=$clrMuted
    $help.Text = "Configure one account per store/copy. Launch order is set in main GUI.`nLauncher should point to MinEdLauncher.exe or store launcher.`nMinEdLauncher args are auto-normalized by store when missing."
    $f.Controls.Add($help)

    & $refresh; & $loadSelected
    [void]$f.ShowDialog(); $f.Dispose()
}
function Enable-RaxxlaDarkTitleBar([System.Windows.Forms.Form]$Form) {
    try {
        $useLight = 1
        $reg = Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name AppsUseLightTheme -ErrorAction SilentlyContinue
        if ($reg -and $reg.PSObject.Properties['AppsUseLightTheme']) { $useLight = [int]$reg.AppsUseLightTheme }
        $dark = if ($useLight -eq 0) { 1 } else { 0 }
        if (-not ('RaxxlaDwm' -as [type])) {
            Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class RaxxlaDwm {
    [DllImport("dwmapi.dll")]
    public static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int attrValue, int attrSize);
}
"@ -ErrorAction SilentlyContinue
        }
        $v = [int]$dark
        [void][RaxxlaDwm]::DwmSetWindowAttribute($Form.Handle, 20, [ref]$v, 4)
        [void][RaxxlaDwm]::DwmSetWindowAttribute($Form.Handle, 19, [ref]$v, 4)
    } catch {}
}

function Style-RaxxlaDialog([System.Windows.Forms.Form]$Form, [string]$Title, [int]$W, [int]$H) {
    $Form.Text = $Title
    $Form.ClientSize = New-Object System.Drawing.Size($W,$H)
    $Form.StartPosition = 'CenterScreen'
    $Form.FormBorderStyle = 'FixedDialog'
    $Form.MaximizeBox = $false
    $Form.MinimizeBox = $false
    $Form.BackColor = [System.Drawing.Color]::FromArgb(10,14,18)
    $Form.ForeColor = [System.Drawing.Color]::FromArgb(225,235,230)
    $Form.Font = New-Object System.Drawing.Font('Segoe UI', 9.5)
    $iconPath = Join-Path $base 'Raxxla.ico'
    if (Test-Path -LiteralPath $iconPath) { try { $Form.Icon = [System.Drawing.Icon]::FromFile($iconPath) } catch {} }
    $Form.add_HandleCreated({ Enable-RaxxlaDarkTitleBar $this })
}

function Show-RaxxlaGui {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    $script:GuiResult = 'cancel'
    $form = New-Object System.Windows.Forms.Form
    $form.Text = 'Raxxla Launcher'
    $form.ClientSize = New-Object System.Drawing.Size(560, 890)
    $form.StartPosition = 'CenterScreen'
    $form.FormBorderStyle = 'FixedDialog'
    $form.MaximizeBox = $false
    $form.MinimizeBox = $true
    $form.BackColor = [System.Drawing.Color]::FromArgb(10,14,18)
    $form.ForeColor = [System.Drawing.Color]::FromArgb(220,235,225)
    $iconPath = Join-Path $base 'Raxxla.ico'
    if (Test-Path -LiteralPath $iconPath) { try { $form.Icon = [System.Drawing.Icon]::FromFile($iconPath) } catch {} }
    try { $form.DoubleBuffered = $true } catch {}
    $form.add_HandleCreated({ Enable-RaxxlaDarkTitleBar $this })

    $clrBg      = [System.Drawing.Color]::FromArgb(10,14,18)
    $clrCard    = [System.Drawing.Color]::FromArgb(20,28,34)
    $clrCard2   = [System.Drawing.Color]::FromArgb(16,22,28)
    $clrBorder  = [System.Drawing.Color]::FromArgb(55,75,65)
    $clrAccent  = [System.Drawing.Color]::FromArgb(74,222,128)
    $clrAccent2 = [System.Drawing.Color]::FromArgb(45,160,95)
    $clrMuted   = [System.Drawing.Color]::FromArgb(150,170,160)
    $clrText    = [System.Drawing.Color]::FromArgb(225,235,230)
    $clrInput   = [System.Drawing.Color]::FromArgb(14,20,26)
    $clrBtn     = [System.Drawing.Color]::FromArgb(28,40,36)
    $clrBtnHover= [System.Drawing.Color]::FromArgb(40,58,50)
    $font       = New-Object System.Drawing.Font('Segoe UI', 9.5)
    $fontBold   = New-Object System.Drawing.Font('Segoe UI Semibold', 9.5)
    $fontSmall  = New-Object System.Drawing.Font('Segoe UI', 8.5)
    $fontTitle  = New-Object System.Drawing.Font('Segoe UI Semibold', 14)

    # Subtle gradient background
    $form.add_Paint({
        param($sender,$e)
        $rect = $sender.ClientRectangle
        if ($rect.Width -le 0 -or $rect.Height -le 0) { return }
        $brush = New-Object System.Drawing.Drawing2D.LinearGradientBrush($rect, [System.Drawing.Color]::FromArgb(12,18,24), [System.Drawing.Color]::FromArgb(6,10,14), 90)
        $e.Graphics.FillRectangle($brush, $rect)
        $brush.Dispose()
    })

    $header = New-Object System.Windows.Forms.Panel
    $header.Left = 0; $header.Top = 0; $header.Width = 560; $header.Height = 62
    $header.BackColor = [System.Drawing.Color]::FromArgb(16,24,30)
    $header.add_Paint({
        param($s,$e)
        $pen = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(50,90,70), 1)
        $e.Graphics.DrawLine($pen, 0, $s.Height-1, $s.Width, $s.Height-1)
        $pen.Dispose()
    })
    $form.Controls.Add($header)
    $titleLbl = New-Object System.Windows.Forms.Label
    $titleLbl.Text = 'RAXXLA LAUNCHER'
    $titleLbl.Font = $fontTitle
    $titleLbl.ForeColor = $clrAccent
    $titleLbl.BackColor = [System.Drawing.Color]::Transparent
    $titleLbl.Left = 20; $titleLbl.Top = 14; $titleLbl.Width = 320; $titleLbl.Height = 34
    $header.Controls.Add($titleLbl)
    $subLbl = New-Object System.Windows.Forms.Label
    $subLbl.Text = 'Elite Dangerous control center'
    $subLbl.Font = $fontSmall
    $subLbl.ForeColor = $clrMuted
    $subLbl.BackColor = [System.Drawing.Color]::Transparent
    $subLbl.Left = 350; $subLbl.Top = 22; $subLbl.Width = 190; $subLbl.Height = 20
    $subLbl.TextAlign = 'MiddleRight'
    $header.Controls.Add($subLbl)

    $card = New-Object System.Windows.Forms.Panel
    $card.Left = 12; $card.Top = 70; $card.Width = 536; $card.Height = 778
    $card.BackColor = [System.Drawing.Color]::FromArgb(18,25,31)
    $card.add_Paint({
        param($s,$e)
        $pen = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(45,65,58), 1)
        $e.Graphics.DrawRectangle($pen, 0, 0, $s.Width-1, $s.Height-1)
        $pen2 = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(30,40,36), 1)
        $e.Graphics.DrawRectangle($pen2, 1, 1, $s.Width-3, $s.Height-3)
        $pen.Dispose(); $pen2.Dispose()
    })
    $form.Controls.Add($card)
    $card.SendToBack()

    $s = $config.settings
    $savedAccount = if ($s.PSObject.Properties['last_account']) { [string]$s.last_account } else { $Account }
    $savedMode = if ($s.PSObject.Properties['last_mode']) { [string]$s.last_mode } else { $Mode }
    $savedView = if ($s.PSObject.Properties['last_view']) { [string]$s.last_view } else { $View }
    $savedStore = if ($s.PSObject.Properties['last_store']) { [string]$s.last_store } else { $Store }
    $savedInstances = if ($s.PSObject.Properties['last_instances']) { [int]$s.last_instances } else { [int]$Instances }
    $savedTools = @()
    if ($s.PSObject.Properties['selected_tools']) { $savedTools = @($s.selected_tools) }
    $savedObsScene = if ($s.PSObject.Properties['obs_scene']) { [string]$s.obs_scene } else { '' }
    $savedObsCollection = if ($s.PSObject.Properties['obs_scene_collection']) { [string]$s.obs_scene_collection } else { '' }
    $savedSkipIntro = $false
    if ($s.PSObject.Properties['skip_intro_videos']) { $savedSkipIntro = [bool]$s.skip_intro_videos }

    $y = 78
    function Add-Label($text, $yPos) {
        $l = New-Object System.Windows.Forms.Label
        $l.Text = $text; $l.Left=24; $l.Top=($yPos+3); $l.Width=116; $l.Font=$font; $l.ForeColor=$clrMuted; $l.BackColor=[System.Drawing.Color]::Transparent
        $form.Controls.Add($l)
    }
    function Add-Combo($name, $items, $yPos) {
        $c = New-Object System.Windows.Forms.ComboBox
        $c.Name=$name; $c.Left=145; $c.Top=$yPos; $c.Width=390; $c.DropDownStyle='DropDownList'; $c.Font=$font
        $c.BackColor=$clrInput; $c.ForeColor=$clrText; $c.FlatStyle='Flat'
        foreach($i in $items){ [void]$c.Items.Add($i) }
        if ($c.Items.Count -gt 0) { $c.SelectedIndex = 0 }
        $form.Controls.Add($c)
        return $c
    }
    function Style-Button($btn, [string]$kind='secondary') {
        $btn.FlatStyle = 'Flat'
        $btn.Font = $fontBold
        $btn.Cursor = [System.Windows.Forms.Cursors]::Hand
        $btn.ForeColor = $clrText
        if ($kind -eq 'primary') {
            $btn.BackColor = [System.Drawing.Color]::FromArgb(28,90,55)
            $btn.FlatAppearance.BorderColor = $clrAccent2
            $btn.ForeColor = [System.Drawing.Color]::White
        } elseif ($kind -eq 'danger') {
            $btn.BackColor = [System.Drawing.Color]::FromArgb(60,30,30)
            $btn.FlatAppearance.BorderColor = [System.Drawing.Color]::FromArgb(140,70,70)
        } else {
            $btn.BackColor = $clrBtn
            $btn.FlatAppearance.BorderColor = $clrBorder
        }
        $btn.FlatAppearance.BorderSize = 1
        $btn.FlatAppearance.MouseOverBackColor = $clrBtnHover
        $btn.FlatAppearance.MouseDownBackColor = [System.Drawing.Color]::FromArgb(50,70,60)
    }

    Add-Label 'Account' $y
    $accountNames = @($config.accounts | ForEach-Object { $_.name })
    $accountCombo = Add-Combo 'Account' $accountNames $y
    if ($savedAccount -and $accountNames -contains $savedAccount) { $accountCombo.SelectedItem = $savedAccount }
    $y += 38

    Add-Label 'Controls' $y
    $controlItems = @('Auto','Sticks','Gamepad','KeyboardMouse')
    $controlCombo = Add-Combo 'Controls' $controlItems $y
    if ($controlItems -contains $savedMode) { $controlCombo.SelectedItem = $savedMode }
    $y += 38

    Add-Label 'Display' $y
    $viewItems = @('Auto','Monitor','HMD')
    $viewCombo = Add-Combo 'Display' $viewItems $y
    $viewMapToUi = @{ 'Auto'='Auto'; 'Flat'='Monitor'; 'VR'='HMD'; 'Monitor'='Monitor'; 'HMD'='HMD' }
    $viewUi = if ($viewMapToUi.ContainsKey($savedView)) { $viewMapToUi[$savedView] } else { 'Auto' }
    $viewCombo.SelectedItem = $viewUi
    $y += 38

    Add-Label 'Store' $y
    $storeItems = @('Steam','Epic','Frontier','Microsoft Store')
    $storeCombo = Add-Combo 'Store' $storeItems $y
    if ($storeItems -contains $savedStore) { $storeCombo.SelectedItem = $savedStore }
    $y += 38

    Add-Label 'Game copies' $y
    $numInstances = New-Object System.Windows.Forms.NumericUpDown
    $numInstances.Left=145; $numInstances.Top=$y; $numInstances.Width=390; $numInstances.Minimum=1; $numInstances.Maximum=4; $numInstances.Value=[decimal][Math]::Min([Math]::Max($savedInstances,1),4); $numInstances.Font=$font
    $numInstances.BackColor=$clrInput; $numInstances.ForeColor=$clrText; $numInstances.BorderStyle='FixedSingle'
    $form.Controls.Add($numInstances)
    $y += 40

    $orderLabel = New-Object System.Windows.Forms.Label
    $orderLabel.Text = 'Launch order'; $orderLabel.Left=24; $orderLabel.Top=($y+3); $orderLabel.Width=116; $orderLabel.Font=$font; $orderLabel.ForeColor=$clrMuted; $orderLabel.BackColor=[System.Drawing.Color]::Transparent
    $form.Controls.Add($orderLabel)
    $orderList = New-Object System.Windows.Forms.ListBox
    $orderList.Left=145; $orderList.Top=$y; $orderList.Width=290; $orderList.Height=72; $orderList.Font=$font
    $orderList.BackColor=$clrInput; $orderList.ForeColor=$clrText; $orderList.BorderStyle='FixedSingle'
    $savedOrder = @()
    if ($s.PSObject.Properties['launch_order']) { $savedOrder = @($s.launch_order) }
    $allAccounts = @($config.accounts | ForEach-Object { [string]$_.name })
    foreach ($n in $savedOrder) { if ($allAccounts -contains $n -and -not $orderList.Items.Contains($n)) { [void]$orderList.Items.Add($n) } }
    foreach ($n in $allAccounts) { if (-not $orderList.Items.Contains($n)) { [void]$orderList.Items.Add($n) } }
    $form.Controls.Add($orderList)
    $upBtn = New-Object System.Windows.Forms.Button
    $upBtn.Text='Up'; $upBtn.Left=445; $upBtn.Top=$y; $upBtn.Width=90; $upBtn.Height=32
    Style-Button $upBtn 'secondary'
    $upBtn.add_Click({
        $i = $orderList.SelectedIndex
        if ($i -gt 0) { $item = $orderList.Items[$i]; $orderList.Items.RemoveAt($i); $orderList.Items.Insert($i-1, $item); $orderList.SelectedIndex = $i-1 }
    })
    $form.Controls.Add($upBtn)
    $downBtn = New-Object System.Windows.Forms.Button
    $downBtn.Text='Down'; $downBtn.Left=445; $downBtn.Top=($y+40); $downBtn.Width=90; $downBtn.Height=32
    Style-Button $downBtn 'secondary'
    $downBtn.add_Click({
        $i = $orderList.SelectedIndex
        if ($i -ge 0 -and $i -lt ($orderList.Items.Count - 1)) { $item = $orderList.Items[$i]; $orderList.Items.RemoveAt($i); $orderList.Items.Insert($i+1, $item); $orderList.SelectedIndex = $i+1 }
    })
    $form.Controls.Add($downBtn)
    $y += 84

    $toolLabel = New-Object System.Windows.Forms.Label
    $toolLabel.Text = 'Optional tools'; $toolLabel.Left = 24; $toolLabel.Top = ($y+3); $toolLabel.Width = 116; $toolLabel.Font = $font; $toolLabel.ForeColor=$clrMuted; $toolLabel.BackColor=[System.Drawing.Color]::Transparent
    $form.Controls.Add($toolLabel)

    $toolList = New-Object System.Windows.Forms.CheckedListBox
    $toolList.Left = 145; $toolList.Top = $y; $toolList.Width = 390; $toolList.Height = 132; $toolList.CheckOnClick = $true; $toolList.Font = $font
    $toolList.BackColor=$clrInput; $toolList.ForeColor=$clrText; $toolList.BorderStyle='FixedSingle'
    foreach ($t in @($config.tools)) { if ($t.type -notin @('url','update')) { $label=[string]$t.name; if ($t.type -eq 'install') { $label += ' (install)' }; [void]$toolList.Items.Add($label) } }
    for ($i = 0; $i -lt $toolList.Items.Count; $i++) {
        $name = [string]$toolList.Items[$i]
        $raw = $name -replace ' \(install\)$',''
        $toolList.SetItemChecked($i, ($savedTools -contains $name -or $savedTools -contains $raw))
    }
    $form.Controls.Add($toolList)
    $y += 144

    Add-Label 'OBS scene' $y
    $obsSceneBox = New-Object System.Windows.Forms.TextBox
    $obsSceneBox.Left=145; $obsSceneBox.Top=$y; $obsSceneBox.Width=390; $obsSceneBox.Font=$font; $obsSceneBox.Text=$savedObsScene
    $obsSceneBox.BackColor=$clrInput; $obsSceneBox.ForeColor=$clrText; $obsSceneBox.BorderStyle='FixedSingle'
    $form.Controls.Add($obsSceneBox)
    $y += 36

    Add-Label 'OBS collection' $y
    $obsCollectionBox = New-Object System.Windows.Forms.TextBox
    $obsCollectionBox.Left=145; $obsCollectionBox.Top=$y; $obsCollectionBox.Width=390; $obsCollectionBox.Font=$font; $obsCollectionBox.Text=$savedObsCollection
    $obsCollectionBox.BackColor=$clrInput; $obsCollectionBox.ForeColor=$clrText; $obsCollectionBox.BorderStyle='FixedSingle'
    $form.Controls.Add($obsCollectionBox)
    $y += 36

    $skipIntroCb = New-Object System.Windows.Forms.CheckBox
    $skipIntroCb.Text = 'Skip intro videos (works without ED-UP)'
    $skipIntroCb.Left=145; $skipIntroCb.Top=$y; $skipIntroCb.Width=390; $skipIntroCb.Font=$font; $skipIntroCb.Checked=$savedSkipIntro
    $skipIntroCb.ForeColor=$clrText; $skipIntroCb.BackColor=[System.Drawing.Color]::Transparent
    $form.Controls.Add($skipIntroCb)
    $y += 34

    $statusPanel = New-Object System.Windows.Forms.Panel
    $statusPanel.Left=20; $statusPanel.Top=$y; $statusPanel.Width=515; $statusPanel.Height=84
    $statusPanel.BackColor=$clrCard2
    $statusPanel.add_Paint({
        param($s,$e)
        $pen = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(55,75,65), 1)
        $e.Graphics.DrawRectangle($pen, 0, 0, $s.Width-1, $s.Height-1)
        $pen.Dispose()
    })
    $form.Controls.Add($statusPanel)
    $status = New-Object System.Windows.Forms.Label
    $status.Left=10; $status.Top=8; $status.Width=495; $status.Height=70; $status.Font=$fontSmall
    $status.ForeColor=$clrMuted; $status.BackColor=[System.Drawing.Color]::Transparent
    $refreshStatus = {
        try {
            $acctName = [string]$accountCombo.SelectedItem
            $acct = @($config.accounts | Where-Object { $_.name -eq $acctName } | Select-Object -First 1)
            $ready = @($config.accounts | Where-Object { $_.edmc_profile -and (Test-Path -LiteralPath $_.edmc_profile) }).Count
            $sandboxMode = $true
            if ($config.settings.PSObject.Properties['edmc_sandbox_mode']) { $sandboxMode = [bool]$config.settings.edmc_sandbox_mode }
            $sbTxt = 'off'
            if ($sandboxMode -and $acct.Count) {
                $sbLocal = Get-RaxxlaEdmcSandboxLocalAppData $acct[0] $config
                $sbCfg = Join-Path $sbLocal 'EDMarketConnector\config.toml'
                $authTxt = 'missing'
                if (Test-Path -LiteralPath $sbCfg) {
                    $t = [IO.File]::ReadAllText($sbCfg)
                    $hasAuth = ($t -match '(?m)^\s*cmdrs\s*=\s*\[') -and ($t -notmatch '(?m)^\s*cmdrs\s*=\s*\[\s*\]') -and ($t -match '(?m)^\s*fdev_apikeys\s*=\s*\[') -and ($t -notmatch '(?m)^\s*fdev_apikeys\s*=\s*\[\s*\]')
                    $authTxt = if ($hasAuth) { 'auth:ok' } else { 'auth:missing' }
                }
                $sbTxt = "on ($authTxt)"
            } elseif (-not $sandboxMode) { $sbTxt = 'off' }
            $edhmDll = Join-Path $gameDir 'd3d11_edhm.dll'
            $edupIni = Join-Path $gameDir 'edup.ini'
            $chainTxt = 'n/a'
            if (Test-Path -LiteralPath $edhmDll) {
                $chainOk = $false
                if (Test-Path -LiteralPath $edupIni) {
                    $it = [IO.File]::ReadAllText($edupIni)
                    $chainOk = [bool]($it -match '(?m)^\s*real_dll\s*=\s*d3d11_edhm\.dll\s*$')
                }
                $chainTxt = if ($chainOk) { 'ok' } else { 'check' }
            }
            $status.Text = "EDMC profiles: $ready/$($config.accounts.Count) | Sandbox: $sbTxt | ED-UP/EDHM: $chainTxt`nAccount: $acctName | Tools run on launch | Display: Monitor=flat, HMD=VR"
        } catch {
            $status.Text = "EDMC profiles ready: $($config.accounts.Count) | Diagnostics unavailable"
        }
    }
    & $refreshStatus
    $accountCombo.add_SelectedIndexChanged({ & $refreshStatus })
    $statusPanel.Controls.Add($status)
    $y += 96

    $btnSep = New-Object System.Windows.Forms.Panel
    $btnSep.Left=20; $btnSep.Top=$y; $btnSep.Width=515; $btnSep.Height=1
    $btnSep.BackColor=[System.Drawing.Color]::FromArgb(45,65,55)
    $form.Controls.Add($btnSep)
    $y += 12

    $launch = New-Object System.Windows.Forms.Button
    $launch.Text='LAUNCH'; $launch.Left=20; $launch.Top=$y; $launch.Width=130; $launch.Height=42
    Style-Button $launch 'primary'
    $launch.add_Click({
        $viewMapFromUi = @{ 'Auto'='Auto'; 'Monitor'='Flat'; 'HMD'='VR' }
        $script:GuiAccount = $accountCombo.SelectedItem
        $script:GuiMode = $controlCombo.SelectedItem
        $script:GuiView = $viewMapFromUi[[string]$viewCombo.SelectedItem]
        $script:GuiStore = $storeCombo.SelectedItem
        $script:GuiInstances = [int]$numInstances.Value
        $script:GuiPreset = 'Custom'
        $script:GuiTools = @($toolList.CheckedItems | ForEach-Object { ([string]$_) -replace ' \(install\)$','' })
        $script:GuiLaunchOrder = @($orderList.Items)
        $script:GuiObsScene = [string]$obsSceneBox.Text
        $script:GuiObsCollection = [string]$obsCollectionBox.Text
        $script:GuiSkipIntro = [bool]$skipIntroCb.Checked
        Save-RaxxlaGuiSettings @{
            last_account = [string]$script:GuiAccount
            last_mode = [string]$script:GuiMode
            last_view = [string]$script:GuiView
            last_store = [string]$script:GuiStore
            last_instances = [int]$script:GuiInstances
            selected_tools = @($script:GuiTools)
            launch_order = @($script:GuiLaunchOrder)
            obs_scene = [string]$script:GuiObsScene
            obs_scene_collection = [string]$script:GuiObsCollection
            skip_intro_videos = [bool]$script:GuiSkipIntro
        }
        $script:GuiResult = 'launch'
        $form.Close()
    })
    $form.Controls.Add($launch)

    $update = New-Object System.Windows.Forms.Button
    $update.Text='UPDATES'; $update.Left=160; $update.Top=$y; $update.Width=115; $update.Height=42
    Style-Button $update 'secondary'
    $update.add_Click({ $script:GuiResult='updates'; $form.Close() })
    $form.Controls.Add($update)

    $shortcuts = New-Object System.Windows.Forms.Button
    $shortcuts.Text='SHORTCUTS'; $shortcuts.Left=285; $shortcuts.Top=$y; $shortcuts.Width=120; $shortcuts.Height=42
    Style-Button $shortcuts 'secondary'
    $shortcuts.add_Click({ $script:GuiResult='shortcuts'; $form.Close() })
    $form.Controls.Add($shortcuts)

    $accountsBtn = New-Object System.Windows.Forms.Button
    $accountsBtn.Text='ACCOUNTS'; $accountsBtn.Left=415; $accountsBtn.Top=$y; $accountsBtn.Width=120; $accountsBtn.Height=42
    Style-Button $accountsBtn 'secondary'
    $accountsBtn.add_Click({ $script:GuiResult='accounts'; $form.Close() })
    $form.Controls.Add($accountsBtn)

    $saveProfile = New-Object System.Windows.Forms.Button
    $saveProfile.Text='SAVE EDMC'; $saveProfile.Left=20; $saveProfile.Top=($y + 50); $saveProfile.Width=130; $saveProfile.Height=40
    Style-Button $saveProfile 'secondary'
    $saveProfile.add_Click({
        $viewMapFromUi = @{ 'Auto'='Auto'; 'Monitor'='Flat'; 'HMD'='VR' }
        $script:GuiAccount = $accountCombo.SelectedItem
        $script:GuiMode = $controlCombo.SelectedItem
        $script:GuiView = $viewMapFromUi[[string]$viewCombo.SelectedItem]
        $script:GuiStore = $storeCombo.SelectedItem
        $script:GuiInstances = [int]$numInstances.Value
        $script:GuiTools = @($toolList.CheckedItems | ForEach-Object { ([string]$_) -replace ' \(install\)$','' })
        $script:GuiLaunchOrder = @($orderList.Items)
        $script:GuiObsScene = [string]$obsSceneBox.Text
        $script:GuiObsCollection = [string]$obsCollectionBox.Text
        $script:GuiSkipIntro = [bool]$skipIntroCb.Checked
        Save-RaxxlaGuiSettings @{
            last_account = [string]$script:GuiAccount
            last_mode = [string]$script:GuiMode
            last_view = [string]$script:GuiView
            last_store = [string]$script:GuiStore
            last_instances = [int]$script:GuiInstances
            selected_tools = @($script:GuiTools)
            launch_order = @($script:GuiLaunchOrder)
            obs_scene = [string]$script:GuiObsScene
            obs_scene_collection = [string]$script:GuiObsCollection
            skip_intro_videos = [bool]$script:GuiSkipIntro
        }
        try {
            $saveProfile.Enabled = $false
            $status.Text = 'Saving EDMC profile...'
            $form.Refresh()
            Initialize-RaxxlaProfiles $config
            $selected = @($config.accounts | Where-Object { $_.name -eq $script:GuiAccount } | Select-Object -First 1)
            if ($selected.Count -and $selected[0].edmc_profile) {
                $useSandbox = $true
                if ($config.settings.PSObject.Properties['edmc_sandbox_mode']) { $useSandbox = [bool]$config.settings.edmc_sandbox_mode }
                if ($useSandbox) { $saved = Save-RaxxlaProfileFromSandbox $selected[0] $config }
                else { $saved = Save-RaxxlaProfile ([string]$selected[0].edmc_profile) $config }
                $status.Text = "Saved EDMC profile for $($script:GuiAccount).`nSettings saved."
                Log ('Saved EDMC profile: ' + $saved)
            } else {
                $status.Text = "No EDMC profile path for $($script:GuiAccount).`nSettings saved."
            }
        } catch {
            $status.Text = 'Save EDMC failed: ' + $_.Exception.Message
        } finally {
            $saveProfile.Enabled = $true
        }
    })
    $form.Controls.Add($saveProfile)

    $resetSandbox = New-Object System.Windows.Forms.Button
    $resetSandbox.Text='RESET SANDBOX'; $resetSandbox.Left=160; $resetSandbox.Top=($y + 50); $resetSandbox.Width=150; $resetSandbox.Height=40
    Style-Button $resetSandbox 'danger'
    $resetSandbox.add_Click({
        $script:GuiAccount = $accountCombo.SelectedItem
        $selected = @($config.accounts | Where-Object { $_.name -eq $script:GuiAccount } | Select-Object -First 1)
        if (-not $selected.Count) { $status.Text = 'No account selected.'; return }
        $acct = $selected[0]
        $confirm = [System.Windows.Forms.MessageBox]::Show(
            "Reset EDMC sandbox for $($acct.name)?`n`nThis closes EDMC and deletes its sandboxed data for this account. Next launch will reseed from the account profile.",
            'Reset EDMC Sandbox', 'YesNo', 'Warning')
        if ($confirm -ne 'Yes') { return }
        try {
            $resetSandbox.Enabled = $false
            $status.Text = 'Resetting EDMC sandbox...'
            $form.Refresh()
            $edmc = @(Get-Process -Name EDMarketConnector -ErrorAction SilentlyContinue)
            if ($edmc.Count) {
                foreach ($p in $edmc) { try { $p.CloseMainWindow() | Out-Null } catch {} }
                Start-Sleep -Milliseconds 1500
                $still = @(Get-Process -Name EDMarketConnector -ErrorAction SilentlyContinue)
                foreach ($p in $still) { try { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } catch {} }
            }
            $removed = Reset-RaxxlaEdmcSandbox $acct $config
            $status.Text = "Reset EDMC sandbox for $($acct.name).`nNext launch will reseed from profile."
            Log ('Reset EDMC sandbox: ' + $removed)
        } catch {
            $status.Text = 'Reset sandbox failed: ' + $_.Exception.Message
            Log ('ERROR: Reset EDMC sandbox failed: ' + $_.Exception.Message)
        } finally {
            $resetSandbox.Enabled = $true
        }
    })
    $form.Controls.Add($resetSandbox)

    $cancel = New-Object System.Windows.Forms.Button
    $cancel.Text='CANCEL'; $cancel.Left=415; $cancel.Top=($y + 50); $cancel.Width=120; $cancel.Height=40
    Style-Button $cancel 'danger'
    $cancel.add_Click({ $script:GuiResult='cancel'; $form.Close() })
    $form.Controls.Add($cancel)

    $form.add_FormClosing({
        try {
            $viewMapFromUi = @{ 'Auto'='Auto'; 'Monitor'='Flat'; 'HMD'='VR' }
            Save-RaxxlaGuiSettings @{
                last_account = [string]$accountCombo.SelectedItem
                last_mode = [string]$controlCombo.SelectedItem
                last_view = [string]$viewMapFromUi[[string]$viewCombo.SelectedItem]
                last_store = [string]$storeCombo.SelectedItem
                last_instances = [int]$numInstances.Value
                selected_tools = @($toolList.CheckedItems | ForEach-Object { ([string]$_) -replace ' \(install\)$','' })
                launch_order = @($orderList.Items)
                obs_scene = [string]$obsSceneBox.Text
                obs_scene_collection = [string]$obsCollectionBox.Text
                skip_intro_videos = [bool]$skipIntroCb.Checked
            }
        } catch {}
    })
    $card.SendToBack()
    $header.BringToFront()
    [void]$form.ShowDialog()
    $form.Dispose()
}

function Show-RaxxlaAccountPicker([object]$Config) {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    $script:PickerResult = $null

    $form = New-Object System.Windows.Forms.Form
    Style-RaxxlaDialog $form 'Raxxla - Select account' 360 230
    $form.TopMost = $true
    $font = New-Object System.Drawing.Font('Segoe UI', 9.5)
    $clrInput=[System.Drawing.Color]::FromArgb(14,20,26); $clrText=[System.Drawing.Color]::FromArgb(225,235,230); $clrMuted=[System.Drawing.Color]::FromArgb(150,170,160); $clrBtn=[System.Drawing.Color]::FromArgb(28,40,36); $clrBorder=[System.Drawing.Color]::FromArgb(55,75,65)

    $label = New-Object System.Windows.Forms.Label
    $label.Text = 'Elite is already running. Choose the EDMC profile to load.'
    $label.Left = 20; $label.Top = 18; $label.Width = 320; $label.Height = 40; $label.Font = $font; $label.ForeColor=$clrMuted
    $form.Controls.Add($label)

    $list = New-Object System.Windows.Forms.ListBox
    $list.Left = 20; $list.Top = 62; $list.Width = 310; $list.Height = 110; $list.Font = $font; $list.BackColor=$clrInput; $list.ForeColor=$clrText; $list.BorderStyle='FixedSingle'
    foreach ($a in @($Config.accounts)) { [void]$list.Items.Add([string]$a.name) }
    if ($list.Items.Count) { $list.SelectedIndex = 0 }
    $form.Controls.Add($list)

    $ok = New-Object System.Windows.Forms.Button
    $ok.Text = 'SWITCH PROFILE'; $ok.Left = 20; $ok.Top = 182; $ok.Width = 160; $ok.Height = 36; $ok.Font = $font; $ok.FlatStyle='Flat'; $ok.BackColor=[System.Drawing.Color]::FromArgb(28,90,55); $ok.ForeColor=[System.Drawing.Color]::White; $ok.FlatAppearance.BorderColor=[System.Drawing.Color]::FromArgb(45,160,95)
    $ok.add_Click({
        $script:PickerResult = [string]$list.SelectedItem
        $form.Close()
    })
    $form.Controls.Add($ok)

    $cancel = New-Object System.Windows.Forms.Button
    $cancel.Text = 'CANCEL'; $cancel.Left = 190; $cancel.Top = 182; $cancel.Width = 140; $cancel.Height = 36; $cancel.Font = $font; $cancel.FlatStyle='Flat'; $cancel.BackColor=$clrBtn; $cancel.ForeColor=$clrText; $cancel.FlatAppearance.BorderColor=$clrBorder
    $cancel.add_Click({
        $script:PickerResult = $null
        $form.Close()
    })
    $form.Controls.Add($cancel)

    $list.add_DoubleClick({
        $script:PickerResult = [string]$list.SelectedItem
        $form.Close()
    })

    [void]$form.ShowDialog()
    $form.Dispose()
    return $script:PickerResult
}

function Switch-RaxxlaAccountLive([object]$AccountRecord, [object]$Config) {
    try {
        Initialize-RaxxlaProfiles $Config

        $edmc = @(Get-Process -Name EDMarketConnector -ErrorAction SilentlyContinue)
        if ($edmc.Count) {
            Log ('Closing EDMC pid(s) before profile switch: ' + ($edmc.Id -join ','))
            foreach ($p in $edmc) { try { [void]$p.CloseMainWindow() } catch {} }
            $deadline = (Get-Date).AddMilliseconds(1500)
            do {
                Start-Sleep -Milliseconds 200
                $still = @(Get-Process -Name EDMarketConnector -ErrorAction SilentlyContinue)
            } while ($still.Count -and (Get-Date) -lt $deadline)
            if ($still.Count) {
                $still | Stop-Process -Force -ErrorAction SilentlyContinue
                Start-Sleep -Milliseconds 200
                Log 'Force-closed EDMC after graceful close timed out.'
            }
        }

        $profilePath = [string]$AccountRecord.edmc_profile
        if (-not $profilePath) { Log ('No EDMC profile path for account ' + $AccountRecord.name); return }
        if (-not (Test-Path -LiteralPath $profilePath)) { Initialize-RaxxlaProfiles $Config }

        $useSandbox = $true
        if ($Config.settings.PSObject.Properties['edmc_sandbox_mode']) { $useSandbox = [bool]$Config.settings.edmc_sandbox_mode }
        $sandbox = $null; $switch = $null
        if ($useSandbox) {
            $sandbox = Ensure-RaxxlaEdmcSandbox $AccountRecord $Config
            Log ('EDMC sandbox ready: ' + $sandbox.SandboxEdmcRoot)
        } else {
            $switch = Switch-RaxxlaProfile -ProfilePath $profilePath -Config $Config -JournalDir ([string]$AccountRecord.journal_dir)
            Log ('Swapped EDMC profile to ' + $AccountRecord.name + '; main snapshot=' + $switch.MainBackup)
        }

        $vr = @(Get-Process vrserver, vrmonitor -ErrorAction SilentlyContinue).Count -gt 0
        try {
            . $overlayHelper
            Set-ModernOverlayStandalone -Enabled $vr -Logger { param($s) Log ('OVERLAY: ' + $s) }
        } catch { Log ('WARNING: overlay mode failed: ' + $_.Exception.Message) }

        if (Test-Path -LiteralPath $edmcExe) {
            if ($sandbox) {
                $psi = New-Object System.Diagnostics.ProcessStartInfo
                $psi.FileName = $edmcExe
                $psi.WorkingDirectory = Split-Path -Parent $edmcExe
                $psi.UseShellExecute = $false
                $psi.EnvironmentVariables['LOCALAPPDATA'] = [string]$sandbox.SandboxLocalAppData
                $p = [System.Diagnostics.Process]::Start($psi)
                if ($p) { Log ('Restarted sandboxed EDMC pid=' + $p.Id) }
            } else {
                $p = Start-Process -FilePath $edmcExe -PassThru
                if ($p) { Log ('Restarted EDMC pid=' + $p.Id) }
            }
        }

        if ($sandbox) {
            $watcherArgs = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $watcherPath + '" -Pids "" -ProfilePath "' + $profilePath + '" -SandboxEdmcRoot "' + $sandbox.SandboxEdmcRoot + '"'
            Start-Process -FilePath $psExe -ArgumentList $watcherArgs -WindowStyle Hidden | Out-Null
            Log 'Spawned session watcher to save sandboxed EDMC profile when Elite exits.'
        } else {
            $watcherArgs = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $watcherPath + '" -Pids "" -ProfilePath "' + $profilePath + '" -MainBackup "' + $switch.MainBackup + '"'
            Start-Process -FilePath $psExe -ArgumentList $watcherArgs -WindowStyle Hidden | Out-Null
            Log 'Spawned session watcher to restore the main EDMC snapshot when Elite exits.'
        }
        Write-Output ('Switched EDMC profile to ' + $AccountRecord.name)
    } catch {
        Log ('ERROR: account switch failed: ' + $_.Exception.Message)
        throw
    }
}

if ($Gui) {
    while ($true) {
        Show-RaxxlaGui
        if ($script:GuiResult -eq 'cancel') { return }
        if ($script:GuiResult -eq 'update') { Invoke-EdUpUpdate; continue }
        if ($script:GuiResult -eq 'updates') { Show-RaxxlaUpdatesForm; continue }
        if ($script:GuiResult -eq 'shortcuts') {
            Add-Type -AssemblyName System.Windows.Forms
            Add-Type -AssemblyName System.Drawing
            $sf = New-Object System.Windows.Forms.Form
            Style-RaxxlaDialog $sf 'Raxxla Shortcut Builder' 520 340
            $font2 = New-Object System.Drawing.Font('Segoe UI', 9.5)
            $clrInput=[System.Drawing.Color]::FromArgb(14,20,26); $clrText=[System.Drawing.Color]::FromArgb(225,235,230); $clrMuted=[System.Drawing.Color]::FromArgb(150,170,160); $clrBtn=[System.Drawing.Color]::FromArgb(28,40,36); $clrBorder=[System.Drawing.Color]::FromArgb(55,75,65)
            $y2 = 16
            function Add-L2($t,$y){ $l=New-Object System.Windows.Forms.Label; $l.Text=$t; $l.Left=16; $l.Top=($y+3); $l.Width=130; $l.Font=$font2; $l.ForeColor=$clrMuted; $sf.Controls.Add($l) }
            function Add-C2($items,$y){ $c=New-Object System.Windows.Forms.ComboBox; $c.Left=150; $c.Top=$y; $c.Width=340; $c.DropDownStyle='DropDownList'; $c.Font=$font2; $c.BackColor=$clrInput; $c.ForeColor=$clrText; $c.FlatStyle='Flat'; foreach($i in $items){[void]$c.Items.Add($i)}; if($c.Items.Count){$c.SelectedIndex=0}; $sf.Controls.Add($c); return $c }
            Add-L2 'Type' $y2; $typeC = Add-C2 @('Quick Launch','GUI','Both') $y2; $y2 += 34
            Add-L2 'Account' $y2; $acctC = Add-C2 @(@($config.accounts | ForEach-Object { [string]$_.name })) $y2; $y2 += 34
            Add-L2 'Store' $y2; $storeC = Add-C2 @('Steam','Epic','Frontier','Microsoft Store') $y2; $y2 += 34
            Add-L2 'Display' $y2; $viewC = Add-C2 @('Auto','Monitor','HMD') $y2; $y2 += 34
            Add-L2 'Game copies' $y2; $instN = New-Object System.Windows.Forms.NumericUpDown; $instN.Left=150; $instN.Top=$y2; $instN.Width=340; $instN.Minimum=1; $instN.Maximum=4; $instN.Value=1; $instN.Font=$font2; $instN.BackColor=$clrInput; $instN.ForeColor=$clrText; $sf.Controls.Add($instN); $y2 += 34
            Add-L2 'Controls' $y2; $ctrlC = Add-C2 @('Auto','Sticks','Gamepad','KeyboardMouse') $y2; $y2 += 34
            Add-L2 'Shortcut name' $y2; $nameT = New-Object System.Windows.Forms.TextBox; $nameT.Left=150; $nameT.Top=$y2; $nameT.Width=340; $nameT.Font=$font2; $nameT.Text='Raxxla Quick Launch'; $nameT.BackColor=$clrInput; $nameT.ForeColor=$clrText; $nameT.BorderStyle='FixedSingle'; $sf.Controls.Add($nameT); $y2 += 44
            $ok = New-Object System.Windows.Forms.Button; $ok.Text='CREATE'; $ok.Left=150; $ok.Top=$y2; $ok.Width=120; $ok.Height=38; $ok.Font=$font2; $ok.FlatStyle='Flat'; $ok.BackColor=[System.Drawing.Color]::FromArgb(28,90,55); $ok.ForeColor=[System.Drawing.Color]::White; $ok.FlatAppearance.BorderColor=[System.Drawing.Color]::FromArgb(45,160,95)
            $ok.add_Click({
                $modeMap = @{ 'Quick Launch'='quick'; 'GUI'='gui'; 'Both'='both' }
                $viewMap = @{ 'Auto'='Auto'; 'Monitor'='Flat'; 'HMD'='VR' }
                $sm = $modeMap[[string]$typeC.SelectedItem]
                $sv = $viewMap[[string]$viewC.SelectedItem]
                $setupScript = Join-Path $base 'Setup-Raxxla.ps1'
                try {
                    if (Test-Path -LiteralPath $setupScript) {
                        & $setupScript -InstallDir $base -ShortcutsOnly -ShortcutMode $sm -ShortcutAccount ([string]$acctC.SelectedItem) -ShortcutStore ([string]$storeC.SelectedItem) -ShortcutView $sv -ShortcutInstances ([int]$instN.Value) -ShortcutControlMode ([string]$ctrlC.SelectedItem) -ShortcutName ([string]$nameT.Text)
                        [void][Windows.Forms.MessageBox]::Show("Shortcut created ($sm).", 'Raxxla')
                        $sf.Close()
                    } else {
                        [void][Windows.Forms.MessageBox]::Show('Setup-Raxxla.ps1 was not found.', 'Raxxla')
                    }
                } catch {
                    [void][Windows.Forms.MessageBox]::Show(('Could not create shortcut: ' + $_.Exception.Message), 'Raxxla')
                }
            })
            $cancelB = New-Object System.Windows.Forms.Button; $cancelB.Text='CANCEL'; $cancelB.Left=280; $cancelB.Top=$y2; $cancelB.Width=120; $cancelB.Height=38; $cancelB.Font=$font2; $cancelB.FlatStyle='Flat'; $cancelB.BackColor=$clrBtn; $cancelB.ForeColor=$clrText; $cancelB.FlatAppearance.BorderColor=$clrBorder; $cancelB.add_Click({ $sf.Close() })
            $sf.Controls.AddRange(@($ok,$cancelB))
            [void]$sf.ShowDialog(); $sf.Dispose()
            continue
        }

        if ($script:GuiResult -eq 'accounts') {
            Show-RaxxlaAccountsForm
            continue
        }
        if ($script:GuiResult -eq 'saveprofile') {
            Initialize-RaxxlaProfiles $config
            $selected = @($config.accounts | Where-Object { $_.name -eq $script:GuiAccount } | Select-Object -First 1)
            if ($selected.Count -and $selected[0].edmc_profile) {
                $useSandbox = $true
                if ($config.settings.PSObject.Properties['edmc_sandbox_mode']) { $useSandbox = [bool]$config.settings.edmc_sandbox_mode }
                if ($useSandbox) { $saved = Save-RaxxlaProfileFromSandbox $selected[0] $config }
                else { $saved = Save-RaxxlaProfile ([string]$selected[0].edmc_profile) $config }
                Write-Output ('Saved EDMC profile: ' + $saved)
                Log ('Saved EDMC profile: ' + $saved)
            }
            continue
        }
        $Account = $script:GuiAccount
        $Mode = $script:GuiMode
        $View = $script:GuiView
        $Store = $script:GuiStore
        $Instances = $script:GuiInstances
        if ($null -ne $script:GuiTools) { $Tools = @($script:GuiTools) }
        break
    }
}

if ($null -eq $Tools -or @($Tools).Count -eq 0) {
    $savedTools = @()
    if ($config.settings.PSObject.Properties['selected_tools']) { $savedTools = @($config.settings.selected_tools) }
    if ($savedTools.Count -gt 0) { $Tools = $savedTools }
}

Log 'BEGIN Raxxla Launcher'

$runningGame = @(Get-Process EliteDangerous64, EDLaunch, MinEdLauncher -ErrorAction SilentlyContinue)
if ($runningGame.Count) {
    if ($DetectOnly) {
        Log 'Elite is already running; detect only, nothing changed.'
        return
    }
    Log 'Elite is already running; switching EDMC profile instead of launching.'
    $picked = ''
    if ($Gui -and $Account) {
        $picked = $Account
    } else {
        $picked = Show-RaxxlaAccountPicker -Config $config
    }
    if (-not $picked) {
        Log 'Account switch cancelled.'
        return
    }
    $pickedRecord = @($config.accounts | Where-Object { $_.name -eq $picked } | Select-Object -First 1)
    if (-not $pickedRecord.Count) { throw ('Selected account not found: ' + $picked) }
    Switch-RaxxlaAccountLive -AccountRecord $pickedRecord[0] -Config $config
    return
}

$vr = if ($View -eq 'VR') { $true } elseif ($View -eq 'Flat') { $false } else { @(Get-Process vrserver,vrmonitor -ErrorAction SilentlyContinue).Count -gt 0 }
$gamepadSlots = @(Test-XInput)
$gamepad = $gamepadSlots.Count -gt 0
$sticks = Test-FlightSticks
if ($Mode -ne 'Auto') { $chosen = $Mode }
elseif ($sticks) { $chosen = 'Sticks' }
elseif ($gamepad) { $chosen = 'Pad' }
else { $chosen = 'KeyboardMouse' }

$accountRecord = @($config.accounts | Where-Object { $_.name -eq $Account } | Select-Object -First 1)
if (-not $accountRecord.Count) { $accountRecord = @($config.accounts | Select-Object -First 1) }
$summary = "ACCOUNT=$($accountRecord[0].name) MODE=$chosen VR=$vr GAMEPAD=$gamepad STICKS=$sticks STORE=$Store INSTANCES=$Instances"
Write-Output $summary
Log $summary
if ($DetectOnly) { Log 'Detect only; nothing changed.'; return }

if (-not $NoUpdate) {
    $policy = [string]$config.settings.update_policy
    if (-not $policy) { $policy = 'off' }
    if ($policy -eq 'auto') { Invoke-EdUpUpdate; Invoke-RaxxlaPreflight -Apply }
    elseif ($policy -eq 'check') { Invoke-RaxxlaPreflight }
}

# Optional: skip intro videos (works with or without ED-UP)
if ([bool]$config.settings.skip_intro_videos) { Set-RaxxlaIntroVideosSkip -Enable $true -GameDir $gameDir }
# Enforce ED-UP -> EDHM 2DMigoto chain when EDHM proxy is installed
Ensure-EdUpEdhmChain $gameDir
# Offer ED-UP install / optional performance tuning once if missing (GUI only)
if ($Gui) { [void](Ensure-EdUpInstalledOrPrompt) }

# EDMC account isolation: per-account sandbox (prevents cross-account/main poisoning).
Initialize-RaxxlaProfiles $config
$profilePath = [string]$accountRecord[0].edmc_profile
$mainBackup = ''
$edmcSandboxLocal = ''
$useEdmcSandbox = $true
if ($config.settings.PSObject.Properties['edmc_sandbox_mode']) { $useEdmcSandbox = [bool]$config.settings.edmc_sandbox_mode }
if ($profilePath) {
    if (-not (Test-Path -LiteralPath $profilePath)) { Initialize-RaxxlaProfiles $config }
    if ($useEdmcSandbox) {
        $sb = Ensure-RaxxlaEdmcSandbox $accountRecord[0] $config
        $edmcSandboxLocal = [string]$sb.SandboxLocalAppData
        Log ('EDMC sandbox ready for ' + $accountRecord[0].name + ': ' + $sb.SandboxEdmcRoot)
    } elseif (Test-Path -LiteralPath $profilePath) {
        $switch = Switch-RaxxlaProfile -ProfilePath $profilePath -Config $config -JournalDir ([string]$accountRecord[0].journal_dir)
        $mainBackup = $switch.MainBackup
        Log ('Swapped EDMC profile for account ' + $accountRecord[0].name + '; main snapshot=' + $mainBackup)
    }
}

# Overlay profile: standalone window in VR so Desktop+ can pin it; normal overlay in flat.
try {
    . $overlayHelper
    Set-ModernOverlayStandalone -Enabled $vr -Logger { param($s) Log ('OVERLAY: ' + $s) }
} catch { Log ('WARNING: overlay mode failed: ' + $_.Exception.Message) }

# Resolve launch targets in priority order. For multi-copy, move to next account/store entry.
$launchOrder = @()
if ($config.settings.PSObject.Properties['launch_order']) { $launchOrder = @($config.settings.launch_order) }
$orderedAccounts = @()
foreach ($n in $launchOrder) {
    $m = @($config.accounts | Where-Object { $_.name -eq $n } | Select-Object -First 1)
    if ($m.Count -and -not ($orderedAccounts | Where-Object { $_.name -eq $m[0].name }).Count) { $orderedAccounts += $m[0] }
}
foreach ($a in @($config.accounts)) {
    if (-not ($orderedAccounts | Where-Object { $_.name -eq $a.name }).Count) { $orderedAccounts += $a }
}
# Ensure selected account is first for primary launch.
$selectedFirst = @($orderedAccounts | Where-Object { $_.name -eq $accountRecord[0].name })
$rest = @($orderedAccounts | Where-Object { $_.name -ne $accountRecord[0].name })
$orderedAccounts = @($selectedFirst + $rest)

function Test-RaxxlaLaunchTarget([object]$t) {
    $exe = [string]$t.launcher
    if ([string]::IsNullOrWhiteSpace($exe)) { return $false }
    if ($exe -match '^steam://') { return $true }
    return (Test-Path -LiteralPath $exe)
}

function Resolve-RaxxlaLaunchArgs([object]$t) {
    $exe = [string]$t.launcher
    $argsLine = [string]$t.arguments
    $storeNorm = [string]$t.store
    $isMinEd = ($exe -match 'MinEdLauncher\.exe$')
    if ($isMinEd -and [string]::IsNullOrWhiteSpace($argsLine)) {
        switch ($storeNorm) {
            'Steam' { $argsLine = '/steam /edo /autorun /autoquit' }
            'Epic' { $argsLine = '/epic /edo /autorun /autoquit' }
            'Frontier' { $argsLine = '/frontier /edo /autorun /autoquit' }
            default { $argsLine = '/edo /autorun /autoquit' }
        }
    } elseif ($isMinEd -and $argsLine -notmatch '(?i)(^|\s)/(steam|epic|frontier)(\s|$)') {
        switch ($storeNorm) {
            'Steam' { $argsLine = ($argsLine + ' /steam').Trim() }
            'Epic' { $argsLine = ($argsLine + ' /epic').Trim() }
            'Frontier' { $argsLine = ($argsLine + ' /frontier').Trim() }
            default { }
        }
    }
    return $argsLine
}

$launchTargets = @()
foreach ($a in $orderedAccounts) {
    if ($launchTargets.Count -ge $Instances) { break }
    if (Test-RaxxlaLaunchTarget $a) {
        $launchTargets += $a
    } else {
        Log ('Skipping launch target "' + [string]$a.name + '" (store=' + [string]$a.store + '): launcher missing/invalid: ' + [string]$a.launcher)
    }
}
if ($launchTargets.Count -lt $Instances) {
    Log ("WARNING: requested $Instances game copies but only $($launchTargets.Count) valid distinct account/store targets available. Configure additional accounts in RaxxlaConfig.json and launch_order.")
}

$owned = @()
if ($launchTargets.Count -le 1) {
    & $launcher -Controller $chosen 2>&1 | ForEach-Object { Write-Output $_; Log $_ }
} else {
    Log ('Multi-copy launch: ' + (($launchTargets | ForEach-Object { [string]$_.name + '[' + [string]$_.store + ']' }) -join ' -> '))
    # First target gets full EliteLaunch treatment (binds/TARGET/MinEdLauncher flow).
    & $launcher -Controller $chosen 2>&1 | ForEach-Object { Write-Output $_; Log $_ }
    # Additional targets: launch their configured store/launcher directly.
    for ($i = 1; $i -lt $launchTargets.Count; $i++) {
        $t = $launchTargets[$i]
        $exe = [string]$t.launcher
        $storeNorm = [string]$t.store
        $argsLine = Resolve-RaxxlaLaunchArgs $t
        if ($storeNorm -eq 'Microsoft Store') {
            Log ('WARNING: Microsoft Store multi-copy support is limited/untested; attempting launch for ' + $t.name)
        }
        Log ('Launching additional copy ' + ($i+1) + '/' + $launchTargets.Count + ': ' + $t.name + ' [' + $storeNorm + '] -> ' + $exe + ' ' + $argsLine)
        if ($exe -match '^steam://') {
            $p = Start-Process -FilePath $exe -WindowStyle Minimized -PassThru
        } else {
            $p = Start-Process -FilePath $exe -ArgumentList $argsLine -WindowStyle Minimized -PassThru
        }
        if ($p) { $owned += $p.Id; Log ('Started client pid=' + $p.Id) }
        Start-Sleep -Seconds 2
    }
}

Start-Sleep -Seconds 2
Start-RaxxlaTools -SelectedTools @($Tools) -JournalDir ([string]$accountRecord[0].journal_dir) -EdmcSandboxLocalAppData $edmcSandboxLocal

if ($profilePath -or $owned.Count) {
    $watcherArgs = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $watcherPath + '" -Pids "' + ($owned -join ',') + '"'
    if ($profilePath -and $edmcSandboxLocal) {
        $sandboxEdmcRoot = Join-Path $edmcSandboxLocal 'EDMarketConnector'
        $watcherArgs += ' -ProfilePath "' + $profilePath + '" -SandboxEdmcRoot "' + $sandboxEdmcRoot + '"'
    } elseif ($profilePath -and $mainBackup) {
        $watcherArgs += ' -ProfilePath "' + $profilePath + '" -MainBackup "' + $mainBackup + '"'
    }
    Start-Process -FilePath $psExe -ArgumentList $watcherArgs -WindowStyle Hidden | Out-Null
    Log 'Spawned session watcher.'
}

Log 'DONE'

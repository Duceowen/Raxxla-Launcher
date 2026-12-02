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

function Start-RaxxlaTools([string]$Name, [string]$JournalDir) {
    if ($NoTools) { Log 'Companion tool launching disabled.'; return }
    $names = Get-RaxxlaPresetTools $Name
    if (-not $names.Count) { Log ('Preset ' + $Name + ': no companion tools.'); return }
    Log ('Preset ' + $Name + ': ' + ($names -join ', '))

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
        if ($toolName -eq 'OBS') { Initialize-ObsSettings }

        try {
            if ($type -eq 'app') {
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
    if (-not (Test-Path -LiteralPath $preflight)) { [void][Windows.Forms.MessageBox]::Show('Update checker not found.', 'Raxxla'); return }
    $summary = @()
    if ($Mode -eq 'apply' -and ($Targets -contains 'ED-UP')) {
        Invoke-EdUpUpdate
        $summary += 'ED-UP update applied if available.'
    }
    $otherTargets = @($Targets | Where-Object { $_ -ne 'ED-UP' })
    if ($otherTargets.Count) {
        $argsLine = @('-Quiet','-Only',($otherTargets -join ','),'-ConfigPath',(Join-Path $base 'RaxxlaConfig.json'))
        if ($Mode -eq 'apply') { $argsLine += '-ApplyUpdates' }
        & $preflight @argsLine
        $statusFile = Join-Path $logDir 'update-status.json'
        if (Test-Path -LiteralPath $statusFile) {
            $status = Get-Content -LiteralPath $statusFile -Raw | ConvertFrom-Json
            if ($status.Count) { $summary += ('Updates: ' + ($status.Updates -join '; ')) } else { $summary += 'Everything checked is up to date.' }
        }
    }
    [void][Windows.Forms.MessageBox]::Show(($summary -join "`n"), 'Raxxla update center')
}

function Show-RaxxlaUpdatesForm {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    $script:UpdateMode = 'check'
    $script:UpdateTargets = @()

    $form = New-Object System.Windows.Forms.Form
    $form.Text = 'Raxxla - Updates'
    $form.Size = New-Object System.Drawing.Size(460, 390)
    $form.StartPosition = 'CenterScreen'
    $form.FormBorderStyle = 'FixedDialog'
    $form.MaximizeBox = $false
    $form.BackColor = [System.Drawing.Color]::FromArgb(8,16,20)
    $form.ForeColor = [System.Drawing.Color]::FromArgb(57,255,20)
    $iconPath = Join-Path $base 'Raxxla.ico'
    if (Test-Path -LiteralPath $iconPath) { try { $form.Icon = [System.Drawing.Icon]::FromFile($iconPath) } catch {} }
    $font = New-Object System.Drawing.Font('Consolas', 10)

    $note = New-Object System.Windows.Forms.Label
    $note.Text = "Check is safe. Apply only affects tools with verified updaters.`nEDMC plugins and third-party apps are check-only with download links."
    $note.Left=20; $note.Top=18; $note.Width=400; $note.Height=45; $note.Font=$font
    $form.Controls.Add($note)

    $list = New-Object System.Windows.Forms.CheckedListBox
    $list.Left=20; $list.Top=70; $list.Width=400; $list.Height=190; $list.Font=$font
    foreach($i in @('ED-UP','EDMC plugins','EDHM UI','EDHM 2DMigoto','Companion apps')){ [void]$list.Items.Add($i) }
    $form.Controls.Add($list)

    $check = New-Object System.Windows.Forms.Button
    $check.Text='CHECK SELECTED'; $check.Left=20; $check.Top=280; $check.Width=140; $check.Height=36; $check.Font=$font
    $check.add_Click({
        $script:UpdateMode='check'
        $script:UpdateTargets=@(); for($i=0;$i -lt $list.Items.Count;$i++){ if($list.GetItemChecked($i)){ $script:UpdateTargets += [string]$list.Items[$i] } }
        $form.Close()
    })
    $apply = New-Object System.Windows.Forms.Button
    $apply.Text='APPLY SAFE UPDATES'; $apply.Left=170; $apply.Top=280; $apply.Width=180; $apply.Height=36; $apply.Font=$font
    $apply.add_Click({
        $script:UpdateMode='apply'
        $script:UpdateTargets=@(); for($i=0;$i -lt $list.Items.Count;$i++){ if($list.GetItemChecked($i)){ $script:UpdateTargets += [string]$list.Items[$i] } }
        $form.Close()
    })
    $cancel = New-Object System.Windows.Forms.Button
    $cancel.Text='CLOSE'; $cancel.Left=360; $cancel.Top=280; $cancel.Width=60; $cancel.Height=36; $cancel.Font=$font
    $cancel.add_Click({ $script:UpdateMode='cancel'; $form.Close() })
    $form.Controls.AddRange(@($check,$apply,$cancel))
    [void]$form.ShowDialog()
    $form.Dispose()
    if ($script:UpdateMode -ne 'cancel' -and $script:UpdateTargets.Count) { Invoke-UpdateCenter $script:UpdateMode $script:UpdateTargets }
}

function Show-RaxxlaGui {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    $script:GuiResult = 'cancel'
    $form = New-Object System.Windows.Forms.Form
    $form.Text = 'Raxxla Launcher'
    $form.Size = New-Object System.Drawing.Size(520, 620)
    $form.StartPosition = 'CenterScreen'
    $form.FormBorderStyle = 'FixedDialog'
    $form.MaximizeBox = $false
    $form.BackColor = [System.Drawing.Color]::FromArgb(8,16,20)
    $form.ForeColor = [System.Drawing.Color]::FromArgb(57,255,20)
    $iconPath = Join-Path $base 'Raxxla.ico'
    if (Test-Path -LiteralPath $iconPath) { try { $form.Icon = [System.Drawing.Icon]::FromFile($iconPath) } catch {} }
    $font = New-Object System.Drawing.Font('Consolas', 11)

    $y = 24
    function Add-Label($text, $yPos) {
        $l = New-Object System.Windows.Forms.Label
        $l.Text = $text; $l.Left=20; $l.Top=$yPos; $l.Width=110; $l.Font=$font
        $form.Controls.Add($l)
    }
    function Add-Combo($name, $items, $yPos, [int]$selected=0) {
        $c = New-Object System.Windows.Forms.ComboBox
        $c.Name=$name; $c.Left=135; $c.Top=$yPos; $c.Width=250; $c.DropDownStyle='DropDownList'; $c.Font=$font
        foreach($i in $items){ [void]$c.Items.Add($i) }
        $c.SelectedIndex=$selected
        $form.Controls.Add($c)
        return $c
    }

    Add-Label 'Account' $y
    $accountNames = @($config.accounts | ForEach-Object { $_.name })
    $accountCombo = Add-Combo 'Account' $accountNames $y
    if ($Account -and $accountNames -contains $Account) { $accountCombo.SelectedItem = $Account }
    $y += 38

    Add-Label 'Controls' $y
    $controlCombo = Add-Combo 'Controls' @('Auto','Sticks','Gamepad','KeyboardMouse') $y
    if (@('Auto','Sticks','Gamepad','KeyboardMouse') -contains $Mode) { $controlCombo.SelectedItem = $Mode }
    $y += 38

    Add-Label 'View' $y
    $viewCombo = Add-Combo 'View' @('Auto','Flat','VR') $y
    $viewCombo.SelectedItem = $View
    $y += 38

    Add-Label 'Store' $y
    $storeCombo = Add-Combo 'Store' @('Steam','Epic','Frontier') $y
    $storeCombo.SelectedItem = $Store
    $y += 38

    Add-Label 'Instances' $y
    $numInstances = New-Object System.Windows.Forms.NumericUpDown
    $numInstances.Left=135; $numInstances.Top=$y; $numInstances.Width=250; $numInstances.Minimum=1; $numInstances.Maximum=4; $numInstances.Value=[decimal]$Instances; $numInstances.Font=$font
    $form.Controls.Add($numInstances)
    $y += 40

    Add-Label 'Preset' $y
    $presetNames = @($config.presets.PSObject.Properties.Name)
    $presetCombo = Add-Combo 'Preset' $presetNames $y
    if ($presetNames -contains $Preset) { $presetCombo.SelectedItem = $Preset }
    $y += 38

    $toolLabel = New-Object System.Windows.Forms.Label
    $toolLabel.Text = 'Companions'; $toolLabel.Left = 20; $toolLabel.Top = $y; $toolLabel.Width = 110; $toolLabel.Font = $font
    $form.Controls.Add($toolLabel)

    $toolList = New-Object System.Windows.Forms.CheckedListBox
    $toolList.Left = 135; $toolList.Top = $y; $toolList.Width = 350; $toolList.Height = 155; $toolList.Font = $font
    foreach ($t in @($config.tools)) { if ($t.type -notin @('url','update')) { [void]$toolList.Items.Add([string]$t.name) } }
    $form.Controls.Add($toolList)

    $script:UpdatingToolChecks = $false
    function Set-RaxxlaPresetChecks([string]$PresetName) {
        if (-not $PresetName) { return }
        $script:UpdatingToolChecks = $true
        $wanted = @()
        $prop = $config.presets.PSObject.Properties[$PresetName]
        if ($prop) { $wanted = @($prop.Value) }
        for ($i = 0; $i -lt $toolList.Items.Count; $i++) {
            $toolList.SetItemChecked($i, ($wanted -contains [string]$toolList.Items[$i]))
        }
        $script:UpdatingToolChecks = $false
    }
    $presetCombo.add_SelectedIndexChanged({ Set-RaxxlaPresetChecks $presetCombo.SelectedItem })
    $toolList.add_ItemCheck({
        if (-not $script:UpdatingToolChecks -and $presetCombo.SelectedItem -ne 'Custom') {
            $script:UpdatingToolChecks = $true
            $presetCombo.SelectedItem = 'Custom'
            $script:UpdatingToolChecks = $false
        }
    })
    Set-RaxxlaPresetChecks $presetCombo.SelectedItem
    $y += 165

    $status = New-Object System.Windows.Forms.Label
    $status.Left=20; $status.Top=$y; $status.Width=460; $status.Height=50; $status.Font=$font
    $ready = @($config.accounts | Where-Object { $_.edmc_profile -and (Test-Path -LiteralPath $_.edmc_profile) }).Count
    $status.Text = "EDMC profiles ready: $ready/$($config.accounts.Count)`nPreset chooses companion tools. Custom uses the checked list.`nSHORTCUTS recreates both desktop icons. SAVE EDMC PROFILE snapshots the selected account."
    $form.Controls.Add($status)
    $y += 62

    $launch = New-Object System.Windows.Forms.Button
    $launch.Text='LAUNCH ELITE'; $launch.Left=20; $launch.Top=$y; $launch.Width=160; $launch.Height=36; $launch.Font=$font
    $launch.add_Click({
        $script:GuiAccount = $accountCombo.SelectedItem
        $script:GuiMode = $controlCombo.SelectedItem
        $script:GuiView = $viewCombo.SelectedItem
        $script:GuiStore = $storeCombo.SelectedItem
        $script:GuiInstances = [int]$numInstances.Value
        $script:GuiPreset = $presetCombo.SelectedItem
        $script:GuiTools = @($toolList.CheckedItems)
        $script:GuiResult = 'launch'
        $form.Close()
    })
    $form.Controls.Add($launch)

    $update = New-Object System.Windows.Forms.Button
    $update.Text='UPDATES'; $update.Left=190; $update.Top=$y; $update.Width=120; $update.Height=36; $update.Font=$font
    $update.add_Click({ $script:GuiResult='updates'; $form.Close() })
    $form.Controls.Add($update)

    $shortcuts = New-Object System.Windows.Forms.Button
    $shortcuts.Text='SHORTCUTS'; $shortcuts.Left=320; $shortcuts.Top=$y; $shortcuts.Width=180; $shortcuts.Height=36; $shortcuts.Font=$font
    $shortcuts.add_Click({ $script:GuiResult='shortcuts'; $form.Close() })
    $form.Controls.Add($shortcuts)

    $cancel = New-Object System.Windows.Forms.Button
    $cancel.Text='CANCEL'; $cancel.Left=320; $cancel.Top=($y + 44); $cancel.Width=80; $cancel.Height=36; $cancel.Font=$font
    $cancel.add_Click({ $script:GuiResult='cancel'; $form.Close() })
    $form.Controls.Add($cancel)

    $saveProfile = New-Object System.Windows.Forms.Button
    $saveProfile.Text='SAVE EDMC PROFILE'; $saveProfile.Left=20; $saveProfile.Top=($y + 44); $saveProfile.Width=290; $saveProfile.Height=36; $saveProfile.Font=$font
    $saveProfile.add_Click({
        $script:GuiAccount = $accountCombo.SelectedItem
        $script:GuiResult='saveprofile'
        $form.Close()
    })
    $form.Controls.Add($saveProfile)

    [void]$form.ShowDialog()
    $form.Dispose()
}

function Show-RaxxlaAccountPicker([object]$Config) {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    $script:PickerResult = $null

    $form = New-Object System.Windows.Forms.Form
    $form.Text = 'Raxxla - Select account'
    $form.Size = New-Object System.Drawing.Size(370, 250)
    $form.StartPosition = 'CenterScreen'
    $form.FormBorderStyle = 'FixedDialog'
    $form.MaximizeBox = $false
    $form.TopMost = $true
    $form.BackColor = [System.Drawing.Color]::FromArgb(8, 16, 20)
    $form.ForeColor = [System.Drawing.Color]::FromArgb(57, 255, 20)
    $iconPath = Join-Path $base 'Raxxla.ico'
    if (Test-Path -LiteralPath $iconPath) { try { $form.Icon = [System.Drawing.Icon]::FromFile($iconPath) } catch {} }
    $font = New-Object System.Drawing.Font('Consolas', 11)

    $label = New-Object System.Windows.Forms.Label
    $label.Text = 'Elite is already running. Choose the EDMC profile to load.'
    $label.Left = 20; $label.Top = 18; $label.Width = 320; $label.Height = 40; $label.Font = $font
    $form.Controls.Add($label)

    $list = New-Object System.Windows.Forms.ListBox
    $list.Left = 20; $list.Top = 62; $list.Width = 310; $list.Height = 110; $list.Font = $font
    foreach ($a in @($Config.accounts)) { [void]$list.Items.Add([string]$a.name) }
    if ($list.Items.Count) { $list.SelectedIndex = 0 }
    $form.Controls.Add($list)

    $ok = New-Object System.Windows.Forms.Button
    $ok.Text = 'SWITCH PROFILE'; $ok.Left = 20; $ok.Top = 182; $ok.Width = 160; $ok.Height = 34; $ok.Font = $font
    $ok.add_Click({
        $script:PickerResult = [string]$list.SelectedItem
        $form.Close()
    })
    $form.Controls.Add($ok)

    $cancel = New-Object System.Windows.Forms.Button
    $cancel.Text = 'CANCEL'; $cancel.Left = 190; $cancel.Top = 182; $cancel.Width = 140; $cancel.Height = 34; $cancel.Font = $font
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
            Start-Sleep -Seconds 3
            $still = @(Get-Process -Name EDMarketConnector -ErrorAction SilentlyContinue)
            if ($still.Count) {
                $still | Stop-Process -Force -ErrorAction SilentlyContinue
                Log 'Force-closed EDMC after graceful close timed out.'
            }
        }

        $profilePath = [string]$AccountRecord.edmc_profile
        if (-not $profilePath -or -not (Test-Path -LiteralPath $profilePath)) {
            Log ('No EDMC profile found for account ' + $AccountRecord.name)
            return
        }

        $switch = Switch-RaxxlaProfile -ProfilePath $profilePath -Config $Config -JournalDir ([string]$AccountRecord.journal_dir)
        Log ('Swapped EDMC profile to ' + $AccountRecord.name + '; main snapshot=' + $switch.MainBackup)

        $vr = @(Get-Process vrserver, vrmonitor -ErrorAction SilentlyContinue).Count -gt 0
        try {
            . $overlayHelper
            Set-ModernOverlayStandalone -Enabled $vr -Logger { param($s) Log ('OVERLAY: ' + $s) }
        } catch { Log ('WARNING: overlay mode failed: ' + $_.Exception.Message) }

        if (Test-Path -LiteralPath $edmcExe) {
            $p = Start-Process -FilePath $edmcExe -PassThru
            if ($p) { Log ('Restarted EDMC pid=' + $p.Id) }
        }

        $watcherArgs = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $watcherPath + '" -Pids "" -ProfilePath "' + $profilePath + '" -MainBackup "' + $switch.MainBackup + '"'
        Start-Process -FilePath $psExe -ArgumentList $watcherArgs -WindowStyle Hidden | Out-Null
        Log 'Spawned session watcher to restore the main EDMC snapshot when Elite exits.'
        Write-Output ('Switched EDMC profile to ' + $AccountRecord.name)
    } catch {
        Log ('ERROR: account switch failed: ' + $_.Exception.Message)
        throw
    }
}

if ($Gui) {
    Show-RaxxlaGui
    if ($script:GuiResult -eq 'cancel') { return }
    if ($script:GuiResult -eq 'update') { Invoke-EdUpUpdate; return }
    if ($script:GuiResult -eq 'updates') { Show-RaxxlaUpdatesForm; return }
    if ($script:GuiResult -eq 'shortcuts') {
        $setupScript = Join-Path $base 'Setup-Raxxla.ps1'
        try {
            if (Test-Path -LiteralPath $setupScript) {
                & $setupScript -InstallDir $base -ShortcutsOnly
                [void][Windows.Forms.MessageBox]::Show('Desktop shortcuts are ready. Look for Raxxla and Raxxla Quick Launch.', 'Raxxla Launcher')
                Log 'Recreated desktop shortcuts from GUI.'
            } else {
                [void][Windows.Forms.MessageBox]::Show('Setup-Raxxla.ps1 was not found.', 'Raxxla shortcuts')
            }
        } catch {
            Log ('ERROR: shortcut creation failed: ' + $_.Exception.Message)
            [void][Windows.Forms.MessageBox]::Show(('Could not create shortcuts: ' + $_.Exception.Message), 'Raxxla shortcuts')
        }
        return
    }
    if ($script:GuiResult -eq 'saveprofile') {
        Initialize-RaxxlaProfiles $config
        $selected = @($config.accounts | Where-Object { $_.name -eq $script:GuiAccount } | Select-Object -First 1)
        if ($selected.Count -and $selected[0].edmc_profile) {
            $saved = Save-RaxxlaProfile ([string]$selected[0].edmc_profile) $config
            Write-Output ('Saved EDMC profile: ' + $saved)
            Log ('Saved EDMC profile: ' + $saved)
        }
        return
    }
    $Account = $script:GuiAccount
    $Mode = $script:GuiMode
    $View = $script:GuiView
    $Store = $script:GuiStore
    $Instances = $script:GuiInstances
    if ($script:GuiPreset) { $Preset = $script:GuiPreset }
    if ($null -ne $script:GuiTools) { $Tools = @($script:GuiTools) }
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

# EDMC account isolation: full snapshot swap (config, plugins, data, logs).
Initialize-RaxxlaProfiles $config
$profilePath = [string]$accountRecord[0].edmc_profile
$mainBackup = ''
if ($profilePath -and (Test-Path -LiteralPath $profilePath)) {
    $switch = Switch-RaxxlaProfile -ProfilePath $profilePath -Config $config -JournalDir ([string]$accountRecord[0].journal_dir)
    $mainBackup = $switch.MainBackup
    Log ('Swapped EDMC profile for account ' + $accountRecord[0].name + '; main snapshot=' + $mainBackup)
}

# Overlay profile: standalone window in VR so Desktop+ can pin it; normal overlay in flat.
try {
    . $overlayHelper
    Set-ModernOverlayStandalone -Enabled $vr -Logger { param($s) Log ('OVERLAY: ' + $s) }
} catch { Log ('WARNING: overlay mode failed: ' + $_.Exception.Message) }

if ($Instances -eq 1) {
    & $launcher -Controller $chosen 2>&1 | ForEach-Object { Write-Output $_; Log $_ }
} else {
    Log 'Multi-instance mode: starting store clients directly; binds left untouched.'
    $owned = @()
    for ($i = 0; $i -lt $Instances; $i++) {
        $exe = [string]$accountRecord[0].launcher
        $argsLine = [string]$accountRecord[0].arguments
        if (Test-Path -LiteralPath $exe) {
            $p = Start-Process -FilePath $exe -ArgumentList $argsLine -PassThru
            if ($p) { $owned += $p.Id; Log ('Started client pid=' + $p.Id) }
        }
    }
    foreach ($tool in @($edmcExe,$ccExe)) {
        if (Test-Path -LiteralPath $tool) {
            $p = Start-Process -FilePath $tool -PassThru
            if ($p) { $owned += $p.Id; Log ('Started tool pid=' + $p.Id) }
        }
    }
    if ($vr -and (Test-Path -LiteralPath $obsExe)) {
        $p = Start-Process -FilePath $obsExe -ArgumentList '--startreplaybuffer','--minimize-to-tray','--profile','"Elite VR 16x9"','--collection','"Elite VR"' -PassThru
        if ($p) { $owned += $p.Id; Log ('Started OBS pid=' + $p.Id) }
    }
}

Start-Sleep -Seconds 2
Start-RaxxlaTools -Name $Preset -JournalDir ([string]$accountRecord[0].journal_dir)

if ($profilePath -or $owned.Count) {
    $watcherArgs = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $watcherPath + '" -Pids "' + ($owned -join ',') + '"'
    if ($profilePath -and $mainBackup) {
        $watcherArgs += ' -ProfilePath "' + $profilePath + '" -MainBackup "' + $mainBackup + '"'
    }
    Start-Process -FilePath $psExe -ArgumentList $watcherArgs -WindowStyle Hidden | Out-Null
    Log 'Spawned session watcher.'
}

Log 'DONE'

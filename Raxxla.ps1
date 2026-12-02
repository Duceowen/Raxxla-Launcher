[CmdletBinding()]
param(
    [switch]$Configure,
    [switch]$DetectOnly,
    [switch]$NoGame,
    [switch]$NoUpdates,
    [string]$ConfigPath = (Join-Path $env:LOCALAPPDATA 'Raxxla\config.json')
)

$ErrorActionPreference = 'Stop'
$sourceRoot = $PSScriptRoot
$logDir = Join-Path $env:LOCALAPPDATA 'Raxxla\logs'
[IO.Directory]::CreateDirectory($logDir) | Out-Null
$log = Join-Path $logDir ('raxxla-' + (Get-Date -Format 'yyyyMMdd') + '.log')
function Log([string]$s) { Add-Content -LiteralPath $log -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + ' ' + $s) }

function Test-PathSafe([string]$p) { return ($p -and (Test-Path -LiteralPath $p)) }
function Get-SteamCommonPaths {
    $paths = @()
    $steamReg = Get-ItemProperty 'HKCU:\Software\Valve\Steam' -ErrorAction SilentlyContinue
    if ($steamReg -and $steamReg.SteamPath) { $paths += (Join-Path $steamReg.SteamPath 'steamapps\common') }
    $paths += 'C:\Program Files (x86)\Steam\steamapps\common'
    foreach ($d in (Get-PSDrive -PSProvider FileSystem -ErrorAction SilentlyContinue)) {
        $candidate = Join-Path $d.Root 'SteamLibrary\steamapps\common'
        if (Test-Path -LiteralPath $candidate) { $paths += $candidate }
    }
    return @($paths | Where-Object { Test-Path -LiteralPath $_ } | Sort-Object -Unique)
}

function Find-GameDir {
    foreach ($common in (Get-SteamCommonPaths)) {
        $g = Join-Path $common 'Elite Dangerous'
        if (Test-Path -LiteralPath (Join-Path $g 'Products\elite-dangerous-odyssey-64')) { return $g }
        if (Test-Path -LiteralPath (Join-Path $g 'EDLaunch.exe')) { return $g }
    }
    return ''
}

function Find-FirstPath([string[]]$candidates) {
    foreach ($c in $candidates) { if ($c -and (Test-Path -LiteralPath $c)) { return $c } }
    return ''
}

function Get-DetectedPaths {
    $gameDir = Find-GameDir
    $minEd = if ($gameDir) { Join-Path $gameDir 'MinEdLauncher.exe' } else { '' }
    $edLaunch = if ($gameDir) { Join-Path $gameDir 'EDLaunch.exe' } else { '' }
    $launcher = Find-FirstPath @($minEd, $edLaunch)
    if (-not $launcher) { $launcher = 'steam://launch/359320' }

    $edmc = Find-FirstPath @(
        'C:\Program Files (x86)\EDMarketConnector\EDMarketConnector.exe',
        'C:\Program Files\EDMarketConnector\EDMarketConnector.exe',
        (Join-Path $env:LOCALAPPDATA 'Programs\EDMarketConnector\EDMarketConnector.exe')
    )

    $firefox = Find-FirstPath @(
        'C:\Program Files\Mozilla Firefox\firefox.exe',
        'C:\Program Files (x86)\Mozilla Firefox\firefox.exe',
        (Join-Path $env:LOCALAPPDATA 'Mozilla Firefox\firefox.exe')
    )

    $observatory = Find-FirstPath @(
        'C:\Program Files\Elite Observatory\ObservatoryCore.exe',
        (Join-Path $env:LOCALAPPDATA 'ObservatoryCore\ObservatoryCore.exe')
    )

    $edhmUi = Find-FirstPath @(
        (Join-Path $env:LOCALAPPDATA 'EDHM-UI-V3\EDHM-UI-V3.exe'),
        (Join-Path $env:LOCALAPPDATA 'Programs\EDHM-UI-V3\EDHM-UI-V3.exe')
    )

    $openKb = Find-FirstPath @(
        'C:\Program Files\OpenKneeboard\bin\OpenKneeboardApp.exe',
        (Join-Path $env:LOCALAPPDATA 'Programs\OpenKneeboard\bin\OpenKneeboardApp.exe')
    )

    $obs = Find-FirstPath @(
        'C:\Program Files (x86)\Steam\steamapps\common\OBS Studio\bin\64bit\obs64.exe',
        'C:\Program Files\OBS Studio\bin\64bit\obs64.exe'
    )

    $srvSurvey = ''
    $pkg = Get-AppxPackage -ErrorAction SilentlyContinue | Where-Object { $_.Name -match 'SrvSurvey' } | Select-Object -First 1
    if ($pkg) { $srvSurvey = 'shell:AppsFolder\' + $pkg.PackageFamilyName + '!App' }

    $edCopilot = Find-FirstPath @(
        'C:\Program Files (x86)\EDCoPilot\LaunchEDCoPilot.exe',
        'C:\Program Files\EDCoPilot\LaunchEDCoPilot.exe'
    )

    $edhmGameDir = if ($gameDir -and (Test-Path -LiteralPath (Join-Path $gameDir 'Products\elite-dangerous-odyssey-64'))) { Join-Path $gameDir 'Products\elite-dangerous-odyssey-64' } else { $gameDir }
    return [pscustomobject]@{
        GameDir = $gameDir
        EdhmGameDir = $edhmGameDir
        Launcher = $launcher
        EDMC = $edmc
        Firefox = $firefox
        Observatory = $observatory
        SrvSurvey = $srvSurvey
        EDHMUI = $edhmUi
        OpenKneeboard = $openKb
        OBS = $obs
        EDCoPilot = $edCopilot
    }
}

function New-DefaultConfig {
    $d = Get-DetectedPaths
    $gameDir = if ($d.GameDir) { $d.GameDir } else { '' }
    $edhm2 = if ($d.EdhmGameDir) { Join-Path $d.EdhmGameDir 'd3d11_edhm.dll' } else { '' }

    $tools = @(
        @{ name = 'EDMC'; type = 'exe'; path = $d.EDMC; url = 'https://github.com/EDCD/EDMarketConnector' }
        @{ name = 'Observatory'; type = 'exe'; path = $d.Observatory; url = 'https://observatory.xjph.net/' }
        @{ name = 'SrvSurvey'; type = 'app'; path = $d.SrvSurvey; url = '' }
        @{ name = 'EDHM UI'; type = 'exe'; path = $d.EDHMUI; url = 'https://github.com/BlueMystical/EDHM_UI' }
        @{ name = 'EDHM 2DMigoto'; type = 'update'; path = $edhm2; url = 'https://github.com/Fenris159/EDHM_2DMigoto' }
        @{ name = 'EDJP'; type = 'exe'; path = ''; url = 'https://edjp.colacube.net/' }
        @{ name = 'EDOMH'; type = 'exe'; path = ''; url = 'https://edomh.nl/' }
        @{ name = 'EDCoPilot'; type = 'exe'; path = $d.EDCoPilot; url = 'https://www.razzafrag.com/' }
        @{ name = 'OpenKneeboard'; type = 'exe'; path = $d.OpenKneeboard; url = 'https://openkneeboard.com/' }
        @{ name = 'OBS'; type = 'exe'; path = $d.OBS; url = 'https://obsproject.com/' }
        @{ name = 'Inara'; type = 'url'; path = ''; url = 'https://inara.cz/' }
        @{ name = 'EDSM'; type = 'url'; path = ''; url = 'https://www.edsm.net/' }
        @{ name = 'EDTools'; type = 'url'; path = ''; url = 'https://edtools.cc/' }
        @{ name = 'Raven Colonial'; type = 'url'; path = ''; url = 'https://ravencolonial.com/' }
    )

    return [ordered]@{
        settings = [ordered]@{
            version = 1
            configured = $false
            launch_mode = 'auto'
            launcher_exe = $d.Launcher
            launcher_args = if ($d.Launcher -like '*MinEdLauncher.exe*') { '/edo /autorun /autoquit' } else { '' }
            game_dir = $gameDir
            edhm_game_dir = $d.EdhmGameDir
            edmc_exe = $d.EDMC
            firefox_exe = $d.Firefox
            edhm_ui_dir = if ($d.EDHMUI) { Split-Path -Parent $d.EDHMUI } else { '' }
            preset = 'Minimal'
            update_policy = 'none'
        }
        presets = [ordered]@{
            Minimal = @()
            EDMC = @('EDMC')
            Exploration = @('EDMC','Observatory','SrvSurvey','EDJP','EDOMH')
            VR = @('EDMC','OpenKneeboard')
            Custom = @()
        }
        tools = @($tools)
    }
}

function Save-Config($Config) {
    $dir = Split-Path -Parent $ConfigPath
    if (-not (Test-Path -LiteralPath $dir)) { [IO.Directory]::CreateDirectory($dir) | Out-Null }
    $json = $Config | ConvertTo-Json -Depth 12
    [IO.File]::WriteAllText($ConfigPath, $json, (New-Object Text.UTF8Encoding($false)))
}

function Load-Config {
    if (Test-Path -LiteralPath $ConfigPath) {
        try { return (Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json) } catch { Log ('WARN: config unreadable, recreating: ' + $_.Exception.Message) }
    }
    $c = New-DefaultConfig
    $c.settings.configured = $false
    if (-not $DetectOnly) { Show-FirstRunForm $c; $c.settings.configured = $true }
    Save-Config $c
    return $c
}

function Show-FirstRunForm($Config) {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    $form = New-Object System.Windows.Forms.Form
    $form.Text = 'Raxxla - Quick setup'
    $form.Size = New-Object System.Drawing.Size(470, 260)
    $form.StartPosition = 'CenterScreen'
    $form.FormBorderStyle = 'FixedDialog'
    $form.MaximizeBox = $false
    $form.BackColor = [System.Drawing.Color]::FromArgb(8,16,20)
    $form.ForeColor = [System.Drawing.Color]::FromArgb(57,255,20)
    $font = New-Object System.Drawing.Font('Consolas', 10)
    $script:FirstRunResult = 'cancel'

    $l1 = New-Object System.Windows.Forms.Label; $l1.Text='Launch Elite with'; $l1.Left=20; $l1.Top=24; $l1.Width=150; $l1.Font=$font
    $c1 = New-Object System.Windows.Forms.ComboBox; $c1.Left=180; $c1.Top=20; $c1.Width=250; $c1.DropDownStyle='DropDownList'; $c1.Font=$font
    foreach($i in @('auto','steam','frontier','standard')){[void]$c1.Items.Add($i)}
    $c1.SelectedItem = if(@('auto','steam','frontier','standard') -contains [string]$Config.settings.launch_mode){[string]$Config.settings.launch_mode}else{'auto'}

    $l2 = New-Object System.Windows.Forms.Label; $l2.Text='Companions'; $l2.Left=20; $l2.Top=66; $l2.Width=150; $l2.Font=$font
    $c2 = New-Object System.Windows.Forms.ComboBox; $c2.Left=180; $c2.Top=62; $c2.Width=250; $c2.DropDownStyle='DropDownList'; $c2.Font=$font
    foreach($i in @('Minimal','EDMC','Exploration','VR')){[void]$c2.Items.Add($i)}
    $c2.SelectedItem = 'Minimal'

    $l3 = New-Object System.Windows.Forms.Label; $l3.Text='Updates'; $l3.Left=20; $l3.Top=108; $l3.Width=150; $l3.Font=$font
    $c3 = New-Object System.Windows.Forms.ComboBox; $c3.Left=180; $c3.Top=104; $c3.Width=250; $c3.DropDownStyle='DropDownList'; $c3.Font=$font
    foreach($i in @('none','notify','auto')){[void]$c3.Items.Add($i)}
    $c3.SelectedItem = 'none'

    $note = New-Object System.Windows.Forms.Label
    $note.Text = "Minimal launches only Elite. No system changes, no account prompts, no telemetry."
    $note.Left=20; $note.Top=145; $note.Width=410; $note.Height=35; $note.Font=$font
    $form.Controls.AddRange(@($l1,$c1,$l2,$c2,$l3,$c3,$note))

    $ok = New-Object System.Windows.Forms.Button; $ok.Text='SAVE & LAUNCH'; $ok.Left=20; $ok.Top=190; $ok.Width=180; $ok.Height=34; $ok.Font=$font
    $ok.add_Click({
        $Config.settings.launch_mode = $c1.SelectedItem
        $Config.settings.preset = $c2.SelectedItem
        $Config.settings.update_policy = $c3.SelectedItem
        $script:FirstRunResult = 'launch'; $form.Close()
    })
    $save = New-Object System.Windows.Forms.Button; $save.Text='SAVE ONLY'; $save.Left=210; $save.Top=190; $save.Width=130; $save.Height=34; $save.Font=$font
    $save.add_Click({
        $Config.settings.launch_mode = $c1.SelectedItem
        $Config.settings.preset = $c2.SelectedItem
        $Config.settings.update_policy = $c3.SelectedItem
        $script:FirstRunResult = 'save'; $form.Close()
    })
    $cancel = New-Object System.Windows.Forms.Button; $cancel.Text='CANCEL'; $cancel.Left=350; $cancel.Top=190; $cancel.Width=90; $cancel.Height=34; $cancel.Font=$font
    $cancel.add_Click({ $script:FirstRunResult = 'cancel'; $form.Close() })
    $form.Controls.AddRange(@($ok,$save,$cancel))
    [void]$form.ShowDialog()
    $form.Dispose()
    if ($script:FirstRunResult -eq 'cancel') { throw 'Setup cancelled.' }
}

function Show-ConfigureForm($Config) {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    $form = New-Object System.Windows.Forms.Form
    $form.Text = 'Raxxla - Optional tools'
    $form.Size = New-Object System.Drawing.Size(520, 500)
    $form.StartPosition = 'CenterScreen'
    $form.FormBorderStyle = 'FixedDialog'
    $form.MaximizeBox = $false
    $form.BackColor = [System.Drawing.Color]::FromArgb(8,16,20)
    $form.ForeColor = [System.Drawing.Color]::FromArgb(57,255,20)
    $font = New-Object System.Drawing.Font('Consolas', 10)

    $l1 = New-Object System.Windows.Forms.Label; $l1.Text='Launch mode'; $l1.Left=20; $l1.Top=20; $l1.Width=120; $l1.Font=$font
    $c1 = New-Object System.Windows.Forms.ComboBox; $c1.Left=140; $c1.Top=17; $c1.Width=340; $c1.DropDownStyle='DropDownList'; $c1.Font=$font
    foreach($i in @('auto','steam','frontier','standard')){[void]$c1.Items.Add($i)}
    $c1.SelectedItem = [string]$Config.settings.launch_mode

    $l2 = New-Object System.Windows.Forms.Label; $l2.Text='Preset'; $l2.Left=20; $l2.Top=58; $l2.Width=120; $l2.Font=$font
    $c2 = New-Object System.Windows.Forms.ComboBox; $c2.Left=140; $c2.Top=55; $c2.Width=340; $c2.DropDownStyle='DropDownList'; $c2.Font=$font
    foreach($i in @($Config.presets.PSObject.Properties.Name)){[void]$c2.Items.Add($i)}
    $c2.SelectedItem = [string]$Config.settings.preset

    $l3 = New-Object System.Windows.Forms.Label; $l3.Text='Updates'; $l3.Left=20; $l3.Top=96; $l3.Width=120; $l3.Font=$font
    $c3 = New-Object System.Windows.Forms.ComboBox; $c3.Left=140; $c3.Top=93; $c3.Width=340; $c3.DropDownStyle='DropDownList'; $c3.Font=$font
    foreach($i in @('none','notify','auto')){[void]$c3.Items.Add($i)}
    $c3.SelectedItem = [string]$Config.settings.update_policy

    $list = New-Object System.Windows.Forms.CheckedListBox
    $list.Left=20; $list.Top=140; $list.Width=460; $list.Height=260; $list.Font=$font
    foreach($i in @($Config.tools)){
        [void]$list.Items.Add([string]$i.name)
        $idx = $list.Items.Count - 1
        if ($i.type -ne 'update') { $list.SetItemChecked($idx, $false) }
    }
    $script:UpdatingChecks = $false
    $c2.add_SelectedIndexChanged({
        $script:UpdatingChecks = $true
        $prop = $Config.presets.PSObject.Properties[$c2.SelectedItem]
        $wanted = if($prop){@($prop.Value)}else{@()}
        for($i=0;$i -lt $list.Items.Count;$i++){ $list.SetItemChecked($i, ($wanted -contains [string]$list.Items[$i])) }
        $script:UpdatingChecks = $false
    })
    $list.add_ItemCheck({
        if(-not $script:UpdatingChecks -and $c2.SelectedItem -ne 'Custom'){ $script:UpdatingChecks=$true; $c2.SelectedItem='Custom'; $script:UpdatingChecks=$false }
    })

    $ok = New-Object System.Windows.Forms.Button; $ok.Text='SAVE'; $ok.Left=20; $ok.Top=420; $ok.Width=120; $ok.Height=34; $ok.Font=$font
    $ok.add_Click({
        $Config.settings.launch_mode=$c1.SelectedItem
        $Config.settings.preset=$c2.SelectedItem
        $Config.settings.update_policy=$c3.SelectedItem
        if($c2.SelectedItem -eq 'Custom'){
            $names=@()
            for($i=0;$i -lt $list.Items.Count;$i++){ if($list.GetItemChecked($i)){ $names += [string]$list.Items[$i] } }
            $Config.presets.Custom = @($names)
        }
        $form.Close()
    })
    $cancel = New-Object System.Windows.Forms.Button; $cancel.Text='CANCEL'; $cancel.Left=150; $cancel.Top=420; $cancel.Width=120; $cancel.Height=34; $cancel.Font=$font
    $cancel.add_Click({ $form.Close() })
    $form.Controls.AddRange(@($l1,$c1,$l2,$c2,$l3,$c3,$list,$ok,$cancel))
    [void]$form.ShowDialog()
    $form.Dispose()
}

function Resolve-Launcher($Config) {
    $mode = [string]$Config.settings.launch_mode
    $exe = [string]$Config.settings.launcher_exe
    $argsLine = [string]$Config.settings.launcher_args
    if ($exe -eq 'steam://launch/359320') { return @{ exe = $exe; args = ''; workdir = '' } }
    if ($mode -eq 'steam') { return @{ exe = 'steam://launch/359320'; args = ''; workdir = '' } }
    if (-not (Test-PathSafe $exe)) {
        $d = Get-DetectedPaths
        $exe = $d.Launcher
        if (-not $argsLine -and $exe -like '*MinEdLauncher.exe*') { $argsLine = '/edo /autorun /autoquit' }
    }
    return @{ exe = $exe; args = $argsLine; workdir = if($exe -and $exe -ne 'steam://launch/359320'){Split-Path -Parent $exe}else{''} }
}

function Start-Game($Config) {
    if ($NoGame) { Log 'NoGame set; game launch skipped.'; return }
    $l = Resolve-Launcher $Config
    if (-not $l.exe) { Log 'WARN: no Elite launcher found.'; return }
    try {
        if ($l.exe -like 'steam://*') { Start-Process $l.exe | Out-Null; Log 'Launched Elite via Steam URL.' }
        elseif ($l.workdir -and (Test-Path -LiteralPath $l.workdir)) { Start-Process -FilePath $l.exe -ArgumentList $l.args -WorkingDirectory $l.workdir | Out-Null; Log ('Launched ' + $l.exe) }
        else { Start-Process -FilePath $l.exe -ArgumentList $l.args | Out-Null; Log ('Launched ' + $l.exe) }
    } catch { Log ('WARN: game launch failed: ' + $_.Exception.Message) }
}

function Start-SelectedTools($Config) {
    $presetName = [string]$Config.settings.preset
    $prop = $Config.presets.PSObject.Properties[$presetName]
    $wanted = if($prop){@($prop.Value)}else{@()}
    if (-not $wanted.Count) { Log 'Preset has no optional tools.'; return }
    foreach($name in $wanted){
        $tool = @($Config.tools | Where-Object { $_.name -eq $name } | Select-Object -First 1)
        if(-not $tool.Count){ Log ('WARN: tool missing from config: '+$name); continue }
        $tool=$tool[0]
        if($tool.type -eq 'update'){ continue }
        if($tool.type -eq 'url'){
            $ff=[string]$Config.settings.firefox_exe
            if(-not (Test-PathSafe $ff)){ Log ('SKIP '+$name+': Firefox not found.'); continue }
            Start-Process -FilePath $ff -ArgumentList @('-new-tab',[string]$tool.url) | Out-Null
            Log ('Opened '+$name); continue
        }
        $path=[string]$tool.path
        if(-not (Test-PathSafe $path) -and $path -notlike 'shell:*'){ Log ('SKIP '+$name+': not installed.'); continue }
        try { Start-Process -FilePath $path | Out-Null; Log ('Started '+$name) } catch { Log ('WARN: failed '+$name+': '+$_.Exception.Message) }
    }
}

function Invoke-PortableUpdates($Config) {
    if ($NoUpdates) { Log 'Updates skipped by flag.'; return }
    $policy = [string]$Config.settings.update_policy
    if ($policy -eq 'none') { Log 'Updates disabled by config.'; return }
    $preflight = Join-Path $sourceRoot 'tools\Preflight-Updates.ps1'
    if (-not (Test-Path -LiteralPath $preflight)) { Log 'WARN: portable preflight script missing.'; return }
    try {
        $argsLine = @('-ConfigPath',('"'+$ConfigPath+'"'))
        if ($policy -eq 'auto') { $argsLine += '-Apply' }
        & $preflight @argsLine
    } catch { Log ('WARN: update check failed: ' + $_.Exception.Message) }
}

Log 'BEGIN Raxxla portable'
$config = Load-Config
if ($Configure) { Show-ConfigureForm $config; Save-Config $config; Log 'Config saved.'; return }
Log ('Launch=' + $config.settings.launch_mode + ' Preset=' + $config.settings.preset + ' Updates=' + $config.settings.update_policy)
if ($DetectOnly) { Log 'Detect only; nothing launched.'; return }
Invoke-PortableUpdates $config
Start-SelectedTools $config
Start-Game $config
Log 'DONE'

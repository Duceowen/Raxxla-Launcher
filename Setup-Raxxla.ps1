[CmdletBinding()]
param(
    [string]$InstallDir = (Join-Path $env:LOCALAPPDATA 'Raxxla-Full'),
    [switch]$NoShortcuts,
    [switch]$ShortcutsOnly,
    [ValidateSet('both','quick','gui')][string]$ShortcutMode = 'both',
    [string]$ShortcutAccount = '',
    [ValidateSet('Steam','Epic','Frontier','Microsoft Store')][string]$ShortcutStore = 'Steam',
    [ValidateSet('Auto','Flat','VR','Monitor','HMD')][string]$ShortcutView = 'Auto',
    [int]$ShortcutInstances = 1,
    [ValidateSet('Auto','Sticks','Gamepad','KeyboardMouse')][string]$ShortcutControlMode = 'Auto',
    [string]$ShortcutName = ''
)

$ErrorActionPreference = 'Stop'
$source = $PSScriptRoot
[IO.Directory]::CreateDirectory($InstallDir) | Out-Null
[IO.Directory]::CreateDirectory((Join-Path $InstallDir 'tools')) | Out-Null
[IO.Directory]::CreateDirectory((Join-Path $InstallDir 'Profiles')) | Out-Null
[IO.Directory]::CreateDirectory((Join-Path $InstallDir 'logs')) | Out-Null

function Test-PathSafe([string]$p) { return ($p -and (Test-Path -LiteralPath $p)) }
function Find-FirstPath([string[]]$candidates) { foreach($c in $candidates){ if(Test-PathSafe $c){ return $c } }; return '' }
function Get-SteamPath {
    $p = (Get-ItemProperty 'HKCU:\Software\Valve\Steam' -ErrorAction SilentlyContinue).SteamPath
    if ($p -and (Test-Path -LiteralPath $p)) { return $p }
    return Find-FirstPath @('C:\Program Files (x86)\Steam','C:\Program Files\Steam')
}
function Get-GameDir {
    $steam = Get-SteamPath
    $candidates = @()
    if ($steam) { $candidates += (Join-Path $steam 'steamapps\common\Elite Dangerous') }
    foreach($d in (Get-PSDrive -PSProvider FileSystem -ErrorAction SilentlyContinue)){ $candidates += (Join-Path $d.Root 'SteamLibrary\steamapps\common\Elite Dangerous') }
    return Find-FirstPath $candidates
}

function New-RaxxlaShortcuts {
    param([string]$Mode = 'both')
    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $ws = Join-Path $env:SystemRoot 'System32\wscript.exe'
    $vbs = Join-Path $InstallDir 'Launch-Raxxla.vbs'
    $icon = Join-Path $InstallDir 'Raxxla.ico'
    $desktop = [Environment]::GetFolderPath('Desktop')
    $w = New-Object -ComObject WScript.Shell

    if (Test-PathSafe $vbs) {
        $target = $ws
        $prefix = '"' + $vbs + '" '
    } else {
        $target = $ps
        $prefix = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + (Join-Path $InstallDir 'RaxxlaLauncher.ps1') + '" '
    }

    $viewArg = $ShortcutView
    if ($viewArg -eq 'Monitor') { $viewArg = 'Flat' }
    if ($viewArg -eq 'HMD') { $viewArg = 'VR' }
    $storeArg = $ShortcutStore
    $instArg = [Math]::Min([Math]::Max([int]$ShortcutInstances,1),4)
    $ctrlArg = $ShortcutControlMode
    $acctArg = $ShortcutAccount

    if ($Mode -in @('both','gui')) {
        $guiName = if ($ShortcutName -and $Mode -eq 'gui') { $ShortcutName } else { 'Raxxla' }
        $pGui = Join-Path $desktop ($guiName + '.lnk')
        if (Test-Path -LiteralPath $pGui) { Remove-Item -LiteralPath $pGui -Force -ErrorAction SilentlyContinue }
        $s = $w.CreateShortcut($pGui)
        $s.TargetPath = $target
        $s.Arguments = $prefix + '-Gui'
        $s.WorkingDirectory = $InstallDir
        $s.Description = 'Raxxla Launcher - full control panel'
        if (Test-PathSafe $icon) { $s.IconLocation = $icon + ',0' }
        $s.Save()
    }

    if ($Mode -in @('both','quick')) {
        $quickName = if ($ShortcutName -and $Mode -eq 'quick') { $ShortcutName } else { 'Raxxla Quick Launch' }
        $pQuick = Join-Path $desktop ($quickName + '.lnk')
        if (Test-Path -LiteralPath $pQuick) { Remove-Item -LiteralPath $pQuick -Force -ErrorAction SilentlyContinue }
        $q = $w.CreateShortcut($pQuick)
        $q.TargetPath = $target
        $args = '-Mode ' + $ctrlArg + ' -View ' + $viewArg + ' -Store ' + $storeArg + ' -Instances ' + $instArg + ' -NoUpdate'
        if ($acctArg) { $args = '-Account "' + $acctArg.Replace('"','') + '" ' + $args }
        $q.Arguments = $prefix + $args
        $q.WorkingDirectory = $InstallDir
        $q.Description = 'Raxxla Quick Launch - ' + $storeArg + ' / ' + $viewArg + ' / ' + $instArg + ' copy(s)'
        if (Test-PathSafe $icon) { $q.IconLocation = $icon + ',0' }
        $q.Save()
    }

    Write-Host ("Desktop shortcuts created: " + $Mode)
}

function Set-RaxxlaFolderClean {
    # Keep only the obvious entry points visible in the install folder.
    # Helper scripts stay in place (and keep working) but are hidden so the
    # folder reads as a simple app rather than a pile of scripts.
    $keep = @('START HERE.txt','README.md','Install-Raxxla.cmd','CLICK ME TO INSTALL.cmd','Create-Shortcuts.cmd','Raxxla.cmd')
    $neverHide = @('RaxxlaConfig.json','RaxxlaConfig.json.bak','config.json','state.json')
    Get-ChildItem -LiteralPath $InstallDir -File -Force -ErrorAction SilentlyContinue | ForEach-Object {
        if ($keep -notcontains $_.Name -and $neverHide -notcontains $_.Name) {
            try { $_.Attributes = $_.Attributes -bor [IO.FileAttributes]::Hidden } catch {}
        } else {
            try { $_.Attributes = $_.Attributes -band (-bnot [IO.FileAttributes]::Hidden) } catch {}
        }
    }
}

if ($ShortcutsOnly) {
    New-RaxxlaShortcuts -Mode $ShortcutMode
    return
}

Write-Host 'Installing Raxxla Launcher...'
Get-ChildItem -LiteralPath $source -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -in '.ps1','.cmd','.vbs','.ico','.md','.txt','.json' -and $_.Name -notmatch '^RaxxlaConfig.json$|^config.json$' } | ForEach-Object {
    $dest = Join-Path $InstallDir $_.Name
    if ($_.FullName -ne $dest) { Copy-Item -LiteralPath $_.FullName -Destination $dest -Force }
}
Get-ChildItem -LiteralPath (Join-Path $source 'tools') -File -ErrorAction SilentlyContinue | ForEach-Object {
    $dest = Join-Path $InstallDir 'tools'
    $dest = Join-Path $InstallDir ('tools\' + $_.Name)
    if ($_.FullName -ne $dest) { Copy-Item -LiteralPath $_.FullName -Destination $dest -Force }
}

$steam = Get-SteamPath
$gameDir = Get-GameDir
$edhmGameDir = if ($gameDir -and (Test-Path -LiteralPath (Join-Path $gameDir 'Products\elite-dangerous-odyssey-64'))) { Join-Path $gameDir 'Products\elite-dangerous-odyssey-64' } else { '' }
$launcher = if ($gameDir) { Find-FirstPath @((Join-Path $gameDir 'MinEdLauncher.exe'), (Join-Path $gameDir 'EDLaunch.exe')) } else { '' }
if (-not $launcher -and $steam) { $launcher = 'steam://launch/359320' }
$edmc = Find-FirstPath @('C:\Program Files (x86)\EDMarketConnector\EDMarketConnector.exe','C:\Program Files\EDMarketConnector\EDMarketConnector.exe',(Join-Path $env:LOCALAPPDATA 'Programs\EDMarketConnector\EDMarketConnector.exe'))
$firefox = Find-FirstPath @('C:\Program Files\Mozilla Firefox\firefox.exe','C:\Program Files (x86)\Mozilla Firefox\firefox.exe',(Join-Path $env:LOCALAPPDATA 'Mozilla Firefox\firefox.exe'))
$obs = Find-FirstPath @((Join-Path $steam 'steamapps\common\OBS Studio\bin\64bit\obs64.exe'),'C:\Program Files\OBS Studio\bin\64bit\obs64.exe')
$edhmUi = Find-FirstPath @((Join-Path $env:LOCALAPPDATA 'EDHM-UI-V3\EDHM-UI-V3.exe'),(Join-Path $env:LOCALAPPDATA 'Programs\EDHM-UI-V3\EDHM-UI-V3.exe'))
$observatory = Find-FirstPath @('C:\Program Files\Elite Observatory\ObservatoryCore.exe',(Join-Path $env:LOCALAPPDATA 'ObservatoryCore\ObservatoryCore.exe'))
$edup = Find-FirstPath @((Join-Path $env:LOCALAPPDATA 'EDUP\launcher\ed-up-launcher.exe'),'C:\Program Files\EDUP\launcher\ed-up-launcher.exe')
$commandCenter = Find-FirstPath @((Join-Path $env:USERPROFILE 'Documents\Sidewinder Command Center\sidewinder-command-center.exe'))
$srvSurvey = ''
$pkg = Get-AppxPackage -ErrorAction SilentlyContinue | Where-Object { $_.Name -match 'SrvSurvey' } | Select-Object -First 1
if ($pkg) { $srvSurvey = 'shell:AppsFolder\' + $pkg.PackageFamilyName + '!App' }
$edCopilot = Find-FirstPath @('C:\Program Files (x86)\EDCoPilot\LaunchEDCoPilot.exe','C:\Program Files\EDCoPilot\LaunchEDCoPilot.exe')

$profilesRoot = Join-Path $InstallDir 'Profiles'
$defaultProfile = Join-Path $profilesRoot 'Default'
$journalDir = Join-Path $env:USERPROFILE 'Saved Games\Frontier Developments\Elite Dangerous'
$edmcRoot = Join-Path $env:LOCALAPPDATA 'EDMarketConnector'

$tools = @(
    @{ name='EDMC'; type='exe'; path=$edmc; args=''; workdir=''; url='https://github.com/EDCD/EDMarketConnector'; repo='EDCD/EDMarketConnector' }
    @{ name='Observatory'; type='exe'; path=$observatory; args=''; workdir=''; url='https://observatory.xjph.net/'; repo='Xjph/ObservatoryCore' }
    @{ name='SrvSurvey'; type='app'; path=$srvSurvey; args=''; workdir=''; url='https://github.com/njthomson/SrvSurvey'; repo='njthomson/SrvSurvey' }
    @{ name='EDHM'; type='exe'; path=$edhmUi; args=''; workdir=$(if($edhmUi){Split-Path -Parent $edhmUi}else{''}); url='https://github.com/BlueMystical/EDHM_UI'; repo='BlueMystical/EDHM_UI' }
    @{ name='EDHM 2DMigoto'; type='update'; path=$(if($edhmGameDir){Join-Path $edhmGameDir 'd3d11_edhm.dll'}else{''}); args=''; workdir=''; url='https://github.com/Fenris159/EDHM_2DMigoto' }
    @{ name='EDJP'; type='exe'; path=''; args=''; workdir=''; url='https://edjp.colacube.net/' }
    @{ name='EDOMH'; type='exe'; path=''; args=''; workdir=''; url='https://edomh.nl/'; repo='jixxed/ed-odyssey-materials-helper' }
    @{ name='EDCoPilot'; type='exe'; path=$edCopilot; args=''; workdir=''; url='https://www.razzafrag.com/' }
    @{ name='OBS'; type='exe'; path=$obs; args='--startreplaybuffer --minimize-to-tray --disable-shutdown-check'; workdir=$(if($obs){Split-Path -Parent $obs}else{''}); url='https://obsproject.com/'; repo='obsproject/obs-studio' }
    @{ name='EDHaptics'; type='install'; path=(Join-Path $InstallDir 'Install-EDHaptics.ps1'); args=''; workdir=''; url='https://github.com/ED-Haptics/ED-Haptics' }
    @{ name='Inara'; type='url'; path=''; args=''; url='https://inara.cz/' }
    @{ name='EDSM'; type='url'; path=''; args=''; url='https://www.edsm.net/' }
    @{ name='EDTools'; type='url'; path=''; args=''; url='https://edtools.cc/' }
    @{ name='Raven Colonial'; type='url'; path=''; args=''; url='https://ravencolonial.com/' }
)

$raxxlaConfig = [ordered]@{
    settings = [ordered]@{
        edmc_exe = $edmc
        edmc_root = $edmcRoot
        raxxla_profiles_root = $profilesRoot
        game_dir = $gameDir
        edhm_game_dir = $edhmGameDir
        edup_exe = $edup
        edup_channel = 'rc'
        preflight_script = (Join-Path $InstallDir 'tools\preflight_updates.ps1')
        command_center = $commandCenter
        obs_exe = $obs
        firefox_exe = $firefox
        edhm_ui_dir = $(if($edhmUi){Split-Path -Parent $edhmUi}else{''})
        auto_update_companions = $false
        update_policy = 'off'
        default_preset = 'Minimal'
        obs_scene = ''
        obs_scene_collection = ''
        selected_tools = @()
        launch_order = @()
        launcher_exe = $launcher
        launcher_args = $(if($launcher -like '*MinEdLauncher.exe*'){'/edo /autorun /autoquit'}else{''})
        edmc_files = @('config.toml','eddn_queue-v1.db','master_plugin_list.json','modules.json','ships.json','edmcoverlay.log')
        edmc_dirs = @('plugins','logs','FDevIDs')
    }
    tools = @($tools)
    presets = [ordered]@{
        Minimal = @()
        Core = @('EDMC')
        Exploration = @('EDMC','Observatory','SrvSurvey','EDJP','EDOMH')
        SRV = @('EDMC','SrvSurvey','EDOMH')
        VR = @('EDMC','OBS')
        EDCoPilot = @('EDCoPilot')
        Custom = @()
    }
    accounts = @(
        [ordered]@{
            name = [string]$env:USERNAME
            store = 'steam'
            launcher = $launcher
            arguments = $(if($launcher -like '*MinEdLauncher.exe*'){'/edo /autorun /autoquit'}else{''})
            edmc_profile = $defaultProfile
            journal_dir = $journalDir
            control = 'Auto'
            notes = 'Default account created by Raxxla setup.'
        }
    )
}
$raxxlaConfig | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath (Join-Path $InstallDir 'RaxxlaConfig.json') -Encoding UTF8

$bindingsDir = Join-Path $env:LOCALAPPDATA 'Frontier Developments\Elite Dangerous\Options\Bindings'
$bind = Get-ChildItem -LiteralPath $bindingsDir -Filter 'Custom.*.binds' -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
$padVariant = Join-Path $bindingsDir 'variants\Custom-pad.xml'
$sticksVariant = Join-Path $bindingsDir 'variants\Custom-sticks.xml'
$targetGui = Find-FirstPath @('C:\Program Files (x86)\Thrustmaster\TARGET\x64\TARGETGUI.exe','C:\Program Files\Thrustmaster\TARGET\x64\TARGETGUI.exe')
$targetDir = if($targetGui){Split-Path -Parent $targetGui}else{''}
$steamExe = if($steam){Join-Path $steam 'steam.exe'}else{''}
$launchConfig = Get-Content -LiteralPath (Join-Path $source 'config.template.json') -Raw | ConvertFrom-Json
$launchConfig.LiveBindings = $(if($bind){$bind.FullName}else{''})
$launchConfig.PadVariant = $padVariant
$launchConfig.SticksVariant = $sticksVariant
$launchConfig.TargetGui = $targetGui
$launchConfig.TargetWorkingDirectory = $targetDir
if ($launcher -like '*MinEdLauncher.exe*') {
    $launchConfig.GameTarget = $launcher
    $launchConfig.GameArguments = '/steam /edo /autorun /autoquit'
    $launchConfig.GameWorkingDirectory = $gameDir
} else {
    $launchConfig.GameTarget = $steamExe
    $launchConfig.GameArguments = '-gameidlaunch 359320'
    $launchConfig.GameWorkingDirectory = $steam
}
$launchConfig | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath (Join-Path $InstallDir 'config.json') -Encoding UTF8

$lastInstalled = 'Sticks'
if (Test-PathSafe $launchConfig.LiveBindings) {
    try {
        [xml]$liveDoc = Get-Content -LiteralPath $launchConfig.LiveBindings -Raw
        $hasPad = $false
        foreach ($attribute in $liveDoc.SelectNodes('.//@*')) {
            if ($attribute.Name -ieq 'Device' -and $attribute.Value -match '^(?:GamePad$|28DE)') { $hasPad = $true; break }
        }
        $lastInstalled = if ($hasPad) { 'Pad' } else { 'Sticks' }
    } catch { $lastInstalled = 'Sticks' }
}
$liveHash = if (Test-PathSafe $launchConfig.LiveBindings) { (Get-FileHash -LiteralPath $launchConfig.LiveBindings -Algorithm SHA256).Hash } else { '' }
$state = [ordered]@{
    LastInstalled = $lastInstalled
    InstalledHash = $liveHash
    Updated = (Get-Date -Format 'o')
    ProtectedBlocks = @($launchConfig.VariantSpecificBlocks)
}
$state | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath (Join-Path $InstallDir 'state.json') -Encoding UTF8

Set-RaxxlaFolderClean
Write-Host ('Installed to ' + $InstallDir)

if (-not $NoShortcuts) { New-RaxxlaShortcuts }

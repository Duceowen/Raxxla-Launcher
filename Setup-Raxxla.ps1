[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$base = $PSScriptRoot
$configPath = Join-Path $base 'RaxxlaConfig.json'
$eliteConfigPath = Join-Path $base 'config.json'
$statePath = Join-Path $base 'state.json'
$bindingsDir = Join-Path $env:LOCALAPPDATA 'Frontier Developments\Elite Dangerous\Options\Bindings'
$variantBlocks = @(
    'AutoBreakBuggyButton','BuggyCycleFireGroupNext','BuggyCycleFireGroupPrevious','BuggyPitchAxis','BuggyPrimaryFireButton','BuggyRollAxisRaw',
    'BuggySecondaryFireButton','BuggyThrottleRange','BuggyTurretPitchAxisRaw','BuggyTurretYawAxisRaw','CycleNextPanel','CyclePreviousPanel',
    'DecreaseSpeedButtonPartial','DriveAssistDefault','DriveSpeedAxis','EjectAllCargo_Buggy','FocusCommsPanel_Buggy','FocusLeftPanel_Buggy',
    'FocusRadarPanel_Buggy','FocusRightPanel_Buggy','GalaxyMapOpen_Buggy','HeadlightsBuggyButton','IncreaseEnginesPower_Buggy',
    'IncreaseSpeedButtonPartial','IncreaseSystemsPower_Buggy','IncreaseWeaponsPower_Buggy','PlayerHUDModeToggle_Buggy','RecallDismissShip',
    'ResetPowerDistribution_Buggy','SelectTarget_Buggy','SteeringAxis','SystemMapOpen_Buggy','ToggleBuggyTurretButton','ToggleCargoScoop_Buggy',
    'ToggleDriveAssist','UI_Back','UI_Down','UI_Left','UI_Right','UI_Select','UI_Toggle','UI_Up','VerticalThrustersButton',
    'FocusCommsPanel_Humanoid','HumanoidBattery','HumanoidEmoteWheelButton','HumanoidSelectUtilityWeaponButton',
    'HumanoidToggleFlashlightButton','HumanoidToggleNightVisionButton'
)

function Ask([string]$Question, [string]$Default = '') {
    $suffix = if ($Default) { ' [' + $Default + ']' } else { '' }
    $answer = Read-Host ($Question + $suffix)
    if ([string]::IsNullOrWhiteSpace($answer)) { return $Default }
    return $answer.Trim().Trim('"')
}
function Ask-YesNo([string]$Question, [bool]$Default = $true) {
    $hint = if ($Default) { 'Y/n' } else { 'y/N' }
    $a = (Read-Host ($Question + ' [' + $hint + ']')).Trim().ToLowerInvariant()
    if (-not $a) { return $Default }
    return ($a -in @('y','yes'))
}
function First-Existing([string[]]$Candidates) {
    foreach ($c in $Candidates) { if ($c -and (Test-Path -LiteralPath $c)) { return $c } }
    return ''
}
function Ask-Path([string]$Label, [string]$Found) {
    if ($Found) { Write-Host ('  found ' + $Label + ': ' + $Found); return $Found }
    Write-Host ('  not found: ' + $Label)
    $p = Ask ('    Full path to ' + $Label + ' (Enter to skip)')
    if ($p -and (Test-Path -LiteralPath $p)) { return $p }
    if ($p) { Write-Host '    that path does not exist; skipped.' }
    return ''
}
function Get-LiveBinds {
    if (-not (Test-Path -LiteralPath $bindingsDir)) { return $null }
    return (Get-ChildItem -LiteralPath $bindingsDir -Filter 'Custom.*.binds' -File | Sort-Object LastWriteTime -Descending | Select-Object -First 1)
}
function Test-PadBinds([string]$path) {
    return [regex]::IsMatch([IO.File]::ReadAllText($path), 'Device="(GamePad|28DE)')
}

Write-Host ''
Write-Host 'RAXXLA SETUP'
Write-Host '============'
Write-Host 'This finds your Elite, Steam, bindings and TARGET files and asks about anything it cannot find.'
Write-Host 'It downloads nothing and does not change any game file. Bindings copies are kept in this folder.'
Write-Host ''

if (Test-Path -LiteralPath $configPath) {
    if (-not (Ask-YesNo 'A configuration already exists. Replace it?' $false)) { Write-Host 'Setup cancelled; nothing changed.'; return }
}

Write-Host 'Step 1: Elite Dangerous and Steam'
$steamPath = First-Existing @((Get-ItemProperty 'HKCU:\Software\Valve\Steam' -ErrorAction SilentlyContinue).SteamPath, 'C:\Program Files (x86)\Steam', 'C:\Program Files\Steam')
$gameCandidates = @()
if ($steamPath) { $gameCandidates += (Join-Path $steamPath 'steamapps\common\Elite Dangerous') }
foreach ($d in (Get-PSDrive -PSProvider FileSystem -ErrorAction SilentlyContinue)) { $gameCandidates += (Join-Path $d.Root 'SteamLibrary\steamapps\common\Elite Dangerous') }
$gameDir = Ask-Path 'Elite Dangerous game folder' (First-Existing $gameCandidates)
$minEd = ''
if ($gameDir) { $minEd = Ask-Path 'MinEdLauncher.exe' (First-Existing @((Join-Path $gameDir 'MinEdLauncher.exe'))) }

Write-Host ''
Write-Host 'Step 2: Launch account'
$accountName = Ask 'Name for this account (shown in the launcher)' 'Main'
Write-Host '  Store: 1) Steam   2) Epic   3) Frontier   4) Microsoft Store'
$storeChoice = 0
if (-not [int]::TryParse((Ask 'Choose 1-4' '1'), [ref]$storeChoice) -or $storeChoice -lt 1 -or $storeChoice -gt 4) { $storeChoice = 1 }
$stores = @('Steam','Epic','Frontier','Microsoft Store')
$store = $stores[$storeChoice - 1]
$storeFlag = @{ 'Steam' = '/steam'; 'Epic' = '/epic'; 'Frontier' = '/frontier'; 'Microsoft Store' = '' }[$store]
if ($minEd) {
    $launcherExe = $minEd
    $launcherArgs = ('/edo /autorun /autoquit ' + $storeFlag).Trim()
} else {
    $launcherExe = 'steam://launch/359320'
    $launcherArgs = ''
    Write-Host '  MinEdLauncher not found; the account will launch through Steam.'
}

Write-Host ''
Write-Host 'Step 3: Elite bindings (switch automatically between gamepad and sticks)'
$live = Get-LiveBinds
if (-not $live) {
    Write-Host ('No Custom bindings file found in ' + $bindingsDir)
    Write-Host 'Start Elite once, save a Custom bindings preset under Options > Controls, then run setup again.'
    return
}
$currentKind = if (Test-PadBinds $live.FullName) { 'Pad' } else { 'Sticks' }
Write-Host ('  your current bindings file looks like: ' + $currentKind + ' (' + $live.Name + ')')
if (-not (Ask-YesNo '  Is that right?')) { $currentKind = if ($currentKind -eq 'Pad') { 'Sticks' } else { 'Pad' } }

$bindsStore = Join-Path $base 'Bindings'
[IO.Directory]::CreateDirectory($bindsStore) | Out-Null
$masters = @{ Pad = (Join-Path $bindsStore 'Pad.binds.xml'); Sticks = (Join-Path $bindsStore 'Sticks.binds.xml') }
Copy-Item -LiteralPath $live.FullName -Destination $masters[$currentKind] -Force
$otherKind = if ($currentKind -eq 'Pad') { 'Sticks' } else { 'Pad' }
Write-Host ''
Write-Host ('  Now set up Elite for ' + $otherKind + ' controls: open Options > Controls in Elite,')
Write-Host '  configure the bindings, and save them as a Custom preset. Then come back here.'
$savedOther = $false
while (-not $savedOther) {
    $answer = Ask '  Press Enter once saved (or type skip)'
    if ($answer -eq 'skip') { break }
    $newLive = Get-LiveBinds
    if ($newLive -and ((Test-PadBinds $newLive.FullName) -eq ($otherKind -eq 'Pad'))) {
        Copy-Item -LiteralPath $newLive.FullName -Destination $masters[$otherKind] -Force
        $savedOther = $true
        Write-Host ('  saved ' + $otherKind + ' bindings.')
    } else {
        Write-Host ('  the newest bindings file still looks like ' + $currentKind + '. Save the ' + $otherKind + ' preset and try again.')
    }
}
if (-not $savedOther) {
    Copy-Item -LiteralPath $masters[$currentKind] -Destination $masters[$otherKind] -Force
    Write-Host '  skipped. Both sides hold your current bindings, so switching will not change anything until you run setup again.'
}

Write-Host ''
Write-Host 'Step 4: TARGET (Thrustmaster) - optional'
$targetGui = Ask-Path 'TARGETGUI.exe' (First-Existing @('C:\Program Files (x86)\Thrustmaster\TARGET\x64\TARGETGUI.exe','C:\Program Files\Thrustmaster\TARGET\x64\TARGETGUI.exe'))
$targetProfile = ''
if ($targetGui) {
    $targetProfile = Ask 'Path to your TARGET profile (.fcf), Enter to skip' ''
    if ($targetProfile -and -not (Test-Path -LiteralPath $targetProfile)) { Write-Host '  that file does not exist; TARGET will not be started.'; $targetProfile = '' }
    if (-not $targetProfile) { $targetGui = '' }
}

Write-Host ''
Write-Host 'Step 5: Companion tools'
$edmc = Ask-Path 'EDMarketConnector.exe' (First-Existing @('C:\Program Files (x86)\EDMarketConnector\EDMarketConnector.exe','C:\Program Files\EDMarketConnector\EDMarketConnector.exe',(Join-Path $env:LOCALAPPDATA 'Programs\EDMarketConnector\EDMarketConnector.exe')))
$obsCandidates = @('C:\Program Files\OBS Studio\bin\64bit\obs64.exe')
if ($steamPath) { $obsCandidates = @((Join-Path $steamPath 'steamapps\common\OBS Studio\bin\64bit\obs64.exe')) + $obsCandidates }
$obs = Ask-Path 'OBS Studio (obs64.exe)' (First-Existing $obsCandidates)

$pkg = Get-AppxPackage -ErrorAction SilentlyContinue | Where-Object { $_.Name -match 'SrvSurvey' } | Select-Object -First 1
$tools = @()
if ($edmc) { $tools += [ordered]@{ name='EDMC'; type='exe'; path=$edmc; args=''; workdir=(Split-Path -Parent $edmc); url='https://github.com/EDCD/EDMarketConnector' } }
$observatory = First-Existing @('C:\Program Files\Elite Observatory\ObservatoryCore.exe',(Join-Path $env:LOCALAPPDATA 'ObservatoryCore\ObservatoryCore.exe'))
if ($observatory) { $tools += [ordered]@{ name='Observatory'; type='exe'; path=$observatory; args=''; workdir=(Split-Path -Parent $observatory); url='https://observatory.xjph.net/' } }
if ($pkg) { $tools += [ordered]@{ name='SrvSurvey'; type='app'; path=('shell:AppsFolder\' + $pkg.PackageFamilyName + '!App'); args=''; workdir=''; url='https://github.com/njthomson/SrvSurvey' } }
$edhmUi = First-Existing @((Join-Path $env:LOCALAPPDATA 'EDHM-UI-V3\EDHM-UI-V3.exe'),(Join-Path $env:LOCALAPPDATA 'Programs\EDHM-UI-V3\EDHM-UI-V3.exe'))
if ($edhmUi) { $tools += [ordered]@{ name='EDHM UI'; type='exe'; path=$edhmUi; args=''; workdir=(Split-Path -Parent $edhmUi); url='https://github.com/BlueMystical/EDHM_UI' } }
$edco = First-Existing @('C:\Program Files (x86)\EDCoPilot\LaunchEDCoPilot.exe','C:\Program Files\EDCoPilot\LaunchEDCoPilot.exe')
if ($edco) { $tools += [ordered]@{ name='EDCoPilot'; type='exe'; path=$edco; args=''; workdir=(Split-Path -Parent $edco); url='https://www.razzafrag.com/' } }
if ($obs) { $tools += [ordered]@{ name='OBS'; type='exe'; path=$obs; args='--startreplaybuffer --minimize-to-tray --disable-shutdown-check'; workdir=(Split-Path -Parent $obs); url='https://obsproject.com/' } }
if (Test-Path -LiteralPath $configPath) {
    # Keep tools the user added in the launcher window when setup is re-run.
    try {
        $oldTools = @((Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json).tools)
        $found = @($tools | ForEach-Object { [string]$_.name })
        foreach ($t in $oldTools) { if ($t -and $t.name -and ($found -notcontains [string]$t.name)) { $tools += $t } }
    } catch { Write-Host '  could not read the old tool list; starting a new one.' }
}
Write-Host ('  ' + $tools.Count + ' companion tool(s) in your list. Add any other program or web page with TOOLS in the launcher window.')

Write-Host ''
$elite = [ordered]@{
    LiveBindings = $live.FullName
    PadVariant = $masters.Pad
    SticksVariant = $masters.Sticks
    TargetGui = $targetGui
    TargetProfile = $targetProfile
    TargetWorkingDirectory = $(if ($targetGui) { Split-Path -Parent $targetGui } else { '' })
    GameTarget = $launcherExe
    GameArguments = $launcherArgs
    GameWorkingDirectory = $gameDir
    VariantSpecificBlocks = $variantBlocks
}
$elite | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $eliteConfigPath -Encoding UTF8

$liveHash = (Get-FileHash -LiteralPath $live.FullName -Algorithm SHA256).Hash
$state = [ordered]@{
    LastInstalled = $currentKind
    InstalledHash = $liveHash
    Updated = (Get-Date -Format 'o')
    ProtectedBlocks = $variantBlocks
}
$state | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $statePath -Encoding UTF8

$config = [ordered]@{
    settings = [ordered]@{
        launcher_exe = $launcherExe
        launcher_args = $launcherArgs
        game_dir = $gameDir
        edmc_exe = $edmc
        obs_exe = $obs
        obs_scene = ''
        obs_scene_collection = ''
        selected_tools = @()
        launch_order = @($accountName)
        last_account = $accountName
        last_mode = 'Auto'
        last_instances = 1
        skip_intro_videos = $false
    }
    accounts = @(
        [ordered]@{ name = $accountName; store = $store; launcher = $launcherExe; arguments = $launcherArgs }
    )
    tools = @($tools)
}
$config | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $configPath -Encoding UTF8

if (Ask-YesNo 'Create desktop shortcuts "Raxxla" and "Raxxla Quick Launch"?') {
    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $launcherScript = Join-Path $base 'RaxxlaLauncher.ps1'
    $icon = Join-Path $base 'Raxxla.ico'
    $desktop = [Environment]::GetFolderPath('Desktop')
    $shell = New-Object -ComObject WScript.Shell
    $gui = $shell.CreateShortcut((Join-Path $desktop 'Raxxla.lnk'))
    $gui.TargetPath = $ps; $gui.Arguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $launcherScript + '" -Gui'
    $gui.WorkingDirectory = $base; $gui.Description = 'Raxxla Launcher'
    if (Test-Path -LiteralPath $icon) { $gui.IconLocation = $icon + ',0' }
    $gui.Save()
    $quick = $shell.CreateShortcut((Join-Path $desktop 'Raxxla Quick Launch.lnk'))
    $quick.TargetPath = $ps; $quick.Arguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $launcherScript + '"'
    $quick.WorkingDirectory = $base; $quick.Description = 'Raxxla Quick Launch (saved account and tools)'
    if (Test-Path -LiteralPath $icon) { $quick.IconLocation = $icon + ',0' }
    $quick.Save()
    Write-Host '  shortcuts created on the Desktop.'
}

Write-Host ''
Write-Host 'Setup complete. Open Raxxla from the Desktop or run Raxxla.cmd.'

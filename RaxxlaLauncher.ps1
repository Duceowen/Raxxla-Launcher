[CmdletBinding()]
param(
    [switch]$DetectOnly,
    [switch]$Gui,
    [ValidateSet('Auto','Pad','Sticks','KeyboardMouse')][string]$Mode = 'Auto',
    [string]$Account = '',
    [ValidateRange(1,4)][int]$Instances = 1,
    [string[]]$Tools = @(),
    [switch]$NoTools
)
$ErrorActionPreference = 'Stop'
$base = $PSScriptRoot
$configPath = Join-Path $base 'RaxxlaConfig.json'
$eliteLaunch = Join-Path $base 'EliteLaunch.ps1'
. (Join-Path $base 'RaxxlaHealth.ps1')
$logDir = Join-Path $base 'logs'
[IO.Directory]::CreateDirectory($logDir) | Out-Null
$log = Join-Path $logDir ('raxxla-' + (Get-Date -Format 'yyyyMMdd') + '.log')
function Log([string]$s) { Add-Content -LiteralPath $log -Encoding UTF8 -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + ' ' + $s) }
function Say([string]$s, [switch]$Alert) {
    Log $s
    Write-Output $s
    if ($Alert -and $Gui) { Add-Type -AssemblyName System.Windows.Forms; [void][System.Windows.Forms.MessageBox]::Show($s, 'Raxxla') }
}
function Save-RaxxlaConfig {
    [IO.File]::WriteAllText($configPath, ($config | ConvertTo-Json -Depth 12), (New-Object Text.UTF8Encoding($false)))
}
function Save-RaxxlaGuiSettings([hashtable]$Values) {
    foreach ($k in $Values.Keys) { $config.settings | Add-Member -NotePropertyName $k -NotePropertyValue $Values[$k] -Force }
    Save-RaxxlaConfig
}

if (-not (Test-Path -LiteralPath $configPath)) {
    & (Join-Path $base 'Setup-Raxxla.ps1')
    if (-not (Test-Path -LiteralPath $configPath)) { return }
}
$config = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json

function Ensure-RaxxlaConfigDefaults {
    $s = $config.settings
    $defaults = [ordered]@{
        last_account = [string]($config.accounts | Select-Object -First 1 -ExpandProperty name)
        last_mode = 'Auto'
        last_instances = 1
        selected_tools = @()
        launch_order = @($config.accounts | ForEach-Object { [string]$_.name })
        obs_scene = ''
        obs_scene_collection = ''
        skip_intro_videos = $false
    }
    foreach ($k in $defaults.Keys) {
        if (-not ($s.PSObject.Properties.Name -contains $k)) { $s | Add-Member -NotePropertyName $k -NotePropertyValue $defaults[$k] -Force }
    }
    foreach ($k in @('last_view','last_store','update_policy','auto_update_companions','edup_exe','edup_channel','preflight_script','edmc_sandbox_mode','raxxla_profiles_root','edhm_game_dir','edhm_ui_dir','command_center','firefox_exe','default_preset','edmc_files','edmc_dirs')) {
        if ($s.PSObject.Properties.Name -contains $k) { $s.PSObject.Properties.Remove($k) }
    }
    $removedTools = @('OpenKneeboard','HWiNFO','HWiNFO64','EDHM 2DMigoto','EDHaptics','Sidewinder Command Center')
    $config.tools = @($config.tools | Where-Object { $_.name -notin $removedTools -and $_.type -notin @('install','update') })
    if ($config.PSObject.Properties.Name -contains 'presets') { $config.PSObject.Properties.Remove('presets') }
    foreach ($a in @($config.accounts)) {
        foreach ($k in @('edmc_profile','journal_dir','priority','control','notes')) {
            if ($a.PSObject.Properties.Name -contains $k) { $a.PSObject.Properties.Remove($k) }
        }
    }
    Save-RaxxlaConfig
}
Ensure-RaxxlaConfigDefaults

$gameDir = [string]$config.settings.game_dir
$script:CompanionPids = @()

function Set-RaxxlaIntroVideosSkip([bool]$Enable, [string]$GameDir) {
    # Renames only the intro/ident movie files listed below, to *.raxxla_skip. Turning it off renames them back.
    $movies = $null
    if ($GameDir) {
        foreach ($c in @((Join-Path $GameDir 'Products\elite-dangerous-odyssey-64\Movies'),(Join-Path $GameDir 'Products\elite-dangerous-64\Movies'))) {
            if (Test-Path -LiteralPath $c) { $movies = $c; break }
        }
    }
    if (-not $movies) { Log 'SKIP-VIDEOS: Movies folder not found; nothing changed.'; return }
    $targets = @('FrontEnd0.webm','FrontEnd1.webm','FrontEndA.webm','Ident_Frontier_Arena.webm','Ident_Frontier_EliteHorizons.webm','Ident_Frontier_EliteNeutral.webm','intro_temp.webm','SalvationFinale.webm','TWStargoid.webm','UPDATE_14_INTRO.webm')
    foreach ($t in $targets) {
        $p = Join-Path $movies $t
        $bak = $p + '.raxxla_skip'
        try {
            if ($Enable) {
                if (Test-Path -LiteralPath $p) { Move-Item -LiteralPath $p -Destination $bak -Force; Log ('SKIP-VIDEOS: renamed ' + $t) }
            } elseif ((Test-Path -LiteralPath $bak) -and -not (Test-Path -LiteralPath $p)) {
                Move-Item -LiteralPath $bak -Destination $p -Force; Log ('SKIP-VIDEOS: restored ' + $t)
            }
        } catch { Log ('SKIP-VIDEOS WARN: ' + $t + ': ' + $_.Exception.Message) }
    }
}

function Test-RaxxlaLaunchTarget([object]$t) {
    $exe = [string]$t.launcher
    if ([string]::IsNullOrWhiteSpace($exe)) { return $false }
    if ($exe -match '^steam://') { return $true }
    return (Test-Path -LiteralPath $exe)
}

function Resolve-RaxxlaLaunchArgs([object]$t) {
    $exe = [string]$t.launcher
    $argsLine = [string]$t.arguments
    $isMinEd = ($exe -match 'MinEdLauncher\.exe$')
    if ($isMinEd -and [string]::IsNullOrWhiteSpace($argsLine)) {
        switch ([string]$t.store) {
            'Steam' { $argsLine = '/steam /edo /autorun /autoquit' }
            'Epic' { $argsLine = '/epic /edo /autorun /autoquit' }
            'Frontier' { $argsLine = '/frontier /edo /autorun /autoquit' }
            default { $argsLine = '/edo /autorun /autoquit' }
        }
    }
    return $argsLine
}

function Start-RaxxlaTarget([object]$t) {
    $exe = [string]$t.launcher
    if ($exe -match '^steam://') {
        Log ('Launching ' + $t.name + ' via ' + $exe)
        Start-Process -FilePath $exe | Out-Null
        return
    }
    $argsLine = Resolve-RaxxlaLaunchArgs $t
    if ($argsLine -match '(?i)(^|\s)/steam(\s|$)' -and -not (Get-Process steam -ErrorAction SilentlyContinue)) {
        Log 'Steam is not running; asking Steam to start.'
        Start-Process 'steam://open/main' | Out-Null
        Start-Sleep -Seconds 10
    }
    Log ('Launching ' + $t.name + ' [' + $t.store + '] -> ' + $exe + ' ' + $argsLine)
    $p = Start-Process -FilePath $exe -ArgumentList $argsLine -WindowStyle Minimized -PassThru
    if ($p) { Log ('Started pid=' + $p.Id) }
}

function Start-RaxxlaTools([string[]]$SelectedTools) {
    if ($NoTools) { Log 'Companion tool launching disabled (-NoTools).'; return }
    $names = @($SelectedTools | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
    if (-not $names.Count) { Log 'No companion tools selected.'; return }
    Log ('Companions: ' + ($names -join ', '))
    foreach ($toolName in $names) {
        $tool = @($config.tools | Where-Object { $_.name -eq $toolName } | Select-Object -First 1)
        if (-not $tool.Count) { Log ('WARNING: tool not configured: ' + $toolName); continue }
        $tool = $tool[0]
        $path = [string]$tool.path
        $argsLine = [string]$tool.args
        $workDir = [string]$tool.workdir
        $url = [string]$tool.url

        if ($tool.type -eq 'url') {
            Start-Process $url | Out-Null
            Log ('Opened web page for ' + $toolName + ': ' + $url)
            continue
        }
        if ($path -like 'shell:*') { Start-Process $path | Out-Null; Log ('Started ' + $toolName); continue }
        if (-not $path -or -not (Test-Path -LiteralPath $path)) {
            Log ('SKIP: ' + $toolName + ' is not installed. Download: ' + $url)
            continue
        }
        if ($toolName -eq 'EDHM' -and $Instances -gt 1) { Log 'SKIP: EDHM is single-session only.'; continue }

        $procName = [IO.Path]::GetFileNameWithoutExtension($path)
        $existing = @(Get-Process -Name $procName -ErrorAction SilentlyContinue | Select-Object -First 1)
        if ($existing.Count) { $script:CompanionPids += [int]$existing[0].Id; Log ($toolName + ' already running (pid ' + $existing[0].Id + '); it will be closed when Elite exits.'); continue }

        if ($toolName -eq 'OBS') {
            $coll = [string]$config.settings.obs_scene_collection
            $scene = [string]$config.settings.obs_scene
            if ($coll -and $argsLine -notmatch '(?i)(^|\s)--collection(\s|$)') { $argsLine = ($argsLine + ' --collection "' + $coll.Replace('"','') + '"').Trim() }
            if ($scene -and $argsLine -notmatch '(?i)(^|\s)--scene(\s|$)') { $argsLine = ($argsLine + ' --scene "' + $scene.Replace('"','') + '"').Trim() }
        }
        try {
            $wd = if ($workDir -and (Test-Path -LiteralPath $workDir)) { $workDir } else { Split-Path -Parent $path }
            $startArgs = @{ FilePath = $path; WorkingDirectory = $wd; WindowStyle = 'Minimized'; PassThru = $true }
            if ($argsLine) { $startArgs.ArgumentList = $argsLine }
            $proc = Start-Process @startArgs
            if ($proc) { $script:CompanionPids += [int]$proc.Id }
            Log ('Started ' + $toolName + ' pid=' + $(if ($proc) { $proc.Id } else { '?' }))
        } catch { Log ('WARNING: failed to start ' + $toolName + ': ' + $_.Exception.Message) }
    }
}

function Repair-RaxxlaCompanions([string[]]$SelectedTools) {
    # A companion left running from an earlier session can be broken: OBS keeps running after a graphics
    # driver reset but can no longer capture or encode. Check each one before reusing it.
    if ($NoTools) { return }
    foreach ($toolName in @($SelectedTools | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })) {
        $tool = @($config.tools | Where-Object { $_.name -eq $toolName } | Select-Object -First 1)
        if (-not $tool.Count -or $tool[0].type -eq 'url') { continue }
        $path = [string]$tool[0].path
        if (-not $path -or $path -like 'shell:*') { continue }
        $procName = [IO.Path]::GetFileNameWithoutExtension($path)
        $existing = @(Get-Process -Name $procName -ErrorAction SilentlyContinue | Select-Object -First 1)
        if (-not $existing.Count) { continue }
        $p = $existing[0]
        $start = $null
        try { $start = $p.StartTime } catch {}
        $isObs = ($procName -eq 'obs64')
        $h = $null
        if ($isObs) {
            $h = Get-RaxxlaObsHealth $p
            $problems = @($h.Problems)
        } else {
            $problems = @()
            if (Test-RaxxlaHung $p.Id 6) { $problems += 'it is not responding' }
        }
        if (-not $problems.Count) { Log ($toolName + ' already running (pid ' + $p.Id + ') and looks healthy.'); continue }
        $why = $problems -join '; '
        Log ('HEALTH: ' + $toolName + ' (pid ' + $p.Id + ') needs a restart: ' + $why)

        if ($isObs) {
            if (-not $h.LogRead -or $h.Busy) {
                $what = if ($h.Busy) { 'It is still ' + $h.BusyWhat } else { 'Raxxla could not read its log to check for a recording' }
                Log ('HEALTH: left OBS running. ' + $what + '.')
                [void](Show-RaxxlaPopup ('OBS is running but broken: ' + $why + ".`n`n" + $what + ', so Raxxla left it alone. Stop it in OBS and restart OBS yourself.'))
                continue
            }
            $r = Stop-RaxxlaProcess -ProcessId $p.Id -StartTime $start -GraceSec 20 -AllowForce
        } else {
            $ans = Show-RaxxlaPopup ($toolName + ' is already running but ' + $why + ".`n`nRestart it? Raxxla will ask it to close, force it if it will not, and start a fresh copy.") -YesNo
            if ($ans -ne 'Yes') { Log ('HEALTH: user kept ' + $toolName + ' as it is.'); continue }
            $r = Stop-RaxxlaProcess -ProcessId $p.Id -StartTime $start -GraceSec 20 -AllowForce
        }
        if ($r -eq 'still-open') {
            Log ('HEALTH: could not close ' + $toolName + ' (pid ' + $p.Id + ').')
            [void](Show-RaxxlaPopup ('Raxxla could not close ' + $toolName + ' to restart it. Close it in Task Manager.'))
        } else {
            Log ('HEALTH: closed ' + $toolName + ' (' + $r + '); a fresh copy starts with the other companions.')
        }
    }
}

function Show-RaxxlaAccountsForm {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    $f = New-Object System.Windows.Forms.Form
    Style-RaxxlaDialog $f 'Raxxla Accounts / Launch Targets' 740 380
    $font = New-Object System.Drawing.Font('Segoe UI', 9.5)
    $clrInput = [System.Drawing.Color]::FromArgb(14,20,26); $clrText = [System.Drawing.Color]::FromArgb(225,235,230)
    $clrMuted = [System.Drawing.Color]::FromArgb(150,170,160); $clrBtn = [System.Drawing.Color]::FromArgb(28,40,36); $clrBorder = [System.Drawing.Color]::FromArgb(55,75,65)

    $list = New-Object System.Windows.Forms.ListBox
    $list.Left = 16; $list.Top = 16; $list.Width = 220; $list.Height = 300; $list.Font = $font
    $list.BackColor = $clrInput; $list.ForeColor = $clrText; $list.BorderStyle = 'FixedSingle'
    $f.Controls.Add($list)

    $fields = @{}
    $y = 16
    foreach ($label in @('Name','Store','Launcher','Arguments')) {
        $l = New-Object System.Windows.Forms.Label; $l.Text = $label; $l.Left = 250; $l.Top = ($y + 3); $l.Width = 90; $l.Font = $font; $l.ForeColor = $clrMuted
        $f.Controls.Add($l)
        if ($label -eq 'Store') {
            $c = New-Object System.Windows.Forms.ComboBox; $c.Left = 340; $c.Top = $y; $c.Width = 380; $c.DropDownStyle = 'DropDownList'; $c.Font = $font
            $c.BackColor = $clrInput; $c.ForeColor = $clrText; $c.FlatStyle = 'Flat'
            foreach ($i in @('Steam','Epic','Frontier','Microsoft Store')) { [void]$c.Items.Add($i) }
            $c.SelectedIndex = 0
            $f.Controls.Add($c); $fields[$label] = $c
        } else {
            $t = New-Object System.Windows.Forms.TextBox; $t.Left = 340; $t.Top = $y; $t.Width = 380; $t.Font = $font
            $t.BackColor = $clrInput; $t.ForeColor = $clrText; $t.BorderStyle = 'FixedSingle'
            $f.Controls.Add($t); $fields[$label] = $t
        }
        $y += 36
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
        $store = [string]$a.store
        if (@('Steam','Epic','Frontier','Microsoft Store') -contains $store) { $fields['Store'].SelectedItem = $store } else { $fields['Store'].SelectedIndex = 0 }
        $fields['Launcher'].Text = [string]$a.launcher
        $fields['Arguments'].Text = [string]$a.arguments
    }
    $list.add_SelectedIndexChanged($loadSelected)

    $saveBtn = New-Object System.Windows.Forms.Button; $saveBtn.Text = 'SAVE'; $saveBtn.Left = 340; $saveBtn.Top = 170; $saveBtn.Width = 90; $saveBtn.Height = 36; $saveBtn.Font = $font; $saveBtn.FlatStyle = 'Flat'; $saveBtn.BackColor = $clrBtn; $saveBtn.ForeColor = $clrText; $saveBtn.FlatAppearance.BorderColor = $clrBorder
    $saveBtn.add_Click({
        $i = $list.SelectedIndex; if ($i -lt 0) { return }
        $a = $config.accounts[$i]
        $a.name = [string]$fields['Name'].Text
        $a.store = [string]$fields['Store'].SelectedItem
        $a.launcher = [string]$fields['Launcher'].Text
        $a.arguments = [string]$fields['Arguments'].Text
        Save-RaxxlaConfig
        & $refresh; $list.SelectedIndex = [Math]::Min($i, $list.Items.Count-1); & $loadSelected
    })
    $f.Controls.Add($saveBtn)

    $addBtn = New-Object System.Windows.Forms.Button; $addBtn.Text = 'ADD'; $addBtn.Left = 440; $addBtn.Top = 170; $addBtn.Width = 90; $addBtn.Height = 36; $addBtn.Font = $font; $addBtn.FlatStyle = 'Flat'; $addBtn.BackColor = $clrBtn; $addBtn.ForeColor = $clrText; $addBtn.FlatAppearance.BorderColor = $clrBorder
    $addBtn.add_Click({
        $new = [pscustomobject]@{ name = 'New Account'; store = 'Steam'; launcher = ''; arguments = '/edo /autorun /autoquit' }
        $config.accounts += $new
        Save-RaxxlaConfig
        & $refresh; $list.SelectedIndex = $list.Items.Count-1
    })
    $f.Controls.Add($addBtn)

    $removeBtn = New-Object System.Windows.Forms.Button; $removeBtn.Text = 'REMOVE'; $removeBtn.Left = 540; $removeBtn.Top = 170; $removeBtn.Width = 90; $removeBtn.Height = 36; $removeBtn.Font = $font; $removeBtn.FlatStyle = 'Flat'; $removeBtn.BackColor = $clrBtn; $removeBtn.ForeColor = $clrText; $removeBtn.FlatAppearance.BorderColor = $clrBorder
    $removeBtn.add_Click({
        $i = $list.SelectedIndex; if ($i -lt 0 -or $config.accounts.Count -le 1) { return }
        $name = [string]$config.accounts[$i].name
        $config.accounts = @($config.accounts | Where-Object { $_.name -ne $name })
        Save-RaxxlaConfig
        & $refresh
    })
    $f.Controls.Add($removeBtn)

    $close = New-Object System.Windows.Forms.Button; $close.Text = 'CLOSE'; $close.Left = 640; $close.Top = 170; $close.Width = 80; $close.Height = 36; $close.Font = $font; $close.FlatStyle = 'Flat'; $close.BackColor = $clrBtn; $close.ForeColor = $clrText; $close.FlatAppearance.BorderColor = $clrBorder
    $close.add_Click({ $f.Close() }); $f.Controls.Add($close)

    $help = New-Object System.Windows.Forms.Label
    $help.Left = 250; $help.Top = 220; $help.Width = 470; $help.Height = 90; $help.Font = $font; $help.ForeColor = $clrMuted
    $help.Text = "One entry per store or game copy. Launcher should point to MinEdLauncher.exe or the store launcher.`nMinEdLauncher arguments are filled in by store when left blank."
    $f.Controls.Add($help)

    & $refresh; & $loadSelected
    [void]$f.ShowDialog(); $f.Dispose()
}

function Show-RaxxlaToolsForm {
    # Lets the user link any program or web page as a companion tool.
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    $f = New-Object System.Windows.Forms.Form
    Style-RaxxlaDialog $f 'Raxxla Companion Tools' 740 380
    $font = New-Object System.Drawing.Font('Segoe UI', 9.5)
    $clrInput = [System.Drawing.Color]::FromArgb(14,20,26); $clrText = [System.Drawing.Color]::FromArgb(225,235,230)
    $clrMuted = [System.Drawing.Color]::FromArgb(150,170,160)
    if (-not ($config.PSObject.Properties.Name -contains 'tools')) { $config | Add-Member -NotePropertyName tools -NotePropertyValue @() -Force }

    $list = New-Object System.Windows.Forms.ListBox
    $list.Left = 16; $list.Top = 16; $list.Width = 220; $list.Height = 300; $list.Font = $font
    $list.BackColor = $clrInput; $list.ForeColor = $clrText; $list.BorderStyle = 'FixedSingle'
    $f.Controls.Add($list)

    $fields = @{}
    $y = 16
    foreach ($label in @('Name','Type','Path or URL','Arguments')) {
        $l = New-Object System.Windows.Forms.Label; $l.Text = $label; $l.Left = 250; $l.Top = ($y + 3); $l.Width = 90; $l.Font = $font; $l.ForeColor = $clrMuted
        $f.Controls.Add($l)
        if ($label -eq 'Type') {
            $c = New-Object System.Windows.Forms.ComboBox; $c.Left = 340; $c.Top = $y; $c.Width = 380; $c.DropDownStyle = 'DropDownList'; $c.Font = $font
            $c.BackColor = $clrInput; $c.ForeColor = $clrText; $c.FlatStyle = 'Flat'
            foreach ($i in @('Program','Web page')) { [void]$c.Items.Add($i) }
            $c.SelectedIndex = 0
            $f.Controls.Add($c); $fields[$label] = $c
        } else {
            $t = New-Object System.Windows.Forms.TextBox; $t.Left = 340; $t.Top = $y; $t.Width = $(if ($label -eq 'Path or URL') { 290 } else { 380 }); $t.Font = $font
            $t.BackColor = $clrInput; $t.ForeColor = $clrText; $t.BorderStyle = 'FixedSingle'
            $f.Controls.Add($t); $fields[$label] = $t
        }
        $y += 36
    }

    $browse = New-Object System.Windows.Forms.Button; $browse.Text = 'Browse'; $browse.Left = 636; $browse.Top = 87; $browse.Width = 84; $browse.Height = 28
    Style-Button $browse
    $browse.add_Click({
        $dlg = New-Object System.Windows.Forms.OpenFileDialog
        $dlg.Filter = 'Programs (*.exe)|*.exe|All files (*.*)|*.*'
        $cur = [string]$fields['Path or URL'].Text
        if ($cur -and (Test-Path -LiteralPath $cur -PathType Leaf)) { $dlg.InitialDirectory = Split-Path -Parent $cur }
        if ($dlg.ShowDialog() -eq 'OK') {
            $fields['Path or URL'].Text = $dlg.FileName
            $fields['Type'].SelectedItem = 'Program'
            if (-not $fields['Name'].Text -or $fields['Name'].Text -eq 'New Tool') { $fields['Name'].Text = [IO.Path]::GetFileNameWithoutExtension($dlg.FileName) }
        }
        $dlg.Dispose()
    })
    $f.Controls.Add($browse)

    $refresh = {
        $list.Items.Clear()
        foreach ($t in @($config.tools)) { [void]$list.Items.Add([string]$t.name) }
        if ($list.Items.Count -gt 0 -and $list.SelectedIndex -lt 0) { $list.SelectedIndex = 0 }
    }
    $loadSelected = {
        $i = $list.SelectedIndex; if ($i -lt 0) { return }
        $t = @($config.tools)[$i]
        $fields['Name'].Text = [string]$t.name
        if ([string]$t.type -eq 'url') {
            $fields['Type'].SelectedItem = 'Web page'; $fields['Path or URL'].Text = [string]$t.url
        } else {
            $fields['Type'].SelectedItem = 'Program'; $fields['Path or URL'].Text = [string]$t.path
        }
        $fields['Arguments'].Text = [string]$t.args
    }
    $list.add_SelectedIndexChanged($loadSelected)

    $setSelectedName = {
        param([string]$Old, [string]$New)
        $sel = @($config.settings.selected_tools | ForEach-Object { [string]$_ } | Where-Object { $_ -ne $Old })
        if ($New -and (@($config.settings.selected_tools) -contains $Old)) { $sel += $New }
        $config.settings.selected_tools = $sel
    }

    $saveBtn = New-Object System.Windows.Forms.Button; $saveBtn.Text = 'SAVE'; $saveBtn.Left = 340; $saveBtn.Top = 170; $saveBtn.Width = 90; $saveBtn.Height = 36
    Style-Button $saveBtn
    $saveBtn.add_Click({
        $i = $list.SelectedIndex; if ($i -lt 0) { return }
        $name = ([string]$fields['Name'].Text).Trim()
        $target = ([string]$fields['Path or URL'].Text).Trim().Trim('"')
        if (-not $name) { [void][System.Windows.Forms.MessageBox]::Show('Give the tool a name.', 'Raxxla'); return }
        $all = @($config.tools)
        $others = @(for ($j = 0; $j -lt $all.Count; $j++) { if ($j -ne $i) { [string]$all[$j].name } })
        if ($others -contains $name) { [void][System.Windows.Forms.MessageBox]::Show('Another tool already has that name.', 'Raxxla'); return }
        $t = @($config.tools)[$i]
        $oldName = [string]$t.name
        $isWeb = ([string]$fields['Type'].SelectedItem -eq 'Web page')
        if ($isWeb -and $target -and $target -notmatch '^[a-z][a-z0-9+.-]*://') { $target = 'https://' + $target }
        if (-not $isWeb -and $target -and $target -notlike 'shell:*' -and -not (Test-Path -LiteralPath $target -PathType Leaf)) {
            [void][System.Windows.Forms.MessageBox]::Show(('Raxxla cannot find that program:' + "`n" + $target + "`n`n" + 'Saved anyway; it will be skipped at launch until the path is right.'), 'Raxxla')
        }
        $workdir = ''
        if (-not $isWeb -and $target -and $target -notlike 'shell:*') { try { $workdir = Split-Path -Parent $target } catch {} }
        $new = [pscustomobject][ordered]@{
            name = $name
            type = $(if ($isWeb) { 'url' } elseif ($target -like 'shell:*') { 'app' } else { 'exe' })
            path = $(if ($isWeb) { '' } else { $target })
            args = $(if ($isWeb) { '' } else { [string]$fields['Arguments'].Text })
            workdir = $workdir
            url = $(if ($isWeb) { $target } else { [string]$t.url })
        }
        $arr = @($config.tools); $arr[$i] = $new; $config.tools = $arr
        if ($oldName -ne $name) { & $setSelectedName $oldName $name }
        Save-RaxxlaConfig
        & $refresh; $list.SelectedIndex = [Math]::Min($i, $list.Items.Count-1); & $loadSelected
    })
    $f.Controls.Add($saveBtn)

    $addBtn = New-Object System.Windows.Forms.Button; $addBtn.Text = 'ADD'; $addBtn.Left = 440; $addBtn.Top = 170; $addBtn.Width = 90; $addBtn.Height = 36
    Style-Button $addBtn
    $addBtn.add_Click({
        $n = 'New Tool'; $k = 2
        while (@($config.tools | ForEach-Object { [string]$_.name }) -contains $n) { $n = 'New Tool ' + $k; $k++ }
        $config.tools = @($config.tools) + @([pscustomobject][ordered]@{ name = $n; type = 'exe'; path = ''; args = ''; workdir = ''; url = '' })
        Save-RaxxlaConfig
        & $refresh; $list.SelectedIndex = $list.Items.Count-1
    })
    $f.Controls.Add($addBtn)

    $removeBtn = New-Object System.Windows.Forms.Button; $removeBtn.Text = 'REMOVE'; $removeBtn.Left = 540; $removeBtn.Top = 170; $removeBtn.Width = 90; $removeBtn.Height = 36
    Style-Button $removeBtn
    $removeBtn.add_Click({
        $i = $list.SelectedIndex; if ($i -lt 0) { return }
        $name = [string]@($config.tools)[$i].name
        $config.tools = @($config.tools | Where-Object { [string]$_.name -ne $name })
        & $setSelectedName $name ''
        Save-RaxxlaConfig
        foreach ($k in @($fields.Keys)) { if ($k -ne 'Type') { $fields[$k].Text = '' } }
        & $refresh; & $loadSelected
    })
    $f.Controls.Add($removeBtn)

    $close = New-Object System.Windows.Forms.Button; $close.Text = 'CLOSE'; $close.Left = 640; $close.Top = 170; $close.Width = 80; $close.Height = 36
    Style-Button $close
    $close.add_Click({ $f.Close() }); $f.Controls.Add($close)

    $help = New-Object System.Windows.Forms.Label
    $help.Left = 250; $help.Top = 220; $help.Width = 470; $help.Height = 110; $help.Font = $font; $help.ForeColor = $clrMuted
    $help.Text = "Link any program (.exe) or web page. Tick the tools you want in the launcher window: they start with Elite, and programs Raxxla started are asked to close when Elite exits. Web pages open in your default browser. Press SAVE after changing a tool."
    $f.Controls.Add($help)

    & $refresh; & $loadSelected
    [void]$f.ShowDialog(); $f.Dispose()
}

function Style-RaxxlaDialog([System.Windows.Forms.Form]$Form, [string]$Title, [int]$W, [int]$H) {
    $Form.Text = $Title
    $Form.ClientSize = New-Object System.Drawing.Size($W, $H)
    $Form.StartPosition = 'CenterScreen'
    $Form.FormBorderStyle = 'FixedDialog'
    $Form.MaximizeBox = $false
    $Form.MinimizeBox = $false
    $Form.BackColor = [System.Drawing.Color]::FromArgb(10,14,18)
    $Form.ForeColor = [System.Drawing.Color]::FromArgb(225,235,230)
    $Form.Font = New-Object System.Drawing.Font('Segoe UI', 9.5)
    $iconPath = Join-Path $base 'Raxxla.ico'
    if (Test-Path -LiteralPath $iconPath) { try { $Form.Icon = New-Object System.Drawing.Icon($iconPath) } catch {} }
}

function Style-Button($btn, [string]$kind = 'secondary') {
    $clrText = [System.Drawing.Color]::FromArgb(225,235,230)
    $btn.FlatStyle = 'Flat'
    $btn.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 9.5)
    $btn.Cursor = [System.Windows.Forms.Cursors]::Hand
    $btn.ForeColor = $clrText
    if ($kind -eq 'primary') {
        $btn.BackColor = [System.Drawing.Color]::FromArgb(28,90,55)
        $btn.FlatAppearance.BorderColor = [System.Drawing.Color]::FromArgb(45,160,95)
        $btn.ForeColor = [System.Drawing.Color]::White
    } else {
        $btn.BackColor = [System.Drawing.Color]::FromArgb(28,40,36)
        $btn.FlatAppearance.BorderColor = [System.Drawing.Color]::FromArgb(55,75,65)
    }
    $btn.FlatAppearance.BorderSize = 1
    $btn.FlatAppearance.MouseOverBackColor = [System.Drawing.Color]::FromArgb(40,58,50)
}

function Show-RaxxlaGui {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    $script:GuiResult = 'cancel'
    $clrInput = [System.Drawing.Color]::FromArgb(14,20,26)
    $clrText = [System.Drawing.Color]::FromArgb(225,235,230)
    $clrMuted = [System.Drawing.Color]::FromArgb(150,170,160)
    $clrAccent = [System.Drawing.Color]::FromArgb(74,222,128)
    $font = New-Object System.Drawing.Font('Segoe UI', 9.5)
    $fontSmall = New-Object System.Drawing.Font('Segoe UI', 8.5)
    $fontTitle = New-Object System.Drawing.Font('Segoe UI Semibold', 14)

    $form = New-Object System.Windows.Forms.Form
    Style-RaxxlaDialog $form 'Raxxla Launcher' 560 830

    $title = New-Object System.Windows.Forms.Label
    $title.Text = 'RAXXLA LAUNCHER'; $title.Font = $fontTitle; $title.ForeColor = $clrAccent; $title.BackColor = [System.Drawing.Color]::Transparent
    $title.Left = 20; $title.Top = 14; $title.Width = 420; $title.Height = 34
    $form.Controls.Add($title)

    $s = $config.settings
    $y = 62
    function Add-Row([string]$text) {
        $l = New-Object System.Windows.Forms.Label
        $l.Text = $text; $l.Left = 24; $l.Top = ($y + 3); $l.Width = 116; $l.Font = $font; $l.ForeColor = $clrMuted; $l.BackColor = [System.Drawing.Color]::Transparent
        $form.Controls.Add($l)
    }
    function Add-Combo([string[]]$items, [string]$selected) {
        $c = New-Object System.Windows.Forms.ComboBox
        $c.Left = 145; $c.Top = $y; $c.Width = 390; $c.DropDownStyle = 'DropDownList'; $c.Font = $font
        $c.BackColor = $clrInput; $c.ForeColor = $clrText; $c.FlatStyle = 'Flat'
        foreach ($i in $items) { [void]$c.Items.Add($i) }
        $c.SelectedIndex = 0
        if ($selected -and ($items -contains $selected)) { $c.SelectedItem = $selected }
        $form.Controls.Add($c)
        return $c
    }

    Add-Row 'Account'
    $accountNames = @($config.accounts | ForEach-Object { [string]$_.name })
    $accountCombo = Add-Combo $accountNames ([string]$s.last_account)
    $y += 38

    Add-Row 'Controls'
    $controlCombo = Add-Combo @('Auto','Sticks','Pad','KeyboardMouse') ([string]$s.last_mode)
    $y += 38

    Add-Row 'Game copies'
    $numInstances = New-Object System.Windows.Forms.NumericUpDown
    $numInstances.Left = 145; $numInstances.Top = $y; $numInstances.Width = 390; $numInstances.Minimum = 1; $numInstances.Maximum = 4
    $numInstances.Value = [decimal][Math]::Min([Math]::Max([int]$s.last_instances, 1), 4); $numInstances.Font = $font
    $numInstances.BackColor = $clrInput; $numInstances.ForeColor = $clrText
    $form.Controls.Add($numInstances)
    $y += 40

    Add-Row 'Launch order'
    $orderList = New-Object System.Windows.Forms.ListBox
    $orderList.Left = 145; $orderList.Top = $y; $orderList.Width = 290; $orderList.Height = 72; $orderList.Font = $font
    $orderList.BackColor = $clrInput; $orderList.ForeColor = $clrText; $orderList.BorderStyle = 'FixedSingle'
    foreach ($n in @($s.launch_order)) { if ($accountNames -contains [string]$n -and -not $orderList.Items.Contains([string]$n)) { [void]$orderList.Items.Add([string]$n) } }
    foreach ($n in $accountNames) { if (-not $orderList.Items.Contains($n)) { [void]$orderList.Items.Add($n) } }
    $form.Controls.Add($orderList)
    $upBtn = New-Object System.Windows.Forms.Button; $upBtn.Text = 'Up'; $upBtn.Left = 445; $upBtn.Top = $y; $upBtn.Width = 90; $upBtn.Height = 32
    Style-Button $upBtn
    $upBtn.add_Click({
        $i = $orderList.SelectedIndex
        if ($i -gt 0) { $item = $orderList.Items[$i]; $orderList.Items.RemoveAt($i); $orderList.Items.Insert($i-1, $item); $orderList.SelectedIndex = $i-1 }
    })
    $form.Controls.Add($upBtn)
    $downBtn = New-Object System.Windows.Forms.Button; $downBtn.Text = 'Down'; $downBtn.Left = 445; $downBtn.Top = ($y + 40); $downBtn.Width = 90; $downBtn.Height = 32
    Style-Button $downBtn
    $downBtn.add_Click({
        $i = $orderList.SelectedIndex
        if ($i -ge 0 -and $i -lt ($orderList.Items.Count - 1)) { $item = $orderList.Items[$i]; $orderList.Items.RemoveAt($i); $orderList.Items.Insert($i+1, $item); $orderList.SelectedIndex = $i+1 }
    })
    $form.Controls.Add($downBtn)
    $y += 84

    Add-Row 'Companion tools'
    $toolList = New-Object System.Windows.Forms.CheckedListBox
    $toolList.Left = 145; $toolList.Top = $y; $toolList.Width = 390; $toolList.Height = 132; $toolList.CheckOnClick = $true; $toolList.Font = $font
    $toolList.BackColor = $clrInput; $toolList.ForeColor = $clrText; $toolList.BorderStyle = 'FixedSingle'
    foreach ($t in @($config.tools)) { [void]$toolList.Items.Add([string]$t.name) }
    $savedTools = @($s.selected_tools | ForEach-Object { [string]$_ })
    for ($i = 0; $i -lt $toolList.Items.Count; $i++) { $toolList.SetItemChecked($i, ($savedTools -contains [string]$toolList.Items[$i])) }
    $form.Controls.Add($toolList)
    $y += 144

    Add-Row 'OBS scene'
    $obsSceneBox = New-Object System.Windows.Forms.TextBox
    $obsSceneBox.Left = 145; $obsSceneBox.Top = $y; $obsSceneBox.Width = 390; $obsSceneBox.Font = $font; $obsSceneBox.Text = [string]$s.obs_scene
    $obsSceneBox.BackColor = $clrInput; $obsSceneBox.ForeColor = $clrText; $obsSceneBox.BorderStyle = 'FixedSingle'
    $form.Controls.Add($obsSceneBox)
    $y += 36

    Add-Row 'OBS collection'
    $obsCollectionBox = New-Object System.Windows.Forms.TextBox
    $obsCollectionBox.Left = 145; $obsCollectionBox.Top = $y; $obsCollectionBox.Width = 390; $obsCollectionBox.Font = $font; $obsCollectionBox.Text = [string]$s.obs_scene_collection
    $obsCollectionBox.BackColor = $clrInput; $obsCollectionBox.ForeColor = $clrText; $obsCollectionBox.BorderStyle = 'FixedSingle'
    $form.Controls.Add($obsCollectionBox)
    $y += 36

    $skipIntroCb = New-Object System.Windows.Forms.CheckBox
    $skipIntroCb.Text = 'Skip intro videos (renames Elite''s intro .webm files; unticking restores them)'
    $skipIntroCb.Left = 145; $skipIntroCb.Top = $y; $skipIntroCb.Width = 400; $skipIntroCb.Height = 24; $skipIntroCb.Font = $font
    $skipIntroCb.Checked = [bool]$s.skip_intro_videos; $skipIntroCb.ForeColor = $clrText; $skipIntroCb.BackColor = [System.Drawing.Color]::Transparent
    $form.Controls.Add($skipIntroCb)
    $y += 30

    $y += 10

    $statusLbl = New-Object System.Windows.Forms.Label
    $statusLbl.Left = 20; $statusLbl.Top = $y; $statusLbl.Width = 515; $statusLbl.Height = 60; $statusLbl.Font = $fontSmall; $statusLbl.ForeColor = $clrMuted
    $statusLbl.Text = 'Bindings switch to the chosen controller type on launch. Companion tools you tick start with Elite and are closed when Elite exits; TARGET stays open. Use TOOLS to link your own programs and web pages.'
    $form.Controls.Add($statusLbl)
    $y += 70

    $launch = New-Object System.Windows.Forms.Button; $launch.Text = 'LAUNCH'; $launch.Left = 20; $launch.Top = $y; $launch.Width = 130; $launch.Height = 42
    Style-Button $launch 'primary'
    $launch.add_Click({ $script:GuiResult = 'launch'; $form.Close() })
    $form.Controls.Add($launch)

    $accountsBtn = New-Object System.Windows.Forms.Button; $accountsBtn.Text = 'ACCOUNTS'; $accountsBtn.Left = 160; $accountsBtn.Top = $y; $accountsBtn.Width = 120; $accountsBtn.Height = 42
    Style-Button $accountsBtn
    $accountsBtn.add_Click({ $script:GuiResult = 'accounts'; $form.Close() })
    $form.Controls.Add($accountsBtn)

    $toolsBtn = New-Object System.Windows.Forms.Button; $toolsBtn.Text = 'TOOLS'; $toolsBtn.Left = 290; $toolsBtn.Top = $y; $toolsBtn.Width = 110; $toolsBtn.Height = 42
    Style-Button $toolsBtn
    $toolsBtn.add_Click({ $script:GuiResult = 'tools'; $form.Close() })
    $form.Controls.Add($toolsBtn)

    $cancel = New-Object System.Windows.Forms.Button; $cancel.Text = 'CANCEL'; $cancel.Left = 410; $cancel.Top = $y; $cancel.Width = 125; $cancel.Height = 42
    Style-Button $cancel
    $cancel.add_Click({ $script:GuiResult = 'cancel'; $form.Close() })
    $form.Controls.Add($cancel)

    $form.add_FormClosing({
        $viewValues = @{
            last_account = [string]$accountCombo.SelectedItem
            last_mode = [string]$controlCombo.SelectedItem
            last_instances = [int]$numInstances.Value
            selected_tools = @($toolList.CheckedItems | ForEach-Object { [string]$_ })
            launch_order = @($orderList.Items | ForEach-Object { [string]$_ })
            obs_scene = [string]$obsSceneBox.Text
            obs_scene_collection = [string]$obsCollectionBox.Text
            skip_intro_videos = [bool]$skipIntroCb.Checked
        }
        try { Save-RaxxlaGuiSettings $viewValues } catch { Log ('WARNING: could not save GUI settings: ' + $_.Exception.Message) }
    })
    [void]$form.ShowDialog()
    $form.Dispose()
}

if ($Gui) {
    while ($true) {
        Show-RaxxlaGui
        if ($script:GuiResult -eq 'cancel') { return }
        if ($script:GuiResult -eq 'accounts') { Show-RaxxlaAccountsForm; $config = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json; continue }
        if ($script:GuiResult -eq 'tools') { Show-RaxxlaToolsForm; $config = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json; continue }
        break
    }
    $Account = [string]$config.settings.last_account
    $Mode = [string]$config.settings.last_mode
    $Instances = [int]$config.settings.last_instances
    $Tools = @($config.settings.selected_tools | ForEach-Object { [string]$_ })
} else {
    if (-not $Account) { $Account = [string]$config.settings.last_account }
    if (-not $Tools.Count) { $Tools = @($config.settings.selected_tools | ForEach-Object { [string]$_ }) }
}

Log 'BEGIN Raxxla Launcher'
$running = @(Get-Process EliteDangerous64, EDLaunch, MinEdLauncher -ErrorAction SilentlyContinue)
if ($running.Count) { Say 'Elite is already running. Close it, then launch again.' -Alert; return }

$preferred = @($config.accounts | Where-Object { $_.name -eq $Account } | Select-Object -First 1)
if (-not $preferred.Count) { $preferred = @($config.accounts | Select-Object -First 1) }
$ordered = New-Object System.Collections.Generic.List[object]
$ordered.Add($preferred[0])
foreach ($n in @($config.settings.launch_order | ForEach-Object { [string]$_ })) {
    $m = @($config.accounts | Where-Object { $_.name -eq $n } | Select-Object -First 1)
    if ($m.Count -and -not ($ordered | Where-Object { $_.name -eq $m[0].name })) { $ordered.Add($m[0]) }
}
foreach ($a in @($config.accounts)) { if (-not ($ordered | Where-Object { $_.name -eq $a.name })) { $ordered.Add($a) } }

$targets = @()
foreach ($a in $ordered) {
    if ($targets.Count -ge $Instances) { break }
    if (Test-RaxxlaLaunchTarget $a) { $targets += $a } else { Log ('Skipping "' + [string]$a.name + '": launcher missing: ' + [string]$a.launcher) }
}
if (-not $targets.Count) { Say 'No valid launcher found. Open ACCOUNTS and set the Launcher path.' -Alert; return }
if ($targets.Count -lt $Instances) { Log ('WARNING: requested ' + $Instances + ' copies, only ' + $targets.Count + ' valid target(s).') }

if ($DetectOnly) {
    Say ('Detect only. Would launch: ' + (($targets | ForEach-Object { [string]$_.name }) -join ', ') + '. Nothing changed.')
    return
}

Set-RaxxlaIntroVideosSkip -Enable ([bool]$config.settings.skip_intro_videos) -GameDir $gameDir

if (-not (Test-Path -LiteralPath (Join-Path $base 'config.json')) -or -not (Test-Path -LiteralPath (Join-Path $base 'state.json'))) {
    Say 'Setup has not been completed for bindings. Run Setup-Raxxla.ps1.' -Alert
    return
}
Log ('Switching bindings to controller=' + $Mode + ' (EliteLaunch.ps1)')
$global:LASTEXITCODE = 0
try {
    & $eliteLaunch -PrepareOnly -Controller $Mode 2>&1 | ForEach-Object { Log ([string]$_) }
} catch { Say ('Bind setup failed; game not launched: ' + $_.Exception.Message) -Alert; return }
if ([int]$global:LASTEXITCODE -ne 0) { Say 'Bind setup failed; game not launched. See logs.' -Alert; return }

try { Repair-RaxxlaCompanions -SelectedTools $Tools } catch { Log ('WARNING: companion health check failed: ' + $_.Exception.Message) }

foreach ($t in $targets) {
    Start-RaxxlaTarget $t
    Start-Sleep -Seconds 2
}
Start-RaxxlaTools -SelectedTools $Tools
if ($script:CompanionPids.Count) {
    $watcher = Join-Path $base 'CloseCompanionsWhenEliteExits.ps1'
    $psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    Start-Process -FilePath $psExe -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-File',('"' + $watcher + '"'),'-Pids',($script:CompanionPids -join ',')) -WindowStyle Hidden | Out-Null
    Log ('Companion close watcher started for pids ' + ($script:CompanionPids -join ','))
}
Say 'Launched.'
Log 'DONE'

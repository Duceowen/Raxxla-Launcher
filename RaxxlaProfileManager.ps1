# EDMC profile snapshots for Raxxla Launcher.
# Dot-source this file, then call Save-RaxxlaProfile / Switch-RaxxlaProfile / Restore-RaxxlaProfile.

function Copy-RaxxlaState([string]$fromRoot, [string]$toRoot, [object]$config) {
    if (-not (Test-Path -LiteralPath $toRoot)) {
        [IO.Directory]::CreateDirectory($toRoot) | Out-Null
    }
    foreach ($name in @($config.settings.edmc_files)) {
        $src = Join-Path $fromRoot $name
        if (Test-Path -LiteralPath $src) {
            Copy-Item -LiteralPath $src -Destination (Join-Path $toRoot $name) -Force
        }
    }
    foreach ($name in @($config.settings.edmc_dirs)) {
        $src = Join-Path $fromRoot $name
        if (Test-Path -LiteralPath $src) {
            $dst = Join-Path $toRoot $name
            if (-not (Test-Path -LiteralPath $dst)) { [IO.Directory]::CreateDirectory($dst) | Out-Null }
            Copy-Item -Path (Join-Path $src '*') -Destination $dst -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

function Save-RaxxlaProfile([string]$profilePath, [object]$config) {
    $live = [string]$config.settings.edmc_root
    Copy-RaxxlaState $live $profilePath $config
    return $profilePath
}

function Initialize-RaxxlaProfiles([object]$config) {
    foreach ($account in @($config.accounts)) {
        $profile = [string]$account.edmc_profile
        if ($profile -and -not (Test-Path -LiteralPath $profile)) {
            Save-RaxxlaProfile $profile $config
        }
    }
}

function Set-RaxxlaJournalDir([string]$liveRoot, [string]$journalDir) {
    if (-not $journalDir) { return }
    $path = Join-Path $liveRoot 'config.toml'
    if (-not (Test-Path -LiteralPath $path)) { return }
    $text = [IO.File]::ReadAllText($path)
    $escaped = $journalDir.Replace('\', '\\').Replace('"', '\"')
    $pattern = '(?m)^journaldir\s*=\s*"[^"]*"\s*$'
    if ($text -match $pattern) {
        $text = [regex]::Replace($text, $pattern, ('journaldir = "' + $escaped + '"'), 1)
    } else {
        if (-not $text.EndsWith("`n")) { $text += "`n" }
        $text += 'journaldir = "' + $escaped + '"' + "`n"
    }
    [IO.File]::WriteAllText($path, $text, (New-Object Text.UTF8Encoding $false))
}

function Switch-RaxxlaProfile([string]$profilePath, [object]$config, [string]$journalDir) {
    $live = [string]$config.settings.edmc_root
    $backup = Join-Path $env:LOCALAPPDATA ('EliteLaunch\logs\raxxla-main-backup-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
    Copy-RaxxlaState $live $backup $config

    if ($profilePath -and (Test-Path -LiteralPath $profilePath)) {
        Copy-RaxxlaState $profilePath $live $config
        Set-RaxxlaJournalDir $live $journalDir
    }
    return [pscustomobject]@{ MainBackup = $backup; Profile = $profilePath }
}

function Restore-RaxxlaProfile([string]$profilePath, [string]$mainBackup, [object]$config) {
    $live = [string]$config.settings.edmc_root
    if ($profilePath -and (Test-Path -LiteralPath $profilePath)) {
        Copy-RaxxlaState $live $profilePath $config
    }
    if ($mainBackup -and (Test-Path -LiteralPath $mainBackup)) {
        Copy-RaxxlaState $mainBackup $live $config
    }
}

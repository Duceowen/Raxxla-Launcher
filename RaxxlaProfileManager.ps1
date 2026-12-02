# EDMC profile snapshots for Raxxla Launcher.
# Dot-source this file, then call Save-RaxxlaProfile / Switch-RaxxlaProfile / Restore-RaxxlaProfile.

function Get-RaxxlaTomlArray([string]$text, [string]$key) {
    $m = [regex]::Match($text, '(?ms)^' + [regex]::Escape($key) + '\s*=\s*\[(?<body>.*?)\]\s*$')
    if (-not $m.Success) { return $null }
    return $m.Value
}

function Set-RaxxlaTomlArray([string]$text, [string]$key, [string]$arrayBlock) {
    if (-not $arrayBlock) { return $text }
    $pattern = '(?ms)^' + [regex]::Escape($key) + '\s*=\s*\[.*?\]\s*$'
    if ($text -match $pattern) { return [regex]::Replace($text, $pattern, $arrayBlock, 1) }
    if (-not $text.EndsWith("`n")) { $text += "`n" }
    return $text + $arrayBlock + "`n"
}

function Preserve-RaxxlaEdmcAuth([string]$sourceConfig, [string]$targetConfig) {
    # Preserve live CAPI auth state when swapping/restoring profile snapshots.
    # fdev_apikeys/cmdrs are parallel arrays; restoring a stale snapshot can
    # reintroduce 401 refresh loops or mismatched commander mapping.
    if (-not (Test-Path -LiteralPath $sourceConfig) -or -not (Test-Path -LiteralPath $targetConfig)) { return }
    $src = [IO.File]::ReadAllText($sourceConfig)
    $dst = [IO.File]::ReadAllText($targetConfig)
    $srcCmdrs = Get-RaxxlaTomlArray $src 'cmdrs'
    $srcKeys = Get-RaxxlaTomlArray $src 'fdev_apikeys'
    if (-not $srcCmdrs -or -not $srcKeys) { return }
    $dst2 = Set-RaxxlaTomlArray $dst 'cmdrs' $srcCmdrs
    $dst2 = Set-RaxxlaTomlArray $dst2 'fdev_apikeys' $srcKeys
    if ($dst2 -ne $dst) { [IO.File]::WriteAllText($targetConfig, $dst2, (New-Object Text.UTF8Encoding $false)) }
}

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
    $liveConfig = Join-Path $live 'config.toml'
    $backup = Join-Path $env:LOCALAPPDATA ('EliteLaunch\logs\raxxla-main-backup-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
    Copy-RaxxlaState $live $backup $config

    if ($profilePath -and (Test-Path -LiteralPath $profilePath)) {
        Copy-RaxxlaState $profilePath $live $config
        Preserve-RaxxlaEdmcAuth $liveConfig $liveConfig # no-op
        Preserve-RaxxlaEdmcAuth (Join-Path $backup 'config.toml') $liveConfig
        Set-RaxxlaJournalDir $live $journalDir
    }
    return [pscustomobject]@{ MainBackup = $backup; Profile = $profilePath }
}

function Restore-RaxxlaProfile([string]$profilePath, [string]$mainBackup, [object]$config) {
    $live = [string]$config.settings.edmc_root
    $liveConfig = Join-Path $live 'config.toml'
    $liveAuthBackup = Join-Path $env:TEMP ('raxxla-edmc-auth-' + [guid]::NewGuid().ToString('N') + '.toml')
    if (Test-Path -LiteralPath $liveConfig) { Copy-Item -LiteralPath $liveConfig -Destination $liveAuthBackup -Force }
    try {
        if ($profilePath -and (Test-Path -LiteralPath $profilePath)) {
            Copy-RaxxlaState $live $profilePath $config
        }
        if ($mainBackup -and (Test-Path -LiteralPath $mainBackup)) {
            Copy-RaxxlaState $mainBackup $live $config
            # Preserve fresh CAPI tokens from the session that just ran, rather than
            # overwriting them with an older backup snapshot.
            if (Test-Path -LiteralPath $liveAuthBackup) { Preserve-RaxxlaEdmcAuth $liveAuthBackup $liveConfig }
            Preserve-RaxxlaEdmcAuth (Join-Path $profilePath 'config.toml') $liveConfig
        }
    } finally {
        Remove-Item -LiteralPath $liveAuthBackup -Force -ErrorAction SilentlyContinue
    }
}

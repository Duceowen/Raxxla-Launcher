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


function Get-RaxxlaEdmcSandboxLocalAppData([object]$account, [object]$config) {
    $name = [string]$account.name
    if (-not $name) { $name = 'default' }
    $safe = ($name -replace '[^a-zA-Z0-9._-]', '_')
    $base = Join-Path $env:LOCALAPPDATA 'Raxxla-Full\edmc-sandboxes'
    return (Join-Path $base $safe)
}

function Ensure-RaxxlaEdmcSandbox([object]$account, [object]$config) {
    # Per-account EDMC data sandbox: isolates plugins/config/db so one profile
    # cannot poison another account or the main EDMC data dir.
    $sandboxLocal = Get-RaxxlaEdmcSandboxLocalAppData $account $config
    $sandboxEdmc = Join-Path $sandboxLocal 'EDMarketConnector'
    [IO.Directory]::CreateDirectory($sandboxEdmc) | Out-Null
    $profile = [string]$account.edmc_profile
    $live = [string]$config.settings.edmc_root
    $seedMarker = Join-Path $sandboxEdmc '.raxxla-seeded'
    if (-not (Test-Path -LiteralPath $seedMarker)) {
        if ($profile -and (Test-Path -LiteralPath $profile)) {
            Copy-RaxxlaState $profile $sandboxEdmc $config
        } elseif ($live -and (Test-Path -LiteralPath $live)) {
            # Seed from live once; auth is cleared below to avoid cross-account mismatch.
            Copy-RaxxlaState $live $sandboxEdmc $config
        }
        # Fresh seed: clear CAPI auth to prevent cross-account "customer id doesn't match".
        # User logs in once; watcher saves sandbox->profile and auth persists thereafter.
        $sandboxCfg = Join-Path $sandboxEdmc 'config.toml'
        if (Test-Path -LiteralPath $sandboxCfg) {
            $t = [IO.File]::ReadAllText($sandboxCfg)
            $t2 = Set-RaxxlaTomlArray $t 'cmdrs' 'cmdrs = []'
            $t2 = Set-RaxxlaTomlArray $t2 'fdev_apikeys' 'fdev_apikeys = []'
            if ($t2 -ne $t) { [IO.File]::WriteAllText($sandboxCfg, $t2, (New-Object Text.UTF8Encoding $false)) }
        }
        [IO.File]::WriteAllText($seedMarker, (Get-Date -Format 'o'), (New-Object Text.UTF8Encoding $false))
    }
    # Seeded sandbox is the live runtime - do not overwrite it from profile on every launch,
    # or EDMC CAPI auth/runtime state is lost. Watcher saves sandbox->profile on exit.
    $journal = [string]$account.journal_dir
    if ($journal) { Set-RaxxlaJournalDir $sandboxEdmc $journal }
    # Do not copy auth from main live EDMC into per-account sandboxes.
    # Main live may belong to a different commander; copying it can cause
    # "customer id doesn't match". Sandbox/profile auth is authoritative.
    return [pscustomobject]@{ SandboxLocalAppData = $sandboxLocal; SandboxEdmcRoot = $sandboxEdmc }
}

function Save-RaxxlaProfileFromSandbox([object]$account, [object]$config) {
    $sandboxLocal = Get-RaxxlaEdmcSandboxLocalAppData $account $config
    $sandboxEdmc = Join-Path $sandboxLocal 'EDMarketConnector'
    $profile = [string]$account.edmc_profile
    if ($profile -and (Test-Path -LiteralPath $sandboxEdmc)) {
        Copy-RaxxlaState $sandboxEdmc $profile $config
    }
    return $profile
}

function Reset-RaxxlaEdmcSandbox([object]$account, [object]$config) {
    $sandboxLocal = Get-RaxxlaEdmcSandboxLocalAppData $account $config
    $base = Join-Path $env:LOCALAPPDATA 'Raxxla-Full\edmc-sandboxes'
    # Safety: only delete inside the expected sandbox root
    $fullBase = [IO.Path]::GetFullPath($base)
    $fullTarget = [IO.Path]::GetFullPath($sandboxLocal)
    if (-not $fullTarget.StartsWith($fullBase, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "Refusing to reset sandbox outside $fullBase"
    }
    if (Test-Path -LiteralPath $fullTarget) {
        Remove-Item -LiteralPath $fullTarget -Recurse -Force
    }
    return $fullTarget
}

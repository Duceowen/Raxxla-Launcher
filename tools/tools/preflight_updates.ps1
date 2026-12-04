[CmdletBinding()]
param(
    [string[]]$PluginRoots = @(),
    [string]$ConfigPath = (Join-Path $env:LOCALAPPDATA 'Raxxla-Full\RaxxlaConfig.json'),
    [string[]]$Only = @(),
    [string]$EdupExe = (Join-Path $env:LOCALAPPDATA 'EDUP\launcher\ed-up-launcher.exe'),
    [string]$MinEdExe = 'D:\SteamLibrary\steamapps\common\Elite Dangerous\MinEdLauncher.exe',
    [switch]$SkipEdup,
    [switch]$SkipPlugins,
    [switch]$ApplyUpdates,
    [switch]$Quiet
)

$ErrorActionPreference = 'Continue'
$appRoot = Split-Path -Parent $PSScriptRoot
$logDir = Join-Path $appRoot 'logs'
[IO.Directory]::CreateDirectory($logDir) | Out-Null
$log = Join-Path $logDir ('preflight-updates-' + (Get-Date -Format 'yyyyMMdd') + '.log')
function Log([string]$s) {
    $line = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + ' ' + $s
    Add-Content -LiteralPath $log -Value $line
    if (-not $Quiet) { Write-Host $line }
}

$headers = @{ 'User-Agent' = 'Raxxla-EDMC-Updater' }
$token = $env:GITHUB_TOKEN
if ($token) { $headers.Authorization = 'Bearer ' + $token }

function Should-Check([string]$Name) { if (-not $Only.Count) { return $true }; return ($Only -contains $Name) }

function Normalize-Version([string]$v) {
    if (-not $v) { return '' }
    $m = [regex]::Match([string]$v, '(\d+\.\d+(?:\.\d+)*)')
    if ($m.Success) { return $m.Groups[1].Value }
    return (($v -replace '^v', '') -replace '\+.*$', '').Trim()
}

function Get-LatestRelease([string]$ownerRepo) {
    try {
        $r = Invoke-RestMethod -Uri ('https://api.github.com/repos/' + $ownerRepo + '/releases/latest') -Headers $headers -TimeoutSec 20
        $assets = @($r.assets | Where-Object { $_.state -eq 'uploaded' -and $_.name -match '\.(zip|exe|msi)$' })
        $asset = @($assets | Where-Object { $_.digest -match '^sha256:' } | Select-Object -First 1)
        if (-not $asset.Count) { $asset = @($assets | Select-Object -First 1) }
        $digest = if ($asset.Count) { ([string]$asset[0].digest -replace '^sha256:', '').ToUpperInvariant() } else { '' }
        return [pscustomobject]@{
            Tag = [string]$r.tag_name
            Zip = if ($asset.Count) { [string]$asset[0].browser_download_url } else { '' }
            AssetName = if ($asset.Count) { [string]$asset[0].name } else { '' }
            Digest = $digest
            HasDigest = ($digest.Length -eq 64)
            Error = ''
        }
    } catch {
        return [pscustomobject]@{ Tag = ''; Zip = ''; AssetName = ''; Digest = ''; HasDigest = $false; Error = $_.Exception.Message }
    }
}

function Get-LocalPluginVersion([string]$dir) {
    $versionFile = Join-Path $dir 'version.txt'
    if (Test-Path -LiteralPath $versionFile) { return (Get-Content -LiteralPath $versionFile -TotalCount 1).Trim() }
    foreach ($name in @('plugin_info.json', 'package.json')) {
        $p = Join-Path $dir $name
        if (Test-Path -LiteralPath $p) {
            try { $j = Get-Content -LiteralPath $p -Raw | ConvertFrom-Json; if ($j.version) { return [string]$j.version } } catch {}
        }
    }
    $pattern = '(__version__|plugin_version)\s*=\s*["'']([^"'']+)["'']'
    $files = Get-ChildItem -LiteralPath $dir -Filter '*.py' -Recurse -File -ErrorAction SilentlyContinue | Select-Object -First 40
    foreach ($f in $files) {
        $m = Select-String -LiteralPath $f.FullName -Pattern $pattern -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($m -and $m.Matches.Count -and $m.Matches[0].Groups.Count -ge 3) { return $m.Matches[0].Groups[2].Value }
    }
    return ''
}

function Detect-Repo([string]$dir) {
    $mapFile = Join-Path $dir 'plugin-map.json'
    $parentMap = Join-Path (Split-Path -Parent $dir) 'plugin-map.json'
    foreach ($mf in @($mapFile, $parentMap)) {
        if (Test-Path -LiteralPath $mf) {
            try {
                $j = Get-Content -LiteralPath $mf -Raw | ConvertFrom-Json
                $map = if ($j.PSObject.Properties.Name -contains 'plugin_map') { $j.plugin_map } else { $j }
                $key = Split-Path -Leaf $dir
                if ($map.PSObject.Properties.Name -contains $key) {
                    $v = [string]$map.$key
                    if ($v -match 'github\.com[:/]([^/]+)/([^/\.]+)') { return ($Matches[1] + '/' + $Matches[2]) }
                    if ($v -match '^[^/\s]+/[^/\s]+$') { return $v }
                }
            } catch {}
        }
    }
    $repoTxt = Join-Path $dir 'repo.txt'
    if (Test-Path -LiteralPath $repoTxt) {
        $t = (Get-Content -LiteralPath $repoTxt -TotalCount 5 -ErrorAction SilentlyContinue) -join ' '
        if ($t -match 'github\.com[:/]([^/]+)/([^/\.]+)') { return ($Matches[1] + '/' + $Matches[2]) }
        if ($t -match '([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)') { return $Matches[0] }
    }
    $files = Get-ChildItem -LiteralPath $dir -Filter '*.py' -Recurse -File -ErrorAction SilentlyContinue | Select-Object -First 40
    foreach ($f in $files) {
        $m = Select-String -LiteralPath $f.FullName -Pattern 'github\.com[:/]([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)' -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($m -and $m.Matches.Count) { return ($m.Matches[0].Groups[1].Value + '/' + $m.Matches[0].Groups[2].Value) }
    }
    return ''
}

Log 'BEGIN preflight update check'
$updates = @()

if (-not $SkipEdup -and (Should-Check 'ED-UP') -and (Test-Path -LiteralPath $EdupExe)) {
    try {
        $out = (& $EdupExe --channel rc --check-update 2>&1 | Out-String).Trim()
        Log ('ED-UP: ' + ($out -replace "`r?`n", ' | '))
        if ($out -match 'update available' -or $out -match 'up to date' -eq $false) { $updates += 'ED-UP' }
    } catch { Log ('ED-UP check failed: ' + $_.Exception.Message) }
}

if (-not $SkipPlugins -and (Should-Check 'EDMC plugins')) {
    if (-not $PluginRoots.Count) { $PluginRoots = @((Join-Path $env:LOCALAPPDATA 'EDMarketConnector\plugins')) }
    foreach ($root in $PluginRoots) {
        if (-not (Test-Path -LiteralPath $root)) { continue }
        Log ('Scanning plugins: ' + $root)
        foreach ($dir in @(Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue)) {
            $repo = Detect-Repo $dir.FullName
            if (-not $repo) { Log ('  ' + $dir.Name + ': no repo found; skipped'); continue }
            $latest = Get-LatestRelease $repo
            if ($latest.Error) { Log ('  ' + $dir.Name + ': GitHub error: ' + $latest.Error); continue }
            $local = Get-LocalPluginVersion $dir.FullName
            $remote = Normalize-Version $latest.Tag
            $localNorm = Normalize-Version $local
            $hashNote = if ($latest.HasDigest) { 'SHA256 available' } else { 'NO SHA256 - check only' }
            if ($localNorm -and $localNorm -eq $remote) {
                Log ('  ' + $dir.Name + ': up to date (' + $remote + ')')
            } elseif (-not $localNorm -or $localNorm -notmatch '\d') {
                Log ('  ' + $dir.Name + ': latest ' + $remote + ' (local version unknown; ' + $hashNote + ')')
                $updates += ($dir.Name + ' [' + $root + ']')
            } else {
                Log ('  ' + $dir.Name + ': ' + $localNorm + ' -> ' + $remote + ' (' + $hashNote + ')')
                $updates += ($dir.Name + ' [' + $root + ']')
            }
        }
    }
}

if ((Should-Check 'Companion apps') -and (Test-Path -LiteralPath $MinEdExe)) {
    try {
        $local = (Get-Item -LiteralPath $MinEdExe).VersionInfo.ProductVersion
        $latest = Get-LatestRelease 'rfvgyhn/min-ed-launcher'
        if ($latest.Tag) {
            $remote = Normalize-Version $latest.Tag
            $localNorm = Normalize-Version $local
            if ($remote -and $localNorm -and $remote -ne $localNorm) { Log ('MinEdLauncher: ' + $local + ' -> ' + $remote); $updates += 'MinEdLauncher' } else { Log ('MinEdLauncher: up to date (' + $local + ')') }
        }
    } catch { Log ('MinEdLauncher check failed: ' + $_.Exception.Message) }
}

$edhmUiUpdater = Join-Path $appRoot 'Update-EDHMUI.ps1'
if ((Should-Check 'EDHM UI') -and (Test-Path -LiteralPath $edhmUiUpdater)) {
    try {
        $edhmUiLog = Join-Path $logDir ('edhm-ui-update-' + (Get-Date -Format 'yyyyMMdd') + '.log')
        $beforeCount = if (Test-Path -LiteralPath $edhmUiLog) { @(Get-Content -LiteralPath $edhmUiLog).Count } else { 0 }
        if ($ApplyUpdates) { & $edhmUiUpdater -Apply } else { & $edhmUiUpdater }
        $newLines = if (Test-Path -LiteralPath $edhmUiLog) { @(Get-Content -LiteralPath $edhmUiLog | Select-Object -Skip $beforeCount) } else { @() }
        if ($newLines -match 'UPDATE_AVAILABLE=') {
            $tagLine = @($newLines | Where-Object { $_ -match 'UPDATE_AVAILABLE=' } | Select-Object -Last 1)[0]
            $tag = ($tagLine -split 'UPDATE_AVAILABLE=', 2)[1]
            Log ('EDHM UI: update available ' + $tag)
            $updates += 'EDHM UI'
        } else {
            Log 'EDHM UI: up to date'
        }
    } catch { Log ('EDHM UI check failed: ' + $_.Exception.Message) }
}

$edhmUpdater = Join-Path $appRoot 'Update-EDHM2DMigoto.ps1'
if ((Should-Check 'EDHM 2DMigoto') -and (Test-Path -LiteralPath $edhmUpdater)) {
    try {
        $edhmLog = Join-Path $logDir ('edhm2dmigoto-update-' + (Get-Date -Format 'yyyyMMdd') + '.log')
        $beforeCount = if (Test-Path -LiteralPath $edhmLog) { @(Get-Content -LiteralPath $edhmLog).Count } else { 0 }
        if ($ApplyUpdates) { & $edhmUpdater -Apply } else { & $edhmUpdater }
        $newLines = if (Test-Path -LiteralPath $edhmLog) { @(Get-Content -LiteralPath $edhmLog | Select-Object -Skip $beforeCount) } else { @() }
        if ($newLines -match 'UPDATE_AVAILABLE=') {
            $tagLine = @($newLines | Where-Object { $_ -match 'UPDATE_AVAILABLE=' } | Select-Object -Last 1)[0]
            $tag = ($tagLine -split 'UPDATE_AVAILABLE=', 2)[1]
            Log ('EDHM_2DMigoto: update available ' + $tag)
            $updates += 'EDHM_2DMigoto'
        } else {
            Log 'EDHM_2DMigoto: up to date'
        }
    } catch { Log ('EDHM_2DMigoto check failed: ' + $_.Exception.Message) }
}

if ((Should-Check 'Companion apps') -and (Test-Path -LiteralPath $ConfigPath)) {
    try {
        $cfg = Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json
        foreach ($tool in @($cfg.tools)) {
            $repo = [string]$tool.repo
            $path = [string]$tool.path
            if (-not $repo -or -not $path) { continue }
            if ($tool.name -in @('EDMC','EDHM','EDHM 2DMigoto')) { continue }
            if ($path -like 'shell:*' -or -not (Test-Path -LiteralPath $path)) { continue }
            $latest = Get-LatestRelease $repo
            if ($latest.Error -or -not $latest.Tag) { continue }
            $local = (Get-Item -LiteralPath $path).VersionInfo.ProductVersion
            $remote = Normalize-Version $latest.Tag
            $localNorm = Normalize-Version $local
            $hashNote = if ($latest.HasDigest) { 'SHA256 available' } else { 'NO SHA256 - check only' }
            if ($remote -and $localNorm -and $remote -ne $localNorm) {
                Log ($tool.name + ': ' + $local + ' -> ' + $remote + ' (' + $hashNote + ')')
                $updates += ($tool.name + ' [' + $latest.Zip + ']')
            } else {
                Log ($tool.name + ': up to date (' + $local + ')')
            }
        }
    } catch { Log ('Companion app check failed: ' + $_.Exception.Message) }
}

$status = [pscustomobject]@{
    Checked = (Get-Date -Format 'o')
    Updates = $updates
    Count = $updates.Count
}
$status | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $logDir 'update-status.json') -Encoding UTF8
if ($updates.Count) { Log ('UPDATE SUMMARY: ' + ($updates -join '; ')) } else { Log 'UPDATE SUMMARY: everything up to date' }
Log 'DONE'

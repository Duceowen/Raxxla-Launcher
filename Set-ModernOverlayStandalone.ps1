# Shared helper: set EDMC Modern Overlay standalone_mode for the upcoming session.
# Standalone mode makes the overlay a normal Windows window so a VR overlay tool can pin it.
# The plugin reads this at overlay-client start; it does not watch the files for later changes.
# Dot-source this file, then call: Set-ModernOverlayStandalone -Enabled $false -Logger { param($s) Log $s }
# The callback parameter is named -Logger, not -Log. A parameter named $Log shadows the
# caller's $log file path (PowerShell is case-insensitive) and breaks Add-Content -LiteralPath.

function Set-ModernOverlayStandalone {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][bool]$Enabled,
        [scriptblock]$Logger
    )
    function Write-StandaloneLog([string]$s){ if($Logger){ & $Logger $s } }
    $token = if($Enabled){ 'true' } else { 'false' }
    $jsonPath = Join-Path $env:LOCALAPPDATA 'EDMarketConnector\plugins\ModernOverlay\overlay_settings.json'
    $tomlPath = Join-Path $env:LOCALAPPDATA 'EDMarketConnector\config.toml'
    $utf8enc = New-Object Text.UTF8Encoding $false
    try{
        if(-not (Test-Path -LiteralPath $jsonPath)){ throw 'overlay_settings.json not found' }
        $raw = [IO.File]::ReadAllText($jsonPath)
        $jsonPattern = '("standalone_mode"\s*:\s*)(true|false)'
        if($raw -notmatch $jsonPattern){ throw 'standalone_mode key not found in overlay_settings.json' }
        $new = [regex]::Replace($raw, $jsonPattern, ('${1}'+$token), 1)
        if($new -ne $raw){ [IO.File]::WriteAllText($jsonPath, $new, $utf8enc) }

        if(Test-Path -LiteralPath $tomlPath){
            $toml = [IO.File]::ReadAllText($tomlPath)
            $eol = if($toml.Contains("`r`n")){ "`r`n" } else { "`n" }
            $tomlPattern = '(?m)^("?edmc_modern_overlay\.standalone_mode"?\s*=\s*)(true|false)[ \t]*$'
            if($toml -match $tomlPattern){
                $tomlNew = [regex]::Replace($toml, $tomlPattern, ('${1}'+$token))
            } else {
                $tomlNew = $toml
                if(-not $tomlNew.EndsWith($eol)){ $tomlNew += $eol }
                $tomlNew += ('"edmc_modern_overlay.standalone_mode" = '+$token+$eol)
            }
            if($tomlNew -ne $toml){ [IO.File]::WriteAllText($tomlPath, $tomlNew, $utf8enc) }
        }

        $edmc = [bool](Get-Process EDMarketConnector -ErrorAction SilentlyContinue)
        if($edmc){
            Write-StandaloneLog ('Modern Overlay standalone_mode written as '+$token+', but EDMC is already running. The plugin only reads this at overlay start, so the mode will apply the next time EDMC starts. Not restarting EDMC.')
        } else {
            Write-StandaloneLog ('Set Modern Overlay standalone_mode to '+$token+'.')
        }
    } catch {
        Write-StandaloneLog ('WARNING: could not set Modern Overlay standalone_mode: '+$_.Exception.Message)
        throw
    }
}

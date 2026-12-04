[CmdletBinding()]
param([int]$DurationSeconds = 0)

$ErrorActionPreference = 'SilentlyContinue'
$src = @'
using System;
using System.Runtime.InteropServices;
public static class KeyState {
    [DllImport("user32.dll")] public static extern short GetAsyncKeyState(int vKey);
    public static bool Down(int vKey) { return ((int)GetAsyncKeyState(vKey) & 0x8000) != 0; }
}
'@
Add-Type -TypeDefinition $src

$utilities = 'C:\Program Files\OpenKneeboard\utilities'
$nextExe = Join-Path $utilities 'OpenKneeboard-RemoteControl-NEXT_TAB.exe'
$prevExe = Join-Path $utilities 'OpenKneeboard-RemoteControl-PREVIOUS_TAB.exe'
$logDir = Join-Path $env:LOCALAPPDATA 'EliteLaunch\logs'
[IO.Directory]::CreateDirectory($logDir) | Out-Null
$log = Join-Path $logDir ('okb-keycycle-' + (Get-Date -Format 'yyyyMMdd') + '.log')
function Log([string]$s) { Add-Content -LiteralPath $log -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + ' ' + $s) }

Log "START next=VK_OEM_7 (apostrophe) previous=VK_V (v)"
$nextDown = $false
$prevDown = $false
$deadline = if ($DurationSeconds -gt 0) { (Get-Date).AddSeconds($DurationSeconds) } else { [datetime]::MaxValue }

while ((Get-Date) -lt $deadline) {
    $nextNow = [KeyState]::Down(0xDE)
    $prevNow = [KeyState]::Down(0x56)
    if ($nextNow -and -not $nextDown) {
        if (Test-Path -LiteralPath $nextExe) { Start-Process -FilePath $nextExe -WindowStyle Hidden | Out-Null }
        Log 'NEXT_TAB'
    }
    if ($prevNow -and -not $prevDown) {
        if (Test-Path -LiteralPath $prevExe) { Start-Process -FilePath $prevExe -WindowStyle Hidden | Out-Null }
        Log 'PREVIOUS_TAB'
    }
    $nextDown = $nextNow
    $prevDown = $prevNow
    Start-Sleep -Milliseconds 40
}
Log 'END'

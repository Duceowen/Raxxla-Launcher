[CmdletBinding()]
param(
    [switch]$Learn,
    [ValidateRange(5,120)][int]$DurationSeconds = 30,
    [int]$NextDevice = -1,
    [int]$NextButton = -1,
    [int]$PrevDevice = -1,
    [int]$PrevButton = -1
)

$ErrorActionPreference = 'SilentlyContinue'
$src = @'
using System;
using System.Runtime.InteropServices;
public static class JoyApi {
    [StructLayout(LayoutKind.Sequential)]
    public struct JOYINFOEX {
        public int dwSize;
        public int dwFlags;
        public int dwXpos;
        public int dwYpos;
        public int dwZpos;
        public int dwRpos;
        public int dwUpos;
        public int dwVpos;
        public int dwButtons;
        public int dwButtonNumber;
        public int dwPOV;
        public int dwReserved1;
        public int dwReserved2;
    }
    [DllImport("winmm.dll")] public static extern uint joyGetNumDevs();
    [DllImport("winmm.dll")] public static extern int joyGetPosEx(uint uJoyID, ref JOYINFOEX pji);
    public static int[] Buttons(uint dev) {
        var ji = new JOYINFOEX();
        ji.dwSize = Marshal.SizeOf(typeof(JOYINFOEX));
        ji.dwFlags = 0x80;
        if (joyGetPosEx(dev, ref ji) != 0) { return null; }
        var result = new int[32];
        for (int b = 0; b < 32; b++) { result[b] = (ji.dwButtons & (1 << b)) != 0 ? 1 : 0; }
        return result;
    }
}
'@
Add-Type -TypeDefinition $src

$okbDir = 'C:\Program Files\OpenKneeboard\utilities'
$nextExe = Join-Path $okbDir 'OpenKneeboard-RemoteControl-NEXT_TAB.exe'
$prevExe = Join-Path $okbDir 'OpenKneeboard-RemoteControl-PREVIOUS_TAB.exe'
$logDir = Join-Path $env:LOCALAPPDATA 'EliteLaunch\logs'
[IO.Directory]::CreateDirectory($logDir) | Out-Null
$log = Join-Path $logDir ('okb-hotas-' + (Get-Date -Format 'yyyyMMdd') + '.log')
function Log([string]$s) { Add-Content -LiteralPath $log -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + ' ' + $s) }

$count = [int][JoyApi]::joyGetNumDevs()
Log ('START mode=' + $(if ($Learn) { 'LEARN' } else { 'BIND' }) + ' joysticks=' + $count)
$prev = @{}
for ($d = 0; $d -lt $count; $d++) { $prev[$d] = @(0) * 32 }
$deadline = (Get-Date).AddSeconds($DurationSeconds)

while ((Get-Date) -lt $deadline) {
    for ($d = 0; $d -lt $count; $d++) {
        $buttons = [JoyApi]::Buttons([uint32]$d)
        if ($null -eq $buttons) { continue }
        for ($b = 0; $b -lt 32; $b++) {
            if ($buttons[$b] -eq 1 -and $prev[$d][$b] -eq 0) {
                $buttonNumber = $b + 1
                Log ('PRESS device=' + $d + ' button=' + $buttonNumber)
                if (-not $Learn) {
                    if ($d -eq $NextDevice -and $buttonNumber -eq $NextButton -and (Test-Path $nextExe)) { Start-Process -FilePath $nextExe -WindowStyle Hidden | Out-Null }
                    if ($d -eq $PrevDevice -and $buttonNumber -eq $PrevButton -and (Test-Path $prevExe)) { Start-Process -FilePath $prevExe -WindowStyle Hidden | Out-Null }
                }
            }
        }
        $prev[$d] = $buttons
    }
    Start-Sleep -Milliseconds 40
}
Log 'END'

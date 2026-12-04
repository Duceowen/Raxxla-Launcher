$ErrorActionPreference = 'SilentlyContinue'
# HWiNFO's free version shows a welcome dialog on each fresh elevated launch.
# Press Enter on it so sensors (and shared memory) start without user clicks.
$deadline = (Get-Date).AddSeconds(40)
while ((Get-Date) -lt $deadline) {
    $proc = Get-Process HWiNFO64 -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($proc -and $proc.MainWindowHandle -ne [IntPtr]::Zero) {
        $ws = New-Object -ComObject WScript.Shell
        if ($ws.AppActivate($proc.Id)) {
            Start-Sleep -Milliseconds 600
            $ws.SendKeys('{ENTER}')
            Start-Sleep -Seconds 3
            break
        }
    }
    Start-Sleep -Seconds 1
}

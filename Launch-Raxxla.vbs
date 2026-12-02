Option Explicit
Dim sh, fso, folder, scriptPath, ps, argLine, a

Set sh = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")

folder = fso.GetParentFolderName(WScript.ScriptFullName)
scriptPath = folder & "\RaxxlaLauncher.ps1"
ps = sh.ExpandEnvironmentStrings("%SystemRoot%") & "\System32\WindowsPowerShell\v1.0\powershell.exe"

argLine = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & scriptPath & """"
For Each a In WScript.Arguments.Unnamed
    argLine = argLine & " " & a
Next

sh.Run """" & ps & """ " & argLine, 0, False

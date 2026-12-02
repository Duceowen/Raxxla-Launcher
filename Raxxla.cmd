@echo off
setlocal
set "SCRIPT_DIR=%~dp0"
if not exist "%SCRIPT_DIR%Raxxla.ps1" (
  echo Raxxla.ps1 was not found next to this launcher.
  pause
  exit /b 1
)
powershell -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT_DIR%Raxxla.ps1" %*
endlocal

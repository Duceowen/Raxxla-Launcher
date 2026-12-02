@echo off
setlocal
set "SCRIPT_DIR=%~dp0"
if not exist "%SCRIPT_DIR%Install-Raxxla.ps1" (
  echo Install-Raxxla.ps1 was not found next to this launcher.
  pause
  exit /b 1
)
powershell -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT_DIR%Install-Raxxla.ps1" %*
echo.
pause
endlocal

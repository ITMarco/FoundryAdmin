@echo off
REM Double-click this to start FoundryAdmin.
REM Uses Windows PowerShell 5.1 in STA, which is what WinForms wants.
setlocal
cd /d "%~dp0"
powershell.exe -STA -NoProfile -ExecutionPolicy Bypass -File "%~dp0Start-FoundryAdmin.ps1" %*
if errorlevel 1 (
  echo.
  echo FoundryAdmin exited with an error. See the messages above.
  pause
)

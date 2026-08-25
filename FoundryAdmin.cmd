@echo off
REM ---------------------------------------------------------------------------
REM  Double-click this to start FoundryAdmin.
REM  Windows PowerShell 5.1 is used because it is STA by default, which is what
REM  WinForms wants. If it is not present, PowerShell 7 (pwsh) is used instead.
REM  The window is kept open either way so an error is readable.
REM ---------------------------------------------------------------------------
setlocal
cd /d "%~dp0"

set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if exist "%PS%" (
  "%PS%" -STA -NoProfile -ExecutionPolicy Bypass -File "%~dp0Start-FoundryAdmin.ps1" %*
  goto :done
)

where pwsh.exe >nul 2>&1
if %errorlevel%==0 (
  pwsh.exe -STA -NoProfile -ExecutionPolicy Bypass -File "%~dp0Start-FoundryAdmin.ps1" %*
  goto :done
)

echo.
echo Could not find PowerShell on this machine.
echo Looked for: %PS%
echo        and: pwsh.exe on PATH
echo.

:done
echo.
pause

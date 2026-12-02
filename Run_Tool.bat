@echo off
cd /d "%~dp0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0UbisoftAchGui.ps1"
if errorlevel 1 (
    echo.
    echo [ERROR] The GUI failed to launch. See details above.
    pause
)

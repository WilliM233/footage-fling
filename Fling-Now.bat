@echo off
:: footage-fling: Manual trigger
:: Pin this to your desktop or taskbar for on-demand runs.
echo.
echo  ==========================================
echo   footage-fling: Flinging your recordings!
echo  ==========================================
echo.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Move-Recordings.ps1"
echo.
echo  Done! Check the logs folder for details.
pause

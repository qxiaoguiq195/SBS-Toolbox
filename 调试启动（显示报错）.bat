@echo off
cd /d "%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0toolbox.ps1"
echo.
echo If an error appears above, please copy the message.
pause

@echo off
setlocal
cd /d "%~dp0"
python rebuild.py --verify-existing
if errorlevel 1 (
    echo Firmware verification failed.
    pause
    exit /b 1
)
pause

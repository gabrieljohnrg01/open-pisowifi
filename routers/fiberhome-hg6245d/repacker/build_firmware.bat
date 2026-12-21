@echo off
setlocal
cd /d "%~dp0"
python rebuild.py %*
if errorlevel 1 (
    echo.
    echo Firmware build failed.
    pause
    exit /b 1
)
echo.
pause

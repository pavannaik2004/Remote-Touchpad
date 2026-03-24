@echo off
REM ─────────────────────────────────────────────────────────────────────────────
REM Remote Touchpad - Run as Administrator (No UAC Prompt After First Time)
REM ─────────────────────────────────────────────────────────────────────────────
REM 
REM This batch file helps run RemoteTouchpad without the UAC prompt appearing
REM every time. After running this once and choosing "Yes" at the UAC prompt,
REM Windows will cache the decision.
REM 
REM Usage: Double-click this file or copy to a shortcut
REM
REM ─────────────────────────────────────────────────────────────────────────────

setlocal enabledelayedexpansion

REM Get the directory where this batch file is located
set SCRIPT_DIR=%~dp0
set EXE_PATH=%SCRIPT_DIR%RemoteTouchpad.exe

REM Check if exe exists
if not exist "!EXE_PATH!" (
    color 04
    echo.
    echo ERROR: RemoteTouchpad.exe not found at:
    echo !EXE_PATH!
    echo.
    pause
    exit /b 1
)

REM Run as administrator (will show UAC prompt once, then cache)
echo Launching Remote Touchpad...
start "" "!EXE_PATH!"

exit /b 0

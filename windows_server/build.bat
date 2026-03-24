@echo off
REM ─────────────────────────────────────────────────────────────────────────────
REM Remote Touchpad - Windows Build Script
REM ─────────────────────────────────────────────────────────────────────────────
REM 
REM Usage:
REM   build.bat           # Full build (exe + installer)
REM   build.bat exe       # Executable only
REM   build.bat clean     # Clean build artifacts
REM 
REM ─────────────────────────────────────────────────────────────────────────────

setlocal enabledelayedexpansion

color 0a
title Remote Touchpad - Build System

echo.
echo.
echo  ████████████████████████████████████████████████████████████████████████
echo  █                   Remote Touchpad - Build System                    █
echo  ████████████████████████████████████████████████████████████████████████
echo.

REM Check if Python is installed
python --version >nul 2>&1
if errorlevel 1 (
    color 04
    echo  ERROR: Python 3 is not installed or not in PATH!
    echo.
    echo  Please install Python from: https://www.python.org/downloads/
    echo  Make sure to check "Add Python to PATH" during installation.
    echo.
    pause
    exit /b 1
)

REM Show Python version
for /f "tokens=2" %%i in ('python --version 2^>^&1') do set PYTHON_VERSION=%%i
echo  Python version: %PYTHON_VERSION%
echo.

REM Parse arguments
set BUILD_TYPE=full
if "%1"=="" (
    set BUILD_TYPE=full
) else if "%1"=="exe" (
    set BUILD_TYPE=exe
    echo  Mode: Building executable only
    echo.
) else if "%1"=="clean" (
    set BUILD_TYPE=clean
    echo  Mode: Cleaning build artifacts
    echo.
) else (
    color 04
    echo  ERROR: Unknown argument '%1'
    echo.
    echo  Usage:
    echo    build.bat           # Full build (exe + installer)
    echo    build.bat exe       # Executable only
    echo    build.bat clean     # Clean build artifacts
    echo.
    pause
    exit /b 1
)

REM Run Python build script
echo  Starting build process...
echo.

if "%BUILD_TYPE%"=="full" (
    python build.py
) else if "%BUILD_TYPE%"=="exe" (
    python build.py --exe
) else if "%BUILD_TYPE%"=="clean" (
    python build.py --clean
)

set BUILD_EXIT_CODE=!errorlevel!

echo.
echo.

if %BUILD_EXIT_CODE% equ 0 (
    color 0a
    echo  ████████████████████████████████████████████████████████████████████████
    echo  █            ■ Build completed successfully!                          █
    echo  ████████████████████████████████████████████████████████████████████████
    echo.
    if "%BUILD_TYPE%"=="full" (
        echo  Output files:
        echo    • Executable: dist\RemoteTouchpad.exe
        echo    • Installer:  dist\RemoteTouchpadSetup.exe
    ) else if "%BUILD_TYPE%"=="exe" (
        echo  Output file:
        echo    • Executable: dist\RemoteTouchpad.exe
    )
    echo.
    echo  Next steps:
    if "%BUILD_TYPE%"=="full" (
        echo    1. Share dist\RemoteTouchpadSetup.exe with users (recommended)
        echo    2. Or run dist\RemoteTouchpad.exe directly
    ) else (
        echo    1. Run dist\RemoteTouchpad.exe
        echo    2. Or use build.bat to create an installer
    )
    echo.
) else (
    color 04
    echo  ████████████████████████████████████████████████████████████████████████
    echo  █  ✗ Build failed! See errors above.                                  █
    echo  ████████████████████████████████████████████████████████████████████████
    echo.
    echo  Common issues:
    echo    • Missing requirements.txt packages: pip install -r requirements.txt
    echo    • No NSIS installed: Download from https://nsis.sourceforge.io/
    echo    • Missing C++ build tools: Install Visual C++ Build Tools
    echo    • Port already in use: Close other instances and rebuild
    echo.
)

echo.
pause
exit /b %BUILD_EXIT_CODE%

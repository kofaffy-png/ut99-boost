@echo off
chcp 65001 >nul
echo UT99 Boost - установка патча OldUnreal 469f
echo.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0install.ps1"
echo.
pause

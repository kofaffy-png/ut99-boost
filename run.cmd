@echo off
set "UT99BOOST_RUNCMD=1"
echo UT99 Boost - OldUnreal 469f patch installer
echo.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0install.ps1"
if errorlevel 1 (
  echo.
  echo ================================================
  echo  Installation failed.
  echo  Report saved to: %TEMP%\ut99-boost-report.txt
  echo ================================================
)
echo.
pause

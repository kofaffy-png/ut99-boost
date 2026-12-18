@echo off
chcp 65001 >nul
echo UT99 Boost - установка патча OldUnreal 469f
echo.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0install.ps1"
if errorlevel 1 (
  echo.
  echo ================================================
  echo  Что-то пошло не так.
  echo  Отчёт: %TEMP%\ut99-boost-report.txt
  echo  Текст отчёта уже в буфере обмена.
  echo  Сейчас откроется GitHub: вставь отчёт (Ctrl+V),
  echo  перетащи скриншот и нажми Submit new issue.
  echo ================================================
  start "" "https://github.com/kofaffy-png/ut99-boost/issues/new?template=bug_report.md&labels=report"
)
echo.
pause

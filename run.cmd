@echo off
chcp 65001 >nul
set "UT99BOOST_RUNCMD=1"
echo UT99 Boost - установка патча OldUnreal 469f
echo.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0install.ps1"
if errorlevel 1 (
  echo.
  echo ================================================
  echo  Что-то пошло не так.
  echo  Отчёт: %TEMP%\ut99-boost-report.txt
  echo  Текст отчёта уже в буфере обмена.
  echo  Если интернет работает - отчёт уже отправлен помощнику,
  echo  ответ появится отдельным окном "UT99 Boost - ответ".
  echo  Отправить вручную: ярлык "Отправить в чат UT99 Boost"
  echo  на рабочем столе (Ctrl+Alt+U).
  echo ================================================
)
echo.
pause

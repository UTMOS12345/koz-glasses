@echo off
cd /d "%~dp0"
if not exist "android\app" (
  echo Run setup.bat first.
  pause
  exit /b 1
)
echo Connected devices:
call flutter devices
echo.
echo === Installing and starting on the phone (USB debugging must be ON) ===
call flutter run --release
pause

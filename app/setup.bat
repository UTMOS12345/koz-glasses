@echo off
cd /d "%~dp0"
echo === Glasses OCR setup ===
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\setup.ps1"
if errorlevel 1 (
  echo.
  echo SETUP FAILED - see the error above.
)
pause

@echo off
cd /d "%~dp0"
if not exist "android\app" (
  echo Run setup.bat first.
  pause
  exit /b 1
)
echo === Building release APK (first build takes 5-15 min) ===
call flutter build apk --release --target-platform android-arm64
if errorlevel 1 (
  echo BUILD FAILED - see the error above.
  pause
  exit /b 1
)
copy /Y "build\app\outputs\flutter-apk\app-release.apk" "Glasses-OCR.apk" >nul
echo.
echo DONE: %~dp0Glasses-OCR.apk
echo Copy it to the phone (USB / Telegram / Google Drive) and install.
explorer /select,"%~dp0Glasses-OCR.apk"
pause

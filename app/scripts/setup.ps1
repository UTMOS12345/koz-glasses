# Glasses OCR - one-time setup for Windows (run via setup.bat)
# 1) downloads Tesseract models for the phone
# 2) downloads tesseract.js files so the web version works offline
# 3) generates android/ios folders with `flutter create` and patches them

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'   # makes Invoke-WebRequest much faster
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$Root = Split-Path -Parent $PSScriptRoot
Set-Location $Root

# key files are git-ignored: create empty ones from the examples so the build works
if (-not (Test-Path lib/ai/secrets.dart)) { Copy-Item lib/ai/secrets.example.dart lib/ai/secrets.dart }
if (-not (Test-Path browser/config.js)) { Copy-Item browser/config.example.js browser/config.js }
$Utf8NoBom = New-Object System.Text.UTF8Encoding $false

function Get-File([string]$Url, [string]$Out) {
    $full = Join-Path $Root $Out
    if ((Test-Path $full) -and ((Get-Item $full).Length -gt 1000)) { Write-Host "  ok   $Out"; return }
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $full) | Out-Null
    Write-Host "  get  $Out"
    for ($i = 1; $i -le 3; $i++) {
        try { Invoke-WebRequest -Uri $Url -OutFile $full -UseBasicParsing; return }
        catch { if ($i -eq 3) { throw "Download failed: $Url`n$_" }; Start-Sleep -Seconds 2 }
    }
}

function Write-Text([string]$Path, [string]$Text) { [IO.File]::WriteAllText($Path, $Text, $Utf8NoBom) }

$Langs = @('rus', 'eng', 'uzb', 'uzb_cyrl')

Write-Host "`n[1/3] Tesseract models for the phone (assets\tessdata)" -ForegroundColor Cyan
# Standard models (more accurate than tessdata_fast). Old "fast" files are replaced once.
$marker = Join-Path $Root 'assets\tessdata\.standard-models'
if (-not (Test-Path $marker)) {
    Get-ChildItem (Join-Path $Root 'assets\tessdata') -Filter *.traineddata -ErrorAction SilentlyContinue | Remove-Item -Force
}
foreach ($l in $Langs) {
    Get-File "https://github.com/tesseract-ocr/tessdata/raw/main/$l.traineddata" "assets\tessdata\$l.traineddata"
}
Set-Content -Path $marker -Value 'tessdata (standard)'


Write-Host "`n[2/3] Offline files for the web version (browser\vendor)" -ForegroundColor Cyan
$JS = 'https://cdn.jsdelivr.net/npm/tesseract.js@5/dist'
$CORE = 'https://cdn.jsdelivr.net/npm/tesseract.js-core@5'
Get-File "$JS/tesseract.min.js" 'browser\vendor\tesseract.min.js'
Get-File "$JS/worker.min.js" 'browser\vendor\worker.min.js'
foreach ($f in @('tesseract-core.wasm.js', 'tesseract-core-simd.wasm.js', 'tesseract-core-lstm.wasm.js', 'tesseract-core-simd-lstm.wasm.js')) {
    Get-File "$CORE/$f" "browser\vendor\core\$f"
}
foreach ($l in $Langs) {
    Get-File "https://tessdata.projectnaptha.com/4.0.0/$l.traineddata.gz" "browser\vendor\lang\$l.traineddata.gz"
}

Write-Host "`n[AI] Local model for the web version (Ollama)" -ForegroundColor Cyan
if (Get-Command ollama -ErrorAction SilentlyContinue) {
    & ollama pull gemma3:4b
    if ($LASTEXITCODE -ne 0) { Write-Host '  ollama pull failed - is the Ollama app running?' -ForegroundColor Yellow }
} else {
    Write-Host '  Ollama not installed - skipped. Install from https://ollama.com then run setup.bat again.' -ForegroundColor Yellow
}

Write-Host "`n[3/3] Flutter project (android / ios)" -ForegroundColor Cyan
if (-not (Get-Command flutter -ErrorAction SilentlyContinue)) {
    Write-Host "  Flutter is not in PATH - skipped. The WEB version already works: run start_web.bat" -ForegroundColor Yellow
    Write-Host "  Install Flutter: https://docs.flutter.dev/get-started/install/windows then run setup.bat again."
    exit 0
}

& flutter create --org uz.abibs --project-name glasses_ocr --platforms android,ios .
if ($LASTEXITCODE -ne 0) { throw 'flutter create failed' }

# --- patch android ---
$android = Join-Path $Root 'android'
$rootGradle = @('build.gradle.kts', 'build.gradle') | ForEach-Object { Join-Path $android $_ } | Where-Object { Test-Path $_ } | Select-Object -First 1
if ($rootGradle) {
    $c = [IO.File]::ReadAllText($rootGradle)
    if ($c -notmatch 'jitpack') {
        if ($rootGradle.EndsWith('.kts')) { $repo = 'maven { url = uri("https://jitpack.io") }' } else { $repo = "maven { url 'https://jitpack.io' }" }
        $c = $c.Replace('mavenCentral()', "mavenCentral()`n        $repo")
        Write-Text $rootGradle $c
        Write-Host "  patched $(Split-Path -Leaf $rootGradle): + jitpack"
    }
}

$appGradle = @('build.gradle.kts', 'build.gradle') | ForEach-Object { Join-Path $android "app\$_" } | Where-Object { Test-Path $_ } | Select-Object -First 1
if ($appGradle) {
    $g = [IO.File]::ReadAllText($appGradle)
    $g = [regex]::Replace($g, 'minSdk\s*=\s*flutter\.minSdkVersion', 'minSdk = 30')
    $g = [regex]::Replace($g, 'minSdkVersion\s+flutter\.minSdkVersion', 'minSdkVersion 30')
    Write-Text $appGradle $g
    Write-Host '  patched app gradle: minSdk 30 (needed for on-device AI)'
}

$manifest = Join-Path $android 'app\src\main\AndroidManifest.xml'
$m = [IO.File]::ReadAllText($manifest)
$m = ([regex]'android:label="[^"]*"').Replace($m, 'android:label="Glasses OCR"', 1)
if ($m -notmatch 'TTS_SERVICE') {
    $tts = "<intent>`n            <action android:name=`"android.intent.action.TTS_SERVICE`"/>`n        </intent>"
    if ($m.Contains('<queries>')) {
        $idx = $m.IndexOf('<queries>') + '<queries>'.Length
        $m = $m.Insert($idx, "`n        $tts")
    } else {
        $m = $m.Replace('</manifest>', "    <queries>`n        $tts`n    </queries>`n</manifest>")
    }
}
if ($m -notmatch 'android.permission.INTERNET') {
    $m = ([regex]'(<manifest[^>]*>)').Replace($m, "`$1`n    <uses-permission android:name=`"android.permission.INTERNET`"/>", 1)
}
Write-Text $manifest $m
Write-Host '  patched AndroidManifest.xml'

Copy-Item (Join-Path $Root 'android_extra\proguard-rules.pro') (Join-Path $android 'app\proguard-rules.pro') -Force
Write-Host '  copied proguard-rules.pro'

& flutter pub get
if ($LASTEXITCODE -ne 0) { throw 'flutter pub get failed' }

Write-Host "`nDone! Next: build_apk.bat (APK file) or run_on_phone.bat (phone on USB)." -ForegroundColor Green

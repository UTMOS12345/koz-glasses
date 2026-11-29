#!/usr/bin/env bash
# Setup for Linux / macOS / GitHub Actions. Windows: run setup.bat
set -euo pipefail
cd "$(dirname "$0")/.."

# key files are git-ignored: create empty ones from the examples so the build works
[ -f lib/ai/secrets.dart ] || cp lib/ai/secrets.example.dart lib/ai/secrets.dart
[ -f browser/config.js ] || cp browser/config.example.js browser/config.js

dl() { # url out
  if [ -s "$2" ] && [ "$(wc -c <"$2")" -gt 1000 ]; then echo "  ok   $2"; return; fi
  echo "  get  $2"; mkdir -p "$(dirname "$2")"; curl -fsSL --retry 3 -o "$2" "$1"
}

LANGS="rus eng uzb uzb_cyrl"

echo "[1/3] Tesseract models for the phone (assets/tessdata)"
# standard models (more accurate than tessdata_fast)
[ -f assets/tessdata/.standard-models ] || rm -f assets/tessdata/*.traineddata
for l in $LANGS; do
  dl "https://github.com/tesseract-ocr/tessdata/raw/main/$l.traineddata" "assets/tessdata/$l.traineddata"
done
echo "tessdata (standard)" > assets/tessdata/.standard-models

echo "[2/3] Offline files for the web version (browser/vendor)"
JS="https://cdn.jsdelivr.net/npm/tesseract.js@5/dist"
CORE="https://cdn.jsdelivr.net/npm/tesseract.js-core@5"
dl "$JS/tesseract.min.js" browser/vendor/tesseract.min.js
dl "$JS/worker.min.js"   browser/vendor/worker.min.js
for f in tesseract-core.wasm.js tesseract-core-simd.wasm.js tesseract-core-lstm.wasm.js tesseract-core-simd-lstm.wasm.js; do
  dl "$CORE/$f" "browser/vendor/core/$f"
done
for l in $LANGS; do
  dl "https://tessdata.projectnaptha.com/4.0.0/$l.traineddata.gz" "browser/vendor/lang/$l.traineddata.gz"
done

echo "[3/3] Flutter platform folders"
if command -v flutter >/dev/null 2>&1; then
  flutter create --org uz.abibs --project-name glasses_ocr --platforms android,ios .
  python3 scripts/patch_android.py
  flutter pub get
else
  echo "  flutter not found - skipped (web version still works)"
fi
echo "Done."

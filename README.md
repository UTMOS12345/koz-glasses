# KO'Z — Smart Reading Glasses

Assistive glasses for blind and low-vision people. A camera on the bridge of the glasses photographs text, which is then recognised (OCR) and read aloud. An ultrasonic sensor beeps when an obstacle is close. A button on the temple controls everything, so no screen is needed.

Built for a hackathon. It runs on cheap parts: an ESP32-CAM, an HC-SR04, a buzzer and a button.

![3D model of the glasses: front, right and left views](docs/images/3d-model-views.png)

## Features

- **Read text**: takes a photo, runs Tesseract OCR (Russian, English, Uzbek Latin/Cyrillic) and reads the text aloud.
- **What's around**: sends the photo to Gemini, which describes the scene in speech.
- **Obstacle warning**: the HC-SR04 measures distance about 10 times a second. Below 40 cm the buzzer beeps, and it beeps faster the closer the obstacle is. This runs on the glasses themselves and needs no Wi‑Fi.
- **One-button control**: a short press runs the current mode. Holding for 0.8 s switches between modes.
- **AI clean-up (optional)**: Groq or Gemini fix OCR mistakes, format, summarise and translate. Local models also work offline (Ollama on a laptop, Qwen via LiteRT on a phone).
- **Works offline**: OCR runs entirely on the device, in the browser through WebAssembly or on the phone through Flutter.

## How it works

```
 ┌───────────── Glasses ─────────────┐        Wi‑Fi (phone hotspot, 2.4 GHz)       ┌──────────── Laptop / phone ────────────┐
 │ ESP32-CAM  ── camera, HTTP server │  /status  /capture  /orient  :81/stream ─▶ │ Web app (Tesseract.js)  or Flutter app │
 │ HC-SR04    ── distance            │                                            │  OCR → layout cleanup → (AI) → speech  │
 │ Buzzer     ── obstacle beeps      │                                            │  Gemini vision → "what's around"      │
 │ Button     ── short press / hold  │                                            └────────────────────────────────────────┘
 │ Arduino Nano ── 5 V power         │
 └───────────────────────────────────┘
```

## Hardware

| Part | Role |
|---|---|
| AI-Thinker **ESP32-CAM** | Camera, Wi‑Fi, HTTP/MJPEG server, sensor and buzzer logic |
| **HC-SR04** | Ultrasonic distance sensor |
| Passive buzzer (TMB12A05) | Obstacle beeps (2 kHz from a hardware timer) |
| Push button | Mode control |
| Arduino Nano | Supplies 5 V / GND only |
| 1 kΩ + 2 kΩ resistors | Divider that brings ECHO from 5 V down to 3.3 V |

### Wiring

![Wiring diagram](docs/images/wiring-diagram.png)

| Part | Pin |
|---|---|
| HC-SR04 VCC / GND | Nano 5V / GND |
| HC-SR04 TRIG | IO13 |
| HC-SR04 ECHO | IO14 through a 1k (to ECHO) / 2k (to GND) divider |
| Passive buzzer + / − | IO15 / GND |
| Push button | IO2 ↔ GND (internal pull-up) |
| ESP32-CAM 5V / GND | Nano 5V / GND (all grounds shared) |

The 3D model of the frame with the parts placed on it is in [`hardware/smart_reading_glasses.obj`](hardware/smart_reading_glasses.obj).

## Repository layout

```
firmware/
  koz_cam/        ESP32-CAM firmware (camera, sensor, buzzer, button, HTTP API)
  hw_test/        buzzer + HC-SR04 test without camera or Wi‑Fi
  nano_power/     Arduino Nano power-indicator sketch
  page.html       minimal standalone phone page (Gemini only)
app/
  browser/        web app: Tesseract.js OCR, word boxes, AI panel, glasses control
  lib/            Flutter app (Android/iOS): camera → image prep → OCR → TTS
  scripts/        setup, local server, Android patching
hardware/         3D model (.obj)
docs/             demo guide and images
```

## Quick start

### 1. Flash the glasses
1. Copy `firmware/koz_cam/config.example.h` to `config.h` and enter your phone hotspot's name and password (2.4 GHz).
2. In the Arduino IDE, choose the board **AI Thinker ESP32-CAM** and upload `firmware/koz_cam/koz_cam.ino` through the ESP32-CAM-MB.
3. Open the Serial Monitor at 115200 baud. It prints `KO'Z firmware v15`, then `cm=N  ip=…` once a second.

### 2. Run the web app
```bash
cd app
bash scripts/setup.sh        # Windows: setup.bat. Downloads OCR models and creates key files
python3 scripts/serve.py 8081
```
Open **http://localhost:8081** in Chrome, enter the glasses' IP and click **Connect**.

| Key / action | Does |
|---|---|
| **Space** | Read text |
| **Enter** | What's around |
| **L** | Live view on/off |
| Glasses button, short press | Run the current mode |
| Glasses button, hold 0.8 s | Switch mode |

### 3. API keys (optional, for the AI features)
Put your keys in `app/browser/config.js` (web) and `app/lib/ai/secrets.dart` (phone). The setup scripts create both files from the `*.example.*` templates. Both files are git-ignored. Free keys are available from [Google AI Studio](https://aistudio.google.com/apikey) and [Groq](https://console.groq.com/keys).

### 4. Phone app (optional)
With Flutter installed, run `cd app && bash scripts/setup.sh && flutter build apk --release --target-platform android-arm64`. Building needs Android 11+ and an arm64 device. See [`app/README.ru.md`](app/README.ru.md) for full details (in Russian).

More detail on running a demo and troubleshooting: [`docs/DEMO.md`](docs/DEMO.md).

## HTTP API (ESP32-CAM)

| Route | Returns |
|---|---|
| `GET /status` | `{"cm":N,"btn":shortPresses,"hold":holds}`, where `cm = -1` means no echo |
| `GET /capture` | Fresh JPEG |
| `GET /orient?hmirror=0\|1&vflip=0\|1` | Sets the image orientation |
| `GET :81/stream` | Live MJPEG (one viewer) |

## Tech stack

ESP32 Arduino core · Tesseract.js (WASM) · Flutter + Tesseract · Gemini · Groq · Ollama · LiteRT-LM · Web Speech API

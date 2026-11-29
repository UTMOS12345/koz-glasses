# Glasses demo (breadboard version, firmware v15)

```
ESP32-CAM + HC-SR04 + buzzer ──Wi-Fi (phone hotspot, 2.4 GHz)──▶ laptop: http://localhost:8081
  /status, /capture, /orient, :81/stream (live, on demand)        Space → Read text (Tesseract → Groq → speech)
  buzzer beeps on its own, no Wi-Fi needed                        Enter → What's around (Gemini → speech)
                                                                  L     → live view on/off
```

## Wiring
| Part | Pin |
|---|---|
| HC-SR04 VCC / GND | Nano 5V / GND |
| HC-SR04 TRIG | IO13 |
| HC-SR04 ECHO | IO14 through 1k (to ECHO) / 2k (to GND) divider |
| Passive buzzer + / − | IO15 / GND |
| Push button | IO2 ↔ GND (no resistor: internal pull-up) |
| ESP32-CAM 5V / GND | Nano 5V / GND (all grounds shared) |

## 1. Flash (once)
Upload `firmware/koz_cam/koz_cam.ino` with the ESP32-CAM-MB: board **AI Thinker ESP32-CAM**,
Serial Monitor closed. Then move it to the breadboard.
Serial (115200) prints `KO'Z firmware v15 button`, then every second `cm=N  ip=…`.

Photo upside down or mirrored? Use **↔ Mirror** / **↕ Flip** in the app (see §3). The default
(`CAM_HMIRROR = 1` in `koz_cam.ino`) already fixes the backwards text seen on this camera.

## 2. Start-up (every time)
1. Phone hotspot ON, **2.4 GHz**. Laptop joins the same hotspot.
2. Power the breadboard. The buzzer works straight away: wave a hand closer than 40 cm to the sensor.
3. Get the IP from Serial (`ip=…`) or the hotspot's device list. Check: `http://<IP>/status`.
4. Start the app (keep the terminal open; "Address already in use" = already running):
   ```
   cd app
   python3 scripts/serve.py 8081
   ```
5. Chrome → **http://localhost:8081** → type the IP → **Connect**. You hear "Glasses connected"
   and the big number shows the live distance.

## 3. Controls
| Key | Action |
|---|---|
| **Space** | Read text |
| **Enter** | What's around |
| **Glasses button, short press** | Runs the current mode (yellow-outlined button in the app) |
| **Glasses button, hold 0.8 s** | Switches mode: a long chirp, then the app says the new mode |
| **L** / **Live view** | Live video on/off, to aim. Photos still work while it's on. |
| **↔ Mirror** / **↕ Flip** | Fix backwards / upside-down picture. Changes live video and photos; remembered by this browser and re-applied on reconnect. |

Presses are ignored while busy or while typing in the IP field. A short beep = photo taken.
Language (English / Русский) sets the OCR language, the voice and Gemini's language.

## 4. Spoken errors
The app recovers by itself; just press again.
| Message | Fix |
|---|---|
| Glasses not responding | Same hotspot? Powered? IP changed? (It says "back online" when it returns.) |
| Camera not responding | Retry; if it repeats, check 5V power (resets on weak power). |
| No text found | Closer, more light, level. Or press Enter. |
| AI not available | Internet / keys in `browser/config.js`. Read text still works without AI (raw text). |

## 5. Distance / buzzer
Readings ~10 per second, median of the last 3. Under 40 cm: short 2 kHz beeps (passive buzzer), faster when closer.
No echo or further than 40 cm: silent. The page shows "—" when there is no echo.

Live video: only one viewer at a time (this app). Turn Live off when you don't need it; the camera then
takes photos at full size without switching.

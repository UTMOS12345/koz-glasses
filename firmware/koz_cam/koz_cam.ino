// KO'Z breadboard glasses: AI-Thinker ESP32-CAM + HC-SR04 + passive buzzer.
//   HC-SR04: TRIG IO13, ECHO IO14 (through 1k/2k divider).  Buzzer: + IO15, - GND.
//   Button: IO2 to GND. Short press / hold are counted; the app reads the counters from /status.
//   Routes: /status -> {"cm":N,"btn":short presses,"hold":holds} (cm -1 = no echo), /capture -> fresh JPEG,
//           /orient?hmirror=0|1&vflip=0|1 -> {"vflip":N,"hmirror":N}, :81/stream -> live MJPEG.
// The distance sensor and buzzer run in their own task, so they keep working with no
// Wi-Fi and while a photo is being sent.
#include "camera.h"
#include "stream.h"      // before WebServer.h: its HTTP_ANY must not override WebServer's
#include <WiFi.h>
#include <WebServer.h>
#include "config.h"

#define FW_VERSION "v15 button, built " __DATE__ " " __TIME__

const int TRIG = 13, ECHO = 14, BUZZER = 15, FLASH_LED = 4, BUTTON = 2;
const int HOLD_MS = 800;    // holding the button this long = change mode
const int ALERT_CM = 40;    // beep below this distance (was 100)
const int BEEP_MS = 30;     // length of one beep
// If the photo is upside down or mirrored, change these to 1 and upload again.
const int CAM_VFLIP = 0, CAM_HMIRROR = 1;   // HMIRROR=1: photos were mirrored (text backwards)

WebServer server(80);
bool camOk = false;
volatile int distanceCm = -1;   // median of the last 3 readings; -1 = no echo
volatile uint32_t shortPresses = 0, holds = 0;   // button counters for the app

// ---------- Passive buzzer: 2 kHz square wave from a hardware timer (no tone/LEDC) ----------
// A passive buzzer only clicks on a steady HIGH; it needs the pin toggled. The timer fires
// every 250 us and toggles IO15 while buzzOn is true, so beeps never block any task.
volatile bool buzzOn = false;
hw_timer_t *buzzTimer = nullptr;
void ARDUINO_ISR_ATTR onBuzzTimer() {
  static bool level = false;
  if (buzzOn) level = !level;
  else if (level) level = false;
  else return;
  gpio_set_level((gpio_num_t)BUZZER, level);
}

// ---------- Distance + buzzer (own task) ----------
int pingCm() {
  digitalWrite(TRIG, LOW);  delayMicroseconds(2);
  digitalWrite(TRIG, HIGH); delayMicroseconds(10);
  digitalWrite(TRIG, LOW);
  unsigned long us = pulseIn(ECHO, HIGH, 25000);   // 25 ms = ~4 m, then give up
  int cm = us / 58;
  return (cm >= 2 && cm <= 400) ? cm : -1;
}

int median3(int a, int b, int c) {
  if (a > b) { int t = a; a = b; b = t; }
  if (b > c) { int t = b; b = c; c = t; }
  return a > b ? a : b;
}

void sensorTask(void *) {
  int r[3] = {-1, -1, -1}, i = 0;
  unsigned long lastPing = 0, lastBeep = 0;
  bool buzzing = false;
  int lastRaw = HIGH, stable = HIGH;                  // button: HIGH = released (pull-up)
  unsigned long changedAt = 0, downAt = 0, chirpUntil = 0;
  bool holdFired = false;
  for (;;) {
    unsigned long now = millis();
    if (now - lastPing >= 100) {   // ~10 readings per second
      lastPing = now;
      r[i] = pingCm();
      i = (i + 1) % 3;
      distanceCm = median3(r[0], r[1], r[2]);
      now = millis();
    }
    int cm = distanceCm;
    if (buzzing && now - lastBeep >= BEEP_MS) buzzing = false;
    if (cm > 0 && cm < ALERT_CM) {
      unsigned long period = map(constrain(cm, 10, ALERT_CM), 10, ALERT_CM, 90, 700);   // closer = faster
      if (!buzzing && now - lastBeep >= period) {
        buzzing = true; lastBeep = now;
      }
    } else {
      buzzing = false;
    }

    // Button: 30 ms debounce. Release before HOLD_MS = short press; reaching HOLD_MS = hold
    // (fires while still held, with a chirp, so the user knows they can let go).
    int raw = digitalRead(BUTTON);
    if (raw != lastRaw) { lastRaw = raw; changedAt = now; }
    if (now - changedAt >= 30 && raw != stable) {
      stable = raw;
      if (stable == LOW) { downAt = now; holdFired = false; chirpUntil = now + 40; }   // click
      else if (!holdFired) { shortPresses = shortPresses + 1; Serial.println("button: short"); }
    }
    if (stable == LOW && !holdFired && now - downAt >= HOLD_MS) {
      holdFired = true; holds = holds + 1; chirpUntil = now + 250;
      Serial.println("button: hold");
    }
    buzzOn = buzzing || (long)(chirpUntil - now) > 0;
    vTaskDelay(pdMS_TO_TICKS(5));
  }
}

// ---------- Web ----------
void handleStatus() {
  char json[64];
  snprintf(json, sizeof(json), "{\"cm\":%d,\"btn\":%lu,\"hold\":%lu}", distanceCm,
           (unsigned long)shortPresses, (unsigned long)holds);
  server.sendHeader("Access-Control-Allow-Origin", "*");
  server.sendHeader("Cache-Control", "no-store");
  server.send(200, "application/json", json);
}

// Fresh full-size photo. If live video is running, switch the sensor to full size for this
// one photo and wait for a frame that really is full size, then switch back.
void handleCapture() {
  server.sendHeader("Access-Control-Allow-Origin", "*");
  server.sendHeader("Cache-Control", "no-store");
  if (!camOk) { server.send(500, "text/plain", "camera failed"); return; }
  sensor_t *s = esp_camera_sensor_get();
  photoInProgress = true;
  bool wasLive = streaming && psramFound();
  if (wasLive) s->set_framesize(s, PHOTO_SIZE);
  uint16_t want = resolution[psramFound() ? PHOTO_SIZE : SMALL_SIZE].width;
  camera_fb_t *fb = nullptr;
  for (int i = 0; i < 10; i++) {                  // skip at least 1 old frame, max ~1 s
    fb = esp_camera_fb_get();
    if (!fb) break;
    if (i >= 1 && fb->width == want) break;
    esp_camera_fb_return(fb);
    fb = nullptr;
  }
  if (fb) {
    server.send_P(200, "image/jpeg", (const char *)fb->buf, fb->len);
    esp_camera_fb_return(fb);
  } else {
    server.send(500, "text/plain", "camera failed");
  }
  if (wasLive && streaming) s->set_framesize(s, LIVE_SIZE);
  photoInProgress = false;
}

// Mirror / flip in the sensor itself, so live video and photos both change.
void handleOrient() {
  server.sendHeader("Access-Control-Allow-Origin", "*");
  sensor_t *s = camOk ? esp_camera_sensor_get() : nullptr;
  if (!s) { server.send(500, "text/plain", "camera failed"); return; }
  if (server.hasArg("vflip")) s->set_vflip(s, server.arg("vflip").toInt() ? 1 : 0);
  if (server.hasArg("hmirror")) s->set_hmirror(s, server.arg("hmirror").toInt() ? 1 : 0);
  char json[40];
  snprintf(json, sizeof(json), "{\"vflip\":%d,\"hmirror\":%d}", s->status.vflip, s->status.hmirror);
  server.send(200, "application/json", json);
}

// ---------- Setup / loop ----------
void setup() {
  pinMode(FLASH_LED, OUTPUT); digitalWrite(FLASH_LED, LOW);   // white LED off
  pinMode(BUZZER, OUTPUT);    digitalWrite(BUZZER, LOW);
  pinMode(TRIG, OUTPUT);      digitalWrite(TRIG, LOW);
  pinMode(ECHO, INPUT);
  pinMode(BUTTON, INPUT_PULLUP);
  setCpuFrequencyMhz(160);
  Serial.begin(115200);
  Serial.println("\nKO'Z firmware " FW_VERSION);

  buzzTimer = timerBegin(1000000);                 // 1 MHz tick
  timerAttachInterrupt(buzzTimer, &onBuzzTimer);
  timerAlarm(buzzTimer, 250, true, 0);             // toggle every 250 us = 2 kHz tone

  // Start obstacle beeping first: it must not depend on the camera or Wi-Fi.
  // Priority 2 (above loop's 1) on core 1, so web requests can't delay a reading.
  xTaskCreatePinnedToCore(sensorTask, "sensor", 4096, nullptr, 2, nullptr, 1);

  camOk = cameraBegin();
  Serial.println(camOk ? "Camera OK" : "Camera FAIL");
  if (camOk) {
    sensor_t *s = esp_camera_sensor_get();
    s->set_vflip(s, CAM_VFLIP);
    s->set_hmirror(s, CAM_HMIRROR);
  }
  digitalWrite(FLASH_LED, LOW);   // camera init can touch IO4; make sure it stays off

  WiFi.mode(WIFI_STA);
  WiFi.setSleep(false);
  WiFi.setAutoReconnect(true);
  WiFi.begin(WIFI_SSID, WIFI_PASS);   // non-blocking
  server.on("/status", handleStatus);
  server.on("/capture", handleCapture);
  server.on("/orient", handleOrient);
  server.onNotFound([]() { server.send(404, "text/plain", "use /status, /capture, /orient or :81/stream"); });
  server.begin();
  if (camOk) startStream();
}

void loop() {
  server.handleClient();

  static bool wasUp = false;
  static unsigned long downSince = 0, lastPrint = 0;
  bool up = WiFi.status() == WL_CONNECTED;
  if (up && !wasUp) Serial.println("Wi-Fi connected: http://" + WiFi.localIP().toString());
  if (!up) {
    if (wasUp || downSince == 0) downSince = millis();
    if (millis() - downSince >= 15000) {   // still down after 15 s: start over
      Serial.println("Wi-Fi down, reconnecting...");
      WiFi.disconnect();
      WiFi.begin(WIFI_SSID, WIFI_PASS);
      downSince = millis();
    }
  }
  wasUp = up;

  if (millis() - lastPrint >= 1000) {
    lastPrint = millis();
    if (up) Serial.printf("cm=%d  ip=%s\n", distanceCm, WiFi.localIP().toString().c_str());
    else    Serial.printf("cm=%d  Wi-Fi not connected\n", distanceCm);
  }
  delay(2);
}

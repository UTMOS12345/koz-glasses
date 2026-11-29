// Arduino Nano used ONLY as a 5V/GND power source for the ESP32-CAM.
// No pins are outputs except the built-in LED, which blinks once a second
// to show the board has power. No serial link to the camera.

void setup() {
  pinMode(LED_BUILTIN, OUTPUT);
}

void loop() {
  digitalWrite(LED_BUILTIN, HIGH);
  delay(500);
  digitalWrite(LED_BUILTIN, LOW);
  delay(500);
}

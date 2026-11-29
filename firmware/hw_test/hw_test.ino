// Hardware test for the breadboard glasses. NO camera, NO Wi-Fi: only the buzzer and HC-SR04.
// Same pins as koz_cam.ino: TRIG IO13, ECHO IO14 (via 1k/2k divider), buzzer + IO15.
// Open Serial Monitor at 115200. Each round:
//   A) 2 s steady HIGH, normal pin strength
//   B) 2 s steady HIGH, max pin strength
//   C) 2 s 2 kHz square wave (digitalWrite only, no tone/LEDC)
//   D) 5 s of distance readings, 5 per second
#include "driver/gpio.h"

const int TRIG = 13, ECHO = 14, BUZZER = 15;

void steady(const char *label, gpio_drive_cap_t cap) {
  gpio_set_drive_capability((gpio_num_t)BUZZER, cap);
  Serial.printf("\n[%s] buzzer steady HIGH for 2 s\n", label);
  digitalWrite(BUZZER, HIGH); delay(2000); digitalWrite(BUZZER, LOW);
  delay(1000);
}

void square2k() {
  gpio_set_drive_capability((gpio_num_t)BUZZER, GPIO_DRIVE_CAP_3);
  Serial.println("\n[C] buzzer 2 kHz pulses for 2 s");
  unsigned long end = millis() + 2000;
  while (millis() < end) {   // 250 us high + 250 us low = 2 kHz
    digitalWrite(BUZZER, HIGH); delayMicroseconds(250);
    digitalWrite(BUZZER, LOW);  delayMicroseconds(250);
  }
  delay(1000);
}

void distances() {
  Serial.println("\n[D] distance: 25 readings. Move your hand 10-100 cm in front of the sensor.");
  for (int n = 0; n < 25; n++) {
    int idle = digitalRead(ECHO);                     // should be 0 before a trigger
    digitalWrite(TRIG, LOW);  delayMicroseconds(2);
    digitalWrite(TRIG, HIGH); delayMicroseconds(10);
    digitalWrite(TRIG, LOW);
    unsigned long t0 = micros();
    bool rose = false;                                 // did ECHO ever go HIGH within 5 ms?
    while (micros() - t0 < 5000) if (digitalRead(ECHO)) { rose = true; break; }
    unsigned long startUs = micros() - t0;
    unsigned long width = 0;
    if (rose) {
      unsigned long s = micros();
      while (digitalRead(ECHO) && micros() - s < 40000) {}
      width = micros() - s;
    }
    if (!rose)            Serial.printf("idle=%d  ECHO never went HIGH -> no echo\n", idle);
    else if (width >= 38000) Serial.printf("idle=%d  echo stuck HIGH %lu us (nothing in range / timeout)\n", idle, width);
    else                  Serial.printf("idle=%d  echo after %lu us, width %lu us = %lu cm\n", idle, startUs, width, width / 58);
    delay(200);
  }
}

void setup() {
  Serial.begin(115200);
  pinMode(BUZZER, OUTPUT); digitalWrite(BUZZER, LOW);
  pinMode(TRIG, OUTPUT);   digitalWrite(TRIG, LOW);
  pinMode(ECHO, INPUT);
  delay(500);
  Serial.println("\n=== KO'Z hardware test (no camera, no Wi-Fi) ===");
}

void loop() {
  steady("A", GPIO_DRIVE_CAP_2);   // the default strength koz_cam.ino uses
  steady("B", GPIO_DRIVE_CAP_3);
  square2k();
  distances();
  Serial.println("\n--- round done, repeating in 2 s ---");
  delay(2000);
}

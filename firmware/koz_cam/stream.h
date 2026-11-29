#pragma once
// Live MJPEG video on http://<ip>:81/stream, only while someone watches (the app's "Live" button).
// Own HTTP server on core 0, so it can't delay the distance/buzzer task on core 1.
// While streaming the sensor runs small (LIVE_SIZE, fast); /capture switches to full size for one photo.
#include "esp_http_server.h"
#include "esp_camera.h"

const framesize_t LIVE_SIZE = FRAMESIZE_VGA;   // 640x480: enough to aim, quick over Wi-Fi

#define STREAM_BOUNDARY "frame"
static const char *STREAM_TYPE = "multipart/x-mixed-replace;boundary=" STREAM_BOUNDARY;
static const char *STREAM_SEP = "\r\n--" STREAM_BOUNDARY "\r\n";
static const char *STREAM_PART = "Content-Type: image/jpeg\r\nContent-Length: %u\r\n\r\n";

volatile bool streaming = false;         // a viewer is connected
volatile bool photoInProgress = false;   // /capture owns the camera right now

static esp_err_t streamHandler(httpd_req_t *req) {
  httpd_resp_set_type(req, STREAM_TYPE);
  httpd_resp_set_hdr(req, "Access-Control-Allow-Origin", "*");
  sensor_t *s = esp_camera_sensor_get();
  while (photoInProgress) delay(10);
  streaming = true;
  if (psramFound()) s->set_framesize(s, LIVE_SIZE);
  char part[64];
  esp_err_t r = ESP_OK;
  while (r == ESP_OK) {
    if (photoInProgress) { delay(20); continue; }
    camera_fb_t *fb = esp_camera_fb_get();
    if (!fb) { delay(10); continue; }
    if (photoInProgress || fb->width > resolution[LIVE_SIZE].width) {   // a big photo frame: skip it
      esp_camera_fb_return(fb);
      continue;
    }
    size_t n = snprintf(part, sizeof(part), STREAM_PART, (unsigned)fb->len);
    r = httpd_resp_send_chunk(req, STREAM_SEP, strlen(STREAM_SEP));
    if (r == ESP_OK) r = httpd_resp_send_chunk(req, part, n);
    if (r == ESP_OK) r = httpd_resp_send_chunk(req, (const char *)fb->buf, fb->len);
    esp_camera_fb_return(fb);
  }
  // Viewer left (Live off or tab closed): back to full size so photos need no switching.
  while (photoInProgress) delay(10);
  streaming = false;
  if (psramFound()) s->set_framesize(s, PHOTO_SIZE);
  return r;
}

void startStream() {
  httpd_config_t cfg = HTTPD_DEFAULT_CONFIG();
  cfg.server_port = 81;
  cfg.ctrl_port = 32769;
  cfg.core_id = 0;
  httpd_handle_t h = nullptr;
  if (httpd_start(&h, &cfg) != ESP_OK) { Serial.println("Stream server FAIL"); return; }
  httpd_uri_t uri = {};
  uri.uri = "/stream";
  uri.method = HTTP_GET;
  uri.handler = streamHandler;
  httpd_register_uri_handler(h, &uri);
}

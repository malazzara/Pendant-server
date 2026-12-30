// Pendant firmware for the Waveshare ESP32-S3-Touch-AMOLED-1.75C.
//
// Home shows the clock. Hold the screen (or the BOOT button) to talk; let go to
// send. Swipe down for quick settings, up for history, left for notes, right to
// go back. The PWR button opens Wi-Fi setup: the pendant becomes a hotspot
// called "Pendant-Setup"; join it from a phone and pick a network.
// Away mode: mark your phone's hotspot as "my phone" in setup. The pendant uses saved
// Wi-Fi when it's around and the phone everywhere else, with 8-bit audio to save data.
//
// Bluetooth: when the phone app is near, the pendant sends everything through it instead
// (ble_link.cpp) and turns Wi-Fi off to save battery. Wi-Fi comes back when the phone goes.
//
// This file: hardware, audio, networking and Wi-Fi. ui.ino: the screens.

#include <Arduino.h>
#include <Wire.h>
#include <WiFi.h>
#include <WiFiClientSecure.h>
#include <HTTPClient.h>
#include <WiFiMulti.h>
#include <WebServer.h>
#include <DNSServer.h>
#include <Preferences.h>
#include <ArduinoJson.h>
#include <time.h>
#include <Update.h>
#include "esp_ota_ops.h"
#include "mbedtls/platform.h"
#include "freertos/idf_additions.h"
#include <vector>
#include <lvgl.h>
#include "pin_config.h"   // must come before XPowersLib (defines the PMU chip)
#include "ESP_I2S.h"
#include "Arduino_GFX_Library.h"
#include "TouchDrvCSTXXX.hpp"
#include "XPowersLib.h"
#include "es8311.h"
#include "es7210.h"
#include "certs.h"
#include "pendant_types.h"
#include "lcd_dma.h"
#include "ble_link.h"
#if __has_include("config.h")
#include "config.h"
#else
#error "Copy config.example.h to config.h and fill in your Wi-Fi, server address and device token."
#endif
#ifndef TIMEZONE
#define TIMEZONE "EST5EDT,M3.2.0,M11.1.0"   // US Eastern
#endif

#if __has_include("build_info.h")
#include "build_info.h"   // written by the build scripts: which code version this is
#endif
#ifndef FW_BUILD
#define FW_BUILD "dev"
#endif

// ---------------- hardware ----------------
#define SAMPLE_RATE   16000
#define I2S_MCLK_PIN  16
#define I2S_BCLK_PIN  9
#define I2S_WS_PIN    45
#define I2S_DOUT_PIN  8
#define I2S_DIN_PIN   10
#define BOOT_BTN_PIN  0
#define MAX_REC_SEC   30
#define MIN_REC_MS    400

// Shared-bus mode: the library takes the bus only while it sends a command, so the pixel
// stream can go out by DMA on our own device on the same bus (lcd_dma.cpp, ui.ino flushCb).
Arduino_DataBus *bus = new Arduino_ESP32QSPI(LCD_CS, LCD_SCLK, LCD_SDIO0, LCD_SDIO1, LCD_SDIO2, LCD_SDIO3, true);
#define LCD_COL_OFFSET 6   // the panel's first visible column (also used by lcd_dma)
Arduino_CO5300 *panel = new Arduino_CO5300(bus, LCD_RESET, 0, LCD_WIDTH, LCD_HEIGHT, LCD_COL_OFFSET, 0, 0, 0);
TouchDrvCST92xx touch;
XPowersPMU pmu;
I2SClass i2s;
es8311_handle_t es8311 = nullptr;
bool pmuOk = false;
Preferences prefs;

// ---------------- shared state ----------------
// The audio/network task changes `state`; the UI loop (ui.ino) follows it.
volatile State state = BOOTING;
volatile bool talkHeld = false;
volatile bool stopPlayback = false;
volatile uint32_t touchedAt = 0;      // the last moment a finger was on the screen (set by ui.ino)
volatile float micLevel = 0;          // 0..1, drives the listening orb
volatile uint32_t replyEpoch = 0;     // bumps when more of the answer arrives
volatile uint32_t questionEpoch = 0;  // bumps when the transcript arrives
SemaphoreHandle_t dataLock;
String questionText, answerText, errorText;

std::vector<HistoryItem> historyItems;    // newest first
std::vector<NoteItem> noteItems;
volatile bool historyReady = false, notesReady = false;   // a fetch has finished
volatile bool historyFresh = false, notesFresh = false;   // new data for the screen
volatile bool wantHistory = false, wantNotes = false;
volatile bool serverOk = false;
volatile bool awayMode = false;       // connected through the phone's hotspot
volatile bool talkUlaw = false;       // this question uses 8-bit audio (away mode, or through the phone)
volatile bool wifiOff = false;
volatile bool netWorking = false;      // the network task is in the middle of something        // Wi-Fi is switched off because the phone carries everything

// timers, reminders and finished background jobs (see fetchEvents)
std::vector<AlarmItem> alarms;          // guarded by dataLock
std::vector<String> runningJobs;        // titles, guarded by dataLock
std::vector<String> firedIds, seenInbox, pendingAcks, pendingReads;
volatile bool wantEvents = false;
volatile int alertKind = 0;             // 0 none, 1 timer/reminder, 2 job finished, 3 morning briefing, 4 find my pendant
volatile bool alertRinging = false;
volatile uint32_t alertEpoch = 0;       // bumps when a new alert should show
String alertTitle, alertText, alertId;  // guarded by dataLock
volatile bool wantSpeakInbox = false;
volatile bool bargeIn = false;          // you held the screen while it was talking

// settings (saved in flash)
int setVolume = SPEAKER_VOLUME;
int setBrightness = 80;                // percent
int setSleepSec = 30;                  // 0 = never
bool setMic = true, setQuiet = false;

TaskHandle_t audioTaskHandle;
int16_t *recStereo = nullptr;
uint8_t *wavBuf = nullptr;
const size_t MAX_FRAMES = (size_t)SAMPLE_RATE * MAX_REC_SEC;

void loadSettings() {
  setVolume = prefs.getInt("vol", SPEAKER_VOLUME);
  setBrightness = prefs.getInt("bri", 80);
  setSleepSec = prefs.getInt("sleep", 30);
  setMic = prefs.getBool("mic", true);
  setQuiet = prefs.getBool("quiet", false);
}
void saveSetting(const char *key, int v) { prefs.putInt(key, v); }
void saveFlag(const char *key, bool v) { prefs.putBool(key, v); }

// The speech arrives at full digital loudness, so the speaker chip must never add gain on top
// (that clips the peaks: a harsh, too-close-to-the-mic sound). 100% = 0 dB, the loudest clean
// level; each step down is 0.4 dB quieter (0% = muted). Chip register: 0xBF = 0 dB, 0.5 dB steps.
void applyVolume() {
  if (!es8311) return;
  int v = constrain(setVolume, 0, 100);
  int reg = v == 0 ? 0 : 0xBF - (100 - v) * 4 / 5;
  es8311_dac_volume_reg_set(es8311, (uint8_t)reg);
}

// ---------------- audio ----------------
bool initAudio() {
  i2s.setPins(I2S_BCLK_PIN, I2S_WS_PIN, I2S_DOUT_PIN, I2S_DIN_PIN, I2S_MCLK_PIN);
  if (!i2s.begin(I2S_MODE_STD, SAMPLE_RATE, I2S_DATA_BIT_WIDTH_16BIT, I2S_SLOT_MODE_STEREO, I2S_STD_SLOT_BOTH)) {
    Serial.println("I2S init failed");
    return false;
  }
  es8311 = es8311_create(0, ES8311_ADDRRES_0);
  if (!es8311) { Serial.println("ES8311 create failed"); return false; }
  const es8311_clock_config_t clk = {
    .mclk_inverted = false, .sclk_inverted = false, .mclk_from_mclk_pin = true,
    .mclk_frequency = SAMPLE_RATE * 256, .sample_frequency = SAMPLE_RATE
  };
  if (es8311_init(es8311, &clk, ES8311_RESOLUTION_16, ES8311_RESOLUTION_16) != ESP_OK) { Serial.println("ES8311 init failed"); return false; }
  es8311_sample_frequency_config(es8311, clk.mclk_frequency, clk.sample_frequency);
  es8311_microphone_config(es8311, false);
  applyVolume();

  audio_hal_codec_config_t cfg = {
    .adc_input = AUDIO_HAL_ADC_INPUT_ALL,
    .codec_mode = AUDIO_HAL_CODEC_MODE_ENCODE,
    .i2s_iface = {
      .mode = AUDIO_HAL_MODE_SLAVE,
      .fmt = AUDIO_HAL_I2S_NORMAL,
      .samples = AUDIO_HAL_16K_SAMPLES,
      .bits = AUDIO_HAL_BIT_LENGTH_16BITS,
    },
  };
  uint32_t err = ESP_OK;
  err |= es7210_adc_init(&Wire, &cfg);
  err |= es7210_adc_config_i2s(cfg.codec_mode, &cfg.i2s_iface);
  err |= es7210_adc_set_gain((es7210_input_mics_t)(ES7210_INPUT_MIC1 | ES7210_INPUT_MIC2), (es7210_gain_value_t)MIC_GAIN);
  err |= es7210_adc_ctrl_state(cfg.codec_mode, AUDIO_HAL_CTRL_START);
  if (err != ESP_OK) { Serial.println("ES7210 init failed"); return false; }

  pinMode(PA, OUTPUT);
  digitalWrite(PA, LOW);   // amplifier off until we play something
  return true;
}

void putLE32(uint8_t *p, uint32_t v) { p[0] = v; p[1] = v >> 8; p[2] = v >> 16; p[3] = v >> 24; }
void putLE16(uint8_t *p, uint16_t v) { p[0] = v; p[1] = v >> 8; }
void writeWavHeader(uint8_t *h, uint32_t dataBytes) {
  memcpy(h, "RIFF", 4); putLE32(h + 4, 36 + dataBytes); memcpy(h + 8, "WAVEfmt ", 8);
  putLE32(h + 16, 16); putLE16(h + 20, 1); putLE16(h + 22, 1);
  putLE32(h + 24, SAMPLE_RATE); putLE32(h + 28, SAMPLE_RATE * 2); putLE16(h + 32, 2); putLE16(h + 34, 16);
  memcpy(h + 36, "data", 4); putLE32(h + 40, dataBytes);
}

// ---------------- safe updates ----------------
// After a wireless update the new firmware is on trial: it's kept only once it has reached the
// server. If it crashes or restarts before that, the pendant goes back to the previous version
// on its own, so a bad update can't leave it stuck offline.
extern "C" bool verifyRollbackLater() { return true; }   // the core (C code) asks this: we confirm it ourselves
void confirmFirmware() {
  static bool done = false;
  if (done) return;
  done = true;
  esp_ota_img_states_t st;
  const esp_partition_t *running = esp_ota_get_running_partition();
  if (running && esp_ota_get_state_partition(running, &st) == ESP_OK && st == ESP_OTA_IMG_PENDING_VERIFY)
    Serial.println("This update reached the server: keeping it");
  esp_ota_mark_app_valid_cancel_rollback();
}

// ---------------- networking ----------------
// Through the phone (Bluetooth) when it's linked and working, otherwise Wi-Fi.
bool viaPhone() { return bleLinked() && bleHealthy(); }
bool netReady() { return viaPhone() || WiFi.status() == WL_CONNECTED; }

bool waitForWifi() {   // the Wi-Fi task reconnects in the background
  for (int i = 0; i < 40 && !netReady(); i++) delay(250);
  return netReady();
}

void beginRequest(HTTPClient &http, WiFiClientSecure &client, const String &path) {
  client.setCACert(LE_ROOT_CAS);
  http.begin(client, String(SERVER_URL) + path);
  http.addHeader("Authorization", String("Bearer ") + DEVICE_TOKEN);
  http.setConnectTimeout(10000);
}

// Reads an HTTP response body as it arrives, undoing "chunked" transfer encoding.
struct BodyReader {
  Client *s;
  bool chunked;
  int32_t left = 0;
  bool done = false;
  BodyReader(Client *c, bool ch) : s(c), chunked(ch) {}

  bool rawRead(uint8_t *buf, size_t n, uint32_t timeoutMs) {
    size_t got = 0;
    uint32_t t0 = millis();
    while (got < n) {
      int avail = s->available();
      if (avail > 0) {
        int r = s->read(buf + got, min((size_t)avail, n - got));
        if (r > 0) { got += r; t0 = millis(); continue; }
      }
      if (!s->connected() && s->available() <= 0) return false;
      if (millis() - t0 > timeoutMs || stopPlayback) return false;
      delay(2);
    }
    return true;
  }

  bool nextChunk(uint32_t timeoutMs) {   // reads the "<hex size>\r\n" line
    char line[20];
    int n = 0;
    for (int guard = 0; guard < 3; guard++) {
      n = 0;
      uint8_t b;
      while (true) {
        if (!rawRead(&b, 1, timeoutMs)) return false;
        if (b == '\n') break;
        if (b != '\r' && n < 19) line[n++] = (char)b;
      }
      if (n > 0) break;   // skip the blank line that ends the previous chunk
    }
    line[n] = 0;
    left = strtol(line, nullptr, 16);
    if (left <= 0) { done = true; return false; }
    return true;
  }

  // Up to n bytes, whatever has arrived; 0 at the end of the body.
  size_t readSome(uint8_t *buf, size_t n, uint32_t timeoutMs) {
    if (chunked) {
      if (left == 0 && (done || !nextChunk(timeoutMs))) return 0;
      size_t take = min((size_t)left, n);
      if (!rawRead(buf, take, timeoutMs)) return 0;
      left -= take;
      return take;
    }
    uint32_t t0 = millis();
    while (s->available() <= 0) {
      if (!s->connected() || millis() - t0 > timeoutMs) return 0;
      delay(2);
    }
    int r = s->read(buf, min((size_t)s->available(), n));
    return r > 0 ? r : 0;
  }

  bool read(uint8_t *buf, size_t n, uint32_t timeoutMs) {
    if (!chunked) return rawRead(buf, n, timeoutMs);
    size_t got = 0;
    while (got < n) {
      if (left == 0 && (done || !nextChunk(timeoutMs))) return false;
      size_t take = min((size_t)left, n - got);
      if (!rawRead(buf + got, take, timeoutMs)) return false;
      got += take;
      left -= take;
    }
    return true;
  }
};
int readReply(BodyReader &rd, uint32_t tStart, String &question, String &answer, bool &gotAnswer);

String serverHost();

bool readLineFrom(Client &c, String &out, uint32_t timeoutMs) {
  out = "";
  uint32_t t0 = millis();
  while (millis() - t0 < timeoutMs) {
    if (c.available() > 0) {
      int ch = c.read();
      if (ch < 0) continue;
      if (ch == '\n') return true;
      if (ch != '\r') out += (char)ch;
      t0 = millis();
    } else if (!c.connected()) return false;
    else delay(2);
  }
  return false;
}

// Reads the status line and headers of a response. Returns the status (0 if none came).
int readResponseHead(Client &c, bool &chunked, int32_t &length, uint32_t timeoutMs) {
  String line;
  chunked = false;
  length = -1;
  if (!readLineFrom(c, line, timeoutMs) || line.length() < 12) return 0;
  int code = line.substring(9, 12).toInt();
  while (readLineFrom(c, line, 10000) && line.length()) {
    line.toLowerCase();
    if (line.startsWith("transfer-encoding:") && line.indexOf("chunked") > 0) chunked = true;
    if (line.startsWith("content-length:")) length = line.substring(15).toInt();
  }
  return code;
}

// A request through the phone: opens the tunnel and sends it. Leaves the tunnel open for the
// caller to read the body (then t.stop()). Returns the status, 0 if it didn't get through.
int phoneRequest(BleTunnel &t, const char *method, const String &path, const uint8_t *body, size_t len, const char *ctype,
                 bool &chunked, int32_t &length, uint32_t timeoutMs) {
  if (!t.connect(serverHost().c_str(), 443)) { bleNoteFailure(); return 0; }
  String req = String(method) + " " + path + " HTTP/1.1\r\nHost: " + serverHost() +
               "\r\nAuthorization: Bearer " DEVICE_TOKEN "\r\nConnection: close\r\nContent-Length: " + String((unsigned)len) +
               (ctype ? String("\r\nContent-Type: ") + ctype : String("")) + "\r\n\r\n";
  bool ok = t.write((const uint8_t *)req.c_str(), req.length()) == req.length();
  if (ok && len) ok = t.write(body, len) == len;
  int code = ok ? readResponseHead(t, chunked, length, timeoutMs) : 0;
  if (code <= 0) { t.stop(); bleNoteFailure(); }
  return code;
}

// A small request (JSON back), by Bluetooth through the phone or over Wi-Fi.
// method is "GET" or "POST" (with an empty body). body gets the response if the status is 200.
int serverRequest(const char *method, const String &path, String &body, uint32_t timeoutMs) {
  body = "";
  if (viaPhone()) {
    bool chunked; int32_t length;
    bleSetBusy(true);   // a faster link while this goes through
    uint32_t t0 = millis();
    int code = phoneRequest(bleNet, method, path, nullptr, 0, nullptr, chunked, length, timeoutMs);
    Serial.printf("Through the phone: %s %s -> %d (%u ms)\n", method, path.substring(0, path.indexOf('?') < 0 ? path.length() : path.indexOf('?')).c_str(), code, (unsigned)(millis() - t0));
    if (code == 200) {
      BodyReader rd(&bleNet, chunked);
      static uint8_t buf[512];
      size_t got;
      uint32_t bodyT0 = millis();
      while ((length < 0 || (int32_t)body.length() < length) && (got = rd.readSome(buf, sizeof(buf), timeoutMs)) > 0)
        body.concat((const char *)buf, got);
      if ((length >= 0 && (int32_t)body.length() < length) || millis() - bodyT0 > 1000)
        Serial.printf("  got %u of %d bytes in %u ms\n", (unsigned)body.length(), (int)length, (unsigned)(millis() - bodyT0));
    }
    if (code > 0) bleNet.stop();
    bleSetBusy(false);
    return code;
  }
  WiFiClientSecure client;
  HTTPClient http;
  beginRequest(http, client, path);
  http.setTimeout(timeoutMs);
  int code = strcmp(method, "GET") == 0 ? http.GET() : http.POST((uint8_t *)nullptr, 0);
  if (code == 200) body = http.getString();
  http.end();
  return code;
}

// Set the clock from the server when it's off (with Wi-Fi off there's no internet time).
void syncClock(time_t serverNow) {
  if (serverNow < 1700000000) return;
  time_t now = time(nullptr);
  if (now < 1700000000 || abs((long)(now - serverNow)) > 2) {
    struct timeval tv = { serverNow, 0 };
    settimeofday(&tv, nullptr);
  }
}

// G.711 mu-law: 8-bit audio at half the data, used in away mode (on the phone's hotspot)
static inline uint8_t ulawEncode(int16_t v) {
  int32_t x = v;
  uint8_t sign = 0;
  if (x < 0) { x = -x; sign = 0x80; }
  if (x > 32635) x = 32635;
  x += 0x84;
  int exp = 7;
  for (int32_t m = 0x4000; exp > 0 && !(x & m); m >>= 1) exp--;
  uint8_t mant = (x >> (exp + 3)) & 0x0F;
  return ~(sign | (exp << 4) | mant);
}
static inline int16_t ulawDecode(uint8_t b) {
  b = ~b;
  int exp = (b >> 4) & 7, mant = b & 0x0F;
  int32_t x = (((mant << 3) + 0x84) << exp) - 0x84;
  return (b & 0x80) ? -x : x;
}

void playUlaw(const uint8_t *u, size_t bytes) {   // 8-bit mu-law mono -> both speaker channels
  static int16_t stereo[1024];
  for (size_t i = 0; i < bytes; i += 512) {
    size_t n = min((size_t)512, bytes - i);
    for (size_t j = 0; j < n; j++) { int16_t v = ulawDecode(u[i + j]); stereo[2 * j] = v; stereo[2 * j + 1] = v; }
    i2s.write((uint8_t *)stereo, n * 4);
  }
}

void playPcm(const uint8_t *pcm, size_t bytes) {   // 16 kHz mono -> both speaker channels
  static int16_t stereo[1024];
  const int16_t *mono = (const int16_t *)pcm;
  size_t samples = bytes / 2;
  for (size_t i = 0; i < samples; i += 512) {
    size_t n = min((size_t)512, samples - i);
    for (size_t j = 0; j < n; j++) { stereo[2 * j] = mono[i + j]; stereo[2 * j + 1] = mono[i + j]; }
    i2s.write((uint8_t *)stereo, n * 4);
  }
}

void speakerSilence() {
  static int16_t zeros[1024] = { 0 };
  for (int i = 0; i < 8; i++) i2s.write((uint8_t *)zeros, sizeof(zeros));
}

// A soft two-note chime (for timers, reminders and finished jobs). Silent in quiet mode.
void playChime() {
  if (setQuiet && alertKind != 4) return;   // "find my pendant" rings even in quiet mode
  static int16_t stereo[1024];
  const float notes[2] = { 1046.5f, 1568.0f };   // C6 then G6
  const int lens[2] = { 2600, 5600 };             // samples at 16 kHz
  digitalWrite(PA, HIGH);
  delay(10);
  for (int k = 0; k < 2; k++) {
    float ph = 0, step = 2.0f * PI * notes[k] / SAMPLE_RATE;
    for (int i = 0; i < lens[k]; i += 512) {
      int n = min(512, lens[k] - i);
      for (int j = 0; j < n; j++) {
        float t = (float)(i + j) / lens[k];
        float env = min(1.0f, (i + j) / 80.0f) * expf(-4.0f * t);
        int16_t v = (int16_t)(9000.0f * env * (sinf(ph) + 0.25f * sinf(2 * ph)));
        ph += step;
        stereo[2 * j] = v; stereo[2 * j + 1] = v;
      }
      i2s.write((uint8_t *)stereo, n * 4);
    }
  }
  speakerSilence();
  digitalWrite(PA, LOW);
}

void showError(const String &why) {
  xSemaphoreTake(dataLock, portMAX_DELAY);
  errorText = why;
  xSemaphoreGive(dataLock);
  state = SHOW_ERROR;
}

void fetchHistory() {
  String body;
  int code = serverRequest("GET", "/v1/history?limit=30", body, 15000);
  serverOk = code == 200;
  JsonDocument doc;
  DeserializationError bad = code == 200 ? deserializeJson(doc, body) : DeserializationError(DeserializationError::EmptyInput);
  if (bad) {
    Serial.printf("History didn't load: status %d, %u bytes, %s\n", code, (unsigned)body.length(), bad.c_str());
    historyReady = true; historyFresh = true; return;
  }
  Serial.printf("History: %u bytes, %u items\n", (unsigned)body.length(), (unsigned)doc["items"].size());
  std::vector<HistoryItem> items;
  for (JsonObject it : doc["items"].as<JsonArray>()) {
    items.push_back(HistoryItem{ String((const char *)(it["q"] | "")), String((const char *)(it["a"] | "")), (time_t)it["t"].as<long>() });
  }
  xSemaphoreTake(dataLock, portMAX_DELAY);
  historyItems = items;
  xSemaphoreGive(dataLock);
  historyReady = true;
  historyFresh = true;
}

void fetchNotes() {
  String body;
  int code = serverRequest("GET", "/v1/notes", body, 15000);
  serverOk = code == 200;
  JsonDocument doc;
  if (code != 200 || deserializeJson(doc, body)) { notesReady = true; notesFresh = true; return; }
  std::vector<NoteItem> items;
  for (JsonObject it : doc["items"].as<JsonArray>()) {
    items.push_back(NoteItem{ String((const char *)(it["text"] | "")), String((const char *)(it["meta"] | "")) });
  }
  xSemaphoreTake(dataLock, portMAX_DELAY);
  noteItems = items;
  xSemaphoreGive(dataLock);
  notesReady = true;
  notesFresh = true;
}

// ---------------- the audio + network task ----------------
// ---- streaming upload: connect and send your voice while you are still talking ----
static WiFiClientSecure talkClient;
// A question over Wi-Fi needs a secure connection, and setting one up takes ~3 s on this chip.
// So one is kept ready ("warm") while idle on Wi-Fi: a question uses it at once, and it's
// renewed before the server would drop it as idle.
#define WARM_MAX_MS 240000UL
static uint32_t warmAt = 0;             // when the warm connection was opened (0 = none)
static volatile bool talkActive = false;
static volatile uint32_t lastTalkEnd = 0;
static Client *talkConn = &talkClient;   // this question's connection: Wi-Fi, or the phone (bleTalk)
volatile size_t recFrames = 0;        // frames captured so far
volatile bool recDone = false, uploadAbort = false;
volatile int uploadResult = 0;        // 0 working, 1 sent, -1 failed
char uploadError[96] = "";

String serverHost() {
  String h = SERVER_URL;
  h.replace("https://", "");
  int slash = h.indexOf('/');
  return slash >= 0 ? h.substring(0, slash) : h;
}

bool writeAll(const uint8_t *d, size_t n) {
  size_t off = 0;
  uint32_t t0 = millis();
  while (off < n) {
    int w = talkConn->write(d + off, n - off);
    if (w > 0) { off += w; t0 = millis(); }
    else {
      if (!talkConn->connected() || millis() - t0 > 10000 || uploadAbort) return false;
      delay(2);
    }
  }
  return true;
}

bool writeChunk(const uint8_t *d, size_t n) {   // one piece of a chunked HTTP body
  char head[12];
  int hl = snprintf(head, sizeof(head), "%x\r\n", (unsigned)n);
  return writeAll((const uint8_t *)head, hl) && (n == 0 || writeAll(d, n)) && writeAll((const uint8_t *)"\r\n", 2);
}

TaskHandle_t uploaderHandle;

void uploadOnce();
bool warmUsable() {
  return warmAt && millis() - warmAt < WARM_MAX_MS && talkClient.connected();
}

// Keep the warm connection ready (runs in the uploader task, between questions).
void keepWarm() {
  bool wanted = !viaPhone() && WiFi.status() == WL_CONNECTED && state == IDLE && !talkHeld && !talkActive &&
                millis() - lastTalkEnd > 3000;
  if (!wanted) {
    if (warmAt && !talkActive) { talkClient.stop(); warmAt = 0; }   // e.g. the phone took over
    return;
  }
  if (warmUsable()) return;
  if (warmAt) talkClient.stop();
  warmAt = 0;
  talkClient.setCACert(LE_ROOT_CAS);
  talkClient.setHandshakeTimeout(10);
  uint32_t t0 = millis();
  if (talkClient.connect(serverHost().c_str(), 443, 8000)) {
    warmAt = millis();
    Serial.printf("Connection ready for the next question (%u ms)\n", (unsigned)(millis() - t0));
  }
}

void uploaderTask(void *) {   // created once at startup; woken for each question
  for (;;) {
    if (ulTaskNotifyTake(pdTRUE, pdMS_TO_TICKS(1000))) uploadOnce();
    else keepWarm();
  }
}

void uploadOnce() {
  static int16_t mono[2048];
  static uint8_t ulaw[2048];
  uint32_t t0 = millis();
  String host = serverHost();
  uploadError[0] = 0;
  bool ok;
  if (talkConn == &bleTalk) {
    ok = bleTalk.connect(host.c_str(), 443);
    if (!ok) snprintf(uploadError, sizeof(uploadError), "the phone couldn't reach the server");
  } else {
    if (warmUsable()) {
      ok = true;   // ready and waiting: no setup delay
      Serial.println("Using the ready connection");
    } else {
      if (warmAt) talkClient.stop();
      talkClient.setCACert(LE_ROOT_CAS);
      talkClient.setHandshakeTimeout(10);
      ok = WiFi.status() == WL_CONNECTED && talkClient.connect(host.c_str(), 443, 8000);
      if (!ok) talkClient.lastError(uploadError, sizeof(uploadError));
    }
    warmAt = 0;   // used up: this question's request closes it
  }
  if (ok) Serial.printf("Connected to server%s in %u ms\n", talkConn == &bleTalk ? " through the phone" : "", (unsigned)(millis() - t0));
  else Serial.printf("Connect failed after %u ms: %s\n", (unsigned)(millis() - t0), uploadError);
  if (ok) {
    String req = String("POST /v1/talk?raw=1") + (talkUlaw ? "&codec=ulaw" : "") + " HTTP/1.1\r\nHost: " + host +
                 "\r\nAuthorization: Bearer " DEVICE_TOKEN
                 "\r\nContent-Type: application/octet-stream\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n";
    ok = writeAll((const uint8_t *)req.c_str(), req.length());
  }
  size_t sent = 0;
  while (ok) {
    if (uploadAbort) { ok = false; break; }
    size_t have = recFrames;
    if (have > sent) {
      size_t n = min(have - sent, (size_t)2048);
      if (talkUlaw) {
        for (size_t i = 0; i < n; i++) ulaw[i] = ulawEncode(recStereo[2 * (sent + i)]);   // left microphone
        ok = writeChunk(ulaw, n);
      } else {
        for (size_t i = 0; i < n; i++) mono[i] = recStereo[2 * (sent + i)];   // left microphone
        ok = writeChunk((const uint8_t *)mono, n * 2);
      }
      sent += n;
      continue;
    }
    if (recDone) { ok = writeChunk(nullptr, 0); break; }
    delay(10);
  }
  if (!ok && !uploadError[0]) snprintf(uploadError, sizeof(uploadError), "send failed after %u frames", (unsigned)sent);
  uploadResult = ok ? 1 : -1;
}

bool readLine(String &out, uint32_t timeoutMs) { return readLineFrom(*talkConn, out, timeoutMs); }

void handleTalk() {
  struct Busy {   // marks a question in progress, on every way out of here
    Busy() { talkActive = true; }
    ~Busy() { talkActive = false; lastTalkEnd = millis(); }
  } busy;
  static int16_t chunk[1024];   // 512 stereo frames = 32 ms
  recFrames = 0; recDone = false; uploadAbort = false; uploadResult = 0;
  bool phone = viaPhone();
  talkConn = phone ? (Client *)&bleTalk : (Client *)&talkClient;
  talkUlaw = awayMode || phone;   // 8-bit audio: half the data (full quality stutters over Bluetooth)
  if (phone) { bleSetBusy(true); Serial.println("Talking through the phone (Bluetooth)"); }
  else if (talkUlaw) Serial.println("Away mode: 8-bit audio");
  Serial.printf("Free internal memory %u KB (largest block %u KB), PSRAM %u KB\n",
                (unsigned)(heap_caps_get_free_size(MALLOC_CAP_INTERNAL) / 1024),
                (unsigned)(heap_caps_get_largest_free_block(MALLOC_CAP_INTERNAL) / 1024),
                (unsigned)(heap_caps_get_free_size(MALLOC_CAP_SPIRAM) / 1024));
  xTaskNotifyGive(uploaderHandle);

  for (int i = 0; i < 3; i++) i2s.readBytes((char *)chunk, sizeof(chunk));  // drop stale audio and the touch click
  size_t frames = 0;
  uint32_t t0 = millis();
  while (talkHeld && frames < MAX_FRAMES) {
    size_t got = i2s.readBytes((char *)chunk, sizeof(chunk)) / 4;
    if (got == 0) continue;
    size_t n = min(got, MAX_FRAMES - frames);
    memcpy(recStereo + frames * 2, chunk, n * 4);
    frames += n;
    recFrames = frames;
    int32_t peak = 0;
    for (size_t i = 0; i < n * 2; i++) peak = max(peak, (int32_t)abs(chunk[i]));
    micLevel = min(1.0f, peak / 8000.0f);
  }
  micLevel = 0;
  uint32_t heldMs = millis() - t0;
  uint32_t released = millis();
  if (heldMs < MIN_REC_MS) {   // a tap, not a question: cancel the upload
    uploadAbort = true;
    for (int i = 0; i < 1500 && uploadResult == 0; i++) delay(10);
    talkConn->stop();
    if (phone) bleSetBusy(false);
    state = IDLE;
    return;
  }
  recDone = true;
  Serial.printf("Recorded %u ms\n", (unsigned)heldMs);

  xSemaphoreTake(dataLock, portMAX_DELAY);
  questionText = ""; answerText = ""; errorText = "";
  xSemaphoreGive(dataLock);
  questionEpoch++;
  state = THINKING;

  for (int i = 0; i < 2000 && uploadResult == 0; i++) delay(10);   // up to 20 s
  Serial.printf("Upload %s %u ms after you let go\n", uploadResult == 1 ? "finished" : "FAILED", (unsigned)(millis() - released));

  // Fast path: the answer comes back on the connection we streamed on.
  int code = 0;
  bool chunked = false;
  if (uploadResult == 1) {
    String line;
    if (readLine(line, 30000) && line.length() >= 12) code = line.substring(9, 12).toInt();
    else Serial.printf("No reply status (got \"%s\")\n", line.c_str());
    while (readLine(line, 10000) && line.length()) {
      line.toLowerCase();
      if (line.startsWith("transfer-encoding:") && line.indexOf("chunked") > 0) chunked = true;
    }
  } else {
    uploadAbort = true;
    for (int i = 0; i < 1500 && uploadResult == 0; i++) delay(10);
    Serial.printf("Streaming upload failed: %s\n", uploadError);
  }

  // Fallback: send the whole recording in one request (slower, but reliable).
  HTTPClient http;
  WiFiClientSecure fallbackClient;
  Client *body = talkConn;
  if (phone && code != 200 && code != 401 && code != 503) {
    talkConn->stop();
    bleSetBusy(false);
    if (code <= 0) {   // the link itself failed (a server error isn't the phone's fault)
      bleNoteFailure();
      showError("Couldn't reach the server through your phone.");
    } else showError("The server had a problem. Try again.");
    return;
  }
  if (code != 200 && code != 401 && code != 503) {
    talkClient.stop();
    if (!waitForWifi()) { showError("No Wi-Fi. Swipe down to check Wi-Fi."); return; }
    Serial.println("Sending the whole recording instead");
    talkUlaw = false;   // the fallback always uses full-quality audio
    int16_t *mono = (int16_t *)(wavBuf + 44);
    for (size_t i = 0; i < frames; i++) mono[i] = recStereo[2 * i];
    writeWavHeader(wavBuf, frames * 2);
    beginRequest(http, fallbackClient, "/v1/talk");
    http.addHeader("Content-Type", "audio/wav");
    http.setTimeout(30000);
    const char *wantHeaders[] = { "Transfer-Encoding" };
    http.collectHeaders(wantHeaders, 1);
    code = http.POST(wavBuf, 44 + frames * 2);
    chunked = http.header("Transfer-Encoding").equalsIgnoreCase("chunked");
    body = http.getStreamPtr();
  }
  if (code != 200) {
    talkConn->stop();
    http.end();
    if (phone) bleSetBusy(false);
    Serial.printf("Server: %d\n", code);
    serverOk = false;
    if (code == 401) showError("The device token doesn't match the server.");
    else if (code == 503) showError("The server has no Claude API key yet.");
    else if (code <= 0) showError("Can't reach the server.");
    else showError("Server error " + String(code) + ".");
    return;
  }
  serverOk = true;
  BodyReader rd(body, chunked);
  String question, answer;
  bool gotAnswer = false;
  int how = readReply(rd, released, question, answer, gotAnswer);
  talkConn->stop(); http.end();
  if (phone) bleSetBusy(false);
  if (how == 2) { state = SHOW_ERROR; return; }
  if (!gotAnswer && !stopPlayback) { showError(how == 0 ? "No answer came back." : "The connection dropped."); return; }

  if (gotAnswer) {
    xSemaphoreTake(dataLock, portMAX_DELAY);
    historyItems.insert(historyItems.begin(), HistoryItem{ question, answer, time(nullptr) });
    if (historyItems.size() > 30) historyItems.pop_back();
    xSemaphoreGive(dataLock);
  }
  wantEvents = true;   // a timer or background job may have just been set
  holdAnswer();
}

// Keep the answer up a little after the audio ends (longer in quiet mode), so you can read it and
// ask a follow-up. Never leave while a finger is down: that may be the start of a hold to talk.
void holdAnswer() {
  uint32_t t0 = millis(), holdMs = setQuiet ? 12000 : 8000;
  while (!stopPlayback && !talkHeld && (millis() - t0 < holdMs || millis() - touchedAt < 600)) delay(50);
  if (state == SPEAKING || state == THINKING) state = IDLE;
}

// Reads the frames of a spoken answer (see talk.py), shows the text and plays the audio.
// Returns 0 finished, 1 stopped or cut off, 2 the server sent an error (errorText is set).
int readReply(BodyReader &rd, uint32_t tStart, String &question, String &answer, bool &gotAnswer) {
  static uint8_t *payload = nullptr;
  const size_t PAYLOAD_MAX = 65536;
  if (!payload) payload = (uint8_t *)ps_malloc(PAYLOAD_MAX);
  bool speakerOn = false, finished = false;
  uint32_t gaps = 0, gapMs = 0;   // times the sound had to wait for data (you hear it cut out)
  stopPlayback = false;

  while (!stopPlayback) {
    uint8_t h[4];
    uint32_t waitT0 = millis();
    if (!rd.read(h, 4, 60000)) break;
    uint32_t n = h[1] | (h[2] << 8) | ((uint32_t)h[3] << 16);
    if (n > PAYLOAD_MAX || (n && !rd.read(payload, n, 30000))) break;
    char kind = (char)h[0];
    uint32_t waited = millis() - waitT0;
    if (speakerOn && kind == 'A' && waited > 200) { gaps++; gapMs += waited; }
    if (kind == 'T' || kind == 'S' || kind == 'E') {
      String text;
      text.concat((const char *)payload, n);
      xSemaphoreTake(dataLock, portMAX_DELAY);
      if (kind == 'T') { question = text; questionText = text; }
      else if (kind == 'S') { if (answer.length()) answer += ' '; answer += text; answerText = answer; }
      else errorText = text;
      xSemaphoreGive(dataLock);
      if (kind == 'T') questionEpoch++;
      if (kind == 'S') {
        if (!gotAnswer) Serial.printf("First sentence after %u ms\n", (unsigned)(millis() - tStart));
        gotAnswer = true;
        replyEpoch++;
        state = SPEAKING;
      }
      if (kind == 'E') { if (speakerOn) { speakerSilence(); digitalWrite(PA, LOW); } return 2; }
    } else if (kind == 'A') {
      if (setQuiet) continue;
      if (!speakerOn) { digitalWrite(PA, HIGH); delay(10); speakerOn = true; }
      if (talkUlaw) playUlaw(payload, n); else playPcm(payload, n);
    } else if (kind == 'D') {
      finished = true;
      break;
    }
  }
  if (speakerOn) { speakerSilence(); digitalWrite(PA, LOW); }
  Serial.printf("Reply done in %u ms (%s), sound waited %u times (%u ms)\n", (unsigned)(millis() - tStart),
                finished ? "complete" : stopPlayback ? "stopped" : "cut off", (unsigned)gaps, (unsigned)gapMs);
  return finished ? 0 : 1;
}

// ---------------- timers, reminders, finished jobs ----------------
bool contains(const std::vector<String> &v, const String &x) {
  for (auto &e : v) if (e == x) return true;
  return false;
}

void raiseAlert(int kind, const String &id, const String &title, const String &text) {
  xSemaphoreTake(dataLock, portMAX_DELAY);
  alertTitle = title; alertText = text; alertId = id;
  xSemaphoreGive(dataLock);
  alertKind = kind;
  alertRinging = true;
  alertEpoch++;
  Serial.printf("Alert: %s - %s\n", title.c_str(), text.c_str());
}

void dismissAlert() {   // called by the screen
  if (alertKind == 2 || alertKind == 3) { xSemaphoreTake(dataLock, portMAX_DELAY); pendingReads.push_back(alertId); xSemaphoreGive(dataLock); }
  alertRinging = false;
  alertKind = 0;
}

void fetchEvents() {
  // tell the server how the pendant is doing (the phone app shows it)
  bool phone = viaPhone();
  String path = String("/v1/events?fw=") + FW_BUILD + "&bat=" + uiBatteryPct() + "&chg=" + (uiCharging() ? 1 : 0) +
                "&away=" + (awayMode && !phone ? 1 : 0) + "&ble=" + (phone ? 1 : 0) +
                "&rssi=" + (phone ? 0 : WiFi.RSSI());
  String body;
  int code = serverRequest("GET", path, body, 10000);
  serverOk = code == 200;
  if (serverOk) confirmFirmware();
  JsonDocument doc;
  if (code != 200 || deserializeJson(doc, body)) return;   // keep what we had: alarms still ring offline
  syncClock((time_t)(doc["now"] | 0L));
  std::vector<AlarmItem> list;
  xSemaphoreTake(dataLock, portMAX_DELAY);
  std::vector<String> fired = firedIds;
  xSemaphoreGive(dataLock);
  for (JsonObject a : doc["alarms"].as<JsonArray>()) {
    String id = (const char *)(a["id"] | "");
    if (contains(fired, id)) continue;
    list.push_back(AlarmItem{ id, String((const char *)(a["label"] | "")), String((const char *)(a["kind"] | "timer")), (time_t)a["at"].as<long>() });
  }
  std::vector<String> jobs;
  for (JsonVariant j : doc["jobs"].as<JsonArray>()) jobs.push_back(String((const char *)(j | "")));
  xSemaphoreTake(dataLock, portMAX_DELAY);
  alarms = list;
  runningJobs = jobs;
  xSemaphoreGive(dataLock);
  if (doc["find"] | false) { raiseAlert(4, "", "Here I am", "Your phone asked me to chime."); return; }   // find my pendant
  for (JsonObject it : doc["inbox"].as<JsonArray>()) {   // a background job finished
    String id = (const char *)(it["id"] | "");
    if (contains(seenInbox, id) || alertKind) continue;
    seenInbox.push_back(id);
    if (seenInbox.size() > 40) seenInbox.erase(seenInbox.begin());
    bool brief = String((const char *)(it["kind"] | "job")) == "briefing";
    raiseAlert(brief ? 3 : 2, id, String((const char *)(it["title"] | "Done")), String((const char *)(it["text"] | "")));
    break;   // one at a time
  }
}

void checkAlarms() {
  time_t now = time(nullptr);
  if (now < 1700000000) return;   // clock not set yet
  xSemaphoreTake(dataLock, portMAX_DELAY);
  AlarmItem due{ "", "", "", 0 };
  for (size_t i = 0; i < alarms.size(); i++) {
    if (alarms[i].at <= now) { due = alarms[i]; alarms.erase(alarms.begin() + i); break; }
  }
  if (due.id.length()) {
    firedIds.push_back(due.id);
    if (firedIds.size() > 40) firedIds.erase(firedIds.begin());
    pendingAcks.push_back(due.id);
  }
  xSemaphoreGive(dataLock);
  if (!due.id.length()) return;
  if (now - due.at > 600) return;   // missed long ago (pendant was off): don't ring now
  bool timer = due.kind == "timer";
  raiseAlert(1, due.id, timer ? String("Time's up") : String("Reminder"), due.label);
}

void sendAcks() {   // tell the server which alarms rang and which results were seen
  while (true) {
    String path;
    xSemaphoreTake(dataLock, portMAX_DELAY);
    if (!pendingAcks.empty()) { path = "/v1/alarms/" + pendingAcks.front() + "/done"; pendingAcks.erase(pendingAcks.begin()); }
    else if (!pendingReads.empty()) { path = "/v1/inbox/" + pendingReads.front() + "/read"; pendingReads.erase(pendingReads.begin()); }
    xSemaphoreGive(dataLock);
    if (!path.length()) return;
    String ignored;
    serverRequest("POST", path, ignored, 10000);
  }
}

// Read a finished job's result out loud (the server marks it as seen).
void speakInbox() {
  String id;
  xSemaphoreTake(dataLock, portMAX_DELAY);
  id = alertId;
  xSemaphoreGive(dataLock);
  if (!waitForWifi()) { showError("No Wi-Fi. Swipe down to check Wi-Fi."); return; }
  state = THINKING;
  bool phone = viaPhone();
  talkUlaw = awayMode || phone;
  String path = "/v1/speak?id=" + id + (talkUlaw ? "&codec=ulaw" : "");
  WiFiClientSecure client;
  HTTPClient http;
  int code;
  bool chunked = false;
  if (phone) {
    bleSetBusy(true);
    int32_t length;
    code = phoneRequest(bleTalk, "POST", path, nullptr, 0, nullptr, chunked, length, 30000);
  } else {
    beginRequest(http, client, path);
    http.setTimeout(30000);
    const char *wantHeaders[] = { "Transfer-Encoding" };
    http.collectHeaders(wantHeaders, 1);
    code = http.POST((uint8_t *)nullptr, 0);
    chunked = http.header("Transfer-Encoding").equalsIgnoreCase("chunked");
  }
  if (code != 200) {
    if (phone) { bleTalk.stop(); bleSetBusy(false); } else http.end();
    showError(code == 404 ? "That result is gone." : "Can't reach the server.");
    return;
  }
  xSemaphoreTake(dataLock, portMAX_DELAY);
  questionText = ""; answerText = "";
  xSemaphoreGive(dataLock);
  BodyReader rd(phone ? (Client *)&bleTalk : (Client *)http.getStreamPtr(), chunked);
  String title, text;
  bool got = false;
  int how = readReply(rd, millis(), title, text, got);
  if (phone) { bleTalk.stop(); bleSetBusy(false); } else http.end();
  if (how == 2) { state = SHOW_ERROR; return; }
  holdAnswer();
  if (state != IDLE && state != SHOW_ERROR && state != LISTENING) state = IDLE;   // LISTENING: you interrupted
}

// ---------------- wireless updates ----------------
volatile bool wantUpdateCheck = false, wantUpdateInstall = false;
volatile int updateState = 0;   // 0 not checked, 1 checking, 2 up to date, 3 available, 4 installing, 5 failed
volatile int updatePct = 0;

bool fetchFirmwareInfo(String &build, uint32_t &size, String &md5) {
  String body;
  int code = serverRequest("GET", "/v1/firmware", body, 15000);
  JsonDocument doc;
  if (code != 200 || deserializeJson(doc, body)) return false;
  build = (const char *)(doc["build"] | "");
  size = doc["size"] | 0;
  md5 = (const char *)(doc["md5"] | "");
  return true;
}

void checkUpdate(bool install) {
  updateState = 1;
  String build, md5;
  uint32_t size = 0;
  if (!waitForWifi() || !fetchFirmwareInfo(build, size, md5)) { updateState = 5; return; }
  if (!build.length() || build == FW_BUILD || size == 0) { updateState = 2; return; }
  updateState = 3;
  Serial.printf("Update available: %s (this is %s)\n", build.c_str(), FW_BUILD);
  if (!install) return;

  updateState = 4;
  updatePct = 0;
  state = UPDATING;
  if (viaPhone()) {   // through the phone: slower (a minute or two), but no Wi-Fi needed
    bleSetBusy(true);
    bool chunked; int32_t length;
    int code = phoneRequest(bleNet, "GET", "/v1/firmware/pendant.bin", nullptr, 0, nullptr, chunked, length, 30000);
    if (code != 200 || !Update.begin(size)) {
      Serial.printf("Update download failed: %d %s\n", code, Update.errorString());
      if (code > 0) bleNet.stop();
      bleSetBusy(false); updateState = 5; state = IDLE; return;
    }
    Update.setMD5(md5.c_str());
    BodyReader rd(&bleNet, chunked);
    static uint8_t buf[2048];
    size_t written = 0, got;
    while (written < size && (got = rd.readSome(buf, sizeof(buf), 20000)) > 0) {
      if (Update.write(buf, got) != got) break;
      written += got;
      updatePct = (int)(written * 100 / size);
    }
    bleNet.stop();
    bleSetBusy(false);
    if (written == size && Update.end()) {
      Serial.println("Update installed. Restarting.");
      delay(800);
      ESP.restart();
    }
    Serial.printf("Update failed after %u of %u bytes: %s\n", (unsigned)written, (unsigned)size, Update.errorString());
    Update.abort();
    updateState = 5;
    state = IDLE;
    return;
  }
  WiFiClientSecure client;
  HTTPClient http;
  beginRequest(http, client, "/v1/firmware/pendant.bin");
  http.setTimeout(30000);
  int code = http.GET();
  if (code != 200 || !Update.begin(size)) {
    Serial.printf("Update download failed: %d %s\n", code, Update.errorString());
    http.end(); updateState = 5; state = IDLE; return;
  }
  Update.setMD5(md5.c_str());
  Update.onProgress([](size_t done, size_t total) { updatePct = total ? (int)(done * 100 / total) : 0; });
  size_t written = Update.writeStream(*http.getStreamPtr());
  http.end();
  if (written == size && Update.end()) {
    Serial.println("Update installed. Restarting.");
    delay(800);
    ESP.restart();
  }
  Serial.printf("Update failed: %s\n", Update.errorString());
  Update.abort();
  updateState = 5;
  state = IDLE;
}

void audioTask(void *) {
  for (;;) {
    if (ulTaskNotifyTake(pdTRUE, pdMS_TO_TICKS(200))) handleTalk();
    while (bargeIn) {   // interrupted mid-answer: the old answer has stopped, start listening
      bargeIn = false;
      if (talkHeld) { Serial.println("Interrupted: listening"); state = LISTENING; handleTalk(); }
      else if (state == LISTENING) {   // let go before the old answer had stopped: nothing to record
        Serial.println("Interrupted: let go early");
        state = IDLE;
      }
    }
    checkAlarms();
    if (wantSpeakInbox) { wantSpeakInbox = false; speakInbox(); }
    // ring every few seconds for up to a minute, while nothing else is using the speaker
    static uint32_t lastChime = 0, ringStart = 0, lastEpoch = 0;
    static int chimes = 0;
    if (alertEpoch != lastEpoch) { lastEpoch = alertEpoch; ringStart = millis(); lastChime = 0; chimes = 0; }
    if (alertRinging && state == IDLE && millis() - lastChime > 3000) {
      if (millis() - ringStart > 45000 || ++chimes > 12) alertRinging = false;   // never more than ~45 s
      else {
        playChime();
        lastChime = millis();
        if (alertKind == 3) alertRinging = false;   // the morning briefing chimes just once
      }
    }
  }
}

// Server check-ins, history, notes and updates run here, on their own, so the audio task is
// always free the instant you press to talk (a check-in can take a second or more).
void netTask(void *) {
  for (;;) {
    delay(100);
    // check for new timers and finished jobs: right after a question, every 30 s while a
    // background job is running, otherwise every minute (every 10 in away mode, to save the
    // phone's data). Timers set from the phone and "find my pendant" arrive this way.
    static uint32_t lastEvents = 0;
    bool jobsRunning;
    xSemaphoreTake(dataLock, portMAX_DELAY);
    jobsRunning = !runningJobs.empty();
    bool acks = !pendingAcks.empty() || !pendingReads.empty();
    xSemaphoreGive(dataLock);
    uint32_t every = jobsRunning ? 30000 : acks ? 5000 : awayMode ? 600000 : 60000;
    if (bleTakeNudge()) wantEvents = true;   // the phone says something changed
    bool netOk = netReady() && state == IDLE && !talkHeld;
    netWorking = true;
    if (netOk && (wantEvents || lastEvents == 0 || millis() - lastEvents > every)) {
      wantEvents = false;
      lastEvents = millis();
      fetchEvents();
      sendAcks();
    }
    if (wantHistory) { wantHistory = false; if (waitForWifi()) fetchHistory(); else { historyReady = true; historyFresh = true; } }
    if (wantNotes) { wantNotes = false; if (waitForWifi()) fetchNotes(); else { notesReady = true; notesFresh = true; } }
    if (wantUpdateInstall) { wantUpdateInstall = false; wantUpdateCheck = false; checkUpdate(true); }
    if (wantUpdateCheck) { wantUpdateCheck = false; checkUpdate(false); }
    netWorking = false;
  }
}

// ---------------- Wi-Fi networks + setup hotspot ----------------
#define MAX_SAVED_NETS 6
#define SETUP_AP_NAME "Pendant-Setup"
Preferences netPrefs;
WiFiMulti wifiMulti;
WebServer web(80);
DNSServer dns;
volatile bool portalActive = false;
volatile bool portalOpenRequest = false, portalCloseRequest = false;
String scanOptions;

bool defaultNetSet() { return strcmp(WIFI_SSID, "your-wifi-name") != 0 && strlen(WIFI_SSID) > 0; }
int savedCount() { return netPrefs.getInt("n", 0); }
String savedSsid(int i) { return netPrefs.getString(("s" + String(i)).c_str(), ""); }
String savedPass(int i) { return netPrefs.getString(("p" + String(i)).c_str(), ""); }

// Away mode: one saved network can be marked as the phone's hotspot. The pendant uses it
// only when no other saved Wi-Fi is around, and switches back once one is.
String phoneSsid() { return netPrefs.getString("phone", ""); }
bool isPhone(const String &ssid) { String p = phoneSsid(); return p.length() && ssid == p; }
void setPhone(const String &ssid) { netPrefs.putString("phone", ssid); }

String passFor(const String &ssid) {
  for (int i = 0; i < savedCount(); i++) if (savedSsid(i) == ssid) return savedPass(i);
  if (defaultNetSet() && ssid == WIFI_SSID) return WIFI_PASS;
  return "";
}

std::vector<String> knownNetworks() {
  std::vector<String> v;
  if (defaultNetSet()) v.push_back(WIFI_SSID);
  for (int i = 0; i < savedCount(); i++) {
    String s = savedSsid(i);
    bool dup = false;
    for (auto &x : v) if (x == s) dup = true;
    if (s.length() && !dup) v.push_back(s);
  }
  return v;
}

void loadNetworks() {
  wifiMulti.APlistClean();
  if (defaultNetSet()) wifiMulti.addAP(WIFI_SSID, WIFI_PASS);
  for (int i = 0; i < savedCount(); i++) {
    String ss = savedSsid(i), pw = savedPass(i);
    if (ss.length()) wifiMulti.addAP(ss.c_str(), pw.length() ? pw.c_str() : nullptr);
  }
}

void saveNetwork(const String &ssid, const String &pass) {
  int n = savedCount();
  int slot = -1;
  for (int i = 0; i < n; i++) if (savedSsid(i) == ssid) slot = i;
  if (slot < 0) {
    if (n >= MAX_SAVED_NETS) {   // full: drop the oldest
      for (int i = 1; i < n; i++) {
        netPrefs.putString(("s" + String(i - 1)).c_str(), savedSsid(i));
        netPrefs.putString(("p" + String(i - 1)).c_str(), savedPass(i));
      }
      slot = n - 1;
    } else {
      slot = n;
      netPrefs.putInt("n", n + 1);
    }
  }
  netPrefs.putString(("s" + String(slot)).c_str(), ssid);
  netPrefs.putString(("p" + String(slot)).c_str(), pass);
}

void forgetNetwork(int idx) {
  int n = savedCount();
  if (idx < 0 || idx >= n) return;
  if (isPhone(savedSsid(idx))) setPhone("");
  for (int i = idx + 1; i < n; i++) {
    netPrefs.putString(("s" + String(i - 1)).c_str(), savedSsid(i));
    netPrefs.putString(("p" + String(i - 1)).c_str(), savedPass(i));
  }
  netPrefs.remove(("s" + String(n - 1)).c_str());
  netPrefs.remove(("p" + String(n - 1)).c_str());
  netPrefs.putInt("n", n - 1);
}

String htmlEscape(const String &in) {
  String o;
  for (size_t i = 0; i < in.length(); i++) {
    char c = in[i];
    if (c == '<') o += "&lt;"; else if (c == '>') o += "&gt;"; else if (c == '&') o += "&amp;";
    else if (c == '"') o += "&quot;"; else o += c;
  }
  return o;
}

const char PAGE_HEAD[] PROGMEM = R"HTML(<!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Pendant Wi-Fi</title><style>
body{font-family:-apple-system,system-ui,sans-serif;background:#111;color:#eee;margin:0;padding:24px;max-width:480px}
h1{font-size:22px;font-weight:600}h2{font-size:16px;margin-top:28px;color:#aaa;font-weight:500}
select,input,button{width:100%;box-sizing:border-box;font-size:17px;padding:12px;margin:6px 0;border-radius:10px;border:1px solid #444;background:#1d1d1f;color:#eee}
button{background:#2f7de1;border:0;font-weight:600}.row{display:flex;justify-content:space-between;align-items:center;padding:10px 0;border-bottom:1px solid #333}
.row a{color:#f66;text-decoration:none}.row i{color:#8ab4ff;font-style:normal}.note{color:#999;font-size:14px}
.chk{display:flex;align-items:center;gap:10px;margin:10px 0;font-size:16px}.chk input{width:22px;height:22px;margin:0}</style></head><body>)HTML";

void handleRoot() {
  String h = FPSTR(PAGE_HEAD);
  h += "<h1>Pendant Wi-Fi</h1>";
  h += "<p class='note'>Don't see your network? The pendant only uses 2.4 GHz Wi-Fi, and networks that need "
       "a username or a sign-in page won't work. Turn on 2.4 GHz in your router, or use your phone's hotspot.</p>";
  h += "<form method='POST' action='/save'>";
  h += "<select name='ssid'>" + scanOptions + "<option value=''>Other (type it below)</option></select>";
  h += "<input name='other' placeholder='Network name (only if not listed)' autocapitalize='none' autocorrect='off'>";
  h += "<input name='pass' type='password' placeholder='Password (leave blank if none)'>";
  h += "<label class='chk'><input type='checkbox' name='phone' id='ph' value='1'> This is my phone's hotspot</label>";
  h += "<p class='note'>Your phone's hotspot is the backup for when you're away from Wi-Fi. "
       "On iPhone, turn on <b>Maximize Compatibility</b> under Personal Hotspot (the pendant only uses 2.4 GHz).</p>";
  h += "<button type='submit'>Save and connect</button></form>";
  h += "<script>function g(){var s=document.querySelector('[name=ssid]').value||document.querySelector('[name=other]').value;"
       "if(/iphone|android|galaxy|pixel|hotspot/i.test(s))document.getElementById('ph').checked=true;}"
       "document.querySelector('[name=ssid]').onchange=g;document.querySelector('[name=other]').oninput=g;g();</script>";
  h += "<h2>Saved networks</h2>";
  int n = savedCount();
  if (n == 0) h += "<p class='note'>None yet.</p>";
  for (int i = 0; i < n; i++)
    h += "<div class='row'><span>" + htmlEscape(savedSsid(i)) + (isPhone(savedSsid(i)) ? " <i>(phone)</i>" : "") +
         "</span><a href='/forget?i=" + String(i) + "'>Forget</a></div>";
  h += "<p class='note'>The pendant uses your saved Wi-Fi when it's in range, and your phone's hotspot everywhere else.</p></body></html>";
  web.send(200, "text/html", h);
}

void handleSave() {
  String ssid = web.arg("ssid");
  if (!ssid.length()) ssid = web.arg("other");
  ssid.trim();
  if (!ssid.length()) { web.sendHeader("Location", "/"); web.send(302); return; }
  saveNetwork(ssid, web.arg("pass"));
  if (web.arg("phone") == "1") setPhone(ssid);
  else if (isPhone(ssid)) setPhone("");
  String h = FPSTR(PAGE_HEAD);
  h += "<h1>Saved</h1><p>The pendant is connecting to <b>" + htmlEscape(ssid) + "</b>. You can close this page and rejoin your usual Wi-Fi.</p></body></html>";
  web.send(200, "text/html", h);
  delay(1500);
  portalCloseRequest = true;
}

void handleForget() {
  forgetNetwork(web.arg("i").toInt());
  web.sendHeader("Location", "/");
  web.send(302);
}

void handleCaptive() {   // phones probe random URLs; send them to the setup page
  web.sendHeader("Location", "http://192.168.4.1/");
  web.send(302);
}

void startPortal() {
  Serial.println("Opening Wi-Fi setup hotspot");
  state = WIFI_SETUP;
  WiFi.disconnect();
  WiFi.mode(WIFI_AP_STA);
  int found = WiFi.scanNetworks();
  scanOptions = "";
  std::vector<String> seen;
  for (int i = 0; i < found; i++) {
    String ss = WiFi.SSID(i);
    if (!ss.length()) continue;
    bool dup = false;
    for (auto &x : seen) if (x == ss) dup = true;
    if (dup) continue;
    seen.push_back(ss);
    scanOptions += "<option value=\"" + htmlEscape(ss) + "\">" + htmlEscape(ss) + (WiFi.encryptionType(i) == WIFI_AUTH_OPEN ? " (open)" : "") + "</option>";
  }
  WiFi.scanDelete();
  WiFi.softAP(SETUP_AP_NAME);
  delay(200);
  dns.start(53, "*", WiFi.softAPIP());
  web.on("/", HTTP_GET, handleRoot);
  web.on("/save", HTTP_POST, handleSave);
  web.on("/forget", HTTP_GET, handleForget);
  web.onNotFound(handleCaptive);
  web.begin();
  portalActive = true;
}

void stopPortal() {
  web.stop();
  dns.stop();
  WiFi.softAPdisconnect(true);
  WiFi.mode(WIFI_STA);
  portalActive = false;
  loadNetworks();
  state = NO_WIFI;
  Serial.println("Wi-Fi setup closed");
}

// Score a saved network seen in a scan: any usable saved Wi-Fi beats the phone's hotspot.
int netScore(const String &ssid, int rssi) {
  if (isPhone(ssid)) return rssi;
  return rssi > -80 ? rssi + 100 : rssi;
}

bool isKnown(const String &ssid, const std::vector<String> &known) {
  for (auto &k : known) if (k == ssid) return true;
  return false;
}

// Pick the best saved network from scan results (or "" if none is in range).
String bestFromScan(int found, int *rssiOut) {
  std::vector<String> known = knownNetworks();
  String best;
  int bestScore = -10000, bestRssi = -200;
  for (int i = 0; i < found; i++) {
    String ss = WiFi.SSID(i);
    if (!ss.length() || !isKnown(ss, known)) continue;
    int sc = netScore(ss, WiFi.RSSI(i));
    if (sc > bestScore) { bestScore = sc; best = ss; bestRssi = WiFi.RSSI(i); }
  }
  if (rssiOut) *rssiOut = bestRssi;
  return best;
}

bool connectTo(const String &ssid) {
  String pw = passFor(ssid);
  Serial.printf("Joining %s%s\n", ssid.c_str(), isPhone(ssid) ? " (phone hotspot)" : "");
  WiFi.begin(ssid.c_str(), pw.length() ? pw.c_str() : nullptr);
  for (int i = 0; i < 120 && WiFi.status() != WL_CONNECTED; i++) delay(100);
  if (WiFi.status() != WL_CONNECTED) Serial.printf("Couldn't join %s (status %d)\n", ssid.c_str(), (int)WiFi.status());
  return WiFi.status() == WL_CONNECTED;
}

bool connectBest() {
  int found = WiFi.scanNetworks(false, false, false, 120);
  String best = found > 0 ? bestFromScan(found, nullptr) : String("");
  WiFi.scanDelete();
  if (best.length()) return connectTo(best);
  return wifiMulti.run(10000) == WL_CONNECTED;   // e.g. a hidden network that scans don't show
}

void wifiTask(void *) {
  uint32_t phoneSeenAt = 0;      // last time the phone was linked
  bool portalByItself = false;   // the setup hotspot opened on its own (not from the menu)
  int failedRounds = 0;
  bool timeStarted = false;
  bool scanning = false;
  uint32_t lastRoamScan = 0;
  int weakCount = 0;
  for (;;) {
    if (portalOpenRequest) {
      portalOpenRequest = false;
      if (!portalActive && (state == IDLE || state == NO_WIFI || state == SHOW_ERROR)) { startPortal(); portalByItself = false; }
      failedRounds = 0;
    }
    if (portalCloseRequest) {
      portalCloseRequest = false;
      if (portalActive) stopPortal();
      failedRounds = 0;
    }
    if (bleLinked()) phoneSeenAt = millis() ? millis() : 1;
    bool phoneLately = phoneSeenAt && millis() - phoneSeenAt < 600000;
    if (portalActive && portalByItself && viaPhone()) {   // the phone is back: it can do the job
      stopPortal();
      portalByItself = false;
      state = IDLE;
    }
    if (portalActive) {
      dns.processNextRequest();
      web.handleClient();
      delay(5);
      continue;
    }
    // The phone is linked over Bluetooth: it carries everything, so switch Wi-Fi off (after
    // the link has held for a few seconds, and only while idle). Back on when the phone goes.
    static uint32_t linkedSince = 0;
    if (viaPhone()) {
      if (!linkedSince) linkedSince = millis();
      if (!wifiOff && millis() - linkedSince > 5000 && state == IDLE && !talkHeld && !netWorking) {
        WiFi.disconnect(true);
        WiFi.mode(WIFI_OFF);
        wifiOff = true;
        awayMode = false;
        scanning = false;
        Serial.println("Wi-Fi off: the phone is connected over Bluetooth");
      }
      if (state == NO_WIFI) state = IDLE;
      delay(500);
      continue;
    }
    linkedSince = 0;
    if (wifiOff) {
      WiFi.mode(WIFI_STA);
      WiFi.setSleep(true);
      wifiOff = false;
      failedRounds = 0;
      Serial.println("Wi-Fi back on: the phone isn't connected");
    }
    if (WiFi.status() != WL_CONNECTED) {
      awayMode = false;
      scanning = false;
      if (state == IDLE) state = NO_WIFI;
      if (knownNetworks().empty()) {   // nothing saved: offer setup (unless the phone may link soon)
        if (millis() > 20000 && !phoneLately) { startPortal(); portalByItself = true; }
        else delay(500);
        continue;
      }
      if (connectBest()) {
        awayMode = isPhone(WiFi.SSID());
        Serial.printf("Wi-Fi connected to %s (%s)%s\n", WiFi.SSID().c_str(), WiFi.localIP().toString().c_str(),
                      awayMode ? " - away mode" : "");
        failedRounds = 0;
        weakCount = 0;
        lastRoamScan = millis();
        if (!timeStarted) { configTzTime(TIMEZONE, "pool.ntp.org", "time.nist.gov"); timeStarted = true; wantUpdateCheck = true; }
        if (state == NO_WIFI) state = IDLE;
      } else if (++failedRounds >= 3 && state == NO_WIFI && !phoneLately) {
        startPortal();   // nothing known is in range: offer setup
        portalByItself = true;
        failedRounds = 0;
      }
    } else {
      if (state == NO_WIFI) state = IDLE;
      awayMode = isPhone(WiFi.SSID());
      bool idle = state == IDLE && !talkHeld;

      // Roaming, only while idle: on the phone, look for saved Wi-Fi every minute;
      // on Wi-Fi that's fading (walking out the door), look for the phone.
      if (!scanning && idle && phoneSsid().length()) {
        if (awayMode) {
          if (millis() - lastRoamScan > 60000) { WiFi.scanNetworks(true); scanning = true; lastRoamScan = millis(); }
        } else if (WiFi.RSSI() < -80) {
          if (++weakCount >= 6 && millis() - lastRoamScan > 15000) {
            WiFi.scanNetworks(true); scanning = true; lastRoamScan = millis(); weakCount = 0;
          }
        } else weakCount = 0;
      }
      if (scanning) {
        int found = WiFi.scanComplete();
        if (found != WIFI_SCAN_RUNNING) {
          scanning = false;
          int rssi = -200;
          String best = found > 0 ? bestFromScan(found, &rssi) : String("");
          WiFi.scanDelete();
          String cur = WiFi.SSID();
          bool better = best.length() && best != cur &&
                        (awayMode ? (!isPhone(best) && rssi > -72)          // home Wi-Fi is back
                                  : (isPhone(best) && rssi > WiFi.RSSI() + 8));  // Wi-Fi fading, phone is stronger
          if (better && state == IDLE && !talkHeld) {
            Serial.printf("Switching from %s to %s\n", cur.c_str(), best.c_str());
            WiFi.disconnect();
            if (connectTo(best)) {
              awayMode = isPhone(WiFi.SSID());
              Serial.printf("Now on %s%s\n", WiFi.SSID().c_str(), awayMode ? " - away mode" : "");
            }
          }
        }
      }
    }
    delay(500);
  }
}

// ---------------- setup / loop ----------------
void setup() {
  Serial.begin(115200);
  dataLock = xSemaphoreCreateMutex();
  pinMode(BOOT_BTN_PIN, INPUT_PULLUP);
  Wire.begin(IIC_SDA, IIC_SCL);
  prefs.begin("settings", false);
  netPrefs.begin("pendant", false);
  loadSettings();

  pmuOk = pmu.begin(Wire, AXP2101_SLAVE_ADDRESS, IIC_SDA, IIC_SCL);
  if (pmuOk) {
    pmu.enableBattDetection();
    pmu.enableBattVoltageMeasure();
    pmu.disableIRQ(XPOWERS_AXP2101_ALL_IRQ);
    pmu.clearIrqStatus();
    pmu.enableIRQ(XPOWERS_AXP2101_PKEY_SHORT_IRQ);   // PWR button -> Wi-Fi setup
  }

  touch.setPins(TP_RST, TP_INT);
  if (!touch.begin(Wire, 0x5A, IIC_SDA, IIC_SCL)) Serial.println("Touch init failed");
  touch.reset();
  touch.setMaxCoordinates(LCD_WIDTH, LCD_HEIGHT);
  touch.setMirrorXY(true, true);
  // Wire already has the whole answer when it returns, so never wait for more bytes: by default a
  // reading the touch chip didn't answer held up the screen for a full second.
  Wire.setTimeout(2);

  uiInit();   // display + all screens (ui.ino)

  recStereo = (int16_t *)ps_malloc(MAX_FRAMES * 4);
  wavBuf = (uint8_t *)ps_malloc(44 + MAX_FRAMES * 2);
  if (!recStereo || !wavBuf) showError("Out of memory. Is PSRAM turned on?");
  else if (!initAudio()) showError("The audio chip didn't start.");

  // Keep the Wi-Fi from config.h as a saved network, so wireless updates (which carry
  // no Wi-Fi password) still connect.
  if (defaultNetSet()) {
    bool known = false;
    for (int i = 0; i < savedCount(); i++) if (savedSsid(i) == WIFI_SSID) known = true;
    if (!known) saveNetwork(WIFI_SSID, WIFI_PASS);
  }
  WiFi.mode(WIFI_STA);
  WiFi.setSleep(true);   // required with Bluetooth on, and it saves battery
  WiFi.setAutoReconnect(false);   // wifiTask picks the network (saved Wi-Fi first, then the phone)
  loadNetworks();
  if (state != SHOW_ERROR) state = NO_WIFI;
  setenv("TZ", TIMEZONE, 1);   // local time even before (or without) Wi-Fi
  tzset();
  // TLS (HTTPS over Wi-Fi) wants ~40 KB of fast internal memory, which Bluetooth no longer
  // leaves. Let it use the 8 MB PSRAM instead (internal only if PSRAM is somehow full).
  mbedtls_platform_set_calloc_free(
    [](size_t n, size_t size) -> void * {
      void *p = heap_caps_calloc(n, size, MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT);
      return p ? p : heap_caps_calloc(n, size, MALLOC_CAP_INTERNAL | MALLOC_CAP_8BIT);
    },
    [](void *p) { heap_caps_free(p); });
  bleInit(DEVICE_TOKEN, FW_BUILD);

  xTaskCreatePinnedToCoreWithCaps(audioTask, "audio", 16384, nullptr, 5, &audioTaskHandle, 0, MALLOC_CAP_SPIRAM);   // never writes flash
  xTaskCreatePinnedToCore(wifiTask, "wifi", 8192, nullptr, 2, nullptr, 0);
  // The uploader never touches flash, so its stack can live in the big PSRAM: fast internal
  // memory is scarce with Bluetooth on (Wi-Fi needs ~30 KB of it to connect).
  xTaskCreatePinnedToCoreWithCaps(uploaderTask, "upload", 12288, nullptr, 4, &uploaderHandle, 0, MALLOC_CAP_SPIRAM);
  if (xTaskCreatePinnedToCore(netTask, "net", 10240, nullptr, 3, nullptr, 0) != pdPASS)   // internal: updates write to flash
    Serial.println("Couldn't start the network task (out of memory)");
  Serial.printf("Pendant ready (firmware %s)\n", FW_BUILD);
}

void loop() {
  uiLoop();   // ui.ino
  delay(uiPause());
}

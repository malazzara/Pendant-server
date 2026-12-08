// Pendant firmware for the Waveshare ESP32-S3-Touch-AMOLED-1.75C.
// Hold the screen (or the BOOT button) to talk; let go to send. Tap while it's
// speaking to stop. Talks to the pendant server over HTTPS.
// Press the PWR button to open Wi-Fi setup: the pendant becomes a hotspot
// called "Pendant-Setup"; join it from a phone and pick a network.

#include <Arduino.h>
#include <Wire.h>
#include <WiFi.h>
#include <WiFiClientSecure.h>
#include <HTTPClient.h>
#include <WiFiMulti.h>
#include <WebServer.h>
#include <DNSServer.h>
#include <Preferences.h>
#include <vector>
#include "pin_config.h"   // must come before XPowersLib (defines the PMU chip)
#include "ESP_I2S.h"
#include "Arduino_GFX_Library.h"
#include "TouchDrvCSTXXX.hpp"
#include "XPowersLib.h"
#include "es8311.h"
#include "es7210.h"
#include "certs.h"
#if __has_include("config.h")
#include "config.h"
#else
#error "Copy config.example.h to config.h and fill in your Wi-Fi, server address and device token."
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

Arduino_DataBus *bus = new Arduino_ESP32QSPI(LCD_CS, LCD_SCLK, LCD_SDIO0, LCD_SDIO1, LCD_SDIO2, LCD_SDIO3);
Arduino_CO5300 *panel = new Arduino_CO5300(bus, LCD_RESET, 0, LCD_WIDTH, LCD_HEIGHT, 6, 0, 0, 0);
Arduino_Canvas *gfx = new Arduino_Canvas(LCD_WIDTH, LCD_HEIGHT, panel);
TouchDrvCST92xx touch;
XPowersPMU pmu;
I2SClass i2s;
bool pmuOk = false;

// ---------------- shared state ----------------
enum State { BOOTING, NO_WIFI, IDLE, LISTENING, THINKING, SPEAKING, SHOW_ERROR, WIFI_SETUP };
volatile State state = BOOTING;
volatile bool talkHeld = false;     // set by UI loop, read by audio task
volatile bool stopPlayback = false;
volatile float micLevel = 0;        // 0..1 for the listening animation
SemaphoreHandle_t textLock;
String transcriptText, replyText, errorText;
TaskHandle_t audioTaskHandle;

int16_t *recStereo = nullptr;       // raw stereo capture
uint8_t *wavBuf = nullptr;          // 44-byte header + mono samples for upload
const size_t MAX_FRAMES = (size_t)SAMPLE_RATE * MAX_REC_SEC;

void setTexts(const String &t, const String &r, const String &e) {
  xSemaphoreTake(textLock, portMAX_DELAY);
  transcriptText = t; replyText = r; errorText = e;
  xSemaphoreGive(textLock);
}

// ---------------- audio setup ----------------
bool initAudio() {
  i2s.setPins(I2S_BCLK_PIN, I2S_WS_PIN, I2S_DOUT_PIN, I2S_DIN_PIN, I2S_MCLK_PIN);
  if (!i2s.begin(I2S_MODE_STD, SAMPLE_RATE, I2S_DATA_BIT_WIDTH_16BIT, I2S_SLOT_MODE_STEREO, I2S_STD_SLOT_BOTH)) {
    Serial.println("I2S init failed");
    return false;
  }
  // Speaker codec (ES8311)
  es8311_handle_t es = es8311_create(0, ES8311_ADDRRES_0);
  if (!es) { Serial.println("ES8311 create failed"); return false; }
  const es8311_clock_config_t clk = {
    .mclk_inverted = false, .sclk_inverted = false, .mclk_from_mclk_pin = true,
    .mclk_frequency = SAMPLE_RATE * 256, .sample_frequency = SAMPLE_RATE
  };
  if (es8311_init(es, &clk, ES8311_RESOLUTION_16, ES8311_RESOLUTION_16) != ESP_OK) { Serial.println("ES8311 init failed"); return false; }
  es8311_sample_frequency_config(es, clk.mclk_frequency, clk.sample_frequency);
  es8311_microphone_config(es, false);
  es8311_voice_volume_set(es, SPEAKER_VOLUME, NULL);

  // Microphone ADC (ES7210)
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
  digitalWrite(PA, LOW);  // amplifier off until we play something
  return true;
}

// ---------------- helpers ----------------
void putLE32(uint8_t *p, uint32_t v) { p[0] = v; p[1] = v >> 8; p[2] = v >> 16; p[3] = v >> 24; }
void putLE16(uint8_t *p, uint16_t v) { p[0] = v; p[1] = v >> 8; }

void writeWavHeader(uint8_t *h, uint32_t dataBytes) {
  memcpy(h, "RIFF", 4); putLE32(h + 4, 36 + dataBytes); memcpy(h + 8, "WAVEfmt ", 8);
  putLE32(h + 16, 16); putLE16(h + 20, 1); putLE16(h + 22, 1);
  putLE32(h + 24, SAMPLE_RATE); putLE32(h + 28, SAMPLE_RATE * 2); putLE16(h + 32, 2); putLE16(h + 34, 16);
  memcpy(h + 36, "data", 4); putLE32(h + 40, dataBytes);
}

void appendUtf8(String &out, long cp) {
  if (cp < 0x80) out += (char)cp;
  else if (cp < 0x800) { out += (char)(0xC0 | (cp >> 6)); out += (char)(0x80 | (cp & 0x3F)); }
  else { out += (char)(0xE0 | (cp >> 12)); out += (char)(0x80 | ((cp >> 6) & 0x3F)); out += (char)(0x80 | (cp & 0x3F)); }
}

// Pulls a string value out of a small flat JSON object.
String jsonString(const String &body, const char *key) {
  String pat = String("\"") + key + "\"";
  int i = body.indexOf(pat);
  if (i < 0) return "";
  i = body.indexOf(':', i + pat.length());
  if (i < 0) return "";
  i++;
  while (i < (int)body.length() && body[i] == ' ') i++;
  if (i >= (int)body.length() || body[i] != '"') return "";
  i++;
  String out;
  while (i < (int)body.length()) {
    char c = body[i++];
    if (c == '"') break;
    if (c == '\\' && i < (int)body.length()) {
      char e = body[i++];
      if (e == 'n' || e == 't' || e == 'r') out += ' ';
      else if (e == 'u' && i + 4 <= (int)body.length()) { appendUtf8(out, strtol(body.substring(i, i + 4).c_str(), nullptr, 16)); i += 4; }
      else out += e;
    } else out += c;
  }
  return out;
}

// The built-in font is ASCII only; swap common punctuation so text still reads well.
String toAscii(const String &in) {
  String s = in;
  s.replace("\xE2\x80\x98", "'"); s.replace("\xE2\x80\x99", "'");
  s.replace("\xE2\x80\x9C", "\""); s.replace("\xE2\x80\x9D", "\"");
  s.replace("\xE2\x80\x94", "-"); s.replace("\xE2\x80\x93", "-");
  s.replace("\xE2\x80\xA6", "...");
  s.replace("\xC2\xB0", " deg");
  String out;
  for (size_t i = 0; i < s.length(); i++) {
    uint8_t c = s[i];
    if (c >= 0x20 && c < 0x7F) out += (char)c;
    else if (c >= 0xC0) out += '?';   // start of an unsupported character
  }
  return out;
}

std::vector<String> wrapText(const String &text, int maxChars) {
  std::vector<String> lines;
  String line;
  int start = 0;
  String s = text + " ";
  for (int i = 0; i < (int)s.length(); i++) {
    if (s[i] != ' ') continue;
    String word = s.substring(start, i);
    start = i + 1;
    if (word.length() == 0) continue;
    while ((int)word.length() > maxChars) {  // very long word
      if (line.length()) { lines.push_back(line); line = ""; }
      lines.push_back(word.substring(0, maxChars));
      word = word.substring(maxChars);
    }
    if (line.length() + 1 + word.length() > (size_t)maxChars && line.length()) { lines.push_back(line); line = ""; }
    if (line.length()) line += ' ';
    line += word;
  }
  if (line.length()) lines.push_back(line);
  return lines;
}

// ---------------- networking ----------------
bool ensureWifi() {  // the Wi-Fi task reconnects in the background; just wait briefly
  for (int i = 0; i < 40 && WiFi.status() != WL_CONNECTED; i++) delay(250);
  return WiFi.status() == WL_CONNECTED;
}

// ---------------- Wi-Fi networks + setup hotspot ----------------
#define MAX_SAVED_NETS 6
#define SETUP_AP_NAME "Pendant-Setup"
Preferences prefs;
WiFiMulti wifiMulti;
WebServer web(80);
DNSServer dns;
volatile bool portalActive = false;
volatile bool portalToggleRequest = false;
String scanOptions;   // <option> list built when the hotspot opens

int savedCount() { return prefs.getInt("n", 0); }
String savedSsid(int i) { return prefs.getString(("s" + String(i)).c_str(), ""); }
String savedPass(int i) { return prefs.getString(("p" + String(i)).c_str(), ""); }

void loadNetworks() {
  wifiMulti.APlistClean();
  if (strcmp(WIFI_SSID, "your-wifi-name") != 0 && strlen(WIFI_SSID)) wifiMulti.addAP(WIFI_SSID, WIFI_PASS);
  for (int i = 0; i < savedCount(); i++) {
    String ss = savedSsid(i), pw = savedPass(i);
    if (ss.length()) wifiMulti.addAP(ss.c_str(), pw.length() ? pw.c_str() : nullptr);
  }
}

bool anyNetworkKnown() {
  return savedCount() > 0 || (strcmp(WIFI_SSID, "your-wifi-name") != 0 && strlen(WIFI_SSID));
}

void saveNetwork(const String &ssid, const String &pass) {
  int n = savedCount();
  int slot = -1;
  for (int i = 0; i < n; i++) if (savedSsid(i) == ssid) slot = i;
  if (slot < 0) {
    if (n >= MAX_SAVED_NETS) {  // full: drop the oldest
      for (int i = 1; i < n; i++) {
        prefs.putString(("s" + String(i - 1)).c_str(), savedSsid(i));
        prefs.putString(("p" + String(i - 1)).c_str(), savedPass(i));
      }
      slot = n - 1;
    } else {
      slot = n;
      prefs.putInt("n", n + 1);
    }
  }
  prefs.putString(("s" + String(slot)).c_str(), ssid);
  prefs.putString(("p" + String(slot)).c_str(), pass);
}

void forgetNetwork(int idx) {
  int n = savedCount();
  if (idx < 0 || idx >= n) return;
  for (int i = idx + 1; i < n; i++) {
    prefs.putString(("s" + String(i - 1)).c_str(), savedSsid(i));
    prefs.putString(("p" + String(i - 1)).c_str(), savedPass(i));
  }
  prefs.remove(("s" + String(n - 1)).c_str());
  prefs.remove(("p" + String(n - 1)).c_str());
  prefs.putInt("n", n - 1);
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
.row a{color:#f66;text-decoration:none}.note{color:#999;font-size:14px}</style></head><body>)HTML";

void handleRoot() {
  String h = FPSTR(PAGE_HEAD);
  h += "<h1>Pendant Wi-Fi</h1><form method='POST' action='/save'>";
  h += "<select name='ssid'>" + scanOptions + "<option value=''>Other (type it below)</option></select>";
  h += "<input name='other' placeholder='Network name (only if not listed)' autocapitalize='none' autocorrect='off'>";
  h += "<input name='pass' type='password' placeholder='Password (leave blank if none)'>";
  h += "<button type='submit'>Save and connect</button></form>";
  h += "<h2>Saved networks</h2>";
  int n = savedCount();
  if (n == 0) h += "<p class='note'>None yet.</p>";
  for (int i = 0; i < n; i++)
    h += "<div class='row'><span>" + htmlEscape(savedSsid(i)) + "</span><a href='/forget?i=" + String(i) + "'>Forget</a></div>";
  h += "<p class='note'>The pendant connects to whichever saved network is in range.</p></body></html>";
  web.send(200, "text/html", h);
}

void handleSave() {
  String ssid = web.arg("ssid");
  if (!ssid.length()) ssid = web.arg("other");
  ssid.trim();
  if (!ssid.length()) { web.sendHeader("Location", "/"); web.send(302); return; }
  saveNetwork(ssid, web.arg("pass"));
  String h = FPSTR(PAGE_HEAD);
  h += "<h1>Saved</h1><p>The pendant is connecting to <b>" + htmlEscape(ssid) + "</b>. You can close this page and rejoin your usual Wi-Fi.</p></body></html>";
  web.send(200, "text/html", h);
  delay(1500);
  portalToggleRequest = true;  // close the hotspot and connect
}

void handleForget() {
  forgetNetwork(web.arg("i").toInt());
  web.sendHeader("Location", "/");
  web.send(302);
}

void handleCaptive() {  // phones probe random URLs; send them to the setup page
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

// Keeps the pendant connected, and runs the setup hotspot when asked.
void wifiTask(void *) {
  int failedRounds = 0;
  for (;;) {
    if (portalToggleRequest) {
      portalToggleRequest = false;
      if (portalActive) stopPortal();
      else if (state == IDLE || state == NO_WIFI || state == SHOW_ERROR) startPortal();
      failedRounds = 0;
    }
    if (portalActive) {
      dns.processNextRequest();
      web.handleClient();
      delay(5);
      continue;
    }
    if (WiFi.status() != WL_CONNECTED) {
      if (state == IDLE) state = NO_WIFI;
      if (!anyNetworkKnown()) { startPortal(); continue; }
      if (wifiMulti.run(10000) == WL_CONNECTED) {
        Serial.printf("Wi-Fi connected to %s (%s)\n", WiFi.SSID().c_str(), WiFi.localIP().toString().c_str());
        failedRounds = 0;
        if (state == NO_WIFI) state = IDLE;
      } else if (++failedRounds >= 3 && state == NO_WIFI) {
        startPortal();  // nothing known is in range: offer setup
        failedRounds = 0;
      }
    } else if (state == NO_WIFI) {
      state = IDLE;
    }
    delay(500);
  }
}

bool readExact(NetworkClient *s, uint8_t *buf, size_t n) {
  size_t got = 0;
  uint32_t t0 = millis();
  while (got < n && millis() - t0 < 10000) {
    int r = s->read(buf + got, n - got);
    if (r > 0) { got += r; t0 = millis(); } else delay(2);
  }
  return got == n;
}

// Streams a mono 16-bit WAV from the server to the speaker.
bool playFromServer(const String &path) {
  WiFiClientSecure client;
  client.setCACert(LE_ROOT_CAS);
  HTTPClient http;
  http.begin(client, String(SERVER_URL) + path);
  http.addHeader("Authorization", String("Bearer ") + DEVICE_TOKEN);
  http.setTimeout(20000);
  int code = http.GET();
  if (code != 200) { http.end(); errorText = "Audio error " + String(code); return false; }
  NetworkClient *s = http.getStreamPtr();

  // Walk the WAV chunks until we reach "data".
  uint8_t hdr[12];
  if (!readExact(s, hdr, 12) || memcmp(hdr, "RIFF", 4) || memcmp(hdr + 8, "WAVE", 4)) { http.end(); return false; }
  uint8_t ch[8];
  while (true) {
    if (!readExact(s, ch, 8)) { http.end(); return false; }
    uint32_t len = ch[4] | (ch[5] << 8) | (ch[6] << 16) | ((uint32_t)ch[7] << 24);
    if (!memcmp(ch, "data", 4)) break;
    uint8_t skip[64];
    while (len) { size_t n = min((uint32_t)sizeof(skip), len); if (!readExact(s, skip, n)) { http.end(); return false; } len -= n; }
  }

  static int16_t mono[512];
  static int16_t stereo[1024];
  digitalWrite(PA, HIGH);
  delay(20);
  uint32_t idle = millis();
  while (!stopPlayback && (http.connected() || s->available())) {
    int avail = s->available();
    if (avail < 2) {
      if (millis() - idle > 8000) break;
      delay(2);
      continue;
    }
    idle = millis();
    int want = min(avail & ~1, (int)sizeof(mono));
    int r = s->read((uint8_t *)mono, want);
    if (r <= 0) continue;
    int samples = r / 2;
    for (int i = 0; i < samples; i++) { stereo[2 * i] = mono[i]; stereo[2 * i + 1] = mono[i]; }
    i2s.write((uint8_t *)stereo, samples * 4);
  }
  // flush the speaker with silence so the last sound doesn't repeat
  memset(stereo, 0, sizeof(stereo));
  for (int i = 0; i < 8; i++) i2s.write((uint8_t *)stereo, sizeof(stereo));
  digitalWrite(PA, LOW);
  http.end();
  return true;
}

// ---------------- the audio + network task ----------------
void audioTask(void *) {
  static int16_t chunk[1024];  // 512 stereo frames = 32 ms
  for (;;) {
    ulTaskNotifyTake(pdTRUE, portMAX_DELAY);  // woken when the user starts holding

    // Record while held.
    for (int i = 0; i < 3; i++) i2s.readBytes((char *)chunk, sizeof(chunk));  // drop stale audio and the touch click
    size_t frames = 0;
    uint32_t t0 = millis();
    while (talkHeld && frames < MAX_FRAMES) {
      size_t got = i2s.readBytes((char *)chunk, sizeof(chunk)) / 4;
      if (got == 0) continue;
      size_t n = min(got, MAX_FRAMES - frames);
      memcpy(recStereo + frames * 2, chunk, n * 4);
      frames += n;
      int32_t peak = 0;
      for (size_t i = 0; i < n * 2; i++) peak = max(peak, (int32_t)abs(chunk[i]));
      micLevel = min(1.0f, peak / 8000.0f);
    }
    micLevel = 0;
    uint32_t heldMs = millis() - t0;
    if (heldMs < MIN_REC_MS) { state = IDLE; continue; }

    // Pick the louder microphone channel, then normalize the volume.
    uint64_t sumL = 0, sumR = 0;
    for (size_t i = 0; i < frames; i++) { sumL += abs(recStereo[2 * i]); sumR += abs(recStereo[2 * i + 1]); }
    int chSel = sumR > sumL ? 1 : 0;
    int16_t *mono = (int16_t *)(wavBuf + 44);
    int32_t peak = 1;
    for (size_t i = 0; i < frames; i++) { mono[i] = recStereo[2 * i + chSel]; peak = max(peak, (int32_t)abs(mono[i])); }
    float gain = min(10.0f, 28000.0f / peak);
    for (size_t i = 0; i < frames; i++) mono[i] = (int16_t)constrain((int32_t)(mono[i] * gain), -32767, 32767);
    Serial.printf("Recorded %u ms, mic %c, peak %d, gain %.1f\n", (unsigned)heldMs, chSel ? 'R' : 'L', (int)peak, gain);
    writeWavHeader(wavBuf, frames * 2);

    state = THINKING;
    setTexts("", "", "");
    if (!ensureWifi()) { setTexts("", "", "No Wi-Fi"); state = SHOW_ERROR; continue; }

    WiFiClientSecure client;
    client.setCACert(LE_ROOT_CAS);
    HTTPClient http;
    http.begin(client, String(SERVER_URL) + "/v1/voice");
    http.addHeader("Authorization", String("Bearer ") + DEVICE_TOKEN);
    http.addHeader("Content-Type", "audio/wav");
    http.setConnectTimeout(10000);
    http.setTimeout(65000);
    int code = http.POST(wavBuf, 44 + frames * 2);
    String body = code > 0 ? http.getString() : "";
    http.end();
    Serial.printf("Server: %d %s\n", code, body.substring(0, 200).c_str());

    if (code != 200) {
      String why;
      if (code == 401) why = "Bad device token";
      else if (code < 0) why = "Can't reach server";
      else why = "Server error " + String(code);
      setTexts("", "", why);
      state = SHOW_ERROR;
      continue;
    }
    String transcript = jsonString(body, "transcript");
    String reply = jsonString(body, "reply");
    String audioUrl = jsonString(body, "audio_url");
    setTexts(transcript, reply, "");
    state = SPEAKING;
    stopPlayback = false;
    if (audioUrl.length()) playFromServer(audioUrl);
    // keep the reply on screen a little after the audio ends
    for (int i = 0; i < 40 && !stopPlayback && !talkHeld; i++) delay(100);
    if (state == SPEAKING) state = IDLE;
  }
}

// ---------------- drawing ----------------
const int CX = LCD_WIDTH / 2;
const int ORB_Y = 155;
const uint16_t C_BG = RGB565(0, 0, 0);
const uint16_t C_IDLE = RGB565(40, 120, 140);
const uint16_t C_LISTEN = RGB565(230, 70, 60);
const uint16_t C_THINK = RGB565(240, 170, 40);
const uint16_t C_SPEAK = RGB565(70, 140, 240);
const uint16_t C_TEXT = RGB565(235, 235, 235);
const uint16_t C_DIM = RGB565(130, 130, 130);

// built-in font: 12 x 16 px per character at size 2
const int CHARS_PER_LINE = 26;
const int LINE_H = 22;
const int LINES_PER_PAGE = 4;

void centerText(const String &s, int y, uint16_t color, int size) {
  gfx->setTextSize(size);
  gfx->setTextColor(color);
  int w = s.length() * 6 * size;
  gfx->setCursor(CX - w / 2, y);
  gfx->print(s);
}

uint32_t pageStart = 0;
int pageIndex = 0;
String lastReply;

void drawFrame() {
  uint32_t now = millis();
  gfx->fillScreen(C_BG);

  // battery
  static int batt = -1;
  static uint32_t lastBatt = 0;
  static bool charging = false;
  if (pmuOk && (now - lastBatt > 10000 || batt < 0)) { batt = pmu.getBatteryPercent(); charging = pmu.isCharging(); lastBatt = now; }
  if (batt >= 0) centerText(String(batt) + "%" + (charging ? " +" : ""), 24, C_DIM, 2);

  // orb
  float t = now / 1000.0f;
  int r = 70;
  uint16_t color = C_IDLE;
  String label;
  switch (state) {
    case BOOTING:   color = C_DIM;    label = "Starting...";     break;
    case NO_WIFI:   color = C_DIM;    label = "Connecting Wi-Fi"; r = 60 + 6 * sinf(t * 3); break;
    case IDLE:      color = C_IDLE;   label = "Hold to talk";    r = 66 + 4 * sinf(t * 1.5f); break;
    case LISTENING: color = C_LISTEN; label = "Listening";       r = 66 + (int)(micLevel * 30); break;
    case THINKING:  color = C_THINK;  label = "Thinking";        r = 64 + 10 * sinf(t * 5); break;
    case SPEAKING:  color = C_SPEAK;  label = "";                r = 70 + 6 * sinf(t * 8); break;
    case SHOW_ERROR: color = C_LISTEN; label = "";               break;
    case WIFI_SETUP: color = C_SPEAK;  label = "Wi-Fi setup";     r = 50; break;
  }
  gfx->fillCircle(CX, ORB_Y, r + 14, RGB565(20, 20, 24));
  gfx->fillCircle(CX, ORB_Y, r, color);
  if (label.length()) centerText(label, 278, C_TEXT, 3);

  // text area
  xSemaphoreTake(textLock, portMAX_DELAY);
  String reply = replyText, err = errorText, heard = transcriptText;
  xSemaphoreGive(textLock);

  if (state == WIFI_SETUP) {
    centerText("On your phone, join", 324, C_TEXT, 2);
    centerText("Wi-Fi: " SETUP_AP_NAME, 348, C_SPEAK, 2);
    centerText("A setup page opens", 372, C_TEXT, 2);
    centerText("Press PWR to cancel", 410, C_DIM, 2);
  } else if (state == NO_WIFI) {
    centerText("Press PWR for Wi-Fi setup", 330, C_DIM, 2);
  } else if (state == SHOW_ERROR) {
    centerText("Problem", 278, C_LISTEN, 3);
    std::vector<String> lines = wrapText(toAscii(err), CHARS_PER_LINE);
    for (size_t i = 0; i < lines.size() && i < 3; i++) centerText(lines[i], 318 + i * LINE_H, C_TEXT, 2);
    centerText("Hold to try again", 410, C_DIM, 2);
  } else if (state == SPEAKING && reply.length()) {
    if (reply != lastReply) { lastReply = reply; pageIndex = 0; pageStart = now; }
    std::vector<String> lines = wrapText(toAscii(reply), CHARS_PER_LINE);
    int pages = (lines.size() + LINES_PER_PAGE - 1) / LINES_PER_PAGE;
    size_t pageChars = 0;
    for (int i = 0; i < LINES_PER_PAGE; i++) { size_t k = pageIndex * LINES_PER_PAGE + i; if (k < lines.size()) pageChars += lines[k].length(); }
    if (pageIndex < pages - 1 && now - pageStart > max((size_t)1500, pageChars * 65)) { pageIndex++; pageStart = now; }
    if (heard.length()) centerText(toAscii(heard).substring(0, CHARS_PER_LINE), 282, C_DIM, 2);
    for (int i = 0; i < LINES_PER_PAGE; i++) {
      size_t k = pageIndex * LINES_PER_PAGE + i;
      if (k < lines.size()) centerText(lines[k], 314 + i * LINE_H, C_TEXT, 2);
    }
  }
  gfx->flush();
}

// ---------------- setup / loop ----------------
bool screenTouched() {
  int16_t x[10], y[10];
  return touch.getPoint(x, y, touch.getSupportTouchPoint()) > 0;
}

void setup() {
  Serial.begin(115200);
  textLock = xSemaphoreCreateMutex();
  pinMode(BOOT_BTN_PIN, INPUT_PULLUP);
  Wire.begin(IIC_SDA, IIC_SCL);

  if (!gfx->begin()) Serial.println("Display init failed");
  panel->setBrightness(SCREEN_BRIGHTNESS);
  drawFrame();

  pmuOk = pmu.begin(Wire, AXP2101_SLAVE_ADDRESS, IIC_SDA, IIC_SCL);
  if (pmuOk) { pmu.enableBattDetection(); pmu.enableBattVoltageMeasure(); }

  touch.setPins(TP_RST, TP_INT);
  if (!touch.begin(Wire, 0x5A, IIC_SDA, IIC_SCL)) Serial.println("Touch init failed");
  touch.reset();
  touch.setMaxCoordinates(LCD_WIDTH, LCD_HEIGHT);
  touch.setMirrorXY(true, true);

  recStereo = (int16_t *)ps_malloc(MAX_FRAMES * 4);
  wavBuf = (uint8_t *)ps_malloc(44 + MAX_FRAMES * 2);
  if (!recStereo || !wavBuf) { setTexts("", "", "Out of memory (is PSRAM enabled?)"); state = SHOW_ERROR; }

  if (!initAudio()) { setTexts("", "", "Audio chip failed to start"); state = SHOW_ERROR; }

  if (pmuOk) {  // PWR button short press -> Wi-Fi setup
    pmu.disableIRQ(XPOWERS_AXP2101_ALL_IRQ);
    pmu.clearIrqStatus();
    pmu.enableIRQ(XPOWERS_AXP2101_PKEY_SHORT_IRQ);
  }

  prefs.begin("pendant", false);
  WiFi.mode(WIFI_STA);
  WiFi.setSleep(false);
  loadNetworks();
  if (state != SHOW_ERROR) state = NO_WIFI;

  xTaskCreatePinnedToCore(audioTask, "audio", 16384, nullptr, 5, &audioTaskHandle, 0);
  xTaskCreatePinnedToCore(wifiTask, "wifi", 8192, nullptr, 2, nullptr, 0);
  Serial.println("Pendant ready");
}

void loop() {
  bool pressed = screenTouched() || digitalRead(BOOT_BTN_PIN) == LOW;
  static bool wasPressed = false;

  static uint32_t lastPmuPoll = 0;
  if (pmuOk && millis() - lastPmuPoll > 200) {
    lastPmuPoll = millis();
    pmu.getIrqStatus();
    if (pmu.isPekeyShortPressIrq()) portalToggleRequest = true;
    pmu.clearIrqStatus();
  }

  if (pressed && !wasPressed) {
    if (state == SPEAKING) {
      stopPlayback = true;          // tap to stop talking
    } else if ((state == IDLE || state == SHOW_ERROR) && recStereo) {
      talkHeld = true;
      state = LISTENING;
      xTaskNotifyGive(audioTaskHandle);
    }
  }
  if (!pressed && wasPressed && talkHeld) talkHeld = false;
  wasPressed = pressed;

  drawFrame();
  delay(10);
}

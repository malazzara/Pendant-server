// Bluetooth link to the phone app. See ble_link.h and docs/BLUETOOTH.md.
//
// The phone connects, both sides prove they know the device token (HMAC), and from then on
// every packet is encrypted and signed with a key made from the token and two fresh random
// numbers (AES-256-GCM). The phone then acts as a pipe: the pendant opens a "tunnel", sends
// a normal HTTP request through it, and the phone passes the bytes to and from the server
// over HTTPS. The server needs no changes.
//
// Threads: the Bluetooth host task only copies, decrypts and files incoming packets; it never
// waits. The handshake, its timeouts and anything that has to wait run in our own "ble" task.

#include "ble_link.h"
#include <BLEDevice.h>
#include <BLEServer.h>
#include <BLEUtils.h>
#include "host/ble_hs.h"
#include "host/ble_gap.h"
#include "host/ble_gatt.h"
#include "mbedtls/gcm.h"
#include "mbedtls/md.h"
#include "esp_random.h"
#include "freertos/idf_additions.h"

#define SVC_UUID "7a3c0001-5e8b-4e0c-9d3b-2f1a6c4d8e10"
#define RX_UUID  "7a3c0002-5e8b-4e0c-9d3b-2f1a6c4d8e10"   // the phone writes here
#define TX_UUID  "7a3c0003-5e8b-4e0c-9d3b-2f1a6c4d8e10"   // the pendant notifies here

#define WIRE_PLAIN 0x00   // handshake packets
#define WIRE_SEALED 0x01  // encrypted packets
#define TAG_LEN 16
#define RX_CAP 65536      // per tunnel; the phone never has more than 32 KB in flight (credits)
#define CREDIT_EVERY 4096
#define HANDSHAKE_MS 15000

BleTunnel bleTalk, bleNet;
static BleTunnel *const tunnels[2] = { &bleTalk, &bleNet };

static const char *gToken = "";
static String gBuild;
static bool ready = false;   // set up (buffers allocated)
static BLECharacteristic *txChr = nullptr;
static volatile uint16_t connHandle = BLE_HS_CONN_HANDLE_NONE;
static volatile uint16_t mtu = 23;
static volatile uint32_t connectedAt = 0;

enum { L_NONE, L_HELLO, L_LINKED };
static volatile int linkState = L_NONE;
static uint8_t nonceA[16], nonceB[16];
static mbedtls_gcm_context gcmTx, gcmRx, gcmChk;
static uint64_t txCounter = 0, rxCounter = 0;
static SemaphoreHandle_t txLock;
static volatile bool nudged = false;
static volatile uint8_t nextId = 0;

// handshake packets, handed from the host task to the ble task
static uint8_t hsMsg[40];
static volatile size_t hsLen = 0;
static volatile bool dropRequested = false;
static const char *volatile dropWhy = nullptr;

// how fast the link should be (see keepSpeed)
static int busyCount = 0;
static volatile uint32_t busyEnded = 0;
static volatile bool speedAsap = false;   // just got busy: ask now, not at the next check

// health: after repeated failures, let Wi-Fi take over for a while
static uint32_t failTimes[3] = { 0, 0, 0 };
static uint32_t unhealthyUntil = 0;

enum { T_CLOSED = 0, T_OPENING = 1, T_OPEN = 2, T_REMOTE_CLOSED = 3, T_FAILED = -1 };

// ---------- small crypto helpers ----------
static void hmac(const char *label, uint8_t out[32]) {
  const mbedtls_md_info_t *md = mbedtls_md_info_from_type(MBEDTLS_MD_SHA256);
  mbedtls_md_context_t c;
  mbedtls_md_init(&c);
  mbedtls_md_setup(&c, md, 1);
  mbedtls_md_hmac_starts(&c, (const uint8_t *)gToken, strlen(gToken));
  mbedtls_md_hmac_update(&c, (const uint8_t *)label, strlen(label));
  mbedtls_md_hmac_update(&c, nonceA, 16);
  mbedtls_md_hmac_update(&c, nonceB, 16);
  mbedtls_md_hmac_finish(&c, out);
  mbedtls_md_free(&c);
}

static bool sameBytes(const uint8_t *a, const uint8_t *b, size_t n) {   // constant time
  uint8_t d = 0;
  for (size_t i = 0; i < n; i++) d |= a[i] ^ b[i];
  return d == 0;
}

static void makeNonce(uint8_t iv[12], uint8_t dir, uint64_t counter) {
  memset(iv, 0, 12);
  iv[0] = dir;   // 1 = phone to pendant, 2 = pendant to phone
  for (int i = 0; i < 8; i++) iv[4 + i] = (uint8_t)(counter >> (8 * i));
}

static void failTunnels() {
  for (BleTunnel *t : tunnels)
    if (t->state == T_OPENING || t->state == T_OPEN || t->state == T_REMOTE_CLOSED) t->state = T_FAILED;
}

// Ask the ble task to hang up (safe to call from the host task).
static void requestDrop(const char *why) {
  linkState = L_NONE;
  failTunnels();
  dropWhy = why;
  dropRequested = true;
}

// ---------- sending (never from the host task) ----------
static size_t maxInner() { return mtu > 64 ? mtu - 3 - 1 - TAG_LEN : 0; }

static bool notifyRaw(const uint8_t *wire, size_t len) {
  uint32_t t0 = millis();
  while (connHandle != BLE_HS_CONN_HANDLE_NONE) {
    struct os_mbuf *om = ble_hs_mbuf_from_flat(wire, len);
    if (om) {
      int rc = ble_gatts_notify_custom(connHandle, txChr->getHandle(), om);   // frees om either way
      if (rc == 0) return true;
      if (rc != BLE_HS_ENOMEM && rc != BLE_HS_EBUSY) return false;
    }
    if (millis() - t0 > 5000) return false;
    delay(4);
  }
  return false;
}

// Encrypt and send one message: [type][...]. If it can't be sent, the two sides' counters
// would no longer agree, so the link is dropped (the phone reconnects and starts over).
// The encryption runs in its own small task with its stack in internal memory: the AES hardware
// works by DMA, and the GCM code keeps scratch data on the caller's stack. From a task whose
// stack is in PSRAM (audio, uploader, ble) that needs bounce buffers, and when internal memory
// is short the result can come out wrong without an error: the phone then rejects the packet
// and hangs up. Every packet is also checked by decrypting it before it goes out.
static uint8_t sealWire[600], sealPlain[600], sealIv[12], sealCheck[600];
static size_t sealLen;
static volatile int sealRc;
static TaskHandle_t sealTask = nullptr;
static SemaphoreHandle_t sealDone = nullptr;   // not a task notification: callers use theirs for other things
static uint32_t sealBad = 0;

static int sealOnce() {
  int rc = -1;
  for (int tries = 0; tries < 20; tries++) {   // out of memory for a moment: wait and retry
    rc = mbedtls_gcm_crypt_and_tag(&gcmTx, MBEDTLS_GCM_ENCRYPT, sealLen, sealIv, 12, nullptr, 0, sealPlain,
                                   sealWire + 1, TAG_LEN, sealWire + 1 + sealLen);
    if (rc == 0) {
      rc = mbedtls_gcm_auth_decrypt(&gcmChk, sealLen, sealIv, 12, nullptr, 0, sealWire + 1 + sealLen, TAG_LEN,
                                    sealWire + 1, sealCheck);
      if (rc == 0 && memcmp(sealCheck, sealPlain, sealLen) == 0) return 0;
      if (sealBad++ < 20)
        Serial.printf("Bluetooth: a packet came out wrong (%d), sealing it again (internal free %u KB)\n", rc,
                      (unsigned)(heap_caps_get_free_size(MALLOC_CAP_INTERNAL) / 1024));
      rc = -2;
    }
    delay(5);
  }
  return rc;
}

static void sealTaskFn(void *) {
  for (;;) {
    ulTaskNotifyTake(pdTRUE, portMAX_DELAY);
    sealRc = sealOnce();
    xSemaphoreGive(sealDone);
  }
}

static bool sendSealed(const uint8_t *inner, size_t len) {
  if (linkState != L_LINKED || len > maxInner() || !sealTask) return false;
  xSemaphoreTake(txLock, portMAX_DELAY);
  bool ok = false;
  if (linkState == L_LINKED) {
    memcpy(sealPlain, inner, len);
    sealLen = len;
    makeNonce(sealIv, 2, txCounter);
    sealWire[0] = WIRE_SEALED;
    xTaskNotifyGive(sealTask);
    xSemaphoreTake(sealDone, portMAX_DELAY);
    int rc = sealRc;
    if (rc != 0) {
      Serial.printf("Bluetooth: couldn't encrypt (%d)\n", rc);   // nothing sent, the counter is unchanged
    } else {
      txCounter++;
      ok = notifyRaw(sealWire, 1 + len + TAG_LEN);
      if (!ok) requestDrop("couldn't send to the phone");
    }
  }
  xSemaphoreGive(txLock);
  return ok;
}

// ---------- receiving (host task: copy, decrypt, file; never wait) ----------
static BleTunnel *tunnelFor(uint8_t id) {
  for (BleTunnel *t : tunnels) if (t->id == id && t->state != T_CLOSED) return t;
  return nullptr;
}

static void ringPut(BleTunnel *t, const uint8_t *d, size_t n) {
  if (t->head - t->tail + n > RX_CAP) { t->overflow = true; return; }
  for (size_t i = 0; i < n; i++) t->ring[(t->head + i) % RX_CAP] = d[i];
  __sync_synchronize();
  t->head += n;
}

static void handleInner(const uint8_t *m, size_t n) {
  if (n < 1) return;
  if (m[0] == 'n') { nudged = true; return; }   // something changed (a timer, find my pendant...)
  if (n < 2) return;
  BleTunnel *t = tunnelFor(m[1]);
  if (!t) return;
  switch (m[0]) {
    case 'o':   // opened (or not): [id][ok]
      if (n >= 3 && t->state == T_OPENING) t->state = m[2] ? T_OPEN : T_FAILED;
      break;
    case 'd':   // bytes from the server: [id][data...]
      if (t->state == T_OPEN) ringPut(t, m + 2, n - 2);
      break;
    case 'c':   // the server closed it (after the last 'd'): [id]
      t->state = t->state == T_OPENING ? T_FAILED : T_REMOTE_CLOSED;
      break;
  }
}

class RxCallbacks : public BLECharacteristicCallbacks {
  void onWrite(BLECharacteristic *c) override {
    uint8_t *d = c->getData();
    size_t n = c->getLength();
    if (n < 1) return;
    if (d[0] == WIRE_PLAIN) {   // handshake: the ble task deals with it
      if (n - 1 <= sizeof(hsMsg) && hsLen == 0) { memcpy(hsMsg, d + 1, n - 1); __sync_synchronize(); hsLen = n - 1; }
      return;
    }
    if (d[0] != WIRE_SEALED || linkState != L_LINKED || n < 1 + TAG_LEN + 1) return;
    static uint8_t inner[600];
    size_t len = n - 1 - TAG_LEN;
    if (len > sizeof(inner)) return;
    uint8_t iv[12];
    makeNonce(iv, 1, rxCounter);
    if (mbedtls_gcm_auth_decrypt(&gcmRx, len, iv, 12, nullptr, 0, d + 1 + len, TAG_LEN, d + 1, inner) != 0) {
      requestDrop("a packet failed its check");
      return;
    }
    rxCounter++;
    handleInner(inner, len);
  }
};

// A phone that keeps hanging up right after connecting (its app crashing, or switched off while
// iOS still reconnects) would keep the pendant busy every couple of seconds. After 3 quick
// hang-ups in a row, stop advertising for a while (30 s, doubling to 5 min); a link that holds
// for 30 s resets it.
static volatile uint32_t advResumeAt = 0;   // 0 = advertising normally
static int quickDrops = 0;
static uint32_t backoffMs = 0;

class ServerCallbacks : public BLEServerCallbacks {
  void onConnect(BLEServer *s, ble_gap_conn_desc *desc) override {
    mtu = 23;
    linkState = L_NONE;
    connectedAt = millis();
    connHandle = desc->conn_handle;
  }
  void onDisconnect(BLEServer *s, ble_gap_conn_desc *desc) override {
    connHandle = BLE_HS_CONN_HANDLE_NONE;
    linkState = L_NONE;
    failTunnels();
    if (millis() - connectedAt < 4000) {
      if (++quickDrops >= 3) {
        backoffMs = backoffMs ? min(backoffMs * 2, (uint32_t)300000) : 30000;
        advResumeAt = (millis() + backoffMs) | 1;
        quickDrops = 0;
        return;   // the ble task starts advertising again later
      }
    } else {
      quickDrops = 0;
      if (millis() - connectedAt > 30000) backoffMs = 0;
    }
    BLEDevice::startAdvertising();
  }
  void onMtuChanged(BLEServer *s, ble_gap_conn_desc *desc, uint16_t m) override { mtu = m; }
};

// Why the last connection ended (NimBLE reason code), reported from the ble task.
static volatile int lastDropReason = 0;
static struct ble_gap_event_listener gapListener;
static int gapEvent(struct ble_gap_event *e, void *) {
  if (e->type == BLE_GAP_EVENT_DISCONNECT) lastDropReason = e->disconnect.reason ? e->disconnect.reason : -1;
  return 0;
}

// ---------- the handshake (ble task) ----------
static void handshake(const uint8_t *m, size_t n) {
  if (n == 17 && m[0] == 'h') {   // phone: hello + its random number. (Also on a live link: start over.)
    if (mtu <= 64) { requestDrop("hello before the link was set up"); return; }
    xSemaphoreTake(txLock, portMAX_DELAY);   // nothing may be sent with the old key from here on
    linkState = L_NONE;
    failTunnels();
    memcpy(nonceA, m + 1, 16);
    esp_fill_random(nonceB, 16);
    uint8_t reply[1 + 1 + 16 + 32];
    reply[0] = WIRE_PLAIN;
    reply[1] = 'H';
    memcpy(reply + 2, nonceB, 16);
    hmac("pendant-ble-1 P", reply + 18);   // proves we know the token
    linkState = L_HELLO;
    bool ok = notifyRaw(reply, sizeof(reply));
    xSemaphoreGive(txLock);
    if (!ok) requestDrop("couldn't answer the phone's hello");
  } else if (n == 33 && m[0] == 'a' && linkState == L_HELLO) {   // phone: proof it knows the token
    uint8_t want[32];
    hmac("pendant-ble-1 A", want);
    if (!sameBytes(want, m + 1, 32)) { requestDrop("the phone doesn't know our token"); return; }
    uint8_t key[32];
    hmac("pendant-ble-1 K", key);
    xSemaphoreTake(txLock, portMAX_DELAY);
    // Start each one over before giving it the new key. Espressif's version works out part of the
    // key (the hash key H) only once per context, so after a reconnect it kept the first link's:
    // every packet failed its check on the phone, which hung up until the pendant was restarted.
    for (mbedtls_gcm_context *c : { &gcmTx, &gcmChk, &gcmRx }) {   // the host task only decrypts once linked
      mbedtls_gcm_free(c);
      mbedtls_gcm_init(c);
      mbedtls_gcm_setkey(c, MBEDTLS_CIPHER_ID_AES, key, 256);
    }
    memset(key, 0, sizeof(key));
    txCounter = 0;
    rxCounter = 0;
    __sync_synchronize();
    linkState = L_LINKED;
    xSemaphoreGive(txLock);
    uint8_t hello[64];
    hello[0] = 'W';
    size_t bl = min((size_t)gBuild.length(), sizeof(hello) - 1);
    memcpy(hello + 1, gBuild.c_str(), bl);
    if (sendSealed(hello, 1 + bl)) {
      busyEnded = millis();   // stays fast for a moment, then slow and low-power (keepSpeed)
      Serial.printf("Bluetooth: linked to the phone (MTU %u)\n", (unsigned)mtu);
    }
  }
}

// The link has two speeds: fast while something is being sent, slow (low power) when idle. The
// phone can only take one change at a time, and a second request right after the first is refused.
// That left the link slow for a question asked right after an answer (8 s to send 12 s of speech).
// So the ble task compares the real speed with the wanted one and asks until they match, and it
// waits a while before slowing down, so a follow-up question finds the link still fast.
#define SLOW_AFTER_MS 10000

static void keepSpeed() {
  static uint32_t checkedAt = 0, askedAt = 0;
  static int asks = 0, lastWant = -1;
  if (linkState != L_LINKED || connHandle == BLE_HS_CONN_HANDLE_NONE) { lastWant = -1; return; }
  if (!speedAsap && millis() - checkedAt < 200) return;
  speedAsap = false;
  checkedAt = millis();
  int want = __atomic_load_n(&busyCount, __ATOMIC_RELAXED) > 0 || millis() - busyEnded < SLOW_AFTER_MS;
  struct ble_gap_conn_desc d;
  if (ble_gap_conn_find(connHandle, &d) != 0) return;
  bool isFast = d.conn_itvl <= 24;   // units of 1.25 ms
  if (want != lastWant) { lastWant = want; asks = 0; askedAt = 0; }
  if (isFast == (bool)want) {
    if (asks) Serial.printf("Bluetooth: %s link (%u ms) after %d request%s\n", want ? "fast" : "slow",
                            (unsigned)(d.conn_itvl * 5 / 4), asks, asks == 1 ? "" : "s");
    asks = 0;
    return;
  }
  uint32_t wait = asks < 8 ? 400 : 30000;   // the phone may simply not want to: don't nag it
  if (askedAt && millis() - askedAt < wait) return;
  struct ble_gap_upd_params p = {};
  if (want) { p.itvl_min = 12; p.itvl_max = 24; p.latency = 0; p.supervision_timeout = 400; }   // 15-30 ms
  else { p.itvl_min = 96; p.itvl_max = 192; p.latency = 4; p.supervision_timeout = 600; }       // 120-240 ms
  int rc = ble_gap_update_params(connHandle, &p);
  if (rc && rc != BLE_HS_EALREADY) Serial.printf("Bluetooth: speed change refused (%d)\n", rc);
  askedAt = millis() | 1;
  asks++;
}

static void bleTask(void *) {
  for (;;) {
    keepSpeed();
    if (hsLen) {
      uint8_t m[sizeof(hsMsg)];
      size_t n = hsLen;
      memcpy(m, hsMsg, n);
      __sync_synchronize();
      hsLen = 0;
      handshake(m, n);
    }
    // a phone (or anything else) that connects but doesn't finish the handshake is let go,
    // so it can't hold the pendant's only connection
    if (connHandle != BLE_HS_CONN_HANDLE_NONE && linkState != L_LINKED && millis() - connectedAt > HANDSHAKE_MS)
      requestDrop("no handshake: letting go");
    if (lastDropReason) {
      int r = lastDropReason;
      lastDropReason = 0;
      // 0x213 = the phone hung up, 0x208 = signal lost (supervision timeout), 0x216 = we hung up
      Serial.printf("Bluetooth: disconnected (reason 0x%x)\n", r);
      if (advResumeAt) Serial.printf("Bluetooth: the phone keeps hanging up; pausing for %u s\n", (unsigned)(backoffMs / 1000));
    }
    if (advResumeAt && (int32_t)(millis() - advResumeAt) >= 0) {
      advResumeAt = 0;
      BLEDevice::startAdvertising();
    }
    if (dropRequested) {
      dropRequested = false;
      if (dropWhy) Serial.printf("Bluetooth: %s\n", dropWhy);
      if (connHandle != BLE_HS_CONN_HANDLE_NONE) ble_gap_terminate(connHandle, BLE_ERR_REM_USER_CONN_TERM);
      connectedAt = millis();
    }
    delay(20);
  }
}

// ---------- public ----------
void bleInit(const char *token, const char *fwBuild) {
  gToken = token;
  gBuild = fwBuild;
  txLock = xSemaphoreCreateMutex();
  for (BleTunnel *t : tunnels) t->ring = (uint8_t *)ps_malloc(RX_CAP);
  if (!bleTalk.ring || !bleNet.ring) { Serial.println("Bluetooth: no memory, staying off"); return; }
  mbedtls_gcm_init(&gcmTx);
  mbedtls_gcm_init(&gcmChk);
  mbedtls_gcm_init(&gcmRx);

  BLEDevice::init("Pendant");
  BLEDevice::setMTU(517);
  BLEServer *server = BLEDevice::createServer();
  server->setCallbacks(new ServerCallbacks());
  server->advertiseOnDisconnect(false);   // we restart it ourselves
  BLEService *svc = server->createService(SVC_UUID);
  BLECharacteristic *rx = svc->createCharacteristic(RX_UUID, BLECharacteristic::PROPERTY_WRITE | BLECharacteristic::PROPERTY_WRITE_NR);
  rx->setCallbacks(new RxCallbacks());
  txChr = svc->createCharacteristic(TX_UUID, BLECharacteristic::PROPERTY_NOTIFY);
  svc->start();

  BLEAdvertising *adv = BLEDevice::getAdvertising();
  adv->addServiceUUID(SVC_UUID);
  adv->setScanResponse(true);
  adv->setMinInterval(800);    // 0.5-1 s between adverts: the phone finds us within a second or two
  adv->setMaxInterval(1600);
  BLEDevice::startAdvertising();
  ble_gap_event_listener_register(&gapListener, gapEvent, nullptr);
  ready = true;
  sealDone = xSemaphoreCreateBinary();
  if (xTaskCreatePinnedToCore(sealTaskFn, "seal", 4096, nullptr, 5, &sealTask, 0) != pdPASS) {   // internal stack, on purpose
    sealTask = nullptr;
    Serial.println("Bluetooth: no memory for the encryption task");
  }
  xTaskCreatePinnedToCoreWithCaps(bleTask, "ble", 6144, nullptr, 4, nullptr, 0, MALLOC_CAP_SPIRAM);   // never touches flash
  Serial.println("Bluetooth: waiting for the phone");
}

bool bleLinked() { return ready && linkState == L_LINKED && connHandle != BLE_HS_CONN_HANDLE_NONE; }

bool bleTakeNudge() {
  if (!nudged) return false;
  nudged = false;
  return true;
}

void bleSetBusy(bool busy) {
  if (busy) { __atomic_add_fetch(&busyCount, 1, __ATOMIC_RELAXED); speedAsap = true; }
  else {
    busyEnded = millis();
    if (__atomic_sub_fetch(&busyCount, 1, __ATOMIC_RELAXED) < 0) __atomic_store_n(&busyCount, 0, __ATOMIC_RELAXED);
  }
}

void bleNoteFailure() {
  uint32_t now = millis();
  failTimes[0] = failTimes[1]; failTimes[1] = failTimes[2]; failTimes[2] = now ? now : 1;
  if (failTimes[0] && now - failTimes[0] < 300000) {   // 3 failures in 5 minutes
    unhealthyUntil = now + 600000;
    failTimes[0] = failTimes[1] = failTimes[2] = 0;
    Serial.println("Bluetooth: too many failures, using Wi-Fi for 10 minutes");
  }
}

bool bleHealthy() { return !unhealthyUntil || (int32_t)(millis() - unhealthyUntil) >= 0; }

// ---------- a tunnel ----------
int BleTunnel::open() {
  stop();
  if (!bleLinked()) return 0;
  head = tail = 0; overflow = false; lastCredit = 0;
  uint8_t newId;
  do { newId = ++nextId; } while (newId == 0 || newId == bleTalk.id || newId == bleNet.id);
  id = newId;
  state = T_OPENING;
  uint8_t m[2] = { 'O', id };
  if (!sendSealed(m, 2)) { state = T_CLOSED; return 0; }
  uint32_t t0 = millis();
  while (state == T_OPENING && millis() - t0 < 12000) delay(5);
  Serial.printf("Bluetooth: connection %u %s after %u ms\n", id, state == T_OPEN ? "open" : state == T_OPENING ? "timed out" : "refused", (unsigned)(millis() - t0));
  if (state != T_OPEN) {
    uint8_t c[2] = { 'C', id };   // let the phone drop it too, if it's still trying
    if (bleLinked()) sendSealed(c, 2);
    state = T_CLOSED;
    return 0;
  }
  return 1;
}

size_t BleTunnel::write(const uint8_t *buf, size_t size) {
  size_t chunk = maxInner() > 2 ? maxInner() - 2 : 0;
  if (!chunk) return 0;
  uint8_t m[600];
  size_t off = 0;
  while (off < size) {
    if (state != T_OPEN) return off;
    size_t n = min(chunk, size - off);
    m[0] = 'D'; m[1] = id;
    memcpy(m + 2, buf + off, n);
    if (!sendSealed(m, n + 2)) return off;
    off += n;
  }
  return size;
}

int BleTunnel::available() {
  if (overflow) return 0;
  return (int)(head - tail);
}

int BleTunnel::read(uint8_t *buf, size_t size) {
  int avail = available();
  if (avail <= 0) return state == T_OPEN ? 0 : -1;
  size_t n = min((size_t)avail, size);
  for (size_t i = 0; i < n; i++) buf[i] = ring[(tail + i) % RX_CAP];
  __sync_synchronize();
  tail += n;
  // credits: tell the phone how much we've read, so it sends more
  uint32_t consumed = tail;
  if (state == T_OPEN && (consumed - lastCredit >= CREDIT_EVERY || head == tail)) {
    uint8_t m[6] = { 'K', id, (uint8_t)consumed, (uint8_t)(consumed >> 8), (uint8_t)(consumed >> 16), (uint8_t)(consumed >> 24) };
    if (sendSealed(m, sizeof(m))) lastCredit = consumed;
  }
  return (int)n;
}

int BleTunnel::read() {
  uint8_t b;
  return read(&b, 1) == 1 ? b : -1;
}

int BleTunnel::peek() { return available() > 0 ? ring[tail % RX_CAP] : -1; }

void BleTunnel::stop() {
  if (state == T_OPEN || state == T_OPENING || state == T_REMOTE_CLOSED) {
    uint8_t m[2] = { 'C', id };
    if (bleLinked()) sendSealed(m, 2);
  }
  state = T_CLOSED;
}

uint8_t BleTunnel::connected() { return state == T_OPEN && bleLinked() && !overflow; }

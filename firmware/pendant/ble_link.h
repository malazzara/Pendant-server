// Bluetooth link to the phone app: the phone carries the pendant's requests to the server,
// so Wi-Fi can stay off while the phone is near. Protocol: docs/BLUETOOTH.md.
#pragma once
#include <Arduino.h>
#include <Client.h>

void bleInit(const char *token, const char *fwBuild);
bool bleLinked();         // a phone that knows our token is connected
bool bleTakeNudge();      // the phone asked us to check for news now (clears the flag)
void bleSetBusy(bool busy);   // ask for a faster link while something is going through
void bleNoteFailure();    // a request couldn't get through the phone
bool bleHealthy();        // false for a while after repeated failures (then Wi-Fi takes over)

// One connection to the server, through the phone. Works like a network socket:
// connect() opens it, write() sends, read()/available() receive, stop() closes.
// There are two, so a check-in and a question can go through at the same time.
class BleTunnel : public Client {
public:
  int connect(IPAddress ip, uint16_t port) override { return open(); }
  int connect(const char *host, uint16_t port) override { return open(); }
  size_t write(uint8_t b) override { return write(&b, 1); }
  size_t write(const uint8_t *buf, size_t size) override;
  int available() override;
  int read() override;
  int read(uint8_t *buf, size_t size) override;
  int peek() override;
  void flush() override {}
  void stop() override;
  uint8_t connected() override;
  operator bool() override { return bleLinked(); }

  // used by ble_link.cpp
  volatile uint8_t id = 0;
  volatile int state = 0;
  uint8_t *ring = nullptr;
  volatile uint32_t head = 0, tail = 0;   // byte counts: the Bluetooth task moves head, the reader tail
  volatile bool overflow = false;
  uint32_t lastCredit = 0;
private:
  int open();
};

extern BleTunnel bleTalk;   // questions, reading results aloud (audio task)
extern BleTunnel bleNet;    // check-ins, history, notes, updates (network task)

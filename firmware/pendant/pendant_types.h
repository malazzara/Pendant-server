#pragma once
// Types shared by pendant.ino and ui.ino (kept in a header so Arduino's
// automatic prototypes can see them).
#include <Arduino.h>
#include <time.h>

enum State { BOOTING, NO_WIFI, IDLE, LISTENING, THINKING, SPEAKING, SHOW_ERROR, WIFI_SETUP, UPDATING };
enum Scr { S_HOME, S_LISTEN, S_THINK, S_SPEAK, S_QUICK, S_SETTINGS, S_WIFI, S_SETUP, S_HISTORY, S_DETAIL, S_NOTES, S_CHARGING, S_MESSAGE, S_UPDATE, S_ALERT, S_PAIR, S_COUNT };
struct HistoryItem { String q, a; time_t t; };
struct NoteItem { String text, meta; };
struct AlarmItem { String id, label, kind; time_t at; };   // timers and reminders (rung by the pendant's clock)
struct InboxItem { String id, title, text; time_t t; };   // finished background jobs

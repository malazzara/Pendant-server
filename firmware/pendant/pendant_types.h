#pragma once
// Types shared by pendant.ino and ui.ino (kept in a header so Arduino's
// automatic prototypes can see them).
#include <Arduino.h>
#include <time.h>
#include <vector>
#include <lvgl.h>

enum State { BOOTING, NO_WIFI, IDLE, LISTENING, THINKING, SPEAKING, SHOW_ERROR, WIFI_SETUP, UPDATING };
enum Scr { S_HOME, S_LISTEN, S_THINK, S_SPEAK, S_QUICK, S_SETTINGS, S_WIFI, S_SETUP, S_HISTORY, S_DETAIL, S_NOTES, S_CHARGING, S_MESSAGE, S_UPDATE, S_ALERT, S_PAIR, S_COUNT };
struct HistoryItem { String q, a; time_t t; };
struct NoteItem { String text, meta; };
struct AlarmItem { String id, label, kind; time_t at; };   // timers and reminders (rung by the pendant's clock)
struct InboxItem { String id, title, text; time_t t; };   // finished background jobs

// The curved lists (ui.ino): a row's title, the line under it and its color, and whether a tap does something.
struct ListRow {
  String title, sub;
  uint32_t color;
  bool tap;
  int lines, split, next;   // two-line titles: where the first line ends and the second starts
};
// A line of a list, worked out once: each letter's picture (in the font) and place.
struct ListGlyph { const uint8_t *bits; int16_t x, end; int8_t top; uint8_t w, h; bool space; };
struct ListLine {
  const void *list; int row, part;   // whose line this is
  uint32_t used;                     // when it was last drawn (the oldest makes room for a new one)
  int count;
  ListGlyph g[80];
};
struct CurvedList {
  lv_obj_t *box, *spacer, *ticks;   // what scrolls, how far it can, and the ticks at the left edge
  int rowH, lines;                  // row height, and how many lines a title can take
  std::vector<ListRow> rows;
  const char *empty;                // what it says without rows
  int pressed;                      // the row under your finger, or -1
  void (*onTap)(int row);
};

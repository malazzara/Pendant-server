// ui.ino: every screen of the pendant, built with LVGL to match the Pendant UI design.
// Runs only on the main loop; the audio/network task talks to it through `state`
// and the shared data in pendant.ino.

// Type: nothing smaller than 20; 28 for main text, 40 for big words and percentages.
LV_FONT_DECLARE(font_inter_20);
LV_FONT_DECLARE(font_inter_24);
LV_FONT_DECLARE(font_inter_28);
LV_FONT_DECLARE(font_inter_40);
LV_FONT_DECLARE(font_clock_104);
LV_FONT_DECLARE(font_clock_44);
LV_FONT_DECLARE(font_icons_26);
LV_IMG_DECLARE(orb_teal);
LV_IMG_DECLARE(orb_coral);
LV_IMG_DECLARE(orb_amber);
LV_IMG_DECLARE(orb_blue);
// The orbs as LVGL draws them: with LV_COLOR_16_SWAP the color bytes must be swapped too, so
// copies are made in PSRAM at startup (prepOrbs). Everything uses these, never orb_* directly.
static lv_img_dsc_t orbImg[4];
enum { ORB_TEAL, ORB_CORAL, ORB_AMBER, ORB_BLUE };
static const lv_img_dsc_t *const orbSrc[4] = { &orb_teal, &orb_coral, &orb_amber, &orb_blue };
static void prepOrbs() {
  for (int i = 0; i < 4; i++) {
    orbImg[i] = *orbSrc[i];
#if LV_COLOR_16_SWAP
    const lv_img_dsc_t *o = orbSrc[i];
    uint8_t *d = (uint8_t *)heap_caps_malloc(o->data_size, MALLOC_CAP_SPIRAM);
    if (!d) continue;   // colors would be off, but nothing breaks
    memcpy(d, o->data, o->data_size);
    uint32_t px = o->header.w * o->header.h;
    for (uint32_t k = 0; k < px; k++) { uint8_t t = d[2 * k]; d[2 * k] = d[2 * k + 1]; d[2 * k + 1] = t; }
    orbImg[i].data = d;
#endif
  }
}

#define ICON_WIFI     "\xEF\x87\xAB"
#define ICON_MIC      "\xEF\x84\xB0"
#define ICON_MIC_OFF  "\xEF\x84\xB1"
#define ICON_MOON     "\xEF\x86\x86"
#define ICON_GEAR     "\xEF\x80\x93"
#define ICON_BACK     "\xEF\x81\x93"

#ifndef LCD_SPI_HZ
#define LCD_SPI_HZ 80000000   // screen link speed: 80 MHz tested clean on Michael's board (was 40)
#endif
#define COL_TEXT   0xF2F2F2
#define COL_SOFT   0xB4B4BA
#define COL_DIM    0x9A9AA0
#define COL_TILE   0x1C1C20
#define COL_BLUE   0x2F6FE0
#define COL_LINK   0x6FA3FF
#define COL_GREEN  0x3DDC84
#define COL_AMBER  0xFFBB3D
#define COL_NOTE   0x5C97FF

static lv_obj_t *scr[S_COUNT];
static Scr cur = S_HOME;

static lv_disp_draw_buf_t drawBuf;
static lv_disp_drv_t dispDrv;
static lv_indev_drv_t indevDrv;

// widgets that change after they are built
static lv_obj_t *homeTime, *homeDate, *homeHint, *homeCount, *homeHour[2];
static lv_obj_t *thinkSub;
static lv_obj_t *speakA, *speakBox;
static lv_obj_t *quickStatus, *tileBtn[4], *tileIcon[4], *tileLabel[4], *volSlider, *briSlider;
static lv_obj_t *updatePctLabel;
static lv_obj_t *detailWhen, *detailQ, *detailA, *detailBox;
static Scr detailFrom = S_HISTORY;   // the list it was opened from
static Scr cameFrom = S_HOME;        // the screen before this one
static lv_obj_t *chargeTime, *chargeArc, *chargePct, *chargeState;
static lv_obj_t *msgText;
static lv_obj_t *alertOrb, *alertTitleLbl, *alertTextLbl, *alertHint, *alertRing;

// touch / gesture tracking
static bool screenOff = false, swallowTouch = false;
static uint32_t lastActivity = 0;
static bool pressing = false, holdStarted = false, gestureBlocked = false, histAtTop = true;
static bool swipeFired = false;   // this touch already turned into a swipe
static int16_t px0, py0, lastX, lastY;
static uint32_t pressT0;
static int pendingSwipe = 0;     // 1 up, 2 down, 3 left, 4 right
static bool pendingTap = false;
static int batteryPct = -1;
static bool charging = false;    // battery is actively charging
static bool pluggedIn = false;   // USB power present (steady for 3 s)

// ---------------- small helpers ----------------
// Any direct use of the screen outside LVGL must wait for the last DMA part to finish.
static bool lcdDma = false;   // pixels go out by DMA (lcd_dma.cpp), which holds the screen's bus
static void panelBrightness(int v) {
  if (lcdDma) lcdDmaPause();
  panel->setBrightness(v);
  if (lcdDma) lcdDmaResume();
}

// Skip label updates that change nothing (each one re-lays out and redraws the label).
static void setText(lv_obj_t *l, const char *t) {
  const char *old = lv_label_get_text(l);
  if (old && strcmp(old, t) == 0) return;
  lv_label_set_text(l, t);
}

static lv_obj_t *newScreen() {
  lv_obj_t *s = lv_obj_create(NULL);
  lv_obj_set_style_bg_color(s, lv_color_black(), 0);
  lv_obj_set_style_bg_opa(s, LV_OPA_COVER, 0);
  lv_obj_clear_flag(s, LV_OBJ_FLAG_SCROLLABLE);
  return s;
}

static lv_obj_t *mkLabel(lv_obj_t *p, const char *t, const lv_font_t *f, uint32_t color) {
  lv_obj_t *l = lv_label_create(p);
  lv_label_set_text(l, t);
  lv_obj_set_style_text_font(l, f, 0);
  lv_obj_set_style_text_color(l, lv_color_hex(color), 0);
  return l;
}

// A centered text block of fixed width, top edge at y.
static lv_obj_t *mkCentered(lv_obj_t *p, const char *t, const lv_font_t *f, uint32_t color, int y, int w) {
  lv_obj_t *l = mkLabel(p, t, f, color);
  lv_obj_set_width(l, w);
  lv_obj_set_style_text_align(l, LV_TEXT_ALIGN_CENTER, 0);
  lv_label_set_long_mode(l, LV_LABEL_LONG_WRAP);
  lv_obj_align(l, LV_ALIGN_TOP_MID, 0, y);
  return l;
}

// At most `lines` lines (`gap` px between them); longer text ends in dots.
static void limitLines(lv_obj_t *l, int lines, int gap) {
  const lv_font_t *f = lv_obj_get_style_text_font(l, 0);
  lv_obj_set_style_text_line_space(l, gap, 0);
  lv_label_set_long_mode(l, LV_LABEL_LONG_DOT);
  lv_obj_set_height(l, lines * lv_font_get_line_height(f) + (lines - 1) * gap);
}

// How many pixels tall a text is in a font, wrapped at width w.
static int textHeight(const char *t, const lv_font_t *f, int w, int gap) {
  lv_point_t sz;
  lv_txt_get_size(&sz, t, f, 0, gap, w, LV_TEXT_FLAG_NONE);
  return sz.y;
}

static lv_obj_t *mkBox(lv_obj_t *p) {   // plain invisible container
  lv_obj_t *o = lv_obj_create(p);
  lv_obj_remove_style_all(o);
  return o;
}

static int orbZoom(int diameter) { return diameter * 256 / 140; }   // the sphere is 140 px across at 1:1
#define ORB_HALF 124   // the orb images are 248 px square (glow included), centered on the sphere

// LVGL 8.4's lv_img_set_zoom only redraws the new area, so a shrinking orb could leave a faint
// ring of old glow behind. Redraw the old (larger) area too; growing needs nothing extra.
static void orbSetZoom(lv_obj_t *o, int zoom) {
  int was = lv_img_get_zoom(o);
  if (zoom == was) return;
  if (zoom < was) {
    lv_area_t a;
    lv_obj_get_coords(o, &a);
    int cx = (a.x1 + a.x2) / 2, cy = (a.y1 + a.y2) / 2, r = ORB_HALF * was / 256 + 2;
    a.x1 = cx - r; a.x2 = cx + r; a.y1 = cy - r; a.y2 = cy + r;
    lv_obj_invalidate_area(o, &a);
  }
  lv_img_set_zoom(o, zoom);
}

static lv_obj_t *mkOrb(lv_obj_t *p, const lv_img_dsc_t *img, int diameter, int centerY) {
  lv_obj_t *o = lv_img_create(p);
  lv_img_set_src(o, img);
  lv_img_set_antialias(o, false);   // the orb is a soft glow: smoothing adds cost, not looks
  lv_img_set_zoom(o, orbZoom(diameter));
  lv_obj_align(o, LV_ALIGN_TOP_MID, 0, centerY - ORB_HALF);
  lv_obj_clear_flag(o, LV_OBJ_FLAG_CLICKABLE);
  return o;
}

static void zoomExec(void *o, int32_t v) { orbSetZoom((lv_obj_t *)o, v); }

static void loopZoom(lv_obj_t *o, int z1, int z2, int ms) {
  lv_anim_t a;
  lv_anim_init(&a);
  lv_anim_set_var(&a, o);
  lv_anim_set_exec_cb(&a, zoomExec);
  lv_anim_set_values(&a, z1, z2);
  lv_anim_set_time(&a, ms);
  lv_anim_set_playback_time(&a, ms);
  lv_anim_set_repeat_count(&a, LV_ANIM_REPEAT_INFINITE);
  lv_anim_set_path_cb(&a, lv_anim_path_ease_in_out);
  lv_anim_start(&a);
}

static const int LISTEN_CY = 192;
static const int LISTEN_D = 140, LISTEN_GROW = 34;   // the listening orb: at rest, and how much your voice adds
// ---------------- the ring around the edge ----------------
// Angles are in degrees, 0 at the top, clockwise. The screen's center is the corner between
// pixels 232 and 233, so a pixel's middle is at x + 0.5.
#define RING_C 233.0f
#define DEG (3.14159265f / 180.0f)
#define COL_TICK  0x4A4A52
#define COL_TEAL  0x39D9C8
#define COL_CORAL 0xFF6252

static inline int clampI(int v, int lo, int hi) { return v < lo ? lo : v > hi ? hi : v; }

// Blends a line with round ends (a dot, when both ends are the same) into a picture `stride`
// pixels wide whose first pixel is at (bx, by). Only pixels inside `clip` are touched.
static void drawCapsule(lv_color_t *buf, int stride, int bx, int by, const lv_area_t *clip,
                        float x0, float y0, float x1, float y1, float w, lv_color_t color, int opa = 255) {
  float h = w / 2, vx = x1 - x0, vy = y1 - y0, len2 = vx * vx + vy * vy;
  int ax = max((int)floorf(min(x0, x1) - h - 1), (int)clip->x1), bx2 = min((int)ceilf(max(x0, x1) + h + 1), (int)clip->x2);
  int ay = max((int)floorf(min(y0, y1) - h - 1), (int)clip->y1), by2 = min((int)ceilf(max(y0, y1) + h + 1), (int)clip->y2);
  for (int y = ay; y <= by2; y++) {
    lv_color_t *row = buf + (y - by) * stride - bx;
    for (int x = ax; x <= bx2; x++) {
      float px = x + 0.5f - x0, py = y + 0.5f - y0;
      float k = len2 > 0 ? (px * vx + py * vy) / len2 : 0;
      k = k < 0 ? 0 : k > 1 ? 1 : k;
      float dx = px - k * vx, dy = py - k * vy, d2 = dx * dx + dy * dy;
      if (d2 >= (h + 0.5f) * (h + 0.5f)) continue;
      float cov = h > 0.5f && d2 <= (h - 0.5f) * (h - 0.5f) ? 1 : h + 0.5f - sqrtf(d2);
      int o = (int)(cov * opa);
      row[x] = o >= 255 ? color : lv_color_mix(color, row[x], o < 0 ? 0 : o);
    }
  }
}

// The same, as a tick on the ring: from radius r0 to r1 at an angle. Centered on (cx, cy).
static void drawTick(lv_color_t *buf, int stride, int bx, int by, const lv_area_t *clip, float cx, float cy,
                     float deg, float r0, float r1, float w, lv_color_t color, int opa = 255) {
  float s = sinf(deg * DEG), c = -cosf(deg * DEG);
  drawCapsule(buf, stride, bx, by, clip, cx + r0 * s, cy + r0 * c, cx + r1 * s, cy + r1 * c, w, color, opa);
}

// ---- home: your next 12 hours ----
// The resting ring is a picture in PSRAM, drawn once and then only where it changes: all of it
// when the minute or a reminder changes, a few pixels a second at the end of the timer's line.
// The rest of the time showing it is a plain copy, and only of the edge (the middle is black).
static lv_color_t *ringPic = nullptr;   // 466 x 466
static lv_obj_t *homeRing;
static uint8_t ringOut[LCD_HEIGHT], ringIn[LCD_HEIGHT];   // each row's ring pixels: this far from the center
static float ringHour0 = 0;                 // where the next full hour is (0 = the clock isn't set yet)
static std::vector<int> ringDots;           // reminders, in minutes from now
static float ringArc = 0;                   // the timer's time left, in degrees (0 = no timer)

static void ringPaint(const lv_area_t *clip) {
  for (int y = clip->y1; y <= clip->y2; y++) memset(ringPic + y * LCD_WIDTH + clip->x1, 0, (clip->x2 - clip->x1 + 1) * sizeof(lv_color_t));
  bool set = ringHour0 > 0;
  for (int i = 0; i < 72; i++) {   // every 5 degrees, longer on the real hours
    bool hour = set && i % 6 == 0;
    drawTick(ringPic, LCD_WIDTH, 0, 0, clip, RING_C, RING_C, ringHour0 + i * 5, hour ? 211 : 216, 226, hour ? 2.6f : 2, lv_color_hex(hour ? COL_SOFT : COL_TICK));
  }
  if (ringArc > 0) {   // the timer's line, from the top
    const float R = 200, H = 3;
    lv_color_t col = lv_color_hex(COL_AMBER);
    float e = min(ringArc, 360.0f), ex = sinf(e * DEG), ey = -cosf(e * DEG);
    for (int y = clip->y1; y <= clip->y2; y++) {
      float dy = y + 0.5f - RING_C, o2 = (R + H + 1) * (R + H + 1) - dy * dy, i2 = (R - H - 1) * (R - H - 1) - dy * dy;
      if (o2 <= 0) continue;
      int xo = (int)sqrtf(o2) + 1, xi = i2 > 0 ? (int)sqrtf(i2) - 1 : 0;
      for (int x = max((int)clip->x1, 233 - xo); x <= min((int)clip->x2, 232 + xo); x++) {
        if (x >= 233 - xi && x < 233 + xi) { x = 232 + xi; continue; }
        float dx = x + 0.5f - RING_C, d2 = dx * dx + dy * dy;
        if (e < 360) {
          float past = ex * dy - ey * dx;   // > 0: clockwise of the end
          if (e <= 180 ? (dx < 0 || past > 0) : (dx < 0 && past > 0)) continue;
        }
        float cov = H + 0.5f - fabsf(sqrtf(d2) - R);
        if (cov <= 0) continue;
        lv_color_t &p = ringPic[y * LCD_WIDTH + x];
        p = cov >= 1 ? col : lv_color_mix(col, p, (uint8_t)(cov * 255));
      }
    }
    if (e < 360) {   // round ends
      drawCapsule(ringPic, LCD_WIDTH, 0, 0, clip, RING_C, RING_C - R, RING_C, RING_C - R, 2 * H, col);
      drawCapsule(ringPic, LCD_WIDTH, 0, 0, clip, RING_C + R * ex, RING_C + R * ey, RING_C + R * ex, RING_C + R * ey, 2 * H, col);
    }
  }
  for (int m : ringDots) {   // reminders: a dot with a black gap around it
    float x = RING_C + 219 * sinf(m * 0.5f * DEG), y = RING_C - 219 * cosf(m * 0.5f * DEG);
    drawCapsule(ringPic, LCD_WIDTH, 0, 0, clip, x, y, x, y, 26, lv_color_black());
    drawCapsule(ringPic, LCD_WIDTH, 0, 0, clip, x, y, x, y, 18, lv_color_hex(COL_LINK));
  }
  drawTick(ringPic, LCD_WIDTH, 0, 0, clip, RING_C, RING_C, 0, 196, 226, 6, lv_color_hex(COL_TEXT));   // now
}

// Redraw the part of a ring object between two radii, for a slice of its angles.
static void ringInvalidate(lv_obj_t *o, float deg0, float deg1, float r0, float r1) {
  float x1 = 999, y1 = 999, x2 = -999, y2 = -999;
  for (int i = 0; i < 6; i++) {
    float a = (i % 3 == 0 ? deg0 : i % 3 == 1 ? (deg0 + deg1) / 2 : deg1) * DEG, r = i < 3 ? r0 : r1;
    float x = RING_C + r * sinf(a), y = RING_C - r * cosf(a);
    x1 = min(x1, x); x2 = max(x2, x); y1 = min(y1, y); y2 = max(y2, y);
  }
  lv_area_t a = { (lv_coord_t)(o->coords.x1 + clampI((int)x1 - 4, 0, 465)), (lv_coord_t)(o->coords.y1 + clampI((int)y1 - 4, 0, 465)),
                  (lv_coord_t)(o->coords.x1 + clampI((int)x2 + 4, 0, 465)), (lv_coord_t)(o->coords.y1 + clampI((int)y2 + 4, 0, 465)) };
  lv_obj_invalidate_area(o, &a);
}

static void homeRingDraw(lv_event_t *e) {
  lv_obj_t *o = lv_event_get_target(e);
  lv_draw_ctx_t *dc = lv_event_get_draw_ctx(e);
  lv_area_t a;
  if (!_lv_area_intersect(&a, dc->clip_area, &o->coords)) return;
  lv_opa_t opa = lv_obj_get_style_opa_recursive(o, LV_PART_MAIN);   // while the screen fades in
  int bw = lv_area_get_width(dc->buf_area);
  for (int y = a.y1; y <= a.y2; y++) {
    int py = y - o->coords.y1;
    if (!ringOut[py]) continue;
    const lv_color_t *src = ringPic + py * LCD_WIDTH - o->coords.x1;
    lv_color_t *dst = (lv_color_t *)dc->buf + (y - dc->buf_area->y1) * bw - dc->buf_area->x1;
    int c = o->coords.x1 + 233;
    for (int side = 0; side < 2; side++) {
      int xa = side ? c + ringIn[py] : c - ringOut[py], xb = side ? c + ringOut[py] - 1 : c - ringIn[py] - 1;
      xa = max(xa, (int)a.x1); xb = min(xb, (int)a.x2);
      if (xa > xb) continue;
      if (opa >= LV_OPA_MAX) memcpy(dst + xa, src + xa, (xb - xa + 1) * sizeof(lv_color_t));
      else for (int x = xa; x <= xb; x++) if (src[x].full) dst[x] = lv_color_mix(src[x], dst[x], opa);
    }
  }
}

// A full-screen object that only draws (touches go through it).
static lv_obj_t *mkRing(lv_obj_t *p, lv_event_cb_t draw, void *arg) {
  lv_obj_t *o = mkBox(p);
  lv_obj_set_size(o, LCD_WIDTH, LCD_HEIGHT);
  lv_obj_clear_flag(o, LV_OBJ_FLAG_CLICKABLE);
  lv_obj_clear_flag(o, LV_OBJ_FLAG_SCROLLABLE);
  lv_obj_add_event_cb(o, draw, LV_EVENT_DRAW_MAIN, arg);
  return o;
}

static void initHomeRing(lv_obj_t *s) {
  ringPic = (lv_color_t *)heap_caps_malloc(LCD_WIDTH * LCD_HEIGHT * sizeof(lv_color_t), MALLOC_CAP_SPIRAM);
  if (!ringPic) return;   // no memory: home works without its ring
  for (int y = 0; y < LCD_HEIGHT; y++) {
    float dy = y + 0.5f - RING_C, o2 = 229.0f * 229.0f - dy * dy, i2 = 194.0f * 194.0f - dy * dy;
    ringOut[y] = o2 > 0 ? min(233, (int)sqrtf(o2) + 1) : 0;
    ringIn[y] = i2 > 0 ? (int)sqrtf(i2) : 0;
  }
  lv_area_t all = { 0, 0, LCD_WIDTH - 1, LCD_HEIGHT - 1 };
  ringPaint(&all);
  homeRing = mkRing(s, homeRingDraw, nullptr);
}

// New times for the ring: hour0 (degrees to the next full hour), reminders and the timer.
static void updateHomeRing(float hour0, const std::vector<int> &dots, float arc) {
  if (!ringPic) return;
  if (hour0 != ringHour0 || dots != ringDots || (arc > 0) != (ringArc > 0) || fabsf(arc - ringArc) > 5) {
    ringHour0 = hour0; ringDots = dots; ringArc = arc;
    lv_area_t all = { 0, 0, LCD_WIDTH - 1, LCD_HEIGHT - 1 };
    ringPaint(&all);
    for (int i = 0; i < 24; i++) ringInvalidate(homeRing, i * 15, i * 15 + 15, 194, 228);
  } else if (arc != ringArc) {   // a second passed: only the end of the timer's line moved
    float lo = min(arc, ringArc), hi = max(arc, ringArc);
    ringArc = arc;
    if (lo >= 360) return;
    hi = min(hi, 360.0f);
    float xa = RING_C + 200 * sinf(lo * DEG), ya = RING_C - 200 * cosf(lo * DEG), xb = RING_C + 200 * sinf(hi * DEG), yb = RING_C - 200 * cosf(hi * DEG);
    lv_area_t a = { (lv_coord_t)(min(xa, xb) - 6), (lv_coord_t)(min(ya, yb) - 6), (lv_coord_t)(max(xa, xb) + 6), (lv_coord_t)(max(ya, yb) + 6) };
    ringPaint(&a);
    lv_obj_t *o = homeRing;
    lv_area_move(&a, o->coords.x1, o->coords.y1);
    lv_obj_invalidate_area(o, &a);
  }
}

// ---- talking: 72 lines growing in from the edge ----
// Where each line's pixels are never changes, only how far in they are lit. So they are worked
// out once (about 80 KB of PSRAM), and a frame just copies the lit ones. Only the slices of the
// ring that changed are redrawn.
#define VOICE_LINES 72
#define VOICE_MAX   42          // the longest line
#define VOICE_CAP   20000       // room for pixels (they take about 17,000)
static uint32_t *voicePx = nullptr;             // x (9 bits), y (9), depth in quarter pixels + 8 (8), strength (6)
static uint16_t voiceFirst[VOICE_LINES + 1];
static lv_area_t voiceBox[VOICE_LINES];
static uint8_t voiceLen[VOICE_LINES];           // how long each line is now, in quarter pixels
static lv_color_t voiceShade[3][64];            // each color, from black to full
static lv_obj_t *voiceRing[3];
enum { VOICE_LISTEN, VOICE_THINK, VOICE_SPEAK };

static void initVoicePixels() {
  static const uint32_t cols[3] = { COL_CORAL, COL_AMBER, COL_NOTE };
  for (int k = 0; k < 3; k++) for (int i = 0; i < 64; i++) voiceShade[k][i] = lv_color_mix(lv_color_hex(cols[k]), lv_color_black(), i * 255 / 63);
  uint32_t *px = (uint32_t *)heap_caps_malloc(VOICE_CAP * sizeof(uint32_t), MALLOC_CAP_SPIRAM);
  if (!px) return;   // no memory: no ring while talking
  const float H = 1.7f;   // half a line's width
  int n = 0;
  for (int i = 0; i < VOICE_LINES; i++) {
    float s = sinf(i * 5 * DEG), c = -cosf(i * 5 * DEG);
    float xa = RING_C + 180 * s, xb = RING_C + 229 * s, ya = RING_C + 180 * c, yb = RING_C + 229 * c;
    lv_area_t &b = voiceBox[i];
    b.x1 = clampI((int)min(xa, xb) - 3, 0, 465); b.x2 = clampI((int)max(xa, xb) + 3, 0, 465);
    b.y1 = clampI((int)min(ya, yb) - 3, 0, 465); b.y2 = clampI((int)max(ya, yb) + 3, 0, 465);
    voiceFirst[i] = n;
    for (int y = b.y1; y <= b.y2; y++) for (int x = b.x1; x <= b.x2; x++) {
      float dx = x + 0.5f - RING_C, dy = y + 0.5f - RING_C;
      float t = fabsf(dx * c - dy * s);           // sideways from the line's middle
      if (t >= H + 0.5f) continue;
      float r = dx * s + dy * c;                  // along it
      float cov = H + 0.5f - (r > 226 ? sqrtf((r - 226) * (r - 226) + t * t) : t);
      int a = clampI((int)(cov * 63 + 0.5f), 0, 63);
      float depth = 226 - r - sqrtf(max(0.0f, H * H - t * t));   // the round inner end reaches further in the middle
      if (!a || depth > VOICE_MAX + 1 || n >= VOICE_CAP) continue;
      px[n++] = (uint32_t)x | (uint32_t)y << 9 | (uint32_t)clampI((int)(depth * 4 + 8.5f), 0, 255) << 18 | (uint32_t)a << 26;
    }
  }
  voiceFirst[VOICE_LINES] = n;
  voicePx = px;
}

static void voiceDraw(lv_event_t *e) {
  if (!voicePx) return;
  lv_obj_t *o = lv_event_get_target(e);
  const lv_color_t *shade = voiceShade[(int)(intptr_t)lv_event_get_user_data(e)];
  lv_draw_ctx_t *dc = lv_event_get_draw_ctx(e);
  lv_area_t a;
  if (!_lv_area_intersect(&a, dc->clip_area, &o->coords)) return;
  lv_opa_t opa = lv_obj_get_style_opa_recursive(o, LV_PART_MAIN);
  bool solid = opa >= LV_OPA_MAX;
  int ox = o->coords.x1, oy = o->coords.y1, bw = lv_area_get_width(dc->buf_area);
  lv_color_t *buf = (lv_color_t *)dc->buf + (oy - dc->buf_area->y1) * bw + ox - dc->buf_area->x1;
  lv_area_move(&a, -ox, -oy);
  for (int i = 0; i < VOICE_LINES; i++) {
    if (!_lv_area_is_on(&a, &voiceBox[i])) continue;
    int lit = voiceLen[i] + 8 + 2;
    for (uint32_t *p = voicePx + voiceFirst[i], *end = voicePx + voiceFirst[i + 1]; p < end; p++) {
      uint32_t v = *p;
      int y = (v >> 9) & 511;
      if (y < a.y1) continue;
      if (y > a.y2) break;   // they are in order, top to bottom
      int x = v & 511;
      int in = lit - (int)((v >> 18) & 255);
      if (x < a.x1 || x > a.x2 || in <= 0) continue;
      int s = v >> 26;
      if (in < 4) s = s * in / 4;
      lv_color_t &d = buf[y * bw + x];
      d = solid ? shade[s] : lv_color_mix(shade[s], d, opa);   // the screen is black under the ring
    }
  }
}

// The next frame of the ring while listening, thinking or speaking.
static void voiceStep(int kind, float t, float level) {
  if (!voicePx) return;
  float changedIn[24], changedOut[24];
  for (int g = 0; g < 24; g++) { changedIn[g] = 0; changedOut[g] = 99; }
  for (int i = 0; i < VOICE_LINES; i++) {
    float r = i * 5 * DEG, n;
    if (kind == VOICE_LISTEN) {   // follows your voice
      n = 8 + 34 * min(level, 1.0f) * powf(fabsf(sinf(r * 2.5f + t * 1.3f) * cosf(r * 4 - t * 2.1f)), 0.8f);
    } else if (kind == VOICE_THINK) {   // a comet, going around at 210 degrees a second
      float behind = fmodf(t * 210 - i * 5 + 360, 360);
      n = 8 + 24 * expf(-behind / 46);
    } else n = 8 + 9 * (0.5f + 0.5f * sinf(r * 6 - t * 5));   // a slow ripple
    int q = clampI((int)(n * 4 + 0.5f), 0, VOICE_MAX * 4), was = voiceLen[i];
    if (q == was) continue;
    voiceLen[i] = q;
    changedIn[i / 3] = max(changedIn[i / 3], max(q, was) / 4.0f);
    changedOut[i / 3] = min(changedOut[i / 3], min(q, was) / 4.0f);
  }
  for (int g = 0; g < 24; g++) if (changedIn[g] > 0)
    ringInvalidate(voiceRing[kind], g * 15, g * 15 + 10, 226 - changedIn[g] - 2, 226 - changedOut[g] + 1);
}

// ---------------- curved lists ----------------
// One list for History, Notes, Wi-Fi and Settings. LVGL does the scrolling; the rows are drawn
// here, so each one can follow the round edge and fade toward the top and bottom for the price
// of drawing its text. What a row says is worked out once (setRows): each frame only finds how
// much of it fits.
#define LIST_Y     82     // the list shows from here ...
#define LIST_END   412    // ... to here
#define LIST_MID   241    // the middle row's center
static CurvedList histList, notesList, wifiList, setList;

static int listMaxScroll(CurvedList *l) { return max(0, (int)l->rows.size() - 1) * l->rowH; }

// The left end of a line of text at height y (from the center), and how much room it has there.
static void listEdge(float dy, int *x, int *w) {
  dy = min(170.0f, fabsf(dy));
  *x = (int)(RING_C - sqrtf(186.0f * 186.0f - dy * dy)) + 4;
  *w = min(336, 2 * (233 - *x) + 12);
}

// How many bytes of a line fit in w pixels, leaving room for the dots if it has to be cut.
static int fitBytes(const char *t, int len, const lv_font_t *f, int w, bool *cutOff) {
  int dots = lv_font_get_glyph_width(f, 0x2026, 0), x = 0, fit = 0;
  uint32_t i = 0;
  *cutOff = false;
  while (i < (uint32_t)len) {
    uint32_t c = _lv_txt_encoded_next(t, &i);
    uint32_t j = i, next = i < (uint32_t)len ? _lv_txt_encoded_next(t, &j) : 0;
    x += lv_font_get_glyph_width(f, c, next);
    if (x > w) { *cutOff = true; break; }
    if (x + dots <= w) fit = i;
  }
  if (!*cutOff) return len;
  while (fit > 0 && t[fit - 1] == ' ') fit--;
  return fit;
}

static void listText(lv_draw_ctx_t *dc, const char *t, int len, const lv_font_t *f, uint32_t color, float bright, int x, int y, int w) {
  int h = lv_font_get_line_height(f);
  if (y > dc->clip_area->y2 || y + h < dc->clip_area->y1) return;
  bool cutOff;
  int n = fitBytes(t, len, f, w, &cutOff);
  char buf[160];
  n = min(n, (int)sizeof(buf) - 4);
  memcpy(buf, t, n);
  if (cutOff) memcpy(buf + n, "\xE2\x80\xA6", 4); else buf[n] = 0;
  lv_draw_label_dsc_t d;
  lv_draw_label_dsc_init(&d);
  d.font = f;
  d.color = lv_color_mix(lv_color_hex(color), lv_color_black(), (uint8_t)(255 * bright));   // fading on black is just a darker color
  d.flag = LV_TEXT_FLAG_EXPAND;   // one line, never wrapped
  lv_area_t a = { (lv_coord_t)x, (lv_coord_t)y, (lv_coord_t)(x + w + 20), (lv_coord_t)(y + h - 1) };
  lv_draw_label(dc, &d, &a, buf, NULL);
}

// The same line, much faster. Finding out what fits and drawing letters through LVGL cost most of
// a frame, and was redone for every 16-line strip of it. Here a line is measured once and kept, and
// its letters are copied straight into the strip: they sit on one plain color, so the 16 shades of
// a letter's edge are worked out once per line.
#define LINE_CACHE 24   // more than are ever on the screen at once
static ListLine *lineCache = nullptr;
static uint32_t lineClock = 0;

static bool glyphOf(const lv_font_t *f, uint32_t c, uint32_t next, int x, ListGlyph *g) {
  lv_font_glyph_dsc_t d;
  bool ok = lv_font_get_glyph_dsc(f, &d, c, next);
  g->x = x + (ok ? d.ofs_x : 0);
  g->end = x + d.adv_w;
  g->w = ok ? d.box_w : 0;
  g->h = ok ? d.box_h : 0;
  g->top = ok ? f->line_height - f->base_line - d.box_h - d.ofs_y : 0;
  g->bits = g->w && g->h ? lv_font_get_glyph_bitmap(d.resolved_font, c) : nullptr;
  g->space = c == ' ';
  return ok;
}

static void listLinesForget(CurvedList *l) {   // its rows changed
  if (lineCache) for (int i = 0; i < LINE_CACHE; i++) if (lineCache[i].list == l) lineCache[i].list = nullptr;
}

static ListLine *lineOf(CurvedList *l, int row, int part, const char *t, int len, const lv_font_t *f) {
  if (!lineCache) {
    lineCache = (ListLine *)ps_calloc(LINE_CACHE, sizeof(ListLine));
    if (!lineCache) return nullptr;
  }
  ListLine *old = &lineCache[0];
  lineClock++;
  for (int i = 0; i < LINE_CACHE; i++) {
    ListLine *c = &lineCache[i];
    if (c->list == l && c->row == row && c->part == part) { c->used = lineClock; return c; }
    if (!c->list) { if (old->list) old = c; }
    else if (old->list && c->used < old->used) old = c;
  }
  old->list = l; old->row = row; old->part = part; old->used = lineClock; old->count = 0;
  uint32_t at = 0;
  int x = 0;
  while (at < (uint32_t)len && old->count < 80 && x <= 336) {   // no line is wider than 336
    uint32_t c = _lv_txt_encoded_next(t, &at), j = at, next = at < (uint32_t)len ? _lv_txt_encoded_next(t, &j) : 0;
    ListGlyph *g = &old->g[old->count++];
    glyphOf(f, c, next, x, g);
    x = g->end;
  }
  return old;
}

static void blitGlyph(const ListGlyph *g, int x, int y, const lv_color_t *shade, lv_color_t *buf, int bw, const lv_area_t *clip) {
  const uint16_t bg = shade[0].full;
  if (!g->bits) return;
  y += g->top;
  int x0 = max(0, clip->x1 - x), x1 = min((int)g->w, clip->x2 - x + 1);
  int y0 = max(0, clip->y1 - y), y1 = min((int)g->h, clip->y2 - y + 1);
  for (int r = y0; r < y1; r++) {
    lv_color_t *d = buf + (y + r) * bw + x;
    int n = r * g->w + x0;   // 4 bits each, one after the other
    for (int c = x0; c < x1; c++, n++) {
      uint8_t b = g->bits[n >> 1], v = n & 1 ? b & 15 : b >> 4;
      if (v) d[c] = d[c].full == bg ? shade[v] : lv_color_mix(shade[15], d[c], v * 17);   // letters can touch
    }
  }
}

static void listLine(lv_draw_ctx_t *dc, CurvedList *l, int row, int part, const char *t, int len, const lv_font_t *f,
                     uint32_t color, float bright, lv_color_t bg, int x, int y, int w) {
  if (y > dc->clip_area->y2 || y + lv_font_get_line_height(f) < dc->clip_area->y1 || !len) return;
  ListLine *ln = lineOf(l, row, part, t, len, f);
  if (!ln) { listText(dc, t, len, f, color, bright, x, y, w); return; }
  lv_color_t shade[16], ink = lv_color_mix(lv_color_hex(color), lv_color_black(), (uint8_t)(255 * bright));
  for (int i = 0; i < 16; i++) shade[i] = lv_color_mix(ink, bg, i * 17);
  int bw = lv_area_get_width(dc->buf_area);
  lv_color_t *buf = (lv_color_t *)dc->buf - dc->buf_area->y1 * bw - dc->buf_area->x1;
  int n = ln->count;
  if (n && ln->g[n - 1].end > w) {   // too long: cut it and end with dots
    ListGlyph dots;
    glyphOf(f, 0x2026, 0, 0, &dots);
    while (n > 0 && ln->g[n - 1].end + dots.end > w) n--;
    while (n > 0 && ln->g[n - 1].space) n--;
    int at = n ? ln->g[n - 1].end : 0;
    blitGlyph(&dots, x + at + dots.x, y, shade, buf, bw, dc->clip_area);
  }
  for (int i = 0; i < n; i++) blitGlyph(&ln->g[i], x + ln->g[i].x, y, shade, buf, bw, dc->clip_area);
}


static void listPaint(CurvedList *l, lv_draw_ctx_t *dc) {
  lv_area_t clip;
  if (!_lv_area_intersect(&clip, dc->clip_area, &l->box->coords)) return;
  const lv_area_t *was = dc->clip_area;
  dc->clip_area = &clip;
  int ox = l->box->coords.x1, oy = l->box->coords.y1 - LIST_Y, scroll = lv_obj_get_scroll_y(l->box);
  lv_opa_t opa = lv_obj_get_style_opa_recursive(l->box, LV_PART_MAIN);
  for (int i = max(0, (scroll - 200) / l->rowH); i < (int)l->rows.size(); i++) {
    const ListRow &r = l->rows[i];
    int mid = LIST_MID + i * l->rowH - scroll;
    if (mid - l->rowH / 2 > LIST_END) break;
    if (mid + l->rowH / 2 < LIST_Y || oy + mid - l->rowH / 2 > clip.y2 || oy + mid + l->rowH / 2 < clip.y1) continue;
    int x, w;
    listEdge(mid - 233, &x, &w);
    float far = min(1.0f, abs(mid - 233) / 150.0f), k = opa / 255.0f;
    if (i == l->pressed) {
      lv_draw_rect_dsc_t d;
      lv_draw_rect_dsc_init(&d);
      d.bg_color = lv_color_hex(0x18181B);
      d.radius = 16;
      lv_area_t a = { (lv_coord_t)(ox + x - 14), (lv_coord_t)(oy + mid - l->rowH / 2 + 2), (lv_coord_t)(ox + x + w + 8), (lv_coord_t)(oy + mid + l->rowH / 2 - 2) };
      lv_draw_rect(dc, &d, &a);
    }
    int y = oy + mid - 15 - r.lines * 14;
    const char *t = r.title.c_str();
    int len = r.title.length();
    float bright = (1 - 0.5f * far) * k;
    lv_color_t bg = i == l->pressed ? lv_color_hex(0x18181B) : lv_color_black();
    listLine(dc, l, i, 0, t, r.lines == 1 ? len : r.split, &font_inter_24, COL_TEXT, bright, bg, ox + x, y, w);
    if (r.lines > 1) listLine(dc, l, i, 1, t + r.next, len - r.next, &font_inter_24, COL_TEXT, bright, bg, ox + x, y + 28, w);
    listLine(dc, l, i, 2, r.sub.c_str(), r.sub.length(), &font_inter_20, r.color, (1 - 0.4f * far) * k, bg, ox + x, y + r.lines * 28 + 4, w);
  }
  if (l->rows.empty() && l->empty) {
    lv_draw_label_dsc_t d;
    lv_draw_label_dsc_init(&d);
    d.font = &font_inter_24;
    d.color = lv_color_mix(lv_color_hex(COL_DIM), lv_color_black(), opa);
    d.align = LV_TEXT_ALIGN_CENTER;
    d.line_space = 6;
    lv_area_t a = { (lv_coord_t)(ox + 73), (lv_coord_t)(oy + 190), (lv_coord_t)(ox + 393), (lv_coord_t)(oy + 330) };
    lv_draw_label(dc, &d, &a, l->empty, NULL);
  }
  dc->clip_area = was;
}

static void listDraw(lv_event_t *e) { listPaint((CurvedList *)lv_event_get_user_data(e), lv_event_get_draw_ctx(e)); }

// The ticks at the left edge turn as the list scrolls, past a marker that stays put.
static void ticksPaint(CurvedList *l, lv_draw_ctx_t *dc) {
  lv_obj_t *o = l->ticks;
  lv_area_t clip;
  if (!_lv_area_intersect(&clip, dc->clip_area, &o->coords)) return;
  if (clip.x1 - o->coords.x1 > 160) return;   // nothing on the right side
  lv_color_t *buf = (lv_color_t *)dc->buf;
  int bw = lv_area_get_width(dc->buf_area);
  int opa = lv_obj_get_style_opa_recursive(o, LV_PART_MAIN);
  float cx = o->coords.x1 + RING_C, cy = o->coords.y1 + RING_C;
  // where the ticks are: worked out once per frame, not for every strip of it
  static float ts[32], tc[32];
  static int ticks = 0, tickScroll = INT_MIN;
  int scroll = lv_obj_get_scroll_y(l->box);
  if (scroll != tickScroll) {
    tickScroll = scroll;
    ticks = 0;
    float turn = fmodf(scroll / 226.0f / DEG, 5);   // the ticks move with the rows' left ends
    for (float a = 200 - turn; a <= 340 && ticks < 32; a += 5) {
      if (a < 200) continue;
      ts[ticks] = sinf(a * DEG); tc[ticks++] = -cosf(a * DEG);
    }
  }
  for (int i = 0; i < ticks; i++) {
    float y = cy + 226 * tc[i], y2 = cy + 216 * tc[i];
    if (max(y, y2) + 3 < clip.y1 || min(y, y2) - 3 > clip.y2) continue;
    drawCapsule(buf, bw, dc->buf_area->x1, dc->buf_area->y1, &clip, cx + 216 * ts[i], cy + 216 * tc[i], cx + 226 * ts[i], y, 2, lv_color_hex(COL_TICK), opa);
  }
  drawTick(buf, bw, dc->buf_area->x1, dc->buf_area->y1, &clip, cx, cy, 270, 200, 226, 6, lv_color_hex(COL_TEAL), opa);
}

static void listTicksDraw(lv_event_t *e) { ticksPaint((CurvedList *)lv_event_get_user_data(e), lv_event_get_draw_ctx(e)); }

static void listEvent(lv_event_t *e) {
  CurvedList *l = (CurvedList *)lv_event_get_user_data(e);
  lv_event_code_t code = lv_event_get_code(e);
  if (code == LV_EVENT_SCROLL) {   // LVGL redraws the list itself; the ticks also run above and below it
    ringInvalidate(l->ticks, 200, 219, 214, 228);
    ringInvalidate(l->ticks, 311, 340, 214, 228);
    return;
  }
  int row = -1;
  if (code == LV_EVENT_PRESSED || code == LV_EVENT_CLICKED) {
    lv_point_t p;
    lv_indev_get_point(lv_indev_get_act(), &p);
    int y = p.y - LIST_MID + l->rowH / 2 + lv_obj_get_scroll_y(l->box);
    row = y >= 0 && y / l->rowH < (int)l->rows.size() && l->rows[y / l->rowH].tap ? y / l->rowH : -1;
  }
  if (code == LV_EVENT_CLICKED) {
    if (row >= 0 && !swipeFired && l->onTap) l->onTap(row);   // the end of a swipe isn't a tap
    return;
  }
  if (row != l->pressed) { l->pressed = row; lv_obj_invalidate(l->box); }   // pressed, let go, or it began to scroll
}

static void mkCurvedList(CurvedList *l, lv_obj_t *s, int rowH, int lines, int end, void (*onTap)(int)) {
  l->rowH = rowH; l->lines = lines; l->onTap = onTap; l->pressed = -1; l->empty = nullptr;
  l->box = mkBox(s);
  lv_obj_set_size(l->box, LCD_WIDTH, end - LIST_Y);
  lv_obj_set_pos(l->box, 0, LIST_Y);
  lv_obj_set_scrollbar_mode(l->box, LV_SCROLLBAR_MODE_OFF);
  lv_obj_set_scroll_dir(l->box, LV_DIR_VER);
  l->spacer = mkBox(l->box);
  lv_obj_set_size(l->spacer, 1, end - LIST_Y);
  lv_obj_clear_flag(l->spacer, LV_OBJ_FLAG_CLICKABLE);
  lv_obj_add_event_cb(l->box, listDraw, LV_EVENT_DRAW_MAIN, l);
  l->ticks = mkRing(s, listTicksDraw, l);
  static const lv_event_code_t codes[] = { LV_EVENT_SCROLL, LV_EVENT_PRESSED, LV_EVENT_CLICKED, LV_EVENT_RELEASED, LV_EVENT_PRESS_LOST, LV_EVENT_SCROLL_BEGIN };
  for (lv_event_code_t c : codes) lv_obj_add_event_cb(l->box, listEvent, c, l);
}

static void addRow(std::vector<ListRow> &rows, const String &title, const String &sub, uint32_t color, bool tap) {
  ListRow r;
  r.title = title; r.sub = sub; r.color = color; r.tap = tap;
  r.lines = 1; r.split = r.next = 0;
  rows.push_back(r);
}

// New rows. Keeps the place you scrolled to, unless `toTop`: then the first row sits just above the middle.
static void setRows(CurvedList *l, std::vector<ListRow> &rows, const char *empty, bool toTop) {
  bool same = rows.size() == l->rows.size() && empty == l->empty;
  for (size_t i = 0; same && i < rows.size(); i++)
    same = rows[i].title == l->rows[i].title && rows[i].sub == l->rows[i].sub && rows[i].color == l->rows[i].color;
  bool wasEmpty = l->rows.empty();
  if (!same) {
    for (auto &r : rows) {
      r.title.replace("\n", " ");
      if (l->lines < 2) continue;
      // where the second line starts: always the same place, so words don't jump while it scrolls,
      // and only at a space, so a price like $3.42 stays whole
      const char *t = r.title.c_str();
      int len = r.title.length(), x = 0, space = 0;
      uint32_t at = 0;
      while (at < (uint32_t)len && x <= 290) {
        if (t[at] == ' ') space = at;
        uint32_t c = _lv_txt_encoded_next(t, &at);
        x += lv_font_get_glyph_width(&font_inter_24, c, 0);
      }
      if (x <= 290 || !space) continue;   // it fits on one line, or it's one long word
      r.lines = 2; r.split = space; r.next = space + 1;
    }
    l->rows.swap(rows);
    listLinesForget(l);
    l->empty = empty;
    l->pressed = -1;
    lv_obj_update_layout(l->box);   // before the first visit it has no height yet
    lv_obj_set_height(l->spacer, lv_obj_get_height(l->box) + listMaxScroll(l));
    lv_obj_invalidate(l->box);
  }
  lv_obj_update_layout(l->box);
  if (toTop || wasEmpty) lv_obj_scroll_to_y(l->box, min(l->rowH, listMaxScroll(l)), LV_ANIM_OFF);
  else if (lv_obj_get_scroll_y(l->box) > listMaxScroll(l)) lv_obj_scroll_to_y(l->box, listMaxScroll(l), LV_ANIM_OFF);
}

// ---------------- the morphing orb ----------------
// One orb, drawn above every screen, that glides, resizes and cross-fades its color as the
// pendant goes home (teal) -> listening (coral) -> thinking (amber) -> speaking (blue).
struct OrbLook { const lv_img_dsc_t *img; int d, cy, pulseLo, pulseHi, pulseMs; };
enum { LOOK_NONE = -1, LOOK_HOME, LOOK_LISTEN, LOOK_THINK, LOOK_SPEAK };
static const OrbLook LOOKS[] = {
  { &orbImg[ORB_TEAL], 104, 284, 0, 0, 0 },          // home: still (breathing cost a redraw every frame)
  { &orbImg[ORB_CORAL], LISTEN_D, LISTEN_CY, 0, 0, 0 },   // listening: follows your voice
  { &orbImg[ORB_AMBER], 124, 160, 0, 0, 0 },          // thinking and speaking: still, the ring moves
  { &orbImg[ORB_BLUE], 54, 82, 0, 0, 0 },
};
static lv_obj_t *morphImg[2];
static int morphFront = 0;
static const lv_img_dsc_t *morphSrc = nullptr;
static int morphD = 104, morphCy = 284;          // where the orb is right now
static int fromD, fromCy, toD, toCy;
static const OrbLook *morphLook = nullptr;
static bool morphMoving = false, morphShown = false;
static int morphPosToken;                        // the animation's handle

static void orbPlace(lv_obj_t *o, int d, int cy) {
  orbSetZoom(o, orbZoom(d));
  lv_obj_align(o, LV_ALIGN_TOP_MID, 0, cy - ORB_HALF);
}

static void opaExec(void *o, int32_t v) { lv_obj_set_style_img_opa((lv_obj_t *)o, (lv_opa_t)v, 0); }

static void morphPosExec(void *, int32_t v) {   // v: 0..1000
  morphD = fromD + (toD - fromD) * v / 1000;
  morphCy = fromCy + (toCy - fromCy) * v / 1000;
  orbPlace(morphImg[0], morphD, morphCy);
  orbPlace(morphImg[1], morphD, morphCy);
}

static lv_obj_t *homeOrb;
static void homeOrbShow(bool on);
static void morphDone(lv_anim_t *) {
  morphMoving = false;
  if (homeOrb && morphLook == &LOOKS[LOOK_HOME]) {   // settled at home: hand over to the still picture
    lv_anim_del(morphImg[0], opaExec); lv_anim_del(morphImg[1], opaExec);
    lv_obj_set_style_img_opa(morphImg[0], 0, 0); lv_obj_set_style_img_opa(morphImg[1], 0, 0);
    homeOrbShow(true);
    return;
  }
  if (morphLook && morphLook->pulseMs) loopZoom(morphImg[morphFront], orbZoom(morphLook->pulseLo), orbZoom(morphLook->pulseHi), morphLook->pulseMs);
}

static void fadeTo(lv_obj_t *o, int to, int ms) {
  lv_anim_del(o, opaExec);
  lv_anim_t a;
  lv_anim_init(&a);
  lv_anim_set_var(&a, o);
  lv_anim_set_exec_cb(&a, opaExec);
  lv_anim_set_values(&a, lv_obj_get_style_img_opa(o, 0), to);
  lv_anim_set_time(&a, ms);
  lv_anim_set_path_cb(&a, lv_anim_path_ease_in_out);
  lv_anim_start(&a);
}

// The orb at rest on the home screen is a picture made once at startup: the orb resized to its
// home size and blended onto black, so drawing it is a plain copy (about 1 ms) instead of
// resizing and blending a 248 px image every frame (about 19 ms, most of a swipe's frame).
// It sits behind the home screen's text and slides with it. The gliding orb (layer_top) takes
// over whenever the orb moves or changes color.
static bool homeOrbOn = false;
static lv_img_dsc_t homeOrbDsc;

static void makeStillOrb(lv_img_dsc_t *out, const lv_img_dsc_t *src, int d) {
  int SW = src->header.w, SH = src->header.h;
  int S = (SW * orbZoom(d) + 255) / 256;
  const uint16_t *col = (const uint16_t *)src->data;
  const uint8_t *alpha = src->data + SW * SH * 2;
  uint16_t *dst = (uint16_t *)heap_caps_malloc(S * S * 2, MALLOC_CAP_SPIRAM);
  if (!dst) return;
  float k = (float)SW / S;
  for (int y = 0; y < S; y++) {
    float v = (y + 0.5f) * k - 0.5f;
    int y0 = (int)floorf(v); float fy = v - y0;
    for (int x = 0; x < S; x++) {
      float u = (x + 0.5f) * k - 0.5f;
      int x0 = (int)floorf(u); float fx = u - x0;
      float r = 0, g = 0, b = 0;
      for (int j = 0; j < 2; j++) for (int i = 0; i < 2; i++) {
        int sx = x0 + i, sy = y0 + j;
        if (sx < 0 || sy < 0 || sx >= SW || sy >= SH) continue;
        float w = (i ? fx : 1 - fx) * (j ? fy : 1 - fy) * alpha[sy * SW + sx] / 255.0f;
        uint16_t c = col[sy * SW + sx];
        r += w * ((c >> 11) & 31); g += w * ((c >> 5) & 63); b += w * (c & 31);
      }
      uint16_t c = ((uint16_t)lroundf(r) << 11) | ((uint16_t)lroundf(g) << 5) | (uint16_t)lroundf(b);
#if LV_COLOR_16_SWAP
      c = (uint16_t)((c << 8) | (c >> 8));
#endif
      dst[y * S + x] = c;
    }
  }
  memset(out, 0, sizeof(*out));
  out->header.cf = LV_IMG_CF_TRUE_COLOR;
  out->header.w = S;
  out->header.h = S;
  out->data_size = S * S * 2;
  out->data = (const uint8_t *)dst;
}

static void initHomeOrb() {
  makeStillOrb(&homeOrbDsc, &orb_teal, LOOKS[LOOK_HOME].d);   // from the original (unswapped) colors
  if (!homeOrbDsc.data) return;   // no memory: the gliding orb does it all, as before
  homeOrb = lv_img_create(scr[S_HOME]);
  lv_img_set_src(homeOrb, &homeOrbDsc);
  lv_obj_align(homeOrb, LV_ALIGN_TOP_MID, 0, LOOKS[LOOK_HOME].cy - homeOrbDsc.header.h / 2);
  lv_obj_clear_flag(homeOrb, LV_OBJ_FLAG_CLICKABLE);
  lv_obj_move_to_index(homeOrb, homeRing ? 1 : 0);   // behind the clock and the hints
  lv_obj_add_flag(homeOrb, LV_OBJ_FLAG_HIDDEN);
}

static void homeOrbShow(bool on) {
  if (!homeOrb) return;
  if (on) lv_obj_clear_flag(homeOrb, LV_OBJ_FLAG_HIDDEN); else lv_obj_add_flag(homeOrb, LV_OBJ_FLAG_HIDDEN);
  homeOrbOn = on;
}

static void morphTo(int lookIdx) {
  const OrbLook *look = lookIdx < 0 ? nullptr : &LOOKS[lookIdx];
  lv_anim_del(morphImg[0], zoomExec);
  lv_anim_del(morphImg[1], zoomExec);
  lv_anim_del(&morphPosToken, morphPosExec);
  if (homeOrb) {
    if (homeOrbOn) {
      if (lookIdx == LOOK_HOME) return;
      if (lookIdx == LOOK_NONE) {   // swiping away: the orb leaves with the home screen
        morphLook = nullptr; morphShown = false; morphMoving = false;
        return;
      }
      // leaving home for another look: the gliding orb takes over from the still one
      lv_anim_del(morphImg[0], opaExec); lv_anim_del(morphImg[1], opaExec);
      lv_img_set_src(morphImg[morphFront], LOOKS[LOOK_HOME].img);
      morphSrc = LOOKS[LOOK_HOME].img;
      lv_obj_set_style_img_opa(morphImg[1 - morphFront], 0, 0);
      lv_obj_set_style_img_opa(morphImg[morphFront], 255, 0);
      morphD = LOOKS[LOOK_HOME].d; morphCy = LOOKS[LOOK_HOME].cy;
      orbPlace(morphImg[0], morphD, morphCy); orbPlace(morphImg[1], morphD, morphCy);
      morphShown = true;
      homeOrbShow(false);
    } else if (lookIdx == LOOK_HOME && !morphShown) {   // back home from a screen without the orb
      lv_anim_del(morphImg[0], opaExec); lv_anim_del(morphImg[1], opaExec);
      lv_obj_set_style_img_opa(morphImg[0], 0, 0); lv_obj_set_style_img_opa(morphImg[1], 0, 0);
      morphD = LOOKS[LOOK_HOME].d; morphCy = LOOKS[LOOK_HOME].cy;
      morphLook = &LOOKS[LOOK_HOME]; morphShown = true; morphMoving = false;
      homeOrbShow(true);   // arrives with the home screen as it slides in
      return;
    }
  }
  morphLook = look;
  if (!look) {   // a screen without the orb: fade it away
    fadeTo(morphImg[0], 0, 200); fadeTo(morphImg[1], 0, 200);
    morphShown = false; morphMoving = false;
    return;
  }
  if (!morphShown) {   // coming back: appear in place
    morphD = look->d; morphCy = look->cy;
    orbPlace(morphImg[0], morphD, morphCy); orbPlace(morphImg[1], morphD, morphCy);
  }
  if (look->img != morphSrc || !morphShown) {   // cross-fade to the new color
    int back = 1 - morphFront;
    lv_img_set_src(morphImg[back], look->img);
    lv_obj_set_style_img_opa(morphImg[back], 0, 0);
    // short: while both colors show, every frame draws two enlarged orbs (the slow part)
    fadeTo(morphImg[back], 255, morphShown ? 220 : 180);
    fadeTo(morphImg[morphFront], 0, 220);
    morphFront = back;
    morphSrc = look->img;
  }
  morphShown = true;
  fromD = morphD; fromCy = morphCy; toD = look->d; toCy = look->cy;
  morphMoving = true;
  lv_anim_t a;
  lv_anim_init(&a);
  lv_anim_set_var(&a, &morphPosToken);
  lv_anim_set_exec_cb(&a, morphPosExec);
  lv_anim_set_values(&a, 0, 1000);
  lv_anim_set_time(&a, (fromD == toD && fromCy == toCy) ? 1 : 260);
  lv_anim_set_path_cb(&a, lv_anim_path_ease_out);   // moves at once, settles gently: feels responsive
  lv_anim_set_ready_cb(&a, morphDone);
  lv_anim_start(&a);
}

static void initMorphOrb() {
  for (int i = 0; i < 2; i++) {
    morphImg[i] = lv_img_create(lv_layer_top());
    lv_img_set_src(morphImg[i], &orbImg[ORB_TEAL]);
    lv_img_set_antialias(morphImg[i], false);
    lv_obj_clear_flag(morphImg[i], LV_OBJ_FLAG_CLICKABLE);
    lv_obj_set_style_img_opa(morphImg[i], 0, 0);
    orbPlace(morphImg[i], morphD, morphCy);
  }
}

static void orbForScreen(Scr s) {
  switch (s) {
    case S_HOME:   morphTo(LOOK_HOME); break;
    case S_LISTEN: morphTo(LOOK_LISTEN); break;
    case S_THINK:  morphTo(LOOK_THINK); break;
    case S_SPEAK:  morphTo(LOOK_SPEAK); break;
    default:       morphTo(LOOK_NONE); break;
  }
}

static lv_obj_t *mkScrollList(lv_obj_t *p, int y, int w, int h) {
  lv_obj_t *l = mkBox(p);
  lv_obj_set_size(l, w, h);
  lv_obj_align(l, LV_ALIGN_TOP_MID, 0, y);
  lv_obj_set_flex_flow(l, LV_FLEX_FLOW_COLUMN);
  lv_obj_set_scrollbar_mode(l, LV_SCROLLBAR_MODE_OFF);
  lv_obj_set_scroll_dir(l, LV_DIR_VER);
  lv_obj_add_flag(l, LV_OBJ_FLAG_SCROLLABLE);
  return l;
}

static lv_obj_t *mkPillButton(lv_obj_t *p, const char *text, uint32_t bg, int y) {
  lv_obj_t *b = mkBox(p);
  lv_obj_set_size(b, LV_SIZE_CONTENT, 48);
  lv_obj_set_style_pad_hor(b, 26, 0);
  lv_obj_set_style_radius(b, 24, 0);
  lv_obj_set_style_bg_color(b, lv_color_hex(bg), 0);
  lv_obj_set_style_bg_opa(b, LV_OPA_COVER, 0);
  lv_obj_set_style_bg_opa(b, LV_OPA_70, LV_STATE_PRESSED);
  lv_obj_add_flag(b, LV_OBJ_FLAG_CLICKABLE);
  lv_obj_align(b, LV_ALIGN_TOP_MID, 0, y);
  lv_obj_t *l = mkLabel(b, text, &font_inter_20, 0xFFFFFF);
  lv_obj_center(l);
  return b;
}

static void timeText(char *buf, size_t n) {
  struct tm t;
  if (getLocalTime(&t, 0)) snprintf(buf, n, "%d:%02d", t.tm_hour % 12 == 0 ? 12 : t.tm_hour % 12, t.tm_min);
  else snprintf(buf, n, "--:--");
}

static void dateText(char *buf, size_t n) {
  static const char *days[] = { "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" };
  static const char *mons[] = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" };
  struct tm t;
  if (getLocalTime(&t, 0)) snprintf(buf, n, "%s, %s %d", days[t.tm_wday], mons[t.tm_mon], t.tm_mday);
  else buf[0] = 0;
}

static String whenText(time_t when) {
  if (when < 1700000000) return "";
  struct tm now, t;
  time_t nowT = time(nullptr);
  localtime_r(&nowT, &now);
  localtime_r(&when, &t);
  char buf[24];
  if (t.tm_year == now.tm_year && t.tm_yday == now.tm_yday)
    snprintf(buf, sizeof(buf), "%d:%02d %s", t.tm_hour % 12 == 0 ? 12 : t.tm_hour % 12, t.tm_min, t.tm_hour < 12 ? "AM" : "PM");
  else if (t.tm_year == now.tm_year && t.tm_yday == now.tm_yday - 1) snprintf(buf, sizeof(buf), "Yesterday");
  else {
    static const char *mons[] = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" };
    snprintf(buf, sizeof(buf), "%s %d", mons[t.tm_mon], t.tm_mday);
  }
  return String(buf);
}

static String sleepLabel() {
  if (setSleepSec == 0) return "Never";
  if (setSleepSec < 60) return String(setSleepSec) + " sec";
  return String(setSleepSec / 60) + " min";
}

int uiBatteryPct() { return batteryPct; }
bool uiCharging() { return charging; }

// Everything on home that follows the clock: the time, the date line, what's next, and the ring.
// Runs once a second, and right before home slides in.
static void refreshHome() {
  char t[16], d[40];
  timeText(t, sizeof(t));
  dateText(d, sizeof(d));
  setText(homeTime, t);
  // "Sun, Dec 27  ·  82%" (green while charging), or "No Wi-Fi" in the battery's place.
  String line = d, right;
  if (!bleLinked() && WiFi.status() != WL_CONNECTED) right = "No Wi-Fi";
  else if (batteryPct >= 0) right = charging ? String("#3DDC84 ") + batteryPct + "%#" : String(batteryPct) + "%";
  if (line.length() && right.length()) line += "  \xC2\xB7  ";
  line += right;
  // A wide line ("No Wi-Fi") would meet the hour labels when they pass beside it: make it smaller then.
  lv_point_t w;
  lv_txt_get_size(&w, line.c_str(), &font_inter_24, 0, 0, LV_COORD_MAX, LV_TEXT_FLAG_RECOLOR);
  const lv_font_t *f = w.x > 250 ? &font_inter_20 : &font_inter_24;
  if (lv_obj_get_style_text_font(homeDate, 0) != f) lv_obj_set_style_text_font(homeDate, f, 0);
  setText(homeDate, line.c_str());

  // What's next: the soonest timer, a job in progress, the next reminder, or the usual hint.
  time_t now = time(nullptr);
  struct tm lt;
  bool clockSet = getLocalTime(&lt, 0);
  time_t minute = clockSet ? now - lt.tm_sec : now;
  long timerLeft = 0, remindLeft = 0;
  time_t remindAt = 0;
  String timerLabel, remindLabel, job;
  std::vector<int> dots;
  xSemaphoreTake(dataLock, portMAX_DELAY);
  for (auto &a : alarms) {
    long left = (long)(a.at - now);
    if (left <= 0) continue;
    if (a.kind == "timer") {
      if (left < 6 * 3600 && (!timerLeft || left < timerLeft)) { timerLeft = left; timerLabel = a.label; }
    } else if (clockSet && a.at - minute < 12 * 3600) {
      dots.push_back((int)((a.at - minute) / 60));
      if (!remindLeft || left < remindLeft) { remindLeft = left; remindAt = a.at; remindLabel = a.label; }
    }
  }
  if (!runningJobs.empty()) job = runningJobs[0];
  xSemaphoreGive(dataLock);

  String hint, count;
  if (state == NO_WIFI) hint = "Connecting...";
  else if (timerLeft) hint = timerLabel.length() ? timerLabel : String("Timer");
  else if (job.length()) hint = String("Working on ") + job;
  else if (remindLeft) hint = whenText(remindAt) + "  \xC2\xB7  " + remindLabel;
  else hint = setMic ? "Hold to talk" : "Microphone is off";
  if (timerLeft) {   // the countdown stays up while Wi-Fi reconnects: it rings either way
    char b[16];
    if (timerLeft >= 3600) snprintf(b, sizeof(b), "%ld:%02ld:%02ld", timerLeft / 3600, (timerLeft / 60) % 60, timerLeft % 60);
    else snprintf(b, sizeof(b), "%ld:%02ld", timerLeft / 60, timerLeft % 60);
    count = b;
  }
  setText(homeHint, hint.c_str());
  setText(homeCount, count.c_str());

  // The ring: half a degree a minute, so the next full hour is up to 30 degrees on.
  float hour0 = clockSet ? (60 - lt.tm_min) * 0.5f : 0;
  updateHomeRing(hour0, dots, min(360.0f, timerLeft / 10.0f));
  if (!homeRing) return;
  int near3 = clockSet ? (int)lroundf((90 - hour0) / 30) : 0;   // the hour mark closest to 3 o'clock; 9 is six hours on
  for (int i = 0; i < 2; i++) {
    char h[8] = "";
    if (clockSet) {
      int hr = (lt.tm_hour + 1 + near3 + 6 * i) % 24;
      snprintf(h, sizeof(h), "%d %s", hr % 12 == 0 ? 12 : hr % 12, hr < 12 ? "AM" : "PM");
      float a = (hour0 + 30 * near3 + 180 * i) * DEG;
      lv_obj_set_pos(homeHour[i], (int)lroundf(RING_C + 168 * sinf(a)) - 40, (int)lroundf(RING_C - 168 * cosf(a)) - 12);
    }
    setText(homeHour[i], h);
  }
}

// ---------------- navigation ----------------
static void enterScreen(Scr s);

static void go(Scr s, lv_scr_load_anim_t anim) {
  if (s == cur) return;
  cameFrom = cur;
  cur = s;
  enterScreen(s);
  orbForScreen(s);
  lv_scr_load_anim(scr[s], anim, 150, 0, false);   // short: fewer frames to draw, feels snappier
}

static void startTalk() {
  if (!setMic) {
    xSemaphoreTake(dataLock, portMAX_DELAY);
    errorText = "The microphone is off. Swipe down to turn it on.";
    xSemaphoreGive(dataLock);
    state = SHOW_ERROR;
    return;
  }
  if (state == SPEAKING && recStereo) {   // interrupt: stop the answer and listen right away
    state = LISTENING;   // first: the audio task goes home only from an answer
    talkHeld = true;
    bargeIn = true;
    stopPlayback = true;
    return;
  }
  if ((state == IDLE || state == SHOW_ERROR) && recStereo) {
    talkHeld = true;
    state = LISTENING;
    xTaskNotifyGive(audioTaskHandle);
  }
}

static void stopTalk() { talkHeld = false; }

static void handleSwipe(int dir) {
  lv_scr_load_anim_t anim = dir == 1 ? LV_SCR_LOAD_ANIM_MOVE_TOP : dir == 2 ? LV_SCR_LOAD_ANIM_MOVE_BOTTOM
                           : dir == 3 ? LV_SCR_LOAD_ANIM_MOVE_LEFT : LV_SCR_LOAD_ANIM_MOVE_RIGHT;
  Scr to = cur;
  switch (cur) {
    case S_HOME:     to = dir == 2 ? S_QUICK : dir == 1 ? S_HISTORY : dir == 3 ? S_NOTES : S_HOME; break;
    case S_QUICK:    if (dir == 1) to = S_HOME; break;
    case S_HISTORY:  if (dir == 4 || (dir == 2 && histAtTop)) to = S_HOME; break;
    case S_NOTES:    if (dir == 4) to = S_HOME; break;
    case S_SETTINGS: if (dir == 4) to = S_QUICK; break;
    case S_WIFI:     if (dir == 4) to = S_SETTINGS; break;
    case S_PAIR:     if (dir == 4) to = S_SETTINGS; break;
    case S_DETAIL:   if (dir == 4) to = detailFrom; break;
    case S_CHARGING: to = S_HOME; break;
    case S_SPEAK:    stopPlayback = true; break;
    case S_MESSAGE:  state = IDLE; to = S_HOME; break;
    case S_ALERT:    dismissAlert(); to = S_HOME; break;
    default: break;
  }
  if (to != cur) go(to, anim);
}

static void wakeScreen() {
  if (screenOff) {
    screenOff = false;
    panelBrightness(setBrightness * 255 / 100);
  }
  lastActivity = millis();
}

// ---------------- display + touch drivers ----------------
// Pixels go out by DMA while LVGL draws the next part into the other buffer; the SPI
// interrupt tells LVGL the buffer is free again (flushDone). If the DMA device couldn't be
// set up, fall back to the library's blocking transfer.
static void flushDone(void *d) { lv_disp_flush_ready((lv_disp_drv_t *)d); }

static void flushCb(lv_disp_drv_t *d, const lv_area_t *a, lv_color_t *px) {
  uint32_t w = a->x2 - a->x1 + 1, h = a->y2 - a->y1 + 1;
  if (!lcdDma) {
#if LV_COLOR_16_SWAP
    panel->draw16bitBeRGBBitmap(a->x1, a->y1, (uint16_t *)&px->full, w, h);
#else
    panel->draw16bitRGBBitmap(a->x1, a->y1, (uint16_t *)&px->full, w, h);
#endif
    lv_disp_flush_ready(d);
    return;
  }
  lcdDmaDraw(a->x1, a->y1, w, h, (uint16_t *)&px->full);   // returns at once; flushDone runs when sent
}

// Scrolling a list, the fast way. For every 16-line strip LVGL goes through every object on the
// screen again, which took longer than drawing the text (about 20 of the 36 ms a frame took).
// While only the list itself changed, and nothing lies over it, paint the strips here instead.
static uint32_t listFastFrames = 0;

static bool othersIn(const lv_area_t *a, lv_obj_t *parent, CurvedList *l) {   // does anything but the list show here?
  for (uint32_t i = 0; i < lv_obj_get_child_cnt(parent); i++) {
    lv_obj_t *o = lv_obj_get_child(parent, i);
    lv_area_t common;
    if (o == l->box || o == l->ticks || lv_obj_has_flag(o, LV_OBJ_FLAG_HIDDEN)) continue;
    if (lv_obj_get_style_opa(o, LV_PART_MAIN) <= LV_OPA_MIN) continue;
    if (lv_obj_check_type(o, &lv_img_class) && lv_obj_get_style_img_opa(o, LV_PART_MAIN) <= LV_OPA_MIN) continue;   // the orb, put away
    if (_lv_area_intersect(&common, &o->coords, a)) return true;
  }
  return false;
}

static void listRefr(lv_timer_t *t) {
  lv_disp_t *disp = (lv_disp_t *)t->user_data;
  CurvedList *l = nullptr;
  for (CurvedList *c : { &histList, &notesList, &wifiList, &setList })
    if (c->box && lv_obj_get_screen(c->box) == disp->act_scr) l = c;
  if (l && lcdDma && disp->inv_p && !disp->prev_scr && !disp->scr_to_load) {
    lv_obj_update_layout(disp->act_scr);
    int kept = 0;
    uint32_t t0 = lv_tick_get(), px = 0;
    for (int i = 0; i < disp->inv_p; i++) {
      lv_area_t a = disp->inv_areas[i];
      int w = lv_area_get_width(&a);
      if (w * 2 > (int)drawBuf.size || othersIn(&a, disp->act_scr, l) || othersIn(&a, lv_layer_top(), l) || othersIn(&a, lv_layer_sys(), l)) {
        disp->inv_areas[kept++] = a;
        continue;
      }
      _lv_refr_set_disp_refreshing(disp);
      lv_draw_ctx_t *dc = dispDrv.draw_ctx;
      int step = (drawBuf.size / w) & ~1;   // the panel wants even rows
      for (int y = a.y1; y <= a.y2; y += step) {
        lv_area_t part = { a.x1, (lv_coord_t)y, a.x2, (lv_coord_t)min(y + step - 1, (int)a.y2) };
        int n = lv_area_get_size(&part);
        dc->buf = drawBuf.buf_act;
        dc->buf_area = &part;
        dc->clip_area = &part;
        memset(dc->buf, 0, n * sizeof(lv_color_t));   // black
        listPaint(l, dc);
        ticksPaint(l, dc);
        while (drawBuf.flushing) {}   // the other buffer is still on its way to the screen
        drawBuf.flushing = 1;
        drawBuf.flushing_last = 0;
        flushCb(&dispDrv, &part, (lv_color_t *)drawBuf.buf_act);
        drawBuf.buf_act = drawBuf.buf_act == drawBuf.buf1 ? drawBuf.buf2 : drawBuf.buf1;
        px += n;
      }
    }
    disp->inv_p = kept;
    if (px) { listFastFrames++; if (!kept) monitorCb(&dispDrv, lv_tick_elaps(t0), px); }
  }
  _lv_disp_refr_timer(t);   // the rest, the normal way
}


// TEMP: frame-time meter (prints every 2 s while the screen is changing)
static uint32_t perfFrames = 0, perfMs = 0, perfMax = 0, perfPx = 0, perfT0 = 0;
static void monitorCb(lv_disp_drv_t *, uint32_t ms, uint32_t px) {
  perfFrames++; perfMs += ms; perfPx += px; if (ms > perfMax) perfMax = ms;
  uint32_t now = millis();
  if (now - perfT0 >= 2000) {
    if (perfFrames > 3) Serial.printf("UI: %u frames in %u ms (%.0f fps), avg %u ms, worst %u ms, %u kpx/frame, screen %d\n",
      (unsigned)perfFrames, (unsigned)(now - perfT0), perfFrames * 1000.0f / (now - perfT0), (unsigned)(perfMs / perfFrames),
      (unsigned)perfMax, (unsigned)(perfPx / perfFrames / 1000), (int)cur);
    perfFrames = perfMs = perfMax = perfPx = 0; perfT0 = now;
  }
}

static void rounderCb(lv_disp_drv_t *d, lv_area_t *a) {   // the panel wants even-aligned areas
  if (a->x1 % 2) a->x1--;
  if (a->y1 % 2) a->y1--;
  if (a->x2 % 2 == 0) a->x2++;
  if (a->y2 % 2 == 0) a->y2++;
}

// Reads the touch chip: 1 = finger down (x, y set), 0 = no finger, -1 = the chip didn't answer.
// Same exchange as the library's getPoint(), which can't tell "no finger" from "no answer".
static int touchRead(int16_t &x, int16_t &y) {
  uint8_t b[15];
  Wire.beginTransmission(0x5A);
  Wire.write(0xD0); Wire.write(0x00);
  if (Wire.endTransmission() != 0) return -1;
  if (Wire.requestFrom((uint8_t)0x5A, (size_t)sizeof(b)) != sizeof(b)) return -1;
  if (Wire.readBytes(b, sizeof(b)) != sizeof(b)) return -1;
  Wire.beginTransmission(0x5A);
  Wire.write(0xD0); Wire.write(0x00); Wire.write(0xAB);
  if (Wire.endTransmission() != 0) return -1;
  int fingers = b[5] & 0x7F;
  if (b[6] != 0xAB || fingers == 0 || fingers > 2 || (b[0] & 0x0F) != 0x06) return 0;
  x = LCD_WIDTH - ((b[1] << 4) | (b[3] >> 4));     // the panel is mounted upside down
  y = LCD_HEIGHT - ((b[2] << 4) | (b[3] & 0x0F));
  return 1;
}

// The touch chip sometimes stops answering (seen while holding to talk) and stays that way, which
// left the pendant deaf to touch until a restart. After a few missed answers in a row, reset it.
static int touchPoll(int16_t &x, int16_t &y) {
  static int misses = 0;
  static uint32_t resetAt = 0, resets = 0;
  if (resetAt && millis() - resetAt < 80) return -1;   // starting up again
  int r = touchRead(x, y);
  if (r >= 0) {
    if (misses >= 5) Serial.printf("Touch: answering again after %d missed readings\n", misses);
    misses = 0;
    return r;
  }
  if (++misses >= 5 && (!resetAt || millis() - resetAt > 1000)) {
    Serial.printf("Touch: no answer %d times, resetting the touch chip (reset %u)\n", misses, (unsigned)++resets);
    touch.reset();
    resetAt = millis() | 1;
  }
  return -1;
}

static void touchCb(lv_indev_drv_t *drv, lv_indev_data_t *data) {
  int16_t x[1], y[1];
  static uint32_t lastDownMs = 0;
  int got = touchPoll(x[0], y[0]);
  bool down = got > 0;
  if (down) lastDownMs = touchedAt = millis();
  // No answer says nothing about the finger: keep the touch as it was while the chip recovers.
  if (got < 0 && pressing && millis() - lastDownMs < 600) {
    data->point.x = lastX; data->point.y = lastY; data->state = swipeFired ? LV_INDEV_STATE_REL : LV_INDEV_STATE_PR;
    return;
  }
  // While you hold to talk, the touch chip sometimes misses a reading for a frame or two.
  // Only count it as letting go once the finger has been off for a moment, or a blip
  // would send the question mid-sentence.
  if (!down && pressing && holdStarted && millis() - lastDownMs < 250) {
    data->point.x = lastX; data->point.y = lastY; data->state = LV_INDEV_STATE_PR;
    return;
  }
  data->point.x = lastX;
  data->point.y = lastY;
  data->state = LV_INDEV_STATE_REL;

  if (down && alertRinging) alertRinging = false;   // any touch silences the chime
  if (screenOff || swallowTouch) {   // the first touch only wakes the screen
    if (down) { wakeScreen(); swallowTouch = true; }
    else swallowTouch = false;
    return;
  }
  if (down) {
    lastActivity = millis();
    lastX = x[0]; lastY = y[0];
    if (!pressing) {
      pressing = true; holdStarted = false; swipeFired = false;
      px0 = lastX; py0 = lastY; pressT0 = millis();
      histAtTop = (cur != S_HISTORY) || lv_obj_get_scroll_y(histList.box) <= min(histList.rowH, listMaxScroll(&histList)) + 2;
    }
    data->point.x = lastX;
    data->point.y = lastY;
    data->state = LV_INDEV_STATE_PR;
    if (!holdStarted && (cur == S_HOME || cur == S_SPEAK) && millis() - pressT0 > 380 && abs(lastX - px0) < 18 && abs(lastY - py0) < 18) {
      holdStarted = true;
      startTalk();
    }
    // A swipe happens as soon as the finger has clearly moved one way, not when it lifts.
    int dx = lastX - px0, dy = lastY - py0;
    // The bars in quick settings keep the touch, except for a clear swipe up (sliderCb undoes the bar).
    bool offBar = cur == S_QUICK && dy <= -40 && -dy > 2 * abs(dx);
    if (!holdStarted && !swipeFired && (!gestureBlocked || offBar) && max(abs(dx), abs(dy)) >= 40) {
      swipeFired = true;
      pendingSwipe = abs(dy) > abs(dx) ? (dy > 0 ? 2 : 1) : (dx > 0 ? 4 : 3);
    }
    if (swipeFired) data->state = LV_INDEV_STATE_REL;   // the rest of this touch doesn't press the new screen
  } else if (pressing) {
    pressing = false;
    if (holdStarted) { stopTalk(); holdStarted = false; }
    else if (!gestureBlocked && !swipeFired) {
      int dx = lastX - px0, dy = lastY - py0;
      if (max(abs(dx), abs(dy)) >= 50) pendingSwipe = abs(dy) > abs(dx) ? (dy > 0 ? 2 : 1) : (dx > 0 ? 4 : 3);
      else if (millis() - pressT0 < 400 || cur == S_ALERT) pendingTap = true;
    }
    gestureBlocked = false;
  }
}

// ---------------- screens ----------------
static void buildHome() {
  lv_obj_t *s = scr[S_HOME] = newScreen();
  initHomeRing(s);
  homeTime = mkCentered(s, "--:--", &font_clock_104, COL_TEXT, 74, 400);
  homeDate = mkCentered(s, "", &font_inter_24, COL_SOFT, 180, 340);
  lv_label_set_recolor(homeDate, true);
  for (int i = 0; i < 2; i++) homeHour[i] = mkCentered(s, "", &font_inter_20, COL_DIM, 0, 80);
  for (int i = 0; i < 2; i++) lv_obj_set_align(homeHour[i], LV_ALIGN_TOP_LEFT);
  homeHint = mkCentered(s, "Starting...", &font_inter_20, COL_SOFT, 348, 250);
  limitLines(homeHint, 1, 0);
  homeCount = mkCentered(s, "", &font_clock_44, COL_TEXT, 378, 200);
}

static void buildListen() {
  lv_obj_t *s = scr[S_LISTEN] = newScreen();
  voiceRing[VOICE_LISTEN] = mkRing(s, voiceDraw, (void *)VOICE_LISTEN);
  mkCentered(s, "Listening", &font_inter_28, COL_TEXT, 306, 300);
  mkCentered(s, "Let go to send", &font_inter_20, COL_DIM, 348, 300);
}

static void buildThink() {
  lv_obj_t *s = scr[S_THINK] = newScreen();
  voiceRing[VOICE_THINK] = mkRing(s, voiceDraw, (void *)VOICE_THINK);
  mkCentered(s, "Thinking", &font_inter_28, COL_TEXT, 252, 300);
  thinkSub = mkCentered(s, "", &font_inter_20, COL_SOFT, 298, 290);
  limitLines(thinkSub, 3, 4);
}

static void buildSpeak() {
  lv_obj_t *s = scr[S_SPEAK] = newScreen();
  voiceRing[VOICE_SPEAK] = mkRing(s, voiceDraw, (void *)VOICE_SPEAK);
  speakBox = mkBox(s);
  lv_obj_set_size(speakBox, 320, 6 * lv_font_get_line_height(&font_inter_28) + 5 * 5);   // six lines
  lv_obj_align(speakBox, LV_ALIGN_TOP_MID, 0, 134);
  lv_obj_set_scrollbar_mode(speakBox, LV_SCROLLBAR_MODE_OFF);
  lv_obj_set_scroll_dir(speakBox, LV_DIR_VER);
  lv_obj_clear_flag(speakBox, LV_OBJ_FLAG_CLICKABLE);
  speakA = mkLabel(speakBox, "", &font_inter_28, COL_TEXT);
  lv_obj_set_width(speakA, 316);
  lv_obj_align(speakA, LV_ALIGN_TOP_MID, 0, 0);
  lv_obj_set_style_text_align(speakA, LV_TEXT_ALIGN_CENTER, 0);
  lv_obj_set_style_text_line_space(speakA, 5, 0);
  lv_label_set_long_mode(speakA, LV_LABEL_LONG_WRAP);
  mkCentered(s, "Tap to stop", &font_inter_20, COL_DIM, 378, 200);
}

static void refreshTiles() {
  bool on[4] = { WiFi.status() == WL_CONNECTED || bleLinked(), setMic, setQuiet, false };
  const char *icons[4] = { ICON_WIFI, setMic ? ICON_MIC : ICON_MIC_OFF, ICON_MOON, ICON_GEAR };
  const char *labels[4] = { "Wi-Fi", setMic ? "Mic on" : "Mic off", "Quiet", "Settings" };
  for (int i = 0; i < 4; i++) {
    lv_obj_set_style_bg_color(tileBtn[i], lv_color_hex(on[i] ? COL_BLUE : COL_TILE), 0);
    lv_label_set_text(tileIcon[i], icons[i]);
    lv_label_set_text(tileLabel[i], labels[i]);
  }
}

static void tileCb(lv_event_t *e) {
  if (swipeFired) return;   // the end of a swipe isn't a tap
  int i = (int)(intptr_t)lv_event_get_user_data(e);
  if (i == 0) go(S_WIFI, LV_SCR_LOAD_ANIM_MOVE_LEFT);
  else if (i == 1) { setMic = !setMic; saveFlag("mic", setMic); refreshTiles(); }
  else if (i == 2) { setQuiet = !setQuiet; saveFlag("quiet", setQuiet); refreshTiles(); }
  else go(S_SETTINGS, LV_SCR_LOAD_ANIM_MOVE_LEFT);
}

static void sliderCb(lv_event_t *e) {
  lv_obj_t *sl = lv_event_get_target(e);
  lv_event_code_t code = lv_event_get_code(e);
  static int before = 0;
  if (code == LV_EVENT_PRESSED) { gestureBlocked = true; before = sl == volSlider ? setVolume : setBrightness; return; }
  if (swipeFired) lv_slider_set_value(sl, before, LV_ANIM_OFF);   // it was a swipe that started on the bar
  int v = lv_slider_get_value(sl);
  if (sl == volSlider) {
    setVolume = v;
    applyVolume();
    if (code == LV_EVENT_RELEASED) saveSetting("vol", v);
  } else {
    setBrightness = v;
    panelBrightness(v * 255 / 100);
    if (code == LV_EVENT_RELEASED) saveSetting("bri", v);
  }
}

// A wide bar you drag, with its name inside.
static lv_obj_t *mkSlider(lv_obj_t *p, const char *name, int y, int minV, int maxV, int val) {
  lv_obj_t *sl = lv_slider_create(p);
  lv_obj_set_size(sl, 300, 52);
  lv_obj_align(sl, LV_ALIGN_TOP_LEFT, 83, y);
  lv_slider_set_range(sl, minV, maxV);
  lv_slider_set_value(sl, val, LV_ANIM_OFF);
  lv_obj_set_style_bg_color(sl, lv_color_hex(0x26262B), LV_PART_MAIN);
  lv_obj_set_style_bg_opa(sl, LV_OPA_COVER, LV_PART_MAIN);
  lv_obj_set_style_radius(sl, 26, LV_PART_MAIN);
  lv_obj_set_style_bg_color(sl, lv_color_hex(0x4A4A55), LV_PART_INDICATOR);
  lv_obj_set_style_radius(sl, 0, LV_PART_INDICATOR);   // a straight edge; the bar's round ends still cut it
  lv_obj_set_style_bg_opa(sl, LV_OPA_TRANSP, LV_PART_KNOB);
  lv_obj_set_style_pad_all(sl, 0, LV_PART_KNOB);
  lv_obj_set_style_shadow_width(sl, 0, LV_PART_KNOB);
  lv_obj_add_event_cb(sl, sliderCb, LV_EVENT_PRESSED, nullptr);
  lv_obj_add_event_cb(sl, sliderCb, LV_EVENT_VALUE_CHANGED, nullptr);
  lv_obj_add_event_cb(sl, sliderCb, LV_EVENT_RELEASED, nullptr);
  lv_obj_t *l = mkLabel(p, name, &font_inter_20, COL_TEXT);
  lv_obj_align(l, LV_ALIGN_TOP_LEFT, 107, y + 14);
  return sl;
}

static void buildQuick() {
  lv_obj_t *s = scr[S_QUICK] = newScreen();
  quickStatus = mkCentered(s, "", &font_inter_20, COL_SOFT, 50, 270);
  limitLines(quickStatus, 1, 0);
  for (int i = 0; i < 4; i++) {   // four wide buttons, two by two
    tileBtn[i] = mkBox(s);
    lv_obj_set_size(tileBtn[i], 155, 69);
    lv_obj_set_style_radius(tileBtn[i], 34, 0);
    lv_obj_set_style_bg_opa(tileBtn[i], LV_OPA_COVER, 0);
    lv_obj_set_style_bg_opa(tileBtn[i], LV_OPA_70, LV_STATE_PRESSED);
    lv_obj_add_flag(tileBtn[i], LV_OBJ_FLAG_CLICKABLE);
    lv_obj_align(tileBtn[i], LV_ALIGN_TOP_LEFT, 74 + (i % 2) * 163, 88 + (i / 2) * 77);
    lv_obj_add_event_cb(tileBtn[i], tileCb, LV_EVENT_CLICKED, (void *)(intptr_t)i);
    tileIcon[i] = mkLabel(tileBtn[i], "", &font_icons_26, COL_TEXT);
    lv_obj_align(tileIcon[i], LV_ALIGN_CENTER, 35 - 155 / 2, 0);
    tileLabel[i] = mkLabel(tileBtn[i], "", &font_inter_20, COL_TEXT);
    lv_obj_align(tileLabel[i], LV_ALIGN_TOP_LEFT, 58, 22);
  }
  volSlider = mkSlider(s, "Volume", 252, 0, 100, setVolume);
  briSlider = mkSlider(s, "Brightness", 312, 10, 100, setBrightness);
  // Tap to go back home (swiping up still works too).
  lv_obj_t *home = mkBox(s);
  lv_obj_set_size(home, 44, 44);
  lv_obj_set_style_opa(home, LV_OPA_60, LV_STATE_PRESSED);
  lv_obj_add_flag(home, LV_OBJ_FLAG_CLICKABLE);
  lv_obj_set_ext_click_area(home, 10);   // reaches up to the brightness bar, not over it
  lv_obj_align(home, LV_ALIGN_TOP_MID, 0, 398 - 22);
  lv_obj_add_event_cb(home, [](lv_event_t *) { go(S_HOME, LV_SCR_LOAD_ANIM_MOVE_TOP); }, LV_EVENT_CLICKED, nullptr);
  static lv_point_t chevron[] = { { 0, 9 }, { 9, 0 }, { 18, 9 } };   // "up" chevron
  lv_obj_t *ch = lv_line_create(home);
  lv_line_set_points(ch, chevron, 3);
  lv_obj_set_style_line_width(ch, 3, 0);
  lv_obj_set_style_line_color(ch, lv_color_hex(COL_DIM), 0);
  lv_obj_set_style_line_rounded(ch, true, 0);
  lv_obj_clear_flag(ch, LV_OBJ_FLAG_CLICKABLE);
  lv_obj_align(ch, LV_ALIGN_CENTER, 0, 0);
}

// The title at the top, with an arrow to go back. Returns the title's label.
static lv_obj_t *mkHeader(lv_obj_t *s, const char *title, lv_event_cb_t backCb) {
  lv_obj_t *b = mkBox(s);   // the arrow and the title are one big button
  lv_obj_set_size(b, 266, 52);
  lv_obj_set_style_opa(b, LV_OPA_60, LV_STATE_PRESSED);
  lv_obj_add_flag(b, LV_OBJ_FLAG_CLICKABLE);
  lv_obj_clear_flag(b, LV_OBJ_FLAG_SCROLLABLE);
  lv_obj_align(b, LV_ALIGN_TOP_MID, 0, 30);
  lv_obj_add_event_cb(b, backCb, LV_EVENT_CLICKED, nullptr);
  lv_obj_t *t = mkLabel(b, title, &font_inter_24, COL_TEXT);
  lv_obj_align(t, LV_ALIGN_TOP_MID, 0, 16);
  lv_obj_t *ic = mkLabel(b, ICON_BACK, &font_icons_26, COL_DIM);
  lv_obj_align_to(ic, t, LV_ALIGN_OUT_LEFT_MID, -12, 0);
  lv_obj_set_user_data(t, ic);
  return t;
}

static void setHeader(lv_obj_t *t, const char *title) {   // a new title: the arrow moves with it
  lv_label_set_text(t, title);
  lv_obj_align_to((lv_obj_t *)lv_obj_get_user_data(t), t, LV_ALIGN_OUT_LEFT_MID, -12, 0);
}

enum { SET_WIFI, SET_VOICE, SET_TALK, SET_SLEEP, SET_SERVER, SET_SOFTWARE, SET_PAIR, SET_ABOUT };
static void refreshSettings() {
  static const char *upd[] = { "Check now", "Checking...", "Up to date", "Update now", "Installing...", "Try again" };
  String about = String("build ") + FW_BUILD;
  if (WiFi.status() == WL_CONNECTED) about += " \xC2\xB7 " + WiFi.localIP().toString();
  std::vector<ListRow> rows;   // in the order of SET_*
  addRow(rows, "Wi-Fi", bleLinked() ? String("Off (phone connected)") : WiFi.status() != WL_CONNECTED ? String("Not connected")
                        : awayMode ? String("Phone (away)") : WiFi.SSID(), COL_DIM, true);
  addRow(rows, "Voice", "Ryan", COL_DIM, false);
  addRow(rows, "Talk with", "Hold screen", COL_DIM, false);
  addRow(rows, "Screen off after", sleepLabel(), COL_DIM, true);
  addRow(rows, "Server", serverOk ? "Connected" : "Not checked", COL_DIM, false);
  addRow(rows, "Software", upd[updateState], COL_DIM, true);
  addRow(rows, "Pair phone", "Show code", COL_DIM, true);
  addRow(rows, "About", about, COL_DIM, false);
  setRows(&setList, rows, nullptr, false);
}

static void openPair();

static void settingTap(int row) {
  if (row == SET_WIFI) go(S_WIFI, LV_SCR_LOAD_ANIM_MOVE_LEFT);
  else if (row == SET_PAIR) openPair();
  else if (row == SET_SLEEP) {
    static const int opts[] = { 15, 30, 60, 300, 0 };
    int idx = 0;
    for (int i = 0; i < 5; i++) if (opts[i] == setSleepSec) idx = i;
    setSleepSec = opts[(idx + 1) % 5];
    saveSetting("sleep", setSleepSec);
    refreshSettings();
  } else if (row == SET_SOFTWARE) {
    if (updateState == 3 || updateState == 5) wantUpdateInstall = true;   // available, or retry
    else if (updateState != 1 && updateState != 4) wantUpdateCheck = true;
    updateState = 1;
    refreshSettings();
  }
}

static void buildSettings() {
  lv_obj_t *s = scr[S_SETTINGS] = newScreen();
  mkHeader(s, "Settings", [](lv_event_t *) { go(S_QUICK, LV_SCR_LOAD_ANIM_MOVE_RIGHT); });
  mkCurvedList(&setList, s, 82, 1, LIST_END, settingTap);
}

// ---------------- pair phone (QR code) ----------------
// The code carries the device token, so it exists only while this screen is open (from
// Settings), and closes itself after a minute or when the screen sleeps.
static lv_obj_t *pairCard, *pairQr = nullptr;
static uint32_t pairOpenedAt = 0, pairLeftAt = 0;
static const uint32_t PAIR_SHOW_MS = 60000;

static void jsonEscapeAppend(String &out, const char *v) {
  for (const char *c = v; *c; c++) {
    if (*c == '"' || *c == '\\') { out += '\\'; out += *c; }
    else if ((unsigned char)*c >= 0x20) out += *c;   // no control characters in a URL or token
  }
}

// {"url": "<scheme://host>", "token": "<token>"}, exactly as pendant-connect prints it.
static String pairPayload() {
  String url = SERVER_URL;
  url.trim();
  int scheme = url.indexOf("://");
  int slash = url.indexOf('/', scheme >= 0 ? scheme + 3 : 0);
  if (slash >= 0) url = url.substring(0, slash);   // scheme + host only
  String tok = DEVICE_TOKEN;
  tok.trim();
  String out = "{\"url\": \"";
  jsonEscapeAppend(out, url.c_str());
  out += "\", \"token\": \"";
  jsonEscapeAppend(out, tok.c_str());
  out += "\"}";
  return out;
}

static void closePairQr() {
  if (pairQr) { lv_obj_del(pairQr); pairQr = nullptr; }
}

static void openPair() {
  closePairQr();
  pairQr = lv_qrcode_create(pairCard, 224, lv_color_black(), lv_color_white());
  String payload = pairPayload();
  lv_qrcode_update(pairQr, payload.c_str(), payload.length());
  payload = "";
  lv_obj_center(pairQr);
  pairOpenedAt = millis();
  go(S_PAIR, LV_SCR_LOAD_ANIM_MOVE_LEFT);
}

static void buildPair() {
  lv_obj_t *s = scr[S_PAIR] = newScreen();
  mkHeader(s, "Pair your phone", [](lv_event_t *) { go(S_SETTINGS, LV_SCR_LOAD_ANIM_MOVE_RIGHT); });
  pairCard = mkBox(s);   // white rounded square: the quiet zone scanners need
  lv_obj_set_size(pairCard, 248, 248);
  lv_obj_set_style_radius(pairCard, 18, 0);
  lv_obj_set_style_bg_color(pairCard, lv_color_white(), 0);
  lv_obj_set_style_bg_opa(pairCard, LV_OPA_COVER, 0);
  lv_obj_clear_flag(pairCard, LV_OBJ_FLAG_SCROLLABLE);
  lv_obj_align(pairCard, LV_ALIGN_TOP_MID, 0, 100);
  mkCentered(s, "In the Pendant app, tap Scan pairing code", &font_inter_20, COL_DIM, 360, 250);
}

// The first row adds a network; the saved ones follow.
static void refreshWifiList() {
  std::vector<String> nets = knownNetworks();
  String connected = WiFi.status() == WL_CONNECTED ? WiFi.SSID() : String("");
  std::vector<ListRow> rows;
  addRow(rows, "Add a network", nets.empty() ? "No saved networks yet" : "Opens Wi-Fi setup", COL_LINK, true);
  for (auto &n : nets) {
    bool isOn = n == connected;
    bool phone = isPhone(n);
    const char *tag = isOn ? (phone ? "Connected \xC2\xB7 phone" : "Connected") : (phone ? "Phone" : "Saved");
    addRow(rows, n, tag, isOn ? COL_GREEN : phone ? COL_LINK : COL_DIM, false);
  }
  setRows(&wifiList, rows, nullptr, true);
}

static void buildWifi() {
  lv_obj_t *s = scr[S_WIFI] = newScreen();
  mkHeader(s, "Wi-Fi", [](lv_event_t *) { go(S_SETTINGS, LV_SCR_LOAD_ANIM_MOVE_RIGHT); });
  mkCurvedList(&wifiList, s, 82, 1, LIST_END, [](int) { portalOpenRequest = true; });
}

static void buildSetup() {
  lv_obj_t *s = scr[S_SETUP] = newScreen();
  lv_obj_t *c = mkBox(s);
  lv_obj_set_size(c, 60, 60);
  lv_obj_set_style_radius(c, LV_RADIUS_CIRCLE, 0);
  lv_obj_set_style_bg_color(c, lv_color_hex(0x10213F), 0);
  lv_obj_set_style_bg_opa(c, LV_OPA_COVER, 0);
  lv_obj_align(c, LV_ALIGN_TOP_MID, 0, 36);
  lv_obj_t *ic = mkLabel(c, ICON_WIFI, &font_icons_26, COL_LINK);
  lv_obj_center(ic);
  mkCentered(s, "Wi-Fi setup", &font_inter_28, COL_TEXT, 104, 300);
  mkCentered(s, "On your phone, join the Wi-Fi network", &font_inter_20, COL_SOFT, 146, 260);
  mkCentered(s, SETUP_AP_NAME, &font_inter_28, COL_LINK, 202, 340);
  mkCentered(s, "A setup page opens. Pick a network and enter its password.", &font_inter_20, COL_DIM, 246, 320);
  lv_obj_t *b = mkPillButton(s, "Cancel", COL_TILE, 342);
  // Leave at once: the Wi-Fi task closes the hotspot when it can (it may still be scanning).
  lv_obj_add_event_cb(b, [](lv_event_t *) { portalCloseRequest = true; go(S_HOME, LV_SCR_LOAD_ANIM_FADE_ON); }, LV_EVENT_CLICKED, nullptr);
}

static void showDetail(Scr from, const String &head, const String &small, const String &big) {
  setHeader(detailWhen, head.c_str());
  lv_label_set_text(detailQ, small.c_str());
  lv_label_set_text(detailA, big.c_str());
  lv_obj_scroll_to_y(detailBox, 0, LV_ANIM_OFF);
  detailFrom = from;
  go(S_DETAIL, LV_SCR_LOAD_ANIM_MOVE_LEFT);
}

static void openDetail(int idx) {   // a row in History: its answer
  xSemaphoreTake(dataLock, portMAX_DELAY);
  bool ok = idx >= 0 && idx < (int)historyItems.size();
  HistoryItem h;
  if (ok) h = historyItems[idx];
  xSemaphoreGive(dataLock);
  if (ok) showDetail(S_HISTORY, whenText(h.t), h.q, h.a);
}

static void openNote(int idx) {   // a row in Notes: all of it (the list shows two lines)
  xSemaphoreTake(dataLock, portMAX_DELAY);
  bool ok = idx >= 0 && idx < (int)noteItems.size();
  NoteItem n;
  if (ok) n = noteItems[idx];
  xSemaphoreGive(dataLock);
  if (ok) showDetail(S_NOTES, "Note", n.meta, n.text);
}

static void refreshHistory(bool toTop) {
  xSemaphoreTake(dataLock, portMAX_DELAY);
  std::vector<HistoryItem> items = historyItems;
  xSemaphoreGive(dataLock);
  std::vector<ListRow> rows;
  for (auto &h : items) addRow(rows, h.q, whenText(h.t), COL_DIM, true);
  setRows(&histList, rows, historyReady ? "No conversations yet." : "Loading...", toTop);
}

static void buildHistory() {
  lv_obj_t *s = scr[S_HISTORY] = newScreen();
  mkCentered(s, "History", &font_inter_24, COL_TEXT, 46, 200);
  mkCurvedList(&histList, s, 82, 1, LIST_END, openDetail);
}

static void buildDetail() {
  lv_obj_t *s = scr[S_DETAIL] = newScreen();
  detailWhen = mkHeader(s, "", [](lv_event_t *) { go(detailFrom, LV_SCR_LOAD_ANIM_MOVE_RIGHT); });
  detailBox = mkScrollList(s, 88, 320, 308);
  lv_obj_set_style_pad_bottom(detailBox, 24, 0);
  lv_obj_set_style_pad_row(detailBox, 12, 0);
  detailQ = mkLabel(detailBox, "", &font_inter_20, COL_DIM);
  lv_obj_set_width(detailQ, 316);
  lv_label_set_long_mode(detailQ, LV_LABEL_LONG_WRAP);
  detailA = mkLabel(detailBox, "", &font_inter_28, COL_TEXT);
  lv_obj_set_width(detailA, 316);
  lv_obj_set_style_text_line_space(detailA, 5, 0);
  lv_label_set_long_mode(detailA, LV_LABEL_LONG_WRAP);
}

static void refreshNotes(bool toTop) {
  xSemaphoreTake(dataLock, portMAX_DELAY);
  std::vector<NoteItem> items = noteItems;
  xSemaphoreGive(dataLock);
  std::vector<ListRow> rows;
  for (auto &n : items) addRow(rows, n.text, n.meta, COL_DIM, true);
  setRows(&notesList, rows, notesReady ? "Nothing saved yet.\nSay \xE2\x80\x9Cremember that\xE2\x80\xA6\xE2\x80\x9D to add one." : "Loading...", toTop);
}

static void buildNotes() {
  lv_obj_t *s = scr[S_NOTES] = newScreen();
  mkCentered(s, "Notes", &font_inter_24, COL_TEXT, 46, 200);
  mkCurvedList(&notesList, s, 106, 2, LIST_END, openNote);
}

static void buildCharging() {
  lv_obj_t *s = scr[S_CHARGING] = newScreen();
  chargeArc = lv_arc_create(s);   // the battery, around the edge
  lv_obj_set_size(chargeArc, 452, 452);
  lv_obj_center(chargeArc);
  lv_arc_set_rotation(chargeArc, 270);
  lv_arc_set_bg_angles(chargeArc, 0, 360);
  lv_arc_set_range(chargeArc, 0, 100);
  lv_obj_remove_style(chargeArc, NULL, LV_PART_KNOB);
  lv_obj_clear_flag(chargeArc, LV_OBJ_FLAG_CLICKABLE);
  lv_obj_set_style_pad_all(chargeArc, 0, LV_PART_MAIN);
  lv_obj_set_style_arc_width(chargeArc, 12, LV_PART_MAIN);
  lv_obj_set_style_arc_color(chargeArc, lv_color_hex(COL_TILE), LV_PART_MAIN);
  lv_obj_set_style_arc_width(chargeArc, 12, LV_PART_INDICATOR);
  lv_obj_set_style_arc_color(chargeArc, lv_color_hex(COL_GREEN), LV_PART_INDICATOR);
  chargeTime = mkCentered(s, "--:--", &font_clock_104, COL_TEXT, 152, 400);
  chargePct = mkCentered(s, "", &font_inter_40, COL_TEXT, 262, 200);
  chargeState = mkCentered(s, "Charging", &font_inter_20, COL_GREEN, 316, 200);
}

static void buildUpdate() {
  lv_obj_t *s = scr[S_UPDATE] = newScreen();
  lv_obj_t *o = mkOrb(s, &orbImg[ORB_BLUE], 110, 160);
  loopZoom(o, orbZoom(100), orbZoom(118), 900);
  mkCentered(s, "Updating", &font_inter_28, COL_TEXT, 248, 300);
  updatePctLabel = mkCentered(s, "0%", &font_inter_40, COL_TEXT, 286, 200);
  mkCentered(s, "It restarts by itself when done.", &font_inter_20, COL_DIM, 346, 330);
}

static void buildMessage() {
  lv_obj_t *s = scr[S_MESSAGE] = newScreen();
  mkOrb(s, &orbImg[ORB_CORAL], 64, 110);
  mkCentered(s, "Something went wrong", &font_inter_28, COL_TEXT, 158, 340);
  msgText = mkCentered(s, "", &font_inter_28, COL_SOFT, 206, 340);
  mkCentered(s, "Tap to dismiss", &font_inter_20, COL_DIM, 378, 200);
}

static void buildAlert() {
  lv_obj_t *s = scr[S_ALERT] = newScreen();
  alertOrb = mkOrb(s, &orbImg[ORB_AMBER], 84, 104);
  alertRing = mkBox(s);   // the whole edge flashes (alertFlash)
  lv_obj_set_size(alertRing, 452, 452);
  lv_obj_center(alertRing);
  lv_obj_clear_flag(alertRing, LV_OBJ_FLAG_CLICKABLE);
  lv_obj_set_style_radius(alertRing, LV_RADIUS_CIRCLE, 0);
  lv_obj_set_style_border_width(alertRing, 12, 0);
  alertTitleLbl = mkCentered(s, "", &font_inter_40, COL_TEXT, 166, 380);
  alertTextLbl = mkCentered(s, "", &font_inter_28, COL_SOFT, 230, 320);
  limitLines(alertTextLbl, 3, 4);
  alertHint = mkCentered(s, "", &font_inter_20, COL_DIM, 368, 250);
}

// The alert's ring, bright or down to 35%. It has the orb's color: amber for a timer or a
// reminder, blue for a finished job, teal for a briefing or "find my pendant".
static void alertFlash(bool bright) {
  uint32_t c = alertKind == 2 ? COL_NOTE : alertKind >= 3 ? COL_TEAL : COL_AMBER;
  lv_obj_set_style_border_color(alertRing, lv_color_mix(lv_color_hex(c), lv_color_black(), bright ? 255 : 89), 0);
}

// "Time's up" is big. A longer title (a finished job's name) goes on two lines of 28 instead.
static void setAlertTitle(const char *t) {
  bool big = textHeight(t, &font_inter_40, 380, 0) <= lv_font_get_line_height(&font_inter_40);
  lv_obj_set_style_text_font(alertTitleLbl, big ? &font_inter_40 : &font_inter_28, 0);
  limitLines(alertTitleLbl, big ? 1 : 2, 0);
  lv_label_set_text(alertTitleLbl, t);
  lv_obj_align(alertTitleLbl, LV_ALIGN_TOP_MID, 0, big ? 166 : 156);
}

// The error in 28, or in 20 if it's too long for that.
static void setMessage(const char *t) {
  bool big = textHeight(t, &font_inter_28, 340, 4) <= 4 * lv_font_get_line_height(&font_inter_28) + 3 * 4;
  lv_obj_set_style_text_font(msgText, big ? &font_inter_28 : &font_inter_20, 0);
  limitLines(msgText, big ? 4 : 5, 4);
  lv_label_set_text(msgText, t);
}

static void enterScreen(Scr s) {
  switch (s) {
    case S_HOME: refreshHome(); break;
    case S_QUICK:
      refreshTiles();
      lv_slider_set_value(volSlider, setVolume, LV_ANIM_OFF);
      lv_slider_set_value(briSlider, setBrightness, LV_ANIM_OFF);
      break;
    case S_SETTINGS:
      refreshSettings();
      if (cameFrom == S_QUICK) lv_obj_scroll_to_y(setList.box, setList.rowH, LV_ANIM_OFF);   // opens at the top
      break;
    case S_WIFI: refreshWifiList(); break;
    case S_HISTORY: historyReady = false; wantHistory = true; refreshHistory(cameFrom != S_DETAIL); break;
    case S_NOTES: notesReady = false; wantNotes = true; refreshNotes(cameFrom != S_DETAIL); break;
    case S_SPEAK: {
      xSemaphoreTake(dataLock, portMAX_DELAY);
      lv_label_set_text(speakA, answerText.c_str());
      xSemaphoreGive(dataLock);
      lv_obj_scroll_to_y(speakBox, 0, LV_ANIM_OFF);
      break;
    }
    case S_MESSAGE: {
      xSemaphoreTake(dataLock, portMAX_DELAY);
      setMessage(errorText.c_str());
      xSemaphoreGive(dataLock);
      break;
    }
    case S_ALERT: {
      bool brief = alertKind == 3;
      bool job = alertKind == 2 || brief;   // both are read out when you tap
      xSemaphoreTake(dataLock, portMAX_DELAY);
      String title = alertKind == 2 ? String("Done: ") + alertTitle : alertTitle;
      setAlertTitle(title.c_str());
      alertFlash(true);
      lv_label_set_text(alertTextLbl, alertText.c_str());
      xSemaphoreGive(dataLock);
      lv_img_set_src(alertOrb, brief || alertKind == 4 ? &orbImg[ORB_TEAL] : job ? &orbImg[ORB_BLUE] : &orbImg[ORB_AMBER]);
      lv_label_set_text(alertHint, job ? "Tap to hear it\nSwipe to dismiss" : "Tap to dismiss");
      lv_obj_align(alertHint, LV_ALIGN_TOP_MID, 0, job ? 352 : 368);
      break;
    }
    default: break;
  }
}

// ---------------- public: init + loop ----------------
static void lvTick(void *) { lv_tick_inc(2); }

void uiInit() {
  prepOrbs();
  if (!panel->begin(LCD_SPI_HZ)) Serial.println("Display init failed");
  Serial.printf("Screen link at %d MHz\n", LCD_SPI_HZ / 1000000);
  panel->fillScreen(0x0000);
  panel->setBrightness(setBrightness * 255 / 100);
  lcdDma = lcdDmaBegin(LCD_CS, LCD_SPI_HZ, LCD_HEIGHT, LCD_COL_OFFSET, 0, !LV_COLOR_16_SWAP, flushDone, &dispDrv);
  Serial.printf("Screen DMA %s\n", lcdDma ? "on" : "off (blocking transfers)");

  lv_init();
  // Two small buffers in fast DMA memory (2 x 14.9 KB): LVGL draws into one while the other is
  // being sent. Kept small: with Bluetooth on, Wi-Fi and HTTPS encryption need that memory too.
  const uint32_t lines = 16;
  lv_color_t *b1 = (lv_color_t *)heap_caps_malloc(LCD_WIDTH * lines * sizeof(lv_color_t), MALLOC_CAP_DMA | MALLOC_CAP_INTERNAL);
  lv_color_t *b2 = (lv_color_t *)heap_caps_malloc(LCD_WIDTH * lines * sizeof(lv_color_t), MALLOC_CAP_DMA | MALLOC_CAP_INTERNAL);
  lv_disp_draw_buf_init(&drawBuf, b1, b2, LCD_WIDTH * lines);
  lv_disp_drv_init(&dispDrv);
  dispDrv.hor_res = LCD_WIDTH;
  dispDrv.ver_res = LCD_HEIGHT;
  dispDrv.flush_cb = flushCb;
  dispDrv.rounder_cb = rounderCb;
  dispDrv.monitor_cb = monitorCb;
  dispDrv.draw_buf = &drawBuf;
  lv_disp_t *disp = lv_disp_drv_register(&dispDrv);
  lv_timer_set_cb(_lv_disp_get_refr_timer(disp), listRefr);
  lv_theme_t *th = lv_theme_default_init(disp, lv_color_hex(COL_BLUE), lv_color_hex(0xFF6252), true, &font_inter_20);
  lv_disp_set_theme(disp, th);

  lv_indev_drv_init(&indevDrv);
  indevDrv.type = LV_INDEV_TYPE_POINTER;
  indevDrv.read_cb = touchCb;
  lv_indev_drv_register(&indevDrv);

  const esp_timer_create_args_t tickArgs = { .callback = &lvTick, .name = "lv_tick" };
  esp_timer_handle_t tickTimer;
  esp_timer_create(&tickArgs, &tickTimer);
  esp_timer_start_periodic(tickTimer, 2000);

  initVoicePixels();
  buildHome(); buildListen(); buildThink(); buildSpeak(); buildQuick(); buildSettings();
  buildWifi(); buildSetup(); buildHistory(); buildDetail(); buildNotes(); buildCharging(); buildMessage(); buildUpdate(); buildAlert(); buildPair();
  lv_scr_load(scr[S_HOME]);
  cur = S_HOME;
  initMorphOrb();
  initHomeOrb();
  orbForScreen(S_HOME);
  lastActivity = millis();
  lv_timer_handler();

}


// How long to rest between rounds (ms): shorter while something moves under your finger.
int uiPause() { return pressing || lv_anim_count_running() ? 1 : 5; }

void uiLoop() {
  static State lastState = BOOTING;
  static uint32_t lastTick = 0, lastPmu = 0;
  static bool bootWasDown = false;
  static float levelSmooth = 0;
  uint32_t now = millis();

  lv_timer_handler();

  // PWR (top) button: a quick press turns the screen off or on, like a phone.
  // (Holding it ~6 s powers off: that's the power chip itself.) Wi-Fi setup lives in
  // Settings > Wi-Fi > Add a network; the button still closes setup if it's open.
  if (pmuOk && now - lastPmu > 200) {
    lastPmu = now;
    pmu.getIrqStatus();
    if (pmu.isPekeyShortPressIrq()) {
      if (portalActive || state == WIFI_SETUP) {
        wakeScreen();
        portalCloseRequest = true;
        if (cur == S_SETUP) go(S_HOME, LV_SCR_LOAD_ANIM_FADE_ON);
      } else if (screenOff) {
        wakeScreen();
      } else if (!talkHeld && (state == IDLE || state == NO_WIFI || state == SHOW_ERROR)) {
        screenOff = true;   // same as falling asleep on its own
        alertRinging = false;
        panelBrightness(0);
        if (cur != S_HOME && !(cur == S_ALERT && alertKind)) { cur = S_HOME; lv_scr_load(scr[S_HOME]); orbForScreen(S_HOME); }
      }
    }
    pmu.clearIrqStatus();
  }

  // BOOT button: push to talk from anywhere
  bool bootDown = digitalRead(BOOT_BTN_PIN) == LOW;
  if (bootDown && !bootWasDown) {
    wakeScreen();
    if (cur == S_ALERT) { dismissAlert(); go(S_HOME, LV_SCR_LOAD_ANIM_FADE_ON); }
    else startTalk();
  }
  if (!bootDown && bootWasDown) stopTalk();
  bootWasDown = bootDown;

  // gestures
  if (pendingSwipe) { int d = pendingSwipe; pendingSwipe = 0; handleSwipe(d); }
  if (pendingTap) {
    pendingTap = false;
    if (cur == S_SPEAK || cur == S_THINK) stopPlayback = true;   // tap to stop (or cancel)
    else if (cur == S_MESSAGE) { state = IDLE; go(S_HOME, LV_SCR_LOAD_ANIM_FADE_ON); }
    else if (cur == S_CHARGING) go(S_HOME, LV_SCR_LOAD_ANIM_FADE_ON);
    else if (cur == S_ALERT) {
      if (alertKind == 2 || alertKind == 3) { alertRinging = false; alertKind = 0; wantSpeakInbox = true; }   // read it out
      else { dismissAlert(); go(S_HOME, LV_SCR_LOAD_ANIM_FADE_ON); }
    }
  }

  // a timer, reminder or finished job: show it once nothing else is going on
  static uint32_t seenAlert = 0;
  if (alertEpoch != seenAlert && alertKind && (state == IDLE || state == NO_WIFI) && !pressing && cur != S_SETUP) {
    seenAlert = alertEpoch;
    wakeScreen();
    go(S_ALERT, LV_SCR_LOAD_ANIM_FADE_ON);
    enterScreen(S_ALERT);
  }
  if (cur == S_ALERT && !alertKind && !wantSpeakInbox && state == IDLE) go(S_HOME, LV_SCR_LOAD_ANIM_FADE_ON);
  if (alertRinging && cur != S_ALERT && seenAlert == alertEpoch) alertRinging = false;

  // safety net: "listening" with nobody holding and nothing recording must never last
  static uint32_t strayListen = 0;
  if (state == LISTENING && !talkHeld && !talkActive) {
    if (!strayListen) strayListen = now | 1;
    else if (now - strayListen > 2000) { Serial.println("Listening got stuck: back to home"); state = IDLE; strayListen = 0; }
  } else strayListen = 0;

  // follow the audio/network task
  State st = state;
  if (st != lastState) {
    if (st != IDLE && st != NO_WIFI) wakeScreen();
    switch (st) {
      case LISTENING: go(S_LISTEN, LV_SCR_LOAD_ANIM_NONE); break;   // instant: you see it the moment you press
      case THINKING: go(S_THINK, LV_SCR_LOAD_ANIM_FADE_ON); break;
      case SPEAKING: go(S_SPEAK, LV_SCR_LOAD_ANIM_FADE_ON); break;
      case SHOW_ERROR: go(S_MESSAGE, LV_SCR_LOAD_ANIM_FADE_ON); enterScreen(S_MESSAGE); break;
      case WIFI_SETUP: go(S_SETUP, LV_SCR_LOAD_ANIM_FADE_ON); break;
      case UPDATING: go(S_UPDATE, LV_SCR_LOAD_ANIM_FADE_ON); break;
      case IDLE:
      case NO_WIFI:
        if (cur == S_LISTEN || cur == S_THINK || cur == S_SPEAK || cur == S_SETUP || cur == S_MESSAGE || cur == S_UPDATE)
          go(S_HOME, LV_SCR_LOAD_ANIM_FADE_ON);
        break;
      default: break;
    }
    lastState = st;
  }
  if (historyFresh) { historyFresh = false; if (cur == S_HISTORY) refreshHistory(false); }
  if (notesFresh) { notesFresh = false; if (cur == S_NOTES) refreshNotes(false); }

  // live text: what it heard, and the answer as it is spoken
  static uint32_t seenQ = 0, seenA = 0;
  if (questionEpoch != seenQ) {
    seenQ = questionEpoch;
    xSemaphoreTake(dataLock, portMAX_DELAY);
    String q = questionText;
    xSemaphoreGive(dataLock);
    String quoted = q.length() ? String("\xE2\x80\x9C") + q + "\xE2\x80\x9D" : String("");
    lv_label_set_text(thinkSub, quoted.c_str());
  }
  if (replyEpoch != seenA && cur == S_SPEAK) {
    seenA = replyEpoch;
    xSemaphoreTake(dataLock, portMAX_DELAY);
    lv_label_set_text(speakA, answerText.c_str());
    xSemaphoreGive(dataLock);
    lv_obj_update_layout(speakBox);
    int below = lv_obj_get_scroll_bottom(speakBox);
    if (below > 0) lv_obj_scroll_to_y(speakBox, lv_obj_get_scroll_y(speakBox) + below, LV_ANIM_ON);
  }

  // the listening orb follows your voice
  if (cur == S_LISTEN) {
    levelSmooth = levelSmooth * 0.7f + micLevel * 0.3f;
    if (!morphMoving) orbSetZoom(morphImg[morphFront], orbZoom(LISTEN_D + (int)(levelSmooth * LISTEN_GROW)));
  }

  // the ring moves with your voice, circles while thinking and ripples while speaking
  static uint32_t voiceAt = 0, voiceT0 = 0;
  static int voiceWas = -1;
  int voice = cur == S_LISTEN ? VOICE_LISTEN : cur == S_THINK ? VOICE_THINK : cur == S_SPEAK ? VOICE_SPEAK : -1;
  if (voice != voiceWas) { voiceWas = voice; voiceT0 = now; voiceAt = 0; }
  if (voice >= 0 && !screenOff && now - voiceAt >= (voice == VOICE_SPEAK ? 33 : 20)) {
    voiceAt = now;
    voiceStep(voice, (now - voiceT0) / 1000.0f, levelSmooth);
  }
  // an alert's ring flashes until you dismiss it
  static bool flashOn = true;
  if (cur == S_ALERT && !screenOff && flashOn != (now / 600 % 2 == 0)) { flashOn = !flashOn; alertFlash(flashOn); }

  // pairing code: back to Settings after a minute; free it once its screen is gone
  if (cur == S_PAIR && millis() - pairOpenedAt > PAIR_SHOW_MS) go(S_SETTINGS, LV_SCR_LOAD_ANIM_MOVE_RIGHT);
  if (cur == S_PAIR) pairLeftAt = 0;
  else if (pairQr) {
    if (!pairLeftAt) pairLeftAt = now;
    if (screenOff || now - pairLeftAt > 400) { closePairQr(); pairLeftAt = 0; }   // after the slide-out
  }

  // once a second: clock, battery, status text
  if (now - lastTick > 1000) {
    lastTick = now;
    char t[16];
    timeText(t, sizeof(t));
    setText(chargeTime, t);
    if (pmuOk) {
      batteryPct = pmu.getBatteryPercent();
      charging = pmu.isCharging();
      static int vbusCount = 0;   // debounce: only change after 3 matching readings
      bool vbus = pmu.isVbusIn();
      if (vbus != pluggedIn) { if (++vbusCount >= 3) { pluggedIn = vbus; vbusCount = 0; } }
      else vbusCount = 0;
    }
    String status = batteryPct >= 0 ? String(batteryPct) + "%" + (charging ? " charging" : "") : String("");
    setText(chargeState, charging ? "Charging" : "Charged");
    String net = bleLinked() ? String("Phone \xC2\xB7 Bluetooth") : WiFi.status() != WL_CONNECTED ? String("No Wi-Fi")
               : awayMode ? String("Away \xC2\xB7 phone") : WiFi.SSID();
    setText(quickStatus, (status + "  \xC2\xB7  " + net).c_str());
    refreshHome();
    if (batteryPct >= 0) {
      lv_arc_set_value(chargeArc, batteryPct);
      setText(chargePct, (String(batteryPct) + "%").c_str());
    }
    if (cur == S_CHARGING && !pluggedIn) go(S_HOME, LV_SCR_LOAD_ANIM_FADE_ON);
    if (cur == S_UPDATE) setText(updatePctLabel, (String(updatePct) + "%").c_str());
    if (cur == S_SETTINGS) refreshSettings();
    // overnight: install any new firmware between 3 and 4 AM while plugged in and idle
    struct tm lt;
    static int updatedOnDay = -1;
    if (getLocalTime(&lt, 0) && lt.tm_hour == 3 && lt.tm_yday != updatedOnDay && pluggedIn && st == IDLE) {
      updatedOnDay = lt.tm_yday;
      wantUpdateInstall = true;
    }
  }

  // screen sleep (the charging screen stays up while plugged in)
  static uint32_t alertShownAt = 0;
  static uint32_t lastAlertSeen = 0;
  if (alertEpoch != lastAlertSeen && cur == S_ALERT) { lastAlertSeen = alertEpoch; alertShownAt = now; }
  bool alertFresh = alertKind && now - alertShownAt < 120000;
  bool idle = (st == IDLE || st == NO_WIFI) && !portalActive && !pressing && !alertFresh;
  // millis(), not `now`: waking up in this same pass sets lastActivity later than `now`, and the
  // difference wrapped around to "idle for weeks", so the screen went right back to sleep
  if (idle && setSleepSec > 0 && !screenOff && millis() - lastActivity > (uint32_t)setSleepSec * 1000) {
    if (pluggedIn && cur != S_CHARGING && !alertKind) {
      go(S_CHARGING, LV_SCR_LOAD_ANIM_FADE_ON);
      lastActivity = now;
    } else if (!pluggedIn || alertKind) {
      screenOff = true;
      alertRinging = false;
      panelBrightness(0);
      // an unanswered alert stays put, so it's there when you wake the screen
      if (cur != S_HOME && !(cur == S_ALERT && alertKind)) { cur = S_HOME; lv_scr_load(scr[S_HOME]); orbForScreen(S_HOME); }
    }
  }
}

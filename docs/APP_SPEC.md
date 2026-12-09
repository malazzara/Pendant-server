# Pendant — iPhone companion app spec

The pendant is a wearable voice assistant (ESP32-S3, round 466×466 AMOLED) that talks to
Claude through Michael's own server (`app.py` in this repo, on DigitalOcean). The app is
the pendant's control center and a second way to reach the same assistant. It's for one
person, distributed through **TestFlight** (internal testing, no App Review).

## Goals
1. Replace every terminal step (`pendant-connect`): connections, keys, briefing time.
2. See and steer the pendant: status, timers, finished jobs, history, notes, memory.
3. Talk to the same assistant from the phone (typed first, voice next), with the same
   memory and tools.
4. Push notifications when a background job finishes or the briefing is ready.
5. Later: Bluetooth (Wi-Fi setup over BLE, then away mode through the phone's data).

## Platform and project
- SwiftUI, Swift 6, minimum iOS 18, iPhone only, dark appearance only.
- Bundle ID `com.lazzara.pendant` (change in `project.yml` if taken; then update
  `APNS_BUNDLE_ID` on the server through Settings in the app).
- Generate the Xcode project with **XcodeGen** (`ios/project.yml`; `brew install xcodegen`),
  so the project file never has to be edited by hand. Commit `project.yml`, not the
  generated `.xcodeproj`.
- No third-party packages unless there's a strong reason. URLSession + async/await,
  Codable, Keychain via Security framework, AVFoundation/VisionKit for the QR scanner.
- Capabilities: Push Notifications, Background Modes > Remote notifications.
  Later: Bluetooth (NSBluetoothAlwaysUsageDescription), Background Modes > Uses Bluetooth LE
  accessories, App Groups (for widgets).

## Look and feel
Match the pendant. Black background, soft grays, one glowing orb as the brand mark.
- Text `#F2F2F2`, secondary `#B4B4BA`, tertiary `#9A9AA0`, hairlines `#222226`,
  cards `#1C1C20`, accent blue `#2F6FE0`, link `#6FA3FF`, green `#3DDC84`, amber `#FFBB3D`.
- Orb colors by state: teal (idle), coral (listening), amber (thinking), blue (speaking).
  Draw the orb in SwiftUI (radial gradient + blur + slow "breathing" scale), not an image.
- SF Pro, large rounded titles, generous spacing, cards with 20 pt corners. Haptics on
  important taps. Respect Dynamic Type.

## Pairing (first launch)
1. Welcome screen with the orb: "Pair your pendant server".
2. **Scan pairing code**: on the server, `sudo pendant-connect` > 6 shows a QR code with
   `{"url": "https://…sslip.io", "token": "…"}`. Use VisionKit `DataScannerViewController`
   (fallback: AVCaptureSession). Also allow manual entry (URL + token fields).
3. Check with `GET /health`, then `GET /v1/app/status` with the token. On success, store
   both in the **Keychain** (never UserDefaults, never logs) and continue.
4. Ask for notification permission, register for remote notifications, and send the
   device token to `POST /v1/app/register` (`sandbox: true` for Debug builds,
   `false` for TestFlight/Release — use a compile-time flag).

## Tabs
### 1. Home
- Big orb at the top, colored by what the pendant is doing (idle teal unless a job runs: amber).
- **Pendant card**: battery % (and charging), online/last seen ("2 min ago"; it checks in
  every 10 min when idle, more often when busy), network ("Wi-Fi" or "Away · phone"),
  signal, firmware build. If `latest_firmware` differs from `pendant.fw`, show
  "Update available — tap Update now on the pendant".
- **Working on**: running background jobs (titles) with a subtle progress shimmer.
- **Up next**: the next timers/reminders (live countdown for timers).
- **Inbox**: unread finished jobs and today's briefing, newest first.
- Pull to refresh; refresh every 30 s while visible.

### 2. Ask
A chat screen with the same assistant (same memory, tools, web search) as the pendant.
- `POST /v1/chat {"text"}` → `{"answer"}` (can take a few seconds; show a typing orb).
- Conversation shown as bubbles; long-press to copy.
- A "Hand off" button next to Send: sends the text as a background job
  (`POST /v1/handoff {"task","title"}`; ask for a 2–4 word title, prefilled from the text).
- Hold-to-talk mic button (shown when the text field is empty) that records 16 kHz mono 16-bit
  PCM, sends it to `POST /v1/talk?raw=1`, and plays the streamed reply (see "Voice protocol").
  The transcript and each sentence appear as bubbles; a big orb shows listening / thinking /
  speaking; tap it or the stop button to interrupt.

### 3. Timers
- List from `GET /v1/alarms` (`{id, at, label, kind}`), live countdowns for timers,
  date/time for reminders. Swipe to delete → `DELETE /v1/alarms/{id}`.
- "+" sheet: Timer (duration wheel + label) → `POST /v1/alarms {"kind":"timer","seconds","label"}`;
  Reminder (date picker + text) → `POST /v1/alarms {"kind":"reminder","when":"YYYY-MM-DDTHH:MM","label"}`
  (local time, no zone).
- These ring on the pendant. Optionally also schedule a local iOS notification for each.

### 4. Memory
- **What it knows about you**: `GET /v1/memory` → `{"facts": [...]}`. Edit inline, swipe
  to delete, "+" to add, drag to reorder; Save sends the whole list to `PUT /v1/memory`.
- **Notes**: `GET /v1/notes` → `{"items":[{"text","meta"}]}` grouped by `meta` (topic).
- **History**: `GET /v1/history?limit=100` → `{"items":[{"q","a","t"}]}` (t = unix time);
  searchable list, tap for the full exchange.

### 5. Settings
Built from `GET /v1/settings`, which returns every editable setting:
`{"NAME": {"kind": "text|secret|time|choice:a|b", "set": bool, "value": str|null}}`.
Secrets come back as `value: null` with `set` true/false: show "Connected" / "Not set",
and only send a new value when the user types one. Send changes with
`PUT /v1/settings {"NAME": "value"}` (empty string clears). Changes apply immediately.
Group them like this:
- **Calendar**: `CALENDAR_ICS_URLS` (secret; one or more private iCal links, comma-separated).
  Show the Google steps: calendar.google.com > Settings > your calendar > Integrate calendar >
  "Secret address in iCal format".
- **Email** (read-only): `EMAIL_ADDRESS`, `EMAIL_APP_PASSWORD` (secret), `EMAIL_IMAP_HOST`
  (default imap.gmail.com; Gmail needs an app password from myaccount.google.com/apppasswords).
- **Voice**: `ELEVENLABS_API_KEY` (secret), `ELEVENLABS_VOICE_ID`. Off = built-in voice.
- **Hearing**: `DEEPGRAM_API_KEY` (secret). Off = built-in transcription.
- **Morning briefing**: `BRIEFING_TIME` (time picker, `HH:MM` 24-hour, or `off`).
- **Assistant**: `ANTHROPIC_MODEL` (choice: Fast = claude-haiku-5-5, Smarter = claude-sonnet-5-5),
  `OWNER_LOCATION` (e.g. "Jacksonville, North Carolina"), `OWNER_LATLON` ("34.7541,-77.4302").
- **Push**: `APNS_KEY_ID`, `APNS_TEAM_ID`, `APNS_BUNDLE_ID` (the .p8 key file itself is copied to
  the server; see `pendant-connect` option 6). Show `push` from /v1/app/status.
- **Pairing**: server URL, "Re-pair", "Forget this server".
- Connection status comes from `GET /v1/app/status` → `connections`.

## Push notifications
The server sends alerts for finished background jobs (`title` "Done: …", custom key `inbox`
= inbox item id) and the morning briefing ("Good morning"). Tapping one opens Home and
scrolls to that inbox item. Inbox items come from `GET /v1/inbox` →
`{"items":[{id,title,text,t,read,kind}], "jobs":[titles]}`; `kind` is `job` or `briefing`.
Mark read with `POST /v1/inbox/{id}/read`.

Buttons (the server sets `aps.category`; the app registers them in `NotificationActions.swift`):
- `RESULT` (a hand-off finished; keys `inbox`, `title`): **Follow up** (type what's next; it
  starts a new hand-off that includes the earlier result) and **Mark as read**.
- `TIMER` (a timer or reminder came due; keys `alarm`, `label`): **Snooze 5 min** and
  **Snooze 10 min** (a new timer with the same label). The pendant rings it too.

## Server API (all need `Authorization: Bearer <token>` except /health)
| Method | Path | Body → Response |
|---|---|---|
| GET | /health | → `{"ok": true}` |
| GET | /v1/app/status | → `{pendant:{seen,fw,battery,charging,away,rssi}\|null, latest_firmware, connections:{calendar,email,premium_voice,instant_transcription,quickbooks}, push, jobs:[str], unread}` |
| GET/PUT | /v1/settings | see Settings |
| GET/PUT | /v1/memory | `{"facts":[str]}` |
| GET | /v1/notes | → `{"items":[{text,meta}]}` |
| GET | /v1/history?limit=N | → `{"items":[{q,a,t}]}` newest first |
| GET/POST | /v1/alarms | see Timers |
| DELETE | /v1/alarms/{id} | → `{"items":[…]}` |
| GET | /v1/inbox | see Push |
| POST | /v1/inbox/{id}/read | → `{"ok":true}` |
| POST | /v1/chat | `{"text"}` → `{"answer"}` |
| POST | /v1/handoff | `{"task","title"}` → `{"message"}` |
| POST | /v1/find | find my pendant: it chimes at its next check-in (about a minute), even in quiet mode → `{"ok":true}` |
| POST | /v1/app/register | `{"token","sandbox","name"}` → `{"ok","push_ready"}` |
| POST | /v1/talk?raw=1 | streamed voice (below) |

Errors are JSON `{"detail": "…"}` with 400/401/404/413/503. 401 → token changed: send the
user back to pairing. 503 on /v1/chat → the server has no Claude API key.

### Voice protocol (for v1.1 hold-to-talk)
Request body: raw 16 kHz mono 16-bit little-endian PCM, sent with chunked transfer while
recording (URLSession upload stream). The response is a stream of frames:
1 byte type, 3 bytes little-endian length, payload.
`T` transcript (UTF-8) · `S` next sentence (UTF-8) · `A` audio, 16 kHz mono 16-bit PCM ·
`E` error message · `D` done. Play `A` frames through AVAudioEngine as they arrive.
Closing the connection early interrupts the answer (the server stops right away).

## Phase 2: Bluetooth (needs firmware work too)
- **Wi-Fi setup over BLE**: the pendant advertises a GATT service; the app lists networks
  the pendant scanned, sends SSID + password. Replaces the PWR-button hotspot.
- **Away mode bridge**: the pendant sends audio to the phone over BLE (L2CAP channel for
  throughput, 8-bit mu-law like the server's away mode), the app relays it to `/v1/talk`
  and streams the reply back. Runs in the background (bluetooth-central mode).
- Firmware constraint: the ESP32-S3's internal RAM is tight (TLS needs it), so BLE should
  use NimBLE with small buffers, and be off while a TLS request runs if needed.

## Later
- A Live Activity for a running hand-off job.
- Action Button: true hold-to-talk from the lock screen (today the Action Button can run
  "Talk to Pendant", which opens Ask).

## Widgets (done)
`ios/PendantWidgets/`: one "Pendant" widget for the lock screen (circular: battery gauge, or the
next timer's countdown when one is running; rectangular; inline) and the home screen (small:
orb, battery, unread count, next timer). It calls `/v1/status` and `/v1/alarms` itself every
15 minutes and right after a timer ends. The pairing sits in a Keychain group the app and the
widget share (`keychain-access-groups`), so the token still never leaves the Keychain.

## Siri and Shortcuts (done)
App Shortcuts in `ios/Pendant/Intents/`, no setup needed: "Ask Pendant" (question → answer,
via `/v1/chat`), "Hand off to Pendant" (`/v1/handoff`), "Start a Pendant timer"
(`/v1/alarms`), "Talk to Pendant" (opens Ask; good on the Action Button). They read the
pairing from the Keychain. Phrases are a contract once shipped: add new ones, don't rename.
- Connectors for QuickBooks and the restaurant POS (server code exists for QuickBooks, parked).

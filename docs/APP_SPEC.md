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

## Look and feel ("Halo")
The day sits on a ring around the orb, like a watch face, so the phone and the pendant feel like
one object. Black background, soft grays, one glowing orb.
- Text `#F2F2F2`, secondary `#B4B4BA`, tertiary `#9A9AA0`, hairlines `#222226`,
  cards `#1C1C20`, accent blue `#2F6FE0`, link and reminders `#6FA3FF`, green `#3DDC84`,
  timers amber `#FFBB3D`, teal marker `#39D9C8`, idle ticks `#4A4A52`.
- **Numbers** are large, light and tabular. No cards on the three main screens: plain rows and
  hairlines. Sheets (chat, settings, pairing, editing) stay plain system forms.
- **Orb** (`Halo/HaloOrb.swift`): teal idle, coral listening (grows with the mic level), amber
  thinking, blue speaking. It breathes 1 → 1.05 over 4 s, and a new color floods out from where the
  thumb is. There is one orb (`TalkOrb`) for the whole app: it moves between the middle of
  Today's ring and the dock, so a hold that starts in the dock carries on.
- **Rings** (`Halo/Ring.swift`) are drawn on a 360-unit square and scaled. 0° is the top.
- **Buttons** are capsules (`Core/PillStyle.swift`); one light one per screen for the main action.
- **Feel**: a light tick per step on a ring or wheel, a firmer one when landing on an item, a tick
  when it starts listening, a soft tap when the answer lands. Springs that can be interrupted.
- **Accessibility**: Reduce Motion stops the breathing, waveform and wheel turning; rings are
  adjustable for VoiceOver; text follows Dynamic Type, except where words must fit side by side.
- Wide windows (iPhone Duo open, landscape) put the ring on one half and the rest on the other.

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

## Screens
A text dock at the bottom: Today / Timers / Memory. On Timers and Memory a small orb sits beside
it: hold it to talk (this goes to Today). On Today that spot is a keyboard button for Chat.

### 1. Today
- **Top**: what's next: its name, a very large number (countdown for a timer, clock time for a
  reminder) and a small line ("Rings on your pendant", "in 1 hr 12 min").
- **Ring**: the next 12 hours with "Now" at the top, a tick every 5°, longer ticks on the real
  hours and a time at each quarter. Reminders are blue beads; up to 3 running timers are amber arcs inside (one
  turn = 60 minutes). A white pointer marks what's selected. Drag to scrub: the number becomes the
  item you reach, or that time with "Nothing set". After 10 s it goes back to what's next.
- **Orb**: the talk button. An amber spark circles it while a background job runs.
- **Below**: running jobs ("Working"), unread results ("Read" opens them), earlier results. With
  more than 8 things in 12 hours, a row opens them as a list.
- **Status line**: battery and connection in one small line, with Settings beside it. It turns
  amber when the pendant is offline, at 15% or less, or has an update. Tap for the full
  pendant card (signal, firmware, Find pendant).
- Refreshes every 30 s while visible.

### 2. Talking (on Today)
- Hold the orb and let go to send, or tap it and talk (sends when you stop). Tap while it thinks
  or speaks to stop. Same audio path as before (`POST /v1/talk?raw=1`, see "Voice protocol").
- The day ring becomes 120 lines: a voice waveform, then a turning comet, then a soft pulse.
- Your words, then the answer, appear at the top word by word. The server sends the transcript
  only after you finish talking, so your words show then, not while you speak.
- Afterwards: Remind me, Chat, Done, and a field for a follow-up.
- **Chat** (sheet) keeps the whole conversation, typing (`POST /v1/chat {"text"}` → `{"answer"}`)
  and the mic. **Hand off** appears next to Send once there's text (`POST /v1/handoff
  {"task","title"}`; asks for a 2–4 word title, prefilled).

### 3. Timers
- A 60-tick dial: drag the amber knob to set 1–60 minutes, or use − and + (hold to repeat). One
  button, "Start 15 min" → `POST /v1/alarms {"kind":"timer","seconds","label"}`.
- Below, the list from `GET /v1/alarms` (`{id, at, label, kind}`). Each timer has a small ring on
  the dial's scale (full = an hour or more). Swipe to delete → `DELETE /v1/alarms/{id}`.
- "Reminder or longer timer" opens the sheet: duration wheel + label, or a date and text →
  `POST /v1/alarms {"kind":"reminder","when":"YYYY-MM-DDTHH:MM","label"}` (local time, no zone).
- These ring on the pendant.

### 4. Memory
About you / Notes / History at the top. Rows follow the edge of a large wheel that turns as you
scroll, with a teal marker at the focus line. Touch and hold a row to copy it.
- **About you**: `GET /v1/memory` → `{"facts": [...]}`. Tap a fact to show Forget (with Undo).
  "Edit" opens the list to change, add, delete and reorder; every save sends the whole list to
  `PUT /v1/memory`.
- **Notes**: `GET /v1/notes` → `{"items":[{"text","meta"}]}`; `meta` is the topic.
- **History**: `GET /v1/history?limit=100` → `{"items":[{"q","a","t"}]}` (t = unix time). Tap for
  the full exchange; "Search" opens a searchable list.

### 5. Settings (sheet from Today's status line)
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
- **Heads-up alerts**: `RAIN_ALERTS`, `CALENDAR_ALERTS`, `EMAIL_ALERTS` (choice: on, off). Not in a
  group in the app yet, so they show under "Other".
- **Assistant**: `ANTHROPIC_MODEL` (choice: Fast = claude-haiku-5-5, Smarter = claude-sonnet-5-5),
  `OWNER_LOCATION` (e.g. "Jacksonville, North Carolina"), `OWNER_LATLON` ("34.7541,-77.4302").
- **Push**: `APNS_KEY_ID`, `APNS_TEAM_ID`, `APNS_BUNDLE_ID` (the .p8 key file itself is copied to
  the server; see `pendant-connect` option 6). Show `push` from /v1/app/status.
- **Pairing**: server URL, "Re-pair", "Forget this server".
- Connection status comes from `GET /v1/app/status` → `connections`.

## Push notifications
The server sends alerts for finished background jobs (`title` "Done: …", custom key `inbox`
= inbox item id) and the morning briefing ("Good morning"). Tapping one opens Today and
shows that result. Inbox items come from `GET /v1/inbox` →
`{"items":[{id,title,text,t,read,kind}], "jobs":[titles]}`; `kind` is `job`, `briefing` or
`nudge` (a heads-up about rain, a calendar event or an email; it goes to read by itself once it's old).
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

## Bluetooth link (done: see BLUETOOTH.md)
- When the phone is near, the pendant reaches the server through the app over Bluetooth LE
  (everything: check-ins, talking, results, updates) and turns its Wi-Fi off to save battery.
  Away from the phone it uses Wi-Fi again by itself.
- The app's part (`Link/PendantLink.swift`) runs in the background (bluetooth-central with
  state restoration). Settings → "Pendant link" shows the state and can turn it off.
- The pendant card shows "Bluetooth / via phone" when `status.ble` is true.
- Still to do: Wi-Fi setup over Bluetooth (replacing the PWR-button hotspot).

## Later
- A Live Activity for a running hand-off job.
- Action Button: true hold-to-talk from the lock screen (today the Action Button can run
  "Talk to Pendant", which opens Today and starts listening).

## Widgets (done)
`ios/PendantWidgets/`: one "Pendant" widget for the lock screen (circular: battery gauge, or the
next timer's countdown when one is running; rectangular; inline) and the home screen (small:
orb, battery, unread count, next timer). It calls `/v1/status` and `/v1/alarms` itself every
15 minutes and right after a timer ends. The pairing sits in a Keychain group the app and the
widget share (`keychain-access-groups`), so the token still never leaves the Keychain.

## Siri and Shortcuts (done)
App Shortcuts in `ios/Pendant/Intents/`, no setup needed: "Ask Pendant" (question → answer,
via `/v1/chat`), "Hand off to Pendant" (`/v1/handoff`), "Start a Pendant timer"
(`/v1/alarms`), "Talk to Pendant" (opens Today, listening; good on the Action Button). They read the
pairing from the Keychain. Phrases are a contract once shipped: add new ones, don't rename.
- Connectors for QuickBooks and the restaurant POS (server code exists for QuickBooks, parked).

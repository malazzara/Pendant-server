# Project handoff — read this first

Michael's personal AI pendant: a wearable that talks to Claude, inspired by the Meta Muse
Charm. For him only; premium feel matters more than cost. He's not a developer, so give him
exact commands, say which window to run them in (his **Mac** terminal or the **server**), and
keep explanations plain.

## The pieces
| Piece | Where | Notes |
|---|---|---|
| Hardware | Waveshare ESP32-S3-Touch-AMOLED-1.75C (Rev 1.1, aluminum case) | 466×466 round AMOLED (CO5300, QSPI), CST9217 touch, AXP2101 power, ES8311 speaker + ES7210 mics, 8 MB PSRAM, 32 MB flash, 2.4 GHz Wi-Fi only |
| Firmware | `firmware/pendant/` (`pendant.ino` = audio/network/Wi-Fi/alerts, `ui.ino` = LVGL screens) | Arduino core 3.3.10, LVGL 8.4 (objects in PSRAM), Waveshare's libraries |
| Server | `app.py` + `talk.py`, `events.py`, `memory.py`, `integrations.py`, `settings.py`, `push.py` | FastAPI on a DigitalOcean droplet (Ubuntu 24.04), behind Caddy |
| Phone app | `ios/` (being built now) | Spec: `docs/APP_SPEC.md`; build notes: `ios/CLAUDE.md` |
| UI design | Claude Design canvas "Pendant UI" (artifact ea903ad2-6421-4a03-946d-e06ef7f6fe8a) | Source of the pendant's look; the app should feel like the same family |

## Server
- Address: `https://159-223-178-155.sslip.io` (IP 159.223.178.155). `ssh 159.223.178.155` from
  the Mac logs in as root (key already set up).
- Repo copy on the server: `/root/pendant-server`. App installed in `/opt/pendant` (venv),
  data in `/var/lib/pendant`, secrets in `/etc/pendant/pendant.env` (root only), app-editable
  settings in `/var/lib/pendant/settings.json`. Service: `systemctl status pendant`,
  logs: `journalctl -u pendant -f`.
- **Deploy everything** (server code + a new firmware build for wireless update), from the Mac:
  `ssh 159.223.178.155 "cd ~/pendant-server && git pull && bash setup.sh && pendant-update"`
  then on the pendant: swipe down > Settings > Software > Update now.
- `sudo pendant-connect` (on the server): calendar, email, premium voice (ElevenLabs),
  instant transcription (Deepgram), briefing time, **6 = pair the phone app (QR code) and push setup**.
- Voice answers use the Claude API (key set with `sudo pendant-apikey`); background "hand it
  off" jobs run `claude -p` on Michael's Claude plan (`sudo pendant-login`).

## Firmware
- Wireless updates are normal. USB flashing from the Mac is only for testing:
  `cd ~/pendant/pendant-server && bash firmware/flash.sh log` (pendant plugged in).
  Test switches: `PERF=1` (FPS meter), `SPI80=1`. Test builds are tagged so the pendant offers
  the normal build afterwards.
- Can't compile in the cloud: the server build (`pendant-update`) is the compile check.
- Hard-won lessons: internal RAM is tight (TLS needs it), so keep big buffers in PSRAM; any
  function taking a struct defined inside an .ino needs an explicit prototype, or use a
  header (`pendant_types.h`); no default arguments in .ino functions.

## Rules
- **The GitHub repo is public.** Never commit keys, tokens, `config.h`, `.p8` files or
  `pendant.env`. Never print the device token or API keys; Michael should never paste secrets
  into a chat. Secrets go in through hidden prompts (`pendant-connect`) or the app.
- Commit and push small, working steps.

## What's working (Dec 2026)
Hold-to-talk voice with streamed replies (~5 s); morphing orb; interrupt by holding; tap to
stop; Wi-Fi setup hotspot (PWR button); away mode on the phone's hotspot (8-bit audio); OTA
updates (nightly at 3 AM when charging); timers/reminders that ring on the pendant; background
agent jobs with chime + "Done:" alert; morning briefing (7:00 default); long-term memory;
calendar/email read-only (once connected); premium voice + instant transcription (once keys
are added); history and notes screens.

## Open work, in Michael's order
1. **iPhone app v1** (now): see `docs/APP_SPEC.md`. TestFlight, he has a developer account.
2. **Smoother UI on the pendant**: 80 MHz screen link is in (30 → 30–55 fps). Next: a cheaper
   orb animation (it resizes a 280 px alpha image every frame; breathe with opacity / a
   smaller image instead) and overlapping draw + transfer (async DMA flush).
3. **Bluetooth** (app v2 + firmware): Wi-Fi setup over BLE, then away mode through the phone's
   data with no hotspot (NimBLE, small buffers; RAM is the constraint).
4. Later: "Hey Claude" wake word (custom model, battery cost; make it a setting), a buzz motor
   (DRV2605L + LRA, parked), custom enclosure (aluminum/titanium), a version for his kids
   (walkie-talkie, goodnight messages), restaurant POS sales (ask which POS), QuickBooks
   (code exists, parked from the menu).

## Known quirks
- The pendant only sees 2.4 GHz networks; enterprise (username) Wi-Fi isn't supported.
- iPhone hotspot needs "Maximize Compatibility" on.
- Alert fix (build 0486c5c): any touch silences, any press dismisses, ringing caps at 45 s.

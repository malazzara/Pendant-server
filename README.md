# Pendant server

The cloud half of the AI pendant: it receives your voice from the device, turns it
into text, sends it to Claude on your Claude plan (no per-request API billing), and sends
back a spoken reply.

```
pendant --WAV--> /v1/voice --> speech-to-text (Whisper, on the server)
                                   --> claude -p (your Claude plan, remembers the conversation)
                                   --> text-to-speech (Piper, on the server) --> WAV back to pendant
```

## Install (fresh Ubuntu 24.04 server, 2 vCPU / 4 GB RAM or more)

```bash
git clone https://github.com/malazzara/pendant-server.git
sudo bash pendant-server/setup.sh pendant.yourdomain.com   # domain optional
sudo pendant-login                                          # connect your Claude plan
```

If you use your own domain, first point an `A` record for it at the server's IP address.
Without a domain, the installer uses `<server-ip>.sslip.io`.

The installer prints the **server address** and the **device token**. The pendant needs both.

## API

All routes except `/health` need `Authorization: Bearer <device token>`.

| Route | Send | Get back |
|---|---|---|
| `GET /health` | | `{"ok": true}` |
| `POST /v1/voice` | WAV audio body (16 kHz, mono, 16-bit) | `{"transcript", "reply", "audio_url"}` |
| `POST /v1/ask` | `{"text": "...", "speak": true}` | `{"reply", "audio_url"}` |
| `GET /v1/audio/<id>.wav` | | reply audio, 16 kHz mono 16-bit WAV |
| `POST /v1/reset` | | starts a new conversation |

Conversations continue until 30 minutes pass with no requests (`SESSION_IDLE_MIN`).
Say "remember that..." and Claude saves it in `/var/lib/pendant/workspace/notes/`.

## Test from any computer

```bash
curl -X POST https://YOUR-SERVER/v1/ask \
  -H "Authorization: Bearer YOUR-TOKEN" -H "content-type: application/json" \
  -d '{"text": "What is the weather like in Jacksonville, North Carolina today?"}'
```

## Day-to-day

- Logs: `sudo journalctl -u pendant -f`
- Restart: `sudo systemctl restart pendant`
- Settings: `/etc/pendant/pendant.env` (restart after changes)
- Update code: `cd pendant-server && git pull && sudo bash setup.sh <same domain>`

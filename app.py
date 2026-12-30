"""Pendant server: voice in -> Claude (on your Claude plan) -> voice out.

Endpoints (all but /health need header  Authorization: Bearer <PENDANT_TOKEN>):
  GET  /health                 -> {"ok": true}
  POST /v1/voice               body = WAV audio (16 kHz mono 16-bit recommended)
                               -> {"transcript", "reply", "audio_url"}
  POST /v1/ask                 JSON {"text": "...", "speak": true|false}
                               -> {"reply", "audio_url"?}
  GET  /v1/audio/<id>.wav      -> spoken reply (WAV)
  POST /v1/reset               -> start a fresh conversation
  GET  /v1/history?limit=N     -> {"items": [{"q", "a", "t"}]} newest first (t = unix time)
  GET  /v1/notes               -> {"items": [{"text", "meta"}]} what Claude saved in notes/
  POST /v1/talk                body = WAV -> streamed frames (fast path, Claude API; see talk.py)
  GET  /v1/firmware            -> {"build", "size", "md5"} of the newest firmware build
  GET  /v1/firmware/pendant.bin -> the firmware itself (built by `pendant-update`)
  GET  /v1/events              -> {"now", "alarms": [...], "inbox": [unread], "jobs": [running]}
  POST /v1/alarms/<id>/done    -> the pendant rang it (or you dismissed it)
  POST /v1/inbox/<id>/read     -> mark a finished job's result as seen
  POST /v1/speak?id=<inbox id> -> the result spoken, as streamed frames (like /v1/talk)
"""

import json
import os
import pathlib
import secrets
import subprocess
import sys
import threading
import time
import uuid

from fastapi import FastAPI, Header, HTTPException, Request
from fastapi.concurrency import run_in_threadpool
from fastapi.responses import FileResponse, StreamingResponse

TOKEN = os.environ.get("PENDANT_TOKEN", "")
DATA = pathlib.Path(os.environ.get("PENDANT_DATA", "/var/lib/pendant"))
AUDIO_DIR = DATA / "audio"
WORKSPACE = DATA / "workspace"
STATE_FILE = DATA / "session.json"
HISTORY_FILE = DATA / "history.jsonl"

WHISPER_MODEL = os.environ.get("WHISPER_MODEL", "base.en")
PIPER_VOICE = os.environ.get("PIPER_VOICE", str(DATA / "voices" / "en_US-ryan-medium.onnx"))
TTS_SAMPLE_RATE = int(os.environ.get("TTS_SAMPLE_RATE", "16000"))
SESSION_IDLE_SEC = int(os.environ.get("SESSION_IDLE_MIN", "30")) * 60
CLAUDE_TIMEOUT = int(os.environ.get("CLAUDE_TIMEOUT_SEC", "180"))
CLAUDE_BIN = os.environ.get("CLAUDE_BIN", "claude")
CLAUDE_MODEL = os.environ.get("CLAUDE_MODEL", "sonnet")  # sonnet: good and quick; haiku: fastest
OWNER_LOCATION = os.environ.get("OWNER_LOCATION", "Jacksonville, North Carolina")
OWNER_LATLON = os.environ.get("OWNER_LATLON", "34.7541,-77.4302")
OWNER_TZ = os.environ.get("OWNER_TZ", "America/New_York")
ALLOWED_TOOLS = os.environ.get(
    "CLAUDE_ALLOWED_TOOLS",
    "WebSearch,WebFetch,Read,Write,Edit,Glob,Grep,Bash(python3 tools/weather.py:*),Bash(python3 tools/weather.py)",
)
MAX_AUDIO_BYTES = 10 * 1024 * 1024  # about 5 minutes of 16 kHz audio
FAKE_MODE = os.environ.get("PENDANT_FAKE_SPEECH") == "1"  # tests only

VOICE_STYLE = """You are the voice assistant inside a small wearable pendant.
Your replies are spoken aloud through a tiny speaker and shown on a small round screen.
- Answer in one to three short sentences unless the user asks for more detail.
- Plain spoken English only: no markdown, lists, headings, emoji, or URLs.
- Say numbers, times, and units the way a person would say them out loud.
- If the request was misheard or unclear, ask one short clarifying question.
- When the user asks you to remember something, save it in notes/ in your working
  folder, and check notes/ when a question might depend on something saved there."""

if not TOKEN and not FAKE_MODE:
    raise SystemExit("PENDANT_TOKEN is not set")

for d in (AUDIO_DIR, WORKSPACE, WORKSPACE / "notes"):
    d.mkdir(parents=True, exist_ok=True)

app = FastAPI(title="Pendant server")


@app.on_event("startup")
def _start_warm_up() -> None:
    if not FAKE_MODE:
        threading.Thread(target=warm_up, daemon=True).start()
        import events
        threading.Thread(target=events.briefing_scheduler, daemon=True).start()
        threading.Thread(target=events.alarm_pusher, daemon=True).start()
        import nudges
        threading.Thread(target=nudges.Watcher(is_away, about_owner).run, daemon=True).start()


def is_away() -> bool:
    """On a phone hotspot, where the pendant checks in less often."""
    return bool(_pendant_status.get("away"))


def about_owner() -> str:
    from memory import Memory
    return Memory(WORKSPACE / "memory.md").as_prompt()


_claude_lock = threading.Lock()
_whisper = None
_whisper_lock = threading.Lock()


def check_auth(authorization: str | None) -> None:
    expected = f"Bearer {TOKEN}"
    if not authorization or not secrets.compare_digest(authorization, expected):
        raise HTTPException(status_code=401, detail="bad or missing token")


# ---------- speech to text ----------
def transcribe(wav_path: pathlib.Path) -> str:
    if FAKE_MODE:
        return wav_path.with_suffix(".txt").read_text() if wav_path.with_suffix(".txt").exists() else "test request"
    global _whisper
    with _whisper_lock:
        if _whisper is None:
            from faster_whisper import WhisperModel

            _whisper = WhisperModel(WHISPER_MODEL, device="cpu", compute_type="int8")
        import numpy as np

        if wav_path.suffix == ".pcm":   # raw 16 kHz mono 16-bit, streamed by the pendant
            pcm = wav_path.read_bytes()
        elif wav_path.suffix == ".ulaw":   # 8-bit mu-law, streamed in away mode
            from talk import ulaw_decode
            pcm = ulaw_decode(wav_path.read_bytes())
        else:  # decode with ffmpeg ourselves, so Whisper never needs PyAV
            pcm = subprocess.run(
                ["ffmpeg", "-loglevel", "error", "-i", str(wav_path), "-f", "s16le", "-ac", "1", "-ar", "16000", "-"],
                capture_output=True, check=True, timeout=60,
            ).stdout
        audio = np.frombuffer(pcm[: len(pcm) // 2 * 2], dtype=np.int16).astype(np.float32) / 32768.0
        if audio.size < 1600:   # under 0.1 s
            return ""
        peak = float(np.abs(audio).max())
        if peak > 0.003:          # even out the level
            audio = audio * min(20.0, 0.9 / peak)
        segments, _ = _whisper.transcribe(
            audio, language="en", beam_size=1, vad_filter=False,
            without_timestamps=True, condition_on_previous_text=False,
        )
        return " ".join(s.text.strip() for s in segments).strip()


def warm_up() -> None:
    """Load the speech models at startup so the first question isn't slow."""
    try:
        silence = AUDIO_DIR / "warmup.pcm"
        silence.write_bytes(b"\x00\x00" * 16000)
        transcribe(silence)
        silence.unlink(missing_ok=True)
        if os.environ.get("ANTHROPIC_API_KEY"):
            get_talker().synth("Ready.")
        print("warm-up done", flush=True)
    except Exception as e:
        print(f"warm-up skipped: {e!r}", flush=True)


# ---------- text to speech ----------
def speak(text: str) -> str:
    audio_id = uuid.uuid4().hex
    raw = AUDIO_DIR / f"{audio_id}.raw.wav"
    out = AUDIO_DIR / f"{audio_id}.wav"
    if FAKE_MODE:
        cmd = ["ffmpeg", "-loglevel", "error", "-f", "lavfi", "-i", "sine=frequency=440:duration=1", "-y", str(raw)]
        subprocess.run(cmd, check=True, timeout=30)
    else:
        subprocess.run(
            [sys.executable, "-m", "piper_tts", "-m", PIPER_VOICE, "-f", str(raw)],
            input=text, text=True, check=True, timeout=60, capture_output=True,
        )
    # resample to what the pendant plays natively (mono 16-bit)
    subprocess.run(
        ["ffmpeg", "-loglevel", "error", "-i", str(raw), "-ac", "1", "-ar", str(TTS_SAMPLE_RATE),
         "-sample_fmt", "s16", "-y", str(out)],
        check=True, timeout=30,
    )
    raw.unlink(missing_ok=True)
    return audio_id


def cleanup_audio(max_age_sec: int = 3600) -> None:
    cutoff = time.time() - max_age_sec
    for f in AUDIO_DIR.glob("*.wav"):
        if f.stat().st_mtime < cutoff:
            f.unlink(missing_ok=True)


# ---------- Claude ----------
def load_state() -> dict:
    try:
        return json.loads(STATE_FILE.read_text())
    except (FileNotFoundError, json.JSONDecodeError):
        return {}


def save_state(state: dict) -> None:
    STATE_FILE.write_text(json.dumps(state))


def context_note() -> str:
    from datetime import datetime
    from zoneinfo import ZoneInfo

    now = datetime.now(ZoneInfo(OWNER_TZ))
    return (
        f"Right now it is {now.strftime('%A, %B %-d, %Y, %-I:%M %p')} ({OWNER_TZ}). "
        f"The owner is in {OWNER_LOCATION}; assume that location unless they name another.\n"
        "For weather, run `python3 tools/weather.py` first: it prints the official National Weather "
        f"Service forecast for the owner's location ({OWNER_LATLON}). For another US place, run "
        "`python3 tools/weather.py <lat>,<lon>`. Don't web-search the weather unless that fails.\n"
        "Be quick: use the fewest tool calls that answer the question."
    )


def ask_claude(text: str) -> str:
    with _claude_lock:
        state = load_state()
        args = [
            CLAUDE_BIN, "-p", text,
            "--output-format", "json",
            "--append-system-prompt", VOICE_STYLE + "\n\n" + context_note(),
            "--allowedTools", ALLOWED_TOOLS,
        ]
        if CLAUDE_MODEL:
            args += ["--model", CLAUDE_MODEL]
        fresh = time.time() - state.get("last_used", 0) < SESSION_IDLE_SEC
        if state.get("session_id") and fresh:
            args += ["--resume", state["session_id"]]

        env = dict(os.environ)
        env.pop("ANTHROPIC_API_KEY", None)  # never fall back to pay-per-use API billing
        proc = subprocess.run(
            args, cwd=WORKSPACE, capture_output=True, text=True,
            timeout=CLAUDE_TIMEOUT, env=env,
        )
        try:
            result = json.loads(proc.stdout)
        except json.JSONDecodeError:
            detail = (proc.stderr or proc.stdout or "no output").strip()[-400:]
            raise HTTPException(status_code=502, detail=f"Claude failed: {detail}")

        if result.get("is_error"):
            raise HTTPException(status_code=502, detail=f"Claude error: {result.get('result', '')[:400]}")

        save_state({"session_id": result.get("session_id"), "last_used": time.time()})
        return (result.get("result") or "").strip()


# ---------- history + notes ----------
_history_lock = threading.Lock()


def log_exchange(question: str, answer: str) -> None:
    with _history_lock, HISTORY_FILE.open("a") as f:
        f.write(json.dumps({"q": question, "a": answer, "t": int(time.time())}) + "\n")


def read_history(limit: int) -> list:
    try:
        lines = HISTORY_FILE.read_text().splitlines()
    except FileNotFoundError:
        return []
    items = []
    for line in reversed(lines[-limit:]):
        try:
            items.append(json.loads(line))
        except json.JSONDecodeError:
            pass
    return items


def read_notes(limit: int = 40) -> list:
    notes_dir = WORKSPACE / "notes"
    files = sorted(notes_dir.glob("*.md"), key=lambda f: f.stat().st_mtime, reverse=True)
    items = []
    for f in files:
        topic = f.stem.replace("-", " ").replace("_", " ").strip().capitalize()
        for line in f.read_text(errors="replace").splitlines():
            line = line.strip()
            if line.startswith(("- ", "* ")):
                text = line[2:].strip()
                if text:
                    items.append({"text": text, "meta": topic})
            if len(items) >= limit:
                return items
    return items


# ---------- fast path: Claude API ----------
_talker = None


def get_talker():
    global _talker
    if _talker is None:
        if not os.environ.get("ANTHROPIC_API_KEY"):
            raise HTTPException(status_code=503, detail="No Claude API key on the server. Run: pendant-apikey")
        from talk import Talker

        _talker = Talker(WORKSPACE / "notes", PIPER_VOICE, transcribe, log_exchange)
    return _talker


# ---------- routes ----------
@app.get("/health")
def health():
    return {"ok": True}


@app.post("/v1/voice")
async def voice(request: Request, authorization: str | None = Header(default=None)):
    check_auth(authorization)
    body = await request.body()
    if not body:
        raise HTTPException(status_code=400, detail="empty audio")
    if len(body) > MAX_AUDIO_BYTES:
        raise HTTPException(status_code=413, detail="audio too long")

    wav_path = AUDIO_DIR / f"in-{uuid.uuid4().hex}.wav"
    wav_path.write_bytes(body)
    t0 = time.time()
    try:
        transcript = await run_in_threadpool(transcribe, wav_path)
    finally:
        wav_path.unlink(missing_ok=True)

    t1 = time.time()
    if not transcript:
        reply = "Sorry, I didn't catch that."
    else:
        reply = await run_in_threadpool(ask_claude, transcript)
        log_exchange(transcript, reply)
    t2 = time.time()
    audio_id = await run_in_threadpool(speak, reply)
    t3 = time.time()
    print(f"voice timing: transcribe {t1 - t0:.1f}s, claude {t2 - t1:.1f}s, speech {t3 - t2:.1f}s", flush=True)
    await run_in_threadpool(cleanup_audio)
    return {"transcript": transcript, "reply": reply, "audio_url": f"/v1/audio/{audio_id}.wav"}


@app.post("/v1/ask")
async def ask(request: Request, authorization: str | None = Header(default=None)):
    check_auth(authorization)
    try:
        payload = await request.json()
    except Exception:
        raise HTTPException(status_code=400, detail="send JSON like {\"text\": \"...\"}")
    text = (payload.get("text") or "").strip()
    if not text:
        raise HTTPException(status_code=400, detail="text is required")
    reply = await run_in_threadpool(ask_claude, text)
    log_exchange(text, reply)
    out = {"reply": reply}
    if payload.get("speak"):
        audio_id = await run_in_threadpool(speak, reply)
        out["audio_url"] = f"/v1/audio/{audio_id}.wav"
    return out


@app.get("/v1/audio/{name}")
def audio(name: str, authorization: str | None = Header(default=None)):
    check_auth(authorization)
    if not name.endswith(".wav") or "/" in name or ".." in name or len(name) != 36:
        raise HTTPException(status_code=404)
    path = AUDIO_DIR / name
    if not path.exists():
        raise HTTPException(status_code=404)
    return FileResponse(path, media_type="audio/wav")


@app.post("/v1/reset")
def reset(authorization: str | None = Header(default=None)):
    check_auth(authorization)
    save_state({})
    if _talker:
        _talker.reset()
    return {"ok": True}


@app.get("/v1/history")
def history(limit: int = 30, authorization: str | None = Header(default=None)):
    check_auth(authorization)
    return {"items": read_history(max(1, min(limit, 200)))}


_pendant_status: dict = {}


@app.get("/v1/events")
def get_events(request: Request, authorization: str | None = Header(default=None)):
    check_auth(authorization)
    import events
    q = request.query_params   # the pendant reports how it's doing each time it checks in
    if q.get("fw"):
        _pendant_status.update({"seen": int(time.time()), "fw": q.get("fw"), "battery": int(q.get("bat", -1)),
                                "charging": q.get("chg") == "1", "away": q.get("away") == "1",
                                "ble": q.get("ble") == "1", "rssi": int(q.get("rssi", 0))})
    # the pendant treats a nudge like the briefing: one chime, its own title, a tap reads it out
    inbox = [{"id": i["id"], "title": i["title"], "text": i["text"][:600], "t": i["t"],
              "kind": "briefing" if i.get("kind") == "nudge" else i.get("kind", "job")}
             for i in events.unread()]
    return {"now": int(time.time()), "alarms": events.pending_alarms(), "inbox": inbox,
            "jobs": [j["title"] for j in events.running_jobs()], "find": events.take_find()}


@app.post("/v1/find")
def find_pendant(authorization: str | None = Header(default=None)):
    """Find my pendant (from the app): it chimes at its next check-in, within about a minute."""
    check_auth(authorization)
    import events
    events.request_find()
    return {"ok": True}


@app.post("/v1/alarms/{alarm_id}/done")
def alarm_done(alarm_id: str, authorization: str | None = Header(default=None)):
    check_auth(authorization)
    import events
    events.alarm_done(alarm_id)
    return {"ok": True}


@app.post("/v1/inbox/{item_id}/read")
def inbox_read(item_id: str, authorization: str | None = Header(default=None)):
    check_auth(authorization)
    import events
    events.mark_read(item_id)
    return {"ok": True}


@app.post("/v1/speak")
def speak_item(request: Request, authorization: str | None = Header(default=None)):
    """Speak an inbox item (a finished background job) as streamed frames."""
    check_auth(authorization)
    import events
    item = events.get_inbox_item(request.query_params.get("id", ""))
    if not item:
        raise HTTPException(status_code=404)
    codec = "ulaw" if request.query_params.get("codec") == "ulaw" else "pcm"
    events.mark_read(item["id"])
    talker = get_talker()
    text = item["text"]
    if item.get("kind") == "briefing":   # written now, so it's current
        try:
            text = talker.briefing_text()
        except Exception as e:
            print(f"briefing failed: {e!r}", flush=True)
            text = "Sorry, I couldn't put your briefing together. Try asking me what your day looks like."
    return StreamingResponse(talker.speak_stream(item["title"], text, codec),
                             media_type="application/octet-stream",
                             headers={"Cache-Control": "no-store", "X-Accel-Buffering": "no"})


@app.get("/v1/connections")
def connections(authorization: str | None = Header(default=None)):
    check_auth(authorization)
    import integrations
    return integrations.status()


@app.get("/v1/quickbooks/link")
def quickbooks_link(authorization: str | None = Header(default=None)):
    """For pendant-connect: a one-time link that connects a QuickBooks company."""
    check_auth(authorization)
    import integrations
    if not (os.environ.get("QBO_CLIENT_ID") and os.environ.get("QBO_CLIENT_SECRET")):
        raise HTTPException(status_code=400, detail="QuickBooks app keys aren't set yet")
    return {"url": integrations.qbo_link_url(), "redirect_uri": integrations.qbo_redirect_uri()}


@app.get("/oauth/quickbooks")
def quickbooks_callback(code: str = "", state: str = "", realmId: str = "", error: str = ""):
    """Intuit sends your browser here after you approve. Protected by the one-time state value."""
    from fastapi.responses import HTMLResponse
    import html
    import integrations
    page = "<html><body style='font-family:system-ui;background:#111;color:#eee;padding:40px'><h2>{}</h2><p>{}</p></body></html>"
    if error or not (code and state and realmId):
        return HTMLResponse(page.format("Not connected", html.escape(error or "Missing details from Intuit.")), 400)
    try:
        name = integrations.qbo_finish(code, state, realmId)
    except Exception as e:
        return HTMLResponse(page.format("Not connected", html.escape(str(e))), 400)
    return HTMLResponse(page.format(f"Connected {html.escape(name)}",
                                    "You can close this page. Ask your pendant about it any time."))


@app.get("/v1/notes")
def notes(authorization: str | None = Header(default=None)):
    check_auth(authorization)
    return {"items": read_notes()}


async def _ws_connect(url: str, headers: dict):
    import websockets
    try:
        return await websockets.connect(url, additional_headers=headers, max_size=None)
    except TypeError:   # older websockets releases
        return await websockets.connect(url, extra_headers=headers, max_size=None)


async def receive_audio(request: Request, codec: str, live: bool):
    """Read the upload as it arrives. With a Deepgram key and a live (raw) stream, the audio
    is transcribed while you talk, so the words are ready the moment you let go.
    Returns (audio bytes, transcript or None if instant transcription wasn't used)."""
    import asyncio
    body = bytearray()
    ws = None
    finals: list[str] = []
    reader = None
    finalized = asyncio.Event()   # Deepgram has sent the last words
    import settings
    deepgram_key = settings.get("DEEPGRAM_API_KEY")
    if deepgram_key and live:
        enc = "mulaw" if codec == "ulaw" else "linear16"
        url = ("wss://api.deepgram.com/v1/listen?model=nova-3&language=en-US&smart_format=true"
               f"&encoding={enc}&sample_rate=16000&channels=1")
        try:
            ws = await asyncio.wait_for(_ws_connect(url, {"Authorization": f"Token {deepgram_key}"}), 3)
        except Exception as e:
            print(f"instant transcription unavailable, using Whisper: {e!r}", flush=True)

        async def read_results():
            async for msg in ws:
                try:
                    d = json.loads(msg)
                except (TypeError, ValueError):
                    continue
                if d.get("type") == "Results" and d.get("is_final"):
                    t = d["channel"]["alternatives"][0].get("transcript", "")
                    if t:
                        finals.append(t)
                    if d.get("from_finalize"):
                        finalized.set()
        if ws:
            reader = asyncio.create_task(read_results())

    async for chunk in request.stream():
        body += chunk
        if len(body) > MAX_AUDIO_BYTES:
            raise HTTPException(status_code=413, detail="audio too long")
        if ws and chunk:
            try:
                await ws.send(chunk)
            except Exception as e:
                print(f"instant transcription dropped: {e!r}", flush=True)
                ws = None

    transcript = None
    if ws and reader:
        t0 = time.time()
        try:
            # "Finalize" makes Deepgram send the last words at once (~0.3 s); waiting for it to
            # close the stream instead took ~1.5 s.
            await ws.send(json.dumps({"type": "Finalize"}))
            done = asyncio.ensure_future(finalized.wait())
            await asyncio.wait({done, reader}, timeout=4, return_when=asyncio.FIRST_COMPLETED)
            done.cancel()
            if not finalized.is_set():
                if not reader.done():
                    raise TimeoutError("no final words from Deepgram")
                if reader.exception():
                    raise reader.exception()
            transcript = " ".join(finals).strip()
            print(f"instant transcription: {time.time() - t0:.2f}s after upload", flush=True)
        except Exception as e:
            print(f"instant transcription failed, using Whisper: {e!r}", flush=True)
        finally:
            if reader and not reader.done():
                reader.cancel()
            try:
                await ws.send(json.dumps({"type": "CloseStream"}))
                await ws.close()
            except Exception:
                pass
    return bytes(body), transcript


@app.post("/v1/talk")
async def talk(request: Request, authorization: str | None = Header(default=None)):
    check_auth(authorization)
    talker = get_talker()
    # ?raw=1: the pendant streamed plain 16 kHz mono PCM while you talked
    # ?codec=ulaw: away mode (phone hotspot): 8-bit audio both ways, half the data
    codec = "ulaw" if request.query_params.get("codec") == "ulaw" else "pcm"
    live = request.query_params.get("raw") == "1"
    body, transcript = await receive_audio(request, codec, live)
    if not body:
        raise HTTPException(status_code=400, detail="empty audio")
    suffix = (".ulaw" if codec == "ulaw" else ".pcm") if live else ".wav"
    wav_path = AUDIO_DIR / f"in-{uuid.uuid4().hex}{suffix}"
    wav_path.write_bytes(body)

    cancel = threading.Event()
    frames = talker.stream(wav_path, codec, transcript, cancel)

    async def send():
        # If the pendant hangs up (you touched it to interrupt), stop Claude and the voice.
        try:
            while True:
                item = await run_in_threadpool(next, frames, None)
                if item is None:
                    return
                yield item
                if await request.is_disconnected():
                    print("talk: pendant hung up, stopping", flush=True)
                    return
        finally:
            cancel.set()

    return StreamingResponse(send(), media_type="application/octet-stream",
                             headers={"Cache-Control": "no-store", "X-Accel-Buffering": "no"})


# ---------- the phone app ----------
# Everything the iPhone app needs. Same bearer token as the pendant. See docs/APP_SPEC.md.
@app.get("/v1/app/status")
def app_status(authorization: str | None = Header(default=None)):
    check_auth(authorization)
    import events, integrations, push
    fw = {}
    try:
        fw = json.loads((DATA / "firmware" / "firmware.json").read_text())
    except (FileNotFoundError, json.JSONDecodeError):
        pass
    return {"pendant": _pendant_status or None, "latest_firmware": fw.get("build"),
            "connections": integrations.status(), "push": push.enabled(),
            "jobs": [j["title"] for j in events.running_jobs()], "unread": len(events.unread())}


@app.get("/v1/settings")
def get_settings(authorization: str | None = Header(default=None)):
    check_auth(authorization)
    import settings
    return settings.public()


@app.put("/v1/settings")
async def put_settings(request: Request, authorization: str | None = Header(default=None)):
    check_auth(authorization)
    import settings
    try:
        settings.update(await request.json())
    except (KeyError, ValueError) as e:
        raise HTTPException(status_code=400, detail=f"can't change {e}")
    return settings.public()


@app.get("/v1/memory")
def get_memory(authorization: str | None = Header(default=None)):
    check_auth(authorization)
    return {"facts": get_talker().longterm.facts()}


@app.put("/v1/memory")
async def put_memory(request: Request, authorization: str | None = Header(default=None)):
    """Replace the whole list (the app edits, deletes and reorders, then saves)."""
    check_auth(authorization)
    facts = (await request.json()).get("facts")
    if not isinstance(facts, list):
        raise HTTPException(status_code=400, detail="send {\"facts\": [...]}")
    mem = get_talker().longterm
    with mem.lock:
        mem._save([" ".join(str(f).split())[:200] for f in facts if str(f).strip()])
    return {"facts": mem.facts()}


@app.get("/v1/alarms")
def get_alarms(authorization: str | None = Header(default=None)):
    check_auth(authorization)
    import events
    return {"items": events.pending_alarms()}


@app.post("/v1/alarms")
async def add_alarm(request: Request, authorization: str | None = Header(default=None)):
    """{"kind": "timer", "seconds": 600, "label": "Pizza"} or {"kind": "reminder", "when": "2026-12-09T15:30", "label": "..."}"""
    check_auth(authorization)
    import events
    b = await request.json()
    if b.get("kind") == "timer":
        msg = events.set_timer(float(b.get("seconds", 60)), b.get("label", ""))
    else:
        msg = events.set_reminder(b.get("when", ""), b.get("label", ""))
    return {"message": msg, "items": events.pending_alarms()}


@app.delete("/v1/alarms/{alarm_id}")
def delete_alarm(alarm_id: str, authorization: str | None = Header(default=None)):
    check_auth(authorization)
    import events
    events.alarm_done(alarm_id)
    return {"items": events.pending_alarms()}


@app.get("/v1/inbox")
def get_inbox(authorization: str | None = Header(default=None)):
    check_auth(authorization)
    import events
    return {"items": events.all_inbox(), "jobs": [j["title"] for j in events.running_jobs()]}


@app.post("/v1/chat")
async def chat(request: Request, authorization: str | None = Header(default=None)):
    """Typed question from the app: {"text": "..."} -> {"answer": "..."} (same brain as the pendant)."""
    check_auth(authorization)
    text = ((await request.json()).get("text") or "").strip()
    if not text:
        raise HTTPException(status_code=400, detail="text is required")
    answer = await run_in_threadpool(get_talker().ask_text, text)
    return {"answer": answer}


@app.post("/v1/handoff")
async def handoff(request: Request, authorization: str | None = Header(default=None)):
    """Start a background agent job from the app: {"task": "...", "title": "..."}"""
    check_auth(authorization)
    b = await request.json()
    if not (b.get("task") or "").strip():
        raise HTTPException(status_code=400, detail="task is required")
    msg = get_talker().run_tool("hand_off", {"task": b["task"], "title": b.get("title") or "Your task"})
    return {"message": msg}


@app.post("/v1/app/register")
async def app_register(request: Request, authorization: str | None = Header(default=None)):
    """The app's push token: {"token": "<hex>", "sandbox": false, "name": "Michael's iPhone"}"""
    check_auth(authorization)
    import push
    b = await request.json()
    try:
        push.register(b.get("token", ""), bool(b.get("sandbox")), b.get("name", ""))
    except ValueError as e:
        raise HTTPException(status_code=400, detail=str(e))
    return {"ok": True, "push_ready": push.enabled()}


FIRMWARE_DIR = DATA / "firmware"


@app.get("/v1/firmware")
def firmware_info(authorization: str | None = Header(default=None)):
    check_auth(authorization)
    try:
        return json.loads((FIRMWARE_DIR / "firmware.json").read_text())
    except FileNotFoundError:
        return {"build": None}


@app.get("/v1/firmware/pendant.bin")
def firmware_bin(authorization: str | None = Header(default=None)):
    check_auth(authorization)
    path = FIRMWARE_DIR / "pendant.bin"
    if not path.exists():
        raise HTTPException(status_code=404)
    return FileResponse(path, media_type="application/octet-stream")

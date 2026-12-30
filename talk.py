"""Fast voice pipeline for the pendant: Claude API streaming + sentence-by-sentence speech.

POST /v1/talk (WAV body) answers with a stream of small frames, sent as soon as each
piece is ready:
    1 byte type, 3 bytes little-endian length, then the payload
    T  transcript of what you said (UTF-8)
    S  the next sentence of the answer (UTF-8), sent just before its audio
    A  audio: 16 kHz mono 16-bit PCM
    E  error message (UTF-8)
    D  done (empty)
"""

import os
import pathlib
import queue
import re
import threading
import time
from datetime import datetime
from zoneinfo import ZoneInfo

import numpy as np

import events
import settings
import integrations
from memory import Memory

# These can be changed from the phone app (settings.py); read fresh each time.
def model() -> str:
    return settings.get("ANTHROPIC_MODEL", "claude-haiku-5-5")


def owner_location() -> str:
    return settings.get("OWNER_LOCATION", "Jacksonville, North Carolina")


def owner_latlon() -> str:
    return settings.get("OWNER_LATLON", "34.7541,-77.4302")
OWNER_TZ = os.environ.get("OWNER_TZ", "America/New_York")
# Claude thinks before it answers, and the thinking counts toward this limit. At 700 it could use
# it all up and say nothing ("name all 50 states"). VOICE_RULES keeps answers short, not this.
TALK_MAX_TOKENS = int(os.environ.get("TALK_MAX_TOKENS", "4000"))
THINK_LIGHTLY = {"effort": "low"}  # think less, so the answer starts sooner
WEB_SEARCHES_PER_QUESTION = int(os.environ.get("WEB_SEARCHES_PER_QUESTION", "3"))
MEMORY_TURNS = 8  # past question/answer pairs kept for follow-ups
# Premium voice (optional): ElevenLabs. Without a key the free on-server Piper voice is used.
ELEVENLABS_MODEL = os.environ.get("ELEVENLABS_MODEL", "eleven_flash_v2_5")

VOICE_RULES = """You are the voice assistant inside a small wearable pendant. Your replies are
spoken aloud and shown on a small round screen.
- Start with the answer itself in your first sentence. Keep it to one to three short
  sentences unless the user asks for more.
- Plain spoken English only: no markdown, lists, headings, emoji, or URLs.
- Say numbers, times, and units the way a person says them out loud.
- If the request was misheard or unclear, ask one short question.
- Use a tool only when the answer needs fresh or personal information. For weather always
  use get_weather. When the user asks you to remember something, use save_note; check
  read_notes when a question may depend on something they told you before.
- Your built-in knowledge is months out of date. For news, events, schedules, prices, sports,
  openings and closings, anything "this week", "today", "upcoming" or "latest", always use
  web_search first; never answer those from memory.
- Check the date on every result against today's date (given below). Only call something
  upcoming or current if its date is today or later; if the newest thing you found already
  happened, say so and say when. Include the date when you mention an event. If you can't
  find anything current, say that plainly rather than offering an old result.
- Timers and reminders: use set_timer for "in N minutes" style requests and set_reminder for a
  clock time or date (work out the exact local date and time from today's date below). Confirm
  in a few words, like "Ten minutes, starting now." or "I'll remind you at 3 PM."
- Bigger jobs: when the owner asks for something that takes real work (research, comparing
  options, drafting a document, planning, anything that would take more than a quick search),
  or says "hand it off" or "work on this", call hand_off with a complete task description and
  reply only "On it. I'll let you know when it's done." The pendant chimes when it's finished."""

TOOLS = [
    {
        "name": "get_weather",
        "description": "Official National Weather Service forecast (today plus the next few days). "
                       "Defaults to the owner's home area; pass lat,lon for another US place.",
        "input_schema": {"type": "object", "properties": {
            "latlon": {"type": "string", "description": "Optional 'lat,lon', e.g. '35.2271,-80.8431'"}}},
    },
    {
        "name": "save_note",
        "description": "Save something the owner asked you to remember.",
        "input_schema": {"type": "object", "required": ["topic", "note"], "properties": {
            "topic": {"type": "string", "description": "Short topic, e.g. 'shopping', 'work', 'family'"},
            "note": {"type": "string", "description": "The thing to remember, one short sentence"}}},
    },
    {
        "name": "read_notes",
        "description": "Read everything the owner has asked you to remember.",
        "input_schema": {"type": "object", "properties": {}},
    },
    {
        "name": "set_timer",
        "description": "Start a countdown timer on the pendant. It chimes when time is up.",
        "input_schema": {"type": "object", "required": ["seconds"], "properties": {
            "seconds": {"type": "number", "description": "Length in seconds (10 minutes = 600)"},
            "label": {"type": "string", "description": "Short name, e.g. 'Pizza', 'Laundry'"}}},
    },
    {
        "name": "set_reminder",
        "description": "Remind the owner at a specific local date and time. The pendant chimes and shows the text.",
        "input_schema": {"type": "object", "required": ["when", "text"], "properties": {
            "when": {"type": "string", "description": "Local date and time, ISO format, e.g. 2026-12-09T15:30"},
            "text": {"type": "string", "description": "What to remind them of, a few words"}}},
    },
    {
        "name": "list_alarms",
        "description": "List the timers and reminders that are set.",
        "input_schema": {"type": "object", "properties": {}},
    },
    {
        "name": "cancel_alarm",
        "description": "Cancel a timer or reminder by its id or label, or 'all'.",
        "input_schema": {"type": "object", "required": ["which"], "properties": {
            "which": {"type": "string"}}},
    },
    {
        "name": "heads_up_alerts",
        "description": "The alerts the pendant gives by itself: rain on the way, calendar events coming up, "
                       "important new email. Turn one kind (or all) on or off, or leave 'on' out to check "
                       "which are on. Only change them when the owner asks to.",
        "input_schema": {"type": "object", "required": ["kind"], "properties": {
            "kind": {"type": "string", "enum": ["rain", "calendar", "email", "all"]},
            "on": {"type": "boolean"}}},
    },
    {
        "name": "daily_briefing",
        "description": "Everything for a rundown of the owner's day: weather, calendar, unread email, timers "
                       "and reminders, finished background tasks. Use for 'what's my day look like', "
                       "'morning briefing', 'catch me up'.",
        "input_schema": {"type": "object", "properties": {}},
    },
    {
        "name": "hand_off",
        "description": "Hand a bigger task to the full Claude agent, which works in the background "
                       "(web research, reading and writing files) and reports back on the pendant when done. "
                       "Use for anything that takes more than a quick answer.",
        "input_schema": {"type": "object", "required": ["task", "title"], "properties": {
            "task": {"type": "string", "description": "The complete task, with every detail the owner gave"},
            "title": {"type": "string", "description": "Two to four words, e.g. 'Oven prices', 'Weekend plan'"}}},
    },
]


# G.711 mu-law: 8-bit audio, half the data of 16-bit PCM. Used when the pendant is on
# a phone's hotspot (away mode), so answers stream faster and use less cellular data.
_ULAW_BIAS, _ULAW_CLIP = 0x84, 32635


def ulaw_encode(pcm: bytes) -> bytes:
    import numpy as np
    x = np.frombuffer(pcm[: len(pcm) // 2 * 2], dtype=np.int16).astype(np.int32)
    sign = (x < 0).astype(np.int32)
    x = np.minimum(np.abs(x), _ULAW_CLIP) + _ULAW_BIAS
    exp = np.clip(np.floor(np.log2(x)).astype(np.int32) - 7, 0, 7)
    mant = (x >> (exp + 3)) & 0x0F
    return (~((sign << 7) | (exp << 4) | mant) & 0xFF).astype(np.uint8).tobytes()


def ulaw_decode(data: bytes) -> bytes:
    import numpy as np
    u = ~np.frombuffer(data, dtype=np.uint8).astype(np.int32) & 0xFF
    exp, mant = (u >> 4) & 7, u & 0x0F
    x = (((mant << 3) + _ULAW_BIAS) << exp) - _ULAW_BIAS
    return np.where(u & 0x80, -x, x).astype(np.int16).tobytes()


def _frame(kind: str, payload: bytes = b"") -> bytes:
    n = len(payload)
    return kind.encode() + bytes([n & 0xFF, (n >> 8) & 0xFF, (n >> 16) & 0xFF]) + payload


class Talker:
    """One per server. Owns the Claude client, the voice, and the short-term memory."""

    def __init__(self, notes_dir: pathlib.Path, voice_path: str, transcribe, log_exchange):
        import anthropic

        self.client = anthropic.Anthropic()  # reads ANTHROPIC_API_KEY
        self.notes_dir = notes_dir
        self.transcribe = transcribe
        self.log_exchange = log_exchange
        self.voice_path = voice_path
        self._voice = None
        self._voice_lock = threading.Lock()
        self.memory: list[dict] = []
        self.longterm = Memory(notes_dir.parent / "memory.md")
        self.last_used = 0.0
        self.lock = threading.Lock()  # one conversation at a time

    # ---------- speech ----------
    def voice(self):
        with self._voice_lock:
            if self._voice is None:
                from piper_tts import PiperVoice

                self._voice = PiperVoice.load(self.voice_path)
            return self._voice

    def synth(self, text: str) -> bytes:
        """Text -> 16 kHz mono int16 PCM. Premium voice if set up, else Piper."""
        if settings.get("ELEVENLABS_API_KEY"):
            try:
                return self._synth_elevenlabs(text)
            except Exception as e:
                print(f"premium voice failed, using Piper: {e!r}", flush=True)
        return self._synth_piper(text)

    def _synth_elevenlabs(self, text: str) -> bytes:
        import httpx
        if not hasattr(self, "_http"):
            self._http = httpx.Client(timeout=15)   # keeps the connection warm between sentences
        r = self._http.post(
            f"https://api.elevenlabs.io/v1/text-to-speech/{settings.get('ELEVENLABS_VOICE_ID', 'JBFqnCBsd6RMkjVDRZzb')}/stream",
            params={"output_format": "pcm_16000"},
            headers={"xi-api-key": settings.get("ELEVENLABS_API_KEY")},
            json={"text": text, "model_id": ELEVENLABS_MODEL},
        )
        r.raise_for_status()
        return r.content[: len(r.content) // 2 * 2]

    def _synth_piper(self, text: str) -> bytes:
        v = self.voice()
        rate = v.config.sample_rate
        pcm = np.concatenate([c.audio_int16_array for c in v.synthesize(text)] or [np.zeros(0, np.int16)])
        if rate != 16000 and pcm.size:
            x = np.arange(pcm.size) / rate
            xi = np.arange(int(pcm.size * 16000 / rate)) / 16000
            pcm = np.interp(xi, x, pcm.astype(np.float32)).astype(np.int16)
        return pcm.tobytes()

    # ---------- tools ----------
    def run_tool(self, name: str, args: dict) -> str:
        try:
            if name == "get_weather":
                from weather import forecast

                return forecast(args.get("latlon") or owner_latlon())
            if name == "save_note":
                topic = re.sub(r"[^a-z0-9]+", "-", (args.get("topic") or "general").lower()).strip("-") or "general"
                note = " ".join((args.get("note") or "").split())
                self.notes_dir.mkdir(parents=True, exist_ok=True)
                stamp = datetime.now(ZoneInfo(OWNER_TZ)).strftime("%b %-d")
                with (self.notes_dir / f"{topic}.md").open("a") as f:
                    f.write(f"- {note} ({stamp})\n")
                return "Saved."
            if name == "read_notes":
                parts = []
                for f in sorted(self.notes_dir.glob("*.md")):
                    parts.append(f"## {f.stem}\n{f.read_text(errors='replace').strip()}")
                return "\n\n".join(parts) or "No notes saved yet."
            if name == "calendar":
                return integrations.calendar_events(args.get("start_day", ""), args.get("days", 1))
            if name == "email_inbox":
                return integrations.email_inbox(args.get("search", ""), args.get("count", 8), args.get("unread_only", True))
            if name == "quickbooks_report":
                return integrations.quickbooks_report(args.get("report", ""), args.get("start", ""),
                                                      args.get("end", ""), args.get("company", ""))
            if name == "daily_briefing":
                return self.gather_briefing()
            if name == "heads_up_alerts":
                import nudges
                return nudges.set_alerts(args.get("kind", ""), args["on"]) if "on" in args else nudges.status_text()
            if name == "set_timer":
                return events.set_timer(args.get("seconds", 60), args.get("label", ""))
            if name == "set_reminder":
                return events.set_reminder(args.get("when", ""), args.get("text", ""))
            if name == "list_alarms":
                return events.list_alarms()
            if name == "cancel_alarm":
                return events.cancel_alarm(args.get("which", ""))
            if name == "hand_off":
                now = datetime.now(ZoneInfo(OWNER_TZ))
                ctx = (f"Right now it is {now.strftime('%A, %B %-d, %Y, %-I:%M %p')}. The owner is in {owner_location()}. "
                       "Save anything worth keeping as a file in the jobs/ folder.\n" + self.longterm.as_prompt())
                title = (args.get("title") or "Your task").strip()
                events.start_job(args.get("task", ""), title, self.notes_dir.parent, ctx)
                return f"Started '{title}' in the background. Tell the owner you're on it."
        except Exception as e:  # tell Claude, let it recover
            return f"Tool error: {e}"
        return f"Unknown tool {name}"

    def system_prompt(self) -> str:
        now = datetime.now(ZoneInfo(OWNER_TZ))
        p = (VOICE_RULES + f"\n\nRight now it is {now.strftime('%A, %B %-d, %Y, %-I:%M %p')}. "
             f"The owner is in {owner_location()}; assume that location unless they name another.")
        if integrations.qbo_enabled():
            p += "\nConnected QuickBooks companies: " + ", ".join(integrations.qbo_companies()) + "."
        mem = self.longterm.as_prompt()
        return p + ("\n\n" + mem if mem else "")

    def tools(self) -> list:
        """Built-in tools plus whichever of the owner's accounts are connected."""
        t = list(TOOLS)
        if integrations.calendar_enabled():
            t.append({"name": "calendar", "description": "The owner's calendar (read-only). Use for schedule questions: "
                      "'what's on today', 'am I free Thursday', 'when is my next meeting'.",
                      "input_schema": {"type": "object", "properties": {
                          "start_day": {"type": "string", "description": "YYYY-MM-DD, default today"},
                          "days": {"type": "integer", "description": "How many days to cover, default 1"}}}})
        if integrations.email_enabled():
            t.append({"name": "email_inbox", "description": "Read the owner's email inbox (read-only; can't send). "
                      "Summarize briefly: who it's from and what they want.",
                      "input_schema": {"type": "object", "properties": {
                          "search": {"type": "string", "description": "Optional sender or subject words"},
                          "count": {"type": "integer", "description": "How many, default 8"},
                          "unread_only": {"type": "boolean", "description": "Default true"}}}})
        if integrations.qbo_enabled():
            t.append({"name": "quickbooks_report", "description": "Read-only QuickBooks reports for the owner's "
                      "companies: sales, profit, expenses, cash, who owes money. Say amounts in round, spoken terms.",
                      "input_schema": {"type": "object", "required": ["report"], "properties": {
                          "report": {"type": "string", "enum": list(integrations.REPORTS)},
                          "start": {"type": "string", "description": "YYYY-MM-DD, default first of this month"},
                          "end": {"type": "string", "description": "YYYY-MM-DD, default today"},
                          "company": {"type": "string", "description": "Part of the company name, if more than one"}}}})
        return t

    # ---------- the pipeline ----------
    def stream(self, wav_path: pathlib.Path, codec: str = "pcm", transcript: str | None = None,
               cancel: threading.Event | None = None):
        """Generator of frames for one spoken question. codec "ulaw" sends 8-bit speech.
        transcript: already transcribed (instant transcription). cancel: set it when the
        pendant hangs up (you interrupted), and the answer stops right away."""
        out: "queue.Queue[bytes | None]" = queue.Queue()
        cancel = cancel or threading.Event()
        threading.Thread(target=self._work, args=(wav_path, out, codec, transcript, cancel), daemon=True).start()
        while True:
            item = out.get()
            if item is None:
                return
            yield item

    def _work(self, wav_path: pathlib.Path, out: "queue.Queue", codec: str = "pcm",
              transcript: str | None = None, cancel: threading.Event | None = None):
        t0 = time.time()
        cancel = cancel or threading.Event()
        sentences: "queue.Queue[str | None]" = queue.Queue()
        speaker = threading.Thread(target=self._speak_loop, args=(sentences, out, t0, codec, cancel), daemon=True)
        try:
            question = transcript if transcript is not None else self.transcribe(wav_path)
        except Exception as e:
            out.put(_frame("E", f"Couldn't hear that ({e.__class__.__name__}).".encode()))
            out.put(_frame("D")); out.put(None)
            return
        finally:
            wav_path.unlink(missing_ok=True)
        t1 = time.time()
        out.put(_frame("T", question.encode()))
        speaker.start()
        answer = ""
        try:
            if not question:
                answer = "Sorry, I didn't catch that."
                sentences.put(answer)
            else:
                with self.lock:
                    answer = self._ask(question, sentences, cancel)
                self.log_exchange(question, answer)
                self.longterm.learn_async(question, answer)
        except Exception as e:
            print(f"talk error: {e!r}", flush=True)
            msg = "I couldn't reach Claude." if "auth" not in repr(e).lower() else "The Claude API key isn't working."
            out.put(_frame("E", msg.encode()))
        finally:
            sentences.put(None)
            speaker.join()
            out.put(_frame("D"))
            out.put(None)
            print(f"talk timing: transcribe {t1 - t0:.1f}s, total {time.time() - t0:.1f}s, "
                  f"model {model()}" + (" (interrupted)" if cancel.is_set() else ""), flush=True)

    def _ask(self, question: str, sentences: "queue.Queue", cancel: threading.Event | None = None) -> str:
        cancel = cancel or threading.Event()
        if time.time() - self.last_used > 30 * 60:
            self.memory = []  # a new conversation after 30 quiet minutes
        self.last_used = time.time()
        messages = list(self.memory) + [{"role": "user", "content": question}]
        tools = self.tools() + [{
            "type": "web_search_20250305", "name": "web_search", "max_uses": WEB_SEARCHES_PER_QUESTION,
            "user_location": {"type": "approximate", "city": owner_location().partition(", ")[0],
                              "region": owner_location().partition(", ")[2],
                              "country": "US", "timezone": OWNER_TZ},
        }]
        spoken = []
        buf = ""
        for _ in range(6):  # tool rounds
            with self.client.messages.stream(model=model(), max_tokens=TALK_MAX_TOKENS, output_config=THINK_LIGHTLY,
                                             system=self.system_prompt(), messages=messages, tools=tools) as st:
                for delta in st.text_stream:
                    if cancel.is_set():   # you interrupted: stop generating
                        break
                    buf += delta
                    while True:  # hand off each finished sentence right away
                        m = re.search(r"[.!?](?=\s)", buf)
                        if not m or m.end() < 12:
                            # start talking sooner: the very first piece may break at a comma
                            if not spoken and len(buf) >= 60 and (c := buf.rfind(", ", 25)) > 0:
                                s, buf = buf[:c + 1].strip(), buf[c + 1:].lstrip()
                                spoken.append(s); sentences.put(s)
                                continue
                            break
                        s, buf = buf[:m.end()].strip(), buf[m.end():].lstrip()
                        spoken.append(s); sentences.put(s)
                if cancel.is_set():
                    break   # leaving the block closes the stream, so Claude stops too
                msg = st.get_final_message()
            if buf.strip():  # speak what was said before a tool runs ("Let me check...")
                spoken.append(buf.strip()); sentences.put(buf.strip())
                buf = ""
            if cancel.is_set():
                break
            if msg.stop_reason in ("tool_use", "pause_turn"):
                messages.append({"role": "assistant", "content": msg.content})
                if msg.stop_reason == "tool_use":
                    results = [{"type": "tool_result", "tool_use_id": b.id, "content": self.run_tool(b.name, b.input)}
                               for b in msg.content if b.type == "tool_use"]
                    if results:
                        messages.append({"role": "user", "content": results})
                continue
            break
        if buf.strip():
            spoken.append(buf.strip()); sentences.put(buf.strip())
        answer = " ".join(spoken) or "I don't have an answer for that."
        if not spoken:
            if not cancel.is_set():
                print(f"talk: empty answer (stop reason {msg.stop_reason}, {msg.usage.output_tokens} tokens)", flush=True)
            sentences.put(answer)
        self.memory += [{"role": "user", "content": question}, {"role": "assistant", "content": answer}]
        self.memory = self.memory[-2 * MEMORY_TURNS:]
        return answer

    def _speak_loop(self, sentences: "queue.Queue", out: "queue.Queue", t0: float, codec: str = "pcm",
                    cancel: threading.Event | None = None):
        first = True
        while True:
            s = sentences.get()
            if s is None:
                return
            if cancel is not None and cancel.is_set():
                continue   # drain without speaking
            clean = re.sub(r"[*_#`>\[\]]", "", s)
            out.put(_frame("S", s.encode()))
            try:
                pcm = self.synth(clean)
            except Exception as e:
                print(f"speech error: {e!r}", flush=True)
                continue
            if first:
                print(f"talk timing: first audio after {time.time() - t0:.1f}s", flush=True)
                first = False
            if codec == "ulaw":
                pcm = ulaw_encode(pcm)
            for i in range(0, len(pcm), 8192):
                out.put(_frame("A", pcm[i:i + 8192]))

    def speak_stream(self, title: str, text: str, codec: str = "pcm"):
        """Frames for reading out a finished job: T = its title, then S/A per sentence."""
        out: "queue.Queue[bytes | None]" = queue.Queue()
        sentences: "queue.Queue[str | None]" = queue.Queue()

        def work():
            out.put(_frame("T", title.encode()))
            for s in re.split(r"(?<=[.!?])\s+", text.strip()):
                if s.strip():
                    sentences.put(s.strip())
            sentences.put(None)
            self._speak_loop(sentences, out, time.time(), codec)
            out.put(_frame("D"))
            out.put(None)

        threading.Thread(target=work, daemon=True).start()
        while (item := out.get()) is not None:
            yield item

    # ---------- typed chat (phone app) ----------
    def ask_text(self, question: str) -> str:
        """Same brain and memory as the pendant, answered as text for the phone app."""
        sentences: "queue.Queue[str | None]" = queue.Queue()
        with self.lock:
            answer = self._ask(question, sentences)
        self.log_exchange(question, answer)
        self.longterm.learn_async(question, answer)
        return answer

    # ---------- the morning briefing ----------
    def gather_briefing(self) -> str:
        """Collect what the briefing talks about (each part is skipped if it isn't connected)."""
        from weather import forecast
        now = datetime.now(ZoneInfo(OWNER_TZ))
        parts = [f"Today is {now.strftime('%A, %B %-d')}, {now.strftime('%-I:%M %p')}."]
        for label, fn in [
            ("WEATHER", lambda: forecast(owner_latlon(), periods=3)),
            ("CALENDAR TODAY", lambda: integrations.calendar_events("", 1) if integrations.calendar_enabled() else None),
            ("UNREAD EMAIL", lambda: integrations.email_inbox(count=12) if integrations.email_enabled() else None),
            ("TIMERS AND REMINDERS", lambda: events.list_alarms()),
            ("FINISHED OVERNIGHT", lambda: ", ".join(events.finished_titles(time.time() - 16 * 3600)) or None),
        ]:
            try:
                v = fn()
                if v:
                    parts.append(f"{label}:\n{v}")
            except Exception as e:
                parts.append(f"{label}: unavailable ({e.__class__.__name__})")
        return "\n\n".join(parts)

    def briefing_text(self) -> str:
        data = self.gather_briefing()
        msg = self.client.messages.create(
            model=model(), max_tokens=TALK_MAX_TOKENS, output_config=THINK_LIGHTLY, system=self.system_prompt(),
            messages=[{"role": "user", "content":
                "Give me my morning briefing, spoken, about 45 seconds. Open with a short good morning and "
                "today's weather in one or two sentences (high, low, rain chances). Then today's calendar, "
                "then only the emails that look important or need a reply (who and what, skip newsletters "
                "and promotions), then reminders and anything that finished overnight. Skip any section "
                "with nothing in it, don't mention what isn't connected, and end there.\n\n" + data}])
        text = "".join(b.text for b in msg.content if b.type == "text").strip()
        self.log_exchange("Morning briefing", text)
        return text

    def reset(self):
        self.memory = []

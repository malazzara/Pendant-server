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

ANTHROPIC_MODEL = os.environ.get("ANTHROPIC_MODEL", "claude-haiku-5-5")
OWNER_LOCATION = os.environ.get("OWNER_LOCATION", "Jacksonville, North Carolina")
OWNER_CITY, _, OWNER_REGION = OWNER_LOCATION.partition(", ")
OWNER_LATLON = os.environ.get("OWNER_LATLON", "34.7541,-77.4302")
OWNER_TZ = os.environ.get("OWNER_TZ", "America/New_York")
TALK_MAX_TOKENS = int(os.environ.get("TALK_MAX_TOKENS", "700"))
WEB_SEARCHES_PER_QUESTION = int(os.environ.get("WEB_SEARCHES_PER_QUESTION", "3"))
MEMORY_TURNS = 8  # past question/answer pairs kept for follow-ups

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
  find anything current, say that plainly rather than offering an old result."""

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
        """Text -> 16 kHz mono int16 PCM."""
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

                return forecast(args.get("latlon") or OWNER_LATLON)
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
        except Exception as e:  # tell Claude, let it recover
            return f"Tool error: {e}"
        return f"Unknown tool {name}"

    def system_prompt(self) -> str:
        now = datetime.now(ZoneInfo(OWNER_TZ))
        return (VOICE_RULES + f"\n\nRight now it is {now.strftime('%A, %B %-d, %Y, %-I:%M %p')}. "
                f"The owner is in {OWNER_LOCATION}; assume that location unless they name another.")

    # ---------- the pipeline ----------
    def stream(self, wav_path: pathlib.Path, codec: str = "pcm"):
        """Generator of frames for one spoken question. codec "ulaw" sends 8-bit speech."""
        out: "queue.Queue[bytes | None]" = queue.Queue()
        threading.Thread(target=self._work, args=(wav_path, out, codec), daemon=True).start()
        while True:
            item = out.get()
            if item is None:
                return
            yield item

    def _work(self, wav_path: pathlib.Path, out: "queue.Queue", codec: str = "pcm"):
        t0 = time.time()
        sentences: "queue.Queue[str | None]" = queue.Queue()
        speaker = threading.Thread(target=self._speak_loop, args=(sentences, out, t0, codec), daemon=True)
        try:
            question = self.transcribe(wav_path)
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
                    answer = self._ask(question, sentences)
                self.log_exchange(question, answer)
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
                  f"model {ANTHROPIC_MODEL}", flush=True)

    def _ask(self, question: str, sentences: "queue.Queue") -> str:
        if time.time() - self.last_used > 30 * 60:
            self.memory = []  # a new conversation after 30 quiet minutes
        self.last_used = time.time()
        messages = list(self.memory) + [{"role": "user", "content": question}]
        tools = TOOLS + [{
            "type": "web_search_20250305", "name": "web_search", "max_uses": WEB_SEARCHES_PER_QUESTION,
            "user_location": {"type": "approximate", "city": OWNER_CITY, "region": OWNER_REGION,
                              "country": "US", "timezone": OWNER_TZ},
        }]
        spoken = []
        buf = ""
        for _ in range(6):  # tool rounds
            with self.client.messages.stream(model=ANTHROPIC_MODEL, max_tokens=TALK_MAX_TOKENS,
                                             system=self.system_prompt(), messages=messages, tools=tools) as st:
                for delta in st.text_stream:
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
                msg = st.get_final_message()
            if buf.strip():  # speak what was said before a tool runs ("Let me check...")
                spoken.append(buf.strip()); sentences.put(buf.strip())
                buf = ""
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
            sentences.put(answer)
        self.memory += [{"role": "user", "content": question}, {"role": "assistant", "content": answer}]
        self.memory = self.memory[-2 * MEMORY_TURNS:]
        return answer

    def _speak_loop(self, sentences: "queue.Queue", out: "queue.Queue", t0: float, codec: str = "pcm"):
        first = True
        while True:
            s = sentences.get()
            if s is None:
                return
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

    def reset(self):
        self.memory = []

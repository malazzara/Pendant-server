"""Timers, reminders, and background agent jobs for the pendant.

Alarms live on the server (alarms.json) and are copied to the pendant, which rings them
by its own clock, so a timer still goes off if the connection drops.
Background jobs ("hand it off"): the full Claude Code agent works on a task on your Claude
plan; when it finishes, the result lands in the inbox and the pendant chimes.
"""

import json
import os
import pathlib
import subprocess
import threading
import time
import uuid
from datetime import datetime
from zoneinfo import ZoneInfo

DATA = pathlib.Path(os.environ.get("PENDANT_DATA", "/var/lib/pendant"))
ALARMS_FILE = DATA / "alarms.json"
INBOX_FILE = DATA / "inbox.json"
JOBS_DIR = DATA / "jobs"
OWNER_TZ = os.environ.get("OWNER_TZ", "America/New_York")
JOB_TIMEOUT = int(os.environ.get("JOB_TIMEOUT_MIN", "20")) * 60
JOB_MODEL = os.environ.get("JOB_MODEL", "sonnet")
JOB_TOOLS = os.environ.get(
    "JOB_ALLOWED_TOOLS",
    "WebSearch,WebFetch,Read,Write,Edit,Glob,Grep,Bash(python3 tools/weather.py:*)",
)

_lock = threading.Lock()
_running: dict[str, dict] = {}


def _load(path: pathlib.Path) -> list:
    try:
        return json.loads(path.read_text())
    except (FileNotFoundError, json.JSONDecodeError):
        return []


def _save(path: pathlib.Path, items: list) -> None:
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(items))
    tmp.replace(path)


def _short_id() -> str:
    return uuid.uuid4().hex[:8]


def _say_time(ts: float) -> str:
    dt = datetime.fromtimestamp(ts, ZoneInfo(OWNER_TZ))
    now = datetime.now(ZoneInfo(OWNER_TZ))
    day = "today" if dt.date() == now.date() else dt.strftime("%A, %B %-d")
    return f"{dt.strftime('%-I:%M %p')} {day}"


# ---------- alarms ----------
def add_alarm(at: float, label: str, kind: str) -> dict:
    item = {"id": _short_id(), "at": int(at), "label": label.strip()[:80] or kind.capitalize(), "kind": kind}
    with _lock:
        items = _load(ALARMS_FILE)
        items.append(item)
        items.sort(key=lambda a: a["at"])
        _save(ALARMS_FILE, items)
    return item


def set_timer(seconds: float, label: str = "") -> str:
    seconds = max(5, min(float(seconds), 24 * 3600))
    item = add_alarm(time.time() + seconds, label or "Timer", "timer")
    return f"Timer set (id {item['id']}), goes off at {_say_time(item['at'])}."


def set_reminder(when: str, text: str) -> str:
    """when: local date-time like 2026-12-09T15:30."""
    dt = datetime.fromisoformat(when.strip())
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=ZoneInfo(OWNER_TZ))
    if dt.timestamp() < time.time() - 60:
        return f"That time ({_say_time(dt.timestamp())}) has already passed. Ask the owner for a future time."
    item = add_alarm(dt.timestamp(), text, "reminder")
    return f"Reminder set (id {item['id']}) for {_say_time(item['at'])}."


def list_alarms() -> str:
    items = _load(ALARMS_FILE)
    if not items:
        return "No timers or reminders are set."
    now = time.time()
    lines = []
    for a in items:
        left = int(a["at"] - now)
        when = f"in {left // 60} min {left % 60} s" if 0 < left < 3600 else _say_time(a["at"])
        lines.append(f"- {a['kind']} '{a['label']}' (id {a['id']}): {when}")
    return "\n".join(lines)


def cancel_alarm(which: str) -> str:
    which = (which or "").strip().lower()
    with _lock:
        items = _load(ALARMS_FILE)
        keep = [a for a in items if which not in (a["id"], a["label"].lower()) and which != "all"]
        if len(keep) == len(items):
            keep = [a for a in items if which not in a["label"].lower()]
        removed = len(items) - len(keep)
        _save(ALARMS_FILE, keep)
    return f"Cancelled {removed}." if removed else "Nothing matched; nothing was cancelled."


def alarm_done(alarm_id: str) -> None:
    with _lock:
        _save(ALARMS_FILE, [a for a in _load(ALARMS_FILE) if a["id"] != alarm_id])


def pending_alarms() -> list:
    cutoff = time.time() - 6 * 3600   # forget alarms that rang (unseen) hours ago
    return [a for a in _load(ALARMS_FILE) if a["at"] > cutoff]


# ---------- inbox ----------
def add_inbox(title: str, text: str, kind: str = "job", expires: float = 0) -> dict:
    """expires: when a nudge stops being news (a pendant that was off won't chime for it then)."""
    item = {"id": _short_id(), "title": title.strip()[:60], "text": text.strip(), "t": int(time.time()),
            "read": False, "kind": kind}
    if expires:
        item["expires"] = int(expires)
    with _lock:
        items = _load(INBOX_FILE)
        if kind == "briefing":   # only the newest briefing matters
            items = [i for i in items if i.get("kind") != "briefing" or i.get("read")]
        if kind == "nudge":   # they add up: keep a day's worth, so they never push out results
            items = [i for i in items if i.get("kind") != "nudge" or i["t"] > time.time() - 86400]
        items.append(item)
        _save(INBOX_FILE, items[-50:])
    try:   # tell the phone app too
        import push
        if kind == "briefing":
            push.send("Good morning", "Your briefing is ready on the pendant.", {"inbox": item["id"]})
        elif kind == "nudge":
            push.send(item["title"], item["text"], {"inbox": item["id"]})
        else:
            push.send(f"Done: {item['title']}", item["text"], {"inbox": item["id"], "title": item["title"]},
                      category="RESULT")
    except Exception as e:
        print(f"push: {e!r}", flush=True)
    return item


def _expired(item: dict) -> bool:
    return 0 < item.get("expires", 0) < time.time()


def all_inbox() -> list:
    return [{**i, "read": i.get("read") or _expired(i)} for i in reversed(_load(INBOX_FILE))]


def mark_read(item_id: str) -> None:
    with _lock:
        items = _load(INBOX_FILE)
        for it in items:
            if it["id"] == item_id:
                it["read"] = True
        _save(INBOX_FILE, items)


def unread() -> list:
    return [i for i in _load(INBOX_FILE) if not i.get("read") and not _expired(i)]


def get_inbox_item(item_id: str) -> dict | None:
    return next((i for i in _load(INBOX_FILE) if i["id"] == item_id), None)


def finished_titles(since: float) -> list[str]:
    return [i["title"] for i in _load(INBOX_FILE) if i.get("kind", "job") == "job" and i["t"] >= since]


# ---------- timers on the phone too ----------
# The pendant rings alarms by its own clock; this also sends the phone a notification
# (with Snooze buttons) when one comes due.
_pushed_alarms: set[str] = set()


def alarm_pusher() -> None:
    while True:
        try:
            now = time.time()
            for a in _load(ALARMS_FILE):
                if a["id"] in _pushed_alarms or not (now - 120 < a["at"] <= now):
                    continue
                _pushed_alarms.add(a["id"])
                import push
                timer = a.get("kind") == "timer"
                push.send("Time's up" if timer else "Reminder", a["label"],
                          {"alarm": a["id"], "label": a["label"]}, category="TIMER")
        except Exception as e:
            print(f"alarm pusher: {e!r}", flush=True)
        time.sleep(2)


# ---------- find my pendant ----------
# The app asks; the pendant picks it up at its next check-in (within about a minute) and chimes.
_find_requested = 0.0


def request_find() -> None:
    global _find_requested
    _find_requested = time.time()


def take_find() -> bool:
    """True once per request, if it was asked for in the last 5 minutes."""
    global _find_requested
    wanted = time.time() - _find_requested < 300
    _find_requested = 0.0
    return wanted


# ---------- the morning briefing ----------
# At BRIEFING_TIME (24-hour local, e.g. 07:00; "off" to disable) a "Good morning" item lands
# in the inbox. The pendant chimes once; tap it and the briefing is written right then.
BRIEFING_FILE = DATA / "briefing.json"


def briefing_time() -> tuple[int, int] | None:
    import settings
    t = settings.get("BRIEFING_TIME", "07:00").lower()
    if t in ("", "off", "none", "no"):
        return None
    h, _, m = t.partition(":")
    return int(h), int(m or 0)


def briefing_scheduler() -> None:
    while True:
        try:
            bt = briefing_time()
            now = datetime.now(ZoneInfo(OWNER_TZ))
            if bt:
                due = now.replace(hour=bt[0], minute=bt[1], second=0, microsecond=0)
                try:
                    last = json.loads(BRIEFING_FILE.read_text()).get("day")
                except (FileNotFoundError, json.JSONDecodeError):
                    last = None
                today = now.date().isoformat()
                if last != today and due <= now < due.replace(hour=min(23, bt[0] + 3)):
                    BRIEFING_FILE.write_text(json.dumps({"day": today}))
                    add_inbox("Good morning", "Tap to hear your briefing.", kind="briefing")
                    print("briefing: ready", flush=True)
        except Exception as e:
            print(f"briefing scheduler: {e!r}", flush=True)
        time.sleep(30)


# ---------- background jobs (the full Claude Code agent, on your Claude plan) ----------
JOB_STYLE = """You are working in the background on a task the owner handed off from their voice
pendant. Do the task fully and carefully, using your tools. You can't ask questions: make
sensible assumptions and state them.
Your final message is read aloud on a tiny speaker and shown on a small round screen:
- Open with the answer or outcome in two or three spoken sentences.
- Then give the key details in short plain sentences. No markdown, tables, lists, emoji or URLs.
- Keep the whole thing under about 150 words. If you made a file, say its name.
"""


def start_job(task: str, title: str, workspace: pathlib.Path, context: str) -> str:
    job_id = _short_id()
    _running[job_id] = {"title": title, "started": time.time()}
    threading.Thread(target=_run_job, args=(job_id, task, title, workspace, context), daemon=True).start()
    return job_id


def running_jobs() -> list:
    return [{"id": k, **v} for k, v in _running.items()]


def _run_job(job_id: str, task: str, title: str, workspace: pathlib.Path, context: str) -> None:
    JOBS_DIR.mkdir(parents=True, exist_ok=True)
    log = JOBS_DIR / f"{job_id}.json"
    args = [os.environ.get("CLAUDE_BIN", "claude"), "-p", task, "--output-format", "json",
            "--append-system-prompt", JOB_STYLE + "\n" + context,
            "--allowedTools", JOB_TOOLS]
    if JOB_MODEL:
        args += ["--model", JOB_MODEL]
    env = dict(os.environ)
    env.pop("ANTHROPIC_API_KEY", None)   # jobs run on the Claude plan, not the API key
    t0 = time.time()
    try:
        proc = subprocess.run(args, cwd=workspace, capture_output=True, text=True, timeout=JOB_TIMEOUT, env=env)
        result = json.loads(proc.stdout)
        text = (result.get("result") or "").strip()
        if result.get("is_error") or not text:
            raise RuntimeError(text or proc.stderr[-300:] or "no output")
        add_inbox(title, text)
    except subprocess.TimeoutExpired:
        add_inbox(title, f"I stopped working on {title} after {JOB_TIMEOUT // 60} minutes without finishing.")
    except Exception as e:
        print(f"job {job_id} failed: {e!r}", flush=True)
        add_inbox(title, f"Sorry, the background task for {title} didn't finish. Something went wrong on the server.")
    finally:
        _running.pop(job_id, None)
        log.write_text(json.dumps({"task": task, "title": title, "seconds": round(time.time() - t0)}))
        print(f"job {job_id} '{title}' done in {time.time() - t0:.0f}s", flush=True)

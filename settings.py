"""Settings the phone app can change, stored in /var/lib/pendant/settings.json.

A value saved here wins over the same name in /etc/pendant/pendant.env, so the app (and
pendant-connect) can change things without root. Changes apply right away: readers call
get() each time and the file is re-read when it changes.

Secrets (keys, passwords) are never sent back to the app, only whether they're set.
"""

import json
import os
import pathlib
import threading

DATA = pathlib.Path(os.environ.get("PENDANT_DATA", "/var/lib/pendant"))
FILE = DATA / "settings.json"

# What the app may read and change. kind: "text", "secret", "time", "choice:<a>|<b>"
EDITABLE = {
    "CALENDAR_ICS_URLS": "secret",       # private calendar links act like passwords
    "EMAIL_ADDRESS": "text",
    "EMAIL_APP_PASSWORD": "secret",
    "EMAIL_IMAP_HOST": "text",
    "ELEVENLABS_API_KEY": "secret",
    "ELEVENLABS_VOICE_ID": "text",
    "DEEPGRAM_API_KEY": "secret",
    "BRIEFING_TIME": "time",
    "RAIN_ALERTS": "choice:on|off",      # heads-up nudges (nudges.py)
    "CALENDAR_ALERTS": "choice:on|off",
    "EMAIL_ALERTS": "choice:on|off",
    "ANTHROPIC_MODEL": "choice:claude-haiku-5-5|claude-sonnet-5-5",
    "OWNER_LOCATION": "text",
    "OWNER_LATLON": "text",
    "APNS_KEY_ID": "text",               # push notifications to the phone app (see push.py)
    "APNS_TEAM_ID": "text",
    "APNS_BUNDLE_ID": "text",
}

# What the app shows for a choice nobody has made yet
DEFAULTS = {"RAIN_ALERTS": "on", "CALENDAR_ALERTS": "on", "EMAIL_ALERTS": "on"}

_lock = threading.Lock()
_cache: dict = {}
_mtime = -1.0


def _load() -> dict:
    global _cache, _mtime
    try:
        m = FILE.stat().st_mtime
    except FileNotFoundError:
        _cache, _mtime = {}, -1.0
        return _cache
    if m != _mtime:
        try:
            _cache = json.loads(FILE.read_text())
        except (json.JSONDecodeError, OSError):
            _cache = {}
        _mtime = m
    return _cache


def get(name: str, default: str = "") -> str:
    with _lock:
        v = _load().get(name)
    if v is None:
        v = os.environ.get(name, default)
    return str(v).strip()


def update(changes: dict) -> None:
    """Save changes from the app. An empty string clears a value (falls back to pendant.env)."""
    bad = [k for k in changes if k not in EDITABLE]
    if bad:
        raise KeyError(", ".join(bad))
    with _lock:
        cur = dict(_load())
        for k, v in changes.items():
            v = "" if v is None else str(v).strip()
            if EDITABLE[k] == "time" and v and v != "off":
                h, _, m = v.partition(":")
                if not (h.isdigit() and m.isdigit() and int(h) < 24 and int(m) < 60):
                    raise ValueError(f"{k}: use a time like 07:00, or off")
            if v:
                cur[k] = v
            else:
                cur.pop(k, None)
        tmp = FILE.with_suffix(".tmp")
        tmp.write_text(json.dumps(cur, indent=1))
        tmp.chmod(0o600)
        tmp.replace(FILE)


def public() -> dict:
    """What the app sees: plain values, and only set/not-set for secrets."""
    out = {}
    for k, kind in EDITABLE.items():
        v = get(k, DEFAULTS.get(k, ""))
        out[k] = {"kind": kind, "set": bool(v), "value": None if kind == "secret" else v}
    return out

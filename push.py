"""Push notifications to the phone app (Apple Push Notification service).

Setup (once): in your Apple Developer account, Keys > "+" > enable Apple Push Notifications
service > download AuthKey_XXXXXXXXXX.p8. Copy it to the server and run
`sudo pendant-connect app`, which asks for the Key ID, Team ID and the app's bundle ID.

The app registers its device token at POST /v1/app/register. TestFlight and App Store
builds use Apple's production push service; builds run straight from Xcode use the
sandbox, so the app says which one it is when it registers.
"""

import json
import os
import pathlib
import threading
import time

import settings

DATA = pathlib.Path(os.environ.get("PENDANT_DATA", "/var/lib/pendant"))
TOKENS_FILE = DATA / "push_tokens.json"
_lock = threading.Lock()
_jwt: tuple[float, str] = (0.0, "")
_client = None


def _tokens() -> list[dict]:
    try:
        return json.loads(TOKENS_FILE.read_text())
    except (FileNotFoundError, json.JSONDecodeError):
        return []


def register(token: str, sandbox: bool, name: str = "") -> None:
    token = "".join(c for c in token if c in "0123456789abcdefABCDEF")
    if len(token) < 32:
        raise ValueError("bad device token")
    with _lock:
        items = [t for t in _tokens() if t["token"] != token]
        items.append({"token": token, "sandbox": bool(sandbox), "name": name[:40], "t": int(time.time())})
        TOKENS_FILE.write_text(json.dumps(items[-10:]))


def enabled() -> bool:
    return bool(settings.get("APNS_KEY_ID") and settings.get("APNS_TEAM_ID") and settings.get("APNS_BUNDLE_ID")
                and pathlib.Path(settings.get("APNS_KEY_FILE", str(DATA / "apns.p8"))).exists())


def _auth() -> str:
    global _jwt
    if time.time() - _jwt[0] < 45 * 60:
        return _jwt[1]
    import jwt   # PyJWT
    key = pathlib.Path(settings.get("APNS_KEY_FILE", str(DATA / "apns.p8"))).read_text()
    tok = jwt.encode({"iss": settings.get("APNS_TEAM_ID"), "iat": int(time.time())}, key,
                     algorithm="ES256", headers={"kid": settings.get("APNS_KEY_ID")})
    _jwt = (time.time(), tok)
    return tok


def send(title: str, body: str, data: dict | None = None, category: str = "") -> None:
    """Notify every registered phone. Quietly does nothing if push isn't set up.
    category: TIMER or RESULT; the app shows buttons for it (Snooze, Follow up...)."""
    if not enabled():
        return
    threading.Thread(target=_send, args=(title, body, data or {}, category), daemon=True).start()


def _send(title: str, body: str, data: dict, category: str = "") -> None:
    global _client
    try:
        import httpx
        if _client is None:
            _client = httpx.Client(http2=True, timeout=15)
        aps = {"alert": {"title": title, "body": body[:240]}, "sound": "default"}
        if category:
            aps["category"] = category
        payload = {"aps": aps, **data}
        dead = []
        for t in _tokens():
            host = "api.sandbox.push.apple.com" if t["sandbox"] else "api.push.apple.com"
            r = _client.post(f"https://{host}/3/device/{t['token']}", json=payload, headers={
                "authorization": f"bearer {_auth()}", "apns-topic": settings.get("APNS_BUNDLE_ID"),
                "apns-push-type": "alert", "apns-priority": "10"})
            if r.status_code == 410 or (r.status_code == 400 and "BadDeviceToken" in r.text):
                dead.append(t["token"])
            elif r.status_code != 200:
                print(f"push: {r.status_code} {r.text[:200]}", flush=True)
        if dead:
            with _lock:
                TOKENS_FILE.write_text(json.dumps([t for t in _tokens() if t["token"] not in dead]))
    except Exception as e:
        print(f"push failed: {e!r}", flush=True)

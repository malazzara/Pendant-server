"""Your accounts, for the pendant: calendar, email, QuickBooks.

Every key lives in /etc/pendant/pendant.env (set with `sudo pendant-connect`), never in
this repo. Each integration switches itself on once its settings are there.

  Calendar   CALENDAR_ICS_URLS   one or more private iCal links, comma-separated
                                 (Google Calendar: Settings > your calendar >
                                 "Secret address in iCal format"). Read-only.
  Email      EMAIL_IMAP_HOST, EMAIL_ADDRESS, EMAIL_APP_PASSWORD (a Gmail app password).
             Read-only: the pendant can read your inbox, never send or delete.
  QuickBooks QBO_CLIENT_ID, QBO_CLIENT_SECRET from your own Intuit developer app; then
             each company is linked once in a browser (pendant-connect prints the link).
             Read-only reports.
"""

import email
import email.header
import email.utils
import imaplib
import json
import os
import pathlib
import secrets
import threading
import time
import urllib.parse
from datetime import date, datetime, timedelta
from zoneinfo import ZoneInfo

import httpx

DATA = pathlib.Path(os.environ.get("PENDANT_DATA", "/var/lib/pendant"))
OWNER_TZ = os.environ.get("OWNER_TZ", "America/New_York")
TZ = ZoneInfo(OWNER_TZ)


def _env(name: str) -> str:
    import settings   # app-editable settings win over pendant.env
    return settings.get(name)


# ---------------- calendar (private iCal links) ----------------
_cal_cache: dict[str, tuple[float, bytes]] = {}


def calendar_enabled() -> bool:
    return bool(_env("CALENDAR_ICS_URLS"))


def _ics(url: str) -> bytes:
    hit = _cal_cache.get(url)
    if hit and time.time() - hit[0] < 300:
        return hit[1]
    r = httpx.get(url, timeout=15, follow_redirects=True)
    r.raise_for_status()
    _cal_cache[url] = (time.time(), r.content)
    return r.content


def calendar_events(start_day: str = "", days: int = 1) -> str:
    """Events from start_day (YYYY-MM-DD, default today) for `days` days."""
    import icalendar
    import recurring_ical_events

    days = max(1, min(int(days or 1), 31))
    first = date.fromisoformat(start_day) if start_day else datetime.now(TZ).date()
    start = datetime.combine(first, datetime.min.time(), TZ)
    end = start + timedelta(days=days)
    found = []
    for url in [u.strip() for u in _env("CALENDAR_ICS_URLS").split(",") if u.strip()]:
        cal = icalendar.Calendar.from_ical(_ics(url))
        for ev in recurring_ical_events.of(cal).between(start, end):
            s = ev.get("DTSTART").dt
            all_day = not isinstance(s, datetime)
            when = datetime.combine(s, datetime.min.time(), TZ) if all_day else s.astimezone(TZ)
            loc = str(ev.get("LOCATION") or "").strip()
            found.append((when, all_day, str(ev.get("SUMMARY") or "(no title)"), loc))
    if not found:
        return f"Nothing on the calendar from {first:%A %B %-d} for {days} day(s)."
    found.sort(key=lambda x: x[0])
    lines = []
    for when, all_day, title, loc in found:
        t = "all day" if all_day else when.strftime("%-I:%M %p")
        lines.append(f"- {when:%a %b %-d}, {t}: {title}" + (f" ({loc})" if loc else ""))
    return "\n".join(lines)


_cal_parsed: dict[str, tuple[str, float, list]] = {}   # link: (what it held, good until, events)


def upcoming_events(now: float, ahead: float) -> list[dict]:
    """Events with a time that start in the next `ahead` seconds: {"title", "start", "location"}.
    Working through a big calendar takes a while, so that's only redone when it changed."""
    import hashlib
    import re
    import icalendar
    import recurring_ical_events

    me = _env("EMAIL_ADDRESS").lower()
    out = {}
    for url in [u.strip() for u in _env("CALENDAR_ICS_URLS").split(",") if u.strip()]:
        raw = _ics(url)
        # Google stamps every download with the time (DTSTAMP): not a change
        held = hashlib.sha256(re.sub(rb"(?m)^DTSTAMP[^\n]*\n", b"", raw)).hexdigest()
        was = _cal_parsed.get(url)
        if not was or was[0] != held or now + ahead > was[1]:
            start = datetime.fromtimestamp(now, TZ)
            end = start + timedelta(hours=12)
            found = []
            for ev in recurring_ical_events.of(icalendar.Calendar.from_ical(raw)).between(start, end):
                s = ev.get("DTSTART").dt
                if not isinstance(s, datetime) or str(ev.get("STATUS") or "").upper() == "CANCELLED":
                    continue
                people = ev.get("ATTENDEE") or []
                if me and any(str(a).lower() == f"mailto:{me}" and a.params.get("PARTSTAT", "").upper() == "DECLINED"
                              for a in (people if isinstance(people, list) else [people])):
                    continue
                s = s if s.tzinfo else s.replace(tzinfo=TZ)
                found.append({"title": " ".join(str(ev.get("SUMMARY") or "Something").split()),
                              "start": s.timestamp(), "location": str(ev.get("LOCATION") or "").strip()})
            was = _cal_parsed[url] = (held, end.timestamp(), found)
        for e in was[2]:
            if now < e["start"] <= now + ahead:
                out[(e["title"], e["start"])] = e   # the same event on two calendars counts once
    return list(out.values())


# ---------------- email (IMAP, read-only) ----------------
def email_enabled() -> bool:
    return bool(_env("EMAIL_ADDRESS") and _env("EMAIL_APP_PASSWORD"))


def _decode(h) -> str:
    try:
        return str(email.header.make_header(email.header.decode_header(h or "")))
    except Exception:
        return str(h or "")


def _body_text(msg) -> str:
    part = None
    if msg.is_multipart():
        for p in msg.walk():
            if p.get_content_type() == "text/plain" and "attachment" not in str(p.get("Content-Disposition", "")):
                part = p
                break
    else:
        part = msg
    if part is None:
        return ""
    try:
        text = part.get_payload(decode=True).decode(part.get_content_charset() or "utf-8", "replace")
    except Exception:
        return ""
    return " ".join(text.split())[:400]


def email_inbox(search: str = "", count: int = 8, unread_only: bool = True) -> str:
    """Recent inbox messages: sender, subject, a snippet. search = words in from/subject."""
    count = max(1, min(int(count or 8), 20))
    imap = imaplib.IMAP4_SSL(_env("EMAIL_IMAP_HOST") or "imap.gmail.com")
    try:
        imap.login(_env("EMAIL_ADDRESS"), _env("EMAIL_APP_PASSWORD"))
        imap.select("INBOX", readonly=True)   # read-only: nothing gets marked as read
        crit = ["UNSEEN"] if unread_only else ["ALL"]
        since = (datetime.now(TZ) - timedelta(days=14)).strftime("%d-%b-%Y")
        crit += ["SINCE", since]
        if search:
            q = search.replace('"', "")
            crit += ["OR", "FROM", f'"{q}"', "SUBJECT", f'"{q}"']
        _, data = imap.search(None, *crit)
        ids = data[0].split()[-count:]
        out = []
        for i in reversed(ids):
            _, parts = imap.fetch(i, "(BODY.PEEK[])")
            msg = email.message_from_bytes(parts[0][1])
            sender = email.utils.parseaddr(_decode(msg.get("From")))
            when = email.utils.parsedate_to_datetime(msg.get("Date")).astimezone(TZ) if msg.get("Date") else None
            out.append(f"- From {sender[0] or sender[1]}"
                       + (f", {when:%a %-I:%M %p}" if when else "")
                       + f": {_decode(msg.get('Subject'))}. {_body_text(msg)[:240]}")
        if not out:
            return "No unread email in the last two weeks." if unread_only else "No matching email."
        return f"{len(out)} message(s), newest first:\n" + "\n".join(out)
    finally:
        try:
            imap.logout()
        except Exception:
            pass


def new_mail(place: list | None, count: int = 15) -> tuple[list[dict], list]:
    """Unread mail that arrived after `place`, oldest first, and the new place to pass next time.
    With no place (the first time) nothing is returned: only mail from now on counts as new."""
    imap = imaplib.IMAP4_SSL(_env("EMAIL_IMAP_HOST") or "imap.gmail.com", timeout=20)
    try:
        imap.login(_env("EMAIL_ADDRESS"), _env("EMAIL_APP_PASSWORD"))
        imap.select("INBOX", readonly=True)   # read-only: nothing gets marked as read
        box = int((imap.response("UIDVALIDITY")[1] or [b"0"])[0] or 0)   # changes if mail is renumbered
        start = int(place[1]) if place and place[0] == box else None
        _, data = imap.uid("search", None, f"UID {(start or 0) + 1}:*")
        # "n:*" always includes the very last message, even an old one
        uids = [int(u) for u in (data[0] or b"").split() if int(u) > (start or 0)]
        if start is None:
            return [], [box, max(uids, default=0)]
        uids = sorted(uids)[:count]
        if not uids:
            return [], [box, start]
        out = []
        for uid in uids:
            # the first 60 KB is plenty, and skips big attachments
            _, parts = imap.uid("fetch", str(uid), "(FLAGS INTERNALDATE BODY.PEEK[]<0.60000>)")
            part = next((p for p in parts if isinstance(p, tuple)), None)
            info = b" ".join(p if isinstance(p, bytes) else p[0] for p in parts if p)
            if not part or b"\\Seen" in info:
                continue   # gone, or already read somewhere else
            msg = email.message_from_bytes(part[1])
            name, addr = email.utils.parseaddr(_decode(msg.get("From")))
            if addr.lower() == _env("EMAIL_ADDRESS").lower():
                continue
            came = imaplib.Internaldate2tuple(info)
            when = datetime.fromtimestamp(time.mktime(came), TZ) if came else None
            out.append({"sender": f"{name} <{addr}>" if name else addr, "subject": _decode(msg.get("Subject"))[:200],
                        "when": f"{when:%A %-I:%M %p}" if when else "just now",
                        "bulk": bool(msg.get("List-Unsubscribe") or msg.get("List-Id")), "body": _mail_text(msg)})
        return out, [box, uids[-1]]
    finally:
        try:
            imap.logout()
        except Exception:
            pass


def _mail_text(msg) -> str:
    """The message's words, up to 1,500 letters. Falls back to the HTML version."""
    import html
    import re
    for kind in ("text/plain", "text/html"):
        for p in msg.walk():
            if p.get_content_type() != kind or "attachment" in str(p.get("Content-Disposition", "")):
                continue
            try:
                text = p.get_payload(decode=True).decode(p.get_content_charset() or "utf-8", "replace")
            except Exception:
                continue
            if kind == "text/html":
                text = re.sub(r"(?is)<(style|script|head)\b.*?</\1>|<!--.*?-->|<[^>]*>", " ", text)
                text = html.unescape(text)
            text = " ".join(text.split())
            if text:
                return text[:1500]
    return ""


# ---------------- QuickBooks Online (read-only reports) ----------------
QBO_FILE = DATA / "quickbooks.json"
QBO_AUTH = "https://appcenter.intuit.com/connect/oauth2"
QBO_TOKEN = "https://oauth.platform.intuit.com/oauth2/v1/tokens/bearer"
QBO_API = "https://quickbooks.api.intuit.com"
_qbo_lock = threading.Lock()
_qbo_states: dict[str, float] = {}


def qbo_redirect_uri() -> str:
    return _env("PUBLIC_URL").rstrip("/") + "/oauth/quickbooks"


def qbo_enabled() -> bool:
    return bool(_env("QBO_CLIENT_ID") and _env("QBO_CLIENT_SECRET") and _qbo_load().get("companies"))


def _qbo_load() -> dict:
    try:
        return json.loads(QBO_FILE.read_text())
    except (FileNotFoundError, json.JSONDecodeError):
        return {}


def _qbo_save(d: dict) -> None:
    QBO_FILE.write_text(json.dumps(d))
    QBO_FILE.chmod(0o600)


def qbo_link_url() -> str:
    """A one-time link that starts connecting a QuickBooks company (good for 15 minutes)."""
    state = secrets.token_urlsafe(24)
    _qbo_states[state] = time.time()
    q = {"client_id": _env("QBO_CLIENT_ID"), "response_type": "code", "redirect_uri": qbo_redirect_uri(),
         "scope": "com.intuit.quickbooks.accounting", "state": state}
    return QBO_AUTH + "?" + urllib.parse.urlencode(q)


def qbo_finish(code: str, state: str, realm_id: str) -> str:
    t = _qbo_states.pop(state, 0)
    if not t or time.time() - t > 900:
        raise ValueError("That link expired. Run pendant-connect again for a new one.")
    tok = _qbo_token({"grant_type": "authorization_code", "code": code, "redirect_uri": qbo_redirect_uri()})
    name = _qbo_company_name(realm_id, tok["access_token"])
    with _qbo_lock:
        d = _qbo_load()
        d.setdefault("companies", {})[realm_id] = {
            "name": name, "refresh_token": tok["refresh_token"],
            "access_token": tok["access_token"], "expires": time.time() + tok.get("expires_in", 3600) - 60}
        _qbo_save(d)
    return name


def _qbo_token(form: dict) -> dict:
    r = httpx.post(QBO_TOKEN, data=form, auth=(_env("QBO_CLIENT_ID"), _env("QBO_CLIENT_SECRET")),
                   headers={"Accept": "application/json"}, timeout=20)
    r.raise_for_status()
    return r.json()


def _qbo_company_name(realm: str, access: str) -> str:
    r = httpx.get(f"{QBO_API}/v3/company/{realm}/companyinfo/{realm}",
                  headers={"Authorization": f"Bearer {access}", "Accept": "application/json"}, timeout=20)
    r.raise_for_status()
    return r.json()["CompanyInfo"]["CompanyName"]


def _qbo_access(realm: str) -> str:
    with _qbo_lock:
        d = _qbo_load()
        c = d["companies"][realm]
        if time.time() < c.get("expires", 0):
            return c["access_token"]
        tok = _qbo_token({"grant_type": "refresh_token", "refresh_token": c["refresh_token"]})
        c.update(access_token=tok["access_token"], refresh_token=tok.get("refresh_token", c["refresh_token"]),
                 expires=time.time() + tok.get("expires_in", 3600) - 60)
        _qbo_save(d)
        return c["access_token"]


def qbo_companies() -> list[str]:
    return [c["name"] for c in _qbo_load().get("companies", {}).values()]


def _find_company(name: str) -> tuple[str, str]:
    comps = _qbo_load().get("companies", {})
    if not comps:
        raise ValueError("No QuickBooks company is connected.")
    name = (name or "").lower().strip()
    for realm, c in comps.items():
        if name and name in c["name"].lower():
            return realm, c["name"]
    if len(comps) == 1 or not name:
        realm = next(iter(comps))
        return realm, comps[realm]["name"]
    raise ValueError("Which company? Connected: " + ", ".join(c["name"] for c in comps.values()))


def _rows(rows: list, depth: int = 0, out: list | None = None) -> list:
    out = [] if out is None else out
    for r in rows or []:
        hdr = r.get("Header", {}).get("ColData")
        cols = r.get("ColData") or (r.get("Summary") or {}).get("ColData")
        if hdr and hdr[0].get("value"):
            out.append("  " * depth + hdr[0]["value"])
        if r.get("Rows"):
            _rows(r["Rows"].get("Row"), depth + 1, out)
        if cols and cols[0].get("value"):
            vals = [c.get("value", "") for c in cols[1:] if c.get("value", "") != ""]
            if vals:
                out.append("  " * depth + f"{cols[0]['value']}: {', '.join(vals)}")
    return out


REPORTS = {"profit_and_loss": "ProfitAndLoss", "balance_sheet": "BalanceSheet", "cash_flow": "CashFlow",
           "sales_by_customer": "CustomerSales", "sales_by_item": "ItemSales", "ar_aging": "AgedReceivables",
           "ap_aging": "AgedPayables", "expenses_by_vendor": "VendorExpenses"}


def quickbooks_report(report: str, start: str = "", end: str = "", company: str = "") -> str:
    """report: one of REPORTS keys. start/end: YYYY-MM-DD (default: this month to date)."""
    key = REPORTS.get(report)
    if not key:
        return "Unknown report. Use one of: " + ", ".join(REPORTS)
    realm, cname = _find_company(company)
    today = datetime.now(TZ).date()
    params = {"start_date": start or today.replace(day=1).isoformat(), "end_date": end or today.isoformat(),
              "minorversion": "75"}
    r = httpx.get(f"{QBO_API}/v3/company/{realm}/reports/{key}", params=params, timeout=30,
                  headers={"Authorization": f"Bearer {_qbo_access(realm)}", "Accept": "application/json"})
    r.raise_for_status()
    rep = r.json()
    lines = _rows(rep.get("Rows", {}).get("Row"))
    head = f"{cname}, {key} {params['start_date']} to {params['end_date']}:"
    return head + "\n" + "\n".join(lines[:120])


# ---------------- what's connected (for the model and for Settings) ----------------
def status() -> dict:
    return {"calendar": calendar_enabled(), "email": email_enabled(),
            "premium_voice": bool(_env("ELEVENLABS_API_KEY")),
            "instant_transcription": bool(_env("DEEPGRAM_API_KEY")),
            "quickbooks": qbo_companies() if _env("QBO_CLIENT_ID") else None}

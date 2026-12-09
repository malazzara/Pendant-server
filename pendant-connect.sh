#!/usr/bin/env bash
# Connect your accounts to the pendant: calendar, email, QuickBooks.
# Everything is saved in /etc/pendant/pendant.env on this server (readable only by root
# and the pendant service), never in the code repo.
set -euo pipefail
if [[ $EUID -ne 0 ]]; then echo "Run with sudo: sudo pendant-connect"; exit 1; fi
ENV_FILE=/etc/pendant/pendant.env

clean() { printf '%s' "$1" | sed $'s/\x1b\\[20[01]~//g' | tr -d '\r\n'; }
setvar() {   # setvar NAME VALUE
  grep -v "^$1=" "$ENV_FILE" > "$ENV_FILE.tmp" || true
  [[ -n "$2" ]] && echo "$1=$2" >> "$ENV_FILE.tmp"
  mv "$ENV_FILE.tmp" "$ENV_FILE"; chmod 600 "$ENV_FILE"
}
getvar() { grep "^$1=" "$ENV_FILE" | head -1 | cut -d= -f2- || true; }
restart() { systemctl restart pendant; sleep 4; }
api() { curl -fsS -H "Authorization: Bearer $(getvar PENDANT_TOKEN)" "http://127.0.0.1:8000$1"; }

calendar() {
  cat <<'EOF'

CALENDAR (read-only)
Google Calendar, on a computer: calendar.google.com > Settings (gear) > click your
calendar on the left > "Integrate calendar" > copy "Secret address in iCal format".
Outlook: Settings > Calendar > Shared calendars > Publish a calendar > ICS link.
Paste one link per line. Press Enter on an empty line when done.
(Leave it empty and press Enter to disconnect the calendar.)
EOF
  local urls="" line
  while true; do
    read -rsp "Link (hidden): " line; echo
    line=$(clean "$line")
    [[ -z "$line" ]] && break
    if [[ "$line" != https://* ]]; then echo "  That isn't an https link; skipped."; continue; fi
    urls="${urls:+$urls,}$line"; echo "  Added."
  done
  setvar CALENDAR_ICS_URLS "$urls"
  restart
  [[ -n "$urls" ]] && echo "Calendar connected. Try: \"What's on my calendar today?\"" || echo "Calendar disconnected."
}

mail() {
  cat <<'EOF'

EMAIL (read-only: the pendant can read your inbox, never send or delete)
For Gmail you need an app password (your normal password won't work):
  1. Turn on 2-Step Verification at myaccount.google.com/security (if it isn't already).
  2. Go to myaccount.google.com/apppasswords, name it "Pendant", click Create.
  3. Copy the 16-letter password it shows.
EOF
  local addr pass host
  read -rp "Email address: " addr; addr=$(clean "$addr")
  if [[ -z "$addr" ]]; then setvar EMAIL_ADDRESS ""; setvar EMAIL_APP_PASSWORD ""; restart; echo "Email disconnected."; return; fi
  read -rsp "App password (hidden): " pass; echo
  pass=$(clean "$pass" | tr -d ' ')
  host=imap.gmail.com
  case "$addr" in *@outlook.com|*@hotmail.com|*@live.com) host=outlook.office365.com ;; *@yahoo.com) host=imap.mail.yahoo.com ;; *@icloud.com|*@me.com) host=imap.mail.me.com ;; esac
  read -rp "Mail server [$host]: " h; h=$(clean "${h:-}"); host=${h:-$host}
  setvar EMAIL_ADDRESS "$addr"; setvar EMAIL_APP_PASSWORD "$pass"; setvar EMAIL_IMAP_HOST "$host"
  restart
  echo "Checking..."
  if sudo -u pendant env $(grep -E '^(EMAIL_|PENDANT_DATA)' "$ENV_FILE" | xargs) /opt/pendant/venv/bin/python -c \
      "import sys; sys.path.insert(0,'/opt/pendant'); import integrations; print(integrations.email_inbox(count=1).splitlines()[0])"; then
    echo "Email connected. Try: \"Any important emails?\""
  else
    echo "Couldn't sign in. Check the app password and run this again."
  fi
}

quickbooks() {
  local pub; pub=$(getvar PUBLIC_URL)
  cat <<EOF

QUICKBOOKS (read-only reports)
One-time setup of your own private Intuit app (free, about 10 minutes):
  1. Go to developer.intuit.com, sign in with your QuickBooks login, and create an
     app: "QuickBooks Online and Payments", scope "Accounting".
  2. In the app: Keys and credentials > Production. Intuit asks a few questions
     (it's for your own company; answer honestly). Use your website for the URLs.
  3. Add this Redirect URI exactly:
       $pub/oauth/quickbooks
  4. Copy the Production Client ID and Client Secret.
EOF
  if [[ -n "$(getvar QBO_CLIENT_ID)" ]]; then
    read -rp "App keys are already saved. Replace them? [y/N] " yn
  else yn=y; fi
  if [[ "${yn,,}" == y* ]]; then
    local id sec
    read -rsp "Client ID (hidden): " id; echo
    read -rsp "Client Secret (hidden): " sec; echo
    setvar QBO_CLIENT_ID "$(clean "$id" | tr -d ' ')"; setvar QBO_CLIENT_SECRET "$(clean "$sec" | tr -d ' ')"
    restart
  fi
  while true; do
    local url
    url=$(api /v1/quickbooks/link | python3 -c "import sys,json; print(json.load(sys.stdin)['url'])") || { echo "The server didn't answer. Try again in a minute."; return; }
    echo
    echo "Open this link on your phone or computer, sign in, and pick a company (good for 15 minutes):"
    echo
    echo "  $url"
    echo
    read -rp "Press Enter after you see \"Connected\" in the browser... " _
    api /v1/connections | python3 -c "import sys,json; q=json.load(sys.stdin)['quickbooks'] or []; print('Connected companies:', ', '.join(q) or 'none yet')"
    read -rp "Connect another company (Lazzara LLC, Lazzara Pizza Inc...)? [y/N] " more
    [[ "${more,,}" == y* ]] || break
  done
  echo "Try: \"How were sales this month?\""
}

show() {
  echo; echo "Connected now:"
  api /v1/connections | python3 -c "
import sys, json
s = json.load(sys.stdin)
print('  Calendar:  ', 'yes' if s['calendar'] else 'no')
print('  Email:     ', 'yes' if s['email'] else 'no')
q = s['quickbooks']
print('  QuickBooks:', ', '.join(q) if q else ('app keys saved, no company yet' if q == [] else 'no'))"
}

case "${1:-}" in
  calendar) calendar ;; email) mail ;; quickbooks) quickbooks ;; status) show ;;
  *)
    show
    echo
    echo "What do you want to connect?"
    echo "  1) Calendar   2) Email   3) QuickBooks   4) Nothing, quit"
    read -rp "Choose 1-4: " c
    case "$c" in 1) calendar ;; 2) mail ;; 3) quickbooks ;; *) exit 0 ;; esac
    show ;;
esac

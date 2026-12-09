#!/usr/bin/env bash
# Connect your accounts and premium services to the pendant:
# calendar, email, a premium voice, instant transcription.
# (QuickBooks support is built in but parked for now: `sudo pendant-connect quickbooks`.)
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
setting() {   # setting NAME VALUE: saved through the server (same place the phone app saves to)
  local body
  body=$(python3 -c 'import json,sys; print(json.dumps({sys.argv[1]: sys.argv[2]}))' "$1" "$2")
  curl -fsS -X PUT -H "Authorization: Bearer $(getvar PENDANT_TOKEN)" -H "Content-Type: application/json" \
    -d "$body" http://127.0.0.1:8000/v1/settings >/dev/null || { echo "The server didn't take that setting. Is it running? (systemctl status pendant)"; exit 1; }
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
  setting CALENDAR_ICS_URLS "$urls"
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
  if [[ -z "$addr" ]]; then setting EMAIL_ADDRESS ""; setting EMAIL_APP_PASSWORD ""; echo "Email disconnected."; return; fi
  read -rsp "App password (hidden): " pass; echo
  pass=$(clean "$pass" | tr -d ' ')
  host=imap.gmail.com
  case "$addr" in *@outlook.com|*@hotmail.com|*@live.com) host=outlook.office365.com ;; *@yahoo.com) host=imap.mail.yahoo.com ;; *@icloud.com|*@me.com) host=imap.mail.me.com ;; esac
  read -rp "Mail server [$host]: " h; h=$(clean "${h:-}"); host=${h:-$host}
  setting EMAIL_ADDRESS "$addr"; setting EMAIL_APP_PASSWORD "$pass"; setting EMAIL_IMAP_HOST "$host"
  echo "Checking..."
  if sudo -u pendant env PENDANT_DATA=/var/lib/pendant /opt/pendant/venv/bin/python -c \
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

voice() {
  cat <<'EOF'

PREMIUM VOICE (ElevenLabs; replaces the built-in voice)
  1. Sign up at elevenlabs.io (a paid plan gives you plenty of characters).
  2. Profile (bottom left) > API Keys > Create. Copy the key.
  3. Optional: pick a voice in the Voice Library, click it, and copy its Voice ID.
     Press Enter to keep the default voice ("George", warm and clear).
Leave the key empty to switch back to the free built-in voice.
EOF
  local key vid
  read -rsp "API key (hidden): " key; echo; key=$(clean "$key" | tr -d ' ')
  setting ELEVENLABS_API_KEY "$key"
  if [[ -n "$key" ]]; then
    read -rp "Voice ID [keep current]: " vid; vid=$(clean "${vid:-}" | tr -d ' ')
    [[ -n "$vid" ]] && setting ELEVENLABS_VOICE_ID "$vid"
  fi
  if [[ -n "$key" ]]; then echo "Premium voice on. Ask the pendant anything to hear it."; else echo "Back to the built-in voice."; fi
}

transcribe() {
  cat <<'EOF'

INSTANT TRANSCRIPTION (Deepgram; hears you while you talk, saves 1-2 seconds per question)
  1. Sign up at console.deepgram.com (new accounts come with free credit).
  2. API Keys > Create a New API Key ("Member" is fine). Copy it.
Leave it empty to go back to the built-in transcription.
EOF
  local key
  read -rsp "API key (hidden): " key; echo; key=$(clean "$key" | tr -d ' ')
  setting DEEPGRAM_API_KEY "$key"
  if [[ -n "$key" ]]; then echo "Instant transcription on."; else echo "Back to built-in transcription."; fi
}

briefing() {
  local cur; cur=$(api /v1/settings | python3 -c "import sys,json; print(json.load(sys.stdin)['BRIEFING_TIME']['value'] or '07:00')")
  echo
  echo "MORNING BRIEFING: the pendant chimes once at this time; tap it to hear your day."
  read -rp "Time, 24-hour like 06:30 (or \"off\") [$cur]: " t; t=$(clean "${t:-$cur}")
  if [[ "$t" != off && ! "$t" =~ ^[0-2]?[0-9]:[0-5][0-9]$ ]]; then echo "Use a time like 06:30, or off."; return; fi
  setting BRIEFING_TIME "$t"
  echo "Briefing: $t"
}

phoneapp() {
  echo
  echo "PAIR THE PHONE APP: in the app, tap \"Scan pairing code\" and point it at this QR code."
  echo "(It holds your server address and device token. Don't share a screenshot of it.)"
  echo
  local payload
  payload=$(python3 -c 'import json,sys; print(json.dumps({"url": sys.argv[1], "token": sys.argv[2]}))' \
    "$(getvar PUBLIC_URL)" "$(getvar PENDANT_TOKEN)")
  qrencode -t ansiutf8 -m 2 "$payload"
  echo
  read -rp "Set up push notifications too (finished jobs, morning briefing)? [y/N] " yn
  [[ "${yn,,}" == y* ]] || return 0
  cat <<'EOF'

PUSH NOTIFICATIONS
  1. developer.apple.com > Account > Keys > "+": name it "Pendant", tick
     "Apple Push Notifications service (APNs)", Continue > Register > Download.
     You get a file named like AuthKey_ABC123DEFG.p8 (you can only download it once).
  2. From your Mac, copy it to the server (use your file's real name):
       scp ~/Downloads/AuthKey_ABC123DEFG.p8 159.223.178.155:/var/lib/pendant/apns.p8
  3. Then answer below. The Key ID is the 10 characters in the file name.
     The Team ID is at the top right of developer.apple.com > Account.
EOF
  local kid tid bid
  read -rp "Press Enter once the file is copied... " _
  if [[ ! -f /var/lib/pendant/apns.p8 ]]; then echo "No /var/lib/pendant/apns.p8 yet. Copy it and run: sudo pendant-connect app"; return 0; fi
  chown pendant:pendant /var/lib/pendant/apns.p8; chmod 600 /var/lib/pendant/apns.p8
  read -rp "Key ID: " kid; read -rp "Team ID: " tid
  read -rp "App bundle ID [com.lazzara.pendant]: " bid; bid=${bid:-com.lazzara.pendant}
  setting APNS_KEY_ID "$(clean "$kid" | tr -d ' ')"; setting APNS_TEAM_ID "$(clean "$tid" | tr -d ' ')"
  setting APNS_BUNDLE_ID "$(clean "$bid" | tr -d ' ')"
  echo "Push is set up. Open the app once and allow notifications."
}

show() {
  echo; echo "Connected now:"
  api /v1/connections | python3 -c "
import sys, json
s = json.load(sys.stdin)
print('  Calendar:  ', 'yes' if s['calendar'] else 'no')
print('  Email:     ', 'yes' if s['email'] else 'no')
print('  Voice:     ', 'premium (ElevenLabs)' if s.get('premium_voice') else 'built-in')
print('  Hearing:   ', 'instant (Deepgram)' if s.get('instant_transcription') else 'built-in')
q = s['quickbooks']
if q: print('  QuickBooks:', ', '.join(q))"
}

case "${1:-}" in
  calendar) calendar ;; email) mail ;; voice) voice ;; transcription) transcribe ;; briefing) briefing ;; app) phoneapp ;; quickbooks) quickbooks ;; status) show ;;
  *)
    show
    echo
    echo "What do you want to connect?"
    echo "  1) Calendar   2) Email   3) Premium voice   4) Instant transcription"
    echo "  5) Morning briefing time   6) Pair the phone app   7) Quit"
    read -rp "Choose 1-7: " c
    case "$c" in 1) calendar ;; 2) mail ;; 3) voice ;; 4) transcribe ;; 5) briefing ;; 6) phoneapp ;; *) exit 0 ;; esac
    show ;;
esac

#!/usr/bin/env bash
# Pendant server installer for a fresh Ubuntu 24.04 server.
# Usage:  sudo bash setup.sh [your.domain.com]
# With no domain, it uses <server-ip>.sslip.io so HTTPS still works.
set -euo pipefail

if [[ $EUID -ne 0 ]]; then echo "Run with sudo: sudo bash setup.sh"; exit 1; fi

SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_DIR=/opt/pendant
DATA_DIR=/var/lib/pendant
ENV_FILE=/etc/pendant/pendant.env
VOICE=en_US-ryan-medium

DOMAIN="${1:-}"
if [[ -z "$DOMAIN" ]]; then
  IP=$(curl -fsS https://api.ipify.org || hostname -I | awk '{print $1}')
  DOMAIN="${IP//./-}.sslip.io"
fi

echo "==> Installing system packages"
export DEBIAN_FRONTEND=noninteractive
# New servers run automatic updates on first boot; wait for them to finish.
for i in $(seq 1 120); do
  if ! fuser /var/lib/dpkg/lock-frontend /var/lib/apt/lists/lock &>/dev/null; then break; fi
  [[ $i -eq 1 ]] && echo "    Waiting for the server's automatic updates to finish (can take a few minutes)..."
  sleep 5
done
apt-get update -q
apt-get install -y -q python3-venv python3-pip ffmpeg caddy curl openssl ca-certificates rsync unattended-upgrades qrencode
# install security patches automatically
printf 'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "1";\n' > /etc/apt/apt.conf.d/20auto-upgrades

echo "==> Installing Node.js 22 (needed by Claude Code)"
if ! node --version 2>/dev/null | grep -qE '^v(2[2-9]|[3-9][0-9])'; then
  curl -fsSL https://deb.nodesource.com/setup_22.x | bash -
  apt-get install -y -q nodejs
fi

echo "==> Installing Claude Code"
npm install -g @anthropic-ai/claude-code >/dev/null

echo "==> Creating service user and folders"
id pendant &>/dev/null || useradd --system --home-dir "$DATA_DIR" --create-home --shell /bin/bash pendant
mkdir -p "$APP_DIR" "$DATA_DIR/voices" "$DATA_DIR/workspace/notes" /etc/pendant
cp "$SRC_DIR/app.py" "$SRC_DIR/talk.py" "$SRC_DIR/events.py" "$SRC_DIR/memory.py" "$SRC_DIR/integrations.py" "$SRC_DIR/settings.py" "$SRC_DIR/push.py" "$SRC_DIR/nudges.py" "$SRC_DIR/workspace-tools/weather.py" "$APP_DIR/"
cp "$SRC_DIR/workspace-CLAUDE.md" "$DATA_DIR/workspace/CLAUDE.md"
install -m 755 "$SRC_DIR/pendant-login.sh" /usr/local/bin/pendant-login
install -m 755 "$SRC_DIR/pendant-apikey.sh" /usr/local/bin/pendant-apikey
install -m 755 "$SRC_DIR/pendant-newtoken.sh" /usr/local/bin/pendant-newtoken
install -m 755 "$SRC_DIR/pendant-connect.sh" /usr/local/bin/pendant-connect
install -m 755 "$SRC_DIR/firmware/build-server.sh" /usr/local/bin/pendant-update
mkdir -p "$DATA_DIR/workspace/tools"
cp "$SRC_DIR/workspace-tools/"*.py "$DATA_DIR/workspace/tools/"
chown -R pendant:pendant "$DATA_DIR"

echo "==> Installing Python packages (takes a few minutes)"
[[ -d "$APP_DIR/venv" ]] || python3 -m venv "$APP_DIR/venv"
"$APP_DIR/venv/bin/pip" install -q --upgrade pip
"$APP_DIR/venv/bin/pip" install -q fastapi "uvicorn[standard]" faster-whisper piper-tts anthropic numpy "httpx[http2]" icalendar recurring-ical-events pyjwt cryptography

echo "==> Downloading the voice and speech-recognition models"
sudo -u pendant "$APP_DIR/venv/bin/python" -m piper_tts.download_voices --download-dir "$DATA_DIR/voices" "$VOICE"
sudo -u pendant HOME="$DATA_DIR" "$APP_DIR/venv/bin/python" -c \
  "from faster_whisper import WhisperModel; WhisperModel('base.en', device='cpu', compute_type='int8')"

echo "==> Writing settings"
if [[ ! -f "$ENV_FILE" ]]; then
  cat > "$ENV_FILE" <<EOF
PENDANT_TOKEN=$(openssl rand -hex 24)
PENDANT_DATA=$DATA_DIR
PIPER_VOICE=$DATA_DIR/voices/$VOICE.onnx
WHISPER_MODEL=base.en
SESSION_IDLE_MIN=30
CLAUDE_CODE_OAUTH_TOKEN=
EOF
fi
grep -q '^PUBLIC_URL=' "$ENV_FILE" || echo "PUBLIC_URL=https://$DOMAIN" >> "$ENV_FILE"
chmod 600 "$ENV_FILE"

echo "==> Setting up the background service"
cat > /etc/systemd/system/pendant.service <<EOF
[Unit]
Description=Pendant server
After=network-online.target

[Service]
User=pendant
Group=pendant
WorkingDirectory=$APP_DIR
Environment=HOME=$DATA_DIR
EnvironmentFile=$ENV_FILE
ExecStart=$APP_DIR/venv/bin/uvicorn app:app --host 127.0.0.1 --port 8000
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable pendant
systemctl restart pendant

echo "==> Setting up HTTPS for $DOMAIN"
cat > /etc/caddy/Caddyfile <<EOF
$DOMAIN {
    reverse_proxy 127.0.0.1:8000 {
        flush_interval -1
    }
}
EOF
systemctl restart caddy

if command -v ufw &>/dev/null && ufw status | grep -q active; then
  ufw allow 22/tcp; ufw allow 80/tcp; ufw allow 443/tcp
fi

TOKEN=$(grep ^PENDANT_TOKEN= "$ENV_FILE" | cut -d= -f2)
cat <<EOF

============================================================
 Install finished.

 Server address:  https://$DOMAIN
 Device token:    $TOKEN
   (save both; the pendant needs them)

 Claude API key (fast voice answers):  sudo pendant-apikey
 Claude plan (optional, for slow deep-work requests):  sudo pendant-login
 Build firmware for wireless updates:  sudo pendant-update
 Connect calendar, email, QuickBooks:  sudo pendant-connect
============================================================
EOF

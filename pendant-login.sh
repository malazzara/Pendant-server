#!/usr/bin/env bash
# Connects the pendant server to your Claude plan (no per-request API billing).
#   sudo pendant-login          sign in and create a new token
#   sudo pendant-login --paste  skip sign-in and paste a token you already created
set -euo pipefail
if [[ $EUID -ne 0 ]]; then echo "Run with sudo: sudo pendant-login"; exit 1; fi
ENV_FILE=/etc/pendant/pendant.env

if [[ "${1:-}" != "--paste" ]]; then
  cat <<'EOF'
Step 1: Claude Code will show a sign-in link.
        Open it, sign in with your Claude account, and paste the code back here.
Step 2: It then prints a long token starting with "sk-ant-oat".
        Copy it (the whole thing, or just the part from "oat01-" onward).

EOF
  sudo -u pendant HOME=/var/lib/pendant claude setup-token
  echo
fi

read -rp "Paste the token here, then press Enter: " TOKEN
# Forgive common copy mistakes: spaces, line breaks, brackets, a missing "sk-ant-" start.
# Terminals wrap pastes in invisible markers (ESC[200~ ... ESC[201~); keep only token characters.
TOKEN=$(printf '%s' "$TOKEN" | sed $'s/\x1b\\[20[01]~//g' | tr -cd 'A-Za-z0-9_-')
[[ "$TOKEN" == oat01-* ]] && TOKEN="sk-ant-$TOKEN"
[[ "$TOKEN" == ant-oat01-* ]] && TOKEN="sk-$TOKEN"

if [[ ! "$TOKEN" =~ ^sk-ant-oat01-[A-Za-z0-9_-]{40,}$ ]]; then
  echo "That doesn't look like a full token. Nothing changed."
  echo "Try again without signing in again:  sudo pendant-login --paste"
  exit 1
fi

grep -v '^CLAUDE_CODE_OAUTH_TOKEN=' "$ENV_FILE" > "$ENV_FILE.tmp"
echo "CLAUDE_CODE_OAUTH_TOKEN=$TOKEN" >> "$ENV_FILE.tmp"
mv "$ENV_FILE.tmp" "$ENV_FILE"; chmod 600 "$ENV_FILE"
systemctl restart pendant
sleep 3
clear  # take the token off the screen

PT=$(grep ^PENDANT_TOKEN= "$ENV_FILE" | cut -d= -f2)
echo "Token saved. Asking Claude a test question (can take up to 30 seconds)..."
curl -fsS -X POST http://127.0.0.1:8000/v1/ask \
  -H "Authorization: Bearer $PT" -H 'content-type: application/json' \
  -d '{"text":"Say: the pendant server is connected."}' && echo
echo "If you see a reply above, you're done."

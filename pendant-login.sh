#!/usr/bin/env bash
# Connects the pendant server to your Claude plan (no per-request API billing).
set -euo pipefail
if [[ $EUID -ne 0 ]]; then echo "Run with sudo: sudo pendant-login"; exit 1; fi
ENV_FILE=/etc/pendant/pendant.env

cat <<'EOF'
Step 1: Claude Code will show a sign-in link.
        Open it on your phone or computer, sign in with your Claude account,
        and paste the code it gives you back here.
Step 2: It then prints a long token starting with "sk-ant-oat".
        Copy that token; you'll paste it in the next prompt.

EOF
sudo -u pendant HOME=/var/lib/pendant claude setup-token

echo
read -rsp "Paste the token here (it stays hidden), then press Enter: " TOKEN
echo
if [[ "$TOKEN" != sk-ant-* ]]; then echo "That doesn't look like a token. Nothing changed."; exit 1; fi

grep -v '^CLAUDE_CODE_OAUTH_TOKEN=' "$ENV_FILE" > "$ENV_FILE.tmp"
echo "CLAUDE_CODE_OAUTH_TOKEN=$TOKEN" >> "$ENV_FILE.tmp"
mv "$ENV_FILE.tmp" "$ENV_FILE"; chmod 600 "$ENV_FILE"
systemctl restart pendant
sleep 3

PT=$(grep ^PENDANT_TOKEN= "$ENV_FILE" | cut -d= -f2)
echo "Testing..."
curl -fsS -X POST http://127.0.0.1:8000/v1/ask \
  -H "Authorization: Bearer $PT" -H 'content-type: application/json' \
  -d '{"text":"Say: the pendant server is connected."}' && echo
echo "If you see a reply above, you're done."

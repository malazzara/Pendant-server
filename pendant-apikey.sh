#!/usr/bin/env bash
# Saves your Claude API key on the server (used for fast voice answers).
set -euo pipefail
if [[ $EUID -ne 0 ]]; then echo "Run with sudo: sudo pendant-apikey"; exit 1; fi
ENV_FILE=/etc/pendant/pendant.env
echo "Create a key at console.anthropic.com (Settings > API keys), copy it, then paste it here."
read -rsp "Paste the API key (it stays hidden), then press Enter: " KEY
echo
# Terminals wrap pastes in invisible markers (ESC[200~ ... ESC[201~); keep only key characters.
KEY=$(printf '%s' "$KEY" | sed $'s/\x1b\\[20[01]~//g' | tr -cd 'A-Za-z0-9_-')
if [[ "$KEY" != sk-ant-* || ${#KEY} -lt 40 ]]; then echo "That doesn't look like an API key (got ${#KEY} characters starting with \"${KEY:0:7}\"). Nothing changed."; exit 1; fi
grep -v '^ANTHROPIC_API_KEY=' "$ENV_FILE" > "$ENV_FILE.tmp"
echo "ANTHROPIC_API_KEY=$KEY" >> "$ENV_FILE.tmp"
mv "$ENV_FILE.tmp" "$ENV_FILE"; chmod 600 "$ENV_FILE"
systemctl restart pendant
echo "Saved. The pendant will use it for fast answers."

#!/usr/bin/env bash
# Saves your Claude API key on the server (used for fast voice answers).
set -euo pipefail
if [[ $EUID -ne 0 ]]; then echo "Run with sudo: sudo pendant-apikey"; exit 1; fi
ENV_FILE=/etc/pendant/pendant.env
echo "Create a key at console.anthropic.com (Settings > API keys), copy it, then paste it here."
read -rsp "Paste the API key (it stays hidden), then press Enter: " KEY
echo
KEY=$(printf '%s' "$KEY" | tr -d '[:space:]')
if [[ "$KEY" != sk-ant-api* ]]; then echo "That doesn't look like an API key (it should start with sk-ant-api). Nothing changed."; exit 1; fi
grep -v '^ANTHROPIC_API_KEY=' "$ENV_FILE" > "$ENV_FILE.tmp"
echo "ANTHROPIC_API_KEY=$KEY" >> "$ENV_FILE.tmp"
mv "$ENV_FILE.tmp" "$ENV_FILE"; chmod 600 "$ENV_FILE"
systemctl restart pendant
echo "Saved. The pendant will use it for fast answers."

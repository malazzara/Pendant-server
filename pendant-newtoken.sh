#!/usr/bin/env bash
# Replaces the pendant's device token (do this if the old one was ever shown or shared).
# The Mac's flash script fetches the new token from here automatically, so it never
# needs to be shown on screen.
set -euo pipefail
if [[ $EUID -ne 0 ]]; then echo "Run with sudo: sudo pendant-newtoken"; exit 1; fi
ENV_FILE=/etc/pendant/pendant.env
NEW=$(openssl rand -hex 24)
grep -v '^PENDANT_TOKEN=' "$ENV_FILE" > "$ENV_FILE.tmp"
echo "PENDANT_TOKEN=$NEW" >> "$ENV_FILE.tmp"
mv "$ENV_FILE.tmp" "$ENV_FILE"; chmod 600 "$ENV_FILE"
systemctl restart pendant
echo "New device token set. The old one no longer works."
echo "Next: on your Mac, run   bash firmware/flash.sh   (it picks up the new token by itself)."

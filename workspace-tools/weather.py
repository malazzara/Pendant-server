#!/usr/bin/env python3
"""Prints the National Weather Service forecast for a US location.

Usage: python3 tools/weather.py [lat,lon]
With no argument it uses OWNER_LATLON (the pendant owner's home area).
"""
import json
import os
import sys
import urllib.request

UA = {"User-Agent": "pendant-assistant (personal use)", "Accept": "application/geo+json"}


def get(url: str) -> dict:
    req = urllib.request.Request(url, headers=UA)
    with urllib.request.urlopen(req, timeout=10) as r:
        return json.load(r)


def main() -> None:
    latlon = sys.argv[1] if len(sys.argv) > 1 else os.environ.get("OWNER_LATLON", "34.7541,-77.4302")
    lat, lon = [round(float(x), 4) for x in latlon.split(",")]
    point = get(f"https://api.weather.gov/points/{lat},{lon}")["properties"]
    place = point.get("relativeLocation", {}).get("properties", {})
    print(f"Forecast for {place.get('city', '?')}, {place.get('state', '?')} (National Weather Service)")
    periods = get(point["forecast"])["properties"]["periods"]
    for p in periods[:8]:
        print(f"- {p['name']}: {p['detailedForecast']}")


if __name__ == "__main__":
    try:
        main()
    except Exception as e:  # keep it short; Claude can fall back to a web search
        print(f"Weather lookup failed: {e}")
        sys.exit(1)

#!/usr/bin/env python3
"""National Weather Service forecast for a US location.

Command line: python3 weather.py [lat,lon]
In code:      from weather import forecast; forecast("34.75,-77.43")
With no location it uses OWNER_LATLON (the pendant owner's home area).
"""
import json
import os
import sys
import urllib.request

UA = {"User-Agent": "pendant-assistant (personal use)", "Accept": "application/geo+json"}


def _get(url: str) -> dict:
    req = urllib.request.Request(url, headers=UA)
    with urllib.request.urlopen(req, timeout=10) as r:
        return json.load(r)


def forecast(latlon: str | None = None, periods: int = 8) -> str:
    latlon = latlon or os.environ.get("OWNER_LATLON", "34.7541,-77.4302")
    lat, lon = [round(float(x), 4) for x in latlon.split(",")]
    point = _get(f"https://api.weather.gov/points/{lat},{lon}")["properties"]
    place = point.get("relativeLocation", {}).get("properties", {})
    lines = [f"Forecast for {place.get('city', '?')}, {place.get('state', '?')} (National Weather Service)"]
    for p in _get(point["forecast"])["properties"]["periods"][:periods]:
        lines.append(f"- {p['name']}: {p['detailedForecast']}")
    return "\n".join(lines)


if __name__ == "__main__":
    try:
        print(forecast(sys.argv[1] if len(sys.argv) > 1 else None))
    except Exception as e:  # keep it short; the caller can fall back to a web search
        print(f"Weather lookup failed: {e}")
        sys.exit(1)

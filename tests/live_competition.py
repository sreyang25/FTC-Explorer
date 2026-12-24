"""Run from the project root with SUPABASE_URL and SUPABASE_PUBLISHABLE_KEY.
Use a trusted project URL and full Xcode. Performs GETs only, using a completed
2026 event so the smoke tests continue to work when the current season changes.
"""
import json
import os
from pathlib import Path
import subprocess
import tempfile
from urllib.error import HTTPError
from urllib.request import Request, urlopen

url = os.environ["SUPABASE_URL"].rstrip("/") + "/functions/v1/ftc-api?"
key = os.environ["SUPABASE_PUBLISHABLE_KEY"]
if not url.startswith("https://") or not key.startswith("sb_publishable_"):
    raise ValueError("Use HTTPS and the project's publishable key")


def fetch(directory, query, expected=200, authorized=True):
    request = Request(url + query, headers={"apikey": key} if authorized else {})
    try:
        response = urlopen(request, timeout=40)
    except HTTPError as error:
        response = error
    with response:
        raw = response.read()
        if response.status != expected:
            raise RuntimeError(f"{query} returned {response.status}, expected {expected}")
    if expected == 200:
        (directory / f"live-{query}.json").write_bytes(raw)
        return json.loads(raw)


def check(condition, message):
    if not condition:
        raise AssertionError(message)


with tempfile.TemporaryDirectory() as folder:
    directory = Path(folder)
    binary = directory / "checks"
    subprocess.run(["xcrun", "swiftc", "FTC Explorer/FTCModels.swift",
                    "FTC Explorer/CompetitionModels.swift", "FTC Explorer/CompetitionHistory.swift",
                    "tests/CompetitionChecks.swift",
                    "-o", binary], check=True)
    fetch(directory, "resource=events", 401, authorized=False)
    team = fetch(directory, "teamNumber=7641")
    check(team["teams"][0]["teamNumber"] == 7641, "team lookup")
    for page in (1, 2):
        check(fetch(directory, f"page={page}")["pageCurrent"] == page, "pagination")
    check(fetch(directory, "resource=events&season=2026")["events"], "season listing")
    attended = fetch(directory, "resource=events&season=2026&teamNumber=7641")
    check(any(e["code"] == "USCANOSJQ" for e in attended["events"]), "team events")
    history = fetch(directory, "resource=events&season=2025&teamNumber=7641")
    check(history["season"] == 2025 and history["events"], "historical season")
    event = "&season=2026&eventCode=USCANOSJQ"
    for level in ("qual", "playoff"):
        suffix = event + "&level=" + level
        check(fetch(directory, "resource=schedule" + suffix)["schedule"], "schedule")
        check(fetch(directory, "resource=scores" + suffix)["matchScores"], "score details")
    check(fetch(directory, "resource=matches" + event)["matches"], "matches")
    rankings = fetch(directory, "resource=rankings" + event)
    check(any(r["teamNumber"] == 7641 for r in rankings["rankings"]), "rankings")
    for invalid in ["resource=scores" + event + "&level=final", "resource=matches&eventCode=BAD%2F",
                    "resource=events&season=invalid", "page=0", "teamNumber=0"]:
        fetch(directory, invalid, 400)
    subprocess.run([binary, directory], check=True)

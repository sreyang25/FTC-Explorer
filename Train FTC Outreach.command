#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
unset COLLECT_SEASON OFFLINE REBUILD RANKINGS_PUBLISHER_TOKEN
export PUBLISH_OUTREACH=false
export OUTREACH_CACHE="$PWD/.ftc-outreach"
mkdir -p "$OUTREACH_CACHE"
log="$OUTREACH_CACHE/training.log"
trap 'result=$?; if [ "$result" -ne 0 ]; then echo "Training stopped. The last error is saved in $log"; fi; if [ -t 0 ]; then read -r -p "Press Return to close." _ || true; fi' EXIT
(
echo "Checking the FTC event feed. This run only reads online data."
host=$(awk -F'"' '/static let url = URL/ { print $2 }' 'FTC Explorer/ProjectEndpoint.swift')
key=$(awk -F'"' '/static let publishableKey/ { print $2 }' 'FTC Explorer/ProjectEndpoint.swift')
[[ "$host" == https://*.supabase.co && -n "$key" ]]
curl --fail --silent --show-error --max-time 60 --header "apikey: $key" "$host/functions/v1/ftc-api?season=2026&resource=events" | python3 -c 'import json,sys
body=sys.stdin.read()
if not body: sys.exit("No event data received. Check the connection error above.")
events=json.loads(body).get("events",[])
if not events: sys.exit("The feed returned no 2026 events.")
print("Connected. Found",len(events),"2026 event listings.")'
echo "Checking alliance results and invitation routes before backfilling events."
for resource in alliances allianceSelection; do
  curl --fail --silent --show-error --max-time 60 --header "apikey: $key" \
    "$host/functions/v1/ftc-api?season=2026&eventCode=USCANOSJQ&resource=$resource" |
    python3 -c 'import json,sys
route=sys.argv[1]
body=sys.stdin.read()
if not body: sys.exit(f"Unable to read {route}. Check the deployed ftc-api function.")
response=json.loads(body)
if response.get("season") != 2026 or response.get("eventCode") != "USCANOSJQ" or "data" not in response:
    sys.exit(f"The {route} route did not return the expected FTC event response.")
print("Available:", route)' "$resource"
done
echo "Building trainer..."
export CLANG_MODULE_CACHE_PATH="$OUTREACH_CACHE/modules"
sh rankings/build.sh "$OUTREACH_CACHE/trainer" outreach
echo "Collecting 2023–2026 results and evaluating predictions. Leave this window open."
/usr/bin/caffeinate -i "$OUTREACH_CACHE/trainer"
python3 - "$OUTREACH_CACHE/report" <<'PY'
import json,sys,pathlib
root=pathlib.Path(sys.argv[1])
for stage,label in [('third','After three matches'),('final','After qualifications')]:
    report=json.loads((root/(stage+'.json')).read_text())
    print(label,report['status'])
    for name in ['simulation',report.get('selected')]:
        m=report['metrics'].get(name)
        if m and m['recipients']:
            print(name, m['recipients'], 'recipients', 'Top 1 {:.1%}   Top 3 {:.1%}'.format(m['first'],m['three']))
print('Finished. Local reports saved in',root)
PY
) 2>&1 | tee "$log"

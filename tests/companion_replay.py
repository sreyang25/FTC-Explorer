"""Build schedule-only replays from the two fixtures and optional local outreach archive."""
import json, pathlib, gzip, sys

def fixture(event, games, year):
    scheduled = []
    for game in sorted(games, key=lambda g:g['matchNumber']):
        if game.get('tournamentLevel','').upper() != 'QUALIFICATION':
            continue
        row = {k:game.get(k) for k in ['tournamentLevel','series','matchNumber','startTime']}
        row['teams'] = [{k:t.get(k) for k in ['teamNumber','station','surrogate']} for t in game['teams']]
        if len(set(t['teamNumber'] for t in row['teams'])) != 4:
            return None
        scheduled.append(row)
    return dict(event=event, games=scheduled, season=year)

with gzip.open('tests/predictor/matches.json.gz') as saved:
    result = [fixture(e['event'],e['matches'],e['season']) for e in json.load(saved)]
regions = set()
for path in sorted(pathlib.Path('.ftc-outreach/2026').glob('*.json')):
    data = json.loads(path.read_text())
    if not isinstance(data,dict) or len(data.get('schedule',[])) < 10:
        continue
    event = data['event']
    if event.get('typeName') != 'Qualifier' or event['regionCode'] in regions or event['code']=='USCANOSJQ':
        continue
    replay = fixture(event,data['schedule'],2026)
    if replay and len(replay['games'])>=10:
        regions.add(event['regionCode'])
        result.append(replay)
def maximum(games):
    # Independent exhaustive dynamic program over partner subsets, one scout per available slot.
    rosters = [{t['teamNumber']: t['station'][:-1] for t in m['teams']} for m in games]
    total = 0
    for team in set().union(*rosters):
        ours = [i for i,r in enumerate(rosters) if team in r]
        deadlines = [(i,t) for i in ours for t in rosters[i] if t!=team and rosters[i][t]==rosters[i][team]]
        states = {frozenset()}
        slots = {}
        for i,robots in enumerate(rosters):
            if any(i <= j <= i+2 for j in ours):
                continue
            options = slots.setdefault(games[i].get('startTime') or i,[])
            for robot in robots:
                mask = frozenset(j for j,t in deadlines if t==robot and j>i)
                if mask:
                    options.append(mask)
        for options in slots.values():
            states |= {seen | mask for seen in states for mask in options}
        total += max(map(len,states))
    return total

for replay in result:
    replay['maximum'] = maximum(replay['games'])
json.dump(result,sys.stdout)

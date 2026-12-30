"""Exercise the CLI with synthetic invitations only. No network or publishing."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile


def write(path, data):
    path.write_text(json.dumps(data))


def fixture(year, day):
    code = f"TEST{day:02}"
    date = f"{year}-11-{day:02}"
    teams = list(range(1, 13))
    # Include an actual declined invitation, plus four accepted choices.
    choices = [
        dict(lead=1, team=10, declined=True, available=teams[1:]),
        dict(lead=1, team=9, declined=False, available=teams[1:8]+[11,12]),
        dict(lead=2, team=8, declined=False, available=[3,4,5,6,7,8,11,12]),
        dict(lead=3, team=7, declined=False, available=[4,5,6,7,11,12]),
        dict(lead=4, team=6, declined=False, available=[5,6,11,12]),
    ]
    games, schedule = [], []
    for i in range(15):
        n = i + 1
        lineup = [teams[(i//3 + i%3*4 + k) % 12] for k in range(4)]
        stations = ["red1", "red2", "blue1", "blue2"]
        schedule.append(dict(matchNumber=n, teams=[dict(teamNumber=t, station=s)
                                                    for t,s in zip(lineup, stations)]))
        games.append(dict(id=dict(season=year,event=code,level="qual",series=0,number=n),
                          eventName=code,timing=dict(start=n*60,posted=n*60+30,
                          indeterminate=False,unknownModification=False),
                          players=[dict(team=t,station=s,surrogate=False) for t,s in zip(lineup,stations)],
                          redPoints=100+i,bluePoints=95,result=1,redComponents={},blueComponents={}))
    history = dict(season=year,code=code,end=date,teams=teams,choices=choices,offense={},playoffWins=[])
    return dict(event=dict(code=code,dateStart=date,regionCode="USCA",typeName="QT"),
                checked=0,history=history,games=games,schedule=schedule,ranked=teams,
                captains=4,verified=year>=2025,issues=[])


with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    for season in range(2023,2027):
        folder = root / str(season)
        folder.mkdir()
        inventory = []
        for day in range(1,13):
            record = fixture(season, day)
            code = record["event"]["code"]
            write(folder / f"{code}.json", record)
            inventory.append(dict(season=season,code=code,status="verified" if record["verified"] else "history",
                                  teams=12,choices=5,games=15,issues=[]))
        write(folder / "inventory.json",inventory)
    subprocess.run([sys.argv[1]],env={**os.environ,"OUTREACH_CACHE":tmp,"OFFLINE":"true",
                   "PUBLISH_OUTREACH":"false"},check=True,stdout=subprocess.PIPE)
    for stage in ["third","final"]:
        metrics = json.loads((root / "report" / (stage+".json")).read_text())["metrics"]
        assert len(metrics) == 15
        assert all(v["recipients"] == 30 and v["events"] == 6 and v["total"] == 72 for v in metrics.values())
        assert metrics["G"]["covered"] == (66 if stage == "final" else 72)
        assert metrics["G"]["three"] >= metrics["G"]["first"]
    print("PASS synthetic four-season collection replay, two stages, declines, event splits and ablations")

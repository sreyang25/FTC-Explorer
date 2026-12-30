# Worldwide rankings

The app reads published lists from the existing Supabase project. GitHub Actions runs the publisher on macOS for Swift and Accelerate. The phone has no job trigger. Opening a profile still computes its event analytics, independently of the worldwide list.

## Activate before releasing the app

1. Apply both SQL files in [supabase/migrations](../supabase/migrations) in timestamp order to the app’s Supabase project. The app can read the published lists. The publisher uses a token-gated RPC limited to checkpoints and rankings. Keep the existing ftc-api function deployed with its current FIRST secrets.
2. Run [rotate_token.sql](rotate_token.sql) as one query in the Supabase SQL editor. Put the one-time result in the GitHub repository’s Actions secret named `RANKINGS_PUBLISHER_TOKEN`. Only its digest persists in the database. Rerunning the script invalidates the previous token. Never put the token in app code, source control or logs. No project-wide secret is needed. The app and publisher share the same public URL and publishable key in ProjectEndpoint.swift.
3. Enable Actions and merge the [workflow](../.github/workflows/rankings.yml) and sources into main. The first push of the workflow starts the current season import. For a manual import choose **Publish FTC rankings** and leave season blank for the current year or specify a historical start year. The selector uses published seasons only. Wait for a successful publication before distributing the app.
4. Confirm four rows per published season and a populated NP list in Supabase.

```sql
select season, metric, to_timestamp(published), events, jsonb_array_length(rows) as teams
from public.world_rankings order by season desc, metric;
```

On a fresh install open Rankings before any profile. Check each metric, open a team, and check the year when returning from a historical profile. A device without a prior download requires a network connection. No initial publication means there is no leaderboard to show.

## Updates

Every two hours the workflow requests FIRST's current season through the existing proxy. GitHub can delay scheduled jobs. The initial import reads every eligible event and can take time. Budget for macOS runner minutes and Supabase requests. Subsequent jobs recheck newly listed events and events through three days after the end date, retry empty events daily, and revisit older events after 14 days for corrections. Run manually with **rebuild** after changing the solver or to force an immediate full recheck.

Checkpoints are keyed by season and uppercased event code. A failed request is retried for transient failures. A failed run leaves the previous published lists intact. Inspect the Actions log for failing codes and rerun after resolving the upstream problem. A 404 or empty results feed with no prior ratings means an event has no published data. Missing scores never count as zero. A season with no usable NP ratings cannot overwrite an existing leaderboard.

## Method

For completed, valid four-team qualifications, the shared Swift least-squares solver estimates each team's contribution. The NP target is the alliance final score less the fouls committed by the **opposing** alliance. The 2025 and 2026 phase targets are independent FIRST `autoPoints` and `teleopPoints` subtotals. DPR uses the opponent's final score. It estimates opponent scoring, which also depends on partners and schedule.

The publisher selects the highest qualifying estimate per team separately for each offensive metric and the lowest for DPR. It retains that event's match count and valid alliance observation count. Exact ties share a rank, then display by team number. The NP percentile is 100 × (field size − rank + 1) / field size for at least two teams. The field includes only teams with a valid NP estimate. A profile's selected event OPR includes fouls, so its value can differ from the team's best NP estimate.

This follows the best-event convention in [FTCScout's Quick Stats description](https://scout.vcsilvercircuits.com/blog). Results can differ because the local model excludes incomplete or flagged lineups, unstable fits and samples under three appearances, and FIRST's event list may differ from FTCScout's eligible events. Kickoffs, volunteer signups, demos and future events are skipped.

## Learning alliance draft preferences

The app also includes a separate [accepted-partner experiment](../tests/alliance/AcceptedDrafts.md) trained on public FIRST results from DECODE and BIOBUZZ. It is optional and works offline once the event data is loaded. It does not supply invitation records to the publisher.

The separate **Learn FTC alliance selections** workflow uses the same FIRST proxy, Swift qualification loader, and publisher credential. Its daily run starts at 08:43 UTC. A failure leaves the leaderboard job independent. The phone reads a small aggregate model and never needs access to private draft checkpoints.

1. Complete the rankings setup above, then apply `20261226000100_draft_models.sql` in the same Supabase project. Deploy the current `ftc-api` function with its tournament routes. No new secret is required.
2. Build locally with `sh rankings/build.sh "$TMPDIR/ftc-drafts" drafts` to check the job without contacting Supabase. Running this binary with the publisher token writes to the existing project.
3. Run **Learn FTC alliance selections** for 2026 or wait for its scheduled run after merging. The default 2026 job refreshes both DECODE (2025) and BIOBUZZ (2026). Choosing 2025 on its own prepares private DECODE checkpoints and stops before model publication. Use **rebuild** after changing feature extraction or draft reconstruction. Keep the publisher token out of the iOS app and logs.
4. Review the workflow counts, rejected log formats, held-out San Jose results, and validation metrics. The job backfills an eligible snapshot for each tournament end date using only events finished by that date. It checks the public read for every published model. This query shows published cohorts.

```sql
select season, level, captains, through, to_timestamp(published) as published_at,
       model->>'selected' as model_type, model->>'priorEvents' as decode_events,
       model->'validation' as biobuzz_holdout, model->'currentOnly' as biobuzz_only
from public.draft_models
order by published desc;
```

The job checks completed, single-division events worldwide. It caches each event's choice sets behind the publisher RPC, retries empty samples after three days and refreshes successful samples after fourteen days. It never substitutes final pairings for a missing invitation log. Deployment requires the proxy's alliance selection endpoint. The final alliances feed allows an extra check when available.

The job matches events by competition level and number of alliance captains using each season’s rules. Checkpoints include the season so repeated event codes remain distinct. Training compares within-event ranks and OPR percentiles across seasons. Only DECODE tournaments ending before the BIOBUZZ training block can contribute. Model selection and final validation use later, separate BIOBUZZ events. The job logs DECODE contributions and the BIOBUZZ-only comparison. It only publishes validated BIOBUZZ models.

San Jose QT #1 (`2026/USCANOSJQ`) stays outside every fit. Its separate retrospective evaluation uses the latest eligible model trained through a date before San Jose started. Each invitation log line gives the position of the actual choice among the remaining candidates, with a range for ties. These ranks evaluate which team the captain invited, including invitations that were declined.

Each accepted version records its last training date and server publication time so historical readers can exclude later records and corrections. The app retains scenario-based estimates when no eligible model exists.

## Incoming invitation training

**Train FTC outreach** is independent of the two-season draft simulator above. It inventories every season listing from 2023 through 2026. The four collection jobs use the public FIRST proxy. Apply `supabase/migrations/20261227000100_outreach.sql` after the original rankings setup for publication. The trainer uses the existing publisher credential. The app reads only snapshots published before the analysis cutoff and trained through a date before the tournament starts. Until a compatible snapshot exists, the app ranks simulated incoming offers separately from scouting candidates.

For a local run without publishing, use the following commands from the repository root on macOS.

```sh
export OUTREACH_CACHE="$TMPDIR/ftc-outreach-v1"
sh rankings/build.sh "$TMPDIR/outreach" outreach
python3 tests/alliance/outreach_replay.py "$TMPDIR/outreach"
"$TMPDIR/outreach"
```

Set `OFFLINE=true` to retrain from all four cached inventories. Set `REBUILD=true` to refresh completed events. Publication requires both `PUBLISH_OUTREACH=true` and the publisher credential. Each run stages versioned historical data before making either model visible.

To retry transient errors in the four local inventories without re-downloading the seasons, run the outreach binary with `REPAIR_OUTREACH_CACHE=true` and the existing `OUTREACH_CACHE`. It exits after the repair. For an offline publication run, set `OUTREACH_REPORT` to a new folder if you want to preserve the original reports. The publisher verifies that the app's public RPC returns each published model and its history.

With `OFFLINE=true`, set `OUTREACH_REPLAY_EVENT` to a verified event such as `2026/USCANOSJQ` to export `OutreachReplay.json`. This refits both stages on events that ended strictly before the target event started. Selection Helper can load this separate resource and label its draft as a historical replay.

Inspect the workflow's `outreach-report` artifact or the cache's `report` directory.

- `coverage.json` lists each season and event code, record counts, missing resources and collection failures. The collector keeps distinct divisions and skips redundant aggregates. Older multi-round lineups and explicitly identified invitations supply directional history. Scrimmage attendance alone provides no evidence of a voluntary choice.
- `third.json` and `final.json` score incoming offers including declines. Only verified invitation traces provide labels. Every recipient in those traces counts, including missing predictions. Third-match replay uses the posted qualification prefix, with scheduled lineups for future matches. FIRST may update records overnight. Historical results and schedules can reflect later corrections, so this replay approximates the original decision and flags updated records in coverage. A missing schedule or unverifiable prefix counts as a missed prediction. The app updates this stage as further matches arrive.
- Performance history starts in DECODE. Earlier events contribute recurring choices, co-attendance and playoff evidence. A and B use ranks and then OPR. C adds performance, context, and simulated draft features. D, E and F add relationship history from the current season, DECODE onward and CENTERSTAGE onward respectively. G adds competing relationships. Compare C with F and G on the same events, including the repeat-pair subgroup. The trees variants add gradient-boosted decision stumps to regularized logistic regression.
- Training uses expanding chronological blocks and reserves the last quarter of event start dates for confirmation. The simulator reference uses 48 draws from the app's draft engine on the reconstructed field. Its inputs omit manual scenarios, awards and published preference models. The training gate requires improvement in at least one hit rate without reducing the other or increasing Brier error, on both tuning and confirmation, with at least six confirmation events and 30 recipients. The separate accuracy goal requires **both** hit rates above 80% at **each** stage. Intervals resample whole tournaments.
- A confirmed variant is refitted on all eligible labeled events, including San Jose. The legacy simulator's separate San Jose evaluation remains intact. No accepted-only alliance is scored as an invitation. Predictions are recorded for the held-out baseline and selected variant. False positives count nonrecipients shown any suggestion, so read them alongside coverage.

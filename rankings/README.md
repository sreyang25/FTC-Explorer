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

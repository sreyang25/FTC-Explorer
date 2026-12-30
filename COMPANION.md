# Competition companion

Choose **Home → Choose my team**. Home finds the team’s events. Tap another event under My events, or use **Explore → Events → Download & open in Home**. Pull to refresh. Home keeps the selected event for that team until another is chosen. On-device data includes published lineups, scores, prediction summaries for your upcoming matches when available, scouting reports and plans. Check the feed timestamps before relying on a download.

**Compete** opens the match list, scout queue, war room, simulations and clips. In War room, use **Simulate from saved event** for offline selection. The online simulator has more information about other events, eligibility and awards. In a match, tap a robot to review evidence or save an observation. A question mark means unknown. Scouting defaults to one person and reserves your matches and two preceding matches. In Team, adjust the available count via Scouting reports.

**Team** includes a passport, private practice logs, workspaces and contribution controls. Only share approved details via the passport QR. Plans are schematic and cannot establish real clearance. Imported clips stay on this device. Use authorized direct HTTPS media or import an interval from Files. URLs for ordinary video webpages may require opening the original source. Clip tags are personal bookmarks. They do not verify public observations.

## Server activation

The SwiftUI app can save reports offline before the backend is available. The existing public API key cannot deploy tables or functions. Use an authenticated administrator on the same Supabase project as ProjectEndpoint.swift. Validate in staging before production.

1. Apply `supabase/migrations/20261229000100_scouting.sql`. Keep the scouting schema outside the exposed REST schemas. Enable anonymous sign-ins in Supabase Auth. Sessions are device-bound. Keep workspace invitation codes private. Rotating the code invalidates new joins with the old code. Remove a former member by deleting their row in scouting.members.
2. Keep the existing FTC_API_USERNAME and FTC_API_TOKEN secrets. Add a random SCOUT_RECHECK_TOKEN as an Edge Function secret. Deploy `supabase functions deploy scout-submit --no-verify-jwt` for the linked project. The handler authenticates each normal request against Auth before binding its author, and accepts only the separate server secret for maintenance. Never distribute a service key or maintenance secret to clients.
3. Schedule a server-side POST to the deployed scout-submit endpoint every 15 minutes with the secret in the x-recheck-token header. Do not put the token in URLs or logs. Each call rechecks up to 20 reports. Monitor pending queue age and increase frequency when needed. Matching clients also retry pending submissions while foregrounded.
4. Verify a workspace's team affiliation independently with a mentor or organizer. Inspect the owner and team in scouting.spaces. Set verified to true for that specific workspace only. The partial unique index permits one verified workspace per team. Anyone can create an unverified workspace. Solo and unverified contributions alone cannot publish claims.
5. Confirm the two-device checks below. Keep contributions off during public rollout until the Auth, review, withdrawal and abuse controls are operational.

## Evidence handling

The server allowlists categorical facts and binds them to a season, event, tournament level, playoff series, match and robot. Personal notes, passport, practice logs, route sketches, clips and shortlists are not sent to the contribution service. With contributions off, structured reports can still sync privately to a connected workspace. Turning contributions off does not revoke past reports. Use Team’s withdrawal action or withdraw one report from Scouting reports.

An organizer can verify a specific fact against a recording or official robot-specific evidence in scouting.reviews. Use an existing report's exact season, event, match, team, capability and played fields. Set value to the reviewed categorical value, and record a private source reference. A null value suppresses a disputed claim. Remove an obsolete review to restore automatic aggregation. Never identify a student's behavior in a review.

A single verified team counts once. Two verified teams, authors and owners are required for corroboration. Contradictory eligible values suppress that fact. Self-reports do not count. Contributors below 80% agreement after ten independently reviewed facts do not contribute public votes until reviewed agreement recovers. This threshold is provisional. The public read function returns only per-match summaries. Private local displays may include unverified evidence, labeled separately. No scouting data enters the numerical predictor or published worldwide rankings.

## Verification

With Xcode selected, run these from the repository root.

```sh
sh tests/run_companion_checks.sh
sh tests/run_swift_checks.sh
sh tests/run_ask_checks.sh
sh tests/alliance/run.sh
sh tests/predictor/run.sh
node tests/scouting.mjs
```

The companion replay uses two checked-in events and, if present, one qualifier per region from the local 2026 outreach archive. It strips scores, actual starts and outcomes before running assignments. A separate exhaustive subset calculation finds the maximum coverage given the same availability rules. This is schedule coverage, not a measurement of scout accuracy or speed.

The server tests run with Node 24 and mock the Edge handler’s network requests. Set PGLITE_MODULE to the absolute path of a local PGlite distribution’s dist/index.js to include the disposable PostgreSQL tests. No production credentials are used.

### Device pilot

- Create a workspace, join from a different device and rotate the invitation. Verify that nonmembers cannot read reports and that old codes cannot be reused.
- Save a report offline. Restart, edit, reconnect and verify one latest revision and no notes on the second device. Withdraw it while disconnected, reconnect and replay an older upload. Confirm it cannot reappear.
- Test two verified teams reporting the same match, disagreement by a third, a corrected FIRST result and a withdrawn source. Refresh profiles after each change.
- Compare saved and live lineups, standings and score breakdowns before and after airplane mode. Check repeated playoff numbers, stale feeds, lineup replacements, device time zones and interrupted downloads.
- Test the match brief and scouting controls with VoiceOver and large text on iPhone and iPad. Time the 30-second brief and ten-second observation goals with actual teams.
- Measure repeat usage and willingness to pay separately. Keep FIRST data noncommercial under [FIRST’s terms](https://ftc-events.firstinspires.org/services/API).

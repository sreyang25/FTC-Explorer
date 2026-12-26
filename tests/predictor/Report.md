# FTC Explorer Week 7 Match Predictor

Classic TrueSkill remains the provisional app outcome model. The checked-in archive supports **0 of 13 strict held-out forecasts**. Posted-time sensitivity covers 13 score targets and 12 targets with a known official outcome or a decisive recorded score. It covers one event per season, with only playoffs in the holdout. It cannot establish general calibration or support promoting another model.

## Historical data and cutoff

The predictor uses the selected season and the union of events listed for the selected teams. It uses all eligible completed qualifications and playoffs at those events, including opponents, partners, and surrogate appearances. The app reports included events, failed event or breakdown loads, eligible matches, team appearances, and missing or excluded records. The predictor shares the app’s event, match, score, schedule, team, and ranking caches. It loads at most four competition feeds concurrently per predictor request and releases superseded requests when their last consumer leaves. Rankings shown in the picker or coverage are display context.

The app and replay call one Swift engine. The cutoff and target identity constrain the input before ratings, experience, scoring, OPR, or any residual fit. The nested residual replay also excludes the outer target. In replay, the event union comes from prior attendance evidence and the known target event. The current app uses timestamped team event-list responses for attendance. Exact match identity includes season, event code, tournament level, series, and match number. The importer reuses the existing breakdown join, collapses identical duplicates, and counts invalid, incomplete, conflicting, ambiguous, and explicitly flagged records. A tied playoff score can be retained for scoring while its winner is unavailable. If the result omits winner flags, a separately observed playoff schedule can supply an explicit winner when the identity, score, and lineup agree.

FIRST times are interpreted in the event’s timezone. Actual start, completion when supplied, initial publication, modification, and app observation time are separate fields. Strict replay requires proof that the exact version was observed before the cutoff. The result, score details, and supplemental winner flags each keep their own receipt evidence. The checked-in capture is a retrospective export without in-event receipt times. Posted-time sensitivity treats the match-result payload as available from its initial posting and still requires separate timing evidence for score details and supplemental schedule results. [FIRST API documentation](https://ftc-events.firstinspires.org/api-docs/index.html)

## Model implementation

- **Classic TrueSkill** uses per-team Gaussian skill with initial mean 25, standard deviation 25/3, performance noise 25/6, and dynamics noise 25/300. Alliance performance combines all participating uncertainties. Observed win, loss, and draw intervals give truncated-normal updates. The tail calculation uses a scaled conditional density to avoid underflow in large upsets and unlikely draws. The draw margin uses earlier known outcomes with a smoothed draw rate. Both 1v1 and 2v2 comparisons use these distributions. [Herbrich, Minka, and Graepel](https://www.microsoft.com/en-us/research/wp-content/uploads/2007/01/NIPS2006_0688.pdf)
- **FTC candidates inspired by TrueSkill 2** include continuous margins, phase observations, additive category observations, experience-dependent drift, and consistency-dependent error estimates. Signed lineups account for teammate and opponent participation. The scoring candidates use phase subtotals or additive leaves in each fit. Missing detail triggers the continuous-margin fallback. Halo’s individual performance measurements, squads, and cross-mode inputs have no direct equivalent in these alliance-level responses. [Minka, Cleven, and Zaykov](https://www.microsoft.com/en-us/research/wp-content/uploads/2018/03/trueskill2.pdf)
- **Temporal candidates** compare a forward filter with prefix-only Through Time. Both allow variance growth with elapsed time. The batch variant smooths only within the available prefix and runs in replay. The data support neither a dependable temporal advantage nor additional FTC feature selection. The app retains classic provisionally. [Dangauthier et al.](https://www.microsoft.com/en-us/research/wp-content/uploads/2008/01/NIPS2007_0931.pdf) · [Microsoft Infer.NET implementation](https://github.com/dotnet/infer/blob/main/src/Tutorials/ChessAnalysis.cs)
- **Alliance scores** use a season intercept plus ridge-shrunk team offense and opposing defense. When all rows have valid foul values for both alliances, the model separately fits earned points and awarded fouls. Otherwise the headline fit uses every eligible final score. The shared field map covers official BIOBUZZ and DECODE categories. In the saved records, the mapped leaves equal the phase subtotals in all 64 BIOBUZZ and 52 DECODE alliance observations. The scoring display retains missing values, uses nonnegative estimates, and reconciles rounded categories, phases, foul points, and unallocated points to the alliance total. Individual score estimates extrapolate from 2v2 data and have no displayed interval.
- **Score probabilities** use up to 48 earlier games, each replayed at its own cutoff. Each residual requires eight prior games and earlier appearances for all four robots. Twelve residuals enable a distribution. The estimator computes actual minus predicted margin, orients residuals consistently by sorted lineups so alliance reversal mirrors the distribution, then centers and shifts them to the displayed expected margin. Fractional mass goes to adjacent integer margins. Win chances, the draw chance, the chart, and the central 80% interval use the same mass. The TrueSkill chart separately shows Gaussian performance in skill units. The app displays **Models disagree** when either alliance’s unrounded win probabilities differ by at least 25 percentage points. This threshold is configurable and used for display. The estimated score card separately identifies opposing TrueSkill and average-score leaders, including when residual history is too sparse for score-model win chances.

## Replay protocol and audit

Run the Swift suites with Xcode Beta selected.

```sh
export DEVELOPER_DIR='/Applications/Xcode Beta.app/Contents/Developer'
sh tests/run_swift_checks.sh
sh tests/predictor/run.sh
```

The replay uses [matches.json.gz](matches.json.gz), SHA-256 `e75d8bfddbd335559c3a102b37f263544db880a70f677f705efd8eb722f6d35d`. It accepts an alternative array in the same gzip format. Optional provenance fields are `resultsObserved` and `detailsObserved` (keyed by `qual` or `playoff`) plus `playoffSchedule` and `playoffScheduleObserved`. Observation times are UTC Unix seconds.

| Season | Event | Initial train | Development | Holdout |
|---|---|---:|---:|---:|
| 2025 DECODE | USCANOSJQ4 | 15 | 5 | 6 |
| 2026 BIOBUZZ | USCANOSJQ | 19 | 6 | 7 |

The split keeps equal starts together. Development chooses the score penalty by margin MAE from 2, 6, and 18 when at least five scored forecasts are available. The provisional default is 6. A selected penalty takes effect at the holdout boundary, so older walk-forward residual forecasts use the previously fixed value. OPR fits prior qualifications only and uses development forecast errors for its probability distribution. Model selection requires at least 20 covered development outcomes on the same targets. Neither season meets that minimum. The report gives separate denominators for outcome, score, and interval metrics and prints paired baseline coverage.

The original implementation at `449fd48` was run against the saved data for BIOBUZZ `USCANOSJQ`, series 2, match 1, Upper Bracket Round 1 Match 2, November 21, 2026. Red was #20373 and #18715, and Blue was #22994 and #7641. Blue won **76–58**.

| Legacy audit scenario | Prior records used | Blue win | Red–Blue estimate |
|---|---:|---:|---:|
| Full export, including the target result | 32 | 78% | 67–65 |
| Full export, target removed | 31 | 70% | 70–62 |
| Initial-posting replay | 26 | 76% | 63–68 |
| Strict pre-match replay | 0 | Unavailable | Unavailable |

The first two legacy figures use post-cutoff records. The corrected engine returns **unavailable** in strict mode and **76.38% Blue, 63–68 Red–Blue** in posted-time sensitivity. A saved-data regression changes the target’s result and verifies that the earlier forecast stays identical.

## Held-out results

Strict coverage was **0/6** for DECODE and **0/7** for BIOBUZZ across the model and baseline comparisons. Strict development had **0/5** and **0/6** labels available by freeze. The replay withholds accuracy, calibration, and score errors for these groups.

**Posted-time sensitivity — outcomes**

| Model | DECODE accuracy / Brier / log loss (n = 6) | BIOBUZZ accuracy / Brier / log loss (n = 6) |
|---|---:|---:|
| Classic TrueSkill | 50.0% / .568 / .796 | 83.3% / .196 / .368 |
| Continuous-margin FTC candidate | 66.7% / .438 / .637 | 83.3% / .414 / .615 |
| Phase, category, experience, and consistency candidates | 66.7% / .438 / .637 | 83.3% / .414 / .615 |
| Temporal forward filter | 50.0% / .568 / .796 | 83.3% / .196 / .368 |
| Prefix-only Through Time | 66.7% / .582 / .834 | 83.3% / .197 / .365 |
| Score-margin distribution | 83.3% / .377 / .580 | 83.3% / .439 / .632 |
| 50/50 replay blend | 66.7% / .461 / .672 | 100% / .295 / .485 |
| Pre-match OPR | 66.7% / .453 / .646 | 91.7% / .111 / .207 |
| Empirical outcome frequencies | 66.7% / .489 / .720 | 66.7% / .498 / .723 |

No held-out prefix supplied historically verified phase or category observations, so the four component variants all fell back to the continuous-margin candidate. The score distribution had lower Brier and log loss than classic and OPR in DECODE. OPR had the lowest Brier and log loss in BIOBUZZ. The replay blend’s perfect BIOBUZZ accuracy spans six outcomes and came with higher log loss than classic and OPR. These comparisons do not establish that advanced features or blending improve general predictions.

**Posted-time sensitivity — scores**

| Model | DECODE alliance MAE / margin MAE (n = 6) | BIOBUZZ alliance MAE / margin MAE (n = 7) |
|---|---:|---:|
| Regularized score model | 34.92 / 36.83 | 40.21 / 46.71 |
| Pre-match OPR sum | 26.86 / 39.21 | 27.90 / 44.17 |
| Historical alliance mean | 64.68 / 44.33 | 46.89 / 47.57 |

OPR had lower alliance-score MAE on the shared sample in both seasons. The regularized model had lower margin MAE in DECODE. For the regularized model, predicted minus actual margin averaged +26.83 and +3.57 points. Its central 80% interval covered 5/6 DECODE and 4/7 BIOBUZZ results. OPR covered 5/6 and 4/7. Development picked penalties of 2 and 18 respectively in the sensitivity run. Strict validation retained the default of 6.

[Full replay output](results.txt) includes three-class accuracy, multiclass Brier score, log loss with a finite floor, per-class calibration bins, predicted and observed outcome frequencies, margin bias, and paired comparisons and denominators by season, tournament level, and experience.

## Verification and file inventory

- **Historical checks.** The saved FIRST-response competition checks passed for team directory pages and historical lookup, event and schedule decoding, all 32 BIOBUZZ score joins, team 7641’s results, OPR, DPR, component OPR, and rankings publication. The replay’s saved-data test verifies target-result invariance.
- **Synthetic checks.** The predictor suite tests reference TrueSkill updates and extreme tails, sparse and extensive histories, 1v1 and 2v2, season isolation, score hierarchy, foul fallback, missing fields, surrogate and exclusion counts, repeated playoff IDs, official winner timing, DST, the cutoff boundary, timestamped attendance, residual mean and normalization, alliance reversal, disagreement, and invariance under changing the target, future results, future score details, future events, or future qualification inputs to OPR. It also tests the effective date of a tuned penalty.
- **Build and interactive verification.** Xcode Beta 27.3 compiled and linked all app Swift sources for arm64 iOS Simulator using cached package artifacts. The full Xcode scheme build exited with code 134 before emitting compile steps. CoreSimulator returned a service connection refusal after retry, and the GUI host was unavailable. Compact and large iPhone interaction, colors, Dynamic Type, VoiceOver, and UI smoke testing remain unverified.
- **Limitations.** There is no season-wide archive or in-event capture in the supplied fixture. Receipt evidence in the app is held in its response caches; historical range support depends on there having been enough timely observations. A forfeit can be classified only when the source supplies an explicit indicator or another excluded lineup status. The holdout contains no qualification games, and an equal-score BIOBUZZ playoff has no recorded winner flags. No 1v1 outcomes or score intervals are historically validated.

| Files | Changes |
|---|---|
| `PredictorData.swift`, `PredictorEngine.swift` | Normalization, availability, shared forecast, OPR and residual distribution |
| `PredictorSkill.swift`, `PredictorScores.swift` | Skill updates, replay candidates, score fits and reconciliation |
| `CompetitionModels.swift`, `CompetitionStore.swift`, `EventService.swift`, `FTCAPIService.swift`, `PredictorService.swift` | Timestamped cache access, loader, season validation, and competition decoding |
| `ContentView.swift`, `MatchPredictorView.swift` | Predictor bottom tab, text-only team picker and alliance slots, forecast cards, charts, and coverage |
| `tests/predictor/Checks.swift`, `Replay.swift`, `run.sh`, `Report.md`, `results.txt` | Regression checks, replay, runner, and delivery report |

The checked-in snapshot and the local `ProjectEndpoint.swift` were preserved.

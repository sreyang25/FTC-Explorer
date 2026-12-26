# Match Predictor implementation and validation

Classic TrueSkill is the provisional in-app model. The strict replay had **zero held-out matches with usable prior results**. There is insufficient evidence to select a calibrated winner across FTC events. The UI labels forecasts experimental and suppresses a forecast when a selected team has no eligible appearances.

## Reproduce the comparison

From the project root, run the following with full Xcode selected.

```sh
export DEVELOPER_DIR='/Applications/Xcode Beta.app/Contents/Developer'
sh tests/predictor/run.sh
sh tests/run_swift_checks.sh
```

The compressed snapshot contains saved FIRST API responses from the app's existing competition checks, captured December 24, 2026. The replay reads the included data offline. It accepts an alternative gzip-compressed array with the same event, season, matches, and details fields. Its SHA-256 is `e75d8bfddbd335559c3a102b37f263544db880a70f677f705efd8eb722f6d35d`. The implementation started from revision `896b5f7`. The snapshot and Swift source alongside this report define the replay version.

| Season | Event | Train | Development | Held out |
|---|---|---:|---:|---:|
| 2025 DECODE | USCANOSJQ4 | 15 | 5 | 6 |
| 2026 BIOBUZZ | USCANOSJQ | 19 | 6 | 7 |

All 58 records passed lineup and chronology checks. Each season has one event. The replay uses the matches sorted by actual start and sets boundaries at the 60th and 80th percentiles, keeping equal starts together. For each target it constructs the union of events known for its teams in the snapshot, includes opponents and partners, and fits every candidate to that prefix. Team experience counts prior appearances within the sample. The development fold calibrates the OPR-margin scale. The score model's ridge penalty of 6 and other candidate hyperparameters are fixed experimental defaults. There was insufficient strict development data to fit them.

## Historical results

In strict replay a record becomes usable after the later of posting and modification. Both saved event exports contain final records modified after play. At each of the 13 held-out starts every candidate had only its initialization. Production would withhold all 13. The table describes the raw classic prior for auditability. Fractional accuracy gives equal credit to tied most-probable outcomes.

| Strict prior | Held out | Accuracy | Multiclass Brier | Log loss |
|---|---:|---:|---:|---:|
| 2025 classic | 6 | 50.0% | 0.500 | 0.704 |
| 2026 classic | 7 | 42.9% | 0.638 | 1.246 |

The strict historical-average and OPR baselines had zero score coverage. A uniform three-class baseline had Brier 0.667 and log loss 1.099. The 2026 classic prior assigned roughly 1.1% to draws and observed one in seven. One draw materially changes this small sample's log loss.

**Posted-time sensitivity analysis.** This separate run assumes the final version of each record was available at its initial posting. Later corrections could violate that assumption. All methods used identical target matches and strictly earlier posting times. OPR used earlier qualifications exclusively, including for playoff forecasts.

| Method | 2025 accuracy | Brier | Log loss | 2026 accuracy | Brier | Log loss |
|---|---:|---:|---:|---:|---:|---:|
| Classic TrueSkill | 50.0% | .568 | .796 | 71.4% | .427 | 1.115 |
| FTC observed score margin | 66.7% | .438 | .637 | 71.4% | .542 | 1.218 |
| FTC phase observations | 83.3% | .423 | .619 | 71.4% | .549 | 1.217 |
| FTC category observations | 83.3% | .423 | .619 | 71.4% | .549 | 1.217 |
| Phase plus experience-dependent drift | 83.3% | .425 | .621 | 71.4% | .553 | 1.226 |
| Phase plus consistency-dependent noise | 83.3% | .422 | .619 | 71.4% | .547 | 1.225 |
| Temporal forward filter | 50.0% | .568 | .796 | 71.4% | .427 | 1.115 |
| Prefix-only Through Time | 66.7% | .582 | .834 | 71.4% | .420 | 1.105 |
| Pre-match OPR margin | 83.3% | .354 | .546 | 71.4% | .407 | .973 |
| Historical outcome frequencies | 66.7% | .489 | .720 | 57.1% | .630 | 1.124 |

| Score model | 2025 alliance MAE | 2025 margin MAE | 2026 alliance MAE | 2026 margin MAE |
|---|---:|---:|---:|---:|
| Regularized offense and defense | 44.08 | 38.17 | 35.29 | 45.43 |
| Pre-match OPR sum | 26.86 | 39.21 | 27.90 | 44.17 |
| Historical alliance mean | 64.68 | 44.33 | 46.89 | 47.57 |

OPR achieved lower Brier and log loss in both posted-time holdouts. It had full qualification scoring evidence available by these playoff starts. Classic sees only outcomes, and its low draw probability was costly in BIOBUZZ. Adding categories produced essentially the same probabilities as phase totals here. Breaking down the same point total supplies limited independent evidence. The phase model and experience variants showed no consistent gain across the two seasons.

All holdout matches were playoffs. The least experienced participant had 5–14 prior appearances in every posted-time holdout. There are no held-out qualification or 15+ examples here, and only one event per season precludes event-clustered intervals. The replay prints per-class calibration counts, predicted and observed frequencies in five fixed bins, paired OPR comparisons and all nonempty experience and level strata. See [complete replay output](results.txt).

## Models and UI

- **Classic.** A team's prior mean is 25 with standard deviation 25/3. Per-robot performance noise is 25/6 and dynamic noise is 25/300. Gaussian alliance differences yield the three probabilities. Moment matching against the observed win, loss or draw interval updates each team in proportion to skill variance. The running draw frequency uses 0.5 prior draws in 20 prior matches. [Original paper](https://www.microsoft.com/en-us/research/wp-content/uploads/2007/01/NIPS2006_0688.pdf)
- **FTC adaptation.** The continuous-margin variant observes a noisy signed alliance score difference. The phase and category variants infer per-team component skills from signed lineups, model awarded fouls separately, and infer total-margin noise from summed pre-match residuals, retaining cross-component error covariance in the margin. Both subtotals and their leaves are never independently supplied to a single update. Missing required breakdown fields trigger the margin candidate for that prefix. The experience variant allows larger skill drift early. The consistency variant shrinks team-specific squared forecast errors toward the sample mean. These models have alliance observations and approximate marginal team uncertainties. Repeated partners limit identifiability. [Microsoft TrueSkill 2 report](https://www.microsoft.com/en-us/research/wp-content/uploads/2018/03/trueskill2.pdf)
- **Temporal.** Each appearance has a latent Gaussian skill connected to the preceding appearance through variance growth of 0.25 per elapsed day. The forward filter and the batch candidate use identical outcome factors. Batch inference passes messages in both directions inside the historical prefix, stopping after 12 sweeps or a site-change tolerance of 0.000001. Results beyond the target cutoff cannot influence earlier forecasts. [Through Time paper](https://www.microsoft.com/en-us/research/wp-content/uploads/2008/01/NIPS2007_0931.pdf) · [Microsoft implementation reference](https://dotnet.github.io/infer/userguide/Chess%20Analysis.html)
- **Scores.** Ridge regression estimates offense, opposing defense and a sample mean from historical alliance totals. Awarded penalties are fitted separately when present. Phase and leaf estimates use the app's existing season map. Proportional allocation and largest-remainder rounding reconcile the displayed hierarchy, with unmatched points shown as unallocated. The score-margin histogram needs at least 12 earlier walk-forward residuals. One-team score estimates scale down the alliance intercept and use one robot's effects. There is no 1v1 accuracy sample.
- **Interface.** Predictor is the fourth bottom tab, after Events. Native tab overflow may group the later Community and Profile destinations. The two alliance sizes share a search picker and prevent duplicate active teams. The main chart uses the skill distribution, with a draw band, an even-performance line and a selectable skill axis. The expandable score chart uses FTC points. Coverage and uncertainty are visible separately.

## Files and verification

Created six feature and test areas: the predictor view, data normalization, skill engine, score engine, store integration, and the replay suite in this directory. App source files are `MatchPredictorView.swift`, `PredictorData.swift`, `PredictorSkill.swift`, `PredictorScores.swift`, and `PredictorService.swift`. Changed `ContentView.swift` for navigation, `CompetitionStore.swift` for cached directory pages, and `TeamRatings.swift` to share its component definitions. A stray local top-level literal in `ProjectEndpoint.swift` was retained as a comment so compilation could proceed. The existing rankings publisher now supplies the optional team name as nil when constructing a row, fixing a pre-existing compile failure in the regression suite.

Predictor checks cover reference updates, wins, draws, extreme tails, 1v1 and 2v2, sparse and extensive simulated histories, season isolation, future-result invariance, OPR cutoffs, alliance reversal, probability rounding and score reconciliation. Existing competition checks passed with saved FIRST responses, including team 7641's record, all 32 BIOBUZZ match breakdowns, OPR, DPR, component ratings, historical season handling, dashboard calculations, and rankings publication.

The complete Swift app sources compiled and linked against the iPhone Simulator SDK and cached package objects. Full Xcode scheme packaging and interactive device checks remain unverified. Xcode could not write its SwiftPM manifest cache inside the sandbox, and CoreSimulator was unavailable. Automatic approval for expanded access and the broader historical download timed out.

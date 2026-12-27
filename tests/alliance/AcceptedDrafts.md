# Accepted partners in DECODE and BIOBUZZ

Run `sh tests/alliance/run.sh` on macOS with Xcode. [AcceptedDraftChecks.swift](AcceptedDraftChecks.swift) fits the coefficients in [DraftLearning.swift](../../FTC%20Explorer/DraftLearning.swift) from [accepted-drafts.json](accepted-drafts.json) and checks the app's values and reported counts. No network or publisher token is needed.

## What the experiment predicts

Given the captain and previous completed picks, which other team will be that captain's partner? For each of the four seeds we remove the captain, score all remaining teams, then remove the actual partner. The published captain must be the highest remaining qualification seed. The candidate list can include a team that was absent or had already declined. The public pages do not identify those decisions. This experiment cannot estimate the probability of receiving an invitation.

The two features are qualification rank and event OPR, each scaled from worst (0) to best (1) within the field. The shared least-squares solver uses qualification final scores including fouls. Playoff scores never enter the estimates. A conditional logit with unit L2 penalty assigns each team a weight proportional to exp(2.0531 × rank percentile + 2.4221 × OPR percentile). The app uses full precision. A ten percentile point improvement corresponds to roughly 1.23× and 1.27× relative odds respectively, holding the other feature fixed. The effects overlap and the small difference between them is uncertain. They cannot establish what captains personally value.

The optional **Use DECODE + BIOBUZZ picks** switch appears in Strategy settings for subsequent single-division US BIOBUZZ qualifiers with four captains, final rankings and full-field OPR. Both event start and analysis cutoff must follow the fit. In this scenario the simulation draws completed pairs and omits the separate decline process. The default invitation model has its own training data and validation requirements.

## Evaluation

This convenience sample includes 456 qualifications and 88 accepted pairs. We used 11 DECODE and five BIOBUZZ tournaments through December 6, 2026 for training. All 24 picks at the remaining six BIOBUZZ events on December 12–13 were held out. San Jose QT #1 in 2026 was excluded from the entire experiment.

| Training data and features | Mean log loss ↓ | First | Top three |
| --- | ---: | ---: | ---: |
| Both seasons, rank | 2.009 | 8/24 | 16/24 |
| Both seasons, OPR | 2.058 | 8/24 | 13/24 |
| Both seasons, rank and OPR | 1.887 | 7/24 | 18/24 |
| BIOBUZZ only, rank and OPR | 1.968 | 6/24 | 18/24 |

The combined model gave more weight to the actual partners on average. Rank alone found one more first choice. Picks within each event depend on prior picks, and teams can recur across events. Six held-out events cannot establish calibration or generalization across regions. A separate diagnostic examines ordering among eventual partners. It uses knowledge of the final set, excludes the forced fourth choice and never enters app predictions.

## FIRST data

Each row in the fixture contains the season, event code, local event date, ordered qualification standings, captain/partner pairs in seed order and qualification games in match order. Each game stores two red team numbers, two blue team numbers and the two final scores. We checked qualification outcomes against published records, allowing extra appearances, and excluded fields with missing standings, conflicting captain order or visible disqualifications. The links below identify each FIRST source.

| Date | Event | Games | FIRST |
| --- | --- | ---: | --- |
| 2025-11-15 | USAZCHQ1 | 24 | [Standings](https://ftc-events.firstinspires.org/2025/USAZCHQ1/rankings) · [Scores](https://ftc-events.firstinspires.org/2025/USAZCHQ1/qualifications) · [Pairs](https://ftc-events.firstinspires.org/2025/USAZCHQ1/playoffs) |
| 2025-11-22 | USAZPHQ1 | 22 | [Standings](https://ftc-events.firstinspires.org/2025/USAZPHQ1/rankings) · [Scores](https://ftc-events.firstinspires.org/2025/USAZPHQ1/qualifications) · [Pairs](https://ftc-events.firstinspires.org/2025/USAZPHQ1/playoffs) |
| 2025-11-22 | USCANOSJQ1 | 18 | [Standings](https://ftc-events.firstinspires.org/2025/USCANOSJQ1/rankings) · [Scores](https://ftc-events.firstinspires.org/2025/USCANOSJQ1/qualifications) · [Pairs](https://ftc-events.firstinspires.org/2025/USCANOSJQ1/playoffs) |
| 2025-11-23 | USCANOSJQ3 | 15 | [Standings](https://ftc-events.firstinspires.org/2025/USCANOSJQ3/rankings) · [Scores](https://ftc-events.firstinspires.org/2025/USCANOSJQ3/qualifications) · [Pairs](https://ftc-events.firstinspires.org/2025/USCANOSJQ3/playoffs) |
| 2025-12-06 | USAZPHQ3 | 23 | [Standings](https://ftc-events.firstinspires.org/2025/USAZPHQ3/rankings) · [Scores](https://ftc-events.firstinspires.org/2025/USAZPHQ3/qualifications) · [Pairs](https://ftc-events.firstinspires.org/2025/USAZPHQ3/playoffs) |
| 2025-12-06 | USCANOSJQ5 | 18 | [Standings](https://ftc-events.firstinspires.org/2025/USCANOSJQ5/rankings) · [Scores](https://ftc-events.firstinspires.org/2025/USCANOSJQ5/qualifications) · [Pairs](https://ftc-events.firstinspires.org/2025/USCANOSJQ5/playoffs) |
| 2025-12-13 | USALHUQ3 | 20 | [Standings](https://ftc-events.firstinspires.org/2025/USALHUQ3/rankings) · [Scores](https://ftc-events.firstinspires.org/2025/USALHUQ3/qualifications) · [Pairs](https://ftc-events.firstinspires.org/2025/USALHUQ3/playoffs) |
| 2025-12-13 | USAZTUQ | 22 | [Standings](https://ftc-events.firstinspires.org/2025/USAZTUQ/rankings) · [Scores](https://ftc-events.firstinspires.org/2025/USAZTUQ/qualifications) · [Pairs](https://ftc-events.firstinspires.org/2025/USAZTUQ/playoffs) |
| 2025-12-13 | USCANOSJQ6 | 19 | [Standings](https://ftc-events.firstinspires.org/2025/USCANOSJQ6/rankings) · [Scores](https://ftc-events.firstinspires.org/2025/USCANOSJQ6/qualifications) · [Pairs](https://ftc-events.firstinspires.org/2025/USCANOSJQ6/playoffs) |
| 2025-12-13 | USCOLIQ | 29 | [Standings](https://ftc-events.firstinspires.org/2025/USCOLIQ/rankings) · [Scores](https://ftc-events.firstinspires.org/2025/USCOLIQ/qualifications) · [Pairs](https://ftc-events.firstinspires.org/2025/USCOLIQ/playoffs) |
| 2025-12-14 | USCANOSJQ7 | 20 | [Standings](https://ftc-events.firstinspires.org/2025/USCANOSJQ7/rankings) · [Scores](https://ftc-events.firstinspires.org/2025/USCANOSJQ7/qualifications) · [Pairs](https://ftc-events.firstinspires.org/2025/USCANOSJQ7/playoffs) |
| 2026-11-07 | USAZFLQ | 20 | [Standings](https://ftc-events.firstinspires.org/2026/USAZFLQ/rankings) · [Scores](https://ftc-events.firstinspires.org/2026/USAZFLQ/qualifications) · [Pairs](https://ftc-events.firstinspires.org/2026/USAZFLQ/playoffs) |
| 2026-11-14 | USALORQ | 20 | [Standings](https://ftc-events.firstinspires.org/2026/USALORQ/rankings) · [Scores](https://ftc-events.firstinspires.org/2026/USALORQ/qualifications) · [Pairs](https://ftc-events.firstinspires.org/2026/USALORQ/playoffs) |
| 2026-11-21 | USARBEQ | 21 | [Standings](https://ftc-events.firstinspires.org/2026/USARBEQ/rankings) · [Scores](https://ftc-events.firstinspires.org/2026/USARBEQ/qualifications) · [Pairs](https://ftc-events.firstinspires.org/2026/USARBEQ/playoffs) |
| 2026-12-06 | USCANOATQ | 15 | [Standings](https://ftc-events.firstinspires.org/2026/USCANOATQ/rankings) · [Scores](https://ftc-events.firstinspires.org/2026/USCANOATQ/qualifications) · [Pairs](https://ftc-events.firstinspires.org/2026/USCANOATQ/playoffs) |
| 2026-12-06 | USCANOBEQ | 19 | [Standings](https://ftc-events.firstinspires.org/2026/USCANOBEQ/rankings) · [Scores](https://ftc-events.firstinspires.org/2026/USCANOBEQ/qualifications) · [Pairs](https://ftc-events.firstinspires.org/2026/USCANOBEQ/playoffs) |
| 2026-12-12 | USALHUQ | 22 | [Standings](https://ftc-events.firstinspires.org/2026/USALHUQ/rankings) · [Scores](https://ftc-events.firstinspires.org/2026/USALHUQ/qualifications) · [Pairs](https://ftc-events.firstinspires.org/2026/USALHUQ/playoffs) |
| 2026-12-12 | USAZCHQ1 | 25 | [Standings](https://ftc-events.firstinspires.org/2026/USAZCHQ1/rankings) · [Scores](https://ftc-events.firstinspires.org/2026/USAZCHQ1/qualifications) · [Pairs](https://ftc-events.firstinspires.org/2026/USAZCHQ1/playoffs) |
| 2026-12-12 | USCANOSJQ3 | 19 | [Standings](https://ftc-events.firstinspires.org/2026/USCANOSJQ3/rankings) · [Scores](https://ftc-events.firstinspires.org/2026/USCANOSJQ3/qualifications) · [Pairs](https://ftc-events.firstinspires.org/2026/USCANOSJQ3/playoffs) |
| 2026-12-12 | USCOBOQ | 29 | [Standings](https://ftc-events.firstinspires.org/2026/USCOBOQ/rankings) · [Scores](https://ftc-events.firstinspires.org/2026/USCOBOQ/qualifications) · [Pairs](https://ftc-events.firstinspires.org/2026/USCOBOQ/playoffs) |
| 2026-12-12 | USLAALQ | 17 | [Standings](https://ftc-events.firstinspires.org/2026/USLAALQ/rankings) · [Scores](https://ftc-events.firstinspires.org/2026/USLAALQ/qualifications) · [Pairs](https://ftc-events.firstinspires.org/2026/USLAALQ/playoffs) |
| 2026-12-13 | USCANOSJQ4 | 19 | [Standings](https://ftc-events.firstinspires.org/2026/USCANOSJQ4/rankings) · [Scores](https://ftc-events.firstinspires.org/2026/USCANOSJQ4/qualifications) · [Pairs](https://ftc-events.firstinspires.org/2026/USCANOSJQ4/playoffs) |

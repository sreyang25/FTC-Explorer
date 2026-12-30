#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
xcrun --sdk macosx swiftc -j 6 -O -module-cache-path "$work/modules" -Xcc -DACCELERATE_NEW_LAPACK \
    "FTC Explorer/FTCModels.swift" "FTC Explorer/CompetitionModels.swift" "FTC Explorer/CompetitionHistory.swift" \
    "FTC Explorer/WorldPercentiles.swift" "FTC Explorer/TeamRatings.swift" \
    "FTC Explorer/PredictorData.swift" "FTC Explorer/PredictorEngine.swift" \
    "FTC Explorer/PredictorScores.swift" "FTC Explorer/PredictorSkill.swift" \
    "FTC Explorer/AllianceSelection.swift" "FTC Explorer/AdvancementRules.swift" \
    "FTC Explorer/DraftLearning.swift" "FTC Explorer/DraftFeatures.swift" "FTC Explorer/DraftSchedule.swift" \
    "FTC Explorer/TournamentHistory.swift" "FTC Explorer/AllianceDraft.swift" "FTC Explorer/AllianceStrategy.swift" \
    "FTC Explorer/FTCStrategyFeeds.swift" tests/alliance/StrategyChecks.swift \
    tests/alliance/FeatureChecks.swift tests/alliance/AcceptedDraftChecks.swift rankings/DraftPublication.swift \
    tests/alliance/PublicationChecks.swift tests/alliance/LearningChecks.swift tests/alliance/OutreachChecks.swift "FTC Explorer/OutreachModel.swift" rankings/OutreachFit.swift \
    tests/alliance/Checks.swift -o "$work/checks"
gzip -dc tests/predictor/matches.json.gz > "$work/snapshot.json"
"$work/checks" "$work/snapshot.json"

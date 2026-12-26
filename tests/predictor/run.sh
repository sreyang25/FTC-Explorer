#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
xcrun --sdk macosx swiftc -O -module-cache-path "$work/modules" -Xcc -DACCELERATE_NEW_LAPACK \
 "FTC Explorer/FTCModels.swift" "FTC Explorer/CompetitionModels.swift" "FTC Explorer/CompetitionHistory.swift" "FTC Explorer/PredictorEngine.swift" \
 "FTC Explorer/WorldPercentiles.swift" "FTC Explorer/TeamRatings.swift" "FTC Explorer/PredictorData.swift" \
 "FTC Explorer/PredictorSkill.swift" "FTC Explorer/PredictorScores.swift" tests/predictor/Checks.swift tests/predictor/Replay.swift -o "$work/replay"
gzip -dc "${1:-tests/predictor/matches.json.gz}" > "$work/snapshot.json"
"$work/replay" "$work/snapshot.json"

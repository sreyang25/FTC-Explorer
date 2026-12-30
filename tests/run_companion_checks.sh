#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
python3 tests/companion_replay.py > "$work/replay.json"
cd 'FTC Explorer'
xcrun --sdk macosx swiftc -module-cache-path "$work/cache" -Xcc -DACCELERATE_NEW_LAPACK \
    -parse-as-library FTCModels.swift CompetitionModels.swift CompetitionHistory.swift TeamRatings.swift \
    WorldPercentiles.swift CompetitionKit.swift ../tests/CompanionChecks.swift -o "$work/check"
"$work/check" "$work/replay.json"

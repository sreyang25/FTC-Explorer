#!/bin/sh
# Run from the project root with Xcode selected, or set DEVELOPER_DIR.
set -eu
build_dir=$(mktemp -d)
trap 'rm -rf "$build_dir"' EXIT
xcrun --sdk macosx swiftc -module-cache-path "$build_dir/modules" \
    -Xcc -DACCELERATE_NEW_LAPACK \
    "FTC Explorer/FTCModels.swift" "FTC Explorer/CompetitionModels.swift" \
    "FTC Explorer/CompetitionHistory.swift" "FTC Explorer/TeamRatings.swift" "FTC Explorer/WorldPercentiles.swift" \
    rankings/Publication.swift tests/CompetitionChecks.swift tests/TeamRatingChecks.swift tests/WorldPercentileChecks.swift -o "$build_dir/checks"
"$build_dir/checks" "$@"

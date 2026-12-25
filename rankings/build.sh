#!/bin/sh
# Run from the repository root with Swift 6.2+ and Apple's Accelerate.
set -eu
xcrun --sdk macosx swiftc -Xcc -DACCELERATE_NEW_LAPACK \
    "FTC Explorer/ProjectEndpoint.swift" "FTC Explorer/FTCModels.swift" "FTC Explorer/CompetitionModels.swift" \
    "FTC Explorer/CompetitionHistory.swift" "FTC Explorer/TeamRatings.swift" \
    "FTC Explorer/WorldPercentiles.swift" rankings/Publication.swift rankings/Publisher.swift \
    -o "$1"

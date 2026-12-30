#!/bin/sh
# Run from the repository root with Swift 6.2+ and Apple's Accelerate.
set -eu
output=$1
case ${2:-rankings} in
    rankings) set -- ;;
    outreach) set -- -D OUTREACH_PUBLISHER -O "FTC Explorer/AdvancementRules.swift" "FTC Explorer/AllianceDraft.swift" \
        "FTC Explorer/DraftLearning.swift" "FTC Explorer/DraftFeatures.swift" "FTC Explorer/OutreachModel.swift" \
        "FTC Explorer/PredictorData.swift" "FTC Explorer/PredictorEngine.swift" "FTC Explorer/PredictorScores.swift" \
        "FTC Explorer/PredictorSkill.swift" "FTC Explorer/AllianceSelection.swift" "FTC Explorer/AllianceStrategy.swift" \
        "FTC Explorer/TournamentHistory.swift" "FTC Explorer/DraftSchedule.swift" rankings/Outreach*.swift ;;
    drafts) set -- -D DRAFT_PUBLISHER -O "FTC Explorer/AdvancementRules.swift" "FTC Explorer/AllianceDraft.swift" \
        "FTC Explorer/DraftLearning.swift" "FTC Explorer/DraftFeatures.swift" rankings/DraftPublication.swift rankings/DraftPublisher.swift ;;
    *) echo "Usage: sh rankings/build.sh OUTPUT [rankings|drafts|outreach]" >&2; exit 1 ;;
esac
xcrun --sdk macosx swiftc -j 6 -Xcc -DACCELERATE_NEW_LAPACK \
    "FTC Explorer/ProjectEndpoint.swift" "FTC Explorer/FTCModels.swift" "FTC Explorer/CompetitionModels.swift" \
    "FTC Explorer/CompetitionHistory.swift" "FTC Explorer/TeamRatings.swift" \
    "FTC Explorer/WorldPercentiles.swift" rankings/Publication.swift rankings/Publisher.swift \
    "$@" -o "$output"

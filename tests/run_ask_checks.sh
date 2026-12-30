#!/bin/sh
# Requires an Xcode SDK and macOS with Foundation Models support.
set -eu
cd "$(dirname "$0")/../FTC Explorer"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
xcrun --sdk macosx swiftc -swift-version 5 -default-isolation MainActor \
    -enable-upcoming-feature NonisolatedNonsendingByDefault -enable-upcoming-feature MemberImportVisibility \
    -Xcc -DACCELERATE_NEW_LAPACK -module-cache-path "$work/modules" -parse-as-library \
    FTCModels.swift CompetitionKit.swift OfflineSelection.swift CompetitionModels.swift CompetitionHistory.swift TeamRatings.swift WorldPercentiles.swift \
    ScoutConversation.swift ScoutModel.swift ScoutAssistant.swift ScoutMatchTools.swift ScoutTools.swift \
    CompetitionStore.swift Predictor*.swift AllianceSelectionService.swift AllianceSelection.swift \
    AllianceStrategy.swift AllianceStrategyService.swift AllianceDraft.swift Draft*.swift AdvancementRules.swift \
    TournamentHistory.swift FTCStrategyFeeds.swift OutreachModel.swift ../tests/AskChecks.swift -o "$work/checks"
gzip -dc ../tests/predictor/matches.json.gz > "$work/matches.json"
"$work/checks" "$work/matches.json" "$work/chats"

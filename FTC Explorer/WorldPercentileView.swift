import Foundation
import SwiftUI

// A disposable copy of a published list for immediate display during refresh.
// Never merge it with event estimates from profiles.
nonisolated extension RankingPage {
    private static func file(_ season: Int?, _ metric: RankingMetric) -> URL {
        URL.cachesDirectory.appending(path: "world-v1-\(season ?? 0)-\(metric.rawValue).json")
    }

    @concurrent func saveCopy(requestedSeason: Int?) async {
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: Self.file(season, metric), options: .atomic)
        if requestedSeason == nil {
            try? data.write(to: Self.file(nil, metric), options: .atomic)
        }
    }

    @concurrent static func saved(season: Int?, metric: RankingMetric) async -> Self? {
        guard let data = try? Data(contentsOf: file(season, metric)),
              let page = try? JSONDecoder().decode(Self.self, from: data),
              page.valid(for: season, metric: metric) else { return nil }
        return page
    }
}

struct WorldPercentileLabel: View {
    let team: Int
    let season: Int
    @State private var percentile: Double?
    @State private var loading = true

    var body: some View {
        Group {
            if let percentile {
                Text("World percentile \(percentile.formatted(.number.precision(.fractionLength(1))))% · Best NP OPR")
                    .font(.subheadline.weight(.semibold)).monospacedDigit()
            } else if loading {
                ProgressView("Loading world percentile…").font(.caption)
            } else {
                Text("World percentile unavailable").font(.caption).foregroundStyle(.secondary)
            }
        }
        .task(id: "\(season)/\(team)") {
            loading = true
            percentile = nil
            var page = try? await CompetitionStore.shared.leaderboard(season: season, metric: .np)
            if page == nil { page = await RankingPage.saved(season: season, metric: .np) }
            guard !Task.isCancelled else { return }
            percentile = page?.rows.first { $0.team == team }?.percentile
            loading = false
        }
    }
}

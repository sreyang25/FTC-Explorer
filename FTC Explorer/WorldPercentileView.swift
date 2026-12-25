import Foundation
import SwiftUI

nonisolated struct ScoutQuickStats: Decodable, Sendable {
    struct Rating: Decodable, Sendable {
        let value: Double
        let rank: Int
    }

    var np: Rating?
    var tot: Rating?
    var auto: Rating?
    var dc: Rating?
    var eg: Rating?
    let count: Int

    static func fetch(team: Int, season: Int) async throws -> Self {
        let url = URL(string: "https://api.ftcscout.org/rest/v1/teams/\(team)/quick-stats?season=\(season)")!
        let (data, response) = try await URLSession.shared.data(from: url)
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw URLError(.badServerResponse) }
        if status == 404 { return Self(np: nil, tot: nil, auto: nil, dc: nil, eg: nil, count: 0) }
        guard status == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(Self.self, from: data)
    }
}

struct ScoutPercentileLabel: View {
    let team: Int
    let season: Int
    var isDPR = false
    @State private var state = CompetitionLoad<ScoutQuickStats>()

    var body: some View {
        Group {
            if isDPR {
                Text("World percentile unavailable")
                    .font(.caption).foregroundStyle(.secondary)
            } else if let stats = state.value {
                let rating = stats.np ?? stats.tot
                if let rating, (state.value?.count ?? 0) >= rating.rank, (state.value?.count ?? 0) > 0 {
                    let count = state.value?.count ?? 0
                    let percentile = 100 * Double(count - rating.rank + 1) / Double(count)
                    Text("World percentile \(percentile.formatted(.number.precision(.fractionLength(1))))%")
                        .font(.subheadline.weight(.semibold)).monospacedDigit()
                } else {
                    Text("World percentile unavailable")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else if state.error != nil {
                Text("World percentile unavailable").font(.caption).foregroundStyle(.secondary)
            } else {
                ProgressView("Loading world percentile…").font(.caption)
            }
        }
        .task(id: state.retry) {
            guard !isDPR, state.value == nil, state.error == nil else { return }
            await state.run { try await CompetitionStore.shared.scoutQuickStats(team: team, season: season) }
        }
    }
}

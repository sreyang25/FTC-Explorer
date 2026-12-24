import Foundation

nonisolated struct TeamPage: Codable, Sendable {
    let success: Bool
    let season: Int
    let teams: [Team]
    let teamCountTotal: Int
    let teamCountPage: Int
    let pageCurrent: Int
    let pageTotal: Int
}

nonisolated struct Team: Codable, Identifiable, Sendable {
    let teamNumber: Int
    let nameShort: String?
    let nameFull: String?
    let city: String?
    let stateProv: String?
    let country: String?
    let displayLocation: String?
    let website: String?
    let rookieYear: Int?
    let robotName: String?
    let averageScore: Int?

    var id: Int { teamNumber }

    var name: String {
        [nameShort, nameFull].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? "Team \(teamNumber)"
    }

    var location: String {
        if let displayLocation, !displayLocation.isEmpty { return displayLocation }
        let parts = [city, stateProv, country].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? "Location unavailable" : parts.joined(separator: ", ")
    }
}

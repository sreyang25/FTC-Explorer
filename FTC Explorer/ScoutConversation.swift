import Foundation

// Context belongs to the conversation, so a tool can resolve a follow-up even
// when the model needs a fresh session or the app has been relaunched.
struct ScoutContext: Codable {
    var teams: [Int] = []
    var season: Int?
    var event: String?
    var match: FTCMatch?

    var label: String {
        var parts = teams.map { "#\($0)" }
        if let event { parts.append(event) }
        if let match { parts.append(match.analyticsTitle) }
        if let season { parts.append(String(season)) }
        return parts.joined(separator: " · ")
    }
}

struct ScoutEvidence: Codable, Identifiable {
    enum Kind: String, Codable {
        case official = "FIRST"
        case calculated = "Calculated"
        case forecast = "Projection"
        case method = "Method"
        case scouting = "Scouting observations"
        case footage = "Video bookmarks"
    }

    enum Destination: Codable {
        case team(Int)
        case event(FTCEvent)
        case awards(FTCEvent)
        case match(FTCEvent, FTCMatch)
        case selection(FTCEvent, Int)
        case prediction([Int], [Int])
        case rankings(RankingMetric)
        case clip(String, UUID)
        case intelligence(Int)
        case scenarios(String)
    }

    var id = UUID()
    let kind: Kind
    let season: Int
    let title: String
    let details: [String]
    let destination: Destination?

    init(_ kind: Kind, _ season: Int, _ title: String, _ details: [String], _ destination: Destination? = nil) {
        self.kind = kind
        self.season = season
        self.title = title
        self.details = details
        self.destination = destination
    }

    var summary: String {
        "\(kind.rawValue) \(season) \(title) — " + details.joined(separator: ". ")
    }
}

struct ScoutTurn: Codable, Identifiable {
    var id = UUID()
    var date = Date.now
    let question: String
    var answer = ""
    var sources: [ScoutEvidence] = []
    var followUp: String?
}

struct ScoutConversation: Codable, Identifiable {
    var id = UUID()
    var context = ScoutContext()
    var turns: [ScoutTurn] = []

    var recentSources: [ScoutEvidence] {
        turns.last(where: { !$0.sources.isEmpty })?.sources ?? []
    }

    // Keep the order of displayed sources stable for references like "the second match".
    var recentContext: String {
        let history = turns.suffix(3).map { turn in
            "Scout: \(turn.question.prefix(220))\nAnswer: \(turn.answer.prefix(300))"
        }
        let sources = recentSources.enumerated().map {
            "\($0.offset + 1). \($0.element.title.prefix(80))"
        }
        return (history + ["Active: \(context.label)"] + sources).joined(separator: "\n")
    }
}

struct ScoutHistory {
    private let file: URL

    nonisolated init(directory: URL = .applicationSupportDirectory) {
        file = directory.appending(path: "ScoutingChats.json")
    }

    func load() throws -> [ScoutConversation] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        return try JSONDecoder().decode([ScoutConversation].self, from: Data(contentsOf: file))
    }

    func save(_ conversations: [ScoutConversation]) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(conversations).write(to: file, options: .atomic)
    }
}

struct ScoutClarification: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

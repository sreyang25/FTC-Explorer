import Foundation
import Observation

@MainActor
@Observable
final class ExploreViewModel {
    enum Lookup {
        case loading, found(Team), missing, invalid, failed(String)
    }

    private let service: FTCAPIService
    private var teams: [Team] = []
    private(set) var nextPage: Int? = 1
    private(set) var pageError: String?
    private(set) var lookup: Lookup = .loading
    var searchText = "" {
        didSet {
            if oldValue != searchText { lookup = .loading }
        }
    }

    convenience init() {
        self.init(service: FTCAPIService(client: supabase))
    }

    init(service: FTCAPIService) {
        self.service = service
    }

    var query: String { searchText.trimmingCharacters(in: .whitespacesAndNewlines) }
    var isNumberSearch: Bool { !query.isEmpty && query.allSatisfy(\.isNumber) }
    var needsPage: Bool { !isNumberSearch && nextPage != nil && (query.isEmpty || teams.isEmpty) }

    var results: [Team] {
        if isNumberSearch {
            if case .found(let team) = lookup { return [team] }
            return []
        }
        let term = query
        return term.isEmpty ? teams : teams.filter {
            $0.name.localizedCaseInsensitiveContains(term)
                || $0.nameFull?.localizedCaseInsensitiveContains(term) == true
        }
    }

    // The list footer owns the task. Its page ID changes only after a successful load.
    func loadNextPage() async {
        guard let page = nextPage else { return }
        do {
            let response = try await service.fetchTeams(page: page)
            try Task.checkCancellation()
            guard nextPage == page else { return }
            var seen = Set(teams.map(\.id))
            teams.append(contentsOf: response.teams.filter { seen.insert($0.id).inserted })
            nextPage = response.pageCurrent < response.pageTotal ? page + 1 : nil
        } catch {
            guard !Task.isCancelled, nextPage == page else { return }
            pageError = error.localizedDescription
        }
    }

    func search() async {
        let term = searchText
        guard let number = Int(query), number > 0 else {
            lookup = .invalid
            return
        }
        do {
            try await Task.sleep(for: .milliseconds(350))
            let team = try await service.fetchTeam(number: number)
            try Task.checkCancellation()
            guard term == searchText else { return }
            lookup = .found(team)
        } catch {
            guard !Task.isCancelled, term == searchText else { return }
            switch error {
            case FTCError.notFound: lookup = .missing
            case FTCError.invalidNumber: lookup = .invalid
            default: lookup = .failed(error.localizedDescription)
            }
        }
    }

    func retryPage() { pageError = nil }
    func retrySearch() { lookup = .loading }
}

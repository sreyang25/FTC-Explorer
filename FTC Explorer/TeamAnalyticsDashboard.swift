import Charts
import SwiftUI

struct TeamAnalyticsDashboard: View {
    let history: TeamSeason
    let team: Int
    let eventCode: String?

    var body: some View {
        if let entry = history.competitions.first(where: { !$0.matches.isEmpty }) ?? history.competitions.first {
            Section {
                if let ratings = entry.ratings {
                    estimateCard("Offensive power rating", symbol: "scope", estimate: ratings.opr,
                                 ratings: ratings, event: entry.event,
                                 explanation: "OPR estimates this team’s share of an alliance’s qualification score.")
                    estimateCard("Defensive power rating", symbol: "shield", estimate: ratings.dpr,
                                 ratings: ratings, event: entry.event,
                                 explanation: "Lower DPR means fewer estimated opponent points. Partners and opponents also affect this estimate.")
                    ComponentBreakdown(ratings: ratings, event: entry.event)
                        .glassRow()
                } else {
                    Text(entry.event.upcoming ? "Ratings await qualification results at \(entry.event.title)." :
                            "Rating data unavailable for \(entry.event.title).").glassRow()
                }
            } header: {
                Text(eventCode == nil && !entry.matches.isEmpty ? "Latest played event · Estimated ratings" : "Estimated event ratings")
            } footer: {
                Text("Reliability labels describe the sample coverage and numerical fit. Match-to-match performance can vary.")
            }
            EventTrends(history: history)
            if !entry.matches.isEmpty {
                MatchAnalysis(entry: entry, season: history.season, team: team)
            }
        }
    }

    private func estimateCard(_ title: String, symbol: String, estimate: RatingEstimate, ratings: EventRatings,
                              event: FTCEvent, explanation: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol).font(.headline)
            Text(event.title).font(.subheadline).foregroundStyle(.secondary)
            Text(estimate.valueLabel).font(.system(.largeTitle, design: .rounded, weight: .bold)).monospacedDigit()
                .foregroundStyle(.indigo)
            if title.contains("Offensive") {
                WorldPercentileLabel(team: team, season: history.season)
            }
            Text(explanation).font(.subheadline)
            EstimateSupport(estimate: estimate, ratings: ratings)
        }
        .glassRow()
    }
}

private struct EstimateSupport: View {
    let estimate: RatingEstimate
    let ratings: EventRatings

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(estimate.support(in: ratings))
            Text(estimate.sampleLabel)
        }
        .font(.caption).foregroundStyle(.secondary)
    }
}

private struct ComponentBreakdown: View {
    let ratings: EventRatings
    let event: FTCEvent

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Component OPR").font(.headline)
            Text(event.title).font(.subheadline).foregroundStyle(.secondary)
            switch ratings.breakdownStatus {
            case .available:
                Text("Each bar estimates one official scoring field. Phase totals include the categories below them.")
                    .font(.subheadline)
                ForEach(ratings.components.filter(\.isPhaseTotal), id: \.key) { row in
                    component(row)
                }
                DisclosureGroup("Individual scoring categories") {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(ratings.components.filter { !$0.isPhaseTotal }, id: \.key) { row in
                            component(row)
                        }
                    }.padding(.top, 8)
                }
            case .missing: Text("Official scoring breakdowns unavailable.")
            case .unsupportedSeason: Text("Component estimates unavailable for this season.")
            }
        }
    }

    private func component(_ row: ComponentRating) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent(row.label, value: row.estimate.valueLabel).monospacedDigit()
            if let points = row.estimate.points {
                Chart {
                    BarMark(xStart: .value("Zero", 0), xEnd: .value("Estimated points", points))
                        .foregroundStyle(.indigo)
                    RuleMark(x: .value("Zero", 0)).foregroundStyle(.secondary)
                }
                .chartXScale(domain: ratings.componentDomain)
                .chartXAxis(.hidden).chartYAxis(.hidden).frame(height: 9)
                .accessibilityHidden(true)
            }
            EstimateSupport(estimate: row.estimate, ratings: ratings)
        }
    }
}

private struct EventTrends: View {
    let history: TeamSeason
    @State private var metric = EventTrendMetric.opr
    @State private var inspected: String?

    var body: some View {
        let events = history.chronologicalEvents
        let focus = events.first { $0.event.code == inspected } ?? events.last(where: { metric.value(in: $0) != nil }) ?? events.last
        Section("Performance across events") {
            VStack(alignment: .leading, spacing: 12) {
                Picker("Trend metric", selection: $metric) {
                    ForEach(EventTrendMetric.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented)
                if events.contains(where: { metric.value(in: $0) != nil }) {
                    Chart(events, id: \.event.code) { entry in
                        if let points = metric.value(in: entry) {
                            PointMark(x: .value("Event", entry.event.code), y: .value("Points", points))
                                .symbolSize(entry.event.code == focus?.event.code ? 110 : 48)
                                .foregroundStyle(.indigo)
                                .accessibilityLabel(entry.event.title)
                                .accessibilityValue(points.formatted(.number.precision(.fractionLength(1))))
                        }
                    }
                    .chartXScale(domain: events.map(\.event.code))
                    .chartXAxis {
                        AxisMarks(values: events.count > 1 ? [events[0].event.code, events[events.count - 1].event.code] : events.map(\.event.code)) { axis in
                            if let code = axis.as(String.self), let date = events.first(where: { $0.event.code == code })?.event.start {
                                AxisValueLabel { Text(date.formatted(.dateTime.month(.abbreviated).day())) }
                            }
                        }
                    }
                    .chartYAxisLabel("Points")
                    .chartXSelection(value: Binding(get: { inspected }, set: { if let code = $0 { inspected = code } }))
                    .frame(height: 135)
                    Text("Earliest to latest").font(.caption).foregroundStyle(.secondary)
                } else { Text("No dated events with usable scores for this metric.") }
                if events.count < history.competitions.count {
                    Text("Events without a published start date are omitted from the timeline.").font(.caption)
                }
                if let focus {
                    Picker("Inspect event", selection: Binding(get: { focus.event.code }, set: { inspected = $0 })) {
                        ForEach(events, id: \.event.code) { Text($0.event.title).tag($0.event.code) }
                    }
                    Text(focus.event.title).font(.headline)
                    Text(focus.event.dateLabel).font(.caption)
                    LabeledContent(metric.rawValue, value: metric.value(in: focus)?.formatted(.number.precision(.fractionLength(1))) ?? "Unavailable")
                    if let estimate = metric.estimate(in: focus), let ratings = focus.ratings {
                        EstimateSupport(estimate: estimate, ratings: ratings)
                    } else if metric == .average {
                        Text(focus.averageSupport).font(.caption)
                    } else {
                        Text("Unavailable · No qualification sample available").font(.caption)
                    }
                }
            }
            .glassRow()

            if let focus {
                NavigationLink("View this event") {
                    EventDetailView(event: focus.event, season: history.season)
                }
                .glassRow(interactive: true)
            }
        }
    }
}

private struct MatchAnalysis: View {
    let entry: TeamCompetition
    let season: Int
    let team: Int
    @State private var position: Int?

    var body: some View {
        let games = entry.chronologicalMatches
        let index = position.flatMap { games.indices.contains($0) ? $0 : nil } ?? games.indices.last
        Section("Match scoring analysis") {
            if let index {
                let game = games[index]
                VStack(alignment: .leading, spacing: 10) {
                    Text(entry.event.title).font(.headline)
                    Text("Published alliance scores in match order").font(.subheadline)
                    Chart {
                        ForEach(Array(games.enumerated()), id: \.offset) { offset, appearance in
                            PointMark(x: .value("Appearance", offset), y: .value("Score", appearance.points))
                                .foregroundStyle(by: .value("Side", "Team alliance")).symbol(.circle)
                            PointMark(x: .value("Appearance", offset), y: .value("Score", appearance.against))
                                .foregroundStyle(by: .value("Side", "Opponent")).symbol(.diamond)
                        }
                        RuleMark(x: .value("Selected appearance", index)).foregroundStyle(.secondary.opacity(0.4))
                    }
                    .chartForegroundStyleScale(["Team alliance": Color.indigo, "Opponent": Color.orange])
                    .chartXAxis {
                        AxisMarks(values: .automatic(desiredCount: 4)) { axis in
                            if let offset = axis.as(Int.self), games.indices.contains(offset) {
                                AxisValueLabel { Text(String(offset + 1)) }
                            }
                        }
                    }
                    .chartXAxisLabel("Team appearance")
                    .chartXSelection(value: Binding(get: { position }, set: { if let offset = $0 { position = offset } })).frame(height: 150)
                    Picker("Inspect match", selection: Binding(get: { index }, set: { position = $0 })) {
                        ForEach(Array(games.enumerated()), id: \.offset) { offset, appearance in
                            Text(appearance.match.analyticsTitle).tag(offset)
                        }
                    }
                    Text(game.match.analyticsTitle).font(.headline)
                    Text("\(game.side.rawValue) alliance · \(game.outcome.rawValue) · \(game.points)–\(game.against)")
                    Divider()
                    Text("Actual score and estimated contributions").font(.headline)
                    let contributors = entry.contributors(to: game)
                    Chart {
                        BarMark(x: .value("Points", game.points), y: .value("Measure", "Alliance score"))
                            .foregroundStyle(game.side.color)
                        ForEach(contributors, id: \.self) { number in
                            if let value = entry.ratings?.allianceOPRs[number]?.points {
                                BarMark(x: .value("Points", value), y: .value("Measure", "#\(number) OPR"))
                                    .foregroundStyle(.indigo)
                            }
                        }
                    }
                    .frame(height: CGFloat(contributors.count + 1) * 38)
                    ForEach(contributors, id: \.self) { number in
                        if let ratings = entry.ratings, let estimate = ratings.allianceOPRs[number] {
                            LabeledContent(number == team ? "Team \(String(number))" : "Partner \(String(number))", value: estimate.valueLabel)
                            EstimateSupport(estimate: estimate, ratings: ratings)
                        } else {
                            Text("Team \(String(number)) · OPR unavailable")
                        }
                    }
                    Text("Each team’s OPR estimates its contribution across event qualifications. Individual match points can differ, and the estimates can sum above or below the alliance score.")
                        .font(.caption).foregroundStyle(.secondary)
                    NavigationLink("Official match details") {
                        MatchDetailView(event: entry.event, season: season, match: game.match)
                    }.buttonStyle(.borderless)
                }
                .glassRow()
            }
        }
    }
}

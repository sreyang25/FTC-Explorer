import CoreImage.CIFilterBuiltins
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

struct CompanionTeamView: View {
    @Environment(CompanionStore.self) private var hub
    @AppStorage("communityEnabled") private var contribute = true
    @AppStorage("hqAlerts") private var alerts = false
    @State private var invite = ""
    @State private var withdraw = false
    var body: some View {
        @Bindable var hub = hub
        NavigationStack {
            List {
                NavigationLink {
                    ProfileView()
                } label: {
                    Label(
                        hub.team == 0 ? "Choose my team" : "Team #\(String(hub.team))",
                        systemImage: "person.crop.circle")
                }
                if hub.team > 0 {
                    if let error = hub.storageError { Text(error).foregroundStyle(.red) }
                    Section("Team tools") {
                        Picker("My role", selection: $hub.notebook.role) {
                            ForEach(
                                ["Drive coach", "Scout", "Strategist", "Programmer", "Builder", "Mentor"],
                                id: \.self
                            ) { Text($0) }
                        }.onChange(of: hub.notebook.role) { hub.save() }
                        NavigationLink {
                            PassportView()
                        } label: {
                            Label("Robot passport", systemImage: "qrcode")
                        }
                        NavigationLink {
                            ImprovementView(snapshot: hub.active)
                        } label: {
                            Label("Improvement lab", systemImage: "wrench.and.screwdriver")
                        }
                        if let s = hub.active {
                            NavigationLink("Scouting reports") { ScoutQueue(snapshot: s) }
                            NavigationLink("Film library") { FilmLibrary(snapshot: s) }
                        }
                    }
                    Section {
                        if let w = hub.notebook.workspace {
                            Text("Team #\(String(w.team)) · \(w.owner ? "Owner" : "Member")")
                            if let code = w.code {
                                ShareLink(item: code) { Label(code, systemImage: "square.and.arrow.up") }
                                Button("Replace invitation code") {
                                    Task { await hub.workspace(action: "rotate") }
                                }
                            }
                            Text(w.verified ? "Verified contributing team" : "Pending team verification").font(
                                .caption)
                        } else {
                            Button("Create team workspace") { Task { await hub.workspace(action: "create") } }
                            TextField("Invitation code", text: $invite).textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            Button("Join team") {
                                Task {
                                    await hub.workspace(
                                        action: "join", code: invite.trimmingCharacters(in: .whitespaces))
                                }
                            }
                            .disabled(invite.isEmpty)
                        }
                        Button("Sync now · \(hub.notebook.pending.count) waiting") { Task { await hub.sync() } }
                        if let status = hub.syncMessage { Text(status).font(.caption) }
                    } header: {
                        Text("Private workspace")
                    } footer: {
                        Text(
                            "Membership uses an anonymous account on this device. Invite only teammates. Structured reports saved while connected are shared with members. Notes stay on your device."
                        )
                    }.disabled(hub.syncing)
                    Section {
                        Toggle("Contribute observations", isOn: $contribute)
                        Button("Withdraw my team’s contributions from this device", role: .destructive) {
                            withdraw = true
                        }
                    } header: {
                        Text("Community intelligence")
                    } footer: {
                        Text(
                            "Allow server checks of future match facts. Verified or independently corroborated summaries can appear publicly. Turning this off keeps previous contributions until withdrawn."
                        )
                    }
                }
                Toggle("Notify me of changes on refresh", isOn: $alerts).onChange(of: alerts) {
                    if alerts {
                        Task {
                            alerts =
                                (try? await UNUserNotificationCenter.current().requestAuthorization(options: [
                                    .alert, .sound,
                                ])) == true
                        }
                    }
                }
            }.competitionList().navigationTitle("Team")
                .confirmationDialog("Withdraw all your public reports for this team?", isPresented: $withdraw) {
                    Button("Withdraw", role: .destructive) {
                        contribute = false
                        for var row in Array(hub.notebook.reports.values) where !row.withdrawn && row.share {
                            row.share = false
                            hub.commit(row)
                        }
                    }
                }
        }
    }
}

private struct PassportView: View {
    @Environment(CompanionStore.self) private var hub
    private var text: String { "FTC Explorer · #\(String(hub.team))\n" + hub.notebook.passport }
    private var qr: UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        guard let output = filter.outputImage?.transformed(by: .init(scaleX: 6, y: 6)),
            let image = CIContext().createCGImage(output, from: output.extent)
        else { return nil }
        return UIImage(cgImage: image)
    }
    var body: some View {
        @Bindable var hub = hub
        List {
            Section("Approved partner information") {
                TextField(
                    "Capabilities, preferred starting position, alternate routines and roles",
                    text: $hub.notebook.passport, axis: .vertical
                )
                .lineLimit(4...14).onChange(of: hub.notebook.passport) { hub.save() }
            }
            if let qr {
                Image(uiImage: qr).interpolation(.none).resizable().scaledToFit().padding().background(.white)
                    .accessibilityLabel("Partner passport QR code")
            }
            ShareLink(item: text) { Label("Share passport", systemImage: "square.and.arrow.up") }
            Text("Only this text and your team number are shared. Review before showing the QR code.").font(
                .caption)
        }.competitionList().navigationTitle("Robot passport")
    }
}

struct ImprovementView: View {
    @Environment(CompanionStore.self) private var hub
    let snapshot: EventSnapshot?
    @State private var points = 5
    @State private var run = PracticeRun()
    @State private var goal = ""
    var body: some View {
        @Bindable var hub = hub
        List {
            if let s = snapshot {
                let games = s.ours(hub.team)
                let flips = ImprovementScenario(extraPoints: points).flipped(games, team: hub.team)
                Section("Replay · \(s.event.code)") {
                    Stepper("Extra points per match · \(points)", value: $points, in: 0...150)
                    Text("\(flips.count) losses become wins").font(.title2.bold())
                    ForEach(flips, id: \.matchKey) { game in
                        NavigationLink("\(game.shortTitle) · lost by \(-(game.margin(hub.team) ?? 0))") {
                            StrategyBriefView(snapshot: s, match: game)
                        }
                    }
                    Text("Adds points to your alliance, holding all other scores fixed. Excludes flagged matches.")
                        .font(.caption)
                }
                if !s.upsets(hub.team).isEmpty {
                    Section("Losses we were favored to win") {
                        ForEach(s.upsets(hub.team), id: \.0.matchKey) { game, reason in
                            NavigationLink(reason) { StrategyBriefView(snapshot: s, match: game) }
                        }
                    }
                }
                Section("Review priorities") {
                    let reports = hub.notebook.all.filter {
                        $0.event == s.event.code && $0.season == s.season && $0.team == hub.team
                    }
                    ForEach(["auto", "park", "interruption"], id: \.self) { key in
                        let flag = key == "interruption" ? "Yes" : "Failed"
                        let ids = Set(reports.filter { $0.facts[key] == flag }.map(\.match))
                        if !ids.isEmpty {
                            let affected = flips.filter { ids.contains($0.matchKey) }
                            Text(
                                "\(RobotCapability(rawValue:key)?.title ?? key) · \(ids.count) flagged matches, \(affected.count) within this points scenario"
                            )
                        }
                    }
                    if reports.isEmpty { Text("Scout your own robot to identify recurring issues.") }
                    if let ours = s.ranks.first(where: { $0.teamNumber == hub.team })?.qualAverage {
                        let field = s.ranks.compactMap(\.qualAverage).sorted()
                        Text(
                            "Qualification average \(ours.formatted()) · field median \(field[field.count / 2].formatted()) · top quarter starts at \(field[field.count * 3 / 4].formatted())"
                        )
                    }
                }
            }
            Section("Practice checklist") {
                ForEach(hub.notebook.checklist.keys.sorted(), id: \.self) { item in
                    Toggle(
                        item,
                        isOn: Binding(
                            get: { hub.notebook.checklist[item] == true },
                            set: {
                                hub.notebook.checklist[item] = $0
                                hub.save()
                            })
                    )
                    .swipeActions {
                        Button("Delete", role: .destructive) {
                            hub.notebook.checklist[item] = nil
                            hub.save()
                        }
                    }
                }
                TextField("Add a goal", text: $goal).onSubmit {
                    if !goal.isEmpty {
                        hub.notebook.checklist[goal] = false
                        goal = ""
                        hub.save()
                    }
                }
            }
            Section("Log practice") {
                TextField("Routine or scoring drill", text: $run.routine)
                Stepper("Attempts · \(run.attempts)", value: $run.attempts, in: max(1, run.successes)...500)
                Stepper("Successes · \(run.successes)", value: $run.successes, in: 0...run.attempts)
                TextField("Average cycle time in seconds", text: $run.seconds).keyboardType(.decimalPad)
                TextField("Configuration changes or issues", text: $run.notes, axis: .vertical)
                Button("Save practice") {
                    run.at = .now
                    hub.notebook.practice.insert(run, at: 0)
                    hub.save()
                    run = PracticeRun()
                }.disabled(run.routine.isEmpty)
            }
            ForEach(hub.notebook.practice) { item in
                VStack(alignment: .leading) {
                    Text("\(item.routine) · \(item.successes)/\(item.attempts)").bold()
                    Text(item.at.formatted()).font(.caption)
                    if !item.seconds.isEmpty { Text("Cycle · \(item.seconds)s") }
                    Text(item.notes)
                }.glassRow()
            }
        }.competitionList().navigationTitle("Improvement lab")
    }
}

struct FilmLibrary: View {
    @Environment(CompanionStore.self) private var hub
    let snapshot: EventSnapshot
    @State var filter = ""
    @State private var selected = ""
    @State private var robot = 0
    @State private var title = ""
    @State private var url = ""
    @State private var start = 0
    @State private var length = 30
    @State private var comparing: FilmClip?
    @State private var importing = false
    @State private var saving = false
    @State private var error: String?
    private var ready: Bool { robot > 0 && !title.isEmpty && (0...86400).contains(start) && !saving }
    private func add(_ clip: FilmClip) {
        hub.notebook.clips[snapshot.id, default: []].append(clip)
        hub.save()
        filter = ""
        title = ""
    }
    var body: some View {
        List {
            Section("Private review clips") {
                ForEach(hub.notebook.clips[snapshot.id] ?? []) { clip in
                    let match = snapshot.games.first { $0.matchKey == clip.match }?.shortTitle ?? clip.match
                    let label = "#\(String(clip.team)) · \(match) · \(clip.title)"
                    if filter.isEmpty || label.localizedStandardContains(filter) {
                        NavigationLink(label) { ClipPlayer(clip: clip) }
                            .swipeActions {
                                Button("Delete", role: .destructive) {
                                    if clip.saved { try? FileManager.default.removeItem(at: clip.offlineURL) }
                                    if comparing?.id == clip.id { comparing = nil }
                                    hub.notebook.clips[snapshot.id]?.removeAll { $0.id == clip.id }
                                    hub.save()
                                }
                            }
                        if let first = comparing, first.id != clip.id {
                            NavigationLink("Compare with #\(String(first.team))") {
                                CompareFootage(first: first, second: clip)
                            }
                        } else {
                            Button(comparing == nil ? "Choose for comparison" : "Cancel comparison") {
                                comparing = comparing == nil ? clip : nil
                            }.font(.caption)
                        }
                    }
                }
            }
            Section("Bookmark an authorized recording") {
                Picker("Match", selection: $selected) {
                    Text("Choose").tag("")
                    ForEach(snapshot.games, id: \.matchKey) { Text($0.shortTitle).tag($0.matchKey) }
                }.onChange(of: selected) { robot = 0 }
                if let game = snapshot.games.first(where: { $0.matchKey == selected }) {
                    Picker("Robot", selection: $robot) {
                        Text("Choose").tag(0)
                        ForEach(game.roster, id: \.self) { Text("#\(String($0))").tag($0) }
                    }
                    if let source = game.videoURL, let link = URL(string: source), link.scheme == "https" {
                        Link("Open original recording", destination: link)
                    }
                }
                TextField("Action, routine or outcome", text: $title)
                TextField("Direct HTTPS video URL", text: $url).keyboardType(.URL).textInputAutocapitalization(
                    .never)
                TextField("Start in seconds", value: $start, format: .number.grouping(.never)).keyboardType(
                    .numberPad)
                Stepper("Length · \(length)s", value: $length, in: 1...180)
                Button("Save clip") {
                    let clip = FilmClip(
                        team: robot, match: selected, title: title, url: url, start: start, end: start + length)
                    add(clip)
                }.disabled(!ready || URL(string: url)?.scheme != "https")
                Button("Import interval from Files") { importing = true }.disabled(!ready)
                if saving { ProgressView("Saving clip on this device…") }
                if let error { Text(error).foregroundStyle(.red) }
                Text(
                    "Use only authorized recordings. Start and length are in seconds. Only the selected interval is copied from Files."
                ).font(.caption)
            }
        }.competitionList().navigationTitle("Match footage").searchable(text: $filter)
            .fileImporter(isPresented: $importing, allowedContentTypes: [.movie]) { result in
                guard let file = try? result.get(), ready else { return }
                let clip = FilmClip(
                    team: robot, match: selected, title: title, url: "", start: start, end: start + length)
                let owner = hub.team
                saving = true
                Task {
                    defer { saving = false }
                    do {
                        try await clip.saveInterval(from: file)
                        if hub.team == owner {
                            add(clip)
                        } else {
                            try? FileManager.default.removeItem(at: clip.offlineURL)
                        }
                    } catch { self.error = error.localizedDescription }
                }
            }
    }
}

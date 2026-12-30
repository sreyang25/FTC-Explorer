import SwiftUI

extension FieldPlan {
    func warnings(_ game: FTCMatch) -> [String] {
        var messages = [String]()
        for side in Alliance.allCases {
            let ids = game.members(side).compactMap(\.teamNumber)
            guard ids.count == 2, let a = routes[ids[0]], let b = routes[ids[1]], !a.isEmpty, !b.isEmpty else {
                continue
            }
            func position(_ path: [CGPoint], at time: Double, delay: Int) -> CGPoint {
                let progress = min(max(0, (time - Double(delay)) / Double(30 - delay)), 1) * Double(path.count - 1)
                let index = Int(progress)
                let p = path[index]
                let q = path[min(index + 1, path.count - 1)]
                return CGPoint(
                    x: p.x + (q.x - p.x) * (progress - Double(index)),
                    y: p.y + (q.y - p.y) * (progress - Double(index)))
            }
            for t in stride(from: 0.0, through: 30.0, by: 0.25) {
                let p = position(a, at: t, delay: delays[ids[0]] ?? 0)
                let q = position(b, at: t, delay: delays[ids[1]] ?? 0)
                if hypot(p.x - q.x, p.y - q.y) < 0.15 {
                    messages.append(
                        "\(side.rawValue) · Potential overlap near \(Int(t))s. Confirm clearance with your partner."
                    )
                    break
                }
            }
        }
        return messages
    }
}

struct StrategyField: View {
    @Environment(CompanionStore.self) private var hub
    let snapshot: EventSnapshot
    let game: FTCMatch
    @State private var robot = 0
    @State private var plan = FieldPlan()
    @State private var loaded = false
    @State private var moveStart = false
    @State private var variant = "Primary"
    @State private var export: UIImage?
    private var routine: String { "\(snapshot.season)/routine/\(robot)/\(variant)" }
    private var key: String {
        snapshot.id + "/" + game.matchKey + "/" + game.roster.sorted().map(String.init).joined(separator: "-")
    }
    private func record(_ p: CGPoint, size: CGSize) {
        guard robot > 0 else { return }
        let point = CGPoint(x: min(1, max(0, p.x / size.width)), y: min(1, max(0, p.y / size.height)))
        export = nil
        if moveStart, plan.routes[robot]?.isEmpty == false {
            plan.routes[robot]?[0] = point
            plan.confirmed.remove(robot)
            return
        }
        if let last = plan.routes[robot]?.last, hypot(point.x - last.x, point.y - last.y) < 0.025 { return }
        plan.routes[robot, default: []].append(point)
        plan.confirmed.remove(robot)
    }
    private var field: some View {
        Canvas { context, size in
            for i in 1...5 {
                var path = Path()
                let d = size.width * CGFloat(i) / 6
                path.move(to: .init(x: d, y: 0))
                path.addLine(to: .init(x: d, y: size.height))
                path.move(to: .init(x: 0, y: d))
                path.addLine(to: .init(x: size.width, y: d))
                context.stroke(path, with: .color(.white.opacity(0.25)))
            }
            for id in game.roster {
                guard let points = plan.routes[id], let start = points.first else { continue }
                let color = game.sideOf(id) == .red ? Color.red : Color.cyan
                var route = Path()
                route.addLines(points.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) })
                context.stroke(
                    route, with: .color(color),
                    style: StrokeStyle(lineWidth: 4, dash: plan.confirmed.contains(id) ? [] : [6, 4]))
                let center = CGPoint(x: start.x * size.width, y: start.y * size.height)
                context.fill(
                    Path(ellipseIn: CGRect(x: center.x - 9, y: center.y - 9, width: 18, height: 18)),
                    with: .color(color))
                context.draw(
                    Text("#\(String(id))").font(.caption.bold()).foregroundColor(.white),
                    at: CGPoint(x: min(size.width - 25, max(25, center.x)), y: max(12, center.y - 18)))
            }
        }.background(Color(red: 0.06, green: 0.11, blue: 0.2))
            .aspectRatio(1, contentMode: .fit)
    }
    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Picker("Robot", selection: $robot) {
                    ForEach(game.roster, id: \.self) { Text("#\(String($0))").tag($0) }
                }.pickerStyle(.segmented)
                Picker("Edit mode", selection: $moveStart) {
                    Text("Draw path").tag(false)
                    Text("Move start").tag(true)
                }.pickerStyle(.segmented)
                field.overlay {
                    GeometryReader { geo in
                        Color.clear.contentShape(Rectangle()).gesture(
                            DragGesture(minimumDistance: 0).onChanged {
                                record($0.location, size: geo.size)
                            }.onEnded { _ in save() })
                    }
                }
                Text("Audience side · 6 × 6 schematic").font(.caption)
                ForEach(plan.warnings(game), id: \.self) { Text($0).bold().foregroundStyle(.orange) }
                Stepper(
                    "Start delay · \(plan.delays[robot] ?? 0)s",
                    value: Binding(
                        get: { plan.delays[robot] ?? 0 },
                        set: {
                            plan.delays[robot] = $0
                            save()
                        }), in: 0...25)
                Toggle(
                    "Confirmed with drive team",
                    isOn: Binding(
                        get: { plan.confirmed.contains(robot) },
                        set: {
                            if $0 { plan.confirmed.insert(robot) } else { plan.confirmed.remove(robot) }
                            save()
                        }))
                Picker("Routine", selection: $variant) {
                    Text("Primary").tag("Primary")
                    Text("Alternate").tag("Alternate")
                    Text("Fallback").tag("Fallback")
                }.pickerStyle(.segmented)
                HStack {
                    Button("Redraw") {
                        plan.routes[robot] = nil
                        plan.confirmed.remove(robot)
                        save()
                    }
                    Spacer()
                    Button("Save routine") {
                        var saved = FieldPlan()
                        saved.routes[robot] = plan.routes[robot]
                        saved.delays[robot] = plan.delays[robot]
                        hub.notebook.plans[routine] = saved
                        hub.save()
                    }.disabled(plan.routes[robot]?.isEmpty != false)
                    Button("Load routine") {
                        plan.routes[robot] = hub.notebook.plans[routine]?.routes[robot]
                        plan.delays[robot] = hub.notebook.plans[routine]?.delays[robot]
                        plan.confirmed.remove(robot)
                        save()
                    }.disabled(hub.notebook.plans[routine]?.routes[robot] == nil)
                }.buttonStyle(.bordered)
                if export == nil {
                    Button("Prepare route diagram", systemImage: "square.and.arrow.up") {
                        export = ImageRenderer(content: field.frame(width: 800, height: 800)).uiImage
                    }
                }
                if let image = export {
                    let export = Image(uiImage: image)
                    ShareLink(
                        item: export, preview: SharePreview("Route sketch · \(game.shortTitle)", image: export))
                }
                Text(
                    "Dashed routes are hypothetical. Assumes 30 seconds with equal time per drawn segment and a clearance of 0.9 tiles. Check real timings, obstacles and robot dimensions on the field."
                ).font(.caption).foregroundStyle(.secondary)
            }.padding()
        }.navigationTitle("Auto planner")
            .onAppear {
                guard !loaded else { return }
                loaded = true
                robot = game.roster.contains(hub.team) ? hub.team : game.roster.first ?? 0
                plan = hub.notebook.plans[key] ?? FieldPlan()
            }
    }
    private func save() {
        export = nil
        hub.notebook.plans[key] = plan
        hub.save()
    }
}

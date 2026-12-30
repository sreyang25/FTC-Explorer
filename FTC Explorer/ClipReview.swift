import AVKit
import SwiftUI
import UniformTypeIdentifiers

extension FilmClip {
    static var directory: URL {
        URL.applicationSupportDirectory.appending(path: "ScoutingClips", directoryHint: .isDirectory)
    }
    var offlineURL: URL {
        Self.directory.appending(path: id.uuidString + ".mov")
    }
    var saved: Bool { FileManager.default.fileExists(atPath: offlineURL.path) }
    var playback: URL? {
        if saved { return offlineURL }
        guard let source = URL(string: url), source.scheme == "https" else { return nil }
        return source
    }

    // Copy only the authorized interval. Keep bookmarks relocatable across app updates.
    func saveInterval(from source: URL) async throws {
        let granted = source.startAccessingSecurityScopedResource()
        defer { if granted { source.stopAccessingSecurityScopedResource() } }
        let asset = AVURLAsset(url: source)
        let duration = try await asset.load(.duration)
        guard duration.seconds.isFinite, duration.seconds >= Double(end),
            let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality)
        else { throw ClipError.duration }
        try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        export.timeRange = .init(
            start: CMTime(seconds: Double(start), preferredTimescale: 600),
            end: CMTime(seconds: Double(end), preferredTimescale: 600))
        let temporary = Self.directory.appending(path: UUID().uuidString + ".mov")
        defer {
            if FileManager.default.fileExists(atPath: temporary.path) {
                try? FileManager.default.removeItem(at: temporary)
            }
        }
        try await export.export(to: temporary, as: .mov)
        try FileManager.default.moveItem(at: temporary, to: offlineURL)
    }
    enum ClipError: LocalizedError {
        case duration
        var errorDescription: String? {
            "Choose a supported video and an interval entirely inside that recording."
        }
    }
}

struct ClipPlayer: View {
    let clip: FilmClip
    @State private var player = AVPlayer()
    @State private var error: String?
    @State private var exporting = false
    @State private var downloaded = false
    @State private var showFile = false
    private func load() {
        guard let url = clip.playback else {
            error = "This recording is missing."
            return
        }
        downloaded = clip.saved
        let item = AVPlayerItem(url: url)
        item.forwardPlaybackEndTime = CMTime(
            seconds: Double(downloaded ? clip.end - clip.start : clip.end), preferredTimescale: 600)
        item.reversePlaybackEndTime = CMTime(seconds: Double(downloaded ? 0 : clip.start), preferredTimescale: 600)
        player.replaceCurrentItem(with: item)
        player.seek(to: item.reversePlaybackEndTime, toleranceBefore: .zero, toleranceAfter: .zero)
    }
    var body: some View {
        VStack(spacing: 16) {
            VideoPlayer(player: player).frame(minHeight: 230, maxHeight: 440)
            Text("#\(String(clip.team)) · \(clip.match) · \(clip.start)–\(clip.end)s")
            if downloaded { Label("Available offline", systemImage: "checkmark.circle.fill") }
            if let url = URL(string: clip.url), url.scheme == "https" {
                Link("Original video", destination: url)
                if !downloaded {
                    Button("Save authorized interval offline") {
                        exporting = true
                        Task {
                            do {
                                try await clip.saveInterval(from: url)
                                load()
                            } catch { self.error = error.localizedDescription }
                            exporting = false
                        }
                    }.disabled(exporting)
                }
            }
            if exporting { ProgressView("Saving clip…") }
            if let error { Text(error).font(.caption) }
        }.padding().navigationTitle(clip.title).onAppear { load() }.onDisappear { player.pause() }
    }
}

struct CompareFootage: View {
    let first: FilmClip
    let second: FilmClip
    @State private var left = AVPlayer()
    @State private var right = AVPlayer()
    private func reset(_ player: AVPlayer, _ clip: FilmClip) {
        guard let url = clip.playback else { return }
        let item = AVPlayerItem(url: url)
        item.reversePlaybackEndTime = CMTime(seconds: Double(clip.saved ? 0 : clip.start), preferredTimescale: 600)
        item.forwardPlaybackEndTime = CMTime(
            seconds: Double(clip.saved ? clip.end - clip.start : clip.end), preferredTimescale: 600)
        player.replaceCurrentItem(with: item)
        player.seek(to: item.reversePlaybackEndTime, toleranceBefore: .zero, toleranceAfter: .zero)
    }
    var body: some View {
        VStack {
            GeometryReader { geo in
                let layout =
                    geo.size.width > geo.size.height ? AnyLayout(HStackLayout()) : AnyLayout(VStackLayout())
                layout {
                    VStack {
                        Text(first.title)
                        VideoPlayer(player: left)
                    }
                    VStack {
                        Text(second.title)
                        VideoPlayer(player: right)
                    }
                }
            }
            HStack {
                Button("Play both") {
                    left.play()
                    right.play()
                }
                Button("Pause") {
                    left.pause()
                    right.pause()
                }
                Button("Reset") {
                    reset(left, first)
                    reset(right, second)
                }
            }.buttonStyle(.bordered)
        }.navigationTitle("Compare clips")
            .onAppear {
                right.isMuted = true
                reset(left, first)
                reset(right, second)
            }
            .onDisappear {
                left.pause()
                right.pause()
            }
    }
}

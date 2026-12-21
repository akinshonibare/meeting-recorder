import AVFoundation
import Foundation
import Observation

struct Meeting: Identifiable, Hashable {
    let id: URL
    var title: String
    var started: Date?
    var duration: Double
    var hasSummary: Bool
    var hasTranscript: Bool
    var shotCount: Int
    var hasVideo: Bool
    /// Still being recorded: the raw track is there and hasn't been turned into audio.m4a yet.
    var isRecording = false

    var folder: URL { id }
    var metaURL: URL { id.appendingPathComponent("meta.json") }
    var summaryURL: URL { id.appendingPathComponent("summary.md") }
    var transcriptURL: URL { id.appendingPathComponent("transcript.json") }
    var audioURL: URL { id.appendingPathComponent("audio.m4a") }
    var videoURL: URL { id.appendingPathComponent("screen.mov") }
    var questionsURL: URL { id.appendingPathComponent("questions.json") }
    var marksURL: URL { id.appendingPathComponent("marks.json") }

    /// Screen snapshots, oldest first. The file name is the second it was taken.
    var shots: [Shot] {
        let dir = id.appendingPathComponent("shots")
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "jpg" }
            .compactMap { url in Double(url.deletingPathExtension().lastPathComponent).map { Shot(time: $0, url: url) } }
            .sorted { $0.time < $1.time }
    }

    var marks: [Double] {
        guard let data = try? Data(contentsOf: marksURL),
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return list.compactMap { $0["t"] as? Double }.sorted()
    }

    /// Change the title in meta.json (the folder name stays as it is).
    func setTitle(_ title: String) {
        guard let data = try? Data(contentsOf: metaURL),
              var meta = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        meta["title"] = title
        if let out = try? JSONSerialization.data(withJSONObject: meta, options: [.prettyPrinted, .sortedKeys]) {
            try? out.write(to: metaURL)
        }
        // The notes and transcript start with "# <title>": keep them in step, so copies carry the new name.
        for (url, suffix) in [(summaryURL, ""), (id.appendingPathComponent("transcript.md"), " (transcript)")] {
            guard var lines = (try? String(contentsOf: url, encoding: .utf8))?.components(separatedBy: "\n"),
                  lines.first?.hasPrefix("# ") == true else { continue }
            lines[0] = "# \(title)\(suffix)"
            try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        }
    }
}

struct Shot: Identifiable, Hashable {
    let time: Double
    let url: URL
    var id: URL { url }
}

struct Line: Decodable, Hashable {
    let start: Double
    let end: Double
    let text: String
    let speaker: String
}

struct QA: Decodable, Hashable, Identifiable {
    let question: String
    let answer: String
    let at: String
    var id: String { at + question }
}

/// The meetings in ~/Meetings, newest first.
@MainActor @Observable
final class Library {
    static let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Meetings")

    var meetings: [Meeting] = []
    var selection: URL?

    private static let iso: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return f
    }()

    func reload() {
        let fm = FileManager.default
        let dirs = (try? fm.contentsOfDirectory(at: Self.root, includingPropertiesForKeys: nil)) ?? []
        meetings = dirs.compactMap { dir -> Meeting? in
            guard let data = try? Data(contentsOf: dir.appendingPathComponent("meta.json")),
                  let meta = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            let title = (meta["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Untitled meeting"
            let shots = (try? fm.contentsOfDirectory(atPath: dir.appendingPathComponent("shots").path))?
                .filter { $0.hasSuffix(".jpg") }.count ?? 0
            return Meeting(
                id: dir,
                title: title,
                started: (meta["started_at"] as? String).flatMap { Self.iso.date(from: String($0.prefix(19))) },
                duration: meta["duration"] as? Double ?? 0,
                hasSummary: fm.fileExists(atPath: dir.appendingPathComponent("summary.md").path),
                hasTranscript: fm.fileExists(atPath: dir.appendingPathComponent("transcript.json").path),
                shotCount: shots,
                hasVideo: fm.fileExists(atPath: dir.appendingPathComponent("screen.mov").path),
                isRecording: fm.fileExists(atPath: dir.appendingPathComponent("system.caf").path)
            )
        }
        .sorted { ($0.started ?? .distantPast) > ($1.started ?? .distantPast) }
        if let sel = selection, !meetings.contains(where: { $0.id == sel }) { selection = nil }
        if selection == nil { selection = meetings.first?.id }
    }

    func meeting(_ id: URL?) -> Meeting? { meetings.first { $0.id == id } }

    /// Sidebar sections: Today, Yesterday, weekday names this week, then months.
    var sections: [(String, [Meeting])] { Self.group(meetings) }

    static func group(_ list: [Meeting]) -> [(String, [Meeting])] {
        let cal = Calendar.current
        var order: [String] = []
        var groups: [String: [Meeting]] = [:]
        for m in list {
            let key: String
            if let d = m.started {
                if cal.isDateInToday(d) { key = "Today" }
                else if cal.isDateInYesterday(d) { key = "Yesterday" }
                else if let days = cal.dateComponents([.day], from: d, to: Date()).day, days < 7 {
                    key = d.formatted(.dateTime.weekday(.wide))
                } else { key = d.formatted(.dateTime.month(.wide).year()) }
            } else { key = "Earlier" }
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(m)
        }
        return order.map { ($0, groups[$0]!) }
    }
}

/// Plays a meeting's audio and reports the playhead, so everything else can follow along.
@MainActor @Observable
final class Player {
    var time: Double = 0
    var duration: Double = 0
    var playing = false
    var available = false
    var rate: Float = 1 { didSet { if playing { player?.rate = rate } } }
    private var player: AVPlayer?
    private var token: Any?

    func load(_ url: URL, duration: Double) {
        unload()
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let p = AVPlayer(url: url)
        token = p.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.2, preferredTimescale: 600), queue: .main) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.time = t.seconds
                self.playing = (self.player?.rate ?? 0) > 0
            }
        }
        player = p
        self.duration = duration
        available = true
    }

    func unload() {
        player?.pause()
        if let token { player?.removeTimeObserver(token) }
        token = nil
        player = nil
        playing = false
        available = false
        time = 0
    }

    func seek(_ seconds: Double) {
        let s = min(max(0, seconds), max(duration, 0))
        time = s
        player?.seek(to: CMTime(seconds: s, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func play(from seconds: Double) {
        seek(seconds - 0.3)
        player?.playImmediately(atRate: rate)
        playing = true
    }

    func skip(_ by: Double) { seek(time + by) }

    func toggle() {
        guard let player else { return }
        if player.rate > 0 {
            player.pause()
            playing = false
        } else {
            if duration > 0 && time >= duration - 0.5 { seek(0) }
            player.playImmediately(atRate: rate)
            playing = true
        }
    }

    func pause() {
        player?.pause()
        playing = false
    }
}

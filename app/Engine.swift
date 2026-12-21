import AppKit
import Foundation
import Observation

/// Runs the `meeting` command (record / summarize / import / ask …) and reports what it's doing.
@MainActor @Observable
final class Engine {
    enum Phase: Equatable {
        case idle
        case starting
        case recording(since: Date)
        case processing
        case failed(String)
    }

    /// The steps after a recording stops, in order, for the progress list.
    enum Step: Int, CaseIterable {
        case audio, voices, words, notes
        var label: String {
            switch self {
            case .audio: "Saving audio"
            case .voices: "Telling voices apart"
            case .words: "Transcribing"
            case .notes: "Writing notes with Claude"
            }
        }
    }

    var phase: Phase = .idle
    var needsPermission = false
    var step: Step?
    var stepDetail = ""
    var title = ""
    var now = Date()

    // Live while recording
    var folder: URL?
    var micLevels: [Float] = Array(repeating: 0, count: 48)
    var callLevels: [Float] = Array(repeating: 0, count: 48)
    var shots = 0
    var latestShot: URL?
    var marks: [Double] = []

    // Options, remembered between launches
    var inPerson: Bool { didSet { defaults.set(inPerson, forKey: "inPerson") } }
    var snapshots: Bool { didSet { defaults.set(snapshots, forKey: "snapshots") } }
    var video: Bool { didSet { defaults.set(video, forKey: "video") } }

    /// Called with the meeting folder each time a run finishes.
    var onFinished: ((URL?) -> Void)?

    private let defaults = UserDefaults.standard
    private var process: Process?
    private var pending = ""
    private var savedIn: URL?
    private var lastLines: [String] = []
    private var ticker: Timer?

    nonisolated static let home = FileManager.default.homeDirectoryForCurrentUser.path
    nonisolated static let cli = home + "/.local/bin/meeting"

    init() {
        inPerson = defaults.bool(forKey: "inPerson")
        snapshots = defaults.object(forKey: "snapshots") as? Bool ?? true
        video = defaults.bool(forKey: "video")
    }

    var isBusy: Bool { process != nil }
    var isRecording: Bool { if case .recording = phase { true } else { false } }
    var elapsed: Double { if case .recording(let since) = phase { now.timeIntervalSince(since) } else { 0 } }

    // MARK: recording

    func toggleRecording() {
        switch phase {
        case .idle, .failed: startRecording()
        case .recording: stopRecording()
        default: break
        }
    }

    func startRecording() {
        var args = ["record"]
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { args.append(t) }
        if inPerson { args.append("--room") }
        if !snapshots { args.append("--no-shots") }
        if video { args.append("--video") }
        needsPermission = false
        shots = 0
        latestShot = nil
        marks = []
        micLevels = micLevels.map { _ in 0 }
        callLevels = callLevels.map { _ in 0 }
        launch(args, starting: true)
    }

    func stopRecording() {
        guard isRecording else { return }
        process?.interrupt()  // SIGINT: the CLI stops capture, then transcribes and summarizes
        stopTicker()
        phase = .processing
        step = .audio
        stepDetail = ""
    }

    /// "This bit matters": saved with the meeting, and the notes make sure to cover it.
    func markMoment() {
        guard isRecording, let folder else { return }
        let t = elapsed
        marks.append(t)
        let url = folder.appendingPathComponent("marks.json")
        let entries = marks.map { ["t": $0] }
        if let data = try? JSONSerialization.data(withJSONObject: entries, options: .prettyPrinted) {
            try? data.write(to: url)
        }
    }

    // MARK: other jobs

    func resummarize(_ dir: URL) { launch(["summarize", dir.path], starting: false, from: .notes) }
    func reprocess(_ dir: URL) { launch(["process", dir.path], starting: false, from: .audio) }
    func importFile(_ file: URL) { launch(["import", file.path], starting: false, from: .audio) }

    /// Short jobs whose output the caller wants (ask, rename-speaker). Runs alongside anything else.
    nonisolated static func run(_ args: [String]) async -> (ok: Bool, out: String, err: String) {
        await withCheckedContinuation { cont in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: cli)
            p.arguments = args
            p.environment = environment()
            let out = Pipe(), err = Pipe()
            p.standardOutput = out
            p.standardError = err
            p.terminationHandler = { proc in
                let o = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                let e = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                cont.resume(returning: (proc.terminationStatus == 0, o, e))
            }
            do { try p.run() } catch { cont.resume(returning: (false, "", error.localizedDescription)) }
        }
    }

    nonisolated static func environment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        env["PYTHONUNBUFFERED"] = "1"
        env["MEETING_APP"] = "1"
        return env
    }

    private func launch(_ args: [String], starting: Bool, from: Step? = nil) {
        guard process == nil else { return }
        guard FileManager.default.isExecutableFile(atPath: Self.cli) else {
            phase = .failed("The `meeting` command isn't installed. Run install.sh in the meeting-recorder folder.")
            return
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: Self.cli)
        p.arguments = args
        p.environment = Self.environment()

        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        out.fileHandleForReading.readabilityHandler = { h in _ = h.availableData }
        err.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            guard !data.isEmpty, let s = String(data: data, encoding: .utf8) else { return }
            Task { @MainActor in self?.consume(s) }
        }
        p.terminationHandler = { [weak self] proc in
            let status = proc.terminationStatus
            Task { @MainActor in self?.ended(status) }
        }

        savedIn = nil
        lastLines = []
        pending = ""
        do {
            try p.run()
        } catch {
            phase = .failed("Couldn't start: \(error.localizedDescription)")
            return
        }
        process = p
        if starting {
            phase = .starting
        } else {
            phase = .processing
            step = from
            stepDetail = ""
        }
    }

    private func consume(_ chunk: String) {
        pending += chunk
        var parts = pending.components(separatedBy: CharacterSet(charactersIn: "\r\n"))
        pending = parts.removeLast()
        for raw in parts {
            let line = raw.replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }

            if line.hasPrefix("@level ") {
                let v = line.split(separator: " ").dropFirst().compactMap { Float($0) }
                if v.count == 2 {
                    micLevels.removeFirst(); micLevels.append(v[0])
                    callLevels.removeFirst(); callLevels.append(v[1])
                }
            } else if line.hasPrefix("@recording ") {
                folder = URL(fileURLWithPath: String(line.dropFirst("@recording ".count)))
                phase = .recording(since: Date())
                startTicker()
            } else if line.hasPrefix("@shot "), let folder {
                shots += 1
                latestShot = folder.appendingPathComponent("shots").appendingPathComponent(String(line.dropFirst(6)))
            } else if line.hasPrefix("Saved in: ") {
                savedIn = URL(fileURLWithPath: String(line.dropFirst("Saved in: ".count)))
            } else if line.hasPrefix("• ") {
                progress(String(line.dropFirst(2)))
            } else if !line.hasPrefix("@") {
                lastLines.append(line)
                if lastLines.count > 6 { lastLines.removeFirst() }
            }
        }
    }

    private func progress(_ s: String) {
        if isRecording { stopTicker(); phase = .processing }
        if s.hasPrefix("saving compressed") || s.hasPrefix("stopped") { step = .audio; stepDetail = "" }
        else if s.hasPrefix("separating speakers") {
            step = .voices
            stepDetail = s.split(separator: " ").last.map(String.init) ?? ""
        }
        else if s.hasPrefix("transcribing") || s.hasPrefix("removed") { step = .words; stepDetail = "" }
        else if s.hasPrefix("transcript done") { step = .notes; stepDetail = "" }
        else if s.hasPrefix("summarizing") || s.hasPrefix("asking") { step = .notes; stepDetail = "" }
        else if s.hasPrefix("importing") { step = .audio; stepDetail = "" }
    }

    private func ended(_ status: Int32) {
        stopTicker()
        process = nil
        step = nil
        folder = nil
        if status == 0 || savedIn != nil {
            phase = .idle
            title = ""
            onFinished?(savedIn)
        } else {
            let msg = lastLines.filter { !$0.hasPrefix("Traceback") }.suffix(3).joined(separator: "\n")
            if msg.contains("TCC") || msg.lowercased().contains("permission") || msg.contains("declined") {
                needsPermission = true
                phase = .failed("Meeting Recorder isn't allowed to record yet. Turn it on under Screen & System Audio Recording (and Microphone), then try again.")
            } else {
                phase = .failed(msg.isEmpty ? "Stopped with an error (code \(status))." : msg)
            }
            onFinished?(nil)
        }
    }

    private func startTicker() {
        now = Date()
        ticker = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.now = Date() }
        }
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
    }

    /// Quitting mid-recording: stop the capture; the CLI keeps going and finishes the notes.
    func prepareToQuit() {
        if isRecording { process?.interrupt() }
    }
}

func clock(_ seconds: Double) -> String {
    let s = max(0, Int(seconds))
    return s >= 3600
        ? String(format: "%d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60)
        : String(format: "%02d:%02d", s / 60, s % 60)
}

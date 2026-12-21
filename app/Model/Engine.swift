import AppKit
import AVFoundation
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
    /// The last recording's folder, kept after it ends (the Assist panel opens its screen pictures).
    var lastFolder: URL?
    var micLevels: [Float] = Array(repeating: 0, count: 48)
    var callLevels: [Float] = Array(repeating: 0, count: 48)
    var shots = 0
    var latestShot: URL?
    var marks: [Double] = []

    // Options, remembered between launches
    var inPerson: Bool { didSet { defaults.set(inPerson, forKey: "inPerson") } }
    var snapshots: Bool { didSet { defaults.set(snapshots, forKey: "snapshots") } }
    var video: Bool { didSet { defaults.set(video, forKey: "video") } }

    // Assist: suggested answers during the meeting. Off unless turned on.
    var assistEnabled: Bool {
        didSet { defaults.set(assistEnabled, forKey: "assistEnabled"); onAssistEnabled?(assistEnabled) }
    }
    /// Called when Assist is turned on or off (to register its hotkeys).
    var onAssistEnabled: ((Bool) -> Void)?
    /// Spot questions asked on the call and answer them without being asked.
    var assistAuto: Bool { didSet { defaults.set(assistAuto, forKey: "assistAuto"); send(["cmd": "auto", "on": assistAuto]) } }
    /// Also look at each new screen for a question or task.
    var assistScreenAuto: Bool {
        didSet { defaults.set(assistScreenAuto, forKey: "assistScreenAuto"); send(["cmd": "screen_auto", "on": assistScreenAuto]) }
    }
    var assistWeb: Bool { didSet { defaults.set(assistWeb, forKey: "assistWeb"); send(["cmd": "web", "on": assistWeb]) } }
    /// What this meeting is about, used in every answer. Typed before or during the meeting.
    var brief = ""
    let assist = AssistState()
    /// Called when a recording with Assist starts, to bring up the panel.
    var onAssistStart: (() -> Void)?

    /// Called with the meeting folder each time a run finishes.
    var onFinished: ((URL?) -> Void)?

    private let defaults = UserDefaults.standard
    private var process: Process?
    private var input: FileHandle?
    private var pending = ""
    private var savedIn: URL?
    private var failure: (permission: Bool, message: String)?
    private var lastLines: [String] = []
    private var ticker: Timer?

    nonisolated static let home = FileManager.default.homeDirectoryForCurrentUser.path
    nonisolated static let cli = home + "/.local/bin/meeting"

    init() {
        inPerson = defaults.bool(forKey: "inPerson")
        snapshots = defaults.object(forKey: "snapshots") as? Bool ?? true
        video = defaults.bool(forKey: "video")
        assistEnabled = defaults.bool(forKey: "assistEnabled")
        assistAuto = defaults.object(forKey: "assistAuto") as? Bool ?? true
        assistScreenAuto = defaults.bool(forKey: "assistScreenAuto")
        assistWeb = defaults.bool(forKey: "assistWeb")
    }

    /// Whether the recording in progress has Assist.
    var assisting: Bool { isRecording && assist.active }

    // MARK: assist commands (see src/meeting/events.py)

    func answerLatest() { send(["cmd": "answer"]) }
    func answerScreen() { send(["cmd": "screen"]) }
    func expand(_ id: Int) { send(["cmd": "expand", "id": id]) }
    func ask(_ text: String) { send(["cmd": "ask", "text": text]) }
    func sendBrief() { send(["cmd": "brief", "text": brief]) }

    /// The folder of notes Assist answers from (made on first use, with a README).
    func openAssistNotes() {
        let dir = URL(fileURLWithPath: Self.home + "/Library/Application Support/meeting-recorder/assist")
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let readme = """
            Put anything here that Assist should know when it suggests answers during a meeting:
            your CV, notes about your work or business, product FAQs, prices, an intake form with your answers,
            code snippets. Plain text and Markdown work best; PDFs and other files are read when needed.

            """
            try? readme.write(to: dir.appendingPathComponent("README.txt"), atomically: true, encoding: .utf8)
        }
        NSWorkspace.shared.open(dir)
    }

    private func send(_ command: [String: Any]) {
        guard let input, assist.active,
              var data = try? JSONSerialization.data(withJSONObject: command) else { return }
        data.append(0x0A)
        try? input.write(contentsOf: data)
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
        // Ask macOS for the two permissions from the app itself, so the prompts appear and belong to
        // Meeting Recorder (the capture helper runs under it, two processes down).
        if !CGPreflightScreenCaptureAccess() {
            CGRequestScreenCaptureAccess()  // shows the prompt the first time; returns at once
            if !CGPreflightScreenCaptureAccess() {
                needsPermission = true
                phase = .failed("Meeting Recorder isn't allowed to record yet. Allow it when macOS asks (or under Screen & System Audio Recording), then try again.")
                return
            }
        }
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
                DispatchQueue.main.async { self?.startRecording() }
            }
            return
        }
        var args = ["record"]
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { args.append(t) }
        if inPerson { args.append("--room") }
        if !snapshots { args.append("--no-shots") }
        if video { args.append("--video") }
        assist.reset(active: assistEnabled)
        if assistEnabled {
            args.append("--assist")
            let b = brief.trimmingCharacters(in: .whitespacesAndNewlines)
            if !b.isEmpty { args += ["--brief", b] }
            if !assistAuto { args.append("--no-auto") }
            if assistScreenAuto { args.append("--screen-auto") }
            if assistWeb { args.append("--web") }
        }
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
        assist.active = false  // answers already on their way still arrive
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

        let out = Pipe(), err = Pipe(), inPipe = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = inPipe
        input = inPipe.fileHandleForWriting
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
        failure = nil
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

            if let event = EngineEvent.parse(line) {
                handle(event)
            } else if !line.hasPrefix("@") {
                lastLines.append(line)
                if lastLines.count > 6 { lastLines.removeFirst() }
            }
        }
    }

    private func handle(_ event: EngineEvent) {
        switch event {
        case .recording(let dir):
            folder = dir
            lastFolder = dir
            phase = .recording(since: Date())
            startTicker()
            if assist.active { onAssistStart?() }
        case .line(let line):
            assist.add(line)
        case .assist(let e):
            assist.apply(e)
        case .level(let mic, let call):
            micLevels.removeFirst(); micLevels.append(mic)
            callLevels.removeFirst(); callLevels.append(call)
        case .shot(let file):
            guard let folder else { return }
            shots += 1
            latestShot = folder.appendingPathComponent("shots").appendingPathComponent(file)
        case .step(let s, let detail):
            if isRecording { stopTicker(); phase = .processing }
            step = s
            stepDetail = detail
        case .saved(let dir):
            savedIn = dir
        case .error(let permission, let message):
            failure = (permission, message)
        }
    }

    private func ended(_ status: Int32) {
        stopTicker()
        process = nil
        try? input?.close()
        input = nil
        assist.active = false
        step = nil
        folder = nil
        if status == 0 || savedIn != nil {
            phase = .idle
            title = ""
            onFinished?(savedIn)
        } else {
            let msg = failure?.message
                ?? lastLines.filter { !$0.hasPrefix("Traceback") }.suffix(3).joined(separator: "\n")
            if failure?.permission == true {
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

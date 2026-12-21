import AppKit
import SwiftUI

// MARK: - one meeting

struct MeetingDetail: View {
    let meeting: Meeting
    let engine: Engine
    let library: Library

    enum Tab: Hashable { case summary, transcript, screens, ask, video }
    @State private var tab: Tab = .summary
    @State private var summary = ""
    @State private var lines: [Line] = []
    @State private var shots: [Shot] = []
    @State private var marks: [Double] = []
    @State private var player = Player()
    @State private var lightbox: Shot?
    @State private var confirmDelete = false
    @State private var fixing: FixRequest?
    @State private var transcriptFilter = ""

    var speakers: [String] { Array(NSOrderedSet(array: lines.map(\.speaker))) as? [String] ?? [] }

    var body: some View {
        VStack(spacing: 0) {
            DetailHeader(meeting: meeting, lines: lines, speakers: speakers, tab: $tab,
                         shotCount: shots.count, hasVideo: meeting.hasVideo, library: library, reload: load)
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            if player.available {
                Divider()
                PlayerBar(player: player, lines: lines, speakers: speakers, shots: shots, marks: marks)
            }
        }
        .toolbar { toolbar }
        .task(id: meeting.id) { load() }
        .onChange(of: engine.phase) { _, phase in if phase == .idle { load() } }
        .onDisappear { player.unload() }
        .environment(\.openURL, OpenURLAction { url in
            if url.scheme == "seek", let s = Double(url.host() ?? "") {
                player.play(from: s)
                return .handled
            }
            return .systemAction
        })
        .sheet(item: $fixing) { request in
            FixWordForm(heard: request.heard, meeting: meeting) { fixed, all in
                fixing = nil
                guard let fixed else { return }
                load()
                if all { library.reload() }
                // Show the corrected word highlighted wherever it now appears.
                if tab == .transcript { transcriptFilter = fixed }
            }
        }
        .sheet(item: $lightbox) { shot in
            Lightbox(shots: shots, current: shot) { t in
                lightbox = nil
                player.play(from: t)
            }
        }
        .confirmationDialog("Move “\(meeting.title)” to the Trash?", isPresented: $confirmDelete) {
            Button("Move to Trash", role: .destructive) {
                player.unload()
                try? FileManager.default.trashItem(at: meeting.folder, resultingItemURL: nil)
                library.selection = nil
                library.reload()
            }
        } message: {
            Text("Audio, transcript, screenshots and notes go to the Trash. You can put them back from there.")
        }
    }

    private func load() {
        summary = (try? String(contentsOf: meeting.summaryURL, encoding: .utf8)) ?? ""
        lines = (try? JSONDecoder().decode([Line].self, from: Data(contentsOf: meeting.transcriptURL))) ?? []
        shots = meeting.shots
        marks = meeting.marks
        if summary.isEmpty && !lines.isEmpty && tab == .summary { tab = .transcript }
        if !player.available { player.load(meeting.audioURL, duration: meeting.duration) }
    }

    @ViewBuilder private var content: some View {
        switch tab {
        case .summary:
            SummaryTab(summary: $summary, meeting: meeting, engine: engine, hasTranscript: !lines.isEmpty)
        case .transcript:
            TranscriptTab(lines: lines, speakers: speakers, shots: shots, marks: marks, player: player,
                          filter: $transcriptFilter, openShot: { lightbox = $0 }, fixWord: { startFix($0) },
                          recording: meeting.isRecording)
        case .screens:
            ScreensTab(shots: shots, lines: lines) { lightbox = $0 }
        case .ask:
            AskTab(meeting: meeting)
        case .video:
            VideoTab(url: meeting.videoURL, audio: player)
        }
    }

    private func startFix(_ heard: String) {
        fixing = FixRequest(heard: heard)
    }

    /// A short phrase on the clipboard that appears in this transcript: probably the word the
    /// person just selected and copied to fix.
    private var copiedPhrase: String {
        guard let s = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !s.isEmpty, s.count <= 40, !s.contains("\n"),
              lines.contains(where: { $0.text.range(of: s, options: .caseInsensitive) != nil })
        else { return "" }
        return s
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup {
            Button { startFix(copiedPhrase) } label: { Label("Fix a word", systemImage: "character.cursor.ibeam") }
                .help("Fix a misheard word everywhere in this meeting, and teach it for next time")
                .disabled(lines.isEmpty || engine.isBusy)
            Menu {
                Button("Copy notes") { copy(summaryText) }
                Button("Copy transcript") { copy(transcriptText) }
                Button("Copy both") { copy(summaryText + "\n\n---\n\n" + transcriptText) }
            } label: { Label("Copy", systemImage: "doc.on.doc") }
                .help("Copy as text")
            Menu {
                Button("Redo the notes with Claude") { engine.resummarize(meeting.folder) }
                Button("Redo transcript and notes") { engine.reprocess(meeting.folder) }
                Divider()
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([meeting.folder]) }
                Button("Open notes in editor") { NSWorkspace.shared.open(meeting.summaryURL) }
                Divider()
                Button("Move to Trash…", role: .destructive) { confirmDelete = true }
            } label: { Label("More", systemImage: "ellipsis.circle") }
                .disabled(engine.isBusy)
        }
    }

    private var summaryText: String { summary.components(separatedBy: "\n---\n").first ?? summary }
    private var transcriptText: String {
        lines.map { "\($0.speaker) [\(clock($0.start))]: \($0.text)" }.joined(separator: "\n\n")
    }
    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
}

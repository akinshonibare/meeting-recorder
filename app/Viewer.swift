import AppKit
import AVKit
import SwiftUI

/// The meetings window. Plain AppKit window so a menu bar app can bring it to the front.
@MainActor
final class ViewerWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let engine: Engine
    private let library: Library

    init(engine: Engine, library: Library) {
        self.engine = engine
        self.library = library
    }

    func show() {
        library.reload()
        if window == nil {
            let w = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 1120, height: 760),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered, defer: false)
            w.title = "Meetings"
            w.titlebarAppearsTransparent = true
            w.contentView = NSHostingView(rootView: ViewerView(engine: engine, library: library))
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.minSize = NSSize(width: 820, height: 520)
            w.center()
            w.setFrameAutosaveName("MeetingsViewer")
            window = w
        }
        NSApp.setActivationPolicy(.regular)  // in the Dock and Cmd-Tab while the window is open
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func windowWillClose(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }
}

// MARK: - window

struct ViewerView: View {
    let engine: Engine
    @Bindable var library: Library
    @State private var search = ""

    private var filtered: [Meeting] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return library.meetings }
        return library.meetings.filter { m in
            if m.title.lowercased().contains(q) { return true }
            for url in [m.summaryURL, m.id.appendingPathComponent("transcript.md")] {
                if let s = try? String(contentsOf: url, encoding: .utf8), s.lowercased().contains(q) { return true }
            }
            return false
        }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $library.selection) {
                ForEach(Library.group(filtered), id: \.0) { section, items in
                    Section(section) {
                        ForEach(items) { m in SidebarRow(meeting: m).tag(m.id) }
                    }
                }
            }
            .searchable(text: $search, placement: .sidebar, prompt: "Search all meetings")
            .navigationSplitViewColumnWidth(min: 230, ideal: 280)
            .safeAreaInset(edge: .top) { LiveCard(engine: engine) }
            .safeAreaInset(edge: .bottom) { ProcessingCard(engine: engine) }
            .overlay {
                if library.meetings.isEmpty {
                    Text("No meetings yet").foregroundStyle(.secondary)
                } else if filtered.isEmpty {
                    ContentUnavailableView.search(text: search)
                }
            }
        } detail: {
            if let m = library.meeting(library.selection) {
                MeetingDetail(meeting: m, engine: engine, library: library).id(m.id)
            } else {
                Welcome(engine: engine)
            }
        }
        .onChange(of: engine.phase) { _, phase in if phase == .idle { library.reload() } }
    }
}

struct SidebarRow: View {
    let meeting: Meeting

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(meeting.title).font(.body.weight(.medium)).lineLimit(2)
            HStack(spacing: 6) {
                if let d = meeting.started { Text(d.formatted(date: .omitted, time: .shortened)) }
                if meeting.duration > 0 { Text(clock(meeting.duration)) }
                if meeting.shotCount > 0 { Image(systemName: "photo") }
                if meeting.hasVideo { Image(systemName: "video") }
                if !meeting.hasTranscript { Text("processing").italic() }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 3)
    }
}

/// Top of the sidebar while recording.
struct LiveCard: View {
    let engine: Engine

    var body: some View {
        if engine.isRecording {
            HStack(spacing: 10) {
                PulsingDot()
                VStack(alignment: .leading, spacing: 1) {
                    Text("Recording").font(.callout.weight(.semibold))
                    Text(clock(engine.elapsed)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                Spacer()
                Button { engine.markMoment() } label: { Image(systemName: "star") }.help("Mark this moment")
                Button("Stop") { engine.stopRecording() }.buttonStyle(.borderedProminent).controlSize(.small)
            }
            .padding(10)
            .background(.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal, 10).padding(.top, 4)
        }
    }
}

struct ProcessingCard: View {
    let engine: Engine

    var body: some View {
        if engine.phase == .processing {
            StepList(engine: engine)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                .padding(10)
        }
    }
}

struct Welcome: View {
    let engine: Engine

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "person.2.wave.2").font(.system(size: 56, weight: .light)).foregroundStyle(.secondary)
            Text("Record a meeting").font(.title.weight(.semibold))
            Text("Everything is transcribed on this Mac. Claude writes the notes.")
                .foregroundStyle(.secondary)
            Button { engine.startRecording() } label: {
                Label("Start recording", systemImage: "record.circle").padding(.horizontal, 8)
            }
            .buttonStyle(.borderedProminent).tint(.red).controlSize(.large)
            .disabled(engine.isBusy)
            Text("or press \(HotKey.display) anywhere").font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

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
                          filter: $transcriptFilter, openShot: { lightbox = $0 }, fixWord: { startFix($0) })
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

// MARK: - header

struct DetailHeader: View {
    let meeting: Meeting
    let lines: [Line]
    let speakers: [String]
    @Binding var tab: MeetingDetail.Tab
    let shotCount: Int
    let hasVideo: Bool
    let library: Library
    let reload: () -> Void

    @State private var editingTitle = false
    @State private var draftTitle = ""
    @FocusState private var titleFocused: Bool

    private var talkTime: [(String, Double)] {
        var t: [String: Double] = [:]
        for l in lines { t[l.speaker, default: 0] += max(0, l.end - l.start) }
        return speakers.map { ($0, t[$0] ?? 0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            title
            HStack(spacing: 10) {
                if let d = meeting.started {
                    Label(d.formatted(.dateTime.weekday(.wide).month(.wide).day().hour().minute()), systemImage: "calendar")
                }
                if meeting.duration > 0 { Label(clock(meeting.duration), systemImage: "clock") }
            }
            .font(.callout).foregroundStyle(.secondary).labelStyle(.titleAndIcon)

            if !speakers.isEmpty {
                let total = max(talkTime.map(\.1).reduce(0, +), 1)
                HStack(spacing: 6) {
                    ForEach(talkTime, id: \.0) { name, secs in
                        SpeakerChip(name: name, share: secs / total, color: SpeakerColor.of(name, in: speakers),
                                    meeting: meeting, reload: reload)
                    }
                }
                TalkBar(parts: talkTime.map { ($0.1 / total, SpeakerColor.of($0.0, in: speakers)) })
            }

            Picker("", selection: $tab) {
                Text("Notes").tag(MeetingDetail.Tab.summary)
                Text("Transcript").tag(MeetingDetail.Tab.transcript)
                if shotCount > 0 { Text("Screens (\(shotCount))").tag(MeetingDetail.Tab.screens) }
                Text("Ask Claude").tag(MeetingDetail.Tab.ask)
                if hasVideo { Text("Video").tag(MeetingDetail.Tab.video) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 28).padding(.top, 8).padding(.bottom, 14)
    }

    @ViewBuilder private var title: some View {
        if editingTitle {
            TextField("Title", text: $draftTitle)
                .font(.title.weight(.bold))
                .textFieldStyle(.plain)
                .focused($titleFocused)
                .onSubmit(saveTitle)
                .onExitCommand { editingTitle = false }
                .onAppear { titleFocused = true }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(meeting.title).font(.title.weight(.bold)).textSelection(.enabled)
                Button { draftTitle = meeting.title; editingTitle = true } label: {
                    Image(systemName: "pencil").foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("Rename this meeting")
            }
        }
    }

    private func saveTitle() {
        let t = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { meeting.setTitle(t) }
        editingTitle = false
        library.reload()
    }
}

/// A speaker's name and share of the talking. Click to rename them everywhere.
struct SpeakerChip: View {
    let name: String
    let share: Double
    let color: Color
    let meeting: Meeting
    let reload: () -> Void
    @State private var renaming = false
    @State private var draft = ""
    @State private var busy = false

    var body: some View {
        Button { draft = name.hasPrefix("Speaker") || name == "Them" ? "" : name; renaming = true } label: {
            HStack(spacing: 5) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(name).font(.caption.weight(.semibold))
                Text("\(Int((share * 100).rounded()))%").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(color.opacity(0.14), in: Capsule())
        }
        .buttonStyle(.plain)
        .help(name == "Me" ? "You" : "Click to name this speaker")
        .disabled(name == "Me")
        .popover(isPresented: $renaming, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Who is \(name)?").font(.headline)
                TextField("Name", text: $draft).textFieldStyle(.roundedBorder).frame(width: 220).onSubmit(rename)
                Text("Renames them in the transcript and the notes.").font(.caption).foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    if busy { ProgressView().controlSize(.small) }
                    Button("Cancel") { renaming = false }
                    Button("Rename", action: rename).buttonStyle(.borderedProminent)
                        .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty || busy)
                }
            }
            .padding(14)
        }
    }

    private func rename() {
        let new = draft.trimmingCharacters(in: .whitespaces)
        guard !new.isEmpty, new != name else { renaming = false; return }
        busy = true
        Task {
            _ = await Engine.run(["rename-speaker", meeting.folder.path, name, new])
            busy = false
            renaming = false
            reload()
        }
    }
}

struct TalkBar: View {
    let parts: [(Double, Color)]

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 2) {
                ForEach(Array(parts.enumerated()), id: \.offset) { _, p in
                    p.1.opacity(0.8).frame(width: max(2, (geo.size.width - CGFloat(parts.count) * 2) * p.0))
                }
            }
        }
        .frame(height: 5)
        .clipShape(Capsule())
        .frame(maxWidth: 520)
        .help("Share of talking time")
    }
}

// MARK: - notes

struct SummaryTab: View {
    @Binding var summary: String
    let meeting: Meeting
    let engine: Engine
    let hasTranscript: Bool

    var body: some View {
        if summary.isEmpty {
            ContentUnavailableView {
                Label("No notes yet", systemImage: "sparkles")
            } description: {
                Text(hasTranscript ? "The transcript is ready." : "This meeting is still being processed.")
            } actions: {
                if hasTranscript {
                    Button("Write notes with Claude") { engine.resummarize(meeting.folder) }
                        .buttonStyle(.borderedProminent).disabled(engine.isBusy)
                }
            }
        } else {
            ScrollView {
                MarkdownView(text: summary.components(separatedBy: "\n---\n").first ?? summary, skipTitle: true,
                             onToggle: toggleTask)
                    .padding(.horizontal, 32).padding(.vertical, 22)
                    .frame(maxWidth: 840, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// Tick an action item off in summary.md.
    private func toggleTask(_ index: Int) {
        var all = summary.components(separatedBy: "\n")
        guard index < all.count else { return }
        let l = all[index]
        if l.contains("- [ ]") { all[index] = l.replacingOccurrences(of: "- [ ]", with: "- [x]") }
        else if l.contains("- [x]") { all[index] = l.replacingOccurrences(of: "- [x]", with: "- [ ]") }
        withAnimation { summary = all.joined(separator: "\n") }
        try? summary.write(to: meeting.summaryURL, atomically: true, encoding: .utf8)
    }
}

// MARK: - transcript

struct TranscriptTab: View {
    let lines: [Line]
    let speakers: [String]
    let shots: [Shot]
    let marks: [Double]
    let player: Player
    @Binding var filter: String
    let openShot: (Shot) -> Void
    let fixWord: (String) -> Void
    @State private var follow = true

    enum Item: Identifiable {
        case line(Int, Line)
        case shot(Shot)
        case mark(Double)
        var id: String {
            switch self {
            case .line(let i, _): "l\(i)"
            case .shot(let s): "s\(s.time)"
            case .mark(let t): "m\(t)"
            }
        }
        var time: Double {
            switch self {
            case .line(_, let l): l.start
            case .shot(let s): s.time
            case .mark(let t): t
            }
        }
    }

    private var items: [Item] {
        let q = filter.trimmingCharacters(in: .whitespaces).lowercased()
        let ls = lines.enumerated().filter { q.isEmpty || $0.element.text.lowercased().contains(q) || $0.element.speaker.lowercased().contains(q) }
            .map { Item.line($0.offset, $0.element) }
        guard q.isEmpty else { return ls }
        return (ls + shots.map { Item.shot($0) } + marks.map { Item.mark($0) }).sorted { $0.time < $1.time }
    }

    private var currentLine: Int? {
        guard player.playing else { return nil }
        return lines.lastIndex { $0.start <= player.time + 0.3 }
    }

    var body: some View {
        if lines.isEmpty {
            ContentUnavailableView("No transcript yet", systemImage: "waveform",
                                   description: Text("This meeting is still being processed."))
        } else {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    HStack {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("Find in transcript", text: $filter).textFieldStyle(.plain)
                        if !filter.isEmpty {
                            Text("\(items.count) found").foregroundStyle(.secondary).font(.caption)
                            if !items.isEmpty {
                                Button("Fix “\(filter.trimmingCharacters(in: .whitespaces))”…") {
                                    fixWord(filter.trimmingCharacters(in: .whitespaces))
                                }
                                .controlSize(.small)
                                .help("Correct this everywhere it appears, and learn it for future meetings")
                            }
                            Button { filter = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
                    Toggle(isOn: $follow) { Label("Follow playback", systemImage: "arrow.down.to.line") }
                        .toggleStyle(.button).controlSize(.small)
                        .help("Keep the line being played in view")
                }
                .padding(.horizontal, 24).padding(.vertical, 10)
                Divider()
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(items) { item in
                                row(item).id(item.id)
                            }
                        }
                        .padding(.horizontal, 18).padding(.vertical, 14)
                        .frame(maxWidth: 900, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .onChange(of: currentLine) { _, i in
                        if let i, follow, filter.isEmpty { withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo("l\(i)", anchor: .center) } }
                    }
                }
            }
        }
    }

    @ViewBuilder private func row(_ item: Item) -> some View {
        switch item {
        case .line(let i, let line):
            TranscriptRow(line: line, color: SpeakerColor.of(line.speaker, in: speakers),
                          current: currentLine == i, query: filter, canPlay: player.available) {
                player.play(from: line.start)
            }
        case .shot(let shot):
            Button { openShot(shot) } label: {
                HStack(spacing: 10) {
                    Thumbnail(url: shot.url).frame(width: 150, height: 94)
                    VStack(alignment: .leading, spacing: 2) {
                        Label("Screen changed", systemImage: "photo").font(.caption.weight(.medium))
                        Text(clock(shot.time)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    .foregroundStyle(.secondary)
                }
                .padding(.leading, 76).padding(.vertical, 6)
            }
            .buttonStyle(.plain)
        case .mark(let t):
            HStack(spacing: 8) {
                Image(systemName: "star.fill").foregroundStyle(.yellow)
                Text("You marked this moment · \(clock(t))").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                Rectangle().fill(.yellow.opacity(0.35)).frame(height: 1)
            }
            .padding(.leading, 76).padding(.vertical, 6)
        }
    }
}

struct TranscriptRow: View {
    let line: Line
    let color: Color
    let current: Bool
    let query: String
    let canPlay: Bool
    let play: () -> Void
    @State private var hover = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Button(action: play) {
                HStack(spacing: 3) {
                    if hover && canPlay { Image(systemName: "play.fill").font(.system(size: 8)) }
                    Text(clock(line.start)).font(.caption.monospacedDigit())
                }
                .foregroundStyle(canPlay ? Color.accentColor : .secondary)
            }
            .buttonStyle(.plain)
            .disabled(!canPlay)
            .help(canPlay ? "Play from here" : "")
            .frame(width: 56, alignment: .trailing)

            VStack(alignment: .leading, spacing: 4) {
                Text(line.speaker).font(.subheadline.weight(.semibold)).foregroundStyle(color)
                Text(highlighted).font(.system(size: 14)).lineSpacing(4).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 9).padding(.horizontal, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(current ? color.opacity(0.13) : hover ? Color.primary.opacity(0.04) : .clear)
        )
        .overlay(alignment: .leading) {
            if current { Capsule().fill(color).frame(width: 3).padding(.vertical, 8) }
        }
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.15), value: current)
    }

    private var highlighted: AttributedString {
        var s = AttributedString(line.text)
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return s }
        var from = s.startIndex
        while from < s.endIndex, let r = s[from...].range(of: q, options: .caseInsensitive) {
            s[r].backgroundColor = .yellow.opacity(0.45)
            from = r.upperBound
        }
        return s
    }
}

// MARK: - screens

struct ScreensTab: View {
    let shots: [Shot]
    let lines: [Line]
    let open: (Shot) -> Void

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 18)], spacing: 18) {
                ForEach(shots) { shot in
                    Button { open(shot) } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Thumbnail(url: shot.url).aspectRatio(16 / 10, contentMode: .fit)
                            HStack {
                                Text(clock(shot.time)).font(.caption.monospacedDigit().weight(.semibold))
                                if let l = lines.last(where: { $0.start <= shot.time }) {
                                    Text("\(l.speaker): \(l.text)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(24)
        }
    }
}

struct Thumbnail: View {
    let url: URL
    @State private var image: NSImage?
    @State private var hover = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8).fill(.quaternary)
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(.primary.opacity(hover ? 0.35 : 0.1)))
        .scaleEffect(hover ? 1.015 : 1)
        .animation(.easeOut(duration: 0.15), value: hover)
        .onHover { hover = $0 }
        .task(id: url) {
            let u = url
            image = await Task.detached { NSImage(contentsOf: u) }.value
        }
    }
}

struct Lightbox: View {
    let shots: [Shot]
    @State var current: Shot
    let play: (Double) -> Void
    @Environment(\.dismiss) private var dismiss

    private var index: Int { shots.firstIndex(of: current) ?? 0 }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("Screen at \(clock(current.time))").font(.headline)
                Text("\(index + 1) of \(shots.count)").foregroundStyle(.secondary)
                Spacer()
                Button { play(current.time) } label: { Label("Play from here", systemImage: "play.fill") }
                Button { NSWorkspace.shared.open(current.url) } label: { Label("Open", systemImage: "arrow.up.forward.square") }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if let img = NSImage(contentsOf: current.url) {
                Image(nsImage: img).resizable().scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack {
                Button { current = shots[index - 1] } label: { Label("Previous", systemImage: "chevron.left") }
                    .disabled(index == 0).keyboardShortcut(.leftArrow, modifiers: [])
                Spacer()
                Button { current = shots[index + 1] } label: { Label("Next", systemImage: "chevron.right") }
                    .disabled(index >= shots.count - 1).keyboardShortcut(.rightArrow, modifiers: [])
            }
        }
        .padding(18)
        .frame(minWidth: 900, minHeight: 620)
    }
}

// MARK: - ask

struct AskTab: View {
    let meeting: Meeting
    @State private var history: [QA] = []
    @State private var question = ""
    @State private var pending: String?
    @State private var error: String?

    private let suggestions = [
        "What did I commit to?",
        "Draft a follow-up email",
        "What were the key numbers?",
        "What's still undecided?",
    ]

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if history.isEmpty && pending == nil {
                            VStack(alignment: .leading, spacing: 8) {
                                Label("Ask anything about this meeting", systemImage: "sparkles").font(.title3.weight(.semibold))
                                Text("Claude reads the transcript, the notes and the screenshots. Answers link to the moment they come from.")
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.top, 8)
                        }
                        ForEach(history) { qa in
                            QABubble(question: qa.question, answer: qa.answer)
                        }
                        if let pending {
                            QABubble(question: pending, answer: nil)
                        }
                        if let error {
                            Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red).font(.callout)
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding(.horizontal, 32).padding(.vertical, 20)
                    .frame(maxWidth: 840, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: history.count) { withAnimation { proxy.scrollTo("end") } }
                .onChange(of: pending) { withAnimation { proxy.scrollTo("end") } }
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(suggestions, id: \.self) { s in
                            Button(s) { send(s) }.buttonStyle(.bordered).controlSize(.small).disabled(pending != nil)
                        }
                    }
                }
                HStack(spacing: 8) {
                    TextField("Ask about this meeting…", text: $question)
                        .textFieldStyle(.plain)
                        .padding(.horizontal, 12).padding(.vertical, 9)
                        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
                        .onSubmit { send(question) }
                    Button { send(question) } label: {
                        Image(systemName: "arrow.up.circle.fill").font(.system(size: 26))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(question.trimmingCharacters(in: .whitespaces).isEmpty || pending != nil ? Color.secondary : Color.accentColor)
                    .disabled(question.trimmingCharacters(in: .whitespaces).isEmpty || pending != nil)
                }
            }
            .padding(.horizontal, 24).padding(.vertical, 12)
        }
        .task(id: meeting.id) { loadHistory() }
    }

    private func loadHistory() {
        history = (try? JSONDecoder().decode([QA].self, from: Data(contentsOf: meeting.questionsURL))) ?? []
    }

    private func send(_ q: String) {
        let q = q.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, pending == nil else { return }
        question = ""
        error = nil
        pending = q
        Task {
            let r = await Engine.run(["ask", meeting.folder.path, q])
            pending = nil
            if r.ok {
                loadHistory()
            } else {
                error = r.err.split(separator: "\n").last.map(String.init) ?? "Claude couldn't answer."
            }
        }
    }
}

struct QABubble: View {
    let question: String
    let answer: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Spacer(minLength: 80)
                Text(question)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(Color.accentColor.opacity(0.18), in: RoundedRectangle(cornerRadius: 14))
                    .textSelection(.enabled)
            }
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "sparkle").foregroundStyle(.orange).padding(.top, 3)
                if let answer {
                    MarkdownView(text: answer)
                } else {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Reading the meeting…").foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

// MARK: - video

struct VideoTab: View {
    let url: URL
    let audio: Player
    @State private var video: AVPlayer?

    var body: some View {
        VideoPlayer(player: video)
            .onAppear {
                let v = AVPlayer(url: url)
                v.seek(to: CMTime(seconds: audio.time, preferredTimescale: 600))
                audio.pause()
                video = v
            }
            .onDisappear { video?.pause() }
    }
}

// MARK: - fixing misheard words

struct FixRequest: Identifiable {
    let id = UUID()
    let heard: String
}

struct FixWordForm: View {
    let initial: String
    let meeting: Meeting
    /// Called with the corrected word (nil when cancelled) and whether all meetings were fixed.
    let done: (_ fixed: String?, _ allMeetings: Bool) -> Void
    @State private var heard = ""
    @State private var correct = ""
    @State private var remember = true
    @State private var everywhere = false
    @State private var busy = false
    @State private var learned: [(heard: String, correct: String)] = []
    @FocusState private var focus: Field?
    enum Field { case heard, correct }

    init(heard: String, meeting: Meeting, done: @escaping (String?, Bool) -> Void) {
        initial = heard
        self.meeting = meeting
        self.done = done
    }

    private var ready: Bool {
        let h = heard.trimmingCharacters(in: .whitespaces), c = correct.trimmingCharacters(in: .whitespaces)
        return !h.isEmpty && !c.isEmpty && h != c && !busy
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Fix a misheard word").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text("Heard as").foregroundStyle(.secondary)
                    TextField("e.g. Alori", text: $heard).textFieldStyle(.roundedBorder)
                        .focused($focus, equals: .heard).onSubmit { focus = .correct }
                }
                GridRow {
                    Text("Should be").foregroundStyle(.secondary)
                    TextField("e.g. Olori", text: $correct).textFieldStyle(.roundedBorder)
                        .focused($focus, equals: .correct).onSubmit { if ready { fix() } }
                }
            }
            .frame(width: 280)
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Remember it for future meetings", isOn: $remember)
                Toggle("Also fix it in all my past meetings", isOn: $everywhere)
            }
            .toggleStyle(.checkbox).font(.callout)
            Text("Changes the transcript, the notes and past answers. Whole words only, any capitalization.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("Cancel") { done(nil, false) }.keyboardShortcut(.cancelAction)
                Button("Fix", action: fix).buttonStyle(.borderedProminent).disabled(!ready)
            }

            if !learned.isEmpty {
                Divider()
                Text("Learned words").font(.subheadline.weight(.semibold))
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(learned, id: \.heard) { w in
                            HStack(spacing: 6) {
                                Text(w.heard).strikethrough().foregroundStyle(.secondary)
                                Image(systemName: "arrow.right").font(.caption2).foregroundStyle(.tertiary)
                                Text(w.correct)
                                Spacer()
                                Button { forget(w.heard) } label: { Image(systemName: "xmark.circle.fill") }
                                    .buttonStyle(.plain).foregroundStyle(.tertiary)
                                    .help("Stop correcting “\(w.heard)”")
                            }
                            .font(.callout)
                            .padding(.vertical, 2)
                        }
                    }
                }
                .frame(maxHeight: 140)
            }
        }
        .padding(16)
        .frame(width: 340)
        .task {
            // The popover's state can outlive one showing, so start fresh each time.
            heard = initial
            correct = ""
            everywhere = false
            focus = heard.isEmpty ? .heard : .correct
            await loadLearned()
        }
    }

    private func fix() {
        busy = true
        var args = ["fix", meeting.folder.path, heard.trimmingCharacters(in: .whitespaces),
                    correct.trimmingCharacters(in: .whitespaces)]
        if !remember { args.append("--once") }
        if everywhere { args.append("--all") }
        let all = everywhere, fixed = correct.trimmingCharacters(in: .whitespaces)
        Task {
            _ = await Engine.run(args)
            busy = false
            done(fixed, all)
        }
    }

    private func forget(_ heard: String) {
        Task {
            _ = await Engine.run(["words", "--forget", heard])
            await loadLearned()
        }
    }

    private func loadLearned() async {
        let r = await Engine.run(["words", "--json"])
        guard let data = r.out.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: String] else { return }
        learned = dict.map { ($0.key, $0.value) }.sorted { $0.heard.lowercased() < $1.heard.lowercased() }
    }
}

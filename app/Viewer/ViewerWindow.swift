import AppKit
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
                if !meeting.hasTranscript { Text(meeting.isRecording ? "recording" : "processing").italic() }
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

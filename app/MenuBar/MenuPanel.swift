import AppKit
import ServiceManagement
import SwiftUI

// MARK: - the panel under the menu bar icon

struct MenuPanel: View {
    @Bindable var engine: Engine
    let library: Library
    let viewer: ViewerWindow
    let assistPanel: AssistPanel
    @State private var openAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Meeting Recorder").font(.headline)
                Spacer()
                Text(HotKey.display).font(.caption.monospaced()).foregroundStyle(.secondary)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
                    .help("Start or stop recording from anywhere")
            }
            control
            Divider()
            recent
            Divider()
            footer
        }
        .padding(16)
        .frame(width: 330)
        .onAppear { library.reload() }
    }

    @ViewBuilder private var control: some View {
        switch engine.phase {
        case .idle, .failed: idle
        case .starting:
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Starting…") }
                .frame(maxWidth: .infinity, minHeight: 60)
        case .recording: recording
        case .processing: processing
        }
    }

    private var idle: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("What's this meeting? (optional)", text: $engine.title)
                .textFieldStyle(.roundedBorder)
                .onSubmit { engine.startRecording() }
            VStack(alignment: .leading, spacing: 6) {
                Toggle(isOn: $engine.inPerson) {
                    Label("In person: several people at my mic", systemImage: "person.3")
                }
                Toggle(isOn: $engine.snapshots) {
                    Label("Snapshot the screen when it changes", systemImage: "photo.on.rectangle")
                }
                Toggle(isOn: $engine.video) {
                    Label("Record screen video", systemImage: "video")
                }
            }
            .toggleStyle(.checkbox)
            .font(.callout)

            assistOption

            Button { engine.startRecording() } label: {
                HStack {
                    Image(systemName: "record.circle")
                    Text("Start recording").fontWeight(.semibold)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 3)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)

            if case .failed(let msg) = engine.phase {
                VStack(alignment: .leading, spacing: 8) {
                    Label(msg, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.red).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    if engine.needsPermission {
                        HStack {
                            Button("Screen & Audio Recording…") {
                                open("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
                            }
                            Button("Microphone…") {
                                open("x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
                            }
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    private var recording: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                PulsingDot()
                Text(clock(engine.elapsed))
                    .font(.system(size: 32, weight: .semibold, design: .rounded)).monospacedDigit()
                    .contentTransition(.numericText())
                Spacer()
                Text(engine.inPerson ? "Room" : "You + call")
                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
            }
            VStack(spacing: 6) {
                LevelRow(label: "You", levels: engine.micLevels, color: .green)
                LevelRow(label: "Call", levels: engine.callLevels, color: .blue)
            }
            if engine.snapshots {
                HStack(spacing: 10) {
                    if let shot = engine.latestShot, let image = NSImage(contentsOf: shot) {
                        Image(nsImage: image).resizable().aspectRatio(16 / 10, contentMode: .fill)
                            .frame(width: 72, height: 45).clipShape(RoundedRectangle(cornerRadius: 5))
                            .overlay(RoundedRectangle(cornerRadius: 5).stroke(.quaternary))
                    } else {
                        RoundedRectangle(cornerRadius: 5).fill(.quaternary).frame(width: 72, height: 45)
                            .overlay(Image(systemName: "photo").foregroundStyle(.secondary))
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(engine.shots == 1 ? "1 screen captured" : "\(engine.shots) screens captured").font(.callout)
                        Text(engine.video ? "Also recording screen video" : "Saved when the screen settles on something new")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if engine.assisting {
                Button { assistPanel.show() } label: {
                    Label("Show Assist", systemImage: "sparkles").frame(maxWidth: .infinity)
                }
                .help("Suggested answers. ⌃⌥⌘A answers what was just asked, ⌃⌥⌘S what's on screen, ⌃⌥⌘H shows or hides it")
            }
            HStack(spacing: 8) {
                Button { engine.markMoment() } label: {
                    Label(engine.marks.isEmpty ? "Mark moment" : "Mark (\(engine.marks.count))", systemImage: "star")
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.large)
                .help("Flag what's being said now; the notes will cover it")
                Button { engine.stopRecording() } label: {
                    Label("Stop", systemImage: "stop.fill").fontWeight(.semibold).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
        }
    }

    /// Assist is a feature you turn on: off, nothing extra runs during a meeting.
    private var assistOption: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: $engine.assistEnabled) {
                VStack(alignment: .leading, spacing: 1) {
                    Label("Assist: suggested answers", systemImage: "sparkles")
                    Text("To questions you're asked, or what's on your screen")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.checkbox)
            .font(.callout)
            if engine.assistEnabled {
                TextField("What's it about? Helps Assist (optional)", text: $engine.brief, axis: .vertical)
                    .lineLimit(1...3)
                    .textFieldStyle(.roundedBorder)
                    .font(.callout)
                HStack {
                    Button("My notes for Assist…") { engine.openAssistNotes() }
                        .help("Files Assist answers from: your CV, FAQs, prices, an intake sheet…")
                    Spacer()
                    Text("⌃⌥⌘A · ⌃⌥⌘S").font(.caption.monospaced()).foregroundStyle(.secondary)
                        .help("⌃⌥⌘A answers what was just asked, ⌃⌥⌘S what's on screen")
                }
                .controlSize(.small)
            }
        }
        .padding(10)
        .background(.quaternary.opacity(engine.assistEnabled ? 0.6 : 0.3), in: RoundedRectangle(cornerRadius: 8))
    }

    private var processing: some View {
        VStack(alignment: .leading, spacing: 10) {
            StepList(engine: engine)
            Text("You can close this. The notes open when they're ready.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var recent: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Recent").font(.caption.weight(.medium)).foregroundStyle(.secondary)
            if library.meetings.isEmpty {
                Text("Your meetings will show up here.").font(.callout).foregroundStyle(.secondary).padding(.vertical, 4)
            }
            ForEach(library.meetings.prefix(4)) { m in
                RecentRow(meeting: m) {
                    library.selection = m.id
                    viewer.show()
                }
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button { viewer.show() } label: { Label("All meetings", systemImage: "rectangle.stack") }
                Button { pickFile() } label: { Label("Import…", systemImage: "square.and.arrow.down") }
                    .disabled(engine.isBusy)
                    .help("Transcribe and summarize an existing recording")
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
            .buttonStyle(.borderless)
            Toggle("Open at login", isOn: $openAtLogin)
                .toggleStyle(.checkbox)
                .font(.caption)
                .onChange(of: openAtLogin) { _, on in
                    do {
                        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                    } catch {
                        openAtLogin = SMAppService.mainApp.status == .enabled
                    }
                }
        }
    }

    private func open(_ link: String) {
        if let url = URL(string: link) { NSWorkspace.shared.open(url) }
    }

    private func pickFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio, .movie]
        panel.message = "Choose a recording to transcribe and summarize"
        NSApp.activate()
        if panel.runModal() == .OK, let url = panel.url { engine.importFile(url) }
    }
}

struct RecentRow: View {
    let meeting: Meeting
    let open: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                Image(systemName: meeting.hasSummary ? "doc.text" : "waveform")
                    .foregroundStyle(.secondary).frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(meeting.title).lineLimit(1)
                    Text(meeting.subtitle).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 4).padding(.horizontal, 6)
            .background(hover ? Color.primary.opacity(0.07) : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

/// The steps after a recording, ticked off as they finish.
struct StepList: View {
    let engine: Engine

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Engine.Step.allCases, id: \.self) { s in
                let current = engine.step?.rawValue ?? 0
                HStack(spacing: 8) {
                    Group {
                        if s.rawValue < current {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        } else if s.rawValue == current {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "circle").foregroundStyle(.tertiary)
                        }
                    }
                    .frame(width: 16)
                    Text(s.label).foregroundStyle(s.rawValue > current ? .secondary : .primary)
                    if s.rawValue == current, !engine.stepDetail.isEmpty {
                        Text(engine.stepDetail).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                .font(.callout)
            }
        }
    }
}

/// A rolling bar graph of the last few seconds of sound.
struct LevelRow: View {
    let label: String
    let levels: [Float]
    let color: Color

    var body: some View {
        HStack(spacing: 8) {
            Text(label).font(.caption.weight(.medium)).foregroundStyle(.secondary).frame(width: 30, alignment: .leading)
            Canvas { ctx, size in
                let n = levels.count
                let w = size.width / CGFloat(n)
                for (i, l) in levels.enumerated() {
                    let v = CGFloat(LevelRow.normalized(l))
                    let h = max(2, v * size.height)
                    let rect = CGRect(x: CGFloat(i) * w + 0.5, y: (size.height - h) / 2, width: max(1, w - 1.5), height: h)
                    ctx.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(color.opacity(0.35 + 0.65 * Double(v))))
                }
            }
            .frame(height: 22)
        }
    }

    /// Speech RMS sits around 0.01–0.3; show it on a log scale.
    static func normalized(_ l: Float) -> Float {
        guard l > 0.0005 else { return 0 }
        return min(1, max(0, (log10(l) + 3.0) / 2.6))
    }
}

struct PulsingDot: View {
    @State private var on = false
    var body: some View {
        Circle().fill(.red).frame(width: 12, height: 12)
            .opacity(on ? 1 : 0.35)
            .animation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true), value: on)
            .onAppear { on = true }
    }
}

extension Meeting {
    var subtitle: String {
        var parts: [String] = []
        if let started { parts.append(started.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute())) }
        if duration > 0 { parts.append(clock(duration)) }
        if !hasTranscript { parts.append(isRecording ? "recording" : "processing") }
        return parts.joined(separator: " · ")
    }
}

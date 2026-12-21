import AppKit
import SwiftUI

/// The floating Assist panel: translucent, always on top (full-screen meeting apps included), and it
/// never takes focus from the meeting app unless you click into its question field. When the mouse
/// isn't over it, it fades to a see-through level you choose, and it can let clicks pass through.
/// It is kept out of this app's own screen pictures, and macOS is asked to keep it out of screen
/// sharing and recordings by other apps.
@MainActor
final class AssistPanel: NSObject, NSWindowDelegate {
    let engine: Engine
    private var panel: FloatingPanel?
    private var hovering = false

    /// How visible the panel is when the mouse isn't over it (0.2–1).
    var restingOpacity: Double {
        didSet { UserDefaults.standard.set(restingOpacity, forKey: "assistOpacity"); fade() }
    }
    /// Typing questions into the panel. Off by default: typing needs the keyboard, which takes focus
    /// away from the app or page you're in. Everything else in the panel works without focus.
    var typing: Bool {
        didSet {
            UserDefaults.standard.set(typing, forKey: "assistTyping")
            panel?.allowsKey = typing
            if !typing { panel?.resignKey() }
        }
    }
    /// Clicks go to whatever is underneath. ⌃⌥⌘H (show/hide) turns this off again.
    var clickThrough = false {
        didSet { panel?.ignoresMouseEvents = clickThrough; if clickThrough { hovering = false }; fade() }
    }

    init(engine: Engine) {
        self.engine = engine
        restingOpacity = UserDefaults.standard.object(forKey: "assistOpacity") as? Double ?? 0.85
        typing = UserDefaults.standard.bool(forKey: "assistTyping")
    }

    var isVisible: Bool { panel?.isVisible == true }

    func show() {
        let p = panel ?? make()
        panel = p
        p.orderFrontRegardless()  // in front, without making this app the active one
        fade()
    }

    func hide() { panel?.orderOut(nil) }

    /// The show/hide hotkey: also the way back from click-through.
    func toggle() {
        if clickThrough { clickThrough = false; show(); return }
        isVisible ? hide() : show()
    }

    private func make() -> FloatingPanel {
        let size = NSSize(width: 400, height: 480)
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = NSRect(x: screen.maxX - size.width - 16, y: screen.maxY - size.height - 12,
                           width: size.width, height: size.height)
        let p = FloatingPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel, .resizable],
                              backing: .buffered, defer: false)
        p.isFloatingPanel = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.hidesOnDeactivate = false
        p.isMovableByWindowBackground = true
        p.becomesKeyOnlyIfNeeded = true  // even with typing on, only the question field takes the keyboard
        p.allowsKey = typing
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.sharingType = .none  // ask macOS to leave it out of screen sharing and recordings
        p.appearance = NSAppearance(named: .darkAqua)
        p.minSize = NSSize(width: 300, height: 220)
        p.delegate = self

        let glass = HoverGlass()
        glass.onHover = { [weak self] inside in
            self?.hovering = inside
            self?.fade()
        }
        let host = ClickThroughHost(rootView: AssistView(engine: engine, panel: self))
        host.translatesAutoresizingMaskIntoConstraints = false
        glass.addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: glass.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: glass.trailingAnchor),
            host.topAnchor.constraint(equalTo: glass.topAnchor),
            host.bottomAnchor.constraint(equalTo: glass.bottomAnchor),
        ])
        p.contentView = glass
        p.setFrameAutosaveName("AssistPanel")  // remembers where you put it
        return p
    }

    private func fade() {
        guard let panel else { return }
        let target = hovering && !clickThrough ? 1.0 : restingOpacity
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.25
            panel.animator().alphaValue = target
        }
    }
}

/// The panel never becomes the active window (so the meeting app keeps focus), which means every
/// click on it is a "first click". By default macOS spends that on bringing the window forward and
/// the button never hears it; this makes the first click count.
final class ClickThroughHost<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Never the active window, unless typing in it is turned on: the app or page you're in keeps focus
/// (some sites notice when they lose it) while you click its buttons, scroll or drag it.
final class FloatingPanel: NSPanel {
    var allowsKey = false
    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }
}

/// Frosted glass behind the panel's content that also notices the mouse coming and going, even
/// while another app is active.
final class HoverGlass: NSVisualEffectView {
    var onHover: ((Bool) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        material = .hudWindow
        blendingMode = .behindWindow
        state = .active  // stay frosted while another app is in front
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }
}

// MARK: - content

struct AssistView: View {
    @Bindable var engine: Engine
    let panel: AssistPanel
    @State private var draft = ""
    @State private var showSettings = false
    @State private var typing = false

    private var assist: AssistState { engine.assist }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.4)
            if showSettings {
                ScrollView { AssistSettings(engine: engine, panel: panel, typing: $typing) }
            } else if assist.visible.isEmpty {
                empty
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(assist.visible) { a in
                            AnswerCard(answer: a, latest: a.id == assist.visible.first?.id,
                                       folder: assist.active ? nil : engine.lastFolder,
                                       expand: { engine.expand(a.id) })
                        }
                    }
                    .padding(12)
                }
            }
            Divider().opacity(0.4)
            footer
        }
        .foregroundStyle(.white)
        .background(Color.black.opacity(0.45))
        .onAppear { typing = panel.typing }
    }

    private var status: (String, Color) {
        if !assist.active { return ("Meeting ended", .gray) }
        if assist.writing { return ("Writing…", .blue) }
        if assist.checking { return ("Checking…", .yellow) }
        return ("Listening", .green)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles").foregroundStyle(.yellow)
            Text("Assist").font(.headline)
            Circle().fill(status.1).frame(width: 7, height: 7)
            Text(status.0).font(.caption).foregroundStyle(.secondary)
            Spacer()
            Group {
                IconButton(symbol: "waveform", help: "Answer what was just asked  ⌃⌥⌘A") { engine.answerLatest() }
                IconButton(symbol: "macwindow", help: "Answer what's on your screen  ⌃⌥⌘S") { engine.answerScreen() }
            }
            .disabled(!assist.active)
            .opacity(assist.active ? 1 : 0.4)
            Group {
                IconButton(symbol: showSettings ? "xmark" : "slider.horizontal.3",
                           help: showSettings ? "Back to the answers" : "Assist settings") { showSettings.toggle() }
                IconButton(symbol: "minus", help: "Hide  ⌃⌥⌘H") { panel.hide() }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: "ear").font(.system(size: 26)).foregroundStyle(.secondary)
            Text(engine.assistAuto
                 ? "Listening. When someone asks you something that needs an answer, a suggestion appears here."
                 : "Ask for an answer when you need one.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            VStack(alignment: .leading, spacing: 4) {
                Label("⌃⌥⌘A  answer what was just asked", systemImage: "waveform")
                Label("⌃⌥⌘S  answer what's on your screen", systemImage: "macwindow")
                Label("⌃⌥⌘H  show or hide this panel", systemImage: "eye")
            }
            .font(.caption).foregroundStyle(.tertiary)
            if let n = assist.notice { Text(n).font(.caption).foregroundStyle(.orange) }
            Spacer()
        }
        .padding(20)
        .frame(maxWidth: .infinity)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let n = assist.notice, !assist.visible.isEmpty {
                Label(n, systemImage: "info.circle").font(.caption).foregroundStyle(.orange)
            }
            if let c = assist.caption {
                Text("\(Text(c.speaker == "Me" ? "You: " : "\(c.speaker): ").bold())\(c.text)")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .opacity(c.final ? 0.7 : 1)
            }
            if assist.active && typing {
                HStack(spacing: 6) {
                    TextField("Ask anything… (typing takes focus from your page)", text: $draft)
                        .textFieldStyle(.plain)
                        .onSubmit(send)
                    Button(action: send) { Image(systemName: "arrow.up.circle.fill").font(.title3) }
                        .buttonStyle(.plain)
                        .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            } else if !assist.active {
                Text("The meeting has ended. These answers are saved with it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(12)
    }

    private func send() {
        let q = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        engine.ask(q)
        draft = ""
    }
}

struct IconButton: View {
    let symbol: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium))
                .frame(width: 26, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
        .help(help)
    }
}

struct AnswerCard: View {
    let answer: AssistState.Answer
    let latest: Bool
    let folder: URL?
    let expand: () -> Void
    @State private var copied = false
    @State private var open = false

    /// A screen answer that found nothing: nothing to expand.
    private var nothingThere: Bool { answer.text.lowercased().contains("on screen: nothing") }

    /// The newest answer shows in full; older ones show their first line until clicked.
    private var full: Bool { latest || open }

    private var icon: String {
        switch answer.trigger {
        case "screen", "screen-auto": "macwindow"
        case "ask": "text.bubble"
        case "expand": "arrow.up.left.and.arrow.down.right"
        default: "waveform"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: icon).font(.caption).foregroundStyle(.secondary)
                Text(answer.trigger == "expand" ? "More on: \(answer.question)" : answer.question)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(full ? 2 : 1)
                Spacer(minLength: 4)
                Text(answer.at, style: .time).font(.caption2).foregroundStyle(.tertiary)
            }
            switch answer.status {
            case .thinking:
                HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Thinking…").font(.callout) }
                    .foregroundStyle(.secondary)
            case .failed(let msg):
                Label(msg, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
            default:
                AnswerText(text: answer.text, headlineOnly: !full,
                           maxBullets: answer.trigger == "expand" ? nil : 3)
                    .contentShape(Rectangle())
                    .onTapGesture { if !latest { open.toggle() } }
            }
            if answer.status == .done && full {
                HStack(spacing: 12) {
                    if answer.trigger != "expand" && !nothingThere {
                        Button("Expand", systemImage: "arrow.up.left.and.arrow.down.right", action: expand)
                    }
                    Button(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(answer.text, forType: .string)
                        copied = true
                    }
                    if let shot = answer.shot, let folder {
                        Button("Screen", systemImage: "photo") {
                            NSWorkspace.shared.open(folder.appendingPathComponent(shot))
                        }
                    }
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(latest ? 0.1 : 0.05), in: RoundedRectangle(cornerRadius: 10))
        .opacity(latest ? 1 : 0.8)
    }
}

struct AssistSettings: View {
    @Bindable var engine: Engine
    let panel: AssistPanel
    @Binding var typing: Bool
    @State private var opacity: Double = 0.85
    @State private var clickThrough = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Answer questions asked on the call by itself", isOn: $engine.assistAuto)
            Toggle("Look at each new screen for a question", isOn: $engine.assistScreenAuto)
            Toggle("Search the web when it helps (slower)", isOn: $engine.assistWeb)
            Toggle("Type questions here (takes focus from your page while typing)", isOn: $typing)
                .onChange(of: typing) { panel.typing = typing }
            if typing {
                Text("What's this meeting about?").font(.caption).foregroundStyle(.secondary)
                TextField("e.g. Intake call with a new client; I'm the nurse", text: $engine.brief, axis: .vertical)
                    .lineLimit(2...4)
                    .onSubmit { engine.sendBrief() }
                    .onChange(of: engine.brief) { engine.sendBrief() }
            }
            Divider()
            Text("See-through when the mouse isn't over it").font(.caption).foregroundStyle(.secondary)
            Slider(value: $opacity, in: 0.2...1) { EmptyView() } minimumValueLabel: {
                Image(systemName: "circle.dotted")
            } maximumValueLabel: {
                Image(systemName: "circle.fill")
            }
            .onChange(of: opacity) { panel.restingOpacity = opacity }
            Toggle("Let clicks pass through (⌃⌥⌘H brings it back)", isOn: $clickThrough)
                .onChange(of: clickThrough) { panel.clickThrough = clickThrough }
            Divider()
            if engine.assist.active {
                Text("Your notes for Assist open from the menu bar (opening them here would switch apps).")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Button("Open my notes for Assist…", systemImage: "folder") { engine.openAssistNotes() }
            }
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear {
            opacity = panel.restingOpacity
            clickThrough = panel.clickThrough
        }
    }
}

// MARK: - answer text

/// The answer as it streams in, laid out to be read at a glance: the first line as a headline,
/// bullets as a list, code as code. With `headlineOnly`, just the headline.
struct AnswerText: View {
    let text: String
    var headlineOnly = false
    /// Bullets shown before "more" (nil: all).
    var maxBullets: Int? = nil
    @State private var allBullets = false

    enum Part: Hashable {
        case context(String)  // "On screen: …"
        case headline(String)
        case bullet(String)
        case line(String)
        case code(String)
    }

    private var parts: [Part] {
        var out: [Part] = []
        var code: [String]? = nil
        var headed = false
        for raw in text.components(separatedBy: "\n") {
            let t = raw.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") {
                if let c = code { out.append(.code(c.joined(separator: "\n"))); code = nil } else { code = [] }
                continue
            }
            if code != nil { code!.append(raw); continue }
            if t.isEmpty { continue }
            if t.lowercased().hasPrefix("on screen:") || t.lowercased().hasPrefix("**on screen:**") {
                out.append(.context(t.replacingOccurrences(of: "**", with: "")))
            } else if t.hasPrefix("- ") || t.hasPrefix("* ") || t.hasPrefix("• ") {
                out.append(.bullet(String(t.dropFirst(2))))
            } else if !headed {
                headed = true
                out.append(.headline(t.replacingOccurrences(of: "**", with: "")))
            } else {
                out.append(.line(t))
            }
        }
        if let c = code { out.append(.code(c.joined(separator: "\n"))) }  // still being written
        return out
    }

    var body: some View {
        let (shown, hidden) = visibleParts()
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(shown.enumerated()), id: \.offset) { _, part in
                switch part {
                case .context(let s):
                    Text(s).font(.caption).foregroundStyle(.secondary)
                case .headline(let s):
                    Text(Self.inline(s))
                        .font(.system(size: headlineOnly ? 14 : 17, weight: .semibold))
                        .lineLimit(headlineOnly ? 1 : nil)
                        .fixedSize(horizontal: false, vertical: true)
                case .bullet(let s):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Circle().fill(.yellow.opacity(0.9)).frame(width: 5, height: 5).alignmentGuide(.firstTextBaseline) { $0.height + 1 }
                        Text(Self.inline(s)).font(.system(size: 14.5))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                case .line(let s):
                    Text(Self.inline(s)).font(.system(size: 14.5))
                        .fixedSize(horizontal: false, vertical: true)
                case .code(let c):
                    CodeBlock(code: c)
                }
            }
            if hidden > 0 {
                Button("+\(hidden) more") { allBullets = true }
                    .buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// What to show, and how many bullets are held back behind "more".
    private func visibleParts() -> ([Part], Int) {
        if headlineOnly { return (parts.filter { if case .headline = $0 { true } else { false } }, 0) }
        guard let maxBullets, !allBullets else { return (parts, 0) }
        var seen = 0, hidden = 0
        let shown = parts.filter {
            guard case .bullet = $0 else { return true }
            seen += 1
            if seen > maxBullets { hidden += 1; return false }
            return true
        }
        return (shown, hidden)
    }

    static func inline(_ s: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: s, options: options)) ?? AttributedString(s)
    }
}

struct CodeBlock: View {
    let code: String
    @State private var copied = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.system(size: 12, design: .monospaced))
                    .padding(10)
                    .padding(.trailing, 24)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(code, forType: .string)
                copied = true
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.caption)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .padding(8)
            .help("Copy the code")
        }
    }
}

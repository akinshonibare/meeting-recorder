import AppKit
import Carbon.HIToolbox
import ServiceManagement
import SwiftUI

@main
struct MeetingRecorderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        MenuBarExtra {
            MenuPanel(engine: delegate.engine, library: delegate.library, viewer: delegate.viewer,
                      assistPanel: delegate.assistPanel)
        } label: {
            StatusLabel(engine: delegate.engine)
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let engine = Engine()
    let library = Library()
    lazy var viewer = ViewerWindow(engine: engine, library: library)
    lazy var assistPanel = AssistPanel(engine: engine)

    func applicationDidFinishLaunching(_ notification: Notification) {
        library.reload()
        engine.onFinished = { [weak self] folder in
            guard let self else { return }
            library.reload()
            if let folder {
                library.selection = folder
                viewer.show()
            }
        }
        HotKey.register { [weak self] in self?.engine.toggleRecording() }
        engine.onAssistStart = { [weak self] in self?.assistPanel.show() }
        engine.onAssistEnabled = { [weak self] on in self?.assistKeys(on) }
        assistKeys(engine.assistEnabled)
    }

    /// Assist's keys exist only while Assist is turned on, so they don't take keys from other apps otherwise.
    private func assistKeys(_ on: Bool) {
        guard on else {
            [HotKey.answer, HotKey.screen, HotKey.panel].forEach(HotKey.unregister)
            return
        }
        HotKey.register(HotKey.answer, key: kVK_ANSI_A) { [weak self] in
            guard let self, engine.assisting else { return }
            assistPanel.show()
            engine.answerLatest()
        }
        HotKey.register(HotKey.screen, key: kVK_ANSI_S) { [weak self] in
            guard let self, engine.assisting else { return }
            assistPanel.show()
            engine.answerScreen()
        }
        HotKey.register(HotKey.panel, key: kVK_ANSI_H) { [weak self] in
            guard let self, engine.assisting || assistPanel.isVisible else { return }
            assistPanel.toggle()
        }
    }

    /// Opening the app again (Spotlight, Finder, Dock) brings up the meetings window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        viewer.show()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        engine.prepareToQuit()
    }
}

/// What sits in the menu bar: a mic, or a red dot and the running time while recording.
struct StatusLabel: View {
    let engine: Engine

    var body: some View {
        switch engine.phase {
        case .recording:
            Image(nsImage: recordingBadge(clock(engine.elapsed)))
        case .starting, .processing:
            Image(systemName: "waveform.badge.ellipsis")
        default:
            Image(systemName: "person.2.wave.2")
        }
    }
}

/// The menu bar places a label's icon and its text separately, which leaves the dot sitting
/// lower than the time. Drawing both as one picture keeps the dot on the text's line.
@MainActor
func recordingBadge(_ time: String) -> NSImage {
    let size = NSFont.menuBarFont(ofSize: 0).pointSize
    let renderer = ImageRenderer(content:
        Text("\(Image(systemName: "record.circle.fill")) \(time)")
            .font(.system(size: size).monospacedDigit()))
    renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
    let image = renderer.nsImage ?? NSImage()
    image.isTemplate = true  // takes the menu bar's colour, light or dark
    return image
}

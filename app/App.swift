import AppKit
import ServiceManagement
import SwiftUI

@main
struct MeetingRecorderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        MenuBarExtra {
            MenuPanel(engine: delegate.engine, library: delegate.library, viewer: delegate.viewer)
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
            HStack(spacing: 3) {
                Image(systemName: "record.circle.fill")
                Text(clock(engine.elapsed)).monospacedDigit()
            }
        case .starting, .processing:
            Image(systemName: "waveform.badge.ellipsis")
        default:
            Image(systemName: "person.2.wave.2")
        }
    }
}

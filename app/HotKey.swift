import Carbon.HIToolbox

/// Keys that work from any app. Carbon hot keys need no Accessibility permission.
///   ⌃⌥⌘R  start or stop recording (always)
///   ⌃⌥⌘A  Assist: answer what was just asked      (only while Assist is turned on)
///   ⌃⌥⌘S  Assist: answer what's on the screen
///   ⌃⌥⌘H  Assist: show or hide the panel
enum HotKey {
    nonisolated(unsafe) private static var actions: [UInt32: () -> Void] = [:]
    nonisolated(unsafe) private static var refs: [UInt32: EventHotKeyRef] = [:]
    nonisolated(unsafe) private static var installed = false

    static let display = "⌃⌥⌘R"
    static let record: UInt32 = 1, answer: UInt32 = 2, screen: UInt32 = 3, panel: UInt32 = 4

    /// The recording key (kept for callers that only want that).
    static func register(_ handler: @escaping () -> Void) {
        register(record, key: kVK_ANSI_R, handler)
    }

    static func register(_ id: UInt32, key: Int, _ handler: @escaping () -> Void) {
        install()
        unregister(id)
        actions[id] = handler
        var ref: EventHotKeyRef?
        let hk = EventHotKeyID(signature: OSType(0x4D52_4543), id: id)  // 'MREC'
        RegisterEventHotKey(UInt32(key), UInt32(cmdKey | optionKey | controlKey), hk,
                            GetApplicationEventTarget(), 0, &ref)
        if let ref { refs[id] = ref }
    }

    static func unregister(_ id: UInt32) {
        if let ref = refs.removeValue(forKey: id) { UnregisterEventHotKey(ref) }
        actions[id] = nil
    }

    private static func install() {
        guard !installed else { return }
        installed = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            let id = hk.id
            DispatchQueue.main.async { HotKey.actions[id]?() }
            return noErr
        }, 1, &spec, nil, nil)
    }
}

import Foundation

/// A message from the `meeting` engine: one stderr line starting with "@", printed when the app
/// runs it (MEETING_APP=1). The protocol is defined in src/meeting/events.py; change both together.
enum EngineEvent: Equatable {
    case recording(folder: URL)
    case level(mic: Float, call: Float)
    case shot(file: String)
    case step(Engine.Step, detail: String)
    case saved(folder: URL)
    case error(permission: Bool, message: String)

    static func parse(_ line: String) -> EngineEvent? {
        guard line.hasPrefix("@"), let space = line.firstIndex(of: " ") else { return nil }
        let kind = line[line.index(after: line.startIndex)..<space]
        let rest = String(line[line.index(after: space)...])
        switch kind {
        case "recording":
            return .recording(folder: URL(fileURLWithPath: rest))
        case "level":
            let v = rest.split(separator: " ").compactMap { Float($0) }
            return v.count == 2 ? .level(mic: v[0], call: v[1]) : nil
        case "shot":
            return rest.isEmpty ? nil : .shot(file: rest)
        case "step":
            let parts = rest.split(separator: " ", maxSplits: 1).map(String.init)
            guard let name = parts.first, let step = Engine.Step(name: name) else { return nil }
            return .step(step, detail: parts.count > 1 ? parts[1] : "")
        case "saved":
            return .saved(folder: URL(fileURLWithPath: rest))
        case "error":
            let parts = rest.split(separator: " ", maxSplits: 1).map(String.init)
            guard let k = parts.first else { return nil }
            return .error(permission: k == "permission", message: parts.count > 1 ? parts[1] : "")
        default:
            return nil
        }
    }
}

extension Engine.Step {
    /// The step's name in the protocol: audio | voices | words | notes.
    init?(name: String) {
        switch name {
        case "audio": self = .audio
        case "voices": self = .voices
        case "words": self = .words
        case "notes": self = .notes
        default: return nil
        }
    }
}

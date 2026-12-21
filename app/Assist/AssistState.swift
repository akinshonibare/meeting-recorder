import Foundation
import Observation

/// What the Assist panel shows: the live transcript and the suggested answers, kept up to date
/// from the engine's @line and @assist messages.
@MainActor @Observable
final class AssistState {
    struct Answer: Identifiable, Equatable {
        enum Status: Equatable { case thinking, answering, done, failed(String) }
        let id: Int
        let trigger: String  // auto | answer | ask | screen | screen-auto | expand
        let question: String
        var shot: String?
        var parent: Int?
        var text = ""
        var status: Status = .thinking
        let at = Date()

        /// Automatic checks stay out of sight until they turn out to have an answer.
        var quiet: Bool { (trigger == "auto" || trigger == "screen-auto") && status == .thinking }
    }

    /// True from the start of a recording with Assist until it stops.
    var active = false
    var lines: [LiveLine] = []
    var partials: [String: LiveLine] = [:]
    var answers: [Answer] = []  // newest first
    var notice: String?

    func reset(active: Bool) {
        self.active = active
        lines = []
        partials = [:]
        answers = []
        notice = nil
    }

    var visible: [Answer] { answers.filter { !$0.quiet } }
    var checking: Bool { answers.contains { $0.quiet } }
    var writing: Bool { answers.contains { !$0.quiet && ($0.status == .thinking || $0.status == .answering) } }

    /// The newest thing heard, finished or not, for the caption under the answers.
    var caption: LiveLine? {
        (partials.values.map { $0 } + lines.suffix(1)).max { $0.end < $1.end }
    }

    func add(_ line: LiveLine) {
        if line.final {
            lines.append(line)
            if lines.count > 60 { lines.removeFirst(lines.count - 60) }
            partials[line.speaker] = nil
        } else {
            partials[line.speaker] = line
        }
    }

    func apply(_ e: AssistEvent) {
        switch e.kind {
        case "question":
            guard let id = e.id else { return }
            notice = nil
            answers.insert(Answer(id: id, trigger: e.trigger ?? "ask", question: e.question ?? "",
                                  shot: e.shot, parent: e.parent), at: 0)
        case "delta":
            guard let i = index(e.id), let t = e.text else { return }
            answers[i].text += t
            answers[i].status = .answering
        case "done":
            if let i = index(e.id) { answers[i].status = .done }
        case "skip":
            answers.removeAll { $0.id == e.id }
        case "error":
            if let i = index(e.id) { answers[i].status = .failed(e.message ?? "Something went wrong.") }
        case "notice":
            notice = e.text
            let shown = e.text
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                if self?.notice == shown { self?.notice = nil }
            }
        default:
            break
        }
    }

    private func index(_ id: Int?) -> Int? { answers.firstIndex { $0.id == id } }
}

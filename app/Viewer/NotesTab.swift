import AppKit
import SwiftUI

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
                Text(hasTranscript ? "The transcript is ready." : meeting.isRecording ? "Notes are written when the recording stops." : "This meeting is still being processed.")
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

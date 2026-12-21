import AppKit
import SwiftUI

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

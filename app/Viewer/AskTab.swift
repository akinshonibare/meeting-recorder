import AppKit
import SwiftUI

// MARK: - ask

struct AskTab: View {
    let meeting: Meeting
    @State private var history: [QA] = []
    @State private var question = ""
    @State private var pending: String?
    @State private var error: String?

    private let suggestions = [
        "What did I commit to?",
        "Draft a follow-up email",
        "What were the key numbers?",
        "What's still undecided?",
    ]

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if history.isEmpty && pending == nil {
                            VStack(alignment: .leading, spacing: 8) {
                                Label("Ask anything about this meeting", systemImage: "sparkles").font(.title3.weight(.semibold))
                                Text("Claude reads the transcript, the notes and the screenshots. Answers link to the moment they come from.")
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.top, 8)
                        }
                        ForEach(history) { qa in
                            QABubble(question: qa.question, answer: qa.answer)
                        }
                        if let pending {
                            QABubble(question: pending, answer: nil)
                        }
                        if let error {
                            Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red).font(.callout)
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding(.horizontal, 32).padding(.vertical, 20)
                    .frame(maxWidth: 840, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: history.count) { withAnimation { proxy.scrollTo("end") } }
                .onChange(of: pending) { withAnimation { proxy.scrollTo("end") } }
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(suggestions, id: \.self) { s in
                            Button(s) { send(s) }.buttonStyle(.bordered).controlSize(.small).disabled(pending != nil)
                        }
                    }
                }
                HStack(spacing: 8) {
                    TextField("Ask about this meeting…", text: $question)
                        .textFieldStyle(.plain)
                        .padding(.horizontal, 12).padding(.vertical, 9)
                        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
                        .onSubmit { send(question) }
                    Button { send(question) } label: {
                        Image(systemName: "arrow.up.circle.fill").font(.system(size: 26))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(question.trimmingCharacters(in: .whitespaces).isEmpty || pending != nil ? Color.secondary : Color.accentColor)
                    .disabled(question.trimmingCharacters(in: .whitespaces).isEmpty || pending != nil)
                }
            }
            .padding(.horizontal, 24).padding(.vertical, 12)
        }
        .task(id: meeting.id) { loadHistory() }
    }

    private func loadHistory() {
        history = (try? JSONDecoder().decode([QA].self, from: Data(contentsOf: meeting.questionsURL))) ?? []
    }

    private func send(_ q: String) {
        let q = q.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, pending == nil else { return }
        question = ""
        error = nil
        pending = q
        Task {
            let r = await Engine.run(["ask", meeting.folder.path, q])
            pending = nil
            if r.ok {
                loadHistory()
            } else {
                error = r.err.split(separator: "\n").last.map(String.init) ?? "Claude couldn't answer."
            }
        }
    }
}

struct QABubble: View {
    let question: String
    let answer: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Spacer(minLength: 80)
                Text(question)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(Color.accentColor.opacity(0.18), in: RoundedRectangle(cornerRadius: 14))
                    .textSelection(.enabled)
            }
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "sparkle").foregroundStyle(.orange).padding(.top, 3)
                if let answer {
                    MarkdownView(text: answer)
                } else {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Reading the meeting…").foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

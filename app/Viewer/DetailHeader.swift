import AppKit
import SwiftUI

// MARK: - header

struct DetailHeader: View {
    let meeting: Meeting
    let lines: [Line]
    let speakers: [String]
    @Binding var tab: MeetingDetail.Tab
    let shotCount: Int
    let hasVideo: Bool
    let library: Library
    let reload: () -> Void

    @State private var editingTitle = false
    @State private var draftTitle = ""
    @FocusState private var titleFocused: Bool

    private var talkTime: [(String, Double)] {
        var t: [String: Double] = [:]
        for l in lines { t[l.speaker, default: 0] += max(0, l.end - l.start) }
        return speakers.map { ($0, t[$0] ?? 0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            title
            HStack(spacing: 10) {
                if let d = meeting.started {
                    Label(d.formatted(.dateTime.weekday(.wide).month(.wide).day().hour().minute()), systemImage: "calendar")
                }
                if meeting.duration > 0 { Label(clock(meeting.duration), systemImage: "clock") }
            }
            .font(.callout).foregroundStyle(.secondary).labelStyle(.titleAndIcon)

            if !speakers.isEmpty {
                let total = max(talkTime.map(\.1).reduce(0, +), 1)
                HStack(spacing: 6) {
                    ForEach(talkTime, id: \.0) { name, secs in
                        SpeakerChip(name: name, share: secs / total, color: SpeakerColor.of(name, in: speakers),
                                    meeting: meeting, reload: reload)
                    }
                }
                TalkBar(parts: talkTime.map { ($0.1 / total, SpeakerColor.of($0.0, in: speakers)) })
            }

            Picker("", selection: $tab) {
                Text("Notes").tag(MeetingDetail.Tab.summary)
                Text("Transcript").tag(MeetingDetail.Tab.transcript)
                if shotCount > 0 { Text("Screens (\(shotCount))").tag(MeetingDetail.Tab.screens) }
                Text("Ask Claude").tag(MeetingDetail.Tab.ask)
                if hasVideo { Text("Video").tag(MeetingDetail.Tab.video) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 28).padding(.top, 8).padding(.bottom, 14)
    }

    @ViewBuilder private var title: some View {
        if editingTitle {
            TextField("Title", text: $draftTitle)
                .font(.title.weight(.bold))
                .textFieldStyle(.plain)
                .focused($titleFocused)
                .onSubmit(saveTitle)
                .onExitCommand { editingTitle = false }
                .onAppear { DispatchQueue.main.async { titleFocused = true } }  // the field must exist first
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(meeting.title).font(.title.weight(.bold)).textSelection(.enabled)
                Button { draftTitle = meeting.title; editingTitle = true } label: {
                    Image(systemName: "pencil").foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("Rename this meeting")
            }
        }
    }

    private func saveTitle() {
        let t = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { meeting.setTitle(t) }
        editingTitle = false
        library.reload()
    }
}

/// A speaker's name and share of the talking. Click to rename them everywhere.
struct SpeakerChip: View {
    let name: String
    let share: Double
    let color: Color
    let meeting: Meeting
    let reload: () -> Void
    @State private var renaming = false
    @State private var draft = ""
    @State private var busy = false

    var body: some View {
        Button { draft = name.hasPrefix("Speaker") || name == "Them" ? "" : name; renaming = true } label: {
            HStack(spacing: 5) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(name).font(.caption.weight(.semibold))
                Text("\(Int((share * 100).rounded()))%").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(color.opacity(0.14), in: Capsule())
        }
        .buttonStyle(.plain)
        .help(name == "Me" ? "You" : "Click to name this speaker")
        .disabled(name == "Me")
        .popover(isPresented: $renaming, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Who is \(name)?").font(.headline)
                TextField("Name", text: $draft).textFieldStyle(.roundedBorder).frame(width: 220).onSubmit(rename)
                Text("Renames them in the transcript and the notes.").font(.caption).foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    if busy { ProgressView().controlSize(.small) }
                    Button("Cancel") { renaming = false }
                    Button("Rename", action: rename).buttonStyle(.borderedProminent)
                        .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty || busy)
                }
            }
            .padding(14)
        }
    }

    private func rename() {
        let new = draft.trimmingCharacters(in: .whitespaces)
        guard !new.isEmpty, new != name else { renaming = false; return }
        busy = true
        Task {
            _ = await Engine.run(["rename-speaker", meeting.folder.path, name, new])
            busy = false
            renaming = false
            reload()
        }
    }
}

struct TalkBar: View {
    let parts: [(Double, Color)]

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 2) {
                ForEach(Array(parts.enumerated()), id: \.offset) { _, p in
                    p.1.opacity(0.8).frame(width: max(2, (geo.size.width - CGFloat(parts.count) * 2) * p.0))
                }
            }
        }
        .frame(height: 5)
        .clipShape(Capsule())
        .frame(maxWidth: 520)
        .help("Share of talking time")
    }
}

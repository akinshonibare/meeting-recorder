import AppKit
import SwiftUI

// MARK: - transcript

struct TranscriptTab: View {
    let lines: [Line]
    let speakers: [String]
    let shots: [Shot]
    let marks: [Double]
    let player: Player
    @Binding var filter: String
    let openShot: (Shot) -> Void
    let fixWord: (String) -> Void
    var recording = false
    @State private var follow = true

    enum Item: Identifiable {
        case line(Int, Line)
        case shot(Shot)
        case mark(Double)
        var id: String {
            switch self {
            case .line(let i, _): "l\(i)"
            case .shot(let s): "s\(s.time)"
            case .mark(let t): "m\(t)"
            }
        }
        var time: Double {
            switch self {
            case .line(_, let l): l.start
            case .shot(let s): s.time
            case .mark(let t): t
            }
        }
    }

    private var items: [Item] {
        let q = filter.trimmingCharacters(in: .whitespaces).lowercased()
        let ls = lines.enumerated().filter { q.isEmpty || $0.element.text.lowercased().contains(q) || $0.element.speaker.lowercased().contains(q) }
            .map { Item.line($0.offset, $0.element) }
        guard q.isEmpty else { return ls }
        return (ls + shots.map { Item.shot($0) } + marks.map { Item.mark($0) }).sorted { $0.time < $1.time }
    }

    private var currentLine: Int? {
        guard player.playing else { return nil }
        return lines.lastIndex { $0.start <= player.time + 0.3 }
    }

    var body: some View {
        if lines.isEmpty {
            ContentUnavailableView("No transcript yet", systemImage: "waveform",
                                   description: Text(recording ? "The transcript is made when the recording stops." : "This meeting is still being processed."))
        } else {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    HStack {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("Find in transcript", text: $filter).textFieldStyle(.plain)
                        if !filter.isEmpty {
                            Text("\(items.count) found").foregroundStyle(.secondary).font(.caption)
                            if !items.isEmpty {
                                Button("Fix “\(filter.trimmingCharacters(in: .whitespaces))”…") {
                                    fixWord(filter.trimmingCharacters(in: .whitespaces))
                                }
                                .controlSize(.small)
                                .help("Correct this everywhere it appears, and learn it for future meetings")
                            }
                            Button { filter = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
                    Toggle(isOn: $follow) { Label("Follow playback", systemImage: "arrow.down.to.line") }
                        .toggleStyle(.button).controlSize(.small)
                        .help("Keep the line being played in view")
                }
                .padding(.horizontal, 24).padding(.vertical, 10)
                Divider()
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(items) { item in
                                row(item).id(item.id)
                            }
                        }
                        .padding(.horizontal, 18).padding(.vertical, 14)
                        .frame(maxWidth: 900, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .onChange(of: currentLine) { _, i in
                        if let i, follow, filter.isEmpty { withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo("l\(i)", anchor: .center) } }
                    }
                }
            }
        }
    }

    @ViewBuilder private func row(_ item: Item) -> some View {
        switch item {
        case .line(let i, let line):
            TranscriptRow(line: line, color: SpeakerColor.of(line.speaker, in: speakers),
                          current: currentLine == i, query: filter, canPlay: player.available) {
                player.play(from: line.start)
            }
        case .shot(let shot):
            Button { openShot(shot) } label: {
                HStack(spacing: 10) {
                    Thumbnail(url: shot.url).frame(width: 150, height: 94)
                    VStack(alignment: .leading, spacing: 2) {
                        Label("Screen changed", systemImage: "photo").font(.caption.weight(.medium))
                        Text(clock(shot.time)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    .foregroundStyle(.secondary)
                }
                .padding(.leading, 76).padding(.vertical, 6)
            }
            .buttonStyle(.plain)
        case .mark(let t):
            HStack(spacing: 8) {
                Image(systemName: "star.fill").foregroundStyle(.yellow)
                Text("You marked this moment · \(clock(t))").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                Rectangle().fill(.yellow.opacity(0.35)).frame(height: 1)
            }
            .padding(.leading, 76).padding(.vertical, 6)
        }
    }
}

struct TranscriptRow: View {
    let line: Line
    let color: Color
    let current: Bool
    let query: String
    let canPlay: Bool
    let play: () -> Void
    @State private var hover = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Button(action: play) {
                HStack(spacing: 3) {
                    if hover && canPlay { Image(systemName: "play.fill").font(.system(size: 8)) }
                    Text(clock(line.start)).font(.caption.monospacedDigit())
                }
                .foregroundStyle(canPlay ? Color.accentColor : .secondary)
            }
            .buttonStyle(.plain)
            .disabled(!canPlay)
            .help(canPlay ? "Play from here" : "")
            .frame(width: 56, alignment: .trailing)

            VStack(alignment: .leading, spacing: 4) {
                Text(line.speaker).font(.subheadline.weight(.semibold)).foregroundStyle(color)
                Text(highlighted).font(.system(size: 14)).lineSpacing(4).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 9).padding(.horizontal, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(current ? color.opacity(0.13) : hover ? Color.primary.opacity(0.04) : .clear)
        )
        .overlay(alignment: .leading) {
            if current { Capsule().fill(color).frame(width: 3).padding(.vertical, 8) }
        }
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.15), value: current)
    }

    private var highlighted: AttributedString {
        var s = AttributedString(line.text)
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return s }
        var from = s.startIndex
        while from < s.endIndex, let r = s[from...].range(of: q, options: .caseInsensitive) {
            s[r].backgroundColor = .yellow.opacity(0.45)
            from = r.upperBound
        }
        return s
    }
}

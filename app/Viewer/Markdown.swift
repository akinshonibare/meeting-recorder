import SwiftUI

/// Renders the Markdown Claude writes: headings, bullets, action-item checkboxes, paragraphs,
/// with **bold** and other inline styling. Checkboxes can be ticked, and [mm:ss] timestamps
/// become links that play the recording from that moment (seek://<seconds>).
struct MarkdownView: View {
    let text: String
    var skipTitle = false
    var onToggle: ((Int) -> Void)?

    enum Block {
        case heading(Int, String)
        case bullet(Int, String)
        case task(Int, Bool, String, line: Int)
        case paragraph(String)
        case rule
    }

    private var blocks: [Block] {
        var out: [Block] = []
        var sawTitle = false
        for (i, raw) in text.components(separatedBy: "\n").enumerated() {
            let indent = raw.prefix { $0 == " " }.count / 2
            let l = raw.trimmingCharacters(in: .whitespaces)
            if l.isEmpty { continue }
            if l.hasPrefix("#") {
                let level = l.prefix { $0 == "#" }.count
                let body = l.dropFirst(level).trimmingCharacters(in: .whitespaces)
                if level == 1 && skipTitle && !sawTitle { sawTitle = true; continue }
                out.append(.heading(level, body))
            } else if l.hasPrefix("- [ ] ") || l.hasPrefix("- [x] ") || l.hasPrefix("- [X] ") {
                out.append(.task(indent, !l.hasPrefix("- [ ]"), String(l.dropFirst(6)), line: i))
            } else if l.hasPrefix("- ") || l.hasPrefix("* ") {
                out.append(.bullet(indent, String(l.dropFirst(2))))
            } else if let m = l.firstMatch(of: /^(\d+)\.\s+(.*)$/) {
                out.append(.bullet(indent, "\(m.1). \(m.2)"))
            } else if l == "---" || l == "***" {
                out.append(.rule)
            } else {
                out.append(.paragraph(l))
            }
        }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, b in
                view(for: b)
            }
        }
        .textSelection(.enabled)
    }

    @ViewBuilder private func view(for b: Block) -> some View {
        switch b {
        case .heading(let level, let s):
            HStack(spacing: 8) {
                if level == 2, let icon = Self.icon(for: s) {
                    Image(systemName: icon).foregroundStyle(.secondary).font(.callout)
                }
                inline(s).font(level <= 2 ? .title3.weight(.semibold) : .headline)
            }
            .padding(.top, level <= 2 ? 16 : 6)
        case .bullet(let indent, let s):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Circle().fill(.tertiary).frame(width: 5, height: 5).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
                inline(s).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(indent) * 18 + 2)
        case .task(let indent, let done, let s, let line):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Button { onToggle?(line) } label: {
                    Image(systemName: done ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 15))
                        .foregroundStyle(done ? Color.green : .secondary)
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.plain)
                .disabled(onToggle == nil)
                inline(s).strikethrough(done).foregroundStyle(done ? .secondary : .primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(indent) * 18)
            .padding(.vertical, 2)
        case .paragraph(let s):
            inline(s).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
        case .rule:
            Divider().padding(.vertical, 6)
        }
    }

    static func icon(for heading: String) -> String? {
        let h = heading.lowercased()
        if h.hasPrefix("summary") { return "text.alignleft" }
        if h.hasPrefix("decision") { return "checkmark.seal" }
        if h.hasPrefix("action") { return "checklist" }
        if h.hasPrefix("discussion") { return "bubble.left.and.bubble.right" }
        if h.hasPrefix("open question") { return "questionmark.circle" }
        if h.hasPrefix("on screen") { return "photo.on.rectangle" }
        if h.hasPrefix("marked") { return "star" }
        if h.hasPrefix("speaker") { return "person.2" }
        return nil
    }

    private func inline(_ s: String) -> Text {
        let opts = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return Text((try? AttributedString(markdown: Self.linkTimestamps(s), options: opts)) ?? AttributedString(s))
    }

    /// "[01:47]" or "[00:15, 00:20]" -> links that play from that time.
    static func linkTimestamps(_ s: String) -> String {
        guard s.contains(":") else { return s }
        let group = /\[([^\[\]]*?\d{1,2}:\d{2}[^\[\]]*?)\](?!\()/
        return s.replacing(group) { m in
            String(m.1).replacing(/\b(?:(\d{1,2}):)?(\d{1,2}):(\d{2})\b/) { t in
                let h = t.1.flatMap { Int($0) } ?? 0
                let secs = h * 3600 + (Int(t.2) ?? 0) * 60 + (Int(t.3) ?? 0)
                return "[\(t.0)](seek://\(secs))"
            }
        }
    }
}

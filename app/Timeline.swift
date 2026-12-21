import SwiftUI

/// The player bar under a meeting: play controls, speed, and a timeline that shows who was
/// talking when, where the screen changed, and the moments you marked. Click or drag to seek.
struct PlayerBar: View {
    let player: Player
    let lines: [Line]
    let speakers: [String]
    let shots: [Shot]
    let marks: [Double]

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 4) {
                Button { player.skip(-15) } label: { Image(systemName: "gobackward.15") }
                    .help("Back 15 seconds")
                Button { player.toggle() } label: {
                    Image(systemName: player.playing ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 28))
                        .contentTransition(.symbolEffect(.replace))
                }
                .help(player.playing ? "Pause" : "Play")
                Button { player.skip(15) } label: { Image(systemName: "goforward.15") }
                    .help("Forward 15 seconds")
            }
            .buttonStyle(.borderless)
            .font(.system(size: 15))

            Text(clock(player.time)).monospacedDigit().font(.callout).foregroundStyle(.secondary)
                .frame(minWidth: 42, alignment: .trailing)
            Timeline(player: player, lines: lines, speakers: speakers, shots: shots, marks: marks)
                .frame(height: 30)
            Text(clock(player.duration)).monospacedDigit().font(.callout).foregroundStyle(.secondary)
                .frame(minWidth: 42, alignment: .leading)

            Menu {
                ForEach([0.75, 1, 1.25, 1.5, 1.75, 2] as [Float], id: \.self) { r in
                    Button { player.rate = r } label: {
                        if r == player.rate { Label(speed(r), systemImage: "checkmark") } else { Text(speed(r)) }
                    }
                }
            } label: {
                Text(speed(player.rate)).font(.callout.monospacedDigit().weight(.medium))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Playback speed")
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.bar)
    }

    private func speed(_ r: Float) -> String {
        r == Float(Int(r)) ? "\(Int(r))×" : String(format: "%g×", r)
    }
}

struct Timeline: View {
    let player: Player
    let lines: [Line]
    let speakers: [String]
    let shots: [Shot]
    let marks: [Double]
    @State private var hoverX: CGFloat?

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let total = max(player.duration, lines.last?.end ?? 1, 1)
            let x = { (t: Double) in CGFloat(t / total) * w }

            ZStack(alignment: .leading) {
                Canvas { ctx, size in
                    let mid = size.height / 2
                    // track
                    ctx.fill(Path(roundedRect: CGRect(x: 0, y: mid - 5, width: size.width, height: 10), cornerRadius: 5),
                             with: .color(.primary.opacity(0.08)))
                    // who was talking
                    for l in lines {
                        let r = CGRect(x: x(l.start), y: mid - 5, width: max(1.5, x(l.end) - x(l.start)), height: 10)
                        ctx.fill(Path(roundedRect: r, cornerRadius: 2),
                                 with: .color(SpeakerColor.of(l.speaker, in: speakers).opacity(0.75)))
                    }
                    // screen changes
                    for s in shots {
                        let px = x(s.time)
                        ctx.fill(Path(roundedRect: CGRect(x: px - 1, y: 1, width: 2, height: 6), cornerRadius: 1),
                                 with: .color(.secondary))
                    }
                    // marked moments
                    for m in marks {
                        let px = x(m)
                        ctx.fill(Path(ellipseIn: CGRect(x: px - 3, y: size.height - 7, width: 6, height: 6)), with: .color(.yellow))
                    }
                    // played part
                    let ph = x(player.time)
                    ctx.fill(Path(CGRect(x: 0, y: mid - 5, width: ph, height: 10)), with: .color(.white.opacity(0.12)))
                }

                // playhead
                Capsule().fill(Color.primary).frame(width: 3, height: 22)
                    .shadow(radius: 1)
                    .offset(x: min(max(0, x(player.time) - 1.5), w - 3))

                if let hx = hoverX {
                    let t = Double(hx / w) * total
                    Text(hoverLabel(t))
                        .font(.caption2.monospacedDigit())
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.regularMaterial, in: Capsule())
                        .fixedSize()
                        .offset(x: min(max(0, hx - 40), w - 90), y: -22)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                player.seek(Double(min(max(0, g.location.x), w) / w) * total)
            })
            .onContinuousHover { phase in
                if case .active(let p) = phase { hoverX = p.x } else { hoverX = nil }
            }
        }
    }

    private func hoverLabel(_ t: Double) -> String {
        if let l = lines.last(where: { $0.start <= t && t <= $0.end + 1 }) { return "\(clock(t)) · \(l.speaker)" }
        return clock(t)
    }
}

enum SpeakerColor {
    static let palette: [Color] = [.blue, .orange, .purple, .teal, .pink, .brown, .indigo, .mint]

    static func of(_ speaker: String, in speakers: [String]) -> Color {
        if speaker == "Me" { return .green }
        let others = speakers.filter { $0 != "Me" }
        let i = others.firstIndex(of: speaker) ?? abs(speaker.hashValue)
        return palette[i % palette.count]
    }
}

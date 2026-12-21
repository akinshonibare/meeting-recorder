import AppKit
import SwiftUI

// MARK: - screens

struct ScreensTab: View {
    let shots: [Shot]
    let lines: [Line]
    let open: (Shot) -> Void

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 18)], spacing: 18) {
                ForEach(shots) { shot in
                    Button { open(shot) } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Thumbnail(url: shot.url).aspectRatio(16 / 10, contentMode: .fit)
                            HStack {
                                Text(clock(shot.time)).font(.caption.monospacedDigit().weight(.semibold))
                                if let l = lines.last(where: { $0.start <= shot.time }) {
                                    Text("\(l.speaker): \(l.text)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(24)
        }
    }
}

struct Thumbnail: View {
    let url: URL
    @State private var image: NSImage?
    @State private var hover = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8).fill(.quaternary)
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(.primary.opacity(hover ? 0.35 : 0.1)))
        .scaleEffect(hover ? 1.015 : 1)
        .animation(.easeOut(duration: 0.15), value: hover)
        .onHover { hover = $0 }
        .task(id: url) {
            let u = url
            image = await Task.detached { NSImage(contentsOf: u) }.value
        }
    }
}

struct Lightbox: View {
    let shots: [Shot]
    @State var current: Shot
    let play: (Double) -> Void
    @Environment(\.dismiss) private var dismiss

    private var index: Int { shots.firstIndex(of: current) ?? 0 }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("Screen at \(clock(current.time))").font(.headline)
                Text("\(index + 1) of \(shots.count)").foregroundStyle(.secondary)
                Spacer()
                Button { play(current.time) } label: { Label("Play from here", systemImage: "play.fill") }
                Button { NSWorkspace.shared.open(current.url) } label: { Label("Open", systemImage: "arrow.up.forward.square") }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if let img = NSImage(contentsOf: current.url) {
                Image(nsImage: img).resizable().scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack {
                Button { current = shots[index - 1] } label: { Label("Previous", systemImage: "chevron.left") }
                    .disabled(index == 0).keyboardShortcut(.leftArrow, modifiers: [])
                Spacer()
                Button { current = shots[index + 1] } label: { Label("Next", systemImage: "chevron.right") }
                    .disabled(index >= shots.count - 1).keyboardShortcut(.rightArrow, modifiers: [])
            }
        }
        .padding(18)
        .frame(minWidth: 900, minHeight: 620)
    }
}

import AVFoundation
import AVKit
import SwiftUI

/// The screen recording, with its own controls. Starts where the audio was.
/// AppKit's AVPlayerView, not SwiftUI's VideoPlayer: that one aborts on load on recent macOS.
struct VideoTab: View {
    let url: URL
    let audio: Player
    @State private var video: AVPlayer?

    var body: some View {
        PlayerView(player: video)
            .onAppear {
                let v = AVPlayer(url: url)
                v.seek(to: CMTime(seconds: audio.time, preferredTimescale: 600))
                audio.pause()
                video = v
            }
            .onDisappear { video?.pause() }
    }
}

private struct PlayerView: NSViewRepresentable {
    let player: AVPlayer?

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .floating
        view.showsFullScreenToggleButton = true
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }
}

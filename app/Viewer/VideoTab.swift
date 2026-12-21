import AppKit
import AVKit
import SwiftUI

// MARK: - video

struct VideoTab: View {
    let url: URL
    let audio: Player
    @State private var video: AVPlayer?

    var body: some View {
        VideoPlayer(player: video)
            .onAppear {
                let v = AVPlayer(url: url)
                v.seek(to: CMTime(seconds: audio.time, preferredTimescale: 600))
                audio.pause()
                video = v
            }
            .onDisappear { video?.pause() }
    }
}

// meetcap: records a meeting from this Mac until SIGINT/SIGTERM/SIGHUP.
//
//   meetcap <dir> [--shots] [--video]
//       <dir>/system.caf   everything the Mac plays (the other people on the call)
//       <dir>/mic.caf      the microphone (you), with Apple's echo cancellation (the same voice
//                          processing FaceTime uses), so the call coming out of the speakers
//                          is taken out of it. MEETING_RAW_MIC=1 records the plain mic instead.
//       <dir>/shots/NNNNN.jpg  with --shots: a picture of the screen each time it settles
//                          on something new (a slide, a shared doc); NNNNN = seconds in
//       <dir>/screen.mov   with --video: a video of the screen
//   meetcap --check        checks Screen & System Audio Recording permission
//
// stdout, one line each:  "recording" once started · "level <mic> <system>" four times a
// second (0–1) · "shot <file>" when a snapshot is saved. The engine parses these in
// src/meeting/events.py: change both together.
//
// Both audio tracks share one timeline (host clock at start) and gaps are filled with
// silence, so second N in one file is second N in the other.

import AVFoundation
import CoreImage
import CoreMedia
import Foundation
import ScreenCaptureKit

func log(_ s: String) {
    FileHandle.standardError.write((s + "\n").data(using: .utf8)!)
}

func emit(_ s: String) {
    print(s)
    fflush(stdout)
}

// MARK: - audio

final class Track {
    let url: URL
    var file: AVAudioFile?
    var framesWritten: AVAudioFramePosition = 0
    var sampleRate: Double = 48000
    var level: Float = 0  // smoothed RMS of what came in last

    init(url: URL) { self.url = url }

    /// Writes one sample buffer at its place on the shared timeline.
    func write(_ sb: CMSampleBuffer, base: CMTime) {
        guard var asbd = sb.formatDescription?.audioStreamBasicDescription,
              let format = AVAudioFormat(streamDescription: &asbd) else { return }
        let at = CMTimeGetSeconds(CMTimeSubtract(sb.presentationTimeStamp, base))
        do {
            try sb.withAudioBufferList { abl, _ in
                guard let pcm = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: abl.unsafePointer) else { return }
                write(pcm, at: at)
            }
        } catch {
            log("meetcap: could not read audio for \(url.lastPathComponent): \(error.localizedDescription)")
        }
    }

    /// Writes `pcm` so that it starts `at` seconds into the recording, padding any gap with silence.
    func write(_ pcm: AVAudioPCMBuffer, at: Double) {
        let format = pcm.format
        do {
            if file == nil {
                sampleRate = format.sampleRate
                file = try AVAudioFile(forWriting: url, settings: format.settings,
                                       commonFormat: format.commonFormat,
                                       interleaved: format.isInterleaved)
            }
            guard let file else { return }

            let target = AVAudioFramePosition(max(0, at) * sampleRate)
            let gap = target - framesWritten
            if gap > AVAudioFramePosition(sampleRate * 0.05) {  // ignore jitter under 50 ms
                var remaining = gap
                while remaining > 0 {
                    let n = AVAudioFrameCount(min(remaining, AVAudioFramePosition(sampleRate)))
                    guard let silence = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: n) else { break }
                    silence.frameLength = n
                    try file.write(from: silence)
                    framesWritten += AVAudioFramePosition(n)
                    remaining -= AVAudioFramePosition(n)
                }
            }

            measure(pcm)
            try file.write(from: pcm)
            framesWritten += AVAudioFramePosition(pcm.frameLength)
        } catch {
            log("meetcap: write failed for \(url.lastPathComponent): \(error.localizedDescription)")
        }
    }

    private func measure(_ pcm: AVAudioPCMBuffer) {
        guard pcm.frameLength > 0 else { return }
        // The microphone arrives as 16-bit integers, system audio as floats.
        let n = Int(pcm.frameLength) * (pcm.format.isInterleaved ? Int(pcm.format.channelCount) : 1)
        var sum: Float = 0
        if let f = pcm.floatChannelData {
            for i in 0..<n { sum += f[0][i] * f[0][i] }
        } else if let s = pcm.int16ChannelData {
            for i in 0..<n { let v = Float(s[0][i]) / 32768; sum += v * v }
        } else {
            return
        }
        let rms = (sum / Float(n)).squareRoot()
        level = max(rms, level * 0.6)
    }

    func close() { file = nil }  // AVAudioFile finalizes on release
}

// MARK: - screen snapshots

/// Saves a JPEG each time the screen settles on something that looks different from the
/// last one saved: new slides and newly shared documents, not every scroll or blink.
final class Snapshotter {
    let dir: URL
    let base: CMTime
    private let ci = CIContext(options: [.cacheIntermediates: false])
    private var lastAnalyzed: Double = -10
    private var lastSaved: Double = -100
    private var previous: [Float]?
    private var savedSignature: [Float]?
    private var stableSince: Double = 0
    private(set) var count = 0

    init(dir: URL, base: CMTime) {
        self.dir = dir.appendingPathComponent("shots", isDirectory: true)
        self.base = base
        try? FileManager.default.createDirectory(at: self.dir, withIntermediateDirectories: true)
    }

    func consider(_ sb: CMSampleBuffer) {
        let t = CMTimeGetSeconds(CMTimeSubtract(sb.presentationTimeStamp, base))
        guard t - lastAnalyzed >= 1.0, let pixels = sb.imageBuffer else { return }
        lastAnalyzed = t
        let image = CIImage(cvPixelBuffer: pixels)
        guard let sig = signature(image) else { return }

        // How much did the screen move since the last look, and since the last snapshot?
        let moving = previous.map { diff($0, sig) } ?? 1
        previous = sig
        if moving > 0.015 { stableSince = t; return }  // still changing: wait for it to settle
        guard t - stableSince >= 1.5 else { return }
        let novelty = savedSignature.map { diff($0, sig) } ?? 1
        guard novelty > 0.06, t - lastSaved >= 8 else { return }

        let name = String(format: "%05d.jpg", Int(t))
        let url = dir.appendingPathComponent(name)
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        let scale = min(1, 1600 / image.extent.width)
        let small = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let data = ci.jpegRepresentation(of: small, colorSpace: space,
                                               options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.72])
        else { return }
        do {
            try data.write(to: url)
            savedSignature = sig
            lastSaved = t
            count += 1
            emit("shot \(name)")
        } catch {
            log("meetcap: couldn't save snapshot: \(error.localizedDescription)")
        }
    }

    /// The screen boiled down to 48x27 grey values.
    private func signature(_ image: CIImage) -> [Float]? {
        let w = 48, h = 27
        let sx = CGFloat(w) / image.extent.width, sy = CGFloat(h) / image.extent.height
        let tiny = image.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        ci.render(tiny, toBitmap: &bytes, rowBytes: w * 4,
                  bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBA8, colorSpace: nil)
        var out = [Float](repeating: 0, count: w * h)
        for i in 0..<(w * h) {
            out[i] = (0.3 * Float(bytes[i * 4]) + 0.59 * Float(bytes[i * 4 + 1]) + 0.11 * Float(bytes[i * 4 + 2])) / 255
        }
        return out
    }

    private func diff(_ a: [Float], _ b: [Float]) -> Float {
        var s: Float = 0
        for i in 0..<min(a.count, b.count) { s += abs(a[i] - b[i]) }
        return s / Float(a.count)
    }
}

// MARK: - recorder

// MARK: - microphone with echo cancellation

/// The default microphone through Apple's voice processing: echo cancellation (removes what the
/// speakers play, i.e. the other people on the call), noise suppression and level control.
final class EchoCancelledMic {
    let track: Track
    let base: CMTime
    let queue: DispatchQueue
    private var engine = AVAudioEngine()
    private var observer: NSObjectProtocol?

    init(track: Track, base: CMTime, queue: DispatchQueue) {
        self.track = track
        self.base = base
        self.queue = queue
    }

    func start() throws {
        let input = engine.inputNode
        try input.setVoiceProcessingEnabled(true)
        // Leave the call's volume alone: by default voice processing turns other audio down.
        input.voiceProcessingOtherAudioDuckingConfiguration =
            .init(enableAdvancedDucking: false, duckingLevel: .min)
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0,
              let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: format.sampleRate,
                                       channels: 1, interleaved: false)
        else {
            throw NSError(domain: "meetcap", code: 5, userInfo: [NSLocalizedDescriptionKey: "no microphone"])
        }
        let base = self.base, track = self.track
        input.installTap(onBus: 0, bufferSize: 4800, format: format) { [queue] buf, when in
            // Channel 0 carries the processed voice; copy it out of the reused tap buffer.
            guard let src = buf.floatChannelData, buf.frameLength > 0,
                  let copy = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: buf.frameLength) else { return }
            copy.frameLength = buf.frameLength
            copy.floatChannelData![0].update(from: src[0], count: Int(buf.frameLength))
            let at: Double
            if when.isHostTimeValid {
                let t = CMClockMakeHostTimeFromSystemUnits(when.hostTime)
                at = CMTimeGetSeconds(CMTimeSubtract(t, base))
            } else {
                at = CMTimeGetSeconds(CMTimeSubtract(CMClockGetTime(CMClockGetHostTimeClock()), base))
                    - Double(buf.frameLength) / format.sampleRate
            }
            queue.async { track.write(copy, at: at) }
        }
        try engine.start()

        // Headphones plugged in or another mic chosen: the engine stops, so start it again.
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            guard let self, !self.engine.isRunning else { return }
            log("meetcap: audio devices changed, restarting the microphone")
            self.stop()
            self.engine = AVAudioEngine()
            do { try self.start() } catch { log("meetcap: microphone restart failed: \(error.localizedDescription)") }
        }
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }
}

final class Recorder: NSObject, SCStreamOutput, SCStreamDelegate, SCRecordingOutputDelegate {
    let dir: URL
    let wantShots: Bool
    let wantVideo: Bool
    let system: Track
    let mic: Track
    let audioQueue = DispatchQueue(label: "meetcap.audio")
    let videoQueue = DispatchQueue(label: "meetcap.video")
    var stream: SCStream?
    var recording: SCRecordingOutput?
    var snapshots: Snapshotter?
    var echoMic: EchoCancelledMic?
    var base = CMTime.invalid
    var meter: DispatchSourceTimer?
    private var finishedVideo: CheckedContinuation<Void, Never>?

    init(dir: URL, shots: Bool, video: Bool) {
        self.dir = dir
        wantShots = shots
        wantVideo = video
        system = Track(url: dir.appendingPathComponent("system.caf"))
        mic = Track(url: dir.appendingPathComponent("mic.caf"))
    }

    func start() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first else {
            throw NSError(domain: "meetcap", code: 2, userInfo: [NSLocalizedDescriptionKey: "no display found"])
        }
        // Keep the recorder's own windows (menu bar panel, viewer) out of pictures and video.
        let mine = content.applications.filter {
            $0.bundleIdentifier == "local.meeting-recorder" || $0.processID == getpid()
        }
        let filter = SCContentFilter(display: display, excludingApplications: mine, exceptingWindows: [])

        base = CMClockGetTime(CMClockGetHostTimeClock())

        // The microphone goes through echo cancellation unless that can't start (or is turned off),
        // in which case ScreenCaptureKit records the plain mic.
        if ProcessInfo.processInfo.environment["MEETING_RAW_MIC"] != "1" {
            let m = EchoCancelledMic(track: mic, base: base, queue: audioQueue)
            do {
                try m.start()
                echoMic = m
            } catch {
                log("meetcap: echo cancellation unavailable (\(error.localizedDescription)); recording the plain microphone")
            }
        }

        let cfg = SCStreamConfiguration()
        cfg.capturesAudio = true
        cfg.captureMicrophone = echoMic == nil
        cfg.excludesCurrentProcessAudio = true
        cfg.sampleRate = 48000
        cfg.channelCount = 1
        if wantShots || wantVideo {
            let scale = CGFloat(filter.pointPixelScale)
            var w = filter.contentRect.width * scale, h = filter.contentRect.height * scale
            if w > 1920 { h = h * 1920 / w; w = 1920 }
            cfg.width = Int(w) / 2 * 2
            cfg.height = Int(h) / 2 * 2
            cfg.minimumFrameInterval = wantVideo ? CMTime(value: 1, timescale: 15) : CMTime(value: 1, timescale: 1)
            cfg.showsCursor = wantVideo
            cfg.queueDepth = 5
        } else {
            cfg.width = 2
            cfg.height = 2
            cfg.minimumFrameInterval = CMTime(value: 1, timescale: 1)
            cfg.showsCursor = false
        }

        let s = SCStream(filter: filter, configuration: cfg, delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: videoQueue)
        try s.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)
        if echoMic == nil {
            try s.addStreamOutput(self, type: .microphone, sampleHandlerQueue: audioQueue)
        }
        if wantVideo {
            let rc = SCRecordingOutputConfiguration()
            rc.outputURL = dir.appendingPathComponent("screen.mov")
            rc.outputFileType = .mov
            rc.videoCodecType = .hevc
            let ro = SCRecordingOutput(configuration: rc, delegate: self)
            try s.addRecordingOutput(ro)
            recording = ro
        }
        if wantShots { snapshots = Snapshotter(dir: dir, base: base) }
        try await s.startCapture()
        stream = s

        let t = DispatchSource.makeTimerSource(queue: audioQueue)
        t.schedule(deadline: .now() + 0.25, repeating: 0.25)
        t.setEventHandler { [weak self] in
            guard let self else { return }
            emit(String(format: "level %.3f %.3f", self.mic.level, self.system.level))
            self.mic.level *= 0.5
            self.system.level *= 0.5
        }
        t.resume()
        meter = t
    }

    func stop() async {
        meter?.cancel()
        await MainActor.run { echoMic?.stop() }
        if let stream, let recording {
            // Finish the video file before the stream goes away.
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                finishedVideo = c
                do { try stream.removeRecordingOutput(recording) } catch { c.resume(); finishedVideo = nil }
                DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
                    self?.finishedVideo?.resume()
                    self?.finishedVideo = nil
                }
            }
        }
        if let stream { try? await stream.stopCapture() }
        audioQueue.sync {
            system.close()
            mic.close()
        }
    }

    func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        DispatchQueue.main.async {
            self.finishedVideo?.resume()
            self.finishedVideo = nil
        }
    }

    func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        log("meetcap: screen video failed: \(error.localizedDescription)")
        recordingOutputDidFinishRecording(recordingOutput)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sb.isValid else { return }
        switch type {
        case .audio: if sb.numSamples > 0 { system.write(sb, base: base) }
        case .microphone: if sb.numSamples > 0 { mic.write(sb, base: base) }
        case .screen:
            guard let snapshots,
                  let info = (CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
                  let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete
            else { return }
            snapshots.consider(sb)
        @unknown default: break
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        log("meetcap: capture stopped: \(error.localizedDescription)")
        audioQueue.sync {
            system.close()
            mic.close()
        }
        exit(3)
    }
}

// MARK: - main

let args = Array(CommandLine.arguments.dropFirst())

if args.first == "--check" {
    Task {
        do {
            _ = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            print("ok")
            exit(0)
        } catch {
            log("meetcap: no permission to record system audio (\(error.localizedDescription)).")
            log("Allow it under System Settings > Privacy & Security > Screen & System Audio Recording, then restart the app.")
            exit(4)
        }
    }
    dispatchMain()
}

guard let dirArg = args.first(where: { !$0.hasPrefix("--") }) else {
    log("usage: meetcap <output-dir> [--shots] [--video] | meetcap --check")
    exit(64)
}
let dir = URL(fileURLWithPath: dirArg, isDirectory: true)
try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

let recorder = Recorder(dir: dir, shots: args.contains("--shots"), video: args.contains("--video"))
var stopping = false

func handleStop() {
    if stopping { return }
    stopping = true
    Task {
        await recorder.stop()
        log("meetcap: stopped")
        exit(0)
    }
}

var sources: [DispatchSourceSignal] = []
for sig in [SIGINT, SIGTERM, SIGHUP] {  // SIGHUP: the terminal closed. Finish the files anyway.
    signal(sig, SIG_IGN)
    let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    src.setEventHandler(handler: handleStop)
    src.resume()
    sources.append(src)
}

Task {
    do {
        try await recorder.start()
        emit("recording")
    } catch {
        log("meetcap: could not start recording: \(error.localizedDescription)")
        log("If this is a permission error: allow it under System Settings > Privacy & Security > Screen & System Audio Recording (and Microphone), then restart the app.")
        exit(4)
    }
}

dispatchMain()

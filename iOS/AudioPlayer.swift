import AVFoundation

/// Plays the computer's sound (AudioPacket PCM) with a short jitter buffer.
/// Latency is capped: when more than `maxQueued` is waiting, new packets are dropped so sound stays in sync.
/// Call from one queue (the client's network queue).
final class AudioPlayer {
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private var format: AVAudioFormat?
    private let lock = NSLock()
    private var queuedFrames = 0
    private var started = false

    /// Start playing once this much is buffered; drop above `maxQueued` (seconds).
    private let prebuffer = 0.04
    private let maxQueued = 0.15

    init() {
        engine.attach(node)
    }

    func play(_ data: Data) {
        guard let (channels, rate, pcm) = AudioPacket.decode(data) else { return }
        if format?.sampleRate != Double(rate) || format?.channelCount != AVAudioChannelCount(channels) {
            configure(channels: channels, rate: rate)
        }
        guard let format else { return }
        if !engine.isRunning {
            do { try engine.start() } catch { return }
        }

        let frames = pcm.count / (2 * channels)
        lock.lock(); let queued = queuedFrames; lock.unlock()
        guard frames > 0, Double(queued) < maxQueued * Double(rate),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let out = buffer.floatChannelData else { return }
        buffer.frameLength = AVAudioFrameCount(frames)
        pcm.withUnsafeBytes { raw in
            for i in 0..<frames {
                for c in 0..<channels {
                    let s = Int16(littleEndian: raw.loadUnaligned(fromByteOffset: (i * channels + c) * 2, as: Int16.self))
                    out[c][i] = Float(s) / 32768
                }
            }
        }
        lock.lock(); queuedFrames += frames; lock.unlock()
        node.scheduleBuffer(buffer) { [weak self] in
            guard let self else { return }
            self.lock.lock(); self.queuedFrames -= frames; self.lock.unlock()
        }
        if !started, Double(queued + frames) >= prebuffer * Double(rate) {
            started = true
            node.play()
        }
    }

    func stop() {
        node.stop()
        engine.stop()
        lock.lock(); queuedFrames = 0; lock.unlock()
        started = false
    }

    private func configure(channels: Int, rate: Int) {
        stop()
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: AVAudioChannelCount(channels)) else { return }
        self.format = format
        engine.disconnectNodeOutput(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
    }

    /// Plays alongside other apps and through the silent switch, like a video would.
    static func activateSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
        try? session.setActive(true)
    }
}

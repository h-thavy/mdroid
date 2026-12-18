import AVFoundation
import os

/// Plays the phone's audio: raw 48 kHz stereo s16le PCM from scrcpy-server.
///
/// Packets go into a small ring buffer that an AVAudioSourceNode drains on the
/// real-time audio thread. Latency is kept low: playback starts after ~40 ms is
/// buffered, and if the buffer grows past ~150 ms (network hiccup, clock drift)
/// the oldest samples are dropped back to the target.
final class AudioPlayer {
    static let sampleRate = 48_000.0
    private static let channels = 2
    private static let startFrames = 1_920      // 40 ms
    private static let maxFrames = 7_200        // 150 ms
    private static let targetFrames = 2_880     // 60 ms

    private let engine = AVAudioEngine()
    private var source: AVAudioSourceNode?
    private var lock = os_unfair_lock()
    private var ring: [Int16]
    private var readIndex = 0     // in samples
    private var count = 0         // in samples
    private var playing = false
    private var muted = false

    func setMuted(_ isMuted: Bool) {
        os_unfair_lock_lock(&lock)
        muted = isMuted
        os_unfair_lock_unlock(&lock)
    }

    init() {
        ring = [Int16](repeating: 0, count: Self.sampleRate.intValue * Self.channels) // 1 s capacity
    }

    func start() -> Bool {
        let format = AVAudioFormat(standardFormatWithSampleRate: Self.sampleRate, channels: AVAudioChannelCount(Self.channels))!
        let node = AVAudioSourceNode(format: format) { [unowned self] _, _, frameCount, abl in
            self.render(frames: Int(frameCount), into: UnsafeMutableAudioBufferListPointer(abl))
            return noErr
        }
        source = node
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        do {
            try engine.start()
            return true
        } catch {
            return false
        }
    }

    func stop() {
        engine.stop()
        if let source { engine.detach(source) }
        source = nil
    }

    /// Called on the network thread with interleaved little-endian Int16 samples.
    func enqueue(_ packet: Data) {
        let samples = packet.count / 2
        guard samples > 0 else { return }
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        let cap = ring.count
        packet.withUnsafeBytes { raw in
            let src = raw.bindMemory(to: Int16.self)
            var write = (readIndex + count) % cap
            for i in 0..<samples {
                ring[write] = Int16(littleEndian: src[i])
                write += 1
                if write == cap { write = 0 }
            }
        }
        count += samples
        if count > cap { // overflowed: keep the newest second
            readIndex = (readIndex + count - cap) % cap
            count = cap
        }
        let maxSamples = Self.maxFrames * Self.channels
        if count > maxSamples { // too much latency: skip ahead to the target
            let drop = count - Self.targetFrames * Self.channels
            readIndex = (readIndex + drop) % cap
            count -= drop
        }
        if !playing && count >= Self.startFrames * Self.channels { playing = true }
    }

    /// Real-time thread: deinterleave into the float output buffers.
    private func render(frames: Int, into buffers: UnsafeMutableAudioBufferListPointer) {
        guard buffers.count >= 2,
              let left = buffers[0].mData?.assumingMemoryBound(to: Float.self),
              let right = buffers[1].mData?.assumingMemoryBound(to: Float.self) else { return }
        os_unfair_lock_lock(&lock)
        let isMuted = muted
        let available = playing ? min(frames, count / Self.channels) : 0
        let cap = ring.count
        var r = readIndex
        for f in 0..<available {
            if isMuted {
                left[f] = 0
                right[f] = 0
            } else {
                left[f] = Float(ring[r]) / 32768
                right[f] = Float(ring[r + 1 == cap ? 0 : r + 1]) / 32768
            }
            r += 2
            if r >= cap { r -= cap }
        }
        readIndex = r
        count -= available * Self.channels
        if available < frames { playing = count >= Self.startFrames * Self.channels } // underrun: re-buffer
        os_unfair_lock_unlock(&lock)
        for f in available..<frames { left[f] = 0; right[f] = 0 }
    }
}

private extension Double {
    var intValue: Int { Int(self) }
}

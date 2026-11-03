import AVFoundation
import CoreMedia

/// Turns the H.264 Annex-B packets from scrcpy-server into CMSampleBuffers and hands
/// them to an AVSampleBufferDisplayLayer, which decodes them in hardware (VideoToolbox)
/// and shows each frame as soon as it is decoded.
final class VideoRenderer {
    let layer = AVSampleBufferDisplayLayer()
    private var format: CMVideoFormatDescription?
    private var sps = Data()
    private var pps = Data()
    /// After a failure we drop frames until the next key frame.
    private var waitingForKeyFrame = true
    /// Called (on the video thread) when the decoder needs a fresh key frame.
    var onNeedKeyFrame: (() -> Void)?

    init() {
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = CGColor(gray: 0, alpha: 1)
    }

    /// Config packets carry SPS + PPS.
    func handleConfig(_ packet: Data) {
        consumeParameterSets(in: packet)
    }

    func handleFrame(_ packet: Data, keyFrame: Bool) {
        let avcc = consumeParameterSets(in: packet)
        guard let format, !avcc.isEmpty else { return }
        if waitingForKeyFrame {
            guard keyFrame else { return }
            waitingForKeyFrame = false
        }

        let renderer = layer.sampleBufferRenderer
        if renderer.status == .failed {
            renderer.flush()
            waitingForKeyFrame = true
            onNeedKeyFrame?()
            return
        }

        // Back-pressure: if the decoder has fallen behind, drop the backlog and resume
        // from a fresh key frame instead of letting latency and memory grow.
        if !renderer.isReadyForMoreMediaData && !keyFrame {
            renderer.flush()
            waitingForKeyFrame = true
            onNeedKeyFrame?()
            return
        }

        guard let sample = makeSample(avcc, format: format, keyFrame: keyFrame) else { return }
        renderer.enqueue(sample)
    }

    /// Splits an Annex-B packet into NAL units. SPS/PPS update the format description;
    /// the rest is returned in AVCC form (4-byte big-endian length prefixes).
    @discardableResult
    private func consumeParameterSets(in packet: Data) -> Data {
        var avcc = Data(capacity: packet.count + 16)
        var newSPS: Data?, newPPS: Data?
        packet.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let bytes = raw.bindMemory(to: UInt8.self)
            for range in Self.nalUnits(bytes) {
                guard !range.isEmpty else { continue }
                let type = bytes[range.lowerBound] & 0x1F
                let nal = Data(bytes[range])
                switch type {
                case 7: newSPS = nal
                case 8: newPPS = nal
                case 9: break // access unit delimiter
                default:
                    avcc.be(UInt32(nal.count))
                    avcc.append(nal)
                }
            }
        }
        if let s = newSPS, s != sps { sps = s; format = nil }
        if let p = newPPS, p != pps { pps = p; format = nil }
        if format == nil, !sps.isEmpty, !pps.isEmpty {
            format = Self.makeFormat(sps: sps, pps: pps)
            waitingForKeyFrame = true
        }
        return avcc
    }

    private static func nalUnits(_ b: UnsafeBufferPointer<UInt8>) -> [Range<Int>] {
        var marks: [(codeStart: Int, payload: Int)] = []
        let n = b.count
        var i = 0
        while i + 2 < n {
            if b[i] == 0, b[i + 1] == 0, b[i + 2] == 1 {
                let codeStart = (i > 0 && b[i - 1] == 0) ? i - 1 : i
                marks.append((codeStart, i + 3))
                i += 3
            } else {
                i += 1
            }
        }
        return marks.enumerated().map { idx, m in
            let end = idx + 1 < marks.count ? marks[idx + 1].codeStart : n
            return m.payload..<max(m.payload, end)
        }
    }

    private static func makeFormat(sps: Data, pps: Data) -> CMVideoFormatDescription? {
        var fmt: CMVideoFormatDescription?
        let status = sps.withUnsafeBytes { s in
            pps.withUnsafeBytes { p in
                let ptrs = [s.bindMemory(to: UInt8.self).baseAddress!, p.bindMemory(to: UInt8.self).baseAddress!]
                let sizes = [sps.count, pps.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault, parameterSetCount: 2,
                    parameterSetPointers: ptrs, parameterSetSizes: sizes,
                    nalUnitHeaderLength: 4, formatDescriptionOut: &fmt)
            }
        }
        return status == noErr ? fmt : nil
    }

    private func makeSample(_ avcc: Data, format: CMVideoFormatDescription, keyFrame: Bool) -> CMSampleBuffer? {
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: avcc.count,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
            dataLength: avcc.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr,
            let block else { return nil }
        let copied = avcc.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: avcc.count)
        }
        guard copied == noErr else { return nil }

        var sample: CMSampleBuffer?
        var size = avcc.count
        guard CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
            sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil,
            sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample) == noErr,
            let sample else { return nil }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict,
                                 Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
            if !keyFrame {
                CFDictionarySetValue(dict,
                                     Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
                                     Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
            }
        }
        return sample
    }
}

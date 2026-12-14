import AVFoundation
import CoreMedia
import UIKit

/// Turns H.264 frames from the Mac into pixels on an AVSampleBufferDisplayLayer (hardware decode).
final class VideoSink {
    let layer = AVSampleBufferDisplayLayer()
    var onDimensions: ((CGSize) -> Void)?
    var onDecodeFailure: (() -> Void)?

    private var format: CMVideoFormatDescription?
    private var waitingForKeyframe = true

    init() {
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = UIColor.black.cgColor
    }

    /// Call on the client queue.
    func reset() {
        format = nil
        waitingForKeyframe = true
        layer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
    }

    func handleFormat(_ data: Data) {
        let bytes = [UInt8](data)
        var sets: [[UInt8]] = []
        var i = 0
        while i + 2 <= bytes.count {
            let length = Int(bytes[i]) << 8 | Int(bytes[i + 1])
            i += 2
            guard i + length <= bytes.count else { return }
            sets.append(Array(bytes[i..<i + length]))
            i += length
        }
        guard sets.count >= 2 else { return }

        let pointers = sets.map { set -> UnsafeMutablePointer<UInt8> in
            let p = UnsafeMutablePointer<UInt8>.allocate(capacity: set.count)
            p.initialize(from: set, count: set.count)
            return p
        }
        defer { pointers.forEach { $0.deallocate() } }

        var newFormat: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreateFromH264ParameterSets(
            allocator: kCFAllocatorDefault,
            parameterSetCount: sets.count,
            parameterSetPointers: pointers.map { UnsafePointer($0) },
            parameterSetSizes: sets.map(\.count),
            nalUnitHeaderLength: 4,
            formatDescriptionOut: &newFormat)
        guard status == noErr, let newFormat else { return }
        format = Self.tagged(newFormat)
        let dims = CMVideoFormatDescriptionGetDimensions(newFormat)
        onDimensions?(CGSize(width: Int(dims.width), height: Int(dims.height)))
    }

    /// Pins the colours: BT.709 primaries and matrix, video (limited) range, and the sRGB curve a computer
    /// screen really uses. Without this the decoder guesses from whatever the host's encoder wrote (often
    /// nothing, or the TV curve), and blacks come out grey: the "washed out" look.
    private static func tagged(_ format: CMVideoFormatDescription) -> CMVideoFormatDescription {
        var extensions = (CMFormatDescriptionGetExtensions(format) as? [CFString: Any]) ?? [:]
        extensions[kCMFormatDescriptionExtension_ColorPrimaries] = kCMFormatDescriptionColorPrimaries_ITU_R_709_2
        extensions[kCMFormatDescriptionExtension_YCbCrMatrix] = kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2
        extensions[kCMFormatDescriptionExtension_TransferFunction] = kCMFormatDescriptionTransferFunction_sRGB
        extensions[kCMFormatDescriptionExtension_FullRangeVideo] = false
        let dims = CMVideoFormatDescriptionGetDimensions(format)
        var out: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreate(allocator: kCFAllocatorDefault, codecType: kCMVideoCodecType_H264,
                                                    width: dims.width, height: dims.height,
                                                    extensions: extensions as CFDictionary, formatDescriptionOut: &out)
        return status == noErr ? (out ?? format) : format
    }

    func handleFrame(_ data: Data) {
        guard data.count > 9, let format else { return }
        let isKeyframe = data[data.startIndex] & 1 == 1
        if waitingForKeyframe && !isKeyframe { return }

        let renderer = layer.sampleBufferRenderer
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
            renderer.flush(removingDisplayedImage: false, completionHandler: nil)
            waitingForKeyframe = true
            onDecodeFailure?()
            return
        }

        guard let sample = makeSampleBuffer(Data(data.dropFirst(9)), format: format) else { return }
        renderer.enqueue(sample)
        if isKeyframe { waitingForKeyframe = false }
    }

    private func makeSampleBuffer(_ avcc: Data, format: CMVideoFormatDescription) -> CMSampleBuffer? {
        var block: CMBlockBuffer?
        let length = avcc.count
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: length,
                                                 blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
                                                 offsetToData: 0, dataLength: length, flags: 0,
                                                 blockBufferOut: &block) == noErr,
              let block else { return nil }
        let copied = avcc.withUnsafeBytes { raw -> OSStatus in
            CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: length)
        }
        guard copied == noErr else { return nil }

        var sample: CMSampleBuffer?
        var size = length
        guard CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
                                        sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil,
                                        sampleSizeEntryCount: 1, sampleSizeArray: &size,
                                        sampleBufferOut: &sample) == noErr,
              let sample else { return nil }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true), CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict,
                                 Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sample
    }
}

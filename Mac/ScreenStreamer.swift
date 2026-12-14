import Foundation
import ScreenCaptureKit
import VideoToolbox
import CoreMedia
import AppKit

enum StreamError: LocalizedError {
    case noDisplay
    case encoder(OSStatus)
    var errorDescription: String? {
        switch self {
        case .noDisplay: return "No display to share. Check Screen Recording permission."
        case .encoder(let s): return "Video encoder failed (\(s))."
        }
    }
}

/// Captures one display with ScreenCaptureKit and hands H.264 frames to the network.
final class ScreenStreamer: NSObject, SCStreamOutput, SCStreamDelegate {
    var onFormat: ((Data) -> Void)?
    var onFrame: ((Data) -> Void)?
    /// Return true to skip a captured frame before encoding (network is congested).
    var shouldDropFrame: (() -> Bool)?
    var onStopped: ((String) -> Void)?
    /// Adaptive quality moved (0.2…1 of the chosen quality's bitrate). Called on the capture queue.
    var onRateChange: ((Double) -> Void)?
    /// An AudioPacket payload (~10–20 ms of sound). Called on the audio queue.
    var onAudio: ((Data) -> Void)?
    private let audioQueue = DispatchQueue(label: "deskport.audio", qos: .userInteractive)
    private var audioScratch: [Int16] = []

    private var stream: SCStream?
    private var encoder: VideoEncoder?
    private let sampleQueue = DispatchQueue(label: "deskport.capture", qos: .userInteractive)
    // Capture queue only.
    private var rate = RateController(now: CACurrentMediaTime())
    private var baseBitrate = 0

    var isRunning: Bool { stream != nil }

    func start(displayID: CGDirectDisplayID, quality: StreamQuality, showsCursor: Bool = true, captureAudio: Bool = false) async throws {
        await stop()

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first else {
            throw StreamError.noDisplay
        }
        let size = Self.pixelSize(for: display, quality: quality)

        let config = SCStreamConfiguration()
        config.width = size.width
        config.height = size.height
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(quality.fps))
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.colorSpaceName = CGColorSpace.sRGB
        config.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        config.showsCursor = showsCursor
        config.queueDepth = 5
        config.capturesAudio = captureAudio
        config.sampleRate = 48_000
        config.channelCount = 2
        config.excludesCurrentProcessAudio = true

        // Start from where the network settled last time, if it was struggling.
        let level: Double = sampleQueue.sync {
            rate.restart(now: CACurrentMediaTime())
            baseBitrate = quality.bitrate
            return rate.level
        }
        let encoder = try VideoEncoder(width: size.width, height: size.height, fps: quality.fps,
                                       bitrate: Int(Double(quality.bitrate) * level))
        encoder.onFormat = { [weak self] in self?.onFormat?($0) }
        encoder.onFrame = { [weak self] in self?.onFrame?($0) }
        self.encoder = encoder

        let filter = SCContentFilter(display: display, excludingWindows: [])
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
        if captureAudio { try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue) }
        try await stream.startCapture()
        self.stream = stream
    }

    func stop() async {
        if let stream {
            self.stream = nil
            try? await stream.stopCapture()
        }
        encoder?.invalidate()
        encoder = nil
    }

    /// Display size in pixels, scaled so the longest edge fits the quality level (and H.264 limits).
    static func pixelSize(for display: SCDisplay, quality: StreamQuality) -> (width: Int, height: Int) {
        var scale = 1.0
        if let mode = CGDisplayCopyDisplayMode(display.displayID), mode.width > 0 {
            scale = Double(mode.pixelWidth) / Double(mode.width)
        }
        var w = Double(display.width) * scale
        var h = Double(display.height) * scale
        let fit = min(1.0, Double(quality.maxDimension) / max(w, h), 2160.0 / min(w, h))
        w *= fit; h *= fit
        // H.264 wants even dimensions.
        return (Int(w) & ~1, Int(h) & ~1)
    }

    // MARK: SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        if type == .audio { return handleAudio(sampleBuffer) }
        guard type == .screen, sampleBuffer.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let rawStatus = attachments.first?[.status] as? Int,
              SCFrameStatus(rawValue: rawStatus) == .complete,
              let pixelBuffer = sampleBuffer.imageBuffer else { return }
        let drop = shouldDropFrame?() == true
        if let level = rate.frame(dropped: drop, now: CACurrentMediaTime()) {
            encoder?.setBitrate(Int(Double(baseBitrate) * level))
            onRateChange?(level)
        }
        if drop { return }
        encoder?.encode(pixelBuffer, pts: sampleBuffer.presentationTimeStamp)
    }

    /// Audio queue. ScreenCaptureKit hands over Float32 (usually non-interleaved); the wire wants Int16 interleaved.
    private func handleAudio(_ sampleBuffer: CMSampleBuffer) {
        guard sampleBuffer.isValid, let onAudio,
              let description = sampleBuffer.formatDescription?.audioStreamBasicDescription,
              description.mFormatID == kAudioFormatLinearPCM,
              description.mFormatFlags & kAudioFormatFlagIsFloat != 0, description.mBitsPerChannel == 32 else { return }
        let frames = CMSampleBufferGetNumSamples(sampleBuffer)
        let channels = Int(description.mChannelsPerFrame)
        guard frames > 0, channels > 0 else { return }
        let interleaved = description.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0
        try? sampleBuffer.withAudioBufferList { list, _ in
            let outChannels = min(channels, 2)
            if audioScratch.count < frames * outChannels { audioScratch = [Int16](repeating: 0, count: frames * outChannels) }
            func sample(_ f: Float) -> Int16 { Int16(max(-32768, min(32767, f * 32767))) }
            for c in 0..<outChannels {
                if interleaved {
                    guard let data = list.first?.mData?.assumingMemoryBound(to: Float.self) else { return }
                    for i in 0..<frames { audioScratch[i * outChannels + c] = sample(data[i * channels + c]) }
                } else {
                    guard c < list.count, let data = list[c].mData?.assumingMemoryBound(to: Float.self) else { return }
                    for i in 0..<frames { audioScratch[i * outChannels + c] = sample(data[i]) }
                }
            }
            let packet = audioScratch.withUnsafeBufferPointer {
                AudioPacket.encode(channels: outChannels, sampleRate: Int(description.mSampleRate),
                                   samples: UnsafeBufferPointer(rebasing: $0[0..<(frames * outChannels)]))
            }
            onAudio(packet)
        }
    }

    // MARK: SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        self.stream = nil
        onStopped?(error.localizedDescription)
    }
}

/// Hardware H.264 encoder tuned for low latency.
final class VideoEncoder {
    var onFormat: ((Data) -> Void)?
    var onFrame: ((Data) -> Void)?

    private var session: VTCompressionSession?
    private var lastFormat: Data?

    init(width: Int, height: Int, fps: Int, bitrate: Int) throws {
        var session: VTCompressionSession?
        let lowLatency = [kVTVideoEncoderSpecification_EnableLowLatencyRateControl: true] as CFDictionary
        var status = VTCompressionSessionCreate(allocator: nil, width: Int32(width), height: Int32(height),
                                                codecType: kCMVideoCodecType_H264, encoderSpecification: lowLatency,
                                                imageBufferAttributes: nil, compressedDataAllocator: nil,
                                                outputCallback: nil, refcon: nil, compressionSessionOut: &session)
        if status != noErr {
            // Fall back to the regular hardware encoder.
            status = VTCompressionSessionCreate(allocator: nil, width: Int32(width), height: Int32(height),
                                                codecType: kCMVideoCodecType_H264, encoderSpecification: nil,
                                                imageBufferAttributes: nil, compressedDataAllocator: nil,
                                                outputCallback: nil, refcon: nil, compressionSessionOut: &session)
        }
        guard status == noErr, let session else { throw StreamError.encoder(status) }

        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_ConstrainedHigh_AutoLevel)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: bitrate as CFNumber)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: fps as CFNumber)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: 10 as CFNumber)
        // Say which colours these are (BT.709, video range), so the phone doesn't have to guess.
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ColorPrimaries, value: kCVImageBufferColorPrimaries_ITU_R_709_2)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_TransferFunction, value: kCVImageBufferTransferFunction_ITU_R_709_2)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_YCbCrMatrix, value: kCVImageBufferYCbCrMatrix_ITU_R_709_2)
        VTCompressionSessionPrepareToEncodeFrames(session)
        self.session = session
    }

    func setBitrate(_ bitrate: Int) {
        guard let session else { return }
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: bitrate as CFNumber)
    }

    func invalidate() {
        if let session { VTCompressionSessionInvalidate(session) }
        session = nil
    }

    func encode(_ pixelBuffer: CVPixelBuffer, pts: CMTime) {
        guard let session else { return }
        VTCompressionSessionEncodeFrame(session, imageBuffer: pixelBuffer, presentationTimeStamp: pts,
                                        duration: .invalid, frameProperties: nil, infoFlagsOut: nil) { [weak self] status, _, sample in
            guard status == noErr, let sample, let self else { return }
            self.emit(sample)
        }
    }

    private func emit(_ sample: CMSampleBuffer) {
        var isKeyframe = true
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]],
           let first = attachments.first {
            isKeyframe = !((first[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false)
        }

        if isKeyframe, let format = sample.formatDescription, let sets = Self.parameterSets(format), sets != lastFormat {
            lastFormat = sets
            onFormat?(sets)
        }

        guard let block = sample.dataBuffer else { return }
        let length = CMBlockBufferGetDataLength(block)
        var payload = Data(count: 9 + length)
        let micros = Int64(CMTimeGetSeconds(sample.presentationTimeStamp) * 1_000_000)
        payload.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            base.storeBytes(of: UInt8(isKeyframe ? 1 : 0), as: UInt8.self)
            withUnsafeBytes(of: micros.bigEndian) { (base + 1).copyMemory(from: $0.baseAddress!, byteCount: 8) }
            _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: base + 9)
        }
        onFrame?(payload)
    }

    /// SPS/PPS as a list of [UInt16 big-endian length][bytes].
    static func parameterSets(_ format: CMFormatDescription) -> Data? {
        var count = 0
        guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: 0, parameterSetPointerOut: nil,
                                                                 parameterSetSizeOut: nil, parameterSetCountOut: &count,
                                                                 nalUnitHeaderLengthOut: nil) == noErr else { return nil }
        var out = Data()
        for index in 0..<count {
            var pointer: UnsafePointer<UInt8>?
            var size = 0
            guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: index, parameterSetPointerOut: &pointer,
                                                                     parameterSetSizeOut: &size, parameterSetCountOut: nil,
                                                                     nalUnitHeaderLengthOut: nil) == noErr,
                  let pointer else { return nil }
            out.append(UInt8(size >> 8)); out.append(UInt8(size & 0xFF))
            out.append(pointer, count: size)
        }
        return out
    }
}

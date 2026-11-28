import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

enum EncoderError: LocalizedError {
    case createFailed(OSStatus)

    var errorDescription: String? {
        switch self {
        case .createFailed(let status): return "Falha ao criar o encoder de vídeo (\(status))"
        }
    }
}

/// Hardware H.264/HEVC encoder tuned for latency: no B-frames, no lookahead,
/// low-latency rate control, one frame in -> one frame out.
/// `encode` and `forceKeyframe` must be called from a single queue.
final class VideoEncoder {
    private var session: VTCompressionSession?
    private let codec: Codec
    let width: Int
    let height: Int
    private let fps: Int
    private let capFrameSize: Bool
    private var forceKey = true
    /// True when VideoToolbox accepted low-latency rate control. Without it the
    /// encoder pipelines frames internally, which costs about one frame of latency.
    private(set) var isLowLatency = false
    private static let startCode: [UInt8] = [0, 0, 0, 1]

    /// (Annex-B access unit, isKeyframe, ptsMicros, encodeMicros). Called on a VideoToolbox thread.
    var onEncoded: ((Data, Bool, UInt64, UInt32) -> Void)?

    init(width: Int, height: Int, codec: Codec, fps: Int, bitrate: Int, capFrameSize: Bool = true) throws {
        self.codec = codec
        self.width = width
        self.height = height
        self.fps = max(fps, 1)
        self.capFrameSize = capFrameSize
        let codecType = codec == .hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264

        let lowLatencySpec: [CFString: Any] = [
            kVTVideoEncoderSpecification_EnableLowLatencyRateControl: true,
            kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: true,
        ]
        let fallbackSpec: [CFString: Any] = [
            kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: true
        ]

        var created: VTCompressionSession?
        var status: OSStatus = -1
        for spec in [lowLatencySpec, fallbackSpec] {
            status = VTCompressionSessionCreate(
                allocator: nil,
                width: Int32(width),
                height: Int32(height),
                codecType: codecType,
                encoderSpecification: spec as CFDictionary,
                imageBufferAttributes: nil,
                compressedDataAllocator: nil,
                outputCallback: nil,
                refcon: nil,
                compressionSessionOut: &created
            )
            if status == noErr, created != nil {
                isLowLatency = spec[kVTVideoEncoderSpecification_EnableLowLatencyRateControl] != nil
                break
            }
        }
        guard status == noErr, let session = created else { throw EncoderError.createFailed(status) }
        self.session = session

        // Unsupported properties just return an error, which is fine to ignore.
        func set(_ key: CFString, _ value: Any) {
            VTSessionSetProperty(session, key: key, value: value as CFTypeRef)
        }
        set(kVTCompressionPropertyKey_RealTime, true)
        set(kVTCompressionPropertyKey_AllowFrameReordering, false)
        set(kVTCompressionPropertyKey_ProfileLevel,
            codec == .hevc ? kVTProfileLevel_HEVC_Main_AutoLevel : kVTProfileLevel_H264_High_AutoLevel)
        set(kVTCompressionPropertyKey_ExpectedFrameRate, fps)
        // Keyframes are huge latency spikes: only send them when asked.
        set(kVTCompressionPropertyKey_MaxKeyFrameInterval, 100_000)
        set(kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, 0)
        set(kVTCompressionPropertyKey_MaxFrameDelayCount, 0)
        set(kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, true)
        // Speed over battery: the power-saving mode stretches each frame's encode.
        set(kVTCompressionPropertyKey_MaximizePowerEfficiency, false)
        setBitrate(bitrate)
        VTCompressionSessionPrepareToEncodeFrames(session)
    }

    /// A single frame may be at most this many times the average frame size.
    /// A big frame costs latency twice: it takes longer to encode and, worse,
    /// longer to cross the link (500 KB is ~40 ms on a 100 Mbps Wi-Fi). Capping
    /// it softens keyframes and scene changes; the still-screen refinement
    /// pass in StreamSession restores the sharpness right after.
    static let maxFrameMultiple = 4

    /// Changes the target bitrate on the fly (adaptive bitrate) and the
    /// per-frame cap that follows it.
    func setBitrate(_ bitrate: Int) {
        guard let session else { return }
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: bitrate as CFNumber)
        guard capFrameSize else { return }

        let bytesPerSecond = Double(bitrate) / 8
        let frameSeconds = 1 / Double(fps)
        let maxFrameBytes = bytesPerSecond * frameSeconds * Double(Self.maxFrameMultiple)
        // Pairs of (bytes, seconds): per-frame cap, plus 1.5x the average over one second.
        let limits = [maxFrameBytes, frameSeconds, bytesPerSecond * 1.5, 1.0] as CFArray
        // Not every encoder accepts limits in low-latency mode; then it is ignored.
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_DataRateLimits, value: limits)
    }

    func setExpectedFrameRate(_ fps: Int) {
        guard let session else { return }
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: fps as CFNumber)
    }

    func forceKeyframe() {
        forceKey = true
    }

    func encode(_ pixelBuffer: CVPixelBuffer) {
        guard let session else { return }
        let start = DispatchTime.now().uptimeNanoseconds
        let pts = CMClockGetTime(CMClockGetHostTimeClock())

        var frameProperties: CFDictionary?
        if forceKey {
            forceKey = false
            frameProperties = [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary
        }

        VTCompressionSessionEncodeFrame(
            session,
            imageBuffer: pixelBuffer,
            presentationTimeStamp: pts,
            duration: .invalid,
            frameProperties: frameProperties,
            infoFlagsOut: nil
        ) { [weak self] status, _, sampleBuffer in
            guard let self, status == noErr, let sampleBuffer else { return }
            let elapsed = (DispatchTime.now().uptimeNanoseconds - start) / 1000
            self.emit(sampleBuffer, encodeMicros: UInt32(min(elapsed, UInt64(UInt32.max))))
        }
    }

    func invalidate() {
        guard let session else { return }
        self.session = nil
        VTCompressionSessionInvalidate(session)
    }

    // MARK: - AVCC/HVCC -> Annex-B

    private func emit(_ sampleBuffer: CMSampleBuffer, encodeMicros: UInt32) {
        guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }

        var isKey = true
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
            as? [[CFString: Any]],
            let notSync = attachments.first?[kCMSampleAttachmentKey_NotSync] as? Bool {
            isKey = !notSync
        }

        let length = CMBlockBufferGetDataLength(blockBuffer)
        var raw = [UInt8](repeating: 0, count: length)
        guard CMBlockBufferCopyDataBytes(blockBuffer, atOffset: 0, dataLength: length, destination: &raw) == noErr
        else { return }

        var out = Data(capacity: length + 128)
        if isKey, let format = CMSampleBufferGetFormatDescription(sampleBuffer) {
            appendParameterSets(of: format, to: &out)
        }

        // Replace each 4-byte big-endian NAL length with a start code.
        var offset = 0
        while offset + 4 <= length {
            let nalLength = Int(raw[offset]) << 24 | Int(raw[offset + 1]) << 16
                | Int(raw[offset + 2]) << 8 | Int(raw[offset + 3])
            offset += 4
            guard nalLength > 0, offset + nalLength <= length else { break }
            out.append(contentsOf: Self.startCode)
            raw.withUnsafeBufferPointer { buffer in
                out.append(buffer.baseAddress! + offset, count: nalLength)
            }
            offset += nalLength
        }

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let ptsMicros = UInt64(max(0, CMTimeGetSeconds(pts)) * 1_000_000)
        onEncoded?(out, isKey, ptsMicros, encodeMicros)
    }

    private func appendParameterSets(of format: CMFormatDescription, to out: inout Data) {
        var count = 0
        var index = 0
        repeat {
            var pointer: UnsafePointer<UInt8>?
            var size = 0
            let status: OSStatus
            if codec == .hevc {
                status = CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                    format, parameterSetIndex: index, parameterSetPointerOut: &pointer,
                    parameterSetSizeOut: &size, parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil)
            } else {
                status = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                    format, parameterSetIndex: index, parameterSetPointerOut: &pointer,
                    parameterSetSizeOut: &size, parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil)
            }
            guard status == noErr, let pointer else { return }
            out.append(contentsOf: Self.startCode)
            out.append(pointer, count: size)
            index += 1
        } while index < count
    }
}

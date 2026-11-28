import AVFoundation
import Photos
import VideoToolbox

/// HEVC (H.264 fallback) 1080x1920 writer for the rendered stream, plus optional mic AAC.
final class RecordingWriter: @unchecked Sendable {
    let url: URL
    let codec: AVVideoCodecType
    private let writer: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private var audioInput: AVAssetWriterInput?
    private let lock = NSLock()
    private var startTime: CMTime?
    private var lastVideoTime: CMTime = .invalid
    private var finished = false
    private let frameDuration: CMTime
    private(set) var framesWritten = 0

    /// `hdr`: input buffers are 10-bit HLG; writes HEVC Main10 tagged BT.2020/HLG (shows as HDR in Photos).
    init(url: URL, fps: Int, hdr: Bool, withAudio: Bool, metadata: [AVMetadataItem]) throws {
        self.url = url
        try? FileManager.default.removeItem(at: url)
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        writer.metadata = metadata
        frameDuration = CMTime(value: 1, timescale: CMTimeScale(fps))

        let size = Renderer.outputSize
        // HDR (10-bit) gets 25% more bits.
        let bitrate = 20_000_000 * max(fps, 30) / 30 * (hdr ? 5 : 4) / 4
        func settings(_ codec: AVVideoCodecType) -> [String: Any] {
            var props: [String: Any] = [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoMaxKeyFrameIntervalKey: fps,
                AVVideoAllowFrameReorderingKey: false,
            ]
            if hdr {
                props[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main10_AutoLevel as String
            } else {
                props[AVVideoProfileLevelKey] = codec == .hevc
                    ? kVTProfileLevel_HEVC_Main_AutoLevel as String
                    : AVVideoProfileLevelH264HighAutoLevel
            }
            let color: [String: Any] = hdr ? [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020,
            ] : [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ]
            return [
                AVVideoCodecKey: codec,
                AVVideoWidthKey: Int(size.width),
                AVVideoHeightKey: Int(size.height),
                AVVideoCompressionPropertiesKey: props,
                AVVideoColorPropertiesKey: color,
            ]
        }
        let hevc = settings(.hevc)
        if writer.canApply(outputSettings: hevc, forMediaType: .video) {
            codec = .hevc
            videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: hevc)
        } else if !hdr {
            codec = .h264
            videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: settings(.h264))
        } else {
            throw AVError(.encoderNotFound)  // 10-bit HDR needs HEVC
        }
        videoInput.expectsMediaDataInRealTime = true
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: videoInput, sourcePixelBufferAttributes: nil)
        guard writer.canAdd(videoInput) else { throw AVError(.unknown) }
        writer.add(videoInput)

        if withAudio {
            let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 128_000,
            ])
            audio.expectsMediaDataInRealTime = true
            if writer.canAdd(audio) {
                writer.add(audio)
                audioInput = audio
            }
        }
    }

    var isStarted: Bool { lock.lock(); defer { lock.unlock() }; return startTime != nil }

    /// Timeline zero. Frames before this are dropped.
    func start(at time: CMTime) {
        lock.lock(); defer { lock.unlock() }
        guard startTime == nil, writer.startWriting() else { return }
        writer.startSession(atSourceTime: time)
        startTime = time
    }

    func appendVideo(_ pb: CVPixelBuffer, at time: CMTime) {
        lock.lock(); defer { lock.unlock() }
        guard let start = startTime, !finished, time >= start else { return }
        if lastVideoTime.isValid, time <= lastVideoTime { return }
        guard videoInput.isReadyForMoreMediaData else { return }
        if adaptor.append(pb, withPresentationTime: time) {
            lastVideoTime = time
            framesWritten += 1
        }
    }

    func appendAudio(_ sb: CMSampleBuffer) {
        lock.lock(); defer { lock.unlock() }
        guard let start = startTime, !finished, let input = audioInput else { return }
        guard CMSampleBufferGetPresentationTimeStamp(sb) >= start, input.isReadyForMoreMediaData else { return }
        input.append(sb)
    }

    func finish() async throws -> URL {
        let (started, end): (Bool, CMTime?) = lock.withLock {
            finished = true
            return (startTime != nil, lastVideoTime.isValid ? CMTimeAdd(lastVideoTime, frameDuration) : nil)
        }
        guard started, let end else {
            writer.cancelWriting()
            throw AVError(.noDataCaptured)
        }
        videoInput.markAsFinished()
        audioInput?.markAsFinished()
        writer.endSession(atSourceTime: end)
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? AVError(.unknown) }
        return url
    }

    func cancel() {
        lock.lock(); finished = true; lock.unlock()
        writer.cancelWriting()
        try? FileManager.default.removeItem(at: url)
    }

    static func metadata(description: String) -> [AVMetadataItem] {
        let desc = AVMutableMetadataItem()
        desc.identifier = .quickTimeMetadataDescription
        desc.value = description as NSString
        let comment = AVMutableMetadataItem()
        comment.identifier = .quickTimeMetadataComment
        comment.value = description as NSString
        let software = AVMutableMetadataItem()
        software.identifier = .quickTimeMetadataSoftware
        software.value = "Gimbless" as NSString
        return [desc, comment, software]
    }
}

enum PhotoSaver {
    enum SaveError: Error { case denied }

    static func save(_ url: URL, filename: String) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw SaveError.denied }
        try await PHPhotoLibrary.shared().performChanges {
            let req = PHAssetCreationRequest.forAsset()
            let opts = PHAssetResourceCreationOptions()
            opts.originalFilename = filename
            opts.shouldMoveFile = true
            req.addResource(with: .video, fileURL: url, options: opts)
        }
    }
}

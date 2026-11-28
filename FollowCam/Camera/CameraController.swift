import AVFoundation
import CoreImage

/// Owns the AVCaptureSession: front camera at the best format, portrait, unmirrored buffers.
/// Configuration runs on `sessionQueue`, frames arrive on `videoQueue`.
final class CameraController: NSObject, @unchecked Sendable {
    struct FormatInfo: Equatable {
        var width: Int
        var height: Int
        var fps: Int
        var supports60: Bool
        var hdr: Bool
    }

    enum CameraError: Error { case noCamera, cannotAddInput, cannotAddOutput }

    let session = AVCaptureSession()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()
    private var videoInput: AVCaptureDeviceInput?
    private var audioInput: AVCaptureDeviceInput?
    private(set) var device: AVCaptureDevice?

    let sessionQueue = DispatchQueue(label: "followcam.session")
    let videoQueue = DispatchQueue(label: "followcam.video", qos: .userInteractive)
    private let audioQueue = DispatchQueue(label: "followcam.audio", qos: .userInitiated)

    /// Called on `videoQueue` with each frame and the orientation that makes it upright.
    var onVideo: ((CMSampleBuffer, CGImagePropertyOrientation) -> Void)?
    var onAudio: ((CMSampleBuffer) -> Void)?
    /// Runtime errors and interruptions, for the UI.
    var onEvent: ((String) -> Void)?
    private var observers: [NSObjectProtocol] = []

    private var uprightOrientation: CGImagePropertyOrientation = .up

    static var isAvailable: Bool { frontCamera() != nil }

    private static func frontCamera() -> AVCaptureDevice? {
        AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
    }

    var synchronizationClock: CMClock {
        session.synchronizationClock ?? CMClockGetHostTimeClock()
    }

    // MARK: configuration (call on sessionQueue)

    func configure(fps: Int, hdr: Bool, autoLowLight: Bool) throws -> FormatInfo {
        guard let device = Self.frontCamera() else { throw CameraError.noCamera }
        self.device = device

        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .inputPriority
        // We run our own AVAudioSession (song playback + optional mic).
        session.automaticallyConfiguresApplicationAudioSession = false
        // We pick the color space ourselves (HLG for HDR, sRGB otherwise).
        session.automaticallyConfiguresCaptureDeviceForWideColor = false

        // The mic input may already be there, so track the camera input explicitly.
        if videoInput == nil {
            let input = try AVCaptureDeviceInput(device: device)
            guard session.canAddInput(input) else { throw CameraError.cannotAddInput }
            session.addInput(input)
            videoInput = input
        }
        observeSession()
        if !session.outputs.contains(videoOutput) {
            guard session.canAddOutput(videoOutput) else { throw CameraError.cannotAddOutput }
            session.addOutput(videoOutput)
            videoOutput.alwaysDiscardsLateVideoFrames = true
            videoOutput.setSampleBufferDelegate(self, queue: videoQueue)
        }

        let info = try applyFormat(device: device, fps: fps, hdr: hdr, autoLowLight: autoLowLight)

        if let conn = videoOutput.connection(with: .video) {
            if conn.isVideoRotationAngleSupported(90) {
                conn.videoRotationAngle = 90
                uprightOrientation = .up
            } else {
                uprightOrientation = .right
            }
            if conn.isVideoMirroringSupported {
                conn.automaticallyAdjustsVideoMirroring = false
                conn.isVideoMirrored = false
            }
            if conn.isVideoStabilizationSupported {
                conn.preferredVideoStabilizationMode = .off
            }
        }
        return info
    }

    private func applyFormat(device: AVCaptureDevice, fps: Int, hdr: Bool, autoLowLight: Bool) throws -> FormatInfo {
        let chosen = Self.bestFormat(device: device, fps: fps, hdr: hdr) ?? Self.bestFormat(device: device, fps: 30, hdr: hdr)
        guard let format = chosen else { throw CameraError.noCamera }
        let maxRate = format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 30
        let actualFps = maxRate + 0.01 >= Double(fps) ? fps : 30
        let supports60 = Self.bestFormat(device: device, fps: 60, hdr: hdr) != nil
        let isHLG = Self.isHLG(format)

        try device.lockForConfiguration()
        device.activeFormat = format
        if isHLG {
            device.activeColorSpace = .HLG_BT2020
        } else if format.supportedColorSpaces.contains(.sRGB) {
            device.activeColorSpace = .sRGB
        }
        if format.isVideoHDRSupported {
            // Smart HDR video on 8-bit formats that offer it.
            device.automaticallyAdjustsVideoHDREnabled = true
        }
        device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: CMTimeScale(actualFps))
        // Like the Camera app's Auto FPS: in low light the camera may stretch exposures and
        // slow down (60 -> 30, 30 -> 24) for a brighter, cleaner picture. Timestamps stay exact.
        let slowest = autoLowLight ? (actualFps >= 60 ? 30 : 24) : actualFps
        device.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: CMTimeScale(slowest))
        if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
        if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
        if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { device.whiteBalanceMode = .continuousAutoWhiteBalance }
        device.unlockForConfiguration()

        let sub = CMFormatDescriptionGetMediaSubType(format.formatDescription)
        videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: sub]

        let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        NSLog("[FollowCam] using %dx%d @%d %@", dims.width, dims.height, actualFps, isHLG ? "10-bit HLG HDR" : "8-bit SDR")
        return FormatInfo(width: Int(dims.width), height: Int(dims.height), fps: actualFps, supports60: supports60, hdr: isHLG)
    }

    static func isHLG(_ f: AVCaptureDevice.Format) -> Bool {
        CMFormatDescriptionGetMediaSubType(f.formatDescription) == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            && f.supportedColorSpaces.contains(.HLG_BT2020)
    }

    /// HDR: the 10-bit HLG format the Camera app records HDR video with (4K preferred).
    /// SDR (or no HLG format at this rate): 4K if available, else the largest 8-bit 4:2:0
    /// format, preferring ones with Smart HDR video.
    static func bestFormat(device: AVCaptureDevice, fps: Int, hdr: Bool) -> AVCaptureDevice.Format? {
        func supports(_ f: AVCaptureDevice.Format) -> Bool {
            f.videoSupportedFrameRateRanges.contains { $0.maxFrameRate + 0.01 >= Double(fps) }
        }
        func dims(_ f: AVCaptureDevice.Format) -> CMVideoDimensions { CMVideoFormatDescriptionGetDimensions(f.formatDescription) }
        if hdr {
            let hlg = device.formats.filter { isHLG($0) && supports($0) }
            if let best = hlg.max(by: { a, b in
                let da = dims(a), db = dims(b)
                let ka = (da.width == 3840 && da.height == 2160 ? 1 : 0, Int(da.width) * Int(da.height))
                let kb = (db.width == 3840 && db.height == 2160 ? 1 : 0, Int(db.width) * Int(db.height))
                return ka < kb
            }) {
                return best
            }
        }
        let ok = device.formats.filter { f in
            let sub = CMFormatDescriptionGetMediaSubType(f.formatDescription)
            guard sub == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
                    || sub == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange else { return false }
            return supports(f)
        }
        func pixels(_ f: AVCaptureDevice.Format) -> Int {
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            return Int(d.width) * Int(d.height)
        }
        func rank(_ f: AVCaptureDevice.Format) -> (Int, Int, Int, Int) {
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            let is4K = (d.width == 3840 && d.height == 2160) ? 1 : 0
            let full = CMFormatDescriptionGetMediaSubType(f.formatDescription) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange ? 1 : 0
            return (is4K, pixels(f), f.isVideoHDRSupported ? 1 : 0, full)
        }
        return ok.max { rank($0) < rank($1) }
    }

    func setFormat(fps: Int, hdr: Bool, autoLowLight: Bool) throws -> FormatInfo {
        guard let device else { throw CameraError.noCamera }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        return try applyFormat(device: device, fps: fps, hdr: hdr, autoLowLight: autoLowLight)
    }

    func setMicEnabled(_ on: Bool) {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        if on, audioInput == nil, let mic = AVCaptureDevice.default(for: .audio),
           let input = try? AVCaptureDeviceInput(device: mic), session.canAddInput(input) {
            session.addInput(input)
            audioInput = input
            if !session.outputs.contains(audioOutput), session.canAddOutput(audioOutput) {
                session.addOutput(audioOutput)
                audioOutput.setSampleBufferDelegate(self, queue: audioQueue)
            }
        } else if !on {
            if let input = audioInput { session.removeInput(input) }
            audioInput = nil
            if session.outputs.contains(audioOutput) { session.removeOutput(audioOutput) }
        }
    }

    var micActive: Bool { audioInput != nil }

    func lockExposure(_ lock: Bool) {
        guard let device, (try? device.lockForConfiguration()) != nil else { return }
        if lock {
            if device.isExposureModeSupported(.locked) { device.exposureMode = .locked }
            if device.isWhiteBalanceModeSupported(.locked) { device.whiteBalanceMode = .locked }
        } else {
            if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
            if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { device.whiteBalanceMode = .continuousAutoWhiteBalance }
        }
        device.unlockForConfiguration()
    }

    private func observeSession() {
        guard observers.isEmpty else { return }
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil) { [weak self] n in
            let err = n.userInfo?[AVCaptureSessionErrorKey] as? AVError
            NSLog("[FollowCam] capture runtime error: %@", String(describing: err))
            self?.onEvent?("Camera error: \(err?.localizedDescription ?? "unknown")")
            // Media services reset: try to bring the session back.
            if err?.code == .mediaServicesWereReset, let self {
                self.sessionQueue.async { self.session.startRunning() }
            }
        })
        observers.append(nc.addObserver(forName: AVCaptureSession.wasInterruptedNotification, object: session, queue: nil) { [weak self] n in
            let raw = n.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int ?? -1
            NSLog("[FollowCam] capture interrupted, reason %d", raw)
            self?.onEvent?("Camera interrupted (reason \(raw))")
        })
        observers.append(nc.addObserver(forName: AVCaptureSession.interruptionEndedNotification, object: session, queue: nil) { _ in
            NSLog("[FollowCam] capture interruption ended")
        })
    }

    func start() { if !session.isRunning { session.startRunning() } }
    func stop() { if session.isRunning { session.stopRunning() } }
}

extension CameraController: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output === videoOutput {
            onVideo?(sampleBuffer, uprightOrientation)
        } else {
            onAudio?(sampleBuffer)
        }
    }
}

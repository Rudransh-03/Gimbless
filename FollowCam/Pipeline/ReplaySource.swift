import AVFoundation
import CoreImage

/// Debug replay: feeds a recorded full-frame video through the same pipeline in real time,
/// so tracking can be tuned without a live camera (works in the simulator too).
final class ReplaySource {
    private let queue = DispatchQueue(label: "followcam.replay", qos: .userInteractive)
    private let lock = NSLock()
    private var cancelled = false

    var onFrame: ((CVPixelBuffer, CMTime, CGImagePropertyOrientation) -> Void)?
    var onEnd: (() -> Void)?

    func start(url: URL, loop: Bool = true) {
        lock.lock(); cancelled = false; lock.unlock()
        queue.async { [weak self] in self?.run(url: url, loop: loop) }
    }

    func stop() {
        lock.lock(); cancelled = true; lock.unlock()
    }

    private var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }

    private func run(url: URL, loop: Bool) {
        let asset = AVURLAsset(url: url)
        var offset = 0.0
        repeat {
            guard let duration = playOnce(asset: asset, timeOffset: offset) else { break }
            offset += duration + 0.5
        } while loop && !isCancelled
        onEnd?()
    }

    /// Returns the clip duration, or nil if it could not be read.
    private func playOnce(asset: AVURLAsset, timeOffset: Double) -> Double? {
        final class Loaded { var track: AVAssetTrack?; var transform = CGAffineTransform.identity }
        let loaded = Loaded()
        let sem = DispatchSemaphore(value: 0)
        Task {
            loaded.track = try? await asset.loadTracks(withMediaType: .video).first
            if let t = loaded.track { loaded.transform = (try? await t.load(.preferredTransform)) ?? .identity }
            sem.signal()
        }
        sem.wait()
        let transform = loaded.transform
        guard let track = loaded.track, let reader = try? AVAssetReader(asset: asset) else { return nil }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { return nil }

        let orientation = Self.orientation(for: transform)
        let wallStart = CACurrentMediaTime()
        var firstPTS: Double?
        var lastPTS = 0.0
        while !isCancelled, let sample = output.copyNextSampleBuffer() {
            guard let pb = CMSampleBufferGetImageBuffer(sample) else { continue }
            let pts = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            if firstPTS == nil { firstPTS = pts }
            let rel = pts - (firstPTS ?? 0)
            lastPTS = rel
            let wait = rel - (CACurrentMediaTime() - wallStart)
            if wait > 0 { Thread.sleep(forTimeInterval: wait) }
            let t = CMTime(seconds: rel + timeOffset, preferredTimescale: 600)
            onFrame?(pb, t, orientation)
        }
        reader.cancelReading()
        return lastPTS
    }

    static func orientation(for t: CGAffineTransform) -> CGImagePropertyOrientation {
        let angle = atan2(t.b, t.a) * 180 / .pi
        switch Int(angle.rounded()) {
        case 90: return .right
        case -90: return .left
        case 180, -180: return .down
        default: return .up
        }
    }
}

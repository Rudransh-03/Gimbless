import AVFoundation
import CoreImage
import Foundation

/// Snapshot for the debug overlay.
struct DebugInfo {
    var sourceSize: CGSize = .zero
    var window: CropWindow?
    var face: CGRect?
    var hands: [CGPoint] = []
    var body: [CGPoint] = []
    var energy: Double = 0
    var energySource: MotionEnergy.Source = .none
    var visionHz: Double = 0
    var visionMs: Double = 0
    var renderFps: Double = 0
    var zoomCap: Double = 1
    /// Set when the crop has been stuck against an edge of the camera view for a while.
    var edgeHint: String?
    var thumbnail: CGImage?
}

/// Per-frame work, shared by the live camera and the replay path:
/// downscale -> Vision (async) -> energy -> CropSolver -> render -> preview + writer.
/// All methods run on the caller's (capture or replay) serial queue unless noted.
final class FramePipeline: @unchecked Sendable {
    let renderer: Renderer
    let preview = FrameBox()
    private let tracker = VisionTracker()

    private let stateLock = NSLock()
    private var latest: TrackingResult?
    private var latestConsumed = true
    private var settings = SettingsStore.snapshot()
    private var visionHzLimit = 30.0
    private var beats: [Beat] = []

    private var solver: CropSolver?
    private var energy = MotionEnergy()
    private var lastVisionSubmit = -Double.infinity
    private var visionTimes: [Double] = []
    private var visionMs = 0.0
    private var frameTimes: [Double] = []
    private var lastDebug = -Double.infinity
    private var lastThumb = -Double.infinity
    private var lastSmall: CVPixelBuffer?   // guarded by stateLock

    /// Waits for GPU renders and delivers frames to preview + writer, in order.
    private let outputQueue = DispatchQueue(label: "followcam.output", qos: .userInteractive)
    private var inFlight = 0                 // guarded by stateLock
    static let maxInFlight = 3
    private var lastHands: [CGPoint] = []
    private var lastBody: [CGPoint] = []
    private var loggedFirstFrame = false
    private var pinnedSince: Double?
    private var pinnedEdge: String?
    private var perfStart = CACurrentMediaTime()
    private var perfFrames = 0
    private var perfBusy = 0.0
    private var loggedRenderFailure = false

    // Recording state, guarded by stateLock.
    private var writer: RecordingWriter?
    private var takeStart: CMTime?        // fixed start (Beat Sync), else first frame
    private var takeStarted = false

    var onDebug: ((DebugInfo) -> Void)?
    var onTakeStarted: ((Double) -> Void)?

    #if DEBUG
    /// Demo mode (screenshots): tracking comes from injectTracking instead of Vision.
    private var externalTracking = false

    func injectTracking(_ r: TrackingResult) {
        stateLock.lock()
        externalTracking = true
        latest = r
        latestConsumed = false
        stateLock.unlock()
    }
    #endif

    init(renderer: Renderer) {
        self.renderer = renderer
        tracker.onSmall = { [weak self] small in
            guard let self else { return }
            self.stateLock.lock(); self.lastSmall = small; self.stateLock.unlock()
        }
        tracker.onResult = { [weak self] r in
            guard let self else { return }
            self.stateLock.lock()
            self.latest = r
            self.latestConsumed = false
            self.stateLock.unlock()
        }
    }

    // MARK: thread-safe setters (any thread)

    func update(settings s: SettingsSnapshot) {
        stateLock.lock(); settings = s; stateLock.unlock()
    }

    func setVisionRate(_ hz: Double) {
        stateLock.lock(); visionHzLimit = hz; stateLock.unlock()
    }

    func setBeats(_ b: [Beat]) {
        stateLock.lock(); beats = b; stateLock.unlock()
    }

    /// Arms recording. `start` pins timeline zero (Beat Sync); nil = first frame that arrives.
    func beginRecording(_ w: RecordingWriter, start: CMTime?) {
        stateLock.lock()
        writer = w
        takeStart = start
        takeStarted = false
        stateLock.unlock()
    }

    /// Runs `block` after every frame already handed to the output queue has been delivered.
    func afterPendingOutput(_ block: @escaping () -> Void) {
        outputQueue.async(execute: block)
    }

    func endRecording() -> RecordingWriter? {
        stateLock.lock()
        let w = writer
        writer = nil
        takeStart = nil
        takeStarted = false
        stateLock.unlock()
        return w
    }

    func appendAudio(_ sb: CMSampleBuffer) {
        stateLock.lock(); let w = writer; stateLock.unlock()
        w?.appendAudio(sb)
    }

    /// Forget tracking state (new source, replay restart).
    func reset() {
        stateLock.lock()
        latest = nil
        latestConsumed = true
        stateLock.unlock()
        solver = nil
        energy.reset()
        lastVisionSubmit = -.infinity
        preview.clear()
    }

    /// Tracks whether the crop is pressed against an edge of the camera's view (it can't follow
    /// further there), so the UI can tell the user how to move the phone.
    private func updateEdgeHint(_ w: CropWindow, size: CGSize, time: Double, hasFace: Bool) {
        let xs = w.corners.map { Double($0.x) }, ys = w.corners.map { Double($0.y) }
        let tol = 0.01 * Double(size.height)
        var edge: String?
        if hasFace {
            if (ys.max() ?? 0) >= Double(size.height) - tol { edge = "Frame at bottom edge: lower the phone or tilt it down" }
            else if (ys.min() ?? 0) <= tol { edge = "Frame at top edge: raise the phone or tilt it up" }
            else if (xs.min() ?? 0) <= tol || (xs.max() ?? 0) >= Double(size.width) - tol {
                edge = "Frame at side edge: move to the centre of the camera view"
            }
        }
        if edge != pinnedEdge { pinnedSince = edge == nil ? nil : time }
        pinnedEdge = edge
    }

    /// Every 5 s: frames processed per second and average time spent per frame.
    private func logPerf(since t0: Double) {
        let now = CACurrentMediaTime()
        perfFrames += 1
        perfBusy += now - t0
        if now - perfStart >= 5 {
            NSLog("[FollowCam] perf: %.1f fps, %.1f ms/frame, vision %.0f Hz %.0f ms",
                  Double(perfFrames) / (now - perfStart), perfBusy / Double(perfFrames) * 1000,
                  Double(visionTimes.count), visionMs)
            perfStart = now
            perfFrames = 0
            perfBusy = 0
        }
    }

    // MARK: per frame

    func process(_ buffer: CVPixelBuffer, time cmTime: CMTime, orientation: CGImagePropertyOrientation) {
        let time = cmTime.seconds
        guard time.isFinite else { return }
        let t0 = CACurrentMediaTime()
        defer { logPerf(since: t0) }

        stateLock.lock()
        let s = settings
        let hzLimit = visionHzLimit
        let fresh = latestConsumed ? nil : latest
        latestConsumed = true
        let tracking = latest
        let currentBeats = beats
        let w = writer
        var startNow: CMTime?
        if w != nil, !takeStarted {
            if let pinned = takeStart {
                if cmTime >= pinned { startNow = pinned }
            } else {
                startNow = cmTime
            }
            if startNow != nil { takeStarted = true }
        }
        stateLock.unlock()

        let image = Renderer.upright(buffer, orientation: orientation)
        let size = image.extent.size

        if solver == nil || solver?.frameSize != size {
            solver = CropSolver(frameSize: size, params: s.solver)
            energy.reset()
        }
        solver!.params = s.solver
        solver!.mode = s.mode
        solver!.beats = currentBeats
        energy.sensitivity = s.energySensitivity

        // Vision on a small upright copy, rate limited, never queued.
        var useVision = true
        #if DEBUG
        stateLock.lock(); let external = externalTracking; stateLock.unlock()
        if external {
            useVision = false
            // Keep the debug thumbnail alive (nothing else touches the small pool in demo mode).
            if time - lastVisionSubmit >= 0.25, let small = renderer.downscale(image) {
                lastVisionSubmit = time
                stateLock.lock(); lastSmall = small; stateLock.unlock()
            }
        }
        #endif
        if useVision, time - lastVisionSubmit >= 1 / hzLimit - 0.002, !tracker.isBusy {
            lastVisionSubmit = time
            tracker.submit(image, renderer: renderer, time: time, sourceSize: size)
        }

        if let r = fresh {
            energy.ingest(r.energy, frameHeight: Double(size.height))
            visionTimes.append(r.time)
            visionMs = r.duration * 1000
            lastHands = r.hands
            lastBody = r.body
        }
        let e = energy.step(time: time)

        if let start = startNow {
            solver!.startTake(at: start.seconds)
            w?.start(at: start)
            onTakeStarted?(start.seconds)
        } else if w == nil, solver!.recordStart != nil {
            solver!.endTake()
        }

        let window = solver!.step(time: time, tracking: tracking?.snapshot, energy: e)
        updateEdgeHint(window, size: size, time: time, hasFace: tracking?.snapshot.face != nil)
        if !loggedFirstFrame {
            loggedFirstFrame = true
            NSLog("[FollowCam] first frame %.0fx%.0f", Double(size.width), Double(size.height))
        }
        // Back-pressure: if the GPU falls behind, skip this frame rather than queueing up latency.
        stateLock.lock()
        let busy = inFlight >= Self.maxInFlight
        if !busy { inFlight += 1 }
        stateLock.unlock()
        guard !busy, let rendered = renderer.render(image, window: window, mirror: s.mirrorSaved, hdr: Renderer.isHDR(buffer)) else {
            if !busy {
                stateLock.lock(); inFlight -= 1; stateLock.unlock()
                if !loggedRenderFailure {
                    loggedRenderFailure = true
                    NSLog("[FollowCam] render failed")
                }
            }
            return
        }
        let (out, task) = rendered
        outputQueue.async { [weak self] in
            let ok = (try? task.waitUntilCompleted()) != nil
            guard let self else { return }
            self.stateLock.lock(); self.inFlight -= 1; self.stateLock.unlock()
            guard ok else { return }
            self.preview.put(out)
            w?.appendVideo(out, at: cmTime)
        }

        // Debug at ~10 Hz, thumbnail at ~4 Hz.
        frameTimes.append(time)
        if time - lastDebug >= 0.1, let onDebug {
            lastDebug = time
            frameTimes.removeAll { time - $0 > 1 }
            visionTimes.removeAll { time - $0 > 1 }
            var info = DebugInfo()
            info.sourceSize = size
            info.window = window
            info.face = tracking?.snapshot.face
            info.hands = lastHands
            info.body = lastBody
            info.energy = e
            info.energySource = energy.source
            info.visionHz = Double(visionTimes.count)
            info.visionMs = visionMs
            info.renderFps = Double(frameTimes.count)
            info.zoomCap = solver!.zoomCap
            if let since = pinnedSince, time - since > 1.5 { info.edgeHint = pinnedEdge }
            stateLock.lock(); let small = lastSmall; stateLock.unlock()
            if time - lastThumb >= 0.25, let small {
                lastThumb = time
                info.thumbnail = renderer.cgImage(from: small)
            }
            onDebug(info)
        }
    }
}

import AVFoundation
import Combine
import SwiftUI
import UIKit

@MainActor
final class AppModel: ObservableObject {
    enum CameraState: Equatable { case starting, running, denied, unavailable, failed(String) }

    @Published var cameraState: CameraState = .starting
    @Published var formatInfo: CameraController.FormatInfo?
    @Published var isRecording = false
    @Published var isArming = false
    @Published var countdown: Int?
    @Published var elapsed: TimeInterval = 0
    @Published var debug = DebugInfo()
    @Published var toast: String?
    @Published var thermal: ProcessInfo.ThermalState = .nominal
    @Published var replayActive = false

    // Beat Sync
    @Published var songTitle: String?
    @Published var analysis: BeatAnalysis?
    @Published var analyzing = false
    @Published var syncErrorMs: Double?

    let renderer = Renderer()
    lazy var pipeline = FramePipeline(renderer: renderer)
    private let camera = CameraController()
    private let song = SongPlayer()
    private let replay = ReplaySource()

    private var settings = SettingsStore.snapshot()
    private var observers: [NSObjectProtocol] = []
    private var takeStartDate: Date?
    private var timer: Timer?
    private var countdownTask: Task<Void, Never>?
    private var configured = false
    private var activeFps = 30

    init() {
        SettingsStore.registerDefaults()
        settings = SettingsStore.snapshot()
    }

    // MARK: lifecycle

    func onAppear() {
        UIApplication.shared.isIdleTimerDisabled = true
        guard !configured else { return }
        configured = true
        pipeline.update(settings: settings)
        pipeline.onDebug = { [weak self] info in
            DispatchQueue.main.async {
                guard let self else { return }
                var next = info
                if next.thumbnail == nil { next.thumbnail = self.debug.thumbnail }
                self.debug = next
            }
        }
        pipeline.onTakeStarted = { [weak self] _ in
            DispatchQueue.main.async { self?.takeStartDate = Date() }
        }
        camera.onVideo = { [weak self] sb, orientation in
            guard let self, let pb = CMSampleBufferGetImageBuffer(sb) else { return }
            self.pipeline.process(pb, time: CMSampleBufferGetPresentationTimeStamp(sb), orientation: orientation)
        }
        camera.onAudio = { [weak self] sb in self?.pipeline.appendAudio(sb) }
        camera.onEvent = { [weak self] text in
            DispatchQueue.main.async { self?.showToast(text) }
        }
        replay.onFrame = { [weak self] pb, t, o in self?.pipeline.process(pb, time: t, orientation: o) }

        observers.append(NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.settingsChanged() }
            })
        observers.append(NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.thermalChanged() }
            })
        thermalChanged()
        #if DEBUG
        if DemoSource.isEnabled { startDemo(); return }
        #endif
        startCamera()
    }

    #if DEBUG
    private var demo: DemoSource?
    private var demoVideo: ReplaySource?

    /// Screenshot demo: illustrated performer instead of the camera (see DemoSource).
    private func startDemo() {
        let pipe = pipeline
        if let path = DemoSource.videoPath {
            // Real footage through the full pipeline, tracked by Vision.
            let r = ReplaySource()
            let track = DemoTrack.path.flatMap { DemoTrack(path: $0) }
            r.onFrame = { pb, t, o in
                if let track {
                    // ReplaySource starts each loop at (clip length + 0.5 s) after the previous one.
                    let loop = track.duration + 0.5
                    let rel = loop > 0.5 ? t.seconds.truncatingRemainder(dividingBy: loop) : t.seconds
                    if let res = track.result(rel: rel, now: t.seconds) { pipe.injectTracking(res) }
                }
                pipe.process(pb, time: t, orientation: o)
            }
            r.start(url: URL(fileURLWithPath: path))
            demoVideo = r
        }
        let d = DemoSource()
        if demoVideo == nil {
            d.onFrame = { pb, t in pipe.process(pb, time: t, orientation: .up) }
            d.onTracking = { r in pipe.injectTracking(r) }
        }
        formatInfo = CameraController.FormatInfo(width: 3840, height: 2160, fps: 60, supports60: true, hdr: true)
        cameraState = .running
        if DemoSource.has("-FCDemoSong") {
            let a = DemoSource.demoSongAnalysis()
            analysis = a
            songTitle = "Midnight Bars"
            pipeline.setBeats(a.beats)
        }
        if demoVideo == nil { d.start() }
        demo = d
        if DemoSource.has("-FCDemoRecord") {
            Task {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                startRecording()
            }
        }
    }
    #endif

    private func startCamera() {
        guard CameraController.isAvailable else {
            cameraState = .unavailable
            return
        }
        Task {
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            guard granted else { cameraState = .denied; return }
            if settings.keepMicAudio { await enableMic(true) }
            let fps = settings.use60fps ? 60 : 30
            let hdr = settings.hdrVideo
            let lowLight = settings.autoLowLightFps
            let cam = camera
            do {
                let info = try await withCheckedThrowingContinuation { (c: CheckedContinuation<CameraController.FormatInfo, Error>) in
                    cam.sessionQueue.async {
                        do {
                            let info = try cam.configure(fps: fps, hdr: hdr, autoLowLight: lowLight)
                            cam.start()
                            c.resume(returning: info)
                        } catch { c.resume(throwing: error) }
                    }
                }
                formatInfo = info
                activeFps = info.fps
                cameraState = .running
                runAutoTestIfRequested()
            } catch {
                cameraState = .failed("\(error)")
            }
        }
    }

    // MARK: settings / thermal

    private func settingsChanged() {
        let new = SettingsStore.snapshot()
        guard new != settings else { return }
        let old = settings
        settings = new
        pipeline.update(settings: new)
        if (new.use60fps != old.use60fps || new.hdrVideo != old.hdrVideo || new.autoLowLightFps != old.autoLowLightFps),
           !isRecording { applyFrameRate() }
        if new.keepMicAudio != old.keepMicAudio, !isRecording {
            Task { await enableMic(new.keepMicAudio) }
        }
        if new.mode != .beatSync, old.mode == .beatSync { song.stop() }
    }

    private func applyFrameRate() {
        guard cameraState == .running else { return }
        let want = (settings.use60fps && thermal != .critical) ? 60 : 30
        let hdr = settings.hdrVideo
        let lowLight = settings.autoLowLightFps
        let cam = camera
        cam.sessionQueue.async { [weak self] in
            let info = try? cam.setFormat(fps: want, hdr: hdr, autoLowLight: lowLight)
            DispatchQueue.main.async {
                guard let self, let info else { return }
                self.formatInfo = info
                self.activeFps = info.fps
                if want == 60, info.fps != 60 { self.showToast("60 fps not supported on this camera") }
            }
        }
    }

    private func enableMic(_ on: Bool) async {
        if on {
            let ok = await AVCaptureDevice.requestAccess(for: .audio)
            guard ok else {
                UserDefaults.standard.set(false, forKey: SettingKey.keepMicAudio)
                showToast("Mic permission denied")
                return
            }
            try? SongPlayer.configureSession()
        }
        let cam = camera
        cam.sessionQueue.async { cam.setMicEnabled(on) }
    }

    private func thermalChanged() {
        thermal = ProcessInfo.processInfo.thermalState
        // Drop Vision frequency first; frame rate only at critical, and never mid-take.
        switch thermal {
        case .serious: pipeline.setVisionRate(15)
        case .critical: pipeline.setVisionRate(8)
        default: pipeline.setVisionRate(30)
        }
        if !isRecording, settings.use60fps {
            let want = thermal == .critical ? 30 : 60
            if want != activeFps { applyFrameRate() }
        }
    }

    // MARK: recording

    func recordTapped() {
        if isRecording { stopRecording(); return }
        if countdown != nil {
            countdownTask?.cancel()
            countdown = nil
            return
        }
        guard cameraState == .running, !replayActive, !isArming else { return }
        if settings.mode == .beatSync, analysis == nil {
            showToast("Pick a song for Beat Sync first")
            return
        }
        if settings.countdown {
            countdownTask = Task {
                for n in stride(from: 3, through: 1, by: -1) {
                    countdown = n
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    if Task.isCancelled { return }
                }
                countdown = nil
                startRecording()
            }
        } else {
            startRecording()
        }
    }

    private func startRecording() {
        let mode = settings.mode
        let stamp = Self.stampFormatter.string(from: Date())
        var name = "Gimbless_\(mode.rawValue)_\(stamp)"
        var description = "Gimbless mode=\(mode.title)"
        if mode == .beatSync, let a = analysis {
            let songName = (songTitle ?? "song").replacingOccurrences(of: " ", with: "-")
            name += "_songoffset0ms_\(Int(a.bpm.rounded()))bpm_\(songName)"
            description += " songOffset=0.000s bpm=\(String(format: "%.1f", a.bpm)) song=\(songTitle ?? "")"
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name + ".mov")
        let writer: RecordingWriter
        do {
            writer = try RecordingWriter(url: url, fps: activeFps, hdr: formatInfo?.hdr ?? false, withAudio: camera.micActive,
                                         metadata: RecordingWriter.metadata(description: description))
        } catch {
            showToast("Could not start writer: \(error.localizedDescription)")
            return
        }
        if settings.lockExposure {
            let cam = camera
            cam.sessionQueue.async { cam.lockExposure(true) }
        }

        var pinnedStart: CMTime?
        syncErrorMs = nil
        if mode == .beatSync, let a = analysis {
            pipeline.setBeats(a.beats)
            // Song sample 0 is heard at T0 + output latency; that instant is video frame 0.
            let t0 = mach_absolute_time() + AVAudioTime.hostTime(forSeconds: 0.25)
            do {
                let audible = try song.startSynced(atHostTime: t0)
                let host = CMClockMakeHostTimeFromSystemUnits(audible)
                pinnedStart = CMSyncConvertTime(host, from: CMClockGetHostTimeClock(), to: camera.synchronizationClock)
            } catch {
                showToast("Audio failed: \(error.localizedDescription)")
                writer.cancel()
                return
            }
            Task {
                try? await Task.sleep(nanoseconds: 800_000_000)
                if let err = song.measuredStartError() {
                    syncErrorMs = err * 1000
                    print("[FollowCam] Beat Sync start error: \(String(format: "%.2f", err * 1000)) ms, output latency \(String(format: "%.1f", song.outputLatency * 1000)) ms")
                }
            }
        } else {
            pipeline.setBeats([])
        }

        let pipe = pipeline
        let start = pinnedStart
        camera.videoQueue.async { pipe.beginRecording(writer, start: start) }
        isRecording = true
        elapsed = 0
        takeStartDate = nil
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let d = self.takeStartDate else { return }
                self.elapsed = Date().timeIntervalSince(d)
            }
        }
    }

    private func stopRecording() {
        isRecording = false
        timer?.invalidate()
        timer = nil
        song.stop()
        let cam = camera
        cam.sessionQueue.async { cam.lockExposure(false) }
        let pipe = pipeline
        cam.videoQueue.async {
            guard let writer = pipe.endRecording() else { return }
            // Let frames still rendering on the GPU land in the file before finishing it.
            pipe.afterPendingOutput {
                Task { @MainActor [weak self] in
                    await self?.finish(writer)
                }
            }
        }
    }

    private func finish(_ writer: RecordingWriter) async {
        do {
            let url = try await writer.finish()
            if autoTest {
                // Keep a copy in Documents so it can be pulled off the device for checking.
                let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                let copy = docs.appendingPathComponent("autotest.mov")
                try? FileManager.default.removeItem(at: copy)
                try? FileManager.default.copyItem(at: url, to: copy)
                NSLog("[FollowCam] autotest saved %@ (%d frames)", copy.path, writer.framesWritten)
            }
            try await PhotoSaver.save(url, filename: url.lastPathComponent)
            showToast("Saved to Photos (\(writer.codec == .hevc ? "HEVC" : "H.264"), \(writer.framesWritten) frames)")
        } catch PhotoSaver.SaveError.denied {
            showToast("Photos access denied. Enable it in Settings.")
        } catch {
            showToast("Save failed: \(error.localizedDescription)")
        }
    }

    // MARK: auto test

    /// Launch argument `-FCAutoTest`: records a 4 s Bounce take without touching the screen,
    /// keeping a copy in Documents. Used to verify the output file from a Mac.
    private var autoTest: Bool { ProcessInfo.processInfo.arguments.contains("-FCAutoTest") }

    private func runAutoTestIfRequested() {
        guard autoTest else { return }
        Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            startRecording()
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            stopRecording()
        }
    }

    // MARK: Beat Sync

    func songPicked(_ url: URL) {
        analyzing = true
        analysis = nil
        do {
            try song.load(pickedURL: url)
        } catch {
            analyzing = false
            showToast("Could not open song: \(error.localizedDescription)")
            return
        }
        songTitle = song.title
        guard let local = song.url else { return }
        Task.detached(priority: .userInitiated) {
            let result: BeatAnalysis?
            if let samples = try? SongPlayer.decodeMono(url: local) {
                result = BeatDetector.analyze(samples: samples, sampleRate: 22_050)
            } else {
                result = nil
            }
            await MainActor.run {
                self.analyzing = false
                self.analysis = result
                if let result { self.pipeline.setBeats(result.beats) }
                if result == nil { self.showToast("Could not decode that file") }
            }
        }
    }

    func previewTick() {
        guard let a = analysis else { return }
        do { try song.playPreview(beats: a.beats) } catch { showToast("Audio failed: \(error.localizedDescription)") }
    }

    // MARK: Replay

    func startReplay(url: URL) {
        guard !isRecording else { return }
        replayActive = true
        let cam = camera
        cam.sessionQueue.async { cam.stop() }
        pipeline.reset()
        replay.start(url: url)
    }

    func stopReplay() {
        replay.stop()
        replayActive = false
        pipeline.reset()
        if cameraState == .running {
            let cam = camera
            cam.sessionQueue.async { cam.start() }
        }
    }

    // MARK: misc

    func showToast(_ text: String) {
        toast = text
        Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if toast == text { toast = nil }
        }
    }

    private static let stampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd_HHmmss"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()
}

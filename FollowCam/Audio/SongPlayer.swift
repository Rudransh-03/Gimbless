import AVFoundation

/// Song loading, beat analysis input, preview ticks and host-time-synced playback.
final class SongPlayer {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let ticker = AVAudioPlayerNode()
    private(set) var file: AVAudioFile?
    private(set) var url: URL?
    private var scheduledHostTime: UInt64 = 0
    private var tickBuffer: AVAudioPCMBuffer?

    init() {
        engine.attach(player)
        engine.attach(ticker)
    }

    var title: String { url?.deletingPathExtension().lastPathComponent ?? "" }

    /// Copies a picked file into the app sandbox (security-scoped URLs expire) and opens it.
    func load(pickedURL: URL) throws {
        let scoped = pickedURL.startAccessingSecurityScopedResource()
        defer { if scoped { pickedURL.stopAccessingSecurityScopedResource() } }
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("song-" + pickedURL.lastPathComponent)
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.copyItem(at: pickedURL, to: dest)
        let f = try AVAudioFile(forReading: dest)
        stop()
        file = f
        url = dest
        engine.disconnectNodeOutput(player)
        engine.disconnectNodeOutput(ticker)
        engine.connect(player, to: engine.mainMixerNode, format: f.processingFormat)
        let tickFormat = AVAudioFormat(standardFormatWithSampleRate: f.processingFormat.sampleRate, channels: 1)
        engine.connect(ticker, to: engine.mainMixerNode, format: tickFormat)
        tickBuffer = tickFormat.flatMap { Self.makeTick(format: $0) }
    }

    /// Mono float samples at `sampleRate` for the beat detector.
    static func decodeMono(url: URL, sampleRate: Double = 22_050) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        guard let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: file.processingFormat, to: outFormat) else {
            throw AVError(.decodeFailed)
        }
        let inCap: AVAudioFrameCount = 16_384
        guard let inBuf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: inCap) else { throw AVError(.decodeFailed) }
        let outCap = AVAudioFrameCount(Double(inCap) * sampleRate / file.processingFormat.sampleRate) + 1024
        var samples: [Float] = []
        samples.reserveCapacity(Int(Double(file.length) * sampleRate / file.processingFormat.sampleRate) + 1024)
        var done = false
        while !done {
            guard let outBuf = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: outCap) else { break }
            var error: NSError?
            let status = converter.convert(to: outBuf, error: &error) { _, inStatus in
                do {
                    try file.read(into: inBuf, frameCount: inCap)
                } catch {
                    inStatus.pointee = .endOfStream
                    return nil
                }
                if inBuf.frameLength == 0 {
                    inStatus.pointee = .endOfStream
                    return nil
                }
                inStatus.pointee = .haveData
                return inBuf
            }
            if let error { throw error }
            if let ch = outBuf.floatChannelData, outBuf.frameLength > 0 {
                samples.append(contentsOf: UnsafeBufferPointer(start: ch[0], count: Int(outBuf.frameLength)))
            }
            if status == .endOfStream || status == .error { done = true }
        }
        return samples
    }

    static func configureSession() throws {
        let s = AVAudioSession.sharedInstance()
        try s.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP])
        try s.setActive(true)
    }

    var outputLatency: Double { AVAudioSession.sharedInstance().outputLatency }

    private func startEngine() throws {
        if !engine.isRunning {
            engine.prepare()
            try engine.start()
        }
    }

    /// Plays ~4 s of the song from a beat near the 20% mark, with a click on each beat.
    func playPreview(beats: [Beat]) throws {
        guard let file else { return }
        try Self.configureSession()
        try startEngine()
        stop()
        let sr = file.processingFormat.sampleRate
        let from = beats.first { $0.time >= file.duration * 0.2 } ?? beats.first
        let startSec = from?.time ?? 0
        let startFrame = AVAudioFramePosition(startSec * sr)
        let frames = AVAudioFrameCount(min(4 * sr, Double(file.length - startFrame)))
        guard frames > 0 else { return }
        player.scheduleSegment(file, startingFrame: startFrame, frameCount: frames, at: nil)

        let lead = AVAudioTime.hostTime(forSeconds: 0.15)
        let when = mach_absolute_time() + lead
        if let tick = tickBuffer {
            for b in beats where b.time >= startSec && b.time < startSec + 4 {
                let at = AVAudioFramePosition((b.time - startSec) * sr)
                ticker.scheduleBuffer(tick, at: AVAudioTime(sampleTime: at, atRate: sr))
            }
        }
        player.play(at: AVAudioTime(hostTime: when))
        ticker.play(at: AVAudioTime(hostTime: when))
    }

    /// Starts the song at `hostTime` (mach ticks). Returns the host time at which song
    /// sample 0 should reach the listener's ears (scheduled time + output latency).
    @discardableResult
    func startSynced(atHostTime hostTime: UInt64) throws -> UInt64 {
        guard let file else { return hostTime }
        try Self.configureSession()
        try startEngine()
        stop()
        file.framePosition = 0
        player.scheduleFile(file, at: nil)
        scheduledHostTime = hostTime
        player.play(at: AVAudioTime(hostTime: hostTime))
        return hostTime + AVAudioTime.hostTime(forSeconds: outputLatency)
    }

    /// Measured minus scheduled start, in seconds, from the player's render clock.
    /// nil until the player has rendered.
    func measuredStartError() -> Double? {
        guard scheduledHostTime != 0, let nodeTime = player.lastRenderTime, nodeTime.isHostTimeValid,
              let playerTime = player.playerTime(forNodeTime: nodeTime), playerTime.sampleTime >= 0 else { return nil }
        let renderHost = AVAudioTime.seconds(forHostTime: nodeTime.hostTime)
        let songSec = Double(playerTime.sampleTime) / playerTime.sampleRate
        let actualStart = renderHost - songSec
        return actualStart - AVAudioTime.seconds(forHostTime: scheduledHostTime)
    }

    func stop() {
        player.stop()
        ticker.stop()
        scheduledHostTime = 0
    }

    func shutdown() {
        stop()
        engine.stop()
    }

    private static func makeTick(format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let n = AVAudioFrameCount(format.sampleRate * 0.03)
        guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: n), let ch = buf.floatChannelData else { return nil }
        buf.frameLength = n
        for i in 0..<Int(n) {
            let t = Double(i) / format.sampleRate
            ch[0][i] = Float(sin(2 * .pi * 2000 * t) * exp(-t / 0.006) * 0.8)
        }
        return buf
    }
}

private extension AVAudioFile {
    var duration: Double { Double(length) / processingFormat.sampleRate }
}

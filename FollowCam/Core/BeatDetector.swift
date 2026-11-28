import Accelerate
import Foundation

struct BeatAnalysis: Equatable {
    var bpm: Double
    var beats: [Beat]
    var duration: Double
}

/// Offline beat tracking with Accelerate:
/// log-magnitude STFT -> spectral flux onset envelope -> autocorrelation tempo (with a
/// prior around 120 BPM) -> dynamic-programming beat grid (Ellis 2007) -> sub-frame refinement.
enum BeatDetector {
    struct Config {
        var minBPM = 60.0
        var maxBPM = 200.0
        var tightness = 100.0
    }

    static func analyze(samples: [Float], sampleRate: Double, config: Config = Config()) -> BeatAnalysis {
        let duration = Double(samples.count) / sampleRate
        let onset = onsetEnvelope(samples: samples, sampleRate: sampleRate)
        guard onset.envelope.count > 16 else { return BeatAnalysis(bpm: 0, beats: [], duration: duration) }
        guard let period = estimatePeriod(onset.envelope, hop: onset.hopSeconds, config: config) else {
            return BeatAnalysis(bpm: 0, beats: [], duration: duration)
        }
        let frames = trackBeats(onset.envelope, period: period, tightness: config.tightness)
        guard !frames.isEmpty else { return BeatAnalysis(bpm: 60 / (period * onset.hopSeconds), beats: [], duration: duration) }

        let env = onset.envelope
        let atBeats = frames.map { env[$0] }.sorted()
        let ref = max(atBeats[Int(Double(atBeats.count - 1) * 0.9)], 1e-6)

        var beats: [Beat] = []
        for f in frames {
            // Parabolic peak refinement for sub-frame timing.
            var pos = Double(f)
            if f > 0, f < env.count - 1 {
                let a = Double(env[f - 1]), b = Double(env[f]), c = Double(env[f + 1])
                let den = a - 2 * b + c
                if den < 0 { pos += clamp(0.5 * (a - c) / den, -0.5, 0.5) }
            }
            let t = pos * onset.hopSeconds + onset.offsetSeconds
            guard t >= 0, t <= duration else { continue }
            beats.append(Beat(time: t, strength: clamp(Double(env[f]) / Double(ref), 0.15, 1)))
        }

        var bpm = 60 / (period * onset.hopSeconds)
        if beats.count > 2 {
            let gaps = zip(beats.dropFirst(), beats).map { $0.time - $1.time }.sorted()
            bpm = 60 / gaps[gaps.count / 2]
        }
        return BeatAnalysis(bpm: bpm, beats: beats, duration: duration)
    }

    struct Onset {
        var envelope: [Float]
        var hopSeconds: Double
        /// Add to frame time to get the onset time in the audio.
        var offsetSeconds: Double
    }

    static func onsetEnvelope(samples input: [Float], sampleRate: Double) -> Onset {
        // ~46 ms window, ~5.8 ms hop regardless of sample rate.
        var n = 1
        while Double(n) < sampleRate * 0.046 { n <<= 1 }
        let hop = max(n / 8, 1)
        let half = n / 2
        guard input.count >= n else { return Onset(envelope: [], hopSeconds: Double(hop) / sampleRate, offsetSeconds: 0) }

        // Peak-normalise so the log compression behaves the same for quiet and loud files.
        var peak: Float = 0
        vDSP_maxmgv(input, 1, &peak, vDSP_Length(input.count))
        var samples = input
        if peak > 0 {
            var k = 1 / peak
            vDSP_vsmul(input, 1, &k, &samples, 1, vDSP_Length(input.count))
        }

        let log2n = vDSP_Length(log2(Double(n)).rounded())
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else {
            return Onset(envelope: [], hopSeconds: Double(hop) / sampleRate, offsetSeconds: 0)
        }
        defer { vDSP_destroy_fftsetup(setup) }

        var window = [Float](repeating: 0, count: n)
        vDSP_hann_window(&window, vDSP_Length(n), Int32(vDSP_HANN_NORM))

        let frameCount = (samples.count - n) / hop + 1
        var flux = [Float](repeating: 0, count: frameCount)
        let windowed = UnsafeMutablePointer<Float>.allocate(capacity: n)
        let real = UnsafeMutablePointer<Float>.allocate(capacity: half)
        let imag = UnsafeMutablePointer<Float>.allocate(capacity: half)
        var mags = UnsafeMutablePointer<Float>.allocate(capacity: half)
        var prev = UnsafeMutablePointer<Float>.allocate(capacity: half)
        let diff = UnsafeMutablePointer<Float>.allocate(capacity: half)
        defer {
            windowed.deallocate(); real.deallocate(); imag.deallocate()
            mags.deallocate(); prev.deallocate(); diff.deallocate()
        }
        prev.initialize(repeating: 0, count: half)
        var gamma: Float = 100
        var one: Float = 1
        var zero: Float = 0
        var count32 = Int32(half)
        var split = DSPSplitComplex(realp: real, imagp: imag)
        let len = vDSP_Length(half)

        samples.withUnsafeBufferPointer { sp in
            for f in 0..<frameCount {
                vDSP_vmul(sp.baseAddress! + f * hop, 1, window, 1, windowed, 1, vDSP_Length(n))
                windowed.withMemoryRebound(to: DSPComplex.self, capacity: half) {
                    vDSP_ctoz($0, 2, &split, 1, len)
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                vDSP_zvabs(&split, 1, mags, 1, len)
                mags[0] = 0 // drop DC (and the packed Nyquist)
                // log(1 + gamma * |X|)
                vDSP_vsmsa(mags, 1, &gamma, &one, mags, 1, len)
                vvlogf(mags, mags, &count32)
                if f > 0 {
                    vDSP_vsub(prev, 1, mags, 1, diff, 1, len) // mags - prev
                    vDSP_vthr(diff, 1, &zero, diff, 1, len)
                    var sum: Float = 0
                    vDSP_sve(diff, 1, &sum, len)
                    flux[f] = sum
                }
                swap(&prev, &mags)
            }
        }

        // Remove the slow trend (local mean over ~0.25 s) and half-wave rectify.
        let hopSeconds = Double(hop) / sampleRate
        let radius = max(Int(0.125 / hopSeconds), 1)
        var prefix = [Double](repeating: 0, count: frameCount + 1)
        for i in 0..<frameCount { prefix[i + 1] = prefix[i] + Double(flux[i]) }
        var env = [Float](repeating: 0, count: frameCount)
        for i in 0..<frameCount {
            let lo = max(0, i - radius), hi = min(frameCount, i + radius + 1)
            let mean = (prefix[hi] - prefix[lo]) / Double(hi - lo)
            env[i] = max(0, flux[i] - Float(mean))
        }
        // Normalise by standard deviation.
        var mean: Float = 0, sd: Float = 0
        vDSP_normalize(env, 1, nil, 1, &mean, &sd, vDSP_Length(frameCount))
        if sd > 0 {
            let inv = 1 / sd
            for i in 0..<frameCount { env[i] *= inv }
        }

        // Frame f compares windows starting at (f-1)*hop and f*hop; a click entering
        // the second window peaks the log-flux a little before the window centre.
        let offset = Double(n) * calibration / sampleRate
        return Onset(envelope: env, hopSeconds: hopSeconds, offsetSeconds: offset)
    }

    /// Empirical onset position inside the analysis window (fraction of window length).
    static let calibration = 0.75

    /// Beat period in frames (fractional), or nil if there is no periodicity.
    static func estimatePeriod(_ env: [Float], hop: Double, config: Config = Config()) -> Double? {
        let minLag = max(Int((60 / config.maxBPM) / hop), 2)
        let maxLag = min(Int((60 / config.minBPM) / hop) + 1, env.count / 2)
        guard maxLag > minLag + 2 else { return nil }

        var centered = env
        var m: Float = 0
        vDSP_meanv(env, 1, &m, vDSP_Length(env.count))
        var negM = -m
        vDSP_vsadd(env, 1, &negM, &centered, 1, vDSP_Length(env.count))

        var acf = [Double](repeating: 0, count: maxLag + 2)
        centered.withUnsafeBufferPointer { p in
            for lag in max(1, minLag - 1)...(maxLag + 1) where lag < env.count {
                var dot: Float = 0
                vDSP_dotpr(p.baseAddress!, 1, p.baseAddress! + lag, 1, &dot, vDSP_Length(env.count - lag))
                acf[lag] = Double(dot) / Double(env.count - lag)
            }
        }

        var bestLag = -1
        var bestScore = -Double.infinity
        for lag in minLag...maxLag {
            let bpm = 60 / (Double(lag) * hop)
            let octaves = log2(bpm / 120)
            let prior = exp(-0.5 * (octaves / 0.9) * (octaves / 0.9))
            let score = acf[lag] * prior
            if score > bestScore { bestScore = score; bestLag = lag }
        }
        guard bestLag > 0, bestScore > 0 else { return nil }

        // Parabolic refinement of the ACF peak.
        var period = Double(bestLag)
        if bestLag - 1 >= 1, bestLag + 1 < acf.count {
            let a = acf[bestLag - 1], b = acf[bestLag], c = acf[bestLag + 1]
            let den = a - 2 * b + c
            if den < 0 { period += clamp(0.5 * (a - c) / den, -0.5, 0.5) }
        }
        return period
    }

    /// Dynamic-programming beat tracker. Returns beat frame indices.
    static func trackBeats(_ env: [Float], period: Double, tightness: Double) -> [Int] {
        let count = env.count
        guard count > 0, period > 1 else { return [] }
        var score = [Double](repeating: 0, count: count)
        var back = [Int](repeating: -1, count: count)
        let lo = Int((period / 2).rounded(.down)), hi = Int((period * 2).rounded(.up))

        for t in 0..<count {
            let local = Double(env[t])
            var best = -Double.infinity
            var arg = -1
            let start = max(0, t - hi), end = t - lo
            if end >= start {
                for tau in start...end {
                    let ratio = Double(t - tau) / period
                    let l = log(ratio)
                    let s = score[tau] - tightness * l * l
                    if s > best { best = s; arg = tau }
                }
            }
            if arg >= 0, best > 0 {
                score[t] = local + best
                back[t] = arg
            } else {
                score[t] = local
            }
        }

        // Last beat: best score within the final period, among local onset peaks.
        let tailStart = max(0, count - Int(period.rounded(.up)))
        var last = tailStart
        for t in tailStart..<count where score[t] > score[last] { last = t }

        var beats: [Int] = []
        var t = last
        while t >= 0 {
            beats.append(t)
            t = back[t]
        }
        beats.reverse()

        // Trim leading/trailing beats that sit on silence.
        let strong = beats.map { env[$0] }.sorted()
        let floor = strong.isEmpty ? 0 : strong[strong.count / 2] * 0.1
        while let f = beats.first, env[f] < floor { beats.removeFirst() }
        while let l = beats.last, env[l] < floor { beats.removeLast() }
        return beats
    }
}

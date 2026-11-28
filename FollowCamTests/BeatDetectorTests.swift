import XCTest
@testable import FollowCam

final class BeatDetectorTests: XCTestCase {
    /// Click track: short decaying 1.8 kHz bursts over a little noise.
    func clickTrack(bpm: Double, seconds: Double, sampleRate: Double, start: Double = 0.5) -> ([Float], [Double]) {
        var rng = SplitMix64(state: UInt64(bpm))
        var s = (0..<Int(seconds * sampleRate)).map { _ in Float.random(in: -0.01...0.01, using: &rng) }
        var times: [Double] = []
        var t = start
        while t < seconds - 0.1 {
            times.append(t)
            let i0 = Int(t * sampleRate)
            for k in 0..<Int(0.02 * sampleRate) where i0 + k < s.count {
                let env = exp(-Double(k) / (0.003 * sampleRate))
                s[i0 + k] += Float(env * sin(2 * .pi * 1800 * Double(k) / sampleRate) * 0.8)
            }
            t += 60 / bpm
        }
        return (s, times)
    }

    func check(bpm: Double, sampleRate: Double) {
        let (samples, truth) = clickTrack(bpm: bpm, seconds: 30, sampleRate: sampleRate)
        let result = BeatDetector.analyze(samples: samples, sampleRate: sampleRate)
        XCTAssertEqual(result.bpm, bpm, accuracy: 1.0, "tempo")
        var matched = 0
        for c in truth {
            if let b = result.beats.min(by: { abs($0.time - c) < abs($1.time - c) }), abs(b.time - c) <= 0.020 {
                matched += 1
            }
        }
        XCTAssertEqual(matched, truth.count, "every click should have a beat within ±20 ms")
        XCTAssertLessThanOrEqual(result.beats.count, truth.count + 1, "no extra beats")
    }

    func testClickTrack90BPM() { check(bpm: 90, sampleRate: 22_050) }
    func testClickTrack140BPM() { check(bpm: 140, sampleRate: 22_050) }
    func testClickTrack140BPMAt44k() { check(bpm: 140, sampleRate: 44_100) }

    func testSilenceHasNoBeats() {
        let silence = [Float](repeating: 0, count: 22_050 * 5)
        XCTAssertTrue(BeatDetector.analyze(samples: silence, sampleRate: 22_050).beats.isEmpty)
    }
}

import CoreGraphics
import XCTest
@testable import FollowCam

final class MotionEnergyTests: XCTestCase {
    func obs(_ t: Double, hand: CGPoint? = nil, wrist: CGPoint? = nil) -> EnergyObservation {
        var o = EnergyObservation(time: t, faceCenter: CGPoint(x: 1000, y: 1000), faceHeight: 300)
        if let hand { o.hands = [[hand, nil, nil, nil, nil, nil]] }
        o.rightWrist = wrist
        return o
    }

    func testFastHandsRaiseEnergyAndDropoutFallsBackThenDecays() {
        var m = MotionEnergy()
        var t = 0.0
        var prevValue = 0.0
        // Waving hands at ~2 face heights per frame-pair.
        for i in 0..<30 {
            let x = 800 + 400 * sin(Double(i) * 0.9)
            m.ingest(obs(t, hand: CGPoint(x: x, y: 1500), wrist: CGPoint(x: x, y: 1520)), frameHeight: 3840)
            let v = m.step(time: t)
            XCTAssertLessThanOrEqual(abs(v - prevValue), 6.0 / 30 + 1e-9, "no jumps")
            prevValue = v
            t += 1.0 / 30
        }
        XCTAssertEqual(m.source, .hands)
        XCTAssertGreaterThan(m.value, 0.5)

        // Hands vanish (blur), body wrists still tracked.
        for i in 0..<10 {
            let x = 800 + 400 * sin(Double(30 + i) * 0.9)
            m.ingest(obs(t, wrist: CGPoint(x: x, y: 1520)), frameHeight: 3840)
            let v = m.step(time: t)
            XCTAssertLessThanOrEqual(abs(v - prevValue), 6.0 / 30 + 1e-9)
            prevValue = v
            t += 1.0 / 30
        }
        XCTAssertEqual(m.source, .body)

        // Nothing arrives at all: after a 0.25 s grace, energy decays smoothly to zero.
        let lastIngest = t - 1.0 / 30
        for _ in 0..<120 {
            let v = m.step(time: t)
            if t - lastIngest > 0.3 { XCTAssertLessThanOrEqual(v, prevValue + 1e-9, "only decays") }
            XCTAssertLessThanOrEqual(abs(v - prevValue), 6.0 / 30 + 1e-9)
            prevValue = v
            t += 1.0 / 30
        }
        XCTAssertLessThan(m.value, 0.02)
    }

    func testStillSubjectHasLowEnergy() {
        var m = MotionEnergy()
        var t = 0.0
        for _ in 0..<60 {
            m.ingest(obs(t, hand: CGPoint(x: 900, y: 1500)), frameHeight: 3840)
            _ = m.step(time: t)
            t += 1.0 / 30
        }
        XCTAssertLessThan(m.value, 0.05)
    }
}

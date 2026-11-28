import CoreGraphics
import XCTest
@testable import FollowCam

/// Deterministic RNG so failures reproduce.
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

final class CropSolverTests: XCTestCase {
    let frame = CGSize(width: 2160, height: 3840)   // 4K portrait
    let dt = 1.0 / 30

    /// Aggressive settings so the effects push against every limit.
    func hotParams() -> SolverParams {
        var p = SolverParams()
        p.bounceStrength = 1
        p.wobbleDegrees = 2
        p.beatPunch = 1
        p.pushInSeconds = 3
        p.cropSize = 0.8
        return p
    }

    func denseBeats() -> [Beat] {
        stride(from: 0.0, to: 60, by: 0.25).map { Beat(time: $0, strength: 1) }
    }

    /// Runs a random-walk face (with dropouts and fast jerks) through the solver.
    func simulate(mode: CaptureMode, params: SolverParams, seed: UInt64, seconds: Double = 20,
                  check: (CropSolver, CropWindow, CGRect?) -> Void) {
        var rng = SplitMix64(state: seed)
        var solver = CropSolver(frameSize: frame, params: params)
        solver.mode = mode
        solver.beats = denseBeats()
        solver.startTake(at: 0)
        var fx = 1080.0, fy = 1300.0
        var fsize = 420.0
        var t = 0.0
        while t < seconds {
            // Random walk with occasional big jerks; keep the face inside the frame.
            let jerk = Double.random(in: 0...1, using: &rng) < 0.03
            let step = jerk ? 260.0 : 25.0
            fx += Double.random(in: -step...step, using: &rng)
            fy += Double.random(in: -step...step, using: &rng)
            fsize = clamp(fsize + Double.random(in: -15...15, using: &rng), 250, 900)
            fx = clamp(fx, fsize / 2, Double(frame.width) - fsize / 2)
            fy = clamp(fy, fsize * 0.6, Double(frame.height) - fsize * 0.6)
            let face = CGRect(x: fx - fsize / 2, y: fy - fsize * 0.6, width: fsize, height: fsize * 1.2)
            let visible = Double.random(in: 0...1, using: &rng) > 0.05
            let snap = visible ? TrackingSnapshot(time: t, face: face, shoulderMid: CGPoint(x: fx + 40, y: fy + fsize)) : nil
            let energy = 0.5 + 0.5 * sin(t * 3.1)
            let w = solver.step(time: t, tracking: snap, energy: energy)
            check(solver, w, visible ? face : nil)
            t += dt
        }
    }

    func testZoomNeverExceedsCap() {
        for mode in CaptureMode.allCases {
            for seed in 1...5 as ClosedRange<UInt64> {
                simulate(mode: mode, params: hotParams(), seed: seed) { solver, w, _ in
                    XCTAssertLessThanOrEqual(w.zoom, 1.5 + 1e-9, "\(mode)")
                    XCTAssertLessThanOrEqual(w.zoom, solver.zoomCap + 1e-9, "\(mode)")
                    // Never tighter than 1.5x of the base window.
                    XCTAssertGreaterThanOrEqual(Double(w.size.height), solver.baseCropHeight / 1.5 - 1e-6)
                }
            }
        }
    }

    func testZoomCapRespectsOutputSharpness() {
        // 1080p source: base window is already below 1920 px tall, so no extra zoom allowed.
        var solver = CropSolver(frameSize: CGSize(width: 1080, height: 1920))
        XCTAssertEqual(solver.zoomCap, 1.0, accuracy: 1e-9)
        solver.mode = .pushIn
        solver.startTake(at: 0)
        var w = solver.step(time: 0, tracking: nil, energy: 1)
        for i in 1...600 { w = solver.step(time: Double(i) / 30, tracking: nil, energy: 1) }
        XCTAssertLessThanOrEqual(w.zoom, 1.0 + 1e-9)
        // 4K: base 0.65 x 3840 = 2496 px tall, 1.5x stays above 1920/1.2.
        XCTAssertEqual(CropSolver(frameSize: frame).zoomCap, 1.5, accuracy: 1e-9)
    }

    func testCropNeverLeavesFrame() {
        for mode in CaptureMode.allCases {
            for seed in 10...15 as ClosedRange<UInt64> {
                simulate(mode: mode, params: hotParams(), seed: seed) { _, w, _ in
                    for c in w.corners {
                        XCTAssertGreaterThanOrEqual(Double(c.x), -0.5, "\(mode) \(w)")
                        XCTAssertGreaterThanOrEqual(Double(c.y), -0.5, "\(mode) \(w)")
                        XCTAssertLessThanOrEqual(Double(c.x), Double(frame.width) + 0.5, "\(mode) \(w)")
                        XCTAssertLessThanOrEqual(Double(c.y), Double(frame.height) + 0.5, "\(mode) \(w)")
                    }
                }
            }
        }
    }

    func testFaceAlwaysInsideCrop() {
        for mode in CaptureMode.allCases {
            for seed in 20...25 as ClosedRange<UInt64> {
                simulate(mode: mode, params: hotParams(), seed: seed) { _, w, face in
                    guard let f = face else { return }
                    for p in [CGPoint(x: f.minX, y: f.minY), CGPoint(x: f.maxX, y: f.minY),
                              CGPoint(x: f.maxX, y: f.maxY), CGPoint(x: f.minX, y: f.maxY)] {
                        XCTAssertTrue(w.contains(p), "\(mode): face corner \(p) outside \(w)")
                    }
                }
            }
        }
    }

    func testFollowSpeedNeverExceedsMax() {
        for smoothness in [0.0, 0.55, 1.0] {
            var p = SolverParams()
            p.smoothness = smoothness
            var solver = CropSolver(frameSize: frame, params: p)
            solver.mode = .follow
            let maxSpeed = p.maxSpeedFraction * Double(frame.height)
            var rng = SplitMix64(state: 99)
            var prev: CGPoint?
            var t = 0.0
            var target = CGPoint(x: 1080, y: 1400)
            while t < 30 {
                // Steps every 0.5 s, small enough that the face constraint never forces a jump.
                if Int(t * 30) % 15 == 0 {
                    target = CGPoint(x: 1080 + Double.random(in: -250...250, using: &rng),
                                     y: 1400 + Double.random(in: -250...250, using: &rng))
                }
                let face = CGRect(x: target.x - 120, y: target.y - 150, width: 240, height: 300)
                let w = solver.step(time: t, tracking: TrackingSnapshot(time: t, face: face, shoulderMid: nil), energy: 0)
                if let pr = prev {
                    let v = hypot(Double(w.center.x - pr.x), Double(w.center.y - pr.y)) / dt
                    XCTAssertLessThanOrEqual(v, maxSpeed + 1e-6, "smoothness \(smoothness)")
                }
                prev = w.center
                t += dt
            }
        }
    }

    func testSpringCapsSpeedOnHugeStep() {
        var s = SpringVector(position: .zero)
        for _ in 0..<60 {
            let before = s.position
            s.step(toward: CGPoint(x: 10_000, y: 0), omega: 20, maxSpeed: 500, dt: dt)
            let moved = hypot(Double(s.position.x - before.x), Double(s.position.y - before.y))
            XCTAssertLessThanOrEqual(moved, 500 * dt + 1e-9)
        }
    }

    func testDeadZoneIgnoresSmallBobs() {
        var p = SolverParams()
        p.deadZone = 0.05
        var solver = CropSolver(frameSize: frame, params: p)
        var t = 0.0
        // Settle on a still face.
        let base = CGRect(x: 960, y: 1100, width: 240, height: 300)
        var w = solver.step(time: t, tracking: TrackingSnapshot(time: t, face: base, shoulderMid: nil), energy: 0)
        for _ in 0..<300 {
            t += dt
            w = solver.step(time: t, tracking: TrackingSnapshot(time: t, face: base, shoulderMid: nil), energy: 0)
        }
        let settled = w.center
        // 4 Hz head bob of +-20 px (well inside the dead zone): frame should barely move.
        var maxDrift = 0.0
        for _ in 0..<90 {
            t += dt
            let bob = 20 * sin(2 * .pi * 4 * t)
            let f = base.offsetBy(dx: bob, dy: bob)
            w = solver.step(time: t, tracking: TrackingSnapshot(time: t, face: f, shoulderMid: nil), energy: 0)
            maxDrift = max(maxDrift, hypot(Double(w.center.x - settled.x), Double(w.center.y - settled.y)))
        }
        XCTAssertLessThan(maxDrift, 6, "head bob leaked through the dead zone")
    }

    func testLostTrackingHoldsThenEasesToCentre() {
        var solver = CropSolver(frameSize: frame)
        var t = 0.0
        let face = CGRect(x: 300, y: 900, width: 260, height: 320)
        var w = solver.step(time: t, tracking: nil, energy: 0)
        for _ in 0..<150 {
            t += dt
            w = solver.step(time: t, tracking: TrackingSnapshot(time: t, face: face, shoulderMid: nil), energy: 0)
        }
        let held = w.center
        let lostAt = t
        // Within the hold window the frame stays put.
        while t < lostAt + 0.9 {
            t += dt
            w = solver.step(time: t, tracking: nil, energy: 0)
        }
        XCTAssertLessThan(hypot(Double(w.center.x - held.x), Double(w.center.y - held.y)), 30)
        // Then it drifts home slowly (no jump).
        var prev = w.center
        while t < lostAt + 8 {
            t += dt
            w = solver.step(time: t, tracking: nil, energy: 0)
            XCTAssertLessThan(hypot(Double(w.center.x - prev.x), Double(w.center.y - prev.y)), 40)
            prev = w.center
        }
        XCTAssertLessThan(hypot(Double(w.center.x - 1080), Double(w.center.y - 1920)), 120)
    }

    func testBeatPunchPeaksJustAfterBeat() {
        var solver = CropSolver(frameSize: frame)
        solver.beats = [Beat(time: 1.0, strength: 1)]
        XCTAssertEqual(solver.beatPulse(songTime: 0.99), 0, accuracy: 1e-9)
        var best = (t: 0.0, v: 0.0)
        for i in 0..<600 {
            let st = 1.0 + Double(i) / 1000
            let v = solver.beatPulse(songTime: st)
            if v > best.v { best = (st, v) }
        }
        XCTAssertLessThan(best.t - 1.0, 0.06)
        XCTAssertGreaterThan(best.v, 0.8)
        XCTAssertLessThan(solver.beatPulse(songTime: 1.6), 0.05)
    }

    func testBounceDoesNotHoldZoomOnSustainedMotion() {
        var solver = CropSolver(frameSize: frame)
        solver.mode = .bounce
        let face = CGRect(x: 960, y: 1100, width: 300, height: 360)
        var t = 0.0
        var maxLateZoom = 0.0
        // Nonstop fast rapping: energy pinned near max for 6 s.
        while t < 6 {
            let e = 0.9 + 0.1 * sin(t * 20)
            let w = solver.step(time: t, tracking: TrackingSnapshot(time: t, face: face, shoulderMid: nil), energy: e)
            if t > 2 { maxLateZoom = max(maxLateZoom, w.zoom) }
            t += dt
        }
        XCTAssertLessThan(maxLateZoom, 1.01, "sustained motion must not keep the frame zoomed in")
    }

    func testBouncePunchIsQuickAndCannotStack() {
        var p = SolverParams()
        p.bounceStrength = 1
        p.zoomDecay = 0.4
        var solver = CropSolver(frameSize: frame, params: p)
        solver.mode = .bounce
        let face = CGRect(x: 960, y: 1100, width: 300, height: 360)
        var t = 0.0
        func step(_ e: Double) -> CropWindow {
            let w = solver.step(time: t, tracking: TrackingSnapshot(time: t, face: face, shoulderMid: nil), energy: e)
            t += dt
            return w
        }
        for _ in 0..<60 { _ = step(0.05) }   // calm
        var peak = 0.0
        var punches = 0
        var wasZoomed = false
        let hitAt = t
        var backAt: Double?
        // A sudden hand throw, then calm again.
        for i in 0..<60 {
            let w = step(i < 6 ? 1.0 : 0.05)
            peak = max(peak, w.zoom)
            if w.zoom > 1.02, !wasZoomed { punches += 1; wasZoomed = true }
            if w.zoom < 1.005, wasZoomed, backAt == nil { backAt = t }
        }
        XCTAssertGreaterThan(peak, 1.05, "a spike should punch in")
        XCTAssertLessThanOrEqual(peak, 1 + CropSolver.bouncePunchMax + 1e-9)
        XCTAssertNotNil(backAt)
        XCTAssertLessThan((backAt ?? 99) - hitAt, 0.7, "punch must ease straight back out")
        XCTAssertEqual(punches, 1, "one hit, one punch")
    }

    /// Production smoothness: with a smoothly moving performer and busy hands, no channel
    /// may jump from one frame to the next (Beat Sync's deliberate micro-shake excluded).
    func testNoFrameToFrameJumps() {
        for mode in [CaptureMode.follow, .bounce, .pushIn] {
            var solver = CropSolver(frameSize: frame, params: hotParams())
            solver.mode = mode
            solver.startTake(at: 0)
            var t = 0.0
            var prev: CropWindow?
            var prevVel: CGVector?
            var maxDZoom = 0.0, maxDAngle = 0.0, maxAccel = 0.0
            while t < 15 {
                // Head sways side to side and bobs; hands throw a hit every ~1.3 s.
                let fx = 1080 + 260 * sin(t * 1.3) + 40 * sin(t * 7)
                let fy = 1250 + 120 * sin(t * 0.9) + 30 * sin(t * 9)
                let face = CGRect(x: fx - 170, y: fy - 200, width: 340, height: 400)
                let hit = fmod(t, 1.3) < 0.15
                let energy = hit ? 1.0 : 0.3 + 0.2 * sin(t * 5)
                let w = solver.step(time: t, tracking: TrackingSnapshot(time: t, face: face, shoulderMid: nil), energy: energy)
                if let p = prev, t > 0.4 {
                    maxDZoom = max(maxDZoom, abs(w.zoom - p.zoom))
                    maxDAngle = max(maxDAngle, abs(w.angle - p.angle) * 180 / .pi)
                    let v = CGVector(dx: (w.center.x - p.center.x) / dt, dy: (w.center.y - p.center.y) / dt)
                    if let pv = prevVel {
                        maxAccel = max(maxAccel, hypot(Double(v.dx - pv.dx), Double(v.dy - pv.dy)) / dt)
                    }
                    prevVel = v
                }
                prev = w
                t += dt
            }
            XCTAssertLessThan(maxDZoom, 0.06, "\(mode): zoom jumped \(maxDZoom) in one frame")
            XCTAssertLessThan(maxDAngle, 0.25, "\(mode): roll jumped \(maxDAngle)° in one frame")
            // 4 frame heights per second squared: a hard cut or snap would be far above this.
            XCTAssertLessThan(maxAccel, 4 * Double(frame.height), "\(mode): position jerked (\(maxAccel) px/s²)")
        }
    }

    func testFramingHeightMovesTheShot() {
        func settledCenterY(headroom: Double) -> Double {
            var p = SolverParams()
            p.headroom = headroom
            var solver = CropSolver(frameSize: frame, params: p)
            // Face in the upper-middle of the camera view, so nothing is pinned.
            let face = CGRect(x: 930, y: 1300, width: 300, height: 360)
            var w = solver.step(time: 0, tracking: TrackingSnapshot(time: 0, face: face, shoulderMid: nil), energy: 0)
            var t = 0.0
            while t < 6 { t += dt; w = solver.step(time: t, tracking: TrackingSnapshot(time: t, face: face, shoulderMid: nil), energy: 0) }
            return Double(w.center.y)
        }
        let low = settledCenterY(headroom: 0.0), high = settledCenterY(headroom: 0.25)
        // 0.25 x crop height (0.75 x 3840 = 2880) = 720 px; allow for the dead zone.
        XCTAssertGreaterThan(high - low, 500, "Framing height should move the crop down (more body)")
    }

    func testIntroStartsWithMotion() {
        var solver = CropSolver(frameSize: frame)
        solver.startTake(at: 0)
        let first = solver.step(time: 0, tracking: nil, energy: 0)
        let later = solver.step(time: 0.1, tracking: nil, energy: 0)
        var settled = later
        var t = 0.1
        while t < 1.0 { t += dt; settled = solver.step(time: t, tracking: nil, energy: 0) }
        XCTAssertGreaterThan(first.zoom, 1.05, "frame 0 opens on the intro zoom")
        XCTAssertGreaterThan(first.zoom, later.zoom)
        XCTAssertGreaterThan(later.zoom, settled.zoom - 1e-9)
        XCTAssertEqual(settled.zoom, 1, accuracy: 1e-3)
    }
}

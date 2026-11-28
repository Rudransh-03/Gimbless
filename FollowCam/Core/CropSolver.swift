import CoreGraphics
import Foundation

enum CaptureMode: String, CaseIterable, Identifiable {
    case follow, bounce, beatSync, pushIn
    var id: String { rawValue }
    var title: String {
        switch self {
        case .follow: return "Follow"
        case .bounce: return "Bounce"
        case .beatSync: return "Beat Sync"
        case .pushIn: return "Push-In"
        }
    }
}

/// What the tracker knows about the subject at one moment. Source pixels, top-left origin,
/// upright portrait frame.
struct TrackingSnapshot: Equatable {
    var time: Double
    var face: CGRect?
    var shoulderMid: CGPoint?
}

struct Beat: Equatable {
    var time: Double      // seconds from song start
    var strength: Double  // 0...1
}

/// Output of the solver: a rotated 9:16 window inside the source frame.
struct CropWindow: Equatable {
    var center: CGPoint
    var size: CGSize
    var angle: Double      // radians, positive = counter-clockwise on screen
    var zoom: Double       // relative to the base window (1 = base)

    /// Corners of the rotated rect in source pixels.
    var corners: [CGPoint] {
        let c = cos(angle), s = sin(angle)
        let hw = Double(size.width) / 2, hh = Double(size.height) / 2
        return [(-hw, -hh), (hw, -hh), (hw, hh), (-hw, hh)].map { p in
            CGPoint(x: Double(center.x) + p.0 * c - p.1 * s,
                    y: Double(center.y) + p.0 * s + p.1 * c)
        }
    }

    /// True if `point` lies inside the rotated window.
    func contains(_ point: CGPoint, tolerance: Double = 0.5) -> Bool {
        let dx = Double(point.x - center.x), dy = Double(point.y - center.y)
        let c = cos(angle), s = sin(angle)
        let lx = dx * c + dy * s
        let ly = -dx * s + dy * c
        return abs(lx) <= Double(size.width) / 2 + tolerance && abs(ly) <= Double(size.height) / 2 + tolerance
    }
}

/// Tunables for the solver. Pure values so tests can build them directly.
struct SolverParams: Equatable {
    var smoothness: Double = 0.55        // 0 = snappy, 1 = very floaty
    var deadZone: Double = 0.04          // fraction of crop height
    var cropSize: Double = 0.75          // fraction of the largest 9:16 window in the frame
    var bounceStrength: Double = 0.6     // 0...2
    var wobbleDegrees: Double = 1.2      // 0...3
    var zoomDecay: Double = 0.4          // seconds, how long a bounce punch takes to ease out
    var beatPunch: Double = 0.6          // 0...1
    var pushInSeconds: Double = 15       // ramp length, then hold
    var maxZoom: Double = 1.5
    var maxUpscale: Double = 1.2         // output px per source px we accept before it gets soft
    var outputHeight: Double = 1920
    var headroom: Double = 0.12          // "Framing height": crop centre sits this far (x crop height) below the face

    static let aspect: Double = 9.0 / 16.0

    /// Spring stiffness for the follow, from the smoothness slider.
    var followOmega: Double { lerp(9.0, 1.8, clamp(smoothness, 0, 1)) }
    /// Max follow speed in source heights per second.
    var maxSpeedFraction: Double { lerp(1.4, 0.45, clamp(smoothness, 0, 1)) }
}

/// Smooths the crop centre and scale and layers the mode effects on top.
/// Everything is driven by explicit timestamps, so it is deterministic and unit-testable.
struct CropSolver {
    let frameSize: CGSize
    var params: SolverParams
    var mode: CaptureMode = .follow
    var beats: [Beat] = []

    /// Set when a take starts (same clock as `step(time:)`). Song time 0 == this time.
    private(set) var recordStart: Double?

    private var spring: SpringVector
    private var goal: CGPoint
    private var zoomSpring = SpringScalar(value: 1)
    private var bounceEnv = Envelope()
    // Bounce punches: fire on sudden energy spikes only, never on sustained motion.
    private var energySlow = Envelope()
    private var punchStart = -Double.infinity
    private var punchAmp = 0.0

    // Output stage: every effect channel goes through its own critically damped spring,
    // so zoom, roll and sway always move in smooth curves (no frame-to-frame jumps).
    private var zoomOut = SpringScalar(value: 1)
    private var angleOut = SpringScalar(value: 0)
    private var swayOut = SpringVector(position: .zero)
    private var snapZoomOut = false
    static let zoomOutOmega = 22.0
    static let angleOutOmega = 12.0
    static let swayOutOmega = 10.0

    static let bouncePunchMax = 0.25     // zoom added by a full-strength bounce punch
    static let beatPunchMax = 0.12       // zoom added by a full-strength beat punch
    static let punchCooldown = 0.6
    static let maxRoll = 3.0 * .pi / 180
    static let spikeThreshold = 0.22
    private var lastTime: Double?
    private var lastGoodTime: Double?
    private var lastHeight: Double

    // Face measurement: One Euro de-jitter at Vision rate, then a fast spring that
    // interpolates it every rendered frame so nothing downstream moves in steps.
    private var lastObsTime: Double?
    private var measuredFace: CGRect?
    private var measuredShoulderX: Double?
    private var fx = OneEuroFilter(minCutoff: 1.5, beta: 0.01)
    private var fy = OneEuroFilter(minCutoff: 1.5, beta: 0.01)
    private var fw = OneEuroFilter(minCutoff: 0.8, beta: 0.005)
    private var fh = OneEuroFilter(minCutoff: 0.8, beta: 0.005)
    private var faceCenter: SpringVector?
    private var faceSize = SpringScalar(value: 0)
    private var shoulderX: SpringScalar?
    static let faceOmega = 16.0

    static let introLength = 0.3
    static let lostHold = 1.0
    static let staleAfter = 0.35

    init(frameSize: CGSize, params: SolverParams = SolverParams()) {
        self.frameSize = frameSize
        self.params = params
        let mid = CGPoint(x: frameSize.width / 2, y: frameSize.height / 2)
        spring = SpringVector(position: mid)
        goal = mid
        lastHeight = 0
        lastHeight = baseCropHeight
    }

    // MARK: geometry

    var maxCropHeight: Double {
        min(Double(frameSize.height), Double(frameSize.width) / SolverParams.aspect)
    }

    var baseCropHeight: Double { maxCropHeight * clamp(params.cropSize, 0.3, 1.0) }

    /// Zoom cap: 1.5x of the base window, but never so tight that the 1080x1920 output gets soft.
    var zoomCap: Double {
        let sharpLimit = baseCropHeight / (params.outputHeight / params.maxUpscale)
        return max(1.0, min(params.maxZoom, sharpLimit))
    }

    var minZoom: Double { baseCropHeight / maxCropHeight }

    var center: CGPoint { CGPoint(x: frameSize.width / 2, y: frameSize.height / 2) }

    // MARK: control

    mutating func startTake(at time: Double) {
        recordStart = time
        snapZoomOut = true   // frame 0 opens exactly on the intro zoom
    }
    mutating func endTake() { recordStart = nil }

    // MARK: step

    mutating func step(time: Double, tracking: TrackingSnapshot?, energy: Double) -> CropWindow {
        let dt = lastTime.map { clamp(time - $0, 0, 0.1) } ?? 0
        lastTime = time

        let takeTime = recordStart.map { time - $0 }
        let pushProgress = (mode == .pushIn) ? smoothstep((takeTime ?? 0) / max(params.pushInSeconds, 0.5)) : 0

        // 1. Face: filter new Vision results, interpolate every frame.
        var rawFace: CGRect?
        if let t = tracking, let f = t.face, time - t.time <= Self.staleAfter {
            rawFace = f
            if t.time != lastObsTime {
                lastObsTime = t.time
                let cx = fx.filter(Double(f.midX), time: t.time)
                let cy = fy.filter(Double(f.midY), time: t.time)
                let w = fw.filter(Double(f.width), time: t.time)
                let h = fh.filter(Double(f.height), time: t.time)
                measuredFace = CGRect(x: cx - w / 2, y: cy - h / 2, width: w, height: h)
                measuredShoulderX = t.shoulderMid.map { Double($0.x) }
            }
        }
        var smoothFace: CGRect?
        if let m = measuredFace, rawFace != nil || (lastGoodTime.map { time - $0 <= Self.lostHold } ?? false) {
            let target = CGPoint(x: m.midX, y: m.midY)
            if faceCenter == nil {
                faceCenter = SpringVector(position: target)
                faceSize = SpringScalar(value: Double(m.height))
            }
            faceCenter!.step(toward: target, omega: Self.faceOmega, maxSpeed: .infinity, dt: dt)
            faceSize.step(toward: Double(m.height), omega: Self.faceOmega, dt: dt)
            let h = faceSize.value
            let w = h * Double(m.width) / max(Double(m.height), 1)
            let c = faceCenter!.position
            smoothFace = CGRect(x: Double(c.x) - w / 2, y: Double(c.y) - h / 2, width: w, height: h)
            if let sx = measuredShoulderX {
                if shoulderX == nil { shoulderX = SpringScalar(value: sx) }
                shoulderX!.step(toward: sx, omega: Self.faceOmega, dt: dt)
            }
        }

        // 2. Anchor + dead zone -> goal.
        if rawFace != nil, let f = smoothFace {
            lastGoodTime = time
            var ax = Double(f.midX)
            if let sx = shoulderX?.value, measuredShoulderX != nil { ax = 0.7 * ax + 0.3 * sx }
            let headroom = params.headroom * (1 - 0.7 * pushProgress)
            let ay = clamp(Double(f.midY) + headroom * lastHeight, 0, Double(frameSize.height))
            moveGoal(toward: CGPoint(x: ax, y: ay), dt: dt)
        } else if let lg = lastGoodTime, time - lg > Self.lostHold {
            // Lost: we held the last window for a second, now drift slowly home.
            let k = 1 - exp(-dt / 1.5)
            goal = CGPoint(x: goal.x + (center.x - goal.x) * k, y: goal.y + (center.y - goal.y) * k)
            measuredFace = nil
            measuredShoulderX = nil
            faceCenter = nil
            shoulderX = nil
            fx.reset(); fy.reset(); fw.reset(); fh.reset()
        } else if lastGoodTime == nil {
            goal = center
        }

        // 3. Zoom: base (push-in) through a spring, effects added on top.
        let cap = zoomCap
        let pushZoom = 1 + pushProgress * (min(1.35, cap) - 1)
        zoomSpring.step(toward: pushZoom, omega: 4.0, dt: dt)

        var zoomFx = 0.0
        var angle = 0.0
        var sway = CGVector.zero
        var shakeAngle = 0.0
        var shake = CGVector.zero
        let e = clamp(energy, 0, 1)
        let swayScale = lastHeight

        if mode == .bounce {
            // Sustained energy drives the wobble and sway (the "handheld" motion).
            bounceEnv.step(toward: e, attack: 0.25, release: 0.9, dt: dt)
            let b = bounceEnv.value
            // Zoom only punches on a sudden jump above the recent average, with a cooldown,
            // and always eases straight back out. Constant fast movement raises the average
            // too, so it can't hold the frame zoomed in.
            energySlow.step(toward: e, attack: 0.7, release: 0.7, dt: dt)
            let spike = e - energySlow.value
            if spike > Self.spikeThreshold, time - punchStart > Self.punchCooldown {
                punchStart = time
                punchAmp = clamp((spike - Self.spikeThreshold) / 0.4 + 0.35, 0.35, 1)
            }
            zoomFx += params.bounceStrength * punchAmp * bouncePunch(time - punchStart) * Self.bouncePunchMax
            angle += params.wobbleDegrees * .pi / 180 * b * smoothNoise(time, seed: 0.4)
            let amp = 0.0525 * params.bounceStrength * b * swayScale
            sway.dx += amp * smoothNoise(time * 1.1, seed: 1.7)
            sway.dy += amp * smoothNoise(time * 0.9, seed: 3.1)   // vertical bounce as big as horizontal
        } else {
            bounceEnv.step(toward: 0, attack: 0.08, release: 0.5, dt: dt)
            energySlow.step(toward: e, attack: 0.7, release: 0.7, dt: dt)
        }

        if mode == .beatSync, let tt = takeTime, !beats.isEmpty {
            let p = beatPulse(songTime: tt)
            zoomFx += params.beatPunch * p * Self.beatPunchMax
            let shakeAmt = params.beatPunch * p
            shakeAngle += 0.7 * .pi / 180 * shakeAmt * sin(2 * .pi * 7.3 * time + 0.5)
            let amp = 0.012 * shakeAmt * swayScale
            shake.dx += amp * sin(2 * .pi * 9.1 * time)
            shake.dy += amp * sin(2 * .pi * 8.3 * time + 1.3)
        }

        if let tt = takeTime, tt >= 0, tt < Self.introLength {
            // Motion from frame 1: open slightly tight and settle out.
            let k = 1 - smoothstep(tt / Self.introLength)
            zoomFx += 0.06 * k
        }

        // Output springs.
        let maxAngle = Self.maxRoll
        let zoomTarget = clamp(zoomSpring.value + zoomFx, 1.0, cap)
        if snapZoomOut {
            zoomOut = SpringScalar(value: zoomTarget)
            snapZoomOut = false
        }
        zoomOut.step(toward: zoomTarget, omega: Self.zoomOutOmega, dt: dt)
        angleOut.step(toward: clamp(angle, -maxAngle, maxAngle), omega: Self.angleOutOmega, dt: dt)
        swayOut.step(toward: CGPoint(x: sway.dx, y: sway.dy), omega: Self.swayOutOmega, maxSpeed: .infinity, dt: dt)
        angle = clamp(angleOut.value + shakeAngle, -maxAngle, maxAngle)
        sway = CGVector(dx: swayOut.position.x + shake.dx, dy: swayOut.position.y + shake.dy)
        var zoom = clamp(zoomOut.value, 1.0, cap)

        // 4. Soft framing on the smoothed face: zoom out just enough for it to fit with
        //    comfortable margins, and steer the goal so the face stays inside. Because this
        //    works on the interpolated face and goes through the spring, it moves smoothly.
        let soft = smoothFace.map { Self.pad($0, side: 0.14, top: 0.28, bottom: 0.14) }
        // Resting zoom (no punches): effects only ever shrink the window from here.
        var restZoom = clamp(zoomSpring.value, 1.0, cap)
        if let pf = soft {
            let needH = max(Double(pf.height) / 0.92, Double(pf.width) / SolverParams.aspect / 0.92)
            let faceLimit = baseCropHeight / needH
            zoom = max(minZoom, min(zoom, faceLimit))
            restZoom = max(minZoom, min(restZoom, faceLimit))
            let h = baseCropHeight / zoom, w = h * SolverParams.aspect
            let hw = w / 2, hh = h / 2
            var g = goal
            let xLo = Double(pf.maxX) - hw, xHi = Double(pf.minX) + hw
            let yLo = Double(pf.maxY) - hh, yHi = Double(pf.minY) + hh
            g.x = xLo <= xHi ? clamp(Double(g.x), xLo, xHi) : Double(pf.midX)
            g.y = yLo <= yHi ? clamp(Double(g.y), yLo, yHi) : Double(pf.midY)
            // Never chase a centre the frame can't hold.
            g.x = clamp(Double(g.x), hw, Double(frameSize.width) - hw)
            g.y = clamp(Double(g.y), hh, Double(frameSize.height) - hh)
            goal = g
        }

        // 5. Gimbal-style follow.
        let maxSpeed = params.maxSpeedFraction * Double(frameSize.height)
        spring.step(toward: goal, omega: params.followOmega, maxSpeed: maxSpeed, dt: dt)

        // 6. Soft edges: ease into the frame edges and the face limits instead of hitting them,
        //    so a window growing back out after a punch (or a sway near an edge) glides.
        let raw = CGPoint(x: spring.position.x + sway.dx, y: spring.position.y + sway.dy)
        let desired = softEdges(raw, frameZoom: min(restZoom, zoom), zoom: zoom, angle: angle, face: soft)

        // 7. Hard safety net: frame bounds, and the raw (latest) face box with a thin margin.
        let hard = rawFace.map { Self.pad($0, side: 0.03, top: 0.06, bottom: 0.03) }
        let window = fit(center: desired, zoom: zoom, angle: angle, paddedFace: hard)

        // Feed any correction back into the spring position. Only drop the velocity
        // component that pushes into the wall, so momentum is kept (no stop-start).
        let cx = Double(window.center.x - desired.x), cy = Double(window.center.y - desired.y)
        if cx != 0 || cy != 0 {
            spring.position.x += cx
            spring.position.y += cy
            if cx * Double(spring.velocity.dx) < 0 { spring.velocity.dx = 0 }
            if cy * Double(spring.velocity.dy) < 0 { spring.velocity.dy = 0 }
        }
        lastHeight = Double(window.size.height)
        return window
    }

    /// Frame edges use the resting window size and the mode's largest tilt, so they stay put
    /// while punches and wobble play on top (a punch only ever shrinks the window).
    /// Face limits use the live size, so a punch never zooms the face out of frame.
    /// Largest roll the current mode can produce; frame edges only reserve room for that.
    private var rollBound: Double {
        switch mode {
        case .bounce: return min(Self.maxRoll, params.wobbleDegrees * .pi / 180)
        case .beatSync: return 0.7 * .pi / 180
        default: return 0
        }
    }

    private func softEdges(_ p: CGPoint, frameZoom: Double, zoom: Double, angle: Double, face: CGRect?) -> CGPoint {
        var x = Double(p.x), y = Double(p.y)
        if let pf = face {
            let h = baseCropHeight / zoom, w = h * SolverParams.aspect
            let hw = w / 2, hh = h / 2
            let c = cos(angle), s = abs(sin(angle))
            let a = hw * c - hh * s, b = hh * c - hw * s
            let margin = 0.035 * h
            x = softClamp(x, Double(pf.maxX) - a, Double(pf.minX) + a, margin)
            y = softClamp(y, Double(pf.maxY) - b, Double(pf.minY) + b, margin)
        }
        // Frame edges last: they win.
        let h = baseCropHeight / frameZoom, w = h * SolverParams.aspect
        let hw = w / 2, hh = h / 2
        let c = cos(rollBound), s = sin(rollBound)
        let ex = hw * c + hh * s, ey = hw * s + hh * c
        let margin = 0.035 * h
        x = softClamp(x, ex, Double(frameSize.width) - ex, margin)
        y = softClamp(y, ey, Double(frameSize.height) - ey, margin)
        return CGPoint(x: x, y: y)
    }

    static func pad(_ f: CGRect, side: Double, top: Double, bottom: Double) -> CGRect {
        let w = Double(f.width), h = Double(f.height)
        return CGRect(x: Double(f.minX) - side * w, y: Double(f.minY) - top * h,
                      width: w * (1 + 2 * side), height: h * (1 + top + bottom))
    }

    /// Vertical dead zone as a fraction of the horizontal one: head moves up and down are
    /// smaller than side to side, so the frame follows them sooner.
    static let verticalDeadZone = 0.4

    /// Soft, oval dead zone: the goal only moves by the part of the error outside the zone,
    /// and drifts in slowly inside it so the subject doesn't stay parked off-centre.
    private mutating func moveGoal(toward target: CGPoint, dt: Double) {
        let dx = Double(target.x - goal.x), dy = Double(target.y - goal.y)
        let ey = dy / Self.verticalDeadZone
        let r = hypot(dx, ey)
        let dz = params.deadZone * lastHeight
        if r > dz, r > 0 {
            let k = (r - dz) / r
            goal = CGPoint(x: Double(goal.x) + dx * k, y: Double(goal.y) + dy * k)
        } else if dt > 0 {
            let kx = 1 - exp(-dt / 2.5)
            let ky = 1 - exp(-dt / 1.2)
            goal = CGPoint(x: Double(goal.x) + dx * kx, y: Double(goal.y) + dy * ky)
        }
    }

    /// Sum of beat punches active at `songTime`: fast attack, ~0.2 s decay.
    func beatPulse(songTime: Double) -> Double {
        guard !beats.isEmpty, songTime >= 0 else { return 0 }
        // Binary search for the last beat <= songTime.
        var lo = 0, hi = beats.count - 1, idx = -1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if beats[mid].time <= songTime { idx = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        var total = 0.0
        var i = idx
        while i >= 0 {
            let d = songTime - beats[i].time
            if d > 0.6 { break }
            total += beats[i].strength * Self.punchShape(d)
            i -= 1
        }
        return clamp(total, 0, 1)
    }

    /// Bounce punch: eased ~90 ms in (ease-out cubic), then eased out over `zoomDecay` s.
    func bouncePunch(_ d: Double) -> Double {
        guard d >= 0, d.isFinite else { return 0 }
        let out = clamp(params.zoomDecay, 0.2, 1.0)
        let attack = 0.09
        if d < attack {
            let x = d / attack
            return 1 - (1 - x) * (1 - x) * (1 - x)
        }
        let k = (d - attack) / out
        return k >= 1 ? 0 : 1 - smoothstep(k)
    }

    static func punchShape(_ d: Double) -> Double {
        guard d >= 0 else { return 0 }
        return 1.15 * (1 - exp(-d / 0.012)) * exp(-d / 0.16)
    }

    // MARK: constraints

    /// Places a window of the given zoom/angle as close to `center` as possible while
    /// keeping it inside the frame and keeping `paddedFace` fully inside it.
    /// Priority: frame bounds > face inside > rotation > zoom.
    func fit(center desired: CGPoint, zoom requestedZoom: Double, angle requestedAngle: Double, paddedFace face: CGRect?) -> CropWindow {
        let W = Double(frameSize.width), H = Double(frameSize.height)
        var zoom = max(requestedZoom, minZoom)
        var angle = requestedAngle

        var padded: CGRect?
        if let r = face {
            let clipped = r.intersection(CGRect(origin: .zero, size: frameSize))
            padded = clipped.isNull || clipped.isEmpty ? nil : clipped
        }
        var useFace = padded != nil
        let eps = 1e-6

        var result = CropWindow(center: center, size: .zero, angle: 0, zoom: zoom)
        for _ in 0..<8 {
            let h = baseCropHeight / zoom
            let w = h * SolverParams.aspect
            let c = cos(angle), s = abs(sin(angle))
            let hw = w / 2, hh = h / 2
            // Axis-aligned bounding box of the rotated window must stay in the frame.
            let ex = hw * c + hh * s, ey = hw * s + hh * c
            if (ex > W / 2 + eps || ey > H / 2 + eps), angle != 0 { angle = 0; continue }
            var xLo = ex, xHi = W - ex, yLo = ey, yHi = H - ey

            if useFace, let pf = padded {
                // Largest axis-aligned box guaranteed to sit inside the rotated window.
                let a = hw * c - hh * s, b = hh * c - hw * s
                let needW = Double(pf.width) / 2, needH = Double(pf.height) / 2
                if a + eps < needW || b + eps < needH {
                    if angle != 0 { angle = 0; continue }
                    // Widen the window just enough for the face, if the frame allows it.
                    let scale = max(needW / max(a, 1), needH / max(b, 1)) * (1 + 1e-6)
                    let newZoom = zoom / scale
                    if newZoom >= minZoom { zoom = newZoom; continue }
                    if zoom > minZoom { zoom = minZoom; continue }
                    useFace = false  // face bigger than the whole usable frame
                } else {
                    let nxLo = max(xLo, Double(pf.maxX) - a), nxHi = min(xHi, Double(pf.minX) + a)
                    let nyLo = max(yLo, Double(pf.maxY) - b), nyHi = min(yHi, Double(pf.minY) + b)
                    if nxLo > nxHi + eps || nyLo > nyHi + eps {
                        if angle != 0 { angle = 0; continue }
                    } else {
                        xLo = nxLo; xHi = max(nxLo, nxHi)
                        yLo = nyLo; yHi = max(nyLo, nyHi)
                    }
                }
            }
            let cx = xLo <= xHi ? clamp(Double(desired.x), xLo, xHi) : W / 2
            let cy = yLo <= yHi ? clamp(Double(desired.y), yLo, yHi) : H / 2
            result = CropWindow(center: CGPoint(x: cx, y: cy), size: CGSize(width: w, height: h), angle: angle, zoom: zoom)
            return result
        }
        // Not reachable in practice; return an unrotated, in-bounds window.
        let h = baseCropHeight / zoom, w = h * SolverParams.aspect
        result = CropWindow(center: CGPoint(x: clamp(Double(desired.x), w / 2, W - w / 2),
                                            y: clamp(Double(desired.y), h / 2, H - h / 2)),
                            size: CGSize(width: w, height: h), angle: 0, zoom: zoom)
        return result
    }
}

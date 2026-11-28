import CoreGraphics
import Foundation

/// One Vision result reduced to the points that matter for energy. Source pixels.
struct EnergyObservation {
    var time: Double
    var faceCenter: CGPoint?
    var faceHeight: Double?
    /// Per detected hand, fixed order: wrist, thumb, index, middle, ring, little tips.
    /// nil where the landmark was not confident.
    var hands: [[CGPoint?]] = []
    /// Body pose joints, nil when not confident.
    var leftWrist: CGPoint?
    var rightWrist: CGPoint?
    var leftElbow: CGPoint?
    var rightElbow: CGPoint?
}

/// Turns hand / arm motion into a 0...1 "energy" signal. Energy never moves the crop anchor;
/// it only scales zooms and wobble. Falls back hands -> wrists/elbows -> face, and decays
/// smoothly to zero when nothing fresh arrives.
struct MotionEnergy {
    enum Source: String { case hands, body, face, none }

    var sensitivity: Double = 1.0
    private(set) var target: Double = 0
    private(set) var value: Double = 0
    private(set) var source: Source = .none

    private var prev: EnergyObservation?
    private var lastIngest: Double?
    private var lastStep: Double?

    /// Speeds (face heights per second) that count as full energy.
    static let handFull = 6.0
    static let bodyFull = 5.0
    static let faceFull = 1.6
    static let maxGap = 0.2

    mutating func ingest(_ obs: EnergyObservation, frameHeight: Double) {
        defer { prev = obs; lastIngest = obs.time }
        guard let p = prev else { return }
        let dt = obs.time - p.time
        guard dt > 0.005, dt <= Self.maxGap else { return }
        let scale = max(obs.faceHeight ?? p.faceHeight ?? frameHeight * 0.15, 1)

        func speed(_ a: CGPoint?, _ b: CGPoint?) -> Double? {
            guard let a, let b else { return nil }
            let v = hypot(Double(b.x - a.x), Double(b.y - a.y)) / dt / scale
            return min(v, 25) // a "teleport" is a mismatched detection, not real motion
        }

        var raw: Double?
        var src: Source = .none

        // Hands: match each current hand to the nearest previous hand by its first point (wrist).
        if !obs.hands.isEmpty, !p.hands.isEmpty {
            var best = 0.0
            var found = false
            for hand in obs.hands {
                guard let ref = handRef(hand) else { continue }
                guard let match = p.hands.min(by: { dist(handRef($0), ref) < dist(handRef($1), ref) }),
                      dist(handRef(match), ref) / scale < 3 else { continue }
                var sum = 0.0
                var n = 0
                for i in 0..<min(hand.count, match.count) {
                    if let v = speed(match[i], hand[i]) { sum += v; n += 1 }
                }
                guard n > 0 else { continue }
                best = max(best, sum / Double(n))
                found = true
            }
            if found { raw = best / Self.handFull; src = .hands }
        }

        if raw == nil {
            let joints = [speed(p.leftWrist, obs.leftWrist), speed(p.rightWrist, obs.rightWrist)].compactMap { $0 }
            let elbows = [speed(p.leftElbow, obs.leftElbow), speed(p.rightElbow, obs.rightElbow)].compactMap { $0 }
            if !joints.isEmpty || !elbows.isEmpty {
                let w = joints.max() ?? 0
                let e = (elbows.max() ?? 0) * 0.6
                raw = max(w, e) / Self.bodyFull
                src = .body
            }
        }

        if raw == nil, let v = speed(p.faceCenter, obs.faceCenter) {
            raw = v / Self.faceFull
            src = .face
        }

        if let r = raw {
            target = clamp(r * sensitivity, 0, 1)
            source = src
        }
    }

    /// Advance the smoothed value to `time`. Call once per rendered frame.
    mutating func step(time: Double) -> Double {
        let dt = lastStep.map { clamp(time - $0, 0, 0.1) } ?? 0
        lastStep = time
        guard dt > 0 else { return value }

        // Stale input: let the target fall away instead of freezing at the last value.
        if let li = lastIngest, time - li > 0.25 {
            target *= exp(-dt / 0.3)
            source = .none
        } else if lastIngest == nil {
            target = 0
        }

        let tau = target > value ? 0.06 : 0.35
        var next = value + (target - value) * (1 - exp(-dt / tau))
        // Rate limit so a source switch can never read as a jump.
        let maxDelta = 6.0 * dt
        next = clamp(next, value - maxDelta, value + maxDelta)
        value = clamp(next, 0, 1)
        return value
    }

    mutating func reset() {
        self = MotionEnergy(sensitivity: sensitivity)
    }

    init(sensitivity: Double = 1.0) { self.sensitivity = sensitivity }
}

/// Wrist if present, otherwise the mean of whatever landmarks exist.
private func handRef(_ hand: [CGPoint?]) -> CGPoint? {
    if let w = hand.first, let w { return w }
    let pts = hand.compactMap { $0 }
    guard !pts.isEmpty else { return nil }
    let sx = pts.reduce(0.0) { $0 + Double($1.x) }, sy = pts.reduce(0.0) { $0 + Double($1.y) }
    return CGPoint(x: sx / Double(pts.count), y: sy / Double(pts.count))
}

@inline(__always)
private func dist(_ a: CGPoint?, _ b: CGPoint) -> Double {
    guard let a else { return .infinity }
    return hypot(Double(a.x - b.x), Double(a.y - b.y))
}

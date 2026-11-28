import CoreGraphics
import Foundation

/// Critically damped spring (closed-form step, stable for any dt).
/// Optional speed limit with a soft knee: above 70% of `maxSpeed` the speed eases into the
/// limit instead of hitting a wall, so big moves start and stop like a gimbal.
struct SpringVector {
    var position: CGPoint
    var velocity: CGVector = .zero

    init(position: CGPoint) { self.position = position }

    mutating func step(toward target: CGPoint, omega: Double, maxSpeed: Double, dt: Double) {
        guard dt > 0 else { return }
        let decay = exp(-omega * dt)
        func axis(_ x: Double, _ v: Double, _ goal: Double) -> (Double, Double) {
            let delta = x - goal
            let tmp = (v + omega * delta) * dt
            return (goal + (delta + tmp) * decay, (v - omega * tmp) * decay)
        }
        let (nx, vx) = axis(position.x, velocity.dx, target.x)
        let (ny, vy) = axis(position.y, velocity.dy, target.y)
        let speed = hypot(vx, vy)
        let limited = softLimit(speed, maxSpeed)
        if speed > 0, limited < speed {
            let k = limited / speed
            velocity = CGVector(dx: vx * k, dy: vy * k)
            position = CGPoint(x: position.x + velocity.dx * dt, y: position.y + velocity.dy * dt)
        } else {
            position = CGPoint(x: nx, y: ny)
            velocity = CGVector(dx: vx, dy: vy)
        }
    }
}

/// Clamp to [lo, hi] with a soft knee of width `margin` at each end (C1-continuous), so a
/// value approaching a bound decelerates into it instead of stopping dead.
func softClamp(_ x: Double, _ lo: Double, _ hi: Double, _ margin: Double) -> Double {
    guard lo <= hi else { return (lo + hi) / 2 }
    let m = min(margin, (hi - lo) / 2)
    guard m > 0 else { return clamp(x, lo, hi) }
    if x > hi - m { return hi - m + m * tanh((x - (hi - m)) / m) }
    if x < lo + m { return lo + m - m * tanh((lo + m - x) / m) }
    return x
}

/// Identity below 70% of `limit`, then a tanh knee that approaches (never exceeds) `limit`.
@inline(__always)
func softLimit(_ value: Double, _ limit: Double) -> Double {
    guard limit.isFinite else { return value }
    let knee = 0.7 * limit
    guard value > knee else { return value }
    let room = limit - knee
    return knee + room * tanh((value - knee) / room)
}

/// 1D critically damped spring.
struct SpringScalar {
    var value: Double
    var velocity: Double = 0

    init(value: Double) { self.value = value }

    mutating func step(toward target: Double, omega: Double, dt: Double) {
        guard dt > 0 else { return }
        let decay = exp(-omega * dt)
        let delta = value - target
        let tmp = (velocity + omega * delta) * dt
        value = target + (delta + tmp) * decay
        velocity = (velocity - omega * tmp) * decay
    }
}

/// Asymmetric one-pole envelope follower: fast attack, slow release.
struct Envelope {
    var value: Double = 0

    mutating func step(toward target: Double, attack: Double, release: Double, dt: Double) {
        guard dt > 0 else { return }
        let tau = target > value ? attack : release
        value += (target - value) * (1 - exp(-dt / max(tau, 1e-4)))
    }
}

/// One Euro filter (Casiez et al. 2012). Used to de-jitter raw Vision points.
struct OneEuroFilter {
    var minCutoff: Double
    var beta: Double
    var dCutoff: Double = 1.0
    private var x: Double?
    private var dx: Double = 0
    private var lastTime: Double?

    init(minCutoff: Double = 1.2, beta: Double = 0.02) {
        self.minCutoff = minCutoff
        self.beta = beta
    }

    private static func alpha(cutoff: Double, dt: Double) -> Double {
        let tau = 1 / (2 * Double.pi * cutoff)
        return 1 / (1 + tau / dt)
    }

    mutating func filter(_ value: Double, time: Double) -> Double {
        guard let prev = x, let lt = lastTime, time > lt else {
            x = value
            lastTime = time
            return value
        }
        let dt = time - lt
        let rawDx = (value - prev) / dt
        let ad = Self.alpha(cutoff: dCutoff, dt: dt)
        dx = dx + ad * (rawDx - dx)
        let cutoff = minCutoff + beta * abs(dx)
        let a = Self.alpha(cutoff: cutoff, dt: dt)
        let out = prev + a * (value - prev)
        x = out
        lastTime = time
        return out
    }

    mutating func reset() {
        x = nil
        lastTime = nil
        dx = 0
    }
}

/// Smooth pseudo-noise in [-1, 1] from incommensurate sines (deterministic, no jumps).
@inline(__always)
func smoothNoise(_ t: Double, seed: Double) -> Double {
    0.55 * sin(2 * .pi * 0.83 * t + seed)
        + 0.30 * sin(2 * .pi * 1.37 * t + seed * 2.3 + 1.1)
        + 0.15 * sin(2 * .pi * 2.11 * t + seed * 0.7 + 2.9)
}

@inline(__always)
func clamp<T: Comparable>(_ v: T, _ lo: T, _ hi: T) -> T { min(max(v, lo), hi) }

@inline(__always)
func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }

@inline(__always)
func smoothstep(_ t: Double) -> Double {
    let x = clamp(t, 0, 1)
    return x * x * (3 - 2 * x)
}

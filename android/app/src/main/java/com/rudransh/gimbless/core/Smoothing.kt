package com.rudransh.gimbless.core

import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.tanh

// Kotlin port of FollowCam/Core/Smoothing.swift. Keep the two in lockstep: the golden tests in
// shared/golden check that both produce the same numbers.

data class Vec2(val x: Double, val y: Double) {
    companion object { val ZERO = Vec2(0.0, 0.0) }
}

data class Rect(val x: Double, val y: Double, val width: Double, val height: Double) {
    val minX get() = x
    val maxX get() = x + width
    val midX get() = x + width / 2
    val minY get() = y
    val maxY get() = y + height
    val midY get() = y + height / 2
    val isEmpty get() = width <= 0 || height <= 0

    /** Like CGRect.intersection: null when the rects don't overlap. */
    fun intersection(o: Rect): Rect? {
        val x0 = max(minX, o.minX); val x1 = min(maxX, o.maxX)
        val y0 = max(minY, o.minY); val y1 = min(maxY, o.maxY)
        if (x1 < x0 || y1 < y0) return null
        return Rect(x0, y0, x1 - x0, y1 - y0)
    }
}

/**
 * Critically damped spring (closed-form step, stable for any dt).
 * Optional speed limit with a soft knee: above 70% of maxSpeed the speed eases into the
 * limit instead of hitting a wall, so big moves start and stop like a gimbal.
 */
class SpringVector(var position: Vec2) {
    var velocity: Vec2 = Vec2.ZERO

    fun step(target: Vec2, omega: Double, maxSpeed: Double, dt: Double) {
        if (dt <= 0) return
        val decay = exp(-omega * dt)
        fun axis(x: Double, v: Double, goal: Double): Pair<Double, Double> {
            val delta = x - goal
            val tmp = (v + omega * delta) * dt
            return Pair(goal + (delta + tmp) * decay, (v - omega * tmp) * decay)
        }
        val (nx, vx) = axis(position.x, velocity.x, target.x)
        val (ny, vy) = axis(position.y, velocity.y, target.y)
        val speed = hypot(vx, vy)
        val limited = softLimit(speed, maxSpeed)
        if (speed > 0 && limited < speed) {
            val k = limited / speed
            velocity = Vec2(vx * k, vy * k)
            position = Vec2(position.x + velocity.x * dt, position.y + velocity.y * dt)
        } else {
            position = Vec2(nx, ny)
            velocity = Vec2(vx, vy)
        }
    }
}

/** Clamp to [lo, hi] with a soft knee of width margin at each end (C1-continuous). */
fun softClamp(x: Double, lo: Double, hi: Double, margin: Double): Double {
    if (lo > hi) return (lo + hi) / 2
    val m = min(margin, (hi - lo) / 2)
    if (m <= 0) return clamp(x, lo, hi)
    if (x > hi - m) return hi - m + m * tanh((x - (hi - m)) / m)
    if (x < lo + m) return lo + m - m * tanh((lo + m - x) / m)
    return x
}

/** Identity below 70% of limit, then a tanh knee that approaches (never exceeds) limit. */
fun softLimit(value: Double, limit: Double): Double {
    if (!limit.isFinite()) return value
    val knee = 0.7 * limit
    if (value <= knee) return value
    val room = limit - knee
    return knee + room * tanh((value - knee) / room)
}

/** 1D critically damped spring. */
class SpringScalar(var value: Double) {
    var velocity = 0.0

    fun step(target: Double, omega: Double, dt: Double) {
        if (dt <= 0) return
        val decay = exp(-omega * dt)
        val delta = value - target
        val tmp = (velocity + omega * delta) * dt
        value = target + (delta + tmp) * decay
        velocity = (velocity - omega * tmp) * decay
    }
}

/** Asymmetric one-pole envelope follower: fast attack, slow release. */
class Envelope {
    var value = 0.0

    fun step(target: Double, attack: Double, release: Double, dt: Double) {
        if (dt <= 0) return
        val tau = if (target > value) attack else release
        value += (target - value) * (1 - exp(-dt / max(tau, 1e-4)))
    }
}

/** One Euro filter (Casiez et al. 2012). Used to de-jitter raw tracker points. */
class OneEuroFilter(var minCutoff: Double = 1.2, var beta: Double = 0.02) {
    var dCutoff = 1.0
    private var x: Double? = null
    private var dx = 0.0
    private var lastTime: Double? = null

    private fun alpha(cutoff: Double, dt: Double): Double {
        val tau = 1 / (2 * PI * cutoff)
        return 1 / (1 + tau / dt)
    }

    fun filter(value: Double, time: Double): Double {
        val prev = x
        val lt = lastTime
        if (prev == null || lt == null || time <= lt) {
            x = value
            lastTime = time
            return value
        }
        val dt = time - lt
        val rawDx = (value - prev) / dt
        val ad = alpha(dCutoff, dt)
        dx += ad * (rawDx - dx)
        val cutoff = minCutoff + beta * abs(dx)
        val a = alpha(cutoff, dt)
        val out = prev + a * (value - prev)
        x = out
        lastTime = time
        return out
    }

    fun reset() {
        x = null
        lastTime = null
        dx = 0.0
    }
}

/** Smooth pseudo-noise in [-1, 1] from incommensurate sines (deterministic, no jumps). */
fun smoothNoise(t: Double, seed: Double): Double =
    0.55 * sin(2 * PI * 0.83 * t + seed) +
        0.30 * sin(2 * PI * 1.37 * t + seed * 2.3 + 1.1) +
        0.15 * sin(2 * PI * 2.11 * t + seed * 0.7 + 2.9)

fun clamp(v: Double, lo: Double, hi: Double): Double = min(max(v, lo), hi)

fun lerp(a: Double, b: Double, t: Double): Double = a + (b - a) * t

fun smoothstep(t: Double): Double {
    val x = clamp(t, 0.0, 1.0)
    return x * x * (3 - 2 * x)
}

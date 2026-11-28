package com.rudransh.gimbless.core

import kotlin.math.exp
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min

// Kotlin port of FollowCam/Core/MotionEnergy.swift (checked by the shared golden tests).

/** One tracker result reduced to the points that matter for energy. Source pixels. */
data class EnergyObservation(
    val time: Double,
    val faceCenter: Vec2? = null,
    val faceHeight: Double? = null,
    /** Per detected hand, fixed order: wrist, thumb, index, middle, ring, little; null = not confident. */
    val hands: List<List<Vec2?>> = emptyList(),
    val leftWrist: Vec2? = null,
    val rightWrist: Vec2? = null,
    val leftElbow: Vec2? = null,
    val rightElbow: Vec2? = null,
)

/**
 * Turns hand / arm motion into a 0..1 "energy" signal. Energy never moves the crop anchor.
 * Falls back hands -> wrists/elbows -> face, and decays smoothly to zero without input.
 */
class MotionEnergy(var sensitivity: Double = 1.0) {
    enum class Source { HANDS, BODY, FACE, NONE }

    var target = 0.0; private set
    var value = 0.0; private set
    var source = Source.NONE; private set

    private var prev: EnergyObservation? = null
    private var lastIngest: Double? = null
    private var lastStep: Double? = null

    companion object {
        const val HAND_FULL = 6.0
        const val BODY_FULL = 5.0
        const val FACE_FULL = 1.6
        const val MAX_GAP = 0.2

        private fun handRef(hand: List<Vec2?>): Vec2? {
            hand.firstOrNull()?.let { return it }
            val pts = hand.filterNotNull()
            if (pts.isEmpty()) return null
            return Vec2(pts.sumOf { it.x } / pts.size, pts.sumOf { it.y } / pts.size)
        }

        private fun dist(a: Vec2?, b: Vec2): Double =
            if (a == null) Double.POSITIVE_INFINITY else hypot(a.x - b.x, a.y - b.y)
    }

    fun ingest(obs: EnergyObservation, frameHeight: Double) {
        val p = prev
        prev = obs
        lastIngest = obs.time
        if (p == null) return
        val dt = obs.time - p.time
        if (dt <= 0.005 || dt > MAX_GAP) return
        val scale = max(obs.faceHeight ?: p.faceHeight ?: (frameHeight * 0.15), 1.0)

        fun speed(a: Vec2?, b: Vec2?): Double? {
            if (a == null || b == null) return null
            val v = hypot(b.x - a.x, b.y - a.y) / dt / scale
            return min(v, 25.0)
        }

        var raw: Double? = null
        var src = Source.NONE

        if (obs.hands.isNotEmpty() && p.hands.isNotEmpty()) {
            var best = 0.0
            var found = false
            for (hand in obs.hands) {
                val ref = handRef(hand) ?: continue
                val match = p.hands.minByOrNull { dist(handRef(it), ref) } ?: continue
                if (dist(handRef(match), ref) / scale >= 3) continue
                var sum = 0.0
                var n = 0
                for (i in 0 until min(hand.size, match.size)) {
                    speed(match[i], hand[i])?.let { sum += it; n += 1 }
                }
                if (n == 0) continue
                best = max(best, sum / n)
                found = true
            }
            if (found) { raw = best / HAND_FULL; src = Source.HANDS }
        }

        if (raw == null) {
            val joints = listOfNotNull(speed(p.leftWrist, obs.leftWrist), speed(p.rightWrist, obs.rightWrist))
            val elbows = listOfNotNull(speed(p.leftElbow, obs.leftElbow), speed(p.rightElbow, obs.rightElbow))
            if (joints.isNotEmpty() || elbows.isNotEmpty()) {
                val w = joints.maxOrNull() ?: 0.0
                val e = (elbows.maxOrNull() ?: 0.0) * 0.6
                raw = max(w, e) / BODY_FULL
                src = Source.BODY
            }
        }

        if (raw == null) {
            speed(p.faceCenter, obs.faceCenter)?.let { raw = it / FACE_FULL; src = Source.FACE }
        }

        raw?.let {
            target = clamp(it * sensitivity, 0.0, 1.0)
            source = src
        }
    }

    /** Advance the smoothed value to time. Call once per rendered frame. */
    fun step(time: Double): Double {
        val ls = lastStep
        val dt = if (ls != null) clamp(time - ls, 0.0, 0.1) else 0.0
        lastStep = time
        if (dt <= 0) return value

        val li = lastIngest
        if (li != null && time - li > 0.25) {
            target *= exp(-dt / 0.3)
            source = Source.NONE
        } else if (li == null) {
            target = 0.0
        }

        val tau = if (target > value) 0.06 else 0.35
        var next = value + (target - value) * (1 - exp(-dt / tau))
        val maxDelta = 6.0 * dt
        next = clamp(next, value - maxDelta, value + maxDelta)
        value = clamp(next, 0.0, 1.0)
        return value
    }

    fun reset() {
        target = 0.0; value = 0.0; source = Source.NONE
        prev = null; lastIngest = null; lastStep = null
    }
}

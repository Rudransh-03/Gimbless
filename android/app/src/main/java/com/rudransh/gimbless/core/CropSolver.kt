package com.rudransh.gimbless.core

import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin

// Kotlin port of FollowCam/Core/CropSolver.swift. Keep the two in lockstep: the golden tests in
// shared/golden check that both produce the same crop windows frame by frame.

enum class CaptureMode(val id: String, val title: String) {
    FOLLOW("follow", "Follow"),
    BOUNCE("bounce", "Bounce"),
    BEAT_SYNC("beatSync", "Beat Sync"),
    PUSH_IN("pushIn", "Push-In");

    companion object {
        fun fromId(id: String?) = entries.firstOrNull { it.id == id } ?: FOLLOW
    }
}

/** What the tracker knows about the subject. Source pixels, top-left origin, upright frame. */
data class TrackingSnapshot(val time: Double, val face: Rect?, val shoulderMid: Vec2?)

data class Beat(val time: Double, val strength: Double)

/** Output of the solver: a rotated 9:16 window inside the source frame. */
data class CropWindow(val center: Vec2, val width: Double, val height: Double, val angle: Double, val zoom: Double) {
    /** Corners of the rotated rect in source pixels. */
    val corners: List<Vec2>
        get() {
            val c = cos(angle); val s = sin(angle)
            val hw = width / 2; val hh = height / 2
            return listOf(Pair(-hw, -hh), Pair(hw, -hh), Pair(hw, hh), Pair(-hw, hh)).map { (px, py) ->
                Vec2(center.x + px * c - py * s, center.y + px * s + py * c)
            }
        }

    fun contains(p: Vec2, tolerance: Double = 0.5): Boolean {
        val dx = p.x - center.x; val dy = p.y - center.y
        val c = cos(angle); val s = sin(angle)
        val lx = dx * c + dy * s
        val ly = -dx * s + dy * c
        return abs(lx) <= width / 2 + tolerance && abs(ly) <= height / 2 + tolerance
    }
}

/** Tunables for the solver. */
data class SolverParams(
    var smoothness: Double = 0.55,     // 0 = snappy, 1 = very floaty
    var deadZone: Double = 0.04,       // fraction of crop height
    var cropSize: Double = 0.75,       // fraction of the largest 9:16 window in the frame
    var bounceStrength: Double = 0.6,  // 0..2
    var wobbleDegrees: Double = 1.2,   // 0..3
    var zoomDecay: Double = 0.4,       // seconds, how long a bounce punch takes to ease out
    var beatPunch: Double = 0.6,       // 0..1
    var pushInSeconds: Double = 15.0,  // ramp length, then hold
    var maxZoom: Double = 1.5,
    var maxUpscale: Double = 1.2,      // output px per source px we accept before it gets soft
    var outputHeight: Double = 1920.0,
    var headroom: Double = 0.12,       // "Framing height"
) {
    val followOmega get() = lerp(9.0, 1.8, clamp(smoothness, 0.0, 1.0))
    val maxSpeedFraction get() = lerp(1.4, 0.45, clamp(smoothness, 0.0, 1.0))

    companion object { const val ASPECT = 9.0 / 16.0 }
}

/**
 * Smooths the crop centre and scale and layers the mode effects on top.
 * Driven by explicit timestamps, so it is deterministic and unit-testable.
 */
class CropSolver(val frameWidth: Double, val frameHeight: Double, var params: SolverParams = SolverParams()) {
    var mode = CaptureMode.FOLLOW
    var beats: List<Beat> = emptyList()

    /** Set when a take starts (same clock as step()). Song time 0 == this time. */
    var recordStart: Double? = null
        private set

    private val spring: SpringVector
    private var goal: Vec2
    private var zoomSpring = SpringScalar(1.0)
    private val bounceEnv = Envelope()
    private val energySlow = Envelope()
    private var punchStart = Double.NEGATIVE_INFINITY
    private var punchAmp = 0.0

    private var zoomOut = SpringScalar(1.0)
    private val angleOut = SpringScalar(0.0)
    private val swayOut = SpringVector(Vec2.ZERO)
    private var snapZoomOut = false

    private var lastTime: Double? = null
    private var lastGoodTime: Double? = null
    private var lastHeight: Double

    private var lastObsTime: Double? = null
    private var measuredFace: Rect? = null
    private var measuredShoulderX: Double? = null
    private val fx = OneEuroFilter(1.5, 0.01)
    private val fy = OneEuroFilter(1.5, 0.01)
    private val fw = OneEuroFilter(0.8, 0.005)
    private val fh = OneEuroFilter(0.8, 0.005)
    private var faceCenter: SpringVector? = null
    private var faceSize = SpringScalar(0.0)
    private var shoulderX: SpringScalar? = null

    companion object {
        const val ZOOM_OUT_OMEGA = 22.0
        const val ANGLE_OUT_OMEGA = 12.0
        const val SWAY_OUT_OMEGA = 10.0
        const val BOUNCE_PUNCH_MAX = 0.25
        const val BEAT_PUNCH_MAX = 0.12
        const val PUNCH_COOLDOWN = 0.6
        const val MAX_ROLL = 3.0 * PI / 180
        const val SPIKE_THRESHOLD = 0.22
        const val FACE_OMEGA = 16.0
        const val INTRO_LENGTH = 0.3
        const val LOST_HOLD = 1.0
        const val STALE_AFTER = 0.35
        const val VERTICAL_DEAD_ZONE = 0.4

        fun pad(f: Rect, side: Double, top: Double, bottom: Double): Rect =
            Rect(f.minX - side * f.width, f.minY - top * f.height, f.width * (1 + 2 * side), f.height * (1 + top + bottom))

        fun punchShape(d: Double): Double {
            if (d < 0) return 0.0
            return 1.15 * (1 - exp(-d / 0.012)) * exp(-d / 0.16)
        }
    }

    init {
        val mid = Vec2(frameWidth / 2, frameHeight / 2)
        spring = SpringVector(mid)
        goal = mid
        lastHeight = 0.0
        lastHeight = baseCropHeight
    }

    // geometry

    val maxCropHeight get() = min(frameHeight, frameWidth / SolverParams.ASPECT)
    val baseCropHeight get() = maxCropHeight * clamp(params.cropSize, 0.3, 1.0)

    /** Zoom cap: 1.5x of the base window, but never so tight that 1080x1920 output gets soft. */
    val zoomCap: Double
        get() {
            val sharpLimit = baseCropHeight / (params.outputHeight / params.maxUpscale)
            return max(1.0, min(params.maxZoom, sharpLimit))
        }

    val minZoom get() = baseCropHeight / maxCropHeight
    val center get() = Vec2(frameWidth / 2, frameHeight / 2)

    fun startTake(time: Double) {
        recordStart = time
        snapZoomOut = true
    }

    fun endTake() { recordStart = null }

    fun step(time: Double, tracking: TrackingSnapshot?, energy: Double): CropWindow {
        val lt = lastTime
        val dt = if (lt != null) clamp(time - lt, 0.0, 0.1) else 0.0
        lastTime = time

        val takeTime = recordStart?.let { time - it }
        val pushProgress = if (mode == CaptureMode.PUSH_IN) smoothstep((takeTime ?: 0.0) / max(params.pushInSeconds, 0.5)) else 0.0

        // 1. Face: filter new results, interpolate every frame.
        var rawFace: Rect? = null
        val tf = tracking?.face
        if (tracking != null && tf != null && time - tracking.time <= STALE_AFTER) {
            rawFace = tf
            if (tracking.time != lastObsTime) {
                lastObsTime = tracking.time
                val cx = fx.filter(tf.midX, tracking.time)
                val cy = fy.filter(tf.midY, tracking.time)
                val w = fw.filter(tf.width, tracking.time)
                val h = fh.filter(tf.height, tracking.time)
                measuredFace = Rect(cx - w / 2, cy - h / 2, w, h)
                measuredShoulderX = tracking.shoulderMid?.x
            }
        }
        var smoothFace: Rect? = null
        val m = measuredFace
        val holding = lastGoodTime?.let { time - it <= LOST_HOLD } ?: false
        if (m != null && (rawFace != null || holding)) {
            val target = Vec2(m.midX, m.midY)
            if (faceCenter == null) {
                faceCenter = SpringVector(target)
                faceSize = SpringScalar(m.height)
            }
            val fc = faceCenter!!
            fc.step(target, FACE_OMEGA, Double.POSITIVE_INFINITY, dt)
            faceSize.step(m.height, FACE_OMEGA, dt)
            val h = faceSize.value
            val w = h * m.width / max(m.height, 1.0)
            smoothFace = Rect(fc.position.x - w / 2, fc.position.y - h / 2, w, h)
            val sx = measuredShoulderX
            if (sx != null) {
                if (shoulderX == null) shoulderX = SpringScalar(sx)
                shoulderX!!.step(sx, FACE_OMEGA, dt)
            }
        }

        // 2. Anchor + dead zone -> goal.
        val lg = lastGoodTime
        if (rawFace != null && smoothFace != null) {
            lastGoodTime = time
            var ax = smoothFace.midX
            val sxv = shoulderX?.value
            if (sxv != null && measuredShoulderX != null) ax = 0.7 * ax + 0.3 * sxv
            val headroom = params.headroom * (1 - 0.7 * pushProgress)
            val ay = clamp(smoothFace.midY + headroom * lastHeight, 0.0, frameHeight)
            moveGoal(Vec2(ax, ay), dt)
        } else if (lg != null && time - lg > LOST_HOLD) {
            val k = 1 - exp(-dt / 1.5)
            goal = Vec2(goal.x + (center.x - goal.x) * k, goal.y + (center.y - goal.y) * k)
            measuredFace = null
            measuredShoulderX = null
            faceCenter = null
            shoulderX = null
            fx.reset(); fy.reset(); fw.reset(); fh.reset()
        } else if (lg == null) {
            goal = center
        }

        // 3. Zoom: base (push-in) through a spring, effects on top.
        val cap = zoomCap
        val pushZoom = 1 + pushProgress * (min(1.35, cap) - 1)
        zoomSpring.step(pushZoom, 4.0, dt)

        var zoomFx = 0.0
        var angle = 0.0
        var swayX = 0.0; var swayY = 0.0
        var shakeAngle = 0.0
        var shakeX = 0.0; var shakeY = 0.0
        val e = clamp(energy, 0.0, 1.0)
        val swayScale = lastHeight

        if (mode == CaptureMode.BOUNCE) {
            bounceEnv.step(e, 0.25, 0.9, dt)
            val b = bounceEnv.value
            energySlow.step(e, 0.7, 0.7, dt)
            val spike = e - energySlow.value
            if (spike > SPIKE_THRESHOLD && time - punchStart > PUNCH_COOLDOWN) {
                punchStart = time
                punchAmp = clamp((spike - SPIKE_THRESHOLD) / 0.4 + 0.35, 0.35, 1.0)
            }
            zoomFx += params.bounceStrength * punchAmp * bouncePunch(time - punchStart) * BOUNCE_PUNCH_MAX
            angle += params.wobbleDegrees * PI / 180 * b * smoothNoise(time, 0.4)
            val amp = 0.0525 * params.bounceStrength * b * swayScale
            swayX += amp * smoothNoise(time * 1.1, 1.7)
            swayY += amp * smoothNoise(time * 0.9, 3.1)
        } else {
            bounceEnv.step(0.0, 0.08, 0.5, dt)
            energySlow.step(e, 0.7, 0.7, dt)
        }

        if (mode == CaptureMode.BEAT_SYNC && takeTime != null && beats.isNotEmpty()) {
            val p = beatPulse(takeTime)
            zoomFx += params.beatPunch * p * BEAT_PUNCH_MAX
            val shakeAmt = params.beatPunch * p
            shakeAngle += 0.7 * PI / 180 * shakeAmt * sin(2 * PI * 7.3 * time + 0.5)
            val amp = 0.012 * shakeAmt * swayScale
            shakeX += amp * sin(2 * PI * 9.1 * time)
            shakeY += amp * sin(2 * PI * 8.3 * time + 1.3)
        }

        if (takeTime != null && takeTime >= 0 && takeTime < INTRO_LENGTH) {
            val k = 1 - smoothstep(takeTime / INTRO_LENGTH)
            zoomFx += 0.06 * k
        }

        // Output springs.
        val zoomTarget = clamp(zoomSpring.value + zoomFx, 1.0, cap)
        if (snapZoomOut) {
            zoomOut = SpringScalar(zoomTarget)
            snapZoomOut = false
        }
        zoomOut.step(zoomTarget, ZOOM_OUT_OMEGA, dt)
        angleOut.step(clamp(angle, -MAX_ROLL, MAX_ROLL), ANGLE_OUT_OMEGA, dt)
        swayOut.step(Vec2(swayX, swayY), SWAY_OUT_OMEGA, Double.POSITIVE_INFINITY, dt)
        angle = clamp(angleOut.value + shakeAngle, -MAX_ROLL, MAX_ROLL)
        swayX = swayOut.position.x + shakeX
        swayY = swayOut.position.y + shakeY
        var zoom = clamp(zoomOut.value, 1.0, cap)

        // 4. Soft framing on the smoothed face.
        val soft = smoothFace?.let { pad(it, 0.14, 0.28, 0.14) }
        var restZoom = clamp(zoomSpring.value, 1.0, cap)
        if (soft != null) {
            val needH = max(soft.height / 0.92, soft.width / SolverParams.ASPECT / 0.92)
            val faceLimit = baseCropHeight / needH
            zoom = max(minZoom, min(zoom, faceLimit))
            restZoom = max(minZoom, min(restZoom, faceLimit))
            val h = baseCropHeight / zoom; val w = h * SolverParams.ASPECT
            val hw = w / 2; val hh = h / 2
            val xLo = soft.maxX - hw; val xHi = soft.minX + hw
            val yLo = soft.maxY - hh; val yHi = soft.minY + hh
            var gx = if (xLo <= xHi) clamp(goal.x, xLo, xHi) else soft.midX
            var gy = if (yLo <= yHi) clamp(goal.y, yLo, yHi) else soft.midY
            gx = clamp(gx, hw, frameWidth - hw)
            gy = clamp(gy, hh, frameHeight - hh)
            goal = Vec2(gx, gy)
        }

        // 5. Gimbal-style follow.
        val maxSpeed = params.maxSpeedFraction * frameHeight
        spring.step(goal, params.followOmega, maxSpeed, dt)

        // 6. Soft edges.
        val raw = Vec2(spring.position.x + swayX, spring.position.y + swayY)
        val desired = softEdges(raw, min(restZoom, zoom), zoom, angle, soft)

        // 7. Hard safety net.
        val hard = rawFace?.let { pad(it, 0.03, 0.06, 0.03) }
        val window = fit(desired, zoom, angle, hard)

        val cx = window.center.x - desired.x; val cy = window.center.y - desired.y
        if (cx != 0.0 || cy != 0.0) {
            spring.position = Vec2(spring.position.x + cx, spring.position.y + cy)
            var vx = spring.velocity.x; var vy = spring.velocity.y
            if (cx * vx < 0) vx = 0.0
            if (cy * vy < 0) vy = 0.0
            spring.velocity = Vec2(vx, vy)
        }
        lastHeight = window.height
        return window
    }

    private val rollBound: Double
        get() = when (mode) {
            CaptureMode.BOUNCE -> min(MAX_ROLL, params.wobbleDegrees * PI / 180)
            CaptureMode.BEAT_SYNC -> 0.7 * PI / 180
            else -> 0.0
        }

    private fun softEdges(p: Vec2, frameZoom: Double, zoom: Double, angle: Double, face: Rect?): Vec2 {
        var x = p.x; var y = p.y
        if (face != null) {
            val h = baseCropHeight / zoom; val w = h * SolverParams.ASPECT
            val hw = w / 2; val hh = h / 2
            val c = cos(angle); val s = abs(sin(angle))
            val a = hw * c - hh * s; val b = hh * c - hw * s
            val margin = 0.035 * h
            x = softClamp(x, face.maxX - a, face.minX + a, margin)
            y = softClamp(y, face.maxY - b, face.minY + b, margin)
        }
        val h = baseCropHeight / frameZoom; val w = h * SolverParams.ASPECT
        val hw = w / 2; val hh = h / 2
        val c = cos(rollBound); val s = sin(rollBound)
        val ex = hw * c + hh * s; val ey = hw * s + hh * c
        val margin = 0.035 * h
        x = softClamp(x, ex, frameWidth - ex, margin)
        y = softClamp(y, ey, frameHeight - ey, margin)
        return Vec2(x, y)
    }

    private fun moveGoal(target: Vec2, dt: Double) {
        val dx = target.x - goal.x; val dy = target.y - goal.y
        val ey = dy / VERTICAL_DEAD_ZONE
        val r = hypot(dx, ey)
        val dz = params.deadZone * lastHeight
        if (r > dz && r > 0) {
            val k = (r - dz) / r
            goal = Vec2(goal.x + dx * k, goal.y + dy * k)
        } else if (dt > 0) {
            val kx = 1 - exp(-dt / 2.5)
            val ky = 1 - exp(-dt / 1.2)
            goal = Vec2(goal.x + dx * kx, goal.y + dy * ky)
        }
    }

    /** Sum of beat punches active at songTime. */
    fun beatPulse(songTime: Double): Double {
        if (beats.isEmpty() || songTime < 0) return 0.0
        var lo = 0; var hi = beats.size - 1; var idx = -1
        while (lo <= hi) {
            val mid = (lo + hi) / 2
            if (beats[mid].time <= songTime) { idx = mid; lo = mid + 1 } else hi = mid - 1
        }
        var total = 0.0
        var i = idx
        while (i >= 0) {
            val d = songTime - beats[i].time
            if (d > 0.6) break
            total += beats[i].strength * punchShape(d)
            i -= 1
        }
        return clamp(total, 0.0, 1.0)
    }

    /** Bounce punch: eased ~90 ms in (ease-out cubic), then eased out over zoomDecay s. */
    fun bouncePunch(d: Double): Double {
        if (d < 0 || !d.isFinite()) return 0.0
        val out = clamp(params.zoomDecay, 0.2, 1.0)
        val attack = 0.09
        if (d < attack) {
            val x = d / attack
            return 1 - (1 - x) * (1 - x) * (1 - x)
        }
        val k = (d - attack) / out
        return if (k >= 1) 0.0 else 1 - smoothstep(k)
    }

    /**
     * Places a window of the given zoom/angle as close to desired as possible while keeping it
     * inside the frame and keeping paddedFace fully inside it.
     */
    fun fit(desired: Vec2, requestedZoom: Double, requestedAngle: Double, paddedFace: Rect?): CropWindow {
        val W = frameWidth; val H = frameHeight
        var zoom = max(requestedZoom, minZoom)
        var angle = requestedAngle

        var padded: Rect? = null
        if (paddedFace != null) {
            val clipped = paddedFace.intersection(Rect(0.0, 0.0, W, H))
            padded = if (clipped == null || clipped.isEmpty) null else clipped
        }
        var useFace = padded != null
        val eps = 1e-6

        repeat(8) {
            val h = baseCropHeight / zoom
            val w = h * SolverParams.ASPECT
            val c = cos(angle); val s = abs(sin(angle))
            val hw = w / 2; val hh = h / 2
            val ex = hw * c + hh * s; val ey = hw * s + hh * c
            if ((ex > W / 2 + eps || ey > H / 2 + eps) && angle != 0.0) { angle = 0.0; return@repeat }
            var xLo = ex; var xHi = W - ex; var yLo = ey; var yHi = H - ey

            val pf = padded
            if (useFace && pf != null) {
                val a = hw * c - hh * s; val b = hh * c - hw * s
                val needW = pf.width / 2; val needH = pf.height / 2
                if (a + eps < needW || b + eps < needH) {
                    if (angle != 0.0) { angle = 0.0; return@repeat }
                    val scale = max(needW / max(a, 1.0), needH / max(b, 1.0)) * (1 + 1e-6)
                    val newZoom = zoom / scale
                    if (newZoom >= minZoom) { zoom = newZoom; return@repeat }
                    if (zoom > minZoom) { zoom = minZoom; return@repeat }
                    useFace = false
                } else {
                    val nxLo = max(xLo, pf.maxX - a); val nxHi = min(xHi, pf.minX + a)
                    val nyLo = max(yLo, pf.maxY - b); val nyHi = min(yHi, pf.minY + b)
                    if (nxLo > nxHi + eps || nyLo > nyHi + eps) {
                        if (angle != 0.0) { angle = 0.0; return@repeat }
                    } else {
                        xLo = nxLo; xHi = max(nxLo, nxHi)
                        yLo = nyLo; yHi = max(nyLo, nyHi)
                    }
                }
            }
            val cx = if (xLo <= xHi) clamp(desired.x, xLo, xHi) else W / 2
            val cy = if (yLo <= yHi) clamp(desired.y, yLo, yHi) else H / 2
            return CropWindow(Vec2(cx, cy), w, h, angle, zoom)
        }
        val h = baseCropHeight / zoom; val w = h * SolverParams.ASPECT
        return CropWindow(Vec2(clamp(desired.x, w / 2, W - w / 2), clamp(desired.y, h / 2, H - h / 2)), w, h, 0.0, zoom)
    }
}

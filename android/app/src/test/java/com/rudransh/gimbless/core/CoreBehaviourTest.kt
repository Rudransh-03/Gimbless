package com.rudransh.gimbless.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.sin
import kotlin.random.Random

/** Same guarantees as the iOS CropSolverTests / BeatDetectorTests / MotionEnergyTests. */
class CoreBehaviourTest {
    private val fw = 2160.0
    private val fh = 3840.0
    private val dt = 1.0 / 30

    private fun hot() = SolverParams(bounceStrength = 1.0, wobbleDegrees = 2.0, beatPunch = 1.0, pushInSeconds = 3.0, cropSize = 0.8)

    private fun simulate(mode: CaptureMode, seed: Int, check: (CropSolver, CropWindow, Rect?) -> Unit) {
        val rng = Random(seed)
        val solver = CropSolver(fw, fh, hot())
        solver.mode = mode
        solver.beats = (0 until 240).map { Beat(it * 0.25, 1.0) }
        solver.startTake(0.0)
        var x = 1080.0; var y = 1300.0; var size = 420.0
        var t = 0.0
        while (t < 20) {
            val step = if (rng.nextDouble() < 0.03) 260.0 else 25.0
            x += rng.nextDouble(-step, step); y += rng.nextDouble(-step, step)
            size = clamp(size + rng.nextDouble(-15.0, 15.0), 250.0, 900.0)
            x = clamp(x, size / 2, fw - size / 2)
            y = clamp(y, size * 0.6, fh - size * 0.6)
            val face = Rect(x - size / 2, y - size * 0.6, size, size * 1.2)
            val visible = rng.nextDouble() > 0.05
            val snap = if (visible) TrackingSnapshot(t, face, Vec2(x + 40, y + size)) else null
            val w = solver.step(t, snap, 0.5 + 0.5 * sin(t * 3.1))
            check(solver, w, if (visible) face else null)
            t += dt
        }
    }

    @Test
    fun zoomNeverExceedsCap() {
        for (mode in CaptureMode.entries) for (seed in 1..5) simulate(mode, seed) { s, w, _ ->
            assertTrue(w.zoom <= 1.5 + 1e-9)
            assertTrue(w.zoom <= s.zoomCap + 1e-9)
            assertTrue(w.height >= s.baseCropHeight / 1.5 - 1e-6)
        }
    }

    @Test
    fun cropNeverLeavesFrame() {
        for (mode in CaptureMode.entries) for (seed in 10..15) simulate(mode, seed) { _, w, _ ->
            for (c in w.corners) {
                assertTrue("$mode $w", c.x >= -0.5 && c.y >= -0.5 && c.x <= fw + 0.5 && c.y <= fh + 0.5)
            }
        }
    }

    @Test
    fun faceAlwaysInsideCrop() {
        for (mode in CaptureMode.entries) for (seed in 20..25) simulate(mode, seed) { _, w, f ->
            if (f == null) return@simulate
            for (p in listOf(Vec2(f.minX, f.minY), Vec2(f.maxX, f.minY), Vec2(f.maxX, f.maxY), Vec2(f.minX, f.maxY))) {
                assertTrue("$mode: face corner $p outside $w", w.contains(p))
            }
        }
    }

    @Test
    fun bounceDoesNotHoldZoomOnSustainedMotion() {
        val solver = CropSolver(fw, fh)
        solver.mode = CaptureMode.BOUNCE
        val face = Rect(960.0, 1100.0, 300.0, 360.0)
        var t = 0.0
        var maxLate = 0.0
        while (t < 6) {
            val w = solver.step(t, TrackingSnapshot(t, face, null), 0.9 + 0.1 * sin(t * 20))
            if (t > 2) maxLate = max(maxLate, w.zoom)
            t += dt
        }
        assertTrue("sustained motion must not keep zoom in ($maxLate)", maxLate < 1.01)
    }

    @Test
    fun framingHeightMovesTheShot() {
        fun settled(headroom: Double): Double {
            val solver = CropSolver(fw, fh, SolverParams(headroom = headroom))
            val face = Rect(930.0, 1300.0, 300.0, 360.0)
            var t = 0.0
            var w = solver.step(t, TrackingSnapshot(t, face, null), 0.0)
            while (t < 6) { t += dt; w = solver.step(t, TrackingSnapshot(t, face, null), 0.0) }
            return w.center.y
        }
        assertTrue(settled(0.25) - settled(0.0) > 500)
    }

    @Test
    fun beatsFoundWithin20msAt90And140() {
        for (bpm in listOf(90.0, 140.0)) {
            val sr = 22050.0
            val rng = Random(bpm.toInt())
            val s = FloatArray((30 * sr).toInt()) { rng.nextDouble(-0.01, 0.01).toFloat() }
            val truth = ArrayList<Double>()
            var c = 0.5
            while (c < 29.9) {
                truth.add(c)
                val i0 = (c * sr).toInt()
                for (j in 0 until (0.02 * sr).toInt()) s[i0 + j] += (exp(-j / (0.003 * sr)) * sin(2 * PI * 1800 * j / sr) * 0.8).toFloat()
                c += 60 / bpm
            }
            val a = BeatDetector.analyze(s, sr)
            assertEquals(bpm, a.bpm, 1.0)
            for (tc in truth) {
                val nearest = a.beats.minByOrNull { abs(it.time - tc) }
                assertNotNull(nearest)
                assertTrue("click at $tc missed (nearest ${nearest!!.time})", abs(nearest.time - tc) <= 0.020)
            }
        }
    }

    @Test
    fun energyDecaysSmoothlyWithoutInput() {
        val m = MotionEnergy()
        var t = 0.0
        for (i in 0 until 30) {
            val x = 800 + 400 * sin(i * 0.9)
            m.ingest(EnergyObservation(t, Vec2(1000.0, 1000.0), 300.0, hands = listOf(listOf(Vec2(x, 1500.0), null, null, null, null, null))), 3840.0)
            m.step(t); t += dt
        }
        var prev = m.value
        val last = t - dt
        repeat(120) {
            val v = m.step(t)
            assertTrue(abs(v - prev) <= 6.0 * dt + 1e-9)
            if (t - last > 0.3) assertTrue(v <= prev + 1e-9)
            prev = v; t += dt
        }
        assertTrue(m.value < 0.02)
        assertTrue(hypot(1.0, 0.0) == 1.0)
    }
}

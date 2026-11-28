package com.rudransh.gimbless.core

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.sin

/**
 * Replays the scenarios from shared/golden (written by the Swift core via
 * shared/tools/gen_golden.sh) through the Kotlin port. Same inputs must give the same outputs,
 * so tracking feels identical on iPhone and Android.
 */
class GoldenParityTest {
    private fun golden(name: String): JSONObject {
        val f = listOf("../../shared/golden/$name", "../shared/golden/$name", "shared/golden/$name")
            .map { File(it) }.first { it.exists() }
        return JSONObject(f.readText())
    }

    // Same formulas as shared/tools/golden/main.swift.
    private fun face(t: Double): Rect {
        val fx = 1080 + 260 * sin(1.3 * t) + 40 * sin(7 * t)
        val fy = 1300 + 120 * sin(0.9 * t) + 30 * sin(9 * t)
        val w = 340 + 60 * sin(0.5 * t)
        val h = w * 1.18
        return Rect(fx - w / 2, fy - h / 2, w, h)
    }

    private fun energy(t: Double): Double {
        val spike = if (t % 1.7 < 0.12) 1.0 else 0.0
        return max(spike, 0.3 + 0.3 * sin(5 * t))
    }

    private fun faceVisible(t: Double) = !(t >= 5.0 && t < 6.6) && !(t >= 9.0 && t < 9.4)

    private fun params(p: JSONObject) = SolverParams().apply {
        if (p.has("smoothness")) smoothness = p.getDouble("smoothness")
        if (p.has("deadZone")) deadZone = p.getDouble("deadZone")
        if (p.has("cropSize")) cropSize = p.getDouble("cropSize")
        if (p.has("bounceStrength")) bounceStrength = p.getDouble("bounceStrength")
        if (p.has("wobbleDegrees")) wobbleDegrees = p.getDouble("wobbleDegrees")
        if (p.has("zoomDecay")) zoomDecay = p.getDouble("zoomDecay")
        if (p.has("beatPunch")) beatPunch = p.getDouble("beatPunch")
        if (p.has("pushInSeconds")) pushInSeconds = p.getDouble("pushInSeconds")
        if (p.has("headroom")) headroom = p.getDouble("headroom")
    }

    @Test
    fun cropSolverMatchesSwift() {
        val g = golden("crop_solver.json")
        val scenarios = g.getJSONArray("scenarios")
        var maxErrPx = 0.0
        var maxErrZoom = 0.0
        for (s in 0 until scenarios.length()) {
            val sc = scenarios.getJSONObject(s)
            val fps = sc.getDouble("fps")
            val solver = CropSolver(g.getDouble("frameWidth"), g.getDouble("frameHeight"), params(sc.getJSONObject("params")))
            solver.mode = CaptureMode.fromId(sc.getString("mode"))
            val beats = ArrayList<Beat>()
            var b = 0
            while (b * 0.45 < 20) { beats.add(Beat(b * 0.45, if (b % 2 == 0) 1.0 else 0.6)); b++ }
            solver.beats = beats

            val frames = sc.getJSONArray("frames")
            var snap: TrackingSnapshot? = null
            for (i in 0 until frames.length()) {
                val t = i / fps
                if (i == fps.toInt()) solver.startTake(t)
                if (i % (fps / 15).toInt() == 0) {
                    val f = face(t)
                    val shoulder = if ((t * 2).toInt() % 3 == 0) null else Vec2(f.midX + 50, f.maxY + 300)
                    snap = TrackingSnapshot(t, if (faceVisible(t)) f else null, shoulder)
                }
                val w = solver.step(t, snap, energy(t))
                val e: JSONArray = frames.getJSONArray(i)
                val label = "${sc.getString("paramsName")}/${sc.getString("mode")}/${fps.toInt()}fps frame $i"
                val errs = listOf(w.center.x - e.getDouble(0), w.center.y - e.getDouble(1),
                    w.width - e.getDouble(2), w.height - e.getDouble(3))
                for (err in errs) {
                    maxErrPx = max(maxErrPx, abs(err))
                    assertTrue("$label: position/size off by $err px", abs(err) < 1e-3)
                }
                assertEquals("$label angle", e.getDouble(4), w.angle, 1e-7)
                assertEquals("$label zoom", e.getDouble(5), w.zoom, 1e-7)
                maxErrZoom = max(maxErrZoom, abs(w.zoom - e.getDouble(5)))
            }
        }
        println("CropSolver parity: max position error $maxErrPx px, max zoom error $maxErrZoom")
    }

    @Test
    fun motionEnergyMatchesSwift() {
        val g = golden("motion_energy.json")
        val steps = g.getJSONArray("steps")
        val me = MotionEnergy(g.getDouble("sensitivity"))
        for (k in 0 until steps.length()) {
            val t = k / 60.0
            if (k % 3 == 0 && !(t > 5.5 && t < 6.5)) {
                val wx = 900 + 300 * sin(t * 6); val wy = 2400 + 200 * sin(t * 4)
                var obs = EnergyObservation(t, Vec2(1080 + 30 * sin(t), 1300.0), 420.0)
                if (!(t > 2.5 && t < 3.5)) {
                    obs = obs.copy(hands = listOf(listOf(Vec2(wx, wy), Vec2(wx + 40, wy - 60), null,
                        Vec2(wx + 10, wy - 90), Vec2(wx - 10, wy - 85), null)))
                }
                if (!(t > 3.2 && t < 4.2)) {
                    obs = obs.copy(rightWrist = Vec2(wx, wy + 10), leftElbow = Vec2(700 + 50 * sin(t * 3), 2600.0))
                }
                me.ingest(obs, 3840.0)
            }
            val v = me.step(t)
            val e = steps.getJSONArray(k)
            assertEquals("energy at step $k", e.getDouble(0), v, 1e-9)
            assertEquals("source at step $k", e.getDouble(1).toInt(), me.source.ordinal)
        }
    }

    private fun clickTrack(bpm: Double, seconds: Double, sr: Double): FloatArray {
        val s = FloatArray((seconds * sr).toInt()) { i -> (0.01 * sin(i * 0.731) * sin(i * 0.0123)).toFloat() }
        var c = 0.5
        while (c < seconds - 0.1) {
            val i0 = (c * sr).toInt()
            for (j in 0 until (0.02 * sr).toInt()) {
                if (i0 + j >= s.size) break
                s[i0 + j] += (exp(-j / (0.003 * sr)) * sin(2 * Math.PI * 1800 * j / sr) * 0.8).toFloat()
            }
            c += 60 / bpm
        }
        return s
    }

    @Test
    fun beatDetectorMatchesSwift() {
        val cases = golden("beat_detector.json").getJSONArray("cases")
        for (i in 0 until cases.length()) {
            val c = cases.getJSONObject(i)
            val sr = c.getDouble("sampleRate")
            val a = BeatDetector.analyze(clickTrack(c.getDouble("bpm"), c.getDouble("seconds"), sr), sr)
            val expected = c.getJSONArray("beats")
            assertEquals("beat count at ${c.getDouble("bpm")} BPM", expected.length(), a.beats.size)
            for (k in 0 until expected.length()) {
                assertEquals("beat $k time", expected.getJSONArray(k).getDouble(0), a.beats[k].time, 0.001)
                assertEquals("beat $k strength", expected.getJSONArray(k).getDouble(1), a.beats[k].strength, 0.02)
            }
            assertEquals("bpm", c.getDouble("detectedBpm"), a.bpm, 0.05)
        }
    }
}

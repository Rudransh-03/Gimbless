package com.rudransh.gimbless.core

import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.floor
import kotlin.math.ln
import kotlin.math.log2
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.sqrt

// Kotlin port of FollowCam/Core/BeatDetector.swift. The Swift version uses Accelerate; this one
// reproduces its exact conventions (vDSP_HANN_NORM window = 0.8165 * (1 - cos), and vDSP's real
// FFT returns 2x the plain DFT), so both platforms find the same beats.

data class BeatAnalysis(val bpm: Double, val beats: List<Beat>, val duration: Double)

object BeatDetector {
    data class Config(val minBPM: Double = 60.0, val maxBPM: Double = 200.0, val tightness: Double = 100.0)

    /** Empirical onset position inside the analysis window (fraction of window length). */
    const val CALIBRATION = 0.75

    fun analyze(samples: FloatArray, sampleRate: Double, config: Config = Config()): BeatAnalysis {
        val duration = samples.size / sampleRate
        val onset = onsetEnvelope(samples, sampleRate)
        if (onset.envelope.size <= 16) return BeatAnalysis(0.0, emptyList(), duration)
        val period = estimatePeriod(onset.envelope, onset.hopSeconds, config)
            ?: return BeatAnalysis(0.0, emptyList(), duration)
        val frames = trackBeats(onset.envelope, period, config.tightness)
        if (frames.isEmpty()) return BeatAnalysis(60 / (period * onset.hopSeconds), emptyList(), duration)

        val env = onset.envelope
        val atBeats = frames.map { env[it] }.sorted()
        val ref = max(atBeats[((atBeats.size - 1) * 0.9).toInt()], 1e-6f)

        val beats = ArrayList<Beat>()
        for (f in frames) {
            var pos = f.toDouble()
            if (f > 0 && f < env.size - 1) {
                val a = env[f - 1].toDouble(); val b = env[f].toDouble(); val c = env[f + 1].toDouble()
                val den = a - 2 * b + c
                if (den < 0) pos += clamp(0.5 * (a - c) / den, -0.5, 0.5)
            }
            val t = pos * onset.hopSeconds + onset.offsetSeconds
            if (t < 0 || t > duration) continue
            beats.add(Beat(t, clamp(env[f].toDouble() / ref.toDouble(), 0.15, 1.0)))
        }

        var bpm = 60 / (period * onset.hopSeconds)
        if (beats.size > 2) {
            val gaps = beats.zipWithNext { a, b -> b.time - a.time }.sorted()
            bpm = 60 / gaps[gaps.size / 2]
        }
        return BeatAnalysis(bpm, beats, duration)
    }

    class Onset(val envelope: FloatArray, val hopSeconds: Double, val offsetSeconds: Double)

    fun onsetEnvelope(input: FloatArray, sampleRate: Double): Onset {
        var n = 1
        while (n < sampleRate * 0.046) n = n shl 1
        val hop = max(n / 8, 1)
        val half = n / 2
        if (input.size < n) return Onset(FloatArray(0), hop / sampleRate, 0.0)

        var peak = 0f
        for (v in input) peak = max(peak, abs(v))
        val samples = if (peak > 0) FloatArray(input.size) { input[it] * (1 / peak) } else input

        val window = FloatArray(n) { (0.8164966 * (1 - cos(2 * PI * it / n))).toFloat() }
        val fft = RealFft(n)

        val frameCount = (samples.size - n) / hop + 1
        val flux = FloatArray(frameCount)
        val windowed = FloatArray(n)
        var mags = FloatArray(half)
        var prev = FloatArray(half)
        for (f in 0 until frameCount) {
            val base = f * hop
            for (i in 0 until n) windowed[i] = samples[base + i] * window[i]
            fft.magnitudes(windowed, mags)
            mags[0] = 0f
            for (k in 0 until half) mags[k] = ln(1f + 100f * mags[k])
            if (f > 0) {
                var sum = 0f
                for (k in 0 until half) {
                    val d = mags[k] - prev[k]
                    if (d > 0) sum += d
                }
                flux[f] = sum
            }
            val tmp = prev; prev = mags; mags = tmp
        }

        val hopSeconds = hop / sampleRate
        val radius = max((0.125 / hopSeconds).toInt(), 1)
        val prefix = DoubleArray(frameCount + 1)
        for (i in 0 until frameCount) prefix[i + 1] = prefix[i] + flux[i]
        val env = FloatArray(frameCount)
        for (i in 0 until frameCount) {
            val lo = max(0, i - radius); val hi = min(frameCount, i + radius + 1)
            val mean = (prefix[hi] - prefix[lo]) / (hi - lo)
            env[i] = max(0f, flux[i] - mean.toFloat())
        }
        var mean = 0.0
        for (v in env) mean += v
        mean /= frameCount
        var variance = 0.0
        for (v in env) variance += (v - mean) * (v - mean)
        val sd = sqrt(variance / frameCount).toFloat()
        if (sd > 0) {
            val inv = 1 / sd
            for (i in 0 until frameCount) env[i] *= inv
        }
        return Onset(env, hopSeconds, n * CALIBRATION / sampleRate)
    }

    fun estimatePeriod(env: FloatArray, hop: Double, config: Config = Config()): Double? {
        val minLag = max(((60 / config.maxBPM) / hop).toInt(), 2)
        val maxLag = min(((60 / config.minBPM) / hop).toInt() + 1, env.size / 2)
        if (maxLag <= minLag + 2) return null

        var m = 0.0
        for (v in env) m += v
        val mf = (m / env.size).toFloat()
        val centered = FloatArray(env.size) { env[it] - mf }

        val acf = DoubleArray(maxLag + 2)
        for (lag in max(1, minLag - 1)..(maxLag + 1)) {
            if (lag >= env.size) continue
            var dot = 0f
            for (i in 0 until env.size - lag) dot += centered[i] * centered[i + lag]
            acf[lag] = dot.toDouble() / (env.size - lag)
        }

        var bestLag = -1
        var bestScore = Double.NEGATIVE_INFINITY
        for (lag in minLag..maxLag) {
            val bpm = 60 / (lag * hop)
            val octaves = log2(bpm / 120)
            val prior = exp(-0.5 * (octaves / 0.9) * (octaves / 0.9))
            val score = acf[lag] * prior
            if (score > bestScore) { bestScore = score; bestLag = lag }
        }
        if (bestLag <= 0 || bestScore <= 0) return null

        var period = bestLag.toDouble()
        if (bestLag - 1 >= 1 && bestLag + 1 < acf.size) {
            val a = acf[bestLag - 1]; val b = acf[bestLag]; val c = acf[bestLag + 1]
            val den = a - 2 * b + c
            if (den < 0) period += clamp(0.5 * (a - c) / den, -0.5, 0.5)
        }
        return period
    }

    fun trackBeats(env: FloatArray, period: Double, tightness: Double): List<Int> {
        val count = env.size
        if (count == 0 || period <= 1) return emptyList()
        val score = DoubleArray(count)
        val back = IntArray(count) { -1 }
        val lo = floor(period / 2).toInt(); val hi = ceil(period * 2).toInt()

        for (t in 0 until count) {
            val local = env[t].toDouble()
            var best = Double.NEGATIVE_INFINITY
            var arg = -1
            val start = max(0, t - hi); val end = t - lo
            if (end >= start) {
                for (tau in start..end) {
                    val l = ln((t - tau) / period)
                    val s = score[tau] - tightness * l * l
                    if (s > best) { best = s; arg = tau }
                }
            }
            if (arg >= 0 && best > 0) {
                score[t] = local + best
                back[t] = arg
            } else {
                score[t] = local
            }
        }

        val tailStart = max(0, count - ceil(period).toInt())
        var last = tailStart
        for (t in tailStart until count) if (score[t] > score[last]) last = t

        val beats = ArrayList<Int>()
        var t = last
        while (t >= 0) {
            beats.add(t)
            t = back[t]
        }
        beats.reverse()

        val strong = beats.map { env[it] }.sorted()
        val floorV = if (strong.isEmpty()) 0f else strong[strong.size / 2] * 0.1f
        while (beats.isNotEmpty() && env[beats.first()] < floorV) beats.removeAt(0)
        while (beats.isNotEmpty() && env[beats.last()] < floorV) beats.removeAt(beats.size - 1)
        return beats
    }
}

/** Radix-2 FFT of a real block; magnitudes are scaled like vDSP_fft_zrip (2x the plain DFT). */
class RealFft(private val n: Int) {
    private val levels = log2(n.toDouble()).toInt()
    private val cosT = DoubleArray(n / 2) { cos(2 * PI * it / n) }
    private val sinT = DoubleArray(n / 2) { sin(2 * PI * it / n) }
    private val rev = IntArray(n) { Integer.reverse(it) ushr (32 - levels) }
    private val re = DoubleArray(n)
    private val im = DoubleArray(n)

    init { require(n >= 2 && (n and (n - 1)) == 0) { "n must be a power of two" } }

    fun magnitudes(x: FloatArray, out: FloatArray) {
        for (i in 0 until n) { re[rev[i]] = x[i].toDouble(); im[rev[i]] = 0.0 }
        var size = 2
        while (size <= n) {
            val halfSize = size / 2
            val step = n / size
            var i = 0
            while (i < n) {
                var k = 0
                for (j in i until i + halfSize) {
                    val l = j + halfSize
                    val tre = re[l] * cosT[k] + im[l] * sinT[k]
                    val tim = -re[l] * sinT[k] + im[l] * cosT[k]
                    re[l] = re[j] - tre; im[l] = im[j] - tim
                    re[j] += tre; im[j] += tim
                    k += step
                }
                i += size
            }
            size *= 2
        }
        for (k in 0 until n / 2) out[k] = (2 * sqrt(re[k] * re[k] + im[k] * im[k])).toFloat()
    }
}

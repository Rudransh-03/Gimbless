package com.rudransh.gimbless.gl

import com.rudransh.gimbless.core.CropWindow
import com.rudransh.gimbless.core.Vec2
import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * Checks that output UV maps to the right place in the camera buffer. Buffer positions are given
 * as (bx, by) with by = 0 at the buffer's top row, which is what a SurfaceTexture sampler reads at
 * texture t = by.
 */
class TextureMapTest {
    private val full = CropWindow(Vec2(540.0, 960.0), 1080.0, 1920.0, 0.0, 1.0)

    /** Column-major 4x4 from a 2D affine s' = a*s + b*t + c, t' = d*s + e*t + f. */
    private fun st(a: Float, b: Float, c: Float, d: Float, e: Float, f: Float) =
        FloatArray(16).also { it[0] = a; it[4] = b; it[12] = c; it[1] = d; it[5] = e; it[13] = f; it[10] = 1f; it[15] = 1f }

    // Typical matrices. Standard texture coords (s, t) have origin bottom-left of the displayed image.
    private val vflip = st(1f, 0f, 0f, 0f, -1f, 1f)                  // no rotation (sensor already upright)
    private val rot90 = st(0f, -1f, 1f, -1f, 0f, 1f)                 // framework turned a 90° sensor upright
    private val rot90Mirror = st(0f, -1f, 1f, 1f, 0f, 0f)            // ...and mirrored it (front camera)

    private fun at(map: DoubleArray, u: Double, v: Double) = TextureMap.apply(map, u, v)

    private fun assertBuffer(label: String, got: Pair<Double, Double>, bx: Double, by: Double) {
        assertEquals("$label bx", bx, got.first, 1e-9)
        assertEquals("$label by", by, got.second, 1e-9)
    }

    @Test
    fun frameworkRotatedBackCamera() {
        // Upright = buffer turned 90° clockwise, so upright top-left is the buffer's bottom-left.
        val m = TextureMap.rowMajor(full, 1080.0, 1920.0, 90, rot90, mirror = false)
        assertBuffer("top-left", at(m, 0.0, 0.0), 0.0, 1.0)
        assertBuffer("top-right", at(m, 1.0, 0.0), 0.0, 0.0)
        assertBuffer("bottom-left", at(m, 0.0, 1.0), 1.0, 1.0)
    }

    @Test
    fun frameworkRotatedAndMirroredFrontCameraIsUnmirrored() {
        // The framework's mirror is undone: we still land on the unmirrored (true) image.
        val m = TextureMap.rowMajor(full, 1080.0, 1920.0, 90, rot90Mirror, mirror = false)
        val plain = TextureMap.rowMajor(full, 1080.0, 1920.0, 90, rot90, mirror = false)
        // Undoing the framework mirror must land on exactly the same buffer pixels as a camera
        // whose framework output was never mirrored.
        for ((u, v) in listOf(0.0 to 0.0, 1.0 to 0.0, 0.3 to 0.7)) {
            val a = at(m, u, v)
            val b = at(plain, u, v)
            assertEquals(b.first, a.first, 1e-9)
            assertEquals(b.second, a.second, 1e-9)
        }
    }

    @Test
    fun noFrameworkRotationFallsBackToManualRotation() {
        // Same answer as the framework path: upright top-left is the buffer's bottom-left (90°).
        val m = TextureMap.rowMajor(full, 1080.0, 1920.0, 90, vflip, mirror = false)
        assertBuffer("top-left", at(m, 0.0, 0.0), 0.0, 1.0)
        assertBuffer("top-right", at(m, 1.0, 0.0), 0.0, 0.0)
    }

    @Test
    fun mirrorAndFlipY() {
        val m = TextureMap.rowMajor(full, 1080.0, 1920.0, 0, vflip, mirror = true)
        assertBuffer("mirrored top-left", at(m, 0.0, 0.0), 1.0, 0.0)
        val f = TextureMap.rowMajor(full, 1080.0, 1920.0, 0, vflip, mirror = false, flipY = true)
        assertBuffer("flipY top-left", at(f, 0.0, 0.0), 0.0, 1.0)
    }

    @Test
    fun cropCentreLandsOnTheWindowCentre() {
        val w = CropWindow(Vec2(300.0, 500.0), 540.0, 960.0, 0.3, 2.0)
        val m = TextureMap.rowMajor(w, 1080.0, 1920.0, 0, vflip, mirror = false)
        assertBuffer("centre", at(m, 0.5, 0.5), 300.0 / 1080, 500.0 / 1920)
    }
}

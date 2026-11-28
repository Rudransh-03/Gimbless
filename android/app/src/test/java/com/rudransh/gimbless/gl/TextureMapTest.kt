package com.rudransh.gimbless.gl

import com.rudransh.gimbless.core.CropWindow
import com.rudransh.gimbless.core.Vec2
import org.junit.Assert.assertEquals
import org.junit.Test

class TextureMapTest {
    private val identity = FloatArray(16).also { it[0] = 1f; it[5] = 1f; it[10] = 1f; it[15] = 1f }
    private val full = CropWindow(Vec2(540.0, 960.0), 1080.0, 1920.0, 0.0, 1.0)

    private fun check(orientation: Int, mirror: Boolean, u: Double, v: Double, s: Double, t: Double) {
        val m = TextureMap.rowMajor(full, 1080.0, 1920.0, orientation, identity, mirror)
        val (x, y) = TextureMap.apply(m, u, v)
        assertEquals("s for $orientation°/$mirror at ($u,$v)", s, x, 1e-9)
        assertEquals("t for $orientation°/$mirror at ($u,$v)", t, y, 1e-9)
    }

    @Test
    fun uprightTopLeftMapsToTheRightBufferCorner() {
        // 0°: output top-left is the buffer's top-left = GL tex (0, 1).
        check(0, false, 0.0, 0.0, 0.0, 1.0)
        check(0, false, 1.0, 1.0, 1.0, 0.0)
        // 270° (typical front camera): upright top-left comes from the buffer's top-right.
        check(270, false, 0.0, 0.0, 1.0, 1.0)
        // 90°: upright top-left comes from the buffer's bottom-left.
        check(90, false, 0.0, 0.0, 0.0, 0.0)
        // Mirror swaps left and right of the output.
        check(0, true, 0.0, 0.0, 1.0, 1.0)
    }

    @Test
    fun cropCentreLandsOnTheWindowCentre() {
        val w = CropWindow(Vec2(300.0, 500.0), 540.0, 960.0, 0.3, 2.0)
        val m = TextureMap.rowMajor(w, 1080.0, 1920.0, 0, identity, false)
        val (s, t) = TextureMap.apply(m, 0.5, 0.5)
        assertEquals(300.0 / 1080, s, 1e-9)
        assertEquals(1 - 500.0 / 1920, t, 1e-9)
    }
}

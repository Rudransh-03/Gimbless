package com.rudransh.gimbless.gl

import com.rudransh.gimbless.core.CropWindow
import kotlin.math.cos
import kotlin.math.sin

/**
 * Builds the 3x3 affine from output UV (top-left origin, 0..1) to camera texture coordinates:
 * mirror -> crop window (centre, size, roll) in upright source pixels -> normalise ->
 * undo the sensor rotation -> GL texture convention -> SurfaceTexture transform.
 * Pure math, unit-tested.
 */
object TextureMap {
    /** Row-major 3x3 multiply: a * b. */
    private fun mul(a: DoubleArray, b: DoubleArray): DoubleArray {
        val r = DoubleArray(9)
        for (i in 0..2) for (j in 0..2) {
            var s = 0.0
            for (k in 0..2) s += a[i * 3 + k] * b[k * 3 + j]
            r[i * 3 + j] = s
        }
        return r
    }

    fun rowMajor(window: CropWindow, srcW: Double, srcH: Double, sensorOrientation: Int, st: FloatArray, mirror: Boolean): DoubleArray {
        val flip = if (mirror) doubleArrayOf(-1.0, 0.0, 1.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0)
                   else doubleArrayOf(1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0)
        val crop = doubleArrayOf(window.width, 0.0, -0.5 * window.width, 0.0, window.height, -0.5 * window.height, 0.0, 0.0, 1.0)
        val c = cos(window.angle); val s = sin(window.angle)
        val rot = doubleArrayOf(c, -s, window.center.x, s, c, window.center.y, 0.0, 0.0, 1.0)
        val norm = doubleArrayOf(1 / srcW, 0.0, 0.0, 0.0, 1 / srcH, 0.0, 0.0, 0.0, 1.0)
        // Upright (u, v) -> sensor buffer (bx, by), both top-left origin. The buffer turned
        // clockwise by sensorOrientation is upright.
        val toBuffer = when (((sensorOrientation % 360) + 360) % 360) {
            90 -> doubleArrayOf(0.0, 1.0, 0.0, -1.0, 0.0, 1.0, 0.0, 0.0, 1.0)
            180 -> doubleArrayOf(-1.0, 0.0, 1.0, 0.0, -1.0, 1.0, 0.0, 0.0, 1.0)
            270 -> doubleArrayOf(0.0, -1.0, 1.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0)
            else -> doubleArrayOf(1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0)
        }
        val glTex = doubleArrayOf(1.0, 0.0, 0.0, 0.0, -1.0, 1.0, 0.0, 0.0, 1.0)
        val stm = doubleArrayOf(
            st[0].toDouble(), st[4].toDouble(), st[12].toDouble(),
            st[1].toDouble(), st[5].toDouble(), st[13].toDouble(),
            0.0, 0.0, 1.0,
        )
        return mul(stm, mul(glTex, mul(toBuffer, mul(norm, mul(rot, mul(crop, flip))))))
    }

    /** Column-major float array for glUniformMatrix3fv. */
    fun columnMajor(rm: DoubleArray) = floatArrayOf(
        rm[0].toFloat(), rm[3].toFloat(), rm[6].toFloat(),
        rm[1].toFloat(), rm[4].toFloat(), rm[7].toFloat(),
        rm[2].toFloat(), rm[5].toFloat(), rm[8].toFloat(),
    )

    fun apply(rm: DoubleArray, x: Double, y: Double) = Pair(rm[0] * x + rm[1] * y + rm[2], rm[3] * x + rm[4] * y + rm[5])
}

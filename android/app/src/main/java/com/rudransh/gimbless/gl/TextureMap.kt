package com.rudransh.gimbless.gl

import com.rudransh.gimbless.core.CropWindow
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.sin

/**
 * Builds the 3x3 affine from output UV (top-left origin, 0..1) to camera texture coordinates:
 * mirror -> crop window (centre, size, roll) in upright source pixels -> normalise -> camera
 * texture space -> SurfaceTexture transform. Pure math, unit-tested.
 *
 * "Upright source" = the camera image as others see you: upright, not mirrored.
 * For SurfaceTexture outputs the camera framework normally already rotates the buffer upright
 * (SENSOR_ORIENTATION) and mirrors front cameras, and puts that in the transform matrix. We
 * detect that from the matrix and only undo the mirror. If a device doesn't rotate, we rotate
 * ourselves (buffer turned clockwise by SENSOR_ORIENTATION is upright).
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

    /** True if the SurfaceTexture matrix already turns the buffer upright. */
    fun stRotates(st: FloatArray, sensorOrientation: Int): Boolean {
        val o = ((sensorOrientation % 360) + 360) % 360
        if (o == 0) return true
        if (o == 180) return st[0] < 0   // a 180° turn flips the x axis (the usual V-flip doesn't)
        return abs(st[1]) > 0.5f || abs(st[4]) > 0.5f
    }

    /** SurfaceTexture matrices carry a V-flip (det < 0); an extra mirror makes det > 0. */
    fun stMirrors(st: FloatArray): Boolean = st[0] * st[5] - st[4] * st[1] > 0

    /** `flipY` renders upside down, so a glReadPixels of the result comes out top row first. */
    fun rowMajor(window: CropWindow, srcW: Double, srcH: Double, sensorOrientation: Int, st: FloatArray,
                 mirror: Boolean, flipY: Boolean = false): DoubleArray {
        val flip = doubleArrayOf(
            if (mirror) -1.0 else 1.0, 0.0, if (mirror) 1.0 else 0.0,
            0.0, if (flipY) -1.0 else 1.0, if (flipY) 1.0 else 0.0,
            0.0, 0.0, 1.0,
        )
        val crop = doubleArrayOf(window.width, 0.0, -0.5 * window.width, 0.0, window.height, -0.5 * window.height, 0.0, 0.0, 1.0)
        val c = cos(window.angle); val s = sin(window.angle)
        val rot = doubleArrayOf(c, -s, window.center.x, s, c, window.center.y, 0.0, 0.0, 1.0)
        val norm = doubleArrayOf(1 / srcW, 0.0, 0.0, 0.0, 1 / srcH, 0.0, 0.0, 0.0, 1.0)
        val toTex = if (stRotates(st, sensorOrientation)) {
            // Displayed (upright, maybe mirrored) image -> standard texture coords (origin bottom-left).
            val m = stMirrors(st)
            doubleArrayOf(if (m) -1.0 else 1.0, 0.0, if (m) 1.0 else 0.0, 0.0, -1.0, 1.0, 0.0, 0.0, 1.0)
        } else {
            // Upright (u, v) -> raw sensor buffer (bx, by), both top-left origin.
            val toBuffer = when (((sensorOrientation % 360) + 360) % 360) {
                90 -> doubleArrayOf(0.0, 1.0, 0.0, -1.0, 0.0, 1.0, 0.0, 0.0, 1.0)
                180 -> doubleArrayOf(-1.0, 0.0, 1.0, 0.0, -1.0, 1.0, 0.0, 0.0, 1.0)
                else -> doubleArrayOf(0.0, -1.0, 1.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0) // 270
            }
            val glTex = doubleArrayOf(1.0, 0.0, 0.0, 0.0, -1.0, 1.0, 0.0, 0.0, 1.0)
            mul(glTex, toBuffer)
        }
        val stm = doubleArrayOf(
            st[0].toDouble(), st[4].toDouble(), st[12].toDouble(),
            st[1].toDouble(), st[5].toDouble(), st[13].toDouble(),
            0.0, 0.0, 1.0,
        )
        return mul(stm, mul(toTex, mul(norm, mul(rot, mul(crop, flip)))))
    }

    /** Column-major float array for glUniformMatrix3fv. */
    fun columnMajor(rm: DoubleArray) = floatArrayOf(
        rm[0].toFloat(), rm[3].toFloat(), rm[6].toFloat(),
        rm[1].toFloat(), rm[4].toFloat(), rm[7].toFloat(),
        rm[2].toFloat(), rm[5].toFloat(), rm[8].toFloat(),
    )

    fun apply(rm: DoubleArray, x: Double, y: Double) = Pair(rm[0] * x + rm[1] * y + rm[2], rm[3] * x + rm[4] * y + rm[5])
}

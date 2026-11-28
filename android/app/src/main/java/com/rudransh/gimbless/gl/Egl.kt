package com.rudransh.gimbless.gl

import android.opengl.EGL14
import android.opengl.EGLConfig
import android.opengl.EGLContext
import android.opengl.EGLDisplay
import android.opengl.EGLExt
import android.opengl.EGLSurface
import android.opengl.GLES11Ext
import android.opengl.GLES20
import android.view.Surface
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer

/**
 * EGL with a "recordable" config so one context feeds both the preview and MediaCodec.
 * HDR: 10-bit RGBA1010102 config, GLES 3, window surfaces tagged BT.2020 HLG.
 * `create` falls back to SDR (8-bit, GLES 2) when the device lacks any HDR piece.
 */
class EglCore private constructor(val hdr: Boolean) {
    val display: EGLDisplay = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
    private var config: EGLConfig? = null
    var context: EGLContext = EGL14.EGL_NO_CONTEXT; private set
    private var pbuffer: EGLSurface = EGL14.EGL_NO_SURFACE

    private fun init(): Boolean {
        val version = IntArray(2)
        if (!EGL14.eglInitialize(display, version, 0, version, 1)) return false
        val bits = if (hdr) intArrayOf(10, 10, 10, 2) else intArrayOf(8, 8, 8, 8)
        val attribs = intArrayOf(
            EGL14.EGL_RED_SIZE, bits[0], EGL14.EGL_GREEN_SIZE, bits[1], EGL14.EGL_BLUE_SIZE, bits[2], EGL14.EGL_ALPHA_SIZE, bits[3],
            EGL14.EGL_RENDERABLE_TYPE, if (hdr) EGL_OPENGL_ES3_BIT else EGL14.EGL_OPENGL_ES2_BIT,
            EGL_RECORDABLE_ANDROID, 1,
            EGL14.EGL_NONE,
        )
        val configs = arrayOfNulls<EGLConfig>(1)
        val num = IntArray(1)
        if (!EGL14.eglChooseConfig(display, attribs, 0, configs, 0, 1, num, 0) || num[0] == 0) return false
        config = configs[0]
        context = EGL14.eglCreateContext(display, config, EGL14.EGL_NO_CONTEXT,
            intArrayOf(EGL14.EGL_CONTEXT_CLIENT_VERSION, if (hdr) 3 else 2, EGL14.EGL_NONE), 0)
        if (context == EGL14.EGL_NO_CONTEXT) return false
        pbuffer = EGL14.eglCreatePbufferSurface(display, config, intArrayOf(EGL14.EGL_WIDTH, 1, EGL14.EGL_HEIGHT, 1, EGL14.EGL_NONE), 0)
        makeCurrent(pbuffer)
        if (hdr) {
            val eglExt = EGL14.eglQueryString(display, EGL14.EGL_EXTENSIONS) ?: ""
            val glExt = GLES20.glGetString(GLES20.GL_EXTENSIONS) ?: ""
            if ("EGL_EXT_gl_colorspace_bt2020_hlg" !in eglExt || "GL_EXT_YUV_target" !in glExt) return false
        }
        return true
    }

    /** Window surface; HDR surfaces carry the BT.2020 HLG colour space. */
    fun windowSurface(surface: Surface): EGLSurface {
        val attrs = if (hdr) intArrayOf(EGL_GL_COLORSPACE_KHR, EGL_GL_COLORSPACE_BT2020_HLG_EXT, EGL14.EGL_NONE)
                    else intArrayOf(EGL14.EGL_NONE)
        return EGL14.eglCreateWindowSurface(display, config, surface, attrs, 0)
    }

    fun makeCurrent(s: EGLSurface) { EGL14.eglMakeCurrent(display, s, s, context) }
    fun makeCurrentPbuffer() = makeCurrent(pbuffer)
    fun swap(s: EGLSurface) = EGL14.eglSwapBuffers(display, s)
    fun setPresentationTime(s: EGLSurface, ns: Long) { EGLExt.eglPresentationTimeANDROID(display, s, ns) }
    fun release(s: EGLSurface) { EGL14.eglDestroySurface(display, s) }

    fun destroy() {
        EGL14.eglMakeCurrent(display, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT)
        if (pbuffer != EGL14.EGL_NO_SURFACE) EGL14.eglDestroySurface(display, pbuffer)
        if (context != EGL14.EGL_NO_CONTEXT) EGL14.eglDestroyContext(display, context)
        EGL14.eglTerminate(display)
    }

    companion object {
        private const val EGL_RECORDABLE_ANDROID = 0x3142
        private const val EGL_OPENGL_ES3_BIT = 0x40
        private const val EGL_GL_COLORSPACE_KHR = 0x309D
        private const val EGL_GL_COLORSPACE_BT2020_HLG_EXT = 0x3540

        /** HDR context if requested and fully supported, else SDR. */
        fun create(wantHdr: Boolean): EglCore {
            if (wantHdr) {
                val h = EglCore(true)
                if (h.init()) return h
                h.destroy()
            }
            val s = EglCore(false)
            check(s.init()) { "EGL init failed" }
            return s
        }
    }
}

/**
 * Draws the camera's external texture through a 3x3 affine that maps output UV (top-left
 * origin) straight to camera texture coordinates: crop + roll + rotate-to-upright + mirror in
 * one pass. Four sub-pixel taps per output pixel give a box-filtered downscale (sharper and less
 * aliased than one bilinear sample).
 *
 * HDR: samples raw 10-bit YUV (GL_EXT_YUV_target) and converts with the BT.2020 limited-range
 * matrix, leaving the HLG transfer untouched for the HLG-tagged output surface (the same approach
 * as CameraX / Media3).
 */
class CropProgram(private val hdr: Boolean) {
    private val program: Int
    private val aPos: Int
    private val aUv: Int
    private val uMap: Int
    private val uTex: Int
    private val uStepX: Int
    private val uStepY: Int
    private val quad: FloatBuffer
    val texture: Int

    init {
        val vs = if (hdr) """
            #version 300 es
            in vec2 aPos;
            in vec2 aUv;
            uniform mat3 uMap;
            out vec2 vTex;
            void main() {
                gl_Position = vec4(aPos, 0.0, 1.0);
                vTex = (uMap * vec3(aUv, 1.0)).xy;
            }
        """.trimIndent() else """
            attribute vec2 aPos;
            attribute vec2 aUv;
            uniform mat3 uMap;
            varying vec2 vTex;
            void main() {
                gl_Position = vec4(aPos, 0.0, 1.0);
                vTex = (uMap * vec3(aUv, 1.0)).xy;
            }
        """.trimIndent()
        val fs = if (hdr) """
            #version 300 es
            #extension GL_OES_EGL_image_external_essl3 : require
            #extension GL_EXT_YUV_target : require
            precision highp float;
            uniform __samplerExternal2DY2YEXT uTex;
            uniform vec2 uStepX;
            uniform vec2 uStepY;
            in vec2 vTex;
            out vec4 outColor;
            // BT.2020 limited range Y'CbCr -> R'G'B' (HLG-encoded values stay HLG-encoded).
            const mat3 kYuvToRgb = mat3(1.1689, 1.1689, 1.1689, 0.0, -0.1881, 2.1502, 1.6853, -0.6530, 0.0);
            void main() {
                vec3 yuv = 0.25 * (texture(uTex, vTex - 0.25 * uStepX - 0.25 * uStepY).xyz
                                 + texture(uTex, vTex + 0.25 * uStepX - 0.25 * uStepY).xyz
                                 + texture(uTex, vTex - 0.25 * uStepX + 0.25 * uStepY).xyz
                                 + texture(uTex, vTex + 0.25 * uStepX + 0.25 * uStepY).xyz);
                outColor = vec4(clamp(kYuvToRgb * (yuv - vec3(0.0625, 0.5, 0.5)), 0.0, 1.0), 1.0);
            }
        """.trimIndent() else """
            #extension GL_OES_EGL_image_external : require
            precision mediump float;
            varying vec2 vTex;
            uniform samplerExternalOES uTex;
            uniform vec2 uStepX;
            uniform vec2 uStepY;
            void main() {
                gl_FragColor = 0.25 * (texture2D(uTex, vTex - 0.25 * uStepX - 0.25 * uStepY)
                                     + texture2D(uTex, vTex + 0.25 * uStepX - 0.25 * uStepY)
                                     + texture2D(uTex, vTex - 0.25 * uStepX + 0.25 * uStepY)
                                     + texture2D(uTex, vTex + 0.25 * uStepX + 0.25 * uStepY));
            }
        """.trimIndent()
        program = link(compile(GLES20.GL_VERTEX_SHADER, vs), compile(GLES20.GL_FRAGMENT_SHADER, fs))
        aPos = GLES20.glGetAttribLocation(program, "aPos")
        aUv = GLES20.glGetAttribLocation(program, "aUv")
        uMap = GLES20.glGetUniformLocation(program, "uMap")
        uTex = GLES20.glGetUniformLocation(program, "uTex")
        uStepX = GLES20.glGetUniformLocation(program, "uStepX")
        uStepY = GLES20.glGetUniformLocation(program, "uStepY")
        // x, y, u, v. UV (0,0) is the output's top-left.
        val data = floatArrayOf(
            -1f, -1f, 0f, 1f,
            1f, -1f, 1f, 1f,
            -1f, 1f, 0f, 0f,
            1f, 1f, 1f, 0f,
        )
        quad = ByteBuffer.allocateDirect(data.size * 4).order(ByteOrder.nativeOrder()).asFloatBuffer().apply { put(data); position(0) }
        val tex = IntArray(1)
        GLES20.glGenTextures(1, tex, 0)
        texture = tex[0]
        GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, texture)
        GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR)
        GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR)
        GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE)
        GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE)
    }

    /** map: row-major 3x3 from TextureMap. The viewport size sets the anti-alias tap spacing. */
    fun draw(map: DoubleArray, viewportX: Int, viewportY: Int, viewportW: Int, viewportH: Int) {
        GLES20.glViewport(viewportX, viewportY, viewportW, viewportH)
        GLES20.glUseProgram(program)
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
        GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, texture)
        GLES20.glUniform1i(uTex, 0)
        GLES20.glUniformMatrix3fv(uMap, 1, false, TextureMap.columnMajor(map), 0)
        // Texture-space step of one output pixel along x and y.
        GLES20.glUniform2f(uStepX, (map[0] / viewportW).toFloat(), (map[3] / viewportW).toFloat())
        GLES20.glUniform2f(uStepY, (map[1] / viewportH).toFloat(), (map[4] / viewportH).toFloat())
        quad.position(0)
        GLES20.glVertexAttribPointer(aPos, 2, GLES20.GL_FLOAT, false, 16, quad)
        GLES20.glEnableVertexAttribArray(aPos)
        quad.position(2)
        GLES20.glVertexAttribPointer(aUv, 2, GLES20.GL_FLOAT, false, 16, quad)
        GLES20.glEnableVertexAttribArray(aUv)
        GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)
    }

    private fun compile(type: Int, src: String): Int {
        val s = GLES20.glCreateShader(type)
        GLES20.glShaderSource(s, src)
        GLES20.glCompileShader(s)
        val ok = IntArray(1)
        GLES20.glGetShaderiv(s, GLES20.GL_COMPILE_STATUS, ok, 0)
        check(ok[0] != 0) { "shader: " + GLES20.glGetShaderInfoLog(s) }
        return s
    }

    private fun link(vs: Int, fs: Int): Int {
        val p = GLES20.glCreateProgram()
        GLES20.glAttachShader(p, vs)
        GLES20.glAttachShader(p, fs)
        GLES20.glLinkProgram(p)
        val ok = IntArray(1)
        GLES20.glGetProgramiv(p, GLES20.GL_LINK_STATUS, ok, 0)
        check(ok[0] != 0) { "link: " + GLES20.glGetProgramInfoLog(p) }
        return p
    }
}

/** Small 8-bit offscreen target for the tracker: the upright frame, read back as RGBA. */
class AnalysisTarget(val width: Int, val height: Int) {
    private val fbo: Int
    private val tex: Int
    private val buffer: ByteBuffer = ByteBuffer.allocateDirect(width * height * 4).order(ByteOrder.nativeOrder())

    init {
        val t = IntArray(1)
        GLES20.glGenTextures(1, t, 0)
        tex = t[0]
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, tex)
        GLES20.glTexImage2D(GLES20.GL_TEXTURE_2D, 0, GLES20.GL_RGBA, width, height, 0, GLES20.GL_RGBA, GLES20.GL_UNSIGNED_BYTE, null)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR)
        val f = IntArray(1)
        GLES20.glGenFramebuffers(1, f, 0)
        fbo = f[0]
        GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, fbo)
        GLES20.glFramebufferTexture2D(GLES20.GL_FRAMEBUFFER, GLES20.GL_COLOR_ATTACHMENT0, GLES20.GL_TEXTURE_2D, tex, 0)
        GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, 0)
    }

    /** Renders with `draw` into the target and returns the RGBA pixels (top row first). */
    fun capture(draw: () -> Unit): ByteBuffer {
        GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, fbo)
        draw()
        buffer.position(0)
        GLES20.glReadPixels(0, 0, width, height, GLES20.GL_RGBA, GLES20.GL_UNSIGNED_BYTE, buffer)
        GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, 0)
        buffer.position(0)
        return buffer
    }
}

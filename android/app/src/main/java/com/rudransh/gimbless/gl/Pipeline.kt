package com.rudransh.gimbless.gl

import android.graphics.Bitmap
import android.graphics.SurfaceTexture
import android.opengl.EGLSurface
import android.opengl.GLES20
import android.os.Handler
import android.os.HandlerThread
import android.util.Log
import android.view.Surface
import com.rudransh.gimbless.AppSettings
import com.rudransh.gimbless.core.Beat
import com.rudransh.gimbless.core.CropSolver
import com.rudransh.gimbless.core.CropWindow
import com.rudransh.gimbless.core.MotionEnergy
import com.rudransh.gimbless.core.Rect
import com.rudransh.gimbless.core.Vec2
import com.rudransh.gimbless.record.Recorder
import com.rudransh.gimbless.vision.Tracker

/** Snapshot for the debug overlay. */
data class DebugInfo(
    val sourceW: Double = 0.0,
    val sourceH: Double = 0.0,
    val window: CropWindow? = null,
    val face: Rect? = null,
    val hands: List<Vec2> = emptyList(),
    val body: List<Vec2> = emptyList(),
    val energy: Double = 0.0,
    val energySource: String = "none",
    val visionHz: Double = 0.0,
    val visionMs: Double = 0.0,
    val renderFps: Double = 0.0,
    val zoomCap: Double = 1.0,
    val edgeHint: String? = null,
)

/**
 * Per-frame work on a dedicated GL thread (Android counterpart of the iOS FramePipeline):
 * camera frame -> small upright copy for the tracker -> energy -> CropSolver -> draw the crop to
 * the preview (selfie-mirrored) and, while recording, to the encoder surface.
 * `wantHdr`: 10-bit HLG end to end when the GPU supports it (see `hdr`).
 */
class Pipeline(
    private val sourceW: Double,
    private val sourceH: Double,
    private val sensorOrientation: Int,
    bufferW: Int,
    bufferH: Int,
    private val tracker: Tracker,
    @Volatile var settings: AppSettings,
    wantHdr: Boolean,
) {
    private val thread = HandlerThread("gl").apply { start() }
    private val handler = Handler(thread.looper)
    private lateinit var egl: EglCore
    private lateinit var program: CropProgram
    lateinit var surfaceTexture: SurfaceTexture; private set
    private val stMatrix = FloatArray(16)
    /** True when the GL side runs 10-bit HLG (camera and encoder must then be HLG too). */
    var hdr = false; private set
    private lateinit var analysis: AnalysisTarget
    private lateinit var analysisBitmaps: Array<Bitmap>
    private var nextBitmap = 0
    private var lastSubmit = -1.0
    /** Debug: write the next tracker frame to this file (set via the launch extra "dumpAnalysis"). */
    @Volatile var dumpAnalysisTo: java.io.File? = null
    /** Debug demo input (a video file instead of the camera): stamp frames with the monotonic clock. */
    @Volatile var useWallClock = false

    private var previewSurface: EGLSurface? = null
    private var previewW = 0
    private var previewH = 0
    private var encoderSurface: EGLSurface? = null
    private var recorder: Recorder? = null
    @Volatile private var pinnedStartNs: Long? = null
    private var takeStarted = false

    private val solver = CropSolver(sourceW, sourceH, settings.solver)
    private val energy = MotionEnergy()
    @Volatile var beats: List<Beat> = emptyList()
    private var lastTrackingTime = -1.0

    var onDebug: ((DebugInfo) -> Unit)? = null
    var onTakeStarted: (() -> Unit)? = null
    private var lastDebug = 0.0
    private val frameTimes = ArrayDeque<Double>()
    private val visionTimes = ArrayDeque<Double>()
    private var pinnedSince: Double? = null
    private var perfStart = System.nanoTime()
    private var perfFrames = 0
    private var perfBusyNs = 0L
    private var pinnedEdge: String? = null

    init {
        val ready = Object()
        var done = false
        handler.post {
            egl = EglCore.create(wantHdr)
            hdr = egl.hdr
            program = CropProgram(hdr)
            val aw = 360
            val ah = Math.round(aw * sourceH / sourceW).toInt()
            analysis = AnalysisTarget(aw, ah)
            analysisBitmaps = Array(2) { Bitmap.createBitmap(aw, ah, Bitmap.Config.ARGB_8888) }
            surfaceTexture = SurfaceTexture(program.texture).apply {
                setDefaultBufferSize(bufferW, bufferH)
                setOnFrameAvailableListener({ onFrame() }, handler)
            }
            synchronized(ready) { done = true; ready.notifyAll() }
        }
        synchronized(ready) { while (!done) ready.wait() }
    }

    fun setPreviewSurface(surface: Surface?, width: Int, height: Int) = handler.post {
        previewSurface?.let { egl.makeCurrentPbuffer(); egl.release(it) }
        previewSurface = surface?.let { egl.windowSurface(it) }
        previewW = width; previewH = height
    }

    /** Arms recording. `startNs` pins frame 0 (Beat Sync); null = the next frame. */
    fun beginRecording(rec: Recorder, startNs: Long?) = handler.post {
        recorder = rec
        encoderSurface = egl.windowSurface(rec.inputSurface)
        pinnedStartNs = startNs
        takeStarted = false
    }

    /** Stops drawing into the encoder; returns once the GL thread has let go of its surface. */
    fun endRecording(): Recorder? {
        val lock = Object()
        var out: Recorder? = null
        var done = false
        handler.post {
            encoderSurface?.let { egl.makeCurrentPbuffer(); egl.release(it) }
            encoderSurface = null
            out = recorder
            recorder = null
            solver.endTake()
            synchronized(lock) { done = true; lock.notifyAll() }
        }
        synchronized(lock) { while (!done) lock.wait() }
        return out
    }

    private fun onFrame() {
        val t0 = System.nanoTime()
        try {
            egl.makeCurrentPbuffer()
            surfaceTexture.updateTexImage()
            surfaceTexture.getTransformMatrix(stMatrix)
            val ns = if (useWallClock) System.nanoTime() else surfaceTexture.timestamp
            val time = ns / 1e9
            val s = settings
            solver.params = s.solver
            solver.mode = s.mode
            solver.beats = beats
            energy.sensitivity = s.energySensitivity

            // Tracker input: a small upright, unmirrored copy read back from the GPU.
            if (!tracker.isBusy && time - lastSubmit >= 1 / tracker.maxRateHz - 0.002) {
                lastSubmit = time
                val full = CropWindow(Vec2(sourceW / 2, sourceH / 2), sourceW, sourceH, 0.0, 1.0)
                val map = TextureMap.rowMajor(full, sourceW, sourceH, sensorOrientation, stMatrix, mirror = false, flipY = true)
                val pixels = analysis.capture { program.draw(map, 0, 0, analysis.width, analysis.height) }
                val bmp = analysisBitmaps[nextBitmap]
                nextBitmap = 1 - nextBitmap
                bmp.copyPixelsFromBuffer(pixels)
                dumpAnalysisTo?.let { f ->
                    dumpAnalysisTo = null
                    f.outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
                }
                tracker.submit(bmp, time)
            }

            val r = tracker.latest.get()
            if (r != null && r.snapshot.time != lastTrackingTime) {
                lastTrackingTime = r.snapshot.time
                energy.ingest(r.energy, sourceH)
                visionTimes.addLast(time)
            }
            val e = energy.step(time)

            val rec = recorder
            var drawEncoder = false
            if (rec != null) {
                val pinned = pinnedStartNs
                if (!takeStarted && (pinned == null || ns >= pinned)) {
                    val start = pinned ?: ns
                    rec.startNs = start
                    solver.startTake(start / 1e9)
                    takeStarted = true
                    onTakeStarted?.invoke()
                }
                drawEncoder = takeStarted
            }

            val window = solver.step(time, r?.snapshot, e)
            updateEdgeHint(window, time, r?.snapshot?.face != null)

            if (drawEncoder) {
                encoderSurface?.let { surf ->
                    egl.makeCurrent(surf)
                    val map = TextureMap.rowMajor(window, sourceW, sourceH, sensorOrientation, stMatrix, s.mirrorSaved)
                    program.draw(map, 0, 0, rec!!.width, rec.height)
                    egl.setPresentationTime(surf, ns)
                    egl.swap(surf)
                }
            }
            previewSurface?.let { surf ->
                egl.makeCurrent(surf)
                GLES20.glViewport(0, 0, previewW, previewH)
                GLES20.glClearColor(0f, 0f, 0f, 1f)
                GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT)
                // Aspect-fit 9:16, always mirrored like a selfie.
                var vw = previewW; var vh = (previewW * 16) / 9
                if (vh > previewH) { vh = previewH; vw = (previewH * 9) / 16 }
                val map = TextureMap.rowMajor(window, sourceW, sourceH, sensorOrientation, stMatrix, true)
                program.draw(map, (previewW - vw) / 2, (previewH - vh) / 2, vw, vh)
                egl.swap(surf)
            }

            frameTimes.addLast(time)
            if (time - lastDebug >= 0.1) {
                lastDebug = time
                while (frameTimes.isNotEmpty() && time - frameTimes.first() > 1) frameTimes.removeFirst()
                while (visionTimes.isNotEmpty() && time - visionTimes.first() > 1) visionTimes.removeFirst()
                onDebug?.invoke(DebugInfo(
                    sourceW, sourceH, window, r?.snapshot?.face, r?.hands.orEmpty(), r?.body.orEmpty(), e,
                    energy.source.name.lowercase(), visionTimes.size.toDouble(), r?.durationMs ?: 0.0,
                    frameTimes.size.toDouble(), solver.zoomCap,
                    pinnedSince?.let { if (time - it > 1.5) pinnedEdge else null },
                ))
            }
        } catch (t: Throwable) {
            Log.e("Gimbless.GL", "frame failed", t)
        }
        // Every 5 s: frames per second and average time spent per frame.
        val now = System.nanoTime()
        perfFrames++
        perfBusyNs += now - t0
        if (now - perfStart >= 5_000_000_000L) {
            Log.i("Gimbless.GL", "perf: %.1f fps, %.1f ms/frame, tracker %d Hz".format(
                perfFrames * 1e9 / (now - perfStart), perfBusyNs / 1e6 / perfFrames, visionTimes.size))
            perfStart = now; perfFrames = 0; perfBusyNs = 0
        }
    }

    private fun updateEdgeHint(w: CropWindow, time: Double, hasFace: Boolean) {
        val xs = w.corners.map { it.x }; val ys = w.corners.map { it.y }
        val tol = 0.01 * sourceH
        val edge = when {
            !hasFace -> null
            ys.max() >= sourceH - tol -> "Frame at bottom edge: lower the phone or tilt it down"
            ys.min() <= tol -> "Frame at top edge: raise the phone or tilt it up"
            xs.min() <= tol || xs.max() >= sourceW - tol -> "Frame at side edge: move to the centre of the camera view"
            else -> null
        }
        if (edge != pinnedEdge) pinnedSince = if (edge == null) null else time
        pinnedEdge = edge
    }

    fun release() {
        handler.post {
            previewSurface?.let { egl.makeCurrentPbuffer(); egl.release(it) }
            previewSurface = null
            surfaceTexture.release()
            egl.destroy()
            thread.quitSafely()
        }
    }
}

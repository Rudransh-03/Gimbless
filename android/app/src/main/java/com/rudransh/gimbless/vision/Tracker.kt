package com.rudransh.gimbless.vision

import android.media.ImageReader
import android.os.Handler
import android.os.HandlerThread
import com.google.android.gms.tasks.Tasks
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.face.Face
import com.google.mlkit.vision.face.FaceDetection
import com.google.mlkit.vision.face.FaceDetectorOptions
import com.google.mlkit.vision.pose.Pose
import com.google.mlkit.vision.pose.PoseDetection
import com.google.mlkit.vision.pose.PoseLandmark
import com.google.mlkit.vision.pose.defaults.PoseDetectorOptions
import com.rudransh.gimbless.core.EnergyObservation
import com.rudransh.gimbless.core.Rect
import com.rudransh.gimbless.core.TrackingSnapshot
import com.rudransh.gimbless.core.Vec2
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

/** Everything one tracker pass found, in upright source pixels (top-left origin). */
data class TrackingResult(
    val snapshot: TrackingSnapshot,
    val energy: EnergyObservation,
    val hands: List<Vec2>,
    val body: List<Vec2>,
    val durationMs: Double,
)

/**
 * ML Kit face + pose on the small YUV stream (Android's counterpart of the iOS Vision tracker).
 * Pose gives shoulders, elbows, wrists and hand points (thumb, index, pinky), which feed the same
 * energy model as iOS. Frames are dropped while busy; nothing queues up.
 */
class Tracker(
    private val sourceWidth: Double,
    private val sourceHeight: Double,
    private val sensorOrientation: Int,
) {
    private val thread = HandlerThread("tracker").apply { start() }
    val handler = Handler(thread.looper)
    private val executor = Executors.newSingleThreadExecutor()
    private val busy = AtomicBoolean(false)
    private var lastSubmitNs = 0L
    @Volatile var maxRateHz = 30.0
    val latest = AtomicReference<TrackingResult?>(null)

    private val faces = FaceDetection.getClient(
        FaceDetectorOptions.Builder()
            .setPerformanceMode(FaceDetectorOptions.PERFORMANCE_MODE_FAST)
            .setMinFaceSize(0.1f)
            .build()
    )
    private val poses = PoseDetection.getClient(
        PoseDetectorOptions.Builder().setDetectorMode(PoseDetectorOptions.STREAM_MODE).build()
    )

    val listener = ImageReader.OnImageAvailableListener { reader ->
        val image = reader.acquireLatestImage() ?: return@OnImageAvailableListener
        val ts = image.timestamp
        if (busy.get() || ts - lastSubmitNs < (1e9 / maxRateHz).toLong() - 2_000_000) {
            image.close()
            return@OnImageAvailableListener
        }
        busy.set(true)
        lastSubmitNs = ts
        val start = System.nanoTime()
        // ML Kit returns coordinates in the rotated (upright) analysis image.
        val turned = sensorOrientation % 180 != 0
        val upW = (if (turned) image.height else image.width).toDouble()
        val upH = (if (turned) image.width else image.height).toDouble()
        val input = InputImage.fromMediaImage(image, sensorOrientation)
        val faceTask = faces.process(input)
        val poseTask = poses.process(input)
        Tasks.whenAllComplete(faceTask, poseTask).addOnCompleteListener(executor) {
            try {
                val f = if (faceTask.isSuccessful) faceTask.result else emptyList()
                val p = if (poseTask.isSuccessful) poseTask.result else null
                latest.set(build(ts / 1e9, f, p, sourceWidth / upW, sourceHeight / upH, (System.nanoTime() - start) / 1e6))
            } finally {
                image.close()
                busy.set(false)
            }
        }
    }

    private fun build(time: Double, faces: List<Face>, pose: Pose?, sx: Double, sy: Double, ms: Double): TrackingResult {
        fun pt(x: Float, y: Float) = Vec2(x * sx, y * sy)
        val face = faces.maxByOrNull { it.boundingBox.width() * it.boundingBox.height() }?.boundingBox?.let {
            Rect(it.left * sx, it.top * sy, it.width() * sx, it.height() * sy)
        }
        fun lm(type: Int): Vec2? = pose?.getPoseLandmark(type)?.takeIf { it.inFrameLikelihood > 0.5f }?.position?.let { pt(it.x, it.y) }

        val ls = lm(PoseLandmark.LEFT_SHOULDER); val rs = lm(PoseLandmark.RIGHT_SHOULDER)
        val shoulderMid = if (ls != null && rs != null) Vec2((ls.x + rs.x) / 2, (ls.y + rs.y) / 2) else null
        val lw = lm(PoseLandmark.LEFT_WRIST); val rw = lm(PoseLandmark.RIGHT_WRIST)
        val le = lm(PoseLandmark.LEFT_ELBOW); val re = lm(PoseLandmark.RIGHT_ELBOW)
        // Same fixed order as iOS: wrist, thumb, index, middle, ring, little (pose has no middle/ring).
        val hands = listOf(
            listOf(lw, lm(PoseLandmark.LEFT_THUMB), lm(PoseLandmark.LEFT_INDEX), null, null, lm(PoseLandmark.LEFT_PINKY)),
            listOf(rw, lm(PoseLandmark.RIGHT_THUMB), lm(PoseLandmark.RIGHT_INDEX), null, null, lm(PoseLandmark.RIGHT_PINKY)),
        ).filter { h -> h.any { it != null } }

        val energy = EnergyObservation(
            time = time,
            faceCenter = face?.let { Vec2(it.midX, it.midY) },
            faceHeight = face?.height,
            hands = hands,
            leftWrist = lw, rightWrist = rw, leftElbow = le, rightElbow = re,
        )
        return TrackingResult(
            snapshot = TrackingSnapshot(time, face, shoulderMid),
            energy = energy,
            hands = hands.flatten().filterNotNull(),
            body = listOfNotNull(ls, rs, le, re, lw, rw),
            durationMs = ms,
        )
    }

    fun close() {
        faces.close()
        poses.close()
        thread.quitSafely()
        executor.shutdown()
    }
}

package com.rudransh.gimbless.vision

import android.graphics.Bitmap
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
 * ML Kit face + pose on a small upright copy of the frame that the GL pipeline reads back
 * (Android's counterpart of the iOS Vision tracker). Pose gives shoulders, elbows, wrists and
 * hand points (thumb, index, pinky), which feed the same energy model as iOS. One frame in
 * flight at a time; frames are skipped while busy, nothing queues up.
 */
class Tracker(private val sourceWidth: Double, private val sourceHeight: Double) {
    private val executor = Executors.newSingleThreadExecutor()
    private val busy = AtomicBoolean(false)
    @Volatile var maxRateHz = 30.0
    val latest = AtomicReference<TrackingResult?>(null)
    val isBusy get() = busy.get()

    private val faces = FaceDetection.getClient(
        FaceDetectorOptions.Builder()
            .setPerformanceMode(FaceDetectorOptions.PERFORMANCE_MODE_FAST)
            .setMinFaceSize(0.1f)
            .build()
    )
    private val poses = PoseDetection.getClient(
        PoseDetectorOptions.Builder().setDetectorMode(PoseDetectorOptions.STREAM_MODE).build()
    )

    /** Upright, unmirrored frame. Returns false (and does nothing) while a frame is in flight. */
    fun submit(bitmap: Bitmap, timeSec: Double, onDone: () -> Unit = {}): Boolean {
        if (!busy.compareAndSet(false, true)) return false
        val start = System.nanoTime()
        val input = InputImage.fromBitmap(bitmap, 0)
        val sx = sourceWidth / bitmap.width
        val sy = sourceHeight / bitmap.height
        val faceTask = faces.process(input)
        val poseTask = poses.process(input)
        Tasks.whenAllComplete(faceTask, poseTask).addOnCompleteListener(executor) {
            try {
                val f = if (faceTask.isSuccessful) faceTask.result else emptyList()
                val p = if (poseTask.isSuccessful) poseTask.result else null
                latest.set(build(timeSec, f, p, sx, sy, (System.nanoTime() - start) / 1e6))
            } finally {
                busy.set(false)
                onDone()
            }
        }
        return true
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
        executor.shutdown()
    }
}

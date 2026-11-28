package com.rudransh.gimbless.camera

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.SurfaceTexture
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CameraMetadata
import android.hardware.camera2.CaptureRequest
import android.hardware.camera2.params.DynamicRangeProfiles
import android.hardware.camera2.params.OutputConfiguration
import android.hardware.camera2.params.SessionConfiguration
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.util.Log
import android.util.Range
import android.util.Size
import android.view.Surface
import com.rudransh.gimbless.HdrSupport
import java.util.concurrent.Executor

/**
 * Front camera via Camera2: one stream, the largest 16:9 size (4K when the phone offers it at the
 * chosen frame rate), into a SurfaceTexture for the GL pipeline. 10-bit HLG when the camera
 * supports it and HDR is on. The tracker reads a small copy back from GL, so no second stream.
 */
class CameraController(context: Context) {
    data class Config(
        val cameraId: String,
        val size: Size,                 // sensor-oriented buffer size
        val fps: Int,
        val fpsRange: Range<Int>,
        val sensorOrientation: Int,
        val timestampRealtime: Boolean, // timestamps use elapsedRealtimeNanos (BOOTTIME)
        val supports60: Boolean,
        val hlgCapable: Boolean,
    ) {
        private val swap = sensorOrientation % 180 != 0
        val uprightWidth get() = if (swap) size.height else size.width
        val uprightHeight get() = if (swap) size.width else size.height
    }

    private val manager = context.getSystemService(Context.CAMERA_SERVICE) as CameraManager
    private val thread = HandlerThread("camera").apply { start() }
    private val handler = Handler(thread.looper)
    private val executor = Executor { handler.post(it) }
    private var device: CameraDevice? = null
    private var session: CameraCaptureSession? = null
    private var request: CaptureRequest.Builder? = null
    var onError: ((String) -> Unit)? = null

    /** Debug only (launch extra "backCamera"): use the back camera to check orientation. */
    var debugUseBack = false

    fun frontCameraId(): String? = manager.cameraIdList.firstOrNull {
        manager.getCameraCharacteristics(it).get(CameraCharacteristics.LENS_FACING) ==
            (if (debugUseBack) CameraMetadata.LENS_FACING_BACK else CameraMetadata.LENS_FACING_FRONT)
    }

    /** Best stream for the requested fps; falls back to 30 fps if needed. */
    fun chooseConfig(wantFps: Int, autoLowLight: Boolean): Config? {
        val id = frontCameraId() ?: return null
        val ch = manager.getCameraCharacteristics(id)
        val map = ch.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP) ?: return null
        val ranges = ch.get(CameraCharacteristics.CONTROL_AE_AVAILABLE_TARGET_FPS_RANGES) ?: emptyArray()
        val orientation = ch.get(CameraCharacteristics.SENSOR_ORIENTATION) ?: 270
        val realtime = ch.get(CameraCharacteristics.SENSOR_INFO_TIMESTAMP_SOURCE) == CameraMetadata.SENSOR_INFO_TIMESTAMP_SOURCE_REALTIME
        val sizes = map.getOutputSizes(SurfaceTexture::class.java)?.toList() ?: return null

        fun sizesFor(fps: Int) = sizes.filter { s ->
            s.width * 9 == s.height * 16 && s.width <= 3840 &&
                map.getOutputMinFrameDuration(SurfaceTexture::class.java, s) <= 1_000_000_000L / fps + 1000
        }.sortedByDescending { it.width * it.height }

        val supports60 = ranges.any { it.upper >= 60 } && sizesFor(60).isNotEmpty()
        var fps = if (wantFps >= 60 && supports60) 60 else 30
        var candidates = sizesFor(fps)
        if (candidates.isEmpty()) { fps = 30; candidates = sizesFor(30) }
        val size = candidates.firstOrNull() ?: sizes.maxByOrNull { it.width * it.height } ?: return null

        // Fixed rate, or (like the iOS/Camera app "Auto FPS") allowed to slow down in low light.
        val floor = if (fps >= 60) 30 else 24
        val range = if (autoLowLight) {
            ranges.filter { it.upper == fps && it.lower >= floor }.minByOrNull { it.lower }
                ?: ranges.filter { it.upper == fps }.maxByOrNull { it.lower }
        } else {
            ranges.firstOrNull { it.lower == fps && it.upper == fps } ?: ranges.filter { it.upper == fps }.maxByOrNull { it.lower }
        } ?: Range(fps, fps)

        return Config(id, size, fps, range, orientation, realtime, supports60, HdrSupport.camera(ch))
    }

    @SuppressLint("MissingPermission")
    fun start(config: Config, preview: Surface, hlg: Boolean) {
        manager.openCamera(config.cameraId, executor, object : CameraDevice.StateCallback() {
            override fun onOpened(d: CameraDevice) {
                device = d
                val out = OutputConfiguration(preview)
                if (hlg && Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) out.dynamicRangeProfile = DynamicRangeProfiles.HLG10
                val outputs = listOf(out)
                val sc = SessionConfiguration(SessionConfiguration.SESSION_REGULAR, outputs, executor,
                    object : CameraCaptureSession.StateCallback() {
                        override fun onConfigured(s: CameraCaptureSession) {
                            session = s
                            val b = d.createCaptureRequest(CameraDevice.TEMPLATE_RECORD)
                            b.addTarget(preview)
                            b.set(CaptureRequest.CONTROL_AE_TARGET_FPS_RANGE, config.fpsRange)
                            b.set(CaptureRequest.CONTROL_MODE, CameraMetadata.CONTROL_MODE_AUTO)
                            b.set(CaptureRequest.CONTROL_VIDEO_STABILIZATION_MODE, CameraMetadata.CONTROL_VIDEO_STABILIZATION_MODE_OFF)
                            b.set(CaptureRequest.CONTROL_AF_MODE, CameraMetadata.CONTROL_AF_MODE_CONTINUOUS_VIDEO)
                            request = b
                            setExposureLocked(false)
                        }

                        override fun onConfigureFailed(s: CameraCaptureSession) {
                            onError?.invoke("Camera session failed")
                        }
                    })
                d.createCaptureSession(sc)
            }

            override fun onDisconnected(d: CameraDevice) { d.close(); device = null }
            override fun onError(d: CameraDevice, error: Int) {
                Log.e(TAG, "camera error $error")
                d.close(); device = null
                onError?.invoke("Camera error $error")
            }
        })
    }

    /** Locks auto-exposure and white balance while recording (toggle), so nothing flickers. */
    fun setExposureLocked(locked: Boolean) {
        handler.post {
            val b = request ?: return@post
            val s = session ?: return@post
            b.set(CaptureRequest.CONTROL_AE_LOCK, locked)
            b.set(CaptureRequest.CONTROL_AWB_LOCK, locked)
            try { s.setRepeatingRequest(b.build(), null, handler) } catch (e: Exception) { Log.w(TAG, "repeat: $e") }
        }
    }

    fun stop() {
        handler.post {
            try { session?.close() } catch (_: Exception) {}
            try { device?.close() } catch (_: Exception) {}
            session = null; device = null; request = null
        }
    }

    companion object { private const val TAG = "Gimbless.Camera" }
}

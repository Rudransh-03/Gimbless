package com.rudransh.gimbless

import android.app.Application
import android.media.MediaMetadataRetriever
import android.media.MediaPlayer
import android.net.Uri
import android.os.PowerManager
import android.os.SystemClock
import android.provider.OpenableColumns
import android.util.Range
import android.util.Size
import android.view.Surface
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import com.rudransh.gimbless.audio.DecodedSong
import com.rudransh.gimbless.audio.SongPlayer
import com.rudransh.gimbless.camera.CameraController
import com.rudransh.gimbless.core.BeatAnalysis
import com.rudransh.gimbless.core.BeatDetector
import com.rudransh.gimbless.core.CaptureMode
import com.rudransh.gimbless.gl.DebugInfo
import com.rudransh.gimbless.gl.Pipeline
import com.rudransh.gimbless.record.Recorder
import com.rudransh.gimbless.vision.Tracker
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import kotlin.math.PI
import kotlin.math.exp
import kotlin.math.sin

/** Screen state + orchestration (Android counterpart of the iOS AppModel). */
class AppModel(app: Application) : AndroidViewModel(app) {
    val settings = SettingsStore(app)

    val cameraError = MutableStateFlow<String?>(null)
    val formatLabel = MutableStateFlow("")
    val supports60 = MutableStateFlow(true)
    val isRecording = MutableStateFlow(false)
    val countdown = MutableStateFlow<Int?>(null)
    val elapsed = MutableStateFlow(0.0)
    val debug = MutableStateFlow(DebugInfo())
    val toast = MutableStateFlow<String?>(null)
    val hot = MutableStateFlow(false)

    val songTitle = MutableStateFlow<String?>(null)
    val analysis = MutableStateFlow<BeatAnalysis?>(null)
    val analyzing = MutableStateFlow(false)

    val camera = CameraController(app)
    private var config: CameraController.Config? = null
    private var tracker: Tracker? = null
    private var pipeline: Pipeline? = null
    private var hdrActive = false
    /** Debug launch extra: save one tracker frame (checks orientation on a new device). */
    var dumpAnalysis = false
    private var previewSurface: Surface? = null
    private var previewSize = Pair(0, 0)
    private val songPlayer = SongPlayer()
    private var song: DecodedSong? = null
    private var countdownJob: Job? = null
    private var timerJob: Job? = null
    private var takeStartedAt = 0L
    private var running = false

    private val power = app.getSystemService(PowerManager::class.java)
    private val thermalListener = PowerManager.OnThermalStatusChangedListener { applyThermal(it) }

    init {
        camera.onError = { cameraError.value = it }
        power.addThermalStatusListener(thermalListener)
        viewModelScope.launch {
            var last = settings.value
            settings.state.collect { s ->
                pipeline?.settings = s
                val needRestart = s.use60fps != last.use60fps || s.autoLowLightFps != last.autoLowLightFps ||
                    s.hdrVideo != last.hdrVideo
                last = s
                if (needRestart && running && !isRecording.value) { stopCamera(); startCamera() }
            }
        }
    }

    // lifecycle (called from the activity's onResume/onPause)

    fun startCamera() {
        if (running) return
        demoPath?.let { startDemo(it); return }
        val s = settings.value
        val throttle = power.currentThermalStatus >= PowerManager.THERMAL_STATUS_CRITICAL
        val cfg = camera.chooseConfig(if (s.use60fps && !throttle) 60 else 30, s.autoLowLightFps)
        if (cfg == null) { cameraError.value = "No front camera found"; return }
        config = cfg
        supports60.value = cfg.supports60

        // HDR only when every link supports it: camera HLG10, 10-bit HEVC encoder, GPU (checked by Pipeline).
        val wantHdr = s.hdrVideo && cfg.hlgCapable && HdrSupport.encoder(1080, 1920) != null
        val t = Tracker(cfg.uprightWidth.toDouble(), cfg.uprightHeight.toDouble())
        applyThermal(power.currentThermalStatus, t)
        val p = Pipeline(cfg.uprightWidth.toDouble(), cfg.uprightHeight.toDouble(), cfg.sensorOrientation,
            cfg.size.width, cfg.size.height, t, s, wantHdr)
        hdrActive = wantHdr && p.hdr
        formatLabel.value = "${maxOf(cfg.size.width, cfg.size.height)}p·${cfg.fps}" + if (hdrActive) " HDR" else ""
        p.beats = analysis.value?.beats.orEmpty()
        p.onDebug = { debug.value = it }
        if (dumpAnalysis) p.dumpAnalysisTo = File(getApplication<Application>().filesDir, "analysis.png")
        p.onTakeStarted = { takeStartedAt = SystemClock.elapsedRealtime() }
        previewSurface?.let { p.setPreviewSurface(it, previewSize.first, previewSize.second) }
        tracker = t; pipeline = p
        camera.start(cfg, Surface(p.surfaceTexture), hdrActive)
        running = true
    }

    fun stopCamera() {
        if (!running) return
        if (isRecording.value) stopRecording()
        countdownJob?.cancel(); countdown.value = null
        camera.stop()
        demoPlayer?.release(); demoPlayer = null
        pipeline?.release(); pipeline = null
        tracker?.close(); tracker = null
        songPlayer.stopPlayback()
        running = false
    }

    // Debug-only demo input, used to capture store screenshots on the emulator without filming
    // anyone: plays a stock video through the real pipeline (ML Kit tracking, solver, renderer)
    // instead of the camera. Only reachable from MainActivity behind BuildConfig.DEBUG.

    /** Video file to use instead of the camera (debug screenshots). */
    var demoPath: String? = null
    /** Format chip text shown in demo mode. */
    var demoLabel = "3840p·60 HDR"
    var demoMode = false; private set
    private var demoPlayer: MediaPlayer? = null

    private fun startDemo(path: String) {
        val mmr = MediaMetadataRetriever().apply { setDataSource(path) }
        val w = mmr.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)!!.toInt()
        val h = mmr.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)!!.toInt()
        val rot = mmr.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)?.toIntOrNull() ?: 0
        mmr.release()
        val upW = if (rot % 180 != 0) h else w
        val upH = if (rot % 180 != 0) w else h
        val cfg = CameraController.Config("demo", Size(upW, upH), 30, Range(30, 30), 0,
            timestampRealtime = false, supports60 = true, hlgCapable = false)
        config = cfg
        val s = settings.value
        val t = Tracker(upW.toDouble(), upH.toDouble())
        val p = Pipeline(upW.toDouble(), upH.toDouble(), 0, w, h, t, s, wantHdr = false)
        p.useWallClock = true
        p.beats = analysis.value?.beats.orEmpty()
        p.onDebug = { debug.value = it.copy(edgeHint = null) }
        p.onTakeStarted = { takeStartedAt = SystemClock.elapsedRealtime() }
        previewSurface?.let { p.setPreviewSurface(it, previewSize.first, previewSize.second) }
        tracker = t; pipeline = p
        hdrActive = false
        formatLabel.value = demoLabel
        demoPlayer = MediaPlayer().apply {
            setDataSource(path)
            setSurface(Surface(p.surfaceTexture))
            isLooping = true
            setVolume(0f, 0f)
            prepare()
            start()
        }
        demoMode = true
        running = true
    }

    /** A generated 20 s, 128 BPM beat for the Beat Sync screenshot (analysed by the real detector). */
    fun loadDemoSong() {
        val sr = 22_050.0
        val s = FloatArray((20 * sr).toInt())
        var t = 0.25
        var n = 0
        while (t < 19.8) {
            val i0 = (t * sr).toInt()
            val amp = if (n % 4 == 0) 0.9f else 0.55f
            for (j in 0 until (0.12 * sr).toInt()) {
                if (i0 + j >= s.size) break
                val x = j / sr
                s[i0 + j] += amp * (sin(2 * PI * (55 + 90 * exp(-x / 0.03)) * x) * exp(-x / 0.07)).toFloat()
            }
            t += 60.0 / 128
            n++
        }
        val a = BeatDetector.analyze(s, sr)
        songTitle.value = "Midnight Bars"
        analysis.value = a
        pipeline?.beats = a.beats
    }

    fun setPreviewSurface(surface: Surface?, width: Int, height: Int) {
        previewSurface = surface
        previewSize = Pair(width, height)
        pipeline?.setPreviewSurface(surface, width, height)
    }

    private fun applyThermal(status: Int, t: Tracker? = tracker) {
        hot.value = status >= PowerManager.THERMAL_STATUS_SEVERE
        // Drop tracker frequency first; frame rate only at critical, and never mid-take.
        t?.maxRateHz = when {
            status >= PowerManager.THERMAL_STATUS_CRITICAL -> 8.0
            status >= PowerManager.THERMAL_STATUS_SEVERE -> 15.0
            else -> 30.0
        }
        val cfg = config
        if (cfg != null && cfg.fps == 60 && status >= PowerManager.THERMAL_STATUS_CRITICAL && running && !isRecording.value) {
            stopCamera(); startCamera()
        }
    }

    // recording

    fun recordTapped() {
        if (isRecording.value) { stopRecording(); return }
        if (countdown.value != null) { countdownJob?.cancel(); countdown.value = null; return }
        if (!running || pipeline == null) return
        val s = settings.value
        if (s.mode == CaptureMode.BEAT_SYNC && (song == null || analysis.value == null)) {
            showToast("Pick a song for Beat Sync first"); return
        }
        if (s.countdown) {
            countdownJob = viewModelScope.launch {
                for (n in 3 downTo 1) { countdown.value = n; delay(1000) }
                countdown.value = null
                startRecording()
            }
        } else startRecording()
    }

    private fun startRecording() {
        val cfg = config ?: return
        val p = pipeline ?: return
        val s = settings.value
        val stamp = SimpleDateFormat("yyyyMMdd_HHmmss", Locale.US).format(Date())
        var name = "Gimbless_${s.mode.id}_$stamp"
        var description = "Gimbless mode=${s.mode.title}"
        val a = analysis.value
        if (s.mode == CaptureMode.BEAT_SYNC && a != null) {
            val songName = (songTitle.value ?: "song").replace(" ", "-")
            name += "_songoffset0ms_${Math.round(a.bpm)}bpm_$songName"
            description += " songOffset=0.000s bpm=${"%.1f".format(a.bpm)} song=${songTitle.value ?: ""}"
        }
        val file = File(getApplication<Application>().cacheDir, "$name.mp4")
        val rec = try {
            Recorder(file, cfg.fps, s.keepMicAudio && hasMicPermission(), cfg.timestampRealtime, hdrActive).also { it.start() }
        } catch (e: Exception) {
            showToast("Could not start recording: ${e.message}"); return
        }
        recName = name; recDescription = description
        if (s.lockExposure) camera.setExposureLocked(true)

        val sg = song
        if (s.mode == CaptureMode.BEAT_SYNC && sg != null) {
            p.beats = a?.beats.orEmpty()
            // Song sample 0 reaches the speaker at `pinned`; that instant becomes video frame 0.
            viewModelScope.launch {
                val pinned = withContext(Dispatchers.IO) { songPlayer.startSynced(sg, cfg.timestampRealtime) }
                p.beginRecording(rec, pinned)
            }
        } else {
            p.beginRecording(rec, null)
        }
        isRecording.value = true
        elapsed.value = 0.0
        takeStartedAt = 0L
        timerJob = viewModelScope.launch {
            while (isActive) {
                if (takeStartedAt > 0) elapsed.value = (SystemClock.elapsedRealtime() - takeStartedAt) / 1000.0
                delay(100)
            }
        }
    }

    private var recName = ""
    private var recDescription = ""

    fun stopRecording() {
        isRecording.value = false
        timerJob?.cancel()
        songPlayer.stopPlayback()
        camera.setExposureLocked(false)
        val rec = pipeline?.endRecording() ?: return
        val name = recName; val description = recDescription
        viewModelScope.launch {
            val ok = withContext(Dispatchers.IO) {
                val f = rec.finish() ?: return@withContext null
                Recorder.saveToGallery(getApplication(), f, "$name.mp4", description).let { saved -> if (saved) rec.framesWritten else -1 }
            }
            when {
                ok == null -> showToast("Nothing was recorded")
                ok < 0 -> showToast("Could not save to gallery")
                else -> showToast("Saved to gallery (${if (rec.hdr) "HDR " else ""}${if (rec.mime.contains("hevc")) "HEVC" else "H.264"}, $ok frames)")
            }
        }
    }

    private fun hasMicPermission() = getApplication<Application>().checkSelfPermission(android.Manifest.permission.RECORD_AUDIO) ==
        android.content.pm.PackageManager.PERMISSION_GRANTED

    // Beat Sync

    fun songPicked(uri: Uri) {
        val app = getApplication<Application>()
        val title = app.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
            if (c.moveToFirst()) c.getString(0) else null
        }?.substringBeforeLast('.') ?: "song"
        analyzing.value = true
        analysis.value = null
        songTitle.value = title
        viewModelScope.launch {
            val result = withContext(Dispatchers.Default) {
                try {
                    val decoded = DecodedSong.decode(app, uri, title)
                    song = decoded
                    BeatDetector.analyze(decoded.monoAt(22_050), 22_050.0)
                } catch (e: Exception) { null }
            }
            analyzing.value = false
            analysis.value = result
            pipeline?.beats = result?.beats.orEmpty()
            if (result == null) showToast("Could not decode that file")
        }
    }

    fun previewTick() {
        val sg = song ?: return
        val a = analysis.value ?: return
        songPlayer.playPreview(sg, a.beats)
    }

    fun showToast(text: String) {
        toast.value = text
        viewModelScope.launch {
            delay(2500)
            if (toast.value == text) toast.value = null
        }
    }

    override fun onCleared() {
        stopCamera()
        power.removeThermalStatusListener(thermalListener)
        super.onCleared()
    }
}

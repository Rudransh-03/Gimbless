package com.rudransh.gimbless

import android.content.Context
import com.rudransh.gimbless.core.CaptureMode
import com.rudransh.gimbless.core.SolverParams
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow

/** All user settings, same keys and defaults as the iOS SettingsStore. */
data class AppSettings(
    val mode: CaptureMode = CaptureMode.FOLLOW,
    val smoothness: Double = 0.55,
    val deadZone: Double = 0.04,
    val cropSize: Double = 0.75,
    val framingHeight: Double = 0.12,
    val bounceStrength: Double = 0.6,
    val wobble: Double = 1.2,
    val zoomDecay: Double = 0.4,
    val energySensitivity: Double = 1.0,
    val beatPunch: Double = 0.6,
    val pushInSeconds: Double = 15.0,
    val use60fps: Boolean = false,
    val hdrVideo: Boolean = true,
    val autoLowLightFps: Boolean = true,
    val mirrorSaved: Boolean = false,
    val lockExposure: Boolean = true,
    val keepMicAudio: Boolean = true,
    val countdown: Boolean = true,
    val showDebug: Boolean = false,
) {
    val solver: SolverParams
        get() = SolverParams(
            smoothness = smoothness, deadZone = deadZone, cropSize = cropSize, bounceStrength = bounceStrength,
            wobbleDegrees = wobble, zoomDecay = zoomDecay, beatPunch = beatPunch, pushInSeconds = pushInSeconds,
            headroom = framingHeight,
        )
}

class SettingsStore(context: Context) {
    private val prefs = context.getSharedPreferences("gimbless_settings", Context.MODE_PRIVATE)
    private val _state = MutableStateFlow(load())
    val state: StateFlow<AppSettings> = _state
    val value get() = _state.value

    fun update(block: (AppSettings) -> AppSettings) {
        val next = block(_state.value)
        save(next)
        _state.value = next
    }

    /** Resets the tunables; keeps the mode and debug toggle (like iOS). */
    fun resetToDefaults() = update { AppSettings(mode = it.mode, showDebug = it.showDebug) }

    private fun load(): AppSettings {
        val d = AppSettings()
        fun dbl(k: String, def: Double) = if (prefs.contains(k)) prefs.getFloat(k, def.toFloat()).toDouble() else def
        fun bool(k: String, def: Boolean) = prefs.getBoolean(k, def)
        return AppSettings(
            mode = CaptureMode.fromId(prefs.getString("mode", d.mode.id)),
            smoothness = dbl("followSmoothness", d.smoothness),
            deadZone = dbl("deadZone", d.deadZone),
            cropSize = dbl("cropSize", d.cropSize),
            framingHeight = dbl("framingHeight", d.framingHeight),
            bounceStrength = dbl("bounceStrength", d.bounceStrength),
            wobble = dbl("wobbleDegrees", d.wobble),
            zoomDecay = dbl("punchZoomOut", d.zoomDecay),
            energySensitivity = dbl("energySensitivity", d.energySensitivity),
            beatPunch = dbl("beatPunch", d.beatPunch),
            pushInSeconds = dbl("pushInSeconds", d.pushInSeconds),
            use60fps = bool("use60fps", d.use60fps),
            hdrVideo = bool("hdrVideo", d.hdrVideo),
            autoLowLightFps = bool("autoLowLightFps", d.autoLowLightFps),
            mirrorSaved = bool("mirrorSaved", d.mirrorSaved),
            lockExposure = bool("lockExposure", d.lockExposure),
            keepMicAudio = bool("keepMicAudio", d.keepMicAudio),
            countdown = bool("countdown", d.countdown),
            showDebug = bool("showDebug", d.showDebug),
        )
    }

    private fun save(s: AppSettings) {
        prefs.edit()
            .putString("mode", s.mode.id)
            .putFloat("followSmoothness", s.smoothness.toFloat())
            .putFloat("deadZone", s.deadZone.toFloat())
            .putFloat("cropSize", s.cropSize.toFloat())
            .putFloat("framingHeight", s.framingHeight.toFloat())
            .putFloat("bounceStrength", s.bounceStrength.toFloat())
            .putFloat("wobbleDegrees", s.wobble.toFloat())
            .putFloat("punchZoomOut", s.zoomDecay.toFloat())
            .putFloat("energySensitivity", s.energySensitivity.toFloat())
            .putFloat("beatPunch", s.beatPunch.toFloat())
            .putFloat("pushInSeconds", s.pushInSeconds.toFloat())
            .putBoolean("use60fps", s.use60fps)
            .putBoolean("hdrVideo", s.hdrVideo)
            .putBoolean("autoLowLightFps", s.autoLowLightFps)
            .putBoolean("mirrorSaved", s.mirrorSaved)
            .putBoolean("lockExposure", s.lockExposure)
            .putBoolean("keepMicAudio", s.keepMicAudio)
            .putBoolean("countdown", s.countdown)
            .putBoolean("showDebug", s.showDebug)
            .apply()
    }
}

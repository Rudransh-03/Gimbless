package com.rudransh.gimbless

import android.Manifest
import android.content.pm.PackageManager
import android.os.Bundle
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.viewModels
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import androidx.lifecycle.lifecycleScope
import com.rudransh.gimbless.ui.RecordScreen
import com.rudransh.gimbless.ui.theme.GimblessTheme
import kotlinx.coroutines.launch

class MainActivity : ComponentActivity() {
    private val model: AppModel by viewModels()
    private val cameraGranted = mutableStateOf(false)

    private val permissions = registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { result ->
        cameraGranted.value = result[Manifest.permission.CAMERA] == true || hasCamera()
        if (result[Manifest.permission.RECORD_AUDIO] == false) model.settings.update { it.copy(keepMicAudio = false) }
        if (cameraGranted.value) model.startCamera()
    }

    private fun hasCamera() = checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        cameraGranted.value = hasCamera()
        var startWithSettings = false
        if (BuildConfig.DEBUG) startWithSettings = applyDebugExtras()
        setContent {
            GimblessTheme {
                val granted by cameraGranted
                RecordScreen(model, cameraGranted = granted, requestPermissions = { askPermissions() },
                    startWithSettings = startWithSettings)
            }
        }
        // Hide the status bar while recording.
        val insets = WindowCompat.getInsetsController(window, window.decorView)
        insets.systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        lifecycleScope.launch {
            model.isRecording.collect { rec ->
                if (rec) insets.hide(WindowInsetsCompat.Type.systemBars()) else insets.show(WindowInsetsCompat.Type.systemBars())
            }
        }
        if (!hasCamera() && model.demoPath == null) askPermissions()
    }

    /**
     * Debug builds only (store screenshots / device checks), via `adb shell am start ... --es/--ez`:
     * demoVideo=<file path> plays a video instead of the camera; mode=<follow|bounce|beatSync|pushIn>;
     * showDebug, demoSong (generated beat for Beat Sync), demoRecord (start a take), demoSettings
     * (open settings), dumpAnalysis, backCamera. Returns whether to open settings.
     */
    private fun applyDebugExtras(): Boolean {
        model.dumpAnalysis = intent.getBooleanExtra("dumpAnalysis", false)
        model.camera.debugUseBack = intent.getBooleanExtra("backCamera", false)
        val demo = intent.getStringExtra("demoVideo") ?: return false
        model.demoPath = demo
        intent.getStringExtra("demoLabel")?.let { model.demoLabel = it }
        intent.getStringExtra("mode")?.let { m -> model.settings.update { it.copy(mode = com.rudransh.gimbless.core.CaptureMode.fromId(m)) } }
        val dbg = intent.getBooleanExtra("showDebug", false)
        model.settings.update { it.copy(showDebug = dbg, countdown = false, use60fps = true) }
        cameraGranted.value = true
        if (intent.getBooleanExtra("demoSong", false)) model.loadDemoSong()
        if (intent.getBooleanExtra("demoRecord", false)) {
            lifecycleScope.launch { kotlinx.coroutines.delay(2500); model.recordTapped() }
        }
        return intent.getBooleanExtra("demoSettings", false)
    }

    private fun askPermissions() {
        val wanted = mutableListOf(Manifest.permission.CAMERA)
        if (model.settings.value.keepMicAudio) wanted += Manifest.permission.RECORD_AUDIO
        permissions.launch(wanted.toTypedArray())
    }

    override fun onResume() {
        super.onResume()
        if (hasCamera() || model.demoPath != null) model.startCamera()
    }

    override fun onPause() {
        model.stopCamera()
        super.onPause()
    }
}

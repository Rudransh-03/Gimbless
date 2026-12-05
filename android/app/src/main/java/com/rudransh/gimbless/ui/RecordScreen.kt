package com.rudransh.gimbless.ui

import android.view.SurfaceHolder
import android.view.SurfaceView
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.BugReport
import androidx.compose.material.icons.filled.Tune
import androidx.compose.material.icons.outlined.BugReport
import androidx.compose.material3.Button
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import com.rudransh.gimbless.AppModel
import com.rudransh.gimbless.core.CaptureMode

@Composable
fun RecordScreen(model: AppModel, cameraGranted: Boolean, requestPermissions: () -> Unit, startWithSettings: Boolean = false) {
    val settings by model.settings.state.collectAsState()
    val recording by model.isRecording.collectAsState()
    val countdown by model.countdown.collectAsState()
    val toast by model.toast.collectAsState()
    val debug by model.debug.collectAsState()
    val error by model.cameraError.collectAsState()
    var showSettings by remember { mutableStateOf(startWithSettings) }

    Box(Modifier.fillMaxSize().background(Color.Black)) {
        // Preview: exactly the recorded crop, 9:16, mirrored like a selfie.
        AndroidView(
            modifier = Modifier.align(Alignment.Center).fillMaxWidth().aspectRatio(9f / 16f),
            factory = { ctx ->
                SurfaceView(ctx).apply {
                    holder.addCallback(object : SurfaceHolder.Callback {
                        override fun surfaceCreated(h: SurfaceHolder) {}
                        override fun surfaceChanged(h: SurfaceHolder, f: Int, w: Int, hh: Int) = model.setPreviewSurface(h.surface, w, hh)
                        override fun surfaceDestroyed(h: SurfaceHolder) = model.setPreviewSurface(null, 0, 0)
                    })
                }
            },
        )

        if (!cameraGranted) {
            Column(Modifier.align(Alignment.Center).padding(32.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                Text("Camera access is off.", color = Color.White.copy(alpha = 0.8f))
                Spacer(Modifier.size(12.dp))
                Button(onClick = requestPermissions) { Text("Allow camera") }
            }
        }
        error?.let {
            Text(it, color = Color.White.copy(alpha = 0.8f), modifier = Modifier.align(Alignment.Center).padding(32.dp))
        }

        Column(Modifier.fillMaxSize().safeDrawingPadding().padding(horizontal = 16.dp, vertical = 8.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)) {
            // Top bar
            Row(Modifier.fillMaxWidth().alpha(if (recording) 0.35f else 1f), verticalAlignment = Alignment.CenterVertically) {
                IconButton(onClick = { showSettings = true }, enabled = !recording) {
                    Icon(Icons.Filled.Tune, "Settings", tint = Color.White)
                }
                SingleChoiceSegmentedButtonRow(Modifier.weight(1f)) {
                    CaptureMode.entries.forEachIndexed { i, m ->
                        SegmentedButton(
                            selected = settings.mode == m,
                            onClick = { if (!recording && countdown == null) model.settings.update { it.copy(mode = m) } },
                            shape = SegmentedButtonDefaults.itemShape(i, CaptureMode.entries.size),
                            label = { Text(m.title, fontSize = 10.sp, maxLines = 1, softWrap = false, letterSpacing = (-0.2).sp) },
                            icon = {},
                        )
                    }
                }
                IconButton(onClick = { model.settings.update { it.copy(showDebug = !it.showDebug) } }) {
                    Icon(if (settings.showDebug) Icons.Filled.BugReport else Icons.Outlined.BugReport, "Debug", tint = Color.White)
                }
            }
            debug.edgeHint?.let { hint ->
                if (!recording) {
                    Text(hint, color = Color.Black, fontSize = 12.sp, fontWeight = FontWeight.Medium,
                        modifier = Modifier.background(Color(0xFFFF9F0A), RoundedCornerShape(50)).padding(horizontal = 10.dp, vertical = 6.dp))
                }
            }
            if (settings.showDebug) DebugOverlay(debug)
            Spacer(Modifier.weight(1f))
            if (settings.mode == CaptureMode.BEAT_SYNC && !recording) BeatSyncPanel(model)
            BottomBar(model, recording, countdown != null, settings.use60fps)
        }

        countdown?.let {
            Text("$it", color = Color.White, fontSize = 140.sp, fontWeight = FontWeight.Bold, modifier = Modifier.align(Alignment.Center))
        }
        AnimatedVisibility(toast != null, Modifier.align(Alignment.BottomCenter).padding(bottom = 170.dp), enter = fadeIn(), exit = fadeOut()) {
            Text(toast ?: "", color = Color.White, fontSize = 13.sp,
                modifier = Modifier.background(Color(0xCC222222), RoundedCornerShape(50)).padding(horizontal = 14.dp, vertical = 10.dp))
        }
    }

    if (showSettings) SettingsSheet(model.settings, onDismiss = { showSettings = false })
}

@Composable
private fun BottomBar(model: AppModel, recording: Boolean, armed: Boolean, use60: Boolean) {
    val elapsed by model.elapsed.collectAsState()
    val format by model.formatLabel.collectAsState()
    val hot by model.hot.collectAsState()
    Column(horizontalAlignment = Alignment.CenterHorizontally, modifier = Modifier.fillMaxWidth()) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            if (recording) Box(Modifier.size(8.dp).background(Color.Red, CircleShape))
            val s = elapsed.toInt()
            Text("%02d:%02d.%d".format(s / 60, s % 60, ((elapsed - s) * 10).toInt()),
                color = if (recording) Color.White else Color.White.copy(alpha = 0.6f),
                fontFamily = FontFamily.Monospace, fontSize = 20.sp, fontWeight = FontWeight.SemiBold)
            if (format.isNotEmpty()) Chip(format)
            if (hot) Chip("Hot", Color(0x99FF9F0A))
        }
        Spacer(Modifier.size(10.dp))
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Spacer(Modifier.width(64.dp))
            Spacer(Modifier.weight(1f))
            RecordButton(recording, armed) { model.recordTapped() }
            Spacer(Modifier.weight(1f))
            Box(Modifier.width(64.dp), contentAlignment = Alignment.Center) {
                Box(Modifier.size(48.dp).clip(CircleShape).background(Color.White.copy(alpha = 0.12f))
                    .clickable(enabled = !recording) { model.settings.update { it.copy(use60fps = !it.use60fps) } },
                    contentAlignment = Alignment.Center) {
                    Text(if (use60) "60" else "30", color = Color.White, fontWeight = FontWeight.Bold)
                }
            }
        }
    }
}

@Composable
private fun Chip(text: String, bg: Color = Color.White.copy(alpha = 0.12f)) {
    Text(text, color = Color.White, fontSize = 10.sp, fontFamily = FontFamily.Monospace,
        modifier = Modifier.background(bg, RoundedCornerShape(50)).padding(horizontal = 6.dp, vertical = 3.dp))
}

@Composable
private fun RecordButton(recording: Boolean, armed: Boolean, onClick: () -> Unit) {
    Box(Modifier.size(82.dp).border(5.dp, Color.White, CircleShape).clip(CircleShape).clickable(onClick = onClick),
        contentAlignment = Alignment.Center) {
        Box(Modifier.size(if (recording) 34.dp else 68.dp)
            .background(if (armed) Color(0xFFFF9F0A) else Color(0xFFFF3B30), RoundedCornerShape(if (recording) 8.dp else 34.dp)))
    }
}

@Composable
fun BeatSyncPanel(model: AppModel) {
    val title by model.songTitle.collectAsState()
    val analyzing by model.analyzing.collectAsState()
    val analysis by model.analysis.collectAsState()
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri -> uri?.let { model.songPicked(it) } }
    Column(Modifier.fillMaxWidth().background(Color(0xCC1C1C1E), RoundedCornerShape(14.dp)).padding(12.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("♪  " + (title ?: "No song picked"), color = Color.White, fontSize = 14.sp, maxLines = 1, modifier = Modifier.weight(1f))
            Button(onClick = { picker.launch(arrayOf("audio/*")) }) { Text(if (title == null) "Pick song" else "Change", fontSize = 12.sp) }
        }
        when {
            analyzing -> Text("Finding beats…", color = Color.White, fontSize = 12.sp)
            analysis != null -> {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("beats found: ${analysis!!.beats.size}, BPM: ${"%.1f".format(analysis!!.bpm)}",
                        color = Color.White, fontSize = 12.sp, fontFamily = FontFamily.Monospace, modifier = Modifier.weight(1f))
                    Button(onClick = { model.previewTick() }) { Text("Tick", fontSize = 12.sp) }
                }
                Text("Song starts with the take. Video frame 0 = song 0:00.", color = Color.Gray, fontSize = 11.sp)
            }
        }
    }
}

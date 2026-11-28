package com.rudransh.gimbless.ui

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Slider
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.rudransh.gimbless.AppSettings
import com.rudransh.gimbless.SettingsStore

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SettingsSheet(store: SettingsStore, onDismiss: () -> Unit) {
    val s by store.state.collectAsState()
    fun set(block: (AppSettings) -> AppSettings) = store.update(block)
    ModalBottomSheet(onDismissRequest = onDismiss) {
        Column(Modifier.padding(horizontal = 20.dp).padding(bottom = 32.dp).verticalScroll(rememberScrollState())) {
            Section("Follow")
            SliderRow("Follow smoothness", s.smoothness, 0f..1f, "%.2f", "higher = floatier") { v -> set { it.copy(smoothness = v) } }
            SliderRow("Dead zone", s.deadZone, 0f..0.15f, "%.2f", "ignores small head bobs") { v -> set { it.copy(deadZone = v) } }
            SliderRow("Crop size", s.cropSize, 0.5f..0.85f, "%.2f", "share of the full frame (higher = wider shot)") { v -> set { it.copy(cropSize = v) } }
            SliderRow("Framing height", s.framingHeight, 0f..0.3f, "%.2f", "higher = face higher in shot, more body below") { v -> set { it.copy(framingHeight = v) } }
            Section("Bounce")
            SliderRow("Bounce strength", s.bounceStrength, 0f..2f, "%.2f", "sway + punch size; above 1 = extra bouncy") { v -> set { it.copy(bounceStrength = v) } }
            SliderRow("Wobble", s.wobble, 0f..3f, "%.1f°") { v -> set { it.copy(wobble = v) } }
            SliderRow("Zoom ease-out", s.zoomDecay, 0.2f..1f, "%.2f s", "how fast a punch zooms back out") { v -> set { it.copy(zoomDecay = v) } }
            SliderRow("Energy sensitivity", s.energySensitivity, 0.25f..2f, "%.2f") { v -> set { it.copy(energySensitivity = v) } }
            Section("Beat Sync / Push-In")
            SliderRow("Beat punch", s.beatPunch, 0f..1f, "%.2f") { v -> set { it.copy(beatPunch = v) } }
            SliderRow("Push-in length", s.pushInSeconds, 5f..60f, "%.0f s") { v -> set { it.copy(pushInSeconds = v) } }
            Section("Capture")
            ToggleRow("60 fps (if supported)", s.use60fps) { v -> set { it.copy(use60fps = v) } }
            ToggleRow("HDR video (10-bit, if supported)", s.hdrVideo) { v -> set { it.copy(hdrVideo = v) } }
            ToggleRow("Auto low-light FPS", s.autoLowLightFps) { v -> set { it.copy(autoLowLightFps = v) } }
            ToggleRow("Mirror saved video", s.mirrorSaved) { v -> set { it.copy(mirrorSaved = v) } }
            ToggleRow("Lock exposure while recording", s.lockExposure) { v -> set { it.copy(lockExposure = v) } }
            ToggleRow("3-2-1 countdown", s.countdown) { v -> set { it.copy(countdown = v) } }
            ToggleRow("Keep mic audio (sync reference)", s.keepMicAudio) { v -> set { it.copy(keepMicAudio = v) } }
            HorizontalDivider(Modifier.padding(vertical = 12.dp))
            TextButton(onClick = { store.resetToDefaults() }) { Text("Reset to defaults", color = Color(0xFFFF453A)) }
        }
    }
}

@Composable
private fun Section(title: String) {
    Text(title.uppercase(), fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = Color.Gray,
        modifier = Modifier.padding(top = 16.dp, bottom = 4.dp))
}

@Composable
private fun SliderRow(title: String, value: Double, range: ClosedFloatingPointRange<Float>, format: String,
                      hint: String? = null, onChange: (Double) -> Unit) {
    Column(Modifier.fillMaxWidth().padding(vertical = 2.dp)) {
        Row(Modifier.fillMaxWidth()) {
            Text(title, Modifier.weight(1f))
            Text(format.format(value), color = Color.Gray)
        }
        Slider(value = value.toFloat(), onValueChange = { onChange(it.toDouble()) }, valueRange = range)
        hint?.let { Text(it, fontSize = 11.sp, color = Color.Gray) }
    }
}

@Composable
private fun ToggleRow(title: String, value: Boolean, onChange: (Boolean) -> Unit) {
    Row(Modifier.fillMaxWidth().padding(vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(title, Modifier.weight(1f))
        Switch(checked = value, onCheckedChange = onChange)
    }
}

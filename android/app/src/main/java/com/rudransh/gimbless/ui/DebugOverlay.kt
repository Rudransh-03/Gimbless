package com.rudransh.gimbless.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.material3.Text
import com.rudransh.gimbless.gl.DebugInfo

/** Full-frame map: crop window (yellow), face (green), body (cyan), hand points (pink), energy bar. */
@Composable
fun DebugOverlay(info: DebugInfo) {
    val w = 120.dp
    val h = if (info.sourceW > 0) w * (info.sourceH / info.sourceW).toFloat() else w * 16 / 9
    Column(Modifier.background(Color(0x8C000000), RoundedCornerShape(10.dp)).padding(8.dp)) {
        Canvas(Modifier.size(w, h).background(Color(0x4D808080))) {
            if (info.sourceW <= 0) return@Canvas
            val k = size.width / info.sourceW.toFloat()
            info.window?.let { win ->
                val c = win.corners.map { Offset(it.x.toFloat() * k, it.y.toFloat() * k) }
                val p = Path().apply { moveTo(c[0].x, c[0].y); c.drop(1).forEach { lineTo(it.x, it.y) }; close() }
                drawPath(p, Color.Yellow, style = Stroke(1.5f))
            }
            info.face?.let { f ->
                drawRect(Color.Green, Offset(f.minX.toFloat() * k, f.minY.toFloat() * k),
                    Size(f.width.toFloat() * k, f.height.toFloat() * k), style = Stroke(1.2f))
            }
            info.body.forEach { drawCircle(Color.Cyan, 1.5f, Offset(it.x.toFloat() * k, it.y.toFloat() * k)) }
            info.hands.forEach { drawCircle(Color(0xFFFF6EC7), 1.5f, Offset(it.x.toFloat() * k, it.y.toFloat() * k)) }
        }
        Box(Modifier.width(w).height(6.dp).padding(top = 2.dp).background(Color(0x26FFFFFF), RoundedCornerShape(50))) {
            Box(Modifier.width(w * info.energy.toFloat().coerceIn(0f, 1f)).fillMaxHeight()
                .background(Brush.horizontalGradient(listOf(Color.Green, Color.Yellow, Color.Red)), RoundedCornerShape(50)))
        }
        val style = Modifier.padding(top = 2.dp)
        Text("vision %.0f Hz  %.0f ms".format(info.visionHz, info.visionMs), style, color = Color.White, fontSize = 10.sp, fontFamily = FontFamily.Monospace)
        Text("render %.0f fps  zoom %.2f/%.2f".format(info.renderFps, info.window?.zoom ?: 1.0, info.zoomCap), color = Color.White, fontSize = 10.sp, fontFamily = FontFamily.Monospace)
        Text("energy src: ${info.energySource}", color = Color.White, fontSize = 10.sp, fontFamily = FontFamily.Monospace)
    }
}

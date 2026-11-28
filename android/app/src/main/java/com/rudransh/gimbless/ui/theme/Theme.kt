package com.rudransh.gimbless.ui.theme

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color

private val Dark = darkColorScheme(
    primary = Color(0xFFFFD60A),
    onPrimary = Color.Black,
    secondary = Color(0xFFFF3B30),
    background = Color.Black,
    surface = Color(0xFF1C1C1E),
)

@Composable
fun GimblessTheme(content: @Composable () -> Unit) {
    MaterialTheme(colorScheme = Dark, content = content)
}

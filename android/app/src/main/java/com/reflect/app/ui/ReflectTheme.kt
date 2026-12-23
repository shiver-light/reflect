package com.reflect.app.ui

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color

private val ReflectDarkPalette = darkColorScheme(
    primary = Color(0xFFFFFFFF),
    onPrimary = Color(0xFF0A0A0A),
    background = Color(0xFF0A0A0A),
    onBackground = Color(0xFFFAFAFA),
    surface = Color(0xFF141414),
    onSurface = Color(0xFFFAFAFA),
    outline = Color(0xFF262626),
    error = Color(0xFFE5484D)
)

@Composable
fun ReflectTheme(content: @Composable () -> Unit) {
    MaterialTheme(
        colorScheme = ReflectDarkPalette,
        content = content
    )
}

package com.zosc.oscsync.ui

import android.animation.ValueAnimator
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.text.selection.LocalTextSelectionColors
import androidx.compose.foundation.text.selection.TextSelectionColors
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.remember
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.withStyle
import com.zosc.oscsync.Words
import com.zosc.oscsync.design.LocalOscColors
import com.zosc.oscsync.design.Osc
import com.zosc.oscsync.design.OscDark
import com.zosc.oscsync.design.OscLight

/** True for people who turned animations off: things fade, but nothing moves. */
internal val LocalStill = staticCompositionLocalOf { false }

internal val colors @Composable get() = LocalOscColors.current

/** Everything comes from design/. Material only gets the same colors, for the few parts that are taken from it. */
@Composable
internal fun Look(content: @Composable () -> Unit) {
    val c = if (isSystemInDarkTheme()) OscDark else OscLight
    val still = remember { !ValueAnimator.areAnimatorsEnabled() }
    val scheme = (if (c.dark) darkColorScheme() else lightColorScheme()).copy(
        primary = c.ink, onPrimary = c.onInk, background = c.ground, onBackground = c.ink, surface = c.card, onSurface = c.ink, onSurfaceVariant = c.inkSoft,
        surfaceContainerLow = c.card, surfaceContainerHigh = c.card, outline = c.line, outlineVariant = c.line, error = c.alert, scrim = c.scrim
    )
    MaterialTheme(colorScheme = scheme) {
        CompositionLocalProvider(
            LocalOscColors provides c, LocalStill provides still,
            LocalTextSelectionColors provides TextSelectionColors(c.ink, c.ink.copy(alpha = Osc.Alpha.disabled)), content = content
        )
    }
}

@Composable
internal fun Words.text(): String = text(LocalContext.current)

/** Sets the numbers in a sentence in the digits that all four apps share. */
internal fun withNumerals(text: String): AnnotatedString = buildAnnotatedString {
    var from = 0
    for (m in NUMBER.findAll(text)) {
        append(text.substring(from, m.range.first))
        withStyle(SpanStyle(fontFamily = Osc.numerals)) { append(m.value) }
        from = m.range.last + 1
    }
    append(text.substring(from))
}

private val NUMBER = Regex("[+-]?\\d+(\\.\\d+)?")

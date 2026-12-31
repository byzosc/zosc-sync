package com.zosc.oscsync.ui

import android.os.Build
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import com.zosc.oscsync.Cast
import com.zosc.oscsync.R
import com.zosc.oscsync.Target
import com.zosc.oscsync.airplay.RaopSender.LatencyMode
import com.zosc.oscsync.design.Osc
import com.zosc.oscsync.design.OscIcons
import com.zosc.oscsync.hub.HubState

/** A page with a way back at the top. */
@Composable
internal fun SubPage(title: String, onBack: () -> Unit, content: @Composable ColumnScope.() -> Unit) = Column(Modifier.widthIn(max = Osc.Size.panel).fillMaxSize()) {
    Row(Modifier.fillMaxWidth().heightIn(min = Osc.Size.head).padding(horizontal = Osc.Space.s8), Arrangement.spacedBy(Osc.Space.s4), Alignment.CenterVertically) {
        IconKey(OscIcons.back, stringResource(R.string.back), onClick = onBack)
        Text(title, Modifier.semantics { heading() }, color = colors.ink, style = Osc.Type.name)
    }
    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = Osc.Size.margin, vertical = Osc.Space.s20), Arrangement.spacedBy(Osc.Size.section), content = content
    )
}

@Composable
internal fun SettingsPage(ui: Cast.Ui, hub: HubState?, actions: Actions, onBack: () -> Unit, onLog: () -> Unit, onLicenses: () -> Unit) = SubPage(stringResource(R.string.settings), onBack) {
    Section(stringResource(R.string.this_phone)) {
        Text(stringResource(R.string.delay), Modifier.padding(horizontal = Osc.Size.cardPad), color = colors.ink, style = Osc.Type.name)
        val playing = ui.phase == Cast.Phase.PLAYING && ui.target?.kind == Target.Kind.HOST
        Segments(
            listOf(
                LatencyMode.LOW to stringResource(R.string.delay_short), LatencyMode.STABLE to stringResource(R.string.delay_normal), LatencyMode.SAFE to stringResource(R.string.delay_long)
            ),
            if (playing && hub != null) LatencyMode.entries.firstOrNull { it.hubFrames == hub.latency } else ui.mode, actions::setMode
        )
        Rows(1) { SwitchRow(stringResource(R.string.mute_phone), stringResource(R.string.mute_phone_note), on = ui.mutePhone, onChange = Cast::setMutePhone) }
    }
    Section(stringResource(R.string.more)) {
        // Android can add the button and change the language from version 13 on.
        val new = Build.VERSION.SDK_INT >= 33
        Rows(if (new) 4 else 2) { i ->
            when (if (new) i else i + 2) {
                0 -> ActionRow(stringResource(R.string.add_tile), end = OscIcons.plus, onClick = actions::offerTile)
                1 -> ActionRow(stringResource(R.string.language), onClick = actions::openLanguage)
                2 -> ActionRow(stringResource(R.string.log), onClick = onLog)
                else -> ActionRow(stringResource(R.string.licenses), onClick = onLicenses)
            }
        }
    }
}

@Composable
internal fun LogPage(lines: List<String>, actions: Actions, onBack: () -> Unit) = SubPage(stringResource(R.string.log), onBack) {
    if (lines.isNotEmpty()) OscButton(stringResource(R.string.log_share), Kind.QUIET, onClick = actions::shareLog)
    SelectionContainer { Text(lines.joinToString("\n").ifEmpty { stringResource(R.string.log_empty) }, color = colors.inkSoft, style = Osc.Type.note) }
}

@Composable
internal fun LicensesPage(onBack: () -> Unit) = SubPage(stringResource(R.string.licenses), onBack) {
    val assets = LocalContext.current.assets
    val texts = remember { listOf("NOTICE", "OFL", "LICENSE").map { name -> assets.open("$name.txt").bufferedReader().use { it.readText() } } }
    for (t in texts) Text(t, color = colors.inkSoft, style = Osc.Type.note)
}

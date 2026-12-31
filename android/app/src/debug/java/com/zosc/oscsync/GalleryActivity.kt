package com.zosc.oscsync

import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.zosc.oscsync.airplay.RaopSender.LatencyMode
import com.zosc.oscsync.hub.HubClient
import com.zosc.oscsync.hub.HubState
import com.zosc.oscsync.session.Failure
import com.zosc.oscsync.ui.Actions
import com.zosc.oscsync.ui.Look
import com.zosc.oscsync.ui.Page
import com.zosc.oscsync.ui.Screen

/**
 * Every screen with made-up contents, for screenshots. Only in debug builds:
 * `adb shell am start -n com.zosc.oscsync/.GalleryActivity -e scene in_sync`. See e2e/shots.py.
 *
 * `--ez alone true` makes the whole app deaf to the network, until it is set back or the app is uninstalled.
 */
class GalleryActivity : ComponentActivity() {
    private class Shot(val ui: Cast.Ui, val remote: Remote.Ui = Remote.Ui(), val page: Page = Page.MAIN, val sheet: Boolean = false, val dialog: Boolean = false, val details: String? = null)

    private var name by mutableStateOf("")

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        Cast.init(this)
        show(intent)
        setContent {
            val shot = shots().getValue(name)
            Look { key(name) { Screen(shot.ui, shot.remote, NoActions, shot.page, shot.sheet, shot.dialog, shot.details) } }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        show(intent)
    }

    private fun show(intent: Intent) {
        if (intent.hasExtra("alone")) Cast.alone = intent.getBooleanExtra("alone", false)
        name = intent.getStringExtra("scene") ?: "finding"
    }

    private fun shots(): Map<String, Shot> {
        val zh = resources.configuration.locales[0].language == "zh"
        fun say(en: String, zhText: String) = if (zh) zhText else en
        val pc = Target(Target.Kind.HOST, say("Study", "书房"), "192.0.2.3", 8791)
        val pod = Target(Target.Kind.SPEAKER, say("Living Room", "客厅"), "192.0.2.4", 7000, "AudioAccessory5,1")
        val kitchen = Target(Target.Kind.SPEAKER, say("Kitchen", "厨房"), "192.0.2.5", 7000)
        val living = HubState.Choice("p", pod.name, true)
        val bedroom = HubState.Choice("q", say("Bedroom", "卧室"), false)
        val hub = HubState(
            HubState.Phase.ON, podVolume = 58, speakerVolume = 32, offsetMs = 250, latency = 22050, mute = false, hasPlayer = true, errorMs = 0.3, acks = 0, hostName = pc.name,
            media = HubState.Media("Music", say("Two Waves", "两道波"), say("Demo Band", "演示乐团"), true),
            outputs = listOf(HubState.Choice("a", say("USB speakers", "桌面音箱"), true), HubState.Choice("b", say("Headphones", "耳机"), false)),
            pods = listOf(living, bedroom), pod = pod.name
        )
        val paused = hub.copy(media = hub.media!!.copy(playing = false))
        val off = paused.copy(phase = HubState.Phase.OFF)
        val used = Cast.Ui(devices = listOf(pc, pod, kitchen), settled = true, hasPlayed = true)
        val host = used.copy(target = pc)
        val mine = hub.copy(source = say("Phone", "手机"), media = null)
        val casting = host.copy(phase = Cast.Phase.PLAYING, hub = mine)
        fun remote(state: HubState) = Remote.Ui(pc, state = state)
        val on = remote(hub)
        fun troubled(n: Notice) = Shot(host.copy(trouble = n))
        return mapOf(
            "finding" to Shot(Cast.Ui()),
            "no_wifi" to Shot(Cast.Ui(onWifi = false)),
            "several" to Shot(used.copy(hasPlayed = false)),
            "first_time" to Shot(Cast.Ui(devices = listOf(pc), target = pc), Remote.Ui(pc, isNew = true)),
            "allow" to Shot(host.copy(phase = Cast.Phase.WAITING, hub = HubState(HubState.Phase.WAITING, code = "4071"))),
            "queue" to Shot(host.copy(phase = Cast.Phase.WAITING, hub = HubState(HubState.Phase.WAITING))),
            "locked" to Shot(host.copy(phase = Cast.Phase.WAITING, hub = HubState(HubState.Phase.WAITING, holdUp = HubState.HoldUp.LOCKED))),
            "connecting" to Shot(host.copy(phase = Cast.Phase.CONNECTING)),
            "in_sync" to Shot(host, on),
            "paused" to Shot(host, remote(paused)),
            "muted" to Shot(host, remote(hub.copy(mute = true))),
            "unlinked" to Shot(host, remote(hub.copy(linked = false))),
            "casting" to Shot(casting, remote(mine)),
            "casting_offer" to Shot(casting.copy(offerNotifications = true), remote(mine)),
            "silent" to Shot(casting.copy(silentSeconds = 20), remote(mine)),
            "off" to Shot(host, remote(off)),
            "aligning" to Shot(host, remote(hub.copy(phase = HubState.Phase.CONNECTING))),
            "seeking" to Shot(host, remote(hub.copy(phase = HubState.Phase.CONNECTING, trouble = "homepod_missing", played = false, pods = emptyList()))),
            "homepod_lost" to Shot(host, remote(hub.copy(phase = HubState.Phase.CONNECTING, trouble = "homepod_lost", pods = emptyList()))),
            "homepod_missing" to Shot(host, remote(off.copy(trouble = "homepod_missing", pods = emptyList()))),
            "homepod_refused" to Shot(host, remote(off.copy(trouble = "homepod_refused"))),
            "another_homepod" to Shot(host, remote(off.copy(trouble = "homepod_missing", pods = listOf(bedroom)))),
            "lost" to Shot(casting.copy(phase = Cast.Phase.LOST)),
            "speaker_idle" to Shot(used.copy(target = pod)),
            "speaker" to Shot(used.copy(target = pod, phase = Cast.Phase.PLAYING, volume = 42f)),
            "host_off" to Shot(host, Remote.Ui(pc, end = HubClient.End.Lost(HubClient.Cause.UNREACHABLE))),
            "replaced" to troubled(Notice.of(pc, HubState.Reason.REPLACED, say("Lin’s phone", "小林的手机"))),
            "speaker_rejected" to Shot(used.copy(target = pod, trouble = Notice.of(pod, Failure.REJECTED))),
            "microphone" to troubled(Notice(R.string.need_microphone, R.string.need_microphone_do, Notice.Action.RETRY)),
            "choose" to Shot(host, on, sheet = true),
            "address" to Shot(host, on, dialog = true),
            "details_computer" to Shot(host, on, details = "speaker"),
            "details_homepod" to Shot(host, remote(hub.copy(offsetMs = 262)), details = "podvol"),
            "settings" to Shot(host, on, Page.SETTINGS),
            "licenses" to Shot(host, on, Page.LICENSES)
        )
    }

    private object NoActions : Actions {
        override fun play() = Unit
        override fun stop() = Unit
        override fun tryNow() = Unit
        override fun choose(target: Target) = Unit
        override fun fix(trouble: Notice) = Unit
        override fun setVolume(verb: String, value: Int) = Unit
        override fun link(on: Boolean) = Unit
        override fun command(text: String) = Unit
        override fun selectOutputs(before: HubState.Targets, after: HubState.Targets) = Unit
        override fun setMode(mode: LatencyMode) = Unit
        override fun openWifi() = Unit
        override fun askForNotifications() = Unit
        override fun offerTile() = Unit
        override fun openLanguage() = Unit
        override fun shareLog() = Unit
    }
}

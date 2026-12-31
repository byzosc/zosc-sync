package com.zosc.oscsync

import com.zosc.oscsync.hub.PlaybackGroup

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.media.projection.MediaProjectionConfig
import android.media.projection.MediaProjectionManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.provider.Settings
import android.view.KeyEvent
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.lifecycleScope
import com.zosc.oscsync.airplay.RaopSender.LatencyMode
import com.zosc.oscsync.discovery.Probe
import com.zosc.oscsync.hub.HubClient
import com.zosc.oscsync.hub.HubState
import com.zosc.oscsync.session.Failure
import com.zosc.oscsync.ui.Actions
import com.zosc.oscsync.ui.App
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * The way from a tap to sound: check that the target answers, ask for the microphone permission (only the first
 * time), show Android's dialog for sharing, then hand over to [CastService].
 */
class MainActivity : ComponentActivity(), Actions {

    /** What to play to once Android has said yes. Survives the system closing the app behind its own dialogs. */
    private var wanted: Target? = null
    private var wantedGroup: PlaybackGroup? = null
    private var checking: Job? = null
    private var askedAt = 0L

    /** How many questions are on the screen, one over the other. */
    private var asked = 0

    /**
     * Someone pressed the button in Quick Settings while a question was on the screen. That closes the question, which
     * counts as a no, but the app has asked again since then or is on its way to. Returns whether this is such an answer.
     */
    private fun superseded(): Boolean {
        asked = (asked - 1).coerceAtLeast(0) // none are counted after the system has closed the app behind them
        return asked > 0 || checking?.isActive == true
    }

    /** To do as soon as the app is on the screen, which is also when it begins to look around on the network. */
    private var onceStarted: (() -> Unit)? = null

    private val askMicrophone = registerForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        when {
            superseded() -> Unit
            granted -> askToShare()
            // After two refusals Android says no by itself, faster than anyone can read the question.
            SystemClock.elapsedRealtime() - askedAt < 400 -> fail(Notice(R.string.need_microphone, R.string.need_microphone_settings_do, Notice.Action.SETTINGS))
            else -> fail(Notice(R.string.need_microphone, R.string.need_microphone_do, Notice.Action.RETRY))
        }
    }

    private val shareDialog = registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
        val target = wanted.takeUnless { superseded() } ?: return@registerForActivityResult
        val data = result.data
        if (result.resultCode == RESULT_OK && data != null) {
            wanted = null
            CastService.start(this, target, result.resultCode, data, wantedGroup)
            wantedGroup = null
        } else {
            fail(Notice(R.string.need_sharing, R.string.need_sharing_do, Notice.Action.RETRY))
        }
    }

    private val askNotifications = registerForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        Cast.notificationsAnswered()
        if (granted) CastService.showNotification(this)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        Cast.init(this)
        wanted = savedInstanceState?.getString(WANTED)?.let(Target::fromJson)
        setContent { App(this) }
        if (savedInstanceState?.getBoolean(CHECKING) == true) wanted?.let { t -> onceStarted = { begin(t) } }
        if (savedInstanceState == null) playLast(intent)
    }

    /** The clock and the battery have to stay readable when the phone turns dark or light. */
    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        enableEdgeToEdge()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        playLast(intent)
    }

    /** From the button in Quick Settings. Opening the app from the list of recent ones repeats that intent, but nobody has pressed anything then. */
    private fun playLast(intent: Intent) {
        if (intent.action != PLAY_LAST || Cast.isRunning || intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return
        if (lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED)) playLastTarget() else onceStarted = { playLastTarget() }
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        wanted?.let { outState.putString(WANTED, it.toJson()) }
        outState.putBoolean(CHECKING, checking?.isActive == true)
    }

    override fun onStart() {
        super.onStart()
        Cast.onScreen = true
        Cast.phone.giveBack()
        CastService.clearNotification(this)
        Cast.discover(this, true)
        Remote.start()
        onceStarted?.invoke()
        onceStarted = null
    }

    override fun onStop() {
        Cast.onScreen = false
        Cast.discover(this, false)
        Remote.stop()
        super.onStop()
    }

    override fun onDestroy() {
        if (isFinishing && !Cast.isRunning && Cast.ui.value.phase != Cast.Phase.IDLE) Cast.idle(null)
        super.onDestroy()
    }

    // ---- From a tap to sound ----

    override fun play() = playLastTarget(confirm = true)

    private fun playLastTarget(confirm: Boolean = false) {
        if (Cast.ui.value.target?.kind == Target.Kind.HOST && Remote.changingTargets) return
        Cast.ui.value.target?.let { begin(Cast.locate(it), confirm) }
    }

    override fun choose(target: Target) {
        if (target.id != Cast.ui.value.target?.id) Remote.listenHere(false)
        if (!Cast.isRunning) Cast.select(target)
        else if (target.id != Cast.ui.value.target?.id) CastService.switchTo(this, target)
    }

    override fun stop() {
        checking?.cancel()
        wantedGroup = null
        wanted = null
        if (Cast.isRunning) CastService.stop(this) else Cast.idle(null)
    }

    override fun tryNow() = Cast.tryNow()

    private fun begin(target: Target, confirm: Boolean = false) {
        wantedGroup = if (confirm) Remote.confirmGroup(target) else null
        Remote.listenHere(false)
        checking?.cancel()
        wanted = target
        Cast.show(target, Cast.Phase.CONNECTING)
        // Freeze the confirmed choice at the tap. A late control reply must not change it during permission prompts.
        Remote.look()
        checking = lifecycleScope.launch {
            // Before anyone is asked for anything: is there something to play to at all?
            val failure = reach(target)
            when {
                failure != null -> fail(Notice.of(target, failure))
                checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED -> askToShare()
                else -> {
                    askedAt = SystemClock.elapsedRealtime()
                    asked++
                    askMicrophone.launch(Manifest.permission.RECORD_AUDIO)
                }
            }
        }
    }

    /**
     * Whether [target] answers. Right after the app was opened, the phone's networks and a new address of the target
     * may still be turning up, and then it tries again with those.
     */
    private suspend fun reach(target: Target): Failure? {
        fun way() = Cast.locate(target) to Cast.lan.changes
        while (true) {
            val way = way()
            wanted = way.first
            // Not a child of this coroutine: a connection attempt cannot be interrupted, and this must not wait for it.
            val answer = lifecycleScope.async { Probe.check(way.first) }
            while (!answer.isCompleted && way == way()) delay(POLL_MS)
            if (answer.isCompleted) {
                val failure = answer.await() ?: return null
                while (way == way()) {
                    if (Cast.searched) return failure
                    delay(POLL_MS)
                }
            }
        }
    }

    private fun askToShare() {
        val m = getSystemService(MediaProjectionManager::class.java)
        asked++
        // Asking for the whole display skips the choice between one app and everything.
        shareDialog.launch(
            if (Build.VERSION.SDK_INT >= 34) m.createScreenCaptureIntent(MediaProjectionConfig.createConfigForDefaultDisplay())
            else m.createScreenCaptureIntent()
        )
    }

    private fun fail(trouble: Notice) {
        wantedGroup = null
        wanted = null
        Cast.idle(trouble)
    }

    override fun fix(trouble: Notice) = when (trouble.action) {
        Notice.Action.RETRY, Notice.Action.PLAY_AGAIN, Notice.Action.TAKE_BACK -> play()
        Notice.Action.SETTINGS -> {
            Cast.idle(null) // it may well be allowed when the person comes back
            startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", packageName, null)))
        }
        Notice.Action.WIFI -> openWifi()
    }

    // ---- Volume and settings ----

    override fun setVolume(verb: String, value: Int) {
        if (Cast.ui.value.target?.kind == Target.Kind.HOST) Remote.set(verb, value) else Cast.setVolume(value.toFloat())
    }

    override fun link(on: Boolean) = Remote.link(on)

    override fun command(text: String) = Remote.command(text)
    override fun listenHere(on: Boolean) = Remote.listenHere(on)
    override fun prepareSpeaker(shown: HubState, id: String, level: Int?) = Remote.prepareSpeaker(shown, id, level)

    override fun selectOutputs(before: HubState.Targets, after: HubState.Targets) = Remote.selectOutputs(before, after)

    override fun setMode(mode: LatencyMode) {
        Cast.setMode(mode)
        if (Cast.sink is HubClient) Remote.set("latency", mode.hubFrames) else CastService.restart(this)
    }

    override fun openWifi() = startActivity(Intent(Settings.Panel.ACTION_WIFI))

    override fun askForNotifications() {
        if (Build.VERSION.SDK_INT >= 33) askNotifications.launch(Manifest.permission.POST_NOTIFICATIONS)
    }

    override fun offerTile() = CastTile.offer(this)

    override fun openLanguage() {
        if (Build.VERSION.SDK_INT >= 33) startActivity(Intent(Settings.ACTION_APP_LOCALE_SETTINGS, Uri.fromParts("package", packageName, null)))
    }

    override fun shareLog() {
        val about = "ZoscSync ${BuildConfig.VERSION_NAME}, Android ${Build.VERSION.RELEASE} (API ${Build.VERSION.SDK_INT}), ${Build.MANUFACTURER} ${Build.MODEL}"
        val text = (listOf(about) + Cast.ui.value.logs).joinToString("\n")
        startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, text), null))
    }

    /** While the app is open, the volume keys change the speakers it shows. [VolumeKeys] does it the rest of the time. */
    override fun onKeyDown(keyCode: Int, event: KeyEvent): Boolean {
        val up = when (keyCode) {
            KeyEvent.KEYCODE_VOLUME_UP -> 1
            KeyEvent.KEYCODE_VOLUME_DOWN -> -1
            else -> return super.onKeyDown(keyCode, event)
        }
        val remote = Remote.ui.value
        val speakers = Volumes.heard(Cast.ui.value, remote)
        // A brief outage must not turn up the phone or queue a change for the next connection.
        if (speakers.isEmpty()) return Cast.isRunning || remote.away || super.onKeyDown(keyCode, event)
        for ((verb, value) in Cast.volumes.step(up, speakers, SystemClock.elapsedRealtime())) setVolume(verb, value)
        return true
    }

    companion object {
        const val PLAY_LAST = "com.zosc.oscsync.PLAY_LAST"
        private const val WANTED = "wanted"
        private const val CHECKING = "checking"
        private const val POLL_MS = 50L
    }
}

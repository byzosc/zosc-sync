package com.zosc.oscsync

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.AudioManager
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import com.zosc.oscsync.airplay.AirplayDevice
import com.zosc.oscsync.airplay.RaopSender
import com.zosc.oscsync.audio.AudioCapture
import com.zosc.oscsync.hub.HubClient
import com.zosc.oscsync.hub.PlaybackGroup
import com.zosc.oscsync.hub.HubState
import com.zosc.oscsync.session.CastSession
import com.zosc.oscsync.session.Failure
import com.zosc.oscsync.session.IdleWatch
import java.net.DatagramSocket
import java.net.Socket
import java.util.concurrent.Executors
import kotlin.math.abs

/**
 * Captures what other apps play and sends it to a computer or a speaker. A foreground service, so that it goes on
 * while other apps are open and while the phone is locked. [CastSession] decides when to reconnect.
 */
class CastService : Service() {

    companion object {
        private const val START = "start"
        private const val STOP = "stop"
        private const val RESTART = "restart"
        private const val SWITCH = "switch"
        private const val SHOW = "show"
        private const val CODE = "code"
        private const val DATA = "data"
        private const val TARGET = "target"
        private const val TICKET = "group-ticket"
        // One use, in memory only. The Android intent carries no speaker identities.
        private var confirmed: Pair<Long, PlaybackGroup>? = null

        private const val PLAYING_ID = 1
        private const val STOPPED_ID = 2
        private const val IDLE_STOP_MS = 10 * 60_000L
        private const val TICK_MS = 120L

        /** After a call it takes a moment until music goes to the phone's speaker again. */
        private const val AFTER_CALL_MS = 1500L
        private const val SILENCE_PEAK = 30
        private val CANNOT_CAPTURE = Notice(R.string.capture_failed, R.string.capture_failed_do, Notice.Action.RETRY)
        private val ENDED = Notice(R.string.capture_ended, R.string.capture_ended_do, Notice.Action.PLAY_AGAIN)

        /** Messages of the AirPlay sender that say nothing useful in a bug report. */
        private val NOISE = listOf("readControl", "parseControl", "Parse:", "Received encrypted", "Decrypted frame")

        /** [code] and [data] are the result of the system's dialog for sharing the sound. */
        internal fun start(context: Context, target: Target, code: Int, data: Intent, group: PlaybackGroup? = null) {
            val ticket = System.nanoTime()
            confirmed = group?.let { ticket to it }
            context.startForegroundService(intent(context, START, target)
                .putExtra(CODE, code).putExtra(DATA, data).putExtra(TICKET, ticket))
        }

        /** Plays to another target. The permission of the running session stays good, so nothing has to be asked. */
        fun switchTo(context: Context, target: Target) = send(context, intent(context, SWITCH, target))

        /** Puts the notification up again. While it was not allowed, Android has thrown it away. */
        fun showNotification(context: Context) = send(context, intent(context, SHOW))

        /** Removes the notification that says why it stopped. The app says it too. */
        fun clearNotification(context: Context) = context.getSystemService(NotificationManager::class.java).cancel(STOPPED_ID)

        fun stop(context: Context) = send(context, intent(context, STOP))

        /** Connects again without asking for permission, for a setting that only applies to new connections. */
        fun restart(context: Context) = send(context, intent(context, RESTART))

        private fun send(context: Context, intent: Intent) {
            if (Cast.isRunning) context.startService(intent)
        }

        private fun intent(context: Context, action: String) = Intent(context, CastService::class.java).setAction(action)

        private fun intent(context: Context, action: String, t: Target) = intent(context, action)
            .putExtra(TARGET, t.toJson())

        private fun target(intent: Intent) = Target.fromJson(intent.getStringExtra(TARGET)!!)!!
    }

    private val main = Handler(Looper.getMainLooper())
    private val talker = Executors.newSingleThreadExecutor() // saying goodbye to a speaker uses the network
    private var projection: MediaProjection? = null
    private var capture: AudioCapture? = null
    @Volatile
    private var session: CastSession? = null
    private var target: Target? = null
    private var wake: PowerManager.WakeLock? = null
    private val wifi = ArrayList<WifiManager.WifiLock>()
    private var modeListener: AudioManager.OnModeChangedListener? = null
    private var unwatch: (() -> Unit)? = null

    /** The notification about what is playing. */
    private var shown: Notification? = null
    private var keys: VolumeKeys? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        Cast.init(this)
        when (intent?.action) {
            START -> begin(intent)
            STOP -> {
                Remote.rememberGroup(target)
                finish(null)
            }
            SWITCH -> if (capture != null) open(target(intent)) else finish(null)
            RESTART -> session?.restart()
            SHOW -> shown?.let { getSystemService(NotificationManager::class.java).notify(PLAYING_ID, it) }
            // Android closed the app in the middle of a song and has brought it back. The permission to capture is
            // gone, but it can at least say so, and the phone gets its volume back.
            null -> finish(ENDED)
            else -> finish(null)
        }
        return if (Cast.isRunning) START_STICKY else START_NOT_STICKY
    }

    override fun onDestroy() {
        release()
        talker.shutdown()
        super.onDestroy()
    }

    private fun begin(intent: Intent) {
        val group = confirmed?.takeIf { it.first == intent.getLongExtra(TICKET, -1L) }?.second
        if (group != null) confirmed = null
        release()
        val t = target(intent)
        Cast.show(t, Cast.Phase.CONNECTING)
        clearNotification(this)
        try {
            startForeground(PLAYING_ID, playingNotification(getString(R.string.connecting_to, t.name), false), ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION)
            projection = projection(intent)
        } catch (e: RuntimeException) {
            // Android refuses when the permission was not given just now.
            Cast.log("No permission to capture: ${e.message}")
        }
        val p = projection ?: return finish(CANNOT_CAPTURE)
        p.registerCallback(object : MediaProjection.Callback() {
            override fun onStop() {
                if (projection === p) finish(ENDED)
            }
        }, main)
        val c = capture(p)
        capture = c
        if (!c.start()) return finish(CANNOT_CAPTURE)
        stayAwake()
        Cast.phone.onKey = ::stepVolume
        unwatch = AndroidPhone(this).watch(Cast.phone)
        Cast.isRunning = true
        open(t, group)
    }

    private fun open(t: Target, group: PlaybackGroup? = null) {
        closeSession()
        target = t
        var first = group
        val s = CastSession(t, Main(), { to, link, away ->
            val preview = first.takeIf { away == null && to.id == t.id }
            first = null
            connect(to, link, away, preview)
        }, Cast::locate, ::show)
        session = s
        Cast.onSurroundings = s::networkChanged
        Cast.discover(this, true)
        s.start()
    }

    private fun closeSession() {
        Cast.onSurroundings = null
        Cast.discover(this, false)
        session?.let {
            session = null // first, so that show() ignores what it says while it ends
            it.stop()
        }
        Cast.sink = null
    }

    private fun projection(intent: Intent): MediaProjection? {
        val data = if (Build.VERSION.SDK_INT >= 33) intent.getParcelableExtra(DATA, Intent::class.java)
        else @Suppress("DEPRECATION") intent.getParcelableExtra(DATA)
        return getSystemService(MediaProjectionManager::class.java).getMediaProjection(intent.getIntExtra(CODE, 0), data ?: return null)
    }

    private fun capture(p: MediaProjection): AudioCapture {
        val idle = IdleWatch(SystemClock.elapsedRealtime())
        watchCalls(idle)
        var lastTick = 0L
        var peak = 0
        return AudioCapture(p, { pcm, rate ->
            for (s in pcm) peak = maxOf(peak, abs(s.toInt()))
            session?.sink?.pushPcm(pcm, rate)
            val now = SystemClock.elapsedRealtime()
            if (now - lastTick >= TICK_MS) {
                lastTick = now
                val quiet = idle.update(now, peak > SILENCE_PEAK)
                Cast.heard(peak / 32768f, (quiet / 1000).toInt())
                peak = 0
                if (quiet > IDLE_STOP_MS) main.post { if (projection === p) finish(Notice(R.string.idle_stop, R.string.idle_stop_do, Notice.Action.PLAY_AGAIN)) }
            }
        }, {
            main.post { if (projection === p) finish(CANNOT_CAPTURE) }
        }, Cast::log)
    }

    /** The main thread as the session's clock. */
    private inner class Main : CastSession.Clock {
        override fun now() = SystemClock.elapsedRealtime()

        override fun after(ms: Long, action: () -> Unit): () -> Unit {
            val job = Runnable(action)
            main.postDelayed(job, ms)
            return { main.removeCallbacks(job) }
        }
    }

    // ---- Connections ----

    private fun connect(t: Target, link: CastSession.Link, awayMs: Long?, group: PlaybackGroup?): Sink =
        (if (t.kind == Target.Kind.HOST) host(t, link, awayMs, group) else speaker(t, link)).also { Cast.sink = it }

    private fun host(t: Target, link: CastSession.Link, awayMs: Long?, group: PlaybackGroup?): Sink {
        Cast.forgetReceivers()
        lateinit var client: HubClient
        val listener = object : HubClient.Listener {
            override fun onState(state: HubState) {
                main.post {
                    if (Cast.sink !== client) return@post
                    Cast.hubState(state)
                    if (Cast.ui.value.phase == Cast.Phase.PLAYING) keys?.show(panelVolume())
                    Cast.learn(t, state)
                }
                when (state.phase) {
                    HubState.Phase.WAITING -> link.waitingForAllow()
                    HubState.Phase.ON -> link.playing()
                    HubState.Phase.CONNECTING, HubState.Phase.OFF -> link.connecting()
                }
            }

            override fun onEnd(end: HubClient.End) = when (end) {
                is HubClient.End.Bye -> link.bye(end.reason, end.message)
                is HubClient.End.Taken -> link.taken(end.by)
                is HubClient.End.Lost -> link.failed(
                    when (end.cause) {
                        HubClient.Cause.REFUSED -> Failure.NOT_RUNNING
                        HubClient.Cause.UNREACHABLE -> Failure.UNREACHABLE
                        HubClient.Cause.REJECTED -> Failure.REJECTED
                        HubClient.Cause.DROPPED -> Failure.DROPPED
                    }
                )
            }
        }
        client = HubClient(t.host, t.port, capture!!.sampleRate, Cast.deviceId, Cast.deviceName, listener, awayMs, prepare = { Cast.lan.bind(it, t.host) })
        client.expectTargets(Cast.expectedOutputs(t), Cast.hostIdentity(t))
        if (group != null) client.confirmGroup(group)
        Cast.newMode?.let { client.command("latency ${it.hubFrames}") }
        return client
    }

    private fun speaker(t: Target, link: CastSession.Link): Sink {
        val listener = object : RaopSender.Listener {
            override fun onState(state: RaopSender.State) = Unit
            override fun onLog(message: String) {
                if (NOISE.none { message.startsWith(it) }) Cast.log(message)
            }

            override fun onStarted() = link.playing()
            override fun onStopped(failure: Failure?) {
                if (failure != null) link.failed(failure)
            }
        }
        val network = object : RaopSender.Network {
            override fun bind(socket: Socket) = Cast.lan.bind(socket, t.host)
            override fun bind(socket: DatagramSocket) = Cast.lan.bind(socket, t.host)
        }
        val sender = RaopSender(AirplayDevice(t.name, t.host, t.port), listener, network).apply {
            latencyMode = Cast.ui.value.mode
            initialVolume = Cast.ui.value.volume.toDouble()
        }
        // One after the other: the goodbye of the last connection comes before the hello of the next one.
        return object : Sink by sender {
            override fun start() = talker.execute { sender.start() }
            override fun stop() = talker.execute { runCatching { sender.stop() } }
        }
    }

    private fun show(state: CastSession.State) {
        if (session == null) return // it is being replaced or cleaned up
        when (state) {
            is CastSession.State.Connecting -> show(state.target, Cast.Phase.CONNECTING, R.string.connecting_to)
            is CastSession.State.WaitingForAllow -> show(state.target, Cast.Phase.WAITING, R.string.allow_on_host)
            is CastSession.State.Reconnecting -> {
                Cast.log("Lost the connection: ${state.failure}")
                Cast.sink = null
                Cast.forgetReceivers()
                Cast.discover(this, true) // it may come back with another address
                show(state.target, Cast.Phase.LOST, R.string.lost_short)
            }
            is CastSession.State.Playing -> {
                Cast.discover(this, false) // saves battery
                if (Cast.ui.value.mutePhone) Cast.phone.hold()
                Cast.playing(state.target)
                update(getString(R.string.playing_on, state.target.name), true)
                val volume = panelVolume()
                if (keys == null) keys = VolumeKeys(this, volume, ::stepVolume, ::setVolume) else keys?.show(volume)
            }
            is CastSession.State.Ended -> {
                Cast.log("Ended: ${state.end.javaClass.simpleName}")
                finish(Notice.of(target!!, state.end, Cast.ui.value.hub))
            }
        }
    }

    private fun show(t: Target, phase: Cast.Phase, text: Int) {
        Cast.show(t, phase)
        update(getString(text, t.name), false)
    }

    // ---- Volume keys ----

    private fun panelVolume() = Volumes.heard(Cast.ui.value).lastOrNull()?.volume ?: 0

    private fun stepVolume(direction: Int) {
        change(Cast.volumes.step(direction, Volumes.heard(Cast.ui.value), SystemClock.elapsedRealtime()))
    }

    /** From the slider in Android's volume panel. */
    private fun setVolume(to: Int) {
        val speakers = Volumes.heard(Cast.ui.value)
        val lead = speakers.lastOrNull() ?: return
        change(Cast.volumes.set(lead.verb, to, speakers, SystemClock.elapsedRealtime()))
    }

    private fun change(changes: List<Pair<String, Int>>) {
        for ((verb, value) in changes) {
            if (target?.kind == Target.Kind.SPEAKER) Cast.setVolume(value.toFloat())
            else if (Cast.sink is HubClient) Remote.set(verb, value)
            else return // out of reach for the moment
        }
        if (changes.isNotEmpty()) keys?.show(panelVolume())
    }

    // ---- The end ----

    private fun release() {
        val p = projection
        projection = null
        Cast.isRunning = false
        closeSession()
        keys?.release()
        keys = null
        capture?.stop()
        capture = null
        runCatching { p?.stop() }
        unwatch?.invoke()
        unwatch = null
        Cast.phone.onKey = null
        Cast.phone.release()
        unlisten()
        main.removeCallbacks(callEnded)
        shown = null
        runCatching { wake?.release() }
        wake = null
        wifi.forEach { runCatching { it.release() } }
        wifi.clear()
    }

    /** [trouble] says why it ended. Null when the person ended it. */
    private fun finish(trouble: Notice?) {
        release()
        Cast.idle(trouble)
        if (trouble != null && !Cast.onScreen) tellAfterwards(trouble)
        if (Cast.phone.waitsForCall) waitForCall() else leave()
    }

    private fun leave() {
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    /**
     * It ended in the middle of a phone call. The phone can only have its volume back when music goes to its own
     * speaker again, and Android does not let an app change that from the background, so the service stays until then.
     */
    private fun waitForCall() {
        listenToMode { if (it == AudioManager.MODE_NORMAL) main.postDelayed(callEnded, AFTER_CALL_MS) }
        val n = builder("cast", R.string.channel_playing, R.drawable.osc_stat).setContentTitle(getString(R.string.after_call)).setOngoing(true).build()
        getSystemService(NotificationManager::class.java).notify(PLAYING_ID, n)
    }

    private val callEnded = Runnable {
        Cast.phone.check()
        if (!Cast.phone.waitsForCall) { // it is not the next call already
            unlisten()
            leave()
        }
    }

    // ---- Staying awake ----

    private fun stayAwake() {
        wake = getSystemService(PowerManager::class.java).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "OscSync:cast").apply {
            setReferenceCounted(false)
            @Suppress("WakelockTimeout") // released with the session, which ends by itself when nothing plays
            acquire()
        }
        // The first kind only works while the app is on the screen. The second also works with the screen off, up to Android 13.
        val manager = applicationContext.getSystemService(WifiManager::class.java)
        @Suppress("DEPRECATION")
        for (kind in intArrayOf(WifiManager.WIFI_MODE_FULL_LOW_LATENCY, WifiManager.WIFI_MODE_FULL_HIGH_PERF)) {
            wifi.add(manager.createWifiLock(kind, "OscSync:cast").apply {
                setReferenceCounted(false)
                acquire()
            })
        }
    }

    private fun watchCalls(idle: IdleWatch) {
        idle.inCall = getSystemService(AudioManager::class.java).mode != AudioManager.MODE_NORMAL
        listenToMode { idle.inCall = it != AudioManager.MODE_NORMAL }
    }

    private fun listenToMode(action: (Int) -> Unit) {
        unlisten()
        val l = AudioManager.OnModeChangedListener(action)
        getSystemService(AudioManager::class.java).addOnModeChangedListener(mainExecutor, l)
        modeListener = l
    }

    private fun unlisten() {
        modeListener?.let { getSystemService(AudioManager::class.java).removeOnModeChangedListener(it) }
        modeListener = null
    }

    // ---- Notifications ----

    private fun update(title: String, inSync: Boolean) =
        getSystemService(NotificationManager::class.java).notify(PLAYING_ID, playingNotification(title, inSync))

    /** The icon is the disc of the app: slices apart, or one disc while it plays. */
    private fun playingNotification(title: String, inSync: Boolean): Notification {
        val stop = PendingIntent.getService(this, 1, intent(this, STOP), PendingIntent.FLAG_IMMUTABLE)
        return builder("cast", R.string.channel_playing, if (inSync) R.drawable.osc_stat_insync else R.drawable.osc_stat)
            .setContentTitle(title)
            .setContentText(getString(R.string.notification_tap_stop))
            .setOngoing(true)
            .setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
            .addAction(Notification.Action.Builder(null, getString(R.string.stop), stop).build())
            .build().also { shown = it }
    }

    /** The app may not be on the screen, so what happened has to be said outside of it. */
    private fun tellAfterwards(trouble: Notice) {
        val body = trouble.body.text(this)
        val n = builder("stopped", R.string.channel_stopped, R.drawable.osc_stat)
            .setContentTitle(trouble.title.text(this))
            .setContentText(body)
            .setStyle(Notification.BigTextStyle().bigText(body))
            .setAutoCancel(true)
            .build()
        getSystemService(NotificationManager::class.java).notify(STOPPED_ID, n)
    }

    private fun builder(channel: String, name: Int, icon: Int): Notification.Builder {
        getSystemService(NotificationManager::class.java)
            .createNotificationChannel(NotificationChannel(channel, getString(name), NotificationManager.IMPORTANCE_LOW))
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE)
        return Notification.Builder(this, channel).setSmallIcon(icon).setContentIntent(open).setOnlyAlertOnce(true)
    }
}

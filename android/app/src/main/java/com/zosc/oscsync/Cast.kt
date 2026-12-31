package com.zosc.oscsync

import android.Manifest
import android.content.Context
import android.content.SharedPreferences
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import android.util.Log
import com.zosc.oscsync.airplay.RaopSender.LatencyMode
import com.zosc.oscsync.discovery.Lan
import com.zosc.oscsync.discovery.LocalNetwork
import com.zosc.oscsync.discovery.Service
import com.zosc.oscsync.discovery.ServiceBrowser
import com.zosc.oscsync.hub.HubClient
import com.zosc.oscsync.hub.HubState
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.update
import org.json.JSONArray
import org.json.JSONObject
import java.security.SecureRandom

/** What the screen and the service share. Call from the main thread unless noted otherwise. */
object Cast {
    enum class Phase {
        IDLE,
        CONNECTING,

        /** Someone has to click Allow on the host. */
        WAITING,
        PLAYING,

        /** It played, and the connection broke. It is being restored. */
        LOST
    }

    data class Ui(
        val devices: List<Target> = emptyList(),
        /** Whether looking for devices has gone on long enough to have found what is there. */
        val settled: Boolean = false,
        /** The chosen computer or speaker. */
        val target: Target? = null,
        val phase: Phase = Phase.IDLE,
        /** Why the last session ended, unless the person ended it. */
        val trouble: Notice? = null,
        val volume: Float = 30f,
        val mode: LatencyMode = LatencyMode.STABLE,
        val mutePhone: Boolean = true,
        /** Whether the volumes of two speakers move together. Only counts while the host does not say so itself. */
        val linked: Boolean = true,
        val silentSeconds: Int = 0,
        /** The last status from the host while playing to one. Kept while the connection is being restored. */
        val hub: HubState? = null,
        /** Whether the phone is on Wi-Fi or Ethernet. */
        val onWifi: Boolean = true,
        /** Devices that were added by their address. */
        val saved: List<Target> = emptyList(),
        /** Whether it ever worked on this phone. Until then the screen shows only what is needed to start. */
        val hasPlayed: Boolean = false,
        /** Whether to offer the notification with the Stop button. */
        val offerNotifications: Boolean = false,
        val logs: List<String> = emptyList()
    ) {
        /** The target of the current session. */
        val active: Target? get() = target.takeIf { phase != Phase.IDLE }

        /** Whether the volumes of [state], or of the host this phone plays to, move together. */
        fun together(state: HubState? = hub): Boolean = state?.linked ?: linked
    }

    private val _ui = MutableStateFlow(Ui())
    val ui: StateFlow<Ui> = _ui

    private val _level = MutableStateFlow(0f)

    /** How loud this phone's sound is, 0 to 1. Not part of [ui], because it changes eight times a second. */
    val level: StateFlow<Float> = _level

    private lateinit var app: Context
    private lateinit var prefs: SharedPreferences
    private val main = Handler(Looper.getMainLooper())

    /** The running session's connection. */
    @Volatile
    var sink: Sink? = null

    /** Whether someone is looking at the app. */
    var onScreen = false

    private val _running = MutableStateFlow(false)

    /** Whether the service is capturing. False while the screen is still asking for permissions. */
    val running: StateFlow<Boolean> = _running
    var isRunning: Boolean
        get() = _running.value
        set(value) {
            _running.value = value
        }

    fun init(context: Context) {
        if (::app.isInitialized) return
        app = context.applicationContext
        prefs = app.getSharedPreferences("oscsync", Context.MODE_PRIVATE)
        lan = Lan(app) { main.post(::networkChanged) }
        _ui.update {
            it.copy(
                volume = prefs.getFloat("volume", 30f),
                mode = runCatching { LatencyMode.valueOf(prefs.getString("mode", "")!!) }.getOrDefault(LatencyMode.STABLE),
                mutePhone = prefs.getBoolean("mute", true),
                linked = prefs.getBoolean("linked", true),
                target = prefs.getString("last_target", null)?.let(Target::fromJson),
                saved = prefs.getStringSet("saved", null).orEmpty().mapNotNull(Target::fromJson).sortedBy { t -> t.name },
                hasPlayed = prefs.getBoolean("has_played", false)
            )
        }
        knownHosts = runCatching { JSONArray(prefs.getString("known_hosts", "[]")).let { a -> List(a.length(), a::getString) } }.getOrDefault(emptyList())
        identities = runCatching { JSONObject(prefs.getString("identities", "{}")!!) }.getOrDefault(JSONObject())
        val speaker = AndroidPhone(app)
        phone = PhoneVolume(speaker, prefs.getString("phone", null)) {
            prefs.edit().putString("phone", it).commit()
            AfterRestart.wanted(app, phone.owes)
        }
        speaker.onOutputChange(phone::check)
        phone.giveBack() // in case the system killed the app before it could do this
    }

    // ---- This phone, as hosts see it ----

    /** Random, made once. Hosts remember it after someone clicked Allow, so treat it as a secret: never log it. */
    val deviceId: String by lazy {
        prefs.getString("device_id", null) ?: ByteArray(16).also { SecureRandom().nextBytes(it) }
            .joinToString("") { "%02x".format(it) }.also { prefs.edit().putString("device_id", it).commit() }
    }

    /** Hosts leave out special characters. A name with nothing else in it would not say much there. */
    val deviceName: String
        get() = Settings.Global.getString(app.contentResolver, Settings.Global.DEVICE_NAME)?.takeIf { it.any(Char::isLetterOrDigit) } ?: Build.MODEL

    // ---- Discovery ----

    /** Most devices answer within this time. */
    private const val SETTLED_AFTER_MS = 1500L

    /** What has not answered by now is not there. */
    private const val FALLBACK_AFTER_MS = 2500L

    /** The local networks. Kept up to date while [discover] is on for anyone. */
    lateinit var lan: Lan
        private set

    /**
     * Finds nothing by itself and forgets the address that was built in. Only for tests, which must not reach for the
     * real computers and speakers in a house: an emulator hears the network of the computer it runs on.
     */
    var alone: Boolean
        get() = BuildConfig.DEBUG && prefs.getBoolean("alone", false)
        set(value) {
            prefs.edit().putBoolean("alone", value).commit() // at once: the test stops the app right afterwards
        }

    private val discoverers = HashSet<Any>()
    private var browser: ServiceBrowser? = null
    private var browsingSince = 0L
    private var found: List<Service> = emptyList()

    /** From the last time someone looked. Shown until it is clear that a device is gone. */
    private var before: List<Service> = emptyList()

    /**
     * What was used last is the likely next choice. It comes first in the list, and is there before it has been found
     * again. Set when looking starts, so that rows do not move under a finger.
     */
    private var likely: Target? = null

    /** Told when the list of devices or the network changed, which is a reason to try again at once. */
    var onSurroundings: (() -> Unit)? = null

    fun tryNow() {
        onSurroundings?.invoke()
    }

    /** Whether looking for devices has gone on long enough that nothing new is to be expected. */
    val searched: Boolean get() = browser == null || SystemClock.elapsedRealtime() - browsingSince >= FALLBACK_AFTER_MS

    /** A fixed address from host.properties, for hosts that discovery cannot see, such as over a VPN. */
    private val fixedHost: Target? by lazy {
        BuildConfig.PC_HOST.substringBefore(':').takeIf { it.isNotEmpty() && !alone }
            ?.let { Target(Target.Kind.HOST, app.getString(R.string.my_computer), it, HubClient.DEFAULT_PORT) }
    }

    /** Looks for devices as long as at least one [who] wants it. */
    fun discover(who: Any, on: Boolean) {
        if (on) discoverers.add(who) else discoverers.remove(who)
        if (discoverers.isNotEmpty() && browser == null) {
            browsingSince = SystemClock.elapsedRealtime()
            likely = _ui.value.target
            before = found
            found = emptyList()
            lan.start()
            lateinit var b: ServiceBrowser
            b = ServiceBrowser(app, Target.TYPES, { list ->
                main.post {
                    if (browser === b) {
                        found = list
                        publishDevices()
                    }
                }
            }, ::log)
            browser = b
            if (!alone) b.start()
            publishDevices()
            main.postDelayed(::publishDevices, SETTLED_AFTER_MS)
            main.postDelayed(::publishDevices, FALLBACK_AFTER_MS)
        } else if (discoverers.isEmpty()) {
            browser?.stop()
            browser = null
            lan.stop()
        }
    }

    private fun networkChanged() {
        browser?.refresh()
        publishDevices() // another address of the same device may be the right one now
        onSurroundings?.invoke()
    }

    private fun publishDevices() {
        val late = SystemClock.elapsedRealtime() - browsingSince >= FALLBACK_AFTER_MS
        val services = if (late) found else found + before.filter { old -> found.none { it.type == old.type && it.name == old.name } }
        val devices = Target.from(services, LocalNetwork::reachable).toMutableList()
        // An address that was typed in or built in may belong to a computer that has been found, too.
        for (t in _ui.value.saved.map(::identified)) if (devices.none { it.host == t.host || it.id == t.id }) devices.add(t)
        fixedHost?.let(::identified)?.let { t -> if (late && devices.none { it.kind == Target.Kind.HOST }) devices.add(t) }
        likely?.let { t ->
            if (!late && devices.none { it.id == t.id }) devices.add(t)
            devices.sortByDescending { it.id == t.id }
        }
        val changed = devices != _ui.value.devices
        val settled = SystemClock.elapsedRealtime() - browsingSince >= SETTLED_AFTER_MS
        // Nothing chosen yet, but there is one computer, or one speaker and nothing else: no need to ask.
        val obvious = if (settled) devices.singleOrNull { it.kind == Target.Kind.HOST } ?: devices.singleOrNull() else null
        _ui.update { it.copy(devices = devices, settled = settled, onWifi = lan.connected || !late, target = it.target ?: obvious) }
        Remote.look()
        if (changed) onSurroundings?.invoke()
    }

    /** Keeps a device that was added by its address. */
    fun save(target: Target) = setSaved(_ui.value.saved.filter { it.host != target.host } + target)

    fun forget(target: Target) = setSaved(_ui.value.saved - target)

    private fun setSaved(list: List<Target>) {
        prefs.edit().putStringSet("saved", list.map { it.toJson() }.toSet()).apply()
        _ui.update { it.copy(saved = list.sortedBy { t -> t.name }) }
        publishDevices()
    }

    /** The same device with the address it has now. */
    fun locate(target: Target): Target = _ui.value.devices.firstOrNull { it.id == target.id } ?: target

    /**
     * Which computer is behind an address: its id and name, as it said itself. One computer may have an address at
     * home and another one behind a VPN. Then this phone goes to whichever is there, and lists it once.
     */
    private var identities = JSONObject()

    /** Prefer the selected service ID. A manually entered address can learn it on first use. */
    internal fun hostIdentity(target: Target): String? =
        target.uid.takeIf { it.isNotBlank() && it != target.name }
            ?: identities.optJSONObject(target.host)?.optString("id")?.takeIf { it.isNotBlank() }

    private fun identified(t: Target): Target {
        val i = identities.optJSONObject(t.host) ?: return t
        return t.copy(name = i.getString("name"), uid = i.getString("id"))
    }

    fun learn(from: Target, state: HubState) {
        if (state.phase == HubState.Phase.WAITING || state.bye) return
        if (state.hostId.isEmpty() || (from.uid == state.hostId && identities.optJSONObject(from.host)?.optString("id") == state.hostId)) return
        identities.put(from.host, JSONObject().put("id", state.hostId).put("name", state.hostName.ifEmpty { from.name }))
        prefs.edit().putString("identities", identities.toString()).apply()
        val same = identified(from)
        if (isKnown(from)) rememberHost(same)
        if (_ui.value.phase == Phase.IDLE && _ui.value.target?.id == from.id) select(same)
        publishDevices()
    }

    /** The ids of the hosts that were used from this phone, the last one at the end. */
    var knownHosts: List<String> = emptyList()
        private set

    /** Whether the person has chosen this host before. */
    fun isKnown(host: Target) = host.id in knownHosts || host.id == fixedHost?.id || _ui.value.saved.any { it.id == host.id }

    // In memory only. Used to check the next source connection, never to change the host or draw a checkmark.
    private val outputs = mutableMapOf<String, HubState.Targets>()

    fun expectedOutputs(host: Target) = outputs[host.id]

    fun expectOutputs(host: Target, targets: HubState.Targets?) {
        if (targets == null) outputs.remove(host.id) else outputs[host.id] = targets
    }

    fun rememberHost(host: Target) {
        if (knownHosts.lastOrNull() == host.id) return
        knownHosts = (knownHosts - host.id + host.id).takeLast(20)
        prefs.edit().putString("known_hosts", JSONArray(knownHosts).toString()).apply()
    }

    // ---- Settings ----

    fun setVolume(v: Float) {
        val pct = v.coerceIn(0f, 100f)
        _ui.update { it.copy(volume = pct) }
        prefs.edit().putFloat("volume", pct).apply()
        sink?.setVolume(pct.toDouble())
    }

    /** Applies to the next connection to a speaker. For a host see [newMode]. */
    fun setMode(m: LatencyMode) {
        _ui.update { it.copy(mode = m) }
        prefs.edit().putString("mode", m.name).putBoolean("mode_is_new", true).apply()
    }

    /**
     * The mode that was chosen here and that the host has not taken over yet. Otherwise null: hosts keep their own
     * settings, and someone may have changed them there.
     */
    val newMode: LatencyMode? get() = _ui.value.mode.takeIf { prefs.getBoolean("mode_is_new", false) }

    fun setMutePhone(on: Boolean) {
        _ui.update { it.copy(mutePhone = on) }
        prefs.edit().putBoolean("mute", on).apply()
        if (!on) phone.release() else if (_ui.value.phase == Phase.PLAYING || _ui.value.phase == Phase.LOST) phone.hold()
    }

    fun setLinked(on: Boolean) {
        _ui.update { it.copy(linked = on) }
        prefs.edit().putBoolean("linked", on).apply()
    }

    /** Every way to change the volume of the speakers goes through here, so that they stay as far apart as they are. */
    val volumes = Volumes()

    /** The phone's own volume, while it plays somewhere else. */
    lateinit var phone: PhoneVolume
        private set

    // ---- Reports from the service ----

    /** Chooses another computer or speaker without playing to it yet. */
    fun select(target: Target) {
        prefs.edit().putString("last_target", target.toJson()).apply()
        _ui.update { it.copy(target = target, trouble = null) }
        Remote.look()
    }

    fun show(target: Target, phase: Phase) {
        _level.value = 0f
        _ui.update { old -> old.copy(target = target, phase = phase, trouble = null, silentSeconds = 0, hub = old.hub.takeIf { old.target?.id == target.id }) }
    }

    fun playing(target: Target) {
        prefs.edit().putBoolean("has_played", true).putString("last_target", target.toJson()).apply()
        if (target.kind == Target.Kind.HOST) rememberHost(target)
        val offer = Build.VERSION.SDK_INT >= 33 && !prefs.getBoolean("asked_notifications", false) &&
            app.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        _ui.update { it.copy(target = target, phase = Phase.PLAYING, trouble = null, hasPlayed = true, offerNotifications = offer) }
    }

    /** The question about notifications was answered, one way or the other. It is asked once. */
    fun notificationsAnswered() {
        prefs.edit().putBoolean("asked_notifications", true).apply()
        _ui.update { it.copy(offerNotifications = false) }
    }

    fun idle(trouble: Notice?) {
        val previous = _ui.value
        if (previous.phase == Phase.WAITING && previous.target?.kind == Target.Kind.HOST)
            Remote.pauseAfterPermissionWait(previous.target)
        _level.value = 0f
        _ui.update { it.copy(phase = Phase.IDLE, trouble = trouble, silentSeconds = 0, hub = null) }
        Remote.look()
    }

    fun hubState(state: HubState) {
        if (state.phase != HubState.Phase.WAITING && newMode?.hubFrames == state.latency)
            prefs.edit().putBoolean("mode_is_new", false).apply()
        val shown = Remote.withFresh(state)
        if (!shown.changingTargets && shown.phase != HubState.Phase.WAITING) {
            _ui.value.target?.let { expectOutputs(it, shown.targets) }
        }
        _ui.update { it.copy(hub = shown) }
    }

    /** The previous page may stay during a reconnect, but registrations and permissions belong to a single socket. */
    fun forgetReceivers() = _ui.update { ui ->
        val hub = ui.hub
        if (hub?.receivers == null) ui else ui.copy(hub = hub.copy(receivers = null, canRoute = false))
    }

    /** Something was set on the host just now. */
    fun refresh() = _ui.update { it.copy(hub = it.hub?.let(Remote::withFresh)) }

    /** From the capture thread. */
    fun heard(peak: Float, silentSeconds: Int) {
        _level.value = peak
        _ui.update { it.copy(silentSeconds = silentSeconds) }
    }

    /** From any thread. */
    fun log(line: String) {
        Log.i("OscSync", line)
        _ui.update { it.copy(logs = (it.logs + line).takeLast(120)) }
    }
}

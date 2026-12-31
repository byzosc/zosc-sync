package com.zosc.oscsync.hub

import com.zosc.oscsync.design.Osc
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject

/**
 * One status line from the host, which sends one every 500 ms and after every command. See docs/protocol.md.
 *
 * Fields that older hosts do not send are null or empty. The screen offers only what the host can do.
 */
data class HubState(
    val phase: Phase,
    val message: String = "",
    val podVolume: Int = 0,
    /** The host's own speakers, 0-100, or -1 when there are none. */
    val speakerVolume: Int = -1,
    val rear: Boolean = false,
    val offsetMs: Int = 0,
    val latency: Int = 0,
    /** Name of the device whose sound is playing; empty when the host plays its own. */
    val source: String = "",
    /** The host ended the session on purpose. */
    val bye: Boolean = false,
    /** Why it did. Goes with [bye]. */
    val reason: Reason = Reason.TURNED_OFF,
    /** While waiting for Allow: four digits that the host shows too. Empty as long as nobody has been asked. */
    val code: String = "",
    /** Why nobody has been asked yet. */
    val holdUp: HoldUp = HoldUp.QUEUE,
    /** Tells whether two addresses are the same computer. Empty for old hosts. */
    val hostId: String = "",
    val hostName: String = "",
    /** How late the host's speakers are against the HomePod, in milliseconds. Null while nothing is measured. */
    val errorMs: Double? = null,
    /** How loud the sound is before any volume, 0 to 1. */
    val level: Double = 0.0,
    /** Why it does not play although it should: `homepod_missing`, `speaker_lost` and so on. Empty when all is well. */
    val trouble: String = "",
    /** Whether it has played on both speakers since it was started. If it has not, nothing was lost. Older hosts do not say. */
    val played: Boolean = true,
    /** The device whose sound ended with the [trouble]. Empty when it was the host's own sound, which goes on from its own speakers. */
    val ended: String = "",
    /** The offset that the last alignment came to, or the host's default. Fine tuning starts from here. */
    val offsetAuto: Int = 250,
    /** Aligning with the microphone: `running`, `done`, `failed` or empty. */
    val calibration: String = "",
    /** Null when the host cannot mute. */
    val mute: Boolean? = null,
    /** Whether the volumes of the two speakers move together. Null when the host leaves that to its clients. */
    val linked: Boolean? = null,
    /** Confirmed primary selection. Null means the host cannot offer these switches. */
    val targets: Targets? = null,
    /** Only on this client while it waits for the host to apply an atomic selection. */
    val changingTargets: Boolean = false,
    /** A registered listener has no control over the host's primary outputs. */
    val listener: Boolean = false,
    /** Whether the host can control a music player. */
    val hasPlayer: Boolean = false,
    /** What plays there. Null when the host cannot tell. */
    val media: Media? = null,
    /** The speakers the host can use. */
    val outputs: List<Choice> = emptyList(),
    /** The HomePods the host can use. */
    val pods: List<Choice> = emptyList(),
    /** Additional computers registered with the host. Null means that the host lacks the extension. */
    val receivers: List<Receiver>? = null,
    /** Permission on this connection, never inferred from the name of a source. */
    val canRoute: Boolean = false,
    /** Name of the HomePod that was chosen, also while it cannot be found. Empty when any will do, and for older hosts. */
    val pod: String = "",
    /** Why the last command was not carried out, in the host's language. */
    val error: String = "",
    /** The same for programs: unknown_command, bad_value, not_found, failed, busy. */
    val errorCode: String = "",
    /** How many commands of this connection the host has dealt with. Null for old hosts. */
    val acks: Int? = null,
    /** The language of [message] and [error], a two-letter language code. Empty for old hosts. */
    val lang: String = "",
    /** [errorMs] is too large, but was fine a moment ago. Filled in by [HubClient], because it takes more than one line to know. */
    val steady: Boolean = false,
    /** It has just been asked to look for speakers. Filled in here, too. */
    val searching: Boolean = false,
    /** An optional freshness hint from this source's host. Never a routing permission. */
    val layoutEpoch: String? = null
) {
    /** Preview only. Starting a new stream still needs a user action and a fresh authorized state. */
    fun previewLevels(previous: HubState): Map<String, Int> {
        if (phase != Phase.OFF || bye || listener || hostId.isBlank() || hostId != previous.hostId ||
            layoutEpoch == null || layoutEpoch != previous.layoutEpoch ||
            previous.phase != Phase.ON || !previous.canRoute || previous.listener || previous.bye) return emptyMap()
        val live = receivers.orEmpty().map { it.id }.toSet()
        return previous.receivers.orEmpty().filter { it.on && it.id in live }.associate { it.id to it.volume }
    }

    /** Whether the speakers are in step. Hosts that do not measure it are taken at their word. */
    val inStep: Boolean get() = pair && phase == Phase.ON && (acks == null || errorMs != null && (steady || errorMs in -LOCKED_MS..LOCKED_MS))

    val pair: Boolean get() = targets == null || targets.speaker && targets.pod
    val canSelectTargets: Boolean get() = targets != null && !listener && !bye && phase != Phase.WAITING && calibration != "running"

    fun includesVolume(verb: String) = when (verb) {
        "speaker" -> targets?.speaker != false
        "podvol" -> targets?.pod != false
        else -> true
    }

    data class Targets(val speaker: Boolean, val pod: Boolean) {
        fun command() = "targets ${if (speaker) 1 else 0} ${if (pod) 1 else 0}"
    }

    enum class Reason {
        /** Another device took over. Its name is in [message]. */
        REPLACED,
        TURNED_OFF,

        /** Someone clicked Don't allow, or took the permission back. */
        NOT_ALLOWED,

        /** Nobody clicked Allow in time. */
        NOBODY_CLICKED,

        /** It has asked in vain too often, and is quiet for a while. */
        ASKED_TOO_OFTEN,

        /** It is set to let nobody new in. */
        NO_NEW_DEVICES,

        /** The host could not play. */
        FAILED,

        /** A new source connection did not confirm the outputs seen before starting. */
        OUTPUTS_CHANGED,

        /** This app is too old for the host. */
        TOO_OLD
    }

    enum class HoldUp {
        /** The host is asking about another device. */
        QUEUE,

        /** Its screen is locked. */
        LOCKED,

        /** A film or a game fills its screen. */
        FULL_SCREEN
    }

    enum class Phase {
        /** Someone has to click Allow on the host. */
        WAITING,
        OFF,
        CONNECTING,
        ON
    }

    data class Media(val app: String, val title: String, val artist: String, val playing: Boolean)

    data class Choice(val id: String, val name: String, val on: Boolean)

    /** The id belongs to this live registration only. Both values are the host's confirmed settings. */
    data class Receiver(val id: String, val name: String, val on: Boolean, val volume: Int) {
        fun select(join: Boolean) = "receiver $id ${if (join) 1 else 0}"
        fun setVolume(value: Int) = "rvol $id ${value.coerceIn(0, 100)}"
    }

    companion object {
        private const val LOCKED_MS = Osc.Slip.lockedMs.toDouble()
        private val RECEIVER_ID = Regex("[0-9a-f]{8,32}")
        private val LAYOUT_EPOCH = Regex("[0-9a-f]{32}")
        private val PRIVATE_NAME = Regex("""@|://|(?:\d{1,3}\.){3}\d{1,3}|(?:[\da-fA-F]{0,4}:){2}|[\da-fA-F]{16,}""")

        /** Returns null for a line that is not valid, so that one bad line does not end a session. */
        fun parse(line: String): HubState? {
            val j = try { JSONObject(line) } catch (_: JSONException) { return null }
            // Listener-only packets are never host state, even if sent here by mistake.
            if (j.has("clock") || j.has("stream") || j.has("flush")) return null
            val receivers = j.optJSONArray("receivers")?.let(::receivers)
            val targets = j.optJSONObject("targets")?.let {
                val speaker = it.opt("speaker") as? Boolean ?: return@let null
                val pod = it.opt("pod") as? Boolean ?: return@let null
                Targets(speaker, pod)
            }
            return HubState(
                phase = when (j.text("phase")) {
                    "waiting" -> Phase.WAITING
                    "connecting" -> Phase.CONNECTING
                    "on" -> Phase.ON
                    else -> Phase.OFF
                },
                message = j.text("message"),
                podVolume = j.optInt("podVolume").coerceIn(0, 100),
                speakerVolume = j.optInt("speakerVolume", -1).coerceIn(-1, 100),
                rear = j.optBoolean("rear"),
                offsetMs = j.optInt("offset"),
                latency = j.optInt("latency"),
                source = j.text("source"),
                bye = j.optBoolean("bye"),
                reason = when (j.text("reason")) {
                    "replaced" -> Reason.REPLACED
                    "not_allowed" -> when (j.text("errorCode")) {
                        "expired" -> Reason.NOBODY_CLICKED
                        "many" -> Reason.ASKED_TOO_OFTEN
                        "closed" -> Reason.NO_NEW_DEVICES
                        else -> Reason.NOT_ALLOWED
                    }
                    "failed" -> Reason.FAILED
                    "too_old" -> Reason.TOO_OLD
                    else -> Reason.TURNED_OFF
                },
                code = j.text("code"),
                holdUp = when (j.text("reason")) {
                    "locked" -> HoldUp.LOCKED
                    "full_screen" -> HoldUp.FULL_SCREEN
                    else -> HoldUp.QUEUE
                },
                hostId = j.optJSONObject("host")?.text("id").orEmpty(),
                hostName = j.optJSONObject("host")?.text("name").orEmpty(),
                errorMs = if (j.has("err") && (targets == null || targets.speaker && targets.pod)) j.optDouble("err").takeUnless { it.isNaN() } else null,
                level = j.optDouble("level", 0.0).coerceIn(0.0, 1.0),
                trouble = j.text("trouble"),
                played = j.optBoolean("played", true),
                ended = j.text("ended"),
                offsetAuto = j.optInt("offsetAuto", 250),
                calibration = j.text("calibration"),
                mute = if (j.has("mute")) j.optBoolean("mute") else null,
                linked = if (j.has("linked")) j.optBoolean("linked") else null,
                targets = targets,
                listener = j.text("listener").isNotEmpty(),
                hasPlayer = j.has("media"),
                media = j.optJSONObject("media")?.let { Media(it.text("app"), it.text("title"), it.text("artist"), it.optBoolean("playing")) },
                outputs = choices(j.optJSONArray("outputs")),
                pods = choices(j.optJSONArray("pods")),
                receivers = receivers,
                layoutEpoch = (j.opt("layoutEpoch") as? String)?.takeIf {
                    LAYOUT_EPOCH.matches(it) && receivers != null && !j.has("listener") && !j.optBoolean("bye") &&
                        j.text("phase") in setOf("off", "on", "connecting")
                },
                canRoute = receivers != null && j.opt("canRoute") == true && !j.has("listener") &&
                    !j.optBoolean("bye") && j.text("phase") in setOf("on", "connecting"),
                pod = j.text("pod"),
                error = j.text("error"),
                errorCode = j.text("errorCode"),
                acks = if (j.has("acks")) j.optInt("acks") else null,
                lang = j.text("lang")
            )
        }

        private fun choices(a: JSONArray?): List<Choice> = (0 until (a?.length() ?: 0)).mapNotNull { i ->
            a!!.optJSONObject(i)?.let { Choice(it.text("id"), it.text("name"), it.optBoolean("on")) }
        }

        private fun receivers(a: JSONArray): List<Receiver> {
            val byId = linkedMapOf<String, Receiver?>()
            for (i in 0 until a.length()) {
                val item = a.optJSONObject(i) ?: continue
                val id = item.opt("id") as? String ?: continue
                if (!RECEIVER_ID.matches(id)) continue
                if (byId.containsKey(id)) {
                    byId[id] = null // an ambiguous registration is not safe to address
                    continue
                }
                val on = item.opt("on") as? Boolean ?: continue
                val volume = item.opt("volume") as? Int ?: continue
                if (volume !in 0..100) continue
                val name = (item.opt("name") as? String).orEmpty().filterNot { it.isISOControl() }.trim()
                byId[id] = Receiver(id, name.takeUnless(PRIVATE_NAME::containsMatchIn).orEmpty(), on, volume)
            }
            return byId.values.filterNotNull()
        }

        /** optString() turns a JSON null into the word "null". */
        private fun JSONObject.text(key: String): String = if (isNull(key)) "" else optString(key)
    }
}

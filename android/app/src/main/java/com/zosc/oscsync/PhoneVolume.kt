package com.zosc.oscsync

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioAttributes
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.core.content.ContextCompat
import org.json.JSONException
import org.json.JSONObject

/**
 * Keeps the phone itself quiet while its sound plays somewhere else, and gives its volume back afterwards. Capturing
 * takes the sound before the volume is applied, so the speakers do not notice.
 *
 * An app that plays keeps the volume keys to itself while it is open: they change the phone's own volume then. So that
 * volume is held at one above zero, and muted. A press moves it up or down. That is passed on as a press for the
 * speakers and undone at once. [VolumeKeys] sees to the presses the rest of the time.
 *
 * Android has a volume for each output, such as the phone's speaker and every kind of headphones, and one mute for all
 * of them. An app can only set the volume of the output in use, and cannot read it while it is muted. What cannot be
 * given back now has to wait until that output is in use again.
 */
class PhoneVolume(private val phone: Phone, private var memory: String?, private val remember: (String) -> Unit) {
    interface Phone {
        /** The music volume of the output in use, 0 while muted. */
        val volume: Int

        /** As loud as it gets. */
        val max: Int
        val muted: Boolean

        /** Which kind of output music goes to. Null when there is no telling. */
        val output: String?

        /** Music goes to another output during a call than before and after it. */
        val inCall: Boolean

        /** Anything above zero also ends a mute. */
        fun set(volume: Int)
        fun mute(on: Boolean)
    }

    /** How an output was set. */
    private data class Was(val volume: Int, val muted: Boolean)

    /** Someone pressed a volume key: 1 for up, -1 for down. */
    var onKey: ((Int) -> Unit)? = null

    /** Whether the phone is being kept quiet. */
    var holding = false
        private set

    /** What the outputs were set to before this class lowered them. Kept on disk, in case the app does not live to put it right. */
    private val before = HashMap<String, Was>()

    /** Whether the mute is from here. */
    private var muted = false

    init {
        try {
            val j = JSONObject(memory ?: "{}")
            muted = j.optBoolean("muted")
            j.optJSONObject("before")?.let { b -> for (k in b.keys()) before[k] = b.getJSONObject(k).let { Was(it.getInt("volume"), it.getBoolean("muted")) } }
        } catch (e: JSONException) {
            // Nothing to give back.
        }
    }

    /** Whether something is still to be given back. */
    val owes: Boolean get() = muted || before.isNotEmpty()

    /** The same, and the end of a call is the moment to do it. */
    val waitsForCall: Boolean get() = owes && phone.inCall

    fun hold() {
        if (holding) return
        holding = true
        val out = phone.output.takeUnless { phone.inCall } ?: return silence()
        val volume = phone.volume
        when {
            out in before && volume <= MARK -> Unit // lowered here earlier, and nobody has touched it since
            phone.muted -> before[out] = Was(UNKNOWN, !muted)
            else -> before[out] = Was(volume, false)
        }
        lower()
    }

    /** The music volume of the output in use went from [previous] to [value]. That includes what was done here. */
    fun changed(value: Int, previous: Int) {
        if (!holding || value < 0 || previous < 0 || value == previous) return
        val out = phone.output ?: return silence()
        val was = before[out]
        if (was != null && value == MARK) {
            // The echo of what was done here. It tells what could not be read while the phone was muted.
            if (was.volume == UNKNOWN) {
                before[out] = was.copy(volume = previous)
                save()
            }
            if (!phone.muted) lower()
            return
        }
        // Headphones that were connected in the meantime: only now it turns out what they are set to.
        if (was == null) before[out] = Was(previous, false)
        lower()
        key(value, previous)?.let { onKey?.invoke(it) }
    }

    /**
     * One press is one step, on most phones. Some count to 150 and move by ten. A larger jump comes from a slider or
     * from another app. It says nothing about how loud the speakers should be.
     */
    private fun key(value: Int, previous: Int): Int? {
        val step = maxOf(1, phone.max / STEPS)
        val one = maxOf(1, step - 1)..step
        return when {
            value - previous in one -> 1
            previous - value in one || previous == MARK && value == 0 -> -1
            else -> null
        }
    }

    /** Headphones came or went, or a call is over. Android ends a mute when headphones are connected. */
    fun check() {
        when {
            !holding -> giveBack()
            phone.muted -> Unit
            phone.output in before -> lower()
            else -> silence()
        }
    }

    fun release() {
        holding = false
        giveBack()
    }

    /**
     * Gives the output in use its volume back, unless someone has set it in the meantime. Android may refuse without
     * a word, when the app is in the background. Then it stays on the list for the next time.
     */
    fun giveBack() {
        if (holding || !owes) return
        val out = phone.output ?: return
        val was = before[out]
        if (was == null || phone.volume > MARK) {
            before.remove(out)
            if (muted) phone.mute(false)
            muted = muted && phone.muted
        } else {
            val volume = if (was.volume == UNKNOWN) MARK else was.volume
            phone.set(volume)
            if (phone.volume == volume) {
                before.remove(out)
                if (was.muted) phone.mute(true)
                muted = false
            }
        }
        save()
    }

    private fun lower() {
        muted = true
        save() // first: after this, nobody else knows what the volume was
        phone.set(MARK)
        phone.mute(true)
    }

    /** Leaves the volume as it is. For an output that is only passing through: it would have to be given back, too. */
    private fun silence() {
        if (phone.muted) return
        muted = true
        save()
        phone.mute(true)
    }

    private fun save() {
        val outputs = JSONObject()
        for ((out, was) in before) outputs.put(out, JSONObject().put("volume", was.volume).put("muted", was.muted))
        val now = JSONObject().put("muted", muted).put("before", outputs).toString()
        if (now != memory) remember(now)
        memory = now
    }

    private companion object {
        const val MARK = 1

        /** It was muted, and Android has not told yet what lies behind that. */
        const val UNKNOWN = -1

        /** How many steps most phones have. */
        const val STEPS = 15
    }
}

/** The real thing. Main thread only. */
class AndroidPhone(private val context: Context) : PhoneVolume.Phone {
    private val audio = context.getSystemService(AudioManager::class.java)
    private val main = Handler(Looper.getMainLooper())

    override val volume: Int get() = audio.getStreamVolume(AudioManager.STREAM_MUSIC)
    override val max: Int get() = audio.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
    override val muted: Boolean get() = audio.isStreamMute(AudioManager.STREAM_MUSIC)
    override val inCall: Boolean get() = audio.mode != AudioManager.MODE_NORMAL

    override val output: String?
        get() {
            val exact = if (Build.VERSION.SDK_INT >= 33) audio.getAudioDevicesForAttributes(MUSIC).firstOrNull()?.type else null
            if (exact != null) return exact.toString()
            if (inCall) return null
            val all = audio.getDevices(AudioManager.GET_DEVICES_OUTPUTS).map { it.type }
            return (HEADPHONES.firstOrNull { it in all } ?: AudioDeviceInfo.TYPE_BUILTIN_SPEAKER).toString()
        }

    override fun set(volume: Int) = audio.setStreamVolume(AudioManager.STREAM_MUSIC, volume, 0)

    override fun mute(on: Boolean) = audio.adjustStreamVolume(AudioManager.STREAM_MUSIC, if (on) AudioManager.ADJUST_MUTE else AudioManager.ADJUST_UNMUTE, 0)

    /** Tells [volume] about every change. Returns a function that stops it. */
    fun watch(volume: PhoneVolume): () -> Unit {
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                if (intent.getIntExtra(STREAM, -1) != AudioManager.STREAM_MUSIC) return
                if (intent.action == CHANGED) volume.changed(intent.getIntExtra(VALUE, -1), intent.getIntExtra(PREVIOUS, -1)) else volume.check()
            }
        }
        val both = IntentFilter(CHANGED).apply { addAction(MUTED) }
        ContextCompat.registerReceiver(context, receiver, both, ContextCompat.RECEIVER_NOT_EXPORTED)
        return { context.unregisterReceiver(receiver) }
    }

    /** Calls [action] a moment after headphones were connected or taken off, or after a call: when the other volume is in use. */
    fun onOutputChange(action: () -> Unit) {
        val later = Runnable(action)
        fun soon() {
            main.removeCallbacks(later)
            main.postDelayed(later, SETTLE_MS)
        }
        audio.registerAudioDeviceCallback(object : AudioDeviceCallback() {
            override fun onAudioDevicesAdded(added: Array<out AudioDeviceInfo>?) = soon()
            override fun onAudioDevicesRemoved(removed: Array<out AudioDeviceInfo>?) = soon()
        }, main)
        audio.addOnModeChangedListener(context.mainExecutor) { soon() }
    }

    private companion object {
        const val SETTLE_MS = 1000L

        // Not in the public API, but sent since the first version of Android and used by countless apps.
        const val CHANGED = "android.media.VOLUME_CHANGED_ACTION"
        const val MUTED = "android.media.STREAM_MUTE_CHANGED_ACTION"
        const val STREAM = "android.media.EXTRA_VOLUME_STREAM_TYPE"
        const val VALUE = "android.media.EXTRA_VOLUME_STREAM_VALUE"
        const val PREVIOUS = "android.media.EXTRA_PREV_VOLUME_STREAM_VALUE"

        val MUSIC: AudioAttributes = AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA).build()
        val HEADPHONES = listOf(
            AudioDeviceInfo.TYPE_BLUETOOTH_A2DP, AudioDeviceInfo.TYPE_BLE_HEADSET, AudioDeviceInfo.TYPE_BLE_SPEAKER, AudioDeviceInfo.TYPE_USB_HEADSET,
            AudioDeviceInfo.TYPE_WIRED_HEADSET, AudioDeviceInfo.TYPE_WIRED_HEADPHONES
        )
    }
}

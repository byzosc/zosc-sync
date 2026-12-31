package com.zosc.oscsync

import android.content.Context
import androidx.annotation.StringRes
import com.zosc.oscsync.hub.HubState
import com.zosc.oscsync.hub.HubState.Reason
import com.zosc.oscsync.session.CastSession
import com.zosc.oscsync.session.Failure

/** A sentence for the person using the app. It is put into words when it is shown, in the language set then. */
data class Words(@StringRes val id: Int, val args: List<String>, /** Goes on a line of its own. */ val next: Words?) {
    constructor(@StringRes id: Int, vararg args: String) : this(id, args.toList(), null)

    operator fun plus(more: Words) = copy(next = more)

    /** Which sentence it is, whatever the numbers and names in it are. */
    val sentence: List<Any> get() = (if (id == R.string.verbatim) listOf(id, args) else listOf(id)) + next?.sentence.orEmpty()

    fun text(context: Context): String = context.getString(id, *args.toTypedArray()) + (next?.let { "\n" + it.text(context) } ?: "")
}

/** Something went wrong or ended: what happened, what to do about it, and the button that does it. */
data class Notice(val title: Words, val body: Words, val action: Action) {
    enum class Action(@StringRes val label: Int) {
        RETRY(R.string.try_again),
        PLAY_AGAIN(R.string.play_again),
        TAKE_BACK(R.string.take_back),
        SETTINGS(R.string.open_settings),
        WIFI(R.string.turn_on_wifi);

        /** Whether the button plays to the same target again. */
        val plays: Boolean get() = this == RETRY || this == PLAY_AGAIN || this == TAKE_BACK
    }

    constructor(@StringRes title: Int, @StringRes body: Int, action: Action) : this(Words(title), Words(body), action)

    companion object {
        /** Null when there is nothing to tell, because the person stopped it. [hub]: the last thing a host said before the end. */
        fun of(target: Target, end: CastSession.End, hub: HubState? = null): Notice? = when (end) {
            CastSession.End.Stopped -> null
            CastSession.End.PermissionInterrupted ->
                Notice(Words(R.string.gone_for_long, target.name), Words(R.string.host_not_allowed_do), Action.RETRY)
            is CastSession.End.Bye -> hub?.takeIf { end.reason == Reason.FAILED }?.let(HostTrouble::of)?.let { Notice(it.title, it.over, Action.RETRY) } ?: of(target, end.reason, end.message)
            is CastSession.End.Taken -> when {
                end.by.isNotEmpty() -> of(target, Reason.REPLACED, end.by)
                target.kind == Target.Kind.HOST -> Notice(Words(R.string.host_plays_itself, target.name), Words(R.string.host_replaced_do, target.name), Action.TAKE_BACK)
                else -> Notice(Words(R.string.speaker_taken, target.name), Words(R.string.speaker_taken_do), Action.TAKE_BACK)
            }
            is CastSession.End.Failed -> of(target, end.failure, end.hadPlayed)
        }

        fun of(target: Target, failure: Failure, hadPlayed: Boolean = false): Notice {
            val host = target.kind == Target.Kind.HOST
            val (title, body) = when {
                failure == Failure.REJECTED ->
                    if (host) R.string.host_rejected to R.string.host_rejected_do else R.string.speaker_rejected to R.string.speaker_rejected_do
                hadPlayed -> R.string.gone_for_long to R.string.gone_for_long_do
                host && failure == Failure.NOT_RUNNING -> R.string.host_not_running to R.string.host_not_running_do
                host -> R.string.host_unreachable to R.string.host_unreachable_do
                failure == Failure.DROPPED || failure == Failure.HUNG_UP -> R.string.speaker_broke_off to R.string.speaker_broke_off_do
                else -> R.string.speaker_unreachable to R.string.speaker_unreachable_do
            }
            return Notice(Words(title, target.name), Words(body), Action.RETRY)
        }

        /** The host said goodbye. [message] is in the host's language, so it is only used where it is a name. */
        fun of(host: Target, reason: Reason, message: String): Notice = when (reason) {
            Reason.REPLACED -> Notice(
                if (message.isBlank()) Words(R.string.host_replaced_by_someone) else Words(R.string.host_replaced, host.name, message),
                Words(R.string.host_replaced_do, host.name), Action.TAKE_BACK
            )
            Reason.TURNED_OFF -> Notice(Words(R.string.host_turned_off, host.name), Words(R.string.host_turned_off_do), Action.PLAY_AGAIN)
            Reason.NOT_ALLOWED -> Notice(Words(R.string.host_not_allowed, host.name), Words(R.string.host_not_allowed_do), Action.RETRY)
            Reason.NOBODY_CLICKED -> Notice(Words(R.string.host_nobody_clicked), Words(R.string.host_nobody_clicked_do), Action.RETRY)
            Reason.ASKED_TOO_OFTEN -> Notice(Words(R.string.host_asked_too_often, host.name), Words(R.string.host_asked_too_often_do), Action.RETRY)
            Reason.NO_NEW_DEVICES -> Notice(Words(R.string.host_no_new_devices, host.name), Words(R.string.host_no_new_devices_do), Action.RETRY)
            Reason.FAILED -> Notice(Words(R.string.host_failed, host.name), Words(R.string.host_failed_do), Action.RETRY)
            Reason.OUTPUTS_CHANGED -> Notice(R.string.outputs_changed, R.string.outputs_changed_do, Action.RETRY)
            Reason.TOO_OLD -> Notice(Words(R.string.host_too_new), Words(R.string.host_too_new_do), Action.RETRY)
        }
    }
}

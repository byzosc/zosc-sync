package com.zosc.oscsync

import android.annotation.SuppressLint
import android.app.PendingIntent
import android.app.StatusBarManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.drawable.Icon
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import kotlinx.coroutines.Job
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch

/** A button in Quick Settings that plays to the last target, or stops. Android's dialog for sharing still comes up. */
class CastTile : TileService() {
    private var watching: Job? = null

    /** From here on someone can see the button. */
    override fun onStartListening() {
        Cast.init(this)
        watching?.cancel()
        watching = MainScope().launch { combine(Cast.running, Cast.ui.map { it.target?.name }.distinctUntilChanged(), ::Pair).collect { (on, name) -> show(on, name) } }
    }

    override fun onStopListening() {
        watching?.cancel()
        watching = null
    }

    private fun show(on: Boolean, name: String?) {
        val tile = qsTile ?: return
        tile.state = if (on) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        tile.subtitle = name
        tile.updateTile()
    }

    override fun onClick() {
        Cast.init(this)
        if (Cast.isRunning) return CastService.stop(this)
        val open = Intent(this, MainActivity::class.java).setAction(MainActivity.PLAY_LAST).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        if (Build.VERSION.SDK_INT >= 34) {
            startActivityAndCollapse(PendingIntent.getActivity(this, 2, open, PendingIntent.FLAG_IMMUTABLE))
        } else {
            @SuppressLint("StartActivityAndCollapseDeprecated") @Suppress("DEPRECATION")
            startActivityAndCollapse(open)
        }
    }

    companion object {
        /** Shows Android's question whether to add the button. */
        fun offer(context: Context) {
            if (Build.VERSION.SDK_INT < 33) return
            context.getSystemService(StatusBarManager::class.java).requestAddTileService(
                ComponentName(context, CastTile::class.java), context.getString(R.string.app_name), Icon.createWithResource(context, R.drawable.osc_stat), context.mainExecutor
            ) {}
        }
    }
}

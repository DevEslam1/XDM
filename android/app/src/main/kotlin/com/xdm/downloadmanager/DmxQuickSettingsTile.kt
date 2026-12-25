package com.xdm.downloadmanager

import android.app.PendingIntent
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import androidx.annotation.RequiresApi
import com.xdm.downloadmanager.widget.WidgetDataRepository
import com.xdm.downloadmanager.widget.WidgetFormatters

/**
 * Android Quick Settings Tile for 1-tap Pause All / Resume All control and live
 * active download status directly from the notification shade.
 */
@RequiresApi(Build.VERSION_CODES.N)
class DmxQuickSettingsTile : TileService() {

    override fun onStartListening() {
        super.onStartListening()
        refreshTile()
    }

    override fun onClick() {
        super.onClick()
        val dashboard = WidgetDataRepository.load(this)
        val activeCount = dashboard?.totalActiveCount ?: 0
        val pausedCount = dashboard?.tasks?.count { it.status.equals("paused", ignoreCase = true) } ?: 0

        val deepLink = when {
            activeCount > 0 -> "dmx://pause_all"
            pausedCount > 0 -> "dmx://resume_all"
            else -> "dmx://paste_download"
        }

        val intent = Intent(Intent.ACTION_VIEW, Uri.parse(deepLink), this, MainActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            val pi = PendingIntent.getActivity(
                this,
                4041,
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            startActivityAndCollapse(pi)
        } else {
            @Suppress("DEPRECATION")
            startActivityAndCollapse(intent)
        }
        refreshTile()
    }

    private fun refreshTile() {
        val tile = qsTile ?: return
        val dashboard = WidgetDataRepository.load(this)
        val activeCount = dashboard?.totalActiveCount ?: 0
        val speedBps = dashboard?.totalSpeedBytesPerSec ?: 0L

        tile.label = "XDM"
        if (activeCount > 0) {
            tile.state = Tile.STATE_ACTIVE
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val speedText = if (speedBps > 0L) {
                    " · ${WidgetFormatters.formatSpeed(speedBps)}"
                } else {
                    ""
                }
                tile.subtitle = "$activeCount active$speedText"
            }
        } else {
            tile.state = Tile.STATE_INACTIVE
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val pausedCount = dashboard?.tasks?.count {
                    it.status.equals("paused", ignoreCase = true)
                } ?: 0
                tile.subtitle = if (pausedCount > 0) "$pausedCount paused" else "Paste & Download"
            }
        }
        tile.updateTile()
    }
}

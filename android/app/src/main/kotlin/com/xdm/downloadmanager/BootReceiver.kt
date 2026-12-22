package com.xdm.downloadmanager

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log
import com.xdm.downloadmanager.widget.WidgetUpdateWorker

/// Receives system boot and package update broadcasts to restore background workers and widget state.
class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        val action = intent?.action ?: return
        if (Intent.ACTION_BOOT_COMPLETED == action ||
            Intent.ACTION_MY_PACKAGE_REPLACED == action ||
            "android.intent.action.QUICKBOOT_POWERON" == action) {
            Log.i("DMX_BootReceiver", "Boot completed broadcast received ($action). Checking autoStartOnBoot preference.")
            try {
                val prefs = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
                val autoStartEnabled = prefs.getBoolean(
                    "flutter.autoStartOnBoot",
                    prefs.getBoolean("flutter.autoStart", false)
                )
                // Android 12+/15 restricts launching dataSync foreground services directly
                // from BOOT_COMPLETED; defer resumption through WorkManager scheduling.
                WidgetUpdateWorker.schedule(context, activeDownloads = autoStartEnabled)
                Log.i("DMX_BootReceiver", "Scheduled background worker sync (autoStartEnabled=$autoStartEnabled).")
            } catch (e: Exception) {
                Log.e("DMX_BootReceiver", "Error handling boot broadcast", e)
            }
        }
    }
}

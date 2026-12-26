package com.xdm.downloadmanager

import android.app.ActivityManager
import android.content.BroadcastReceiver
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import androidx.core.content.ContextCompat
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.content.pm.PackageInfo
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.StatFs
import android.provider.MediaStore
import android.provider.Settings
import android.util.Log
import android.view.WindowManager
import java.io.File
import java.util.concurrent.Executors
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.android.FlutterActivityLaunchConfigs
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import com.xdm.downloadmanager.widget.WidgetDataRepository

class MainActivity : FlutterActivity() {
    private val WIDGET_BRIDGE_CHANNEL = "com.dmx.app/widget_bridge"
    private val MEDIA_CHANNEL = "com.dmx.app/media"
    private val YOUTUBE_CHANNEL = "com.xdm.downloadmanager/youtube_extractor"
    private val SAF_CHANNEL = "com.xdm.downloadmanager/saf"
    private val WAKE_LOCK_CHANNEL = "com.dmx.app/wakelock"
    private val backgroundExecutor = Executors.newSingleThreadExecutor { r -> Thread(r, "xdm-bg").apply { isDaemon = true } }
    private var wakeLock: PowerManager.WakeLock? = null

    private var widgetBridgeChannel: MethodChannel? = null
    private var powerChannel: MethodChannel? = null
    private var thermalChannel: MethodChannel? = null
    private var thermalListener: Any? = null
    private val pendingDeepLinks = ArrayDeque<String>()
    private var isForwardingDeepLink = false
    private var isScreenReceiverRegistered = false
    private var forwardAttempts = 0
    private val mainHandler = Handler(Looper.getMainLooper())

    private val screenReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            val isScreenOn = intent?.action == Intent.ACTION_SCREEN_ON
            mainHandler.post {
                powerChannel?.invokeMethod("screenStateChanged", isScreenOn)
            }
        }
    }

    override fun onDestroy() {
        // Release all resources to prevent leaks
        backgroundExecutor.shutdownNow()
        wakeLock?.let { if (it.isHeld) it.release() }
        wakeLock = null
        if (isScreenReceiverRegistered) {
            try {
                unregisterReceiver(screenReceiver)
            } catch (_: Exception) {} finally {
                isScreenReceiverRegistered = false
            }
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            (thermalListener as? PowerManager.OnThermalStatusChangedListener)?.let { listener ->
                try {
                    val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager
                    pm?.removeThermalStatusListener(listener)
                } catch (_: Exception) {}
            }
        }
        thermalListener = null
        thermalChannel?.setMethodCallHandler(null)
        thermalChannel = null
        powerChannel?.setMethodCallHandler(null)
        powerChannel = null
        widgetBridgeChannel?.setMethodCallHandler(null)
        widgetBridgeChannel = null
        super.onDestroy()
    }

    override fun getBackgroundMode(): FlutterActivityLaunchConfigs.BackgroundMode {
        return FlutterActivityLaunchConfigs.BackgroundMode.transparent
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        val action = intent?.action
        if (Intent.ACTION_SEND != action && Intent.ACTION_SEND_MULTIPLE != action) {
            // Normal launch — show splash/launch theme
            setTheme(R.style.LaunchTheme)
        }
        // For share intents, the manifest already sets TranslucentShareTheme
        // so no splash/white flash is shown.
        super.onCreate(savedInstanceState)
        // Let Android/LTPO adapt refresh rate naturally (high during scroll/animation,
        // low on static screens) to avoid unnecessary display/GPU power draw & heat.
        window?.addFlags(WindowManager.LayoutParams.FLAG_HARDWARE_ACCELERATED)
        // Smart launcher widget deep link (cold start)
        handleDeepLink(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleDeepLink(intent)
    }

    private fun handleDeepLink(intent: Intent?) {
        val uri = intent?.data ?: return
        val url = uri.toString()
        val scheme = uri.scheme?.lowercase() ?: ""

        val isDmx = url.startsWith("dmx://")
        val isMagnet = url.startsWith("magnet:") || scheme == "magnet"
        val isTorrentMime = intent.type?.contains("bittorrent", ignoreCase = true) == true
        val isTorrentExt = url.endsWith(".torrent", ignoreCase = true)
        val isTorrent = isTorrentExt ||
                        ((scheme == "file" || scheme == "content") && (isTorrentExt || isTorrentMime))

        // VALIDATION: Accept dmx://, magnet:, and torrent file schemes
        if (!isDmx && !isMagnet && !isTorrent) {
            Log.w("DMX", "Rejected deep link with invalid scheme: ${uri.scheme}")
            return
        }

        // VALIDATION: Reject excessively long URLs (>16384 chars for complex magnet links)
        if (url.length > 16384) {
            Log.w("DMX", "Rejected deep link: URL too long (${url.length} chars)")
            return
        }

        // VALIDATION: Reject URLs with null bytes
        if (url.contains('\u0000')) {
            Log.w("DMX", "Rejected deep link: contains null bytes")
            return
        }

        pendingDeepLinks.addLast(url)
        if (widgetBridgeChannel != null && !isForwardingDeepLink) {
            forwardNextDeepLink()
        }
    }

    private fun forwardNextDeepLink() {
        val channel = widgetBridgeChannel ?: return
        val url = pendingDeepLinks.firstOrNull() ?: run {
            isForwardingDeepLink = false
            return
        }
        isForwardingDeepLink = true
        channel.invokeMethod("onOpenUrl", url, object : MethodChannel.Result {
            override fun success(result: Any?) {
                if (pendingDeepLinks.firstOrNull() == url) {
                    pendingDeepLinks.removeFirst()
                }
                forwardAttempts = 0
                isForwardingDeepLink = false
                if (pendingDeepLinks.isNotEmpty()) {
                    forwardNextDeepLink()
                }
            }

            override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
                // Flutter side has not registered its handler yet — retry shortly.
                if (forwardAttempts < 20) {
                    forwardAttempts++
                    mainHandler.postDelayed({ forwardNextDeepLink() }, 250)
                } else {
                    if (pendingDeepLinks.firstOrNull() == url) {
                        pendingDeepLinks.removeFirst()
                    }
                    forwardAttempts = 0
                    isForwardingDeepLink = false
                    if (pendingDeepLinks.isNotEmpty()) {
                        forwardNextDeepLink()
                    }
                }
            }

            override fun notImplemented() {
                if (pendingDeepLinks.firstOrNull() == url) {
                    pendingDeepLinks.removeFirst()
                }
                forwardAttempts = 0
                isForwardingDeepLink = false
                if (pendingDeepLinks.isNotEmpty()) {
                    forwardNextDeepLink()
                }
            }
        })
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.dmx.app/device").setMethodCallHandler { call, result ->
            if (call.method == "getTotalMemoryBytes") {
                try {
                    val am = getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
                    if (am != null) {
                        val mi = ActivityManager.MemoryInfo()
                        am.getMemoryInfo(mi)
                        result.success(mi.totalMem)
                    } else {
                        result.success(null)
                    }
                } catch (e: Exception) {
                    result.error("memory_error", e.message, null)
                }
            } else {
                result.notImplemented()
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.dmx.app/monotonic_clock").setMethodCallHandler { call, result ->
            if (call.method == "elapsedRealtime") {
                result.success(android.os.SystemClock.elapsedRealtime())
            } else {
                result.notImplemented()
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, YOUTUBE_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "getStreams" -> {
                    val url = call.argument<String>("url")
                    val cookies = call.argument<String>("cookies")
                    if (url.isNullOrBlank()) {
                        result.error("invalid_url", "A media URL is required.", null)
                        return@setMethodCallHandler
                    }
                    backgroundExecutor.execute {
                        try {
                            val streams = YoutubeExtractor.getStreams(url, cookies)
                            runOnUiThread { result.success(streams) }
                        } catch (error: Exception) {
                            runOnUiThread { result.error("extractor_failed", error.message, null) }
                        }
                    }
                }
                "getPlaylistDetails" -> {
                    val url = call.argument<String>("url")
                    val pageToken = call.argument<String>("pageToken")
                    if (url.isNullOrBlank()) {
                        result.error("invalid_url", "A playlist URL is required.", null)
                        return@setMethodCallHandler
                    }
                    backgroundExecutor.execute {
                        try {
                            val details = YoutubeExtractor.getPlaylistDetails(url, pageToken)
                            runOnUiThread { result.success(details) }
                        } catch (error: Exception) {
                            runOnUiThread { result.error("playlist_failed", error.message, null) }
                        }
                    }
                }
                "search" -> {
                    val query = call.argument<String>("query")
                    if (query.isNullOrBlank()) {
                        result.success(emptyList<Map<String, Any>>())
                        return@setMethodCallHandler
                    }
                    backgroundExecutor.execute {
                        try {
                            val items = YoutubeExtractor.search(query)
                            runOnUiThread { result.success(items) }
                        } catch (error: Exception) {
                            runOnUiThread { result.error("search_failed", error.message, null) }
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, MEDIA_CHANNEL).setMethodCallHandler { call, result ->
            if (call.method == "scanMedia") {
                val path = call.argument<String>("path")
                if (path != null) {
                    MediaScannerConnection.scanFile(this, arrayOf(path), null) { _, _ -> }
                    result.success(true)
                } else {
                    result.error("INVALID_PATH", "Path cannot be null", null)
                }
            } else if (call.method == "insertDownload") {
                val fileName = call.argument<String>("fileName")
                val mimeType = call.argument<String>("mimeType")
                val sourcePath = call.argument<String>("sourcePath")
                if (fileName.isNullOrBlank() || mimeType.isNullOrBlank() || sourcePath.isNullOrBlank()) {
                    result.error("INVALID_ARGS", "fileName, mimeType, and sourcePath are required", null)
                    return@setMethodCallHandler
                }
                // Validate fileName doesn't contain path separators or traversal
                if (fileName.contains("/") || fileName.contains("\\") || fileName.contains("..")) {
                    result.error("INVALID_ARGS", "fileName contains invalid characters", null)
                    return@setMethodCallHandler
                }
                if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
                    // SDK 29: copy to public Downloads directly
                    backgroundExecutor.execute {
                        try {
                            val publicDir = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
                            val xdmDir = File(publicDir, "XDM")
                            if (!xdmDir.exists()) xdmDir.mkdirs()
                            val destFile = File(xdmDir, fileName)
                            // Actually copy the file from source to destination
                            val sourceFile = File(sourcePath)
                            if (sourceFile.exists()) {
                                sourceFile.copyTo(destFile, overwrite = true)
                            }
                            // Trigger media scan on the copied file
                            MediaScannerConnection.scanFile(context, arrayOf(destFile.path), arrayOf(mimeType), null)
                            runOnUiThread { result.success(destFile.path) }
                        } catch (e: Exception) {
                            Log.e("MainActivity", "SDK29 fallback failed", e)
                            runOnUiThread { result.success(null) }
                        }
                    }
                    return@setMethodCallHandler
                }
                backgroundExecutor.execute {
                    val resolver = contentResolver
                    var pendingUri: Uri? = null
                    try {
                        val sourceFile = File(sourcePath).canonicalFile
                        if (!sourceFile.exists() || !sourceFile.isFile) {
                            Log.w("MainActivity", "insertDownload skipped: sourceFile does not exist at $sourcePath")
                            runOnUiThread { result.success(null) }
                            return@execute
                        }
                        val values = ContentValues().apply {
                            put(MediaStore.Downloads.DISPLAY_NAME, fileName)
                            put(MediaStore.Downloads.MIME_TYPE, mimeType)
                            put(MediaStore.Downloads.RELATIVE_PATH, "${Environment.DIRECTORY_DOWNLOADS}/XDM")
                            put(MediaStore.Downloads.IS_PENDING, 1)
                        }
                        val collection = MediaStore.Downloads.EXTERNAL_CONTENT_URI
                        val uri = resolver.insert(collection, values)
                        if (uri == null) {
                            runOnUiThread { result.success(null) }
                            return@execute
                        }
                        pendingUri = uri
                        resolver.openOutputStream(uri)?.use { output ->
                            sourceFile.inputStream().use { input ->
                                input.copyTo(output)
                            }
                        } ?: throw java.io.IOException("Failed to open output stream for $uri")
                        values.clear()
                        values.put(MediaStore.Downloads.IS_PENDING, 0)
                        resolver.update(uri, values, null, null)
                        pendingUri = null
                        // After successful copy to MediaStore, do NOT delete source file if it resides in app save path.
                        runOnUiThread { result.success(uri.toString()) }
                    } catch (e: Exception) {
                        pendingUri?.let {
                            try { resolver.delete(it, null, null) } catch (_: Exception) {}
                        }
                        Log.e("MainActivity", "insertDownload failed", e)
                        runOnUiThread { result.success(null) }
                    }
                }
            } else {
                result.notImplemented()
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SAF_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "getPublicDownloadsDirectory" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                        if (Environment.isExternalStorageManager()) {
                            val downloads = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
                            result.success(downloads.absolutePath)
                        } else {
                            result.success(null)
                        }
                    } else {
                        val downloads = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
                        result.success(downloads.absolutePath)
                    }
                }
                "canManageExternalStorage" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                        result.success(Environment.isExternalStorageManager())
                    } else {
                        result.success(true)
                    }
                }
                "requestManageExternalStorage" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                        try {
                            val intent = Intent(android.provider.Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION).apply {
                                data = android.net.Uri.parse("package:$packageName")
                            }
                            startActivity(intent)
                            result.success(true)
                        } catch (e: Exception) {
                            try {
                                val intent = Intent(android.provider.Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION)
                                startActivity(intent)
                                result.success(true)
                            } catch (e2: Exception) {
                                result.success(false)
                            }
                        }
                    } else {
                        result.success(false)
                    }
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, WIDGET_BRIDGE_CHANNEL).apply {
            widgetBridgeChannel = this
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "pushDashboard" -> {
                        val json = call.arguments as? String
                        if (json == null) {
                            result.error("INVALID_ARGS", "json is required", null)
                            return@setMethodCallHandler
                        }
                        WidgetDataRepository.save(this@MainActivity, json)
                        result.success(true)
                    }
                    "getFreeDiskSpace" -> {
                        val path = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R &&
                            !Environment.isExternalStorageManager()
                        ) {
                            filesDir.absolutePath
                        } else {
                            Environment.getExternalStoragePublicDirectory(
                                Environment.DIRECTORY_DOWNLOADS
                            ).absolutePath
                        }
                        try {
                            result.success(StatFs(path).availableBytes)
                        } catch (e: Exception) {
                            result.error("STAT_FAILED", e.message, null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, WAKE_LOCK_CHANNEL).setMethodCallHandler { call, result ->
            val powerManager = getSystemService(Context.POWER_SERVICE) as PowerManager
            when (call.method) {
                "acquire" -> {
                    // Renew in place without releasing first to avoid an unprotected wake gap
                    val lock = wakeLock ?: powerManager.newWakeLock(
                        PowerManager.PARTIAL_WAKE_LOCK,
                        "dmx:download_wakelock"
                    ).apply {
                        setReferenceCounted(false)
                    }.also { wakeLock = it }
                    lock.acquire(45 * 60 * 1000L)
                    result.success(true)
                }
                "release" -> {
                    wakeLock?.let {
                        if (it.isHeld) it.release()
                    }
                    wakeLock = null
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
        val tChan = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.dmx.app/thermal")
        thermalChannel = tChan
        val mapThermalStatus: (Int) -> String = { rawStatus ->
            when (rawStatus) {
                PowerManager.THERMAL_STATUS_MODERATE -> "moderate"
                PowerManager.THERMAL_STATUS_SEVERE -> "severe"
                PowerManager.THERMAL_STATUS_CRITICAL,
                PowerManager.THERMAL_STATUS_EMERGENCY,
                PowerManager.THERMAL_STATUS_SHUTDOWN -> "critical"
                PowerManager.THERMAL_STATUS_LIGHT -> "fair"
                else -> "none"
            }
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && thermalListener == null) {
            try {
                val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager
                val listener = PowerManager.OnThermalStatusChangedListener { status ->
                    val mapped = mapThermalStatus(status)
                    mainHandler.post {
                        thermalChannel?.invokeMethod("onThermalStatusChanged", mapped)
                    }
                }
                pm?.addThermalStatusListener(listener)
                thermalListener = listener
            } catch (_: Exception) {}
        }
        tChan.setMethodCallHandler { call, result ->
            when (call.method) {
                "getThermalStatus" -> {
                    val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
                    val status = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                        mapThermalStatus(pm.currentThermalStatus)
                    } else "none"
                    result.success(status)
                }
                "getBatteryTemperatureC" -> {
                    try {
                        val batteryIntent = registerReceiver(
                            null,
                            IntentFilter(Intent.ACTION_BATTERY_CHANGED)
                        )
                        val rawTemp = batteryIntent?.getIntExtra(
                            android.os.BatteryManager.EXTRA_TEMPERATURE,
                            Int.MIN_VALUE
                        ) ?: Int.MIN_VALUE
                        if (rawTemp != Int.MIN_VALUE && rawTemp > 0) {
                            result.success(rawTemp / 10.0)
                        } else {
                            result.success(null)
                        }
                    } catch (_: Exception) {
                        result.success(null)
                    }
                }
                else -> result.notImplemented()
            }
        }
        val pChan = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.dmx.app/power")
        powerChannel = pChan
        if (!isScreenReceiverRegistered) {
            try {
                val filter = IntentFilter().apply {
                    addAction(Intent.ACTION_SCREEN_ON)
                    addAction(Intent.ACTION_SCREEN_OFF)
                }
                ContextCompat.registerReceiver(
                    this,
                    screenReceiver,
                    filter,
                    ContextCompat.RECEIVER_NOT_EXPORTED
                )
                isScreenReceiverRegistered = true
            } catch (_: Exception) {}
        }

        pChan.setMethodCallHandler { call, result ->
            when (call.method) {
                "requestIgnoreBatteryOptimizations" -> {
                    try {
                        val intent = Intent(
                            Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                            Uri.parse("package:$packageName")
                        )
                        startActivity(intent)
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("IGNORE_BATTERY_OPTIMIZATIONS_FAILED", e.message, null)
                    }
                }
                "isScreenOn" -> {
                    val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager
                    val isScreenOn = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.KITKAT_WATCH) {
                        pm?.isInteractive ?: true
                    } else {
                        @Suppress("DEPRECATION")
                        pm?.isScreenOn ?: true
                    }
                    result.success(isScreenOn)
                }
                "getDeviceOemInfo" -> {
                    result.success(
                        mapOf(
                            "manufacturer" to (Build.MANUFACTURER ?: ""),
                            "brand" to (Build.BRAND ?: ""),
                            "model" to (Build.MODEL ?: "")
                        )
                    )
                }
                "openOemAutoStartSettings" -> {
                    val opened = openOemBackgroundSettings()
                    result.success(opened)
                }
                else -> {
                    result.notImplemented()
                }
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.dmx.app/security").setMethodCallHandler { call, result ->
            if (call.method == "setSecureFlag") {
                val enabled = call.argument<Boolean>("enabled") ?: false
                runOnUiThread {
                    if (enabled) {
                        window?.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                    } else {
                        window?.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                    }
                    result.success(true)
                }
            } else if (call.method == "verifyApkSignature") {
                val path = call.argument<String>("path")
                if (path == null) {
                    result.error("INVALID_ARGS", "path is required", null)
                    return@setMethodCallHandler
                }
                try {
                    val packageInfo = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                        packageManager.getPackageArchiveInfo(path, PackageManager.GET_SIGNING_CERTIFICATES)
                    } else {
                        @Suppress("DEPRECATION")
                        packageManager.getPackageArchiveInfo(path, PackageManager.GET_SIGNATURES)
                    }
                    val signatures = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                        packageInfo?.signingInfo?.apkContentsSigners
                    } else {
                        @Suppress("DEPRECATION")
                        packageInfo?.signatures
                    }
                    if (signatures != null && signatures.isNotEmpty()) {
                        val certBytes = signatures[0].toByteArray()
                        val digest = java.security.MessageDigest.getInstance("SHA-256")
                        val hashBytes = digest.digest(certBytes)
                        val hexString = hashBytes.joinToString("") { "%02x".format(it) }
                        result.success(hexString)
                    } else {
                        result.error("NO_SIGNATURE", "Could not extract APK signatures", null)
                    }
                } catch (e: Exception) {
                    result.error("VERIFY_FAILED", e.message, null)
                }
            } else {
                result.notImplemented()
            }
        }
    }

    private fun openOemBackgroundSettings(): Boolean {
        val candidates = listOf(
            // ColorOS / Realme / Oppo / OnePlus
            android.content.ComponentName("com.coloros.safecenter", "com.coloros.safecenter.permission.startup.StartupAppListActivity"),
            android.content.ComponentName("com.oplus.safecenter", "com.oplus.safecenter.permission.startup.StartupAppListActivity"),
            android.content.ComponentName("com.oppo.safe", "com.oppo.safe.permission.startup.StartupAppListActivity"),
            // Xiaomi / MIUI / HyperOS
            android.content.ComponentName("com.miui.securitycenter", "com.miui.permcenter.autostart.AutoStartManagementActivity"),
            // Huawei / Honor
            android.content.ComponentName("com.huawei.systemmanager", "com.huawei.systemmanager.startupmgr.ui.StartupNormalAppListActivity"),
            // Vivo / iQOO
            android.content.ComponentName("com.iqoo.secure", "com.iqoo.secure.ui.phoneoptimize.AddWhiteListActivity"),
            // Samsung Device Care
            android.content.ComponentName("com.samsung.android.lool", "com.samsung.android.sm.battery.ui.BatteryActivity")
        )
        for (cn in candidates) {
            try {
                val intent = Intent().apply {
                    component = cn
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                if (packageManager.resolveActivity(intent, 0) != null) {
                    startActivity(intent)
                    return true
                }
            } catch (_: Exception) {}
        }
        return try {
            val fallback = Intent(
                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                Uri.parse("package:$packageName")
            ).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(fallback)
            true
        } catch (_: Exception) {
            false
        }
    }
}

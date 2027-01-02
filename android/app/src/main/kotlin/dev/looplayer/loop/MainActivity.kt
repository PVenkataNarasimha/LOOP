package dev.looplayer.loop

import android.Manifest
import android.app.ActivityManager
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.audiofx.Visualizer
import android.os.Handler
import android.os.Looper
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Build
import android.os.StatFs
import android.provider.Settings
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.File
import kotlin.math.hypot
import kotlin.math.ln
import kotlin.math.log10
import kotlin.math.pow

class MainActivity : AudioServiceActivity() {
    private var askingMic: MethodChannel.Result? = null

    // Runs every time the screen attaches, also when the engine was kept alive
    // for music. Only the application context is used, so nothing goes stale.
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val app = applicationContext
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "loop/updater")
            .setMethodCallHandler { call, result ->
                if (call.method != "install") {
                    result.notImplemented()
                } else {
                    try {
                        result.success(install(app, call.argument<String>("name") ?: ""))
                    } catch (e: Exception) {
                        result.error("install", e.message, null)
                    }
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "loop/power")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "wifiLock" -> {
                        PlaybackLocks.wifi(app, call.arguments == true)
                        result.success(null)
                    }
                    "device" -> result.success(device(app))
                    "storage" -> result.success(
                        mapOf("free" to StatFs(app.filesDir.absolutePath).availableBytes),
                    )
                    "network" -> result.success(network(app))
                    "frameRate" -> {
                        try {
                            frameRate(((call.arguments as? Number)?.toFloat()) ?: 0f)
                        } catch (e: Exception) {
                            // Some screens offer one rate only; keep it.
                        }
                        result.success(null)
                    }
                    "openUrl" -> result.success(openUrl(app, call.arguments as? String ?: ""))
                    "appSettings" -> {
                        app.startActivity(
                            Intent(
                                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                                Uri.parse("package:${app.packageName}"),
                            ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                        )
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "loop/visualizer/bands")
            .setStreamHandler(Spectrum)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "loop/visualizer")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "permission" -> askMic(result)
                    "start" -> try {
                        Spectrum.start(call.arguments as Int)
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("visualizer", e.message, null)
                    }
                    "stop" -> {
                        Spectrum.stop()
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    /** The visualizer reads LOOP's own output, which Android guards with this permission. */
    private fun askMic(result: MethodChannel.Result) {
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) ==
            PackageManager.PERMISSION_GRANTED
        ) {
            result.success(true)
            return
        }
        askingMic?.success(false)
        askingMic = result
        ActivityCompat.requestPermissions(this, arrayOf(Manifest.permission.RECORD_AUDIO), MIC)
    }

    override fun onRequestPermissionsResult(code: Int, names: Array<out String>, grants: IntArray) {
        super.onRequestPermissionsResult(code, names, grants)
        if (code != MIC) return
        askingMic?.success(grants.firstOrNull() == PackageManager.PERMISSION_GRANTED)
        askingMic = null
    }

    override fun onDestroy() {
        askingMic?.success(false)
        askingMic = null
        super.onDestroy()
    }

    private companion object {
        const val MIC = 4107
    }

    /**
     * Memory, processors, screen refresh rate and system details, used to
     * suggest a performance mode. A 120 Hz screen asks for twice the frames
     * of a 60 Hz one, so the same effects cost more on it.
     */
    private fun device(app: Context): Map<String, Any> {
        val am = app.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
        val info = ActivityManager.MemoryInfo().also { am.getMemoryInfo(it) }
        @Suppress("DEPRECATION")
        val rate = try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                display?.refreshRate
            } else {
                windowManager.defaultDisplay.refreshRate
            } ?: 60f
        } catch (e: Exception) {
            60f
        }
        return mapOf(
            "lowRam" to am.isLowRamDevice,
            "totalMb" to (info.totalMem shr 20).toInt(),
            "cores" to Runtime.getRuntime().availableProcessors(),
            "memoryClass" to am.memoryClass,
            "refreshRate" to rate.toDouble(),
            "sdk" to Build.VERSION.SDK_INT,
            "maker" to Build.MANUFACTURER,
            "model" to Build.MODEL,
            // The name people gave the phone, such as "Galaxy S23"; shown on the PC.
            "name" to (Settings.Global.getString(app.contentResolver, "device_name") ?: Build.MODEL),
        )
    }

    /**
     * Asks for [hz] frames a second (the closest mode at the same resolution),
     * or 0 for the system's choice. Lower modes use it on 90 and 120 Hz screens.
     */
    @Suppress("DEPRECATION")
    private fun frameRate(hz: Float) {
        val attrs = window.attributes
        val screen = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) display else windowManager.defaultDisplay
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M && screen != null) {
            val now = screen.mode
            attrs.preferredDisplayModeId = if (hz <= 0f) {
                0
            } else {
                screen.supportedModes
                    .filter { it.physicalWidth == now.physicalWidth && it.physicalHeight == now.physicalHeight }
                    .minByOrNull { kotlin.math.abs(it.refreshRate - hz) }
                    ?.modeId ?: 0
            }
        }
        attrs.preferredRefreshRate = if (hz <= 0f) 0f else hz
        window.attributes = attrs
    }

    /** Whether the phone is online, and on Wi-Fi or another unmetered network. */
    private fun network(app: Context): Map<String, Any> {
        val cm = app.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val caps = cm.getNetworkCapabilities(cm.activeNetwork)
        val online = caps?.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) == true
        return mapOf(
            "online" to online,
            "unmetered" to (online && !cm.isActiveNetworkMetered),
        )
    }

    /** Opens a web page in the browser; false when no app can. */
    private fun openUrl(app: Context, url: String): Boolean {
        if (!url.startsWith("https://")) return false
        return try {
            app.startActivity(
                Intent(Intent.ACTION_VIEW, Uri.parse(url)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
            true
        } catch (e: ActivityNotFoundException) {
            false
        }
    }

    private fun install(app: Context, name: String): String {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            !app.packageManager.canRequestPackageInstalls()
        ) {
            app.startActivity(
                Intent(
                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                    Uri.parse("package:${app.packageName}"),
                ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
            return "permission"
        }
        val file = File(File(app.cacheDir, "updates"), File(name).name)
        require(file.isFile) { "The update file is missing" }
        val uri = FileProvider.getUriForFile(app, "${app.packageName}.updates", file)
        app.startActivity(
            Intent(Intent.ACTION_VIEW)
                .setDataAndType(uri, "application/vnd.android.package-archive")
                .addFlags(
                    Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_GRANT_READ_URI_PERMISSION,
                ),
        )
        return "started"
    }
}

/**
 * Keeps Wi-Fi awake while a stream plays with the screen off, as ExoPlayer's
 * WAKE_MODE_NETWORK does. The CPU wake lock is held by audio_service while
 * playing. Lives outside the activity so it survives the screen closing.
 */
object PlaybackLocks {
    private var wifiLock: WifiManager.WifiLock? = null

    @Suppress("DEPRECATION")
    @Synchronized
    fun wifi(app: Context, hold: Boolean) {
        val lock = wifiLock ?: (app.getSystemService(Context.WIFI_SERVICE) as? WifiManager)
            ?.createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "LOOP:playback")
            ?.also {
                it.setReferenceCounted(false)
                wifiLock = it
            } ?: return
        if (hold && !lock.isHeld) lock.acquire()
        if (!hold && lock.isHeld) lock.release()
    }
}

/**
 * Turns Android's Visualizer FFT of LOOP's audio session into 32 bands from
 * 0 to 1, about 20 times a second. Runs only between start and stop.
 */
object Spectrum : EventChannel.StreamHandler {
    private const val BANDS = 32
    private var visualizer: Visualizer? = null
    private var sink: EventChannel.EventSink? = null
    private val main = Handler(Looper.getMainLooper())

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        sink = events
    }

    override fun onCancel(arguments: Any?) {
        sink = null
        stop()
    }

    @Synchronized
    fun start(session: Int) {
        stop()
        val v = Visualizer(session)
        v.captureSize = Visualizer.getCaptureSizeRange()[1].coerceAtMost(1024)
        v.setDataCaptureListener(
            object : Visualizer.OnDataCaptureListener {
                override fun onWaveFormDataCapture(v: Visualizer?, data: ByteArray?, rate: Int) {}
                override fun onFftDataCapture(v: Visualizer?, fft: ByteArray?, rate: Int) {
                    val out = bands(fft ?: return)
                    main.post { sink?.success(out) }
                }
            },
            (Visualizer.getMaxCaptureRate() / 2).coerceAtMost(20000),
            false,
            true,
        )
        v.enabled = true
        visualizer = v
    }

    @Synchronized
    fun stop() {
        visualizer?.let {
            it.enabled = false
            it.release()
        }
        visualizer = null
    }

    /** Bins grouped on a log scale, so low notes are not squeezed together. */
    private fun bands(fft: ByteArray): DoubleArray {
        val bins = fft.size / 2
        val out = DoubleArray(BANDS)
        val top = ln(bins.toDouble())
        for (b in 0 until BANDS) {
            val from = maxOf(1, Math.E.pow(top * b / BANDS).toInt())
            val to = maxOf(from + 1, Math.E.pow(top * (b + 1) / BANDS).toInt()).coerceAtMost(bins)
            var peak = 0.0
            for (i in from until to) {
                peak = maxOf(peak, hypot(fft[2 * i].toDouble(), fft[2 * i + 1].toDouble()))
            }
            // About 0 to 45 dB for full-scale music; shown as 0 to 1.
            out[b] = (20 * log10(peak + 1) / 45).coerceIn(0.0, 1.0)
        }
        return out
    }
}

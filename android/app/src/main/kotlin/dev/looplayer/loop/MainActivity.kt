package dev.looplayer.loop

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : AudioServiceActivity() {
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
                if (call.method == "wifiLock") {
                    PlaybackLocks.wifi(app, call.arguments == true)
                    result.success(null)
                } else {
                    result.notImplemented()
                }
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

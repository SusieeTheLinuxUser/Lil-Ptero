package dev.susiee.lilptero

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/// Bridges the one-off "exempt this app from battery optimization" request
/// the background server monitor needs — Android has no Dart-reachable API
/// for it, only this Settings intent, so a plugin would be overkill.
class MainActivity : FlutterActivity() {
    private val channel = "dev.susiee.lilptero/battery_optimization"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channel).setMethodCallHandler { call, result ->
            val powerManager = getSystemService(POWER_SERVICE) as PowerManager
            when (call.method) {
                "isIgnoringBatteryOptimizations" ->
                    result.success(powerManager.isIgnoringBatteryOptimizations(packageName))
                "requestIgnoreBatteryOptimizations" -> {
                    startActivity(
                        Intent(
                            Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                            Uri.parse("package:$packageName"),
                        )
                    )
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        // Which app installed us, so an F-Droid install asks F-Droid for updates and
        // never GitHub. Runtime, not a build flag: both channels ship the same APK.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.susiee.lilptero/install_info")
            .setMethodCallHandler { call, result ->
                if (call.method != "installer") return@setMethodCallHandler result.notImplemented()
                val installer = runCatching {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                        packageManager.getInstallSourceInfo(packageName).installingPackageName
                    } else {
                        @Suppress("DEPRECATION")
                        packageManager.getInstallerPackageName(packageName)
                    }
                }.getOrNull()
                result.success(installer)
            }
        // The background-service plugin holds a static wakelock from service
        // start until process death; ask it to be released again shortly
        // after each in-app start (cold starts are covered by
        // LilPteroApplication) so the phone can deep-sleep between polls, and
        // cancel the repeating release alarm when the watcher stops.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.susiee.lilptero/wake_lock")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "releasePluginLock" -> WakeLockGuard.scheduleReleases(this)
                    "cancelReleaseAlarm" -> WakeLockGuard.cancelReleaseAlarm(this)
                    else -> return@setMethodCallHandler result.notImplemented()
                }
                result.success(null)
            }
    }
}

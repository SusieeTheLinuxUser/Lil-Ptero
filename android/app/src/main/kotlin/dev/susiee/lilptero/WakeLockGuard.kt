package dev.susiee.lilptero

import android.os.Handler
import android.os.Looper
import id.flutter.flutter_background_service.BackgroundService

/// flutter_background_service takes a static partial wakelock when its
/// service engine starts ([BackgroundService.runService]) and again in its
/// boot receiver, and never releases it — while the watcher runs, the CPU
/// can never suspend and Doze never applies. The lock field is public, so
/// release it ourselves shortly after every start, letting the phone
/// deep-sleep between polls. A suspended CPU does not run the 30 s poll
/// timer (Dart's Android event-loop timers are not wakeup sources), so each
/// poll waits for the next wake event while the phone is suspended; deep
/// Doze defers polls further. The battery-optimization exemption lifts Doze
/// restrictions but does not by itself wake a suspended CPU. Whether to add
/// a wake-capable scheduler (e.g. a setAndAllowWhileIdle alarm) is a maintainer
/// decision — a repeating 30 s wakeup alarm would itself block deep sleep,
/// the thing this release restores. Verify actual poll timing on a device.
object WakeLockGuard {
    // Bounded, one-shot retries: a repeating timer would itself keep the
    // CPU awake and defeat the point. The plugin re-takes the lock only when
    // its engine (re)starts, which always happens within seconds of a
    // process start or a service start.
    private val releaseDelaysMs = longArrayOf(2000, 5000, 10000, 20000, 40000, 80000, 160000)

    private fun releaseNow() {
        val lock = BackgroundService.lockStatic ?: return
        try {
            // The boot receiver and the service can each have taken a
            // reference, so drain every count, not just one.
            while (lock.isHeld) lock.release()
        } catch (_: RuntimeException) {
            // Under-locked race with the plugin acquiring again; the delayed
            // retries cover it.
        }
    }

    /// Drops the plugin's wakelock now and again over the next few minutes.
    /// Called from [LilPteroApplication.onCreate] (every cold start: boot,
    /// watchdog respawn) and from the wake_lock method channel after each
    /// in-app service start, which may run before the plugin has taken the
    /// lock — hence the retries.
    fun scheduleReleases() {
        releaseNow()
        val handler = Handler(Looper.getMainLooper())
        for (delay in releaseDelaysMs) {
            handler.postDelayed({ releaseNow() }, delay)
        }
    }
}

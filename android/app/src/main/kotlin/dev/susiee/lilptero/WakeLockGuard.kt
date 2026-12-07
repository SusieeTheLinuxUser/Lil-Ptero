package dev.susiee.lilptero

import android.os.Handler
import android.os.Looper
import id.flutter.flutter_background_service.BackgroundService

/// flutter_background_service takes a static partial wakelock when its
/// service engine starts ([BackgroundService.runService]) and again in its
/// boot receiver, and never releases it — while the watcher runs, the CPU
/// can never suspend and Doze never applies. The lock field is public, so
/// release it ourselves shortly after every start, letting the phone
/// deep-sleep between polls. Polling still works: in ordinary screen-off
/// suspend the kernel timer wakes the CPU for each 30 s poll; in deep Doze
/// app timers defer to maintenance windows, an accepted tradeoff of this
/// opt-in watcher (the app also prompts for the battery-optimization
/// exemption, which restores prompt polling) — verify both on a device.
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

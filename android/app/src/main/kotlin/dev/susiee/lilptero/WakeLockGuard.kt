package dev.susiee.lilptero

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import id.flutter.flutter_background_service.BackgroundService
import id.flutter.flutter_background_service.Config

/// flutter_background_service takes a static partial wakelock when its
/// service engine starts ([BackgroundService.runService]) and again in its
/// boot receiver, and never releases it — while the watcher runs, the CPU
/// can never suspend and Doze never applies. The lock field is public, so
/// release it ourselves after every start, letting the phone deep-sleep
/// between polls. A suspended CPU does not run the 30 s poll timer (Dart's
/// Android event-loop timers are not wakeup sources), so each poll waits for
/// the next wake event while the phone is suspended; deep Doze defers polls
/// further. The battery-optimization exemption lifts Doze restrictions but
/// does not by itself wake a suspended CPU. Whether to add a wake-capable
/// scheduler (e.g. a setAndAllowWhileIdle alarm) is a maintainer decision —
/// a repeating 30 s wakeup alarm would itself block deep sleep, the thing
/// this release restores. Verify actual poll timing on a device.
object WakeLockGuard {
    // Bounded, one-shot retries after a known start trigger: startService()
    // can return before the plugin's engine has taken the lock, so release
    // again over the next few minutes.
    private val releaseDelaysMs = longArrayOf(2000, 5000, 10000, 20000, 40000, 80000, 160000)

    // The watchdog can also respawn the service in an already-running process
    // at any time (service killed, process alive), re-taking the lock outside
    // the window above. A repeating NON-wakeup alarm covers that at zero
    // wake cost: RTC alarms never wake a suspended CPU, they fire on the next
    // natural wake, and releaseNow() is a no-op when the lock isn't held.
    // It is armed only while the watcher is enabled (see scheduleReleases)
    // and canceled when the watcher stops, so no alarm delivery restarts the
    // process just to release a nonexistent lock.
    private const val respawnPollMs = 5 * 60 * 1000L

    fun releaseNow() {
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

    /// Drops the plugin's wakelock now and again over the next few minutes,
    /// plus on every later non-wakeup alarm while the watcher is enabled.
    /// Called from [LilPteroApplication.onCreate] (every cold start: boot,
    /// watchdog respawn) and from the wake_lock method channel after each
    /// in-app service start.
    fun scheduleReleases(context: Context) {
        releaseNow()
        val handler = Handler(Looper.getMainLooper())
        for (delay in releaseDelaysMs) {
            handler.postDelayed({ releaseNow() }, delay)
        }
        // The boot-start flag mirrors the saved opt-in (configure() keeps it
        // in sync), so this arms the alarm exactly while the watcher is on.
        if (Config(context).isAutoStartOnBoot()) {
            armReleaseAlarm(context)
        }
    }

    /// Cancels the repeating release alarm and drains any held plugin lock.
    /// Called through the wake_lock method channel when the watcher stops: a
    /// watchdog respawn after the retry window may have re-taken the lock, and
    /// the plugin never releases it itself, so it must be drained here too.
    /// The drain is a safe no-op when the lock is already released; alarm
    /// cancellation stays so disabled monitoring gets no recurring alarms.
    fun cancelReleaseAlarm(context: Context) {
        releaseNow()
        val alarmManager = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        alarmManager.cancel(releaseAlarmPendingIntent(context))
    }

    private fun armReleaseAlarm(context: Context) {
        val alarmManager = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        alarmManager.setRepeating(
            AlarmManager.RTC,
            System.currentTimeMillis() + respawnPollMs,
            respawnPollMs,
            releaseAlarmPendingIntent(context),
        )
    }

    private fun releaseAlarmPendingIntent(context: Context): PendingIntent {
        val intent = Intent(context, WakeLockReleaseReceiver::class.java)
        return PendingIntent.getBroadcast(
            context,
            0,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }
}

/// Fires on [WakeLockGuard]'s repeating non-wakeup alarm, releasing the
/// plugin's wakelock again in case a watchdog respawn re-took it.
class WakeLockReleaseReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        WakeLockGuard.releaseNow()
    }
}

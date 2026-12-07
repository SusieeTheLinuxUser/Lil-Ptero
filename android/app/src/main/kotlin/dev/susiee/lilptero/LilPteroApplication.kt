package dev.susiee.lilptero

import android.app.Application

/// Replaces the default `${applicationName}` (android.app.Application) so
/// every process start — including boot and watchdog respawns, where no
/// activity or Flutter engine exists yet — can drop the background-service
/// plugin's never-released wakelock. See [WakeLockGuard].
class LilPteroApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        WakeLockGuard.scheduleReleases(this)
    }
}

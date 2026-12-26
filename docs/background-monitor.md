# The background watcher

Files: `lib/background_monitor.dart`, `lib/notification_prefs.dart`, `lib/battery_optimization.dart`, `AndroidManifest.xml`, `WakeLockGuard.kt`, `LilPteroApplication.kt`.

Off until the user turns it on in Settings. It is an Android foreground service (one with a permanent notification) that asks the panel for every server's state every 30 seconds and alerts when one goes offline. It uses REST on purpose: one pass over all servers is far less code than many websockets with token renewal in a background isolate.

## Traps that fail silently

The first three were found on a real phone. The first showed no crash and nothing in the log: the service ran and did no work.

- **The `onStart` callback must be a public top-level function** (`backgroundServiceEntrypoint`). For a private static method, `PluginUtilities.getCallbackHandle()` returns a handle that looks valid, but the background isolate can't find the function. The plugin's docs say "top-level or static"; only top-level works.
- **No custom `notificationChannelId`** unless you create that channel first. The plugin only creates its own default one. Otherwise Android throws `CannotPostForegroundServiceNotificationException`.
- **Our manifest must declare `foregroundServiceType`.** The plugin doesn't, and Android 14+ requires it (`MissingForegroundServiceTypeException`). Merge it into the plugin's `<service>` with `tools:node="merge"`; don't declare the whole element again.
- **Use `specialUse`, never `dataSync`.** Android 15 stops `dataSync` after 6 hours a day (the plugin has no `onTimeout`, so the app would crash) and forbids starting it at boot.
- **The plugin's service and both receivers stay `exported="false"`.** The plugin exports them with no permission, so any app could start the watcher or crash ours.

## Wakelock

The plugin takes a wakelock when the service starts and never releases it, so the phone could never sleep. `WakeLockGuard` releases it after every start, and again on an alarm that doesn't wake the phone. The cost: while the phone sleeps, a poll waits until something else wakes it. Adding an alarm that wakes the phone is the user's decision, because a 30-second one would stop the phone from sleeping again.

## When it alerts

- `shouldNotifyOffline()` is pure and tested: only a change from a known state to offline counts.
- A fresh "offline" is checked again after 20 seconds, because a restart passes through offline. If that second check fails or says "unknown", it counts as a real stop.
- An unknown or failed reading is no evidence. The last known state is kept.
- If no server in a list that isn't empty gives a known state, the check counts as failed. The same goes for having no login. The notification then says "Check failed", not a misleading "Last checked".
- The saved states are cleared once per run, so there is no alert for a stop that happened while nothing was watching.
- Saved states that can't be read count as empty. The poll still runs, and its write at the end repairs them.
- `alreadyAlerted` lasts for the whole run, so a failed write can't alert the same stop on every tick. A server seen online again is taken off the list, so its next stop alerts.
- A tick is skipped while the last poll is still running.

Keep the "Last checked" time in the notification. It is the only cheap sign that the watcher is alive.

## The switch (`NotificationPrefs`)

- Notification permission is asked for only when the user turns the switch on. If it is denied, the switch stays off and Settings says why.
- If the permission is taken away later, the watcher stops on the next app start or resume. The saved choice stays, so it comes back on the first launch after the permission does.
- The switch goes on only after `BackgroundMonitor.start()` worked. If it fails at startup, the switch shows off, but the saved choice stays for the next launch.
- `start()` treats `false` from the plugin as a failure. `stop()` only sends the request; nothing confirms that the service stopped.
- All changes go through one queue (`_pending`), so a failed earlier change can't undo a later one.
- Disconnect uses `disableForDisconnect()`, not `setEnabled(false)`: it must never bring back the old "on", or the next launch would start the watcher with no login. After it, turning on is refused (`_shutdown`) until a new session starts through `load()` or `newSession()`. Settings reads `shutdownInProgress` so it doesn't show the permission hint then. If Disconnect is aborted, `newSession()` lifts the block and Settings turns the watcher back on when the saved choice was on.
- When `load()` finds the saved choice off, it still calls `BackgroundMonitor.stop()`, so a leftover service from a restore or a lost stop does not keep running behind an off switch.

Tests: `test/background_monitor_test.dart`, `test/notification_prefs_test.dart`.

## Checking it on a phone

`print` from the service isolate didn't reach logcat on the test phone. Ask Android instead:

```bash
adb shell dumpsys activity services dev.susiee.lilptero   # is it alive? isForeground, createTime
adb shell dumpsys notification --noredact                 # the notification's android.text, numUpdatedByApp
adb shell dumpsys deviceidle whitelist | grep lilptero    # battery exemption granted?
adb shell run-as dev.susiee.lilptero cat /data/data/dev.susiee.lilptero/shared_prefs/id.flutter.background_service.xml
```

- `numUpdatedByApp=0` means the isolate never ran.
- The last command works only on debug builds. Its `background_handle` changes when the callback function changes, so it shows whether `configure()` picked up your edit.
- Debug and release builds behaved the same here.

Not recorded as checked on a phone yet: still running after a reboot, and after more than 6 hours; real poll timing with the screen off.

## Phone makers' own battery killers

Android's standard battery prompt covers only stock Android. Samsung, Xiaomi, OPPO/OnePlus, Huawei and others add their own. The OPPO test phone also needed "Allow background activity" in its battery manager. Look at [dontkillmyapp.com](https://dontkillmyapp.com) before you decide a background bug is ours.

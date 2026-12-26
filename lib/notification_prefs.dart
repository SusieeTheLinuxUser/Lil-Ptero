import 'package:flutter/foundation.dart';
import 'secure_storage.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import 'background_monitor.dart';

/// Whether the background server-status monitor (and its persistent
/// "Watching your servers" notification) is turned on. Off by default —
/// this is an opt-in, since it runs a foreground service. Persisted the
/// same way as [ThemePrefs.accent].
class NotificationPrefs {
  static const _storage = appSecureStorage;
  static const _enabledKey = 'notifications_enabled';

  static final ValueNotifier<bool> enabled = ValueNotifier(false);

  /// Serializes [setEnabled] and [disableForDisconnect] calls: a request
  /// made while another is still saving runs only after it settles, so a
  /// failed earlier call cannot roll back a value a later accepted call
  /// already wrote, and a disconnect cannot race an in-flight opt-in.
  /// Null while idle; the seed future is created in the caller's zone.
  static Future<bool>? _pending;

  /// True once [disableForDisconnect] has run in this app session: opt-ins
  /// are rejected until a new session begins (app start via [load], or a
  /// fresh login via [newSession]), so the watcher can't be started for a
  /// session with no credentials.
  static bool _shutdown = false;

  /// The persisted opt-in choice, tracked separately from [enabled] (the
  /// service state): after a failed startup start, [enabled] is false while
  /// storage still says 'true', and a later failed enable must roll back to
  /// the saved choice, not to the service state — otherwise the saved
  /// opt-in (and boot startup) would be lost for good.
  static bool _savedEnabled = false;

  /// True when the startup path had to stop a respawned watcher (revoked
  /// notification permission) but that stop failed: the switch already shows
  /// off, yet the watcher may still be running, so [stopIfPermissionRevoked]
  /// retries the cleanup on every resume until it succeeds.
  static bool _startupStopPending = false;

  /// A successful login begins a new session: opt-ins are accepted again.
  static void newSession() => _shutdown = false;

  /// True while a disconnect shutdown is latched and opt-ins are rejected.
  /// Lets the UI tell a shutdown rejection apart from a permission denial
  /// (both make [setEnabled] return false).
  static bool get shutdownInProgress => _shutdown;

  /// The persisted opt-in, which can stay true after a failed startup start
  /// even while [enabled] is false.
  static bool get savedEnabled => _savedEnabled;

  /// Test hook: clears the serialization queue and the shutdown flag. Each
  /// test runs in its own zone and a future left over from a finished test
  /// would never complete, so the queue is reset to null (not to a future).
  @visibleForTesting
  static void resetQueue() {
    _pending = null;
    _startupStopPending = false;
    _shutdown = false;
    _savedEnabled = false;
  }

  static Future<void> load() async {
    _shutdown = false; // an app start is a new session
    _startupStopPending = false;
    final saved = await _storage.read(key: _enabledKey);
    final savedOn = saved == 'true';
    _savedEnabled = savedOn;

    // A revoked notification permission would silently drop every alert, so
    // neither start nor boot-start the watcher in that case. The saved opt-in
    // stays, so re-granting the permission in Android settings starts the
    // watcher on the next launch.
    var allowed = true;
    if (savedOn) {
      try {
        allowed = await notificationsAllowed();
      } catch (_) {
        allowed = true; // can't tell; keep the previous behavior
      }
    }
    if (savedOn && !allowed) {
      // Denied: a watcher the plugin respawned before the app opened must be
      // stopped. Mark the cleanup pending BEFORE configure(), and clear it
      // only after both configure() and stop() succeed, so a failure anywhere
      // in the cleanup stays retryable on every resume instead of leaving the
      // watcher running behind an off switch.
      _startupStopPending = true;
      try {
        await BackgroundMonitor.configure(autoStartOnBoot: false);
        await BackgroundMonitor.stop();
        _startupStopPending = false;
      } catch (_) {
        // pending stays set; retried on resume
      }
      enabled.value = false;
      return;
    }
    await BackgroundMonitor.configure(autoStartOnBoot: savedOn);
    if (savedOn) {
      try {
        await BackgroundMonitor.start();
        // Flip only once the service actually runs: the switch must not show
        // on while the watcher is dead. The saved opt-in stays, so the next
        // launch retries the start.
        enabled.value = true;
      } catch (_) {
        enabled.value = false;
      }
    } else {
      enabled.value = false;
      // A restore or a lost stop can leave the service running while the
      // saved choice is off. Opening the app must clear that leftover.
      try {
        await BackgroundMonitor.stop();
      } catch (_) {}
    }
  }

  /// Whether Android currently lets this app post notifications. True on
  /// Android 12 and older, where there is no runtime permission (the plugin
  /// returns null there).
  static Future<bool> notificationsAllowed() async {
    final plugin = FlutterLocalNotificationsPlugin();
    await plugin.initialize(
      settings: const InitializationSettings(android: AndroidInitializationSettings('@mipmap/ic_launcher')),
    );
    return await plugin
            .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
            ?.areNotificationsEnabled() ??
        true;
  }

  /// Stops the watcher because the notification permission was revoked, without
  /// touching the saved opt-in: re-granting the permission in Android settings
  /// starts the watcher again on the next launch. Boot start is disabled while
  /// the permission is denied, because the plugin's BootReceiver restarts the
  /// service without checking it. Serialized with [setEnabled] through the same
  /// queue. The switch flips and the call reports success only after both
  /// BackgroundMonitor wrapper calls succeed, so a failed cleanup stays
  /// retryable (the next resume runs it again) instead of leaving the watcher
  /// running behind an off switch; the error then propagates to the caller.
  static Future<void> stopForRevokedPermission() {
    final result = (_pending ??= Future.value(false)).then((_) => _stopForRevokedPermission());
    _pending = result.then((_) => false, onError: (_) => false);
    return result;
  }

  static Future<void> _stopForRevokedPermission() async {
    await BackgroundMonitor.configure(autoStartOnBoot: false);
    await BackgroundMonitor.stop();
    enabled.value = false;
    _startupStopPending = false; // the watcher is stopped; no cleanup pending
  }

  /// Resume-time check: stops the watcher (without clearing the saved opt-in)
  /// when it is on but the notification permission has been revoked, so its
  /// alerts would be silently dropped. Also retries a startup stop that
  /// failed while the switch already shows off. Serialized with [setEnabled]
  /// and [stopForRevokedPermission] through the same queue, and the pending
  /// flag is rechecked inside the queued operation, so an opt-in that
  /// succeeds first clears it and cannot be overridden by a queued retry.
  /// Returns true only when the watcher was actually stopped, so the UI can
  /// hint; a failed cleanup returns false and is retried on the next resume.
  static Future<bool> stopIfPermissionRevoked() {
    final result = (_pending ??= Future.value(false)).then((_) => _stopIfPermissionRevoked());
    _pending = result.then((_) => false, onError: (_) => false);
    return result;
  }

  static Future<bool> _stopIfPermissionRevoked() async {
    if (_startupStopPending) {
      try {
        await _stopForRevokedPermission();
      } catch (_) {
        return false; // still pending; retried on the next resume
      }
      return true;
    }
    if (!enabled.value) return false;
    final bool allowed;
    try {
      allowed = await notificationsAllowed();
    } catch (_) {
      return false; // can't tell; leave the switch alone
    }
    if (allowed) return false;
    try {
      await _stopForRevokedPermission();
    } catch (_) {
      return false; // cleanup incomplete — retryable on the next resume
    }
    return true;
  }

  /// Returns false (and stays off) when turning on is refused because the
  /// notification permission was denied: alerts would never show. The
  /// notifier only flips after the save and the service change both
  /// succeed; on any error the previous saved choice is restored
  /// best-effort and the error rethrown, so the UI can stay on the old
  /// value. Calls are serialized (see [_pending]): a toggle requested while
  /// another is still saving runs only after it settles.
  static Future<bool> setEnabled(bool value) {
    final result = (_pending ??= Future.value(false)).then((_) => _setEnabled(value));
    // Keep the queue alive after a failure; the error still reaches the caller.
    _pending = result.then((_) => false, onError: (_) => false);
    return result;
  }

  static Future<bool> _setEnabled(bool value) async {
    // A disconnected session rejects opt-ins: the watcher must not start
    // (or be saved on) without credentials to poll with.
    if (value && _shutdown) return false;
    // Ask only when the user opts in, not on every launch. null = Android 12
    // or older, where there's no runtime permission.
    if (value && await _requestPermission() == false) return false;
    final saved = _savedEnabled;
    try {
      await _storage.write(key: _enabledKey, value: value.toString());
      await BackgroundMonitor.configure(autoStartOnBoot: value);
      if (value) {
        await BackgroundMonitor.start();
      } else {
        await BackgroundMonitor.stop();
      }
    } catch (_) {
      // Best-effort restore of the saved choice and the boot config; each
      // failure is ignored, the original error is what propagates.
      try {
        await _storage.write(key: _enabledKey, value: saved.toString());
      } catch (_) {}
      try {
        await BackgroundMonitor.configure(autoStartOnBoot: saved);
      } catch (_) {}
      rethrow;
    }
    _savedEnabled = value;
    enabled.value = value;
    // An explicit successful transition supersedes any pending startup
    // cleanup: the watcher is in a known state now, so a queued resume retry
    // must not stop it again.
    _startupStopPending = false;
    return true;
  }

  /// Shutdown path for Disconnect: persist the disabled choice and stop the
  /// watcher, but never restore the previous opt-in — credentials are about
  /// to be cleared, and a restored `true` would start the watcher logged-out
  /// on the next launch. Serialized with [setEnabled] through the same queue,
  /// so an in-flight or later opt-in cannot re-enable the watcher after the
  /// shutdown. Best-effort throughout and never throws, because
  /// disconnecting must proceed regardless.
  static Future<void> disableForDisconnect() {
    final result = (_pending ??= Future.value(false)).then((_) => _disableForDisconnect());
    _pending = result.then((_) => false, onError: (_) => false);
    return result;
  }

  static Future<void> _disableForDisconnect() async {
    // Set before any await, so any opt-in queued behind this one is rejected.
    _shutdown = true;
    try {
      await _storage.write(key: _enabledKey, value: 'false');
    } catch (_) {
      try {
        await _storage.delete(key: _enabledKey); // absent reads as disabled in load()
      } catch (_) {}
    }
    _savedEnabled = false; // the persisted choice is now disabled
    try {
      await BackgroundMonitor.configure(autoStartOnBoot: false);
    } catch (_) {}
    try {
      await BackgroundMonitor.stop();
    } catch (_) {}
    enabled.value = false;
  }

  static Future<bool?> _requestPermission() async {
    final plugin = FlutterLocalNotificationsPlugin();
    await plugin.initialize(
      settings: const InitializationSettings(android: AndroidInitializationSettings('@mipmap/ic_launcher')),
    );
    return plugin
        .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
        ?.requestNotificationsPermission();
  }
}

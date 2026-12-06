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

  static Future<void> load() async {
    final saved = await _storage.read(key: _enabledKey);
    enabled.value = saved == 'true';

    await BackgroundMonitor.configure(autoStartOnBoot: enabled.value);
    if (enabled.value) await BackgroundMonitor.start();
  }

  /// Returns false (and stays off) when turning on is refused because the
  /// notification permission was denied: alerts would never show. The
  /// notifier only flips after the save and the service change both
  /// succeed; on any error the previous saved choice is restored
  /// best-effort and the error rethrown, so the UI can stay on the old
  /// value.
  static Future<bool> setEnabled(bool value) async {
    // Ask only when the user opts in, not on every launch. null = Android 12
    // or older, where there's no runtime permission.
    if (value && await _requestPermission() == false) return false;
    final previous = enabled.value;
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
        await _storage.write(key: _enabledKey, value: previous.toString());
      } catch (_) {}
      try {
        await BackgroundMonitor.configure(autoStartOnBoot: previous);
      } catch (_) {}
      rethrow;
    }
    enabled.value = value;
    return true;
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

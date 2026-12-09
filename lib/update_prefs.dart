import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'secure_storage.dart';
import 'package:http/http.dart' as http;

import 'update_check.dart';

/// Lets the update banner be shown from `main` without a BuildContext.
final updateScaffoldMessengerKey = GlobalKey<ScaffoldMessengerState>();

/// "Check for updates" toggle (Settings) plus the actual check, run from
/// `main` at most once per 24h. Persisted via flutter_secure_storage like
/// the other prefs. Silent on any failure.
class UpdatePrefs {
  static const _storage = appSecureStorage;
  static const _enabledKey = 'update_check_enabled';
  static const _lastCheckKey = 'update_check_last_ms';
  static const _checkInterval = Duration(hours: 24);

  static final ValueNotifier<bool> enabled = ValueNotifier(true);

  static Future<void> load() async {
    final saved = await _storage.read(key: _enabledKey);
    enabled.value = saved != 'false'; // on by default
  }

  static const _installInfo = MethodChannel('dev.susiee.lilptero/install_info');

  /// Package that installed this app (an F-Droid client, a browser's package
  /// installer, adb...), or null when Android doesn't say.
  static Future<String?> _installer() async {
    try {
      return await _installInfo.invokeMethod<String>('installer');
    } on PlatformException {
      return null;
    }
  }

  static Future<void> setEnabled(bool value) async {
    // Save first: if the write throws, the notifier keeps the old value and
    // the error propagates to the caller instead of showing a switch state
    // that a restart would revert.
    await _storage.write(key: _enabledKey, value: value.toString());
    enabled.value = value;
  }

  /// Checks for a newer version at most once per 24h and, if one is out,
  /// shows a dismissible SnackBar. Never throws: any failure is silent.
  /// The 24h timer is stamped only after a check that completed, so a
  /// failed one retries on the next launch. [fdroidClient] is for tests.
  static Future<void> maybeCheckAndNotify({http.Client? fdroidClient}) async {
    if (!enabled.value) return;
    final last = int.tryParse(await _storage.read(key: _lastCheckKey) ?? '');
    final now = DateTime.now().millisecondsSinceEpoch;
    if (last != null && now - last < _checkInterval.inMilliseconds) return;
    final fdroid = fdroidClients.contains(await _installer());
    final String? version;
    try {
      version = await fetchNewerVersionName(fdroid: fdroid, fdroidClient: fdroidClient);
    } catch (_) {
      return; // failed check: leave the timer alone so the next launch retries
    }
    final messenger = updateScaffoldMessengerKey.currentState;
    // Don't stamp the timer when the banner can't be shown (the check can
    // finish before the first MaterialApp frame): the next launch retries.
    if (messenger == null) return;
    await _storage.write(key: _lastCheckKey, value: now.toString());
    if (version == null) return;
    messenger.showSnackBar(
      SnackBar(
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Lil-Ptero $version is out'),
            // This app deliberately has no URL-opening package, so show
            // the release page as selectable text. F-Droid builds skip
            // it: their updates come through the F-Droid client.
            if (!fdroid)
              const SelectableText(githubLatestUrl, style: TextStyle(fontSize: 12)),
          ],
        ),
        action: SnackBarAction(label: 'Dismiss', onPressed: messenger.hideCurrentSnackBar),
        duration: const Duration(seconds: 10),
      ),
    );
  }
}
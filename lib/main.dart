import 'package:flutter/material.dart';

import 'credentials.dart';
import 'notification_prefs.dart';
import 'screens/server_list_screen.dart';
import 'screens/setup_screen.dart';
import 'theme_prefs.dart';
import 'update_prefs.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await ThemePrefs.load().catchError((Object _) {});
  await NotificationPrefs.load().catchError((Object _) {});
  // Unknown opt-out: don't phone home.
  await UpdatePrefs.load().catchError((Object _) {
    UpdatePrefs.enabled.value = false;
  });
  runApp(const PterodactylMobileApp());
  // Fire-and-forget: silent on any failure, gated to once per 24h inside.
  // Wait for the first frame first: the check can finish before MaterialApp
  // has built, and a banner shown then would be dropped (and not retried
  // for 24h) because the scaffold messenger doesn't exist yet.
  WidgetsBinding.instance.addPostFrameCallback((_) {
    UpdatePrefs.maybeCheckAndNotify().catchError((Object _) {});
  });
}

class PterodactylMobileApp extends StatefulWidget {
  const PterodactylMobileApp({super.key});

  @override
  State<PterodactylMobileApp> createState() => _PterodactylMobileAppState();
}

class _PterodactylMobileAppState extends State<PterodactylMobileApp> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The notification permission can be revoked in Android settings while the
    // app is away. On every resume (not only on the Settings screen), stop the
    // watcher — without clearing the saved opt-in — if its alerts would
    // otherwise be silently dropped.
    if (state != AppLifecycleState.resumed) return;
    NotificationPrefs.stopIfPermissionRevoked().then((stopped) {
      if (!stopped) return;
      updateScaffoldMessengerKey.currentState?.showSnackBar(
        const SnackBar(
          content: Text('Notifications were disabled in Android settings, so the server watcher was turned off.'),
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<AccentPreset>(
      valueListenable: ThemePrefs.accent,
      builder: (context, accent, _) {
        return MaterialApp(
          debugShowCheckedModeBanner: false,
          title: 'Pterodactyl Mobile',
          theme: ThemeData(
            colorSchemeSeed: accent.seed,
            brightness: Brightness.dark,
            useMaterial3: true,
          ),
          scaffoldMessengerKey: updateScaffoldMessengerKey,
          home: const _StartupGate(),
        );
      },
    );
  }
}

class _StartupGate extends StatefulWidget {
  const _StartupGate();

  @override
  State<_StartupGate> createState() => _StartupGateState();
}

class _StartupGateState extends State<_StartupGate> {
  late final Future<Credentials?> _future;
  bool _loadFailed = false;

  Future<Credentials?> _loadCredentials() async {
    try {
      // Retry once so a one-off glitch doesn't wipe a readable login; a
      // restored backup fails every time.
      return await Credentials.load().catchError((Object _) => Credentials.load());
    } catch (_) {
      _loadFailed = true;
      try {
        await Credentials.reset();
      } catch (_) {}
      // Attempt the watcher shutdown even when the reset failed (separate
      // block): NotificationPrefs.load() may already have started the watcher
      // on the saved opt-in before the login turned out unreadable, and it
      // must not keep polling — and failing — with no credentials. The
      // shutdown latch is set by the attempt itself.
      try {
        await NotificationPrefs.disableForDisconnect();
      } catch (_) {}
      return null;
    }
  }

  @override
  void initState() {
    super.initState();
    _future = _loadCredentials();
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Credentials?>(
      future: _future,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Scaffold(body: Center(child: CircularProgressIndicator()));
        }
        final credentials = snapshot.data;
        return credentials == null
            ? SetupScreen(
                notice:
                    _loadFailed
                        ? "Your saved login couldn't be read (this can happen after restoring a backup). Please connect again."
                        : null,
              )
            : ServerListScreen(credentials: credentials);
      },
    );
  }
}

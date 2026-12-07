import 'package:flutter/material.dart';

import '../battery_optimization.dart';
import '../credentials.dart';
import '../notification_prefs.dart';
import '../theme_prefs.dart';
import '../update_prefs.dart';
import 'setup_screen.dart';

class SettingsScreen extends StatefulWidget {
  final Credentials credentials;
  const SettingsScreen({super.key, required this.credentials});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> with WidgetsBindingObserver {
  String get _maskedKey {
    final key = widget.credentials.apiKey;
    if (key.length <= 8) return '••••••••';
    return '${key.substring(0, 4)}••••••••${key.substring(key.length - 4)}';
  }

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
    if (state == AppLifecycleState.resumed) _checkRevokedPermission();
  }

  /// The notification permission can be revoked in Android settings while the
  /// watcher is on; every stop/crash alert would then be silently dropped, so
  /// turn the watcher off and say so.
  Future<void> _checkRevokedPermission() async {
    if (!NotificationPrefs.enabled.value) return;
    final bool allowed;
    try {
      allowed = await NotificationPrefs.notificationsAllowed();
    } catch (_) {
      return; // can't tell; leave the switch alone
    }
    if (allowed || !mounted) return;
    try {
      await NotificationPrefs.setEnabled(false);
    } catch (_) {
      if (mounted) _showSaveFailed(context);
      return;
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Notifications were disabled in Android settings, so the server watcher was turned off.'),
      ),
    );
  }

  Future<void> _disconnect(BuildContext context) async {
    // Stop the background watcher first so it doesn't keep running (and
    // look alive) with no credentials left to poll with.
    try {
      // Not setEnabled(false): the shutdown path must never restore the old
      // opt-in, or the next launch would start the watcher with no credentials.
      await NotificationPrefs.disableForDisconnect();
    } catch (_) {} // disconnecting must still happen even if this fails
    try {
      await Credentials.clear();
    } catch (_) {
      try {
        await Credentials.reset();
      } catch (_) {
        // Both removal attempts failed: the user is still logged in, so
        // unlatch the shutdown — opt-ins must be accepted again.
        NotificationPrefs.newSession();
        if (!context.mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("Couldn't remove your saved login. Please try again.")),
        );
        return;
      }
    }
    if (!context.mounted) return;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const SetupScreen()),
      (route) => false,
    );
  }

  void _showSaveFailed(BuildContext context) => ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("Couldn't save that setting. Please try again.")),
      );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        children: [
          ListTile(title: const Text('Panel URL'), subtitle: Text(widget.credentials.panelUrl)),
          ListTile(title: const Text('API Key'), subtitle: Text(_maskedKey)),
          const Divider(),
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Text('Accent color', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: ValueListenableBuilder<AccentPreset>(
              valueListenable: ThemePrefs.accent,
              builder: (context, selected, _) {
                return Wrap(
                  spacing: 16,
                  runSpacing: 12,
                  children: [
                    for (final preset in AccentPreset.values)
                      _AccentSwatch(
                        preset: preset,
                        selected: preset == selected,
                        onTap: () async {
                          try {
                            await ThemePrefs.setAccent(preset);
                          } catch (_) {
                            if (context.mounted) _showSaveFailed(context);
                          }
                        },
                      ),
                  ],
                );
              },
            ),
          ),
          const Divider(),
          ValueListenableBuilder<bool>(
            valueListenable: NotificationPrefs.enabled,
            builder: (context, enabled, _) {
              return Column(
                children: [
                  SwitchListTile(
                    title: const Text('Server status notifications'),
                    subtitle: const Text(
                      'Runs a background service that watches your servers and notifies you if one stops or crashes',
                    ),
                    value: enabled,
                    onChanged: (value) async {
                      final bool allowed;
                      try {
                        allowed = await NotificationPrefs.setEnabled(value);
                      } catch (_) {
                        if (context.mounted) _showSaveFailed(context);
                        return;
                      }
                      if (allowed || !context.mounted) return;
                      // A disconnect is removing the login, so the watcher
                      // can't change now — that's not a permission problem,
                      // so don't show the permission instruction.
                      if (NotificationPrefs.shutdownInProgress) return;
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('Allow notifications for Pterodactyl Mobile in Android settings first.'),
                        ),
                      );
                    },
                  ),
                  if (enabled)
                    const ListTile(
                      leading: Icon(Icons.battery_alert),
                      title: Text('Disable battery optimization'),
                      subtitle: Text('Recommended, so Android doesn\'t stop the watcher to save power'),
                      onTap: BatteryOptimization.requestIgnore,
                    ),
                ],
              );
            },
          ),
          const Divider(),
          ValueListenableBuilder<bool>(
            valueListenable: UpdatePrefs.enabled,
            builder: (context, enabled, _) => SwitchListTile(
              title: const Text('Check for updates'),
              subtitle: const Text('Once a day on start, shows a banner when a newer version is out'),
              value: enabled,
              onChanged: (value) async {
                try {
                  await UpdatePrefs.setEnabled(value);
                } catch (_) {
                  if (context.mounted) _showSaveFailed(context);
                }
              },
            ),
          ),
          const Divider(),
          ListTile(
            leading: const Icon(Icons.logout),
            title: const Text('Disconnect'),
            onTap: () => _disconnect(context),
          ),
        ],
      ),
    );
  }
}

class _AccentSwatch extends StatelessWidget {
  final AccentPreset preset;
  final bool selected;
  final VoidCallback onTap;

  const _AccentSwatch({required this.preset, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          CircleAvatar(
            radius: 20,
            backgroundColor: preset.seed,
            child: selected ? const Icon(Icons.check, color: Colors.white) : null,
          ),
          const SizedBox(height: 4),
          Text(preset.label, style: Theme.of(context).textTheme.bodySmall),
        ],
      ),
    );
  }
}

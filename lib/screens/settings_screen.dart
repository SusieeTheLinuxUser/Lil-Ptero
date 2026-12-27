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

class _SettingsScreenState extends State<SettingsScreen> {
  bool _disconnecting = false;

  String get _maskedKey {
    final key = widget.credentials.apiKey;
    if (key.length <= 8) return '••••••••';
    return '${key.substring(0, 4)}••••••••${key.substring(key.length - 4)}';
  }

  Future<void> _disconnect() async {
    if (_disconnecting) return;
    setState(() => _disconnecting = true);
    // Stop the background watcher first so it doesn't keep running (and
    // look alive) with no credentials left to poll with.
    final restoreWatcher = NotificationPrefs.savedEnabled;
    try {
      // Not setEnabled(false): the shutdown path must never restore the old
      // opt-in, or the next launch would start the watcher with no credentials.
      await NotificationPrefs.disableForDisconnect();
    } catch (_) {} // disconnecting must still happen even if this fails
    try {
      // All-or-nothing and scoped to the two login keys: reset() (deleteAll)
      // would wipe the accent, update and watcher preferences, and a partial
      // removal would leave a half-written login that startup wipes with a
      // misleading restore notice. On failure the login stays a complete pair.
      await Credentials.clearLogin();
    } catch (_) {
      // The removal failed and the saved login is still intact: unlatch the
      // shutdown and put the watcher back the way it was.
      NotificationPrefs.newSession();
      if (restoreWatcher) {
        try {
          await NotificationPrefs.setEnabled(true);
        } catch (_) {}
      }
      if (!mounted) return;
      setState(() => _disconnecting = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("Couldn't remove your saved login. Please try again.")),
      );
      return;
    }
    if (!mounted) return;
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
    // Keep Settings mounted until it can remove the authenticated routes.
    return PopScope(canPop: !_disconnecting, child: _settings(context));
  }

  Widget _settings(BuildContext context) {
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
                  spacing: 8,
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
            title: Text(_disconnecting ? 'Disconnecting…' : 'Disconnect'),
            onTap: _disconnecting ? null : _disconnect,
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
    return Semantics(
      button: true,
      selected: selected,
      label: preset.label,
      excludeSemantics: true,
      onTap: onTap,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: kMinInteractiveDimension,
              height: kMinInteractiveDimension,
              child: Center(
                child: CircleAvatar(
                  radius: 20,
                  backgroundColor: preset.seed,
                  child: selected
                      ? Icon(Icons.check, color: preset.seed.computeLuminance() > 0.18 ? Colors.black : Colors.white)
                      : null,
                ),
              ),
            ),
            const SizedBox(height: 4),
            Text(preset.label, style: Theme.of(context).textTheme.bodySmall),
          ],
        ),
      ),
    );
  }
}

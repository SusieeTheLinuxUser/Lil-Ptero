import 'package:flutter/material.dart';

import '../api_client.dart';
import '../credentials.dart';
import '../format.dart';
import '../notification_prefs.dart';
import 'server_list_screen.dart';

class SetupScreen extends StatefulWidget {
  const SetupScreen({super.key, this.notice, this.apiClient});
  final String? notice;

  /// Overrides the API client used to verify the login, for widget tests
  /// (same role as the console tab's). Passed on to the server list so the
  /// hand-off after a successful setup stays mocked too.
  final PterodactylApiClient? apiClient;

  @override
  State<SetupScreen> createState() => _SetupScreenState();
}

class _SetupScreenState extends State<SetupScreen> {
  final _formKey = GlobalKey<FormState>();
  final _urlController = TextEditingController();
  final _keyController = TextEditingController();
  bool _loading = false;
  String? _error;

  @override
  void dispose() {
    _urlController.dispose();
    _keyController.dispose();
    super.dispose();
  }

  String? _validateUrl(String? value) {
    if (value == null || value.trim().isEmpty) return 'Enter your panel URL';
    final uri = Uri.tryParse(normalizePanelUrl(value));
    if (uri == null || !uri.hasScheme || !uri.hasAuthority) {
      return 'Enter a valid panel address, e.g. panel.example.com';
    }
    return null;
  }

  Future<void> _connect() async {
    if (_loading || !_formKey.currentState!.validate()) return;
    setState(() {
      _loading = true;
      _error = null;
    });

    final url = normalizePanelUrl(_urlController.text);
    final credentials = Credentials(panelUrl: url, apiKey: _keyController.text.trim());
    final ownClient = widget.apiClient == null;
    final client = widget.apiClient ?? PterodactylApiClient(credentials);
    try {
      await client.listServers();
      await Credentials.save(credentials);
      NotificationPrefs.newSession(); // a fresh login ends any disconnected session
      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(builder: (_) => ServerListScreen(credentials: credentials, apiClient: widget.apiClient)),
      );
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) {
        setState(() => _error = "Couldn't save your login on this phone. Please try again.");
      }
    } finally {
      if (ownClient) client.close(); // an injected client goes on to the server list

      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Connect to Pterodactyl')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Form(
          key: _formKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.notice != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: Text(
                    widget.notice!,
                    style: TextStyle(color: Theme.of(context).colorScheme.error),
                  ),
                ),
              const Text('Enter your panel URL and a Client API key from your Pterodactyl account settings.'),
              const SizedBox(height: 16),
              TextFormField(
                controller: _urlController,
                decoration: const InputDecoration(labelText: 'Panel URL', hintText: 'panel.example.com'),
                keyboardType: TextInputType.url,
                validator: _validateUrl,
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _keyController,
                decoration: const InputDecoration(labelText: 'Client API Key'),
                obscureText: true,
                validator: (v) => (v == null || v.trim().isEmpty) ? 'Enter your API key' : null,
              ),
              const SizedBox(height: 24),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                ),
              FilledButton(
                onPressed: _loading ? null : _connect,
                child: _loading
                    ? const SizedBox(
                        height: 20,
                        width: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Text('Connect'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

import 'package:flutter/material.dart';

import '../api_client.dart';
import '../credentials.dart';
import '../models.dart';
import 'server_detail_screen.dart';
import 'settings_screen.dart';

class ServerListScreen extends StatefulWidget {
  final Credentials credentials;

  /// Overrides the API client the screen polls, for widget tests (same role
  /// as the console tab's apiClient).
  final PterodactylApiClient? apiClient;
  const ServerListScreen({super.key, required this.credentials, this.apiClient});

  @override
  State<ServerListScreen> createState() => _ServerListScreenState();
}

class _ServerListScreenState extends State<ServerListScreen> {
  late final PterodactylApiClient _client;
  late Future<List<PteroServer>> _future;

  @override
  void initState() {
    super.initState();
    _client = widget.apiClient ?? PterodactylApiClient(widget.credentials);
    _future = _client.listServers();
  }

  @override
  void dispose() {
    _client.close();
    super.dispose();
  }

  Future<void> _refresh() async {
    try {
      final servers = await _client.listServers();
      if (!mounted) return;
      // Hand the loaded list to the FutureBuilder as a completed future, so a
      // failure below can't blank it: _future is only replaced on success, and
      // the old future keeps rendering whatever it last had.
      setState(() {
        _future = Future.value(servers);
      });
    } catch (_) {
      // The FutureBuilder keeps showing what it had — a loaded list stays on
      // screen, a failed first load keeps its error view — so the failure is
      // announced here instead of replacing the whole body. Don't rethrow into
      // onRefresh.
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("Couldn't refresh your servers. Please try again.")),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Servers'),
        actions: [
          IconButton(
            icon: const Icon(Icons.settings),
            tooltip: 'Settings',
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => SettingsScreen(credentials: widget.credentials)),
            ),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: FutureBuilder<List<PteroServer>>(
          future: _future,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator());
            }
            if (snapshot.hasError) {
              final message =
                  snapshot.error is ApiException ? (snapshot.error as ApiException).message : 'Something went wrong';
              // Always scrollable: a short list can't be dragged on Android,
              // which would make pull to refresh — and the retry — dead.
              return ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                children: [
                  const SizedBox(height: 80),
                  Center(child: Text(message)),
                  const SizedBox(height: 16),
                  Center(
                    child: TextButton(
                      onPressed: _refresh,
                      child: const Text('Retry'),
                    ),
                  ),
                ],
              );
            }
            final servers = snapshot.data!;
            if (servers.isEmpty) {
              return ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                children: const [SizedBox(height: 80), Center(child: Text('No servers found'))],
              );
            }
            return ListView.builder(
              physics: const AlwaysScrollableScrollPhysics(),
              itemCount: servers.length,
              itemBuilder: (context, index) {
                final server = servers[index];
                return ListTile(
                  title: Text(server.name),
                  subtitle: Text(server.identifier),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => ServerDetailScreen(credentials: widget.credentials, server: server),
                    ),
                  ),
                );
              },
            );
          },
        ),
      ),
    );
  }
}

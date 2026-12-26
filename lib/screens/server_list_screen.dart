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
  // True once any load succeeded: from then on a failed refresh keeps the list.
  var _loaded = false;
  // Bumped by every refresh, so a slower older request can't overwrite a newer result.
  var _generation = 0;

  @override
  void initState() {
    super.initState();
    _client = widget.apiClient ?? PterodactylApiClient(widget.credentials);
    _future = _client.listServers();
    _future.then<void>((_) => _loaded = true, onError: (Object _) {});
  }

  @override
  void dispose() {
    _client.close();
    super.dispose();
  }

  Future<void> _refresh() async {
    final request = _client.listServers();
    final generation = ++_generation;
    final hadList = _loaded;
    // Nothing loaded yet (first load failed): show the spinner and the new
    // result as before, so Retry visibly does something. The closure must be a
    // block: a Future returned from setState triggers a framework assertion.
    if (!hadList) {
      setState(() {
        _future = request;
      });
    }
    try {
      final servers = await request;
      if (!mounted || generation != _generation) return;
      // Hand the loaded list to the FutureBuilder as a completed future, so a
      // later failure can't blank it: with a list on screen, _future is only
      // replaced on success.
      setState(() {
        _future = Future.value(servers);
        _loaded = true;
      });
    } catch (e) {
      // Without a list the FutureBuilder already renders the error. With one,
      // keep it on screen and announce the failure instead. Don't rethrow into
      // onRefresh.
      if (!mounted || !hadList || generation != _generation) return;
      final why = e is ApiException ? ' (${e.message})' : '';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text("Couldn't refresh your servers$why. Please try again.")),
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
                padding: const EdgeInsets.symmetric(horizontal: 16),
                children: [
                  const SizedBox(height: 80),
                  MergeSemantics(
                    child: Column(
                      children: [
                        Semantics(
                          label: 'Error',
                          child: Icon(
                            Icons.error_outline,
                            size: 40,
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                        const SizedBox(height: 12),
                        Text(message, textAlign: TextAlign.center),
                      ],
                    ),
                  ),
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

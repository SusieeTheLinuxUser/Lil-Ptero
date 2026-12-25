import 'package:flutter/material.dart';

import '../api_client.dart';
import '../credentials.dart';
import '../files.dart';
import '../format.dart';
import '../models.dart';
import 'file_editor_screen.dart';

/// The Files tab: one folder of the server at a time.
class FilesTab extends StatefulWidget {
  /// Where this tab sits in the server screen's tab bar.
  static const tabIndex = 2;

  final Credentials credentials;
  final PteroServer server;
  final TabController tabController;

  /// Overrides the API client the tab uses, for widget tests (same role as
  /// the console tab's).
  final PterodactylApiClient? apiClient;
  const FilesTab(
      {super.key, required this.credentials, required this.server, required this.tabController, this.apiClient});

  @override
  State<FilesTab> createState() => _FilesTabState();
}

/// Stays alive across tab switches, so the folder the user opened is still
/// there when they come back.
class _FilesTabState extends State<FilesTab> with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  late final PterodactylApiClient _api;
  // An injected apiClient is shared (ServerDetailScreen hands the same one to
  // every tab), so only a client created here may be closed in dispose.
  late final bool _ownApiClient;
  String _path = rootPath;
  List<FileEntry>? _entries; // null until a listing arrives, or while an error shows
  String? _error;
  // Bumped by every folder change and refresh, so a slow answer for a folder
  // the user already left can't replace the list on screen.
  var _generation = 0;

  @override
  void initState() {
    super.initState();
    _ownApiClient = widget.apiClient == null;
    _api = widget.apiClient ?? PterodactylApiClient(widget.credentials);
    widget.tabController.addListener(_onTabChanged);
    _load();
  }

  @override
  void dispose() {
    widget.tabController.removeListener(_onTabChanged);
    if (_ownApiClient) _api.close();
    super.dispose();
  }

  bool get _onScreen => widget.tabController.index == FilesTab.tabIndex;

  // Rebuild whenever the tab bar moves, so the PopScope below always knows
  // whether this tab is the one on screen.
  void _onTabChanged() => setState(() {});

  Future<void> _load() async {
    final path = _path;
    final generation = ++_generation;
    final hadList = _entries != null;
    // Nothing listed yet (first load or Retry): the spinner takes the place
    // of the error, so Retry visibly tries again.
    if (_error != null) setState(() => _error = null);
    try {
      final entries = await _api.listDirectory(widget.server.identifier, path);
      if (!mounted || generation != _generation) return;
      setState(() {
        _entries = sortFileEntries(entries);
        _error = null;
      });
    } catch (e) {
      if (!mounted || generation != _generation) return;
      final message = e is ApiException ? fileErrorMessage(e) : 'Something went wrong';
      if (hadList) {
        // Keep the list that is on screen and say what happened instead.
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
      } else {
        setState(() => _error = message);
      }
    }
  }

  void _open(String path) {
    if (path == _path) return;
    setState(() {
      _path = path;
      _entries = null;
      _error = null;
    });
    _load();
  }

  Future<void> _openFile(FileEntry entry) async {
    var saved = false;
    await Navigator.of(context).push<void>(MaterialPageRoute(
      builder: (_) => FileEditorScreen(
        credentials: widget.credentials,
        server: widget.server,
        path: joinPath(_path, entry.name),
        sizeBytes: entry.sizeBytes,
        apiClient: _api,
        onSaved: () => saved = true,
      ),
    ));
    // A save changed the file, so its size and date in the listing did too.
    if (mounted && saved) _load();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    // The back button goes up one folder, but only while this tab is on
    // screen: from another tab it must still leave the server screen.
    return PopScope(
      canPop: !_onScreen || _path == rootPath,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _open(parentPath(_path));
      },
      child: Column(
        children: [
          _pathBar(),
          Expanded(
            child: RefreshIndicator(onRefresh: _load, child: _body()),
          ),
        ],
      ),
    );
  }

  Widget _pathBar() {
    final segments = pathSegments(_path);
    return Row(
      children: [
        IconButton(
          icon: const Icon(Icons.arrow_upward),
          tooltip: 'Go up one folder',
          onPressed: _path == rootPath ? null : () => _open(parentPath(_path)),
        ),
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(
              children: [
                _pathLink('Server files', rootPath),
                for (var i = 0; i < segments.length; i++) ...[
                  const Icon(Icons.chevron_right, size: 18),
                  if (i == segments.length - 1)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Text(segments[i], style: const TextStyle(fontWeight: FontWeight.bold)),
                    )
                  else
                    _pathLink(segments[i], '/${segments.sublist(0, i + 1).join('/')}'),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _pathLink(String label, String path) => TextButton(
        // The folder the user is already in is no link.
        onPressed: path == _path ? null : () => _open(path),
        child: Text(label),
      );

  Widget _body() {
    final entries = _entries;
    final error = _error;
    // Every view is a scrollable list: a short one can't be dragged on
    // Android, which would make pull to refresh (and Retry) dead.
    if (error != null) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          const SizedBox(height: 80),
          Center(child: Text(error, textAlign: TextAlign.center)),
          const SizedBox(height: 16),
          Center(child: TextButton(onPressed: _load, child: const Text('Retry'))),
        ],
      );
    }
    if (entries == null) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: const [SizedBox(height: 240, child: Center(child: CircularProgressIndicator()))],
      );
    }
    if (entries.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: const [SizedBox(height: 80), Center(child: Text('This folder is empty'))],
      );
    }
    return ListView.builder(
      physics: const AlwaysScrollableScrollPhysics(),
      itemCount: entries.length,
      itemBuilder: (context, index) => _tile(entries[index]),
    );
  }

  Widget _tile(FileEntry entry) {
    final changed = formatDateTime(entry.modifiedAt);
    final kind = entry.isFile ? 'File' : 'Folder';
    final size = entry.isFile ? formatBytes(entry.sizeBytes) : 'Folder';
    return ListTile(
      leading: Icon(entry.isFile ? Icons.insert_drive_file_outlined : Icons.folder_outlined),
      // TalkBack reads "File server.properties, 1.2 KB, changed 2024-05-01
      // 12:34" instead of a bare name and a bare number.
      title: Semantics(
        label: '$kind ${entry.name}',
        excludeSemantics: true,
        child: Text(entry.name, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
      subtitle: Semantics(
        label: changed.isEmpty ? size : '$size, changed $changed',
        excludeSemantics: true,
        child: Text(
          changed.isEmpty ? size : '$size · $changed',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      onTap: entry.isFile ? () => _openFile(entry) : () => _open(joinPath(_path, entry.name)),
    );
  }
}

import 'package:flutter/material.dart';

import '../api_client.dart';
import '../credentials.dart';
import '../files.dart';
import '../format.dart';
import '../models.dart';
import '../widgets/dialogs.dart';
import 'file_editor_screen.dart';

enum _EntryAction { rename, delete }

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
  bool _busy = false; // a change (new folder, rename, delete) is on its way
  bool _confirming = false; // a confirmation dialog is up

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

  Future<void> _load({bool announceFailure = true}) async {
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
        // After a failed change the tab already shows that error, so a
        // second identical SnackBar would only repeat it.
        if (announceFailure) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
        }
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

  /// Why nothing may be called [name] next to the listing on screen. The
  /// server refuses a taken name too (it never replaces), but saying it here
  /// spares the round trip and the confusing error.
  String? _nameProblem(String name, {String? except}) {
    if (!isValidEntryName(name)) {
      return 'This name can\'t be used. It must not be empty or just spaces,'
          ' contain a slash, or be "." or "..".';
    }
    final taken = _entries?.any((entry) => entry.name == name && entry.name != except) ?? false;
    return taken ? 'Something with this name is already in this folder.' : null;
  }

  /// Asks for a name. The answer is null when cancelled; a name that
  /// [problemOf] rejects is never returned, so it never reaches the panel.
  Future<String?> _askName({
    required String title,
    required String confirmLabel,
    required String initial,
    required String? Function(String name) problemOf,
  }) {
    final field = GlobalKey<FormFieldState<String>>();
    return showDialog<String>(
      context: context,
      builder: (context) => appAlertDialog(
        context: context,
        title: Text(title),
        content: TextFormField(
          key: field,
          initialValue: initial,
          autofocus: true,
          autovalidateMode: AutovalidateMode.onUserInteraction,
          decoration: const InputDecoration(labelText: 'Name', errorMaxLines: 8),
          validator: (value) => problemOf((value ?? '').trim()),
          onFieldSubmitted: (value) {
            if (problemOf(value.trim()) == null) closeDialog(context, value.trim());
          },
        ),
        actions: [
          TextButton(onPressed: () => closeDialog(context), child: const Text('Cancel')),
          TextButton(
            onPressed: () {
              final state = field.currentState;
              if (state == null || !state.validate()) return;
              closeDialog(context, (state.value ?? '').trim());
            },
            child: Text(confirmLabel),
          ),
        ],
      ),
    );
  }

  Future<void> _newFolder() async {
    if (_busy || _confirming) return;
    final root = _path;
    // Set before the dialog: a same-frame second tap must not open another.
    setState(() => _confirming = true);
    final name = await _askName(title: 'New folder', confirmLabel: 'Create', initial: '', problemOf: _nameProblem);
    if (mounted) setState(() => _confirming = false);
    if (name == null || !mounted) return;
    await _change(
      () => _api.createFolder(widget.server.identifier, name, root),
      refused: 'The panel refused that name. Something with it may already exist.',
    );
  }

  Future<void> _rename(FileEntry entry) async {
    if (_busy || _confirming) return;
    final root = _path;
    setState(() => _confirming = true);
    final name = await _askName(
      title: 'Rename',
      confirmLabel: 'Rename',
      initial: entry.name,
      problemOf: (name) => name == entry.name ? 'Enter a different name.' : _nameProblem(name, except: entry.name),
    );
    if (mounted) setState(() => _confirming = false);
    if (name == null || name == entry.name || !mounted) return;
    await _change(
      () => _api.renameFile(widget.server.identifier, root, entry.name, name),
      refused: 'The panel refused the new name. Something with it may already exist.',
    );
  }

  Future<void> _delete(FileEntry entry) async {
    if (_busy || _confirming) return;
    final root = _path;
    // Set synchronously, before the dialog is up: a second same-frame tap
    // must not open a second dialog behind this one.
    setState(() => _confirming = true);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => appAlertDialog(
        context: context,
        // Always asks, and always names what will go.
        title: Text(entry.isFile ? 'Delete ${entry.name}?' : 'Delete the folder ${entry.name} and everything in it?'),
        content: const Text('This can\'t be undone.'),
        actions: [
          TextButton(onPressed: () => closeDialog(context, false), child: const Text('Cancel')),
          TextButton(
            onPressed: () => closeDialog(context, true),
            style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (mounted) setState(() => _confirming = false);
    // The screen can be popped while the dialog was up, and another change
    // could have started in the meantime. Never send a second request.
    if (confirmed != true || _busy || !mounted) return;
    await _change(
      () => _api.deleteFile(widget.server.identifier, root, entry.name),
      refused: 'The panel refused to delete it.',
    );
  }

  /// Runs one change, then refreshes the listing: whatever the panel did,
  /// the screen shows what is really there now.
  Future<void> _change(Future<void> Function() change, {required String refused}) async {
    if (_busy || !mounted) return;
    setState(() => _busy = true);
    String? failure;
    try {
      await change();
    } on ApiException catch (e) {
      // A rename onto a name that is taken comes back as 400: the server
      // refused, it did not replace.
      failure = e.statusCode == 400 ? refused : fileErrorMessage(e);
    }
    if (!mounted) return;
    setState(() => _busy = false);
    // Show the change error first: a dead network would otherwise wait for
    // another listing timeout before the user hears anything.
    if (failure != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(failure)));
    }
    await _load(announceFailure: failure == null);
  }

  /// Runs [action] unless the panel would take the entry's name for another
  /// one (it cuts spaces and invisible characters off the ends).
  void _ifReachable(FileEntry entry, VoidCallback action) {
    if (isValidEntryName(entry.name)) return action();
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
      content: Text('This name has spaces or hidden characters the panel can\'t handle. Use SFTP for it.'),
    ));
  }

  void _entryAction(FileEntry entry, _EntryAction action) =>
      _ifReachable(entry, () => action == _EntryAction.rename ? _rename(entry) : _delete(entry));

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
      child: LayoutBuilder(
        builder: (context, constraints) {
          final body = Column(
            children: [
              _pathBar(),
              Expanded(
                child: RefreshIndicator(onRefresh: _load, child: _body()),
              ),
            ],
          );
          // Same tree at every height, so opening the keyboard does not
          // rebuild the list and jump it back to the top. A short landscape
          // height still scrolls the whole tab so the path bar stays reachable.
          return SingleChildScrollView(
            child: SizedBox(
              height: constraints.maxHeight < 160 ? 160 : constraints.maxHeight,
              child: body,
            ),
          );
        },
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
        IconButton(
          icon: const Icon(Icons.create_new_folder_outlined),
          tooltip: 'New folder',
          // Without a listing there is no way to see which names are taken.
          onPressed: _entries == null || _busy || _confirming ? null : _newFolder,
        ),
      ],
    );
  }

  Widget _pathLink(String label, String path) => path == _path
      ? Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Text(label, style: const TextStyle(fontWeight: FontWeight.bold)),
        )
      : TextButton(
          onPressed: () => _open(path),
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
                Text(error, textAlign: TextAlign.center),
              ],
            ),
          ),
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
    final kind = entry.isSymlink ? 'Link' : (entry.isFile ? 'File' : 'Folder');
    final size = entry.isFile && !entry.isSymlink ? formatBytes(entry.sizeBytes) : kind;
    return ListTile(
      leading: Icon(entry.isSymlink
          ? Icons.link
          : entry.isFile
              ? Icons.insert_drive_file_outlined
              : Icons.folder_outlined),
      // TalkBack reads "File server.properties, 1.2 KB, changed 2024-05-01
      // 12:34" instead of a bare name and a bare number.
      title: Semantics(
        label: '$kind ${entry.name}',
        excludeSemantics: true,
        child: Text(entry.name),
      ),
      subtitle: Semantics(
        label: changed.isEmpty ? size : '$size, changed $changed',
        excludeSemantics: true,
        child: Text(changed.isEmpty ? size : '$size · $changed'),
      ),
      onTap: () => _ifReachable(
          entry, () => entry.isFile ? _openFile(entry) : _open(joinPath(_path, entry.name))),
      trailing: PopupMenuButton<(FileEntry, _EntryAction)>(
        tooltip: 'Actions for ${entry.name}',
        // The entry travels in the value, fixed when the menu opens. The list can
        // reload under an open menu, and this callback then belongs to whatever
        // entry sits in the row by then.
        onSelected: (picked) => _entryAction(picked.$1, picked.$2),
        itemBuilder: (context) => [
          PopupMenuItem(value: (entry, _EntryAction.rename), child: const Text('Rename')),
          PopupMenuItem(
            value: (entry, _EntryAction.delete),
            child: Text('Delete', style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ),
        ],
      ),
    );
  }
}

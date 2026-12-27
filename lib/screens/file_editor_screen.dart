import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../api_client.dart';
import '../credentials.dart';
import '../files.dart';
import '../models.dart';
import '../widgets/dialogs.dart';

/// One text file of the server in an editor. Nothing is ever written from a
/// read that failed or was refused, and before every save the file is read
/// again: one that changed on the server since it was opened asks first.
class FileEditorScreen extends StatefulWidget {
  final Credentials credentials;
  final PteroServer server;

  /// The file, from the server root: `/server.properties`.
  final String path;

  /// The size the listing reported. A file that is too large is never
  /// downloaded then.
  final int? sizeBytes;

  /// Called after every save that worked.
  final VoidCallback? onSaved;

  /// Overrides the API client, for widget tests (same role as the tabs').
  final PterodactylApiClient? apiClient;
  const FileEditorScreen({
    super.key,
    required this.credentials,
    required this.server,
    required this.path,
    this.sizeBytes,
    this.onSaved,
    this.apiClient,
  });

  @override
  State<FileEditorScreen> createState() => _FileEditorScreenState();
}

class _FileEditorScreenState extends State<FileEditorScreen> {
  late final PterodactylApiClient _api;
  // An injected apiClient is shared with the Files tab, so only a client
  // created here may be closed in dispose.
  late final bool _ownApiClient;
  final _controller = TextEditingController();
  // Same element in both save-error layouts, so a height change does not
  // drop focus and close the keyboard.
  final _editorKey = GlobalKey();
  TextFile? _file; // as read, or as last saved. Null until a full read arrived.
  TextFileProblem? _problem; // set when the file can't be edited
  String? _error; // a failed read, or a failed save
  bool _loading = true;
  bool _saving = false; // a save is on its way, or asking to overwrite
  // Bumped by every load, so a slow older read can't replace text the user
  // is already editing after a same-frame double tap on Retry.
  var _loadGeneration = 0;

  bool get _dirty => _file != null && _controller.text != _file!.text;

  @override
  void initState() {
    super.initState();
    _ownApiClient = widget.apiClient == null;
    _api = widget.apiClient ?? PterodactylApiClient(widget.credentials);
    _controller.addListener(_onEdited);
    _load();
  }

  @override
  void dispose() {
    _controller.removeListener(_onEdited);
    _controller.dispose();
    if (_ownApiClient) _api.close();
    super.dispose();
  }

  // Only the Save button and the back button depend on whether the text
  // changed, so a rebuild is all an edit has to cause.
  void _onEdited() => setState(() {});

  Future<void> _load() async {
    final generation = ++_loadGeneration;
    setState(() {
      _loading = true;
      _error = null;
      _problem = null;
    });
    // The listing already said this file is too large: don't download it.
    if ((widget.sizeBytes ?? 0) > maxEditFileBytes) {
      setState(() {
        _problem = TextFileProblem.tooLarge;
        _loading = false;
      });
      return;
    }
    try {
      final bytes = await _api.readFile(widget.server.identifier, widget.path);
      if (!mounted || generation != _loadGeneration) return;
      final result = decodeTextFile(bytes);
      if (result.file case final file?) _controller.text = file.text;
      setState(() {
        _file = result.file;
        _problem = result.problem;
        _loading = false;
      });
    } catch (e) {
      // A failed read leaves nothing to save: _file stays null.
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _error = switch (e) {
          // Links are listed as files, so one that points to a folder gets here.
          ApiException(statusCode: 400) => 'The panel can\'t open this as a file. It may be a link to a folder.',
          ApiException() => fileErrorMessage(e),
          _ => 'Something went wrong',
        };
        _loading = false;
      });
    }
  }

  Future<void> _save() async {
    final file = _file;
    // Nothing was read in full (still loading, a failed read, a refused
    // file): there is nothing here that may be written.
    if (file == null || _saving) return;
    // Set before the first await: a second tap in the same frame must not
    // send a second save.
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      var edited = _controller.text;
      var bytes = _encode(file, edited);
      // Read again first: the server or another user may have changed the
      // file since it was opened. A read that fails here stops the save.
      final onServer = await _api.readFile(widget.server.identifier, widget.path);
      if (!mounted) return;
      // The server already has this text (an earlier save whose answer was
      // lost): nothing left to write.
      if (!sameBytes(onServer, bytes)) {
        if (!sameBytes(onServer, file.bytes)) {
          // Not the file the user started from. Their call, not ours.
          final overwrite = await _askOverwrite();
          if (!overwrite) return; // keep editing: not a failure, no error row
          if (!mounted) return;
          // They said yes to what is on screen, so not to an older text.
          edited = _controller.text;
          bytes = _encode(file, edited);
        }
        await _api.writeFile(widget.server.identifier, widget.path, bytes);
      }
      if (!mounted) return;
      final saved = TextFile(
        text: decodeTextFile(bytes).file!.text, // _encode made sure of it
        // Kept from the file: a text of one line no longer shows its style.
        lineEnding: file.lineEnding,
        endsWithLineBreak: file.endsWithLineBreak,
        hasBom: file.hasBom,
        bytes: bytes,
      );
      // What is on the server now is the reference for the next save, and
      // the editor shows the text exactly as it was written, unless the user
      // kept typing while the save was on its way: that stays, still unsaved.
      setState(() => _file = saved);
      if (_controller.text == edited && edited != saved.text) {
        _controller.value = TextEditingValue(
          text: saved.text,
          selection: TextSelection.collapsed(offset: saved.text.length),
        );
      }
      widget.onSaved?.call();
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Saved')));
    } catch (e) {
      // The text stays on screen; the error row offers a Retry.
      if (!mounted) return;
      setState(() => _error = e is ApiException ? fileErrorMessage(e) : 'Something went wrong');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// The bytes to write for [edited]. The editor never writes a file it would
  /// not open again.
  Uint8List _encode(TextFile file, String edited) {
    final bytes = encodeTextFile(file, edited);
    switch (decodeTextFile(bytes).problem) {
      case null:
        return bytes;
      case TextFileProblem.tooLarge:
        throw ApiException('The file is now larger than 1 MB, so it can\'t be saved from here.');
      case TextFileProblem.binary || TextFileProblem.lineBreaks:
        throw ApiException('The text holds a character that does not belong in a text file.');
    }
  }

  Future<bool> _askOverwrite() async {
    final choice = await showDialog<bool>(
      context: context,
      builder: (context) => appAlertDialog(
        context: context,
        title: const Text('File changed on the server'),
        content: Text(
            '${baseName(widget.path)} is not the same as when you opened it. Overwrite it with what is on screen?'),
        actions: [
          TextButton(onPressed: () => closeDialog(context, false), child: const Text('Keep editing')),
          TextButton(
            onPressed: () => closeDialog(context, true),
            style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
            child: const Text('Overwrite'),
          ),
        ],
      ),
    );
    return choice == true;
  }

  Future<void> _confirmLeave() async {
    final discard = await showDialog<bool>(
      context: context,
      builder: (context) => appAlertDialog(
        context: context,
        title: const Text('Discard changes?'),
        content: Text('You changed ${baseName(widget.path)} and didn\'t save it.'),
        actions: [
          TextButton(onPressed: () => closeDialog(context, false), child: const Text('Keep editing')),
          TextButton(
            onPressed: () => closeDialog(context, true),
            style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
            child: const Text('Discard'),
          ),
        ],
      ),
    );
    if (discard == true && mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      // Leaving with unsaved changes asks first. In the middle of a save,
      // the back button does nothing until the save is over.
      canPop: !_dirty && !_saving,
      onPopInvokedWithResult: (didPop, _) async {
        if (!didPop && !_saving) await _confirmLeave();
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(baseName(widget.path)),
          actions: [
            if (_file != null)
              IconButton(
                tooltip: 'Save',
                // Disabled once the text on screen is what the server has.
                onPressed: _dirty && !_saving ? _save : null,
                icon: _saving
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.save_outlined),
              ),
          ],
        ),
        body: _body(),
      ),
    );
  }

  Widget _body() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    final problem = _problem;
    if (problem != null) {
      return ListView(
        children: [
          const SizedBox(height: 64),
          const Icon(Icons.description_outlined, size: 48),
          const SizedBox(height: 16),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 32),
            child: Text(textFileProblemText(problem), textAlign: TextAlign.center),
          ),
        ],
      );
    }
    final file = _file;
    if (file == null) {
      // The read failed. Nothing is on screen that could be saved.
      return ListView(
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
                Text(_error ?? 'Something went wrong', textAlign: TextAlign.center),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Center(child: TextButton(onPressed: _load, child: const Text('Retry'))),
        ],
      );
    }
    final editor = Semantics(
      key: _editorKey,
      label: 'File contents',
      child: TextField(
        controller: _controller,
        maxLines: null,
        expands: true,
        textAlignVertical: TextAlignVertical.top,
        keyboardType: TextInputType.multiline,
        // Config files hold passwords, and a corrected word breaks them.
        autocorrect: false,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: false,
        style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
        decoration: const InputDecoration(border: InputBorder.none, contentPadding: EdgeInsets.all(12)),
      ),
    );
    if (_error == null) {
      return Column(
        children: [
          Expanded(child: editor),
        ],
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxHeight < 480) {
          return SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _saveFailed(_error!),
                SizedBox(height: math.max(120.0, constraints.maxHeight - 80), child: editor),
              ],
            ),
          );
        }
        return Column(
          children: [
            _saveFailed(_error!),
            Expanded(child: editor),
          ],
        );
      },
    );
  }

  Widget _saveFailed(String message) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      liveRegion: true,
      container: true,
      child: Material(
        color: scheme.errorContainer,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
          child: Row(
            children: [
              Semantics(
                label: 'Error',
                child: Icon(Icons.error_outline, color: scheme.onErrorContainer, size: 20),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Could not save. $message',
                  style: TextStyle(color: scheme.onErrorContainer),
                ),
              ),
              TextButton(
                onPressed: _saving ? null : _save,
                style: TextButton.styleFrom(foregroundColor: scheme.onErrorContainer),
                child: const Text('Retry'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../api_client.dart';
import '../console_socket.dart';
import '../credentials.dart';
import '../models.dart';

// CSI sequences (ESC [ params final-byte, params cover 0x30-0x3F including
// the colon-separated RGB form) and OSC strings (ESC ] payload, ended by BEL
// or ST), then any other complete escape: ESC, intermediates 0x20-0x2F, one
// final byte 0x30-0x7E (charset picks like ESC ( B from tput sgr0, ESC 7/8).
final RegExp _ansiEscape = RegExp(r'\x1B(?:\[[0-9:;<=>?]*[ -/]*[@-~]|\][^\x07\x1B]*(?:\x07|\x1B\\)|[ -/]*[0-~])');

/// Strips ANSI escape sequences (the TTY color codes like `\x1B[33m` that
/// Paper/plugins print); the console renders plain text only.
String stripAnsiCodes(String line) => line.replaceAll(_ansiEscape, '');

class ConsoleTab extends StatefulWidget {
  final Credentials credentials;
  final PteroServer server;
  final TabController tabController;
  final PterodactylApiClient? apiClient;

  /// Overrides the socket the tab opens, for widget tests (same role as
  /// [apiClient]).
  final ConsoleSocket Function(PterodactylApiClient apiClient, String serverIdentifier)? socketFactory;

  /// Overrides the HTTP client behind the API client the tab creates itself,
  /// for widget tests (same role as [apiClient]); ignored when [apiClient] is
  /// given.
  final http.Client Function()? httpClientFactory;

  const ConsoleTab(
      {super.key,
      required this.credentials,
      required this.server,
      required this.tabController,
      this.apiClient,
      this.socketFactory,
      this.httpClientFactory});

  @override
  State<ConsoleTab> createState() => _ConsoleTabState();
}

/// The console asks to stay alive across tab switches: swiping to Overview
/// must not dispose the socket and wipe the output.
class _ConsoleTabState extends State<ConsoleTab> with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  late final PterodactylApiClient _api;
  // An injected apiClient is shared (ServerDetailScreen hands the same one to
  // both tabs), so only a client created here may be closed in dispose.
  late final bool _ownApiClient;
  ConsoleSocket? _socket;
  StreamSubscription<ConsoleEvent>? _subscription;
  Timer? _retryCountdown; // ticks the banner's "Reconnecting in Ns" down once per second
  final _lines = <String>[];
  bool _awaitingReplay = false;
  bool _scrollPending = false;
  final _commandController = TextEditingController();
  final _scrollController = ScrollController();
  // Same list when the banner appears, so the view stays on the newest line.
  final _listKey = GlobalKey();
  bool _connecting = false;
  bool _connected = false;
  String? _error;
  Duration? _retryIn; // set while the socket waits to reconnect on its own

  @override
  void initState() {
    super.initState();
    _ownApiClient = widget.apiClient == null;
    _api = widget.apiClient ?? PterodactylApiClient(widget.credentials, client: widget.httpClientFactory?.call());
    widget.tabController.addListener(_onTabChanged);
    if (widget.tabController.index == 1) _connect();
  }

  @override
  void dispose() {
    widget.tabController.removeListener(_onTabChanged);
    _retryCountdown?.cancel();
    // Teardown futures must not escape as unhandled async errors.
    unawaited(_subscription?.cancel().catchError((Object _) {}));
    unawaited(_socket?.dispose().catchError((Object _) {}));
    _commandController.dispose();
    _scrollController.dispose();
    if (_ownApiClient) _api.close();
    super.dispose();
  }

  void _onTabChanged() {
    if (widget.tabController.index == 1 && _socket == null && !_connecting) {
      _connect();
    }
  }

  Future<void> _connect() async {
    if (_connecting) return;
    setState(() {
      _connecting = true;
      _connected = false;
      _error = null;
    });
    final socket = widget.socketFactory?.call(_api, widget.server.identifier) ?? ConsoleSocket(_api, widget.server.identifier);
    _socket = socket;
    _subscription = socket.events.listen(_handleEvent);
    try {
      await socket.connect();
    } catch (e) {
      await _subscription?.cancel();
      await socket.dispose();
      _subscription = null;
      _socket = null;
      if (!mounted) return;
      final follow = _followingOutput();
      setState(() {
        _connecting = false;
        // Show the panel's own reason when there is one (revoked key, rate
        // limit, insecure console URL); ApiException messages are pinned to
        // never carry credentials or URLs. Anything else stays generic.
        _error = e is ApiException ? e.message : 'Could not connect to console';
      });
      if (follow) _scrollToBottom();
    }
  }

  void _handleEvent(ConsoleEvent event) {
    if (!mounted) return;
    switch (event) {
      case AuthSuccess(:final firstAuth):
        _retryCountdown?.cancel();
        final follow = _followingOutput();
        setState(() {
          // Keep the old lines if the socket drops before the replay arrives.
          if (firstAuth) _awaitingReplay = true;
          _connecting = false;
          _connected = true;
          _retryIn = null;
        });
        if (follow) _scrollToBottom();
      case TokenExpiring():
        // A routine in-place token refresh is not a reconnect: keep the
        // console and the command field as they are. The socket refuses
        // commands until re-authenticated (sendCommand returns false and the
        // field keeps the text), and a failed refresh still ends in
        // SocketClosed, which shows the banner below.
        break;
      case ConsoleOutput(:final line):
        // Follow new output only when the user is already at the bottom;
        // otherwise reading older lines would be impossible on a chatty server.
        final atBottom = _awaitingReplay ||
            !_scrollController.hasClients ||
            _scrollController.position.maxScrollExtent - _scrollController.position.pixels < 40;
        setState(() {
          if (_awaitingReplay) {
            _lines.clear();
            _awaitingReplay = false;
          }
          _lines.add(stripAnsiCodes(line));
          // Trim the oldest lines only while following the bottom: each line
          // removed above someone reading older output moves their text up
          // one line, so on a chatty server it would crawl out of view.
          // ponytail: past 2000 lines a reader gets the shift again.
          final cap = atBottom ? 500 : 2000;
          if (_lines.length > cap) _lines.removeRange(0, _lines.length - cap);
        });
        if (atBottom) _scrollToBottom();
      case SocketClosed():
        _retryCountdown?.cancel();
        final follow = _followingOutput();
        setState(() {
          _connecting = false;
          _connected = false;
          _retryIn = null;
        });
        if (follow) _scrollToBottom();
      case Reconnecting(:final delay):
        setState(() => _retryIn = delay);
        _startCountdown();
      default:
        break;
    }
  }

  /// Ticks [_retryIn] down once per second until the socket reconnects (or
  /// drops again, which schedules a new wait). Counts from elapsed periods
  /// (`timer.tick`), so skipped callbacks can't leave stale text, and stops at
  /// zero, where the socket's own retry may still be mid-handshake.
  void _startCountdown() {
    _retryCountdown?.cancel();
    final start = _retryIn;
    if (start == null) return;
    _retryCountdown = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) return timer.cancel();
      final left = start - Duration(seconds: timer.tick);
      setState(() => _retryIn = left > Duration.zero ? left : Duration.zero);
      if (left <= Duration.zero) timer.cancel();
    });
  }

  bool _followingOutput() =>
      !_scrollController.hasClients ||
      _scrollController.position.maxScrollExtent - _scrollController.position.pixels < 40;

  void _scrollToBottom() {
    // Frames can pause while the socket keeps delivering lines.
    if (_scrollPending) return;
    _scrollPending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollPending = false;
      if (mounted && _scrollController.hasClients) {
        _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
      }
    });
  }

  void _send() {
    final text = _commandController.text.trim();
    if (text.isEmpty || _socket == null) return;
    // Clear only when the socket actually took the command: if it dropped but
    // the close event hasn't been processed yet, the text stays in the field
    // so the command isn't lost.
    if (_socket!.sendCommand(text)) _commandController.clear();
  }

  void _reconnect() {
    if (_connecting) return;
    _retryCountdown?.cancel();
    // Teardown futures must not escape as unhandled async errors.
    unawaited(_subscription?.cancel().catchError((Object _) {}));
    unawaited(_socket?.dispose().catchError((Object _) {}));
    _socket = null;
    // As with automatic retries, keep the log until replacement output arrives.
    _retryIn = null;
    _connect();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context); // required by AutomaticKeepAliveClientMixin
    // _socket == null before the first attempt (tab swiped into view, not yet settled): no banner yet.
    final showBanner = _error != null || _retryIn != null || (_socket != null && !_connected && !_connecting);
    final banner = showBanner
        ? MaterialBanner(
            leading: Icon(
              _error != null ? Icons.error_outline : Icons.wifi_off,
              color: _error != null ? Theme.of(context).colorScheme.error : null,
            ),
            content: Text(_error ??
                (_retryIn != null
                    ? 'Connection lost. Reconnecting in ${_retryIn!.inSeconds}s…'
                    : 'Console disconnected')),
            actions: [
              TextButton(onPressed: _reconnect, child: Text(_retryIn != null ? 'Reconnect now' : 'Reconnect')),
            ],
          )
        : null;
    final output = _connecting && _lines.isEmpty
        ? const Center(child: CircularProgressIndicator())
        : Container(
            color: Colors.black,
            width: double.infinity,
            padding: const EdgeInsets.all(8),
            child: ListView.builder(
              key: _listKey,
              controller: _scrollController,
              itemCount: _lines.length,
              itemBuilder: (context, index) => Text(
                _lines[index],
                style: const TextStyle(color: Colors.greenAccent, fontFamily: 'monospace', fontSize: 12),
              ),
            ),
          );
    final commandBar = Padding(
      padding: const EdgeInsets.all(8),
      child: Row(
        children: [
          Expanded(
            // labelText would float a visual label; this gives TalkBack a
            // name without changing the look. The hint stays for sighted
            // users.
            child: Semantics(
              label: 'Console command',
              child: TextField(
                controller: _commandController,
                decoration: const InputDecoration(hintText: 'Enter command', border: OutlineInputBorder()),
                enabled: _connected,
                onSubmitted: (_) => _send(),
              ),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.send),
            tooltip: 'Send command',
            onPressed: _connected ? _send : null,
          ),
        ],
      ),
    );
    // The command bar stays put. A tall banner scrolls in its own area, at
    // most half the tab, so Reconnect cannot be swiped away for good. The
    // output list stays below it and keeps its own scroll.
    return Column(
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) => Column(
              children: [
                if (banner != null)
                  ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: constraints.maxHeight / 2),
                    child: SingleChildScrollView(child: banner),
                  ),
                Expanded(child: output),
              ],
            ),
          ),
        ),
        commandBar,
      ],
    );
  }
}

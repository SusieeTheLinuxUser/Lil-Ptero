import 'dart:async';

import 'package:flutter/material.dart';

import '../api_client.dart';
import '../credentials.dart';
import '../format.dart';
import '../models.dart';
import '../widgets/dialogs.dart';
import '../widgets/error_notice.dart';
import '../widgets/resource_gauge.dart';

class OverviewTab extends StatefulWidget {
  final Credentials credentials;
  final PteroServer server;

  /// Overrides the API client the tab polls, for widget tests (same role as
  /// the console tab's).
  final PterodactylApiClient? apiClient;
  const OverviewTab(
      {super.key, required this.credentials, required this.server, this.apiClient});

  @override
  State<OverviewTab> createState() => _OverviewTabState();
}

class _OverviewTabState extends State<OverviewTab> {
  late final PterodactylApiClient _api;
  // An injected apiClient is shared (ServerDetailScreen hands the same one to
  // both tabs), so only a client created here may be closed in dispose.
  late final bool _ownApiClient;
  Timer? _timer;
  ServerResources? _resources;
  String? _error;
  bool _busy = false;
  bool _confirming = false; // a confirmation dialog is up
  bool _polling = false;
  bool _refreshAfterPoll = false;
  Future<void>? _powerInFlight;

  @override
  void initState() {
    super.initState();
    _ownApiClient = widget.apiClient == null;
    _api = widget.apiClient ?? PterodactylApiClient(widget.credentials);
    _poll();
    _timer = Timer.periodic(const Duration(seconds: 4), (_) => _poll());
  }

  @override
  void dispose() {
    _timer?.cancel();
    if (_ownApiClient) {
      // Closing the client force-closes in-flight HTTP. A confirmed Stop
      // must still reach the panel if the user leaves while it is on its way.
      final pending = _powerInFlight;
      if (pending != null) {
        unawaited(pending.whenComplete(_api.close));
      } else {
        _api.close();
      }
    }
    super.dispose();
  }

  Future<void> _poll({bool afterPower = false}) async {
    // The 4 s timer keeps ticking while the app is backgrounded (the watcher's
    // foreground service runs in this same process), so skip the request unless
    // the app is actually in the foreground.
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (lifecycle != null && lifecycle != AppLifecycleState.resumed) return;
    if (_polling) {
      // An older poll may predate the action. Queue one fresh reading behind it.
      if (afterPower) _refreshAfterPoll = true;
      return;
    }
    _polling = true;
    try {
      final resources = await _api.getResources(widget.server.identifier);
      if (mounted) {
        setState(() {
          _resources = resources;
          _error = null;
        });
      }
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      _polling = false;
      if (_refreshAfterPoll && mounted) {
        _refreshAfterPoll = false;
        unawaited(_poll());
      }
    }
  }

  String _label(String signal) => signal[0].toUpperCase() + signal.substring(1);

  Future<void> _power(String signal) async {
    // The buttons disable on the next rebuild, but a second tap in the same
    // frame runs before that: without this guard it would send a second
    // power request. _confirming covers the confirmation-dialog window below,
    // so two taps can never open two stacked dialogs either.
    if (_busy || _confirming) return;
    if (signal == 'stop' || signal == 'restart' || signal == 'kill') {
      // Set synchronously, before the dialog is up: a second same-frame tap
      // must not push a second dialog behind this one.
      setState(() => _confirming = true);
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => appAlertDialog(
          context: context,
          title: Text('${_label(signal)} server?'),
          content: Text('Are you sure you want to $signal this server?'),
          actions: [
            TextButton(onPressed: () => closeDialog(context, false), child: const Text('Cancel')),
            TextButton(onPressed: () => closeDialog(context, true), child: Text(_label(signal))),
          ],
        ),
      );
      if (mounted) setState(() => _confirming = false);
      if (confirmed != true) return;
    }
    // The screen can be popped while the dialog was up — and another
    // invocation could have started its action in the meantime. Never send a
    // second power request for it.
    if (_busy || !mounted) return;
    setState(() => _busy = true);
    final future = () async {
      try {
        await _api.sendPower(widget.server.identifier, signal);
        if (mounted) await _poll();
      } on PanelTransportException {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text("The power action may have gone through. The status can take up to 20 seconds to update, so wait before trying again."),
        ));
        await _poll(afterPower: true);
      } on ApiException catch (e) {
        // The next successful stats poll must not erase a power failure.
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
      } finally {
        if (mounted) setState(() => _busy = false);
      }
    }();
    _powerInFlight = future;
    try {
      await future;
    } finally {
      if (identical(_powerInFlight, future)) _powerInFlight = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final resources = _resources;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: ErrorNotice(_error!),
          ),
        // No spinner next to an error: a server the panel refuses (e.g.
        // suspended) would otherwise spin forever under the error text and
        // look hung, when the poll underneath is what keeps retrying.
        if (resources == null && _error == null)
          const Center(child: CircularProgressIndicator())
        else if (resources != null) ...[
          Semantics(
            label: 'Server status: ${resources.currentState.name}',
            excludeSemantics: true,
            child: Chip(label: Text(resources.currentState.name.toUpperCase())),
          ),
          const SizedBox(height: 16),
          ResourceGauge(
            label: 'CPU',
            value: resources.cpuAbsolute / (widget.server.cpuLimitPercent > 0 ? widget.server.cpuLimitPercent : 100),
            valueLabel: '${resources.cpuAbsolute.toStringAsFixed(1)}%'
                '${widget.server.cpuLimitPercent > 0 ? ' / ${widget.server.cpuLimitPercent}%' : ''}',
          ),
          ResourceGauge(
            label: 'Memory',
            value: widget.server.memoryLimitMb == 0
                ? 0
                : resources.memoryBytes / (widget.server.memoryLimitMb * 1024 * 1024),
            valueLabel: formatBytes(resources.memoryBytes),
          ),
          ResourceGauge(
            label: 'Disk',
            value:
                widget.server.diskLimitMb == 0 ? 0 : resources.diskBytes / (widget.server.diskLimitMb * 1024 * 1024),
            valueLabel: formatBytes(resources.diskBytes),
          ),
          const SizedBox(height: 8),
          Text('Uptime: ${formatUptime(Duration(milliseconds: resources.uptimeMs))}'),
          const SizedBox(height: 24),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton(onPressed: _busy ? null : () => _power('start'), child: const Text('Start')),
              OutlinedButton(onPressed: _busy ? null : () => _power('restart'), child: const Text('Restart')),
              OutlinedButton(onPressed: _busy ? null : () => _power('stop'), child: const Text('Stop')),
              TextButton(
                onPressed: _busy ? null : () => _power('kill'),
                style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
                child: const Text('Kill'),
              ),
            ],
          ),
        ],
      ],
    );
  }
}

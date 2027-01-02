import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pterodactyl_mobile/api_client.dart';
import 'package:pterodactyl_mobile/credentials.dart';
import 'package:pterodactyl_mobile/models.dart';
import 'package:pterodactyl_mobile/screens/overview_tab.dart';

/// A mock HTTP client that records [close] calls, so tests can tell whether
/// the widget closed the API client it was given.
class _CloseTrackingClient extends MockClient {
  _CloseTrackingClient(super.handler);

  var closeCount = 0;

  @override
  void close() {
    closeCount++;
    super.close();
  }
}

void main() {
  const credentials = Credentials(panelUrl: 'https://panel.example.com', apiKey: 'test-only');

  String resourcesBody({String state = 'running', double cpu = 42.0}) => jsonEncode({
        'attributes': {
          'current_state': state,
          'resources': {
            'memory_bytes': 536870912, // 512 MB
            'cpu_absolute': cpu,
            'disk_bytes': 2147483648, // 2 GB
            'network_rx_bytes': 0,
            'network_tx_bytes': 0,
            'uptime': 61000,
          },
        },
      });

  /// Pumps the tab with a mock client. `onRequest` decides every response;
  /// ends the widget before the test finishes so the 4 s poll timer dies.
  Future<void> pumpOverview(
    WidgetTester tester, {
    required PteroServer server,
    required Future<http.Response> Function(http.Request request) onRequest,
  }) async {
    final api = PterodactylApiClient(credentials, client: MockClient(onRequest));
    addTearDown(api.close);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: OverviewTab(credentials: credentials, server: server, apiClient: api)),
    ));
    await tester.pump();
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
  }

  testWidgets('unlimited (0) limits show plain usage and a calm bar', (tester) async {
    const server = PteroServer(identifier: 'abc', name: 'Survival'); // all limits 0
    await pumpOverview(tester, server: server, onRequest: (_) async => http.Response(resourcesBody(), 200));
    await tester.pumpAndSettle();

    expect(find.text('42.0%'), findsOneWidget, reason: 'no limit suffix when the limit is 0');
    expect(find.text('512.0 MB'), findsOneWidget);
    expect(find.text('2.0 GB'), findsOneWidget);
    expect(find.text('Uptime: 1m 1s'), findsOneWidget);

    final bars = tester.widgetList<LinearProgressIndicator>(find.byType(LinearProgressIndicator)).toList();
    expect(bars, hasLength(3));
    expect(bars[0].value, 0.42, reason: 'CPU falls back to a 100% baseline when unlimited');
    expect(bars[1].value, 0.0, reason: 'an unlimited memory limit shows no fraction');
    expect(bars[2].value, 0.0, reason: 'an unlimited disk limit shows no fraction');
  });

  testWidgets("an out-of-range cpu_absolute doesn't print Infinity", (tester) async {
    const server = PteroServer(identifier: 'abc', name: 'Survival');
    // A number too big for a double (1e999) is valid JSON but decodes to
    // infinity, which jsonEncode refuses — so it goes in as a raw string.
    const body = '{"attributes":{"current_state":"running","resources":{'
        '"memory_bytes":536870912,"cpu_absolute":1e999,"disk_bytes":2147483648,'
        '"network_rx_bytes":0,"network_tx_bytes":0,"uptime":61000}}}';
    await pumpOverview(tester, server: server, onRequest: (_) async => http.Response(body, 200));
    await tester.pumpAndSettle();

    expect(find.textContaining('Infinity'), findsNothing);
    expect(find.text('0.0%'), findsOneWidget);
  });

  testWidgets('an offline server shows the OFFLINE chip', (tester) async {
    const server = PteroServer(identifier: 'abc', name: 'Survival');
    await pumpOverview(
      tester,
      server: server,
      onRequest: (_) async => http.Response(resourcesBody(state: 'offline'), 200),
    );
    await tester.pumpAndSettle();

    expect(find.text('OFFLINE'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('a suspended server reads as UNKNOWN without crashing', (tester) async {
    const server = PteroServer(identifier: 'abc', name: 'Survival');
    await pumpOverview(
      tester,
      server: server,
      onRequest: (_) async => http.Response(resourcesBody(state: 'suspended'), 200),
    );
    await tester.pumpAndSettle();

    expect(find.text('UNKNOWN'), findsOneWidget);
    expect(find.text('Start'), findsOneWidget); // the controls still render
  });

  testWidgets('power buttons are disabled while a power action runs', (tester) async {
    const server = PteroServer(identifier: 'abc', name: 'Survival');
    final powerGate = Completer<http.Response>();
    var powerRequests = 0;
    await pumpOverview(tester, server: server, onRequest: (request) async {
      if (request.method == 'POST') {
        powerRequests++;
        return powerGate.future;
      }
      return http.Response(resourcesBody(), 200);
    });
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(FilledButton, 'Start'));
    await tester.pump();

    expect(powerRequests, 1);
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Start')).onPressed, isNull);
    expect(tester.widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Restart')).onPressed, isNull);
    expect(tester.widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Stop')).onPressed, isNull);
    expect(tester.widget<TextButton>(find.widgetWithText(TextButton, 'Kill')).onPressed, isNull);

    powerGate.complete(http.Response('', 204));
    await tester.pumpAndSettle();

    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Start')).onPressed, isNotNull);
    expect(tester.widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Restart')).onPressed, isNotNull);
  });

  testWidgets('two Start taps in the same frame send only one power request', (tester) async {
    const server = PteroServer(identifier: 'abc', name: 'Survival');
    final powerGate = Completer<http.Response>();
    var powerRequests = 0;
    await pumpOverview(tester, server: server, onRequest: (request) async {
      if (request.method == 'POST') {
        powerRequests++;
        return powerGate.future;
      }
      return http.Response(resourcesBody(), 200);
    });
    await tester.pumpAndSettle();

    // No pump between the taps: both run against the same (still enabled)
    // button, before the _busy rebuild can disable it.
    await tester.tap(find.widgetWithText(FilledButton, 'Start'));
    await tester.tap(find.widgetWithText(FilledButton, 'Start'));
    await tester.pump();

    expect(powerRequests, 1);

    powerGate.complete(http.Response('', 204));
    await tester.pumpAndSettle();
  });

  testWidgets('two Stop invocations in the same frame open one dialog and send one stop request', (tester) async {
    const server = PteroServer(identifier: 'abc', name: 'Survival');
    final powerGate = Completer<http.Response>();
    var powerRequests = 0;
    await pumpOverview(tester, server: server, onRequest: (request) async {
      if (request.method == 'POST') {
        powerRequests++;
        return powerGate.future;
      }
      return http.Response(resourcesBody(), 200);
    });
    await tester.pumpAndSettle();

    // Two taps landing in the same frame (input queued behind a janky frame)
    // invoke onPressed twice before the first dialog's barrier is rendered;
    // calling the callback twice with no pump in between reproduces that.
    // The second invocation must be refused before it can push a second
    // dialog (on the old code both pushed one and confirming both sent two
    // stop requests).
    final onPressed = tester.widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Stop')).onPressed!;
    onPressed();
    onPressed();
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget,
        reason: 'a second same-frame tap must not open a second confirmation dialog');

    await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('Stop')));
    await tester.pumpAndSettle();

    expect(powerRequests, 1);

    powerGate.complete(http.Response('', 204));
    await tester.pumpAndSettle();
  });

  testWidgets('stopping asks for confirmation and cancel sends nothing', (tester) async {
    const server = PteroServer(identifier: 'abc', name: 'Survival');
    var powerRequests = 0;
    await pumpOverview(tester, server: server, onRequest: (request) async {
      if (request.method == 'POST') {
        powerRequests++;
        return http.Response('', 204);
      }
      return http.Response(resourcesBody(), 200);
    });
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(OutlinedButton, 'Stop'));
    await tester.pumpAndSettle();
    expect(find.text('Stop server?'), findsOneWidget);

    await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('Cancel')));
    await tester.pumpAndSettle();
    expect(powerRequests, 0);
    expect(find.text('Stop server?'), findsNothing);

    await tester.tap(find.widgetWithText(OutlinedButton, 'Stop'));
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('Stop')));
    await tester.pumpAndSettle();
    expect(powerRequests, 1);
  });

  for (final failure in [TimeoutException('timeout'), http.ClientException('connection lost')]) {
    testWidgets('power ${failure.runtimeType} warns and refreshes once without resending', (tester) async {
      const server = PteroServer(identifier: 'abc', name: 'Survival');
      final requests = <String>[];
      await pumpOverview(tester, server: server, onRequest: (request) async {
        requests.add(request.method);
        if (request.method == 'POST') throw failure;
        return http.Response(resourcesBody(state: requests.length == 1 ? 'offline' : 'running'), 200);
      });
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Start'));
      await tester.pumpAndSettle();

      expect(requests, ['GET', 'POST', 'GET']);
      expect(find.text('RUNNING'), findsOneWidget);
      expect(find.text("The power action may have gone through. The status can take up to 20 seconds to update, so wait before trying again."),
          findsOneWidget);
      expect(find.textContaining('Try again'), findsNothing);
    });
  }

  testWidgets('a power timeout queues a fresh reading behind an older poll', (tester) async {
    const server = PteroServer(identifier: 'abc', name: 'Survival');
    final oldPoll = Completer<http.Response>();
    var reads = 0;
    await pumpOverview(tester, server: server, onRequest: (request) async {
      if (request.method == 'POST') throw TimeoutException('timeout');
      if (++reads == 2) return oldPoll.future;
      return http.Response(resourcesBody(state: reads == 1 ? 'offline' : 'running'), 200);
    });
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 4));
    await tester.tap(find.widgetWithText(FilledButton, 'Start'));
    await tester.pumpAndSettle();
    expect(reads, 2);
    oldPoll.complete(http.Response(resourcesBody(state: 'offline'), 200));
    await tester.pump();
    await tester.pump();
    expect(reads, 3);
    expect(find.text('RUNNING'), findsOneWidget);
  });

  testWidgets('a failed power action shows the panel error and re-enables the buttons',
      (tester) async {
    const server = PteroServer(identifier: 'abc', name: 'Survival');
    await pumpOverview(tester, server: server, onRequest: (request) async {
      if (request.method == 'POST') return http.Response('busy', 409);
      return http.Response(resourcesBody(), 200);
    });
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 3));

    await tester.tap(find.widgetWithText(FilledButton, 'Start'));
    await tester.pumpAndSettle();

    // A successful stats poll doesn't mean the failed power action succeeded.
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(find.text('Request failed (409)'), findsOneWidget);
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Start')).onPressed, isNotNull,
        reason: 'a failed action must not leave the buttons stuck');
  });

  testWidgets('confirming a power dialog after the tab was disposed does not crash and sends nothing',
      (tester) async {
    const server = PteroServer(identifier: 'abc', name: 'Survival');
    var powerRequests = 0;
    final api = PterodactylApiClient(credentials, client: MockClient((request) async {
      if (request.method == 'POST') powerRequests++;
      return http.Response(resourcesBody(), 200);
    }));
    addTearDown(api.close);
    late Route<void> detailRoute;
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () {
              detailRoute = MaterialPageRoute(
                builder: (_) => Scaffold(body: OverviewTab(credentials: credentials, server: server, apiClient: api)),
              );
              Navigator.of(context).push(detailRoute);
            },
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(OutlinedButton, 'Stop'));
    await tester.pumpAndSettle();
    expect(find.text('Stop server?'), findsOneWidget);

    // Pop the detail route out from under the still-open dialog, disposing
    // the tab while showDialog's future is pending.
    final navigator = tester.state<NavigatorState>(find.byType(Navigator).first);
    navigator.removeRoute(detailRoute);
    await tester.pumpAndSettle();

    // Confirming now resolves the dialog with true after the state is gone.
    await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('Stop')));
    await tester.pumpAndSettle();
    expect(powerRequests, 0);
  });

  testWidgets('dispose does not close an injected api client', (tester) async {
    // ServerDetailScreen hands one shared client to both tabs: closing it here
    // would kill the console tab's socket.
    const server = PteroServer(identifier: 'abc', name: 'Survival');
    final httpClient = _CloseTrackingClient((_) async => http.Response(resourcesBody(), 200));
    final api = PterodactylApiClient(credentials, client: httpClient);
    addTearDown(api.close); // keep the closeCount assertion below honest
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: OverviewTab(credentials: credentials, server: server, apiClient: api)),
    ));
    await tester.pump();

    await tester.pumpWidget(const SizedBox.shrink()); // disposes the tab (and its poll timer)
    expect(httpClient.closeCount, 0, reason: 'an injected client is owned by the caller, not the tab');
  });

  testWidgets('polling pauses while the app is backgrounded and resumes on return', (tester) async {
    const server = PteroServer(identifier: 'abc', name: 'Survival');
    var requests = 0;
    await pumpOverview(tester, server: server, onRequest: (_) async {
      requests++;
      return http.Response(resourcesBody(), 200);
    });
    await tester.pumpAndSettle();
    final foregroundRequests = requests;
    expect(foregroundRequests, greaterThan(0));

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(seconds: 9)); // two 4 s timer ticks
    expect(requests, foregroundRequests, reason: 'no requests may go out while the app is paused');

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    addTearDown(() => tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
    await tester.pump(const Duration(seconds: 4)); // one more tick
    expect(requests, greaterThan(foregroundRequests), reason: 'polling resumes with the app');
  });

  testWidgets('each power button sends its own signal to this server\'s power endpoint', (tester) async {
    // The buttons are wired by hand: a swapped label or a wrong signal string
    // here would shut down the wrong server or send the wrong action.
    const server = PteroServer(identifier: 'abc', name: 'Survival');
    final power = <(String, String)>[]; // (path, signal) of every POST
    await pumpOverview(tester, server: server, onRequest: (request) async {
      if (request.method == 'POST') {
        power.add((request.url.path, (jsonDecode(request.body) as Map)['signal'] as String));
        return http.Response('', 204);
      }
      return http.Response(resourcesBody(), 200);
    });
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(FilledButton, 'Start')); // no confirmation for start
    await tester.pumpAndSettle();
    for (final entry in [(OutlinedButton, 'Restart'), (OutlinedButton, 'Stop'), (TextButton, 'Kill')]) {
      await tester.tap(find.widgetWithText(entry.$1, entry.$2));
      await tester.pumpAndSettle();
      await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text(entry.$2)));
      await tester.pumpAndSettle();
    }

    expect(power, [
      ('/api/client/servers/abc/power', 'start'),
      ('/api/client/servers/abc/power', 'restart'),
      ('/api/client/servers/abc/power', 'stop'),
      ('/api/client/servers/abc/power', 'kill'),
    ]);
  });

  testWidgets('a slow poll in flight skips the next tick instead of letting a stale answer win',
      (tester) async {
    const server = PteroServer(identifier: 'abc', name: 'Survival');
    var resourceRequests = 0;
    final slowGate = Completer<http.Response>();
    await pumpOverview(tester, server: server, onRequest: (request) async {
      if (request.url.path.endsWith('/resources')) {
        resourceRequests++;
        if (resourceRequests == 2) return slowGate.future; // poll 2 stays in flight
      }
      return http.Response(resourcesBody(), 200);
    });
    await tester.pumpAndSettle();
    expect(find.text('42.0%'), findsOneWidget);
    expect(resourceRequests, 1);

    await tester.pump(const Duration(seconds: 4)); // tick starts poll 2, which stays in flight
    expect(resourceRequests, 2);
    await tester.pump(const Duration(seconds: 4)); // the next tick must be skipped while poll 2 runs
    expect(resourceRequests, 2,
        reason: 'an overlapping poll would let the slower answer overwrite the newer gauges');

    slowGate.complete(http.Response(resourcesBody(cpu: 90.0), 200));
    await tester.pump();
    await tester.pump();
    expect(find.text('90.0%'), findsOneWidget);
  });
}

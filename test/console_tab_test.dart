import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pterodactyl_mobile/credentials.dart';
import 'package:pterodactyl_mobile/api_client.dart';
import 'package:pterodactyl_mobile/console_socket.dart';
import 'package:pterodactyl_mobile/models.dart';
import 'package:pterodactyl_mobile/screens/console_tab.dart';

/// A console socket with no I/O behind it: the test drives its [events]
/// directly, so widget tests never touch a real socket.
class _StubSocket extends ConsoleSocket {
  _StubSocket(super.apiClient, super.serverIdentifier);

  final _events = StreamController<ConsoleEvent>.broadcast();

  void emit(ConsoleEvent event) => _events.add(event);

  @override
  Stream<ConsoleEvent> get events => _events.stream;

  @override
  Future<void> connect() async {}

  @override
  Future<void> dispose() async {
    await _events.close();
  }

  @override
  bool sendCommand(String command) => true;
}

/// A stub socket that refuses every command, the way a real socket does when
/// it is no longer authenticated (e.g. dropped but the close event has not
/// been processed yet).
class _RejectingSocket extends _StubSocket {
  _RejectingSocket(super.apiClient, super.serverIdentifier);

  @override
  bool sendCommand(String command) => false;
}

/// A socket whose connect() always fails with a non-panel (transport) error,
/// to exercise the generic console error path.
class _FailingSocket extends ConsoleSocket {
  _FailingSocket(super.apiClient, super.serverIdentifier);

  @override
  Future<void> connect() async => throw StateError('test-only transport failure');
}

/// A socket whose connect() fails with a long panel message, so the banner
/// can grow past its half-tab height cap.
class _LongErrorSocket extends ConsoleSocket {
  _LongErrorSocket(super.apiClient, super.serverIdentifier);

  @override
  Future<void> connect() async => throw ApiException(
        'The panel refused the console because this account cannot open it. '
        'The message is long enough to wrap past the banner height cap on a '
        'short landscape screen with large text, so Reconnect has to stay reachable.',
      );
}

/// A socket whose dispose() always fails, to prove teardown errors stay handled.
class _ThrowingDisposeSocket extends _StubSocket {
  _ThrowingDisposeSocket(super.apiClient, super.serverIdentifier);

  @override
  Future<void> dispose() async => throw StateError('test-only dispose failure');
}

/// A mock HTTP client that records [close] calls, so tests can tell whether
/// the widget closed the API client it was given. Like a real client, it
/// refuses requests after close.
class _CloseTrackingClient extends MockClient {
  _CloseTrackingClient(super.handler);

  var closeCount = 0;
  var _closed = false;

  @override
  void close() {
    closeCount++;
    _closed = true;
    super.close();
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    if (_closed) throw StateError('Cannot use a client after close()');
    return super.send(request);
  }
}

void main() {
  testWidgets('rapid reconnect taps do not dispose the new connection', (tester) async {
    final response = Completer<http.Response>();
    var requests = 0;
    final client = MockClient((_) async {
      if (++requests == 1) return http.Response('', 401);
      return response.future;
    });
    await tester.pumpWidget(MaterialApp(
      home: DefaultTabController(
        length: 2,
        initialIndex: 1,
        child: Builder(builder: (context) {
          return Scaffold(
            body: ConsoleTab(
              credentials: const Credentials(panelUrl: 'https://panel.example.com', apiKey: 'test-only'),
              apiClient: PterodactylApiClient(
                const Credentials(panelUrl: 'https://panel.example.com', apiKey: 'test-only'),
                client: client,
              ),
              server: const PteroServer(identifier: 'abc', name: 'Test'),
              tabController: DefaultTabController.of(context),
            ),
          );
        }),
      ),
    ));
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    expect(requests, 1);
    // A 401 from the panel carries its own message into the banner.
    expect(find.text('Invalid API key'), findsOneWidget);

    // Both taps arrive before the next frame removes the reconnect button.
    await tester.tap(find.text('Reconnect'));
    await tester.tap(find.text('Reconnect'));
    await tester.pump();
    expect(requests, 2);
    // A live attempt reports this invalid URL; a disposed attempt silently
    // returns after the lookup, leaving the UI stuck on its spinner.
    response.complete(http.Response('{"data":{"token":"test-token","socket":"invalid"}}', 200));
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    expect(find.text('Panel returned an insecure console URL'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a rate-limited console shows the panel error, not a generic one', (tester) async {
    final api = PterodactylApiClient(
      const Credentials(panelUrl: 'https://panel.example.com', apiKey: 'test-only'),
      client: MockClient((_) async => http.Response('', 429)),
    );
    addTearDown(api.close);
    await tester.pumpWidget(MaterialApp(
      home: DefaultTabController(
        length: 2,
        initialIndex: 1,
        child: Builder(builder: (context) {
          return Scaffold(
            body: ConsoleTab(
              credentials: const Credentials(panelUrl: 'https://panel.example.com', apiKey: 'test-only'),
              apiClient: api,
              server: const PteroServer(identifier: 'abc', name: 'Test'),
              tabController: DefaultTabController.of(context),
            ),
          );
        }),
      ),
    ));
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    expect(
        find.text('Panel is rate limiting requests. Please wait and try again.'), findsOneWidget);
    expect(find.text('Could not connect to console'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a non-panel connect failure keeps the generic console error', (tester) async {
    final api = PterodactylApiClient(
      const Credentials(panelUrl: 'https://panel.example.com', apiKey: 'test-only'),
      client: MockClient((_) async => http.Response('', 500)),
    );
    addTearDown(api.close);
    await tester.pumpWidget(MaterialApp(
      home: DefaultTabController(
        length: 2,
        initialIndex: 1,
        child: Builder(builder: (context) {
          return Scaffold(
            body: ConsoleTab(
              credentials: const Credentials(panelUrl: 'https://panel.example.com', apiKey: 'test-only'),
              apiClient: api,
              server: const PteroServer(identifier: 'abc', name: 'Test'),
              tabController: DefaultTabController.of(context),
              socketFactory: (api, identifier) => _FailingSocket(api, identifier),
            ),
          );
        }),
      ),
    ));
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    expect(find.text('Could not connect to console'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('the reconnect banner counts down once per second', (tester) async {
    final api = PterodactylApiClient(
      const Credentials(panelUrl: 'https://panel.example.com', apiKey: 'test-only'),
      client: MockClient((_) async => http.Response('', 500)), // never called by the stub
    );
    final socket = _StubSocket(api, 'abc');
    await tester.pumpWidget(MaterialApp(
      home: DefaultTabController(
        length: 2,
        initialIndex: 1,
        child: Builder(builder: (context) {
          return Scaffold(
            body: ConsoleTab(
              credentials: const Credentials(panelUrl: 'https://panel.example.com', apiKey: 'test-only'),
              apiClient: api,
              server: const PteroServer(identifier: 'abc', name: 'Test'),
              tabController: DefaultTabController.of(context),
              socketFactory: (_, _) => socket,
            ),
          );
        }),
      ),
    ));
    await tester.pump(); // the stub connect() completes: connecting, spinner shown
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    socket.emit(const AuthSuccess());
    await tester.pump(); // delivers the event, schedules the frame
    await tester.pump(); // renders the connected console
    expect(find.byType(CircularProgressIndicator), findsNothing);

    // The panel drops the connection: the banner appears and ticks down.
    socket.emit(const SocketClosed());
    socket.emit(const Reconnecting(Duration(seconds: 4)));
    await tester.pump(); // delivers the events, schedules the frame
    await tester.pump(); // renders the banner
    expect(find.textContaining('Reconnecting in 4s'), findsOneWidget);

    await tester.pump(const Duration(seconds: 1));
    expect(find.textContaining('Reconnecting in 3s'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    expect(find.textContaining('Reconnecting in 2s'), findsOneWidget);

    // The retry lands: the banner goes away and no stale tick brings it back.
    socket.emit(const AuthSuccess());
    await tester.pump(); // delivers the event, schedules the frame
    await tester.pump(); // renders without the banner
    expect(find.byType(MaterialBanner), findsNothing);
    await tester.pump(const Duration(seconds: 5));
    expect(find.byType(MaterialBanner), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('no disconnected banner before the first connect attempt', (tester) async {
    // A swipe builds the Console page while the tab index is still 0.
    await tester.pumpWidget(MaterialApp(
      home: DefaultTabController(
        length: 2,
        child: Builder(builder: (context) {
          return Scaffold(
            body: ConsoleTab(
              credentials: const Credentials(panelUrl: 'https://panel.example.com', apiKey: 'test-only'),
              apiClient: PterodactylApiClient(
                const Credentials(panelUrl: 'https://panel.example.com', apiKey: 'test-only'),
                client: MockClient((_) async => http.Response('', 500)),
              ),
              server: const PteroServer(identifier: 'abc', name: 'Test'),
              tabController: DefaultTabController.of(context),
            ),
          );
        }),
      ),
    ));
    expect(find.text('Console disconnected'), findsNothing);
    expect(find.text('Reconnect'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('dispose does not close an injected api client', (tester) async {
    // ServerDetailScreen hands one shared client to both tabs: closing it here
    // would kill the other tab's polling.
    final httpClient = _CloseTrackingClient((_) async => http.Response('', 500));
    final api = PterodactylApiClient(
      const Credentials(panelUrl: 'https://panel.example.com', apiKey: 'test-only'),
      client: httpClient,
    );
    addTearDown(api.close); // keep the closeCount assertion below honest
    final socket = _StubSocket(api, 'abc');
    await tester.pumpWidget(MaterialApp(
      home: DefaultTabController(
        length: 2,
        initialIndex: 1,
        child: Builder(builder: (context) {
          return Scaffold(
            body: ConsoleTab(
              credentials: const Credentials(panelUrl: 'https://panel.example.com', apiKey: 'test-only'),
              apiClient: api,
              server: const PteroServer(identifier: 'abc', name: 'Test'),
              tabController: DefaultTabController.of(context),
              socketFactory: (_, _) => socket,
            ),
          );
        }),
      ),
    ));
    await tester.pump();

    await tester.pumpWidget(const SizedBox.shrink()); // disposes the tab
    expect(httpClient.closeCount, 0, reason: 'an injected client is owned by the caller, not the tab');
  });

  testWidgets('dispose closes the api client the tab created itself', (tester) async {
    PterodactylApiClient? ownedApi;
    final sockets = <_StubSocket>[];
    final httpClient = _CloseTrackingClient((_) async => http.Response('{"data":[]}', 200));
    await tester.pumpWidget(MaterialApp(
      home: DefaultTabController(
        length: 2,
        initialIndex: 1,
        child: Builder(builder: (context) {
          return Scaffold(
            body: ConsoleTab(
              credentials: const Credentials(panelUrl: 'https://panel.example.com', apiKey: 'test-only'),
              // no apiClient: the tab creates and owns one
              httpClientFactory: () => httpClient,
              server: const PteroServer(identifier: 'abc', name: 'Test'),
              tabController: DefaultTabController.of(context),
              socketFactory: (api, identifier) {
                ownedApi = api;
                final socket = _StubSocket(api, identifier);
                sockets.add(socket);
                return socket;
              },
            ),
          );
        }),
      ),
    ));
    await tester.pump();
    final api = ownedApi;
    expect(api, isNotNull);

    await tester.pumpWidget(const SizedBox.shrink()); // disposes the tab
    // Closure proven independently of any error message: the tab closed the
    // HTTP client it created.
    expect(httpClient.closeCount, 1);
    // Separate check: a request on the closed client fails before any network
    // I/O (the http package's "already closed" StateError), which surfaces as
    // the generic unreachable-panel message — not as an HTTP status.
    await expectLater(
      api!.listServers(),
      throwsA(isA<ApiException>().having(
          (e) => e.message, 'message', 'Could not reach panel. Check your connection and try again.')),
    );
  });

  testWidgets('a command the socket accepts clears the field', (tester) async {
    final api = PterodactylApiClient(
      const Credentials(panelUrl: 'https://panel.example.com', apiKey: 'test-only'),
      client: MockClient((_) async => http.Response('', 500)),
    );
    addTearDown(api.close);
    final socket = _StubSocket(api, 'abc');
    await tester.pumpWidget(MaterialApp(
      home: DefaultTabController(
        length: 2,
        initialIndex: 1,
        child: Builder(builder: (context) {
          return Scaffold(
            body: ConsoleTab(
              credentials: const Credentials(panelUrl: 'https://panel.example.com', apiKey: 'test-only'),
              apiClient: api,
              server: const PteroServer(identifier: 'abc', name: 'Test'),
              tabController: DefaultTabController.of(context),
              socketFactory: (_, _) => socket,
            ),
          );
        }),
      ),
    ));
    await tester.pump();
    socket.emit(const AuthSuccess());
    await tester.pump(); // delivers the event, schedules the frame
    await tester.pump(); // renders the connected console
    await tester.enterText(find.byType(TextField), 'say hi');
    await tester.tap(find.byIcon(Icons.send));
    await tester.pump();
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a command the socket refuses stays in the field instead of being lost', (tester) async {
    final api = PterodactylApiClient(
      const Credentials(panelUrl: 'https://panel.example.com', apiKey: 'test-only'),
      client: MockClient((_) async => http.Response('', 500)),
    );
    addTearDown(api.close);
    final socket = _RejectingSocket(api, 'abc');
    await tester.pumpWidget(MaterialApp(
      home: DefaultTabController(
        length: 2,
        initialIndex: 1,
        child: Builder(builder: (context) {
          return Scaffold(
            body: ConsoleTab(
              credentials: const Credentials(panelUrl: 'https://panel.example.com', apiKey: 'test-only'),
              apiClient: api,
              server: const PteroServer(identifier: 'abc', name: 'Test'),
              tabController: DefaultTabController.of(context),
              socketFactory: (_, _) => socket,
            ),
          );
        }),
      ),
    ));
    await tester.pump();
    socket.emit(const AuthSuccess());
    await tester.pump(); // delivers the event, schedules the frame
    await tester.pump(); // renders the connected console
    await tester.enterText(find.byType(TextField), 'say hi');
    await tester.tap(find.byIcon(Icons.send));
    await tester.pump();
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, 'say hi',
        reason: 'a command the socket could not take must stay in the field so the user can retry');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('ANSI escape sequences are stripped from console lines', () {
    expect(stripAnsiCodes('\x1B[33m[12:00:01 WARN]: watch out\x1B[m'), '[12:00:01 WARN]: watch out');
    expect(stripAnsiCodes('\x1B[1;32mStarting server\x1B[0m'), 'Starting server');
    expect(stripAnsiCodes('\x1B[38:2::255:0:0mred\x1B[0m'), 'red'); // colon-separated RGB params
    expect(stripAnsiCodes('\x1B]0;Server title\x07Ready'), 'Ready'); // OSC string, BEL-terminated
    expect(stripAnsiCodes('\x1B]2;title\x1B\\Done'), 'Done'); // OSC string, ST-terminated
    expect(stripAnsiCodes('\x1B(BReady \x1B[0m\x1B7ok\x1B8'), 'Ready ok'); // tput sgr0 charset pick, save/restore cursor
    expect(stripAnsiCodes('plain line'), 'plain line');
  });

  testWidgets('switching tabs keeps the console socket and its output alive', (tester) async {
    final api = PterodactylApiClient(
      const Credentials(panelUrl: 'https://panel.example.com', apiKey: 'test-only'),
      client: MockClient((_) async => http.Response('', 500)),
    );
    addTearDown(api.close);
    var socketCount = 0;
    final sockets = <_StubSocket>[];
    late TabController controller;
    await tester.pumpWidget(MaterialApp(
      home: DefaultTabController(
        length: 2,
        initialIndex: 1,
        child: Builder(builder: (context) {
          controller = DefaultTabController.of(context);
          return Scaffold(
            body: TabBarView(
              children: [
                const Center(child: Text('overview page')),
                ConsoleTab(
                  credentials: const Credentials(panelUrl: 'https://panel.example.com', apiKey: 'test-only'),
                  apiClient: api,
                  server: const PteroServer(identifier: 'abc', name: 'Test'),
                  tabController: controller,
                  socketFactory: (api, identifier) {
                    socketCount++;
                    final socket = _StubSocket(api, identifier);
                    sockets.add(socket);
                    return socket;
                  },
                ),
              ],
            ),
          );
        }),
      ),
    ));
    await tester.pump();
    expect(socketCount, 1);

    final socket = sockets.single;
    socket.emit(const AuthSuccess());
    socket.emit(const ConsoleOutput('hello from the server'));
    await tester.pump();
    await tester.pump();
    expect(find.text('hello from the server'), findsOneWidget);

    // Swipe to Overview and back: the State (and its socket) must survive.
    controller.animateTo(0);
    await tester.pumpAndSettle();
    controller.animateTo(1);
    await tester.pumpAndSettle();

    expect(socketCount, 1, reason: 'switching tabs must not open a new socket');
    expect(find.text('hello from the server'), findsOneWidget,
        reason: 'the output must survive the tab switch');

    // A reconnect can drop again before Wings sends any history.
    socket.emit(const SocketClosed());
    socket.emit(const AuthSuccess(firstAuth: true));
    socket.emit(const SocketClosed());
    await tester.pumpAndSettle();
    expect(find.text('hello from the server'), findsOneWidget);
    socket.emit(const AuthSuccess(firstAuth: true));
    socket.emit(const ConsoleOutput('replayed line'));
    socket.emit(const AuthSuccess()); // token renewal on the same connection
    socket.emit(const ConsoleOutput('live line'));
    await tester.pumpAndSettle();
    expect(find.text('hello from the server'), findsNothing);
    expect(find.text('replayed line'), findsOneWidget);
    expect(find.text('live line'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  Future<List<_StubSocket>> pumpConsole(WidgetTester tester) async {
    const credentials = Credentials(panelUrl: 'https://panel.example.com', apiKey: 'test-only');
    final sockets = <_StubSocket>[];
    await tester.pumpWidget(MaterialApp(
      home: DefaultTabController(
        length: 2,
        initialIndex: 1,
        child: Builder(builder: (context) {
          return Scaffold(
            body: ConsoleTab(
              credentials: credentials,
              server: const PteroServer(identifier: 'abc', name: 'Test'),
              tabController: DefaultTabController.of(context),
              socketFactory: (api, identifier) {
                final socket = _StubSocket(api, identifier);
                sockets.add(socket);
                return socket;
              },
            ),
          );
        }),
      ),
    ));
    sockets.single.emit(const AuthSuccess(firstAuth: true));
    await tester.pump();
    await tester.pump();
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    return sockets;
  }

  testWidgets('manual reconnect keeps the log until replay and replaces it once', (tester) async {
    final sockets = await pumpConsole(tester);
    sockets.single.emit(const ConsoleOutput('old line'));
    sockets.single.emit(const ConsoleOutput('shared line'));
    sockets.single.emit(const SocketClosed());
    await tester.pumpAndSettle();

    await tester.tap(find.text('Reconnect'));
    await tester.pump();
    expect(sockets, hasLength(2));
    expect(find.text('old line'), findsOneWidget);
    sockets.last.emit(const AuthSuccess(firstAuth: true));
    await tester.pump();
    expect(find.text('old line'), findsOneWidget);

    sockets.last.emit(const ConsoleOutput('shared line'));
    sockets.last.emit(const ConsoleOutput('new line'));
    await tester.pumpAndSettle();
    expect(find.text('old line'), findsNothing);
    expect(find.text('shared line'), findsOneWidget);
    expect(find.text('new line'), findsOneWidget);
  });

  testWidgets('a full replay in one frame returns a scrolled-up console to the newest line', (tester) async {
    final socket = (await pumpConsole(tester)).single;
    for (var i = 0; i < 200; i++) {
      socket.emit(ConsoleOutput('old line $i'));
    }
    await tester.pumpAndSettle();
    final controller = tester.widget<ListView>(find.byType(ListView)).controller!;
    expect(controller.offset, greaterThan(40));
    controller.jumpTo(0);
    socket.emit(const SocketClosed());
    await tester.pumpAndSettle();
    expect(controller.offset, 0);

    // All lines arrive before layout can shrink the old scroll extent.
    socket.emit(const AuthSuccess(firstAuth: true));
    for (var i = 0; i < 200; i++) {
      socket.emit(ConsoleOutput('replay line $i'));
    }
    await tester.pumpAndSettle();
    expect(controller.position.maxScrollExtent, greaterThan(40));
    expect(controller.offset, controller.position.maxScrollExtent);
    expect(find.text('replay line 199'), findsOneWidget);
  });

  testWidgets('a burst before the next frame queues only one scroll to the newest line', (tester) async {
    final socket = (await pumpConsole(tester)).single;
    final controller = tester.widget<ListView>(find.byType(ListView)).controller!;
    socket.emit(const ConsoleOutput('first'));
    await tester.idle(); // deliver the event without drawing a frame

    // Place a marker between the first and later lines' callbacks. A second
    // jump in the same frame would undo the move back to the top.
    double? firstJump;
    tester.binding.addPostFrameCallback((_) {
      firstJump = controller.offset;
      controller.jumpTo(0);
    });
    for (var i = 0; i < 100; i++) {
      socket.emit(ConsoleOutput('line $i'));
    }
    await tester.idle();
    await tester.pump();
    expect(firstJump, greaterThan(0));
    expect(firstJump, controller.position.maxScrollExtent);
    expect(controller.offset, 0);

    controller.jumpTo(controller.position.maxScrollExtent);
    socket.emit(const ConsoleOutput('next frame'));
    await tester.pump();
    await tester.pump();
    expect(controller.offset, controller.position.maxScrollExtent);
  });

  testWidgets('new lines auto-scroll only while the user is at the bottom', (tester) async {
    final api = PterodactylApiClient(
      const Credentials(panelUrl: 'https://panel.example.com', apiKey: 'test-only'),
      client: MockClient((_) async => http.Response('', 500)),
    );
    addTearDown(api.close);
    final socket = _StubSocket(api, 'abc');
    await tester.pumpWidget(MaterialApp(
      home: DefaultTabController(
        length: 2,
        initialIndex: 1,
        child: Builder(builder: (context) {
          return Scaffold(
            body: ConsoleTab(
              credentials: const Credentials(panelUrl: 'https://panel.example.com', apiKey: 'test-only'),
              apiClient: api,
              server: const PteroServer(identifier: 'abc', name: 'Test'),
              tabController: DefaultTabController.of(context),
              socketFactory: (_, _) => socket,
            ),
          );
        }),
      ),
    ));
    await tester.pump();
    socket.emit(const AuthSuccess());
    for (var i = 0; i < 100; i++) {
      socket.emit(ConsoleOutput('line $i'));
    }
    await tester.pump();
    await tester.pump(); // the post-frame scroll lands

    double bottom() =>
        tester.widget<ListView>(find.byType(ListView)).controller!.position.pixels;
    final maxExtent =
        tester.widget<ListView>(find.byType(ListView)).controller!.position.maxScrollExtent;
    expect(bottom(), maxExtent, reason: 'while at the bottom, new lines keep the view pinned');

    // Scroll up to read older lines; a new line must not yank the view down.
    await tester.drag(find.byType(ListView), const Offset(0, 300));
    await tester.pump();
    final scrolledUp = bottom();
    expect(scrolledUp, lessThan(maxExtent));
    socket.emit(const ConsoleOutput('line 31'));
    await tester.pump();
    await tester.pump();
    expect(bottom(), scrolledUp, reason: 'scrolled up, a new line must not auto-scroll');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a full console does not drop the lines a scrolled-up reader is looking at', (tester) async {
    final api = PterodactylApiClient(
      const Credentials(panelUrl: 'https://panel.example.com', apiKey: 'test-only'),
      client: MockClient((_) async => http.Response('', 500)),
    );
    addTearDown(api.close);
    final socket = _StubSocket(api, 'abc');
    await tester.pumpWidget(MaterialApp(
      home: DefaultTabController(
        length: 2,
        initialIndex: 1,
        child: Builder(builder: (context) {
          return Scaffold(
            body: ConsoleTab(
              credentials: const Credentials(panelUrl: 'https://panel.example.com', apiKey: 'test-only'),
              apiClient: api,
              server: const PteroServer(identifier: 'abc', name: 'Test'),
              tabController: DefaultTabController.of(context),
              socketFactory: (_, _) => socket,
            ),
          );
        }),
      ),
    ));
    await tester.pump();
    socket.emit(const AuthSuccess());
    for (var i = 0; i < 500; i++) {
      socket.emit(ConsoleOutput('line $i'));
    }
    await tester.pump();
    await tester.pump(); // the post-frame scroll lands

    ScrollController controller() => tester.widget<ListView>(find.byType(ListView)).controller!;

    // Scroll to the oldest line to read it; a chatty server keeps printing.
    controller().jumpTo(0);
    await tester.pump();
    expect(find.text('line 0'), findsOneWidget);
    for (var i = 500; i < 510; i++) {
      socket.emit(ConsoleOutput('line $i'));
    }
    await tester.pump();
    await tester.pump();
    expect(find.text('line 0'), findsOneWidget, reason: 'the line being read must not be trimmed away');
    expect(controller().position.pixels, 0);

    // Back at the bottom, trimming to 500 lines resumes.
    // A lazy list only estimates its end until the last rows are laid out, so
    // jump again until the position really sits at the bottom.
    for (var i = 0; i < 5 && controller().position.extentAfter > 0; i++) {
      controller().jumpTo(controller().position.maxScrollExtent);
      await tester.pump();
    }
    expect(controller().position.extentAfter, 0);
    socket.emit(const ConsoleOutput('line 510'));
    await tester.pumpAndSettle();
    controller().jumpTo(0);
    await tester.pump();
    expect(find.text('line 0'), findsNothing);
    expect(find.text('line 10'), findsNothing);
    expect(find.text('line 11'), findsOneWidget, reason: 'the newest 500 lines (11-510) are kept');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a token refresh keeps the console and the command field as they are', (tester) async {
    final api = PterodactylApiClient(
      const Credentials(panelUrl: 'https://panel.example.com', apiKey: 'test-only'),
      client: MockClient((_) async => http.Response('', 500)),
    );
    addTearDown(api.close);
    final socket = _StubSocket(api, 'abc');
    await tester.pumpWidget(MaterialApp(
      home: DefaultTabController(
        length: 2,
        initialIndex: 1,
        child: Builder(builder: (context) {
          return Scaffold(
            body: ConsoleTab(
              credentials: const Credentials(panelUrl: 'https://panel.example.com', apiKey: 'test-only'),
              apiClient: api,
              server: const PteroServer(identifier: 'abc', name: 'Test'),
              tabController: DefaultTabController.of(context),
              socketFactory: (_, _) => socket,
            ),
          );
        }),
      ),
    ));
    await tester.pump();
    socket.emit(const AuthSuccess());
    socket.emit(const ConsoleOutput('hello from the server'));
    await tester.pump(); // delivers the events, schedules the frame
    await tester.pump(); // renders the connected console
    expect(find.text('hello from the server'), findsOneWidget);

    // Routine in-place token renewal: the console must not turn into a
    // spinner and the command field must stay enabled.
    socket.emit(const TokenExpiring());
    await tester.pump();
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('hello from the server'), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).enabled, isTrue);
    expect(find.byType(MaterialBanner), findsNothing);

    // Re-auth on the same socket keeps everything connected.
    socket.emit(const AuthSuccess());
    await tester.pump();
    await tester.pump();
    expect(find.text('hello from the server'), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).enabled, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('swiping away and back to the console tab retries a failed connection', (tester) async {
    final api = PterodactylApiClient(
      const Credentials(panelUrl: 'https://panel.example.com', apiKey: 'test-only'),
      client: MockClient((_) async => http.Response('', 500)),
    );
    addTearDown(api.close);
    var sockets = 0;
    late TabController controller;
    await tester.pumpWidget(MaterialApp(
      home: DefaultTabController(
        length: 2,
        initialIndex: 1,
        child: Builder(builder: (context) {
          controller = DefaultTabController.of(context);
          return Scaffold(
            body: TabBarView(
              children: [
                const Center(child: Text('overview page')),
                ConsoleTab(
                  credentials: const Credentials(panelUrl: 'https://panel.example.com', apiKey: 'test-only'),
                  apiClient: api,
                  server: const PteroServer(identifier: 'abc', name: 'Test'),
                  tabController: controller,
                  socketFactory: (api, identifier) {
                    sockets++;
                    return _FailingSocket(api, identifier);
                  },
                ),
              ],
            ),
          );
        }),
      ),
    ));
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    expect(sockets, 1);
    expect(find.text('Could not connect to console'), findsOneWidget);

    controller.animateTo(0);
    await tester.pump(const Duration(milliseconds: 500));
    controller.animateTo(1);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();

    expect(sockets, 2, reason: 'returning to the console tab must retry the failed connection');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a failing socket dispose during teardown stays a handled error', (tester) async {
    final api = PterodactylApiClient(
      const Credentials(panelUrl: 'https://panel.example.com', apiKey: 'test-only'),
      client: MockClient((_) async => http.Response('', 500)),
    );
    addTearDown(api.close);
    final socket = _ThrowingDisposeSocket(api, 'abc');
    await tester.pumpWidget(MaterialApp(
      home: DefaultTabController(
        length: 2,
        initialIndex: 1,
        child: Builder(builder: (context) {
          return Scaffold(
            body: ConsoleTab(
              credentials: const Credentials(panelUrl: 'https://panel.example.com', apiKey: 'test-only'),
              apiClient: api,
              server: const PteroServer(identifier: 'abc', name: 'Test'),
              tabController: DefaultTabController.of(context),
              socketFactory: (_, _) => socket,
            ),
          );
        }),
      ),
    ));
    await tester.pump();
    await tester.pumpWidget(const SizedBox.shrink()); // disposes the tab, whose socket dispose() throws
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    expect(tester.takeException(), isNull,
        reason: 'a rejected teardown future must not escape as an unhandled async error');
  });

  testWidgets('a dropped connection keeps the console at the newest line', (tester) async {
    final api = PterodactylApiClient(
      const Credentials(panelUrl: 'https://panel.example.com', apiKey: 'test-only'),
      client: MockClient((_) async => http.Response('', 500)),
    );
    addTearDown(api.close);
    final socket = _StubSocket(api, 'abc');
    await tester.pumpWidget(MaterialApp(
      home: DefaultTabController(
        length: 2,
        initialIndex: 1,
        child: Builder(builder: (context) {
          return Scaffold(
            body: ConsoleTab(
              credentials: const Credentials(panelUrl: 'https://panel.example.com', apiKey: 'test-only'),
              apiClient: api,
              server: const PteroServer(identifier: 'abc', name: 'Test'),
              tabController: DefaultTabController.of(context),
              socketFactory: (_, _) => socket,
            ),
          );
        }),
      ),
    ));
    await tester.pump();
    socket.emit(const AuthSuccess());
    for (var i = 0; i < 200; i++) {
      socket.emit(ConsoleOutput('line $i'));
    }
    await tester.pump();
    await tester.pump();

    double bottom() => tester.widget<ListView>(find.byType(ListView)).controller!.position.pixels;
    double maxExtent() =>
        tester.widget<ListView>(find.byType(ListView)).controller!.position.maxScrollExtent;
    expect(bottom(), maxExtent());

    socket.emit(const SocketClosed());
    socket.emit(const Reconnecting(Duration(seconds: 4)));
    await tester.pump();
    await tester.pump();
    expect(find.byType(MaterialBanner), findsOneWidget);
    expect(bottom(), maxExtent(), reason: 'the banner must not jump the list to the oldest line');

    socket.emit(const AuthSuccess());
    await tester.pump();
    await tester.pump();
    socket.emit(const ConsoleOutput('live line'));
    await tester.pump();
    await tester.pump();
    expect(bottom(), maxExtent(), reason: 'after reconnect the console still follows new output');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Reconnect stays reachable after dragging the banner and scrolling the console',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 640);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    final api = PterodactylApiClient(
      const Credentials(panelUrl: 'https://panel.example.com', apiKey: 'test-only'),
      client: MockClient((_) async => http.Response('', 500)),
    );
    addTearDown(api.close);
    final socket = _StubSocket(api, 'abc');
    await tester.pumpWidget(MaterialApp(
      home: DefaultTabController(
        length: 2,
        initialIndex: 1,
        child: Builder(builder: (context) {
          return Scaffold(
            body: ConsoleTab(
              credentials: const Credentials(panelUrl: 'https://panel.example.com', apiKey: 'test-only'),
              apiClient: api,
              server: const PteroServer(identifier: 'abc', name: 'Test'),
              tabController: DefaultTabController.of(context),
              socketFactory: (_, _) => socket,
            ),
          );
        }),
      ),
    ));
    await tester.pump();
    socket.emit(const AuthSuccess());
    for (var i = 0; i < 200; i++) {
      socket.emit(ConsoleOutput('line $i'));
    }
    await tester.pump();
    await tester.pump();
    socket.emit(const SocketClosed());
    await tester.pump();
    await tester.pump();
    expect(find.text('Reconnect').hitTestable(), findsOneWidget);

    await tester.drag(find.byType(MaterialBanner), const Offset(0, -300));
    await tester.pumpAndSettle();
    for (var i = 0; i < 8; i++) {
      await tester.drag(find.byType(ListView), const Offset(0, 300));
      await tester.pump();
    }
    expect(find.text('Reconnect').hitTestable(), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a tall disconnect banner can be scrolled to Reconnect', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(640, 360);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    final api = PterodactylApiClient(
      const Credentials(panelUrl: 'https://panel.example.com', apiKey: 'test-only'),
      client: MockClient((_) async => http.Response('', 500)),
    );
    addTearDown(api.close);
    await tester.pumpWidget(MaterialApp(
      home: DefaultTabController(
        length: 2,
        initialIndex: 1,
        child: Builder(builder: (context) {
          return Scaffold(
            body: ConsoleTab(
              credentials: const Credentials(panelUrl: 'https://panel.example.com', apiKey: 'test-only'),
              apiClient: api,
              server: const PteroServer(identifier: 'abc', name: 'Test'),
              tabController: DefaultTabController.of(context),
              socketFactory: _LongErrorSocket.new,
            ),
          );
        }),
      ),
    ));
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    expect(find.byType(MaterialBanner), findsOneWidget);

    final bannerScroll = find.descendant(
      of: find.byType(SingleChildScrollView),
      matching: find.byType(Scrollable),
    );
    expect(tester.state<ScrollableState>(bannerScroll).position.maxScrollExtent, greaterThan(0),
        reason: 'the banner must be taller than its half-tab cap');

    await tester.scrollUntilVisible(find.text('Reconnect'), 40, scrollable: bannerScroll);
    await tester.pumpAndSettle();
    expect(find.text('Reconnect').hitTestable(), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

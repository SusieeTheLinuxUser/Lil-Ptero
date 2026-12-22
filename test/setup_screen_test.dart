import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pterodactyl_mobile/api_client.dart';
import 'package:pterodactyl_mobile/credentials.dart';
import 'package:pterodactyl_mobile/screens/setup_screen.dart';

/// A mock HTTP client that records [close] calls, so tests can tell whether
/// the screen closed the API client it was given.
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
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const storage = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');

  late Map<String, String> store; // the "secure storage" contents
  late List<String> requests; // every URL the mock client was asked for
  var failWrites = false; // simulate a failing secure-storage write

  setUp(() {
    store = {};
    requests = [];
    failWrites = false;
    messenger.setMockMethodCallHandler(storage, (call) async {
      final args = (call.arguments as Map?)?.cast<String, dynamic>();
      final key = args?['key'] as String?;
      switch (call.method) {
        case 'read':
          return key == null ? null : store[key];
        case 'write':
          if (failWrites) throw PlatformException(code: 'test_write_failure');
          final value = args?['value'] as String?;
          if (key != null && value != null) store[key] = value;
          return null;
        case 'delete':
        case 'deleteAll':
          store.remove(key);
          return null;
        default:
          return null;
      }
    });
    addTearDown(() => messenger.setMockMethodCallHandler(storage, null));
  });

  PterodactylApiClient api(Future<http.Response> Function(http.Request request) handler) =>
      PterodactylApiClient(
        const Credentials(panelUrl: 'https://panel.example.com', apiKey: 'test-only'),
        client: MockClient(handler),
      );

  PterodactylApiClient listingClient() => api((request) async {
        requests.add(request.url.toString());
        return http.Response(
          jsonEncode({
            'data': [
              {'attributes': {'identifier': 'abc', 'name': 'Survival'}},
            ],
          }),
          200,
        );
      });

  Future<void> pumpSetup(WidgetTester tester, {PterodactylApiClient? client}) async {
    await tester.pumpWidget(MaterialApp(home: SetupScreen(apiClient: client)));
    await tester.pump();
  }

  Future<void> fillForm(WidgetTester tester, {String? url, String? key}) async {
    await tester.enterText(find.widgetWithText(TextFormField, 'Panel URL'), url ?? '');
    await tester.enterText(find.widgetWithText(TextFormField, 'Client API Key'), key ?? '');
  }

  testWidgets('an empty panel URL shows the error and saves nothing', (tester) async {
    final client = listingClient();
    addTearDown(client.close);
    await pumpSetup(tester, client: client);
    await fillForm(tester, key: 'ptlc_TESTKEY0000');

    await tester.tap(find.text('Connect'));
    await tester.pump();

    expect(find.text('Enter your panel URL'), findsOneWidget);
    expect(store, isEmpty);
    expect(requests, isEmpty);
    expect(find.text('Connect'), findsOneWidget); // still on setup
  });

  testWidgets('a panel URL without a host shows the error and saves nothing', (tester) async {
    final client = listingClient();
    addTearDown(client.close);
    await pumpSetup(tester, client: client);
    await fillForm(tester, url: 'https://', key: 'ptlc_TESTKEY0000');

    await tester.tap(find.text('Connect'));
    await tester.pump();

    expect(find.text('Enter a valid panel address, e.g. panel.example.com'), findsOneWidget);
    expect(store, isEmpty);
    expect(requests, isEmpty);
  });

  testWidgets('a URL whose query swallows the scheme shows the error instead of crashing', (tester) async {
    final client = listingClient();
    addTearDown(client.close);
    await pumpSetup(tester, client: client);
    await fillForm(tester, url: '?https://panel.example.com', key: 'ptlc_TESTKEY0000');

    await tester.tap(find.text('Connect'));
    await tester.pump();

    expect(find.text('Enter a valid panel address, e.g. panel.example.com'), findsOneWidget);
    expect(store, isEmpty);
    expect(requests, isEmpty);
  });

  testWidgets('an empty key shows the error and saves nothing', (tester) async {
    final client = listingClient();
    addTearDown(client.close);
    await pumpSetup(tester, client: client);
    await fillForm(tester, url: 'panel.example.com');

    await tester.tap(find.text('Connect'));
    await tester.pump();

    expect(find.text('Enter your API key'), findsOneWidget);
    expect(store, isEmpty);
    expect(requests, isEmpty);
  });

  testWidgets('a plain-http panel is refused before anything is sent', (tester) async {
    // No injected client: the production client's scheme check fires before
    // any request, so nothing can reach the network.
    await pumpSetup(tester);
    await fillForm(tester, url: 'http://panel.example.com', key: 'ptlc_TESTKEY0000');

    await tester.tap(find.text('Connect'));
    await tester.pumpAndSettle();

    expect(find.text('Panel URL must start with https://'), findsOneWidget);
    expect(store, isEmpty);
    expect(find.text('Connect'), findsOneWidget); // still on setup
  });

  testWidgets('a rejected key shows the panel error and saves nothing', (tester) async {
    var calls = 0;
    final client = PterodactylApiClient(
      const Credentials(panelUrl: 'https://panel.example.com', apiKey: 'test-only'),
      client: MockClient((_) async {
        calls++;
        return http.Response('', 401);
      }),
    );
    addTearDown(client.close);
    await pumpSetup(tester, client: client);
    await fillForm(tester, url: 'panel.example.com', key: 'ptlc_TESTKEY0000');

    await tester.tap(find.text('Connect'));
    await tester.pumpAndSettle();

    expect(find.text('Invalid API key'), findsOneWidget);
    expect(calls, 1);
    expect(store, isEmpty);
  });

  testWidgets('a failed login save shows a storage error and stays on setup', (tester) async {
    // The key verified fine against the panel, but the phone refused to store
    // it: the user must see that, not a silent failure or a dead spinner.
    failWrites = true;
    final client = listingClient();
    addTearDown(client.close);
    await pumpSetup(tester, client: client);
    await fillForm(tester, url: 'panel.example.com', key: 'ptlc_TESTKEY0000');

    await tester.tap(find.text('Connect'));
    await tester.pumpAndSettle();

    expect(find.text("Couldn't save your login on this phone. Please try again."), findsOneWidget);
    expect(find.text('Connect'), findsOneWidget, reason: 'still on setup: nothing was saved');
    expect(store, isEmpty);
    expect(requests, hasLength(1), reason: 'the panel was asked once to verify the key');
  });

  testWidgets('two Connect taps before the next frame verify the login only once', (tester) async {
    final response = Completer<http.Response>();
    final client = api((request) {
      requests.add(request.url.toString());
      return response.future;
    });
    addTearDown(client.close);
    await pumpSetup(tester, client: client);
    await fillForm(tester, url: 'panel.example.com', key: 'test-only');
    await tester.tap(find.text('Connect'));
    await tester.tap(find.text('Connect'));
    response.complete(http.Response('', 401));
    await tester.pumpAndSettle();
    expect(requests, hasLength(1));
    expect(find.text('Invalid API key'), findsOneWidget);
  });

  testWidgets('Connect stays reachable with limited height and validation errors', (tester) async {
    await tester.binding.setSurfaceSize(const Size(640, 320));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await pumpSetup(tester);
    await tester.ensureVisible(find.text('Connect'));
    await tester.tap(find.text('Connect'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Connect'));
    expect(find.text('Connect').hitTestable(), findsOneWidget);
    expect(find.text('Enter your API key'), findsOneWidget);
  });

  testWidgets('a valid setup saves the login and opens the server list', (tester) async {
    final client = listingClient();
    addTearDown(client.close);
    await pumpSetup(tester, client: client);
    await fillForm(tester, url: 'panel.example.com', key: 'ptlc_TESTKEY0000');

    await tester.tap(find.text('Connect'));
    await tester.pumpAndSettle();

    expect(store['panel_url'], 'https://panel.example.com');
    expect(store['api_key'], 'ptlc_TESTKEY0000');
    expect(find.text('Servers'), findsOneWidget); // the server list app bar
    expect(find.text('Survival'), findsOneWidget);
    expect(find.text('Connect'), findsNothing);
  });

  testWidgets('a successful connect hands the injected client to the server list instead of closing it',
      (tester) async {
    // ServerListScreen keeps polling through this client after the hand-off:
    // closing it here would break the screen Setup navigates to.
    var requests = 0;
    final httpClient = _CloseTrackingClient((_) async {
      requests++;
      return http.Response(
        jsonEncode({
          'data': [
            {'attributes': {'identifier': 'abc', 'name': 'Survival'}},
          ],
        }),
        200,
      );
    });
    final client = PterodactylApiClient(
      const Credentials(panelUrl: 'https://panel.example.com', apiKey: 'test-only'),
      client: httpClient,
    );
    addTearDown(client.close); // keep the closeCount assertion below honest
    await pumpSetup(tester, client: client);
    await fillForm(tester, url: 'panel.example.com', key: 'ptlc_TESTKEY0000');

    await tester.tap(find.text('Connect'));
    await tester.pumpAndSettle();

    expect(find.text('Servers'), findsOneWidget);
    expect(find.text('Survival'), findsOneWidget, reason: 'the list loaded through the same client');
    expect(requests, 2, reason: 'one verify call on setup, one list call on the server list');
    expect(httpClient.closeCount, 0, reason: 'an injected client belongs to the hand-off, not to Setup');
  });

  testWidgets('a backslash before @ in the panel URL never redirects the API key to another host', (tester) async {
    // Dart's Uri (like a browser) reads '\' as a path separator, so the host
    // here is panel.example.com; the '\@evil.example' part is the path.
    final client = listingClient();
    addTearDown(client.close);
    await pumpSetup(tester, client: client);
    await fillForm(tester, url: r'https://panel.example.com\@evil.example', key: 'ptlc_TESTKEY0000');

    await tester.tap(find.text('Connect'));
    await tester.pumpAndSettle();

    expect(requests, isNotEmpty);
    for (final r in requests) {
      expect(Uri.parse(r).host, 'panel.example.com',
          reason: 'the bearer key must go to the real host only');
    }
    expect(Uri.parse(store['panel_url']!).host, 'panel.example.com',
        reason: 'the saved panel URL must keep the real host too');
    expect(find.text('Servers'), findsOneWidget);
  });
}

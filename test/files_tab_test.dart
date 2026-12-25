import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pterodactyl_mobile/api_client.dart';
import 'package:pterodactyl_mobile/credentials.dart';
import 'package:pterodactyl_mobile/format.dart';
import 'package:pterodactyl_mobile/models.dart';
import 'package:pterodactyl_mobile/screens/files_tab.dart';
import 'package:pterodactyl_mobile/screens/server_detail_screen.dart';

void main() {
  const credentials = Credentials(panelUrl: 'https://panel.example.com', apiKey: 'test-only');
  const server = PteroServer(identifier: 'abc', name: 'Survival');

  Map<String, Object> entry(String name, {bool isFile = true, int size = 0, String? modified}) => {
        'object': 'file_object',
        'attributes': {'name': name, 'is_file': isFile, 'size': size, 'modified_at': ?modified},
      };

  String listing(List<Map<String, Object>> entries) => jsonEncode({'data': entries});

  String resourcesBody() => jsonEncode({
        'attributes': {'current_state': 'running', 'resources': {}},
      });

  // The root as a panel might send it: files and folders mixed, unsorted.
  final root = listing([
    entry('server.properties', size: 1234, modified: '2024-05-01T12:34:56+00:00'),
    entry('world', isFile: false, modified: '2024-04-02T08:00:00+00:00'),
    entry('Plugins', isFile: false, modified: '2024-06-03T10:15:00+00:00'),
    entry('eula.txt', size: 20),
  ]);
  final plugins = listing([entry('EssentialsX', isFile: false), entry('config.yml', size: 300)]);
  final essentials = listing([entry('usercache.yml', size: 90)]);
  var fileText = 'motd=A\n'; // what a read of server.properties returns

  /// A panel with the three folders above. Anything else under /files is a 404.
  Future<http.Response> panel(http.Request request) async {
    if (request.url.path.endsWith('/resources')) return http.Response(resourcesBody(), 200);
    if (request.url.path.endsWith('/files/contents')) return http.Response(fileText, 200);
    if (request.url.path.endsWith('/files/write')) return http.Response('', 204);
    return switch (request.url.queryParameters['directory']) {
      '/' => http.Response(root, 200),
      '/Plugins' => http.Response(plugins, 200),
      '/Plugins/EssentialsX' => http.Response(essentials, 200),
      _ => http.Response('', 404),
    };
  }

  /// The server screen, pushed over a plain page so a test can see the back
  /// button leave it. Every request the screen makes is collected.
  Future<List<http.Request>> pumpServer(
    WidgetTester tester, {
    required Future<http.Response> Function(http.Request request) onRequest,
  }) async {
    final requests = <http.Request>[];
    final api = PterodactylApiClient(credentials, client: MockClient((request) async {
      requests.add(request);
      return onRequest(request);
    }));
    addTearDown(api.close);
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(navigatorKey: navigator, home: const Scaffold(body: Text('Outside'))));
    unawaited(navigator.currentState!.push<void>(MaterialPageRoute(
      builder: (_) => ServerDetailScreen(credentials: credentials, server: server, apiClient: api),
    )));
    await tester.pumpAndSettle();
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    return requests;
  }

  Future<void> openFilesTab(WidgetTester tester) async {
    await tester.tap(find.text('Files'));
    await tester.pumpAndSettle();
  }

  /// Every folder the tab asked for, in order.
  List<String> foldersAsked(List<http.Request> requests) => [
        for (final request in requests)
          if (request.url.path.endsWith('/files/list')) request.url.queryParameters['directory']!
      ];

  Finder inFiles(Finder finder) => find.descendant(of: find.byType(FilesTab), matching: finder);

  testWidgets('nothing is asked until the Files tab is opened', (tester) async {
    final requests = await pumpServer(tester, onRequest: panel);

    expect(find.text('Files'), findsOneWidget);
    expect(foldersAsked(requests), isEmpty);

    await openFilesTab(tester);
    expect(foldersAsked(requests), ['/']);
  });

  testWidgets('lists folders first, then files, each with its size and date', (tester) async {
    await pumpServer(tester, onRequest: panel);
    await openFilesTab(tester);

    double topOf(String text) => tester.getTopLeft(find.text(text)).dy;
    expect(topOf('Plugins'), lessThan(topOf('world')));
    expect(topOf('world'), lessThan(topOf('eula.txt')));
    expect(topOf('eula.txt'), lessThan(topOf('server.properties')));

    final propertiesChanged = formatDateTime(DateTime.utc(2024, 5, 1, 12, 34, 56));
    expect(find.text('1.2 KB · $propertiesChanged'), findsOneWidget);
    expect(find.text('Folder · ${formatDateTime(DateTime.utc(2024, 4, 2, 8))}'), findsOneWidget);
    expect(find.text('20 B'), findsOneWidget); // no date from the panel: size only
    expect(find.text('Server files'), findsOneWidget);
  });

  testWidgets('the buttons and rows tell a screen reader what they are', (tester) async {
    final handle = tester.ensureSemantics();
    await pumpServer(tester, onRequest: panel);
    await openFilesTab(tester);

    final changed = formatDateTime(DateTime.utc(2024, 5, 1, 12, 34, 56));
    expect(tester.getSemantics(find.byIcon(Icons.arrow_upward)).tooltip, 'Go up one folder');
    // A row is one node: TalkBack reads the kind, the name and the details together.
    expect(tester.getSemantics(find.text('server.properties')).label, 'File server.properties\n1.2 KB, changed $changed');
    expect(tester.getSemantics(find.text('world')).label,
        'Folder world\nFolder, changed ${formatDateTime(DateTime.utc(2024, 4, 2, 8))}');
    expect(tester.getSemantics(find.text('Server files')).label, 'Server files');
    handle.dispose();
  });

  testWidgets('tapping a folder opens it; the Up button and the path line go back', (tester) async {
    final requests = await pumpServer(tester, onRequest: panel);
    await openFilesTab(tester);

    await tester.tap(find.text('Plugins'));
    await tester.pumpAndSettle();
    expect(foldersAsked(requests), ['/', '/Plugins']);
    expect(find.text('config.yml'), findsOneWidget);
    expect(find.text('server.properties'), findsNothing);

    await tester.tap(find.byIcon(Icons.arrow_upward));
    await tester.pumpAndSettle();
    expect(foldersAsked(requests), ['/', '/Plugins', '/']);
    expect(find.text('server.properties'), findsOneWidget);

    await tester.tap(find.text('Plugins'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('EssentialsX'));
    await tester.pumpAndSettle();
    expect(foldersAsked(requests), ['/', '/Plugins', '/', '/Plugins', '/Plugins/EssentialsX']);
    expect(find.text('usercache.yml'), findsOneWidget);

    // Three levels down, the path line names both folders above; Plugins is a link.
    await tester.tap(find.text('Plugins'));
    await tester.pumpAndSettle();
    expect(foldersAsked(requests).last, '/Plugins');
    expect(find.text('config.yml'), findsOneWidget);
  });

  testWidgets('the back button goes up one folder and leaves only at the root', (tester) async {
    final requests = await pumpServer(tester, onRequest: panel);
    await openFilesTab(tester);
    await tester.tap(find.text('Plugins'));
    await tester.pumpAndSettle();

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(foldersAsked(requests), ['/', '/Plugins', '/']);
    expect(find.text('Outside'), findsNothing); // went up, still on the server screen
    expect(find.text('server.properties'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Outside'), findsOneWidget); // at the root: leaves
  });

  testWidgets('from another tab the back button leaves, even with a folder open in Files', (tester) async {
    await pumpServer(tester, onRequest: panel);
    await openFilesTab(tester);
    await tester.tap(find.text('Plugins'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Overview'));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(find.text('Outside'), findsOneWidget);
  });

  testWidgets('the open folder is still there after looking at another tab', (tester) async {
    await pumpServer(tester, onRequest: panel);
    await openFilesTab(tester);
    await tester.tap(find.text('Plugins'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Overview'));
    await tester.pumpAndSettle();
    await openFilesTab(tester);

    expect(find.text('config.yml'), findsOneWidget);
    expect(find.text('EssentialsX'), findsOneWidget);
  });

  testWidgets('pull to refresh asks for the same folder again', (tester) async {
    final requests = await pumpServer(tester, onRequest: panel);
    await openFilesTab(tester);

    await tester.drag(inFiles(find.byType(ListView)), const Offset(0, 300));
    await tester.pumpAndSettle();

    expect(foldersAsked(requests), ['/', '/']);
    expect(find.text('server.properties'), findsOneWidget);
  });

  testWidgets('a failed refresh keeps the list on screen and says what went wrong', (tester) async {
    var listings = 0;
    final requests = await pumpServer(tester, onRequest: (request) async {
      if (request.url.path.endsWith('/files/list') && ++listings > 1) return http.Response('', 409);
      return panel(request);
    });
    await openFilesTab(tester);

    await tester.drag(inFiles(find.byType(ListView)), const Offset(0, 300));
    await tester.pumpAndSettle();

    expect(foldersAsked(requests), ['/', '/']);
    expect(find.text('server.properties'), findsOneWidget);
    expect(find.text('The server is busy right now. Try again in a moment.'), findsOneWidget);
    expect(inFiles(find.text('Retry')), findsNothing);
  });

  final failures = <(Future<http.Response> Function(http.Request request), String)>[
    ((_) async => http.Response('', 403), 'This account is not allowed to do that. Subusers need the file permissions.'),
    ((_) async => http.Response('', 404), 'That file or folder is gone. Refresh the list.'),
    ((_) async => http.Response('', 409), 'The server is busy right now. Try again in a moment.'),
    ((_) async => http.Response('', 429), 'Too many requests. Wait a moment and try again.'),
    (
      (request) async => throw http.ClientException('connection refused', request.url),
      'Could not reach panel. Check your connection and try again.'
    ),
  ];
  for (final (answer, message) in failures) {
    testWidgets('a failed listing says "$message" and Retry asks again', (tester) async {
      var listings = 0;
      final requests = await pumpServer(tester, onRequest: (request) async {
        if (request.url.path.endsWith('/files/list') && ++listings == 1) return answer(request);
        return panel(request);
      });
      await openFilesTab(tester);

      expect(find.text(message), findsOneWidget);
      expect(inFiles(find.byType(CircularProgressIndicator)), findsNothing); // no spinner next to an error
      expect(foldersAsked(requests), ['/']);

      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(foldersAsked(requests), ['/', '/']);
      expect(find.text(message), findsNothing);
      expect(find.text('server.properties'), findsOneWidget);
    });
  }

  testWidgets('an empty folder says so', (tester) async {
    await pumpServer(tester, onRequest: (request) async =>
        http.Response(request.url.path.endsWith('/files/list') ? '{"data":[]}' : resourcesBody(), 200));
    await openFilesTab(tester);

    expect(find.text('This folder is empty'), findsOneWidget);
  });

  testWidgets('tapping a file opens it in the editor, and a saved edit refreshes the listing', (tester) async {
    final requests = await pumpServer(tester, onRequest: panel);
    await openFilesTab(tester);

    await tester.tap(find.text('server.properties'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, 'server.properties'), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, 'motd=A\n');
    expect(
      requests.where((request) => request.url.path.endsWith('/files/contents')).single.url.queryParameters,
      {'file': '/server.properties'},
    );

    await tester.enterText(find.byType(TextField), 'motd=B\n');
    await tester.pump();
    await tester.tap(find.byTooltip('Save'));
    await tester.pumpAndSettle();
    expect(requests.where((request) => request.url.path.endsWith('/files/write')).single.bodyBytes,
        utf8.encode('motd=B\n'));

    // Saved, so back leaves without asking, and the listing is asked for again.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(foldersAsked(requests), ['/', '/']);
    expect(find.widgetWithText(AppBar, 'server.properties'), findsNothing);
    expect(find.text('Survival'), findsOneWidget);
    expect(find.text('server.properties'), findsOneWidget);
  });

  for (final lateAnswerIsError in [false, true]) {
    testWidgets(
        'a late ${lateAnswerIsError ? 'error' : 'answer'} for a folder the user left does not replace the list',
        (tester) async {
      final slowAnswer = Completer<http.Response>();
      final requests = await pumpServer(tester, onRequest: (request) async {
        if (request.url.queryParameters['directory'] == '/Plugins') return slowAnswer.future;
        return panel(request);
      });
      await openFilesTab(tester);

      await tester.tap(find.text('Plugins'));
      await tester.pump(); // the request is out, the answer is not in yet
      expect(foldersAsked(requests), ['/', '/Plugins']);

      await tester.tap(find.text('Server files')); // the user goes back up first
      await tester.pumpAndSettle();
      expect(foldersAsked(requests), ['/', '/Plugins', '/']);
      expect(find.text('server.properties'), findsOneWidget);

      slowAnswer.complete(lateAnswerIsError ? http.Response('', 404) : http.Response(plugins, 200));
      await tester.pumpAndSettle();

      expect(find.text('server.properties'), findsOneWidget);
      expect(find.text('config.yml'), findsNothing);
      expect(find.text('That file or folder is gone. Refresh the list.'), findsNothing);
    });
  }
}

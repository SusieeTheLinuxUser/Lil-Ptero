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
  final plugins = listing([
    entry('EssentialsX', isFile: false),
    entry('config.yml', size: 300),
    entry('my #50%+ó?.txt', size: 7),
  ]);
  final essentials = listing([entry('usercache.yml', size: 90)]);
  var fileText = 'motd=A\n'; // what a read of server.properties returns
  // What the panel answers a change (new folder, rename, delete) with.
  Future<http.Response> Function(http.Request request)? onChange;

  /// A panel with the three folders above. Anything else under /files is a 404.
  Future<http.Response> panel(http.Request request) async {
    if (request.url.path.endsWith('/resources')) return http.Response(resourcesBody(), 200);
    if (request.url.path.endsWith('/files/contents')) return http.Response(fileText, 200);
    if (request.url.path.endsWith('/files/write')) return http.Response('', 204);
    if (request.method != 'GET') return onChange == null ? http.Response('', 204) : await onChange!(request);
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

  /// Every change the tab sent (new folder, rename, delete), in order.
  List<http.Request> changes(List<http.Request> requests) => requests
      .where((request) => request.method != 'GET' && request.url.path.contains('/files/'))
      .where((request) => !request.url.path.endsWith('/files/write'))
      .toList();

  Future<void> openActions(WidgetTester tester, String name) async {
    await tester.tap(find.byTooltip('Actions for $name'));
    await tester.pumpAndSettle();
  }

  Future<void> choose(WidgetTester tester, String label) async {
    await tester.tap(find.text(label));
    await tester.pumpAndSettle();
  }

  Future<void> typeName(WidgetTester tester, String name) async {
    await tester.enterText(find.byType(TextFormField), name);
    await tester.pumpAndSettle();
  }

  testWidgets('new folder: a taken or unusable name is refused here, a good one is created in the open folder',
      (tester) async {
    final requests = await pumpServer(tester, onRequest: panel);
    await openFilesTab(tester);

    await tester.tap(find.byTooltip('New folder'));
    await tester.pumpAndSettle();
    expect(find.text('New folder'), findsOneWidget);

    // On the server, names are case-sensitive: "plugins" would be a second folder.
    for (final refused in ['Plugins', '   ', 'a/b', '..', 'world ']) {
      await typeName(tester, refused);
      await tester.tap(find.widgetWithText(TextButton, 'Create'));
      await tester.pumpAndSettle();
      expect(find.text('New folder'), findsOneWidget, reason: refused); // still asking
      expect(find.byType(TextFormField), findsOneWidget);
    }
    expect(changes(requests), isEmpty); // nothing was sent for any of them

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Plugins'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('New folder'));
    await tester.pumpAndSettle();
    await typeName(tester, '  builds  '); // spaces at the ends are not part of the name
    expect(find.textContaining("can't be used"), findsNothing);
    await tester.tap(find.widgetWithText(TextButton, 'Create'));
    await tester.pumpAndSettle();

    expect(jsonDecode(changes(requests).single.body), {'name': 'builds', 'root': '/Plugins'});
    expect(changes(requests).single.method, 'POST');
    expect(changes(requests).single.url.path, '/api/client/servers/abc/files/create-folder');
    expect(foldersAsked(requests), ['/', '/Plugins', '/Plugins']); // asked again to show it
  });

  testWidgets('rename refuses a name that is already taken without asking the panel; a free one goes through',
      (tester) async {
    final requests = await pumpServer(tester, onRequest: panel);
    await openFilesTab(tester);

    await openActions(tester, 'world');
    await choose(tester, 'Rename');
    expect(tester.widget<TextFormField>(find.byType(TextFormField)).initialValue, 'world');

    for (final refused in ['Plugins', 'world', 'eula.txt']) {
      await typeName(tester, refused);
      await tester.tap(find.widgetWithText(TextButton, 'Rename'));
      await tester.pumpAndSettle();
      expect(find.byType(TextFormField), findsOneWidget, reason: refused); // still asking
    }
    await typeName(tester, 'Plugins');
    expect(find.text('Something with this name is already in this folder.'), findsOneWidget);
    await typeName(tester, 'world');
    expect(find.text('Enter a different name.'), findsOneWidget);
    expect(changes(requests), isEmpty);

    await typeName(tester, 'world 2');
    await tester.tap(find.widgetWithText(TextButton, 'Rename'));
    await tester.pumpAndSettle();

    final rename = changes(requests).single;
    expect(rename.method, 'PUT');
    expect(rename.url.path, '/api/client/servers/abc/files/rename');
    expect(jsonDecode(rename.body), {
      'root': '/',
      'files': [
        {'from': 'world', 'to': 'world 2'}
      ],
    });
    expect(foldersAsked(requests), ['/', '/']);
  });

  for (final (status, message) in <(int, String)>[
    (400, 'The panel refused the new name. Something with it may already exist.'),
    (403, 'This account is not allowed to do that. Subusers need the file permissions.'),
    (409, 'The server is busy right now. Try again in a moment.'),
  ]) {
    testWidgets('a rename the panel refuses (HTTP $status) is reported, never shown as done', (tester) async {
      addTearDown(() => onChange = null);
      onChange = (request) async => http.Response('', status);
      var listings = 0;
      final requests = await pumpServer(tester, onRequest: (request) async {
        if (request.url.path.endsWith('/files/list')) listings++;
        return panel(request);
      });
      await openFilesTab(tester);

      await openActions(tester, 'world');
      await choose(tester, 'Rename');
      await typeName(tester, 'renamed');
      await tester.tap(find.widgetWithText(TextButton, 'Rename'));
      await tester.pumpAndSettle();

      expect(changes(requests), hasLength(1));
      expect(listings, 2); // the list is asked for again: it may be out of date
      expect(find.text(message), findsOneWidget);
      expect(find.text('world'), findsOneWidget); // the old name is still the truth on screen
    });
  }

  testWidgets('delete always asks first and names what will go', (tester) async {
    final requests = await pumpServer(tester, onRequest: panel);
    await openFilesTab(tester);

    await openActions(tester, 'server.properties');
    await choose(tester, 'Delete');
    expect(find.text('Delete server.properties?'), findsOneWidget);
    expect(find.text("This can't be undone."), findsOneWidget);
    expect(changes(requests), isEmpty); // nothing before the answer

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(changes(requests), isEmpty);
    expect(find.text('server.properties'), findsOneWidget);

    await openActions(tester, 'server.properties');
    await choose(tester, 'Delete');
    await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('Delete')));
    await tester.pumpAndSettle();
    expect(jsonDecode(changes(requests).single.body), {'root': '/', 'files': ['server.properties']});
    expect(changes(requests).single.method, 'POST');
    expect(foldersAsked(requests), ['/', '/']);

    // A folder says so, and that everything inside goes with it.
    await openActions(tester, 'world');
    await choose(tester, 'Delete');
    expect(find.text('Delete the folder world and everything in it?'), findsOneWidget);
    await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('Delete')));
    await tester.pumpAndSettle();
    expect(jsonDecode(changes(requests).last.body), {'root': '/', 'files': ['world']});
  });

  for (final (action, dialog) in [
    ('Delete', find.text('Delete the folder world and everything in it?')),
    ('Rename', find.widgetWithText(TextFormField, 'world')),
  ]) {
    testWidgets('$action goes to the entry whose menu was opened, even when the list moves under it', (tester) async {
      final reload = Completer<http.Response>();
      var listings = 0;
      await pumpServer(tester, onRequest: (request) async {
        if (request.url.path.endsWith('/files/list') && ++listings == 2) return reload.future;
        return panel(request);
      });
      await openFilesTab(tester);

      // A new folder reloads the list. The old one stays usable meanwhile.
      await tester.tap(find.byTooltip('New folder'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), 'Backups');
      await tester.tap(find.text('Create'));
      await tester.pumpAndSettle();
      expect(listings, 2);
      await tester.tap(find.byTooltip('Actions for world'));
      await tester.pumpAndSettle();

      // The answer puts another folder in the row the menu was opened on.
      reload.complete(http.Response(
        listing([
          entry('Backups', isFile: false),
          entry('Plugins', isFile: false),
          entry('world', isFile: false),
        ]),
        200,
      ));
      await tester.pumpAndSettle();
      expect(inFiles(find.text('Backups')), findsOneWidget);
      await tester.tap(find.text(action));
      await tester.pumpAndSettle();

      expect(dialog, findsOneWidget);
    });
  }

  testWidgets('a double tap on New folder opens one dialog', (tester) async {
    await pumpServer(tester, onRequest: panel);
    await openFilesTab(tester);

    final onPressed = tester.widget<IconButton>(find.widgetWithIcon(IconButton, Icons.create_new_folder_outlined)).onPressed!;
    onPressed();
    onPressed();
    await tester.pumpAndSettle();

    expect(find.text('New folder'), findsOneWidget);
    expect(find.byType(AlertDialog), findsOneWidget);
  });

  testWidgets('a failed delete says so without waiting for the listing, and only once', (tester) async {
    var listings = 0;
    await pumpServer(tester, onRequest: (request) async {
      if (request.url.path.endsWith('/files/list')) {
        listings++;
        if (listings > 1) throw http.ClientException('connection refused', request.url);
      }
      if (request.method != 'GET') throw http.ClientException('connection refused', request.url);
      return panel(request);
    });
    await openFilesTab(tester);
    await openActions(tester, 'server.properties');
    await choose(tester, 'Delete');
    await tester.tap(find.widgetWithText(TextButton, 'Delete'));
    await tester.pumpAndSettle();

    expect(find.text('Could not reach panel. Check your connection and try again.'), findsOneWidget);
  });

  testWidgets('a double tap on Delete sends one delete and leaves the screen alone', (tester) async {
    final gate = Completer<http.Response>();
    onChange = (request) async => gate.future;
    addTearDown(() => onChange = null);
    final requests = await pumpServer(tester, onRequest: panel);
    await openFilesTab(tester);
    await openActions(tester, 'world');
    await choose(tester, 'Delete');

    // Two taps landing in the same frame: the dialog's button is still there.
    final onPressed = tester.widget<TextButton>(find.widgetWithText(TextButton, 'Delete')).onPressed!;
    onPressed();
    onPressed();
    await tester.pumpAndSettle();

    expect(changes(requests), hasLength(1));
    expect(find.text('Outside'), findsNothing); // the server screen was not popped too
    expect(find.text('Survival'), findsOneWidget);
    gate.complete(http.Response('', 204));
    await tester.pumpAndSettle();
  });

  for (final name in ['config.yml ', 'config.yml\u200b', '.. ', '. ', '..\u200b']) {
    testWidgets('a name the panel would trim is never opened, renamed or deleted: ${name.codeUnits}', (tester) async {
      final requests = await pumpServer(tester, onRequest: (request) async {
        if (!request.url.path.endsWith('/files/list')) return panel(request);
        return http.Response.bytes(utf8.encode(listing([entry('eula.txt'), entry(name, isFile: false)])), 200,
            headers: {'content-type': 'application/json'});
      });
      await openFilesTab(tester);
      final before = requests.length;

      await tester.tap(find.text(name));
      await tester.pumpAndSettle();
      for (final action in ['Rename', 'Delete']) {
        await openActions(tester, name);
        await choose(tester, action);
        expect(find.byType(AlertDialog), findsNothing, reason: action);
      }
      expect(find.textContaining('Use SFTP'), findsOneWidget);
      expect(requests.skip(before).where((r) => r.url.path.contains('/files/')), isEmpty);
    });
  }

  testWidgets('a link is shown as a link, and one to a folder says why it does not open', (tester) async {
    await pumpServer(tester, onRequest: (request) async {
      if (request.url.path.endsWith('/files/contents')) return http.Response('', 400);
      if (!request.url.path.endsWith('/files/list')) return panel(request);
      final link = entry('world');
      (link['attributes']! as Map)['is_symlink'] = true;
      return http.Response(listing([link]), 200);
    });
    await openFilesTab(tester);
    expect(find.byIcon(Icons.link), findsOneWidget);

    await tester.tap(find.text('world'));
    await tester.pumpAndSettle();
    expect(find.textContaining('It may be a link to a folder'), findsOneWidget);
  });

  testWidgets('a failed delete says so and the list stays', (tester) async {
    onChange = (request) async => http.Response('', 500);
    addTearDown(() => onChange = null);
    final requests = await pumpServer(tester, onRequest: panel);
    await openFilesTab(tester);

    await openActions(tester, 'eula.txt');
    await choose(tester, 'Delete');
    await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('Delete')));
    await tester.pumpAndSettle();

    expect(changes(requests), hasLength(1));
    expect(find.text('Request failed (500)'), findsOneWidget);
    expect(find.text('eula.txt'), findsOneWidget);
    expect(find.byTooltip('New folder'), findsOneWidget);
  });

  testWidgets('names with spaces, #, ?, %, + and accents go through new folder, rename and delete untouched',
      (tester) async {
    final requests = await pumpServer(tester, onRequest: panel);
    await openFilesTab(tester);
    await tester.tap(find.text('Plugins'));
    await tester.pumpAndSettle();

    await openActions(tester, 'my #50%+ó?.txt');
    await choose(tester, 'Rename');
    await typeName(tester, 'renamed #?% +.txt');
    await tester.tap(find.widgetWithText(TextButton, 'Rename'));
    await tester.pumpAndSettle();
    expect(jsonDecode(changes(requests).last.body), {
      'root': '/Plugins',
      'files': [
        {'from': 'my #50%+ó?.txt', 'to': 'renamed #?% +.txt'}
      ],
    });
    expect(changes(requests).last.url.hasQuery, isFalse);

    await tester.tap(find.byTooltip('New folder'));
    await tester.pumpAndSettle();
    await typeName(tester, 'nowy #folder +%');
    await tester.tap(find.widgetWithText(TextButton, 'Create'));
    await tester.pumpAndSettle();
    expect(jsonDecode(changes(requests).last.body), {'name': 'nowy #folder +%', 'root': '/Plugins'});

    await openActions(tester, 'EssentialsX');
    await choose(tester, 'Delete');
    await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('Delete')));
    await tester.pumpAndSettle();
    expect(jsonDecode(changes(requests).last.body), {'root': '/Plugins', 'files': ['EssentialsX']});
  });

  testWidgets('the new folder button and the row menus tell a screen reader what they are', (tester) async {
    final handle = tester.ensureSemantics();
    await pumpServer(tester, onRequest: panel);
    await openFilesTab(tester);

    expect(tester.getSemantics(find.byIcon(Icons.create_new_folder_outlined)).tooltip, 'New folder');
    expect(tester.getSemantics(find.byIcon(Icons.more_vert).first).tooltip, 'Actions for Plugins');
    handle.dispose();
  });

  testWidgets('opening the keyboard in landscape keeps the file list where it was', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(640, 360);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetViewInsets);

    final many = listing([
      for (var i = 0; i < 40; i++) entry('file$i.txt', size: 10),
    ]);
    await pumpServer(tester, onRequest: (request) async {
      if (request.url.path.endsWith('/resources')) return http.Response(resourcesBody(), 200);
      return http.Response(many, 200);
    });
    await openFilesTab(tester);

    final list = find.descendant(of: find.byType(FilesTab), matching: find.byType(Scrollable)).last;
    await tester.drag(list, const Offset(0, -400));
    await tester.pumpAndSettle();
    final scrolled = tester.state<ScrollableState>(list).position.pixels;
    expect(scrolled, greaterThan(0));

    await tester.tap(find.byTooltip('New folder'));
    await tester.pumpAndSettle();
    tester.view.viewInsets = const FakeViewPadding(bottom: 180);
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('Cancel')));
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();

    expect(tester.state<ScrollableState>(list).position.pixels, scrolled);
  });
}

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pterodactyl_mobile/api_client.dart';
import 'package:pterodactyl_mobile/credentials.dart';
import 'package:pterodactyl_mobile/files.dart';
import 'package:pterodactyl_mobile/models.dart';
import 'package:pterodactyl_mobile/screens/file_editor_screen.dart';

/// A panel behind the editor. One answer per read of the file, the last one
/// repeats: a String is the file's text, bytes go out as they are, a number
/// is a failed status, and an Exception is thrown (a broken connection).
class _Panel {
  final reads = <Object>[];
  Future<http.Response> Function(http.Request request)? onWrite;

  Future<http.Response> handle(http.Request request) async {
    if (request.url.path.endsWith('/files/write')) {
      return onWrite == null ? http.Response('', 204) : await onWrite!(request);
    }
    final answer = reads.length > 1 ? reads.removeAt(0) : reads.first;
    if (answer is Uint8List) return http.Response.bytes(answer, 200);
    if (answer is String) {
      return http.Response.bytes(utf8.encode(answer), 200, headers: {'content-type': 'text/plain'});
    }
    if (answer is int) return http.Response('', answer);
    if (answer is http.Response) return answer;
    throw answer as Exception;
  }
}

/// Pumps past a save that is waiting for an answer. The Save button spins
/// while it does, and a spinner never lets `pumpAndSettle` finish.
extension on WidgetTester {
  Future<void> pumpPastSpinner() async {
    await pump();
    await pump(const Duration(seconds: 1));
  }
}

void main() {
  const credentials = Credentials(panelUrl: 'https://panel.example.com', apiKey: 'test-only');
  const server = PteroServer(identifier: 'abc', name: 'Survival');
  const contentsPath = '/api/client/servers/abc/files/contents';
  const writePath = '/api/client/servers/abc/files/write';

  /// The editor, pushed over a plain page so a test can see back leave it.
  Future<List<http.Request>> pumpEditor(
    WidgetTester tester,
    _Panel panel, {
    String path = '/server.properties',
    int? sizeBytes,
  }) async {
    final requests = <http.Request>[];
    final api = PterodactylApiClient(credentials, client: MockClient((request) async {
      requests.add(request);
      return panel.handle(request);
    }));
    addTearDown(api.close);
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(navigatorKey: navigator, home: const Scaffold(body: Text('Outside'))));
    unawaited(navigator.currentState!.push<void>(MaterialPageRoute(
      builder: (_) => FileEditorScreen(
          credentials: credentials, server: server, path: path, sizeBytes: sizeBytes, apiClient: api),
    )));
    await tester.pumpAndSettle();
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    return requests;
  }

  List<http.Request> reads(List<http.Request> requests) =>
      requests.where((request) => request.url.path == contentsPath).toList();

  List<http.Request> writes(List<http.Request> requests) =>
      requests.where((request) => request.url.path == writePath).toList();

  TextField field(WidgetTester tester) => tester.widget<TextField>(find.byType(TextField));

  Future<void> type(WidgetTester tester, String text) => tester.enterText(find.byType(TextField), text);

  final saveButton = find.ancestor(of: find.byTooltip('Save'), matching: find.byType(IconButton));

  bool saveIsOn(WidgetTester tester) => tester.widget<IconButton>(saveButton).onPressed != null;

  testWidgets('shows the file, and Save stays off until the text changes', (tester) async {
    final requests = await pumpEditor(tester, _Panel()..reads.add('motd=A\nlevel-name=world\n'));

    expect(find.widgetWithText(AppBar, 'server.properties'), findsOneWidget);
    expect(field(tester).controller!.text, 'motd=A\nlevel-name=world\n');
    expect(reads(requests).single.url.queryParameters, {'file': '/server.properties'});
    expect(reads(requests).single.method, 'GET');
    expect(saveIsOn(tester), isFalse);

    await type(tester, 'motd=B\nlevel-name=world\n');
    await tester.pump();
    expect(saveIsOn(tester), isTrue);
  });

  testWidgets('saving reads the file again first, then writes the text once', (tester) async {
    final panel = _Panel()..reads.addAll(['motd=A\n', 'motd=A\n']);
    final requests = await pumpEditor(tester, panel);

    await type(tester, 'motd=B\n');
    await tester.pump();
    await tester.tap(saveButton);
    await tester.pumpAndSettle();

    expect(reads(requests), hasLength(2)); // once to open, once to check
    final write = writes(requests).single;
    expect(write.method, 'POST');
    expect(write.url.queryParameters, {'file': '/server.properties'});
    expect(write.bodyBytes, utf8.encode('motd=B\n'));
    expect(write.headers['Content-Type'], startsWith('text/plain'));
    expect(find.text('Saved'), findsOneWidget);
    expect(saveIsOn(tester), isFalse); // what is on screen is what the server has
  });

  testWidgets('a failed save keeps the text on screen and offers a Retry that works', (tester) async {
    final panel = _Panel()..reads.addAll(['motd=A\n', 'motd=A\n']);
    var writeTries = 0;
    panel.onWrite = (_) async => ++writeTries == 1 ? http.Response('', 500) : http.Response('', 204);
    final requests = await pumpEditor(tester, panel);

    await type(tester, 'motd=B\n');
    await tester.pump();
    await tester.tap(saveButton);
    await tester.pumpAndSettle();

    expect(writes(requests), hasLength(1));
    expect(field(tester).controller!.text, 'motd=B\n'); // the edit is not lost
    expect(find.textContaining('Could not save. Request failed (500)'), findsOneWidget);
    expect(saveIsOn(tester), isTrue); // still unsaved

    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();

    expect(writes(requests), hasLength(2));
    expect(writes(requests).last.bodyBytes, utf8.encode('motd=B\n'));
    expect(find.textContaining('Could not save.'), findsNothing);
    expect(find.text('Saved'), findsOneWidget);
  });

  testWidgets('a file that changed on the server asks before it is overwritten', (tester) async {
    final panel = _Panel()..reads.addAll(['motd=A\n', 'motd=OTHER\n', 'motd=OTHER\n']);
    final requests = await pumpEditor(tester, panel);

    await type(tester, 'motd=B\n');
    await tester.pump();
    await tester.tap(saveButton);
    await tester.pumpPastSpinner(); // the check is answered, the dialog is in
    expect(find.text('File changed on the server'), findsOneWidget);
    expect(writes(requests), isEmpty); // nothing is written before the answer

    await tester.tap(find.text('Keep editing'));
    await tester.pumpAndSettle();
    expect(writes(requests), isEmpty);
    expect(field(tester).controller!.text, 'motd=B\n');
    expect(find.textContaining('Could not save.'), findsNothing); // saying no is not a failure

    await tester.tap(saveButton);
    await tester.pumpPastSpinner();
    expect(find.text('File changed on the server'), findsOneWidget);
    expect(writes(requests), isEmpty);
    await tester.tap(find.text('Overwrite'));
    await tester.pumpAndSettle();

    expect(writes(requests).single.bodyBytes, utf8.encode('motd=B\n'));
    expect(find.text('Saved'), findsOneWidget);
  });

  testWidgets('when the check itself fails, nothing is written', (tester) async {
    for (final failedCheck in [500, http.ClientException('down', Uri.parse('https://panel.example.com'))]) {
      final panel = _Panel()..reads.addAll(['motd=A\n', failedCheck]);
      final requests = await pumpEditor(tester, panel);

      await type(tester, 'motd=B\n');
      await tester.pump();
      await tester.tap(saveButton);
      await tester.pumpAndSettle();

      expect(writes(requests), isEmpty, reason: '$failedCheck');
      expect(field(tester).controller!.text, 'motd=B\n');
      expect(find.textContaining('Could not save.'), findsOneWidget);
    }
  });

  testWidgets('a file that already has the new text is not written again', (tester) async {
    // The answer to an earlier save can be lost while the save itself worked.
    final panel = _Panel()..reads.addAll(['motd=A\n', 'motd=B\n']);
    final requests = await pumpEditor(tester, panel);

    await type(tester, 'motd=B\n');
    await tester.pump();
    await tester.tap(saveButton);
    await tester.pumpAndSettle();

    expect(writes(requests), isEmpty);
    expect(find.text('Saved'), findsOneWidget);
    expect(saveIsOn(tester), isFalse);
  });

  testWidgets('Windows line endings survive the editor', (tester) async {
    final panel = _Panel()..reads.addAll(['motd=A\r\n', 'motd=A\r\n']);
    final requests = await pumpEditor(tester, panel);

    expect(field(tester).controller!.text, 'motd=A\n'); // no hidden \r in the editor

    await type(tester, 'motd=A\nmotd2=B\n');
    await tester.pump();
    await tester.tap(saveButton);
    await tester.pumpAndSettle();

    expect(writes(requests).single.bodyBytes, utf8.encode('motd=A\r\nmotd2=B\r\n'));
  });

  testWidgets('the last line break stays exactly as the file had it', (tester) async {
    // No last line break in the file: Enter at the very end does not add one.
    var panel = _Panel()..reads.addAll(['a\nb', 'a\nb']);
    var requests = await pumpEditor(tester, panel);
    await type(tester, 'a\nb\nc\n\n');
    await tester.pump();
    await tester.tap(saveButton);
    await tester.pumpAndSettle();
    expect(writes(requests).single.bodyBytes, utf8.encode('a\nb\nc'));
    await tester.pumpWidget(const SizedBox.shrink());

    // A last line break in the file: deleting it without seeing it keeps it.
    panel = _Panel()..reads.addAll(['a\nb\n', 'a\nb\n']);
    requests = await pumpEditor(tester, panel);
    await type(tester, 'a\nB');
    await tester.pump();
    await tester.tap(saveButton);
    await tester.pumpAndSettle();
    expect(writes(requests).single.bodyBytes, utf8.encode('a\nB\n'));
  });

  testWidgets('a byte order mark survives the editor', (tester) async {
    final withBom = Uint8List.fromList([0xEF, 0xBB, 0xBF, ...utf8.encode('motd=A\n')]);
    final panel = _Panel()..reads.addAll([withBom, withBom]);
    final requests = await pumpEditor(tester, panel);

    expect(field(tester).controller!.text, 'motd=A\n');
    await type(tester, 'motd=B\n');
    await tester.pump();
    await tester.tap(saveButton);
    await tester.pumpAndSettle();

    expect(writes(requests).single.bodyBytes, [0xEF, 0xBB, 0xBF, ...utf8.encode('motd=B\n')]);
  });

  for (final (name, content) in <(String, Uint8List)>[
    ('a zip or jar', Uint8List.fromList([0x50, 0x4b, 0x03, 0x04, 0xff])),
    ('a UTF-16 file', Uint8List.fromList([0xff, 0xfe, 0x61, 0x00])),
    ('a file with a NUL byte', Uint8List.fromList(utf8.encode('hello\x00world'))),
  ]) {
    testWidgets('$name is not opened and nothing can be saved over it', (tester) async {
      final panel = _Panel()..reads.add(content);
      final requests = await pumpEditor(tester, panel);

      expect(find.byType(TextField), findsNothing);
      expect(find.byTooltip('Save'), findsNothing);
      expect(find.text(textFileProblemText(TextFileProblem.binary)), findsOneWidget);
      expect(writes(requests), isEmpty);
    });
  }

  testWidgets('a file with mixed line breaks is refused instead of being rewritten', (tester) async {
    final panel = _Panel()..reads.add('a\r\nb\nc\n');
    final requests = await pumpEditor(tester, panel);

    expect(find.byType(TextField), findsNothing);
    expect(find.text(textFileProblemText(TextFileProblem.lineBreaks)), findsOneWidget);
    expect(writes(requests), isEmpty);
  });

  testWidgets('a file the listing calls too large is never downloaded', (tester) async {
    final panel = _Panel()..reads.add('x');
    final requests = await pumpEditor(tester, panel, sizeBytes: maxEditFileBytes + 1);

    expect(reads(requests), isEmpty);
    expect(find.byType(TextField), findsNothing);
    expect(find.text(textFileProblemText(TextFileProblem.tooLarge)), findsOneWidget);
  });

  testWidgets('a file over 1 MB that arrives anyway is not opened', (tester) async {
    final panel = _Panel()..reads.add('a' * (maxEditFileBytes + 1));
    final requests = await pumpEditor(tester, panel);

    expect(reads(requests), hasLength(1));
    expect(find.byType(TextField), findsNothing);
    expect(find.byTooltip('Save'), findsNothing);
    expect(find.text(textFileProblemText(TextFileProblem.tooLarge)), findsOneWidget);
  });

  testWidgets('an edit that grows the file past 1 MB is not saved', (tester) async {
    final panel = _Panel()..reads.add('');
    final requests = await pumpEditor(tester, panel);

    await type(tester, 'a' * (maxEditFileBytes + 1));
    await tester.pump();
    await tester.tap(saveButton);
    await tester.pumpAndSettle();

    expect(writes(requests), isEmpty);
    expect(find.textContaining('Could not save. The file is now larger than 1 MB'), findsOneWidget);
    expect(field(tester).controller!.text, hasLength(maxEditFileBytes + 1)); // the text is still there
  });

  testWidgets('a failed or cut-off read never leads to a save', (tester) async {
    for (final failedRead in [
      500,
      http.ClientException('Connection closed while receiving data', Uri.parse('https://panel.example.com')),
      http.Response('', 302, headers: {'location': 'https://elsewhere.example.com/'}),
    ]) {
      final panel = _Panel()..reads.add(failedRead);
      final requests = await pumpEditor(tester, panel);

      expect(find.byType(TextField), findsNothing, reason: '$failedRead');
      expect(find.byTooltip('Save'), findsNothing);
      expect(find.text('Retry'), findsOneWidget);
      expect(writes(requests), isEmpty);
    }
  });

  testWidgets('a double tap on Save writes once', (tester) async {
    final panel = _Panel()..reads.addAll(['motd=A\n', 'motd=A\n']);
    final requests = await pumpEditor(tester, panel);

    await type(tester, 'motd=B\n');
    await tester.pump();
    await tester.tap(saveButton);
    await tester.tap(saveButton); // same frame: the button had no chance to go off
    await tester.pumpAndSettle();

    expect(writes(requests), hasLength(1));
    expect(reads(requests), hasLength(2));
  });

  testWidgets('a tap while a save is on its way does nothing', (tester) async {
    final panel = _Panel()..reads.addAll(['motd=A\n', 'motd=A\n']);
    final pendingWrite = Completer<http.Response>();
    panel.onWrite = (_) => pendingWrite.future;
    final requests = await pumpEditor(tester, panel);

    await type(tester, 'motd=B\n');
    await tester.pump();
    await tester.tap(saveButton);
    await tester.pump();
    await tester.pump();
    expect(writes(requests), hasLength(1)); // out, answer not in yet

    await tester.tap(saveButton);
    await tester.pump();
    pendingWrite.complete(http.Response('', 204));
    await tester.pumpAndSettle();

    expect(writes(requests), hasLength(1));
    expect(find.text('Saved'), findsOneWidget);
  });

  testWidgets('text typed while a save is on its way is kept, and still counts as unsaved', (tester) async {
    final panel = _Panel()..reads.addAll(['motd=A\n', 'motd=A\n']);
    final pendingWrite = Completer<http.Response>();
    panel.onWrite = (_) => pendingWrite.future;
    final requests = await pumpEditor(tester, panel);

    await type(tester, 'motd=B\n');
    await tester.pump();
    await tester.tap(saveButton);
    await tester.pump();
    await tester.pump();
    expect(writes(requests), hasLength(1)); // out, answer not in yet

    await type(tester, 'motd=B\npvp=true\n');
    await tester.pump();
    pendingWrite.complete(http.Response('', 204));
    await tester.pumpAndSettle();

    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, 'motd=B\npvp=true\n');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Discard changes?'), findsOneWidget);
  });

  testWidgets('Overwrite writes what is on screen, also when typing went on during the check', (tester) async {
    final panel = _Panel()..reads.addAll(['motd=A\n', 'motd=server\n']);
    final requests = await pumpEditor(tester, panel);

    await type(tester, 'motd=B\n');
    await tester.pump();
    await tester.tap(saveButton);
    // Straight into the field: the dialog may already hold the keyboard.
    field(tester).controller!.text = 'motd=BC\n';
    await tester.pumpPastSpinner();
    expect(find.text('File changed on the server'), findsOneWidget);
    await tester.tap(find.text('Overwrite'));
    await tester.pumpAndSettle();

    expect(writes(requests).single.body, 'motd=BC\n');
    expect(find.text('Saved'), findsOneWidget);
  });

  testWidgets('Windows line endings survive a save that left one line without a break', (tester) async {
    final panel = _Panel()..reads.addAll(['a\r\nb', 'a\r\nb', 'x']);
    final requests = await pumpEditor(tester, panel);

    for (final text in ['x', 'x\ny']) {
      await type(tester, text);
      await tester.pump();
      await tester.tap(saveButton);
      await tester.pumpAndSettle();
    }
    expect(writes(requests).map((request) => request.body), ['x', 'x\r\ny']);
  });

  testWidgets('text the editor could not open again is not written', (tester) async {
    final panel = _Panel()..reads.add('motd=A\n');
    final requests = await pumpEditor(tester, panel);

    await type(tester, 'motd=B\x00\n');
    await tester.pump();
    await tester.tap(saveButton);
    await tester.pumpAndSettle();

    expect(writes(requests), isEmpty);
    expect(find.textContaining('Could not save.'), findsOneWidget);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, 'motd=B\x00\n');
  });

  testWidgets('leaving with unsaved changes asks first', (tester) async {
    final panel = _Panel()..reads.add('motd=A\n');
    final requests = await pumpEditor(tester, panel);

    await type(tester, 'motd=B\n');
    await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(find.text('Discard changes?'), findsOneWidget);
    expect(find.text('Outside'), findsNothing);

    await tester.tap(find.text('Keep editing'));
    await tester.pumpAndSettle();
    expect(find.text('Outside'), findsNothing);
    expect(field(tester).controller!.text, 'motd=B\n');

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Discard'));
    await tester.pumpAndSettle();
    expect(find.text('Outside'), findsOneWidget);
    expect(writes(requests), isEmpty); // leaving never saves behind the user's back
  });

  testWidgets('a second back press while the dialog is up only closes the dialog', (tester) async {
    final panel = _Panel()..reads.add('motd=A\n');
    await pumpEditor(tester, panel);

    await type(tester, 'motd=B\n');
    await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.pump(); // the dialog is up
    await tester.binding.handlePopRoute(); // the second press lands on the dialog
    await tester.pumpAndSettle();

    expect(find.text('Discard changes?'), findsNothing);
    expect(find.text('Outside'), findsNothing); // the editor is still there
    expect(field(tester).controller!.text, 'motd=B\n'); // and so is the edit
  });

  testWidgets('a double tap on Discard leaves the editor only, not the page behind it', (tester) async {
    final panel = _Panel()..reads.add('motd=A\n');
    final requests = await pumpEditor(tester, panel);
    await type(tester, 'motd=B\n');
    await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    // Two taps landing in the same frame on the dialog's button.
    final onPressed = tester.widget<TextButton>(find.widgetWithText(TextButton, 'Discard')).onPressed!;
    onPressed();
    onPressed();
    await tester.pumpAndSettle();

    expect(find.text('Outside'), findsOneWidget);
    expect(writes(requests), isEmpty);
  });

  testWidgets('with nothing changed, back leaves without asking', (tester) async {
    final panel = _Panel()..reads.add('motd=A\n');
    await pumpEditor(tester, panel);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(find.text('Discard changes?'), findsNothing);
    expect(find.text('Outside'), findsOneWidget);
  });

  testWidgets('back does nothing in the middle of a save', (tester) async {
    final panel = _Panel()..reads.addAll(['motd=A\n', 'motd=A\n']);
    final pendingWrite = Completer<http.Response>();
    panel.onWrite = (_) => pendingWrite.future;
    final requests = await pumpEditor(tester, panel);

    await type(tester, 'motd=B\n');
    await tester.pump();
    await tester.tap(saveButton);
    await tester.pump();
    await tester.pump();
    expect(writes(requests), hasLength(1)); // the write is out, its answer is not in yet

    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.text('Discard changes?'), findsNothing);
    expect(find.text('Outside'), findsNothing);

    pendingWrite.complete(http.Response('', 204));
    await tester.pumpAndSettle();
    expect(find.text('Saved'), findsOneWidget);
  });

  testWidgets('a double tap on Retry does not let a slower read wipe typed text', (tester) async {
    var reads = 0;
    final firstRetry = Completer<http.Response>();
    final secondRetry = Completer<http.Response>();
    final api = PterodactylApiClient(credentials, client: MockClient((request) async {
      if (!request.url.path.endsWith('/files/contents')) return http.Response('', 404);
      reads++;
      if (reads == 1) return http.Response('', 500);
      if (reads == 2) return firstRetry.future;
      return secondRetry.future;
    }));
    addTearDown(api.close);
    await tester.pumpWidget(MaterialApp(
      home: FileEditorScreen(
        credentials: credentials,
        server: server,
        path: '/server.properties',
        apiClient: api,
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Retry'), findsOneWidget);

    final retry = tester.widget<TextButton>(find.widgetWithText(TextButton, 'Retry')).onPressed!;
    retry();
    retry();
    await tester.pump();

    // The later Retry is the one that counts. An older answer arriving after
    // it must not replace the text the newer read already put on screen.
    secondRetry.complete(http.Response.bytes(utf8.encode('motd=B\n'), 200, headers: {'content-type': 'text/plain'}));
    await tester.pumpAndSettle();
    expect(field(tester).controller!.text, 'motd=B\n');

    firstRetry.complete(http.Response.bytes(utf8.encode('motd=A\n'), 200, headers: {'content-type': 'text/plain'}));
    await tester.pumpAndSettle();
    expect(field(tester).controller!.text, 'motd=B\n');
    await type(tester, 'motd=C\n');
    await tester.pump();
    expect(field(tester).controller!.text, 'motd=C\n');
  });

  testWidgets('the Save button tells a screen reader what it does', (tester) async {
    final handle = tester.ensureSemantics();
    final panel = _Panel()..reads.add('motd=A\n');
    await pumpEditor(tester, panel);

    expect(tester.getSemantics(find.byIcon(Icons.save_outlined)).tooltip, 'Save');
    handle.dispose();
  });

  testWidgets('a save error keeps editor focus when the screen height crosses 480', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 640);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    final panel = _Panel()..reads.addAll(['motd=A\n', 'motd=A\n']);
    panel.onWrite = (_) async => http.Response('', 500);
    await pumpEditor(tester, panel);

    await type(tester, 'motd=B\n');
    await tester.pump();
    await tester.tap(saveButton);
    await tester.pumpAndSettle();
    expect(find.textContaining('Could not save.'), findsOneWidget);

    await tester.tap(find.byType(TextField));
    await tester.pump();
    final focus = tester.state<EditableTextState>(find.byType(EditableText)).widget.focusNode;
    expect(focus.hasFocus, isTrue);

    tester.view.physicalSize = const Size(360, 400);
    await tester.pump();
    expect(tester.state<EditableTextState>(find.byType(EditableText)).widget.focusNode.hasFocus, isTrue);
    expect(field(tester).controller!.text, 'motd=B\n');
  });

  testWidgets('Retry stays reachable after typing with the keyboard open', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(640, 360);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetViewInsets);

    final lines = List.generate(100, (i) => 'line $i').join('\n');
    final panel = _Panel()..reads.addAll(['$lines\n', '$lines\n']);
    panel.onWrite = (_) async => http.Response('', 500);
    await pumpEditor(tester, panel);

    await type(tester, '$lines\nchanged\n');
    await tester.pump();
    await tester.tap(saveButton);
    await tester.pumpAndSettle();
    expect(find.textContaining('Could not save.'), findsOneWidget);

    tester.view.viewInsets = const FakeViewPadding(bottom: 180);
    await tester.pump();
    await tester.tap(find.byType(TextField));
    await tester.pump();
    await type(tester, '$lines\nchanged again\n');
    await tester.pump();

    expect(find.text('Retry').hitTestable(), findsOneWidget);
  });

  testWidgets('a failed save keeps editor focus when the keyboard opens', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 800);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetViewInsets);

    final panel = _Panel()..reads.addAll(['motd=A\n', 'motd=A\n']);
    panel.onWrite = (_) async => http.Response('', 500);
    await pumpEditor(tester, panel);

    await type(tester, 'motd=B\n');
    await tester.pump();
    await tester.tap(saveButton);
    await tester.pumpAndSettle();
    expect(find.textContaining('Could not save.'), findsOneWidget);

    await tester.tap(find.byType(TextField));
    await tester.pump();
    expect(tester.state<EditableTextState>(find.byType(EditableText)).widget.focusNode.hasFocus, isTrue);

    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pump();
    expect(tester.state<EditableTextState>(find.byType(EditableText)).widget.focusNode.hasFocus, isTrue);
  });
}

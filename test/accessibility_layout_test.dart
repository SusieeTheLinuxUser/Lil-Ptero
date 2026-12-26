import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pterodactyl_mobile/api_client.dart';
import 'package:pterodactyl_mobile/credentials.dart';
import 'package:pterodactyl_mobile/models.dart';
import 'package:pterodactyl_mobile/screens/file_editor_screen.dart';
import 'package:pterodactyl_mobile/screens/server_detail_screen.dart';
import 'package:pterodactyl_mobile/screens/server_list_screen.dart';
import 'package:pterodactyl_mobile/screens/settings_screen.dart';
import 'package:pterodactyl_mobile/screens/setup_screen.dart';

const _login = Credentials(panelUrl: 'https://panel.example.com', apiKey: 'test');
const _server = PteroServer(identifier: 'abcd1234', name: 'Survival', cpuLimitPercent: 1600);
const _folder = 'world_the_end';

class _Panel extends PterodactylApiClient {
  _Panel() : super(_login);

  @override
  Future<List<PteroServer>> listServers() async => [_server];

  @override
  Future<ServerResources> getResources(String identifier) async =>
      const ServerResources(currentState: ServerState.running, cpuAbsolute: 1383.9);

  @override
  Future<WebsocketDetails> getWebsocketDetails(String identifier) async =>
      throw ApiException('You do not have permission for this action');

  @override
  Future<List<FileEntry>> listDirectory(String identifier, String directory) async =>
      const [FileEntry(name: _folder, isFile: false), FileEntry(name: 'server.properties')];

  @override
  Future<Uint8List> readFile(String identifier, String path) async => Uint8List(0);

  @override
  Future<void> writeFile(String identifier, String path, List<int> bytes) async =>
      throw ApiException('Forbidden', statusCode: 403);
}

void main() {
  for (final size in const [Size(320, 568), Size(360, 640), Size(568, 320), Size(640, 360)]) {
    for (final scale in [1.0, 1.3, 2.0]) {
      testWidgets('small phone $size at ${scale}x', (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetViewInsets);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final keyboard = FakeViewPadding(bottom: size.width > size.height ? 180 : 260);
        final panel = _Panel();
        addTearDown(panel.close);

        Future<void> show(Widget screen) async {
          await tester.pumpWidget(MaterialApp(home: screen, theme: ThemeData.dark()));
          await tester.pumpAndSettle();
        }

        // ensureVisible can scroll a parent TabBarView and hide the control
        // that was already on screen, so only scroll when it is not hittable.
        Future<void> reach(Finder finder) async {
          if (finder.hitTestable().evaluate().isEmpty) {
            await tester.ensureVisible(finder);
            await tester.pumpAndSettle();
          }
          expect(finder.hitTestable(), findsOneWidget);
        }

        await show(const SetupScreen());
        await tester.enterText(find.byType(TextField).first, 'https://');
        tester.view.viewInsets = keyboard;
        await tester.pumpAndSettle();
        await reach(find.text('Connect'));
        await tester.tap(find.text('Connect'));
        await tester.pumpAndSettle();
        final error = find.textContaining('Enter a valid panel');
        await reach(error);
        expect(tester.renderObject<RenderParagraph>(error).didExceedMaxLines, isFalse);
        tester.view.resetViewInsets();

        await show(const SettingsScreen(credentials: _login));
        await tester.scrollUntilVisible(find.text('Disconnect'), 160);
        await reach(find.text('Disconnect'));
        await show(ServerListScreen(credentials: _login, apiClient: _Panel()));
        await reach(find.text(_server.name));

        await show(ServerDetailScreen(credentials: _login, server: _server, apiClient: panel));
        for (final name in ['Overview', 'Console', 'Files']) {
          final tab = find.text(name);
          if (tab.hitTestable().evaluate().isEmpty) {
            await tester.ensureVisible(tab);
            await tester.pumpAndSettle();
          }
          final text = tester.renderObject<RenderParagraph>(tab);
          expect(text.didExceedMaxLines, isFalse, reason: name);
        }
        await reach(find.text('Console'));
        await tester.tap(find.text('Console'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump();
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pumpAndSettle();
        await reach(find.text('Reconnect'));

        await reach(find.text('Files'));
        await tester.tap(find.text('Files'));
        await tester.pumpAndSettle();
        await reach(find.byTooltip('Actions for $_folder'));
        await tester.tap(find.byTooltip('Actions for $_folder'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Delete'));
        await tester.pumpAndSettle();
        await reach(find.text("This can't be undone."));
        await reach(find.text('Cancel'));
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();

        await tester.tap(find.byTooltip('New folder'));
        await tester.pumpAndSettle();
        tester.view.viewInsets = keyboard;
        await tester.enterText(find.byType(TextField), '/');
        await tester.pumpAndSettle();
        await reach(find.byType(EditableText));
        await reach(find.text('Create'));
        await reach(find.text('Cancel'));
        await tester.tap(find.text('Cancel'));
        tester.view.resetViewInsets();
        await tester.pumpAndSettle();

        await show(FileEditorScreen(credentials: _login, server: _server, path: '/server.properties', apiClient: panel));
        await tester.enterText(find.byType(TextField), 'motd=New');
        tester.view.viewInsets = keyboard;
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Save'));
        await tester.pumpAndSettle();
        await reach(find.text('Retry'));
        await reach(find.byType(EditableText));
        expect(tester.getSemantics(find.byType(EditableText)), isSemantics(label: 'File contents'));
      });
    }
  }
}

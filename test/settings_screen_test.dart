import 'package:flutter/material.dart';
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_background_service_android/flutter_background_service_android.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pterodactyl_mobile/credentials.dart';
import 'package:pterodactyl_mobile/notification_prefs.dart';
import 'package:pterodactyl_mobile/screens/settings_screen.dart';
import 'package:pterodactyl_mobile/theme_prefs.dart';
import 'package:pterodactyl_mobile/update_prefs.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const notifications = MethodChannel('dexterous.com/flutter/local_notifications');
  const storage = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  const service = MethodChannel('id.flutter/background_service/android/method', JSONMethodCodec());
  const serviceEvents = EventChannel('id.flutter/background_service/android/event', JSONMethodCodec());
  const battery = MethodChannel('dev.susiee.lilptero/battery_optimization');

  final credentials = Credentials(panelUrl: 'https://panel.example.com', apiKey: 'ptlc_TESTKEY0000');

  late Map<String, String> store; // the "secure storage" contents
  late List<String> serviceCalls; // every background-service plugin call
  var serviceRunning = false; // what the service channel reports
  var notificationsGranted = true; // the answer to requestNotificationsPermission
  var failStorageWrites = false; // simulate a failing secure-storage write
  var failStorageDeletes = false; // simulate credential removal failing
  var failNextDelete = false; // the next delete fails once, then deletes work again
  var failApiKeyDeletes = false; // every api_key delete fails (the key is the secret)
  var failPanelUrlDeletes = false; // every panel_url delete fails
  var failConfigure = false; // simulate the background service rejecting configure()
  Completer<void>? deleteGate; // when set, delete/deleteAll hang until it completes

  setUp(() {
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    FlutterBackgroundServiceAndroid.registerWith();
    store = {};
    serviceCalls = [];
    serviceRunning = false;
    notificationsGranted = true;
    failStorageWrites = false;
    failStorageDeletes = false;
    failNextDelete = false;
    failApiKeyDeletes = false;
    failPanelUrlDeletes = false;
    failConfigure = false;
    deleteGate = null;
    ThemePrefs.accent.value = AccentPreset.green;
    NotificationPrefs.enabled.value = false;
    NotificationPrefs.resetQueue();
    UpdatePrefs.enabled.value = true;
    messenger.setMockMethodCallHandler(storage, (call) async {
      final args = (call.arguments as Map?)?.cast<String, dynamic>();
      final key = args?['key'] as String?;
      switch (call.method) {
        case 'read':
          return key == null ? null : store[key];
        case 'write':
          if (failStorageWrites) throw PlatformException(code: 'test_write_failure');
          final value = args?['value'] as String?;
          if (key != null && value != null) store[key] = value;
          return null;
        case 'delete':
          if (failStorageDeletes ||
              failNextDelete ||
              (key == 'api_key' && failApiKeyDeletes) ||
              (key == 'panel_url' && failPanelUrlDeletes)) {
            failNextDelete = false;
            throw PlatformException(code: 'test_delete_failure');
          }
          if (deleteGate != null) await deleteGate!.future;
          store.remove(key);
          return null;
        case 'deleteAll':
          if (failStorageDeletes) throw PlatformException(code: 'test_delete_failure');
          if (deleteGate != null) await deleteGate!.future;
          store.clear();
          return null;
        default:
          return null;
      }
    });
    messenger.setMockMethodCallHandler(service, (call) async {
      serviceCalls.add(call.method);
      switch (call.method) {
        case 'isServiceRunning':
          return serviceRunning;
        case 'configure':
          if (failConfigure) throw PlatformException(code: 'test_configure_failure');
          return true;
        case 'start':
          serviceRunning = true;
          return true;
        case 'sendData':
          // service.invoke('stopService') travels as sendData with a payload.
          final args = (call.arguments as Map?)?.cast<String, dynamic>();
          if (args?['method'] == 'stopService') serviceRunning = false;
          return true;
        default:
          return true;
      }
    });
    messenger.setMockStreamHandler(serviceEvents, MockStreamHandler.inline(onListen: (_, _) {}));
    messenger.setMockMethodCallHandler(notifications, (call) async =>
        call.method == 'requestNotificationsPermission' ? notificationsGranted : true);
    messenger.setMockMethodCallHandler(battery, (call) async => true);
    addTearDown(() {
      for (final channel in [notifications, storage, service, battery]) {
        messenger.setMockMethodCallHandler(channel, null);
      }
      messenger.setMockStreamHandler(serviceEvents, null);
      ThemePrefs.accent.value = AccentPreset.green;
      NotificationPrefs.enabled.value = false;
      UpdatePrefs.enabled.value = true;
    });
  });

  Future<void> pumpSettings(WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(home: SettingsScreen(credentials: credentials)));
    await tester.pump();
  }

  testWidgets('shows the panel URL and only a masked key, never the whole key', (tester) async {
    await pumpSettings(tester);
    expect(find.text('https://panel.example.com'), findsOneWidget);
    expect(find.text('ptlc••••••••0000'), findsOneWidget);
    expect(find.text('ptlc_TESTKEY0000'), findsNothing);
  });

  testWidgets('the accent color saves and survives a restart', (tester) async {
    await pumpSettings(tester);
    await tester.tap(find.text('Purple'));
    await tester.pump();

    expect(store['accent_preset'], 'purple');
    expect(ThemePrefs.accent.value, AccentPreset.purple);

    // Simulate an app restart: reload the prefs, then build a fresh screen.
    ThemePrefs.accent.value = AccentPreset.green; // forget the tap, so only load() can bring purple back
    await ThemePrefs.load();
    await pumpSettings(tester);
    expect(ThemePrefs.accent.value, AccentPreset.purple);
    final purpleColumn = find.ancestor(of: find.text('Purple'), matching: find.byType(Column)).first;
    expect(find.descendant(of: purpleColumn, matching: find.byIcon(Icons.check)), findsOneWidget);
  });

  testWidgets('the update check switch saves and survives a restart', (tester) async {
    await pumpSettings(tester);
    await tester.tap(find.text('Check for updates'));
    await tester.pump();

    expect(store['update_check_enabled'], 'false');
    expect(UpdatePrefs.enabled.value, isFalse);

    UpdatePrefs.enabled.value = true; // forget the tap, so only load() can turn it off again
    await UpdatePrefs.load(); // simulate an app restart
    await pumpSettings(tester);
    expect(UpdatePrefs.enabled.value, isFalse);
    final tile = find.ancestor(of: find.text('Check for updates'), matching: find.byType(SwitchListTile));
    final swtich = tester.widget<SwitchListTile>(tile);
    expect(swtich.value, isFalse);
  });

  testWidgets('turning the watcher on saves it, starts the service and shows the battery row',
      (tester) async {
    await pumpSettings(tester);
    expect(find.text('Disable battery optimization'), findsNothing);

    await tester.tap(find.text('Server status notifications'));
    await tester.pumpAndSettle();

    expect(store['notifications_enabled'], 'true');
    expect(NotificationPrefs.enabled.value, isTrue);
    expect(serviceCalls, containsAllInOrder(['configure', 'start']));
    expect(find.text('Disable battery optimization'), findsOneWidget);
  });

  testWidgets('turning the watcher off stops the service and hides the battery row', (tester) async {
    NotificationPrefs.enabled.value = true; // start from a watcher that runs
    serviceRunning = true;
    await pumpSettings(tester);

    await tester.tap(find.text('Server status notifications'));
    await tester.pumpAndSettle();

    expect(store['notifications_enabled'], 'false');
    expect(serviceCalls, contains('sendData'), reason: 'stop is invoked through sendData');
    expect(serviceRunning, isFalse);
    expect(find.text('Disable battery optimization'), findsNothing);
  });

  testWidgets('a denied notification permission keeps the watcher off with a hint', (tester) async {
    notificationsGranted = false;
    await pumpSettings(tester);

    await tester.tap(find.text('Server status notifications'));
    await tester.pumpAndSettle();

    expect(NotificationPrefs.enabled.value, isFalse);
    expect(store['notifications_enabled'], isNull);
    expect(find.text('Allow notifications for Pterodactyl Mobile in Android settings first.'),
        findsOneWidget);
    expect(find.text('Disable battery optimization'), findsNothing);
  });

  testWidgets('a failed save keeps the update switch on, stores nothing and shows a SnackBar',
      (tester) async {
    failStorageWrites = true;
    await pumpSettings(tester);

    await tester.tap(find.text('Check for updates'));
    await tester.pumpAndSettle();

    expect(UpdatePrefs.enabled.value, isTrue);
    expect(store.containsKey('update_check_enabled'), isFalse);
    final tile = find.ancestor(of: find.text('Check for updates'), matching: find.byType(SwitchListTile));
    expect(tester.widget<SwitchListTile>(tile).value, isTrue);
    expect(find.text("Couldn't save that setting. Please try again."), findsOneWidget);
  });

  testWidgets('a failed save keeps the watcher switch off, stores nothing and shows a SnackBar',
      (tester) async {
    failStorageWrites = true;
    await pumpSettings(tester);

    await tester.tap(find.text('Server status notifications'));
    await tester.pumpAndSettle();

    expect(NotificationPrefs.enabled.value, isFalse);
    expect(store.containsKey('notifications_enabled'), isFalse);
    final tile =
        find.ancestor(of: find.text('Server status notifications'), matching: find.byType(SwitchListTile));
    expect(tester.widget<SwitchListTile>(tile).value, isFalse);
    expect(find.text("Couldn't save that setting. Please try again."), findsOneWidget);
    expect(find.text('Disable battery optimization'), findsNothing);
  });

  testWidgets('a failed accent save keeps the old accent and shows a SnackBar', (tester) async {
    failStorageWrites = true;
    await pumpSettings(tester);

    await tester.tap(find.text('Purple'));
    await tester.pumpAndSettle();

    expect(ThemePrefs.accent.value, AccentPreset.green);
    expect(store.containsKey('accent_preset'), isFalse);
    expect(find.text("Couldn't save that setting. Please try again."), findsOneWidget);
  });

  testWidgets('Back during a slow disconnect cannot leave the server list signed in', (tester) async {
    store['api_key'] = credentials.apiKey;
    store['panel_url'] = credentials.panelUrl;
    deleteGate = Completer<void>();
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: Text('Servers'))));
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    navigator.push(MaterialPageRoute(builder: (_) => SettingsScreen(credentials: credentials)));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Disconnect'));
    await tester.tap(find.text('Disconnect'));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    deleteGate!.complete();
    await tester.pumpAndSettle();
    expect(store['api_key'], isNull);
    expect(find.text('Connect to Pterodactyl'), findsOneWidget);
    expect(navigator.canPop(), isFalse);
  });

  testWidgets('disconnect clears the login and lands back on setup', (tester) async {
    NotificationPrefs.enabled.value = true;
    store['panel_url'] = 'https://panel.example.com';
    store['api_key'] = 'ptlc_TESTKEY0000';
    await pumpSettings(tester);

    await tester.dragUntilVisible(find.text('Disconnect'), find.byType(ListView).first,
        const Offset(0, -300));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Disconnect'));
    await tester.pumpAndSettle();

    expect(store['panel_url'], isNull);
    expect(store['api_key'], isNull);
    expect(store['notifications_enabled'], 'false');
    expect(find.text('Connect to Pterodactyl'), findsOneWidget); // the setup app bar
  });

  testWidgets('disconnect keeps the watcher disabled even when stopping the service fails', (tester) async {
    NotificationPrefs.enabled.value = true;
    store['notifications_enabled'] = 'true';
    store['panel_url'] = 'https://panel.example.com';
    store['api_key'] = 'ptlc_TESTKEY0000';
    failConfigure = true;
    await pumpSettings(tester);

    await tester.dragUntilVisible(find.text('Disconnect'), find.byType(ListView).first,
        const Offset(0, -300));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Disconnect'));
    await tester.pumpAndSettle();

    // A restored 'true' would start the watcher logged-out on the next launch.
    expect(store['notifications_enabled'], 'false');
    expect(store['panel_url'], isNull);
    expect(store['api_key'], isNull);
    expect(find.text('Connect to Pterodactyl'), findsOneWidget);
  });

  testWidgets('a transient delete failure aborts with the login and all preferences intact', (tester) async {
    store['panel_url'] = 'https://panel.example.com';
    store['api_key'] = 'ptlc_TESTKEY0000';
    store['accent_preset'] = 'purple';
    store['update_check_enabled'] = 'false';
    failNextDelete = true; // the first delete (panel_url) fails once
    await pumpSettings(tester);

    await tester.dragUntilVisible(find.text('Disconnect'), find.byType(ListView).first,
        const Offset(0, -300));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Disconnect'));
    await tester.pumpAndSettle();

    // All-or-nothing: the aborted attempt left the login a complete pair, so a
    // restart reads it intact — no reset() (deleteAll), no pref wipe, no notice.
    expect(find.text('Connect to Pterodactyl'), findsNothing);
    expect(find.text("Couldn't remove your saved login. Please try again."), findsOneWidget);
    expect(store['panel_url'], 'https://panel.example.com');
    expect(store['api_key'], 'ptlc_TESTKEY0000');
    expect(store['accent_preset'], 'purple');
    expect(store['update_check_enabled'], 'false');
    expect(await Credentials.load(), isNotNull, reason: 'a restart reads the intact login — no reset, no notice');
  });

  testWidgets('a disconnect whose panel-url delete keeps failing never deletes the api key (CodeRabbit r4995457878)', (tester) async {
    store['panel_url'] = 'https://panel.example.com';
    store['api_key'] = 'ptlc_TESTKEY0000';
    store['accent_preset'] = 'purple';
    failPanelUrlDeletes = true; // panel_url deletes keep failing, api_key deletes would succeed
    await pumpSettings(tester);

    await tester.dragUntilVisible(find.text('Disconnect'), find.byType(ListView).first,
        const Offset(0, -300));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Disconnect'));
    await tester.pumpAndSettle();

    // Not logged out, and no half-written login is left behind: the key must
    // survive a failed url delete, otherwise the next start hits load()'s
    // StateError and reset() (deleteAll) wipes the accent/update/watcher prefs.
    expect(find.text('Connect to Pterodactyl'), findsNothing);
    expect(find.text("Couldn't remove your saved login. Please try again."), findsOneWidget);
    expect(store['panel_url'], 'https://panel.example.com');
    expect(store['api_key'], 'ptlc_TESTKEY0000', reason: 'all-or-nothing cleanup must not delete the key');
    expect(store['accent_preset'], 'purple');
    expect(await Credentials.load(), isNotNull, reason: 'restart reads the complete login, no wipe');
  });

  testWidgets('a disconnect whose api-key delete keeps failing restores the panel url and aborts', (tester) async {
    store['panel_url'] = 'https://panel.example.com';
    store['api_key'] = 'ptlc_TESTKEY0000';
    store['accent_preset'] = 'purple';
    failApiKeyDeletes = true; // panel_url is deleted, then the key delete fails and the url is written back
    await pumpSettings(tester);

    await tester.dragUntilVisible(find.text('Disconnect'), find.byType(ListView).first,
        const Offset(0, -300));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Disconnect'));
    await tester.pumpAndSettle();

    // Not logged out, and the login is still a complete pair.
    expect(find.text('Connect to Pterodactyl'), findsNothing);
    expect(find.text("Couldn't remove your saved login. Please try again."), findsOneWidget);
    expect(store['panel_url'], 'https://panel.example.com', reason: 'the deleted url is restored');
    expect(store['api_key'], 'ptlc_TESTKEY0000');
    expect(store['accent_preset'], 'purple', reason: 'an aborted disconnect must not wipe preferences either');
    expect(await Credentials.load(), isNotNull);
  });

  testWidgets('a failed disconnect puts the watcher back on if it was on', (tester) async {
    store['panel_url'] = 'https://panel.example.com';
    store['api_key'] = 'ptlc_TESTKEY0000';
    store['notifications_enabled'] = 'true';
    await NotificationPrefs.load();
    failStorageDeletes = true;
    await pumpSettings(tester);

    await tester.dragUntilVisible(find.text('Disconnect'), find.byType(ListView).first,
        const Offset(0, -300));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Disconnect'));
    await tester.pumpAndSettle();

    expect(find.text("Couldn't remove your saved login. Please try again."), findsOneWidget);
    expect(store['panel_url'], 'https://panel.example.com');
    expect(store['notifications_enabled'], 'true');
    expect(NotificationPrefs.enabled.value, isTrue);
    expect(serviceCalls, contains('start'));
  });

  testWidgets('a disconnect that fails to remove the login keeps opt-ins allowed', (tester) async {
    store['panel_url'] = 'https://panel.example.com';
    store['api_key'] = 'ptlc_TESTKEY0000';
    failStorageDeletes = true; // every delete inside Credentials.clearLogin() fails
    await pumpSettings(tester);

    await tester.dragUntilVisible(find.text('Disconnect'), find.byType(ListView).first,
        const Offset(0, -300));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Disconnect'));
    await tester.pumpAndSettle();

    // Still logged in, on the settings screen, with the removal error shown.
    expect(store['panel_url'], isNotNull);
    expect(find.text("Couldn't remove your saved login. Please try again."), findsOneWidget);

    // The shutdown must be unlatched: turning the watcher on works again.
    await tester.dragUntilVisible(find.text('Server status notifications'), find.byType(ListView).first,
        const Offset(0, 300));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Server status notifications'));
    await tester.pumpAndSettle();

    expect(store['notifications_enabled'], 'true');
    expect(NotificationPrefs.enabled.value, isTrue);
    expect(serviceCalls, contains('start'));
  });

  testWidgets('a watcher toggle during disconnect shows no permission hint', (tester) async {
    store['panel_url'] = 'https://panel.example.com';
    store['api_key'] = 'ptlc_TESTKEY0000';
    final gate = Completer<void>();
    deleteGate = gate; // credential removal hangs, so Settings stays mounted
    await pumpSettings(tester);

    await tester.dragUntilVisible(find.text('Disconnect'), find.byType(ListView).first,
        const Offset(0, -300));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Disconnect'));
    await tester.pumpAndSettle();
    expect(find.text('Connect to Pterodactyl'), findsNothing); // still on Settings

    await tester.dragUntilVisible(find.text('Server status notifications'), find.byType(ListView).first,
        const Offset(0, 300));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Server status notifications'));
    await tester.pumpAndSettle();

    // Rejected because of the shutdown — not reported as a permission denial.
    expect(
        find.text('Allow notifications for Pterodactyl Mobile in Android settings first.'), findsNothing);
    expect(store['notifications_enabled'], isNot('true'));
    expect(NotificationPrefs.enabled.value, isFalse);

    gate.complete(); // let the credential removal finish
    await tester.pumpAndSettle();
    expect(find.text('Connect to Pterodactyl'), findsOneWidget);
  });
}

import 'package:flutter/services.dart';
import 'package:flutter_background_service_android/flutter_background_service_android.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pterodactyl_mobile/credentials.dart';
import 'package:pterodactyl_mobile/main.dart';
import 'package:pterodactyl_mobile/notification_prefs.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  final calls = <String>[];

  Future<Object?> handler(MethodCall call) async {
    calls.add(call.method);
    if (call.method == 'read') {
      throw PlatformException(code: 'Exception encountered', message: 'read');
    }
    return null;
  }

  Future<Object?> nullHandler(MethodCall call) async {
    calls.add(call.method);
    return null;
  }

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    // The startup gate now stops the watcher on an unreadable login, which
    // leaves a queue future behind; it would never complete in the next
    // test's zone (see NotificationPrefs.resetQueue).
    NotificationPrefs.resetQueue();
    NotificationPrefs.enabled.value = false;
    calls.clear();
  });

  testWidgets('unreadable storage shows setup screen with notice and wipes storage', (
    WidgetTester tester,
  ) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, handler);
    await tester.pumpWidget(const PterodactylMobileApp());
    await tester.pumpAndSettle();

    expect(find.textContaining("couldn't be read"), findsOneWidget);
    expect(find.text('Connect'), findsOneWidget);
    expect(calls.where((m) => m == 'read').length, greaterThanOrEqualTo(2)); // retried before wiping
    expect(calls, contains('deleteAll'));
  });

  testWidgets('normal empty storage shows setup screen without notice', (WidgetTester tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, nullHandler);
    await tester.pumpWidget(const PterodactylMobileApp());
    await tester.pumpAndSettle();

    expect(find.textContaining("couldn't be read"), findsNothing);
    expect(calls, isNot(contains('deleteAll')));
  });

  test('Credentials.reset() forwards deleteAll to the plugin', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, nullHandler);
    await Credentials.reset();
    expect(calls, contains('deleteAll'));
  });

  // A save that failed between its two writes leaves one key behind.
  Future<Object?> partialHandler(MethodCall call) async {
    calls.add(call.method);
    final args = call.arguments as Map?;
    if (call.method == 'read') return args?['key'] == 'panel_url' ? 'https://panel.example.com' : null;
    return null;
  }

  test('a failed key write does not leave a partial login for startup to wipe', () async {
    final store = {'accent_preset': 'purple'};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map;
      final key = args['key'] as String;
      if (call.method == 'write') {
        if (key == 'api_key') throw PlatformException(code: 'write_failed');
        store[key] = args['value'] as String;
      }
      if (call.method == 'delete') store.remove(key);
      return store[key];
    });
    const login = Credentials(panelUrl: 'https://panel.example.com', apiKey: 'test-only');
    await expectLater(Credentials.save(login), throwsA(isA<PlatformException>()));
    expect(await Credentials.load(), isNull);
    expect(store, {'accent_preset': 'purple'});
  });

  test('a half-written save throws instead of reading as logged out', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, partialHandler);
    await expectLater(Credentials.load(), throwsA(isA<StateError>()));
  });

  test('clearLogin removes only the login keys and never calls deleteAll', () async {
    final store = {
      'panel_url': 'https://panel.example.com',
      'api_key': 'test-only',
      'accent_preset': 'purple',
      'update_check_enabled': 'false',
    };
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      final args = call.arguments as Map;
      final key = args['key'] as String;
      if (call.method == 'delete') store.remove(key);
      if (call.method == 'read') return store[key];
      if (call.method == 'deleteAll') store.clear();
      return null;
    });
    await Credentials.clearLogin();
    expect(calls.where((m) => m == 'delete'), hasLength(2));
    expect(calls, isNot(contains('deleteAll')), reason: 'a login removal must not wipe unrelated preferences');
    expect(store, {'accent_preset': 'purple', 'update_check_enabled': 'false'});
  });

  test('clearLogin throws unless both login keys were removed', () async {
    var failDeletes = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      final args = call.arguments as Map;
      final key = args['key'] as String;
      if (call.method == 'delete') {
        if (failDeletes > 0) {
          failDeletes--;
          throw PlatformException(code: 'delete_failed');
        }
        calls.add('removed:$key');
      }
      return null;
    });
    failDeletes = 1; // one key survives: a half-written login must abort the disconnect
    await expectLater(Credentials.clearLogin(), throwsA(isA<PlatformException>()));
    expect(calls.where((m) => m.startsWith('removed:')), hasLength(1));

    failDeletes = 0; // both deletes succeed
    await Credentials.clearLogin();
    expect(calls.where((m) => m.startsWith('removed:')), hasLength(3));
  });

  testWidgets('a half-written saved login shows setup with the notice and wipes storage', (
    WidgetTester tester,
  ) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, partialHandler);
    await tester.pumpWidget(const PterodactylMobileApp());
    await tester.pumpAndSettle();

    expect(find.textContaining("couldn't be read"), findsOneWidget);
    expect(find.text('Connect'), findsOneWidget);
    expect(calls, contains('deleteAll'));
  });

  testWidgets('a failed credential wipe still shuts the watcher down', (WidgetTester tester) async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const service = MethodChannel('id.flutter/background_service/android/method', JSONMethodCodec());
    const serviceEvents = EventChannel('id.flutter/background_service/android/event', JSONMethodCodec());
    const notifications = MethodChannel('dexterous.com/flutter/local_notifications');
    const wakeLock = MethodChannel('dev.susiee.lilptero/wake_lock');
    final serviceCalls = <String>[];
    var serviceRunning = false;
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    FlutterBackgroundServiceAndroid.registerWith();
    NotificationPrefs.resetQueue();
    addTearDown(() {
      NotificationPrefs.resetQueue();
      NotificationPrefs.enabled.value = false;
      for (final channel in [service, notifications, wakeLock]) {
        messenger.setMockMethodCallHandler(channel, null);
      }
      messenger.setMockStreamHandler(serviceEvents, null);
    });
    // Reads fail (unreadable login) and the wipe itself fails; writes work.
    // The saved opt-in stays readable so load() starts the watcher.
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map?;
      calls.add(call.method == 'write' ? 'write:${args?['key']}=${args?['value']}' : call.method);
      if (call.method == 'read') {
        if (args?['key'] == 'notifications_enabled') return 'true';
        throw PlatformException(code: 'Exception encountered', message: 'read');
      }
      if (call.method == 'deleteAll') {
        throw PlatformException(code: 'Exception encountered', message: 'deleteAll');
      }
      return null;
    });
    messenger.setMockMethodCallHandler(service, (call) async {
      serviceCalls.add(call.method);
      if (call.method == 'start') serviceRunning = true;
      if (call.method == 'isServiceRunning') return serviceRunning;
      return true;
    });
    messenger.setMockStreamHandler(serviceEvents, MockStreamHandler.inline(onListen: (_, _) {}));
    messenger.setMockMethodCallHandler(notifications, (call) async => true);
    messenger.setMockMethodCallHandler(wakeLock, (call) async => null);

    // The saved opt-in starts the watcher (as main() does before runApp)...
    await NotificationPrefs.load();
    expect(serviceCalls, contains('start'));
    // ...then the startup gate finds the login unreadable and the wipe fails.
    await tester.pumpWidget(const PterodactylMobileApp());
    await tester.pumpAndSettle();

    expect(find.textContaining("couldn't be read"), findsOneWidget);
    expect(calls, contains('deleteAll'));
    // The shutdown is still attempted: the opt-in is persisted off and the
    // running watcher is stopped, even though the credential wipe failed.
    expect(calls, contains('write:notifications_enabled=false'));
    expect(serviceCalls, contains('sendData'), reason: 'stopService is invoked through sendData');
  });

  testWidgets('an unreadable login also stops a watcher that the saved opt-in started', (
    WidgetTester tester,
  ) async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const service = MethodChannel('id.flutter/background_service/android/method', JSONMethodCodec());
    const serviceEvents = EventChannel('id.flutter/background_service/android/event', JSONMethodCodec());
    const notifications = MethodChannel('dexterous.com/flutter/local_notifications');
    final serviceCalls = <String>[];
    var serviceRunning = false;
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    FlutterBackgroundServiceAndroid.registerWith();
    NotificationPrefs.resetQueue();
    addTearDown(() {
      NotificationPrefs.resetQueue();
      NotificationPrefs.enabled.value = false;
      messenger.setMockMethodCallHandler(service, null);
      messenger.setMockStreamHandler(serviceEvents, null);
      messenger.setMockMethodCallHandler(notifications, null);
    });
    // The saved opt-in is readable, the login is not (e.g. after a restore).
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map?;
      calls.add(call.method == 'write' ? 'write:${args?['key']}=${args?['value']}' : call.method);
      if (call.method == 'read') {
        if (args?['key'] == 'notifications_enabled') return 'true';
        throw PlatformException(code: 'Exception encountered', message: 'read');
      }
      return null;
    });
    messenger.setMockMethodCallHandler(service, (call) async {
      serviceCalls.add(call.method);
      if (call.method == 'start') serviceRunning = true;
      if (call.method == 'isServiceRunning') return serviceRunning;
      return true;
    });
    messenger.setMockStreamHandler(serviceEvents, MockStreamHandler.inline(onListen: (_, _) {}));
    messenger.setMockMethodCallHandler(notifications, (call) async => true);

    // What main() does before runApp: the saved opt-in starts the watcher...
    await NotificationPrefs.load();
    expect(serviceCalls, contains('start'));
    // ...then the startup gate finds the login unreadable and wipes it.
    await tester.pumpWidget(const PterodactylMobileApp());
    await tester.pumpAndSettle();

    expect(find.textContaining("couldn't be read"), findsOneWidget);
    expect(calls, contains('deleteAll'));
    expect(calls, contains('write:notifications_enabled=false'),
        reason: 'the reset must persist the watcher off, or the next launch would restart it logged-out');
    expect(serviceCalls, contains('sendData'), reason: 'stopService is invoked through sendData');
  });
}

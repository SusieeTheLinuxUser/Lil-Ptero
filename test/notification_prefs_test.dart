import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_background_service_android/flutter_background_service_android.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pterodactyl_mobile/background_monitor.dart';
import 'package:pterodactyl_mobile/main.dart';
import 'package:pterodactyl_mobile/notification_prefs.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const notifications = MethodChannel('dexterous.com/flutter/local_notifications');
  const storage = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  const service = MethodChannel('id.flutter/background_service/android/method', JSONMethodCodec());
  const serviceEvents = EventChannel('id.flutter/background_service/android/event', JSONMethodCodec());
  const wakeLock = MethodChannel('dev.susiee.lilptero/wake_lock');

  late List<String> calls; // every plugin call, prefixed by channel
  late Map<String, String> stored; // the "secure storage" contents
  late List<Completer<void>> startGates; // when non-empty, each start() awaits the next gate
  late List<Completer<void>> configureGates; // same for configure()
  var failWrites = false; // simulate a failing secure-storage write
  var failConfigure = false; // simulate the background service rejecting configure()
  var failStart = false; // simulate the background service refusing start()
  var serviceRunning = false; // what isServiceRunning reports
  var failServiceQuery = false; // simulate the service channel rejecting isServiceRunning

  setUp(() {
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    FlutterBackgroundServiceAndroid.registerWith();
    calls = [];
    stored = {};
    startGates = [];
    configureGates = [];
    failWrites = false;
    failConfigure = false;
    failStart = false;
    serviceRunning = false;
    failServiceQuery = false;
    NotificationPrefs.resetQueue();
    messenger.setMockMethodCallHandler(storage, (call) async {
      final args = call.arguments as Map?;
      calls.add(call.method == 'write' ? 'storage.write:${args?['key']}=${args?['value']}' : 'storage.${call.method}');
      if (call.method == 'write') {
        if (failWrites) throw PlatformException(code: 'test_write_failure');
        stored[args?['key'] as String] = args?['value'] as String;
        return null;
      }
      if (call.method == 'delete') {
        stored.remove(args?['key']);
        return null;
      }
      return call.method == 'read' ? stored[args?['key']] : null;
    });
    messenger.setMockMethodCallHandler(service, (call) async {
      calls.add('service.${call.method}');
      if (call.method == 'configure') {
        calls.add('service.configure.boot=${(call.arguments as Map)['auto_start_on_boot']}');
        if (failConfigure) throw PlatformException(code: 'test_configure_failure');
        if (configureGates.isNotEmpty) await configureGates.removeAt(0).future;
      }
      if (call.method == 'start') {
        if (failStart) throw PlatformException(code: 'test_start_failure');
        if (startGates.isNotEmpty) await startGates.removeAt(0).future;
      }
      if (call.method == 'isServiceRunning') {
        if (failServiceQuery) throw PlatformException(code: 'test_isrunning_failure');
        return serviceRunning;
      }
      return true;
    });
    messenger.setMockStreamHandler(serviceEvents, MockStreamHandler.inline(onListen: (_, _) {}));
    // Default: notifications are allowed (areNotificationsEnabled -> true);
    // permission() overrides this for the tests that care.
    messenger.setMockMethodCallHandler(notifications, (call) async {
      calls.add('notifications.${call.method}');
      return true;
    });
    messenger.setMockMethodCallHandler(wakeLock, (call) async {
      calls.add('wake_lock.${call.method}');
      return null;
    });
    addTearDown(() {
      for (final channel in [notifications, storage, service, wakeLock]) {
        messenger.setMockMethodCallHandler(channel, null);
      }
      messenger.setMockStreamHandler(serviceEvents, null);
      NotificationPrefs.enabled.value = false;
    });
  });

  void permission({required bool granted}) {
    messenger.setMockMethodCallHandler(notifications, (call) async {
      calls.add('notifications.${call.method}');
      return call.method == 'requestNotificationsPermission' ? granted : true;
    });
  }

  Future<void> flush() async {
    for (var i = 0; i < 100; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  test('turning the monitor on with notifications denied stays off and saves nothing', () async {
    permission(granted: false);
    expect(await NotificationPrefs.setEnabled(true), isFalse);
    expect(calls, contains('notifications.requestNotificationsPermission'));
    expect(NotificationPrefs.enabled.value, isFalse);
    // A permission denial is distinguishable from a shutdown rejection.
    expect(NotificationPrefs.shutdownInProgress, isFalse);
    expect(calls.where((c) => !c.startsWith('notifications.')), isEmpty);
  });

  test('turning the monitor on with notifications granted saves it and starts the service', () async {
    permission(granted: true);
    expect(await NotificationPrefs.setEnabled(true), isTrue);
    expect(NotificationPrefs.enabled.value, isTrue);
    expect(calls, containsAllInOrder(['storage.write:notifications_enabled=true', 'service.configure', 'service.start']));
  });

  test('a saved true loads as on and starts the service', () async {
    stored['notifications_enabled'] = 'true';
    await NotificationPrefs.load();
    expect(NotificationPrefs.enabled.value, isTrue);
    expect(calls, containsAllInOrder(['service.configure', 'service.start']));
  });

  test('a saved true with the notification permission revoked loads as off, boot-start off and starts nothing',
      () async {
    stored['notifications_enabled'] = 'true';
    serviceRunning = true; // the plugin respawned the watcher before the app opened
    messenger.setMockMethodCallHandler(notifications, (call) async {
      calls.add('notifications.${call.method}');
      if (call.method == 'areNotificationsEnabled') return false;
      return true;
    });
    await NotificationPrefs.load();
    expect(NotificationPrefs.enabled.value, isFalse,
        reason: 'every alert would be silently dropped, so the watcher must not run');
    expect(stored['notifications_enabled'], 'true',
        reason: 'the saved opt-in stays, so re-granting the permission starts it on the next launch');
    expect(calls.where((c) => c.startsWith('service.start')), isEmpty);
    expect(calls, contains('service.configure.boot=false'),
        reason: "the plugin's BootReceiver restarts the service without checking the permission");
    expect(calls, contains('service.sendData'),
        reason: 'stopService is invoked through sendData, so the running watcher is actually stopped');
  });

  test('stopping the watcher always cancels the release alarm (and drains the lock), even when the service reports not running',
      () async {
    // A watchdog respawn after the retry window can hold the lock while the
    // service reports not running; stop() must still send cancelReleaseAlarm,
    // which drains the lock on the platform side.
    serviceRunning = false;
    await BackgroundMonitor.stop();
    expect(calls, isNot(contains('service.sendData')), reason: 'nothing to stop when the service is not running');
    expect(calls, contains('wake_lock.cancelReleaseAlarm'),
        reason: 'the shutdown path must always cancel the alarm so the platform side can drain any held lock');
  });

  test('starting the watcher asks the platform side to release the plugin wakelock', () async {
    stored['notifications_enabled'] = 'true';
    await NotificationPrefs.load();
    expect(calls, contains('service.start'));
    expect(calls, contains('wake_lock.releasePluginLock'),
        reason: 'the in-app release path must fire on every start, or the lock is held for the process lifetime');
  });

  test('the resume check stops a revoked watcher without clearing the saved opt-in and re-grant restarts it',
      () async {
    stored['notifications_enabled'] = 'true';
    NotificationPrefs.enabled.value = true; // the watcher is running
    serviceRunning = true;
    messenger.setMockMethodCallHandler(notifications, (call) async {
      calls.add('notifications.${call.method}');
      if (call.method == 'areNotificationsEnabled') return false;
      return true;
    });

    expect(await NotificationPrefs.stopIfPermissionRevoked(), isTrue);
    expect(NotificationPrefs.enabled.value, isFalse);
    expect(stored['notifications_enabled'], 'true',
        reason: 'revocation must not persist off — only an explicit switch-off or Disconnect may');
    expect(calls, contains('service.configure.boot=false'));
    expect(calls, contains('service.sendData'), reason: 'the running watcher is stopped via stopService');
    expect(calls, contains('wake_lock.cancelReleaseAlarm'),
        reason: 'the repeating release alarm is canceled when the watcher stops');

    // Permission re-granted in Android settings: the next launch restarts
    // the watcher on the saved opt-in.
    messenger.setMockMethodCallHandler(notifications, (call) async {
      calls.add('notifications.${call.method}');
      return true;
    });
    serviceRunning = false; // the stopped service no longer reports running
    await NotificationPrefs.load();
    expect(NotificationPrefs.enabled.value, isTrue);
    expect(calls, contains('service.start'));
    expect(calls, contains('service.configure.boot=true'));
  });

  test('a failed cleanup during revocation keeps the watcher on and retryable', () async {
    stored['notifications_enabled'] = 'true';
    NotificationPrefs.enabled.value = true; // the watcher is running
    serviceRunning = true;
    failConfigure = true; // configure() rejects, so the cleanup cannot complete
    messenger.setMockMethodCallHandler(notifications, (call) async {
      calls.add('notifications.${call.method}');
      if (call.method == 'areNotificationsEnabled') return false;
      return true;
    });

    expect(await NotificationPrefs.stopIfPermissionRevoked(), isFalse,
        reason: 'cleanup did not complete, so it must stay retryable, not report success');
    expect(NotificationPrefs.enabled.value, isTrue,
        reason: 'the switch must not show off while the watcher still runs');

    // Next resume with the channel healthy again: the cleanup completes.
    failConfigure = false;
    expect(await NotificationPrefs.stopIfPermissionRevoked(), isTrue);
    expect(NotificationPrefs.enabled.value, isFalse);
    expect(stored['notifications_enabled'], 'true', reason: 'the saved opt-in is never cleared here');
  });

  test('a failed startup stop is tracked and retried on resume, keeping the saved opt-in', () async {
    stored['notifications_enabled'] = 'true';
    serviceRunning = true; // the plugin respawned the watcher before the app opened
    failServiceQuery = true; // stop() throws before it can send stopService
    messenger.setMockMethodCallHandler(notifications, (call) async {
      calls.add('notifications.${call.method}');
      if (call.method == 'areNotificationsEnabled') return false;
      return true;
    });
    await NotificationPrefs.load();
    expect(NotificationPrefs.enabled.value, isFalse, reason: 'the switch shows off (permission revoked)');
    expect(calls, isNot(contains('service.sendData')), reason: 'the stop threw before stopService could be sent');

    // Resume while the channel still fails: cleanup stays pending, not reported done.
    expect(await NotificationPrefs.stopIfPermissionRevoked(), isFalse);
    expect(NotificationPrefs.enabled.value, isFalse);

    // Channel healthy again: the resume retries and completes the stop.
    failServiceQuery = false;
    expect(await NotificationPrefs.stopIfPermissionRevoked(), isTrue);
    expect(calls, contains('service.sendData'), reason: 'the retried cleanup sends stopService');
    expect(stored['notifications_enabled'], 'true', reason: 'the saved opt-in is preserved throughout');
  });

  test('a successful opt-in supersedes pending startup cleanup on the next resume', () async {
    stored['notifications_enabled'] = 'true';
    serviceRunning = true;
    failServiceQuery = true; // the startup stop fails
    messenger.setMockMethodCallHandler(notifications, (call) async {
      calls.add('notifications.${call.method}');
      if (call.method == 'areNotificationsEnabled') return false; // revoked at startup
      return true;
    });
    await NotificationPrefs.load();
    expect(NotificationPrefs.enabled.value, isFalse);
    expect(await NotificationPrefs.stopIfPermissionRevoked(), isFalse, reason: 'cleanup still failing');

    // Permission re-granted and the user explicitly opts in: the watcher starts.
    permission(granted: true); // areNotificationsEnabled -> true now too
    failServiceQuery = false;
    serviceRunning = false;
    expect(await NotificationPrefs.setEnabled(true), isTrue);
    expect(NotificationPrefs.enabled.value, isTrue);
    expect(calls, contains('service.start'));

    // The next resume must not stop the freshly started watcher or show the hint.
    final stopsBefore = calls.where((c) => c == 'service.sendData').length;
    expect(await NotificationPrefs.stopIfPermissionRevoked(), isFalse);
    expect(NotificationPrefs.enabled.value, isTrue, reason: 'the opt-in superseded the pending cleanup');
    expect(calls.where((c) => c == 'service.sendData').length, stopsBefore,
        reason: 'no stop is sent on resume after a successful opt-in');
  });

  test('a failed configure in the denied startup branch stays retryable on resume', () async {
    stored['notifications_enabled'] = 'true';
    serviceRunning = true;
    failConfigure = true; // configure() rejects during the denied cleanup
    messenger.setMockMethodCallHandler(notifications, (call) async {
      calls.add('notifications.${call.method}');
      if (call.method == 'areNotificationsEnabled') return false;
      return true;
    });

    await NotificationPrefs.load(); // must not throw even though configure failed
    expect(NotificationPrefs.enabled.value, isFalse);
    expect(await NotificationPrefs.stopIfPermissionRevoked(), isFalse, reason: 'cleanup still failing');

    // Channel healthy again: the resume retries and completes the cleanup.
    failConfigure = false;
    expect(await NotificationPrefs.stopIfPermissionRevoked(), isTrue);
    expect(calls, contains('service.sendData'), reason: 'the retried cleanup sends stopService');
    expect(stored['notifications_enabled'], 'true', reason: 'the saved opt-in is preserved');
  });

  test('the resume check leaves an allowed or stopped watcher alone', () async {
    permission(granted: true); // areNotificationsEnabled -> true as well
    NotificationPrefs.enabled.value = true;
    expect(await NotificationPrefs.stopIfPermissionRevoked(), isFalse);
    expect(NotificationPrefs.enabled.value, isTrue);

    NotificationPrefs.enabled.value = false;
    expect(await NotificationPrefs.stopIfPermissionRevoked(), isFalse);
  });

  testWidgets('an app resume with the permission revoked stops the watcher and shows a hint', (tester) async {
    stored['notifications_enabled'] = 'true';
    NotificationPrefs.enabled.value = true; // the watcher is running
    serviceRunning = true;
    messenger.setMockMethodCallHandler(notifications, (call) async {
      calls.add('notifications.${call.method}');
      if (call.method == 'areNotificationsEnabled') return false;
      return true;
    });
    await tester.pumpWidget(const PterodactylMobileApp());

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();

    expect(NotificationPrefs.enabled.value, isFalse);
    expect(stored['notifications_enabled'], 'true', reason: 'the saved opt-in survives revocation');
    expect(
      find.text('Notifications were disabled in Android settings, so the server watcher was turned off.'),
      findsOneWidget,
    );
  });

  test('a saved true whose service start fails loads as off, keeps the saved opt-in and does not throw',
      () async {
    stored['notifications_enabled'] = 'true';
    failStart = true;
    await NotificationPrefs.load(); // must not throw
    expect(NotificationPrefs.enabled.value, isFalse, reason: 'the switch must not show on while the service is dead');
    expect(stored['notifications_enabled'], 'true', reason: 'the saved opt-in stays so the next launch retries');
    expect(calls, contains('service.start'));
  });

  test('a junk saved value loads as off and starts nothing', () async {
    // e.g. written by a different app version — anything but exactly 'true'.
    stored['notifications_enabled'] = 'maybe';
    await NotificationPrefs.load();
    expect(NotificationPrefs.enabled.value, isFalse);
    expect(calls.where((c) => c.startsWith('service.start')), isEmpty);
  });

  test('a saved off choice stops a leftover running watcher', () async {
    serviceRunning = true;
    await NotificationPrefs.load();
    expect(NotificationPrefs.enabled.value, isFalse);
    expect(calls, contains('service.sendData'), reason: 'stopService is invoked through sendData');
  });

  test('a failed storage write keeps the monitor off, restores the old value and rethrows', () async {
    permission(granted: true);
    failWrites = true;
    await expectLater(NotificationPrefs.setEnabled(true), throwsA(isA<PlatformException>()));
    expect(NotificationPrefs.enabled.value, isFalse);
    expect(
      calls,
      containsAllInOrder([
        'storage.write:notifications_enabled=true',
        'storage.write:notifications_enabled=false', // best-effort restore of the previous value
        'service.configure', // best-effort restore of the boot config
      ]),
    );
    expect(calls.where((c) => c == 'service.start'), isEmpty);
  });

  test('a failed service configure keeps the monitor off, restores the saved value and rethrows',
      () async {
    permission(granted: true);
    failConfigure = true;
    await expectLater(NotificationPrefs.setEnabled(true), throwsA(isA<PlatformException>()));
    expect(NotificationPrefs.enabled.value, isFalse);
    expect(
      calls,
      containsAllInOrder([
        'storage.write:notifications_enabled=true',
        'service.configure',
        'storage.write:notifications_enabled=false', // best-effort restore of the previous value
        'service.configure',
      ]),
    );
    expect(calls.where((c) => c == 'service.start'), isEmpty);
  });

  test('overlapping enable requests are serialized: a failed first request cannot roll back the second',
      () async {
    permission(granted: true);
    final gate = Completer<void>();
    startGates.add(gate); // the first request's start() hangs on this gate
    startGates.add(Completer<void>()..complete()); // the second request's start() succeeds immediately
    final first = NotificationPrefs.setEnabled(true);
    final second = NotificationPrefs.setEnabled(true);
    await flush(); // let the first request reach its start call
    gate.completeError(PlatformException(code: 'test_start_failure'));
    await expectLater(first, throwsA(isA<PlatformException>()));
    expect(await second, isTrue);
    expect(NotificationPrefs.enabled.value, isTrue);
    expect(stored['notifications_enabled'], 'true'); // not rolled back to false by the failed first request
  });

  test('the disconnect shutdown keeps the disabled choice even when configure fails', () async {
    stored['notifications_enabled'] = 'true';
    NotificationPrefs.enabled.value = true;
    failConfigure = true;
    await NotificationPrefs.disableForDisconnect(); // must not throw
    expect(stored['notifications_enabled'], 'false'); // not restored to true
    expect(NotificationPrefs.enabled.value, isFalse);
  });

  test('the disconnect shutdown deletes the key when the write fails', () async {
    stored['notifications_enabled'] = 'true';
    NotificationPrefs.enabled.value = true;
    failWrites = true;
    await NotificationPrefs.disableForDisconnect(); // must not throw
    expect(stored.containsKey('notifications_enabled'), isFalse); // absent reads as disabled in load()
    expect(NotificationPrefs.enabled.value, isFalse);
  });

  test('a disconnect queued behind an in-flight opt-in runs only after it settles', () async {
    permission(granted: true);
    final gate = Completer<void>();
    startGates.add(gate); // the opt-in's start() hangs on this gate
    final enable = NotificationPrefs.setEnabled(true);
    await flush();
    final disconnect = NotificationPrefs.disableForDisconnect();
    await flush();
    // The shutdown must not have written 'false' while the opt-in is in flight.
    expect(stored['notifications_enabled'], 'true');
    gate.complete();
    expect(await enable, isTrue);
    await disconnect;
    expect(stored['notifications_enabled'], 'false');
    expect(NotificationPrefs.enabled.value, isFalse);
  });

  test('an opt-in queued behind a disconnect shutdown is rejected', () async {
    permission(granted: true);
    stored['notifications_enabled'] = 'true';
    NotificationPrefs.enabled.value = true;
    final disconnect = NotificationPrefs.disableForDisconnect();
    final optIn = NotificationPrefs.setEnabled(true); // e.g. tapped while disconnect is awaiting
    await disconnect;
    expect(await optIn, isFalse);
    // The rejection is a shutdown, not a permission denial.
    expect(NotificationPrefs.shutdownInProgress, isTrue);
    expect(stored['notifications_enabled'], 'false');
    expect(NotificationPrefs.enabled.value, isFalse);
    expect(calls.where((c) => c == 'service.start'), isEmpty);
  });

  test('a queued disconnect writes false after a failed in-flight disable rolls back', () async {
    permission(granted: true);
    stored['notifications_enabled'] = 'true';
    await NotificationPrefs.load(); // saved opt-in true, service started, enabled true
    // The in-flight disable hangs in configure; when it fails, its rollback
    // writes the previous 'true' again. The disconnect is queued behind it.
    final gate = Completer<void>();
    configureGates.add(gate);
    final disable = NotificationPrefs.setEnabled(false);
    await flush();
    final disconnect = NotificationPrefs.disableForDisconnect();
    gate.completeError(PlatformException(code: 'test_configure_failure'));
    await expectLater(disable, throwsA(isA<PlatformException>()));
    await disconnect;
    // The shutdown must be the last write, after the rollback's 'true'.
    final writes = calls.where((c) => c.startsWith('storage.write:notifications_enabled')).toList();
    expect(writes, containsAllInOrder(['storage.write:notifications_enabled=true']));
    expect(writes.last, 'storage.write:notifications_enabled=false');
    expect(stored['notifications_enabled'], 'false');
    expect(NotificationPrefs.enabled.value, isFalse);
  });

  test('a failed enable after a failed startup start rolls back to the saved opt-in, not the service state',
      () async {
    permission(granted: true);
    stored['notifications_enabled'] = 'true';
    failStart = true;
    await NotificationPrefs.load();
    expect(NotificationPrefs.enabled.value, isFalse, reason: 'service state stays off after a failed start');
    expect(stored['notifications_enabled'], 'true', reason: 'the saved opt-in is kept');

    // Toggling on fails again: the rollback must restore the saved 'true' and
    // boot startup — capturing the service-state false would persist 'false'
    // and lose the opt-in for every later launch.
    await expectLater(NotificationPrefs.setEnabled(true), throwsA(isA<PlatformException>()));
    expect(NotificationPrefs.enabled.value, isFalse, reason: 'stays off after the failed retry');
    expect(stored['notifications_enabled'], 'true');
    final bootCalls = calls.where((c) => c.startsWith('service.configure.boot=')).toList();
    expect(bootCalls, isNotEmpty);
    expect(bootCalls.last, 'service.configure.boot=true');

    // A later successful retry flips the switch on.
    failStart = false;
    expect(await NotificationPrefs.setEnabled(true), isTrue);
    expect(NotificationPrefs.enabled.value, isTrue);
    expect(stored['notifications_enabled'], 'true');
  });

  test('a new session accepts opt-ins again after a disconnect shutdown', () async {
    permission(granted: true);
    await NotificationPrefs.disableForDisconnect();
    expect(await NotificationPrefs.setEnabled(true), isFalse); // still the disconnected session
    NotificationPrefs.newSession(); // a fresh login
    expect(await NotificationPrefs.setEnabled(true), isTrue);
    expect(NotificationPrefs.enabled.value, isTrue);
    expect(stored['notifications_enabled'], 'true');
  });
}

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pterodactyl_mobile/update_prefs.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const storage = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  const installInfo = MethodChannel('dev.susiee.lilptero/install_info');

  const lastCheckKey = 'update_check_last_ms';

  late Map<String, String> store; // the "secure storage" contents
  late List<String> requests; // every HTTP request that was actually made
  var failWrites = false; // simulate a failing secure-storage write

  setUp(() {
    store = {};
    requests = [];
    failWrites = false;
    UpdatePrefs.enabled.value = true;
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
        default:
          return null;
      }
    });
    // F-Droid client: the update check asks F-Droid, never GitHub.
    messenger.setMockMethodCallHandler(installInfo, (call) async {
      return call.method == 'installer' ? 'org.fdroid.fdroid' : null;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(storage, null);
    messenger.setMockMethodCallHandler(installInfo, null);
  });

  /// An F-Droid client that records every request it gets.
  http.Client fdroidClient(Future<http.Response> Function(http.Request request) handler) {
    return MockClient((request) {
      requests.add(request.url.toString());
      return handler(request);
    });
  }

  /// Pumps a minimal app so [updateScaffoldMessengerKey] has a state, the
  /// way the real app has after its first frame.
  Future<void> pumpApp(WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(
      scaffoldMessengerKey: updateScaffoldMessengerKey,
      home: const Scaffold(body: SizedBox.shrink()),
    ));
    await tester.pump();
  }

  testWidgets('a failed check does not stamp the 24h timer', (tester) async {
    await pumpApp(tester);
    await UpdatePrefs.maybeCheckAndNotify(
      fdroidClient: fdroidClient((_) async => throw http.ClientException('offline')),
    );
    expect(requests, isNotEmpty, reason: 'the check should have been attempted');
    expect(store.containsKey(lastCheckKey), isFalse);
  });

  testWidgets('an unreadable 200 body does not stamp the 24h timer', (tester) async {
    await pumpApp(tester);
    await UpdatePrefs.maybeCheckAndNotify(
      fdroidClient: fdroidClient((_) async => http.Response('<html>error</html>', 200)),
    );
    expect(store.containsKey(lastCheckKey), isFalse);
  });

  testWidgets('an HTTP error does not stamp the 24h timer', (tester) async {
    await pumpApp(tester);
    await UpdatePrefs.maybeCheckAndNotify(
      fdroidClient: fdroidClient((_) async => http.Response('boom', 500)),
    );
    expect(store.containsKey(lastCheckKey), isFalse);
  });

  testWidgets('a successful check stamps the 24h timer', (tester) async {
    await pumpApp(tester);
    await UpdatePrefs.maybeCheckAndNotify(
      fdroidClient: fdroidClient((_) async => http.Response(
            '{"suggestedVersionCode":5,"packages":[{"versionName":"0.1.4","versionCode":5}]}',
            200,
          )),
    );
    final stamp = int.tryParse(store[lastCheckKey] ?? '');
    expect(stamp, isNotNull);
    expect((DateTime.now().millisecondsSinceEpoch - stamp!).abs(), lessThan(60000));
  });

  testWidgets('a newer version stamps the 24h timer', (tester) async {
    await pumpApp(tester);
    await UpdatePrefs.maybeCheckAndNotify(
      fdroidClient: fdroidClient((_) async => http.Response(
            '{"suggestedVersionCode":999,"packages":[{"versionName":"99.0.0","versionCode":999}]}',
            200,
          )),
    );
    expect(store.containsKey(lastCheckKey), isTrue);
  });

  test('a newer version found before the first frame does not stamp the timer', () async {
    // No pumpApp: updateScaffoldMessengerKey.currentState is null, the way
    // it is when the check finishes before the first MaterialApp frame. The
    // banner can't be shown, so the check must be retried on the next launch.
    await UpdatePrefs.maybeCheckAndNotify(
      fdroidClient: fdroidClient((_) async => http.Response(
            '{"suggestedVersionCode":999,"packages":[{"versionName":"99.0.0","versionCode":999}]}',
            200,
          )),
    );
    expect(requests, isNotEmpty);
    expect(store.containsKey(lastCheckKey), isFalse);
  });

  testWidgets('"not listed on F-Droid yet" (404) stamps the 24h timer', (tester) async {
    await pumpApp(tester);
    await UpdatePrefs.maybeCheckAndNotify(
      fdroidClient: fdroidClient((_) async => http.Response('not found', 404)),
    );
    expect(store.containsKey(lastCheckKey), isTrue);
  });

  test('a disabled update check performs no request and stamps nothing', () async {
    // Opted out (or an unreadable saved value that defaulted to off): the
    // app must not phone home at all.
    UpdatePrefs.enabled.value = false;
    await UpdatePrefs.maybeCheckAndNotify(
      fdroidClient: fdroidClient((_) async => http.Response('{}', 200)),
    );
    expect(requests, isEmpty, reason: 'an opted-out check must not phone home at all');
    expect(store.containsKey(lastCheckKey), isFalse);
  });

  test('a check from the last 24h asks nothing at all', () async {
    store[lastCheckKey] = DateTime.now().millisecondsSinceEpoch.toString();
    await UpdatePrefs.maybeCheckAndNotify(
      fdroidClient: fdroidClient((_) async => http.Response('{}', 200)),
    );
    expect(requests, isEmpty);
  });

  testWidgets('a junk last-check stamp is ignored and the check runs', (tester) async {
    store[lastCheckKey] = 'not-a-number';
    await pumpApp(tester);
    await UpdatePrefs.maybeCheckAndNotify(
      fdroidClient: fdroidClient((_) async => http.Response(
            '{"suggestedVersionCode":5,"packages":[{"versionName":"0.1.4","versionCode":5}]}',
            200,
          )),
    );
    expect(requests, isNotEmpty, reason: 'an unreadable stamp must not skip the check');
    expect(int.tryParse(store[lastCheckKey] ?? ''), isNotNull, reason: 'a finished check restamps validly');
  });

  test('a junk saved toggle loads as on (the default)', () async {
    store['update_check_enabled'] = 'maybe';
    await UpdatePrefs.load();
    expect(UpdatePrefs.enabled.value, isTrue);
  });

  test('a saved false loads as off', () async {
    store['update_check_enabled'] = 'false';
    await UpdatePrefs.load();
    expect(UpdatePrefs.enabled.value, isFalse);
  });

  test('setEnabled keeps the old value when the write fails', () async {
    failWrites = true;
    await expectLater(UpdatePrefs.setEnabled(false), throwsA(isA<PlatformException>()));
    expect(UpdatePrefs.enabled.value, isTrue);
    expect(store.containsKey('update_check_enabled'), isFalse);
  });
}

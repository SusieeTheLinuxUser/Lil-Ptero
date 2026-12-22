import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pterodactyl_mobile/api_client.dart';
import 'package:pterodactyl_mobile/background_monitor.dart';
import 'package:pterodactyl_mobile/credentials.dart';
import 'package:pterodactyl_mobile/models.dart';

void main() {
  test('notifies only on a fresh transition into offline', () {
    expect(shouldNotifyOffline('running', ServerState.offline), isTrue);
  });

  test('does not notify when already offline last poll', () {
    expect(shouldNotifyOffline('offline', ServerState.offline), isFalse);
  });

  test('does not notify for non-offline states', () {
    expect(shouldNotifyOffline('running', ServerState.stopping), isFalse);
  });

  test('does not notify on the first poll with no prior state', () {
    expect(shouldNotifyOffline(null, ServerState.offline), isFalse);
  });

  test('a failed poll keeps the previous state', () {
    final currentStates = <String, String>{};
    carryForwardPreviousState(currentStates, {'a': 'running'}, 'a');
    expect(currentStates['a'], 'running');
  });

  test('a failed poll with no previous state stays absent', () {
    final currentStates = <String, String>{};
    carryForwardPreviousState(currentStates, <String, String>{}, 'a');
    expect(currentStates, isEmpty);
  });

  group('parseLastStates', () {
    test('null reads as no baseline', () {
      expect(parseLastStates(null), isEmpty);
    });

    test('a valid stored map round-trips', () {
      expect(parseLastStates('{"a":"running","b":"offline"}'), {'a': 'running', 'b': 'offline'});
    });

    test('corrupt JSON reads as an empty baseline instead of throwing', () {
      expect(parseLastStates('{not json'), isEmpty);
    });

    test('a non-map JSON value reads as empty', () {
      expect(parseLastStates('[1,2]'), isEmpty);
      expect(parseLastStates('42'), isEmpty);
    });

    test('entries with non-string values are dropped', () {
      expect(parseLastStates('{"a":"running","b":5}'), {'a': 'running'});
    });
  });

  group('pollOnce', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const storage = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
    const notifications = MethodChannel('dexterous.com/flutter/local_notifications');

    const credentials = Credentials(panelUrl: 'https://panel.example.com', apiKey: 'test-only');
    late Map<String, String> stored;
    late List<String> shown; // notification titles passed to show()
    late List<int> shownIds; // notification ids passed to show()
    var failShow = false;
    var failBaselineRead = false; // the baseline read throws (transient storage error)
    var failBaselineWrite = false; // the baseline write throws

    String serversBody(List<String> ids) => jsonEncode({
          'data': [for (final id in ids) {'attributes': {'identifier': id, 'name': 'Server $id'}}],
          'meta': {
            'pagination': {'current_page': 1, 'total_pages': 1}
          },
        });

    String resourcesBody(String state) => jsonEncode({
          'attributes': {
            'current_state': state,
            'resources': {
              'memory_bytes': 0,
              'cpu_absolute': 0,
              'disk_bytes': 0,
              'network_rx_bytes': 0,
              'network_tx_bytes': 0,
              'uptime': 0,
            },
          },
        });

    setUp(() {
      AndroidFlutterLocalNotificationsPlugin.registerWith();
      stored = {'panel_url': credentials.panelUrl, 'api_key': credentials.apiKey};
      shown = [];
      shownIds = [];
      failShow = false;
      failBaselineRead = false;
      failBaselineWrite = false;
      messenger.setMockMethodCallHandler(storage, (call) async {
        final args = call.arguments as Map?;
        final key = args?['key'] as String?;
        switch (call.method) {
          case 'write':
            if (key == 'background_monitor_last_states' && failBaselineWrite) {
              throw PlatformException(code: 'test_baseline_write_failure');
            }
            stored[key!] = args?['value'] as String;
            return null;
          case 'delete':
            stored.remove(key);
            return null;
          case 'read':
            if (key == 'background_monitor_last_states' && failBaselineRead) {
              throw PlatformException(code: 'test_baseline_read_failure');
            }
            return key == null ? null : stored[key];
          default:
            return null;
        }
      });
      messenger.setMockMethodCallHandler(notifications, (call) async {
        if (call.method == 'show') {
          if (failShow) throw PlatformException(code: 'test_show_failure');
          shown.add((call.arguments as Map)['title'] as String);
          shownIds.add((call.arguments as Map)['id'] as int);
        }
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(storage, null);
        messenger.setMockMethodCallHandler(notifications, null);
      });
    });

    PterodactylApiClient apiFor(Map<String, String> states, List<String> polled) {
      return PterodactylApiClient(credentials, client: MockClient((request) async {
        if (request.url.path == '/api/client') return http.Response(serversBody(states.keys.toList()), 200);
        final segments = request.url.pathSegments; // .../servers/<id>/resources
        final id = segments[segments.length - 2];
        polled.add(id);
        return http.Response(resourcesBody(states[id] ?? 'running'), 200);
      }));
    }

    test('a failed alert still polls every server and writes the baseline', () async {
      // b went offline since the last tick; the notification post fails.
      stored['background_monitor_last_states'] = jsonEncode({'a': 'running', 'b': 'running', 'c': 'running'});
      failShow = true;
      final polled = <String>[];
      final api = apiFor({'a': 'running', 'b': 'offline', 'c': 'running'}, polled);
      addTearDown(api.close);

      await BackgroundMonitor.pollOnce(FlutterLocalNotificationsPlugin(),
          api: api, confirmDelay: Duration.zero);

      expect(polled, containsAll(['a', 'b', 'c']), reason: 'a failed alert must not skip the remaining servers');
      final written = jsonDecode(stored['background_monitor_last_states']!) as Map;
      expect(written['b'], 'offline',
          reason: 'the baseline write must happen so the same stop does not alert again next tick');
    });

    test('no successful resource checks reports failure and keeps the last known state', () async {
      stored['background_monitor_last_states'] = jsonEncode({'a': 'running'});
      final api = PterodactylApiClient(credentials, client: MockClient((request) async {
        if (request.url.path == '/api/client') return http.Response(serversBody(['a']), 200);
        return http.Response('', 503);
      }));
      addTearDown(api.close);

      await expectLater(BackgroundMonitor.pollOnce(FlutterLocalNotificationsPlugin(), api: api),
          throwsA(isA<StateError>()));
      expect(jsonDecode(stored['background_monitor_last_states']!), {'a': 'running'});
    });

    test('an unknown reading between two offline polls does not repeat the alert', () async {
      stored['background_monitor_last_states'] = jsonEncode({'a': 'offline'});
      final states = {'a': 'suspended', 'b': 'running'};
      final api = apiFor(states, []);
      addTearDown(api.close);
      await BackgroundMonitor.pollOnce(FlutterLocalNotificationsPlugin(), api: api, confirmDelay: Duration.zero);
      states['a'] = 'offline';
      await BackgroundMonitor.pollOnce(FlutterLocalNotificationsPlugin(), api: api, confirmDelay: Duration.zero);
      expect(shown, isEmpty);
    });

    test('a fresh stop posts one notification for that server', () async {
      stored['background_monitor_last_states'] = jsonEncode({'a': 'running', 'b': 'running'});
      final polled = <String>[];
      final api = apiFor({'a': 'running', 'b': 'offline'}, polled);
      addTearDown(api.close);

      await BackgroundMonitor.pollOnce(FlutterLocalNotificationsPlugin(),
          api: api, confirmDelay: Duration.zero);

      expect(shown, ['Server b']);
      final written = jsonDecode(stored['background_monitor_last_states']!) as Map;
      expect(written['b'], 'offline');
    });

    test('a server already offline in the baseline does not alert again, while a fresh stop in the same poll does',
        () async {
      // 'a' went offline before this tick and already alerted then; 'b' just
      // stopped. Only the fresh transition may notify.
      stored['background_monitor_last_states'] = jsonEncode({'a': 'offline', 'b': 'running'});
      final api = apiFor({'a': 'offline', 'b': 'offline'}, <String>[]);
      addTearDown(api.close);

      await BackgroundMonitor.pollOnce(FlutterLocalNotificationsPlugin(),
          api: api, confirmDelay: Duration.zero);

      expect(shown, ['Server b'], reason: 'a is already offline in the baseline: alerting again would double the same stop');
      expect(jsonDecode(stored['background_monitor_last_states']!), {'a': 'offline', 'b': 'offline'});
    });

    test('a server that disappeared from the panel list never alerts and is dropped from the rewritten baseline',
        () async {
      // 'gone' was removed from the panel (or lost access) since the last tick.
      stored['background_monitor_last_states'] = jsonEncode({'a': 'running', 'gone': 'running'});
      final polled = <String>[];
      final api = apiFor({'a': 'running'}, polled);
      addTearDown(api.close);

      await BackgroundMonitor.pollOnce(FlutterLocalNotificationsPlugin(),
          api: api, confirmDelay: Duration.zero);

      expect(polled, ['a'], reason: 'only servers still on the panel are polled');
      expect(shown, isEmpty, reason: 'a deleted server must not produce an alert');
      expect(jsonDecode(stored['background_monitor_last_states']!), {'a': 'running'},
          reason: 'the baseline rewrite drops the removed server instead of carrying it forever');
    });

    test('a restart (offline, then starting on the re-check) does not alert, and a later real stop does',
        () async {
      // A restart passes through offline on its way back up; the second
      // reading must clear it before any notification fires.
      stored['background_monitor_last_states'] = jsonEncode({'a': 'running'});
      var reads = 0;
      final api = PterodactylApiClient(credentials, client: MockClient((request) async {
        if (request.url.path == '/api/client') return http.Response(serversBody(['a']), 200);
        reads++;
        // read 1: initial offline; read 2: confirmation sees starting;
        // reads 3+: the server is really stopped.
        return http.Response(resourcesBody(reads <= 2 ? (reads == 1 ? 'offline' : 'starting') : 'offline'), 200);
      }));
      addTearDown(api.close);

      await BackgroundMonitor.pollOnce(FlutterLocalNotificationsPlugin(),
          api: api, confirmDelay: Duration.zero);

      expect(reads, 2, reason: 'the fresh offline reading must be confirmed with a second fetch');
      expect(shown, isEmpty);
      var written = jsonDecode(stored['background_monitor_last_states']!) as Map;
      expect(written['a'], 'starting',
          reason: 'the baseline records the confirmed state, not the transient offline reading');

      // Startup fails and the server is really stopped now: the next poll must
      // alert, not compare against a stale 'offline' baseline.
      await BackgroundMonitor.pollOnce(FlutterLocalNotificationsPlugin(),
          api: api, confirmDelay: Duration.zero);
      expect(shown, ['Server a']);
    });

    test('several servers going offline in one poll are all confirmed and alerted', () async {
      stored['background_monitor_last_states'] = jsonEncode({'a': 'running', 'b': 'running'});
      final api = PterodactylApiClient(credentials, client: MockClient((request) async {
        if (request.url.path == '/api/client') return http.Response(serversBody(['a', 'b']), 200);
        return http.Response(resourcesBody('offline'), 200);
      }));
      addTearDown(api.close);

      await BackgroundMonitor.pollOnce(FlutterLocalNotificationsPlugin(),
          api: api, confirmDelay: Duration.zero);

      expect(shown, containsAll(['Server a', 'Server b']));
    });

    test('each alerted server gets its own notification id, so alerts do not overwrite each other', () async {
      // A shared id would make the second stop's notification replace the
      // first one: the user would only ever see one stopped server.
      stored['background_monitor_last_states'] = jsonEncode({'a': 'running', 'b': 'running'});
      final api = PterodactylApiClient(credentials, client: MockClient((request) async {
        if (request.url.path == '/api/client') return http.Response(serversBody(['a', 'b']), 200);
        return http.Response(resourcesBody('offline'), 200);
      }));
      addTearDown(api.close);

      await BackgroundMonitor.pollOnce(FlutterLocalNotificationsPlugin(),
          api: api, confirmDelay: Duration.zero);

      expect(shown, containsAll(['Server a', 'Server b']));
      expect(shownIds, hasLength(2));
      expect(shownIds.toSet(), hasLength(2), reason: 'each server must post under its own id');
    });

    test('a server still offline on the re-check alerts', () async {
      stored['background_monitor_last_states'] = jsonEncode({'a': 'running'});
      final api = PterodactylApiClient(credentials, client: MockClient((request) async {
        if (request.url.path == '/api/client') return http.Response(serversBody(['a']), 200);
        return http.Response(resourcesBody('offline'), 200);
      }));
      addTearDown(api.close);

      await BackgroundMonitor.pollOnce(FlutterLocalNotificationsPlugin(),
          api: api, confirmDelay: Duration.zero);

      expect(shown, ['Server a']);
    });

    test('an unrecognized re-check cannot rule out the observed stop', () async {
      stored['background_monitor_last_states'] = jsonEncode({'a': 'running'});
      var reads = 0;
      final api = PterodactylApiClient(credentials, client: MockClient((request) async {
        if (request.url.path == '/api/client') return http.Response(serversBody(['a']), 200);
        return http.Response(resourcesBody(++reads == 1 ? 'offline' : 'unknown'), 200);
      }));
      addTearDown(api.close);
      await BackgroundMonitor.pollOnce(FlutterLocalNotificationsPlugin(), api: api, confirmDelay: Duration.zero);
      expect(shown, ['Server a']);
      expect(jsonDecode(stored['background_monitor_last_states']!), {'a': 'offline'});
    });

    test('a failed re-check still alerts, so a real stop is never missed', () async {
      stored['background_monitor_last_states'] = jsonEncode({'a': 'running'});
      var reads = 0;
      final api = PterodactylApiClient(credentials, client: MockClient((request) async {
        if (request.url.path == '/api/client') return http.Response(serversBody(['a']), 200);
        reads++;
        if (reads == 1) return http.Response(resourcesBody('offline'), 200);
        return http.Response('boom', 500);
      }));
      addTearDown(api.close);

      await BackgroundMonitor.pollOnce(FlutterLocalNotificationsPlugin(),
          api: api, confirmDelay: Duration.zero);

      expect(shown, ['Server a']);
    });

    test('no credentials throws so the persistent notification says Check failed', () async {
      stored.remove('panel_url');
      stored.remove('api_key');
      final api = apiFor({'a': 'running'}, <String>[]);
      addTearDown(api.close);

      await expectLater(
        BackgroundMonitor.pollOnce(FlutterLocalNotificationsPlugin(), api: api),
        throwsA(isA<StateError>()),
      );
    });

    test('a corrupt stored baseline does not kill the poll: it re-baselines and repairs the value', () async {
      // Before the fix this threw on every tick ("Check failed" forever) and
      // the baseline write below was never reached, so the watcher never
      // recovered and never alerted again.
      stored['background_monitor_last_states'] = '{not json';
      final polled = <String>[];
      final api = apiFor({'a': 'running'}, polled);
      addTearDown(api.close);

      await BackgroundMonitor.pollOnce(FlutterLocalNotificationsPlugin(), api: api, confirmDelay: Duration.zero);

      expect(polled, ['a'], reason: 'the poll must still reach the panel');
      expect(jsonDecode(stored['background_monitor_last_states']!), {'a': 'running'},
          reason: 'the baseline write repairs the unreadable value');
    });

    test('a corrupt baseline plus a fresh offline reading does not alert', () async {
      // No readable previous state means nothing to compare against: the
      // stop must not fire a possibly-stale alert.
      stored['background_monitor_last_states'] = '42';
      final api = apiFor({'a': 'offline'}, <String>[]);
      addTearDown(api.close);

      await BackgroundMonitor.pollOnce(FlutterLocalNotificationsPlugin(), api: api, confirmDelay: Duration.zero);

      expect(shown, isEmpty);
      expect(jsonDecode(stored['background_monitor_last_states']!), {'a': 'offline'});
    });

    test('a failed baseline read still polls and repairs the stored value', () async {
      // Before the fix the read threw before any server was polled, so every
      // tick showed "Check failed" and no stop was ever alerted again.
      stored['background_monitor_last_states'] = '{not json';
      failBaselineRead = true;
      final polled = <String>[];
      final api = apiFor({'a': 'running'}, polled);
      addTearDown(api.close);

      await BackgroundMonitor.pollOnce(FlutterLocalNotificationsPlugin(), api: api, confirmDelay: Duration.zero);

      expect(polled, ['a'], reason: 'the poll must still reach the panel');
      expect(jsonDecode(stored['background_monitor_last_states']!), {'a': 'running'},
          reason: 'the baseline write repairs the unreadable value');
    });

    test('a failed baseline write does not re-alert the same stop on the next tick', () async {
      // The stored baseline stays 'running' when the write fails, so the next
      // tick sees a fresh stop again — the run's alerted set must suppress it.
      stored['background_monitor_last_states'] = jsonEncode({'a': 'running'});
      failBaselineWrite = true;
      final alertedThisRun = <String>{};
      final api = apiFor({'a': 'offline'}, <String>[]);
      addTearDown(api.close);

      await expectLater(
        BackgroundMonitor.pollOnce(FlutterLocalNotificationsPlugin(),
            api: api, confirmDelay: Duration.zero, alreadyAlerted: alertedThisRun),
        throwsA(isA<PlatformException>()),
        reason: 'the failed write is still reported as a failed check',
      );
      expect(shown, ['Server a']);

      await expectLater(
        BackgroundMonitor.pollOnce(FlutterLocalNotificationsPlugin(),
            api: api, confirmDelay: Duration.zero, alreadyAlerted: alertedThisRun),
        throwsA(isA<PlatformException>()),
      );
      expect(shown, ['Server a'], reason: 'the same stop must not alert again every tick');
    });

    test('a server that recovers and stops again alerts both times in one run', () async {
      // The alerted set must track the outage, not the server: after an
      // observed non-offline reading, a later stop is a new outage.
      stored['background_monitor_last_states'] = jsonEncode({'a': 'running'});
      final states = {'a': 'offline'};
      final api = apiFor(states, <String>[]);
      addTearDown(api.close);
      final alertedThisRun = <String>{};

      await BackgroundMonitor.pollOnce(FlutterLocalNotificationsPlugin(),
          api: api, confirmDelay: Duration.zero, alreadyAlerted: alertedThisRun);
      expect(shown, ['Server a']);

      states['a'] = 'running'; // recovered: the next poll clears the marker
      await BackgroundMonitor.pollOnce(FlutterLocalNotificationsPlugin(),
          api: api, confirmDelay: Duration.zero, alreadyAlerted: alertedThisRun);
      expect(shown, ['Server a']);

      states['a'] = 'offline'; // stopped again: must alert again
      await BackgroundMonitor.pollOnce(FlutterLocalNotificationsPlugin(),
          api: api, confirmDelay: Duration.zero, alreadyAlerted: alertedThisRun);
      expect(shown, ['Server a', 'Server a'], reason: 'a second stop after recovery is a new outage');
    });
  });

  group('postStatus', () {
    test('passes the status through to the poster', () async {
      String? seen;
      await postStatus((status) async => seen = status, 'Last checked 12:00');
      expect(seen, 'Last checked 12:00');
    });

    test('a rejected notification post is swallowed', () async {
      await postStatus((status) async => throw PlatformException(code: 'test_post_failure'), 'Check failed 12:00');
    });
  });
}

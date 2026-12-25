import 'package:flutter_test/flutter_test.dart';
import 'package:pterodactyl_mobile/models.dart';

void main() {
  group('PteroServer.fromJson', () {
    test('parses attributes and limits', () {
      final server = PteroServer.fromJson({
        'attributes': {
          'identifier': 'abc123',
          'name': 'Survival',
          'description': 'My server',
          'limits': {'memory': 2048, 'disk': 10240, 'cpu': 200},
        },
      });
      expect(server.identifier, 'abc123');
      expect(server.name, 'Survival');
      expect(server.description, 'My server');
      expect(server.memoryLimitMb, 2048);
      expect(server.diskLimitMb, 10240);
      expect(server.cpuLimitPercent, 200);
    });

    test('handles missing optional fields', () {
      final server = PteroServer.fromJson({
        'attributes': {'identifier': 'abc123', 'name': 'Survival'},
      });
      expect(server.description, isNull);
      expect(server.memoryLimitMb, 0);
    });
  });

  group('ServerResources.fromJson', () {
    test('parses state and resource usage', () {
      final resources = ServerResources.fromJson({
        'attributes': {
          'current_state': 'running',
          'resources': {
            'memory_bytes': 512,
            'cpu_absolute': 12.5,
            'disk_bytes': 1024,
            'network_rx_bytes': 10,
            'network_tx_bytes': 20,
            'uptime': 5000,
          },
        },
      });
      expect(resources.currentState, ServerState.running);
      expect(resources.cpuAbsolute, 12.5);
      expect(resources.memoryBytes, 512);
      expect(resources.uptimeMs, 5000);
    });

    test('defaults to unknown state and zeroed resources when missing', () {
      final resources = ServerResources.fromJson({'attributes': {}});
      expect(resources.currentState, ServerState.unknown);
      expect(resources.memoryBytes, 0);
    });

    test('an out-of-range cpu_absolute (1e999 decodes to infinity) falls back to 0', () {
      final resources = ServerResources.fromJson({
        'attributes': {
          'current_state': 'running',
          'resources': {'cpu_absolute': 1e999},
        },
      });
      expect(resources.cpuAbsolute, 0);
    });
  });

  group('WebsocketDetails.fromJson', () {
    test('parses the token and socket url out of the data wrapper', () {
      final details = WebsocketDetails.fromJson({
        'data': {'token': 'tok', 'socket': 'wss://node.example.com:8080/xyz'},
      });
      expect(details.token, 'tok');
      expect(details.socketUrl, 'wss://node.example.com:8080/xyz');
    });

    test('a missing data wrapper or fields throws a TypeError', () {
      expect(() => WebsocketDetails.fromJson({}), throwsA(isA<TypeError>()));
      expect(() => WebsocketDetails.fromJson({'data': {}}), throwsA(isA<TypeError>()));
    });
  });

  group('ConsoleEvent.fromFrame', () {
    test('parses console output', () {
      final event = ConsoleEvent.fromFrame({
        'event': 'console output',
        'args': ['hello'],
      });
      expect(event, isA<ConsoleOutput>());
      expect((event as ConsoleOutput).line, 'hello');
    });

    test('console output with no args is an empty line', () {
      final event = ConsoleEvent.fromFrame({'event': 'console output'});
      expect((event as ConsoleOutput).line, '');
    });

    test('stats payloads keep their raw json and empty args fall back to {}', () {
      expect(
        (ConsoleEvent.fromFrame({'event': 'stats', 'args': ['{"cpu":1}']}) as StatsUpdate).rawJson,
        '{"cpu":1}',
      );
      expect((ConsoleEvent.fromFrame({'event': 'stats'}) as StatsUpdate).rawJson, '{}');
    });

    test('status with missing or unrecognized args is unknown', () {
      expect(
        (ConsoleEvent.fromFrame({'event': 'status', 'args': []}) as StatusChanged).state,
        ServerState.unknown,
      );
      expect(
        (ConsoleEvent.fromFrame({'event': 'status', 'args': ['hibernating']}) as StatusChanged).state,
        ServerState.unknown,
      );
    });

    test('parses token lifecycle events', () {
      expect(ConsoleEvent.fromFrame({'event': 'token expiring', 'args': []}), isA<TokenExpiring>());
      expect(ConsoleEvent.fromFrame({'event': 'token expired', 'args': []}), isA<TokenExpired>());
      expect(ConsoleEvent.fromFrame({'event': 'auth success', 'args': []}), isA<AuthSuccess>());
    });

    test('unrecognized events become UnknownEvent', () {
      final event = ConsoleEvent.fromFrame({'event': 'mystery', 'args': []});
      expect(event, isA<UnknownEvent>());
      expect((event as UnknownEvent).event, 'mystery');
    });
  });

  group('parseServerState', () {
    test('known names map to their state, anything else is unknown', () {
      expect(parseServerState('running'), ServerState.running);
      expect(parseServerState('starting'), ServerState.starting);
      expect(parseServerState('stopping'), ServerState.stopping);
      expect(parseServerState('offline'), ServerState.offline);
      expect(parseServerState('installing'), ServerState.unknown);
      expect(parseServerState(''), ServerState.unknown);
      expect(parseServerState(null), ServerState.unknown);
    });
  });

  group('FileEntry.fromJson', () {
    test('parses the panel file_object attributes', () {
      final entry = FileEntry.fromJson({
        'object': 'file_object',
        'attributes': {
          'name': 'server.properties',
          'mode': 33188,
          'mode_bits': '100644',
          'size': 1234,
          'is_file': true,
          'is_symlink': false,
          'mimetype': 'text/plain',
          'created_at': '2024-05-01T12:00:00+00:00',
          'modified_at': '2024-05-01T12:34:56+00:00',
        },
      });

      expect(entry.name, 'server.properties');
      expect(entry.isFile, isTrue);
      expect(entry.isSymlink, isFalse);
      expect(entry.sizeBytes, 1234);
      expect(entry.mimetype, 'text/plain');
      expect(entry.modifiedAt, DateTime.utc(2024, 5, 1, 12, 34, 56));
    });

    test('a folder is not a file, and optional fields have defaults', () {
      final folder = FileEntry.fromJson({
        'attributes': {'name': 'world', 'is_file': false, 'is_symlink': true},
      });

      expect(folder.isFile, isFalse);
      expect(folder.isSymlink, isTrue);
      expect(folder.sizeBytes, 0);
      expect(folder.mimetype, 'application/octet-stream');
      expect(folder.modifiedAt, isNull);
    });

    test('a date it cannot read is left out instead of throwing', () {
      final entry = FileEntry.fromJson({'name': 'logs', 'is_file': false, 'modified_at': 'not a date'});
      expect(entry.modifiedAt, isNull);
    });

    test('an entry without a name is a broken listing, not an empty row', () {
      expect(() => FileEntry.fromJson({'attributes': {'is_file': true}}), throwsA(isA<TypeError>()));
    });
  });
}

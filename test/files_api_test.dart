import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pterodactyl_mobile/api_client.dart';
import 'package:pterodactyl_mobile/credentials.dart';

void main() {
  const credentials = Credentials(panelUrl: 'https://panel.example.com', apiKey: 'test-only');
  const filesPath = '/api/client/servers/abc/files';

  // One name with everything a Minecraft folder can hold. Its query value,
  // encoded exactly once by Uri: a second round would turn each '%' into
  // '%25' and the space's '+' into '%2B'.
  const awkwardName = 'my #50%+ó?.txt';
  const awkwardPath = '/wórld #1/$awkwardName';
  const awkwardQuery = '%2Fw%C3%B3rld+%231%2Fmy+%2350%25%2B%C3%B3%3F.txt';

  String listingBody(List<Map<String, Object>> attributes) =>
      jsonEncode({'data': attributes.map((a) => {'object': 'file_object', 'attributes': a}).toList()});

  PterodactylApiClient apiWith(Future<http.Response> Function(http.Request request) onRequest) {
    final api = PterodactylApiClient(credentials, client: MockClient(onRequest));
    addTearDown(api.close);
    return api;
  }

  Map<String, Future<void> Function()> everyFileCall(PterodactylApiClient api) => {
        'list': () => api.listDirectory('abc', awkwardPath),
        'read': () => api.readFile('abc', awkwardPath),
        'write': () => api.writeFile('abc', awkwardPath, [65]),
        'createFolder': () => api.createFolder('abc', awkwardName, awkwardPath),
        'rename': () => api.renameFile('abc', awkwardPath, awkwardName, 'renamed $awkwardName'),
        'delete': () => api.deleteFile('abc', awkwardPath, awkwardName),
      };

  test('lists a folder with a GET and parses every entry', () async {
    final requests = <http.Request>[];
    final api = apiWith((request) async {
      requests.add(request);
      return http.Response(
        listingBody([
          {'name': 'plugins', 'is_file': false, 'size': 4096, 'mimetype': 'inode/directory', 'modified_at': '2024-05-01T12:34:56+00:00'},
          {'name': 'server.properties', 'is_file': true, 'size': 1234, 'mimetype': 'text/plain'},
        ]),
        200,
      );
    });

    final entries = await api.listDirectory('abc', '/world/plugins');

    expect(requests.single.method, 'GET');
    expect(requests.single.url.path, '$filesPath/list');
    expect(requests.single.url.queryParameters, {'directory': '/world/plugins'});
    expect(entries.map((entry) => entry.name), ['plugins', 'server.properties']);
    expect(entries.first.isFile, isFalse);
    expect(entries.last.sizeBytes, 1234);
  });

  test('a name with space, #, ?, %, + and accents is encoded once in the folder and file query values',
      () async {
    final queries = <String, String>{};
    final api = apiWith((request) async {
      queries[request.url.path] = request.url.query;
      return request.method == 'GET' && request.url.path.endsWith('/list')
          ? http.Response('{"data":[]}', 200)
          : http.Response('', 204);
    });
    final calls = everyFileCall(api);

    await calls['list']!();
    await calls['read']!();
    await calls['write']!();

    // Exactly one encoding round: the panel decodes each value back to the path.
    expect(queries['$filesPath/list'], 'directory=$awkwardQuery');
    expect(queries['$filesPath/contents'], 'file=$awkwardQuery');
    expect(queries['$filesPath/write'], 'file=$awkwardQuery');
    for (final query in queries.values) {
      expect(Uri.splitQueryString(query).values.single, awkwardPath, reason: query);
    }
  });

  test('rename, delete and create folder carry the name in the JSON body, untouched', () async {
    final requests = <http.Request>[];
    final api = apiWith((request) async {
      requests.add(request);
      return http.Response('', 204);
    });
    final calls = everyFileCall(api);

    await calls['rename']!();
    await calls['delete']!();
    await calls['createFolder']!();

    expect(requests[0].method, 'PUT');
    expect(requests[0].url.path, '$filesPath/rename');
    expect(requests[0].url.hasQuery, isFalse);
    expect(jsonDecode(requests[0].body), {
      'root': awkwardPath,
      'files': [
        {'from': awkwardName, 'to': 'renamed $awkwardName'}
      ],
    });

    expect(requests[1].method, 'POST');
    expect(requests[1].url.path, '$filesPath/delete');
    expect(jsonDecode(requests[1].body), {'root': awkwardPath, 'files': [awkwardName]});

    expect(requests[2].method, 'POST');
    expect(requests[2].url.path, '$filesPath/create-folder');
    expect(jsonDecode(requests[2].body), {'name': awkwardName, 'root': awkwardPath});
  });

  test('reading returns the exact bytes, even for text that looks like JSON', () async {
    final bytes = Uint8List.fromList(utf8.encode('line one\r\nżółw 🐢\n{"a": 1}\n'));
    final requests = <http.Request>[];
    final api = apiWith((request) async {
      requests.add(request);
      return http.Response.bytes(bytes, 200, headers: {'content-type': 'text/plain'});
    });

    expect(await api.readFile('abc', '/notes.json'), bytes);
    expect(requests.single.method, 'GET');
    expect(requests.single.url.path, '$filesPath/contents');
    expect(requests.single.followRedirects, isFalse);
  });

  test('reading a binary file returns its bytes untouched; deciding is the editor\'s job', () async {
    final bytes = Uint8List.fromList([0x50, 0x4b, 0x03, 0x04, 0xff, 0x00]);
    final api = apiWith((_) async => http.Response.bytes(bytes, 200));

    expect(await api.readFile('abc', '/world/region/r.0.0.mca'), bytes);
  });

  test('writing sends the text itself as the body of a POST, not JSON', () async {
    final requests = <http.Request>[];
    final api = apiWith((request) async {
      requests.add(request);
      return http.Response('', 204);
    });
    final bytes = utf8.encode('motd=My server\r\n');

    await api.writeFile('abc', '/server.properties', bytes);

    final request = requests.single;
    expect(request.method, 'POST');
    expect(request.url.path, '$filesPath/write');
    expect(request.url.queryParameters, {'file': '/server.properties'});
    expect(request.bodyBytes, bytes);
    expect(request.headers['Content-Type'], startsWith('text/plain'));
    expect(request.followRedirects, isFalse);
  });

  test('a failed write is an ApiException with the status, whatever the body says', () async {
    final api = apiWith((_) async => http.Response('{"error":"cannot write /server.properties"}', 500));

    await expectLater(
      api.writeFile('abc', '/server.properties', [65]),
      throwsA(isA<ApiException>().having((e) => e.statusCode, 'statusCode', 500)),
    );
  });

  for (final status in [403, 404, 409, 429, 500, 502]) {
    test('every file call turns HTTP $status into an ApiException', () async {
      final api = apiWith((_) async => http.Response('<html>no</html>', status));
      for (final call in everyFileCall(api).values) {
        await expectLater(call(), throwsA(isA<ApiException>().having((e) => e.statusCode, 'statusCode', status)));
      }
    });
  }

  test('error texts never contain the path, the file\'s content or the key', () async {
    final secret = 'RCON_PASSWORD=hunter2';
    final api = apiWith((request) async => http.Response('could not save ${request.url.path} $secret', 500));

    Object? error;
    try {
      await api.writeFile('abc', '/world/secret notes.txt', utf8.encode(secret));
    } catch (e) {
      error = e;
    }
    expect(error, isA<ApiException>());
    final message = (error as ApiException).message;
    expect(message, 'Request failed (500)');
    expect(message, isNot(contains('secret notes')));
    expect(message, isNot(contains('hunter2')));
    expect(message, isNot(contains(credentials.apiKey)));
  });

  test('a transport error for a file never echoes its path or the key', () async {
    final api = apiWith((request) async =>
        throw http.ClientException('boom ${request.url}', Uri.parse('https://panel.example.com/$awkwardPath')));

    Object? error;
    try {
      await api.readFile('abc', awkwardPath);
    } catch (e) {
      error = e;
    }
    expect(error, isA<ApiException>());
    final message = (error as ApiException).message;
    expect(message, 'Could not reach panel. Check your connection and try again.');
    expect(message, isNot(contains(awkwardName)));
    expect(message, isNot(contains(credentials.apiKey)));
  });

  test('a file call that times out says so and carries no detail', () async {
    final api = apiWith((_) async => throw TimeoutException('slow GET $filesPath/contents?file=/wórld'));
    await expectLater(
      api.readFile('abc', '/wórld'),
      throwsA(isA<ApiException>().having((e) => e.message, 'message', 'Panel request timed out. Try again.')),
    );
  });

  test('no file call is ever sent to a plain http panel', () async {
    var sent = 0;
    final api = PterodactylApiClient(
      const Credentials(panelUrl: 'http://panel.example.com', apiKey: 'test-only'),
      client: MockClient((_) async {
        sent++;
        return http.Response('{"data":[]}', 200);
      }),
    );
    addTearDown(api.close);

    for (final call in everyFileCall(api).values) {
      await expectLater(call(), throwsA(isA<ApiException>().having((e) => e.message, 'message', 'Panel URL must start with https://')));
    }
    expect(sent, 0);
  });

  for (final status in [301, 302, 307, 308]) {
    test('a file call never follows a redirect (HTTP $status)', () async {
      final api = apiWith((_) async =>
          http.Response('', status, headers: {'location': 'https://elsewhere.example.com/$filesPath/list'}));
      for (final call in everyFileCall(api).values) {
        await expectLater(
          call(),
          throwsA(isA<ApiException>()
              .having((e) => e.statusCode, 'statusCode', status)
              .having((e) => e.message, 'message', contains('redirects somewhere else'))),
        );
      }
    });
  }

  test('a broken listing becomes the safe invalid-response error', () async {
    for (final body in ['<html>Login</html>', '[]', '{"data":{}}', '{"data":[{"attributes":{"is_file":true}}]}']) {
      final api = apiWith((_) async => http.Response(body, 200));
      await expectLater(
        api.listDirectory('abc', '/'),
        throwsA(isA<ApiException>().having((e) => e.message, 'message', 'Invalid response from panel')),
      );
    }
  });
}

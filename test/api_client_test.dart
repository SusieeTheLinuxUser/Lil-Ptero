import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pterodactyl_mobile/api_client.dart';
import 'package:pterodactyl_mobile/credentials.dart';

void main() {
  const credentials = Credentials(panelUrl: 'https://panel.example.com', apiKey: 'test-only');

  PterodactylApiClient clientFor(http.Response response) {
    final api = PterodactylApiClient(credentials, client: MockClient((_) async => response));
    addTearDown(api.close);
    return api;
  }

  test('sends authenticated requests and accepts an empty power response', () async {
    final requests = <http.Request>[];
    final api = PterodactylApiClient(credentials, client: MockClient((request) async {
      requests.add(request);
      return request.method == 'POST'
          ? http.Response('', 204)
          : http.Response('{"data":[{"attributes":{"identifier":"abc","name":"Survival"}}]}', 200);
    }));
    addTearDown(api.close);

    expect((await api.listServers()).single.name, 'Survival');
    await api.sendPower('abc', 'start');
    expect(requests.first.url.path, '/api/client');
    expect(requests.first.headers['Authorization'], 'Bearer ${credentials.apiKey}');
    expect(requests.last.url.path, '/api/client/servers/abc/power');
    expect(jsonDecode(requests.last.body), {'signal': 'start'});
    expect(requests.every((request) => !request.followRedirects), isTrue);
  });

  String page(int number, int totalPages) => jsonEncode({
        'data': [
          {
            'attributes': {'identifier': 's$number', 'name': 'Server $number'}
          }
        ],
        'meta': {
          'pagination': {'current_page': number, 'total_pages': totalPages}
        },
      });

  test('follows meta.pagination until every page is loaded', () async {
    final pages = <String?>[];
    final api = PterodactylApiClient(credentials, client: MockClient((request) async {
      pages.add(request.url.queryParameters['page']);
      return http.Response(page(int.parse(request.url.queryParameters['page']!), 3), 200);
    }));
    addTearDown(api.close);

    expect((await api.listServers()).map((s) => s.name), ['Server 1', 'Server 2', 'Server 3']);
    expect(pages, ['1', '2', '3']);
  });

  test('stops at the page cap when a panel never reports a last page', () async {
    var requests = 0;
    final api = PterodactylApiClient(credentials, client: MockClient((request) async {
      requests++;
      return http.Response(page(requests, 100000), 200);
    }));
    addTearDown(api.close);

    expect(await api.listServers(), hasLength(PterodactylApiClient.maxServerPages));
    expect(requests, PterodactylApiClient.maxServerPages);
  });

  test('a panel without pagination metadata stops after the first page', () async {
    var requests = 0;
    final api = PterodactylApiClient(credentials, client: MockClient((_) async {
      requests++;
      return http.Response('{"data":[{"attributes":{"identifier":"a","name":"A"}}]}', 200);
    }));
    addTearDown(api.close);

    expect(await api.listServers(), hasLength(1));
    expect(requests, 1);
  });

  test('a zero total_pages still returns the servers reported on page one', () async {
    final api = PterodactylApiClient(credentials, client: MockClient((request) async {
      expect(request.url.queryParameters['page'], '1');
      return http.Response(
        '{"data":[{"attributes":{"identifier":"a","name":"A"}}],'
        '"meta":{"pagination":{"total_pages":0}}}',
        200,
      );
    }));
    addTearDown(api.close);

    expect((await api.listServers()).single.name, 'A');
  });

  test('never sends the API key to a plain http panel', () async {
    var sent = false;
    final api = PterodactylApiClient(
      const Credentials(panelUrl: 'http://panel.example.com', apiKey: 'test-only'),
      client: MockClient((_) async {
        sent = true;
        return http.Response('{"data":[]}', 200);
      }),
    );
    addTearDown(api.close);
    await expectLater(api.listServers(), throwsA(isA<ApiException>()));
    expect(sent, isFalse);
  });

  for (final status in [302, 401, 403, 404, 409, 429, 500, 502, 503]) {
    test('HTTP $status becomes an ApiException before parsing the body', () async {
      await expectLater(
        clientFor(http.Response('<html>Error</html>', status)).listServers(),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'statusCode', status)),
      );
    });
  }

  for (final status in [301, 302, 307, 308]) {
    test('HTTP $status says the panel address redirects instead of a bare status code', () async {
      await expectLater(
        clientFor(http.Response('', status, headers: {'location': 'https://www.panel.example.com/api/client'}))
            .listServers(),
        throwsA(isA<ApiException>()
            .having((e) => e.statusCode, 'statusCode', status)
            .having((e) => e.message, 'message', contains('redirects somewhere else'))),
      );
    });
  }

  test('HTTP 429 explains that the panel is rate limiting requests', () async {
    await expectLater(
      clientFor(http.Response('', 429)).listServers(),
      throwsA(isA<ApiException>()
          .having((e) => e.statusCode, 'statusCode', 429)
          .having((e) => e.message, 'message', 'Panel is rate limiting requests. Please wait and try again.')),
    );
  });

  test('a request timeout gets a clear message without exposing exception details', () async {
    final api = PterodactylApiClient(
      credentials,
      client: MockClient((_) async => throw TimeoutException('transport detail: ${credentials.apiKey}')),
    );
    addTearDown(api.close);

    await expectLater(
      api.listServers(),
      throwsA(isA<ApiException>().having((e) => e.message, 'message', 'Panel request timed out. Try again.')),
    );
  });

  test('a transport error message does not echo the request URL or credentials', () async {
    // http.ClientException's toString includes the full request URI, which
    // can carry userinfo from the panel URL — error messages are shown on
    // screen, so they must stay generic.
    final api = PterodactylApiClient(
      credentials,
      client: MockClient((_) async => throw http.ClientException(
            'Failed host lookup',
            Uri.parse('https://alice:s3cret@panel.example.com/api/client?page=1'),
          )),
    );
    addTearDown(api.close);

    Object? error;
    try {
      await api.listServers();
    } catch (e) {
      error = e;
    }
    expect(error, isA<ApiException>());
    final message = (error as ApiException).message;
    expect(message, 'Could not reach panel. Check your connection and try again.');
    expect(message, isNot(contains('s3cret')));
    expect(message, isNot(contains('panel.example.com')));
    expect(message, isNot(contains(credentials.apiKey)));
  });

  for (final body in ['<html>Login</html>', '', 'null', '[]', '{"data":[{}]}']) {
    test('invalid server list $body becomes a safe ApiException', () async {
      await expectLater(
        clientFor(http.Response(body, 200)).listServers(),
        throwsA(isA<ApiException>().having((e) => e.message, 'message', 'Invalid response from panel')),
      );
    });
  }

  test('invalid UTF-8 in a JSON response becomes a safe ApiException', () async {
    final api = clientFor(http.Response.bytes([0xff], 200, headers: {'content-type': 'application/json'}));
    await expectLater(
      api.getResources('abc'),
      throwsA(isA<ApiException>().having((e) => e.message, 'message', 'Invalid response from panel')),
    );
  });

  test('an out-of-range number in the payload becomes a safe ApiException', () async {
    // jsonDecode maps 1e999 to infinity, so num.toInt() throws
    // UnsupportedError — not the TypeError the other junk payloads produce.
    await expectLater(
      clientFor(http.Response(
          '{"data":[{"attributes":{"identifier":"a","name":"A","limits":{"memory":1e999}}}]}', 200))
          .listServers(),
      throwsA(isA<ApiException>().having((e) => e.message, 'message', 'Invalid response from panel')),
    );
  });

  test('all GET endpoints wrap invalid payload types', () async {
    final api = clientFor(http.Response('{"attributes":[],"data":[]}', 200));
    for (final request in [api.getServer, api.getResources, api.getWebsocketDetails]) {
      await expectLater(request('abc'), throwsA(isA<ApiException>()));
    }
  });
}

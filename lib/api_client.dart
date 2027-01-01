import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'credentials.dart';
import 'models.dart';

class ApiException implements Exception {
  final String message;
  final int? statusCode;

  ApiException(this.message, {this.statusCode});

  @override
  String toString() => message;
}

/// No reliable reply. A write may already have reached the panel.
class PanelTransportException extends ApiException {
  PanelTransportException(super.message);
}

class PterodactylApiClient {
  final Credentials credentials;
  final http.Client _client;

  PterodactylApiClient(this.credentials, {http.Client? client}) : _client = client ?? http.Client();

  Uri _uri(String path) => Uri.parse('${credentials.panelUrl}$path');

  Map<String, String> get _headers => {
        'Authorization': 'Bearer ${credentials.apiKey}',
        'Accept': 'application/json',
        'Content-Type': 'application/json',
      };

  Future<http.Response> _request(String method, String path, {Object? body, Map<String, String>? query}) async {
    // A file or folder name can hold a space, '#', '?', '%', '+' or accents.
    // Uri encodes a query value once; putting the name into the path string
    // would cut it at its '#' and let a '%' be decoded twice.
    final request = http.Request(method, _uri(path).replace(queryParameters: query))
      ..headers.addAll(_headers)
      // A redirect can send the bearer key to a panel subdomain. API calls
      // must stay on the exact HTTPS origin the user configured.
      ..followRedirects = false;
    if (body is List<int>) {
      // The file write endpoint takes the file's text itself, not JSON.
      request.headers['Content-Type'] = 'text/plain; charset=utf-8';
      request.bodyBytes = body;
    } else if (body != null) {
      request.body = jsonEncode(body);
    }
    return http.Response.fromStream(await _client.send(request));
  }

  Future<T> _get<T>(String path, T Function(Map<String, dynamic>) parse, {Map<String, String>? query}) async {
    final json = await _send(() => _request('GET', path, query: query));
    try {
      return parse(json as Map<String, dynamic>);
    } on TypeError {
      throw ApiException('Invalid response from panel');
    } on UnsupportedError {
      // An out-of-range payload number (jsonDecode maps 1e999 to infinity)
      // throws here from num.toInt(), not as a TypeError — same malformed
      // payload, same clear error.
      throw ApiException('Invalid response from panel');
    }
  }

  Future<dynamic> _post(String path, [Map<String, dynamic>? body]) =>
      _send(() => _request('POST', path, body: body));

  /// Sends [request] and turns every failure into an [ApiException] with a
  /// message that is safe to show. The answer's body is left to the caller.
  Future<http.Response> _exchange(Future<http.Response> Function() request) async {
    // Flutter on Android doesn't block plain http, so never send the API key over it.
    if (Uri.tryParse(credentials.panelUrl)?.isScheme('https') != true) {
      throw ApiException('Panel URL must start with https://');
    }
    final http.Response response;
    try {
      response = await request().timeout(const Duration(seconds: 15));
    } on TimeoutException {
      // Timeouts must not leak transport or credential details.
      throw PanelTransportException('Panel request timed out. Try again.');
    } on FormatException {
      throw ApiException('Invalid panel URL');
    } catch (_) {
      // No exception details: transport errors echo the full request URL, and
      // error messages are shown on screen.
      throw PanelTransportException('Could not reach panel. Check your connection and try again.');
    }
    if (response.statusCode == 401) {
      throw ApiException('Invalid API key', statusCode: 401);
    }
    if (response.statusCode == 403) {
      throw ApiException('You do not have permission for this action', statusCode: 403);
    }
    if (response.statusCode == 429) {
      throw ApiException('Panel is rate limiting requests. Please wait and try again.', statusCode: 429);
    }
    if (response.statusCode >= 300 && response.statusCode < 400) {
      // Redirects are never followed (see _request), so a bare "Request
      // failed (302)" would leave the user guessing. The usual causes are an
      // address that forwards elsewhere (example.com -> www.example.com) or a
      // login gate in front of the panel.
      throw ApiException(
        'The panel address redirects somewhere else. Enter the exact address your panel opens at in a browser.',
        statusCode: response.statusCode,
      );
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException('Request failed (${response.statusCode})', statusCode: response.statusCode);
    }
    return response;
  }

  Future<dynamic> _send(Future<http.Response> Function() request) async {
    final response = await _exchange(request);
    if (response.bodyBytes.isEmpty) return null;
    try {
      return jsonDecode(response.body);
    } on FormatException {
      throw ApiException('Invalid response from panel');
    }
  }

  /// Upper bound on server-list pages (50 servers each by default), so a
  /// panel that never reports a last page can't loop forever.
  static const maxServerPages = 50;

  Future<List<PteroServer>> listServers() async {
    final servers = <PteroServer>[];
    for (var page = 1; page <= maxServerPages; page++) {
      final totalPages = await _get('/api/client?page=$page', (json) {
        final data = (json['data'] as List).cast<Map<String, dynamic>>();
        servers.addAll(data.map(PteroServer.fromJson));
        final pagination = (json['meta'] as Map?)?['pagination'] as Map?;
        return (pagination?['total_pages'] as num?)?.toInt() ?? 1;
      });
      if (page >= totalPages) break;
    }
    return servers;
  }

  Future<PteroServer> getServer(String identifier) => _get('/api/client/servers/$identifier', PteroServer.fromJson);

  Future<ServerResources> getResources(String identifier) =>
      _get('/api/client/servers/$identifier/resources', ServerResources.fromJson);

  Future<void> sendPower(String identifier, String signal) async {
    await _post('/api/client/servers/$identifier/power', {'signal': signal});
  }

  Future<WebsocketDetails> getWebsocketDetails(String identifier) =>
      _get('/api/client/servers/$identifier/websocket', WebsocketDetails.fromJson);

  /// Lists one folder of the server. [directory] is a path from the server
  /// root, like `/plugins`.
  Future<List<FileEntry>> listDirectory(String identifier, String directory) => _get(
        '/api/client/servers/$identifier/files/list',
        (json) => (json['data'] as List).cast<Map<String, dynamic>>().map(FileEntry.fromJson).toList(),
        query: {'directory': directory},
      );

  /// The file's exact bytes. The panel answers with the file itself as
  /// text/plain, not JSON, so this does not go through [_send].
  Future<Uint8List> readFile(String identifier, String path) async => (await _exchange(
        () => _request('GET', '/api/client/servers/$identifier/files/contents', query: {'file': path}),
      ))
          .bodyBytes;

  /// Overwrites the file with [bytes]. Any 2xx answer counts as saved.
  Future<void> writeFile(String identifier, String path, List<int> bytes) => _exchange(
        () => _request('POST', '/api/client/servers/$identifier/files/write', query: {'file': path}, body: bytes),
      );

  Future<void> createFolder(String identifier, String name, String root) =>
      _post('/api/client/servers/$identifier/files/create-folder', {'name': name, 'root': root});

  /// Renames [from] to [to], both names inside [root]. The server refuses a
  /// name that is already taken there (it never replaces), so a failed call
  /// comes back as an error.
  Future<void> renameFile(String identifier, String root, String from, String to) => _send(
        () => _request('PUT', '/api/client/servers/$identifier/files/rename', body: {
          'root': root,
          'files': [
            {'from': from, 'to': to}
          ],
        }),
      );

  Future<void> deleteFile(String identifier, String root, String name) =>
      _post('/api/client/servers/$identifier/files/delete', {'root': root, 'files': [name]});

  void close() => _client.close();
}

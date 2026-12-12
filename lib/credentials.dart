import 'secure_storage.dart';

class Credentials {
  final String panelUrl;
  final String apiKey;

  const Credentials({required this.panelUrl, required this.apiKey});

  static const _storage = appSecureStorage;
  static const _panelUrlKey = 'panel_url';
  static const _apiKeyKey = 'api_key';

  static Future<Credentials?> load() async {
    final url = await _storage.read(key: _panelUrlKey);
    final key = await _storage.read(key: _apiKeyKey);
    if (url == null && key == null) return null;
    // A half-written save (one of the two writes failed) is unreadable data,
    // not a logged-out state: throw so startup wipes it and shows the
    // restore notice instead of silently showing plain Setup.
    if (url == null || key == null) throw StateError('Incomplete saved credentials');
    return Credentials(panelUrl: url, apiKey: key);
  }

  static Future<void> save(Credentials credentials) async {
    await _storage.write(key: _panelUrlKey, value: credentials.panelUrl);
    try {
      await _storage.write(key: _apiKeyKey, value: credentials.apiKey);
    } catch (_) {
      // Don't leave a partial login that would trigger a full reset at startup.
      try {
        await clear();
      } catch (_) {} // Startup still handles interrupted or failed cleanup.
      rethrow;
    }
  }

  /// Wipes every saved value; used when saved data can't be decrypted
  /// (e.g. after a backup restore).
  static Future<void> reset() => _storage.deleteAll();

  static Future<void> clear() async {
    await _storage.delete(key: _panelUrlKey);
    await _storage.delete(key: _apiKeyKey);
  }
}

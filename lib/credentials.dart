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
  /// (e.g. after a backup restore), where every value is unreadable anyway.
  static Future<void> reset() => _storage.deleteAll();

  static Future<void> clear() async {
    await _storage.delete(key: _panelUrlKey);
    await _storage.delete(key: _apiKeyKey);
  }

  /// Removes the saved login all-or-nothing. Unlike [reset] (deleteAll) this
  /// never touches unrelated preferences (accent, update and watcher
  /// opt-ins). It succeeds only when BOTH keys are gone, so a successful
  /// logout leaves a state [load] reads as cleanly logged out. On any failure it
  /// throws and restores whatever it already deleted, so an aborted disconnect
  /// leaves a complete (url, key) pair — never a half-written login that [load]
  /// would reject and startup would wipe (deleteAll) with a restore notice.
  static Future<void> clearLogin() async {
    // Snapshot the URL first: if the key delete fails after the URL delete
    // succeeded, the URL is written back to keep the pair complete.
    final url = await _storage.read(key: _panelUrlKey);
    // If this delete fails, the api_key is left untouched: login stays complete.
    await _storage.delete(key: _panelUrlKey);
    try {
      await _storage.delete(key: _apiKeyKey);
    } catch (e) {
      if (url != null) {
        try {
          await _storage.write(key: _panelUrlKey, value: url);
        } catch (_) {
          // Best effort: a double failure leaves the half state, which load()
          // still rejects deliberately.
        }
      }
      rethrow;
    }
  }
}

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pterodactyl_mobile/theme_prefs.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const storage = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');

  late Map<String, String> store; // the "secure storage" contents
  var failWrites = false; // simulate a failing secure-storage write

  setUp(() {
    store = {};
    failWrites = false;
    ThemePrefs.accent.value = AccentPreset.green;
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
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(storage, null);
    ThemePrefs.accent.value = AccentPreset.green;
  });

  test('a saved preset name is applied', () async {
    store['accent_preset'] = 'purple';
    await ThemePrefs.load();
    expect(ThemePrefs.accent.value, AccentPreset.purple);
  });

  test('a missing saved value keeps the default', () async {
    await ThemePrefs.load();
    expect(ThemePrefs.accent.value, AccentPreset.green);
  });

  test('a saved name no app version could have written keeps the default', () async {
    // e.g. an old key or an accent preset that no longer exists.
    store['accent_preset'] = 'magenta';
    await ThemePrefs.load();
    expect(ThemePrefs.accent.value, AccentPreset.green);
  });

  test('setAccent applies immediately and persists', () async {
    await ThemePrefs.setAccent(AccentPreset.pink);
    expect(ThemePrefs.accent.value, AccentPreset.pink);
    expect(store['accent_preset'], 'pink');
  });

  test('setAccent keeps the old accent when the write fails', () async {
    failWrites = true;
    await expectLater(ThemePrefs.setAccent(AccentPreset.pink), throwsA(isA<PlatformException>()));
    expect(ThemePrefs.accent.value, AccentPreset.green);
    expect(store.containsKey('accent_preset'), isFalse);
  });
}

# Login and saved data

Files: `lib/credentials.dart`, `lib/secure_storage.dart`, `lib/main.dart`, `lib/screens/setup_screen.dart`, `lib/screens/settings_screen.dart`, the three `*_prefs.dart` files.

## One shared storage

Everything uses `appSecureStorage`. Its two options matter:

- `resetOnError: false`: version 10 of the plugin would otherwise delete a key after one failed read, and the retry in `_loadCredentials` (`main.dart`) would have nothing left to read.
- `migrateWithBackup: true`: keeps the data saved by version 9 until it has been encrypted again.

Covered by `test/secure_storage_options_test.dart`.

## Startup

- `main()` catches errors from every prefs `load()`, so the app always reaches `runApp`.
- `_StartupGate` tries `Credentials.load()` twice. If both fail it calls `Credentials.reset()` (`deleteAll`), turns the watcher off, and shows Setup with a notice.
- That reset must stay out of `load()`: the background isolate calls `load()` too and would wipe everything silently.
- `load()` throws when only one of the two login keys is there. That is a broken save, not a logged-out user.

## Android backup

The saved values are encrypted with a Keystore key that never leaves the phone, so a restored copy can't be read. `res/xml/backup_rules.xml` (Android 11 and older) and `res/xml/data_extraction_rules.xml` (12 and newer) leave out the plugin's four files, and also `id.flutter.background_service.xml`: the watcher opt-in lives in secure storage, so restoring the plugin file alone would boot-start a watcher the switch no longer knows about. `allowBackup` stays on. The file names come from version 10 of the plugin: check them again after an upgrade, or if `sharedPreferencesName` is ever set.

`test/credentials_restore_test.dart` covers the recovery with a fake plugin. A real restore still needs a check on a phone.

## Saving and removing the login

- If the API key can't be written, `save()` tries to clear just the login, so the next start doesn't wipe the other settings.
- Disconnect calls `Credentials.clearLogin()`. It works only if both keys are gone. If a delete fails it puts back what it removed and throws, so the login stays complete.
- Never use `reset()` for Disconnect. It would also wipe the accent, update and watcher settings.
- Setup ignores a second tap while connecting. Settings blocks Back and a second Disconnect tap while the login is being removed.
- Disconnect turns the watcher off first. How that works: [background-monitor.md](background-monitor.md). If removing the login fails, the watcher goes back to the saved choice it had before Disconnect.

## Settings

Each setting is written to storage first, and only then does its notifier change. If the save fails, the switch keeps its old value and Settings shows a SnackBar.

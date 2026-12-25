# AGENTS.md

Pterodactyl Mobile (repo name Lil-Ptero): an open-source Android app in Flutter. It talks straight to the Client API of any Pterodactyl panel, so people can watch and control their Minecraft servers from their phone: stats, power, live console, files, and an alert when a server stops. There is no backend of ours in the middle.

Keep this file short: only what the next agent would get wrong without it. Delete what's outdated. No progress logs; git and PRs have those.

Humans: start with [README.md](README.md) and [CONTRIBUTING.md](CONTRIBUTING.md).

## Build and test

```bash
flutter pub get
flutter analyze             # must be clean
flutter test                # must pass
flutter build apk --debug   # full Android build, CI runs it too
```

- Run `flutter analyze` and `flutter test` before you call a change done.
- Non-trivial logic (a branch, a parser, a state machine) leaves a test behind. Pattern: `test/console_state_test.dart`.
- Tests use made-up credentials, reserved example domains and loopback sockets. Never a live panel.
- Tests can't prove Android services, notifications or the background isolate. Those need a real phone: see [docs/background-monitor.md](docs/background-monitor.md).
- If Gradle's `jlink` step fails, your JDK is too new: `flutter config --jdk-dir=/path/to/jdk-17`.

## Branches and PRs

- `dev` is the default branch. Branch from `origin/dev` and open PRs into `dev`.
- `main` is prod. A release is a PR from `dev` into `main`, merged with a merge commit, then a `v*.*.*` tag. Read [docs/releases.md](docs/releases.md) first.
- Both are protected: no deletion, no force push, PR only, and CI `analyze-and-test` must pass.
- Delete a feature branch once its PR is merged (`gh pr merge --delete-branch`). Never pass `--delete-branch` on a release PR: its head branch is `dev`.
- Keep diffs small and on topic. Put the analyze and test results, and the why, in the PR description.

## Working on X? Read this first

| Working on | Read |
|---|---|
| API calls, panel URLs, the console socket or console tab | [docs/api-and-console.md](docs/api-and-console.md) |
| Login, saved data, Disconnect, Android backup | [docs/login-and-storage.md](docs/login-and-storage.md) |
| The background watcher, alerts, battery, the Settings switch for it | [docs/background-monitor.md](docs/background-monitor.md) |
| Server list, overview, screen-reader labels, app icon, test seams | [docs/screens.md](docs/screens.md) |
| The Files tab, the text editor, new folder, rename, delete | [docs/screens.md](docs/screens.md) (Files) and [docs/api-and-console.md](docs/api-and-console.md) (Files) |
| A release, signing, F-Droid, the update check | [docs/releases.md](docs/releases.md) |
| Why something is the way it is | [docs/history.md](docs/history.md) |

## Code map

- `lib/main.dart`: startup, then Setup or Server List.
- `lib/api_client.dart`: every REST call, throws `ApiException`. `lib/models.dart`: data classes and the sealed `ConsoleEvent`.
- `lib/files.dart`: the file manager's rules, pure and tested: paths, sorting, error texts, and what is an editable text file (`decodeTextFile` / `encodeTextFile`).
- `lib/console_socket.dart`: the console websocket, plus `ConsoleStateMachine` (pure, testable).
- `lib/credentials.dart`, `lib/secure_storage.dart`: the saved login, and the one storage instance everything shares.
- `lib/background_monitor.dart`, `lib/notification_prefs.dart`, `lib/battery_optimization.dart`: the watcher, its switch, and the battery prompt.
- `lib/update_check.dart`, `lib/update_prefs.dart`: the "new version" banner. `lib/theme_prefs.dart`: accent color (the app is dark only). `lib/format.dart`: `normalizePanelUrl` and number formatting.
- `lib/screens/`, `lib/widgets/`: the UI. `lib/widgets/dialogs.dart` has `closeDialog`: use it for every dialog button, never `Navigator.pop`.
- `android/app/src/main/kotlin/dev/susiee/lilptero/`: `MainActivity.kt` (three small platform channels), `WakeLockGuard.kt` and `LilPteroApplication.kt` (release a wakelock the service plugin never lets go of).

There is no `models/`/`services/`/`providers/` split on purpose; there are too few files for it.

## Keep it minimal

Use the Flutter/Dart SDK, a native Android feature or an installed package before adding anything. No speculative abstractions, no config for values that never change.

- Runtime packages are only `http`, `crypto`, `flutter_secure_storage`, `flutter_local_notifications` and `flutter_background_service`. Add one only for a real gap.
- Console: `dart:io`, not `web_socket_channel`. State: `ChangeNotifier`/`ValueNotifier` and `StatefulWidget`, no provider/riverpod/bloc. JSON: hand-written `fromJson`, no code generation. Navigation: `Navigator.push`, no `go_router`. Formatting: `lib/format.dart`, no `intl`.
- One Android Intent or lookup is a few lines in `MainActivity.kt`, not a plugin.
- A `ponytail:` comment marks a corner cut on purpose. It is not a bug.

## Security rules

- Never put a real panel URL, API key or other credential in source, tests or comments. The user types them in at runtime and they live only in `flutter_secure_storage`.
- Never log or print credentials, tokens, or request and response bodies, and keep them out of error messages. Check this again whenever you touch `credentials.dart` or `api_client.dart`. A file's path and its contents count too: the file manager never puts either in an error text (`fileErrorMessage`).
- HTTPS only. Android's cleartext block does not cover `dart:io`, so `_exchange` in `api_client.dart` (behind `_send`) refuses other panel URLs itself. Keep that check, and don't add a network security config that weakens the default. The console needs `wss://` (`ws://` only on loopback).
- Never follow redirects, for API calls or the console handshake: a redirect could carry the API key to another host.
- A file or folder name goes into a request only through a query value built by `Uri` (`_request`'s `query`) or a JSON body, so it is encoded once. Never paste a name into a path string.
- `normalizePanelUrl` treats `\` as the end of the host. Without that, `https://host\@evil` would send the key to `evil`.

## Looks odd, is on purpose

Each of these came out of a real bug, and some were "fixed" back by mistake. The reasons are in the docs file named.

Console and API ([docs/api-and-console.md](docs/api-and-console.md)):

- `_refreshToken` drops its answer when `socket != _socket`, and `_handleClosed` cancels the old listener.
- `_get` catches `UnsupportedError` as well as `TypeError`.
- `TokenExpiring` changes nothing on screen. It is not a reconnect.
- Old console lines are trimmed to 500 only while the user is at the bottom, otherwise to 2000.
- The reconnect countdown counts from `timer.tick`.
- Old console lines stay after a reconnect until new output arrives.

Login and storage ([docs/login-and-storage.md](docs/login-and-storage.md)):

- Everything uses `appSecureStorage` with `resetOnError: false` and `migrateWithBackup: true`.
- Disconnect uses `Credentials.clearLogin()`, never `reset()` (which is `deleteAll`).
- `Credentials.load()` throws on a half-saved login, and only `_StartupGate` may react with `reset()`. The background isolate calls `load()` too.
- `main()` catches errors from every prefs `load()`, so `runApp` is always reached.
- Settings switches flip only after the save worked.

Watcher ([docs/background-monitor.md](docs/background-monitor.md)):

- `backgroundServiceEntrypoint` must stay a public top-level function. Inside a class it silently does nothing.
- No custom `notificationChannelId`. Service type `specialUse`, never `dataSync`. The plugin's service and receivers stay `exported="false"`.
- The "Last checked" time in the notification is the only cheap sign that the watcher is alive.
- It clears its saved states once per run, skips a tick while a poll is running, re-checks a stop after 20 s, and remembers stops it already alerted on.
- `NotificationPrefs` runs every change through one queue (`_pending`) and refuses to turn on after Disconnect (`_shutdown`).

Screens ([docs/screens.md](docs/screens.md)):

- No spinner next to an error on Overview.
- The server-list error and empty views are always-scrollable lists, and the `setState` closure in `_refresh` is a block.
- Setup closes only an API client it made itself. The optional `apiClient`, `socketFactory`, `httpClientFactory` and `fdroidClient` parameters are for tests; keep them.
- The `Semantics` labels are for TalkBack.

Files ([docs/screens.md](docs/screens.md) and [docs/api-and-console.md](docs/api-and-console.md)):

- The editor works on `\n` text without a byte order mark. `encodeTextFile` puts the file's own line endings, mark and last line break back, so the text field never decides them. A file with mixed line breaks or a lone CR is refused, not rewritten.
- A file is editable only if it is valid UTF-8, has no NUL byte and is at most 1 MB (`maxEditFileBytes`). Dart's `utf8.decode` swallows a leading mark, so the mark is read from the bytes.
- `_file` in the editor is null until a full read arrived, and `_save` returns at once while it is. A failed or cut-off read can never be written back.
- Every save reads the file again first: changed on the server asks, a failed read stops the save, and a server that already has the text is not written.
- `_saving` in the editor and `_busy` / `_confirming` in the Files tab are set before the first `await`, so a same-frame double tap sends one request.
- The Files tab's `PopScope` takes the back button only while the tab is on screen (`FilesTab.tabIndex`), and only below the root.
- `_generation` in the Files tab drops a listing for a folder the user already left.
- Rename and new folder refuse a name that is in the listing before any request. The server refuses a taken name with 400: that is an error plus a refreshed list, never a success.

Android build ([docs/releases.md](docs/releases.md)):

- `applicationId` and `namespace` are `dev.susiee.lilptero` forever: every installed copy is tied to it.
- Keep `dependenciesInfo { includeInApk = false }` (F-Droid's scanner rejects the APK without it) and `isCoreLibraryDesugaringEnabled` with `desugar_jdk_libs` (`flutter_local_notifications` needs it).
- Signing keys are never committed. Shipped APKs come from CI, not from a local build.

## Roadmap / known scope cuts

Left out on purpose. Ask the user (or open an issue) and get an OK before starting any of these:

- Backups, schedules, databases, subusers, server creation.
- More than one panel or account at a time.
- iOS.
- In the file manager (v1 is browse, edit text files, new folder, rename and delete, and has not been tried on a real panel yet): upload, download, archives, moving many files, syntax colours, files over 1 MB, files with mixed line breaks.

Also the user's call: the official F-Droid submission is closed. Don't reopen it or push to `~/development/fdroiddata` unless asked.

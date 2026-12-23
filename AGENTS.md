# AGENTS.md

Pterodactyl Mobile (repo name Lil-Ptero): an open-source Android app in Flutter. It talks straight to the Client API of any Pterodactyl panel, so people can watch and control their Minecraft servers from their phone: stats, power, live console, and an alert when a server stops. There is no backend of ours in the middle.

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
| A release, signing, F-Droid, the update check | [docs/releases.md](docs/releases.md) |
| Why something is the way it is | [docs/history.md](docs/history.md) |

## Code map

- `lib/main.dart`: startup, then Setup or Server List.
- `lib/api_client.dart`: every REST call, throws `ApiException`. `lib/models.dart`: data classes and the sealed `ConsoleEvent`.
- `lib/console_socket.dart`: the console websocket, plus `ConsoleStateMachine` (pure, testable).
- `lib/credentials.dart`, `lib/secure_storage.dart`: the saved login, and the one storage instance everything shares.
- `lib/background_monitor.dart`, `lib/notification_prefs.dart`, `lib/battery_optimization.dart`: the watcher, its switch, and the battery prompt.
- `lib/update_check.dart`, `lib/update_prefs.dart`: the "new version" banner. `lib/theme_prefs.dart`: accent color (the app is dark only). `lib/format.dart`: `normalizePanelUrl` and number formatting.
- `lib/screens/`, `lib/widgets/`: the UI.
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
- Never log or print credentials, tokens, or request and response bodies, and keep them out of error messages. Check this again whenever you touch `credentials.dart` or `api_client.dart`.
- HTTPS only. Android's cleartext block does not cover `dart:io`, so `_send` in `api_client.dart` refuses other panel URLs itself. Keep that check, and don't add a network security config that weakens the default. The console needs `wss://` (`ws://` only on loopback).
- Never follow redirects, for API calls or the console handshake: a redirect could carry the API key to another host.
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

Android build ([docs/releases.md](docs/releases.md)):

- `applicationId` and `namespace` are `dev.susiee.lilptero` forever: every installed copy is tied to it.
- Keep `dependenciesInfo { includeInApk = false }` (F-Droid's scanner rejects the APK without it) and `isCoreLibraryDesugaringEnabled` with `desugar_jdk_libs` (`flutter_local_notifications` needs it).
- Signing keys are never committed. Shipped APKs come from CI, not from a local build.

## Roadmap / known scope cuts

Left out on purpose. Ask the user (or open an issue) and get an OK before starting any of these:

- File manager, backups, schedules, databases, subusers, server creation.
- More than one panel or account at a time.
- iOS.

Also the user's call: the official F-Droid submission is closed. Don't reopen it or push to `~/development/fdroiddata` unless asked.

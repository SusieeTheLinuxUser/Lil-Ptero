# AGENTS.md

Instructions for AI coding agents (and a decent map for human contributors too) working on this repo. If you're a human, read [README.md](README.md) first for setup, then skim this for conventions before opening a PR.

F-Droid distribution goes through our own repo (see "Own F-Droid repo" under Releases & distribution). The official F-Droid MR was closed on 2026-11-26 by the user's choice; [fdroid/AI_HANDOFF.md](fdroid/AI_HANDOFF.md) and [fdroid/README.md](fdroid/README.md) are kept as history of that submission.

## Branches (since 2026-11-28)

- `dev` is the default branch. Branch from `origin/dev` and open PRs into `dev` (`gh pr create --base dev`).
- `main` is prod: `v*.*.*` tags on it build the signed release, which the F-Droid repo picks up. A release is a PR from `dev` into `main`, merged with a merge commit.
- Both branches are protected by the ruleset "Protect dev and prod": no deletion, no force push, changes only through a PR, and CI `analyze-and-test` must pass.
- Nothing else lives on GitHub: delete a feature branch once its PR is merged (`gh pr merge --delete-branch`). Never pass `--delete-branch` on a release PR (`dev` into prod): its head branch is `dev`.

## What this is

An open-source Android app (Flutter) that talks directly to a Pterodactyl panel's Client API to let someone view and control their Minecraft server(s) from their phone — resource stats, power actions, and a live console. Works with any Pterodactyl host; there's no backend of ours in the middle. See [README.md](README.md) for the user-facing pitch and current feature status.

## Ground rules for this codebase

This project is deliberately minimal. Before adding a dependency or an abstraction, check whether the Flutter/Dart SDK, a native Android feature, or an already-installed package already covers it. Concretely, on this repo that has meant:

- `dart:io HttpClient` + `WebSocket.fromUpgradedSocket` for the console socket (the hand-rolled upgrade disables redirects) — no `web_socket_channel` (Android-only app, so `dart:io` is always available).
- `ChangeNotifier` / plain `StatefulWidget` state — no `provider`/`riverpod`/`bloc`.
- Manual `fromJson` constructors — no `json_serializable`/`build_runner`/`freezed`. A Dart 3 `sealed class` (`ConsoleEvent` in [lib/models.dart](lib/models.dart)) gets exhaustive-union handling for free from the language.
- Plain `Navigator.push`/`MaterialPageRoute` — no `go_router` (the flow is linear, no deep links).
- Hand-rolled `formatBytes`/`formatUptime` in [lib/format.dart](lib/format.dart) — no `intl`.

Keep following this pattern: reach for the SDK/stdlib/native feature first, and only add a package when there's a genuine gap. Today that's five: `http`, `crypto` and `flutter_secure_storage`, plus `flutter_local_notifications` and `flutter_background_service` for the background monitor (Dart has no way to post an Android notification or run a foreground service on its own). The one-off "ignore battery optimizations" Intent is a ~15-line platform channel in [MainActivity.kt](android/app/src/main/kotlin/dev/susiee/lilptero/MainActivity.kt) rather than another package — prefer that trade when a plugin would exist solely to fire one Intent. MainActivity.kt also answers the `dev.susiee.lilptero/install_info` channel (which app installed us, so an F-Droid install asks F-Droid for updates and never GitHub — consumed by [lib/update_prefs.dart](lib/update_prefs.dart)). Still no plugin for either.

`flutter_local_notifications` requires Java core-library desugaring, which is why `isCoreLibraryDesugaringEnabled` and the `desugar_jdk_libs` dependency are in [android/app/build.gradle.kts](android/app/build.gradle.kts). Don't remove them.

Don't add speculative abstractions, config for values that never change, or scaffolding "for later." A `ponytail:`-style comment in the code marking a deliberate corner cut (e.g. a fixed 30 s background poll, no reconnect attempt limit) means: that's intentional for v1, not a bug — extend it only when it's actually needed, not preemptively.

## Repo layout

```
lib/
  main.dart                   — app entry point, routes to Setup or Server List based on saved credentials
  credentials.dart            — panel URL + API key, stored via flutter_secure_storage (Android Keystore)
  secure_storage.dart         — the one shared FlutterSecureStorage instance (appSecureStorage) every pref/credential store uses
  api_client.dart             — PterodactylApiClient: all REST calls, throws ApiException
  console_socket.dart         — ConsoleSocket (websocket I/O) + ConsoleStateMachine (pure, unit-testable auth/token-refresh logic)
  models.dart                 — PteroServer, ServerResources, WebsocketDetails, ConsoleEvent (sealed), manual fromJson
  format.dart                 — formatBytes, formatUptime, normalizePanelUrl (defaults to https://, repairs broken URL inputs)
  theme_prefs.dart            — dark-only theme, selectable accent color presets (persisted via flutter_secure_storage)
  notification_prefs.dart     — opt-in toggle for background monitoring; starts/stops the service, requests POST_NOTIFICATIONS
  update_check.dart           — update check: F-Droid API (installed by an F-Droid client, never GitHub) or GitHub's /releases/latest 302; pure version parsing/comparison
  update_prefs.dart           — "Check for updates" toggle + once-per-24h start check + update banner
  background_monitor.dart     — foreground-service isolate that polls server status and fires stop/crash notifications
  battery_optimization.dart   — platform channel to MainActivity.kt for Android's battery-exemption prompt
  screens/                    — Setup, Server List, Server Detail (Overview + Console tabs), Settings
  widgets/resource_gauge.dart — shared CPU/RAM/disk bar

test/                         — flutter_test, http/testing MockClient, loopback WebSocket tests, widget tests for every screen, and screen-reader (Semantics) tests
android/                      — generated by `flutter create --platforms=android .`; don't hand-edit generated Gradle files unless you know why
assets/icon/                  — app icon source: icon.svg (legacy/full-bleed) + icon_foreground.svg (adaptive-icon safe zone), rasterized to icon.png / icon_foreground.png
```

### App icon

The launcher icon is generated, not hand-placed in `android/`. To change it: edit `assets/icon/icon.svg` and `assets/icon/icon_foreground.svg`, rasterize both to `assets/icon/icon.png` / `icon_foreground.png` (1024x1024, e.g. via `rsvg-convert`), then regenerate every density + the adaptive-icon XML with:

```bash
dart run flutter_launcher_icons
```

`icon.svg` should include the background (used as the legacy pre-Android-8 icon); `icon_foreground.svg` must be transparent-background full-bleed art — `flutter_launcher_icons` applies Android's standard ~16% safe-zone inset itself, so don't pre-pad the foreground art or it'll end up tiny.

There is no `models/`/`services/`/`providers/` subfolder split — the file count doesn't justify it. Don't introduce one preemptively.

### Background server-status notifications

Opt-in (off by default) toggle in Settings starts an Android **foreground service** that polls every server's state every 30s via REST and posts a notification when one transitions to offline. It deliberately does *not* hold websockets — one `listServers()` + `getResources()` pass per tick is far less code than N sockets with token refresh in a background isolate. State is diffed against the previous tick, persisted in `flutter_secure_storage`; `shouldNotifyOffline()` is pure and unit-tested.

**Read this before touching `background_monitor.dart`.** Every one of these failed *silently* on a real device — service alive, notification posted, zero work done, no crash and nothing in logcat. They cost hours to find:

- **The `onStart` callback MUST be a public top-level function.** It was a private static method (`BackgroundMonitor._onStart`). `PluginUtilities.getCallbackHandle()` returns a perfectly valid-looking non-zero handle for one, but the background isolate can't resolve it back, so the plugin's entrypoint hits `if (onStart != null)` and does nothing at all. The plugin's docstring says "top-level or static"; in practice only top-level works. Don't move it into a class for tidiness.
- **Don't pass a custom `notificationChannelId`** unless you create that channel first — the plugin only auto-creates its own default channel when the id is left unset. Passing an uncreated id makes Android reject the foreground notification (`CannotPostForegroundServiceNotificationException`).
- **`foregroundServiceType` must be declared in our manifest.** The plugin's own manifest declares none and Android 14+ requires one (`MissingForegroundServiceTypeException`). It's merged in via `tools:node="merge"` on the plugin's `<service>`; don't redeclare the whole element, that collides with the plugin's `exported`/`stopWithTask` values. Use `specialUse`, never `dataSync` (Android 15 time limit and boot-start ban, see the 2026-11-08 notes).
- The persistent notification shows a last-checked time on purpose. It's the only cheap signal that the watcher is alive — keep it.

**Verifying on a device.** Dart `print`/`debugPrint` from the service isolate did not reach logcat on the test device, and OEM logcat noise buries everything anyway. What actually works is inspecting Android's own state over adb:

```bash
adb shell dumpsys activity services dev.susiee.lilptero   # is the FGS alive? isForeground / createTime
adb shell dumpsys notification --noredact                 # the notification's android.text + numUpdatedByApp
adb shell dumpsys deviceidle whitelist | grep lilptero    # battery-optimization exemption granted?
adb shell run-as dev.susiee.lilptero cat /data/data/dev.susiee.lilptero/shared_prefs/id.flutter.background_service.xml
```

`numUpdatedByApp=0` on the notification is the tell that the isolate never ran. The `shared_prefs` dump (debug builds only — `run-as` won't work on release) shows the stored `background_handle`, which changes whenever the callback function identity changes — useful for confirming `configure()` actually picked up your edit. Debug and release behave identically here; the bugs above are not build-mode artifacts.

**OEM power management.** The standard `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS` prompt ([battery_optimization.dart](lib/battery_optimization.dart)) only covers stock Android Doze. Samsung, Xiaomi, OPPO/OnePlus, Huawei etc. each layer their own background killer on top that this prompt doesn't touch — on the OPPO test device, "Allow background activity" in the vendor battery manager was required as well. Consult [dontkillmyapp.com](https://dontkillmyapp.com) for per-vendor specifics before concluding a background bug is ours.

## Build / test / run

Requires the Flutter SDK (stable channel) and an Android SDK. See [README.md](README.md) for install steps.

```bash
flutter pub get       # fetch dependencies
flutter analyze       # static analysis — must be clean
flutter test          # unit tests — must pass
flutter run           # run on a connected device/emulator
flutter build apk --debug   # sanity-check a full build
```

Known local gotcha: if your default JDK is very new (e.g. 21+), the Android Gradle Plugin's `jlink` step can fail. Fix with `flutter config --jdk-dir=/path/to/jdk-17`.

**Always run `flutter analyze` and `flutter test` before considering a change done.** Every non-trivial piece of logic (a branch, a parser, the console state machine) should leave a runnable test behind — see `test/console_state_test.dart` for the pattern (script a sequence of events through a pure state machine, assert the resulting state, no real socket).

`.github/workflows/ci.yml` runs analyze, tests and a debug-APK build on every PR and on pushes to `main`; `dev` and `main` are protected and require that check to pass (see Branches). Automated tests cover pure logic, mocked HTTP, loopback WebSockets, and widget behavior; Android services, notifications, and background isolates still **must** be verified on a real device (see the adb recipes above).

### API and console reliability validation (2026-09-26)

- `api_client.dart` converts malformed JSON and invalid GET payload types into `ApiException`, rejects non-2xx responses, and accepts empty successful power responses. Keep response bodies and credentials out of error messages and logs.
- `console_socket.dart` disconnects safely on malformed frames or failed token refresh, suppresses duplicate refresh requests, and ignores late responses after disconnect/disposal. Disposal during token lookup or the WebSocket handshake must not leave an authenticated socket behind. Commands require successful authentication.
- `screens/console_tab.dart` owns the socket while connecting, waits for authentication before enabling commands, and guards Reconnect before disposing anything. Rapid repeat taps must not cancel the new attempt. Its optional API client supports widget tests; the tab closes it only when it created it, leaving injected clients to their caller.
- `screens/setup_screen.dart` checks `mounted` before displaying an asynchronous API error.
- Regression coverage: `test/api_client_test.dart`, `test/console_socket_test.dart`, and `test/console_tab_test.dart`. Use synthetic credentials, reserved example domains, and ephemeral loopback sockets only; no live panel is needed. Widget tests drain asynchronous stream cleanup with `tester.runAsync` before asserting the next UI state.
- Validated locally: `flutter test --no-pub` (49 tests), `flutter analyze --no-pub`, `flutter build apk --debug --no-pub`, and `git diff --check` passed. No dependencies or release/F-Droid configuration were changed by this work.
- Still requires real Android verification: live panel authentication/token renewal, network loss and manual reconnect, and navigation/backgrounding during connection setup. A debug APK build and loopback tests do not establish device behavior.

### Bug hunt notes (2026-11-07)

- `main()` must reach `runApp` even if a prefs `load()` throws; each is wrapped in `.catchError`.
- Backup restore vs. flutter_secure_storage (fixed 2026-11-07): its values are encrypted with a Keystore key that never leaves the phone, so a restored copy can't be decrypted. `res/xml/backup_rules.xml` (API ≤30) and `data_extraction_rules.xml` (31+, cloud + device transfer) exclude the plugin's two files, `FlutterSecureStorage.xml` and `FlutterSecureKeyStorage.xml` (names from the plugin 10.3.x source; recheck if the plugin is upgraded or `sharedPreferencesName` is set). `allowBackup` stays on. For data already restored by an older build, `_StartupGate` catches a failed `Credentials.load()`, calls `Credentials.reset()` (`deleteAll`; works without decrypting, and the plugin makes a fresh key on its own) and shows the setup screen with a notice. Don't move that reset into `load()`: the background isolate calls it too and would wipe silently. Setup and Disconnect show an error if a storage write or delete fails. Covered by `test/credentials_restore_test.dart` (mocked plugin channel); the real restore path still needs a device check.
- Android's cleartext block does NOT reach `dart:io`: Flutter's Android embedder never sets `--disallow-insecure-connections`, so plain `http://` works and would send the bearer key unencrypted. `api_client.dart` `_send` therefore refuses any non-https panel URL (covers setup and saved URLs). Keep that check.
- The console socket sets `pingInterval` so a half-open connection closes and shows Reconnect.

### Bug hunt notes (2026-11-08)

- The monitor's foreground service type is `specialUse` (permission `FOREGROUND_SERVICE_SPECIAL_USE`), not `dataSync`. The app targets SDK 36 (compileSdk 37 since flutter_local_notifications 23, see [android/app/build.gradle.kts](android/app/build.gradle.kts)), and Android 15 caps `dataSync` at 6 h per day (the plugin has no `onTimeout`, so the app would crash) and forbids starting it from `BOOT_COMPLETED`. The plugin passes `FOREGROUND_SERVICE_TYPE_MANIFEST`, so the manifest alone decides. Needs a device check: monitor still alive after a reboot and after 6+ h.
- POST_NOTIFICATIONS is requested only when the user turns the monitor on (`NotificationPrefs.setEnabled(true)`), not on every launch. If it's denied, the toggle stays off and Settings shows a SnackBar. Covered by `test/notification_prefs_test.dart`.
- `_pollOnce` throws when there are no saved credentials, so the persistent notification says "Check failed" rather than a misleading "Last checked".
- The console's "disconnected" banner waits for the first connect attempt (`_socket != null`), so a swipe into the tab doesn't flash it.

### Console auto-reconnect and server-list pagination (2026-11-08)

- `ConsoleSocket` reconnects by itself after any drop (socket closed, auth timeout, malformed frame, failed token refresh, `token expired`), waiting `reconnectDelay`: 1, 2, 4, 8, 16, then 30 s, with no attempt limit. Each drop emits `SocketClosed`, followed by `Reconnecting(delay)` when a retry is scheduled. It stops for good on a `jwt error` frame, a 401/403 from the websocket-token endpoint, a server last seen `offline` (from `status` frames), or `dispose()`, which runs when the user leaves the console. The first `connect()` still throws instead of retrying. The tab shows "Reconnecting in Ns…" with a "Reconnect now" button; manual Reconnect is unchanged.
- Covered by the `auto-reconnect` group in `test/console_socket_test.dart` (the loopback server now accepts several connections through the `upgraded` stream). Still needs a device check: real network loss and Wi-Fi to mobile handoff.
- `listServers()` requests `/api/client?page=N` until `meta.pagination.total_pages`, stopping at 50 pages. The background monitor gets every page too. Covered in `test/api_client_test.dart`.

### Deliberate details a future agent might "fix" back (rounds 1–5, noted 2026-11-28)

Each of these looks redundant or odd and isn't. All came out of real bugs (see `git log`); removing one re-opens it.

- **Stale-socket guards in [lib/console_socket.dart](lib/console_socket.dart)**: `_refreshToken` drops its answer when the socket it started for is no longer the current one (`socket != _socket`, :222 and :225), and `_handleClosed` cancels the old listener so its late `onDone` can't close the next attempt (:236-238). Without them, a token refresh racing a reconnect re-auths or closes the wrong socket, and a stale 401/403 stops later reconnects for good (`ef7bec8`, `325a8a9`).
- **`ownClient` in [lib/screens/setup_screen.dart](lib/screens/setup_screen.dart)** (:53, :69): a self-created API client is closed in `finally`, an injected one is not — it continues into the server list after a successful setup. Closing injected clients breaks that hand-off (`7105909`).
- **Optional test seams**: `apiClient` on Setup, Server List, Server Detail, Overview, and Console (`lib/screens/setup_screen.dart:15`, `lib/screens/server_list_screen.dart:14`, `lib/screens/server_detail_screen.dart:15`, `lib/screens/overview_tab.dart:17`, `lib/screens/console_tab.dart:14`), `socketFactory` and `httpClientFactory` on the console tab (`lib/screens/console_tab.dart`), and the injectable `fdroidClient` in `lib/update_check.dart:105` / `lib/update_prefs.dart:48`. Widget tests inject mocks through them. Setup leaves an injected client open for its hand-off to Server List, which closes the client it uses; Overview and Console tabs close only clients they created. Don't remove these seams to "simplify" constructors.
- **The `UnsupportedError` catch in [lib/api_client.dart](lib/api_client.dart) `_get`** (:48-53): an out-of-range payload number (`1e999`) throws `UnsupportedError` from `num.toInt()`, not the `TypeError` other junk payloads produce — same malformed payload, same `ApiException` (`598d931`, covered in `test/api_client_test.dart:131-135`).
- **`normalizePanelUrl` in [lib/format.dart](lib/format.dart)** (:1-17): defaults to `https://` and repairs `https:/host` / `//host` inputs. The setup validator and the saved URL both rely on it (`6968954`).
- **One shared `appSecureStorage` in [lib/secure_storage.dart](lib/secure_storage.dart)**: `resetOnError: false` is what lets the load-retry in [lib/main.dart](lib/main.dart) `_loadCredentials` (:58-70) survive a transient read failure — plugin v10 would otherwise delete the key on the first failure — and `migrateWithBackup: true` keeps v9 data until re-encryption finishes (`4e5a074`, covered in `test/secure_storage_options_test.dart`).
- **No spinner next to an error in [lib/screens/overview_tab.dart](lib/screens/overview_tab.dart)** (:105-109): a server the panel refuses (e.g. suspended) would spin forever under the error text; the poll underneath keeps retrying (`7f7920c`).
- **The server-list error view is a scrollable ListView with a Retry button** ([lib/screens/server_list_screen.dart](lib/screens/server_list_screen.dart) :79-94): a short list can't be dragged on Android, so pull-to-refresh would be dead without `AlwaysScrollableScrollPhysics`. `_refresh` captures the future before `setState` with a block closure (:39-45) — an assignment expression returns the assigned Future and trips a framework assertion (`dc790ad`).
- **The reconnect countdown counts from elapsed `timer.tick`s and stops at zero** ([lib/screens/console_tab.dart](lib/screens/console_tab.dart) `_startCountdown`, :127-141): skipped timer callbacks can't leave stale banner text (`ac6e9d6`, `4793589`).
- **Semantics labels** on the console command field and send button (`lib/screens/console_tab.dart:211`, `:221-224`), the resource gauges (`lib/widgets/resource_gauge.dart:17-19`), and the server-list settings button — TalkBack reads "CPU 42.0%" instead of a bare number; covered by `test/semantics_test.dart` (`7569afa`, `d6b03f4`, `de8633a`, `1820d54`).
- **The background monitor skips a tick while the previous poll runs and clears its state baseline once per run** ([lib/background_monitor.dart](lib/background_monitor.dart) :43-47, :54-57): alerts fire only on stops the run actually sees, never for a stop that happened while nothing was watching.
- **Settings switches flip only after their save succeeds** ([lib/notification_prefs.dart](lib/notification_prefs.dart), [lib/update_prefs.dart](lib/update_prefs.dart), [lib/theme_prefs.dart](lib/theme_prefs.dart)): each notifier is set after the storage write, so a failed save leaves the UI on the old value and Settings shows a SnackBar. `NotificationPrefs.load()` follows the same rule at startup: the watcher switch flips on only after `BackgroundMonitor.start()` succeeds — a saved opt-in whose start fails leaves the switch off for the session (the saved value stays, so the next launch retries), and `Credentials.load()` throws on a half-written save (one of its two keys missing) so `_StartupGate` wipes it and shows the restore notice instead of silently showing plain Setup. For the watcher, "the save" means the BackgroundMonitor wrapper calls, not confirmed service transitions: `start()` awaits the native `startService()` call and treats a `false` result as failure (a failed start keeps the switch off), while `stop()` only sends `stopService` and does not confirm the service stopped. Overlapping watcher toggles are serialized through a queue in `NotificationPrefs` (`_pending`), so a failed earlier call cannot roll back what a later accepted call saved. The disconnect path (`disableForDisconnect`) goes through the same queue and persists `false` without ever restoring the old opt-in; once it has run, opt-ins are rejected (`_shutdown`, exposed as `shutdownInProgress` so Settings doesn't show the permission-denied hint for them) until a new session begins (app start via `load()`, or a fresh login via `newSession()` called from Setup), so the watcher can never start for a session with no credentials — a restored `true` would start the watcher logged-out on the next launch. If Disconnect aborts because the saved login can't be removed, the flag is cleared again via `newSession()`, since that session is still active.

### Pass-2 hunt notes (2026-12-20)

- **`normalizePanelUrl` treats `\` as an authority terminator** ([lib/format.dart](lib/format.dart)): Dart's Uri (like a browser) reads `\` as a path separator in http(s) URLs, so `https://host\@evil` has host `host`; without this, the userinfo strip would rewrite the saved panel URL to `evil` and the bearer key would be sent there.
- **Disconnect's login removal is all-or-nothing and scoped, never `deleteAll`** (`Credentials.clearLogin()` in [lib/credentials.dart](lib/credentials.dart), the only removal call in [lib/screens/settings_screen.dart](lib/screens/settings_screen.dart)): `reset()` stays reserved for the undecryptable-backup path in `main.dart`, where every value is unreadable anyway. `clearLogin()` succeeds only when BOTH login keys are gone (so `load()` then reads a clean logged-out state); on any delete failure it throws and writes back whatever it already deleted, so an aborted disconnect leaves a complete (url, key) pair instead of a half-written login that `load()` would reject and startup would wipe (deleteAll) with a misleading restore notice — taking the accent, update and watcher preferences with it. Genuine half-saved logins (crash between `save()`'s two writes) are still rejected by `load()`.
- **The monitor's baseline read is as defensive as its parse** ([lib/background_monitor.dart](lib/background_monitor.dart)): a failed read is an empty baseline, so the poll still reaches the panel and the end-of-poll write repairs the value — same self-healing rule as `parseLastStates`.
- **A failed baseline write cannot re-alert the same stop every tick**: `pollOnce` takes an `alreadyAlerted` set that the service entrypoint holds for the whole run; the write still throws so the tick shows "Check failed". The set tracks the outage, not the server: an observed non-offline reading (or a confirming re-check that comes back non-offline) removes the identifier again, so a later stop of the same server alerts again within the same run.
- **Console token refresh is not a reconnect** ([lib/screens/console_tab.dart](lib/screens/console_tab.dart)): `TokenExpiring` no longer swaps the console for a spinner or disables the command field — the socket refuses sends until re-auth (`sendCommand` returns false, the field keeps the text), and a failed refresh still ends in `SocketClosed`.
- **Console teardown futures are handled** (`unawaited(...catchError(...))` on the subscription cancel and socket dispose in `dispose()`/`_reconnect`): a rejected teardown must not escape as an unhandled async error.

### Fresh-eyes hunt notes (2026-12-21)

- **The console trims old lines only while the user follows the bottom** ([lib/screens/console_tab.dart](lib/screens/console_tab.dart) `ConsoleOutput` case): every line removed from the top of a builder `ListView` shifts the visible text up one line, so with the 500-line cap a scrolled-up reader on a chatty server watched their text crawl away. Scrolled up, the buffer may grow to 2000; back at the bottom it trims to 500 again.
- **`normalizePanelUrl` drops a leading panel page path** (`/account…`, `/server…`, `/auth…`, `/admin…`, `/api…`): people copy the address bar from the API key page (`/account/api`), and kept, every request went to `/account/api/api/client`. Any other path (a sub-path proxy like `/ptero`) is still kept.
- **A 3xx answer gets its own message** in `api_client.dart` `_send`: redirects stay unfollowed (bearer key), but "Request failed (302)" told the user nothing; the message now says the address redirects and to enter the one the panel opens at.

### Login, monitoring and console regressions (2026-12-12)

- Setup ignores repeat taps and scrolls on short screens. A failed API key write tries to clear just the login so startup won't reset unrelated preferences. Settings blocks Back and repeat Disconnect taps while removing the login.
- The monitor keeps the last known state across unknown or failed readings. If no server in a nonempty list returns a known state, it reports a failed check. An unknown confirmation follows the failed re-check rule.
- Console history survives automatic reconnect until replacement output arrives. Token renewal alone never clears it. Power errors use a SnackBar so a successful stats poll cannot erase them.

## The Pterodactyl Client API (what this app talks to)

Base path: `{panel_url}/api/client`, header `Authorization: Bearer {api_key}`, `Accept: application/json`. The user supplies their own panel URL + a personal **Client** API key (not an Application/admin key) — see [lib/api_client.dart](lib/api_client.dart) for everything currently implemented:

- `GET /api/client` — list servers
- `GET /api/client/servers/{id}` — server details
- `GET /api/client/servers/{id}/resources` — polled for live stats
- `POST /api/client/servers/{id}/power` — `{"signal": "start"|"stop"|"restart"|"kill"}`
- `GET /api/client/servers/{id}/websocket` — returns a short-lived token + wss:// URL for the console

Console websocket protocol (see [lib/console_socket.dart](lib/console_socket.dart)): send `{"event":"auth","args":[token]}`; receive `console output` / `status` / `stats` / `token expiring` / `token expired`; send commands via `{"event":"send command","args":[cmd]}`. On `token expiring`, fetch a fresh token via REST and re-auth on the **same** open socket — no reconnect needed. `token expired` means the server will close the socket.

Not yet implemented (intentionally out of v1 scope, see roadmap below): file manager, backups, schedules, databases, subusers, server creation.

## Security norms

- Never hardcode a panel URL, API key, or any other credential in source, tests, or comments — the whole point of this app is that credentials are user-supplied at runtime and stored only in `flutter_secure_storage` (Android Keystore-backed).
- Don't `print`/`debugPrint` credentials, tokens, or full request/response bodies that might contain them.
- Don't add cleartext (HTTP) support or a custom network security config that weakens the OS default — Android's cleartext default does not cover `dart:io`, so `api_client.dart` refuses non-https panel URLs itself; the app sends a bearer credential on every request.
- API requests do not follow redirects. Use the panel's canonical HTTPS URL, because redirecting authenticated requests could expose the bearer key to a panel subdomain.
- If you touch `credentials.dart` or `api_client.dart`, double-check nothing new gets logged or serialized somewhere it shouldn't.

## Releases & distribution

- **Application ID**: `dev.susiee.lilptero` — permanent, can never change once anything is published (F-Droid and every installed copy are tied to it). Don't touch `applicationId`/`namespace` in `android/app/build.gradle.kts` or move `MainActivity.kt`'s package without understanding that consequence.
- **GitHub Releases**: `.github/workflows/release.yml` builds a signed release APK and publishes it automatically when a tag matching `v*.*.*` is pushed. Release checklist (as done for v0.1.3 and v0.1.4), all in one release PR:
  - Bump `version:` in `pubspec.yaml` (`X.Y.Z+buildNumber`, build number +1) **and** `appVersion` in `lib/update_check.dart`; `test/update_check_test.dart` fails if they drift. Tests that need a "newer" version use `99.0.0`, so they survive bumps.
  - Add F-Droid changelogs `fastlane/metadata/android/en-US/changelogs/<build*10+1..3>.txt` (one per ABI versionCode, same text, under 500 chars).
  - After the PR merges, tag the merge commit annotated with the merge message (`git tag -a vX.Y.Z -m "<merge subject>" -m "<PR title>"`) and `git push origin vX.Y.Z`. CI signs and uploads the 3 split APKs; signing secrets live only in GitHub Actions, so don't build release APKs locally to ship.
  - CI's release body is only auto-generated PR titles. Afterwards, prepend a `## What's new` section (the changelog text) with `gh release edit vX.Y.Z --notes-file`.
  - Check the published APKs: `aapt2 dump badging` (versionCodes build*10+1/2/3) and `apksigner verify --print-certs` (SHA-256 `940bcf55…56a6`, the key pinned in the F-Droid recipe). v0.1.4 = 51/52/53, tag annotated (v0.1.2/v0.1.3 are lightweight; either triggers the workflow).
  - CodeRabbit allows 10 reviews per hour; when it says "Review limit reached", a fix commit may get no re-review for a while.
  - After the release is published, the release workflow fires a `repository_dispatch` (`lilptero-release`) at `SusieeTheLinuxUser/fdroid` so our F-Droid repo picks up the new APKs within minutes. It needs the `FDROID_DISPATCH_TOKEN` secret in this repo; without it the step is skipped and the fdroid repo's daily schedule picks the release up within 24 h.
- **Release signing**: `android/key.properties` + `android/keystore/release-key.jks` are gitignored and never committed — the Gradle config in `android/app/build.gradle.kts` falls back to debug signing when they're absent, so a fresh checkout still builds fine, just unsigned-for-release. CI gets the real key from GitHub Actions secrets (`ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`), written to those same files at build time.
- **`dependenciesInfo { includeInApk = false }`** in `android/app/build.gradle.kts` — don't remove this. Without it, AGP embeds a Play Console dependency-metadata block in the signing block that F-Droid's build scanner rejects outright (this is what broke v0.1.0's submission). Harmless to keep even if we never touch F-Droid again.
- **Own F-Droid repo** (since 2026-11-26): https://susieethelinuxuser.github.io/fdroid/repo, built from [SusieeTheLinuxUser/fdroid](https://github.com/SusieeTheLinuxUser/fdroid) (local clone `~/Projects/fdroid`). Its `update.sh` downloads the latest release's three split APKs plus this repo's `fastlane/metadata/android/en-US` at that tag and runs `fdroid update`; its `publish.yml` workflow runs that on push, daily, by hand and on `repository_dispatch`, then deploys to GitHub Pages. It serves our signed release APKs unchanged (never rebuilt), and its metadata pins `AllowedAPKSigningKeys` to `940bcf55…56a6`. The index is signed by a separate repo key: fingerprint `2114A3D71296AC8E8CA4A158DA5AA493E1DDB4F4A71EF173702BFAE18B71773D`, alias `lilptero-repo`, kept in that repo's Actions secrets (`FDROID_KEYSTORE_BASE64`, `FDROID_KEYSTORE_PASS`, `FDROID_KEY_PASS`) and backed up in `~/Backups/fdroid-repo-key/`. Never commit it; losing it means every user has to re-add the repo. The README's add-repo link is `https://fdroid.link/#<repo url>?fingerprint=<hex>` (F-Droid opens it directly; Droid-ify and Neo Store only register `fdroidrepos://`, which the fdroid.link page offers as "Android Deep Link"). QR code: [fdroid/repo-qr.png](fdroid/repo-qr.png), made with `qrencode`. Only the latest release is served; per-version "What's new" text is not in the index because fdroidserver adds it only for apps it builds itself.
- **Official F-Droid**: [MR !49236](https://gitlab.com/fdroid/fdroiddata/-/merge_requests/49236) was closed on 2026-11-26 by the user's choice. Don't reopen it or push to `~/development/fdroiddata` unless asked. The reproducible-build recipe [fdroid/dev.susiee.lilptero.yml](fdroid/dev.susiee.lilptero.yml) and its evidence in [fdroid/README.md](fdroid/README.md) stay as history.

## Roadmap / known scope cuts (don't "fix" these without discussion)

- Android only — no iOS build yet.
- Single-panel connection at a time — no multi-panel/multi-account support.
- No file manager, backups, schedules, or database management.

No longer cuts (approved 2026-11-08): `listServers()` follows `meta.pagination` (capped at `maxServerPages` = 50), and the console reconnects on its own after a drop (see the 2026-11-08 notes above).

These are deliberate v1 cuts, not oversights — check with the maintainer (or open an issue) before taking on one of these as a big PR.

## PR expectations

- Keep diffs minimal and scoped to the stated change — this project actively resists scope creep and unrequested abstraction.
- Run `flutter analyze` and `flutter test` before opening a PR; note the results in the PR description.
- If you add non-trivial logic, add or extend a test the way `test/console_state_test.dart` does.
- Explain *why*, not just *what*, in the PR description if the change isn't self-evident from the diff.

# Screens

Files: `lib/screens/`, `lib/widgets/resource_gauge.dart`, `assets/icon/`. The console tab is in [api-and-console.md](api-and-console.md), Setup and Settings in [login-and-storage.md](login-and-storage.md).

## Server list

- The error and empty views are `ListView`s with `AlwaysScrollableScrollPhysics`, and the error view has a Retry button. A short list can't be dragged on Android, so pull-to-refresh would not work without it.
- `_refresh` starts the request before `setState` and uses a block closure. `setState(() => _future = ...)` returns the Future, and Flutter's assertion fails on that.
- Once a list has loaded, a failed refresh keeps it on screen and shows a SnackBar.
- `_generation` stops a slow older request from replacing a newer result.

## Overview

- No spinner next to an error. A server the panel refuses (for example a suspended one) would spin forever; the poll below keeps trying anyway.
- Power errors use a SnackBar, because the next good stats poll clears the error text.
- `_busy` and `_confirming` stop a fast second tap from sending a power action twice or opening two dialogs.
- Polling pauses while the app is in the background.

## Screen readers

The labels on the command field, the send button, the gauges and the settings button are for TalkBack: it reads "CPU 42.0%" instead of a bare number. Covered by `test/semantics_test.dart`.

## Test seams

Optional constructor parameters let widget tests pass in fakes. Don't remove them to simplify a constructor.

- `apiClient` on Setup, Server List, Server Detail, Overview and Console.
- `socketFactory` and `httpClientFactory` on Console.
- `fdroidClient` in `lib/update_check.dart` and `lib/update_prefs.dart`.

Who closes the API client:

- Setup closes only one it made. An injected one goes on to the server list after login.
- Server List closes the one it uses, injected or not.
- Overview and Console close only the ones they made; the injected one is shared.

## App icon

The launcher icons in `android/` are generated. To change the icon:

1. Edit `assets/icon/icon.svg` (with background, for Android before 8) and `assets/icon/icon_foreground.svg` (transparent background).
2. Turn both into 1024x1024 PNGs next to them, for example with `rsvg-convert`.
3. Run `dart run flutter_launcher_icons`.

Don't add padding to the foreground art. The tool adds Android's safe zone itself, and the icon would end up tiny.

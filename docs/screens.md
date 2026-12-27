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
- If Overview made its own API client, dispose waits for an in-flight power request before closing it, so leaving the screen cannot abort a confirmed Stop.
- Polling pauses while the app is in the background.

## Files tab

`lib/screens/files_tab.dart`. The app’s file API calls, name checks and editor save conflicts were tested headlessly against a local Panel 1.15.3 and Wings 1.13.6. This did not cover a phone.

- The tab is the third one (`FilesTab.tabIndex`). Its `PopScope` takes the back button only while the tab is on screen and below the root: from Overview or Console, back still leaves the server screen.
- It stays alive across tab switches, so the folder the user opened is still there when they come back.
- Folders first, then files, each sorted by name ignoring case (`sortFileEntries`). A row shows the size and the date for a file, and the date for a folder.
- `_generation` drops a listing for a folder the user already left, so a slow answer can't replace what is on screen.
- Like the server list: error and empty views are always-scrollable lists, and a failed refresh keeps the list and shows a SnackBar. A failed listing shows its text and Retry.
- Error texts come from `fileErrorMessage` (403 account not allowed, 404 gone, 409 server busy, 429 too many requests). They never name the file or folder.
- Each row has a menu with Rename and Delete; the path line has the Up button, one link per folder above, and New folder.
- New folder and rename refuse a name that is already in the listing, or one that is empty, has a slash or control character, or is `.` or `..` (`isValidEntryName`). Names are case-sensitive, as on the server.
- Delete always asks first and names what will go ("Delete the folder world and everything in it?").
- After every change the listing is asked for again, so the screen shows what the panel really has. A rename onto a taken name is refused by the server (HTTP 400): the tab shows that as an error, never as a success. A failed change shows its error before that refresh, and the refresh does not repeat the same SnackBar.
- `_busy` and `_confirming` are set before the first `await`, so a fast second tap sends one request. New folder and Rename use `_confirming` for the name dialog, the same way Delete does.

## Text editor

`lib/screens/file_editor_screen.dart`, on top of the Files tab.

- A file opens in the editor only if it is valid UTF-8, has no NUL byte, is at most 1 MB, and its line breaks are all LF or all CRLF. Anything else shows the reason and no editor. The rules are in `lib/files.dart` (`decodeTextFile`) and are tested without widgets.
- The listing's size is passed in (`sizeBytes`), so a file known to be too large is never downloaded.
- The editor works on `\n` text with no byte order mark. On save, `encodeTextFile` puts back the file's own line endings, mark and last line break. An untouched file is written back byte for byte. Text it could not open again (a pasted NUL) is refused before the write.
- The panel lists every link as a file. The tab shows it as a link; one that points to a folder can't be opened (the panel answers 400) and the editor says so.
- A failed read leaves `_file` null: no Save button, and `_save` does nothing.
- `_loadGeneration` drops a late read, so a same-frame double tap on Retry cannot replace text the user is already editing.
- Save reads the file again first. If it changed on the server since it was opened (or last saved), it asks before overwriting. If that read fails, nothing is written. If the server already has the new text (an earlier save whose answer was lost), nothing is written either.
- A failed save keeps the text on screen and shows the reason with a Retry. The error stays above the editor, so typing with the keyboard open cannot hide Retry.
- Leaving with unsaved changes asks first (`PopScope(canPop: !_dirty && !_saving)`). In the middle of a save, back does nothing until the save is over.
- After a save the tab refreshes its listing (`onSaved`).

Every dialog button uses `closeDialog` (`lib/widgets/dialogs.dart`): two taps landing in the same frame would otherwise pop the dialog and then the screen behind it.

Needs a real phone and panel: how the keyboard behaves with a long line, and how fast a 1 MB file edits.

## Screen readers

The labels on the command field, the send button, the gauges and the settings button are for TalkBack: it reads "CPU 42.0%" instead of a bare number. Covered by `test/semantics_test.dart`.

In the Files tab the Up and New folder buttons, the menu on each row and the editor's Save button have tooltips, and a row is one node: "File server.properties, 1.2 KB, changed 2024-05-01 12:34". The editor field is named "File contents". Overview says "Server status: running" instead of only the chip colour. An error is named as an error, with an icon, so colour is not the only sign.

Small phones, large text and the keyboard are covered by `test/accessibility_layout_test.dart`. Dialogs scroll, and on a short screen with the keyboard open the action buttons scroll with the content. The server tabs scroll sideways when the names no longer fit.

## Test seams

Optional constructor parameters let widget tests pass in fakes. Don't remove them to simplify a constructor.

- `apiClient` on Setup, Server List, Server Detail, Overview, Console and Files.
- `apiClient` on the editor too. Its `sizeBytes` and `onSaved` are how the Files tab passes what it knows.
- `socketFactory` and `httpClientFactory` on Console.
- `fdroidClient` in `lib/update_check.dart` and `lib/update_prefs.dart`.

Who closes the API client:

- Setup closes only one it made. An injected one goes on to the server list after login.
- Server List closes the one it uses, injected or not.
- Overview, Console and Files close only the ones they made; the injected one is shared.
- The Files tab hands its client to the editor it opens. An editor that had to make its own closes that one.

## App icon

The launcher icons in `android/` are generated. To change the icon:

1. Edit `assets/icon/icon.svg` (with background, for Android before 8) and `assets/icon/icon_foreground.svg` (transparent background).
2. Turn both into 1024x1024 PNGs next to them, for example with `rsvg-convert`.
3. Run `dart run flutter_launcher_icons`.

Don't add padding to the foreground art. The tool adds Android's safe zone itself, and the icon would end up tiny.

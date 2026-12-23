# API and console

Files: `lib/api_client.dart`, `lib/format.dart`, `lib/console_socket.dart`, `lib/screens/console_tab.dart`, `lib/models.dart`.

## The Pterodactyl Client API

Base path `{panel_url}/api/client`, headers `Authorization: Bearer {api_key}` and `Accept: application/json`. The user gives their own panel URL and a personal **Client** API key (not an Application/admin key).

- `GET /api/client?page=N`: list servers
- `GET /api/client/servers/{id}`: one server
- `GET /api/client/servers/{id}/resources`: live stats, polled
- `POST /api/client/servers/{id}/power`: `{"signal": "start"|"stop"|"restart"|"kill"}`
- `GET /api/client/servers/{id}/websocket`: a short-lived token and the `wss://` URL of the console

`listServers()` follows `meta.pagination.total_pages` and stops at `maxServerPages` (50). The watcher gets every page too.

## Errors from the API client

- Bad JSON, a wrong payload type and any non-2xx answer become an `ApiException`. An empty 2xx answer (power actions) is fine.
- A payload number out of range (`1e999`) throws `UnsupportedError` from `num.toInt()`, not `TypeError`. That is why `_get` catches both.
- Error messages are shown on screen, so they never contain a response body, a URL or a credential. Transport errors are replaced with a plain text for the same reason: they repeat the full URL.
- Redirects are never followed. A 3xx gets its own message telling the user to enter the address the panel really opens at.

## Panel URLs (`normalizePanelUrl`)

The setup check and the saved URL both rely on it.

- Adds `https://` when there is no scheme, and repairs `https:/host` and `//host`.
- Drops a query, a fragment and a `user:pass@` part.
- Treats `\` as the end of the host, like Dart's `Uri` and browsers do. Otherwise `https://host\@evil` would be saved as `evil`, and the API key sent there.
- Drops a panel page path at the start (`/account`, `/server`, `/auth`, `/admin`, `/api`), because people copy the address of the API key page. Any other path stays, for a panel behind a sub-path such as `/ptero`.

## Console protocol

- Send `{"event":"auth","args":[token]}`. Receive `auth success`, `console output`, `status`, `stats`, `token expiring`, `token expired`, `jwt error`.
- Send a command with `{"event":"send command","args":[cmd]}`.
- After the first login on a connection, ask for the recent log with `send logs`. Wings only sends it when asked.
- On `token expiring`, get a new token over REST and log in again on the **same** socket. `token expired` means the server is about to close it.
- The handshake is written by hand with `dart:io` so redirects can be turned off. It must send `Origin` as the panel's plain origin (scheme, host and any non-default port, no path): Wings compares it as an exact string.
- `pingInterval` is set so a half-dead connection closes and the reconnect starts.

## Reconnecting

- After any drop, `ConsoleSocket` waits 1, 2, 4, 8, 16, then 30 seconds between tries (`reconnectDelay`), with no limit on tries.
- Each drop emits `SocketClosed`, then `Reconnecting(delay)` if another try is planned.
- It stops for good on `jwt error`, on a 401/403 from the token endpoint, when the server was last seen `offline`, and on `dispose()`.
- The first `connect()` throws instead of retrying.

## Guards that must stay

- **Stale answers.** `_refreshToken` drops its result when the socket it started for is no longer the current one, and `_handleClosed` cancels the old listener so its late `onDone` can't close the next try. Without them, a token refresh that overlaps a reconnect logs in or closes the wrong socket, and an old 401/403 stops all later reconnects.
- **Dispose at any moment.** Disposing during the token lookup or the handshake must not leave a logged-in socket behind.
- **Commands need a login.** `sendCommand` returns false when it didn't send, and the text field then keeps the text.

In `console_tab.dart`:

- `TokenExpiring` changes nothing on screen: no spinner, no disabled field. A refresh that fails ends in `SocketClosed`, which shows the banner.
- Reconnect ignores taps while a connection attempt is running, so fast taps can't cancel the new attempt.
- The "disconnected" banner waits for the first attempt (`_socket != null`), so it doesn't flash when the user swipes in.
- Old lines are trimmed to 500 only while the user follows the bottom. Every line removed above a reader moves their text up, so when scrolled up the list may grow to 2000.
- After an automatic reconnect the old lines stay until the first new output. A token refresh never clears them.
- The countdown is worked out from `timer.tick`, so skipped timer callbacks can't leave an old number, and it stops at zero.
- Cancel and dispose futures go through `unawaited(...catchError(...))`, so a failed cleanup is not an unhandled error.

## Tests

`test/api_client_test.dart`, `test/format_test.dart`, `test/console_state_test.dart`, `test/console_socket_test.dart` (a loopback server), `test/console_tab_test.dart`. Widget tests let stream cleanup finish with `tester.runAsync` before checking the next UI state.

Needs a real phone and panel: token renewal, losing the network, switching from Wi-Fi to mobile data, and leaving the app while it connects.

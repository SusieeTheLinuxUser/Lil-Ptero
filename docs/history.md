# History

Why some things are the way they are. For the current rules, read [AGENTS.md](../AGENTS.md) and the other files here.

| When | What happened | What it left behind |
|---|---|---|
| 2026-09-17 | F-Droid's scanner rejected v0.1.0: "extra signing block" | `dependenciesInfo { includeInApk = false }` |
| 2026-09-18 | The watcher ran on a real phone and did nothing, with no crash and an empty log. It took hours to find | The traps in [background-monitor.md](background-monitor.md) |
| 2026-09-26 | Console connections could overlap or outlive the screen, and bad answers from a panel weren't handled | Dispose guards, and `ApiException` for every bad answer |
| 2026-11-07 | A restored Android backup left a login nobody could decrypt | The backup rules, and the reset in `_StartupGate` |
| 2026-11-07 | Plain `http://` turned out to work, since Android's block doesn't cover `dart:io` | The https check in `_send` |
| 2026-11-08 | Android 15 stops `dataSync` services after 6 hours a day | Service type `specialUse` |
| 2026-11-08 | The user approved two former scope cuts | Console auto-reconnect and server-list pages |
| 2026-11-26 | The user closed the official F-Droid submission | Our own F-Droid repo, see [releases.md](releases.md) |
| 2026-11-28 | `dev` became the default branch, `main` became prod | Branch rules |
| 2026-12-06 | A switch change still being saved during Disconnect could leave the watcher on without a login | The queue and the shutdown block in `NotificationPrefs` |
| 2026-12-12 | The watcher took an "unknown" reading for a real state | Unknown readings keep the last known state |
| 2026-12-20 | `https://host\@evil` was saved as `evil`; a half-failed Disconnect wiped all settings on the next start | `\` ends the host; `clearLogin()` is all or nothing |
| 2026-12-21 | Lines ran away from people reading older console output; people pasted the address of the API key page | The 500/2000 line caps; page paths are dropped |

Commits behind the "looks odd, is on purpose" list in AGENTS.md, for `git show`:

- Old token answers: `ef7bec8`, `325a8a9`
- Injected client in Setup: `7105909`
- `UnsupportedError` in `_get`: `598d931`
- Broken URL inputs: `6968954`
- Storage options: `4e5a074`
- Spinner next to an error: `7f7920c`
- Server-list Retry and pull-to-refresh: `dc790ad`
- Reconnect countdown: `ac6e9d6`, `4793589`
- Screen-reader labels: `7569afa`, `d6b03f4`, `de8633a`, `1820d54`

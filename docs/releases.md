# Releases, signing and F-Droid

## Unreleased

- Power actions now warn and refresh status if the reply is lost. Reconnecting keeps console history until new output arrives, and busy consoles queue just one scroll per frame.

## Making a release

One PR from `dev` into `main`, with all of this in it:

1. Raise `version:` in `pubspec.yaml` (`X.Y.Z+build`, build number +1) **and** `appVersion` in `lib/update_check.dart`. `test/update_check_test.dart` fails if they differ. Tests that need a newer version use `99.0.0`, so they survive this.
2. Add three changelogs, `fastlane/metadata/android/en-US/changelogs/<build*10+1..3>.txt`: one per CPU type, same text, under 500 characters.

After the merge (merge commit, never `--delete-branch`):

3. Tag the merge commit and push the tag: `git tag -a vX.Y.Z -m "<merge subject>" -m "<PR title>"`, `git push origin vX.Y.Z`. `.github/workflows/release.yml` then builds, signs and publishes the three APKs.
4. CI writes only a note on which APK to pick and the PR titles. Put a `## What's new` section (the changelog text) above it with `gh release edit vX.Y.Z --notes-file`.
5. Check the published APKs. `aapt2 dump badging`: version codes are build*10 + 1/2/3 (v0.2.0 is 61/62/63). `apksigner verify --print-certs`: SHA-256 `940bcf55…56a6`; the full key is in the README.

CodeRabbit has an hourly review limit. When it says "Review limit reached", a fix commit may wait a while for its review.

## Signing and Gradle

- `android/key.properties` and `android/keystore/release-key.jks` are gitignored and never committed. Without them Gradle signs with the debug key, so a fresh checkout still builds.
- CI gets the real key from the Actions secrets `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD` and `ANDROID_KEY_ALIAS`. Don't build APKs to ship on your own machine.
- `applicationId` and `namespace` (`dev.susiee.lilptero`) and the package of `MainActivity.kt` can never change. Every installed copy is tied to them.
- `dependenciesInfo { includeInApk = false }`: without it, the Android build adds a block to the signature that F-Droid's scanner rejects. That is what sank v0.1.0.
- `isCoreLibraryDesugaringEnabled` and `desugar_jdk_libs`: `flutter_local_notifications` needs them.
- `compileSdk` is 37 because `flutter_local_notifications` 23 needs it.

## Our own F-Droid repo

- Address: https://susieethelinuxuser.github.io/fdroid/repo. Built from [SusieeTheLinuxUser/fdroid](https://github.com/SusieeTheLinuxUser/fdroid) (local clone `~/Projects/fdroid`).
- It serves our signed release APKs as they are, only the latest release, and pins `AllowedAPKSigningKeys` to our app key. Its `update.sh` takes the APKs plus `fastlane/metadata/android/en-US` at the release tag.
- Its workflow runs on push, once a day, by hand, and when our release workflow sends it `lilptero-release`. That message needs the secret `FDROID_DISPATCH_TOKEN` here. Without it the daily run picks the release up within 24 hours.
- The repo index has its own signing key: alias `lilptero-repo`, fingerprint `2114A3D71296AC8E8CA4A158DA5AA493E1DDB4F4A71EF173702BFAE18B71773D`. It lives in that repo's secrets (`FDROID_KEYSTORE_BASE64`, `FDROID_KEYSTORE_PASS`, `FDROID_KEY_PASS`) with a backup in `~/Backups/fdroid-repo-key/`. Never commit it. If it is lost, every user has to add the repo again.
- The README's link goes through `https://fdroid.link/#<repo url>?fingerprint=<hex>`. F-Droid opens it directly. Droid-ify and Neo Store only know `fdroidrepos://`, which that page offers as "Android Deep Link". The QR code `fdroid/repo-qr.png` was made with `qrencode`.
- "What's new" texts don't show up in the index: fdroidserver adds them only for apps it builds itself.

The official F-Droid submission (MR !49236) was closed on 2026-11-26 by the user's choice. Don't reopen it or push to `~/development/fdroiddata` unless asked. The `.yml`, `README.md` and `AI_HANDOFF.md` in `fdroid/` are kept as history.

## The update check

- `MainActivity.kt` tells the app who installed it. An install from an F-Droid client asks F-Droid and never GitHub; every other install asks GitHub.
- The app isn't on f-droid.org (its API answers 404 on 2026-12-23), so an install from an F-Droid client never shows our banner. The F-Droid client itself offers the update from our repo.
- This is decided while running, not with a build flag, because both channels ship the same APK.
- For GitHub, the app reads the `location` header of `/releases/latest` instead of using the GitHub API, which has rate limits.
- The check runs at most once in 24 hours. Only a finished check resets that timer.

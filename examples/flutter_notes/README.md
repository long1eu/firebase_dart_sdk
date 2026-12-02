# flutter_notes

A small Flutter notes app on `cloud_firestore_dart`, set up by
[`firebase_dart_flutter`](../../firebase_core/firebase_dart_flutter/) (its one dependency). It keeps
its cache in SQLite, so the notes are there without a network, and edits made offline are sent
when the connection is back.

What it shows:

| What | Where |
| --- | --- |
| The setup in three steps: the options from `--dart-define` values, `FirebaseFlutter.initialize`, `firebase.firestore(settings:)`, before `runApp` | `lib/firestore_setup.dart`, `lib/main.dart` |
| What `FirebaseFlutter.initialize` does for the app: the app identity for a limited API key, `FirebaseUserAuth` with the session in the platform's secure store (in memory when the store is unavailable), the SQLite cache in the application support directory | `firebase_dart_flutter` |
| A real-time listener in a `StreamBuilder`, with `snapshots(includeMetadataChanges: true)` | `lib/notes_page.dart` |
| An offline indicator from `isFromCache` and `hasPendingWrites` of the snapshot metadata, and a mark on each note that is not on the server yet | `_StatusLine` and `_buildList` in `lib/notes_page.dart` |
| Add, edit and delete without awaiting the write (the future completes only when the server acknowledged it) | `_write` in `lib/notes_page.dart` |
| A typed model with `withConverter` and a server timestamp | `lib/note.dart` |
| The app lifecycle: `disableNetwork()` on pause and `enableNetwork()` on resume (Android, iOS), `terminate()` when a desktop app is asked to quit | `firebase_dart_flutter` |

The state is plain Flutter: `StatefulWidget`s and a `StreamBuilder`, no state management package.
The notes are in the collection `notes`, as `{title, body, updatedAt}`.

This is the app on macOS against a private emulator, with three notes. Look at the status line
under the title:

<picture><source media="(prefers-color-scheme: dark)" srcset="../../docs/images/examples/flutter_notes_online_dark.png"><img src="../../docs/images/examples/flutter_notes_online.png" alt="The flutter_notes window on macOS: the status line says &quot;Up to date&quot; and three notes are listed, each with a delete button, and an add button at the bottom right"></picture>

How `main()` sets up the pieces before `runApp`, and what the widgets use afterwards:

```mermaid
flowchart TD
  options["FirebaseOptions, from --dart-define"] --> init["FirebaseFlutter.initialize"]
  init -- "app identity, FirebaseUserAuth, application support directory" --> firebase["FirebaseFlutter"]
  firebase -- "firestore(settings:)" --> firestore["FirebaseFirestore, SQLite cache"]
  settings["Settings, withEmulator"] -- "settings:" --> firestore
  firestore -- "gRPC" --> backend["Firestore emulator or project"]
  firestore --> notesPage["NotesPage: StreamBuilder over snapshots()"]
  lifecycle["AppLifecycleListener in FlutterPlatformDependencies"] -- "disableNetwork, enableNetwork, terminate" --> firestore
```

## Run it against the Firestore emulator on macOS

Needs Flutter (3.32 or later for Dart 3.8; built with 3.44.9), Xcode, and the Firebase CLI. From
this directory:

```sh
firebase emulators:start --only firestore --project demo-notes    # in another terminal

flutter pub get
flutter run -d macos
```

The app talks to the emulator on `127.0.0.1:8080` with the project `demo-notes`. To change it:

```sh
flutter run -d macos --dart-define=EMULATOR_HOST=127.0.0.1 --dart-define=EMULATOR_PORT=8104
```

To see the offline behaviour, stop the emulator while the app runs: the status line turns to
"Offline: showing the saved notes", and a note you add or edit is shown at once with an upload mark.

This is the same window about 20 seconds after the emulator was stopped. Look at the status line:
the notes stay, served from the SQLite cache.

<picture><source media="(prefers-color-scheme: dark)" srcset="../../docs/images/examples/flutter_notes_offline_dark.png"><img src="../../docs/images/examples/flutter_notes_offline.png" alt="The flutter_notes window with the status line &quot;Offline: showing the saved notes&quot; on a tinted background with a crossed-out cloud icon, and the same three notes"></picture>

Start the emulator again: within a few seconds (up to a minute, the client's backoff) the write
is sent and the line says "Up to date". The emulator keeps its data in memory, so after a restart
it has only what the app sent again. Quit with Cmd-Q and start the app with the emulator stopped:
the notes come from the SQLite file.

On the Android emulator the host machine is `10.0.2.2`, not `127.0.0.1`:
`--dart-define=EMULATOR_HOST=10.0.2.2`.

## Point it at a real project

Pass the values of a web app of your project (Firebase console, *Project settings*, *Your apps*;
they work on every platform):

```sh
flutter run -d macos \
  --dart-define=USE_EMULATOR=false \
  --dart-define=PROJECT_ID=my-project \
  --dart-define=API_KEY=<YOUR_API_KEY> \
  --dart-define=APP_ID=1:1234567890:web:0123456789abcdef
```

The app does not sign in, so its requests are unauthenticated: the security rules of the database
must allow reads and writes of `notes` without a user, which is only acceptable for a test
project. To add sign-in, see [Authentication](../../docs/guides/authentication.md). The ordering by
`updatedAt` needs no composite index. This app has not been run against a real project.

## Platforms

The runs below used the setup this app had before `firebase_dart_flutter` (the same Firestore
code, wired by hand). The setup through `firebase_dart_flutter` has been analyzed, not built or run.

| Platform | Status |
| --- | --- |
| macOS | Built (`flutter build macos --debug`) and run against the emulator by hand: the listener, an edit offline, the sync when the emulator came back, the cache across a restart, and `terminate()` on Cmd-Q. Again with 0.2.0 and `cloud_firestore_dart_sqlite` 0.1.0 (`sqlite3` 3.5.2): the notes loaded, a note added and deleted in the app reached the emulator, the app quit from its menu, and started again with the emulator stopped it showed the notes from its SQLite file (a file first created by the 0.1 build with the copied opener) |
| macOS, screenshots | Taken with the 0.1 build; the UI did not change in 0.2. `flutter build macos --debug --dart-define=EMULATOR_PORT=8141`, the built app run against a private emulator with three notes written through the emulator's REST API, captured with `screencapture -l`. The dark captures (`*_dark.png`, 2026-11-18): the same steps with `--dart-define=EMULATOR_PORT=8341` against `tool/start_private_emulator.sh 8341`, macOS in dark appearance (the app follows it through `darkTheme`), the window set to 640 by 566 points and captured with `screencapture -o -l` on a display at 1x, so the text is smaller than in the light captures; the offline one 25 seconds after the emulator was stopped |
| Windows | Built with Flutter 3.47.8 on Windows 11 x64 (`flutter build windows --debug`, 84 seconds, no change to the `windows/` folder; `--release` built too, not run) and run against the emulator from an SSH session, driven through its widgets with Marionette: the notes loaded ("Up to date"), a note added in the dialog reached the emulator, and started again with the emulator stopped the app said "Offline: showing the saved notes" and showed it from its SQLite file in `%APPDATA%`. Nobody was logged on at the console, so Flutter could not draw the window (no Direct3D swap chain outside a desktop session) and no screenshot was taken |
| Android, iOS, Linux | Not built and not run. The platform folders are those of `flutter create` with the changes below |

Changes to the generated platform projects:

- macOS: `com.apple.security.network.client` in `macos/Runner/DebugProfile.entitlements` and
  `Release.entitlements`. Without it the sandbox blocks the connection to Firestore. The
  deployment target is 12.0 (the template's 10.15 is below what current Xcode builds).
- Android: the `INTERNET` permission in `android/app/src/main/AndroidManifest.xml` (debug builds
  get it from `src/debug`, release builds need it here).

## Notes

- `pubspec.yaml` depends on `firebase_dart_flutter` by path; that package's dependencies
  (`cloud_firestore_dart`, `cloud_firestore_dart_sqlite`, `firebase_app_dart`,
  `firebase_auth_providers_dart`, `firebase_auth_secure_storage_flutter`, `firebase_app_identity`
  and the Realtime Database client) resolve from pub.dev. `pubspec.lock` records the versions.
- The app does not sign in. Auth is set up all the same: on macOS without the
  `keychain-access-groups` entitlement the secure store is unavailable and the session would be
  kept in memory only. On Linux, `flutter_secure_storage` needs `libsecret-1-dev` to build.
- The app has no `sqlite3` dependency of its own and no `sqlite3_flutter_libs`: with Flutter 3.44
  pub picks `sqlite3` 3.x for `cloud_firestore_dart_sqlite` (3.5.2 here: 3.6.0 and later need
  `meta` 1.19, and Flutter 3.44 pins 1.18), and its build hook downloads a SQLite build and
  bundles it with the app (`sqlite3.framework` in the macOS app). The build needs network access
  to GitHub for that download, unless `hooks: user_defines: sqlite3:` in `pubspec.yaml` points it
  at another SQLite. On a Flutter older than 3.38 pub picks `sqlite3` 2.x; then add
  `sqlite3_flutter_libs: ^0.5.40` (see the README of `cloud_firestore_dart_sqlite`).
- No connectivity plugin: Firestore uses its own detector. To feed `connectivity_plus` events, pass
  `FlutterPlatformDependencies(connectivity: ...)` to `initialize` (see the package's README);
  `connectivity_plus` uses `nm` and `dbus` on Linux, which are under the Mozilla Public License 2.0.
- The guide [Flutter](../../docs/guides/flutter.md) explains, step by step, the code this app had
  before `firebase_dart_flutter`: what the package now does for it.

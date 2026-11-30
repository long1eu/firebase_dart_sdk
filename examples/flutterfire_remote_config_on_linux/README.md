# flutterfire_remote_config_on_linux

A Flutter Linux desktop app written against the **official FlutterFire API** (`firebase_core` and
`firebase_remote_config`), running on Linux, where FlutterFire has no implementation of its own. The work is done
by [`firebase_remote_config_dart`](../../firebase_remote_config/firebase_remote_config_dart/) and
[`firebase_installations_dart`](../../firebase_installations/firebase_installations_dart/) through
[`firebase_remote_config_dart_platform`](../../firebase_remote_config/firebase_remote_config_dart_platform/), which
Flutter registers before `main()` on Linux. The app code does not import it; the only sign of it is one line in
`pubspec.yaml`.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="screenshots/02-realtime-dark.png">
    <img src="screenshots/02-realtime-light.png" width="720"
         alt="The app with the welcome message 'Hello from Remote Config (side B, changed while running)', a chip reading Side B of the percentile split, a status line with lastFetchStatus success, a table of five values all from valueRemote, a grid of five items, and a realtime log line 'updated: welcome_message (activated: true)'">
  </picture>
</p>

The app on Linux a few seconds after the template was changed on the server: the change came in through
`onConfigUpdated`, was activated, and the page shows the new welcome message.

| What | Where |
| --- | --- |
| `Firebase.initializeApp(options: FirebaseOptions(...))` from `--dart-define`, `setConfigSettings`, `setDefaults`, `ensureInitialized` | `lib/bootstrap.dart` |
| `fetchAndActivate()` at start and behind **Fetch again** | `_fetch` in `lib/config_page.dart` |
| Typed reads: `getString`, `getBool`, `getInt`, a JSON value through `getString` and `jsonDecode`, and `getValue(key).source` | `build`, `_ValuesTable` |
| `lastFetchStatus` and `lastFetchTime` | `_StatusLine` |
| Realtime updates: `onConfigUpdated`, then `activate()`, with a log of the updated keys | `initState` |
| Which side of the template's percentile condition this installation is on | the `ab_group` chip; the layout (`new_layout_enabled`, `max_items`) and colour (`theme_json`) follow it |

## Dependencies

```yaml
dependencies:
  firebase_core: ^5.1.0
  firebase_remote_config: ^7.1.0
  firebase_remote_config_dart_platform: ^0.1.0   # registers itself on Linux
```

In this repository `pubspec.yaml` also takes the adapter and the packages under it from the source tree with
`dependency_overrides` on relative paths, so that the example runs the code at `main`. In your own app the three lines
above are all you need; the [adapter's README](../../firebase_remote_config/firebase_remote_config_dart_platform/README.md#how-to-enable-it)
has the details.

## Settings (`--dart-define`)

Remote Config has no emulator, so the app needs a real Firebase project. Nothing is committed: pass the options of
a web app of your project (the Firebase console, or `firebase apps:sdkconfig web`).

| Name | What it is |
| --- | --- |
| `API_KEY` | `apiKey` of the web app. A key restricted to HTTP referrers does not work outside a browser |
| `APP_ID` | `appId`, `1:<project number>:web:<id>` |
| `PROJECT_ID` | `projectId` |
| `SENDER_ID` | `messagingSenderId` (the project number); realtime updates need it or an `APP_ID` of the form above |
| `MIN_FETCH_INTERVAL` | seconds, default `0`, so that **Fetch again** reaches the server every time |

The simplest is a JSON file outside the repository, passed with `--dart-define-from-file`, which keeps the key out of
the shell history:

```json
{"API_KEY": "...", "APP_ID": "1:...:web:...", "PROJECT_ID": "...", "SENDER_ID": "..."}
```

The project needs the Remote Config, Remote Config Realtime and Firebase Installations APIs enabled (they are when
Remote Config has been opened in the console).

## The template

[`remote_config_template.json`](remote_config_template.json) has what the app reads: one condition and five
parameters.

| Parameter | Type | Default (side A) | `rc_linux_half` (side B) |
| --- | --- | --- | --- |
| `welcome_message` | string | `Hello from Remote Config (side A)` | `Hello from Remote Config (side B)` |
| `new_layout_enabled` | boolean | `false` | `true` |
| `max_items` | number | `3` | `5` |
| `theme_json` | JSON | `{"seed": "#3F51B5", "label": "indigo"}` | `{"seed": "#00897B", "label": "teal"}` |
| `ab_group` | string | `A` | `B` |

The condition `rc_linux_half` is `percent('rc_linux_example') between 0 and 50`: the server puts each Firebase
installation on one side, from a hash of the installation id and the seed, so about half of the installations get
side B. A new installation (a new application support directory) can land on the other side.

Add these to your template in the console, or with the Remote Config REST API. Read the current template first and
keep what it has: a `PUT` replaces the whole template, and it needs the ETag of the `GET` in `If-Match`.

```sh
TOKEN=$(gcloud auth print-access-token)
URL=https://firebaseremoteconfig.googleapis.com/v1/projects/<project>/remoteConfig
curl -s --compressed -D headers.txt -H "Authorization: Bearer $TOKEN" "$URL" > current.json
ETAG=$(grep -i '^etag' headers.txt | awk '{print $2}' | tr -d '\r')
jq --slurpfile add remote_config_template.json 'del(.version)
  | .conditions = ((.conditions // []) + $add[0].conditions)
  | .parameters = ((.parameters // {}) + $add[0].parameters)' current.json > next.json
curl -s --compressed -X PUT -H "Authorization: Bearer $TOKEN" -H "If-Match: $ETAG" \
  -H "Content-Type: application/json; UTF-8" --data @next.json "$URL"
```

(The `--compressed` matters: without `Accept-Encoding: gzip` the `GET` answered with no ETag.) To see a realtime
update, change `welcome_message` the same way, or in the console, while the app runs.

## Running it on Linux

You need Flutter with the Linux desktop toolchain (`clang`, `cmake`, `ninja`, `pkg-config`, GTK 3 headers; see
`flutter doctor`). From this folder:

```sh
flutter pub get
flutter run -d linux --dart-define-from-file=$HOME/firebase-options.json
flutter build linux --release --dart-define-from-file=$HOME/firebase-options.json
```

On a machine without a display, start a virtual one first: `Xvfb :61 -screen 0 1280x800x24 -nolisten tcp &` and
`export DISPLAY=:61`.

### Integration tests

`integration_test/app_test.dart` drives the real app on the desktop device against the project: it waits for the
first `fetchAndActivate`, checks that the fetch succeeded, that every parameter came from the server
(`ValueSource.valueRemote`), reads `ab_group` and then checks the string, bool, number and JSON values of that side
against the table above, and checks that the page shows them. A second test taps **Fetch again** and checks that
`lastFetchTime` moved.

```sh
flutter test integration_test/app_test.dart -d linux --dart-define-from-file=$HOME/firebase-options.json
```

`integration_test/realtime_test.dart` waits up to three minutes for an `onConfigUpdated` event that names
`WAIT_FOR_KEY` (default `welcome_message`); change that parameter on the server after the line `listening; ...`.
Then the page's own listener activates the new template, and the test checks that the value changed.

```sh
flutter test integration_test/realtime_test.dart -d linux --dart-define-from-file=$HOME/firebase-options.json
```

## What was observed

**Run of 2026-11-30 on x86_64** (a GitHub-hosted Ubuntu 26.04 runner under Xvfb, Flutter 3.47.8), with the packages of
this repository at `27fe5e7b`, the code of `firebase_remote_config_dart_platform` 0.1.0, against the same real project:
`flutter build linux --release` succeeded; `app_test.dart` passed on six of six new installations, two on side A and
four on side B; `realtime_test.dart` received a change published while it ran. The integration tests are debug builds.

An earlier build of the same day, in more detail:

Run on 2026-11-30 in an **arm64 Linux container (Debian GNU/Linux 13 trixie, aarch64, kernel 6.12 linuxkit) in
Docker Desktop's VM on an Apple Silicon Mac**, not on a physical ARM board, under **Xvfb** 1280x800 with software
rendering and no window manager. **Flutter 3.47.8** (Dart 3.13.7). The packages of this repository at `main`
(`22d0483e`), taken through path overrides: `firebase_remote_config_dart_platform` 0.1.0,
`firebase_remote_config_dart` 0.1.0, `firebase_installations_dart` 0.1.0, `firebase_app_dart` 0.2.3 and
`_firebase_transport_dart` 0.1.0. From pub.dev: `firebase_remote_config` 7.1.0,
`firebase_remote_config_platform_interface` 3.1.0, `firebase_core` 5.2.0 and `firebase_core_platform_interface`
8.2.0. Against a **real Firebase project** (a test project of the maintainer, with the options of one of its web
apps), over TLS, with the template above added next to the one parameter the project already had.

- **Registration.** After `flutter pub get`, `.flutter-plugins-dependencies` lists
  `firebase_remote_config_dart_platform` (with `native_build: false`) as the Linux implementation, and the generated
  `dart_plugin_registrant.dart` calls `FirebaseRemoteConfigDart.registerWith()` under `Platform.isLinux`.
  `Firebase.initializeApp(options: ...)` worked with no native `firebase_core`: the adapter installed its Dart one.
- **Build.** `flutter build linux --release` succeeded with no change to the generated `linux/` folder (a 22 MB
  bundle: `libflutter_linux_gtk.so` and `libapp.so`).
- **Integration test.** `app_test.dart`: 2 of 2 passed, about 3 seconds after the build. This installation was on
  side B. Then six more runs, each with a new installation (a new `XDG_DATA_HOME`, so a new application support
  directory and a new installation record): all passed, two on side B and four on side A, so the percentile
  condition split new installations and both sides' values (string, bool, number, JSON) were checked.
- **Realtime.** `realtime_test.dart` passed: the template was changed with the REST API (`PUT`) after the
  `listening` line, and `onConfigUpdated` delivered `{welcome_message}` about 5 seconds later; the page's
  `activate()` made the new value active. A first attempt failed only because the template was published a few
  seconds after the test's three-minute wait had ended. In the release app, each change of `welcome_message`
  reached the page within 3 seconds of the `PUT` (the log lines in the screenshots).
- **Real input and screenshots.** **Fetch again** was clicked through the real X input path with `xdotool`, not
  through the test binding; the app has no text field, so nothing was typed. Screenshots in light and dark: after
  **Fetch again** ([light](screenshots/01-fetched-light.png), [dark](screenshots/01-fetched-dark.png)); after a
  realtime update ([light](screenshots/02-realtime-light.png), [dark](screenshots/02-realtime-dark.png)).
- **Dark mode.** The app follows the system colour scheme. As in `flutterfire_on_linux`, Flutter's Linux embedder
  took it from the XDG desktop portal (`xdg-desktop-portal` and `xdg-desktop-portal-gtk` on a session bus, and
  `gsettings set org.gnome.desktop.interface color-scheme prefer-dark`).

### Limits

Remote Config has no emulator, so this ran against a real project: the results depend on that project's template
and on Google's servers at the time. The A/B split is a percentile condition in the template, not a Firebase A/B
Testing experiment, and no analytics connector was passed, so no experiment hand-off was tried. Not tried here:
custom signals, a fetch throttled by the server, an API key with application restrictions, App Check, a real
desktop session with a GPU and a window manager, other distributions, a physical ARM board, profile builds,
and packaging (snap, Flatpak, AppImage).

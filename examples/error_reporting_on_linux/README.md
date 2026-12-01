# error_reporting_on_linux

A Flutter desktop app for Linux and Windows that reports its Dart errors to Google Cloud Error Reporting with
[`firebase_error_reporting_dart`](../../firebase_error_reporting/firebase_error_reporting_dart/). Crashlytics has
no Linux or Windows support, and this is the replacement for the Dart side of it. The directory keeps its first
name; the same code runs on both. The reports go
straight to Google, with the API key of the app's Firebase options.

What it shows:

- **The two Flutter hooks** (`lib/reporting.dart`):
  - `FlutterError.onError` for errors of the framework (a build, a layout, a gesture callback);
  - `PlatformDispatcher.instance.onError` for errors nobody handles (a future nobody awaits).
- **A queue on disk.** The queue is kept in the app's support directory (`path_provider`), so reports that could
  not be sent go at the next start.
- **Buttons that cause each kind of error:**
  - one in a button handler;
  - a future nobody awaits;
  - a handled error recorded with a reason;
  - a fatal error, which is sent at once and marked `[fatal]`.
- **Controls:**
  - **Send now**;
  - a **Report errors** switch, which stops recording, drops the queue and is saved.
- **The page shows** how many reports are waiting and what the reporter said, its diagnostics. Diagnostics never
  include a credential.
- **On close**, before the window closes, the reporter sends what is queued for up to 10 seconds. The rest stays
  on disk.

The hooks do not mark these errors `fatal` (Crashlytics' guide does): the app keeps running after them, and
`fatal` is for an error that ends the program.

## Run it

Install the desktop toolchain of Flutter (`flutter doctor`): on Linux clang, CMake, Ninja, pkg-config and the GTK 3
headers; on Windows Visual Studio (or its Build Tools) with the "Desktop development with C++" workload.

**1. The project.** Enable the Error Reporting API, and add it to the allowed APIs of the API key of your Firebase
app (Google Cloud console, **APIs & Services**, **Credentials**, the key, **API restrictions**).

**2. The app**, with the options of that Firebase app:

```sh
cd examples/error_reporting_on_linux
flutter run -d linux \
  --dart-define=FIREBASE_API_KEY=<key> \
  --dart-define=FIREBASE_APP_ID=<app id> \
  --dart-define=FIREBASE_PROJECT_ID=<project id>      # on Windows: flutter run -d windows
```

Press the buttons, then **Send now**, and open Error Reporting in the Google Cloud console of the project. Filter by
the service `error-reporting-on-linux` and the version `1.0.0`. The V8-format traces are shown as frames, grouped
and titled by the app's own code.

| `--dart-define` | Meaning | Default |
| --- | --- | --- |
| `FIREBASE_API_KEY`, `FIREBASE_APP_ID`, `FIREBASE_PROJECT_ID` | the options of the Firebase app | placeholders: the API refuses the reports |
| `APP_VERSION` | the `serviceContext.version`: the release, not a build number | `1.0.0` |

What the key in the app means: see
[the transports](../../firebase_error_reporting/firebase_error_reporting_dart/README.md#which-transport).

## Tests

```sh
flutter test                                  # the widget tests: a MockClient answers as Google
flutter test integration_test -d linux        # the app on Linux, against a MockClient
flutter test integration_test -d windows      # the same on Windows
```

Neither sends anything to Google.

- **Widget tests** (`test/app_test.dart`):
  - a handled error goes to the API with its reason, in the V8 format, starting at the app's own frame;
  - a fatal error is sent at once, marked `[fatal]`;
  - the two hooks report an error in a button and a future nobody awaits;
  - with reporting off, nothing is recorded or sent.
- **Integration test** (`integration_test/app_test.dart`): the app with a file store, against a MockClient.
  Two reports, a handled error and an error in a button, are written to the queue file and then sent on
  **Send now**.

## Status

The Linux and Windows runs below were made when the app sent its reports through a relay; only the transport and
the stand-in of the integration test changed since.

- **Checked in Debian 13 containers on Linux arm64 and x86_64**, with Flutter 3.44.9 and a virtual display (`Xvfb`):
  - `flutter analyze` reports no issues;
  - the 4 widget tests pass;
  - `flutter build linux --debug` succeeds;
  - `integration_test/app_test.dart` passes against a stand-in relay.
- **Checked on Windows 11** (a virtual machine, Flutter 3.47.8, Visual Studio Build Tools 2022, from an SSH
  session):
  - `flutter analyze` reports no issues;
  - the 4 widget tests pass;
  - `flutter build windows --debug` succeeds;
  - `integration_test/app_test.dart` passes against a stand-in relay.
- **On macOS** (Flutter 3.47.8, with the current transport): `flutter analyze` and the widget tests pass.
- **Not run:**
  - a release build;
  - a real display (Linux used a virtual one, and Windows ran from an SSH session);
  - this app against Error Reporting. `directWithApiKey` with the key of a Firebase app was tried by hand against
    the real API (2026-12-01).

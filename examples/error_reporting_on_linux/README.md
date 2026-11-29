# error_reporting_on_linux

A Flutter desktop app for Linux and Windows that reports its Dart errors to Google Cloud Error Reporting with
[`firebase_error_reporting_dart`](../../firebase_error_reporting/firebase_error_reporting_dart/). Crashlytics has
no Linux or Windows support, and this is the replacement for the Dart side of it. The directory keeps its first
name; the same code runs on both. The reports go through
[`error_reporting_relay`](../error_reporting_relay/), so the app holds no credential of the project.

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

**1. A relay on this machine**, for development: it forwards to the Error Reporting API of your project with your
Application Default Credentials. Enable the Error Reporting API in the project, and use an account with the role
Error Reporting Writer:

```sh
gcloud auth application-default login      # once
cd examples/error_reporting_relay
PROJECT_ID=my-project SERVICES=error-reporting-on-linux HOST=127.0.0.1 REQUIRE_APP_CHECK=false \
  dart run bin/relay.dart
```

`REQUIRE_APP_CHECK=false` is accepted only on a loopback host.

**2. The app**, in another terminal:

```sh
cd examples/error_reporting_on_linux
flutter run -d linux      # or: flutter run -d windows
```

Press the buttons, then **Send now**, and open Error Reporting in the Google Cloud console of the project. Filter by
the service `error-reporting-on-linux` and the version `1.0.0`. The V8-format traces are shown as frames, grouped
and titled by the app's own code.

| `--dart-define` | Meaning | Default |
| --- | --- | --- |
| `RELAY_URL` | where reports go: `https`, or `http` to a loopback host | `http://127.0.0.1:8080/errors` |
| `APP_VERSION` | the `serviceContext.version`: the release, not a build number | `1.0.0` |
| `FIREBASE_APP_ID`, `FIREBASE_PROJECT_ID`, `FIREBASE_API_KEY` | the options of the Firebase app | placeholders; the relay does not need them |

## In production

A relay that anyone can reach must require App Check (the default of `relay_guard`). App Check has no
attestation for Linux. Give the app the custom provider of
[`firebase_app_check_dart`](../../firebase_app_check/firebase_app_check_dart/), whose function asks your own server
for a token, as the [App Check guide](../../docs/guides/app_check.md) shows. `FirebaseAppCheck(app, provider:
CustomAppCheckProvider(getToken: ...))` installs itself on the app, and the reporter reads the token at each
request, so the order does not matter.

When a user is signed in, the reporter also sends the user's ID token, and the relay sets `context.user` from it.
Deploy the relay as its README says: Cloud Run, a service account of its own with Error Reporting Writer, and
`SERVICES=error-reporting-on-linux`. Then build the app with `--dart-define=RELAY_URL=https://<your relay>/errors`.

## Tests

```sh
flutter test                                  # the widget tests: a MockClient answers as the relay
flutter test integration_test -d linux        # the app on Linux, against a stand-in relay on 127.0.0.1
flutter test integration_test -d windows      # the same on Windows
```

Neither sends anything to Google.

- **Widget tests** (`test/app_test.dart`):
  - a handled error reaches the relay with its reason, in the V8 format, starting at the app's own frame;
  - a fatal error is sent at once, marked `[fatal]`;
  - the two hooks report an error in a button and a future nobody awaits;
  - with reporting off, nothing is recorded or sent.
- **Integration test** (`integration_test/app_test.dart`): the app with a file store, against a local HTTP
  server. Two reports, a handled error and an error in a button, are written to the queue file and then reach
  the server on **Send now**.

## Status

- **Checked in Debian 13 containers on Linux arm64 and x86_64**, with Flutter 3.44.9 and a virtual display (`Xvfb`):
  - `flutter analyze` reports no issues;
  - the 4 widget tests pass;
  - `flutter build linux --debug` succeeds;
  - `integration_test/app_test.dart` passes against the stand-in relay.
- **Checked on Windows 11** (a virtual machine, Flutter 3.47.8, Visual Studio Build Tools 2022, from an SSH
  session):
  - `flutter analyze` reports no issues;
  - the 4 widget tests pass;
  - `flutter build windows --debug` succeeds;
  - `integration_test/app_test.dart` passes against the stand-in relay.
- **On macOS** (Flutter 3.44.9): `flutter analyze` and the widget tests pass.
- **Not run:**
  - a release build;
  - a real display (Linux used a virtual one, and Windows ran from an SSH session);
  - the app against a real relay and Error Reporting. The client's reports through the relay were checked against
    the real API by the production kit (docs/error_reporting_spec.md, section 11.1).

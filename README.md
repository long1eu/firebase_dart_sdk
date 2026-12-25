# Firebase Dart SDK: pure-Dart Firebase clients

[![CI](../../actions/workflows/ci.yml/badge.svg)](../../actions/workflows/ci.yml)
[![Nightly](../../actions/workflows/nightly.yml/badge.svg)](../../actions/workflows/nightly.yml)

Unofficial Firebase clients written only in Dart, with no native SDK and no Flutter plugin underneath. They run on
the Dart VM (servers, command-line tools, background isolates), in Flutter on every platform, and in the browser.
Their first job is Flutter desktop on **Linux**, where FlutterFire has no native SDK to wrap: a Linux app keeps the
official FlutterFire API (`firebase_auth`, `cloud_firestore`, `firebase_database`, `firebase_storage`,
`firebase_remote_config`, `firebase_analytics`) and adds one adapter package per product (`*_dart_platform`) that
registers itself on Linux. Where FlutterFire works, use it; these packages sit beside it, and on other platforms
the adapters can share FlutterFire's `FirebaseAuth` user. Not affiliated with or endorsed by Google or Firebase.
One maintainer; most of the recent code was written with Claude Code and reviewed and tested by the maintainer.

## Setup

One short guide per kind of app: [a Flutter app that keeps the FlutterFire API](docs/guides/setup_flutterfire_apps.md),
[a Flutter app on the pure-Dart clients](docs/guides/setup_flutter_dart.md) and
[a Dart server or command-line tool](docs/guides/setup_dart_server.md).

## Firebase on Linux desktop (Flutter)

What runs on Linux today. "Released" means on pub.dev (checked 2026-11-30); "main" means on this branch and not
yet released. Test depth is stated per row because it differs: a "fake" suite runs against a stand-in server, an
"emulator" suite against Google's Firebase emulator, "production" means a real project.

| Product | Linux Flutter adapter (keeps the official API) | Dart client | Status | Tested how |
|---|---|---|---|---|
| Auth | [`firebase_auth_dart_platform`](firebase_auth/firebase_auth_dart_platform/) [![pub](https://img.shields.io/pub/v/firebase_auth_dart_platform?label=)](https://pub.dev/packages/firebase_auth_dart_platform) | [`firebase_auth_providers_dart`](firebase_auth/firebase_auth_providers_dart/) [![pub](https://img.shields.io/pub/v/firebase_auth_providers_dart?label=)](https://pub.dev/packages/firebase_auth_providers_dart) | email, anonymous, custom token, email link, provider sign-in through the system browser, phone, MFA; no popup or redirect sign-in ([parity](docs/auth_parity.md)) | unit, Auth emulator, one real project (phone sign-in with a test number); the adapter has not run in a Linux desktop build |
| Cloud Firestore | [`cloud_firestore_dart_platform`](cloud_firestore/cloud_firestore_dart_platform/) [![pub](https://img.shields.io/pub/v/cloud_firestore_dart_platform?label=)](https://pub.dev/packages/cloud_firestore_dart_platform) | [`cloud_firestore_dart`](cloud_firestore/cloud_firestore_dart/) [![pub](https://img.shields.io/pub/v/cloud_firestore_dart?label=)](https://pub.dev/packages/cloud_firestore_dart), [`_sqlite`](cloud_firestore/cloud_firestore_dart_sqlite/) [![pub](https://img.shields.io/pub/v/cloud_firestore_dart_sqlite?label=)](https://pub.dev/packages/cloud_firestore_dart_sqlite) | listeners, queries, transactions, offline cache on disk ([parity](docs/parity.md)) | unit, emulator over three transports, a 15-check production kit run once (13 passed, 2 skipped), example app built and run on Debian 13 |
| Realtime Database | [`firebase_database_dart_platform`](firebase_database/firebase_database_dart_platform/) [![pub](https://img.shields.io/pub/v/firebase_database_dart_platform?label=)](https://pub.dev/packages/firebase_database_dart_platform) | [`firebase_database_dart`](firebase_database/firebase_database_dart/) [![pub](https://img.shields.io/pub/v/firebase_database_dart?label=)](https://pub.dev/packages/firebase_database_dart), [`_sqlite`](firebase_database/firebase_database_dart_sqlite/) [![pub](https://img.shields.io/pub/v/firebase_database_dart_sqlite?label=)](https://pub.dev/packages/firebase_database_dart_sqlite) | released ([parity](docs/database_parity.md)) | unit, emulator, FlutterFire's own `firebase_database` suite through the adapter, a 42-check production kit run once |
| Cloud Storage | [`firebase_storage_dart_platform`](firebase_storage/firebase_storage_dart_platform/) [![pub](https://img.shields.io/pub/v/firebase_storage_dart_platform?label=)](https://pub.dev/packages/firebase_storage_dart_platform) | [`firebase_storage_dart`](firebase_storage/firebase_storage_dart/) [![pub](https://img.shields.io/pub/v/firebase_storage_dart?label=)](https://pub.dev/packages/firebase_storage_dart) | upload with pause and resume, download, list, metadata ([parity](docs/storage_parity.md)) | unit, Storage emulator; the adapter has not run in a Linux desktop build |
| Remote Config | [`firebase_remote_config_dart_platform`](firebase_remote_config/firebase_remote_config_dart_platform/) [![pub](https://img.shields.io/pub/v/firebase_remote_config_dart_platform?label=)](https://pub.dev/packages/firebase_remote_config_dart_platform) | [`firebase_remote_config_dart`](firebase_remote_config/firebase_remote_config_dart/) [![pub](https://img.shields.io/pub/v/firebase_remote_config_dart?label=)](https://pub.dev/packages/firebase_remote_config_dart) and [`firebase_installations_dart`](firebase_installations/firebase_installations_dart/) [![pub](https://img.shields.io/pub/v/firebase_installations_dart?label=)](https://pub.dev/packages/firebase_installations_dart) | fetch, activate, custom signals, realtime updates ([parity](docs/remote_config_parity.md)) | unit against a fake server (Remote Config has no emulator); wire format measured against one test project; [example app](examples/flutterfire_remote_config_on_linux/) built and run on Linux arm64 (Debian 13 container) against a real project: fetch, typed values, a percentile split and a realtime update |
| Analytics | `firebase_analytics_dart_platform` (0.1.0) | [`firebase_analytics_dart`](firebase_analytics/firebase_analytics_dart/) (0.1.0) | events to a GA4 web stream: apps with gtag (experimental: no secret, an undocumented endpoint; the size limits in the [protocol notes](docs/analytics_protocol.md) were measured on the Measurement Protocol's validation server, not on gtag), servers over the Measurement Protocol ([parity](docs/analytics_parity.md)) | unit; one probe, see "What Linux cannot get" |
| Cloud Functions | [`cloud_functions_dart_platform`](cloud_functions/cloud_functions_dart_platform/), on pub.dev | [`cloud_functions_dart`](cloud_functions/cloud_functions_dart/), on pub.dev | callable functions by name or URL, streaming, the emulator ([parity](docs/functions_parity.md)) | unit against a fake server, Functions emulator; the adapter has not run in a Linux desktop build |
| Error reporting (not Crashlytics) | none needed | [`firebase_error_reporting_dart`](firebase_error_reporting/firebase_error_reporting_dart/) [![pub](https://img.shields.io/pub/v/firebase_error_reporting_dart?label=)](https://pub.dev/packages/firebase_error_reporting_dart) | Dart errors to Google Cloud Error Reporting ([guide](docs/guides/crash_reporting.md)) | unit, Chrome, example app built and run on Debian 13 (x86_64, arm64) |
| A/B Testing | none | through Remote Config (below) | experiments handed to the analytics client on activate | unit |

**Error reporting is not Crashlytics.** Crashlytics has no Linux or Windows support, and this repository does not
have a Crashlytics client and will not have one ([why](docs/crashlytics_feasibility.md): a private protocol, a key
that belongs to Google's SDK, and a service that accepts only Android and Apple apps). The error reporter sends
Dart errors (the two Flutter hooks, handled errors, other isolates) to Cloud Error Reporting, where they are grouped
with counts and notifications, 30 days kept. It has no native crashes, no ANRs, no symbolication, shows in the Google
Cloud console and not the Firebase console, and its reports go straight to Google with the API key of
the app's Firebase options.

**A/B Testing** has no client of its own: experiments live in the Remote Config template. Conditions and variant
assignment are evaluated by Google's server from what the fetch request carries (installation id, app id, language
and custom signals; the body is listed in the [parity table](docs/remote_config_parity.md)). The client keeps the
experiment descriptions and, on activate, hands them to the analytics client as user properties, as the JS SDK does
([README](firebase_remote_config/firebase_remote_config_dart/README.md#ab-testing)). No test here pins a condition type,
because there is no emulator; whether an experiment's results appear in the console depends on the Analytics delivery
described below and has not been checked end to end.

### How a Linux Flutter app uses it

The app code stays on the official API. Each product adds one dependency, which Flutter registers before `main()`
on Linux, with nothing to import:

```yaml
dependencies:
  firebase_core: ^5.1.0
  cloud_firestore: ^7.1.0
  cloud_firestore_dart_platform: ^0.3.0   # registers itself on Linux
  firebase_auth: ^7.1.0
  firebase_auth_dart_platform: ^0.6.1
```

`firebase_core` has no Linux implementation either; the adapters install a small pure-Dart one when none is present.
Complete apps, each written only against the official API (a few lines of `pubspec.yaml` are the only sign of this
SDK): [`flutterfire_on_linux`](examples/flutterfire_on_linux/) (Firestore, with an offline switch and a disk cache),
[`flutterfire_database_on_linux`](examples/flutterfire_database_on_linux/),
[`flutterfire_storage_on_linux`](examples/flutterfire_storage_on_linux/),
[`flutterfire_remote_config_on_linux`](examples/flutterfire_remote_config_on_linux/) (Remote Config, run against a real project),
[`flutterfire_analytics_on_linux`](examples/flutterfire_analytics_on_linux/) (Analytics over the gtag transport; it also calls the adapter's `configure()`),
[`flutterfire_ab_testing_on_linux`](examples/flutterfire_ab_testing_on_linux/) (a Remote Config A/B Testing experiment, both adapters; run against the live experiment, reached GA4 Realtime; A/B results pending) and
[`error_reporting_on_linux`](examples/error_reporting_on_linux/) (also builds on Windows). The [guide](docs/guides/flutterfire_platform.md)
has the details.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="examples/flutterfire_on_linux/screenshots/02-offline-pending-dark.png">
    <img src="examples/flutterfire_on_linux/screenshots/02-offline-pending-light.png" width="640"
         alt="The Firestore example app on Linux with the network switched off: a status line reading 6 docs and hasPendingWrites true, and six items, the last three marked as pending writes">
  </picture>
</p>

### What is specific to Linux

- **Secure token storage.** [`firebase_auth_secure_storage_dart`](firebase_auth/firebase_auth_secure_storage_dart/)
  keeps the signed-in session in the Secret Service (libsecret, called through `dart:ffi`; GNOME Keyring tested,
  KDE Wallet and KeePassXC not tried); it does not fall back to a file. A CI job runs it
  against a real gnome-keyring on a D-Bus session bus. The Flutter adapter for Auth uses
  [`firebase_auth_secure_storage_flutter`](firebase_auth/firebase_auth_secure_storage_flutter/), which goes through
  `flutter_secure_storage`'s libsecret; that path has not run in CI against a Secret Service.
- **Sign-in through the system browser.** Provider sign-in (`signInWithProvider`) runs OAuth with PKCE on a loopback
  address and the system browser ([`secure_flow`](secure_flow/secure_flow/)); over SSH or without a display it prints the URL.
  It replaces the popup and redirect flows, which do not exist on desktop.
- **Offline cache on disk.** SQLite caches for Firestore and the Realtime Database; pending writes survive a restart
  (the example above shows it with the network off).

### What Linux still cannot get, and why

- **Crashlytics**: see above; Google's service accepts only Android and Apple apps through a private protocol.
- **Analytics as the mobile SDK has it.** The client sends events to a GA4 *web* data stream.
  There are no automatic events (`first_open`, `session_start`, screen tracking), no install attribution and no
  device data, because the Measurement Protocol cannot carry them; app data streams need an app instance id that only the native
  SDKs produce. Google's documentation says a web event is valid only with a `client_id` that gtag.js has used. A probe
  on 2026-11-28 showed events with a client-made id in DebugView and Realtime, and on 2026-12-01 gtag events, with
  `first_visit` and `session_start`, were seen in Realtime; the Measurement Protocol events also reached the standard reports
  on 2026-12-06 ([protocol notes](docs/analytics_protocol.md)).
- **Whatever Google's service accepts only from the platforms it lists**, as with Crashlytics and Analytics app
  streams; and the products this repository does not port, such as Messaging.
- **Remote Config personalization events**, which only the Android and iOS SDKs send.
- **App Check attestation** (no reCAPTCHA or native provider); the debug and custom providers exist
  ([`firebase_app_check_dart`](firebase_app_check/firebase_app_check_dart/)).

## All packages

| Package | pub.dev | Platforms | How complete, and tested how |
|---|---|---|---|
| [`firebase_app_dart`](firebase_core/firebase_app_dart/) | [![pub](https://img.shields.io/pub/v/firebase_app_dart?label=)](https://pub.dev/packages/firebase_app_dart) | every platform | `FirebaseApp` and the token-provider seam; unit, Chrome |
| [`firebase_app_identity`](firebase_core/firebase_app_identity/) | [![pub](https://img.shields.io/pub/v/firebase_app_identity?label=)](https://pub.dev/packages/firebase_app_identity) | Flutter (Android, iOS, macOS) | reads the running app's package and signing SHA-1, or bundle ID, for an API key limited to the app; unit, tried on an Android emulator |
| [`firebase_flutter_dart`](firebase_core/firebase_flutter_dart/) | [![pub](https://img.shields.io/pub/v/firebase_flutter_dart?label=)](https://pub.dev/packages/firebase_flutter_dart) | Flutter (Android, iOS, macOS, Linux, Windows) | one-call setup of the pure-Dart clients: app identity, Auth on the secure store (probed first; memory when unavailable), SQLite caches for Firestore and the Database, the app lifecycle; analyzed, unit tests of the lifecycle part |
| [`firebase_desktop_dart`](firebase_core/firebase_desktop_dart/) | [![pub](https://img.shields.io/pub/v/firebase_desktop_dart?label=)](https://pub.dev/packages/firebase_desktop_dart) | Flutter (Linux, Windows, macOS; does nothing elsewhere) | one dependency and one call, `useFirebaseDart()`, that select the `*_dart_platform` adapters for a FlutterFire app on the desktop; unit |
| [`secure_flow`](secure_flow/secure_flow/) | [![pub](https://img.shields.io/pub/v/secure_flow?label=)](https://pub.dev/packages/secure_flow) | VM, Chrome | OAuth, reCAPTCHA, typed-code flows through a loopback server; unit, Chrome |
| [`secure_flow_store`](secure_flow/secure_flow_store/) | [![pub](https://img.shields.io/pub/v/secure_flow_store?label=)](https://pub.dev/packages/secure_flow_store) | VM (macOS, Linux, Windows) | the system's secret store (Keychain, libsecret, DPAPI) through `dart:ffi`, with an availability probe; unit, real stores in CI |
| [`cloud_firestore_dart`](cloud_firestore/cloud_firestore_dart/) | [![pub](https://img.shields.io/pub/v/cloud_firestore_dart?label=)](https://pub.dev/packages/cloud_firestore_dart) | every platform | [parity](docs/parity.md); unit, emulator (gRPC and web transports), Enterprise emulator, Chrome |
| [`cloud_firestore_dart_flutterfire`](cloud_firestore/cloud_firestore_dart_flutterfire/) | [![pub](https://img.shields.io/pub/v/cloud_firestore_dart_flutterfire?label=)](https://pub.dev/packages/cloud_firestore_dart_flutterfire) | Flutter, shares FlutterFire's `FirebaseAuth` user | for apps where `cloud_firestore` has a native plugin; unit |
| [`firebase_storage_dart`](firebase_storage/firebase_storage_dart/) | [![pub](https://img.shields.io/pub/v/firebase_storage_dart?label=)](https://pub.dev/packages/firebase_storage_dart) | every platform | [parity](docs/storage_parity.md); unit, Storage emulator |
| [`firebase_database_dart`](firebase_database/firebase_database_dart/) | [![pub](https://img.shields.io/pub/v/firebase_database_dart?label=)](https://pub.dev/packages/firebase_database_dart) | VM, Chrome | [parity](docs/database_parity.md); unit, emulator, Chrome |
| [`google_sign_in_dartio`](google_sign_in/google_sign_in_dartio/) | [![pub](https://img.shields.io/pub/v/google_sign_in_dartio?label=)](https://pub.dev/packages/google_sign_in_dartio) | Flutter desktop | the `google_sign_in` API through the browser and a loopback redirect |
| [`cloud_functions_dart`](cloud_functions/cloud_functions_dart/) | on pub.dev | VM, Chrome | callable functions, streaming included ([parity](docs/functions_parity.md)); unit, Functions emulator, Chrome |
| [`firebase_app_check_dart`](firebase_app_check/firebase_app_check_dart/) | [![pub](https://img.shields.io/pub/v/firebase_app_check_dart?label=)](https://pub.dev/packages/firebase_app_check_dart) | VM, Chrome | debug and custom providers ([parity](docs/app_check_parity.md)); unit, Chrome |
| [`firebase_ai_dart`](firebase_ai/firebase_ai_dart/) | [![pub](https://img.shields.io/pub/v/firebase_ai_dart?label=)](https://pub.dev/packages/firebase_ai_dart) | VM, Chrome | Gemini through Firebase AI Logic ([parity](docs/ai_logic_parity.md)); unit, Chrome |
| [`firebase_data_connect_dart`](firebase_data_connect/firebase_data_connect_dart/) | [pub.dev](https://pub.dev/packages/firebase_data_connect_dart) | VM (gRPC), Chrome (REST) | queries and mutations ([parity](docs/data_connect_parity.md)); Data Connect emulator, production once with a kit |
| [`firebase_data_connect_dart_sqlite`](firebase_data_connect/firebase_data_connect_dart_sqlite/) | [pub.dev](https://pub.dev/packages/firebase_data_connect_dart_sqlite) | VM | the query cache of `firebase_data_connect_dart` in SQLite files, one per user, deleted at sign-out; unit (real SQLite files, two processes), Data Connect emulator; macOS only so far |
| [`firebase_data_connect`](firebase_data_connect/firebase_data_connect/) (override) | from git only (`dependency_overrides`) | Flutter | generated Data Connect code compiles unchanged and runs on `firebase_data_connect_dart`, with the FlutterFire `FirebaseApp`; unit, generated code against a fake gRPC service |

pub.dev scores (checked 2026-11-30): 160 of 160 for every package on pub.dev except `cloud_firestore_dart` (140),
`google_sign_in_dartio` (150) and the internal `_firebase_transport_dart` (150). The Linux rows above list the other published packages.

## How it is built and verified

- **Port, not a guess.** Firestore is a port of the open-source Firebase Android SDK, triaged commit by commit against
  upstream ([`docs/upstream_sync/`](docs/upstream_sync/)); the other clients follow the JS, Android and iOS SDKs, each
  with a parity document that compares method by method ([index](docs/guides/features.md)). Deliberate deviations are
  written down with the test that pins each ([`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) and the
  `docs/<product>_decisions.md` files).
- **CI** ([`ci.yml`](.github/workflows/ci.yml): about 40 jobs, plus [`nightly.yml`](.github/workflows/nightly.yml)): unit
  suites on Dart 3.8.0 (the lowest supported SDK) and on stable; the Firestore emulator suites over gRPC, WebChannel
  and WebChannel with long polling, and the Enterprise emulator; the Storage, Database, Functions and Data Connect
  emulators; Chrome jobs for dart2js and dart2wasm; a public-API scan of every package; real-store jobs for the
  secret stores (libsecret on Linux, DPAPI on Windows, the Keychain on macOS, which is allowed to fail); Flutter
  builds. Nightly adds scale soaks and long property-test runs. The job table is in [`tool/README.md`](tool/README.md).
- **Tests.** Over 1200 `*_test.dart` files across the packages. Test counts per suite, with the date they were taken, are
  in [docs/how_we_test.md](docs/how_we_test.md). Against production only the verification kits ran, once each
  (Firestore, Realtime Database), against one database and one test project.
- **Review.** A change to network, storage, concurrency or security code is reviewed by a reviewer who did not write
  it and is not told what to conclude ([`docs/contributing_a_product.md`](docs/contributing_a_product.md), step 8);
  fixes from such a review are reviewed again (`secure_flow` 0.4.1 is the fixes from reviews of 0.4.0). Two reviews of the database connection and SQLite packages
  found 4 high and 13 medium defects in code whose suites were green.
- **Security hardening done in this repository**, all in the CHANGELOGs:
  - loopback OAuth with PKCE, per-run state, a one-time launch address instead of the flow URL on a command line,
    and, on Linux and macOS, a loopback server that accepts connections of its own account only (`secure_flow` 0.4.0
    and 0.4.1, released);
  - token providers that fail closed once their app is deleted: no token, and no new write of the session afterwards
    (`firebase_auth_providers_dart` 0.4.3);
  - transports that cap response size, refuse redirects and require deadlines (`_firebase_transport_dart`, internal,
    used by Remote Config and Installations);
  - constant-time comparison of state and nonce, stricter ID-token reading, and owner-only cache files on Linux and
    macOS (`secure_flow` 0.4.2);
  - an RS256 signer with blinding and a fault check for service-account keys, and a relay example whose token
    check accepts only `RS256`, `typ` `JWT` and a known `kid` ([`examples/cloud_functions`](examples/cloud_functions/)).

  Report a vulnerability through [SECURITY.md](SECURITY.md).

## Release process

`dart tool/release_plan/bin/release_plan.dart` lists, per package, the files changed since its version on pub.dev and
the next version its CHANGELOG suggests. A release round (`release_round.dart`) checks every prepared package against
`origin/main` and a green CI run, shows the order, asks once, and pushes the tags `<package>-v<version>` at one
commit, one at a time. `publish.yml` publishes only on such a tag, through pub.dev automated publishing (a
short-lived GitHub token, no stored secret), and refuses a tag whose package has nothing to release. Details:
[versions and releases](docs/support_policy.md#versions-and-breaking-changes) and [`tool/README.md`](tool/README.md).
Versions below 1.0 follow semver as pub applies it; breaking changes are listed in the CHANGELOGs.

## Known limits and what is next

- **One maintainer, no SLA.** First answer to a security report within 48 hours, to an issue within 5 working days
  ([support policy](docs/support_policy.md)).
- **Mostly emulators.** Against production, only the Firestore and Realtime Database kits ran, once each, and the
  Remote Config example app (Remote Config has no emulator). The Linux runs on record were in Debian 13 and Linux
  arm64 containers and on an x86_64 Ubuntu runner, under a virtual display, none on a physical desktop; the Auth and Storage adapters have not yet
  run in a Linux desktop build.
- **Windows** ran on one VM, not in CI. **Android and iOS** were never run (use FlutterFire there). **Browsers:**
  Chrome only.
- **Data Connect cache:** a production run found a fault in the sharing of rows between cached results. It was fixed before its release in 0.3.0, and the fix has been checked on the emulator only.
- **Next**, from the open work: the first Windows and macOS runs of the Remote Config adapter, running each Linux adapter in a desktop build, and the
  Realtime Database large-snapshot benchmark report. Gaps are listed per product in the parity documents and in
  [docs/guides/features.md](docs/guides/features.md).

## Start with Firestore on the Dart VM

Create the app against the emulator (`firebase emulators:start --only firestore --project demo-my-app`):

```shell
dart pub add cloud_firestore_dart firebase_app_dart
```

```dart
import 'package:cloud_firestore_dart/cloud_firestore_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';

final FirebaseApp app = FirebaseApp.withOptions(
  const FirebaseOptions(apiKey: 'demo-key', appId: '1:1234567890:dart:demo', projectId: 'demo-my-app'),
);
final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(
  app: app,
  settings: Settings().withEmulator('127.0.0.1', 8080), // drop this line for a real project
);

await firestore.collection('users').doc('ada').set({'name': 'Ada', 'age': 36});
firestore
    .collection('users')
    .where('age', isGreaterThan: 30)
    .snapshots()
    .listen((snapshot) => print(snapshot.docs.length));
```

In a Flutter app that already uses `cloud_firestore`, add `cloud_firestore_dart_platform` instead: on Linux
it registers itself, elsewhere one call turns it on ([guide](docs/guides/flutterfire_platform.md)). Coming
from 0.1? The 0.2 API took FlutterFire's names: [what changed](docs/api_migration_0_2.md).

## Documentation

- [Guides](docs/guides/README.md), [migrating from FlutterFire](docs/guides/migrating_from_flutterfire.md),
  [examples](examples/README.md) (servers, command-line tools, Cloud Run, Flutter and web apps) and a
  [browser playground](examples/playground/).
- [Parity with upstream Firestore](docs/parity.md), [architecture](docs/ARCHITECTURE.md),
  [how we test](docs/how_we_test.md), [support policy](docs/support_policy.md),
  [why this library](docs/why_this_library.md) (a dated Firestore note).
- [Status details](docs/status_details.md): the long per-product status text, the Firestore feature list, how to run
  the test suites, regenerating protos and the upstream sync, which used to be in this file.
- [API keys limited to your app](docs/guides/api_keys.md): the values to set, and which clients send them.
- For AI coding agents: [for_ai_agents.md](docs/guides/for_ai_agents.md), [llms.txt](llms.txt),
  [Agent Skill](skills/README.md).
- [Contributing](CONTRIBUTING.md), [security policy](SECURITY.md).

## License

Apache License 2.0 ([`LICENSE`](LICENSE)). Each package has its own `LICENSE` and `NOTICE`; the legacy packages that
were not migrated keep their own licences in their folders.

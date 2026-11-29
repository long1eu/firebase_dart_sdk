# Firebase Dart SDK: Cloud Firestore for pure Dart

[![CI](../../actions/workflows/ci.yml/badge.svg)](../../actions/workflows/ci.yml)
[![Nightly](../../actions/workflows/nightly.yml/badge.svg)](../../actions/workflows/nightly.yml)

An unofficial Cloud Firestore client written only in Dart, with real-time listeners, queries, transactions and
an offline cache, for the places the official FlutterFire plugins do not reach. It is not affiliated with or
endorsed by Google or Firebase.

**Use it when**, most proven first ([the evidence](docs/why_this_library.md)):

1. **You build a Flutter app for Linux desktop.** FlutterFire has no Linux implementation and says it is not
   on its roadmap. Add `cloud_firestore_dart_platform` and keep the official `cloud_firestore` API. Caveat:
   one app was built and run on Debian 13 x86_64, a debug build against the emulator only. For sign-in on
   Linux add `firebase_auth_dart_platform` (0.2.0) and keep the official `firebase_auth` API.
2. **You write a Dart server, worker or CLI that needs listeners, an offline cache, or to act as a signed-in
   Firebase user under security rules.** The official Dart Admin SDK has no listeners and always bypasses
   rules. Caveat: it has draft PRs for listeners since 2026-11-09, so that part of the gap may close.
3. **You need a Firestore listener on a background isolate of a Flutter app.** FlutterFire does not support it
   and closed the request as not planned. Caveat: tested in isolates on the Dart VM, not in a Flutter app.
4. **You want to test Firestore code with `dart test` or `flutter test` against the emulator, running a real
   client instead of a fake.** Caveat: the test runs this engine, not the Android or iOS SDK your app ships.
5. **Your app stays offline for weeks or months and keeps writing** (field work, kiosks, embedded devices).
   Writes, reads by key and reopening stay constant up to 10 million pending writes on the SQLite cache, and two
   extensions the official SDKs do not have help: `mergeUnsentWrites` keeps a document edited many times as one
   pending write, and `pendingWriteCounts()` shows the queue drain ([measured](docs/guides/long_offline.md)).
   Caveat: measured on one desktop machine against the emulator, not on a phone or against production, and not
   compared with the official SDKs; the cache file grows by about 1 KB per pending document.
6. **Your web app has users on the Firebase JS SDK or FlutterFire web, and you want to move to this client
   and keep their offline cache, pending writes included.** The IndexedDB cache reads and writes the JS SDK's
   own database, `importJsSdkCache` moves a JS cache into the other caches, and tabs can share it (a preview).
   Caveat: Chrome and the emulator only; the format is checked against the real JS SDK in a CI job, but no JS
   SDK tab was run beside a tab of this client, and multi-tab is a preview since 0.3.2.
7. **You build a Flutter app for Linux desktop that needs the Realtime Database.** The official
   `firebase_database` plugin has no Linux implementation. Add `firebase_database_dart_platform` and keep the
   official API (on Windows it can replace the native plugin). Caveat: version 0.1.0 is a first release; on Linux
   x64 the Dart suites ran and a debug build of the example app ran under a virtual display (no real display, no release
   build; section 23 of [the decisions](docs/database_decisions.md)); on Windows one debug app did a write, a read
   and a transaction against the emulator; against production only the client's verification kit, once
   ([status](firebase_database/firebase_database_dart/README.md)).

**Do not use it when**

- FlutterFire already works for you on Android, iOS or the web: Google's SDKs come with support and years of
  production use. This client was checked against a real database only by a 15-check kit. On the web it was
  run in Chrome against the emulator only (Firefox passed the browser tests once; Safari and production untested).
- You need several browser tabs on one cache: only the IndexedDB cache has it (`multiTab: true`, a preview, not
  released yet), and never beside a JS SDK tab. The SQLite caches stay at one tab, and isolates on the Dart VM
  do not share listeners.
- You ship a Windows app and cannot test it yourself first: it was run on one Windows 11 VM against the
  emulator only (the Dart VM suites and two Flutter debug apps, no window drawn), not in CI, not in a
  release build and not against production.
- You need a provider's sign-in page inside a browser page (`signInWithPopup` and `signInWithRedirect` throw
  `unimplemented`; `signInWithProvider` opens the system browser on a loopback address instead), a phone or SMS
  second factor proven by a real SMS (phone sign-in was run against a real project with a test phone number
  only), Messaging or the other Firebase services this repository does not port, or admin jobs such as bulk
  writes and recursive deletes (use `firebase_admin_sdk`).
- You need the Realtime Database in production today: that client is at version 0.1.1, and against production only its
  verification kit ran, once, and the report of its large-snapshot benchmark is not written yet.
- You need a vendor to call: one person maintains it, with no SLA.

**Start** with the emulator (`firebase emulators:start --only firestore --project demo-my-app`):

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

| Package | pub.dev | Who needs it |
|---|---|---|
| [`cloud_firestore_dart`](cloud_firestore/cloud_firestore_dart/) | 0.3.2 | Any Dart program, server or Flutter app that calls Firestore through this client |
| [`firebase_app_dart`](firebase_core/firebase_app_dart/) | 0.2.3 | Every user of `cloud_firestore_dart`: the `FirebaseApp` and its options |
| [`firebase_auth_providers_dart`](firebase_auth/firebase_auth_providers_dart/) | 0.4.1 | Apps with signed-in users, and servers with a service account or Application Default Credentials |
| [`secure_flow`](secure_flow/secure_flow/) | 0.2.0 | Desktop apps and command line tools with a browser step (OAuth sign-in, reCAPTCHA, a typed code); used by `firebase_auth_providers_dart` |
| [`secure_flow_flutter`](secure_flow/secure_flow_flutter/) | 0.1.0-dev.1, not released | Flutter apps on iOS and macOS that sign in with Apple natively through `secure_flow`'s `OAuthFlow` |
| [`google_sign_in_dartio`](google_sign_in/google_sign_in_dartio/) | 0.3.0 | Flutter desktop apps that use the `google_sign_in` API: Google Sign-In in Dart, through the browser and a loopback redirect |
| [`secure_flow_flutter_facebook`](secure_flow/secure_flow_flutter_facebook/) | 0.1.0-dev.1, not released | Flutter apps on iOS and Android that sign in with Facebook through Meta's SDK and `secure_flow`'s `OAuthFlow` (Limited Login on iOS; the Android access token only on opt-in) |
| [`cloud_firestore_dart_sqlite`](cloud_firestore/cloud_firestore_dart_sqlite/) | 0.1.3 | Anyone who wants the offline cache on disk instead of in memory |
| [`cloud_firestore_dart_platform`](cloud_firestore/cloud_firestore_dart_platform/) | 0.1.2 | Flutter apps written against the official `cloud_firestore` API, on Linux or by choice elsewhere |
| [`cloud_firestore_dart_flutterfire`](cloud_firestore/cloud_firestore_dart_flutterfire/) | 0.1.3 | Flutter apps that sign in with `firebase_auth` and want `cloud_firestore_dart` to use that user |
| [`firebase_auth_dart_platform`](firebase_auth/firebase_auth_dart_platform/) | 0.2.0 | Flutter apps written against the official `firebase_auth` API, on Linux or by choice elsewhere; needs `firebase_auth_providers_dart` 0.3.2 |
| [`firebase_auth_secure_storage_dart`](firebase_auth/firebase_auth_secure_storage_dart/) | 0.1.0 | Command line tools and servers that keep the signed-in session in the system's secret store (macOS Keychain; Linux and Windows untested) instead of a file |
| [`firebase_storage_dart`](firebase_storage/firebase_storage_dart/) | 0.2.0 | Apps and servers that upload, download and list Cloud Storage for Firebase objects ([guide](docs/guides/storage.md), [parity](docs/storage_parity.md)) |
| [`firebase_admin_dart`](firebase_admin/firebase_admin_dart/) | 0.1.2, discontinued | Nobody new: for custom tokens, users, ID token and App Check checks use Google's [`firebase_admin_sdk`](https://pub.dev/packages/firebase_admin_sdk) ([Admin calls](docs/guides/admin.md)) |
| [`firebase_database_dart`](firebase_database/firebase_database_dart/) | 0.1.1 | Dart programs, servers and web apps that use the Realtime Database through this client ([guide](docs/guides/database.md), [parity](docs/database_parity.md)) |
| [`firebase_database_dart_sqlite`](firebase_database/firebase_database_dart_sqlite/) | 0.1.1 | Anyone who wants the Realtime Database cache on disk on the VM or in Flutter |
| [`firebase_database_dart_platform`](firebase_database/firebase_database_dart_platform/) | 0.1.0 | Flutter apps written against the official `firebase_database` API, on desktop |
| [`firebase_installations_dart`](firebase_installations/firebase_installations_dart/) | 0.1.0 | Dart programs, servers and web apps that need a Firebase installation id and auth token, or a store for them ([guide](docs/guides/remote_config.md), [parity](docs/installations_parity.md)) |
| [`firebase_remote_config_dart`](firebase_remote_config/firebase_remote_config_dart/) | 0.1.0 | Dart programs, servers and web apps that fetch Remote Config values and listen for realtime updates ([guide](docs/guides/remote_config.md), [parity](docs/remote_config_parity.md)) |
| [`firebase_remote_config_dart_platform`](firebase_remote_config/firebase_remote_config_dart_platform/) | 0.1.0 | Flutter apps written against the official `firebase_remote_config` API, on Linux or by choice elsewhere; realtime updates on desktop |
| [`firebase_analytics_dart`](firebase_analytics/firebase_analytics_dart/) | in development, not released | Dart programs, servers and desktop apps that send events to a GA4 web stream over the Measurement Protocol ([guide](docs/guides/analytics.md), [parity](docs/analytics_parity.md)) |
| [`firebase_analytics_dart_platform`](firebase_analytics/firebase_analytics_dart_platform/) | in development, not released | Flutter apps written against the official `firebase_analytics` API, on Windows and Linux |
| [`cloud_functions_dart`](cloud_functions/cloud_functions_dart/) | 0.1.0, not released | Dart programs, servers and web apps that call Firebase callable functions, streaming ones included ([guide](docs/guides/functions.md), [parity](docs/functions_parity.md)) |
| [`firebase_app_check_dart`](firebase_app_check/firebase_app_check_dart/) | in development, not released | Dart programs, servers and web apps that need App Check tokens for their Firebase requests, from a debug token or their own server ([guide](docs/guides/app_check.md), [parity](docs/app_check_parity.md)) |
| [`firebase_ai_dart`](firebase_ai/firebase_ai_dart/) | 0.1.0, not released | Dart programs, servers and web apps that call Gemini models through Firebase AI Logic: generate, stream, chat, function calling, structured output ([guide](docs/guides/ai_logic.md), [parity](docs/ai_logic_parity.md)) |
| [`firebase_data_connect_dart`](firebase_data_connect/firebase_data_connect_dart/) | 0.1.0, not released | Dart programs, servers and web apps that run the queries and mutations of a Data Connect connector, over gRPC on the VM and REST on the web ([guide](docs/guides/data_connect.md), [parity](docs/data_connect_parity.md)) |

## How it fits together

It is a port of the open-source [Firebase Android SDK](https://github.com/firebase/firebase-android-sdk),
including its offline cache, listeners with local-write snapshots, transactions and retry logic, on Dart 3
with `dart:io`, gRPC and SQLite; no Flutter plugin and no native SDK. Your program creates a `FirebaseApp`, an
optional token provider plugs into it, and `cloud_firestore_dart` talks to Firestore over gRPC on the Dart VM
and in Flutter, or over REST and WebChannel in the browser (supported in Chrome).

![Your Dart program, Flutter app or browser app uses three packages: firebase_auth_providers_dart sets the token provider of the FirebaseApp from firebase_app_dart, and cloud_firestore_dart is created from that app. cloud_firestore_dart reaches Cloud Firestore or the emulator over gRPC on the VM and in Flutter, and over REST and WebChannel in the browser.](https://raw.githubusercontent.com/long1eu/firebase_dart_sdk/main/docs/images/readme/overview.svg)

See the [guides](docs/guides/README.md) for more and `cloud_firestore/cloud_firestore_dart/example/main.dart`
for a runnable program.

## Start here

- [Parity with upstream Firestore](docs/parity.md): what matches the Android and JS SDKs, and
  what does not.
- [Migrating from FlutterFire](docs/guides/migrating_from_flutterfire.md) (`cloud_firestore`), and
  [what changed in 0.2](docs/api_migration_0_2.md).
- [Why this library](docs/why_this_library.md): where it is the better or the only choice, with the
  evidence, and when not to use it.
- [Example apps](examples/README.md): an HTTP server with a live change feed, a command-line
  import, export and watch tool, a Cloud Run job, a worker queue, a Flutter app and a browser app.
- [`examples/playground/`](examples/playground/): try the client in a browser with no backend and no
  Firebase project, and see its snapshot events and pending writes.
- [For AI coding agents](docs/guides/for_ai_agents.md), [llms.txt](llms.txt) and an
  [Agent Skill](skills/README.md).
- [API examples](cloud_firestore/cloud_firestore_dart/example/): short runnable programs, listed
  in [example/README.md](cloud_firestore/cloud_firestore_dart/example/README.md).
- [How we test](docs/how_we_test.md): the suites, how to run them, and bugs they caught.
- [Support policy](docs/support_policy.md): supported Dart SDKs and platforms, how upstream
  changes are tracked, versioning.

## What it does

- Documents, collections, collection groups, typed data converters (`withConverter`), queries
  with `!=`, `not-in`, OR / AND filters, `limitToLast`, cursors and aggregations (count, sum,
  average).
- Real-time listeners, offline persistence in SQLite (index-free queries, document overlays),
  write queue with pending-write snapshots, `waitForPendingWrites`, `snapshotsInSync()`,
  `terminate`, `clearPersistence`.
- Transactions (read-write and read-only) with retry and backoff, write batches, field transforms
  (server timestamp, increment, min/max, array union/remove).
- Data bundles and named queries, snapshots as JSON (in the format of the JS SDK), vector values
  with `findNearest`, App Check token plumbing, emulator support with a mock user token.
- Persistent cache indexes (`persistentCacheIndexManager`, `setIndexConfigurationFromJSON`), and a
  built-in detector of connectivity changes on the VM.
- For Enterprise edition databases: the BSON value types, and Pipelines as a preview library
  (executed by the server).
- Two clients on the same SQLite cache file (a hot restart, a background isolate) keep it
  consistent.
- Authentication through a token provider on the `FirebaseApp`; ready-made ones (Firebase Auth
  sign-in over REST, service accounts, Application Default Credentials) are in
  `firebase_auth_providers_dart`.
- Firestore Lite (`package:cloud_firestore_dart/lite.dart`): a client without
  cache and listeners where every call is one request.

Without a connection, the client answers from its cache and queues writes; what needs the backend
fails until it is reachable again:

![Works offline: get() and listeners from the cache, Source.cache and ListenSource.cache, set, update, delete and batches queued and sent later, pending writes kept across restarts with the SQLite cache, loadBundle and named queries. Needs the backend: transactions, count, sum and average, findNearest, Pipelines, get(Source.server) and Firestore Lite.](https://raw.githubusercontent.com/long1eu/firebase_dart_sdk/main/docs/images/readme/offline.svg)

## What it has that the official client SDKs do not

Besides the places it runs (above), these are in this client and not in the official ones. Each row of
[the parity page](docs/parity.md) marked *extra* has its test.

| Extra | What it is |
|---|---|
| `mergeUnsentWrites` | A document edited many times offline stays one pending write. Off by default; rules and functions then see fewer writes ([guide](docs/guides/long_offline.md)) |
| `getPendingWriteCount()`, `pendingWriteCounts()` | How many writes still wait for the backend ([guide](docs/guides/offline_persistence.md)) |
| A cache in your own storage | `keyValueCacheSettings(store: ...)` over any ordered key-value store ([guide](docs/guides/custom_cache_store.md)) |
| The JS SDK's cache | The IndexedDB cache reads and writes the JS SDK's database, and `importJsSdkCache` moves it, pending writes included, into the other caches. Chrome only ([guide](docs/guides/web.md)) |
| A busy or failing cache database | The client recovers instead of failing (`TransientDatabaseException`) ([guide](docs/guides/offline_persistence.md)) |
| Several clients on one SQLite file | Isolates, processes or a Flutter hot restart elect one primary and keep the file consistent; they do not share listeners ([guide](docs/guides/multiple_clients.md)) |
| Read-only transactions, `findNearest` on a query, pipelines in a read-only transaction | Not in the JS client SDK; FlutterFire was not checked ([parity](docs/parity.md)) |

## Guides

[docs/guides](docs/guides/README.md): getting started (VM, Flutter, web), queries and data,
transactions and the lifecycle, offline persistence and cache settings, several clients on one
cache, authentication and App Check, Pipelines (preview, Enterprise only), Firestore Lite,
platforms, the emulator and testing, configuring the `FirebaseApp`, features and limits, and
migrating from the `_vm` packages.

## Status

The original port stopped at the 2019 Android SDK and the repository was archived in 2021. Since
November 2026 it follows the Android SDK's behaviour up to late 2026, on Dart 3.8 or later, and
its public API follows FlutterFire and the JS SDK. It has 6869 passing unit tests (2026-11-20) and about 880
integration tests per transport (gRPC, WebChannel, WebChannel with long polling) against the
Firestore emulator ([how we test](docs/how_we_test.md)).

**Issues:** <https://github.com/long1eu/firebase_dart_sdk/issues>.

**Maintenance:** one maintainer, Razvan Lung, in his own time. The port was started in 2018, had its last
release in April 2020 and then stood still: keeping a hand port of the Android SDK in step with upstream was
too much work for one person. It was revived in November 2026 with Claude Code, which wrote most of the recent
code; he reviews and tests it. Response times are in the [support policy](docs/support_policy.md).

- **Tested mostly against the Firestore emulator.** Against production, only the production
  verification kit (`tool/verify_production`) was run, on a real Firestore database in Standard
  edition: 13 of its 15 checks passed in one run and 2 were skipped (one needs an Enterprise
  edition database, the other a Web API key with anonymous sign-in). An earlier run found one bug
  of this SDK, which is fixed (-0.0 read over the web transport lost its sign). Not verified
  against production: the Enterprise edition features (BSON value types, Pipelines; tested
  against the emulator in Enterprise edition only), Firebase Auth user sign-in, the integration
  suite as a whole and long-running load. Test against your own project before relying on it.
- Platforms: the Dart VM on macOS and Linux (CI on Ubuntu x64, a Debian arm64 container). In
  Flutter: an app with this client was built and run on macOS, and an app on the official
  `cloud_firestore` API with `cloud_firestore_dart_platform` on Debian 13 x86_64 (debug) and in
  an Ubuntu 24.04 arm64 container (release), both against the emulator only. On Windows 11 x64
  (one VM, against the emulator): the unit and standard integration suites on the Dart VM, and
  two Flutter debug apps (`flutter_notes`, and
  `flutterfire_on_windows` on the official `cloud_firestore` API), driven from an SSH session
  without a drawn window. Never run: Android or iOS (devices or emulators), embedded Linux or a
  physical ARM board, a Linux profile build, a Windows release build, Windows in CI.
- `cloud_firestore_dart` 0.0.1 on pub.dev (2020) is an early release of the same package. The
  packages replace the ones published as `cloud_firestore_vm` and `firebase_core_vm` (and the
  internal `_firebase_internal_vm` and `_firebase_database_collection_vm`, now folded in). See
  [docs/migrating_from_vm_packages.md](docs/migrating_from_vm_packages.md).
- Web is supported in Chrome. In a browser the client uses REST and WebChannel over `fetch`
  instead of gRPC, with a memory cache or an opt-in SQLite cache in IndexedDB. The browser tests
  pass in Chrome against the emulator (dart2wasm and dart2js), and the whole standard
  integration suite passes on the VM over the web transport. A Flutter web app with two signed-in
  users in one page ([`examples/flutter_web_two_users`](examples/flutter_web_two_users/)) is built
  with dart2js and dart2wasm in CI and was driven in headless Chrome against the emulators. No
  other browser was tried, and no browser was run against a production backend (the verification
  kit used the web transport against production from the VM).
- Not implemented: coordination between clients that share one SQLite cache (isolates and processes;
  deferred until after 0.1.0; the tabs of the web IndexedDB cache have a preview, `multiTab: true`), popup and
  redirect sign-in of Firebase Auth (the loopback `signInWithProvider` replaces them on desktop), and
  Pipelines beyond the preview (no real-time pipelines and no offline evaluation; a local
  evaluator exists but is internal and not used yet; search, window functions and explain
  options are only checked for their encoding, since the emulator rejects them).
  [docs/guides/features.md](docs/guides/features.md) lists the known gaps.

This repository ports Firestore and the Firebase Core pieces it needs, a Firebase Auth client in
`firebase_auth/firebase_auth_providers_dart`, and a few Firebase Auth admin calls in
`firebase_admin/firebase_admin_dart` (discontinued: use Google's `firebase_admin_sdk`). `firebase_auth/firebase_auth_dart_platform` runs the official `firebase_auth` API
on top of the Auth client. The Auth client covers email, anonymous, custom token, email link and provider sign-in (with
tokens the app holds, or through a loopback browser flow on desktop), phone sign-in, account management, linking, and
TOTP and SMS multi-factor; it has no popup or redirect sign-in. Phone sign-in and SMS second factors were run against
one real project with a test phone number, not with a real SMS. [docs/auth_parity.md](docs/auth_parity.md) compares it
with the JS SDK, method by method. `firebase_storage/firebase_storage_dart` is a Cloud Storage for Firebase client
([docs/storage_parity.md](docs/storage_parity.md)). `firebase_database/firebase_database_dart` is a Realtime Database
client for the Dart VM and the web, ported from the protocol of the JS SDK; `firebase_database_dart_sqlite` keeps its
cache on disk and `firebase_database_dart_platform` runs the official `firebase_database` API on top of it
([docs/database_parity.md](docs/database_parity.md)). The client and the SQLite package are at 0.1.1 on pub.dev, the
adapter at 0.1.0.
What has run: its test suites on macOS, Windows 11 and Linux (Dart VM and Chrome), 33 tests against the Database
emulator, FlutterFire's own `firebase_database` integration suite through the adapter, and one Flutter Windows debug app
against the emulator; against production, its verification kit (42 checks), once. What has not: a release build of a
desktop app, Safari and Firefox; the report of its large-snapshot benchmark is not written yet. See its
[README](firebase_database/firebase_database_dart/README.md), the [guide](docs/guides/database.md) and the
[decisions](docs/database_decisions.md).
`firebase_installations/firebase_installations_dart` is an Installations client (installation id, auth token, a key-value
store for them) and `firebase_remote_config/firebase_remote_config_dart` a Remote Config client with realtime updates for the
Dart VM and the web, built on it ([docs/remote_config_parity.md](docs/remote_config_parity.md),
[docs/installations_parity.md](docs/installations_parity.md), [guide](docs/guides/remote_config.md)); both are at 0.1.0 and
not yet on pub.dev.
`firebase_analytics/firebase_analytics_dart` is a Google Analytics client over the GA4 Measurement Protocol, for
Windows and Linux apps, command-line tools and servers, with `firebase_analytics_dart_platform` as the adapter for
the official `firebase_analytics` API. It sends to a web data stream through a relay you run ([`examples/analytics_relay`](examples/analytics_relay/))
or directly, has no automatic events or attribution, and is in development and not released
([guide](docs/guides/analytics.md), [parity](docs/analytics_parity.md)).
`firebase_ai_dart` calls Gemini models through Firebase AI Logic (0.1.0, not released): generate, stream, chat,
function calling and structured output, with App Check and Auth tokens, on the Dart VM and the web
([guide](docs/guides/ai_logic.md), [parity](docs/ai_logic_parity.md), [decisions](docs/ai_logic_decisions.md)).
`firebase_app_check/firebase_app_check_dart` is a Firebase App Check client with two providers, debug and custom,
that caches and refreshes the token and plugs into the `FirebaseApp` for the other clients; it has no reCAPTCHA or
native attestation provider, and is in development and not released ([guide](docs/guides/app_check.md),
[parity](docs/app_check_parity.md), [decisions](docs/app_check_decisions.md)).
`firebase_data_connect/firebase_data_connect_dart` is a Firebase Data Connect client: it runs the queries and mutations of a
connector with typed references and GraphQL errors that carry the partial data, over gRPC on the Dart VM and REST on the web,
with a compatibility library for the code `firebase dataconnect:sdk:generate` writes. It has no realtime push and no entity
cache, has not run against a production service, and is at 0.1.0, not released ([guide](docs/guides/data_connect.md),
[parity](docs/data_connect_parity.md), [decisions](docs/data_connect_decisions.md)). The other directories under `firebase_auth` are
older code from the original project and are not part of the migrated, tested set.
`cloud_functions/cloud_functions_dart` calls Firebase callable functions, streaming ones included, from the Dart VM and the web ([guide](docs/guides/functions.md), [parity](docs/functions_parity.md)); it is at 0.1.0, not released.

## Packages

The table at the top lists the packages. `cloud_firestore_dart` was formerly `cloud_firestore_vm` and
`firebase_app_dart` was `firebase_core_vm`. `firebase_admin_dart` is discontinued in favour of Google's
`firebase_admin_sdk`, which the examples use. Its 0.1.0 was checked with unit
tests and the Auth emulator; on 2026-11-18 its main path also passed against one real project, keyless
(Application Default Credentials of a person, custom tokens signed by IAM `signBlob`). Local signing with
a key file, `findUserByEmail`, `updateUser`, `deleteUsers` and tenants were not run against a real
project. The former internal packages are folded in:
`_firebase_database_collection_vm` into `cloud_firestore_dart` (`lib/src/database_collection`) and
`_firebase_internal_vm` into `firebase_app_dart` (`package:firebase_app_dart/internal.dart`, not public API).
`cloud_firestore_dart` depends on the hosted `firebase_app_dart`; inside this repository its
`pubspec_overrides.yaml` points it at the sibling directory.

## Running the tests

Unit tests (pub get, analyze `lib`, and tests for the three packages, only `test/unit` for
Firestore; then pub get and analyze for each example in `examples/`, whose tests need an
emulator):

    ./tool/test_all.sh

Integration tests need the Firestore emulator. Java and Node are required. Install the Firebase
CLI locally once:

    mkdir -p .emulator && cd .emulator && npm init -y && npm install firebase-tools && cd ..

Then:

    ./tool/start_emulator.sh              # emulator on 127.0.0.1:8080, project demo-test
    ./tool/test_integration.sh standard   # dart test test/integration against it
    ./tool/stop_emulator.sh

Tests that need the Enterprise edition of Firestore use a second emulator on port 8181. The
same command also runs the standard suite against it:

    ./tool/start_enterprise_emulator.sh
    ./tool/test_integration.sh enterprise # test/integration, then test/integration_enterprise
    ./tool/stop_enterprise_emulator.sh

`./tool/test_integration.sh both` runs the two when both emulators are up. To run tests by
hand, from `cloud_firestore/cloud_firestore_dart`:

    FIRESTORE_EMULATOR_HOST=127.0.0.1:8080 dart test test/integration
    FIRESTORE_ENTERPRISE_EMULATOR_HOST=127.0.0.1:8181 dart test test/integration_enterprise

The web transport and the browser tests use a private emulator on port 8090, which the scripts
start themselves:

    ./tool/test_integration.sh standard --transport=webchannel   # the suite on the VM, over REST and WebChannel
    ./tool/test_browser.sh both                                  # test/browser in Chrome, dart2wasm and dart2js

Two more checks:

    ./tool/check_size.sh                                         # Firestore Lite stays small and free of the sync engine
    FIRESTORE_EMULATOR_HOST=127.0.0.1:8080 ./tool/verify_production/run.sh --backend=emulator

The last one is the production verification kit run against the emulator. Against a real project
it only runs with your own credentials and `--yes` (see `tool/verify_production/README.md`); that
was done on a Standard edition database (the results are in that README).

See `tool/README.md` for details, [docs/how_we_test.md](docs/how_we_test.md) for an overview of
all the suites, and "Against a real Firebase project" in
[docs/guides/emulator_and_testing.md](docs/guides/emulator_and_testing.md) for the opt-in run of
the integration suite against a real project.

## Regenerating protos

    dart pub global activate protoc_plugin 25.1.0   # generates code for protobuf 6.x
    cloud_firestore/cloud_firestore_dart/tool/gen_protos.sh

If the installed `protoc` is unusable, set up the Python wrapper (instructions at the top of
`tool/protoc_wrap.sh`) and run:

    PROTOC="$PWD/tool/protoc_wrap.sh" cloud_firestore/cloud_firestore_dart/tool/gen_protos.sh

## Upstream sync

[`docs/upstream_sync/UPSTREAM_PLAN.md`](docs/upstream_sync/UPSTREAM_PLAN.md) lists the
upstream Android SDK commits since the sync point, triaged per commit (`analysis_0.md` to
`analysis_4.md`), and the order in which they are being ported. Rows the analysis did not read in
depth are marked unverified there. The top of that file has the current status. Behaviour is
ported in Dart, not copied verbatim.

## Architecture

[`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) maps the layers of the client to the upstream code,
describes the test suites and lists the deliberate deviations from upstream with the tests that
pin them.

## Contributing

Issues and pull requests are welcome; [`CONTRIBUTING.md`](CONTRIBUTING.md) says what helps most. Before opening a pull request, run `./tool/test_all.sh`
and, for changes that touch networking or the local store, the emulator integration tests. Do not
weaken or remove assertions to get a test passing; report flaky tests instead.

`lib` and `example` of the three packages are kept formatted with `dart format lib example`
(run it in the package directory; CI checks it with
`dart format --output=none --set-exit-if-changed lib example` on a pinned Dart SDK,
currently 3.8.0, the lowest supported one). Do not format
`test/readme/readme_snippets.dart`, which is generated from the README.

## License

The [`LICENSE`](LICENSE) file at the root is the Apache License 2.0, the licence of the eight published
packages. The older packages that were not migrated carry their own licence in their own folder.

`cloud_firestore_dart`, `firebase_app_dart`, `firebase_auth_providers_dart`, `cloud_firestore_dart_sqlite`,
`cloud_firestore_dart_flutterfire`, `cloud_firestore_dart_platform`, `firebase_auth_dart_platform` and `firebase_admin_dart` are licensed under
the Apache License 2.0, as upstream; see the `LICENSE` and `NOTICE` files of each package. The
`_vm` packages they replace were licensed under BSD-3-Clause. The packages of this repository
that were not migrated keep their own `LICENSE` files.

# Status details

The long form of what the [README](../README.md) summarises. These sections used to be the README itself; their facts
were last revised on the dates they carry, not on the date of this move. Where this page and a package's own README
or CHANGELOG disagree, the package wins.


## Where each Firestore use is the better choice, and when not

Most proven first; [the evidence](why_this_library.md).

   client instead of a fake.** Caveat: the test runs this engine, not the Android or iOS SDK your app ships.
5. **Your app stays offline for weeks or months and keeps writing** (field work, kiosks, embedded devices).
   Writes, reads by key and reopening stay constant up to 10 million pending writes on the SQLite cache, and two
   extensions the official SDKs do not have help: `mergeUnsentWrites` keeps a document edited many times as one
   pending write, and `pendingWriteCounts()` shows the queue drain ([measured](guides/long_offline.md)).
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
   build; section 23 of [the decisions](database_decisions.md)); on Windows one debug app did a write, a read
   and a transaction against the emulator; against production only the client's verification kit, once
   ([status](../firebase_database/firebase_database_dart/README.md)).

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

## What the Firestore client does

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
[the parity page](parity.md) marked *extra* has its test.

| Extra | What it is |
|---|---|
| `mergeUnsentWrites` | A document edited many times offline stays one pending write. Off by default; rules and functions then see fewer writes ([guide](guides/long_offline.md)) |
| `getPendingWriteCount()`, `pendingWriteCounts()` | How many writes still wait for the backend ([guide](guides/offline_persistence.md)) |
| A cache in your own storage | `keyValueCacheSettings(store: ...)` over any ordered key-value store ([guide](guides/custom_cache_store.md)) |
| The JS SDK's cache | The IndexedDB cache reads and writes the JS SDK's database, and `importJsSdkCache` moves it, pending writes included, into the other caches. Chrome only ([guide](guides/web.md)) |
| A busy or failing cache database | The client recovers instead of failing (`TransientDatabaseException`) ([guide](guides/offline_persistence.md)) |
| Several clients on one SQLite file | Isolates, processes or a Flutter hot restart elect one primary and keep the file consistent; they do not share listeners ([guide](guides/multiple_clients.md)) |
| Read-only transactions, `findNearest` on a query, pipelines in a read-only transaction | Not in the JS client SDK; FlutterFire was not checked ([parity](parity.md)) |

## Status as of the last revision of this page

The original port stopped at the 2019 Android SDK and the repository was archived in 2021. Since
November 2026 it follows the Android SDK's behaviour up to late 2026, on Dart 3.8 or later, and
its public API follows FlutterFire and the JS SDK. It has 6869 passing unit tests (2026-11-20) and about 880
integration tests per transport (gRPC, WebChannel, WebChannel with long polling) against the
Firestore emulator ([how we test](how_we_test.md)).

**Issues:** <https://github.com/long1eu/firebase_dart_sdk/issues>.

**Maintenance:** one maintainer, Razvan Lung, in his own time. The port was started in 2018, had its last
release in April 2020 and then stood still: keeping a hand port of the Android SDK in step with upstream was
too much work for one person. It was revived in November 2026 with Claude Code, which wrote most of the recent
code; he reviews and tests it. Response times are in the [support policy](support_policy.md).

- **Tested mostly against the Firestore emulator.** Against production, only the production
  verification kit (`tool/verify_production`) was run, on a real Firestore database in Standard
  edition: 13 of its 15 checks passed in one run and 2 were skipped (one needs an Enterprise
  edition database, the other a Web API key with anonymous sign-in). An earlier run found one bug
  of this SDK, which is fixed (-0.0 read over the web transport lost its sign). Not verified
  against production: the Enterprise edition features (BSON value types, Pipelines; tested
  against the emulator in Enterprise edition only), Firebase Auth user sign-in, the integration
  suite as a whole and long-running load. Test against your own project before relying on it.
- Platforms: the Dart VM on macOS and Linux (CI on a Linux x64 runner, a Debian arm64 container). In
  Flutter: an app with this client was built and run on macOS, and an app on the official
  `cloud_firestore` API with `cloud_firestore_dart_platform` on Debian 13 x86_64 (debug) and in
  a Linux arm64 container (24.04) (release), both against the emulator only. On Windows 11 x64
  (one VM, against the emulator): the unit and standard integration suites on the Dart VM, and
  two Flutter debug apps (`flutter_notes`, and
  `flutterfire_on_windows` on the official `cloud_firestore` API), driven from an SSH session
  without a drawn window. Never run: Android or iOS (devices or emulators), embedded Linux or a
  physical ARM board, a Linux profile build, a Windows release build, Windows in CI.
- `cloud_firestore_dart` 0.0.1 on pub.dev (2020) is an early release of the same package. The
  packages replace the ones published as `cloud_firestore_vm` and `firebase_core_vm` (and the
  internal `_firebase_internal_vm` and `_firebase_database_collection_vm`, now folded in). See
  [docs/migrating_from_vm_packages.md](migrating_from_vm_packages.md).
- Web is supported in Chrome. In a browser the client uses REST and WebChannel over `fetch`
  instead of gRPC, with a memory cache or an opt-in SQLite cache in IndexedDB. The browser tests
  pass in Chrome against the emulator (dart2wasm and dart2js), and the whole standard
  integration suite passes on the VM over the web transport. A Flutter web app with two signed-in
  users in one page ([`examples/flutter_web_two_users`](../examples/flutter_web_two_users/)) is built
  with dart2js and dart2wasm in CI and was driven in headless Chrome against the emulators. No
  other browser was tried, and no browser was run against a production backend (the verification
  kit used the web transport against production from the VM).
- Not implemented: coordination between clients that share one SQLite cache (isolates and processes;
  deferred until after 0.1.0; the tabs of the web IndexedDB cache have a preview, `multiTab: true`), popup and
  redirect sign-in of Firebase Auth (the loopback `signInWithProvider` replaces them on desktop), and
  Pipelines beyond the preview (no real-time pipelines and no offline evaluation; a local
  evaluator exists but is internal and not used yet; search and explain options are only
  checked for their encoding, since the emulator rejects or ignores them; window functions run
  on the emulator since v1.23.0).
  [docs/guides/features.md](guides/features.md) lists the known gaps.

This repository ports Firestore and the Firebase Core pieces it needs, a Firebase Auth client in
`firebase_auth/firebase_auth_providers_dart`. `firebase_auth/firebase_auth_dart_platform` runs the official `firebase_auth` API
on top of the Auth client. The Auth client covers email, anonymous, custom token, email link and provider sign-in (with
tokens the app holds, or through a loopback browser flow on desktop), phone sign-in, account management, linking, and
TOTP and SMS multi-factor; it has no popup or redirect sign-in. Phone sign-in and SMS second factors were run against
one real project with a test phone number, not with a real SMS. [docs/auth_parity.md](auth_parity.md) compares it
with the JS SDK, method by method. `firebase_storage/firebase_storage_dart` is a Cloud Storage for Firebase client
([docs/storage_parity.md](storage_parity.md)). `firebase_database/firebase_database_dart` is a Realtime Database
client for the Dart VM and the web, ported from the protocol of the JS SDK; `firebase_database_dart_sqlite` keeps its
cache on disk and `firebase_database_dart_platform` runs the official `firebase_database` API on top of it
([docs/database_parity.md](database_parity.md)). The client and the SQLite package are at 0.1.1 on pub.dev, the
adapter at 0.1.0.
What has run: its test suites on macOS, Windows 11 and Linux (Dart VM and Chrome), 33 tests against the Database
emulator, FlutterFire's own `firebase_database` integration suite through the adapter, and one Flutter Windows debug app
against the emulator; against production, its verification kit (42 checks), once. What has not: a release build of a
desktop app, Safari and Firefox; the report of its large-snapshot benchmark is not written yet. See its
[README](../firebase_database/firebase_database_dart/README.md), the [guide](guides/database.md) and the
[decisions](database_decisions.md).
`firebase_installations/firebase_installations_dart` is an Installations client (installation id, auth token, a key-value
store for them) and `firebase_remote_config/firebase_remote_config_dart` a Remote Config client with realtime updates for the
Dart VM and the web, built on it ([docs/remote_config_parity.md](remote_config_parity.md),
[docs/installations_parity.md](installations_parity.md), [guide](guides/remote_config.md)); both are at 0.1.0 and
on pub.dev, as is their Flutter adapter for Linux, `firebase_remote_config_dart_platform`
([README](../firebase_remote_config/firebase_remote_config_dart_platform/README.md)).
`firebase_analytics/firebase_analytics_dart` is a Google Analytics client over the GA4 Measurement Protocol, for
Windows and Linux apps, command-line tools and servers, with `firebase_analytics_dart_platform` as the adapter for
the official `firebase_analytics` API. It sends to a web data stream with the experimental gtag transport (apps: no secret, an undocumented
endpoint; the size limits in [analytics_protocol.md](analytics_protocol.md) were measured on the Measurement Protocol's validation server, not on gtag), through a relay you run (for who wants App Check or sign-in in front) or directly with a secret (servers).
Events were seen in Realtime; the standard reports were not checked yet. It has no automatic events or attribution, and is in development and not released
([guide](guides/analytics.md), [parity](analytics_parity.md)).
`firebase_ai_dart` calls Gemini models through Firebase AI Logic (0.1.0): generate, stream, chat,
function calling and structured output, with App Check and Auth tokens, on the Dart VM and the web
([guide](guides/ai_logic.md), [parity](ai_logic_parity.md), [decisions](ai_logic_decisions.md)).
`firebase_app_check/firebase_app_check_dart` is a Firebase App Check client with two providers, debug and custom,
that caches and refreshes the token and plugs into the `FirebaseApp` for the other clients; it has no reCAPTCHA or
native attestation provider, and is in development and not released ([guide](guides/app_check.md),
[parity](app_check_parity.md), [decisions](app_check_decisions.md)).
`firebase_data_connect/firebase_data_connect_dart` is a Firebase Data Connect client: it runs the queries and mutations of a
connector with typed references and GraphQL errors that carry the partial data, over gRPC on the Dart VM and REST on the web,
with a compatibility library for the code `firebase dataconnect:sdk:generate` writes. It has an optional cache of whole
query results, one per user and deleted at sign-out, in memory or, with `firebase_data_connect/firebase_data_connect_dart_sqlite`
(not published), in SQLite files; the SQLite store has run on macOS only. It has no realtime push. Its
[production kit](../tool/verify_production_data_connect/README.md) ran against a real project once. It is at 0.1.0, not released ([guide](guides/data_connect.md),
[parity](data_connect_parity.md), [decisions](data_connect_decisions.md)). The other directories under `firebase_auth` are
older code from the original project and are not part of the migrated, tested set.
`cloud_functions/cloud_functions_dart` calls Firebase callable functions, streaming ones included, from the Dart VM and the web ([guide](guides/functions.md), [parity](functions_parity.md)); it is at 0.1.0, not released.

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

See `tool/README.md` for details, [docs/how_we_test.md](how_we_test.md) for an overview of
all the suites, and "Against a real Firebase project" in
[docs/guides/emulator_and_testing.md](guides/emulator_and_testing.md) for the opt-in run of
the integration suite against a real project.

## Regenerating protos

    dart pub global activate protoc_plugin 25.1.0   # generates code for protobuf 6.x
    cloud_firestore/cloud_firestore_dart/tool/gen_protos.sh

If the installed `protoc` is unusable, set up the Python wrapper (instructions at the top of
`tool/protoc_wrap.sh`) and run:

    PROTOC="$PWD/tool/protoc_wrap.sh" cloud_firestore/cloud_firestore_dart/tool/gen_protos.sh

## Upstream sync

[`docs/upstream_sync/UPSTREAM_PLAN.md`](upstream_sync/UPSTREAM_PLAN.md) lists the
upstream Android SDK commits since the sync point, triaged per commit (`analysis_0.md` to
`analysis_4.md`), and the order in which they are being ported. Rows the analysis did not read in
depth are marked unverified there. The top of that file has the current status. Behaviour is
ported in Dart, not copied verbatim.

## Packages and former names

The table at the top lists the packages. `cloud_firestore_dart` was formerly `cloud_firestore_vm` and
`firebase_app_dart` was `firebase_core_vm`. `firebase_admin_dart` was discontinued in favour of Google's
`firebase_admin_sdk`, which the examples use; it is no longer in the repository (its published versions stay on pub.dev).
The former internal packages are folded in:
`_firebase_database_collection_vm` into `cloud_firestore_dart` (`lib/src/database_collection`) and
`_firebase_internal_vm` into `firebase_app_dart` (`package:firebase_app_dart/internal.dart`, not public API).
`cloud_firestore_dart` depends on the hosted `firebase_app_dart`; inside this repository the root
pub workspace resolves it to the sibling directory.

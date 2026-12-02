# Guides

Guides for `cloud_firestore_dart`, the unofficial pure-Dart Cloud Firestore client, its app layer
`firebase_app_dart`, the token providers of `firebase_auth_providers_dart`, the SQLite cache of
`cloud_firestore_dart_sqlite`, Remote Config with `firebase_remote_config_dart`, callable Cloud Functions with
`cloud_functions_dart`, App Check with `firebase_app_check_dart`, AI Logic with `firebase_ai_dart` and Data Connect
with `firebase_data_connect_dart`. The package
READMEs are short landing pages; the API reference is on pub.dev.

Setup, one short guide per kind of app:
[a Flutter app that keeps the FlutterFire API](setup_flutterfire_apps.md),
[a Flutter app on the pure-Dart clients](setup_flutter_dart.md),
[a Dart server or command-line tool](setup_dart_server.md).

1. [Getting started](getting_started.md): install, create the app and the instance, read and
   write, on the Dart VM, in Flutter and on the web.
2. [Queries, data and the API](queries_and_data.md): aggregations, OR queries, vector search,
   typed converters, bundles and snapshot JSON, and how the API compares with FlutterFire and
   the JS SDK.
3. [Transactions and the lifecycle](transactions_and_lifecycle.md): retries, read-only
   transactions, and what `terminate()` does to work in progress.
4. [Offline persistence and cache settings](offline_persistence.md): memory and persistent
   caches, SQLite on the VM, IndexedDB or OPFS on the web, protecting the cache files, cache indexes,
   connectivity.
5. [Several clients on one cache](multiple_clients.md): hot restart, background isolates and
   second processes; the primary lease and what a secondary client does.
6. [Authentication and App Check](authentication.md): signed-in users, service accounts,
   Application Default Credentials, the Auth emulator, App Check tokens.
7. [Pipelines (preview, Enterprise only)](pipelines.md): server-side queries made of stages and
   expressions.
8. [Firestore Lite](lite.md): the client without cache and listeners, one request per call.
9. [Platforms](platforms.md): the Dart VM on macOS, Linux and Windows, Flutter, and the web.
10. [The emulator and testing](emulator_and_testing.md): connecting to the emulator, mock users,
    tests with `package:test`, the Enterprise edition differences, and the test suites of this
    repository.
11. [Configuring the FirebaseApp](firebase_app.md): options, application ids for desktop and
    servers, platform dependencies.
12. [Features and limits](features.md): the full feature list, what is not done and the known
    gaps.
13. [Migrating from the `_vm` packages](../migrating_from_vm_packages.md): from
    `cloud_firestore_vm` and `firebase_core_vm` 0.0.x, with before and after code.
14. [Parity with the Firebase JS SDK](../parity.md): every area compared with the JS SDK,
    feature by feature, with the test that covers it and a list of the known limitations.
15. [Coming from FlutterFire](migrating_from_flutterfire.md): when to use this package instead
    of the FlutterFire `cloud_firestore` plugin and when not to, the setup differences, the API
    side by side, and running both in one app.
16. [Flutter](flutter.md): creating the client before `runApp`, `StreamBuilder` and snapshot
    metadata, the SQLite cache per platform, connectivity, the app lifecycle, and what was tried on
    which platform.
17. [The web](web.md): using the client in a browser (supported in Chrome), plain Dart or Flutter web:
    transports, caches and the `sqlite3` version, the one-tab limit, several clients in one page,
    CORS, bundle size, dart2js and dart2wasm.
18. [Servers, jobs and command-line tools](server.md): credentials per environment, the memory
    cache, one instance per process, listeners and transactions in workers, graceful shutdown,
    containers, and what this client is not compared with the Admin SDK.
19. [Cookbook](cookbook.md): short recipes for common tasks (pagination, counters, aggregations,
    imports and deletes, transactions, offline state, vector search, JSON export), each with a
    runnable program.
20. [Error handling](error_handling.md): the error types, every error code with its cause and
    whether the client retries it, writes while offline, listener errors, transaction retries.
21. [Troubleshooting](troubleshooting.md): symptoms, causes and fixes, turning on logging and
    reading the log tags, and what to put in a bug report.
22. [Performance and cache tuning](performance.md): how queries are answered from the cache, cache
    indexes, cache size and garbage collection, listeners, batches, bundles, with measurements.
23. [For AI coding agents](for_ai_agents.md): packages, imports, minimal programs, FlutterFire and
    JS names mapped to this client, and the rules, on one page.
24. [Using cloud_firestore_dart with FlutterFire sign-in](flutterfire_bridge.md): the
    `cloud_firestore_dart_flutterfire` bridge, which reuses the options and the signed-in user of
    `firebase_core` and `firebase_auth`, how user changes reach Firestore, and its limits.
25. [The official cloud_firestore API on cloud_firestore_dart](flutterfire_platform.md): keep
    FlutterFire's API (`FirebaseFirestore.instance`) and run it on `cloud_firestore_dart`,
    automatically on Linux or by `CloudFirestoreDart.use()` anywhere.
26. [Admin calls](admin.md): Google's `firebase_admin_sdk` for custom tokens, users, claims, ID token
    and App Check checks from trusted code (this repository's `firebase_admin_dart` was discontinued and removed).
27. [Long offline use, measured](long_offline.md): what stays constant and what grows with up to
    millions of pending writes, the settings to turn on (`mergeUnsentWrites`, cache indexes,
    progress), and the limits that remain, with the numbers before and after the fixes.
28. [A cache in your own storage](custom_cache_store.md): `CacheStore` and
    `keyValueCacheSettings`, the contract a store keeps, the three example stores (plain Dart,
    SQLite, IndexedDB), the conformance checks, the limits, and when to use it instead of the
    SQLite cache.
29. [Cloud Storage](storage.md): `firebase_storage_dart`: the token and App Check headers, rules and
    errors, retries, resumable uploads with progress, metadata, and tests against the Storage emulator.
30. [Realtime Database](database.md): the three `firebase_database_dart*` packages: which to add, the connection and
    its tokens, rules and errors, what differs from the JS SDK, the SQLite cache, the connection on a desktop or a
    server, and tests against the emulator.
31. [Realtime Database in a FlutterFire app](database_flutter.md): moving a FlutterFire `firebase_database` app to
    Linux, Windows or pure Dart: keep `package:firebase_database` with the `firebase_database_dart_platform` adapter,
    or move to the `firebase_database_dart` API, with the differences, what has run and troubleshooting.
32. [Crash and error reporting](crash_reporting.md): which tool reports crashes and errors on each
    platform: the official Crashlytics plugin on Android, iOS and macOS, and Cloud Error Reporting or a
    Sentry-protocol tracker on Windows, Linux, servers and the web.
33. [Remote Config](remote_config.md): fetch, activate, values, custom signals and realtime updates with
    firebase_remote_config_dart
34. [Analytics](analytics.md): `firebase_analytics_dart`, a Measurement Protocol client of a GA4 web stream (in
    development, not released): the gtag (experimental), relay and direct transports, the store, events and screen views, consent,
    delivery and retries, the errors it throws, and the Flutter adapter for Windows and Linux.
35. [App Check](app_check.md): `firebase_app_check_dart`: the debug and custom
    providers, debug tokens step by step, limited-use tokens, how the token is cached and refreshed, `close()`,
    and the errors by code.
36. [Cloud Functions](functions.md): callable and streaming functions with `cloud_functions_dart`: values, errors,
    timeouts and cancellation, streaming, the emulator, App Check, and the web.
37. [AI Logic](ai_logic.md): Gemini through Firebase with firebase_ai_dart: generate, stream, chat, function
    calling, structured output.
38. [Data Connect](data_connect.md): `firebase_data_connect_dart` (0.1.0, not released): untyped and typed calls,
    value rules, errors with partial data, tokens, the emulator, generated code and the compat library, and the web.
39. [API keys limited to your app](api_keys.md): the package name, SHA-1 and bundle id, how to limit a key in the
    Cloud console, and which clients send the headers.

Every Dart snippet in these guides is compiled against the current API by
`cloud_firestore/cloud_firestore_dart/test/unit/api/readme_snippets_test.dart`, except the Realtime Database
guides, `remote_config.md`, `analytics.md`, `app_check.md`, `functions.md`, `ai_logic.md` and `data_connect.md` (compiled by the snippet tests of their own packages) and the blocks
marked `dart flutter`, which are not compiled here: most are taken from `examples/flutter_notes` and checked
there by `flutter analyze`, and the one in `analytics.md` follows the example of
`firebase_analytics_dart_platform`.

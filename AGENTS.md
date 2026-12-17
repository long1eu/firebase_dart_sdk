# AGENTS.md

For coding agents working inside this repository. To write code that *uses* the published
packages, read [docs/guides/for_ai_agents.md](docs/guides/for_ai_agents.md) instead.

## Layout

Maintained, tested and published (`cloud_firestore_dart` 0.4.0, Dart `^3.8.0`):

| Package | Path |
|---|---|
| `cloud_firestore_dart` | `cloud_firestore/cloud_firestore_dart` |
| `firebase_app_dart` (0.2.6) | `firebase_core/firebase_app_dart` |
| `firebase_app_identity` (0.1.2; Flutter plugin) | `firebase_core/firebase_app_identity` |
| `firebase_flutter_dart` (0.1.2; Flutter, one-call setup of the pure-Dart clients) | `firebase_core/firebase_flutter_dart` |
| `firebase_desktop_dart` (0.1.0; Flutter, one-call selection of the FlutterFire adapters on Linux, Windows and macOS) | `firebase_core/firebase_desktop_dart` |
| `_firebase_transport_dart` (0.1.3; internal request helpers) | `firebase_core/_firebase_transport_dart` |
| `_flutterfire_app_binding` (0.1.0; Flutter, internal: which FlutterFire app an Auth instance or a token provider was made for) | `firebase_core/_flutterfire_app_binding` |
| `_firebase_transport_grpc_dart` (0.1.1; internal gRPC transport of Firestore and Data Connect) | `firebase_core/_firebase_transport_grpc_dart` |
| `firebase_auth_providers_dart` (0.5.0) | `firebase_auth/firebase_auth_providers_dart` |
| `secure_flow` (0.4.2; the browser flows of the Auth client) | `secure_flow/secure_flow` |
| `google_sign_in_dartio` (0.3.2, Flutter; the `google_sign_in` API in Dart, for desktop) | `google_sign_in/google_sign_in_dartio` |
| `cloud_firestore_dart_sqlite` (0.1.7) | `cloud_firestore/cloud_firestore_dart_sqlite` |
| `cloud_firestore_dart_flutterfire` (0.1.8, Flutter) | `cloud_firestore/cloud_firestore_dart_flutterfire` |
| `cloud_firestore_dart_platform` (0.3.0, Flutter) | `cloud_firestore/cloud_firestore_dart_platform` |
| `firebase_auth_dart_platform` (0.3.2, Flutter) | `firebase_auth/firebase_auth_dart_platform` |
| `firebase_storage_dart` (0.3.0) | `firebase_storage/firebase_storage_dart` |
| `firebase_storage_dart_platform` (0.3.2, Flutter) | `firebase_storage/firebase_storage_dart_platform` |
| `firebase_database_dart` (0.2.3) | `firebase_database/firebase_database_dart` |
| `firebase_database_dart_sqlite` (0.2.3) | `firebase_database/firebase_database_dart_sqlite` |
| `firebase_database_dart_platform` (0.2.2, Flutter) | `firebase_database/firebase_database_dart_platform` |
| `firebase_installations_dart` (0.1.3) | `firebase_installations/firebase_installations_dart` |
| `firebase_remote_config_dart` (0.1.2) | `firebase_remote_config/firebase_remote_config_dart` |
| `firebase_remote_config_dart_platform` (0.2.2, Flutter) | `firebase_remote_config/firebase_remote_config_dart_platform` |
| `cloud_functions_dart` (0.1.0; Cloud Functions callable client) | `cloud_functions/cloud_functions_dart` |
| `cloud_functions_dart_platform` (0.1.1, Flutter; FlutterFire adapter) | `cloud_functions/cloud_functions_dart_platform` |
| `firebase_app_check_dart` (0.1.1; App Check client: debug, custom and web reCAPTCHA Enterprise providers) | `firebase_app_check/firebase_app_check_dart` |
| `firebase_error_reporting_dart` (0.1.3) | `firebase_error_reporting/firebase_error_reporting_dart` |
| `firebase_ai_dart` (0.1.1) | `firebase_ai/firebase_ai_dart` |
| `firebase_data_connect_dart` (0.1.0; Data Connect client, gRPC on the VM and REST on the web) | `firebase_data_connect/firebase_data_connect_dart` |
| `firebase_data_connect_dart_sqlite` (0.1.0, not published; the query cache of the Data Connect client in SQLite files) | `firebase_data_connect/firebase_data_connect_dart_sqlite` |
| `firebase_data_connect` (0.1.0, Flutter, git only; the override package for generated Data Connect code) | `firebase_data_connect/firebase_data_connect` |
| `firebase_analytics_dart` (0.1.0; unofficial GA4 client: Measurement Protocol and gtag) | `firebase_analytics/firebase_analytics_dart` |
| `firebase_analytics_dart_platform` (0.1.0, Flutter; FlutterFire adapter for Linux and Windows) | `firebase_analytics/firebase_analytics_dart_platform` |

- `examples/`: complete example packages (`server_shelf`, `cli`, `storage_cli`, `cloud_run_job`).
- `docs/`: guides (`docs/guides/`), parity, support policy, how we test, upstream sync records.
  Adding a new Firebase product: [docs/contributing_a_product.md](docs/contributing_a_product.md).
  The conventions every package follows (errors, closed sets, seams, emulators, lifecycle, streams,
  API shape, breaking changes, the public API scanner):
  [docs/contributing_conventions.md](docs/contributing_conventions.md).
  The SVG figures in `docs/images/` follow the palette and light/dark rules of
  `docs/images/README.md`; check them with `dart tool/check_figures.dart`.
- `tool/`: test, emulator and size scripts; `tool/README.md` describes each one.
- Legacy code from the original project, not maintained and not part of the tested set: `dev/`
  (unchanged since 2021). Leave it alone unless the task names it. The old `firebase_auth_dart`,
  `firebase_auth_vm` and `firebase_core_dart` packages were removed on 2026-11-30.
- The pure-Dart packages and most pure-Dart examples are one pub workspace (the root
  `pubspec.yaml`): `dart pub get` once at the root resolves them against each other, into one
  `pubspec.lock` there. The Flutter packages and Flutter examples stay outside it and resolve the
  siblings through their own `pubspec_overrides.yaml`. "The pub workspace" in `tool/README.md`
  lists what is in and why the rest is not.

## Checks

From the repository root:

    ./tool/test_all.sh            # pub get, analyze lib, unit tests of the three packages; analyze examples/

Integration tests need the Firestore emulator (Java, and the Firebase CLI installed in
`.emulator/`, see `tool/README.md`):

    ./tool/start_emulator.sh                 # 127.0.0.1:8080, project demo-test
    ./tool/test_integration.sh standard
    ./tool/stop_emulator.sh

In `cloud_firestore/cloud_firestore_dart`:

- Every ```` ```dart ```` block of the READMEs, `docs/migrating_from_vm_packages.md` and
  `docs/guides/*.md` is compiled by a test. After changing one, regenerate and analyze:

      UPDATE_GOLDEN=1 dart test test/unit/api/readme_snippets_test.dart
      dart analyze test/readme

  Fix what the analyzer reports in the Markdown, not in the generated file. Every snippet test
  (here and in the other packages) keys a block by the GitHub anchor of the heading above it and
  its number under that heading (`README.md#offline-cache/2`, function or file
  `readme_offline_cache_2`), never by line: adding lines renames nothing, renaming a heading or
  adding a block above one under the same heading does (regenerate). Two blocks with the same name
  fail the test. Per-block settings (`_extraImports` and the like) use the same keys. Blocks fenced as
  `dart lite` are checked against `lite.dart`; other info strings are not compiled. The Realtime
  Database guides (`database.md`, `database_flutter.md`) are compiled by the snippet tests of the
  database packages, `remote_config.md` by the snippet test of `firebase_remote_config_dart`,
  `functions.md` by that of `cloud_functions_dart`, `app_check.md` by that of
  `firebase_app_check_dart`, `ai_logic.md` by that of `firebase_ai_dart` and `data_connect.md` by that
  of `firebase_data_connect_dart` (`_guidesCheckedElsewhere` in the test).
- `test/unit/api/public_api.golden.txt` lists the public API. A failing
  `public_api_golden_test.dart` means the public surface changed; if intended, regenerate with
  `UPDATE_GOLDEN=1 dart test test/unit/api/public_api_golden_test.dart` and review the diff.
- Formatting: `dart format lib example` in each of the three packages (CI checks it on Dart
  3.8.0). Do not format `test/readme/readme_snippets.dart`, which is generated.
- Which Dart formats what: CI checks the packages' formatting on Dart 3.8.0 (the "Check formatting"
  steps of `ci.yml` name the folders of each package, often `lib` and `test`), and `tool/release_plan`
  and the other standalone tools on current stable. The two formatters differ, so format a package
  with a 3.8.0 SDK and a tool with stable, and run the step's own command before pushing.

## Rules

- **Never contact production Firebase.** Tests run against the emulator. The integration suite
  reaches a real project only when `FIRESTORE_TEST_PROJECT_ID` is set and
  `FIRESTORE_EMULATOR_HOST` is not; the production verification kit only with the user's own
  credentials and `--yes`. Do not set these up yourself.
- **Use a private emulator for heavy or web runs.** The web transport and browser tests use
  `tool/start_private_emulator.sh [port]` / `tool/stop_private_emulator.sh [port]` (default
  8090), never the shared emulator on 8080. The stop scripts signal only the pid their start
  script recorded; stop only what you started.
- **No credentials in the repository.** Do not commit key files; samples use placeholders such
  as `my-project` and `demo-` project ids.
- **README status lines do not name the current version.** A release would make the number stale; say "on pub.dev" or "early release" and point to the CHANGELOG for what each version changed. Install constraints and minimum-version statements may keep numbers.
- **Publishing is the maintainer's manual step.** `release.yml` validates a tag and never
  publishes; CI has no pub.dev credentials. To see which packages have changes to release, run
  `dart tool/release_plan/bin/release_plan.dart --ref origin/main`; `publish.yml` refuses a tag
  whose package has none (`--check-tag`). The maintainer publishes a round with
  `dart tool/release_plan/bin/release_round.dart`. An agent may run it with `--dry-run` only: never
  without it, never with `--yes`, and never push a `*-v*` or `v*` tag itself.
- Do not weaken or remove assertions to make a test pass; report flaky tests instead.
- Where the port deliberately differs from upstream, `docs/ARCHITECTURE.md` (Firestore) or the
  product's decisions document (`docs/<product>_decisions.md`) lists the deviation and the test
  that pins it.

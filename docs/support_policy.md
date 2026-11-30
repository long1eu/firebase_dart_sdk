# Support policy

What this repository supports today, how it follows upstream Firestore, and how versions are
numbered. The sections on Dart, platforms and upstream describe the three core packages,
`cloud_firestore_dart`, `firebase_app_dart` and `firebase_auth_providers_dart` (on pub.dev on 2026-11-29: 0.3.3,
0.2.3 and 0.4.2). The other packages of the repository, listed with their versions in the
[README](../README.md) and in each package's CHANGELOG, follow the same Dart floor, versioning and
release rules; their platform notes are in their own READMEs.

## Dart and Flutter SDKs

- The core packages declare `sdk: ^3.8.0` in their `pubspec.yaml`: Dart 3.8.0 or later, below
  4.0.0. The floor comes from `grpc` 5, which needs Dart 3.8.
- CI runs the unit suites of the three packages on Dart **3.8.0** (the lowest supported SDK) and
  on the current **stable** SDK, on every pull request and every push to `main`
  (`.github/workflows/ci.yml`, jobs `unit` and `unit-stable`). The emulator, web transport and
  browser suites run on stable.
- Flutter: the packages do not depend on Flutter. A Flutter app can use them as plain Dart
  packages with any Flutter release whose Dart SDK is 3.8 or later. No Flutter app is run by
  the tests of this repository (see [Platforms](#platforms)).
- The lower bound is raised only in a release whose changelog says so, and only when
  a dependency or a language feature needs it.
- A new stable Dart SDK is supported once CI passes on it; a problem with a new SDK is
  treated as a bug.

## Platforms

As tested in this repository (details in [docs/guides/platforms.md](guides/platforms.md)):

| Platform | How it is tested | Status |
|---|---|---|
| Dart VM on macOS | Development machine: unit, integration (gRPC and web transport), chaos and soak suites against the emulator | supported |
| Dart VM on Linux | CI on a Linux x64 runner: the unit, integration (three transports) and Enterprise suites on every change, the browser suite on dart2wasm when a change touches what it covers, and nightly the browser suite on both compilers, the scale soak and the long property runs; unit and standard integration suites in a Debian arm64 container (`tool/linux/run_in_container.sh`); the unit suite in a Debian container on linux/amd64 nightly | supported |
| Dart VM on Windows | one Windows 11 VM, against the emulator, not in CI: the unit and standard integration suites; the secret-store job (DPAPI) of `firebase_auth_secure_storage_dart` and `secure_flow` run on a Windows runner in CI | supported on that evidence; see the notes on `sqlite3.dll` and file locks in the platforms guide |
| Flutter desktop apps | example apps built and run: Linux (Debian 13 x86_64 and arm64 containers, under a virtual display) and macOS against the emulator; two Flutter debug apps on the Windows VM; see [platforms](guides/platforms.md) | supported on that evidence, never on a physical Linux desktop |
| Flutter on Android and iOS | not run by the tests; the client runs on the Dart VM there, like on a server | expected to work; FlutterFire has native SDKs there |
| Web, Chrome | browser suite in Chrome with dart2wasm and dart2js against the emulator; the standard integration suite on the VM over the web transport (REST, WebChannel, WebChannel with long polling) | **supported in Chrome** |
| Web, other browsers | not tested | unknown |

Backends:

- The Firestore emulator (v1.22.0), Standard and Enterprise edition: every suite runs against it.
- Production Firestore, Standard edition: the production verification kit
  (`tool/verify_production`) was run against a real database; in its latest run 13 of its 15
  checks passed and 2 were skipped. See [docs/how_we_test.md](how_we_test.md).
- Production Firestore, Enterprise edition: not tested. The Enterprise features (BSON value
  types, Pipelines) were tested against the emulator only.

## Tracking upstream

The port follows the Firebase Android SDK class by class, and takes newer pieces of the public
API from the Firebase JS SDK, which is the reference for behaviour that the two SDKs share.
[`docs/upstream_sync/`](upstream_sync/) holds the record:

- [`UPSTREAM_PLAN.md`](upstream_sync/UPSTREAM_PLAN.md): the state of each plan item (done,
  preview, skipped by design), the upstream commit the port was compared against, and what was
  found while testing that is not from upstream.
- `commits_oldest_first.tsv`: the 707 commits that touched `firebase-firestore` in the Android
  SDK between the old sync point (`576da00e85`, 2019-07-23) and the start of the revival.
- `analysis_0.md` to `analysis_4.md`: those commits, triaged one by one (category, area,
  relevance for the port, whether the Dart code already has it). Rows that were not read in
  depth are marked unverified there.
- `android_firestore_changelog.md`: the release notes of the Android SDK, used to map commits to
  released features.
- `BRIEF.md`: the instructions the triage followed.

Behaviour is ported in Dart, not copied. Where the port deliberately differs from upstream,
[`docs/ARCHITECTURE.md`](ARCHITECTURE.md) lists the deviation with the test that pins it.

- Upstream Firestore releases (Android and JS) are reviewed for changes that apply to the port once a
  month, and each review is recorded in `docs/upstream_sync/`.
- Fixes of data-safety and correctness bugs in upstream are ported with priority over
  new features.

## Versions and breaking changes

- Each package has its own version. A tag `<package>-v<version>` checks one package
  (`.github/workflows/release.yml`, which validates and never publishes); the old tag `v<version>` checked the
  three core packages together, when they were released as one.
- Publishing to pub.dev is done by the `Publish to pub.dev` workflow (`.github/workflows/publish.yml`),
  one package per tag `<package>-v<version>`. It stores no secret: pub.dev trusts a short-lived
  token that GitHub issues to that one job. The gate is the tag: only repository admins may create a `*-v*` tag
  (a tag ruleset), and only such tags may use the `pub.dev` environment, which asks for no further approval. The
  first version of a new package is published by hand.
- Only a package with changes gets a tag. Before tagging, `dart tool/release_plan/bin/release_plan.dart --ref
  origin/main` (after `git fetch --tags`) lists, for every published package, the published files changed since its
  version on pub.dev and the next version its CHANGELOG suggests by the rules below. Per package with changes: set the
  version in `pubspec.yaml` and in its version constants in `lib/`, turn the unreleased CHANGELOG heading into
  `## <version>`, and merge. Once a CI run started by hand (`gh workflow run ci.yml --ref main`, which runs every job) has passed on that exact commit of main, `dart tool/release_plan/bin/release_round.dart` (`--dry-run`
  first) checks every prepared package, shows the order computed from the pubspecs (dev dependencies included), asks
  once, and pushes the tags `<package>-v<version>` one at a time at that one commit, each after the one before it is on
  pub.dev. It stops at the first failure and says how to resume (tool/README.md). `publish.yml` runs release_plan's
  `--check-tag` on every tag and stops one whose package has nothing to release (`CHANGELOG.md` and the version line
  alone are not a change). A package that is not on pub.dev yet is published by hand the first time.
- Each package has a `CHANGELOG.md` with a heading for every version.
- Versions follow [semantic versioning](https://semver.org/) as pub applies it before
  1.0: while the version is 0.x, a breaking change increments the minor version (0.1.x to
  0.2.0), and everything else increments the patch version.
- Every breaking change is listed in the changelog under a "Breaking changes" heading,
  with what to change in calling code.
- Public API that is replaced is first marked `@Deprecated` for at least one minor
  release before it is removed, unless keeping it would be unsafe.
- Changes to the SQLite cache format always come with a migration of existing caches
  (the schema version is in `local/sqlite/sqlite_schema.dart`; the migration tests open caches
  written by older versions, including caches written by the published `cloud_firestore_vm`
  0.0.7).
- The same holds for the format of the key-value cache (`package:cloud_firestore_dart/cache_store.dart`)
  since 0.3.0: a change comes with a new schema version and a migration of the stores of the
  older versions (`kvSchemaVersion` and `kvMigrations` in `local/keyvalue/cache_store_persistence.dart`;
  `keyvalue_schema_test.dart` opens a fixture of what every version wrote and fails when the
  format changes without a new version, see [`docs/keyvalue_cache_format.md`](keyvalue_cache_format.md)).
  A store of a newer version is refused, not downgraded.
- What is not covered by any compatibility promise: everything under `lib/src`,
  `package:firebase_app_dart/internal.dart` and the Pipelines library
  (`package:cloud_firestore_dart/pipelines.dart`, preview). These can change in any release.
  Firestore Lite (`package:cloud_firestore_dart/lite.dart`) is covered like the main library.

## Reporting problems

Open an issue at <https://github.com/long1eu/firebase_dart_sdk/issues> (the issue tracker named
in the packages' `pubspec.yaml`). Useful in a report: the package versions, the Dart SDK, the
platform, whether it happens against the emulator or production, and a log with
`FirebaseFirestore.setLogLevel(LogLevel.debug)` if the problem is in syncing.

- Security problems are reported privately, with GitHub's form at
  <https://github.com/long1eu/firebase_dart_sdk/security/advisories/new>, not in a public issue; see
  [`SECURITY.md`](../SECURITY.md).
- Response times: a first answer to a security report within 48 hours, and to an ordinary issue or pull
  request within 5 working days. A first answer means the report was read and you are told what happens next.
  There is no fixed date for a fix; a security fix takes priority over everything else. The project has one
  maintainer.

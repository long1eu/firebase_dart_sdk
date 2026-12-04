# Adding a Firebase product

How a new product client (Realtime Database was the last one, after Firestore and Storage;
Functions or Remote Config could be next) is designed, built and tested in this repository. It is
written for contributors, human or agent, and complements [AGENTS.md](../AGENTS.md) and
[ARCHITECTURE.md](ARCHITECTURE.md).
[storage_decisions.md](storage_decisions.md) and [database_decisions.md](database_decisions.md)
record the decisions of the Storage and Realtime Database clients.

## Design rules

1. **An idiomatic Dart client first.** Design the API as a Dart library, not after FlutterFire's
   platform interface. Keep a FlutterFire name where it is also the natural Dart one (`Reference`,
   `FullMetadata`, kebab-case error codes). The FlutterFire adapter is a separate Flutter package,
   `<product>_dart_platform`, that does all the mapping. Compare `cloud_firestore_dart` with
   `cloud_firestore_dart_platform`, and `firebase_auth_providers_dart` with
   `firebase_auth_dart_platform`.
2. **The JS SDK is the reference for the protocol and the behaviour.** It talks REST or
   WebChannel, like this SDK. Use the Android and iOS SDKs where the JS SDK is unclear. Port the
   behaviour, not the code.
3. **Fix upstream quirks on purpose.** When the reference SDK does something that looks like a bug
   (Storage: the app id header is never sent, error bodies are never read, a paused upload cannot
   be canceled), fix it, and list it in the product's parity document with the test that pins it.
4. **Configuration is immutable.** Settings go to the constructor: no global instance cache and no
   setters that must be called before the first request. Provide a `.emulator(...)` constructor,
   a static `emulatorFromEnvironment` for the official `FIREBASE_<PRODUCT>_EMULATOR_HOST` variable
   and a `close()`. Inject the clock, randomness and delays through a `.test(...)` constructor so
   retries are tested without waiting. The details and examples are in
   [contributing_conventions.md](contributing_conventions.md).
5. **Tokens come from the app.** The user's ID token comes from `app.authProvider` (no dependency
   on the Auth package) and the App Check token from `app.appCheckProvider`. Send them only over
   https, to the configured emulator, or to a loopback host. New packages get tokens through `TokenSource` of
   `_firebase_transport_dart`, which applies this rule and the failure rule.
6. **The web from the first commit.** No `dart:io` in the main library: put file helpers in a
   separate `io.dart` library and use conditional imports. `dart compile js` and
   `dart compile wasm` accept a `dart:io` import, so a compile test proves nothing on its own; run
   `dart tool/check_web_imports.dart <package>`, which follows the web branch of the import graph.
7. **Fail closed.** Check sizes before reading a whole body, do not follow redirects, check the host
   of every URL the server hands back (a resumable upload URL is a capability), keep tokens and
   upload ids out of messages, and refuse control characters in header values. `_firebase_transport_dart` has the
   capped send and read, the host rules and the header checks; do not copy them.
8. **Exceptions:** a subclass of `FirebaseException` with kebab-case codes, the HTTP status, a
   size-capped server response, and the original error as `cause`, never in the message.
9. **Numbers from a server are untrusted, and the web has its own number rules.** Compiled to
   JavaScript an infinity passes `is int`, `1.0` prints as `1`, `1 << 32` is 0 and integers above
   2^53 lose precision. Ask every number that arrives from a server `isFinite`, and route number
   checks through one helper. `1e999` from the server passed the request-number, tag and data checks
   of the database client on the web, with hundreds of green VM tests.

## Start from the template

`tool/templates/product_package/` is a minimal skeleton of a pure-Dart product package, and
`tool/new_package.dart` copies it. From the repository root:

```sh
dart tool/new_package.dart <product> [--dir <dir>] [--package <name>] [--plugin <name>] [--name <Product Name>]
# for example
dart tool/new_package.dart widgets
dart tool/new_package.dart ai --name "AI Logic"
```

`<product>` is in snake case (`remote_config`). Without options the package is
`firebase_<product>/firebase_<product>_dart`, the plugin name of its exceptions is
`firebase_<product>`, the product name in prose is the product in title case (`Remote Config`;
pass `--name` for one such as `AI Logic`), and the stubs of the parity and decisions documents are
`docs/<product>_parity.md` and `docs/<product>_decisions.md`. The script refuses a package name
that is not a valid pub name, is a Dart reserved word or is already a package of the repository, a product
whose kebab-case form is not a pub.dev topic (2 to 32 characters) or is `firebase` or `dart`,
`--dir` segments other than letters, digits, `_`, `-` and `.` (no `..`, no backslash), and a target
that exists, as a file or a directory. It uses no package, writes nothing until every file is
rendered and checked, and fails when the root `LICENSE` is missing. It prints the manual steps it
cannot do; they are the checklist below.

What the skeleton holds, so that a new package starts like the others:

- `pubspec.yaml` with the repository's fields, `publish_to: none`, `resolution: workspace` and
  `.pubignore`; `analysis_options.yaml` that includes the root file; `dart_test.yaml` with the
  `browser` tag of the sibling packages, for the browser leg.
- A barrel `lib/<package>.dart` with `library;` and `show` exports only.
- `Firebase<Product>`: immutable configuration, a `@visibleForTesting` `.test(...)` constructor for
  the clock and the random source, `Future<void> close()` (idempotent), `isClosed`, and a
  `StateError` for a call after close. The constructor refuses an app that was deleted already
  (its `onDeleteApp` has fired, so the client would never close).
- `Firebase<Product>Exception` (a `FirebaseException`), the `<Product>ErrorCode` enum with
  `fromCode`, the `errorCode` getter and the line "New values may be added in any minor release".
- `example/main.dart`, a program that creates the client and closes it.
- Tests: every error code maps to its value and back (it iterates the enum, so a new code is
  covered at once), the close tests (with the deleted app), and the README snippet test with its
  generated file.
- `README.md` and `CHANGELOG.md` stubs, `LICENSE` (copied from the root), `NOTICE` (with the
  trademark paragraph of the other packages), the parity document stub in the table format of
  [app_check_parity.md](app_check_parity.md), and the decisions document stub in the format of
  [app_check_decisions.md](app_check_decisions.md).

The template is a starting point, not a design: replace the placeholder operation
(`newRequestId`) and the example codes with the product's, after the protocol and the parity
work of "Order of work". The conventions behind it are the design rules above and
[contributing_conventions.md](contributing_conventions.md).

### Checklist: the wiring a new package needs

- [ ] `tool/test_all.sh`: a line `"<package>|<dir>/<package>|"` in `PACKAGES`, and a sentence
      in its header comment that says what the package's tests need; the same in the
      `test_all.sh` paragraph of [tool/README.md](../tool/README.md).
- [ ] `.github/workflows/ci.yml`, unit jobs: the package name in the `others` leg of both
      `unit-legs` and `unit-stable-legs` (the lowest-SDK job also has a "Check formatting" step
      per package: copy one, and leave out generated `test/readme`; add an "Analyze example and
      tool" step when the package has `example/` or `tool/`).
- [ ] `ci.yml`, path filter: a filter in the `changes` job with the package, `lib/` and
      `pubspec.yaml` of what it depends on, `tool/check_web_imports.dart`, `ci.yml` and
      `.github/actions/`, and an output for it.
- [ ] `tool/README.md`, the `workflows/ci.yml` paragraph: the jobs the package joins (the
      `others` leg, its format check, its browser job and path filter), and the browser job in
      the list of required jobs.
- [ ] `ci.yml`, browser job (a package that runs on the web): copy `app-check-browser`. It runs
      `dart tool/check_web_imports.dart <dir>/<package> lib/<package>.dart` and the whole test tree
      with `dart test -p chrome` and `-c dart2wasm`; VM-only test files are `@TestOn('vm')`. The
      generated `dart_test.yaml` has the `browser` tag. A browser test server that writes its
      port to `test/browser/server_port.txt` (as in `firebase_ai_dart`): add
      `<dir>/<package>/test/browser/server_port.txt` to the root `.gitignore` next to the others.
- [ ] The root `pubspec.yaml`: add `<dir>/<package>` to its `workspace:` list and run
      `dart pub get` at the root. The siblings the package depends on then resolve from the
      repository; it needs no `pubspec_overrides.yaml` (see "The pub workspace" in
      `tool/README.md`).
- [ ] `tool/public_api/bin/check_public_api.dart`: add the directory to `defaultPackages`, then run
      `dart tool/public_api/bin/check_public_api.dart --update` and commit
      `tool/public_api_allowlist.txt`, the file it rewrites. A new package should add no line to it:
      fix a finding instead (see [contributing_conventions.md](contributing_conventions.md#the-public-api-scanner)).
- [ ] `docs/<product>_parity.md` and `docs/<product>_decisions.md`: fill in the rows from the
      JS, Android, iOS and C++ sources and the decisions with their alternatives, and regenerate
      the product's tab of the "Firebase Dart Parity" page.
- [ ] The root [README.md](../README.md): a row in the package table ("Package | pub.dev | Who
      needs it") with the guide and parity links, and a paragraph in "Status" with the guide,
      parity and decisions links.
- [ ] [AGENTS.md](../AGENTS.md): a row in the package table.
- [ ] [llms.txt](../llms.txt): a line for the package README, and one for the guide once it
      exists.
- [ ] [docs/guides/README.md](guides/README.md): a numbered entry for the guide once it exists.
- [ ] Snippet tests: every ```` ```dart ```` block of the README (and of
      `docs/guides/<product>.md` once it exists, added to `_readmes` of the package's
      `test/readme_snippets_test.dart`) is compiled. After a change, run
      `UPDATE_GOLDEN=1 dart test test/readme_snippets_test.dart` and
      `dart analyze test/readme`. A guide that other packages' snippet tests also read is regenerated
      in each of them, see [AGENTS.md](../AGENTS.md).
- [ ] A guide compiled by the package's own snippet test: add `<product>.md` to
      `_guidesCheckedElsewhere`, and the package to its doc comment, in
      `cloud_firestore/cloud_firestore_dart/test/unit/api/readme_snippets_test.dart` (otherwise
      the Firestore test compiles it without the package and fails); name it in the snippet
      sentence of AGENTS.md "Checks" and in the "compiled by the snippet tests of their own
      packages" sentence of [docs/guides/README.md](guides/README.md).
- [ ] `dart pub get`, `dart format .` and `dart analyze --fatal-infos` in the new package, and its
      tests.
- [ ] Release and publish workflows (`release.yml`, `publish.yml`): only when the owner decides to
      publish. Then also remove `publish_to: none` from the pubspec. Do not add them in a feature
      change.

## Order of work

1. **Read** AGENTS.md, CONTRIBUTING.md, ARCHITECTURE.md, [how_we_test.md](how_we_test.md), the
   closest existing package and the token interfaces of `firebase_app_dart`. Check for legacy code
   to replace and that the pub.dev name is free.
2. **Write down the protocol** from the JS SDK source (its `packages/util` holds the emulator and
   mock-token helpers), with constants, headers, retry rules and error mapping.
3. **Probe the emulator.** Add `tool/start_<product>_emulator.sh` and the stop script (copy
   `tool/start_auth_emulators.sh`), call every endpoint, and record where the emulator differs from
   production. Each emulator gets its own temporary directory, and the hub and logging ports must
   not collide with other emulators. The script refuses the Firebase CLI's default ports and
   defaults to a port of the repository's own, and every example and tool defaults to that same
   port: examples that defaulted to 9000 could not reach an emulator started by the database
   script. Measure before deciding protocol behaviour, and write the measured facts down with the
   emulator version; two decisions about key ordering and integer keys were overturned by
   measurement and by reading the upstream source.
4. **Compare the official SDKs** (JS, Android, iOS, C++) feature by feature, from source, in the
   format of [auth_parity.md](auth_parity.md), and rank the gaps: first release, later, or not
   applicable to Dart.
5. **Write the API contract**: Dart signatures and the decisions above, before implementation. The
   code replaces it once it exists. A document written before the code is checked against the code
   by someone other than its author: the database contract had ten statements the code
   contradicted.
6. **Build**: the request layer and core operations first, then long-running tasks (uploads),
   streaming and file IO, the FlutterFire adapter, docs (README, guide, parity document, CHANGELOG),
   CI wiring, security tests, conformance tests ported from the JS SDK's unit tests, browser tests,
   examples (per-topic programs in `example/`, a server, a web page, a Flutter app) and a production
   verification kit modelled on `tool/verify_production`.
7. **Test** in this order: unit tests, emulator integration, browser, the adapter, examples, the
   README snippet golden (`UPDATE_GOLDEN=1 dart test test/unit/api/readme_snippets_test.dart` in
   `cloud_firestore/cloud_firestore_dart`), then the production kit against a test project with a
   throwaway user, then CI.
8. **Review** anything that touches the network, storage, concurrency or security once the suite
   is green: an independent code review by a reviewer who did not write the code and is not told
   what to conclude. Two reviews of the database connection and SQLite packages found 4 high and
   13 medium defects in code whose suites were green, among them a storage error that deleted
   pending writes and a timeout rule that failed requests that were not slow.

## Tests

- Unit tests use `package:http`'s `MockClient` and pin production behaviour.
- Integration tests run against a private emulator and pin emulator behaviour, with a comment where
  it differs from production.
- Security tests live in `test/security/`, conformance tests in `test/conformance/`.
- Say what was verified where: "passed on the emulator" is not "works in production".
- **A browser leg is the whole test tree**, run on dart2js and on dart2wasm, with VM-only files
  marked `@TestOn('vm')`. Running a chosen list of folders is not a browser leg: the connection's
  own unit tests had never been compiled to JavaScript, and 22 failed on the first full run.
- **No real-time waits under about 100 ms.** A browser clamps nested timers to 4 ms, so short
  waits do not survive it. Drive time with `fake_async`, or use wide margins.
- **Analyze on the lowest supported Dart and on the newest stable**; each reports things the other
  does not. Dart 3.13 reported a Future returned from inside a `try` without `await` in the SQLite
  package, a real defect that 3.11 did not report. Run the suite once on the lowest SDK the
  pubspec declares before claiming it.
- **Windows:** do not shell out to Unix tools in tests (`which`), and do not expect an open file to
  be deletable. A test that stands in for a crashed process by keeping a handle open behaves
  differently there.
- **`flutter test` on a file under `integration_test/` picks a connected device.** A gate that must
  run on the host goes through a wrapper under `test/`; a gate run tried to build for a connected
  phone.
- **Check every fix with a revert.** Break the production code and see the test fail for the stated
  reason; a mutation that does not compile proves nothing. A test for stray files passed with the
  code under test disabled.
- **Benchmarks:** record the power state of the machine (Low Power Mode halves the numbers), compare
  only runs taken in the same state, and report a missed target with the measured cause.

## Packaging and release

- New packages go into `tool/test_all.sh`, the `others` leg of the unit jobs in
  `.github/workflows/ci.yml`, and (Flutter packages) the Flutter job.
- The pure-Dart packages are members of the root pub workspace, with one `pubspec.lock` at the
  root; a Flutter package's `pubspec_overrides.yaml` points at sibling packages. Lockfiles must
  not hold absolute paths.
- Releases are the maintainer's manual step (see AGENTS.md). Do not add a package to
  `release.yml` or `publish.yml` in a feature change.

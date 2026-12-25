# tool/

## The pub workspace

The pure-Dart packages (those of `PACKAGES` in `test_all.sh`) and the pure-Dart examples on the
`^3.8.0` floor are the members of one [pub workspace](https://dart.dev/tools/pub/workspaces), listed
in the root `pubspec.yaml`; each has `resolution: workspace` in its own pubspec.

- Run `dart pub get` once, at the repository root (or in any member: pub finds the root). It
  resolves every member against the others' code, with no `pubspec_overrides.yaml`, and writes the
  one `pubspec.lock` and `.dart_tool/package_config.json` at the root. `dart analyze` and
  `dart test` in a member work as before.
- The committed lock is resolved on the current stable SDK. On Dart 3.8.0 `pub get` re-resolves it
  (sqlite3 2.x and older test tooling); do not commit that.
- A version constraint between two members must accept the other's version in the repository:
  the workspace refuses to resolve otherwise. A breaking bump of a package bumps its dependents'
  constraints in the same change.
- Not members, resolved on their own as before: the Flutter packages and the Flutter examples (a
  Flutter member would make the Dart 3.8.0 leg need the Flutter SDK, and force `flutter_test`'s
  pinned versions on every package); they keep their `pubspec_overrides.yaml`, whose path
  overrides may point at members. Also the examples and tools that need a newer SDK than 3.8
  (`examples/cloud_functions`, `tool/public_api`; one member above the running SDK fails the whole
  workspace), `examples/web_app` (its exact `sqlite3: 2.9.4` would move every member to sqlite3
  2.x), `examples/playground` and `examples/worker_queue` (they take the released packages from
  pub.dev on purpose), `examples/cloud_run_job` (its Dockerfile resolves that folder alone with
  `--enforce-lockfile`, so it keeps its own `pubspec.lock`), `tool/release_plan`, `tool/analytics_probe_test`, `tool/bench` and `dev/`.
  Also `firebase_database/firebase_admin_database_prototype`, a prototype of the Realtime Database
  module for the official Dart Admin SDK (firebase-admin-dart): it is written to move there, so it
  keeps that repository's SDK floor (`^3.9.0`, above the workspace's), lints
  (`dart_flutter_team_lints`) and dependency set, depends on none of our packages and is not
  published (`publish_to: none`).
- The Flutter library packages (`cloud_firestore_dart_platform`, `cloud_firestore_dart_flutterfire`,
  `firebase_auth_dart_platform`, `firebase_auth_secure_storage_flutter`, `firebase_app_identity`, `_flutterfire_app_binding`,
  `firebase_flutter_dart`, `firebase_desktop_dart`, `firebase_database_dart_platform`, `firebase_storage_dart_platform`,
  `google_sign_in_dartio`, `secure_flow_flutter`, `secure_flow_flutter_facebook`, the Data Connect override package
  `firebase_data_connect` (git only, `publish_to: none`) and the other `*_dart_platform` packages) resolve fresh and have no committed `pubspec.lock` (libraries do not
  commit one; `.gitignore` lists them). The apps keep theirs: the root workspace, `examples/`, the
  `example/` apps inside packages and the standalone tools.
- To resolve one member on its own (as `publish_first_version.sh` and the lowest-versions step of
  CI do), give it a `pubspec_overrides.yaml` with `resolution:` and no value, plus path overrides
  for the siblings it needs.

## Scripts

- `test_all.sh [package ...]`: for the packages of `PACKAGES` (secure_flow, firebase_app_dart,
  firebase_auth_providers_dart, cloud_firestore_dart, firebase_storage_dart, firebase_auth_secure_storage_dart and
  others): `dart pub get` (once, at the root, for the members of the pub workspace), `dart analyze lib` (errors and warnings fail it, infos are counted) and `dart test` (only
  `test/unit` for cloud_firestore_dart; all of `test/` for firebase_storage_dart, whose emulator, kit and browser tests
  skip themselves without their environment, for secure_flow_store and firebase_auth_secure_storage_dart, whose
  integration tests against the real secret store skip themselves without `SECURE_FLOW_STORE_INTEGRATION=1` and
  `FIREBASE_AUTH_SECURE_STORAGE_INTEGRATION=1`, for firebase_database_dart,
  whose emulator tests skip themselves without `FIREBASE_DATABASE_EMULATOR_HOST` and whose browser tests run only in a
  browser, and for firebase_database_dart_sqlite, whose `test/readme_snippets_test.dart` compiles the snippets of its
  README into the generated `test/readme`, resolved with `firebase_auth_providers_dart`, `cloud_firestore_dart` and
  `secure_flow` from their sibling directories, for firebase_analytics_dart and firebase_app_check_dart, whose tests use
  `MockClient` or a scripted `http.Client` only, and for firebase_ai_dart, whose tests use `MockClient` and the local
  fake server only). Then, for each example package in `examples/`: `dart pub get` and `dart analyze` of the whole
  package, where any issue, infos included, fails it; their tests are not run, since they need an emulator. Then the
  Flutter packages (`cloud_firestore_dart_flutterfire`, `cloud_firestore_dart_platform`, `firebase_auth_dart_platform`,
  `firebase_storage_dart_platform`, `firebase_database_dart_platform`, `firebase_analytics_dart_platform`,
  `firebase_auth_secure_storage_flutter`, `secure_flow_flutter`, `secure_flow_flutter_facebook`, `firebase_data_connect`): `flutter pub get`,
  `flutter analyze` and `flutter test` (the emulator tests of the Firestore platform package run only with
  `FIRESTORE_EMULATOR_HOST`, those of the Auth one only with `FIREBASE_AUTH_EMULATOR_HOST`, those of the Database one
  only with `FIREBASE_DATABASE_EMULATOR_HOST`); a Flutter example (such as the desktop examples `flutterfire_on_linux`,
  `flutterfire_database_on_linux` and their Windows counterparts) is resolved and analyzed with `flutter`. Without
  `flutter` on the PATH these are skipped, or fail with `TEST_ALL_REQUIRE_FLUTTER=1`. Names select what runs: a package
  name, `examples` for all the examples, or `examples/<name>` for one. `TEST_LOG_DIR` keeps the outputs.
- `gtag_capture.html`, `gtag_capture.md`: a local page that runs gtag.js against a test stream, one button per scenario,
  and the steps to record its requests in the browser's developer tools, for the planned gtag transport
  (`docs/analytics_gtag.md`). Nothing in the repository sends the requests.
- `analytics_probe.dart`: `dart tool/analytics_probe.dart [--yes]` from the repository root sends a few events with a
  self-generated `client_id` to a GA4 web stream named by `GA_MEASUREMENT_ID` and `GA_API_SECRET` (validation server
  first, then `/mp/collect`), to check that Google Analytics reports them, and asks the validation server the open
  questions of `docs/analytics_protocol.md` §10 (the production kit of the Analytics spec); without `--yes` it sends
  nothing. For the maintainer to run with their own property; see `tool/analytics_probe.md`. Its unit tests, with a
  fake validation server and no network, are in `analytics_probe_test/` (`dart pub get && dart test` there).
- `error_reporting_probe.dart`: `dart tool/error_reporting_probe.dart [--yes]` from the repository root sends a set of
  Dart error events, in the two candidate message formats, to Cloud Error Reporting `events:report` of the project in
  `ER_PROJECT_ID`, with an access token (`ER_ACCESS_TOKEN`) or an API key (`ER_API_KEY`), so the console shows how it
  groups and displays Dart traces; without `--yes` it sends nothing. For the maintainer to run with their own project;
  see `tool/error_reporting_probe.md`.
- `check_figures.dart`: `dart tool/check_figures.dart` from the repository root checks the SVG figures of `docs/images/`
  (shared light/dark palette, every colour mapped, contrast); see `docs/images/README.md`.
- `check_xctest_log.sh <log> [Class=N ...]`: fails unless an `xcodebuild test` log has at least one passed test case, no
  failed or skipped one, and `TEST SUCCEEDED` (a run of zero tests prints it too); each `Class=N` also requires at least
  N passed tests of that class (the CI job passes `RunnerTests=21`; raise it when tests are added). Used by the CI job
  `secure-flow-flutter-apple`.
- `check_facebook_manifest.sh <merged AndroidManifest.xml>`: fails unless an app's merged manifest keeps the privacy
  defaults of `secure_flow_flutter_facebook`: no Facebook init provider, no advertising permissions, and
  `com.facebook.sdk.AutoInitEnabled`, `AutoLogAppEventsEnabled`, `AdvertiserIDCollectionEnabled`,
  `AutoLogMetaDataEnabled` and `AutoLogProductImprovementEnabled` false. Used by the CI job
  `secure-flow-flutter-android`.
- `check_web_imports.dart`: `dart tool/check_web_imports.dart <package dir> [entry library...] [--forbid <prefix>...]`
  from the repository root fails when a library meant for the web reaches `dart:io` or `dart:ffi`, following the web
  branch of conditional imports through the package and its dependencies (needs `dart pub get`). Web compilers accept
  those imports, so a web compile does not catch them. Each `--forbid <prefix>` (repeatable, for example
  `--forbid package:grpc/`) also fails on any import or export whose URI starts with that prefix; such a URI is reported
  with its chain and not followed.
- `public_api/`: `dart tool/public_api/bin/check_public_api.dart [--update] [--allowlist <file>] [<package dir>...]`
  from anywhere (after `dart pub get` in `tool/public_api`) scans the exported libraries (`lib/*.dart`, through the
  analyzer's element model) of every Dart package that is published or will be (`defaultPackages` in the script; the
  Flutter packages are not scanned) and fails when a public signature names a type whose name contains `Internal`, a
  constructor named `internal` is public, or a public member, declaration or parameter is annotated `@internal` or
  `@visibleForTesting`. A constructor named `test` or `forTesting` may carry `@visibleForTesting` (the test seam).
  `public_api_allowlist.txt` records the findings that exist (`package|declaration|rule`) so only a new one fails. A
  line that no longer matches anything also fails (the finding was fixed, or the declaration was removed or renamed,
  which is breaking): run `--update`, which rewrites the file, and commit it. The scan fails closed: a package whose
  `dart pub get` fails, an entry library that does not resolve, or an analyzer error in a file under `lib/` (exit 3)
  fails the run, and `--update` then writes nothing. Locally, a package that already has
  `.dart_tool/package_config.json` is not resolved again, so a broken pubspec can pass there; CI checks out fresh, so
  the run fails closed. Known gaps: only the VM branch of a conditional export is scanned, not the web branch, and only
  the members a class declares, not the ones it inherits. The job is not a required check yet. The CI job `public-api`
  runs the scanner's own tests (`tool/public_api/test`, on a fixture package) and the scan, when a change touches a
  package's `lib/` or pubspec, the scanner or the allow-list. `dart doc --validate-links` is not run: it reports the
  repository-relative links of the READMEs as broken (two in `cloud_functions_dart` alone), which a baseline would only
  freeze.
- `publish_first_version.sh <package> [git ref]`: publishes a package to pub.dev by hand from a clean copy of
  `origin/main` (or the ref), with no `pubspec_overrides.yaml` (a member of the pub workspace gets one with only
  `resolution:`, so that it resolves outside the workspace), so its dependencies resolve from pub.dev. It checks the
  `CHANGELOG.md` heading for the pubspec version, runs `pub get` and `pub publish --dry-run` (`flutter pub` for Flutter
  packages), then `pub publish`, which shows the archive and asks y/N. Before that it stops when a dev dependency from
  this repository is not on pub.dev at its pubspec version yet: publish that one first (a later version may go out by
  tag instead; a first version cannot). Use it for the first version of a new package, which pub.dev does not allow
  `publish.yml` to publish; later versions go out by tag. `DRY_RUN=1` stops after the dry run. It uses the pub.dev login of whoever runs it and never reads credentials. `KEEP_OVERRIDE="<package> ..."` is for
  two packages that need each other before either is on pub.dev (`firebase_database_dart` has a dev dependency on
  `firebase_database_dart_sqlite`): the script then exports the whole repository and keeps only the named packages by
  path; it publishes that way only when each named package is a dev dependency, and otherwise only does the dry run.
- `release_plan/`: which published packages changed since their release, so that only those get a tag. From the
  repository root, `dart tool/release_plan/bin/release_plan.dart [--ref <ref>] [--json]` (no `pub get`: it uses
  `dart:io` and `dart:convert` only, and reads version constraints with its own `lib/semver.dart`; default ref `HEAD`, `--ref origin/main` after a `git fetch --tags`) reads every
  `<folder>/<package>/pubspec.yaml` at the ref that has a version and no `publish_to: none` (not `examples/`, `dev/`,
  `tool/`, nor the names listed in `notReleasedFromHere`, which belong to another publisher on pub.dev) and prints one row per package: the latest version on pub.dev
  (`https://pub.dev/api/packages/<name>`, a 404 is "not on pub.dev"), the pubspec version, the published files changed
  since that release (with how many are under `lib/`), the suggested next version and the base. The base is the
  `<package>-v<version>` tag of the pub.dev version (read from git, offline); without that tag, the version was
  published by hand, maybe from a later commit than the one that set the version, so the base is the archive of that
  version on pub.dev (`https://pub.dev/api/archives/<name>-<version>.tar.gz`, downloaded into a temporary folder,
  extracted with `tar` and deleted; "pub.dev archive" in the table). When pub.dev has no archive, the base is the commit
  that last set `version: <that>` in the pubspec.
  The compared files are what pub publishes: `lib/`, `bin/`, `example/`, `pubspec.yaml`, `README.md`, `CHANGELOG.md`,
  `LICENSE` and `NOTICE`, minus what pub leaves out: any path with a segment that starts with a dot
  (`example/.gitignore`, `example/gcp/.firebaserc`), and what a `.pubignore` of the package or of a folder in it
  leaves out (such as `example/README.md`), or a `.gitignore` in a folder without a `.pubignore`; the rules of a nested
  file apply below its folder. `CHANGELOG.md`, and a `pubspec.yaml` whose only changes are the `version:`
  and `resolution:` lines, are listed in the JSON as bookkeeping but do not count as a change (`resolution: workspace`
  only matters inside this repository). The suggestion comes from the unreleased
  section of the CHANGELOG (`## Unreleased`, `## (unreleased)`, `## x.y.z (unreleased)`, or, once the pubspec is
  ahead of pub.dev, `## <pubspec version>`): a line that starts with `Breaking` (`- **Breaking:**`, `### Breaking
  changes`; not `### Breaking (unreleased API)`) is breaking, one that mentions a deprecation is a deprecation, and an
  `### Added` heading or an entry that starts with `New`/`Add` or says a type `gains` a member is new API; anything
  else is a fix. Versions follow `docs/support_policy.md`: before 1.0 a breaking change gives `0.(y+1).0` and
  everything else `0.y.(z+1)`; from 1.0 on major, minor (deprecation, new API) and patch. The notes under the table name
  the line that decided, a package that changed but has no unreleased section, and one with an unreleased section but
  no change. `--check-tag <package>-v<version>` exits 1 when the version is not the pubspec version at the ref or when
  nothing to release changed since the version on pub.dev (a package not on pub.dev passes); `publish.yml` runs it
  before every publish. Exit codes: 0 done, 1 the tag failed, 2 an error (git, pub.dev, an unknown package). The tests
  (`cd tool/release_plan && dart pub get && dart test`) use fakes for git and pub.dev; the CI job `release-plan` runs
  them.
- `release_plan/bin/release_round.dart`: a release round with one confirmation. From the repository root,
  `dart tool/release_plan/bin/release_round.dart [--dry-run] [--yes] [--from <package>] [--skip <package>]...
  [--ref <ref>]` (no `pub get`; it needs `git` and an authenticated `gh`, and reads no secret). It fetches the tags, then:
  - **What is released.** Every package of release_plan's list whose pubspec version at the target commit is not on
    pub.dev (`https://pub.dev/api/packages/<name>`, all versions). A package already on pub.dev at that version is
    left out, which is what makes a stopped round resumable. A package not on pub.dev at all is left out with a note
    (its first version goes out by `publish_first_version.sh`), and a package with changes but an unchanged pubspec
    version is named in a note.
  - **One commit.** Every tag of the round points at the same commit, `origin/main` unless `--ref` says otherwise. The
    round refuses a commit that is not on `origin/main`, or whose latest `ci.yml` run for a push to main has not
    succeeded.
  - **Order.** From the pubspecs at that commit: a package comes after a package of the round in its
    `dependencies` or `dev_dependencies` when its constraint on it (`^x.y.z`, `'>=a <b'`, an exact version, or the
    `version:` of a dependency map) is met by no version already on pub.dev, retracted versions not counted (pub resolves dev dependencies when it
    publishes, so a dev dependency on an unpublished version blocks too, as `firebase_storage_dart_platform` needing
    `cloud_firestore_dart_flutterfire` 0.1.3 did). A constraint that a published version meets orders nothing: pub
    resolves it today, so two packages that need each other (`cloud_firestore_dart_flutterfire` and
    `firebase_auth_dart_platform`, `firebase_database_dart` and `firebase_database_dart_sqlite`) publish in either order
    as long as each one's constraint is met on pub.dev. A constraint the script cannot read counts. Ties go by name. A
    cycle that pub.dev cannot meet fails the round and names it. A package that needs one not on pub.dev at all fails
    too. A dev dependency on a package of the round orders it even when pub.dev meets its constraint, so that every
    package of the round can also be published by hand (`publish_first_version.sh` resolves dev dependencies from
    pub.dev, together with the rest of the round: `cloud_functions_dart_platform` failed by hand while its dev
    dependency `firebase_auth_dart_platform` 0.3.2 was not out). A cycle through a dev dependency
    (`cloud_firestore_dart_flutterfire` and `firebase_auth_dart_platform`) is no problem: a tag publish resolves dev
    dependencies inside the repository. The order drops one dev edge of the cycle, at a package on it, and says so in a
    note, naming that package, which then can only go out by tag.
  - **Checks before any tag**, all listed together, for each package: its folder is in the `for candidate in` list of
    `publish.yml` (or the publish job fails with "No publishable package is named ..."); release_plan's
    `--check-tag <package>-v<version>` passes (the pubspec version, and changes to release); `CHANGELOG.md` has a
    `## <version>` heading that no longer says `(unreleased)`, and its section does not hold bump.dart's placeholder
    `- TODO: describe this release.`; every `packageVersion`, `sdkVersion` or `clientVersion` constant of `lib/` (such as
    `lib/src/version.dart`, cloud_firestore_dart's `core/version.dart`, firebase_auth_providers_dart's
    `firebase_auth.dart`) holds the pubspec version; no string literal in `lib/` still holds the previous version
    (the latest on pub.dev) as a whole version (`'0.3.3'`, `'Dart/DartCore/0.3.3/...'`; not comments, not `0.3.31`
    or `0.3.3-dev.1`), with its file and line; a line that must keep it says `// release-round: ignore`; and the tag is
    not on the remote at another commit. A tag already on the remote at this commit (a round that stopped) is not
    pushed again.
  - **Automated publishing, a guess.** pub.dev does not show a package's admin settings, so the plan names, in a note,
    the packages of the round whose latest pub.dev version has no `<package>-v<version>` tag in the repository: that
    version was published by hand, and automated publishing may not be on for it yet (step 3 of "Owner setup, once").
    Check them before tagging. When a publish run fails and its log (`gh run view --log-failed`) says "publishing from
    GitHub is not enabled", the stop message also prints the command that publishes that version by hand from the
    round's commit, `CONFIRM=publish tool/publish_first_version.sh <package> <commit>`.
  - **Confirmation.** It prints the commit, the CI run, the tags in order (with what each waits for), the notes and the
    checks, then asks once: type `yes` (or pass `--yes`). `--dry-run` stops after the plan and pushes nothing; exit
    code 1 when a check fails.
  - **The round.** For each package in order: push the tag `<package>-v<version>` at the commit (`git push origin
    <commit>:refs/tags/<tag>`, no local tag), wait for that tag's "Publish to pub.dev" run on that commit (`gh run list
    --workflow publish.yml`, then `gh run view` every 15 s; up to 5 minutes for it to start and 45 to complete), then
    wait until pub.dev lists the version (up to 10 minutes, the delay pub.dev warns of). Only then the next tag.
  - **When it stops.** At the first run that fails or times out, or a version pub.dev does not list in time, it prints
    the package, the run URL and how to resume: when the cause is outside the commit, fix it, `gh run rerun <id>
    --failed`, then run the same command with `--from <package>` (the script finds the tag on the commit and waits for
    its run); when the fix needs a commit, an admin deletes the tag, the fix is merged, CI passes on main, and the same
    command runs on the new main. Packages already on pub.dev are skipped either way. `--from` refuses to leave out a
    package that a later one needs and that is not on pub.dev yet.
  - **Skipping a package.** `--skip <package>` (repeatable) leaves that package out of the round, wherever it is in the
    order; the plan lists the skipped packages under "Skipped (--skip)", and the resume command of a stopped round
    keeps the `--skip` options. Like `--from`, it is refused when a package left in the round needs the skipped one
    (by the rule of **Order**: its constraint is met by no version on pub.dev), and when the name is not a package of
    the repository or not in this round.
  - Exit codes: 0 done (or a dry run that passed, or nothing to release), 1 a check, the confirmation or a publish
    failed, 2 an error (git, gh, pub.dev). The tests (`test/release_round_test.dart`, with the release_plan tests) use
    fakes for git, gh, pub.dev and the clock: no network, no tags.
  - **Owner setup, once.** The gate is the tag push, not an approval per package. The script cannot check these
    settings: they are on GitHub and on pub.dev, not in the repository.
    1. The `pub.dev` environment. On GitHub, the repository's **Settings** > **Environments** > **pub.dev**:
       - under **Deployment protection rules**, clear **Required reviewers**, then **Save protection rules**;
       - under **Deployment branches and tags**, choose **Selected branches and tags**, then **Add deployment branch or
         tag rule**: **Ref type** `Tag`, **Name pattern** `*-v*`, **Add rule**. Remove any branch rule from the list, so
         that only those tags can use the environment.
    2. A tag ruleset, so that only admins create or delete release tags. **Settings** > **Rules** > **Rulesets** >
       **New ruleset** > **New tag ruleset**:
       - **Ruleset name** `release tags`, **Enforcement status** `Active`;
       - **Bypass list**: **Add bypass** > **Repository admin**, set to **Always allow**;
       - **Target tags**: **Add target** > **Include by pattern** > `*-v*`;
       - **Rules**: check **Restrict creations**, **Restrict updates** and **Restrict deletions** (keep **Block force
         pushes**);
       - **Create**.
    3. Every package of a round has pub.dev's automated publishing on, with its own tag pattern. On pub.dev, the
       package's **Admin** tab > **Automated publishing** > **Enable publishing from GitHub Actions**: **Repository**
       `long1eu/firebase_dart_sdk`, **Tag pattern** `<package>-v{{version}}` (for example
       `cloud_firestore_dart-v{{version}}`), **Require GitHub Actions environment** checked with **Environment**
       `pub.dev`; **Update**. pub.dev offers this only once the package exists, so a new package gets it after its first
       version by hand. A package without it fails its publish run (pub.dev refuses the token); the round then stops
       there and the earlier packages stay published.
- `release_plan/bin/bump.dart`: prepares the version bump of a release in the working tree. From the repository root,
  `dart tool/release_plan/bin/bump.dart [--dry-run] [<package>[=<version>] ...]` (no `pub get`). Without names it
  takes every package that release_plan (at `HEAD`, so before more CHANGELOG edits) finds changed, with the version it
  suggests; a name takes that package, and `<package>=<version>` gives the version. For each one it sets `version:`
  in `pubspec.yaml`; renames the top `## Unreleased` heading of `CHANGELOG.md` (or `## (unreleased)`, `## x.y.z
  (unreleased)`, `## <version> (unreleased)`) to `## <version>`, or, without one, adds `## <version>` with the placeholder entry `- TODO: describe
  this release.` and warns, every run, until the entry is written; updates each `packageVersion`, `sdkVersion` or
  `clientVersion` constant of `lib/` that holds the old version (the pubspec's or pub.dev's;
  `'Dart/DartCore/0.4.4/FirebaseCore-dart'` becomes `.../0.4.5/...`); and in every `pubspec.yaml` of the repository
  (workspace members, Flutter packages, examples), raises a `dependencies` or `dev_dependencies` constraint on the
  package that allows the old version but not the new one (a breaking bump), keeping its form: `^0.4.2` becomes `^0.5.0`, an
  exact version the new one, `'>=0.2.0 <0.4.0'` becomes `'>=0.4.0 <0.5.0'`. A constraint that already left out the old
  version (a dependent that stayed behind on purpose) is left as is, with a warning. A published dependent (no
  `publish_to: none`) is always raised: its users need the new range, and the round publishes it after the
  dependency. An unpublished one is raised when it resolves the package from this repository: a workspace member
  (`resolution: workspace`) or a `dependency_overrides` entry for it in its pubspec or `pubspec_overrides.yaml`. One
  that takes it from pub.dev (`examples/playground`, `examples/worker_queue`, `examples/flutter_web_two_users`) is
  named in a note and left as is. A published dependent whose `dependencies` constraint was raised gets a patch bump in
  the same run (unless it is a target already; when its pubspec is already ahead of pub.dev, that version), with the
  entry `- Requires <package> <range>.` in its `## <version>` section and its version constants, so that its users can
  take the new version; the summary lists these bumps. It prints every file it changed and what changed in it. A second run changes nothing. `--dry-run` prints the same and writes nothing. The tests are
  `test/bump_test.dart`.
- `print_test_failures.sh <log>`: the failed tests of a `dart test --reporter expanded` log with the first lines of each
  error; the test scripts call it on failure. The scripts name the expanded reporter because `dart test` switches to its
  `github` reporter under GitHub Actions.
- `start_emulator.sh`, `stop_emulator.sh`: run the Firestore emulator on 127.0.0.1:8080 (project `demo-test`). The
  Firebase CLI is installed locally in `.emulator/` (git-ignored):
  `mkdir -p .emulator && cd .emulator && npm init -y && npm install firebase-tools`. Override the location with
  `EMULATOR_DIR`. Java is required; the emulator JAR downloads on first start.
- `test_integration.sh [standard|enterprise|both] [dart test arguments...]`: run the cloud_firestore_dart integration
  tests against emulators that are already running (it never starts or stops one).
  - `standard` (default): `test/integration` against the Standard edition emulator (`FIRESTORE_EMULATOR_HOST`, default
    127.0.0.1:8080).
  - `enterprise`: `test/integration` against the Enterprise edition emulator (`FIRESTORE_ENTERPRISE_EMULATOR_HOST`,
    default 127.0.0.1:8181), then `test/integration_enterprise`.
  - `both`: one after the other. Extra arguments replace the default paths, e.g.
    `tool/test_integration.sh enterprise test/integration/firebase/firestore/query_test.dart`.
  - `--transport=webchannel` (after the edition): run the same tests over the web transport (REST and WebChannel through
    `dart:io` HTTP) instead of gRPC, still on the VM. The standard suite passes over it against emulator v1.22.0, with
    the same counts as over gRPC. `--transport=webchannel-longpolling` does the same with the streams in long polling
    mode. In these runs the Firestore Lite tests (`test/integration/firebase/firestore/lite_test.dart`) use the
    transport the lite library has on the web (REST only, `rest_transport.dart`); `FIRESTORE_TEST_TRANSPORT=rest`
    selects it for that file alone.
  - The full output of each run goes to `TEST_LOG_DIR` (default: a new temp dir); the script prints the failed tests and
    a summary and exits non-zero on failure.
- By hand, from `cloud_firestore/cloud_firestore_dart`:
  `FIRESTORE_EMULATOR_HOST=127.0.0.1:8080 dart test test/integration`.
- `start_storage_emulator.sh [port]`, `stop_storage_emulator.sh [port]` (default 9299; the CLI's own 9199 is refused,
  like 8080, 8181, 9099, 4400 and 4500): run a private Firebase Storage emulator (project `demo-test`) through the
  Firebase CLI, with its own pid file, log, hub (port + 1) and logging (port + 2) ports.
  - Each emulator gets its own `TMPDIR` (`.emulator/tmp_<port>`): the emulator wipes `$TMPDIR/firebase/storage/blobs` on
    start, which would break other running Storage emulators.
  - Two buckets: `demo-test.appspot.com` with open rules (`tool/storage_emulator/open.rules`) and
    `demo-test-auth.appspot.com` whose rules (`tool/storage_emulator/auth.rules`) need a signed-in user (`users/<uid>/`
    only for that user, `shared/` for any user), for the 403 tests. Any other bucket answers 403 ("no loaded ruleset").
    The data is in memory and is lost when the emulator stops.
  - The CLI is found as for the Auth emulators (`FIREBASE_CLI`, `.emulator/node_modules`, the PATH). The script refuses
    to start when `cloud-storage-rules-runtime-v*.jar` is not in `~/.cache/firebase/emulators` (run
    `firebase setup:emulators:storage` once), so nothing is downloaded. `STORAGE_HUB_PORT` and `STORAGE_LOGGING_PORT`
    move the two extra ports. The start script prints `export FIREBASE_STORAGE_EMULATOR_HOST=127.0.0.1:<port>`.
  - The stop script signals (SIGINT) only the recorded pid, and only while it still is that firebase process.
- `start_functions_emulator.sh [port]`, `stop_functions_emulator.sh [port]` (default 9501; the CLI's own 5001 is
  refused, like 8080, 8181, 9099, 9199, 4400 and 4500): run a private Firebase Functions emulator (project
  `demo-functions`, region `us-central1`) with the fixture functions of `tool/functions_emulator/functions` (echo, the
  server's view of the caller, every error code, slow calls, streams with chunks, errors and heartbeats, 64-bit
  wrappers). It needs Node 22, firebase-tools (15.18.0 is the version the fixture was measured with) and the fixture's
  packages: `npm ci --prefix tool/functions_emulator/functions`. The script refuses to start without them, writes its
  configuration to `tool/functions_emulator/functions_emulator_<port>.json` (git-ignored), has its own pid file, log,
  hub (`FUNCTIONS_HUB_PORT`, default port + 1) and logging (`FUNCTIONS_LOGGING_PORT`, default port + 2) ports, and
  counts the emulator as ready only when the fixture's `echo` answers 200. It prints
  `export FIREBASE_FUNCTIONS_EMULATOR_HOST=127.0.0.1:<port>`.
  - The CLI is found as for the Storage emulator (`FIREBASE_CLI`, `.emulator/node_modules`, the PATH). The stop script
    signals (SIGINT) only the recorded pid, and only while it still is that firebase process.
- `verify_production_functions/run.sh` runs `cloud_functions/cloud_functions_dart/tool/verify_production.dart`, the
  checks of `cloud_functions_dart` against the fixture functions: `--backend=emulator` against the Functions emulator
  (needs `FIREBASE_FUNCTIONS_EMULATOR_HOST`), `--backend=production` against a real project (needs `--yes`, the fixture
  functions deployed by the project's owner, and a project id, app id and API key). Its README lists the twelve checks.
- `test_browser_functions.sh <dart2js|dart2wasm>` runs the whole test tree of `cloud_functions_dart` in headless Chrome
  with `-j 1` and the given compiler (the `@TestOn('vm')` files are skipped; `test/browser` holds the tests that call
  the emulator), against a private Functions emulator on 9501 (`FUNCTIONS_PORT`). It writes the port to
  `test/browser/emulator_port.txt` (git-ignored; the tests read it), starts the emulator with
  `start_functions_emulator.sh` when nothing answers on the port and stops it again at the end, and removes the port
  file also after a failure. It exits non-zero if the run fails.
- CI job `functions` ("Functions emulator integration tests"): starts `start_functions_emulator.sh 9501` with the
  fixture's packages (`npm ci --prefix tool/functions_emulator/functions`, firebase-tools 15.18.0), runs
  `test/integration` of `cloud_functions_dart` with `FIREBASE_FUNCTIONS_EMULATOR_HOST=127.0.0.1:9501` (a skipped test
  fails the step), then `verify_production_functions/run.sh --backend=emulator`, then on Flutter 3.44.9
  `test/emulator_test.dart` of `cloud_functions_dart_platform` with the same variable (a skipped test fails the step);
  it runs when a change touches `cloud_functions/`, the transport package, `firebase_app_dart`'s `lib/`, the
  Functions scripts, `ci.yml` or `.github/actions/`.
- CI job `functions-browser` ("Functions tests in Chrome (dart2js and dart2wasm)"): checks that the main library imports
  neither `dart:io` nor `dart:ffi`, then runs `test_browser_functions.sh dart2js` and
  `test_browser_functions.sh dart2wasm`; same path filter as `functions`.
- `test_flutterfire_database_gate.sh [--dry-run] [--device <id>]`: the acceptance gate of
  `firebase_database_dart_platform`: FlutterFire's own `firebase_database` example integration tests (77) against the
  shim and the Realtime Database emulator. `FLUTTERFIRE_DIR` names a FlutterFire checkout at the pinned commit
  (`6a80b1b5`); the script copies the example and FlutterFire's `.github/workflows/scripts/database.rules.json` into a
  temporary directory (the checkout is never changed), patches the copy (drops `resolution: workspace`, pins
  `firebase_database` 13.1.0 and adds the shim by path; a `databaseURL` in `firebase_options.dart` and a Linux case in
  `DefaultFirebaseOptions`; a `gate_test.dart` that sets the target platform to Linux and calls
  `FirebaseDatabaseDart.use(useDartCore: true)` before FlutterFire's `main`; a `linux/` folder from `flutter create`),
  patches the suite's hard-coded `const emulatorPort = 9000` to `GATE_DATABASE_PORT` (default 9100;
  `start_database_emulator.sh` refuses the CLI's 9000), starts the emulator there with `start_database_emulator.sh`,
  loads the rules into the namespace `flutterfire-e2e-tests-default-rtdb` over the emulator's REST API, runs
  `flutter test test/gate_test.dart` on the host test runner (`flutter test integration_test/gate_test.dart -d <id>`
  with `--device`) and fails on a failed test or on a skip count other than `EXPECTED_SKIPS` (default 1, as measured on
  the host test runner). `--dry-run` prints every step and file and changes nothing. The copy is kept when the gate
  fails.
- `start_database_emulator.sh [port]`, `stop_database_emulator.sh [port]` (default 9100; the CLI's own 9000 is refused,
  like 8080, 8181, 9099, 9199, 4400 and 4500): run a private Firebase Realtime Database emulator (project `demo-test`)
  through the Firebase CLI, with its own pid file, log, hub (`DATABASE_HUB_PORT`, default port + 100) and logging
  (`DATABASE_LOGGING_PORT`, default port + 200) ports.
  - Rules: `tool/database_emulator/open.rules` (every read and write allowed) unless `DATABASE_RULES=<file>` names
    another rules file. The file applies to the project's own namespace `demo-test-default-rtdb` only (measured:
    `demo-test` and every other namespace start open); replace the rules of any namespace while it runs with
    `PUT /.settings/rules.json?ns=<namespace>` and the header `Authorization: Bearer owner`.
  - The emulator creates any namespace on first use (`?ns=<name>` on REST and WebSocket) and keeps them apart. The JS
    SDK's default namespace is `<project>-default-rtdb`.
  - The CLI is found as for the Storage emulator (`FIREBASE_CLI`, `.emulator/node_modules`, the PATH). The script
    refuses to start when `firebase-database-emulator-v*.jar` is not in `~/.cache/firebase/emulators` (run
    `firebase setup:emulators:database` once).
  - The stop script signals (SIGINT) only the recorded pid, and only while it still is that firebase process.
- `start_data_connect_emulator.sh [port]`, `stop_data_connect_emulator.sh [port]` (default 9499; the CLI's own 9399 is
  refused, like 8080, 8181, 9000, 9099, 9199, 4400, 4500 and 5432): run a private Firebase Data Connect emulator
  (project `demo-test`) through the Firebase CLI, with its own pid file and log. One port serves REST, gRPC (plaintext
  only) and WebSocket. The script returns only when a REST `executeQuery` of `ListItems` answers 200 (the port answers a
  few seconds earlier, before the connector is served), and fails after 120 s.
  - `DATA_CONNECT_FIXTURE` (another fixture directory), `DATA_CONNECT_READY` (`location/service/connector/query` of it)
    and `DATA_CONNECT_READY_VARIABLES` (that query's variables) serve another fixture; the README of
    `verify_production_data_connect` has the values for its own. They are asked as a made-up signed-in user.
  - Four ports, all checked free before the start: the emulator (port), the hub (port + 100, `DATA_CONNECT_HUB_PORT`),
    logging (port + 200, `DATA_CONNECT_LOGGING_PORT`) and the embedded PGLite database (port + 300,
    `DATA_CONNECT_POSTGRES_PORT`, written as `emulators.dataconnect.postgresPort`; the CLI's own is 5432). The UI is
    off.
  - The script writes a `firebase.json` of its own into `EMULATOR_DIR` whose `dataconnect.source` is the fixture
    `tool/data_connect_emulator/dataconnect/`: service `test-service` in `us-central1`, connector `test-connector`, a
    schema with one table (`Item`), the queries `ListItems` (public) and `MyItems` (signed-in user), and the mutations
    `CreateItem` and `DeleteItem` (public). The emulator writes its compiled schema into
    `tool/data_connect_emulator/dataconnect/.dataconnect/` (git-ignored). The data is lost when the emulator stops.
  - The CLI is found as for the Database emulator (`FIREBASE_CLI`, `.emulator/node_modules`, the PATH). The script
    refuses to start when `~/.cache/firebase/emulators` does not hold the version of `dataconnect-emulator-*` that this
    CLI runs (run `firebase setup:emulators:dataconnect` with it once), so the script never starts a download. The cache
    holds one version: another CLI, also one that deploys, replaces it. No Java is needed. The start
    script prints `export FIREBASE_DATA_CONNECT_EMULATOR_HOST=127.0.0.1:<port>`.
- `bench_storage.sh [upload_benchmark.dart options]`: starts a private Storage emulator on 9480 (hub 9580, logging
  9680), runs `firebase_storage/firebase_storage_dart/benchmark/upload_benchmark.dart --backend=emulator` with the given
  options (object sizes, chunked or single-request, added latency and bandwidth through a local proxy, concurrent
  uploads) and stops the emulator, also on failure. It prints a Markdown table and writes JSON to `benchmark/results/`
  (git-ignored). See `firebase_storage/firebase_storage_dart/benchmark/README.md`.
- `start_enterprise_emulator.sh`, `stop_enterprise_emulator.sh`: run a second Firestore emulator in **Enterprise
  edition** on 127.0.0.1:8181 (project `demo-test`), next to the standard one.
  - It runs the emulator JAR directly (`java -jar ... --database-edition enterprise`), without the Firebase CLI. The JAR
    is the newest `cloud-firestore-emulator-v*.jar` in `~/.cache/firebase/emulators` (the CLI downloads it on the first
    start of the standard emulator, or with `firebase setup:emulators:firestore`); set `FIRESTORE_EMULATOR_JAR` to use
    another one.
  - `ENTERPRISE_EMULATOR_PORT` changes the port, `EMULATOR_DIR` the directory of `enterprise_emulator.pid` and
    `enterprise_emulator.log` (default `.emulator/`).
  - The pid file holds the pid of that java process. The stop script signals only that pid, and only after checking that
    it still is a Firestore emulator started with `--database-edition enterprise`; it never touches the standard
    emulator. The start script refuses to start when the port is already taken by something else.
- Enterprise tests: `FIRESTORE_ENTERPRISE_EMULATOR_HOST=127.0.0.1:8181 dart test test/integration_enterprise` from
  `cloud_firestore/cloud_firestore_dart`. Without the variable they are skipped (with a reason). Tests that compare the
  two editions also need `FIRESTORE_EMULATOR_HOST`.
- Environment variables read by the tests (`cloud_firestore/cloud_firestore_dart/test/util/test_backend.dart`):

  | Variable | Meaning | | --- | --- | | `FIRESTORE_EMULATOR_HOST` | `host:port` of the standard emulator. When set it
  always wins over a real project. | | `FIRESTORE_ENTERPRISE_EMULATOR_HOST` | `host:port` of the Enterprise edition
  emulator, for `test/integration_enterprise`. | | `FIRESTORE_EMULATOR_EDITION` | `standard` or `enterprise`: the
  edition of the emulator behind `FIRESTORE_EMULATOR_HOST`. `test_integration.sh` sets it; with `enterprise` the tests
  of the standard suite whose expectations only hold for the Standard edition are skipped. Unset, the edition is
  Enterprise exactly when both host variables name the same emulator. | | `FIRESTORE_TEST_PROJECT_ID` | Opt-in: run the
  integration suite against this real Firebase project (only while `FIRESTORE_EMULATOR_HOST` is unset). | |
  `FIRESTORE_TEST_DATABASE_ID` | Optional database id in that project (default `(default)`). | |
  `GOOGLE_APPLICATION_CREDENTIALS` | Standard Application Default Credentials variable: path of a service-account key
  file used for the real project. Without it the gcloud application-default credentials are used. |

  The real-project mode is described in the Testing section of `cloud_firestore/cloud_firestore_dart/README.md`. It is
  never used unless you set `FIRESTORE_TEST_PROJECT_ID`.
- The standard suite on the Enterprise edition emulator (v1.22.0): everything passes except the tests listed below,
  which `tool/test_integration.sh enterprise` skips with a reason (behaviour differences of the edition, or emulator
  bugs):

  | Difference on Enterprise | Tests skipped | | --- | --- | | Equality filters (`in`, `array-contains`,
  `array-contains-any`) match `null` and `NaN`; on Standard they never do. | `query_test`: `testQueriesCanUseInFilters`,
  `testQueriesCanUseArrayContainsFilters`, `testQueriesCanUseArrayContainsAnyFilters` | | `sum` over no documents is
  `null`, not `0`. | `aggregation_test`: `testPerformsSumAndAverageOverZeroDocuments`; `composite_index_query_test`:
  `testPerformsAggregationWhenUsingArrayContainsAnyOperator` | | An aggregation covers every document of the query;
  Standard only aggregates over the documents that have all the aggregated fields. | `lite_test`:
  `performs aggregations on documents with all aggregated fields using getAggregationFromServer` | | No limit of 5
  aggregations per query. | `aggregation_test`: `testCannotPerformMoreThanMaxAggregations` | | An integer `sum` that
  overflows 64 bits (also only while accumulating) fails with `INVALID_ARGUMENT: Long overflow`; Standard returns a
  double. | `aggregation_test`: `testPerformsSumThatOverflowsMaxLong`, `testPerformsSumThatIsNegative`,
  `testPerformsSumThatCanOverflowIntegerValuesDuringAccumulation` | | Emulator bug: a Listen with `!=` or `not-in` on
  the document id fails with `__key__ filter value must be a Key`, although the client sends a reference value and the
  identical query succeeds with RunQuery on the same emulator (and with Listen on the Standard one). | `query_test`:
  `testQueriesCanUseNotEqualFiltersWithDocIds`, `testQueriesCanUseNotInFiltersWithDocIds` |

  The first four rows are pinned by `test/integration_enterprise/edition_differences_test.dart`. All of this was
  observed with the emulator only, not with a production Enterprise database. The JS SDK skips its counterparts of rows
  1 to 3 on Enterprise (`it.skipEnterprise`); it has no counterpart of row 4 with real 64-bit integers.
- **Web transport and the emulator.** Browser tests and `--transport=webchannel*` runs go to a private emulator, never
  to the shared one on 8080:
  - `start_private_emulator.sh [port]` / `stop_private_emulator.sh [port]` (default 8090) run the emulator JAR in
    Standard edition with their own pid file and log. `test_integration.sh --transport=webchannel*` defaults to
    127.0.0.1:8090, and the browser tests are compiled for that port.
  - `build_web_test_assets.sh` fetches or builds the files the browser tests load at run time and that are not in the
    repository: `test/browser/sqlite3.wasm` (downloaded, accepted only with the sha256 pinned in the script) and
    `test/browser/crash/crash_worker.js` (compiled with `dart compile js -O1`, rebuilt when its sources changed).
    `test_browser.sh` and `test_unit_browser.sh` call it; new assets go there as one more section.
  - `test_unit_browser.sh` runs the unit tests of the SQLite layer
    (`test/unit/firebase/firestore/local/sqlite_*_test.dart`) in Chrome with dart2js, on the WebAssembly build of
    SQLite; no emulator. Four files are left out, with the reason in the script: two import `dart:io`, and
    `sqlite_field_index_manager_test.dart` and `sqlite_lru_garbage_collector_test.dart` each have one test that fails
    with dart2js.
  - `test_browser.sh [dart2wasm|dart2js|both]` runs `test/browser` in Chrome with `-j 1` and starts (and stops) the
    private emulator if needed, and the Auth emulator with the rules emulator of `start_auth_emulators.sh` on 9297 and
    8297 (`AUTH_EMULATOR_PORT`, `AUTH_RULES_EMULATOR_PORT`) for `web_two_users_test.dart`, whose addresses it writes to
    `test/browser/auth_emulators.txt` (git-ignored); without a firebase CLI that test skips itself.
    `FIRESTORE_EMULATOR_PORT=<port>` picks another private emulator than 8090; the script writes it to
    `test/browser/emulator_port.txt` (git-ignored), which the tests read at run time
    (`test/browser/emulator_port.dart`), since a browser test cannot read the environment and `dart test` cannot pass
    defines. It passes the test files in name order (`web_persistence_reload_2_read_test.dart` must load after
    `..._1_write_test.dart`) and downloads `test/browser/sqlite3.wasm` for the persistence tests: the asset of the
    `sqlite3-<version>` release of `simolus3/sqlite3.dart` for the version in `pubspec.lock`, accepted only with the
    sha256 pinned in the script (update `SQLITE3_WASM_VERSION` and `SQLITE3_WASM_SHA256` together when the dependency
    moves; `SQLITE3_WASM=<file>` uses a local file instead). The persistence tests (`web_persistence*_test.dart`) need
    `test/browser/sqlite3.wasm`, the WebAssembly build of the resolved `sqlite3` version from the releases of that
    package (not in the repository); without it they skip themselves with a reason.
    `web_persistence_reload_2_read_test.dart` has to be loaded after `web_persistence_reload_1_write_test.dart` in the
    same run: pass the files in that order (the runner keeps the order of its arguments, not of a directory), otherwise
    the second one skips itself with a reason. `web_persistence_crash_test.dart` (300 kills of a worker in the middle of
    its writes, about 45 s) also needs `test/browser/crash/crash_worker.js`, compiled by `tool/build_web_test_assets.sh`
    (which `test_browser.sh` runs; the file is git-ignored and includes the example opener, so it is rebuilt every
    time), and its IndexedDB variant only runs with `-c dart2js`: under dart2wasm it skips itself with a reason. Its
    OPFS variant (300 more kills, the database in OPFS through `test/browser/opfs/sqlite_opfs_worker.js`, compiled by
    the same script) runs with both compilers; `web_persistence_opfs_test.dart` needs that worker too. The SQLite-backed
    unit tests (`test/unit/firebase/firestore/local/sqlite_*_test.dart` and the other tests on `DatabaseMock`) run in
    Chrome too, `dart test -p chrome -c dart2js <files>`, through `test/util/sqlite3_database_web.dart` (the WebAssembly
    SQLite on an in-memory file system); they need the same `sqlite3.wasm`.
  - `test_browser_storage.sh [dart2wasm|dart2js|both] [dart test arguments...]` runs
    `firebase_storage/firebase_storage_dart/test/browser` in Chrome, or in the browser of `TEST_BROWSER` (`chrome`,
    `firefox` or `safari`; Safari only with dart2js), with `-j 1` and both compilers by default, against a private
    Storage emulator on 9385 (`STORAGE_EMULATOR_PORT`; hub and logging take the next two ports). It starts the emulator
    with `start_storage_emulator.sh` if none answers and stops it again at the end, and writes the port to
    `test/browser/emulator_port.txt` (git-ignored) for the tests, as `test_browser.sh` does. The tests
    (`@TestOn('browser')`, tag `browser`, see the package's `dart_test.yaml`) use the client over `package:http`'s
    `BrowserClient` (fetch): putData, getData, getMetadata, list, delete, and `storage_cors_test.dart`, which checks that
    `X-Goog-Upload-Status`, `-URL` and `-Size-Received` of the resumable start and query answers are readable from JS
    (the emulator lists the `x-goog-upload-*` headers in `Access-Control-Expose-Headers`; the JS SDK reads exactly those
    three, and production's firebasestorage.googleapis.com exposes them too, so a client that works here works there;
    not re-checked against production). `storage_resumable_web_test.dart` is skipped with a reason until the resumable
    upload is merged. Without Chrome or the firebase CLI the script fails; it needs the storage rules runtime in
    `~/.cache/firebase/emulators` (see `start_storage_emulator.sh`).
  - `test_browser_remote_config.sh <dart2js|dart2wasm>` runs `test/browser` of `firebase_installations_dart` and of
    `firebase_remote_config_dart` in headless Chrome with `-j 1` and the given compiler. It runs `dart pub get` in both
    packages, starts `remote_config_fake_server.dart` on a port the system picks, writes the port to
    `test/browser/server_port.txt` in both packages (git-ignored; the tests read it), and stops the server and removes
    the files when it ends, also after a failure. It exits non-zero if either run fails.
  - `remote_config_fake_server.dart` is the loopback server of those tests
    (`dart run tool/remote_config_fake_server.dart`; it prints its port as its first line). Every route sends
    `Access-Control-Allow-Origin: *`, the request headers of the three Google services as allowed headers and
    `Access-Control-Expose-Headers: etag`; `OPTIONS` answers 204. `GET /chunks` writes `{"n": 0}` to `{"n": 4}`, one per
    second, flushing each, so a test can check that the browser client delivers a body while it is still open.
    `POST /v1/projects/demo/installations` and `.../installations/<fid>/authTokens:generate` answer like Installations
    (refresh token `r`, auth token `t`, `604800s`), `DELETE .../installations/<fid>` answers 200, and
    `POST /v1/projects/demo/namespaces/firebase:fetch` answers `UPDATE` with `flag` = `on` at template version 1.
    Everything else is 404.
  - `verify_production_remote_config/run.sh` runs
    `firebase_remote_config/firebase_remote_config_dart/tool/verify_production.dart`, the Installations and Remote
    Config checks against a real project; it needs `--yes`, a project id, an app id and an API key, and its README says
    which parameter to publish first and what the realtime check needs.
  - `verify_production_app_check/run.sh` runs `firebase_app_check/firebase_app_check_dart/tool/verify_production.dart`,
    the App Check checks against a real project; it needs `--yes`, a project id, an app id and an API key, and reads the
    debug token only from `FIREBASE_APPCHECK_DEBUG_TOKEN`; its README says how to register the debug token in the
    console and to delete it afterwards.
  - `test_browser_ai.sh <dart2js|dart2wasm>`: firebase_ai_dart's whole test tree in Chrome against
    `ai_fake_server.dart`. It runs `dart pub get` in the package, starts the server on a port the system picks, writes
    the port to `test/browser/server_port.txt` (git-ignored; the tests read it), runs `dart test -p chrome -j 1` with
    the given compiler over the whole `test/` tree (files marked `@TestOn('vm')` are skipped) and stops the server and
    removes the file when it ends, also after a failure.
  - `ai_fake_server.dart` is the loopback server of those tests (`dart run tool/ai_fake_server.dart`; it prints its port
    as its first line). Every route sends CORS headers and exposes `Retry-After`; `OPTIONS` answers 204. For each of the
    two model path prefixes (Developer API and Agent Platform) the model names `ok`, `split`, `keepalive`, `echo`,
    `bad-request`, `html`, `disabled`, `other-disabled`, `quota` and `redirect` answer a canned reply, SSE stream or
    error; the table is at the top of the file. Everything else is 404.
  - `verify_production_ai/run.sh` runs `firebase_ai/firebase_ai_dart/tool/verify_production.dart`, the production kit of
    AI Logic: it calls a real project, every check costs money and it needs `--yes`.
  - `verify_production_secure_flow/run.sh` runs the kit in that folder (a package of its own, with unit tests against
    fakes that `test_all.sh` runs): real browser sign-ins with Google through `OAuthFlow.discovery` and with GitHub
    through the loopback helper, each followed by a Firebase sign-in, the discovery cache on disk, reCAPTCHA v2 and
    Enterprise tokens on a `localhost` page, and a Facebook device sign-in (`facebook-device`: a code typed on any
    device) followed by a Firebase sign-in. It needs `--yes` and reads every credential from the environment; its README
    has the checklist of what to create in the Google Cloud and Firebase consoles and on GitHub and Meta.
  - `test_browser_data_connect.sh <dart2js|dart2wasm>` runs the tests of `firebase_data_connect_dart` in headless Chrome
    against a private Data Connect emulator on 9499 (REST only; a browser cannot speak gRPC). It starts the emulator
    with `start_data_connect_emulator.sh`, writes `127.0.0.1:9499` to `test/browser/emulator_host.txt` (git-ignored; the
    tests read it through `test/browser/emulator_host.dart`), and runs `dart test -p chrome -c <compiler> -x emulator`
    over the whole tree, then `dart test -p chrome -c <compiler> -t emulator --reporter expanded`; the second run fails
    the script when its output shows a skip. It stops the emulator and removes the file at the end, also after a
    failure.
  - `verify_production_data_connect/run.sh` runs
    `firebase_data_connect/firebase_data_connect_dart/tool/verify_production.dart`, the stage A and stage B
    checks of the Data Connect client: against a private emulator with `--emulator=127.0.0.1:<port>`, or against a real
    project, which needs `--yes` and the owner's approval. Its README lists the arguments, the fixture to deploy
    (`dataconnect/` beside it) and how to delete everything afterwards.
  - Why private: the emulator (v1.22.0) keeps the socket of an aborted WebChannel back-channel request when the session
    was not terminated. Measured on a fresh emulator with 20 sessions each: handshake only, handshake + terminate, a
    long poll that completes, an aborted back channel followed by terminate, and terminate while the back channel is
    open leave nothing behind; an aborted back channel without terminate leaves one file descriptor per session, later
    listed by `lsof` as a `CLOSED` TCP socket, until a garbage collection of the emulator (20 went down to 2 in about
    four minutes; 38 others stayed for more than five).
  - The client caused them: when a client was terminated its HTTP layer was closed right after the terminate requests
    were issued, which cut them off. One run of `firestore_test.dart` (66 tests) over the web transport left 105 file
    descriptors (81 `CLOSED` sockets 45 s later) on a fresh emulator; with the fix (sessions are always terminated, also
    when closed during their handshake, and the HTTP layer waits for that) the same run leaves 4 and no `CLOSED` socket.
    A browser tab that is closed still cannot terminate its sessions.
  - Restart the private emulator after a few web runs. The emulator starts one thread per WebChannel session
    (`com.google.net.webchannel.server.common.ChannelProcessor.run`, seen with `jstack`) and never ends it, also when
    the session was terminated properly: 20 sessions of any kind add 20 threads, which were still there minutes later.
    One run of the standard suite over the web transport opens about 1100 sessions. On macOS a process may have 8192
    threads (`kern.num_taskthreads`): the emulator then logs `pthread_create failed (EAGAIN)`, stops answering (requests
    time out, or REST answers 500 "Panic! This is a bug!") and finally exits. A private emulator died that way after
    about six suite runs plus the chaos tests; this is also what broke the shared emulator. The client cannot avoid it.
    `test_browser.sh` uses a fresh emulator when it starts one itself, and CI runs the two web suite modes in separate
    jobs, each on its own emulator.
  - A listen that returns more than about 10,000 documents fails over WebChannel on the emulator (v1.22.0), streaming or
    long polling: the emulator queues at most 10,000 messages for the back channel, logs
    `Failed to send a new message due to too many pending messagings in the back channel (10001)` and drops the session,
    which the client sees as HTTP 404 and `unavailable`. Measured on the VM with a collection of 12,000 documents:
    limits of 9,000 and 9,990 work, 10,500 and 12,000 fail; over gRPC all four work. In headless Chrome (dart2js and
    dart2wasm) a `get` of 20,000 documents fails the same way, while 20,000 documents read in pages of 500 or 1,000
    (`orderBy(FieldPath.documentId)` with `startAfter` or `startAfterDocument`) all arrive. The JS SDK (13.3.0, in the
    same browser against the same emulator) fails too: `getDocsFromServer` with `unavailable` after about 34 s, and
    `getDocs` answers from the cache with 0 documents, as this SDK does with the default source. The client cannot avoid
    it (the messages pile up on the server); read large collections in pages against the emulator. Not checked: the
    production backend.
  - Why `-j 1` for the browser tests: Chrome allows six connections per host over HTTP/1.1, which is what the emulator
    speaks, and they are shared by all tabs. A client holds up to two long-lived requests (listen and write) plus its
    unary calls; a single test page was measured at up to 6 requests in flight and the three test files side by side at
    5 + 6 + 6. Requests then wait in the browser: first tests failed with "Request time out" after the 15 s unary
    timeout, with `unavailable` on a server read, or with a listener that never synced, in about one parallel run out of
    six. Five serial runs in a row passed in 7 to 8 s each. The production backend speaks HTTP/2, where the limit does
    not apply (not verified).
- `new_package.dart` `<product> [--dir <dir>] [--package <name>] [--plugin <name>] [--name <Product Name>]` creates a
  new pure-Dart product package from `tool/templates/product_package` (files end in `.tmpl`; placeholders `__product__`,
  `__topic__`, `__Product__`, `__Name__`, `__package__`, `__plugin__`, `__dir__`, `__root__`, `__year__`) with the stubs
  of its parity and decisions documents, and prints the wiring it cannot do. See `docs/contributing_a_product.md`,
  "Start from the template". Nothing is overwritten: it refuses an existing package name, an invalid pub name or
  `--dir`, a product that does not make a pub.dev topic (or makes `firebase` or `dart`), and a target that exists,
  before writing anything, and fails without the root `LICENSE`.
- `check_size.sh` compiles the two programs of `tool/size` (the same small application with Firestore Lite,
  `lite_app.dart`, and with the main library and a memory cache, `full_app.dart`) with `dart compile js -O2` and prints
  the size of the JavaScript, raw and gzipped, and how much of it is code of `cloud_firestore_dart`. It fails when the
  compiler's `--dump-info` output lists code of the local store, the sync engine, the views, the remote store, bundles
  or the WebChannel transport in the lite program, or when a program is over its budget in `tool/size/check_size.dart`:
  lite 450,000 characters, 140,000 bytes gzipped (measured 415,850 and 128,303 with Dart 3.12.2); full 717,000 and
  219,000 (measured 651,311 and 199,005, plus about 10%). The numbers move with the Dart SDK, so compare runs of the
  same SDK. `SIZE_OUT_DIR` keeps the compiled programs and the dumps.
- `build_gallery.sh` compiles every web example it lists (`playground`, `web_app`, `rtdb_web_app`,
  `rtdb_playground`) with dart2wasm and dart2js into `build/gallery`, one folder per example, with an `index.html`
  that links them. No network use besides `dart pub get`.
- `check_gallery.sh` (after `build_gallery.sh`) checks that each listed example has `<entry>.dart.js`, `.wasm` and
  `.mjs` for every `web/*.dart` entry, that every relative `href` and `src` of its built `index.html` names a file
  that exists, and that the root `index.html` links every example folder.
- `smoke_gallery.mjs` (Node's global `WebSocket`, no npm package; CI uses Node 22) clicks through `rtdb_web_app` and
  `rtdb_playground` in headless Chrome over the DevTools protocol, on the dart2js and the dart2wasm build, and prints
  one PASS or FAIL line per step. It needs the gallery served over HTTP (default `--base http://127.0.0.1:8080`, for
  example `python3 -m http.server 8080 --bind 127.0.0.1 --directory build/gallery`) and a Database emulator (default
  `--emulator 127.0.0.1:9100`, `start_database_emulator.sh 9100`); it starts neither. `CHROME` names the Chrome binary
  (default: the macOS app). Each run uses its own projects, so runs do not share data.
- CI: GitHub Actions files in `.github/`, on `ubuntu-26.04` (named explicitly: it is the image `ubuntu-latest` resolved
  to in every run so far, and the jobs use its Chrome, libsqlite3 and openssl), except the signed macOS job on
  `macos-26`. Every action is pinned by commit (the release is in a comment), every workflow has
  `permissions: contents: read` (the path filter adds `pull-requests: read`; the signed macOS job has `contents: read`
  and `id-token: write` only), and no workflow uses a secret. Two composite actions do the common setup:
  `.github/actions/dart` (the Dart SDK and a cache of `~/.pub-cache` keyed on the SDK and every
  `pubspec.yaml`/`pubspec.lock`; not used by `publish.yml`, which restores no cache) and `.github/actions/emulators` (Java 21, Node 22, the Firebase CLI, and the Firestore
  emulator JAR cached per version of the CLI). Validate changes with
  `docker run --rm -v "$PWD:/repo" -w /repo rhysd/actionlint:1.7.7` (`.github/actionlint.yaml` declares the runner
  label).

  **Map of `workflows/ci.yml`.** One row per job, from the file itself. "Filter" names the output of the `changes` job
  that gates the job: `code` is true unless every changed file is Markdown, under `docs/`, a `LICENSE` or a `NOTICE`;
  every other filter is true when a changed file matches its path list in the `changes` job (the package, what it
  depends on, its scripts and, for every filter except `gallery`, `ci.yml` and `.github/actions/`). A run started by
  hand sets every filter. "Required" means the job has no `continue-on-error`, so its failure fails the run; `main` has
  no branch protection, so no check is enforced by GitHub itself. A skipped job counts as passed.

  | Job | What it runs | Filter | Required |
  |---|---|---|---|
  | `changes` | The two path filters; their outputs gate the jobs below. | none (always) | yes |
  | `unit-legs` | `test_all.sh` on Dart 3.8.0 in two legs (`cloud_firestore_dart`; every other package and `examples`), the formatting checks, `dart analyze --fatal-infos` of some `example`/`tool`/`bin` folders, and `firebase_auth_providers_dart` on its lowest dependencies. | none (always) | yes, through `unit` |
  | `unit-stable-legs` | `test_all.sh` on Dart stable in the same two legs, plus the connectivity test that adds a network interface as root (that step is allowed to fail). | none (always) | yes, through `unit-stable` |
  | `unit` | Fails unless every leg of `unit-legs` passed (the check name of the 3.8.0 unit job). | none (always) | yes |
  | `unit-stable` | Fails unless every leg of `unit-stable-legs` passed. | none (always) | yes |
  | `public-api` | The scanner's own analyze, format and tests, then `dart tool/public_api/bin/check_public_api.dart`. | `code` and `publicapi` | yes |
  | `release-plan` | The analyze, format and tests of `tool/release_plan` (fakes for git and pub.dev, no network). | `code` and `releaseplan` | yes |
  | `integration` | `test_integration.sh standard` against the Firestore emulator on 8080, with the JS interop harness. | `code` | yes |
  | `integration-webchannel` | The same suite with `--transport=webchannel`, on a private emulator (8090). | `code` | yes |
  | `integration-webchannel-longpolling` | The same suite with `--transport=webchannel-longpolling`, on a private emulator. | `code` | yes |
  | `enterprise` | `test/integration_enterprise` against the Enterprise edition emulator. | `code` | yes |
  | `standard-suite-on-enterprise` | `test_integration.sh enterprise test/integration`: the standard suite on the Enterprise emulator. | `code` | no, allowed to fail |
  | `browser` | `test_browser.sh dart2wasm`: Firestore's `test/browser` in Chrome. | `code` and `browser` | yes |
  | `error-reporting-browser` | `firebase_error_reporting_dart` tests in Chrome, dart2js and dart2wasm. | `code` and `errorreporting` | yes |
  | `analytics-browser` | The web import check and the `firebase_analytics_dart` tests in Chrome, both compilers. | `code` and `analytics` | yes |
  | `functions-browser` | The web import check and `test_browser_functions.sh` on dart2js and dart2wasm, with the Functions emulator. | `code` and `functions` | yes |
  | `app-check-browser` | The web import check and the `firebase_app_check_dart` tests in Chrome, both compilers. | `code` and `appcheck` | yes |
  | `transport-browser` | The web import check, the `_firebase_transport_dart` tests and the seam test of `firebase_app_dart` in Chrome. | `code` and `transport` | yes |
  | `secure-flow-browser` | `secure_flow`'s `test/browser` in Chrome, both compilers. | `code` and `secureflow` | yes |
  | `secure-flow-flutter-apple` | On `macos-26`: analyze the example, build it for macOS and the iOS simulator (also with CocoaPods), and run the plugin's XCTests. | `code` and `secureflow` | yes |
  | `secure-flow-flutter-android` | The example APK, `check_facebook_manifest.sh` on its merged manifest, and the JVM tests of `secure_flow_flutter_facebook`. | `code` and `secureflow` | yes |
  | `indexeddb-interop` | `tool/bench/web_idb/js_import/interop_check.sh`: the IndexedDB cache against the JS SDK in Chrome, on a private emulator. | `code` and `indexeddb` | yes |
  | `storage` | `firebase_storage_dart`'s `test/integration` and `test/production` against the Storage and Auth emulators. | `code` | yes |
  | `functions` | `cloud_functions_dart`'s emulator tests and its verification kit, then the emulator tests of `cloud_functions_dart_platform` (Flutter), against the Functions emulator. | `code` and `functions` | yes |
  | `database` | `firebase_database_dart`'s emulator tests (`-t emulator`) against the Database emulator. | `code` | yes |
  | `database-browser` | `firebase_database_dart`'s whole test tree in Chrome; one job per compiler. | `code` and `database` | yes |
  | `remote-config-browser` | The web import checks and `test_browser_remote_config.sh` (Installations and Remote Config); one job per compiler. | `code` and `remoteconfig` | yes |
  | `ai-browser` | The web import check and `test_browser_ai.sh`; one job per compiler. | `code` and `ai` | yes |
  | `data-connect` | `test/integration` of `firebase_data_connect_dart` and of `firebase_data_connect_dart_sqlite` against the Data Connect emulator. | `code` and `dataconnect` | yes |
  | `data-connect-browser` | The web import check (no gRPC on the web) and `test_browser_data_connect.sh`; one job per compiler. | `code` and `dataconnect` | yes |
  | `database-flutterfire-gate` | `test_flutterfire_database_gate.sh`: FlutterFire's `firebase_database` tests on the shim. | `code` and `database` | no, allowed to fail |
  | `gallery` | `build_gallery.sh`, `check_gallery.sh`, the tests of two examples, and the smoke test of the Realtime Database examples. | `code` and (`database` or `gallery`) | yes |
  | `secure-storage-linux` | `secure_flow_store`, then `SecureAuthStorage` of `firebase_auth_secure_storage_dart`, against libsecret (Secret Service). | `code` and `securestorage` | yes |
  | `secure-storage-windows` | The same against DPAPI, on `windows-2025`. | `code` and `securestorage` | yes |
  | `secure-storage-macos` | The same against the login keychain, on `macos-26`. | `code` and `securestorage` | no, allowed to fail |
  | `flutter` | `test_all.sh` over the Flutter packages and examples, with the Firestore, Auth and Database emulators. | `code` | yes |
  | `size` | `check_size.sh`: the lite and full web builds against their budgets. | `code` | no, allowed to fail |

  **Which jobs will my change start?** Every change starts `changes`, the unit jobs and their
  `unit`/`unit-stable` aggregates. A change to documentation only (Markdown, `docs/`, `LICENSE`,
  `NOTICE`) stops there: the unit jobs still compile the README snippets. Any other change also
  starts the jobs gated on `code` alone (`integration` and its two web-transport variants,
  `enterprise`, `standard-suite-on-enterprise`, `storage`, `database`, `flutter`, `size`), plus the
  jobs whose filter lists a path it touches: find the path in the `changes` job of `ci.yml`. A
  change to `firebase_core/firebase_app_dart/lib` or its pubspec matches most product filters, and
  one to `ci.yml` or `.github/actions/` starts every job (`gallery` through the `database` filter).

  - `workflows/ci.yml`, on every push to main and by hand (`gh workflow run ci.yml --ref <branch>` runs it on a branch
    before a merge). Pull requests run no CI. A newer push cancels the run it supersedes, on a branch run by hand and on
    main alike: when several pull requests merge close together, only the run of the newest commit of main finishes.
    The unit jobs start at once: `test_all.sh` on the lowest supported Dart (3.8.0,
    with the formatting check of `lib` and `example` and a run of `firebase_auth_providers_dart` on its lowest
    dependencies; a skipped test of `secure_flow` fails the leg on both SDKs) and on stable (plus the connectivity test
    that adds a network interface, as root, allowed to fail). Each SDK runs in two parallel legs (`unit-legs`,
    `unit-stable-legs`): `test_all.sh cloud_firestore_dart`, and `test_all.sh` with every other package of `PACKAGES`
    and `examples` (a package added to `PACKAGES` must be added to that leg too). The jobs `unit` and `unit-stable` keep
    the check names "Unit tests and formatting (Dart 3.8.0)" and "Unit tests (Dart stable)" and pass only when both legs
    of their SDK passed. The emulator suites wait only for the path filter, not for the unit jobs, and are skipped when
    every changed file is documentation (`*.md`, `docs/`, LICENSE, NOTICE; a skipped job counts as passed): the standard
    suite plus `test/production` (`test_integration.sh standard`), the same over the web transport and, in a second job
    in parallel, with long polling, each against its own private emulator, the Enterprise tests
    (`test/integration_enterprise` with both emulators) and the standard suite on the Enterprise emulator. The standard
    jobs install `interop/` so that the JS interop tests run. The browser tests (`test_browser.sh dart2wasm`, in
    headless Chrome against its own private emulator on 8090) also wait only for the path filter, and only run when a
    change touches what they cover: `lib/`, `test/browser/` or `pubspec.yaml` of `cloud_firestore_dart`, the root `pubspec.lock`,
    `lib/`, `bin/` or `pubspec.yaml` of `cloud_firestore_dart_sqlite` (the web opener and the OPFS worker the tests
    use), the scripts they use (`test_browser.sh`, `build_web_test_assets.sh`, the private emulator scripts,
    `print_test_failures.sh`), `ci.yml` or `.github/actions/`; the job uploads its logs when it fails. The IndexedDB
    cache interop job (`indexeddb-interop`) waits only for the path filter too and runs
    `bench/web_idb/js_import/interop_check.sh` (the official JS SDK and the IndexedDB engine on one database in headless
    Chrome, both ways) against a private emulator on 8395, after `npm ci` of that directory's `package-lock.json` (the
    firebase JS SDK and esbuild); it only runs when a change touches the engine (`lib/indexeddb_cache.dart`,
    `indexeddb_cache_settings.dart`, `local/indexeddb/`, `index/js_index_value_writer.dart`, the root
    `pubspec.lock`), `bench/web_idb/js_import/`, the private emulator scripts, `ci.yml` or `.github/actions/`.
    The Storage job (`storage`) waits only for the path filter, downloads the rules runtime
    (`firebase setup:emulators:storage`), starts `start_storage_emulator.sh 9299` starts the Auth emulator
    (`start_auth_emulators.sh 9398 9397`) and runs `test/integration` and `test/production` of `firebase_storage_dart`
    with `FIREBASE_STORAGE_EMULATOR_HOST=127.0.0.1:9299` and `FIREBASE_AUTH_EMULATOR_HOST=127.0.0.1:9398`; a skipped
    test fails it (the emulator did not reach it). The Realtime Database job (`database`) does the same for
    `firebase_database_dart`: it downloads the emulator (`firebase setup:emulators:database`), starts
    `start_database_emulator.sh 9100` and runs `dart test -t emulator -j 1 test/integration` with
    `FIREBASE_DATABASE_EMULATOR_HOST=127.0.0.1:9100`; it fails unless exactly the two tests tagged `emulator-slow` were
    skipped. The Data Connect jobs (`data-connect` and `data-connect-browser`) wait only for the path filter
    `dataconnect` (a change to `firebase_data_connect/`, `_firebase_transport_grpc_dart`, `_firebase_transport_dart`,
    `lib/` or `pubspec.yaml` of `firebase_app_dart`, `check_web_imports.dart`, the Data Connect emulator scripts and
    fixture, `test_browser_data_connect.sh`, `ci.yml` or `.github/actions/`); both download the emulator
    (`firebase setup:emulators:dataconnect`) and are required. `data-connect` starts
    `start_data_connect_emulator.sh 9499` and runs `dart test -t emulator -j 1 test/integration` with
    `FIREBASE_DATA_CONNECT_EMULATOR_HOST=127.0.0.1:9499`, in `firebase_data_connect_dart` and then in
    `firebase_data_connect_dart_sqlite` (the SQLite cache across close and a new instance); a skipped test fails it.
    `data-connect-browser` (dart2js and
    dart2wasm in parallel) first checks with `check_web_imports.dart` and six `--forbid` flags (`package:grpc/`,
    `package:protobuf/`, `package:fixnum/`, `package:_firebase_transport_grpc_dart/`,
    `package:firebase_data_connect_dart/src/proto/` and `package:firebase_data_connect_dart/src/transport/grpc/`; a
    prefix matches `package:` URIs only) that the web libraries reach none of those and neither `dart:io` nor
    `dart:ffi`, then runs `test_browser_data_connect.sh`. `_firebase_transport_grpc_dart` and
    `firebase_data_connect_dart` join the `others` leg of both unit jobs (in the Dart 3.8.0 job only, the format check
    of `lib` and `test` for the first; `lib`, `bin`, `tool`, `test`, `example/main.dart`, `example/web` and
    `example/generated_main.dart` for the second, without the generated `test/readme`, plus
    `dart analyze --fatal-infos example bin`; the generator's output in `fixtures/` and `example/generated/` is neither
    formatted nor analyzed). `firebase_data_connect_dart_sqlite` joins the same leg (format check of `lib`, `test`
    and `example` without the generated `test/readme`, plus `dart analyze --fatal-infos example`); its first version
    is published by hand, like that of every new package. The Functions job (`functions`) waits only for the path filter, starts
    `start_functions_emulator.sh 9501` with the fixture functions of `tool/functions_emulator/functions` (`npm ci` of
    that directory, firebase-tools 15.18.0), runs `test/integration` of `cloud_functions_dart` with
    `FIREBASE_FUNCTIONS_EMULATOR_HOST=127.0.0.1:9501`, then `verify_production_functions/run.sh --backend=emulator`,
    then (on Flutter 3.44.9) `test/emulator_test.dart` of `cloud_functions_dart_platform`;
    a skipped test or a `FAIL` line of the kit fails it, and it only runs when a change touches `cloud_functions/`,
    `lib/` or `pubspec.yaml` of `firebase_app_dart`, `firebase_auth_providers_dart` or `secure_flow`, anything in
    `_firebase_transport_dart`, `tool/functions_emulator/`, `tool/verify_production_functions/`, the Functions start,
    stop and browser scripts, `check_web_imports.dart`, `ci.yml` or `.github/actions/`. The Functions browser job
    (`functions-browser`, one job that runs dart2js and then dart2wasm) checks that `cloud_functions_dart` imports
    neither `dart:io` nor `dart:ffi` (`check_web_imports.dart`) and runs `test_browser_functions.sh dart2js` and
    `test_browser_functions.sh dart2wasm`, each against a private Functions emulator on 9501 started after the same
    `npm ci` and firebase-tools 15.18.0; it uploads the emulator logs when it fails and runs under the same path filter
    as the Functions job. The Remote Config browser job (`remote-config-browser`, dart2js and dart2wasm in parallel)
    checks that the web libraries of both packages import neither `dart:io` nor `dart:ffi` (`check_web_imports.dart`)
    and runs `test_browser_remote_config.sh`; it only runs when a change touches `firebase_installations/`,
    `firebase_remote_config/`, `lib/` or `pubspec.yaml` of `firebase_app_dart`, the two scripts, `ci.yml` or
    `.github/actions/`. `firebase_installations_dart` and `firebase_remote_config_dart` also join the `others` leg of
    both unit jobs. The transport job (`transport-browser`) checks that `_firebase_transport_dart` imports neither
    `dart:io` nor `dart:ffi` and runs its tests and the seam test of `firebase_app_dart` in Chrome with dart2js and
    dart2wasm; it runs when a change touches `firebase_core/_firebase_transport_dart/`, `lib/`, `test/` or
    `pubspec.yaml` of `firebase_core/firebase_app_dart/`, `check_web_imports.dart`, `ci.yml` or `.github/actions/`.
    `_firebase_transport_dart` also joins the `others` leg of both unit jobs (in the Dart 3.8.0 job only, the format
    check of `lib` and `test`). The App Check job (`app-check-browser`) checks that the main library of
    `firebase_app_check_dart` imports neither `dart:io` nor `dart:ffi` and runs its whole test tree in Chrome with
    dart2js and dart2wasm; it runs when a change touches `firebase_app_check/firebase_app_check_dart/`, `lib/` or
    `pubspec.yaml` of `firebase_app_dart`, `_firebase_transport_dart` or `firebase_installations_dart`,
    `check_web_imports.dart`, `ci.yml` or `.github/actions/`, and, like the other browser jobs, runs only when its path
    filter matches. `firebase_app_check_dart` also joins the `others` leg of both unit jobs (in the Dart 3.8.0 job only,
    the format check of `lib`, `test`, `example` and `tool`). The AI Logic browser job (`ai-browser`, dart2js and
    dart2wasm in parallel) checks that `firebase_ai_dart` imports neither `dart:io` nor `dart:ffi` and runs
    `test_browser_ai.sh`; it only runs when a change touches `firebase_ai/`, `lib/` or `pubspec.yaml` of
    `firebase_app_dart`, `lib/` or `pubspec.yaml` of `_firebase_transport_dart`, the two scripts,
    `check_web_imports.dart`, `ci.yml` or `.github/actions/`. `firebase_ai_dart` also joins the `others` leg of both
    unit jobs (in the Dart 3.8.0 job only, the format check of `lib`, `test`, `example` and `tool`, without the
    generated `test/readme`). The secure_flow browser job (`secure-flow-browser`) runs `test/browser` of `secure_flow`
    in Chrome with dart2js and dart2wasm; it runs when a change touches a package of `secure_flow/` other than
    `secure_flow_store`, `ci.yml` or `.github/actions/`.
    The secure_flow_flutter job (`secure-flow-flutter-apple`, on `macos-26` with Flutter 3.44.9) runs on the same
    filter: `flutter analyze` of `secure_flow/secure_flow_flutter/example`, `flutter build macos` (ad-hoc signed,
    without the Sign in with Apple entitlement), `flutter build ios --simulator --no-codesign`, and the XCTests of the
    plugin on macOS and on an iOS simulator (`example/macos/RunnerTests`, `example/ios/RunnerTests`) with
    `xcodebuild test`, each checked by `check_xctest_log.sh` (at least one test passed, none failed or skipped: a run of
    zero tests also prints TEST SUCCEEDED); the iOS run includes the XCTests of `secure_flow_flutter_facebook`
    (`example/ios/RunnerTests/FacebookRunnerTests.swift`), of which at least 13 must pass, and, last, the iOS build
    again through CocoaPods (`flutter config --no-enable-swift-package-manager`, so that the podspecs resolve against
    CocoaPods trunk; the step checks that `ios/Podfile.lock` lists FBSDKLoginKit 19); the Dart tests of the package run
    in the Flutter job. The Android job of `secure_flow_flutter_facebook` (`secure-flow-flutter-android`, on Ubuntu with
    Java 21 and Flutter 3.44.9) runs on the same filter: `flutter build apk --debug` of the example,
    `check_facebook_manifest.sh` on its merged manifest, and the JVM tests of the plugin
    (`./gradlew :secure_flow_flutter_facebook:testDebugUnitTest`), which fail the step when fewer than 14 passed or one
    failed or was skipped. The Database browser job (`database-browser`, dart2js and dart2wasm in parallel) runs
    `dart test -p chrome` over the whole test tree of `firebase_database_dart`, and the FlutterFire gate
    (`database-flutterfire-gate`, Flutter 3.47.8, allowed to fail until it has passed on a runner) checks out
    FlutterFire sparsely at the commit `test_flutterfire_database_gate.sh` pins and runs that script; both only run when
    a change touches `firebase_database/`, `lib/` or `pubspec.yaml` of `firebase_app_dart`, the Database emulator
    scripts and rules, the gate script, `ci.yml` or `.github/actions/`. The gallery job (`gallery`) runs
    `build_gallery.sh`, `check_gallery.sh` and `smoke_gallery.mjs` (both builds, the pages served by
    `python3 -m http.server` on 127.0.0.1:8080, a Database emulator on 9100, Chrome from the image) and uploads the
    script's output and the emulator log when it fails; it runs when the `database` filter matches or a change touches
    `examples/`, one of the three gallery scripts, or `lib/` or `pubspec.yaml` of a package the gallery examples resolve
    by path (`cloud_firestore_dart`, `cloud_firestore_dart_sqlite`, `firebase_storage_dart`,
    `firebase_installations_dart`, `firebase_remote_config_dart`, `firebase_app_dart`, `firebase_ai_dart`,
    `_firebase_transport_dart`). `firebase_database_dart` and `firebase_database_dart_sqlite` join the `others` leg of
    both unit jobs (in the Dart 3.8.0 job only, the format check of `lib`, `test` and `example`, or `lib`, `test` and
    `tool` for the SQLite package, without its generated `test/readme`, which the formatter does not leave unchanged).
    `firebase_storage_dart` also joins the `others` leg of both unit jobs (its tests and the format check of `lib` and
    `test`), and so do `secure_flow_store` and `firebase_auth_secure_storage_dart` (their unit tests; their integration
    tests skip there, and the format check of `lib` and `test`, plus `example` for `secure_flow_store`). The size check (`check_size.sh`, on Dart 3.12.2) only waits for the path filter.
    The Flutter job (`flutter`, Flutter stable via `subosito/flutter-action`) waits only for the path filter like the
    emulator suites and runs
    `test_all.sh cloud_firestore_dart_flutterfire cloud_firestore_dart_platform firebase_auth_dart_platform
    firebase_storage_dart_platform firebase_database_dart_platform firebase_remote_config_dart_platform
    firebase_analytics_dart_platform cloud_functions_dart_platform firebase_auth_secure_storage_flutter secure_flow_flutter
    secure_flow_flutter_facebook firebase_data_connect examples/flutter_notes examples/flutter_web_two_users`
    and the desktop examples (`flutterfire_on_linux`, `flutterfire_on_windows`, `flutterfire_storage_on_linux`,
    `flutterfire_database_on_linux`, `flutterfire_database_on_windows`, analyzed only; `flutterfire_analytics_on_linux` and
    `flutterfire_ab_testing_on_linux`, analyzed and their widget tests against a `MockClient`) with `TEST_ALL_REQUIRE_FLUTTER=1`
    against a private emulator on 8090, the Auth emulator and a Database emulator on 9100; `test_all.sh` also builds a
    Flutter example that has a `web/index.html` with `flutter build web` and `flutter build web --wasm`. The secure
    storage jobs (`secure-storage-linux`, `secure-storage-windows`, `secure-storage-macos`) wait only for the path
    filter and run only when a change touches `secure_flow_store`, `firebase_auth_secure_storage_dart`, `ci.yml` or
    `.github/actions/`: the integration tests of `secure_flow_store` against the real store, with
    `SECURE_FLOW_STORE_INTEGRATION=1` (on Linux a collection locked with `gdbus`, on macOS a locked throwaway keychain
    with `SECURE_FLOW_STORE_LOCKED_KEYCHAIN=1`), then the one of `SecureAuthStorage` on it, with
    `FIREBASE_AUTH_SECURE_STORAGE_INTEGRATION=1`, as their READMEs describe them: on Ubuntu with libsecret and gnome-keyring in `dbus-run-session` (the no-bus case runs inside
    that test), on Windows with DPAPI (setup-dart directly, Bash), on macOS with the login keychain; each fails when no
    test passed or one was skipped. Required (no `continue-on-error`): both unit jobs, the Flutter job, the
    secure_flow_flutter job, the Android job of secure_flow_flutter_facebook, the Storage job, the Functions emulator
    job and its browser job, the Realtime Database job and its browser job, the Remote Config browser job, the App Check
    browser job, the AI Logic browser job, the two Data Connect jobs, the gallery job, the standard suite over gRPC,
    over the web transport and with long polling, the Enterprise tests, the browser tests, the IndexedDB cache interop
    and the Linux and Windows secure storage jobs. Allowed to fail: the standard suite on the Enterprise emulator, the
    size check, the FlutterFire Database gate and the macOS secure storage job (the last two until they have passed on a
    runner).
  - `workflows/nightly.yml`, every night at 03:17 UTC and by hand: the slow and opt-in suites. The scale soak in a short
    configuration (`SCALE_SOAK_SECONDS=120`, two isolates of three clients), the property tests with `PROPERTY_SCALE=20`
    (unit, standard emulator, and Enterprise with both emulators), the browser tests on dart2wasm and dart2js
    (`test_browser.sh both`, then `test_unit_browser.sh`), the unit suite in a Linux amd64 container
    (`linux/run_in_container.sh unit linux/amd64`) and the Firebase Auth emulator tests (`start_auth_emulators.sh`, the
    VM and browser tests of `firebase_auth_providers_dart`, and
    `test/integration_auth`). Each job uploads its logs when it fails.
  - `workflows/publish.yml`, on a tag `<package>-v<version>`: publishes that one package to pub.dev. The job `check`
    (whole history and tags, no environment, no token) first fails a tag whose commit is not on `origin/main` (the
    round only tags commits of main), then runs `dart tool/release_plan/bin/release_plan.dart --check-tag
    <tag>` and fails a tag whose version is not the pubspec version or whose package has nothing to release since its
    version on pub.dev. Neither job uses `.github/actions/dart`: they call `dart-lang/setup-dart` directly, with
    `cache: false` (the action caches the Dart SDK by default), and restore no cache, because a cache can be saved by any job of `ci.yml` on main and the publish job holds the token; no
    checkout keeps the job's GitHub credentials (`persist-credentials: false`, in `release.yml` too). Only then does the job `publish` start: in the `pub.dev` environment, which only `*-v*` tags
    can use and which asks for no approval (pushing the tag is the gate: only admins may, see "Owner setup, once" under
    `release_round.dart`), it checks the version and the `## <version>` heading again, runs the dry run and publishes
    with the OpenID Connect token that pub.dev trusts (no stored secret).
  - `workflows/release.yml`, on a tag `v<version>` (all three packages) or `<package>-v<version>` (one), or by hand with
    a tag: for each package, in dependency order (`secure_flow` for its own tag, then `firebase_app_dart`,
    `firebase_auth_providers_dart`, `cloud_firestore_dart`), the pubspec version matches the tag, `CHANGELOG.md` has a
    `## <version>` heading, and `dart pub publish --dry-run` passes. It never publishes: publishing to pub.dev is a
    manual step the maintainer starts (`release_round.dart`), and the workflow has no pub.dev credentials.
  - `workflows/secure_storage_signed_macos.yml`, on a push to main that touches `firebase_auth_secure_storage_flutter`
    (with its `example/`) or the workflow, and by hand; never on a pull request. The integration tests of
    `firebase_auth_secure_storage_flutter/example` (`flutter test integration_test -d macos`) against the real
    data-protection keychain, in the example app signed with a Developer ID certificate and profile (a development
    profile would run only on registered Macs, and each hosted runner is a new one). The job uses the `signing`
    environment (main only, no approval). It authenticates to Google Cloud by Workload Identity
    Federation (`google-github-actions/auth`, a service account that can only read `gs://flutter-sdk-match`), resolves
    the dependencies from the lock files first (`flutter pub get --enforce-lockfile`, and `pod install` must leave
    `Podfile.lock` unchanged), then fetches the certificate and the profile
    `match Direct dev.upcode.firebaseAuthSecureStorageExample macos` with `fastlane match developer_id --readonly` (into
    a staging keychain it deletes at once), imports the key into a signing keychain with `codesign` as its only trusted
    application and the partition list `apple-tool:,apple:`, deletes both keychains in an `if: always()` step, and
    selects the profile with `macos/Runner/Configs/Signing.local.xcconfig` (with
    `CODE_SIGN_INJECT_BASE_ENTITLEMENTS = NO`: Debug would add `get-task-allow`, which a Developer ID profile does not
    allow). No secrets and no notarization credentials: match does not encrypt that bucket and does not call App Store
    Connect in readonly mode. It uploads nothing: nothing signed leaves the runner. The package README ("Signed
    integration tests") has the details and the local run.
  - `workflows/analytics_linux_real.yml`, by hand only (`workflow_dispatch`, from main): builds
    `examples/flutterfire_analytics_on_linux` for Linux (release) and runs it headless under Xvfb once per new
    installation against a real GA4 web data stream (input `measurement_id`, the public `G-…` id; `installs`, 1 to 10),
    over the experimental gtag transport. No secrets. Each run's `report<i>.json` must say every request was accepted;
    the step summary lists the run ids to look for in GA4 Realtime and DebugView (the example's README, "Verification").
  - `dependabot.yml`: weekly updates, one grouped pull request for the pub dependencies of the three packages and two
    for the GitHub Actions (the workflows and the two composite actions): `google-github-actions/auth` and
    `subosito/flutter-action`, which run next to a credential, in a group of their own, and the rest together.
- Chaos tests: `test/integration/firebase/firestore/chaos/` in `cloud_firestore/cloud_firestore_dart` puts a test-only
  TCP proxy (`test/util/chaos_proxy.dart`) between a client and the emulator and cuts, stalls or delays the connection.
  They run with the integration suite (emulator only). The randomized soak test is short by default:
  `CHAOS_SOAK_SECONDS` (default 4), `CHAOS_SOAK_CLIENTS` (default 3) and `CHAOS_SOAK_SEED` make it longer or repeat a
  run; on failure it prints the seed and the log of the operations. They also run over the web transport
  (`--transport=webchannel` and `webchannel-longpolling`, the proxy is at TCP level): every scenario passes there except
  one that is skipped with a reason (it needs two increments in flight at once, and the web transport never sends an
  increment before the answers to the earlier writes arrived).
- `start_auth_emulators.sh`, `stop_auth_emulators.sh` `[auth port] [firestore port]` (defaults 9197 and 8197): the
  Firebase Auth emulator (needs the firebase CLI, see above) and a private Firestore emulator whose rules require a
  signed-in user (`auth_emulators/firestore.rules`), for
  `firebase_auth/firebase_auth_providers_dart/test/auth_emulator_test.dart` and
  `cloud_firestore/cloud_firestore_dart/test/integration_auth`. The start script prints the two variables to export
  (`FIREBASE_AUTH_EMULATOR_HOST`, `FIRESTORE_AUTH_RULES_EMULATOR_HOST`); the tests are skipped without them. Each
  emulator is stopped by its own pid; the shared emulators and their rules are not touched. The firebase CLI also opens
  a hub and a logging port for the Auth emulator; they default to the auth port + 1 and + 2 (not the CLI's 4400 and
  4500) and can be set with `AUTH_HUB_PORT` and `AUTH_LOGGING_PORT`.
- `linux/run_in_container.sh [suites] [linux/arm64|linux/amd64]`: the unit tests (`test_all.sh`) and the integration
  suites in a Linux container. `suites` is a comma-separated list of `unit`, `integration`
  (`test_integration.sh standard`), `web` (the same over the web transport, then long polling, each on a fresh emulator)
  and `enterprise` (`test_integration.sh enterprise`, with an Enterprise edition emulator on 8181 next to the standard
  one); `all` is all four, the default `unit,integration`. The image is built from `linux/Dockerfile`: `dart:stable` on
  Debian, Java 21, only the runtime package of SQLite. The emulator runs inside the container from the JAR in
  `~/.cache/firebase/emulators` (copied in, never modified), so no emulator of the host is used. The container gets
  `CAP_NET_ADMIN` and `FIRESTORE_TEST_NET_ADMIN=1` for the connectivity test that adds a network interface
  (`connectivity_interface_change_test.dart`). It is named `fsdart-linux-test-<arch>-<pid>` and removed on exit; logs go
  to `TEST_LOG_DIR`. The platform that is not the one of the Docker server runs emulated. On an Apple silicon Mac
  (Rosetta), x64 fails three unit tests every time, all sensitive to how fast code first runs:
  `exponential_backoff_test` (first attempt under 50 ms), `task_scheduler_test` `canScheduleTasksInTheFuture` (timers 4
  ms apart) and `cancelled_call_close_test` (times out); they pass natively on arm64, and the unit job of CI runs them
  on x64.
- `interop/`: Node harness for the interop tests with the JS SDK and firebase-admin (`npm install` there; see its
  README).
- `bench/`: micro-benchmarks for hot paths.
- Regenerating the Firestore protos: `cloud_firestore/cloud_firestore_dart/tool/gen_protos.sh` (needs `protoc_plugin`
  25.1.0, matching protobuf 6.x; set `PROTOC_GEN_DART` to use a `protoc-gen-dart` that is not on `PATH`). The well-known
  types (`google/protobuf/*.proto`) are not generated: they come from `package:protobuf/well_known_types`. If `protoc`
  is unusable, set up `tool/protoc_wrap.sh` (see its header) and pass `PROTOC="$PWD/tool/protoc_wrap.sh"`.

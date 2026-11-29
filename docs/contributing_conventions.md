# Conventions

The rules the packages follow, each with a short example and a file on `main` that follows it. It is a
reference: [contributing_a_product.md](contributing_a_product.md) has the design rules and the order of work,
[AGENTS.md](../AGENTS.md) the checks. Older code (Firestore above all) predates some of these; new code and
changes to unpublished APIs follow them.

## Errors

A failure of the service is the package's `FirebaseException` subclass. It keeps the kebab-case string `code`
(FlutterFire matches on it) and adds a typed view: a `<Product>ErrorCode` enum with `fromCode`, an `unknown`
value for a code this version does not know, and an `errorCode` getter. Auth calls its enum `AuthErrorKind`,
because `AuthErrorCode` is the existing class of string constants.

```dart
enum FunctionsErrorCode {
  cancelled('cancelled'),
  unknown('unknown'),
  // ...
  ;
  const FunctionsErrorCode(this.code);
  final String code;
  static FunctionsErrorCode fromCode(String code) => /* ... */ unknown;
}

FunctionsErrorCode get errorCode => FunctionsErrorCode.fromCode(code);
```

A test iterates `values`, so a new code is covered at once: every value maps to its string and back, the
strings are unique and kebab case, and an unknown string gives `unknown`.

- `cloud_functions/cloud_functions_dart/lib/src/exception.dart`, its test `test/error_code_test.dart`
- `firebase_auth/firebase_auth_providers_dart/lib/src/auth_error_kind.dart`
- the template: `tool/templates/product_package/test/error_code_test.dart.tmpl`

## Closed sets: enum or sealed

An **enum** is for codes and kinds that grow. Its doc ends with this line, verbatim:

```dart
/// New values may be added in any minor release: a `switch` over this enum needs a `default` (or
/// wildcard) branch.
```

A **sealed** type is for a family that users switch over exhaustively, where each subtype carries its own
fields. Its doc says:

```dart
/// Adding a subtype is a breaking change and ships only in a major release.
```

A switch over another package's enum keeps a wildcard branch, as
`firebase_auth/firebase_auth_providers_dart/lib/src/secure_flow_errors.dart` does for `ProviderAppExceptionKind`.

A promise made in a published release (for example "a new kind comes only in a breaking version" on
`ProviderAppExceptionKind` in `secure_flow` 0.4.0) stands over this default rule until a major release.

- enum: `cloud_functions/cloud_functions_dart/lib/src/exception.dart` (`FunctionsErrorCode`)
- sealed: `firebase_app_check/firebase_app_check_dart/lib/src/provider.dart` (`AppCheckProvider`),
  `firebase_installations/firebase_installations_dart/lib/src/exception.dart`

## `Error` or the package's exception

Misuse is a bug of the caller and throws an `Error`: `ArgumentError` for a bad argument, `StateError` for a
call in the wrong state (after `close()`). A failure that depends on data, the network or the server throws the
package's exception. The core is the one exception: `NoAppException`, `DuplicateAppException` and
`AppDeletedException` of `firebase_app_dart` are `FirebaseException`s, as in FlutterFire, and implement
`StateError` until 0.3.

```dart
FirebaseFunctions(app, region: 'Europe West');   // ArgumentError: not a DNS label
await functions.close();
functions.httpsCallable('echo');                 // StateError
await callable.call();                           // FirebaseFunctionsException on a failure
```

- `cloud_functions/cloud_functions_dart/lib/src/firebase_functions.dart`
- `firebase_core/firebase_app_dart/lib/src/firebase_error.dart`

## Test seams

The clock, randomness, delays and server origins go through a `@visibleForTesting` named constructor `.test(...)`
that takes everything the main constructor takes plus the seams. Public constructors have no seams. `httpClient`
is not a seam: it is a supported parameter of the main constructor (a proxy, custom TLS), and the instance does
not close a client it was given.

```dart
@visibleForTesting
FirebaseRemoteConfig.test(
  FirebaseApp app, {
  required FirebaseInstallations installations,
  // ... every parameter of the main constructor, httpClient included ...
  Uri? serverOrigin,
  DateTime Function()? clock,
  double Function()? random,
  Future<void> Function(Duration duration)? delay,
})
```

- `firebase_remote_config/firebase_remote_config_dart/lib/src/firebase_remote_config.dart`
- `cloud_functions/cloud_functions_dart/lib/src/firebase_functions.dart` (`FirebaseFunctions.test`)

## Emulators

A named constructor `X.emulator(...)` with `String host = 'localhost'` and `required int port`, then the other
parameters of the main constructor; and a static `emulatorFromEnvironment` that reads the official
`FIREBASE_<PRODUCT>_EMULATOR_HOST` and returns null when it is not set. No record or value class for the
host and port. No other constructor reads the environment.

```dart
FirebaseFunctions.emulator(FirebaseApp app, {String host = 'localhost', required int port, ...});
static FirebaseFunctions? emulatorFromEnvironment(FirebaseApp app, {...});

final FirebaseFunctions functions =
    FirebaseFunctions.emulatorFromEnvironment(app) ?? FirebaseFunctions(app);
```

- `cloud_functions/cloud_functions_dart/lib/src/firebase_functions.dart`
- `firebase_admin/firebase_admin_dart/lib/src/app.dart` (`FirebaseAdminApp.emulator`)

## Lifecycle

`Future<void> close()` is idempotent (a second call returns the same future), `bool get isClosed` reports it,
and a call after it throws `StateError`. Deleting the app closes the instance, and an app that is already
deleted is refused at construction (its `onDeleteApp` will not fire again). `close()` must not await the cancel
of a subscription to a stream the caller owns (an Auth provider's `onTokenChanged`): that cancel may never
complete.

```dart
Future<void> close() => _closing ??= _close();

Future<void> _close() async {
  unawaited(_authSubscription?.cancel()); // the caller's stream: not awaited
  await _transport.close();               // our own
}
```

- `tool/templates/product_package/lib/src/__plugin__.dart.tmpl`
- `firebase_data_connect/firebase_data_connect_dart/lib/src/api/data_connect.dart` (`_close`)

## Streams

Every stream's doc says whether it is broadcast or single-subscription, whether a new listener gets the
current value (replay), and when the request starts. A lazy stream starts its request at listen. A stream is
cancelled by cancelling its subscription, never with an `abortTrigger` parameter. A one-shot call may have an
`abortTrigger` sibling instead, named like `callAbortable`.

```dart
/// The stream is single-subscription and the request is sent when it is listened to. Cancelling the
/// subscription aborts the request; nothing is emitted after it.
Stream<CallableStreamEvent> stream([Object? data]);

Future<HttpsCallableResult<T>> call<T>([Object? data]);
Future<HttpsCallableResult<T>> callAbortable<T>(Object? data, {required Future<void> abortTrigger});
```

- `cloud_functions/cloud_functions_dart/lib/src/https_callable.dart`
- `firebase_core/firebase_app_dart/lib/src/firebase_app.dart` (`onDeleteApp`: broadcast, no replay)

## API shape

- **Named parameters** for options and every `bool` (the lint `avoid_positional_boolean_parameters`).
- **Options are immutable `const` objects** given at construction, never set afterwards:
  `FirebaseAnalytics(app, options: const AnalyticsOptions(...))`
  (`firebase_analytics/firebase_analytics_dart/lib/src/options.dart`).
- **Typed values**: `Uri` for URLs, `Duration` for time, sizes as `int` bytes named `...Bytes`, binary data as
  `Uint8List`. `customDomain` is a `Uri` and `timeout` a `Duration` in
  `cloud_functions/cloud_functions_dart/lib/src/firebase_functions.dart`.
- **No sentinels**: `int?` instead of -1, and an explicit `remove(key)` instead of `write(key, null)`
  (`firebase_installations/firebase_installations_dart/lib/src/store/key_value_store.dart`).
- **Methods, not getters,** for anything that allocates or decodes: `value.asBytes()`, `value.asJson()`
  (`firebase_remote_config/firebase_remote_config_dart/lib/src/value.dart`).
- **The parity rule**: a FlutterFire name stays where the FlutterFire shim depends on it (`getString`,
  `httpsCallable`, `photoURL`), even when Dart would name it differently. The positional `call([data])` of
  FlutterFire stays too.

## When an API may break

- **Unpublished** (no tag, not on pub.dev): change it freely, and remove what was deprecated.
- **Published**: add the new API, mark the old one `@Deprecated('Use X.')` and ship a minor release; remove it
  only in a major (for 0.x, the next 0.y.0).
- **Check pub.dev and the release tags** (`git tag -l '<package>-v*'`) before treating anything as unpublished.
  `secure_flow` 0.4.0 was released while a branch still treated it as unpublished: the branch removed
  `SecureFlowPurpose.deviceCode` and rewrote the 0.4.0 CHANGELOG section, and had to be redone.
- **Never rewrite a released CHANGELOG section.** New work goes in a section marked unreleased at the top:
  `## (unreleased)` or `## 0.4.1 (unreleased)` (`secure_flow/secure_flow/CHANGELOG.md`).

## The public API scanner

`dart tool/public_api/bin/check_public_api.dart` resolves the exported libraries of the packages in its
`defaultPackages` and flags what leaks internals into the public API:

| Rule | Flags |
|---|---|
| `internal-type:<Name>` | a type whose name contains `Internal`, exported or named in a public signature |
| `internal-ctor` | a public `.internal` constructor |
| `internal-annotation` | an exported declaration, member or parameter annotated `@internal` |
| `visible-for-testing` | the same with `@visibleForTesting`, except a constructor named `test` or `forTesting` |

The findings that exist today are listed in `tool/public_api_allowlist.txt` (`package|declaration|rule`). CI's
`public-api` job fails on a finding that is not listed and on a line that no longer matches. When it fails,
first move the code to a library under `lib/src` that no barrel exports; regenerate with `--update` only to
remove lines of findings you fixed, or after an owner's decision to accept a new one. Flutter packages, the web
branch of a conditional export and inherited members are not scanned. See [tool/README.md](../tool/README.md)
(`public_api/`).

## Secrets

A secret (an API secret, a token) is never readable from outside the library that uses it: a private field,
read by a `part` file of the same library, not a public getter or extension. URLs are stripped of their
query, fragment and user info before they are stored and before they are sent, and `toString` never prints them
whole.

```dart
// transport.dart
part 'sender.dart';
final class DirectTransport extends AnalyticsTransport {
  final String _apiSecret; // read only by sender.dart, a part of this library
  @override
  String toString() => 'AnalyticsTransport.direct(apiSecret: <hidden>, ...)';
}
```

- `firebase_analytics/firebase_analytics_dart/lib/src/transport.dart` and `sender.dart`
- `firebase_error_reporting/firebase_error_reporting_dart/lib/src/wire.dart`

## Style

- **Lints**: the root [analysis_options.yaml](../analysis_options.yaml), `package:lints/recommended.yaml` plus
  Effective Dart rules (`public_member_api_docs`, `comment_references`, `prefer_final_locals`,
  `unawaited_futures`, `only_throw_errors`, `prefer_single_quotes` and others). A clean package passes
  `dart analyze --fatal-infos`.
- **Types are written out** (the style of `always_specify_types`, not enabled as a lint):
  `final List<String> names = <String>[];`, `(String name) => ...`.
- **Bare `library;`** in new code, with `@docImport` for doc references to libraries it does not import.
  `cloud_firestore_dart` keeps named libraries: its golden test looks them up by name.
- **Barrels export with `show`**, never everything:
  `firebase_remote_config/firebase_remote_config_dart/lib/firebase_remote_config_dart.dart`.
- **Doc comments add a fact**: what it does, the unit, what null means, what it throws. They never restate the
  member's name: not `/// The timeout.` but `/// The timeout of a callable that does not set its own.`
- **120 columns** at most, for comments and Markdown; code is what `dart format` writes.

## Docs checks

- Any change to a README or to `docs/` runs these three snippet tests, each of which compiles the
  ```` ```dart ```` blocks it reads (fix what `dart analyze test/readme` reports in the Markdown):
  - Firestore: `UPDATE_GOLDEN=1 dart test test/unit/api/readme_snippets_test.dart` in
    `cloud_firestore/cloud_firestore_dart` (the READMEs, `docs/migrating_from_vm_packages.md`, `docs/guides`);
  - SQLite: `UPDATE_GOLDEN=1 dart test test/readme_snippets_test.dart` in
    `firebase_database/firebase_database_dart_sqlite`;
  - the adapter: `UPDATE_GOLDEN=1 flutter test test/readme_snippets_test.dart` in
    `firebase_database/firebase_database_dart_platform` (its golden is keyed by line, so a shift elsewhere in
    the guide changes it).

  A package with its own guide also runs its own snippet test ([AGENTS.md](../AGENTS.md), "Checks").
- Figures work in light and dark mode: the rules are in [docs/images/README.md](images/README.md), and
  `dart tool/check_figures.dart` checks them.

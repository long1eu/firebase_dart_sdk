## Unreleased

- Docs: `AuthTokenProvider.onTokenChanged` says that every change of `uid` is announced in the step it happens, before the provider does anything else, and that a token that is not empty may be a placeholder. `uid` is read by the Realtime Database for every request: keep it cheap and non-throwing. No code change.

## 0.3.0

- Renamed `GetTokenResult` to `IdTokenResult` (matching FlutterFire).
- `AuthTokenProvider.getAccessToken` returns an `IdTokenResult`: an Auth provider of your own changes its
  return type.

## 0.2.6

- Docs: Firestore reads `appCheckProvider` at each request (from `cloud_firestore_dart`'s next release); only
  `FirebaseUserAuth` and the Realtime Database still read it once, when they are created. No code change.

## 0.2.5

- `HostAuth` and `HostAuthResolver`, for host bindings: one place where the auth implementation of a host
  framework registers how to get the signed-in user of a host app (`HostAuth.register`), and where the product
  bindings ask for it when they were given no token provider (`HostAuth.resolve`). One resolver per isolate: the
  last registration before the first `resolve` wins, and `register` throws a `StateError` afterwards. With no
  resolver `resolve` answers null (no user) and logs one line. `markDefault` and `isDefault` tell a binding whether
  the provider on an app came from the resolver. The opt-out of the application (`share` of `register`) is not
  replaced with the resolver: the opt-outs of all registrations add up, and `resolve` answers null for an app that
  any of them refused.

## 0.2.4

- `FirebaseAppHost` (`bool get isCurrent`) and, on `FirebaseApp`, `host` and `outlivedHost`: a marker for host
  bindings, the packages that create a `FirebaseApp` for an app of another framework (for example a FlutterFire app)
  and delete it with that app. The binding passes `host` to `FirebaseApp.withOptions` (it cannot be set later, so an
  app is never listed without it); `outlivedHost` is true when that host is no longer current (its `isCurrent` is false, or throws), which tells any binding that finds the app that
  its host says it is no longer current. Nothing in this package acts on the marker, and `delete()` keeps it.
- `FirebaseApp.installAuthProvider(provider, {host})` and `installAppCheckProvider(provider, {host})` set a provider
  together with the host it was made for; `authProviderHost`, `appCheckProviderHost`, `authProviderOutlivedHost` and
  `appCheckProviderOutlivedHost` read that back. The `authProvider` and `appCheckProvider` setters work as before
  and clear the host of their slot; code that wraps the provider it read installs the wrapper with
  `installAuthProvider(wrapper, host: app.authProviderHost)` (and the same for App Check) to keep it.
- `FirebaseOptions.androidPackageName` and `androidCertSha1` (with `iosBundleId`, which existed) name the app to an
  API key limited to it in Google Cloud. `FirebaseOptions.apiKeyHeaders` gives the headers (`X-Android-Package`,
  `X-Android-Cert`, `X-Ios-Bundle-Identifier`; none on the web), which the services send with the key to Google.
  A malformed Android value throws an `ArgumentError` in `fromJson`, `copyWith` and `FirebaseApp.withOptions`; an
  `iosBundleId` that cannot be a bundle id is not sent. An `iosBundleId` that was only stored before is now sent. A class
  that `implements FirebaseOptions` without `noSuchMethod` has to add the new members.
- `FirebaseOptions.setAndroidApp` gives the Android values to options that have none of their own, such as those made
  from FlutterFire's.
- No change for an app that nobody gives a host. A class that `implements FirebaseApp` (a test double) without
  `noSuchMethod` has to add the new members.

## 0.2.3

- `DuplicateAppException`, `NoAppException` and `AppDeletedException`: `FirebaseException` subtypes (codes
  `duplicate-app`, `no-app`, `app-deleted`, plugin `core`) that `Firebase.app`, `Firebase.initializeApp`,
  `FirebaseApp.withOptions`, `FirebaseApp.instance` and the members of a deleted app now throw. They also implement
  `StateError`, so code that catches the `StateError` of those calls keeps working. That is transitional:
  `implements StateError` goes in the next breaking release (0.3), so catch the typed class or `FirebaseException`
  instead. `StateError.stackTrace` is null on these (the stack trace of `catch (e, st)` is unaffected).
- Their `message` is unchanged, but `toString` changed at the former `StateError` sites (`FirebaseApp.withOptions`
  for a duplicate, `FirebaseApp.instance`, the members of a deleted app): `Bad state: FirebaseApp was deleted` is
  now `[core/app-deleted] FirebaseApp was deleted`.
- These errors are now `Exception`s: an `on Exception` or `on FirebaseException` handler catches them, where the
  `StateError` passed through it before.
- `FirebaseApp.delete()` closes `onDeleteApp` and `onDataCollectionChange` after the last event, so `await for` loops
  over them end.
- Internal cleanup: reading the claims of a token whose payload has a length that base64 padding does not fix no
  longer throws and catches a bare `Exception` inside the package; as before, the token gives no claims.
- `AppCheckTokenResult` has `==` and `hashCode` (token and error).
- Documentation: stream semantics of `onDeleteApp` and `onDataCollectionChange` (broadcast, no replay, closed on
  delete). The library comments use `@docImport` instead of imports that only the documentation needs.
- Doc comments of `isAutomaticDataCollectionEnabled` name its reader.
- Documentation: point S8 of the provider contract: a `getToken(forceRefresh: true)` that cannot run answers with
  the cached token when it is still valid, with no error; callers never throttle forced refreshes themselves. S2
  gains one exception: a refresh that fails while the cached token has not expired yet answers with that token and
  the error, as the JS SDK does.
- `LimitedUseAppCheckTokenProvider`: a second interface, with `getLimitedUseToken()`, for a provider that can mint
  a token for one request to a backend that consumes App Check tokens. `AppCheckTokenProvider` itself is
  unchanged, so every existing provider compiles as before. A provider that does not implement it gives no App
  Check token on a limited-use request; nothing falls back to `getToken`.
- `AppCheckTokenProvider.responseDeadline` (8 s): how long a provider may take to answer. A closed provider answers
  with an empty token.
- `AppCheckTokenResult.failure(error)` and `AppCheckTokenResult.placeholderToken`: the result of a failed request
  carries the placeholder token of the JS and iOS SDKs (the base64 form of `{"error":"UNKNOWN_ERROR"}`). Services
  send it, so that the backend can tell a failed attestation from an app without App Check.
- Documentation: the contract of a provider. A result without an error carries a token with at least 5 minutes of
  life left (half of the lifetime for a token that lives under 10 minutes); a failure is reported with
  `AppCheckTokenResult.failure` and not thrown; `onTokenChanged` is a broadcast stream of successes without
  replay.
- `AppCheckTokenResult.toString()` shows neither the token nor the text of the error:
  `AppCheckTokenResult(token: <redacted>)`, with `error: <runtime type>` when there is an error.
- Documentation: the `authProvider` and `appCheckProvider` rows of the `PlatformDependencies` table name every
  package that reads the provider. Firestore, `FirebaseUserAuth` and the Realtime Database read the App Check
  provider once, when they are created; the other services read it at each request.

## 0.2.2

- Documentation: an `AuthTokenChange` is a signal. An empty token means signed out; a token that is not empty may
  be a placeholder, so callers take the token from `AuthTokenProvider.getAccessToken`. No change in behaviour.

## 0.2.1

- `GetTokenResult.signInSecondFactor`: the second factor of the sign-in (`firebase.sign_in_second_factor`), or null.

## 0.2.0

Breaking: the API takes the names and shapes of FlutterFire's `firebase_core`. Every change is in
[docs/api_migration_0_2.md](https://github.com/long1eu/firebase_dart_sdk/blob/main/docs/api_migration_0_2.md).

- `Firebase.initializeApp`, `Firebase.app` and `Firebase.apps`; `FirebaseApp.getInstance` and
  `FirebaseApp.apps` are removed. `defaultFirebaseAppName`.
- `FirebaseOptions` uses FlutterFire's field names (`appId`, `messagingSenderId`, `databaseURL`,
  `trackingId`) and accepts its other fields, so a generated options file compiles; `copyWith`.
- `FirebaseException` (plugin, code, message) implements `Exception` and replaces
  `FirebaseError`; the unused Android error classes are removed.
- `delete`, `setAutomaticDataCollectionEnabled` and `setAutomaticResourceManagementEnabled`
  return futures and take the value positionally; `isAutomaticDataCollectionEnabled`.
- The token provider interfaces are `AuthTokenProvider`, `AuthTokenChange` and
  `AppCheckTokenProvider`.
- Fix: `FirebaseOptions.toJson` and `fromJson` keep `dataCollectionEnabled`.

## 0.1.1

Documentation and examples only. No code change.

- Doc comments with compiling samples across the public API.
- A rewritten README, and one example per task in `example/`: default and named apps, options
  from JSON, platform dependencies and app deletion.

## 0.1.0

First release under the new name. This package continues `firebase_core_vm` 0.0.4 (March 2020),
the version `cloud_firestore_vm` 0.0.7 depends on; it is the same code base, revived as part of
the Firestore port. `firebase_core_vm` 0.0.5 to 0.0.8 on pub.dev (August and September 2020) were
published from another branch, and this package does not continue from them. Verified with
its unit tests and through `cloud_firestore_dart`'s emulator suite; against production Firebase
it was only used by the verification kit of `cloud_firestore_dart`, on one Firestore database.

### Renamed package

- **License:** Apache-2.0 (see `LICENSE` and `NOTICE`). `firebase_core_vm` was licensed under
  BSD-3-Clause.
- `firebase_core_vm` is now `firebase_app_dart`: import
  `package:firebase_app_dart/firebase_app_dart.dart` instead of
  `package:firebase_core_vm/firebase_core_vm.dart`. Class names (`FirebaseApp`,
  `FirebaseOptions`, `PlatformDependencies`, ...) are unchanged.
- `_firebase_internal_vm` is folded into this package. Its utilities are reachable through
  `package:firebase_app_dart/internal.dart`, which exists for `cloud_firestore_dart` and is
  **not public API**.
- Migration guide:
  [docs/migrating_from_vm_packages.md](https://github.com/long1eu/firebase_dart_sdk/blob/main/docs/migrating_from_vm_packages.md).

### Breaking changes

- Dart 3.8 (`sdk: ^3.8.0`, the floor of `cloud_firestore_dart` and the lowest SDK the CI runs)
  with sound null safety. `FirebaseOptions.projectId`, `databaseUrl`,
  `storageBucket`, `gcmSenderId` and `gaTrackingId` are nullable; `apiKey` and `applicationId`
  are required.
- `FirebaseApp.setDataCollectionDefaultEnabled` takes a required named `enabled`.
- `FirebaseApp.persistenceKey` uses URL-safe base64 without padding; keys computed by older
  versions differ.
- The Flutter example app is replaced by a command-line `example/main.dart`.
- `GetTokenResult.toString()` and `InternalTokenResult.toString()` no longer contain the token
  (or, for `GetTokenResult`, the claims); they print `<redacted>`.
- `FirebaseApp.withOptions` throws an `ArgumentError` for options with an empty application id
  in every build; the check was an `assert` of the `const` `FirebaseOptions` constructor only.

### Added

- `PlatformDependencies.appCheckProvider` (`InternalAppCheckTokenProvider`,
  `AppCheckTokenResult`), used by `cloud_firestore_dart` to send the App Check header.
- `FirebaseOptions` equality and `FirebaseOptions.fromJson`.
- Experimental web support: `FirebaseApp.withOptions` no longer throws `UnimplementedError` on
  the web, so that `cloud_firestore_dart` can run there. Only creating an app and using it with
  Firestore was tried in a browser (Chrome).
- Every exported class and member has a doc comment; `dart doc` runs without warnings.

### Fixed

- `FirebaseApp.delete` removes the app by name.
- `GetTokenResult` tolerates tokens with missing claims.

## Versions published as `firebase_core_vm`

## 0.0.4

- Expose `isWeb`, `isMobile` and `isDesktop` based on conditional imports
- Throw unimplemented error when trying to create a FirebaseApp in a js/html context

## 0.0.3

- Rename library from `firebase_common` to `firebase_core`

## 0.0.2

- Add flutter example
- Update README

## 0.0.1

- Initial release
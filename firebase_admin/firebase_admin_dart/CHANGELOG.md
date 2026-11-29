## Unreleased

- Discontinued: this package is no longer developed. Use Google's
  [`firebase_admin_sdk`](https://pub.dev/packages/firebase_admin_sdk); the README has a migration table. The
  examples of this repository (`relay_guard`, `analytics_relay`, `error_reporting_relay`) moved to it.
- `FirebaseAdminErrorCode` (enum, `unknown` for a code not listed) and `FirebaseAdminException.errorCode`, the
  typed form of `code`. `code` is unchanged. New values may come in any minor release, so a `switch` needs a
  `default` branch. `errorCode` is a new member of `FirebaseAdminException`: a class that implements it must add
  it.
- `FirebaseAdminApp.test(...)` throws an `ArgumentError` unless exactly one of `credential` and
  `authEmulatorHost` is given.
- `FirebaseAdminApp.test(...)` carries the `clock` for tests; the `clock` parameter of `FirebaseAdminApp` and
  `FirebaseAdminApp.emulator` is deprecated in its favour.
- App Check: the constants of `FirebaseAppCheckAdmin` are private (they were never released);
  `VerifiedAppCheckToken` has final fields set once, unmodifiable `claims` and `audience`, and `==`/`hashCode`.
- Breaking (unreleased API), App Check admin:
  - The factory `FirebaseAppCheckAdmin(app)` is gone (the class is `final`); `app.appCheck()`, a method like
    `app.auth()`, returns the same object every time. Migration: write `app.appCheck()`.
  - `FirebaseAppCheckAdminException` is `sealed` with `InvalidAppCheckTokenException` (`invalid-argument`, plus
    `reason`, the enum `InvalidAppCheckTokenReason`), `ExpiredAppCheckTokenException` and
    `AppCheckKeysUnavailableException`; its public constructor is gone. Migration: `catch` the root as before, or
    `switch` over the three kinds; read `reason` instead of parsing `message`. A `switch` over the reason needs a
    `default` branch.
- Docs: the credential kinds `ServiceAccountCredential` and `IamCredential` are documented as not exported.
- `package:firebase_admin_dart/app_check.dart`: `FirebaseAppCheckAdmin` (`app.appCheck()`) with
  `verifyToken(token, {projectNumber, clockSkew})`, which checks a Firebase App Check token as the Node and
  Python Admin SDKs do (the JWKS of `firebaseappcheck.googleapis.com`, kept for six hours, fetched again at most
  every five minutes for an unknown `kid` and not retried for 30 seconds after a failure; RSA keys of 2048 to
  8192 bits; `typ`, `alg` RS256, `kid`, the signature, `iss`, `aud`, `sub`, `exp`, `iat`, `nbf`) and returns a `VerifiedAppCheckToken` with the app id.
  Errors are `FirebaseAppCheckAdminException`s: `invalid-argument`, `app-check-token-expired`, `internal-error`.
  Replay protection (`consumeAppCheckToken`) is not implemented yet.
- `verifyIdToken`: the fetch of Google's keys times out after 10 seconds, is not tried again for 30 seconds after a
  failure (every check made a request during an outage), and the keys are kept at least five minutes when the
  answer has no `max-age`.
- `verifyToken` of App Check: a failed refetch for an unknown `kid` keeps the current key set instead of
  discarding it.
- `verifyToken` of App Check: a fetch of the keys that times out (10 seconds) is aborted and its answer's stream
  is cancelled, so a stalled key endpoint no longer leaves one open connection per attempt. The request is an
  `http.AbortableRequest`, so the package needs `http` 1.5.0 or later (was 1.2.0). Tests pin the 10 seconds and
  `followRedirects = false`.
- The constraint on `firebase_app_dart` is `^0.2.3` instead of `^0.2.0`, the version this package is developed and
  tested with.

## 0.1.2

No code change. The constraint on `firebase_auth_providers_dart` is `>=0.2.0 <0.5.0` instead of
`>=0.2.0 <0.4.0`, so that the package can be used with `firebase_auth_providers_dart` 0.4.0.

## 0.1.1

No code change. The constraint on `firebase_auth_providers_dart` is `>=0.2.0 <0.4.0` instead of `^0.2.0`, so that
the package can be used with `firebase_auth_providers_dart` 0.3.0. It compiles against 0.2.x and 0.3.0.

## 0.1.0

First version.

- Licensed under Apache-2.0 (see `LICENSE` and `NOTICE`), like the other packages of the repository.
- `firebase_admin_dart.dart`: `FirebaseAdminApp` (a project, its credential, the emulators, the HTTP client),
  `AdminCredential.serviceAccount` (a key file you loaded) and `AdminCredential.iam` (any access token source,
  signing by the IAM Credentials API), `FirebaseAdminException`. `adc.dart` (needs `dart:io`):
  `applicationDefaultCredential()`.
- `auth.dart`: `FirebaseAuthAdmin` (`app.auth()`) with `createCustomToken` (RS256 with a key, IAM `signBlob`
  without one, unsigned in emulator mode), `createUser`, `getUser`, `findUserByEmail`, `updateUser`,
  `deleteUser`, `deleteUsers` (batches of 1000), `setCustomUserClaims`, `revokeRefreshTokens` and
  `verifyIdToken` (Google's x509 keys cached for their `max-age`, RS256 checked in pure Dart, `checkRevoked`).
  `AdminUser`, `DeleteUsersResult`, `VerifiedIdToken`, and `FirebaseAuthAdminException` with the codes of the
  Node Admin SDK.
- Pure Dart: compiles for the VM, Flutter and the web (dart2js and dart2wasm). No `dart:ffi`, no `googleapis`,
  no `pointycastle`.
- Requires Dart 3.8.0 or later.

Verified with unit tests and against the Firebase Auth emulator. On 2026-11-18 the main path also passed against
one real Firebase project (`example/production_check.dart`, `firebase_auth_providers_dart` 0.2.1 as the client),
keyless: admin calls with the Application Default Credentials of a person
(`applicationDefaultCredential(serviceAccountEmail: ..., quotaProjectId: ...)`), custom tokens signed by the IAM
Credentials API `signBlob` as a service account that person may impersonate. All seven steps passed: `createUser`;
`createCustomToken` and `signInWithCustomToken` with claims whose standard base64 would hold `+` and `/`; the
claims in the ID token; `verifyIdToken` against Google's keys with `checkRevoked`; `setCustomUserClaims`, `getUser`
and a refreshed ID token with the claims; `revokeRefreshTokens`, after which `checkRevoked` rejects the old token
with `id-token-revoked`; `deleteUser`, after which `getUser` gives `user-not-found`.

Not run against a real project: local signing with a key (`AdminCredential.serviceAccount`), `findUserByEmail`,
`updateUser`, `deleteUsers` batches, tenants, the email lookup on the metadata server of Google Cloud, and user
credentials without a quota project.

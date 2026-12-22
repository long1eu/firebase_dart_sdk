## Unreleased

- The package compiles for the web. It always imported the SQLite cache of the Realtime Database, which needs
  `dart:ffi`, so no version before this one did.
- On the web the session is kept in IndexedDB, else `localStorage`, else memory (`BestWebAuthStorage`), as in
  `firebase_auth_dart_platform`. The code for the web that never compiled chose the secure storage plugin, which is
  not recommended there. When the stored session cannot be read, the app starts signed out.

## 0.2.2

- No change in the API. Requires firebase_auth_providers_dart ^0.8.0, which has security fixes for
  the storage of the session on the web.

## 0.2.1

- No change in the API. Requires firebase_auth_providers_dart ^0.7.0.

## 0.2.0

- Linux: `initialize` no longer freezes the app on a keyring prompt nobody answers. Its probe of the secure store
  goes through the keyring gate of `firebase_auth_secure_storage_flutter` (see its CHANGELOG): a prompt not answered
  within 60 s, a dismissed prompt, a locked keyring or a failure of the gate is an unavailable store, and the session
  is kept in memory with the printed line (code `KeyringTimeout`, `KeyringLocked`, `KeyringUnreachable` or
  `KeyringGateFailed`); the session stored in the keyring is not touched. While the prompt is open the app keeps
  running. Requires firebase_auth_secure_storage_flutter
  ^0.1.6.
- Renamed `FirebaseUserAuth` to `FirebaseAuth` (matching FlutterFire).
- `FirebaseFlutter.auth` is a `FirebaseAuth`. The library re-exports `firebase_app_dart` 0.3.0,
  `firebase_auth_providers_dart` 0.6.0 and `firebase_database_dart` 0.3.0 with their renames (see their
  CHANGELOGs).
- Requires firebase_app_dart ^0.3.0, firebase_auth_providers_dart ^0.6.0 and firebase_database_dart ^0.3.0.

## 0.1.2

- Requires firebase_auth_providers_dart ^0.5.0.
- Requires cloud_firestore_dart ^0.4.0.
- Security: `authEmulatorHost` goes through the one emulator host rule of `firebase_auth_providers_dart` 0.5 (see its
  CHANGELOG): a production host of Google or Firebase, a name with `_` or a host without a port now throws an
  `ArgumentError` whose message does not repeat it.

## 0.1.1

- README: the status line no longer names a version; the CHANGELOG lists what each version changed.

## 0.1.0

- `FirebaseFlutter.initialize`: app identity, `FirebaseUserAuth` on the secure store (memory when
  it is unavailable), SQLite caches for Firestore and the Realtime Database, shutdown on exit.
- `FlutterPlatformDependencies`: lifecycle and optional connectivity events.

## Unreleased

- Renamed `FirebaseUserAuth` to `FirebaseAuth` (matching FlutterFire).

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

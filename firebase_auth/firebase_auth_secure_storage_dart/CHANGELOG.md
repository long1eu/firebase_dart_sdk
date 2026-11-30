## 0.1.2 (unreleased)

- **Security, Linux: a sign-out while the keyring is locked no longer reports success without deleting the session.**
  Affected: 0.1.0 and 0.1.1, where the session was back after an unlock. Such a sign-out now throws a
  `SecureAuthStorageException`; the user is signed out in memory, but the session may still be stored: unlock the
  keyring and delete it again (`FirebaseUserAuth.restore()` on the same instance does; a second `signOut()` does not).
  A sign-out that the store fails now deletes the session from `migrateFrom` too.
- The secret store moved to the new package `secure_flow_store`, which has no Firebase dependency: `SecretStore` and
  `SecretStoreError` are re-exported from there (the same types, so code written for 0.1.1 is unchanged), and
  `isAvailable()` and `isUnavailable` use its probe and failure split with the same results as before. The integration
  tests of the store moved with it; this package keeps one of `SecureAuthStorage` on the real store and the one
  without a session bus. `ffi` is no longer a direct dependency.
- Linux: a read that finds no session while the default collection is locked (no prompter, a dismissed prompt)
  throws a `SecureAuthStorageException` whose `isUnavailable` is true, instead of returning null, which looked like a
  sign-out (and let `migrateFrom` move an older session over it).

- The constraint on `firebase_auth_providers_dart` is `^0.4.2` instead of `^0.4.0`, the version this package is
  developed and tested with.

## 0.1.1

- The package description is shorter (180 characters at most), as pub.dev scores it.
- New: `example/main.dart`, the typical use of `SecureAuthStorage` with a fallback file.

## 0.1.0

- First version: `SecureAuthStorage`, an `AuthStorage` of `firebase_auth_providers_dart` for command line tools and
  servers, on the secret store of the system through `dart:ffi`: generic-password items of the macOS login keychain
  (Security.framework), the Secret Service through libsecret (loaded with `dlopen`) on Linux, and one file per key
  encrypted with DPAPI for the current user in `%LOCALAPPDATA%` on Windows. `SecretStore` is the interface of the
  store, for another store or a fake.
- Keys are stored as `<namespace>/<key>`, with the default namespace of `firebase_auth_secure_storage_flutter` on
  desktop (a SHA-256 prefix of the executable path); `namespace` overrides it, and programs run with `dart run` should
  pass one.
- The constructor does no I/O. `isAvailable()` writes, reads back and deletes a probe entry and returns false only
  when the store cannot be used at all in this run.
- Every failure becomes a `SecureAuthStorageException` with the platform, the operation, the native function and
  status, and a remedy; `isUnavailable` says whether the store as a whole cannot be used (no library, no Secret
  Service, a locked Linux collection, no keychain, DPAPI refusing access without an interactive logon). No stored
  value is ever printed or put in an exception, and nothing is written anywhere else instead.
- `migrateFrom` moves a session from another storage with the rules of the Flutter package (read, write, read back
  and compare, then delete there; a sign-out deletes it there too).
- Tested: unit tests with fakes of the store; the integration tests run in CI against the real store on Linux
  (libsecret, gnome-keyring), Windows (DPAPI) and macOS (login keychain).
- `isAvailable()` probes under a key of its own for each call (`<namespace>/.probe-<pid>-<random>`), so processes
  of one program that start together no longer read each other's probe value and throw.
- Windows: each write goes through a temporary file of its own (`<file>.<pid>.<random>.tmp`) before the rename, so
  two processes writing the same session cannot leave a corrupt file. A file that does not decrypt still fails the
  read with a `CryptUnprotectData` error that is not "unavailable", and is left in place.
- Windows: `CryptProtectData` and `CryptUnprotectData` are no longer leaf calls, so a slow DPAPI call (an RPC to
  LSASS or a domain controller) no longer holds up garbage collection. The error code is still read right after
  the call; a code that looks overwritten by the VM (0 or 127) makes the call once more.

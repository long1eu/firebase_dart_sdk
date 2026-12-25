## Unreleased

- Security: with `migrateFrom`, a sign-out whose delete in the old storage failed (a session file in a read-only
  directory) is no longer undone at the next start. Before, the sign-out completed, the failure went only to
  `onMigrationIssue`, and the next read moved the old copy back as the session. Now such a sign-out writes an entry
  `firebase_auth_secure_storage.signed-out:<SHA-256 of the storage key>` to the secure store, whose value is the
  SHA-256 of the copy the old storage still holds (no secret). A copy the entry names is not moved: the read returns
  null and tries the delete again, and removes the entry when that delete succeeds. Any other copy is a later
  session: it is moved as usual and the entry is removed. A sign-in never removes the entry.
  - No entry is written when the old storage holds nothing for the key. When the copy can be neither deleted nor
    read, the entry is `*` and holds back any copy, until a read can read the copy (the entry then names it) or
    delete it.
  - The sign-out still completes and still reports `MigrationStep.deleteOld`. When the entry cannot be written
    either, it now throws a `SecureAuthStorageException` for `delete`.
  - A move reads the entry once before it writes the session: one more read of the store, only with `migrateFrom`
    and only when the old storage holds a session. Without `migrateFrom` nothing changes.
  - Not covered: a process that ends between the failed delete and the write of the entry; and a `*` entry with no
    copy behind it (a later sign-out deleted the copy, or there was none and the read and the delete both failed).
    The next session that comes to the old storage is then deleted, or held back for good if it cannot be deleted.

## 0.1.8

- No change in the API. Requires firebase_auth_providers_dart 0.8.x, which has security fixes for
  the storage of the session on the web.

## 0.1.7

- No change in the API. Requires firebase_auth_providers_dart 0.7.x.

## 0.1.6

- **Linux: a keyring prompt nobody answers no longer freezes the app.** The plugin calls libsecret on the platform
  thread, where the root isolate runs, so a prompt for a new keyring or for a locked one stopped every timer, frame
  and channel reply until it was answered, for ever when nobody was there (Xvfb, a kiosk, a desktop left alone).
  Before the first plugin call of the isolate, a gate now asks the keyring the same question from a helper isolate
  (`probeSecretStore` of `secure_flow_store`, new dependency) and waits for it at most 60 s: it stores, reads back
  and deletes an item `<namespace>/.gate-<pid>-<random>` of the service `firebase_auth_secure_storage`, never a
  session. The plugin is called only after the gate passed, or found no D-Bus session bus (the plugin then fails at
  once with its own error, as before). Every other answer fails the call without a plugin call, with a
  `SecureAuthStorageException` whose `isUnavailable` is true (false for a delete, as before) and whose `code` is
  `KeyringTimeout` (no answer within 60 s, a prompt may be waiting), `KeyringLocked` (a dismissed unlock prompt),
  `KeyringUnreachable` (a dismissed "new keyring" prompt, no Secret Service on the bus) or `KeyringGateFailed` (any
  failure of the gate itself). A caller that falls back on `isUnavailable` (the default storage of
  `firebase_auth_dart_platform`, `FirebaseFlutter.initialize` of `firebase_flutter_dart`) then keeps the run's session
  in memory; the session stored in the keyring is not touched. One gate per isolate, for every instance; after a
  pass later calls skip it, after any other end the next call starts a new one, and while a gate that timed out still
  waits for its prompt, calls fail at once. Not under `flutter test`.
- Changes of behaviour on Linux: a dismissed "new keyring" prompt, and a Secret Service on the bus without a login
  keyring and without a display, are now unavailable (memory at once, one prompt) instead of a `Libsecret error` that
  was not; no Secret Service on the bus is `KeyringUnreachable` instead of `Libsecret error` (still unavailable). An
  app whose own `SecureAuthStorage` starts with a read now gets the keyring prompt (or, with nobody there, the 60 s
  wait and then a `KeyringTimeout`) at that read, where the plugin's read used to return null at once on a profile
  without a keyring and only the first write prompted.
- For tests: `SecureAuthStorage.keyringGateOverride` (a `KeyringGate` that answers a `KeyringGateResult`),
  `SecureAuthStorage.keyringGateTimeout` and `SecureAuthStorage.resetKeyringGateForTesting()`, all
  `@visibleForTesting`. `test/linux/keyring_prompt_test.sh` runs the gate against a real gnome-keyring prompt in Xvfb
  (answered, answered late, dismissed).
- Requires firebase_auth_providers_dart >=0.6.0 <0.7.0.

## 0.1.5

- A failed `delete` (a sign-out) is never `isUnavailable`, and its `remedy` never suggests another storage, as in
  `firebase_auth_secure_storage_dart`: it says the session may still be in the secure store, how to retry, and to
  revoke the refresh tokens when in doubt. A caller that moves to another storage when the store is unavailable would
  otherwise leave the session in the store, where it is read again at a later start.

## 0.1.4

- A sign-out whose delete fails in the secure store still deletes the session from the old storage of `migrateFrom`
  (the plaintext session file of earlier versions), as `firebase_auth_secure_storage_dart` does: that copy is no longer
  moved back as the session at a later read. The error of the store is still thrown.

## 0.1.3

- `SecureAuthStorageMigrationIssue.toString()` and `SecureAuthStorageMigrationException.toString()` no longer
  include the session key, which contains the API key of the app, so the line `SecureAuthStorage` prints for a failed
  migration step does not show it. The `key` field of both is unchanged.

## 0.1.2

- The package description is shorter (180 characters at most), as pub.dev scores it.

## 0.1.1

No code change. The constraint on `firebase_auth_providers_dart` is `>=0.3.0 <0.5.0` instead of `^0.3.0`, so
that the package can be used with `firebase_auth_providers_dart` 0.4.0.

## 0.1.0

- First version: `SecureAuthStorage`, an `AuthStorage` of `firebase_auth_providers_dart` on top of
  `flutter_secure_storage` 11.2, for `FirebaseUserAuth` and for `FirebaseAuthDart.use(storageFor:)` of
  `firebase_auth_dart_platform`, whose default storage it is. `FirebaseUserAuth` uses it only when passed.
- Keys are stored as `<namespace>/<key>`. The default namespace is unique per program and stable:
  `firebase_auth_secure_storage:<app>`, where `<app>` is a SHA-256 prefix of the executable path on macOS, Linux and
  Windows, `sandbox` on Android and iOS and `web` on the web; `namespace` overrides it. On iOS and macOS the items
  use the fixed Keychain service `firebase_auth_secure_storage`. macOS uses the data-protection keychain, which needs
  the `keychain-access-groups` entitlement; Android uses the plugin's defaults.
- The constructor does no I/O; the namespace and the store are first used at the first read or write.
- Every exception of the plugin becomes a `SecureAuthStorageException` that names the platform, the operation and a
  remedy (Linux without a Secret Service or with a locked keyring, a missing macOS entitlement, a locked iOS device,
  an Android Keystore failure, a missing plugin). There is no fallback to a file. `isUnavailable` says whether the
  store cannot be used at all in this run (no plugin, no Secret Service, a locked Linux keyring, a missing keychain
  entitlement, no keychain, DPAPI refusing `CryptProtectData` or `CryptUnprotectData` with `E_ACCESSDENIED` on Windows without an interactive logon)
  rather than failing for one value. The Windows remedy says that DPAPI needs an interactive logon (an SSH session or
  a service has none) for that case, and names `flutter_secure_storage.dat` for the others.
- `migrateFrom`: a key missing in the secure store is moved from the given storage (read, write, read back and
  compare, then delete there); a sign-out deletes it there too. A failed read or delete of the old storage goes to
  `onMigrationIssue`; a failed secure write is rethrown and a read-back mismatch throws
  `SecureAuthStorageMigrationException`, both leaving the old storage unchanged.
- `example/` is a macOS app with the `keychain-access-groups` entitlement, whose integration tests run
  `SecureAuthStorage` against the real data-protection keychain: a write with the defaults, a round trip, separate
  namespaces, both cases of a move from a `FileAuthStorage`, and no entry left behind. The workflow
  `secure_storage_signed_macos.yml` runs them in a signed build on main (on a push and by hand), with a Developer ID
  certificate and profile from fastlane match (readonly, Workload Identity Federation, no secrets) and the owner's
  approval; all six tests passed on its first run. The key is fetched only after the dependencies are resolved from the
  committed lock files.

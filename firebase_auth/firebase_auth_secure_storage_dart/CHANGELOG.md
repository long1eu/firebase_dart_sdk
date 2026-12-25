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

- No change in the API. Requires firebase_auth_providers_dart ^0.8.0, which has security fixes for
  the storage of the session on the web.

## 0.1.7

- No change in the API. Requires firebase_auth_providers_dart ^0.7.0.

## 0.1.6

- No change in the API. The documentation, README and example name `FirebaseAuth`, the new name of
  `FirebaseUserAuth` in `firebase_auth_providers_dart` 0.6.0.
- Requires firebase_auth_providers_dart ^0.6.0.

## 0.1.5

- Requires firebase_auth_providers_dart ^0.5.0.

## 0.1.4

- README: the status line no longer names a version; the CHANGELOG lists what each version changed.

## 0.1.3

- `SecureAuthStorageMigrationIssue.toString()` and `SecureAuthStorageMigrationException.toString()` no longer
  include the session key, which contains the API key of the app, so the line `SecureAuthStorage` prints for a failed
  migration step does not show it. The `key` field of both is unchanged.

## 0.1.2

**Security note for users of 0.1.0 and 0.1.1.** On Linux, a sign-out while the keyring was locked reported success
and left the session in the store; it was back once the keyring was unlocked. And the README and example of those
versions used a plain file for any run in which the store could not be used, so a sign-out in such a run never
reached the store, and a session in the store came back at the next run that could read it, even over a user who had
signed in since. If your program used them: start it once with the keyring unlocked, look who is signed in, sign out,
and start it again to see that nobody is. When in doubt, revoke the user's refresh tokens on the server.

- **Fixed, Linux: a sign-out on a locked keyring throws instead of reporting success.** libsecret skips a locked item
  and reports no error. The store (now in `secure_flow_store`) checks after every delete, without a prompt, that no
  item is left and that nothing locked can hide one (the default collection, any locked collection that lists no
  items, a search of every collection, locked ones included); otherwise `signOut()` throws a
  `SecureAuthStorageException` for `delete`, and the session must be taken to be there still.
  Tested on a real Secret Service (gnome-keyring in CI) with the default collection locked; an item in another
  locked collection while the default one is unlocked is covered by unit tests only.
- **Fixed, Linux: a read that finds no session while it may be in a locked collection throws** (`isUnavailable`
  true, as for a locked collection before) instead of returning null, which looked like a sign-out and let
  `migrateFrom` move an older session over it. This covers a locked default collection, a locked item in any
  collection, and a locked collection that lists no items (KeePassXC). A read whose check cannot be made throws too,
  except in a Flatpak or a snap, where it stays null.
- **The fallback recipe is gone.** The README, the example and the library doc no longer show
  `await secure.isAvailable() ? secure : file`. They use the store alone and stop when `isAvailable()` is false; a
  program that keeps its sessions in a file does so for every run.
- `isAvailable()` is decided by the write and the read of the probe, no longer by its delete: when only the delete
  fails (on Linux in a Flatpak or a snap, where a delete cannot be checked), it returns true, so a working store is
  not swapped for a file.
- A failed `delete` is never `isUnavailable`, and its `remedy` never suggests another storage: it says the session
  may still be stored, how to retry, and to revoke the refresh tokens when in doubt. A failed delete still deletes the
  key from `migrateFrom`, so the old copy cannot be moved back.
- **Limits of this version** (a later one records who is signed in, which these need):
  - A sign-out in a run that could not read the store does not reach it.
  - In a Flatpak or a snap, or with `SECRET_BACKEND` set, every sign-out throws: sign-out is not supported there.
  - With `firebase_auth_providers_dart` 0.4.2 and 0.4.3, a second `signOut()` on the same instance after a failed
    one completes without trying again; a new start restores the session, and a sign-out there tries again.
  - An item in a KeePassXC database that is not open, or in a group not exposed to the Secret Service, is not seen.
    An empty locked collection makes sign-outs, and reads without a session, fail until it is unlocked.
  - A session written before the upgrade by a sign-out that silently failed is still there, and opens once more.

  Sign out, then revoke the user's refresh tokens on the server when in doubt.
- The secret store moved to the new package `secure_flow_store`, which has no Firebase dependency: `SecretStore` and
  `SecretStoreError` are re-exported from there (the same types, so code written for 0.1.1 is unchanged; the stored
  items and their names are unchanged), and `isAvailable()` and `isUnavailable` use its probe and failure split. The
  integration tests of the store moved with it; this package keeps one of `SecureAuthStorage` on the real store and
  the one without a session bus. `ffi` is no longer a direct dependency.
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

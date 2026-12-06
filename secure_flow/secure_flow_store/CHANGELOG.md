## 0.1.2

- README: the status line no longer names a version; the CHANGELOG lists what each version changed.

## 0.1.1

- README: the package is on pub.dev. No code change.

## 0.1.0

- First version: the secret store of the operating system in pure Dart, lifted out of
  `firebase_auth_secure_storage_dart` 0.1.1, so that packages outside Firebase can use it. `SecretStore.platform`
  keeps secrets as generic-password items of the macOS login keychain (Security.framework), in the Secret Service
  through libsecret (loaded with `dlopen`) on Linux, and as one file per account encrypted with DPAPI for the current
  user in `%LOCALAPPDATA%` on Windows. `SecretStoreError` carries the native function, status and message, never a
  stored value. The service, schema and file names are those of 0.1.1, so its items are still read.
- **Fixed against the store of 0.1.1, Linux:** a delete on a locked keyring reported success and left the item, which
  came back once the keyring was unlocked; and a read that found nothing while the item was in a locked collection
  returned null, which looked like "no secret". libsecret reports no error in either case. The store now checks,
  without a prompt, after every delete and after every read that finds nothing: the default collection, every locked
  collection that lists no items (KeePassXC hides them), and a search of every collection, locked ones included. A
  delete completes only when nothing is found and nothing can hide the item; otherwise it throws a `SecretStoreError`
  whose new `outcome` (`SecretStoreOutcome`) says `stillThere`, `lockedItem`, `mayBeLocked` or `unverified`. A read
  that found nothing throws for a locked collection or item (`secret-error` 2, `locked`), and for a check that fails
  (`unverified`). See "Deletes and empty reads on Linux" in the README for how `unverified` is decided.
  Tested on a real Secret Service (gnome-keyring in CI) with the default collection locked; an item in another
  locked collection while the default one is unlocked is covered by unit tests only.
- **Limits.** Where libsecret may keep the secrets in a file instead of the Secret Service (in a Flatpak or a snap, or
  with `SECRET_BACKEND` set) a delete cannot be checked: every delete throws `unverified`. Reads and writes work
  there as before, and a read that finds nothing stays null. An item in a KeePassXC database that is not open, or in
  a group not exposed to the Secret Service, is not seen by any call. An empty locked collection makes deletes and
  empty reads fail until it is unlocked. A completed delete means the item can no longer be found: KeePassXC keeps it
  in its recycle bin by default.
- `probeSecretStore` returns the new `deletesUnverified` when the write and the read back work but the delete of the
  probe entry fails: the store can be used, and its deletes fail. Before, a failed delete decided the result (a store
  in a Flatpak would have read as `unreachable`, and a caller might have kept its secrets in a plain file instead).
  A delete failure classified by an `outcome` is never `unavailable`.
- `classifySecretStoreFailure` sorts a failure into `unavailable` (the store cannot be reached in this run: no
  library, no keychain, no session bus, DPAPI refusing to encrypt), `locked` (a locked Linux collection, a locked
  macOS keychain that cannot prompt, a file DPAPI refuses to decrypt), `unreachable` (Linux: the Secret Service did
  not answer as asked) and `other`. Only `unavailable` lets a caller keep data elsewhere; `SecretStoreCodes` names the
  codes.
- `probeSecretStore` writes, reads back and deletes a probe entry of its own (`<prefix>-<pid>-<random>`, the prefix
  must not be empty) and returns `available`, `deletesUnverified`, `unavailable`, `locked` or `unreachable`; any
  other failure, or a value
  that reads back different, throws a `SecretStoreProbeException`. The entry is deleted whatever happens once the
  write has started, except after a write that failed as unavailable.
- Tested: unit tests with fakes; integration tests in CI against the real store on Linux (libsecret, gnome-keyring,
  with a locked collection and no session bus) and Windows (DPAPI), both required, and on macOS (the login keychain,
  and a locked throwaway keychain) in a job that is allowed to fail.

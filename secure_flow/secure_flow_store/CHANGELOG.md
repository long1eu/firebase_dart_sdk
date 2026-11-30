## 0.1.0 (unreleased)

- First version: the secret store of the operating system in pure Dart, lifted out of
  `firebase_auth_secure_storage_dart` 0.1.1, so that packages outside Firebase can use it. `SecretStore.platform`
  keeps secrets as generic-password items of the macOS login keychain (Security.framework), in the Secret Service
  through libsecret (loaded with `dlopen`) on Linux, and as one file per account encrypted with DPAPI for the current
  user in `%LOCALAPPDATA%` on Windows. `SecretStoreError` carries the native function, status and message, never a
  stored value. The service, schema and file names are those of 0.1.1, so its items are still read.
- One change of behaviour against 0.1.1: on Linux, a read that finds nothing while the default collection is locked
  (no prompter, a dismissed prompt, a locked keyring loaded from disk) fails with `secret-error` 2 instead of returning
  null, since libsecret gives no error there.
- **Security, Linux: a delete no longer reports success when it deleted nothing.** libsecret skips the items of a
  locked keyring without an error, so in 0.1.0 and 0.1.1 of `firebase_auth_secure_storage_dart` a secret deleted then
  was back after an unlock. `delete` now checks after every call, without a prompt, that no such item is left in any
  collection and that the default collection is unlocked. It fails with `secret-error` 2 when one is locked, and with
  `g-io-error-quark` 15 (`unreachable`) when the check fails, cannot be asked, or finds the item. In a Flatpak or snap
  without access to `org.freedesktop.secrets` the check cannot be asked, so every delete fails there.
- `classifySecretStoreFailure` sorts a failure into `unavailable` (the store cannot be reached in this run: no
  library, no keychain, no session bus, DPAPI refusing to encrypt), `locked` (a locked Linux collection, a locked
  macOS keychain that cannot prompt, a file DPAPI refuses to decrypt), `unreachable` (Linux: the Secret Service did
  not answer as asked) and `other`. Only `unavailable` lets a caller keep data elsewhere; `SecretStoreCodes` names the
  codes.
- `probeSecretStore` writes, reads back and deletes a probe entry of its own (`<prefix>-<pid>-<random>`, the prefix
  must not be empty) and returns `available`, `unavailable`, `locked` or `unreachable`; any other failure, or a value
  that reads back different, throws a `SecretStoreProbeException`. The entry is deleted whatever happens once the
  write has started, except after a write that failed as unavailable.
- Tested: unit tests with fakes; integration tests in CI against the real store on Linux (libsecret, gnome-keyring,
  with a locked collection and no session bus) and Windows (DPAPI), both required, and on macOS (the login keychain,
  and a locked throwaway keychain) in a job that is allowed to fail.

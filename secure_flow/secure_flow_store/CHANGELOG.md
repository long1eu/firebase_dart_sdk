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
- Linux, after a read that finds nothing: a no-prompt search of every collection makes the read fail as locked when a
  matching item is locked anywhere (a keyring loaded locked from disk is found this way too, seen with gnome-keyring),
  an item unlocked meanwhile is read again, and a locked default collection fails it too. A failure of these
  questions fails the read (unreachable) instead of answering null. Their functions are looked up one by one; a
  libsecret without them answers as 0.1.1 did.
- Linux: a call that cannot reach a Secret Service on a bus where nothing owns `org.freedesktop.secrets` and none can
  be started fails with `SecretService.absent`, which is unavailable, instead of unreachable for ever.
- Windows: `CryptProtectData` refusing access while `.dpapi` files are in the directory (an OpenSSH key logon, an S4U
  task) fails with `CryptProtectData.existing`, which is locked: those sessions must not look absent.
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
  with locked collections, no session bus and a bus without a Secret Service) and Windows (DPAPI), both required, and
  on macOS: a locked throwaway keychain in a required job, the login keychain in a job that is allowed to fail.

## 0.1.0 (unreleased)

- First version: the secret store of the operating system in pure Dart, lifted out of
  `firebase_auth_secure_storage_dart` 0.1.1 without a change of behaviour, so that packages outside Firebase can use
  it. `SecretStore.platform` keeps secrets as generic-password items of the macOS login keychain
  (Security.framework), in the Secret Service through libsecret (loaded with `dlopen`) on Linux, and as one file per
  account encrypted with DPAPI for the current user in `%LOCALAPPDATA%` on Windows. `SecretStoreError` carries the
  native function, status and message, never a stored value.
- `classifySecretStoreFailure` tells a store that cannot be used in this run (`SecretStoreFailure.unavailable`) from
  one that is there but locked (`locked`: a locked Linux collection, a locked macOS keychain that cannot prompt) and
  from a failure of one value or call (`other`).
- `probeSecretStore` writes, reads back and deletes a probe entry of its own (`<prefix>-<pid>-<random>`) and returns
  `available`, `unavailable` or `locked`; any other failure, or a value that reads back different, throws a
  `SecretStoreProbeException`.
- Tested: unit tests with fakes; the integration tests run in CI against the real store on Linux (libsecret,
  gnome-keyring), Windows (DPAPI) and macOS (login keychain).

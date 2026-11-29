# secure_flow_store

The secret store of the operating system in pure Dart, for command line tools, servers and desktop programs, without
Flutter: generic passwords of the login keychain on macOS, the Secret Service (libsecret) on Linux and files encrypted
with DPAPI on Windows, all called through `dart:ffi`. It depends on no Firebase package.

It is the store of [`firebase_auth_secure_storage_dart`](../../firebase_auth/firebase_auth_secure_storage_dart), lifted
out of it unchanged so that other packages of the `secure_flow` family can keep tokens in it. A Flutter app that needs
Android, iOS or the data-protection keychain of signed macOS apps uses a plugin such as `flutter_secure_storage`
instead.

> **Status: 0.1.0, not published yet.** Unit-tested with fakes on any system. The integration tests run against the
> real store of each system in CI, on GitHub-hosted runners: libsecret with gnome-keyring on Ubuntu, DPAPI on Windows
> and the login keychain on macOS. See [Integration tests](#integration-tests).

## Use

```yaml
dependencies:
  secure_flow_store: ^0.1.0
```

```dart
import 'package:secure_flow_store/secure_flow_store.dart';

Future<String?> loadToken() async {
  final SecretStore store = SecretStore.platform(service: 'com.example.tool');
  final SecretStoreProbe probe = await probeSecretStore(
    store,
    accountPrefix: 'com.example.tool/.probe',
  );
  switch (probe.availability) {
    case SecretStoreAvailability.available:
      return store.read('refresh-token');
    case SecretStoreAvailability.unavailable:
      return null; // no store in this run: keep the token in memory, or ask again
    case SecretStoreAvailability.locked:
      throw StateError('The secret store is locked: ${probe.error}');
  }
}
```

`SecretStore` has three calls: `read(account)` (null when there is none), `write(account, secret)` (replaces the one
it had) and `delete(account)` (nothing happens when there is none). Secrets are UTF-8 strings. Creating the store does
no I/O: the native library is loaded at the first call. The calls are synchronous inside the library and block the
isolate while the store answers. Implement `SecretStore` to use another store, or a fake in tests.

Pass a `service` of the program's own. The default, `firebase_auth_secure_storage`, is the service of the Firebase
packages this store comes from, kept so that they find their stored items.

## Where the secrets are kept

| System | Store | Item |
| --- | --- | --- |
| macOS | the login keychain (the legacy, file-based keychain), through Security.framework | a generic password with the service `<service>` and the account `<account>` |
| Linux | the default collection of the Secret Service (GNOME Keyring, KDE Wallet, KeePassXC), through `libsecret-1.so.0` | an item of the schema `<service>` with the attributes `service` = `<service>` and `account` = `<account>` |
| Windows | files encrypted with DPAPI for the current user, in `%LOCALAPPDATA%\<service>` | one file per account, named after a SHA-256 prefix of the account, `.dpapi`; the account is the DPAPI entropy |
| elsewhere | none | every call fails with a `SecretStoreError` of `SecretStore.platform`, which is `unavailable` |

**macOS.** A command line program has no entitlements, so it cannot use the data-protection keychain; the items go to
the login keychain, selected explicitly (`kSecUseDataProtectionKeychain = false`). An item there trusts the program
that created it: another program, or the same one rebuilt with another signature, makes macOS ask the user. Over SSH
or in a daemon there is no window server to ask, and a locked login keychain cannot be unlocked by a prompt
(`errSecInteractionNotAllowed`; run `security unlock-keychain` first).

**Windows.** A Credential Manager secret holds at most 2,560 bytes, so each secret is a file encrypted with DPAPI,
replaced atomically (written next to it, then renamed). DPAPI protects the files from other users and from a copy of
the disk, not from other programs of the same user, and it needs an interactive logon: in an SSH session or a Windows
service it refuses with `ERROR_ACCESS_DENIED`.

**Linux.** libsecret is loaded with `dlopen` at the first call, so the package builds and runs without it; the store
is unavailable then. It also needs a D-Bus session bus with a Secret Service on it and an unlocked collection. SSH
sessions, CI and containers usually have none.

## Failures

Every failure of a call is a `SecretStoreError` with the native `function`, the `status` (an `OSStatus`, the code of
a `GError`, a Win32 error), the `domain` of the `GError` on Linux, and the message of the system. No stored value is
ever put in an exception. `classifySecretStoreFailure(error)` says what the failure means for the store:

| Result | System | Cause |
| --- | --- | --- |
| `unavailable` | any | the native library could not be loaded (`dlopen`); a system other than macOS, Linux or Windows |
| | macOS | `errSecNotAvailable` (-25291), `errSecNoDefaultKeychain` (-25307) |
| | Linux | a `GError` of `g-dbus-error-quark` or `g-io-error-quark` (no session bus, no Secret Service) |
| | Windows | `CryptProtectData` or `CryptUnprotectData` with `ERROR_ACCESS_DENIED` (5): no interactive logon; `LOCALAPPDATA` not set |
| `locked` | macOS | `errSecInteractionNotAllowed` (-25308): a locked keychain that cannot prompt |
| | Linux | `secret-error` 2: a locked collection |
| `other` | any | everything else, which may concern one stored value: a value that does not decrypt or is not UTF-8, a file that cannot be read, a denied or cancelled prompt on macOS |

Only `unavailable` means that nothing can be stored in this run. A `locked` store may hold secrets that cannot be read
now, and an `other` failure may concern a value that is there: reading either as "no secret" would make a stored
session look signed out.

## The probe

`probeSecretStore(store, accountPrefix: ...)` writes a probe value under `<accountPrefix>-<pid>-<random>`, reads it
back and deletes it, so that processes of one program that probe at the same time do not collide. It returns a
`SecretStoreProbe` that is `available`, `unavailable` or `locked` (with the failed step and its exception), and throws
a `SecretStoreProbeException` for any other failure or for a value that reads back different: the store is there but
misbehaves, and a fallback would hide that. The probe entry is deleted in every case where it may have been written.

## Integration tests

They use the real store of the system, with a random service name per test (`secure_flow_store_test_<random>`), and
delete what they wrote even when a test fails. They are skipped unless `SECURE_FLOW_STORE_INTEGRATION=1`, and each
runs only on its own system. From this directory:

macOS, in a desktop session (not over SSH):

```sh
SECURE_FLOW_STORE_INTEGRATION=1 dart test test/integration/macos_keychain_test.dart
```

Linux (Debian or Ubuntu with `libsecret-1-0`, `gnome-keyring` and `dbus`; `libsecret-tools` adds a check of the item's
attributes), headless:

```sh
SECURE_FLOW_STORE_INTEGRATION=1 dbus-run-session -- sh -c 'printf "test\n" | gnome-keyring-daemon --unlock --components=secrets >/dev/null && dart test test/integration/linux_libsecret_test.dart'
```

Windows, in the user's desktop session (DPAPI refuses access over SSH), in PowerShell:

```powershell
$env:SECURE_FLOW_STORE_INTEGRATION = '1'; dart test test/integration/windows_dpapi_test.dart
```

The unit tests (`dart test test/unit`) run anywhere and touch no store.

# secure_flow_store

The secret store of the operating system in pure Dart, for command line tools, servers and desktop programs, without
Flutter: generic passwords of the login keychain on macOS, the Secret Service (libsecret) on Linux and files encrypted
with DPAPI on Windows, all called through `dart:ffi`. It depends on no Firebase package.

It is the store of [`firebase_auth_secure_storage_dart`](../../firebase_auth/firebase_auth_secure_storage_dart), lifted
out of it unchanged so that other packages of the `secure_flow` family can keep tokens in it. A Flutter app that needs
Android, iOS or the data-protection keychain of signed macOS apps uses a plugin such as `flutter_secure_storage`
instead.

> **Status: 0.1.0, not published yet.** Unit-tested with fakes on any system. The integration tests run against the
> real store of each system in CI, on GitHub-hosted runners: libsecret with gnome-keyring on Ubuntu (a locked
> collection included) and DPAPI on Windows, both required; on macOS a locked throwaway keychain in a required job and
> the login keychain in a job that is allowed to fail. See [Integration tests](#integration-tests).

## Use

```yaml
dependencies:
  secure_flow_store: ^0.1.0
```

```dart
import 'package:secure_flow_store/secure_flow_store.dart';

/// The refresh token, null when there is none, or an error when the store
/// may hold one that cannot be read now.
Future<String?> loadToken() async {
  final SecretStore store = SecretStore.platform(service: 'com.example.tool');
  final SecretStoreProbe probe = await probeSecretStore(
    store,
    accountPrefix: 'com.example.tool/.probe',
  );
  switch (probe.availability) {
    case SecretStoreAvailability.available:
      return store.read('refresh-token'); // null: there is no token
    case SecretStoreAvailability.unavailable:
      // No store in this run. It may still hold a token from another run or
      // session: keep a new one in memory, and delete or replace nothing.
      return null;
    case SecretStoreAvailability.locked:
    case SecretStoreAvailability.unreachable:
      // The store may hold a token that cannot be read now: fail, delete
      // nothing, and try again later.
      throw StateError('The secret store cannot be read now: ${probe.error}');
  }
}
```

**Branch on the probe.** Read a missing secret as "no secret" only after a probe of this run said `available`, and
keep data elsewhere (in memory) only when it said `unavailable`. `locked` and `unreachable` mean the store may hold a
secret that cannot be read now. Do not branch on `isUnavailable` of `firebase_auth_secure_storage_dart`: for its own
compatibility it also counts a locked Linux collection, an unreachable Secret Service and a file DPAPI refuses to
decrypt as unavailable. A `switch` over `SecretStoreAvailability` or `SecretStoreFailure` should list every value, so
that a value added later fails to compile instead of falling into a default.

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
ever put in an exception. `classifySecretStoreFailure(error)` says what the failure means for the store (`SecretStoreCodes` names the codes):

| Result | System | Cause |
| --- | --- | --- |
| `unavailable` | any | the native library could not be loaded (`dlopen`); a system other than macOS, Linux or Windows |
| | macOS | `errSecNotAvailable` (-25291), `errSecNoDefaultKeychain` (-25307; the login keychain may still be readable) |
| | Linux | no session bus: `g-io-error-quark` 1 (the socket does not exist) or 39 (refused), or 0 with "Cannot autolaunch" (no address and no display; a translated message is `unreachable`) |
| | Linux | `SecretService.absent`: a call failed, nothing owns `org.freedesktop.secrets` on the bus and no service can be started for it (`NameHasOwner`, `ListActivatableNames`): a minimal desktop, KeePassXC with its integration off or not started yet, a snap or Flatpak without access to the name |
| | Windows | `CryptProtectData` with `ERROR_ACCESS_DENIED` (5) and no `.dpapi` file in the directory: no interactive logon; `LOCALAPPDATA` not set (the files may sit at their usual path) |
| `locked` | macOS | `errSecInteractionNotAllowed` (-25308): macOS would have to ask (to unlock the keychain, or to confirm access to an item) and cannot |
| | Linux | `secret-error` 2: a locked collection, for a write, and for a read that finds nothing while a matching item is locked in any collection, or the default collection is locked |
| | Windows | `CryptUnprotectData` with `ERROR_ACCESS_DENIED` (5): a file written in the user's desktop session, read from a service or a scheduled task; `CryptProtectData.existing` (5): a write refused there while `.dpapi` files exist (an OpenSSH key logon, an S4U task) |
| `unreachable` | Linux | any other `g-io-error-quark` (a timeout, a cancelled call, a closed connection) or `g-dbus-error-quark` error (no reply, access denied, gnome-keyring without a login collection) while a Secret Service owns the name or can be started; a failure of the questions a read that found nothing asks |
| `other` | any | everything else, which may concern one stored value: a value that does not decrypt or is not UTF-8, a file that cannot be read, a denied or cancelled prompt on macOS (`errSecAuthFailed` -25293, also a locked keychain without UI on macOS 26; `errSecUserCanceled` -128) |

Only `unavailable` means that nothing stored can be read in this run, and even then the store may hold secrets from
another run or session. `locked` and `unreachable` stores may hold secrets that cannot be read now, and an `other`
failure may concern a value that is there: reading any of them as "no secret" would make a stored session look signed
out.

On the macOS 26 runner of CI, a locked keychain read by a process without user interaction answers
`errSecAuthFailed` (-25293, `other`) rather than `errSecInteractionNotAllowed`: the read and the write fail and the
probe throws, so the item is kept and nothing falls back, but the result is not `locked`.

Two cases read as "no secret" without an error, which only a probe catches:

- **macOS outside the user's session.** Under `sudo` or in a LaunchDaemon the login keychain is not searched, so a
  stored item reads as absent (`errSecItemNotFound`, -25300); the probe's write goes to another keychain or fails.
- **Linux with a libsecret that lacks the functions of the questions** (`secret_service_search_sync`,
  `secret_item_get_locked`, `secret_collection_for_alias_sync`, `secret_collection_get_locked`; each is looked up on
  its own, and a question whose functions are missing is skipped): a locked collection reads as null there.

The questions a Linux read that found nothing asks go to the Secret Service on the session bus. In a Flatpak whose
libsecret keeps secrets in its own file backend, they still ask the host's service: with access to it and a locked
host keyring, an absent item reads as `locked` until the keyring is unlocked. That fails closed.

The Linux codes are GLib's; a process of the same user that owns `org.freedesktop.secrets` could send any of them as a
remote error. That is outside what this classification defends against.

## The probe

`probeSecretStore(store, accountPrefix: ...)` writes a probe value under `<accountPrefix>-<pid>-<random>`, reads it
back and deletes it, so that processes of one program that probe at the same time do not collide. The prefix must not
be empty, and no real account may start with it: a write replaces an item of the same name. It returns a
`SecretStoreProbe` that is `available`, `unavailable`, `locked` or `unreachable` (with the failed step and its
exception), and throws a `SecretStoreProbeException` for any other failure or for a value that reads back different:
the store is there but misbehaves, and a fallback would hide that.

A write that timed out (`unreachable`) is followed by the clean-up delete, which can wait for a D-Bus timeout too
(about 25 seconds each). Once the write has started, the probe entry is deleted at the end whatever happens (a write that failed or timed out
may still have reached the store, a failed read, an `Error`, a failed final delete, which is tried once more), except
after a write that failed as `unavailable`. A crash of the process can still leave one behind.

The calls are synchronous: on a locked store the probe may raise an unlock prompt and wait for it. A Flutter app
probes off the UI isolate (`Isolate.run`) and when the secret is first needed, not at start-up.

## Integration tests

They use the real store of the system, with a random service name per test (`secure_flow_store_test_<random>`), and
delete what they wrote even when a test fails. They are skipped unless `SECURE_FLOW_STORE_INTEGRATION=1`, and each
runs only on its own system. From this directory:

macOS, in a desktop session (not over SSH):

```sh
SECURE_FLOW_STORE_INTEGRATION=1 dart test test/integration/macos_keychain_test.dart
```

The locked-keychain test makes a throwaway keychain the default and only keychain of the user for its run (and puts
them back), so it is meant for a CI runner and needs a variable of its own:

```sh
SECURE_FLOW_STORE_LOCKED_KEYCHAIN=1 dart test test/integration/macos_locked_keychain_test.dart
```

Linux (Debian or Ubuntu with `libsecret-1-0`, `gnome-keyring`, `dbus` and `libglib2.0-bin` for `gdbus`;
`libsecret-tools` adds a check of the item's attributes), headless. The locked-collection test starts session buses
and keyrings of its own in a temporary `HOME`:

```sh
SECURE_FLOW_STORE_INTEGRATION=1 dbus-run-session -- sh -c 'printf "test\n" | gnome-keyring-daemon --unlock --components=secrets >/dev/null && dart test test/integration/linux_libsecret_test.dart test/integration/linux_locked_test.dart'
```

Windows, in the user's desktop session (DPAPI refuses access over SSH), in PowerShell:

```powershell
$env:SECURE_FLOW_STORE_INTEGRATION = '1'; dart test test/integration/windows_dpapi_test.dart
```

The unit tests (`dart test test/unit`) run anywhere and touch no store.

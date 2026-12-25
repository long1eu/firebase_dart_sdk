# firebase_auth_secure_storage_dart

Keeps the Firebase Auth session of [`firebase_auth_providers_dart`](https://pub.dev/packages/firebase_auth_providers_dart)
in the secure store of the system, for command line tools and servers, without Flutter: the login keychain on macOS,
the Secret Service (libsecret) on Linux and files encrypted with DPAPI on Windows, all called through `dart:ffi`.
`SecureAuthStorage` is an `AuthStorage`, so `FirebaseAuth` takes it as its `storage`. It is not affiliated with or
endorsed by Google or Firebase.

The store itself (`SecretStore`, `SecretStoreError` and the calls into the system) lives in
[`secure_flow_store`](../../secure_flow/secure_flow_store), a package without Firebase; this package re-exports those
two types, so code written for 0.1.1 is unchanged.

A Flutter app uses [`firebase_auth_secure_storage_flutter`](../firebase_auth_secure_storage_flutter) instead (it also
covers Android, iOS and the data-protection keychain of signed macOS apps). Both use the same key scheme and the same
`migrateFrom` rules.

> **Status:** Unit-tested with fakes of the store on any system. The integration tests run
> against the real store of each system and run in CI on every change to the package, on GitHub-hosted runners:
> libsecret with gnome-keyring on Ubuntu, DPAPI on Windows and the login keychain on macOS. KDE Wallet and
> KeePassXC, the other Secret Service providers, have not been tried. See
> [Integration tests](#integration-tests) for the commands.

> **Security note for 0.1.0 and 0.1.1.** On Linux a sign-out on a locked keyring reported success and left the
> session in the store, where it was back after the keyring was unlocked; and the README and example of those versions
> fell back to a plain file for any run where the store could not be used, so a sign-out in such a run never reached
> the store. 0.1.2 fixes the store and removes that fallback; see [Sign-out](#sign-out-and-its-limits) for what
> remains. If your program used them: start it once with the keyring unlocked, look who is signed in, sign out, and
> start it again to see that nobody is. When in doubt, revoke the user's refresh tokens on the server.

## How a command line tool uses it

```yaml
dependencies:
  firebase_auth_providers_dart: ^0.8.1
  firebase_auth_secure_storage_dart: ^0.1.2
```

Use the secure store, and stop when the system has none in this run:

```dart
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';
import 'package:firebase_auth_secure_storage_dart/firebase_auth_secure_storage_dart.dart';

Future<FirebaseAuth> openAuth(String apiKey) async {
  final SecureAuthStorage secure = SecureAuthStorage(namespace: 'com.example.my_tool');
  if (!await secure.isAvailable()) {
    // No secure store in this run (an SSH session on Linux without a Secret Service, a Windows service, a
    // container). Do not use a file instead: the store may hold a session of another run, which a sign-out here
    // would not reach.
    throw StateError('No secure store in this run: run the tool in your desktop session.');
  }
  final FirebaseAuth auth = FirebaseAuth(apiKey: apiKey, storage: secure);
  await auth.restore();
  return auth;
}
```

`isAvailable()` writes, reads back and deletes a probe entry of its own (`<namespace>/.probe-<pid>-<random>`, so
processes of one program that start together do not collide). It returns false only when the store as a whole cannot
be used in this run (`SecureAuthStorageException.isUnavailable` for the write or the read), and throws for anything
else, so a session that is stored but cannot be read now (a locked macOS keychain over SSH, a value that does not
decrypt) is never mistaken for no session. When only the delete of the probe fails (on Linux in a Flatpak or a snap,
where a delete cannot be checked), it returns true: the store works, and its sign-outs throw.

**Do not fall back to a file per run.** Earlier versions showed `await secure.isAvailable() ? secure : file`. A run
that took the file signed in and out there and never reached the store, so a session in the store came back at the
next run that could read it. A program that cannot rely on a secure store keeps its sessions in a file for every run
instead, chosen once by the program and not by the probe:

```dart
final FirebaseAuth auth = FirebaseAuth(
  apiKey: apiKey,
  storage: FileAuthStorage('$home/.config/my_tool/session.json'), // owner-only, plain text
);
```

`migrateFrom` moves the session of such a file into the secure store once a program switches to it for good (see
[Migration](#migration)).

The Flutter shim `firebase_auth_dart_platform` has its own default storage and fallback; this package does not change
them.

## Sign-out and its limits

A sign-out writes null, which deletes the session from the store. If that delete fails, `signOut()` throws a
`SecureAuthStorageException` for `delete`: the session is still in the store, and the next start restores it.
`isUnavailable` is false for it, and its `remedy` never suggests another storage. On Linux a delete is checked after
libsecret reports it done (see "Deletes and empty reads on Linux" in the README of `secure_flow_store`), so a locked
keyring, a locked item, or a check that cannot be made fails the sign-out instead of reporting success.

What this version does not solve (a later version adds a record of who is signed in for that):

- A sign-out in a run that could not read the store does not reach it.
- In a Flatpak or a snap, or with `SECRET_BACKEND` set, every sign-out throws: libsecret may keep the session in a
  file there, where a delete cannot be checked. Sessions are stored and read; sign-out is not supported there.
- With `firebase_auth_providers_dart` 0.4.2 and 0.4.3, a second `signOut()` on the same instance after a failed one
  completes without trying again. Start the program again (it restores the session) and sign out there.
- An item in a KeePassXC database that is not open, or in a group not exposed to the Secret Service, is not seen.
- A completed delete means the session can no longer be found: KeePassXC keeps deleted entries in its recycle bin by
  default.

Sign out, then revoke the user's refresh tokens on the server when in doubt: only that ends a copy left anywhere.

### Arguments

| Argument | Default | What it does |
| --- | --- | --- |
| `namespace` | `SecureAuthStorage.defaultNamespace()` (see [Keys](#keys)) | Prefix of every key. Must not be empty. |
| `store` | `SecretStore.platform()` | The secret store; implement `SecretStore` to use another one or a fake. |
| `migrateFrom` | none | The storage that held the sessions before; see [Migration](#migration). |
| `onMigrationIssue` | writes to standard error | Receives the migration steps that failed without failing the operation. |

The constructor does no I/O: the native library is loaded and the store first used at the first `read`, `write` or
`isAvailable`. The calls are synchronous inside the library and block the isolate while the store answers, which is
fine for a command line tool; a server that cannot afford that runs them in another isolate. No stored value is
printed, logged or put in an exception.

## Keys

Each session is stored under `<namespace>/<key>`, where `<key>` is the key `FirebaseAuth` passes
(`firebase_auth_providers_dart:<apiKey>` by default). The default namespace is the one the Flutter package uses on
desktop: `firebase_auth_secure_storage:<app>`, where `<app>` is the first 16 hex digits of the SHA-256 of the absolute
path of the running executable (`Platform.resolvedExecutable`).

**Pass a fixed `namespace` for a program run with `dart run` or `dart <file>.dart`:** its executable is the Dart VM,
so every such program of the user would share the default namespace and see each other's sessions. A compiled
program (`dart compile exe`) gets its own, which changes when the program is moved or renamed (the users then sign in
again). Changing the namespace later loses the stored sessions.

## Where the sessions are kept

| System | Store | Item |
| --- | --- | --- |
| macOS | the login keychain (the legacy, file-based keychain), through Security.framework | a generic password with the service `firebase_auth_secure_storage` and the account `<namespace>/<key>` |
| Linux | the default collection of the Secret Service (GNOME Keyring, KDE Wallet, KeePassXC), through `libsecret-1.so.0` | an item of the schema `firebase_auth_secure_storage` with the attributes `service` = `firebase_auth_secure_storage` and `account` = `<namespace>/<key>` |
| Windows | files encrypted with DPAPI for the current user, in `%LOCALAPPDATA%\firebase_auth_secure_storage` | one file per key, named after a SHA-256 prefix of `<namespace>/<key>`, `.dpapi`; the key is the DPAPI entropy |

`SecretStore.platform(service: ...)` changes the service (the directory on Windows).

**macOS.** A command line program has no entitlements, so it cannot use the data-protection keychain; the items go to
the login keychain, selected explicitly (`kSecUseDataProtectionKeychain = false`). An item there trusts the program
that created it: another program, or the same one rebuilt with another signature, makes macOS ask the user. Over SSH
or in a daemon there is no window server to ask, and a locked login keychain cannot be unlocked by a prompt
(`errSecInteractionNotAllowed`; run `security unlock-keychain` first).

**Windows: why DPAPI files, not Credential Manager.** A Credential Manager secret (`CredentialBlob`) holds at most
2,560 bytes (`CRED_MAX_CREDENTIAL_BLOB_SIZE`). A session is a JSON object with the refresh token and the user record
(profile, provider data, multi-factor enrollments), which can pass that, and splitting it over several credentials
would make writes non-atomic. DPAPI has no size limit, a file per key is replaced atomically (written next to it,
then renamed), and it is what the Windows implementation of `flutter_secure_storage` uses. DPAPI protects the files
from other users and from a copy of the disk, not from other programs of the same user, and it needs an interactive
logon: in an SSH session or a Windows service it refuses with `ERROR_ACCESS_DENIED`, which `isUnavailable` reports.

**Linux.** libsecret is loaded with `dlopen` at the first call, so the package builds and runs without it; the store
is unavailable then. It also needs a D-Bus session bus with a Secret Service on it and an unlocked collection. SSH
sessions, CI and containers usually have none.

## Errors

Every failure of the store becomes a `SecureAuthStorageException` with the `platform`, the `operation` (`read`,
`write` or `delete`), the `cause` (a `SecretStoreError` with the native `function` and `status`), and a `remedy`.

`isUnavailable` is true when the store as a whole cannot be used in this run. It gives the answers of 0.1.1:
`classifySecretStoreFailure` of `secure_flow_store` says `unavailable`, or `locked` or `unreachable` on Linux, or
`locked` on Windows. A package other than this one branches on that finer split, or on the probe of
`secure_flow_store`, not on `isUnavailable`: a locked or unreachable store may still hold a session.

| System | Cause |
| --- | --- |
| any | the native library could not be loaded (`dlopen`); a system other than macOS, Linux or Windows |
| macOS | `errSecNotAvailable` (-25291), `errSecNoDefaultKeychain` (-25307) |
| Linux | a `GError` of `g-dbus-error-quark` or `g-io-error-quark` (no session bus, no Secret Service); `secret-error` 2, a locked collection |
| Windows | `CryptProtectData` or `CryptUnprotectData` with `ERROR_ACCESS_DENIED` (5): no interactive logon; `LOCALAPPDATA` not set |

It is false for a failure that may concern a stored value: a value that does not decrypt or is not UTF-8, a file that
cannot be read, and on macOS a locked keychain that cannot prompt (`errSecInteractionNotAllowed`, -25308) or a denied
prompt (`errSecAuthFailed`, `errSecUserCanceled`). Falling back to another storage for those would make a stored
session look signed out. It is always false for a failed `delete`.

On Linux a read that finds no session fails too when a collection that may hold it is locked, or when the check for
that cannot be made (the `outcome` of the `SecretStoreError`: see `secure_flow_store`).

## Migration

With `migrateFrom`, a read of a key that the secure store does not have moves it: the value is read from
`migrateFrom`, written to the secure store, read back and compared, and only then deleted from `migrateFrom`
(`FileAuthStorage` deletes the file with its last key). A key the secure store already has is read from there only.
A sign-out (a write of null) deletes the key from `migrateFrom` too, so that a session the move never reached cannot
come back at a later start. Nothing is read from a storage that was not passed.

When `migrateFrom` cannot delete the key at a sign-out (a read-only directory) and still holds a copy, the sign-out
still completes, and an entry in the secure store says that this copy was signed out:
`firebase_auth_secure_storage.signed-out:<SHA-256 of the storage key>`, with the SHA-256 of the copy as its value
(`*`, for any copy, when the copy cannot be read either). It holds no secret, and it has no `/`, so it is never the
key of a session. A copy in `migrateFrom` that the entry names is not moved back: the read returns null and tries the
delete again, and removes the entry when that delete succeeds. Any other copy is a later session (a version of the
program that used `migrateFrom` signed in): it is moved as usual, and the entry is removed. A sign-in never removes
the entry, and it is neither read nor written without `migrateFrom`. A move reads it once, before the session is
written. An entry for any copy holds back whatever `migrateFrom` holds next; the first read that can read the copy
and cannot delete it narrows the entry to that copy.

| Failure | Result |
| --- | --- |
| the secure store fails during the move | the `SecureAuthStorageException` is thrown; `migrateFrom` is unchanged |
| the value read back differs | the copy in the secure store is deleted, `migrateFrom` is unchanged, and a `SecureAuthStorageMigrationException` is thrown |
| `migrateFrom` cannot be read | the read returns null (the user signs in again); `onMigrationIssue` gets `MigrationStep.readOld` |
| `migrateFrom` cannot delete the key | the read returns the value; `onMigrationIssue` gets `MigrationStep.deleteOld` (a copy remains there) |
| `migrateFrom` cannot delete the key at a sign-out | the sign-out completes; `onMigrationIssue` gets `MigrationStep.deleteOld`, and the entry above keeps that copy from being moved back (no entry when `migrateFrom` holds nothing for the key) |
| ... and the entry cannot be written either | the sign-out throws a `SecureAuthStorageException` for `delete`; the copy comes back as the session at the next start |

The operations of one instance run one at a time, in order, so a move cannot overwrite a session written after it
started.

## Integration tests

The tests of the store against the real system are in [`secure_flow_store`](../../secure_flow/secure_flow_store#integration-tests).
This package has one more: `SecureAuthStorage` on the real store (the probe, then a session moved from a file), with
a random service name (`firebase_auth_secure_storage_test_<random>`) whose items it deletes even when it fails. It is
skipped unless `FIREBASE_AUTH_SECURE_STORAGE_INTEGRATION=1`, and needs what the store needs on that system (a desktop
session on macOS and Windows; on Linux libsecret, a session bus and an unlocked keyring). From this directory:

```sh
FIREBASE_AUTH_SECURE_STORAGE_INTEGRATION=1 dart test test/integration/secure_auth_storage_integration_test.dart
```

On Linux, headless:

```sh
FIREBASE_AUTH_SECURE_STORAGE_INTEGRATION=1 dbus-run-session -- sh -c 'printf "test\n" | gnome-keyring-daemon --unlock --components=secrets >/dev/null && dart test test/integration/secure_auth_storage_integration_test.dart'
```

The unit tests (`dart test test/unit`) run anywhere and touch no store.

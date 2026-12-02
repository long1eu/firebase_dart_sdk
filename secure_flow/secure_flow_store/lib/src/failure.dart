import 'dart:io';

import 'package:secure_flow_store/src/secret_store.dart';

/// The native status codes that [classifySecretStoreFailure] looks at, for
/// callers that explain a [SecretStoreError] to the user.
abstract final class SecretStoreCodes {
  /// macOS `errSecNotAvailable`: no keychain is available.
  static const int errSecNotAvailable = -25291;

  /// macOS `errSecNoDefaultKeychain`: the user has no default keychain.
  static const int errSecNoDefaultKeychain = -25307;

  /// macOS `errSecInteractionNotAllowed`: the keychain is locked and macOS
  /// may not ask the user to unlock it (no window server: SSH, a daemon).
  static const int errSecInteractionNotAllowed = -25308;

  /// macOS `errSecAuthFailed`: the user denied access, or entered a wrong
  /// password.
  static const int errSecAuthFailed = -25293;

  /// macOS `errSecUserCanceled`: the user cancelled the prompt.
  static const int errSecUserCanceled = -128;

  /// macOS `errSecItemNotFound`. The store reads it as "no secret"; outside
  /// the user's login session (`sudo`, a LaunchDaemon) the login keychain
  /// is not searched, so a stored item reads as absent too.
  static const int errSecItemNotFound = -25300;

  /// Windows `ERROR_ACCESS_DENIED`, which DPAPI sets without an interactive
  /// logon of the user.
  static const int errorAccessDenied = 5;

  /// libsecret `SECRET_ERROR_IS_LOCKED` (domain `secret-error`).
  static const int secretErrorIsLocked = 2;

  /// GLib `G_IO_ERROR_FAILED` (domain `g-io-error-quark`).
  static const int gIoErrorFailed = 0;

  /// GLib `G_IO_ERROR_NOT_FOUND`: the socket of the session bus does not
  /// exist.
  static const int gIoErrorNotFound = 1;

  /// GLib `G_IO_ERROR_CONNECTION_REFUSED`: nothing listens on the socket of
  /// the session bus.
  static const int gIoErrorConnectionRefused = 39;
}

/// What a failure of a [SecretStore] says about the store.
///
/// Only [unavailable] means that the store holds nothing this run could
/// read. Every other value may hide a stored secret: a caller must not read
/// it as "no secret", nor delete or replace a copy kept elsewhere because of
/// it.
enum SecretStoreFailure {
  /// The store cannot be reached at all in this run, so nothing stored in it
  /// can be read: the native library could not be loaded (`dlopen`), the
  /// system has no store this package supports, macOS has no usable keychain
  /// (`errSecNotAvailable`, `errSecNoDefaultKeychain`), Linux has no D-Bus
  /// session bus (its socket is missing or refuses, or there is no address
  /// and none can be started), or Windows DPAPI refuses to encrypt
  /// (`CryptProtectData` with `ERROR_ACCESS_DENIED`, no interactive logon)
  /// or `LOCALAPPDATA` is not set.
  ///
  /// A caller may keep its data in memory, or in another storage, for this
  /// run. The store may still hold secrets from another run or session.
  unavailable,

  /// The store is there but locked, and this program cannot unlock it now: a
  /// locked collection on Linux (`secret-error` code 2, also reported for a
  /// read or a delete whose check found a locked collection or item: an
  /// outcome of `lockedItem` or `mayBeLocked`), a locked macOS
  /// keychain that cannot ask the user (`errSecInteractionNotAllowed`: an
  /// SSH session, a daemon), or on Windows a file that DPAPI refuses to
  /// decrypt without an interactive logon (`CryptUnprotectData` with
  /// `ERROR_ACCESS_DENIED`: a service or scheduled task reading what the
  /// user's desktop session wrote).
  ///
  /// The store may hold secrets that cannot be read now.
  locked,

  /// Linux only: the session bus is there but the Secret Service did not
  /// answer as asked: not on the bus yet (KeePassXC not started), a timeout
  /// (an unlock prompt left open), a cancelled call, a closed connection,
  /// access refused, or any other error of the `g-dbus-error-quark` or
  /// `g-io-error-quark` domain; also a delete or a read whose check found the
  /// item still there or could not be made (an outcome of `stillThere` or
  /// `unverified`).
  ///
  /// Treat it like [locked]: the store may hold secrets.
  unreachable,

  /// Anything else, which may concern one stored value or one call: a value
  /// that does not decrypt or is not UTF-8, a file that cannot be read, a
  /// denied or cancelled prompt on macOS (`errSecAuthFailed`,
  /// `errSecUserCanceled`), an exception that is not a [SecretStoreError].
  other,
}

/// What [error], thrown by a [SecretStore] on [platform], says about the
/// store.
///
/// [platform] is `macOS`, `linux`, `windows`, or another value of
/// `Platform.operatingSystem`; by default the running system
/// ([secretStorePlatform]). A status means something only on its own
/// platform: `-25291` is a keychain status on macOS and nothing on Linux.
///
/// | Platform | Error | Result |
/// | --- | --- | --- |
/// | any | an `outcome` of `lockedItem` or `mayBeLocked` | locked |
/// | any | an `outcome` of `stillThere` or `unverified` | unreachable |
/// | any | `dlopen`, `SecretStore.platform` | unavailable |
/// | macOS | -25291, -25307 | unavailable |
/// | macOS | -25308 | locked |
/// | Linux | `g-io-error-quark` 1 or 39, or 0 for a failed autolaunch | unavailable |
/// | Linux | `secret-error` 2 | locked |
/// | Linux | other `g-io-error-quark`, any `g-dbus-error-quark` | unreachable |
/// | Windows | `CryptProtectData` 5, `LOCALAPPDATA` | unavailable |
/// | Windows | `CryptUnprotectData` 5 | locked |
/// | any | anything else | other |
SecretStoreFailure classifySecretStoreFailure(
  Object error, {
  String? platform,
}) {
  if (error is! SecretStoreError) {
    return SecretStoreFailure.other;
  }
  switch (error.outcome) {
    // A check of the Linux store after a delete, or after a read that found
    // nothing: never "holds nothing", whatever the platform.
    case SecretStoreOutcome.lockedItem || SecretStoreOutcome.mayBeLocked:
      return SecretStoreFailure.locked;
    case SecretStoreOutcome.stillThere || SecretStoreOutcome.unverified:
      return SecretStoreFailure.unreachable;
    case null:
      break;
  }
  if (error.function == 'dlopen' || error.function == 'SecretStore.platform') {
    return SecretStoreFailure.unavailable;
  }
  switch (platform ?? secretStorePlatform()) {
    case 'macOS':
      if (error.status == SecretStoreCodes.errSecNotAvailable ||
          error.status == SecretStoreCodes.errSecNoDefaultKeychain) {
        return SecretStoreFailure.unavailable;
      }
      if (error.status == SecretStoreCodes.errSecInteractionNotAllowed) {
        return SecretStoreFailure.locked;
      }
    case 'linux':
      if (_isNoSessionBus(error)) {
        return SecretStoreFailure.unavailable;
      }
      if (error.domain == 'secret-error' &&
          error.status == SecretStoreCodes.secretErrorIsLocked) {
        return SecretStoreFailure.locked;
      }
      if (error.domain == 'g-dbus-error-quark' ||
          error.domain == 'g-io-error-quark') {
        return SecretStoreFailure.unreachable;
      }
    case 'windows':
      if (error.function == 'LOCALAPPDATA' ||
          isDpapiAccessDenied(error, function: 'CryptProtectData')) {
        return SecretStoreFailure.unavailable;
      }
      if (isDpapiAccessDenied(error, function: 'CryptUnprotectData')) {
        return SecretStoreFailure.locked;
      }
  }
  return SecretStoreFailure.other;
}

/// The name of the running system as [classifySecretStoreFailure] takes it:
/// `macOS` on macOS, `Platform.operatingSystem` elsewhere (`linux`,
/// `windows`, ...).
String secretStorePlatform() =>
    Platform.isMacOS ? 'macOS' : Platform.operatingSystem;

/// Whether [error] is DPAPI refusing access (`ERROR_ACCESS_DENIED`, no
/// interactive logon) in [function] (`CryptProtectData` or
/// `CryptUnprotectData`), or in either when [function] is null.
bool isDpapiAccessDenied(SecretStoreError error, {String? function}) =>
    (function == null
        ? error.function == 'CryptProtectData' ||
              error.function == 'CryptUnprotectData'
        : error.function == function) &&
    error.status == SecretStoreCodes.errorAccessDenied;

/// GLib could not connect to a session bus: its socket is missing
/// (`Could not connect: No such file or directory`), nothing listens on it,
/// or there is no address and no bus can be started (`Cannot autolaunch
/// D-Bus without X11 $DISPLAY`). A generic `G_IO_ERROR_FAILED` with another
/// message is not taken for this.
bool _isNoSessionBus(SecretStoreError error) {
  if (error.domain != 'g-io-error-quark') {
    return false;
  }
  return error.status == SecretStoreCodes.gIoErrorNotFound ||
      error.status == SecretStoreCodes.gIoErrorConnectionRefused ||
      (error.status == SecretStoreCodes.gIoErrorFailed &&
          error.message.contains('autolaunch'));
}

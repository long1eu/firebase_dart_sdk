import 'dart:io';

import 'package:secure_flow_store/src/secret_store.dart';

/// The native status codes that [classifySecretStoreFailure] looks at, for
/// callers that explain a [SecretStoreError] to the user.
abstract final class SecretStoreCodes {
  /// macOS `errSecNotAvailable`: no keychain is available.
  static const int errSecNotAvailable = -25291;

  /// macOS `errSecNoDefaultKeychain`: the user has no default keychain.
  static const int errSecNoDefaultKeychain = -25307;

  /// macOS `errSecInteractionNotAllowed`: macOS would have to ask the user
  /// (to unlock the keychain, or to confirm access to an item) and may not
  /// (no window server: SSH, a daemon).
  static const int errSecInteractionNotAllowed = -25308;

  /// macOS `errSecAuthFailed`: the user denied access, or entered a wrong
  /// password. macOS 26 also returns it for a locked keychain that a process
  /// without user interaction reads or writes (seen on the CI runner), where
  /// earlier versions return [errSecInteractionNotAllowed].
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
  /// run, and should then not write to or delete from the store. The store
  /// may still hold secrets from another run or session; with
  /// `errSecNoDefaultKeychain` the login keychain may even be readable, and
  /// with `LOCALAPPDATA` unset the files sit at their usual path.
  ///
  /// On Linux it is also a session bus on which nothing owns
  /// `org.freedesktop.secrets` and no service can be started for it (a
  /// minimal desktop, KeePassXC with its Secret Service integration off or
  /// not started yet, a sandbox without access to the name): every call
  /// then fails with `SecretService.absent`.
  unavailable,

  /// The store is there but locked, and this program cannot unlock it now: a
  /// locked collection on Linux (`secret-error` code 2, also reported for a
  /// read of an item in a collection that stays locked), a locked macOS
  /// keychain, or an item whose access needs a confirmation, that cannot ask
  /// the user (`errSecInteractionNotAllowed`: an SSH session, a daemon; macOS
  /// 26 answers `errSecAuthFailed` there instead, which is [other]), or on
  /// Windows a file that DPAPI refuses to
  /// decrypt without an interactive logon (`CryptUnprotectData` with
  /// `ERROR_ACCESS_DENIED`: a service or scheduled task reading what the
  /// user's desktop session wrote), or a write it refuses while such files
  /// are there (`CryptProtectData.existing`: an OpenSSH key logon, an S4U
  /// task).
  ///
  /// The store may hold secrets that cannot be read now.
  locked,

  /// Linux only: the session bus is there, and a Secret Service owns
  /// `org.freedesktop.secrets` or can be started for it, but did not answer
  /// as asked: a timeout
  /// (an unlock prompt left open), a cancelled call, a closed connection,
  /// access refused, or any other error of the `g-dbus-error-quark` or
  /// `g-io-error-quark` domain.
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
/// The Linux codes are those of GLib. A failed autolaunch is recognised by
/// its English message; a translated one falls to unreachable. A process of
/// the same user that owns `org.freedesktop.secrets` could send any of them
/// as a remote error; that is outside what this classification defends
/// against.
///
/// | Platform | Error | Result |
/// | --- | --- | --- |
/// | any | `dlopen`, `SecretStore.platform` | unavailable |
/// | macOS | -25291, -25307 | unavailable |
/// | macOS | -25308 | locked |
/// | Linux | `g-io-error-quark` 1 or 39, or 0 for a failed autolaunch | unavailable |
/// | Linux | `SecretService.absent`: nothing owns or can start `org.freedesktop.secrets` | unavailable |
/// | Linux | `secret-error` 2 | locked |
/// | Linux | other `g-io-error-quark`, any `g-dbus-error-quark` | unreachable |
/// | Windows | `CryptProtectData` 5, `LOCALAPPDATA` | unavailable |
/// | Windows | `CryptUnprotectData` 5, `CryptProtectData.existing` 5 | locked |
/// | any | anything else | other |
SecretStoreFailure classifySecretStoreFailure(
  Object error, {
  String? platform,
}) {
  if (error is! SecretStoreError) {
    return SecretStoreFailure.other;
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
      if (error.function == secretServiceAbsent || _isNoSessionBus(error)) {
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
      if (isDpapiAccessDenied(error, function: 'CryptUnprotectData') ||
          isDpapiAccessDenied(error, function: dpapiProtectExisting)) {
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
              error.function == dpapiProtectExisting ||
              error.function == 'CryptUnprotectData'
        : error.function == function) &&
    error.status == SecretStoreCodes.errorAccessDenied;

/// The `function` of a [SecretStoreError] on Linux when nothing owns
/// `org.freedesktop.secrets` on the session bus and no service can be
/// started for it.
const String secretServiceAbsent = 'SecretService.absent';

/// The `function` of a [SecretStoreError] on Windows when `CryptProtectData`
/// refuses access while the directory already holds `.dpapi` files.
const String dpapiProtectExisting = 'CryptProtectData.existing';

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

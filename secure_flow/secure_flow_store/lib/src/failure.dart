import 'dart:io';

import 'package:secure_flow_store/src/secret_store.dart';

/// `errSecNotAvailable`: no keychain is available.
const int _errSecNotAvailable = -25291;

/// `errSecNoDefaultKeychain`: the user has no default keychain.
const int _errSecNoDefaultKeychain = -25307;

/// `errSecInteractionNotAllowed`: the keychain is locked and macOS may not
/// ask the user to unlock it (no window server: SSH, a daemon).
const int _errSecInteractionNotAllowed = -25308;

/// `ERROR_ACCESS_DENIED`, which DPAPI sets without an interactive logon.
const int _errorAccessDenied = 5;

/// `SECRET_ERROR_IS_LOCKED` of libsecret.
const int _secretErrorIsLocked = 2;

/// What a failure of a [SecretStore] says about the store.
enum SecretStoreFailure {
  /// The store as a whole cannot be used in this run: the native library
  /// could not be loaded (`dlopen`), the system has no store this package
  /// supports, macOS has no usable keychain (`errSecNotAvailable`,
  /// `errSecNoDefaultKeychain`), Linux has no D-Bus session bus or no Secret
  /// Service on it (a `GError` of `g-dbus-error-quark` or `g-io-error-quark`),
  /// or Windows DPAPI refuses access (`ERROR_ACCESS_DENIED` without an
  /// interactive logon) or `LOCALAPPDATA` is not set.
  ///
  /// Nothing can have been stored in this run: a caller may use another
  /// storage instead.
  unavailable,

  /// The store is there but locked, and this program cannot unlock it now:
  /// a locked collection on Linux (`secret-error` code 2), or on macOS a
  /// locked keychain that cannot ask the user (`errSecInteractionNotAllowed`:
  /// an SSH session, a daemon).
  ///
  /// The store may hold secrets that cannot be read now. A caller must not
  /// read this as "no secret": a stored session would look signed out.
  locked,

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
/// `Platform.operatingSystem`; by default the running system. A status means
/// something only on its own platform: `-25291` is a keychain status on
/// macOS and nothing on Linux.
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
      if (error.status == _errSecNotAvailable ||
          error.status == _errSecNoDefaultKeychain) {
        return SecretStoreFailure.unavailable;
      }
      if (error.status == _errSecInteractionNotAllowed) {
        return SecretStoreFailure.locked;
      }
    case 'linux':
      if (error.domain == 'g-dbus-error-quark' ||
          error.domain == 'g-io-error-quark') {
        return SecretStoreFailure.unavailable;
      }
      if (error.domain == 'secret-error' &&
          error.status == _secretErrorIsLocked) {
        return SecretStoreFailure.locked;
      }
    case 'windows':
      if (error.function == 'LOCALAPPDATA' || _isDpapiAccessDenied(error)) {
        return SecretStoreFailure.unavailable;
      }
  }
  return SecretStoreFailure.other;
}

/// The name of the running system as [classifySecretStoreFailure] takes it:
/// `macOS` on macOS, `Platform.operatingSystem` elsewhere (`linux`,
/// `windows`, ...).
String secretStorePlatform() =>
    Platform.isMacOS ? 'macOS' : Platform.operatingSystem;

bool _isDpapiAccessDenied(SecretStoreError cause) =>
    (cause.function == 'CryptProtectData' ||
        cause.function == 'CryptUnprotectData') &&
    cause.status == _errorAccessDenied;

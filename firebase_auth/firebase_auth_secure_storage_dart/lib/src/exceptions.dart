import 'package:secure_flow_store/secure_flow_store.dart';

/// The secure store of the system failed: it is missing, locked or refused
/// the operation.
///
/// Thrown by `SecureAuthStorage.read` and `SecureAuthStorage.write` for every
/// exception of the [SecretStore]. The session is never written anywhere
/// else instead: [toString] names the platform, the cause and what to do. It
/// never holds a stored value.
class SecureAuthStorageException implements Exception {
  /// An exception for [operation] on [platform], caused by [cause].
  SecureAuthStorageException({
    required this.platform,
    required this.operation,
    required this.cause,
  });

  /// The system the program runs on: `macOS`, `linux`, `windows`, or the
  /// value of `Platform.operatingSystem` elsewhere.
  final String platform;

  /// What failed: `read`, `write` or `delete`.
  final String operation;

  /// The exception of the store: a [SecretStoreError] for the stores of this
  /// package.
  final Exception cause;

  /// The function of the system that failed, when [cause] is a
  /// [SecretStoreError]; for example `SecItemAdd`, `dlopen` or
  /// `CryptProtectData`.
  String? get function {
    final Exception cause = this.cause;
    return cause is SecretStoreError ? cause.function : null;
  }

  /// The status the system returned, when [cause] is a [SecretStoreError]
  /// that has one (an `OSStatus`, a `GError` code, a Win32 error).
  int? get status {
    final Exception cause = this.cause;
    return cause is SecretStoreError ? cause.status : null;
  }

  /// What to do about it, for the platform, the cause and the operation. The
  /// remedy of a failed `delete` never suggests another storage.
  String get remedy => operation == 'delete'
      ? _deleteRemedy(platform, cause)
      : _remedyFor(platform, cause);

  /// Whether the store as a whole cannot be used in this run, rather than one
  /// value or one call failing.
  ///
  /// True when the native library could not be loaded (`dlopen`), on a
  /// system without a supported store, on macOS for `errSecNotAvailable` and
  /// `errSecNoDefaultKeychain`, on Linux for a failure to reach the Secret
  /// Service (a `GError` of the `g-dbus-error-quark` or `g-io-error-quark`
  /// domain: no D-Bus session bus, no Secret Service on it) and for a locked
  /// collection (`secret-error` code 2), and on Windows when DPAPI refuses
  /// access (`CryptProtectData` or `CryptUnprotectData` fails with
  /// `ERROR_ACCESS_DENIED`, as in an SSH session or a service, which have no
  /// interactive logon) or `LOCALAPPDATA` is not set.
  ///
  /// False for everything else, which may concern a stored value: a value
  /// that cannot be decrypted or is not UTF-8, a file that cannot be read,
  /// and on macOS `errSecInteractionNotAllowed` (a locked keychain that
  /// cannot prompt), `errSecAuthFailed` and `errSecUserCanceled`. A caller
  /// that uses another storage when the store is unavailable must not do it
  /// for those: the stored session would look signed out.
  ///
  /// Always false for a failed `delete` (a sign-out), whatever the cause: the
  /// session must be taken to be in the store still, and keeping the next one
  /// elsewhere would not remove it.
  bool get isUnavailable =>
      operation != 'delete' && _isUnavailable(platform, cause);

  @override
  String toString() =>
      'SecureAuthStorageException: the secure store of $platform could not '
      '$operation the session ($cause). $remedy';
}

/// What `SecureAuthStorage` could not finish while it moved a session from
/// the old storage.
enum MigrationStep {
  /// The old storage could not be read: nothing was moved, and the read
  /// returned null.
  readOld,

  /// The session was not removed from the old storage, which still holds a
  /// copy of it.
  deleteOld,
}

/// A failed step of the migration that did not fail the operation, given to
/// the `onMigrationIssue` callback of `SecureAuthStorage`.
class SecureAuthStorageMigrationIssue {
  /// An issue of [step] for [key], caused by [error].
  const SecureAuthStorageMigrationIssue({
    required this.key,
    required this.step,
    required this.error,
  });

  /// The key of the session, as `FirebaseUserAuth` passes it (without the
  /// namespace).
  final String key;

  /// The step that failed.
  final MigrationStep step;

  /// The exception of the old storage.
  final Object error;

  /// Without [key]: the key of a session contains the API key of the app,
  /// which does not belong in a log line.
  @override
  String toString() => switch (step) {
    MigrationStep.readOld =>
      'a session could not be read from the old storage ($error); '
          'it was not moved to the secure store, and the old storage was left '
          'as it is.',
    MigrationStep.deleteOld =>
      'a session could not be removed from the old storage '
          '($error); a copy of it remains there. Delete it, for example the '
          'file of the FileAuthStorage.',
  };
}

/// The session moved to the secure store did not read back as it was
/// written.
///
/// The old storage still holds the session; the copy in the secure store was
/// deleted (unless [cleanupError] says otherwise). The next read tries the
/// move again.
class SecureAuthStorageMigrationException implements Exception {
  /// An exception for [key]; [cleanupError] is the failure to delete the bad
  /// copy, if any.
  SecureAuthStorageMigrationException({required this.key, this.cleanupError});

  /// The key of the session, as `FirebaseUserAuth` passes it (without the
  /// namespace).
  final String key;

  /// Why the copy written to the secure store could not be deleted; null
  /// when it was.
  final Object? cleanupError;

  /// Without [key]: the key of a session contains the API key of the app,
  /// which does not belong in a log line.
  @override
  String toString() {
    final String cleanup = cleanupError == null
        ? 'The copy in the secure store was deleted.'
        : 'The copy in the secure store could not be deleted ($cleanupError).';
    return 'SecureAuthStorageMigrationException: a session read back '
        'from the secure store differs from the one written; the old storage '
        'still holds it. $cleanup';
  }
}

/// The split of `secure_flow_store`, folded into one answer with the results
/// this package always gave: a locked Linux collection, any other failure to
/// reach the Secret Service, and a file that DPAPI refuses to decrypt count
/// as unavailable here. A locked macOS keychain that cannot prompt does not.
bool _isUnavailable(String platform, Exception cause) =>
    switch (classifySecretStoreFailure(cause, platform: platform)) {
      SecretStoreFailure.unavailable => true,
      SecretStoreFailure.locked => platform == 'linux' || platform == 'windows',
      SecretStoreFailure.unreachable => platform == 'linux',
      SecretStoreFailure.other => false,
    };

String _deleteRemedy(String platform, Exception cause) {
  final SecretStoreOutcome? outcome = cause is SecretStoreError
      ? cause.outcome
      : null;
  final int? status = cause is SecretStoreError ? cause.status : null;
  final String why = switch (outcome) {
    SecretStoreOutcome.lockedItem || SecretStoreOutcome.mayBeLocked =>
      'A collection that may hold it is locked: unlock it (the login keyring '
          'of GNOME Keyring or KDE Wallet, or the KeePassXC database), or '
          'allow this program access to the entry when asked, then sign out '
          'again.',
    SecretStoreOutcome.stillThere =>
      'The Secret Service still has it after the delete. Sign out again; '
          'if it stays, delete the item by hand (Seahorse, KWalletManager or '
          'KeePassXC).',
    SecretStoreOutcome.unverified =>
      'The delete could not be checked. In a Flatpak or a snap, or with '
          'SECRET_BACKEND set, it never can: sign-out is not supported there '
          'yet. Elsewhere, make sure the Secret Service answers and sign out '
          'again.',
    null => switch ((platform, status)) {
      ('linux', SecretStoreCodes.secretErrorIsLocked) =>
        'The keyring is locked: unlock it and sign out again.',
      ('macOS', SecretStoreCodes.errSecInteractionNotAllowed) =>
        'The login keychain is locked and cannot be unlocked by a prompt '
            'here: unlock it (security unlock-keychain) or run the program in '
            'the user\'s desktop session, then sign out again.',
      ('macOS', SecretStoreCodes.errSecAuthFailed) ||
      ('macOS', SecretStoreCodes.errSecUserCanceled) =>
        'The user denied this program access to the keychain item: allow it '
            'when asked, then sign out again.',
      _ =>
        'Make the secure store reachable (see the README of '
            'firebase_auth_secure_storage_dart) and sign out again.',
    },
  };
  return 'The session may still be in the secure store: do not take the user '
      'as signed out. $why If it keeps failing, delete the item by hand '
      '(Seahorse, Keychain Access, or the file under %LOCALAPPDATA%) and '
      'revoke the user\'s refresh tokens on the server.';
}

String _remedyFor(String platform, Exception cause) {
  if (cause is SecretStoreError) {
    switch (cause.outcome) {
      case SecretStoreOutcome.lockedItem || SecretStoreOutcome.mayBeLocked:
        return 'No session was read, and a keyring that may hold one is '
            'locked: unlock it (the login keyring of GNOME Keyring or KDE '
            'Wallet, or the KeePassXC database) and try again.';
      case SecretStoreOutcome.stillThere || SecretStoreOutcome.unverified:
        return 'No session was read, and it could not be checked that none '
            'is hidden in a locked collection: make sure the Secret Service '
            'answers, and try again.';
      case null:
        break;
    }
  }
  if (cause is SecretStoreError && cause.function == 'SecretStore.platform') {
    return 'Only macOS, Linux and Windows have a secure store here: pass a '
        'FileAuthStorage of firebase_auth_providers_dart instead.';
  }
  return switch (platform) {
    'macOS' => _macRemedy(cause),
    'linux' => _linuxRemedy(cause),
    'windows' => _windowsRemedy(cause),
    _ => 'Pass a FileAuthStorage of firebase_auth_providers_dart instead.',
  };
}

String _macRemedy(Exception cause) {
  final int? status = cause is SecretStoreError ? cause.status : null;
  return switch (status) {
    SecretStoreCodes.errSecInteractionNotAllowed =>
      'errSecInteractionNotAllowed: the login keychain is locked and macOS '
          'cannot ask to unlock it (an SSH session or a daemon has no window '
          'server). Unlock it first (security unlock-keychain), or run the '
          'program in the user\'s desktop session.',
    SecretStoreCodes.errSecAuthFailed || SecretStoreCodes.errSecUserCanceled =>
      'The user denied this program access to the keychain item. The item '
          'trusts the program that created it; a rebuilt or moved program is '
          'another one to macOS. Allow it when asked ("Always Allow"), or '
          'delete the item in Keychain Access.',
    SecretStoreCodes.errSecNotAvailable ||
    SecretStoreCodes.errSecNoDefaultKeychain =>
      'The user has no usable login keychain (a daemon or a user without a '
          'login session). Run the program as a logged-in user, or keep the '
          'sessions of every run, not only this one, in a FileAuthStorage of '
          'firebase_auth_providers_dart.',
    _ =>
      'The Keychain refused the operation; the status is an OSStatus of '
          'Security.framework (security error <status> explains it).',
  };
}

String _linuxRemedy(Exception cause) {
  if (cause is SecretStoreError &&
      cause.domain == 'secret-error' &&
      cause.status == SecretStoreCodes.secretErrorIsLocked) {
    return 'The keyring is locked: unlock the login keyring (GNOME Keyring, '
        'KDE Wallet) and try again.';
  }
  return 'Linux needs libsecret (libsecret-1-0) and a running Secret Service '
      '(org.freedesktop.secrets: GNOME Keyring, KDE Wallet or KeePassXC) on '
      'the D-Bus session bus. SSH sessions, CI and containers have neither by '
      'default: start one (dbus-run-session, then gnome-keyring-daemon '
      '--unlock), or keep the sessions of every run, not only this one, in a '
      'FileAuthStorage of firebase_auth_providers_dart (an owner-only file).';
}

String _windowsRemedy(Exception cause) {
  if (cause is SecretStoreError && isDpapiAccessDenied(cause)) {
    return 'DPAPI refused access (ERROR_ACCESS_DENIED): it needs an '
        'interactive logon of the user, and an SSH session or a Windows '
        'service has none. This is not a permission problem of a directory. '
        'Run the program in the user\'s desktop session, or keep the '
        'sessions of every run, not only this one, in a FileAuthStorage of '
        'firebase_auth_providers_dart.';
  }
  if (cause is SecretStoreError && cause.function == 'LOCALAPPDATA') {
    return 'The sessions are kept under %LOCALAPPDATA%: run the program with '
        'the environment of a user profile.';
  }
  return 'The sessions are kept encrypted with DPAPI, one file per session, '
      'in a directory of %LOCALAPPDATA% (firebase_auth_secure_storage by '
      'default): check that the user can write there. A file that DPAPI '
      'cannot decrypt (written by another user, or before a reset of the '
      'password by an administrator) can be deleted; the user then signs in '
      'again.';
}

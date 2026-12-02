import 'dart:io';

import 'package:secure_flow_store/src/failure.dart';
import 'package:secure_flow_store/src/linux/libsecret_store.dart';
import 'package:secure_flow_store/src/macos/keychain_store.dart';
import 'package:secure_flow_store/src/windows/dpapi_store.dart';

/// The secret store of the operating system: one secret (a UTF-8 string) per
/// account name.
///
/// [SecretStore.platform] is the store of the running system. Implement this
/// to keep the secrets in another store, or to fake the store in tests.
abstract interface class SecretStore {
  /// The store of the running operating system, for the items of [service]:
  ///
  /// * macOS: generic-password items of the login keychain (the legacy,
  ///   file-based keychain) with the Keychain service [service]
  ///   (`kSecAttrService`) and the account name as `kSecAttrAccount`.
  ///   Outside the user's login session (`sudo`, a LaunchDaemon) the login
  ///   keychain is not searched: a stored item reads as absent
  ///   (`errSecItemNotFound`, -25300), so probe first.
  /// * Linux: libsecret, loaded at the first call, with the attributes
  ///   `service` = [service] and `account` = the account name, in the default
  ///   collection of the Secret Service. A read of an item in a collection
  ///   that stays locked (no prompter, a dismissed prompt) fails with
  ///   `secret-error` 2 (locked) instead of returning null; with a libsecret
  ///   that lacks the functions these checks need, an empty read throws
  ///   (unverified) instead of returning null.
  /// * Windows: one file per account, encrypted with DPAPI for the current
  ///   user, in `%LOCALAPPDATA%\<service>`.
  /// * Anywhere else: a store whose every call fails with a
  ///   [SecretStoreError] that [classifySecretStoreFailure] reports as
  ///   [SecretStoreFailure.unavailable].
  ///
  /// Creating it does no I/O: nothing is loaded or opened before the first
  /// call.
  factory SecretStore.platform({String service = defaultService}) {
    if (Platform.isMacOS) {
      return KeychainSecretStore(service: service);
    }
    if (Platform.isLinux) {
      return LibsecretSecretStore(service: service);
    }
    if (Platform.isWindows) {
      return DpapiSecretStore.forService(service);
    }
    return const _UnsupportedSecretStore();
  }

  /// The service of the items when none is given:
  /// `firebase_auth_secure_storage`, the service of
  /// `firebase_auth_secure_storage_dart` (where this store comes from) and the
  /// Keychain service of `firebase_auth_secure_storage_flutter`.
  ///
  /// It stays the default so that those packages keep their stored items. A
  /// program or package of its own passes a service of its own.
  static const String defaultService = 'firebase_auth_secure_storage';

  /// The secret of [account], or null when there is none.
  Future<String?> read(String account);

  /// Stores [secret] for [account], replacing the one it had.
  Future<void> write(String account, String secret);

  /// Deletes the secret of [account]; nothing happens when there is none.
  ///
  /// When it throws, take the secret to be there still. On Linux a delete
  /// completes only when a check after it, made without a prompt, found no
  /// such item and nothing locked that could hide one; otherwise it throws a
  /// [SecretStoreError] with an [SecretStoreError.outcome] (see
  /// [SecretStoreOutcome]), also when libsecret said nothing went wrong.
  Future<void> delete(String account);
}

/// What the Linux store found when it checked, without a prompt, that a
/// delete left no item, or that a read that found nothing hid none.
///
/// Set as [SecretStoreError.outcome]. None of these means that the store
/// holds nothing: a caller must take the secret to be there still.
enum SecretStoreOutcome {
  /// After the delete, an unlocked item with the same attributes is still
  /// there.
  stillThere,

  /// An item with the same attributes is in a locked collection, where it
  /// can be neither read nor deleted without unlocking it.
  lockedItem,

  /// The default collection, or another collection that lists no items while
  /// it is locked (KeePassXC hides them), is locked: the item may be in it.
  mayBeLocked,

  /// The check could not be made, so nothing is known: libsecret may keep
  /// the secrets in a file instead of the Secret Service (in a Flatpak or a
  /// snap, or with `SECRET_BACKEND` set), the Secret Service has no default
  /// collection, a question failed, or libsecret lacks the functions to ask.
  unverified,
}

/// A call into the secret store of the operating system failed.
///
/// It never holds a stored secret: only the name of the function, the status
/// it returned and the message of the system.
class SecretStoreError implements Exception {
  /// A failure of [function] with [message], and the [status] and [domain]
  /// the system reported, if any.
  const SecretStoreError({
    required this.function,
    required this.message,
    this.status,
    this.domain,
    this.outcome,
  });

  /// The function that failed, for example `SecItemAdd`,
  /// `secret_password_store_sync`, `CryptProtectData`, or `dlopen` when the
  /// library could not be loaded.
  final String function;

  /// The status the system returned: an `OSStatus` on macOS, the code of the
  /// `GError` on Linux, the `GetLastError()` value on Windows; null when there
  /// is none.
  final int? status;

  /// The domain of the `GError` on Linux, for example `g-dbus-error-quark`;
  /// null elsewhere.
  final String? domain;

  /// The message of the system, or one of this package.
  final String message;

  /// Set when the Linux store failed a delete, or a read that found nothing,
  /// because of what its check found (libsecret itself reported no error
  /// then); null for every other failure.
  final SecretStoreOutcome? outcome;

  @override
  String toString() {
    final StringBuffer details = StringBuffer();
    if (domain != null) {
      details.write(' $domain');
    }
    if (status != null) {
      details.write(' status $status');
    }
    if (outcome != null) {
      details.write(' (${outcome!.name})');
    }
    return '$function failed$details: $message';
  }
}

/// The store of a system without a secret store this package supports.
class _UnsupportedSecretStore implements SecretStore {
  const _UnsupportedSecretStore();

  SecretStoreError get _error => SecretStoreError(
    function: 'SecretStore.platform',
    message:
        'no secret store is supported on ${Platform.operatingSystem} '
        '(only macOS, Linux and Windows)',
  );

  @override
  Future<String?> read(String account) => Future<String?>.error(_error);

  @override
  Future<void> write(String account, String secret) =>
      Future<void>.error(_error);

  @override
  Future<void> delete(String account) => Future<void>.error(_error);
}

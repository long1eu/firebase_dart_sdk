import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart'
    show AuthStorage;
import 'package:firebase_auth_secure_storage_dart/src/exceptions.dart';
import 'package:secure_flow_store/secure_flow_store.dart';

/// Receives the failed migration steps that did not fail the operation.
typedef MigrationIssueHandler =
    void Function(SecureAuthStorageMigrationIssue issue);

/// An `AuthStorage` in the secure store of the system, for command line
/// tools and servers: the login keychain on macOS, the Secret Service
/// (libsecret) on Linux, files encrypted with DPAPI on Windows. See
/// [SecretStore.platform].
///
/// Each value is stored under `<namespace>/<key>` ([storageKeyFor]). The key
/// that `FirebaseAuth` passes already names the project (its API key),
/// so one instance can serve every app of the program. The namespace names
/// the program: the secure store is shared by every program of the user, and
/// without it two programs on this library would read and overwrite each
/// other's sessions. See [defaultNamespace] for what it is made of.
///
/// The constructor does no I/O: the namespace is worked out, and the store
/// loaded and first used, at the first [read] or [write]. A store that is
/// missing or locked fails that call with a [SecureAuthStorageException];
/// [isAvailable] asks the store before the first session is read. When it is
/// false, stop: do not keep the session in a file for this run instead (see
/// the README).
///
/// With [migrateFrom], a read of a key that the secure store does not have
/// moves the session from that storage: it is read there, written to the
/// secure store, read back and compared, and only then deleted there. A
/// write of null (a sign-out) deletes the key from [migrateFrom] too, so that
/// a session the move never reached cannot come back later. Nothing is read
/// from a storage that was not passed.
///
/// When [migrateFrom] cannot delete the key at a sign-out (a read-only
/// directory) and still holds a copy, an entry in the store says that this
/// copy was signed out:
/// `firebase_auth_secure_storage.signed-out:<SHA-256 of the storage key>`,
/// with the SHA-256 of the copy as its value (`*`, for any copy, when the
/// copy cannot be read either). It holds no secret, and it has no `/`, so it
/// is not the key of a session. A copy in [migrateFrom] that the entry names
/// is not moved: the read returns null and tries the delete again, and
/// removes the entry when that delete succeeds. Any other copy is a later
/// session: it is moved as usual, and the entry is removed. A sign-in never
/// removes the entry. Without [migrateFrom] it is neither read nor written.
///
/// Failures:
///
/// * Every exception of the store becomes a [SecureAuthStorageException]
///   that names the platform and the remedy. The value is never written
///   anywhere else instead.
/// * The store fails a delete (a sign-out; on Linux also a delete that
///   libsecret reported as done but whose check found the session still
///   there, locked, or could not be made): the exception is thrown after the
///   key was deleted from [migrateFrom], and the store must be taken to hold
///   the session still.
/// * The store fails while a session is moved: the exception is thrown, and
///   [migrateFrom] is left as it was.
/// * The value read back differs: the copy in the store is deleted,
///   [migrateFrom] is left as it was, and a
///   [SecureAuthStorageMigrationException] is thrown.
/// * [migrateFrom] cannot be read: the read returns null (the user signs in
///   again), and `onMigrationIssue` gets [MigrationStep.readOld].
/// * [migrateFrom] cannot delete the key: the read returns the value (or the
///   sign-out completes), and `onMigrationIssue` gets
///   [MigrationStep.deleteOld]: a copy remains there. After a sign-out it is
///   not moved back (the entry above).
/// * [migrateFrom] cannot delete the key at a sign-out and the entry cannot be
///   written either: the sign-out throws a [SecureAuthStorageException] for
///   `delete`, and the copy comes back as the session at the next start.
///
/// The operations of one instance run one at a time, in order, so that a
/// move cannot overwrite a session written after it started. The calls into
/// the store are synchronous and block the isolate while the store answers.
/// No stored value is ever printed or put in an exception.
///
/// ```dart
/// final FirebaseAuth auth = FirebaseAuth(
///   apiKey: apiKey,
///   storage: SecureAuthStorage(namespace: 'com.example.tool'),
/// );
/// await auth.restore();
/// ```
class SecureAuthStorage implements AuthStorage {
  /// A storage in [store], under [namespace].
  ///
  /// * [namespace] prefixes every key; by default [defaultNamespace]. It must
  ///   not be empty. Pass a fixed value (the program's ID) for a program run
  ///   with `dart run` or `dart <file>.dart`, whose executable is the Dart
  ///   VM, and for a program whose path changes between versions.
  /// * [store] is the secure store; by default [SecretStore.platform].
  /// * [migrateFrom] is the storage that held the sessions before, for
  ///   example a `FileAuthStorage`.
  /// * [onMigrationIssue] receives the failed migration steps that did not
  ///   fail the operation; by default they are written to standard error.
  SecureAuthStorage({
    String? namespace,
    SecretStore? store,
    this.migrateFrom,
    MigrationIssueHandler? onMigrationIssue,
  }) : _namespace = namespace,
       store = store ?? SecretStore.platform(),
       _onMigrationIssue = onMigrationIssue ?? _printIssue {
    if (namespace != null && namespace.isEmpty) {
      throw ArgumentError.value(namespace, 'namespace', 'must not be empty');
    }
  }

  /// The prefix of the default namespace, and the service of the items in
  /// [SecretStore.platform]: `firebase_auth_secure_storage`.
  static const String keychainService = SecretStore.defaultService;

  /// The prefix of the key of the entry [isAvailable] writes, reads back and
  /// deletes: `.probe`, followed by `-<pid>-<random>` for each call.
  static const String probeKey = '.probe';

  /// The namespace of this program when none is given:
  /// `firebase_auth_secure_storage:<app>`, where `<app>` is the first 16
  /// hexadecimal digits of the SHA-256 of the absolute path of the running
  /// executable (`Platform.resolvedExecutable`), as in the Flutter package
  /// `firebase_auth_secure_storage_flutter` on desktop.
  ///
  /// Moving or renaming the program changes it (the users sign in again).
  /// Under `dart run` or `dart <file>.dart` the executable is the Dart VM, so
  /// every such program of the user gets the same namespace: pass a fixed
  /// one there.
  static String defaultNamespace() =>
      namespaceFor(executable: Platform.resolvedExecutable);

  /// The default namespace for the program at [executable].
  ///
  /// Keep in step with `SecureAuthStorage.namespaceFor` of
  /// `firebase_auth_secure_storage_flutter` (its desktop branch); the unit
  /// test group "stored layout (pinned)" holds the expected values.
  static String namespaceFor({required String executable}) {
    final String app = sha256
        .convert(utf8.encode(executable))
        .toString()
        .substring(0, 16);
    return '$keychainService:$app';
  }

  final String? _namespace;

  /// The prefix of every key in the store: the one given, or
  /// [defaultNamespace], worked out at first use.
  late final String namespace = _namespace ?? defaultNamespace();

  /// The secure store.
  final SecretStore store;

  /// Where the sessions were kept before; null when there is nothing to move.
  final AuthStorage? migrateFrom;

  final MigrationIssueHandler _onMigrationIssue;

  Future<void> _last = Future<void>.value();

  /// The key under which the session of [key] is kept in the store.
  String storageKeyFor(String key) => '$namespace/$key';

  /// The key of the entry that says [key] was signed out while the old
  /// storage could not delete it. No `/`: never the key of a session.
  String _signedOutKeyFor(String key) =>
      '$keychainService.signed-out:'
      '${sha256.convert(utf8.encode(storageKeyFor(key)))}';

  /// The value of that entry when the copy could not be read: any copy.
  static const String _anyCopy = '*';

  /// The value of that entry for the copy [value]: not the copy itself.
  static String _signedOutMarkOf(String value) =>
      sha256.convert(utf8.encode(value)).toString();

  @override
  Future<String?> read(String key) => _serial(() => _read(key));

  @override
  Future<void> write(String key, String? value) =>
      _serial(() => _write(key, value));

  /// Whether the store can be used in this run: writes a value under a
  /// probe key of its own in this namespace ([probeKey], the process ID and
  /// 8 random hexadecimal digits: `<namespace>/.probe-<pid>-<random>`), reads
  /// it back and deletes it. Each call has its own key, so processes of the
  /// same program that probe at the same time do not read each other's
  /// value.
  ///
  /// Returns false when the write or the read fails with a
  /// [SecureAuthStorageException] whose `isUnavailable` is true. Any other
  /// failure of them is thrown, as is a value that reads back different (a
  /// [SecureAuthStorageException] for `read`): the store is there but
  /// misbehaves, and a fallback would hide that.
  ///
  /// The delete of the probe entry does not decide: when the write and the
  /// read work and only the delete fails (on Linux, a delete that could not
  /// be verified, as in every Flatpak or snap), it returns true. The store is
  /// then the one to use, and a sign-out on it throws.
  ///
  /// False is not a reason to keep the session in a file instead: a session,
  /// or a sign-out not done yet, may be in the store from another run.
  Future<bool> isAvailable() => _serial(() async {
    final SecretStoreProbe probe;
    try {
      probe = await probeSecretStore(
        store,
        accountPrefix: storageKeyFor(probeKey),
      );
    } on SecretStoreProbeException catch (e) {
      throw SecureAuthStorageException(
        platform: _platformName(),
        operation: e.operation,
        cause: e.readBackDiffers
            ? const SecretStoreError(
                function: 'SecureAuthStorage.isAvailable',
                message:
                    'the probe value read back differs from the one written',
              )
            : e.cause,
      );
    }
    if (probe.isAvailable ||
        probe.availability == SecretStoreAvailability.deletesUnverified) {
      return true;
    }
    final SecureAuthStorageException failure = SecureAuthStorageException(
      platform: _platformName(),
      operation: probe.operation!,
      cause: probe.error!,
    );
    if (failure.isUnavailable) {
      return false;
    }
    throw failure;
  });

  Future<T> _serial<T>(Future<T> Function() operation) {
    final Future<T> next = _last.then((_) => operation());
    _last = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  Future<String?> _read(String key) async {
    final String? stored = await _secure(
      'read',
      () => store.read(storageKeyFor(key)),
    );
    final AuthStorage? old = migrateFrom;
    if (stored != null || old == null) {
      return stored;
    }
    return _migrate(old, key);
  }

  Future<void> _write(String key, String? value) async {
    final String account = storageKeyFor(key);
    if (value != null) {
      await _secure('write', () => store.write(account, value));
      return;
    }
    bool deleted = false;
    try {
      await _secure('delete', () => store.delete(account));
      deleted = true;
    } finally {
      // Also when the store failed to delete: a copy in the old storage
      // must not be moved back as the session at a later read.
      final AuthStorage? old = migrateFrom;
      if (old != null && !await _deleteOld(old, key)) {
        // The copy stays: the entry keeps it from being moved back. Nothing
        // there, no entry.
        final String? mark = await _markOfOldCopy(old, key);
        if (mark != null) {
          try {
            await _secure(
              'delete',
              () => store.write(_signedOutKeyFor(key), mark),
            );
          } on SecureAuthStorageException {
            // After a failed delete in the store, that failure is the one
            // thrown.
            if (deleted) {
              rethrow;
            }
          }
        }
      }
    }
  }

  /// What the entry of a sign-out says about the copy the old storage holds:
  /// its hash, [_anyCopy] when it cannot be read (it must not come back
  /// either), null when there is none.
  Future<String?> _markOfOldCopy(AuthStorage old, String key) async {
    try {
      final String? copy = await old.read(key);
      return copy == null ? null : _signedOutMarkOf(copy);
    } on Exception {
      return _anyCopy;
    }
  }

  Future<String?> _migrate(AuthStorage old, String key) async {
    final String? value;
    try {
      value = await old.read(key);
    } on Exception catch (e) {
      _onMigrationIssue(
        SecureAuthStorageMigrationIssue(
          key: key,
          step: MigrationStep.readOld,
          error: e,
        ),
      );
      return null;
    }
    if (value == null) {
      return null;
    }
    final String signedOutKey = _signedOutKeyFor(key);
    final String? signedOut = await _secure(
      'read',
      () => store.read(signedOutKey),
    );
    final String mark = _signedOutMarkOf(value);
    if (signedOut == mark || signedOut == _anyCopy) {
      // This copy was signed out while the old storage could not delete it:
      // it is not moved back, and the delete is tried again.
      if (await _deleteOld(old, key)) {
        await _forget(signedOutKey);
      } else if (signedOut != mark) {
        // From now on the entry is about this copy only.
        try {
          await _secure('write', () => store.write(signedOutKey, mark));
        } on SecureAuthStorageException {
          // It stays about any copy.
        }
      }
      return null;
    }
    final String moved = value;
    final String account = storageKeyFor(key);
    await _secure('write', () => store.write(account, moved));
    final String? back = await _secure('read', () => store.read(account));
    if (back != value) {
      Object? cleanupError;
      try {
        await _secure('delete', () => store.delete(account));
      } on SecureAuthStorageException catch (e) {
        cleanupError = e;
      }
      throw SecureAuthStorageMigrationException(
        key: key,
        cleanupError: cleanupError,
      );
    }
    await _deleteOld(old, key);
    if (signedOut != null) {
      // The entry was about another copy, which is gone: this is a later
      // session.
      await _forget(signedOutKey);
    }
    return value;
  }

  /// Removes the entry of a sign-out. A failure is ignored: the entry only
  /// holds back the copy it names.
  Future<void> _forget(String signedOutKey) async {
    try {
      await _secure('delete', () => store.delete(signedOutKey));
    } on SecureAuthStorageException {
      // Left there.
    }
  }

  /// Whether the old storage deleted the key; a failure is reported.
  Future<bool> _deleteOld(AuthStorage old, String key) async {
    try {
      await old.write(key, null);
      return true;
    } on Exception catch (e) {
      _onMigrationIssue(
        SecureAuthStorageMigrationIssue(
          key: key,
          step: MigrationStep.deleteOld,
          error: e,
        ),
      );
      return false;
    }
  }

  static Future<T> _secure<T>(
    String operation,
    Future<T> Function() call,
  ) async {
    try {
      return await call();
    } on Exception catch (e) {
      throw SecureAuthStorageException(
        platform: _platformName(),
        operation: operation,
        cause: e,
      );
    }
  }

  static String _platformName() =>
      Platform.isMacOS ? 'macOS' : Platform.operatingSystem;

  static void _printIssue(SecureAuthStorageMigrationIssue issue) {
    stderr.writeln('firebase_auth_secure_storage_dart: $issue');
  }
}

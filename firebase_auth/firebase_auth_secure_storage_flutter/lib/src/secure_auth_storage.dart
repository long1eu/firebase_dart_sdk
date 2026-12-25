import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart'
    show AuthStorage;
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'exceptions.dart';
import 'executable_stub.dart' if (dart.library.io) 'executable_io.dart';
import 'keyring_gate.dart';
import 'keyring_gate_stub.dart' if (dart.library.io) 'keyring_gate_io.dart';

/// Receives the failed migration steps that did not fail the operation.
typedef MigrationIssueHandler =
    void Function(SecureAuthStorageMigrationIssue issue);

/// An `AuthStorage` in the secure store of the platform, through
/// `flutter_secure_storage`: the Keychain on iOS and macOS, a Keystore-wrapped
/// key on Android, libsecret on Linux, DPAPI on Windows.
///
/// Each value is stored under `<namespace>/<key>` ([storageKeyFor]). The key
/// that `FirebaseAuth` passes already names the project (its API key) and,
/// in `firebase_auth_dart_platform`, the FlutterFire app name, so one instance
/// can serve every app of the program. The namespace names the program: on
/// desktop the secure store is shared by every program of the user, and
/// without it two programs on this library would read and overwrite each
/// other's sessions. See [defaultNamespace] for what it is made of.
///
/// The constructor does no I/O and calls no plugin: the namespace is worked
/// out, and the store first used, at the first [read] or [write]. A store that
/// is missing or locked fails that call with a [SecureAuthStorageException], so
/// a caller that uses this storage by default can catch it and choose another.
///
/// With [migrateFrom], a read of a key that the secure store does not have
/// moves the session from that storage: it is read there, written to the
/// secure store, read back and compared, and only then deleted there. A write
/// of null (a sign-out) deletes the key from [migrateFrom] too, so that a
/// session the move never reached cannot come back later. Nothing is read from
/// a storage that was not passed.
///
/// When [migrateFrom] cannot delete the key at a sign-out (a read-only
/// directory) and still holds a copy, an entry in the secure store says that this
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
/// * Every exception of the secure store becomes a
///   [SecureAuthStorageException] that names the platform and the remedy. The
///   value is never written anywhere else instead.
/// * The secure store fails while a session is moved: the exception is thrown,
///   and [migrateFrom] is left as it was.
/// * The value read back differs: the copy in the secure store is deleted,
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
/// move cannot overwrite a session written after it started.
///
/// On Linux the plugin calls libsecret on the platform thread, where the root
/// isolate runs: a keyring prompt nobody answers (no keyring yet, or a locked
/// one) would freeze the app, timers and all. So before the first plugin call
/// of the isolate, a gate asks the keyring the same question from a helper
/// isolate ([keyringGateTimeout] at most; one gate per isolate, for every
/// instance): it stores, reads back and deletes an item
/// `<namespace>/.gate-<pid>-<random>`, never a session. The plugin is called
/// only after the gate passed, or found no D-Bus session bus (the plugin then
/// fails at once, as before). Any other answer (a timeout, a locked keyring,
/// a dismissed prompt, no Secret Service, any failure of the gate) fails the
/// call with a [SecureAuthStorageException] whose `isUnavailable` is true
/// (false for a delete) without a plugin call; the next call starts a new gate,
/// except while a gate that timed out still runs, when it fails at once. A
/// read, write or delete waits for the gate alike, so a first read can show
/// the keyring prompt (or wait for the timeout) at the start of an app. Not
/// under `flutter test` (`FLUTTER_TEST`), unless [keyringGateOverride] is set.
///
/// ```dart
/// // firebase_auth_dart_platform: one storage for every FlutterFire app.
/// final SecureAuthStorage storage = SecureAuthStorage();
/// FirebaseAuthDart.use(storageFor: (FirebaseApp app) => storage);
/// ```
class SecureAuthStorage implements AuthStorage {
  /// A storage in [storage], under [namespace].
  ///
  /// * [namespace] prefixes every key; by default [defaultNamespace]. It must
  ///   not be empty. Pass a fixed value (the application ID) when the
  ///   executable path of a desktop app changes between versions.
  /// * [storage] is the `flutter_secure_storage` instance; by default
  ///   [defaultSecureStorage].
  /// * [migrateFrom] is the storage that held the sessions before, for
  ///   example the `FileAuthStorage` at `defaultSessionFile()` of
  ///   `firebase_auth_dart_platform`.
  /// * [onMigrationIssue] receives the failed migration steps that did not
  ///   fail the operation; by default they are printed with [debugPrint].
  SecureAuthStorage({
    String? namespace,
    FlutterSecureStorage? storage,
    this.migrateFrom,
    MigrationIssueHandler? onMigrationIssue,
  }) : _namespace = namespace,
       storage = storage ?? defaultSecureStorage(),
       _onMigrationIssue = onMigrationIssue ?? _printIssue {
    if (namespace != null && namespace.isEmpty) {
      throw ArgumentError.value(namespace, 'namespace', 'must not be empty');
    }
  }

  /// The Keychain service (`kSecAttrService`) of the items on iOS and macOS
  /// in [defaultSecureStorage].
  static const String keychainService = 'firebase_auth_secure_storage';

  /// The namespace of this program when none is given:
  /// `firebase_auth_secure_storage:<app>`, where `<app>` is
  ///
  /// * macOS, Linux and Windows: the first 16 hexadecimal digits of the
  ///   SHA-256 of the absolute path of the running executable
  ///   (`Platform.resolvedExecutable`). Neither Flutter nor the plugin exposes
  ///   the bundle ID or application ID there without another plugin. Moving or
  ///   renaming the program changes it (the users sign in again), and so does
  ///   an installer that puts each version in its own directory (MSIX).
  /// * Android and iOS: `sandbox`. The operating system already keeps the
  ///   store of each app apart, and the executable path cannot serve: it is
  ///   the same for every Android app, and on iOS it changes at every update.
  /// * The web: `web` (the browser keeps each origin apart).
  ///
  /// Stable from one start to the next, never random, and the same for every
  /// instance in the program.
  static String defaultNamespace() =>
      namespaceFor(platform: _platformName(), executable: executablePath());

  /// The default namespace on [platform] (the name of a [TargetPlatform], or
  /// `web`) for the program at [executable].
  ///
  /// The desktop branch is shared with `SecureAuthStorage.namespaceFor` of
  /// `firebase_auth_secure_storage_dart`, whose unit tests pin the values
  /// (group "stored layout (pinned)"); change both or neither.
  @visibleForTesting
  static String namespaceFor({required String platform, String? executable}) {
    final String app = switch (platform) {
      'macOS' || 'linux' || 'windows' =>
        sha256
            .convert(utf8.encode(executable ?? ''))
            .toString()
            .substring(0, 16),
      'web' => 'web',
      _ => 'sandbox',
    };
    return '$keychainService:$app';
  }

  /// The `flutter_secure_storage` instance used when none is given.
  ///
  /// The plugin's defaults, except on iOS and macOS, where [keychainService]
  /// is the Keychain service of the items, and macOS, where the
  /// data-protection keychain is selected explicitly
  /// (`usesDataProtectionKeychain: true`, also the plugin's default). That
  /// keychain needs the `keychain-access-groups` entitlement and so a signed
  /// app; see the README for unsigned builds. Creating it does no I/O.
  static FlutterSecureStorage defaultSecureStorage() =>
      const FlutterSecureStorage(
        iOptions: IOSOptions(accountName: keychainService),
        mOptions: MacOsOptions(
          accountName: keychainService,
          usesDataProtectionKeychain: true,
        ),
      );

  /// How long the first storage call of the isolate waits for the keyring
  /// gate of Linux. Tests shorten it.
  @visibleForTesting
  static Duration keyringGateTimeout = const Duration(seconds: 60);

  /// Replaces the keyring gate of Linux in tests: on Linux (also under
  /// `flutter test`, where the real gate does not run) every instance waits
  /// for it before its first plugin call. Null: the real gate. Call
  /// [resetKeyringGateForTesting] between tests.
  @visibleForTesting
  static KeyringGate? keyringGateOverride;

  /// Forgets the answer and the run of the keyring gate of this isolate.
  @visibleForTesting
  static void resetKeyringGateForTesting() => resetKeyringGate();

  final String? _namespace;

  /// The prefix of every key in the secure store: the one given, or
  /// [defaultNamespace], worked out at first use.
  late final String namespace = _namespace ?? defaultNamespace();

  /// The secure store.
  final FlutterSecureStorage storage;

  /// Where the sessions were kept before; null when there is nothing to move.
  final AuthStorage? migrateFrom;

  final MigrationIssueHandler _onMigrationIssue;

  Future<void> _last = Future<void>.value();

  /// The key under which the session of [key] is kept in the secure store.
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

  Future<T> _serial<T>(Future<T> Function() operation) {
    final Future<T> next = _last.then((_) => operation());
    _last = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  Future<String?> _read(String key) async {
    final String? stored = await _secure(
      'read',
      () => storage.read(key: storageKeyFor(key)),
    );
    final AuthStorage? old = migrateFrom;
    if (stored != null || old == null) {
      return stored;
    }
    return _migrate(old, key);
  }

  Future<void> _write(String key, String? value) async {
    if (value != null) {
      await _secure(
        'write',
        () => storage.write(key: storageKeyFor(key), value: value),
      );
      return;
    }
    bool deleted = false;
    try {
      await _secure(
        'delete',
        () => storage.write(key: storageKeyFor(key), value: null),
      );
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
              () => storage.write(key: _signedOutKeyFor(key), value: mark),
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
      () => storage.read(key: signedOutKey),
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
          await _secure(
            'write',
            () => storage.write(key: signedOutKey, value: mark),
          );
        } on SecureAuthStorageException {
          // It stays about any copy.
        }
      }
      return null;
    }
    final String storageKey = storageKeyFor(key);
    await _secure('write', () => storage.write(key: storageKey, value: value));
    final String? back = await _secure(
      'read',
      () => storage.read(key: storageKey),
    );
    if (back != value) {
      Object? cleanupError;
      try {
        await _secure('delete', () => storage.delete(key: storageKey));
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
      await _secure('delete', () => storage.delete(key: signedOutKey));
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

  Future<T> _secure<T>(String operation, Future<T> Function() call) async {
    final KeyringGateException? refused = await _keyringGate();
    if (refused != null) {
      throw SecureAuthStorageException(
        platform: _platformName(),
        operation: operation,
        cause: refused,
      );
    }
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

  /// The keyring gate of Linux: null when the plugin may be called.
  Future<KeyringGateException?> _keyringGate() {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.linux) {
      return Future<KeyringGateException?>.value();
    }
    final KeyringGate? gate = keyringGateFor(
      override: keyringGateOverride,
      underFlutterTest: runningUnderFlutterTest(),
      real: probeKeyring,
    );
    if (gate == null) {
      return Future<KeyringGateException?>.value();
    }
    return passKeyringGate(
      gate,
      accountPrefix: '$namespace/.gate',
      timeout: keyringGateTimeout,
    );
  }

  static String _platformName() => kIsWeb ? 'web' : defaultTargetPlatform.name;

  static void _printIssue(SecureAuthStorageMigrationIssue issue) {
    debugPrint('firebase_auth_secure_storage_flutter: $issue');
  }
}

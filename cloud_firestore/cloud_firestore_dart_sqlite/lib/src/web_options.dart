import 'defaults.dart';

/// The browser settings of `sqliteOpener(web: ...)`. The Dart VM and Flutter
/// ignore them.
///
/// ```dart
/// sqliteOpener(
///   web: SqliteWebOptions(opfsWorker: Uri.parse(setupWebOpfsWorker)),
/// );
/// ```
final class SqliteWebOptions {
  /// Browser settings; each one left out has the default that its field names.
  const SqliteWebOptions({
    this.sqlite3Wasm,
    this.opfsWorker,
    this.storagePrefix = defaultStoragePrefix,
    this.lockTimeout = defaultLockTimeout,
    this.acceptIndexedDbWriteLoss = false,
  });

  /// The URL of the `sqlite3.wasm` build of the `sqlite3` package version the
  /// app resolves, fetched on the first open; null is [defaultSqlite3Wasm],
  /// next to the page.
  final Uri? sqlite3Wasm;

  /// The URL of the OPFS worker compiled to JavaScript
  /// (`dart run cloud_firestore_dart_sqlite:setup_web` writes
  /// [setupWebOpfsWorker]). Null, or a browser without synchronous OPFS access
  /// in workers, keeps the database in IndexedDB. The first OPFS open of a
  /// cache that is in IndexedDB moves it to OPFS.
  final Uri? opfsWorker;

  /// The prefix of the IndexedDB databases and OPFS directories
  /// (`<prefix>/<database name>`) and of the Web Locks.
  final String storagePrefix;

  /// How long an open waits for a cache that is open elsewhere: long enough
  /// for a page that was just reloaded to be gone, short for a second tab.
  /// After it the open fails with a `FirestoreException` with the code
  /// `failed-precondition` whose `cause` is a `SqliteCacheLockedException`.
  final Duration lockTimeout;

  /// Whether to open the IndexedDB storage with `sqlite3` 3.4.0 to 3.5.2
  /// anyway. When false the open fails there with a
  /// `SqliteWebSetupException`: the IndexedDB file system of those versions
  /// can lose a write that the cache reported as stored when the tab is
  /// closed or crashes a moment later. Pin another `sqlite3` instead (the
  /// exception says which), or use [opfsWorker].
  final bool acceptIndexedDbWriteLoss;

  @override
  bool operator ==(Object other) =>
      other is SqliteWebOptions &&
      other.sqlite3Wasm == sqlite3Wasm &&
      other.opfsWorker == opfsWorker &&
      other.storagePrefix == storagePrefix &&
      other.lockTimeout == lockTimeout &&
      other.acceptIndexedDbWriteLoss == acceptIndexedDbWriteLoss;

  @override
  int get hashCode => Object.hash(
    sqlite3Wasm,
    opfsWorker,
    storagePrefix,
    lockTimeout,
    acceptIndexedDbWriteLoss,
  );

  @override
  String toString() =>
      'SqliteWebOptions(sqlite3Wasm: $sqlite3Wasm, opfsWorker: $opfsWorker, '
      'storagePrefix: $storagePrefix, lockTimeout: $lockTimeout, '
      'acceptIndexedDbWriteLoss: $acceptIndexedDbWriteLoss)';
}

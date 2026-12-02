/// The SQLite offline cache of `cloud_firestore_dart`: one [sqliteOpener] for
/// the Dart VM, Flutter and the browser.
///
/// ```dart
/// final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(
///   app: app,
///   // The VM and Flutter: SQLite files in this directory.
///   openDatabase: sqliteOpener(directory: '/path/to/cache'),
///   // A browser: sqliteOpener(), with sqlite3.wasm next to the page, or
///   // sqliteOpener(web: SqliteWebOptions(...)).
/// );
/// ```
library;

import 'package:cloud_firestore_dart/cloud_firestore_dart.dart';

import 'src/defaults.dart';
import 'src/opener_stub.dart'
    if (dart.library.io) 'src/opener_io.dart'
    if (dart.library.js_interop) 'src/opener_web.dart';
import 'src/sqlite_cache_exception.dart';
import 'src/web_options.dart';

export 'src/defaults.dart'
    show defaultSqlite3Wasm, defaultStoragePrefix, setupWebOpfsWorker;
export 'src/memory_fallback.dart' show openWithMemoryFallback;
export 'src/sqlite_cache_exception.dart'
    show
        SqliteCacheException,
        SqliteCacheLockedException,
        SqliteOpfsException,
        SqliteWebSetupException,
        SqliteWebSetupProblem;
export 'src/web_options.dart' show SqliteWebOptions;

/// Returns the [OpenDatabase] of this platform, for
/// `FirebaseFirestore.instanceFor(openDatabase: ...)`.
///
/// The same call compiles everywhere; each platform reads its own arguments
/// and ignores the others.
///
/// **The Dart VM and Flutter** (`dart:io`): one SQLite file per app and
/// database, `<directory>/<name>.db`, through `package:sqlite3`.
///
/// * [directory] is required here (an [ArgumentError] otherwise). In Flutter
///   use a directory from `path_provider`, for example
///   `getApplicationSupportDirectory()`. It is created when missing.
/// * [pageCacheBytes] sets SQLite's page cache of the connection
///   (`PRAGMA cache_size`, rounded up to whole KiB); SQLite's default is
///   2 MB. It must be positive (an [ArgumentError] otherwise).
///
/// **A browser** (`dart:js_interop`): SQLite compiled to WebAssembly, with the
/// database in IndexedDB, or in the origin private file system (OPFS) when
/// [SqliteWebOptions.opfsWorker] is given and the browser supports it.
/// Supported in Chrome; other browsers are untested. [web] holds the settings
/// (default: `const SqliteWebOptions()`).
///
/// A `sqlite3.wasm` that is missing, or the build of another `sqlite3`
/// version than the one the app resolves, fails the open with a
/// [SqliteWebSetupException] that says so. A cache that another tab has fails
/// it with a `FirestoreException` (`failed-precondition`) whose `cause` is a
/// [SqliteCacheLockedException] (see `openWithMemoryFallback`).
///
/// Relative URLs are resolved against the page. `FirebaseFirestore.clearPersistence`
/// deletes the file, the IndexedDB database or the OPFS directory.
///
/// The `FirebaseFirestore` that receives the returned opener owns the database
/// it opens: `terminate()` closes it. Terminate the instance before clearing
/// its persistence or deleting the directory.
///
/// **The flat form.** [pageCacheMb] (whole MB) is the older spelling of
/// [pageCacheBytes], and [sqlite3Wasm], [opfsWorker], [storagePrefix],
/// [lockTimeout] and [acceptIndexedDbWriteLoss] are the fields of
/// [SqliteWebOptions] passed one by one. They keep working; prefer
/// [pageCacheBytes] and [web] in new code. Passing [web] together with one of
/// them, or [pageCacheBytes] together with [pageCacheMb], is an
/// [ArgumentError].
OpenDatabase sqliteOpener({
  String? directory,
  int? pageCacheBytes,
  SqliteWebOptions? web,
  int? pageCacheMb,
  Uri? sqlite3Wasm,
  Uri? opfsWorker,
  String? storagePrefix,
  Duration? lockTimeout,
  bool? acceptIndexedDbWriteLoss,
}) {
  if (pageCacheBytes != null && pageCacheMb != null) {
    throw ArgumentError.value(
      pageCacheMb,
      'pageCacheMb',
      'is the older spelling of pageCacheBytes: pass one of them',
    );
  }
  if (pageCacheBytes != null && pageCacheBytes <= 0) {
    throw ArgumentError.value(
      pageCacheBytes,
      'pageCacheBytes',
      'must be a positive number of bytes',
    );
  }
  final bool flatWeb =
      sqlite3Wasm != null ||
      opfsWorker != null ||
      storagePrefix != null ||
      lockTimeout != null ||
      acceptIndexedDbWriteLoss != null;
  if (web != null && flatWeb) {
    throw ArgumentError.value(
      web,
      'web',
      'replaces sqlite3Wasm, opfsWorker, storagePrefix, lockTimeout and '
          'acceptIndexedDbWriteLoss: pass them in SqliteWebOptions instead',
    );
  }
  return platformSqliteOpener(
    directory: directory,
    pageCacheKib: pageCacheBytes != null
        ? (pageCacheBytes + 1023) ~/ 1024
        : pageCacheMb == null
        ? null
        : pageCacheMb * 1024,
    web:
        web ??
        SqliteWebOptions(
          sqlite3Wasm: sqlite3Wasm,
          opfsWorker: opfsWorker,
          storagePrefix: storagePrefix ?? defaultStoragePrefix,
          lockTimeout: lockTimeout ?? defaultLockTimeout,
          acceptIndexedDbWriteLoss: acceptIndexedDbWriteLoss ?? false,
        ),
  );
}

/// Returns an [OpenDatabase] that keeps each database in SQLite in memory, on
/// the Dart VM and Flutter: nothing is written to disk, and the cache is gone
/// when the instance terminates. For a fallback when the files of
/// [sqliteOpener] cannot be used (for example a read-only disk); with no
/// such need, create the instance without `openDatabase` instead.
///
/// Throws an [UnsupportedError] in a browser.
OpenDatabase sqliteMemoryOpener() => platformSqliteMemoryOpener();

import 'package:cloud_firestore_dart/cloud_firestore_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';

import 'sqlite_cache_exception.dart';

/// Creates the instance with the persistent cache of [openDatabase], or with a
/// memory cache when that cache can't be used here because another client
/// has it (in a browser: another tab).
///
/// `FirebaseFirestore.instanceFor` returns at once and opens the cache in the
/// background, so the error of a cache that can't be opened comes from the
/// first operation, not from `instanceFor`. This waits for a first operation
/// that only reads the cache (looking up a named query that does not exist).
/// When the cache is locked (a `FirestoreException` whose `cause` is a
/// [SqliteCacheLockedException]) it terminates that instance (which frees the
/// app for a new one) and creates one with a memory cache. Every other error
/// is rethrown.
///
/// Until the next breaking release a `failed-precondition` without a
/// [SqliteCacheException] cause falls back too, as before: the lock error of
/// an `openDatabase` other than `sqliteOpener`. A `failed-precondition` whose
/// cause is another [SqliteCacheException] is rethrown.
///
/// That includes a [SqliteWebSetupException] (a `sqlite3` version that can
/// lose acknowledged writes in IndexedDB, or a `sqlite3.wasm` of another
/// version): a mistake of the build, which a memory cache would hide in
/// every tab. To fall back anyway, catch it and create the instance without
/// `openDatabase`; the instance that failed is not terminated by this
/// function, so terminate it first (`FirebaseFirestore.instanceFor` with the
/// same app returns it).
///
/// ```dart
/// final FirebaseFirestore firestore = await openWithMemoryFallback(
///   app: app,
///   openDatabase: sqliteOpener(),
/// );
/// // Null with the memory cache.
/// print(firestore.persistentCacheIndexManager != null);
/// ```
Future<FirebaseFirestore> openWithMemoryFallback({
  required FirebaseApp app,
  required OpenDatabase openDatabase,
  Settings? settings,
}) async {
  final FirebaseFirestore persistent = FirebaseFirestore.instanceFor(
    app: app,
    openDatabase: openDatabase,
    settings: settings,
  );
  try {
    await persistent.namedQuery('openWithMemoryFallback');
    return persistent;
  } on FirestoreException catch (e) {
    if (!_isLocked(e)) {
      rethrow;
    }
    await persistent.terminate();
    return FirebaseFirestore.instanceFor(
      app: app,
      settings: (settings ?? Settings()).copyWith(
        cacheSettings: const MemoryCacheSettings(),
      ),
    );
  }
}

bool _isLocked(FirestoreException e) {
  final Object? cause = e.cause;
  if (cause is SqliteCacheException) {
    return cause is SqliteCacheLockedException;
  }
  // The lock error of another opener; removed in the next breaking release.
  return e.errorCode == FirestoreErrorCode.failedPrecondition;
}

// The two public functions of the package.

import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';
import 'package:firebase_data_connect_dart_sqlite/src/cache_files.dart';
import 'package:firebase_data_connect_dart_sqlite/src/sqlite_cache_store.dart';

/// A cache store in SQLite files in [directory], for `CacheSettings.store`.
///
/// Nothing is opened or created here; the client opens one file per app, project, connector,
/// server address and user when it first reads or writes the cache. [directory] must belong to
/// the app alone: it is created with mode 0700 when it is missing, and on macOS and Linux a
/// directory that its group or others can write to is not used. A directory or file that is a
/// link is not used on any platform. When a file cannot be used safely, the `DataConnect`
/// instance logs one warning and runs without a cache.
///
/// A file is named by hashes: no app name, project, connector or user id is in a path. The
/// default size bound of one user's file is 64 MiB (`CacheSettings.maxSizeBytes`).
///
/// Throws an [ArgumentError] when [directory] is empty.
CacheStore sqliteCacheStore(String directory) => SqliteCacheStore(directory);

/// Deletes every cache file in [directory]: those of every app, connector and user. No
/// `DataConnect` instance is needed; one that is running on a file loses it (on Windows the
/// file of a running instance cannot be deleted).
///
/// Only regular files directly in [directory] whose whole name is
/// `fdc-<32 hex>-<32 hex or "none">.sqlite`, and their `-wal`, `-shm` and `-journal` files, are
/// deleted. Other files, directories and links are left alone, and nothing happens when
/// [directory] is missing or is a link.
///
/// Throws a [CacheStoreException] when a file could not be deleted.
Future<void> clearSqliteCache(String directory) async {
  final int failures = CacheFiles.deleteMatching(
    directory,
    CacheFiles.anyScope.hasMatch,
  );
  if (failures > 0) {
    throw CacheStoreException('$failures cache files could not be deleted');
  }
}

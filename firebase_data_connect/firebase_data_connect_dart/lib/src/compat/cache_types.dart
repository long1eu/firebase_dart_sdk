// The cache value types of FlutterFire firebase_data_connect 0.4.2 (commit 6a80b1b),
// lib/src/cache/cache_data_types.dart. Apache License 2.0; see NOTICE. They are mapped onto the
// cache of the core client (lib/src/cache/).

import 'package:firebase_data_connect_dart/src/environment_stub.dart'
    if (dart.library.io) 'package:firebase_data_connect_dart/src/environment_io.dart';

/// Where the cache keeps its results.
enum CacheStorage {
  /// On disk, in the store set as `FirebaseDataConnect.persistentCacheStore`. Without one the
  /// cache is in memory, with one warning.
  persistent,

  /// In memory.
  memory,
}

/// Cache settings: a client made with them caches whole query results (the core client's
/// cache; see its `CacheSettings`).
class CacheSettings {
  const CacheSettings._internal({required this.storage, required this.maxAge});

  /// Settings with [storage] (by default [CacheStorage.memory] on the web and
  /// [CacheStorage.persistent] elsewhere) and [maxAge].
  factory CacheSettings({
    CacheStorage? storage,
    Duration maxAge = Duration.zero,
  }) {
    return CacheSettings._internal(
      storage:
          storage ?? (isWeb ? CacheStorage.memory : CacheStorage.persistent),
      maxAge: maxAge,
    );
  }

  /// Where the results are kept.
  final CacheStorage storage;

  /// How long a result answers [QueryFetchPolicy.preferCache] before it is fetched again. A
  /// result of an earlier run of the program is never fresh.
  final Duration maxAge;
}

/// Where a query is answered from. On a client without cache settings, [preferCache] and
/// [serverOnly] go to the server and [cacheOnly] fails with `DataConnectErrorCode.cacheMiss`.
enum QueryFetchPolicy {
  /// The cache when it holds a fresh result, else the server; a server failure is thrown.
  preferCache,

  /// Only the cache, however old its result; `cacheMiss` without one.
  cacheOnly,

  /// Only the server; the result is written to the cache.
  serverOnly,
}

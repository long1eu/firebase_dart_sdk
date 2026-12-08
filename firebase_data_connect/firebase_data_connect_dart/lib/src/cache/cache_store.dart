/// The cache vocabulary of the core library and the seam a store package implements.
library;

import 'package:meta/meta.dart';

/// Where `QueryRef.execute` takes its result from.
///
/// Without a cache (`DataConnect(cache: null)`, the default) [preferCache] and [serverOnly] ask
/// the server and [cacheOnly] fails with `cache-miss`.
enum FetchPolicy {
  /// The cache when it holds a fresh result (see [CacheSettings.maxAge]), else the server. When
  /// the server fails, the call fails: a result that is no longer fresh is not returned.
  preferCache,

  /// Only the cache: any result it holds, however old, else `cache-miss`. Never a request.
  cacheOnly,

  /// Only the server. The result is written to the cache.
  serverOnly,
}

/// Where the data of a `QueryResult` came from.
enum DataSource {
  /// From the cache of this instance: no request was made for it.
  cache,

  /// From the server.
  server,
}

/// The query cache of one `DataConnect` instance.
///
/// The cache keeps whole results, one per query and variables, for the user they were fetched
/// for. A result is kept only for the user who was signed in when its request started, and the
/// results of a user are deleted when that user signs out or another one signs in.
///
/// ```dart
/// const CacheSettings settings = CacheSettings(maxAge: Duration(minutes: 5));
/// ```
@immutable
final class CacheSettings {
  /// Settings with [maxAge], [maxSizeBytes] and [store]. They are checked when a `DataConnect`
  /// is made with them.
  const CacheSettings({
    this.maxAge = Duration.zero,
    this.maxSizeBytes,
    this.store,
  });

  /// The smallest [maxSizeBytes]: 1 MiB.
  static const int smallestMaxSizeBytes = 1024 * 1024;

  /// The largest [maxSizeBytes]: 1 GiB.
  static const int largestMaxSizeBytes = 1024 * 1024 * 1024;

  /// How long a result answers [FetchPolicy.preferCache] without a request, counted from the
  /// arrival of its response on a monotonic clock and on the clock of the device; the larger
  /// age counts.
  ///
  /// Zero (the default) means never: every `preferCache` asks the server, and the cache serves
  /// [FetchPolicy.cacheOnly] and the first event of `subscribe()`. A result also stops being
  /// fresh when this instance sends a mutation, when the Auth token changes, and when the
  /// instance is closed: a result of an earlier run of the program is never fresh. A negative
  /// value is an [ArgumentError] of the `DataConnect` constructor.
  final Duration maxAge;

  /// The most text the cache of one user keeps, in UTF-16 code units of JSON; the results
  /// fetched longest ago are removed first, and one result larger than a quarter of it is not
  /// kept.
  ///
  /// Null means the default of the store: 16 MiB in memory. Outside
  /// [smallestMaxSizeBytes] to [largestMaxSizeBytes] it is an [ArgumentError] of the
  /// `DataConnect` constructor.
  final int? maxSizeBytes;

  /// Where the results are kept; null means in memory, for the life of the instance.
  ///
  /// `package:firebase_data_connect_dart_sqlite` has a store in SQLite files.
  final CacheStore? store;
}

/// Where a cache keeps its results: the seam between `DataConnect` and a storage package.
///
/// A store holds partitions. A partition is the data of one identity: one scope (app, project,
/// connector and server address, as [open] receives it hashed) and one user, or nobody. The
/// client asks for one partition at a time and never for the data of two identities through one
/// object.
///
/// The keys are lowercase hexadecimal SHA-256 digests (64 characters): no app name, project,
/// user id, operation name or variable reaches a store in clear text. Every method is
/// synchronous and may throw; the client then goes on without that read or write, and without a
/// cache after an [open] that threw.
abstract interface class CacheStore {
  /// The size bound of a partition when [CacheSettings.maxSizeBytes] is null.
  int get defaultMaxSizeBytes;

  /// Opens the partition of the scope [scopeKey] for the user [userKey], or for nobody when it
  /// is null, creating it empty when it does not exist. [maxSizeBytes] is its size bound.
  ///
  /// Throws when the partition cannot be opened safely; a [CacheStoreException] says why in
  /// text that is safe to log.
  CachePartition open({
    required String scopeKey,
    required String? userKey,
    required int maxSizeBytes,
  });

  /// Deletes the partitions of every user of [scopeKey] except [keepUserKey]; of every user
  /// when it is null. The partition of nobody stays.
  void deleteOthers({required String scopeKey, required String? keepUserKey});

  /// Deletes every partition of [scopeKey], the partition of nobody included.
  void deleteAll(String scopeKey);
}

/// The cached results of one identity, opened by [CacheStore.open].
///
/// It has no method that names a user: what it holds is one identity's.
abstract interface class CachePartition {
  /// The entry stored under [key], or null.
  CacheEntry? read(String key);

  /// Stores [entry] under [key], replacing what is there, and removes the entries fetched
  /// longest ago ([CacheEntry.fetchedAtMs]) while the partition is larger than its bound, in
  /// one transaction. Returns the keys of the entries it removed.
  List<String> write(String key, CacheEntry entry);

  /// Removes the entry under [key], if any.
  void delete(String key);

  /// Removes every entry.
  void clear();

  /// Releases the partition and keeps its data. The object is not used afterwards.
  void close();

  /// Releases the partition and deletes its data, on disk too. The object is not used
  /// afterwards.
  void destroy();
}

/// One cached result.
@immutable
final class CacheEntry {
  /// An entry with [dataJson], fetched at [fetchedAtMs], written as [writeId].
  const CacheEntry({
    required this.dataJson,
    required this.fetchedAtMs,
    required this.writeId,
  });

  /// The `data` of the response as JSON text.
  final String dataJson;

  /// When the response arrived, in milliseconds since the epoch by the device's clock. It
  /// orders the removal of old entries and is shown as `QueryResult.fetchTime`; it never makes
  /// an entry fresh.
  final int fetchedAtMs;

  /// A random text the writer chose for this write. The client that wrote an entry recognises
  /// it by this, so an entry another process stored under the same key is not taken for its own.
  final String writeId;

  /// The size of the entry for the bound of its partition: the length of [dataJson].
  int get sizeBytes => dataJson.length;
}

/// Why a [CacheStore] could not open or change a partition.
final class CacheStoreException implements Exception {
  /// An exception with [reason], which must hold no path, user id, operation name or data: the
  /// client logs it.
  const CacheStoreException(this.reason);

  /// What failed, in fixed text.
  final String reason;

  @override
  String toString() => 'CacheStoreException: $reason';
}

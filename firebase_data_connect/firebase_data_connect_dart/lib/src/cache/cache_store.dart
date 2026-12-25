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
/// The cache keeps one result per query and variables, for the user they were fetched for. When
/// a response names its entities (`extensions.dataConnect`), they are stored once per user and
/// shared by the results that contain them, so a result shows the newest value of each. A result is kept only for the user who was signed in when its request started, and the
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

/// The cached results of one identity, opened by [CacheStore.open], and the entities they
/// contain.
///
/// It has no method that names a user: what it holds is one identity's. An entity is the plain
/// scalars (texts, numbers, bools and nulls) of one object of the service, stored under a key (the SHA-256 of its id) as a JSON object; an
/// entry refers to the entities it was written with, and an entity no entry refers to is removed.
abstract interface class CachePartition {
  /// The entry stored under [key], or null.
  CacheEntry? read(String key);

  /// The stored entities under [keys], by key; a key without an entity is left out.
  Map<String, StoredEntity> readEntities(List<String> keys);

  /// Stores [entry] under [key], replacing what is there, in one transaction:
  ///
  /// - merges each of [entities] (fields by entity key) into the stored entity of its key, field
  ///   by field, the new values over the old, records [CacheEntry.writeId] of [entry] as the
  ///   entity's `writeId`, and makes [key] refer to exactly these entities. An entity whose stored
  ///   `writeId` is not the one [ownWriteIds] gives for its key (the caller's last write of it)
  ///   is replaced by the new fields instead: another writer wrote it since, and none of its
  ///   fields may pass for the caller's. A key [ownWriteIds] does not name is merged;
  /// - removes the entries fetched longest ago ([CacheEntry.fetchedAtMs]), never [key], while
  ///   the entries and entities together are larger than the bound, and every entity no entry
  ///   refers to any more.
  ///
  /// Returns the keys of the entries and of the entities it removed, and of the other entries
  /// that refer to one of [entities] (their data changed).
  CacheWriteResult write(
    String key,
    CacheEntry entry, {
    Map<String, Map<String, Object?>> entities,
    Map<String, String> ownWriteIds,
  });

  /// Removes the entry under [key], if any, and the entities only it referred to; returns the
  /// keys of those entities.
  List<String> delete(String key);

  /// Removes every entry and every entity.
  void clear();

  /// Releases the partition and keeps its data. The object is not used afterwards.
  void close();

  /// Releases the partition and deletes its data, on disk too. The object is not used
  /// afterwards.
  void destroy();
}

/// What [CachePartition.write] removed and changed.
typedef CacheWriteResult = ({
  /// The entries removed to keep the bound.
  List<String> removed,

  /// The entities removed because no entry refers to them any more.
  List<String> removedEntities,

  /// The other entries that refer to an entity the write merged into.
  List<String> changed,
});

/// One stored entity: its fields as a JSON object text, and the [CacheEntry.writeId] of the
/// write that last merged into it.
typedef StoredEntity = ({String json, String writeId});

/// One cached result.
@immutable
final class CacheEntry {
  /// An entry with [dataJson] and [refsJson], fetched at [fetchedAtMs], written as [writeId].
  const CacheEntry({
    required this.dataJson,
    required this.fetchedAtMs,
    required this.writeId,
    this.refsJson,
  });

  /// The `data` of the response as JSON text; with [refsJson], with null for each value that is
  /// stored in an entity.
  final String dataJson;

  /// Which objects of [dataJson] are entities, as JSON text written by the client; null for a
  /// result stored whole.
  final String? refsJson;

  /// When the response arrived, in milliseconds since the epoch by the device's clock. It
  /// orders the removal of old entries and is shown as `QueryResult.fetchTime`; it never makes
  /// an entry fresh.
  final int fetchedAtMs;

  /// A random text the writer chose for this write, unique across instances and processes. The
  /// client that wrote an entry recognises it by this, so an entry another process stored under
  /// the same key is not taken for its own; the entities of the write carry it too.
  final String writeId;

  /// The size of the entry for the bound of its partition: the length of [dataJson] and
  /// [refsJson]. Each entity counts once more, with the length of its text.
  int get sizeBytes => dataJson.length + (refsJson?.length ?? 0);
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

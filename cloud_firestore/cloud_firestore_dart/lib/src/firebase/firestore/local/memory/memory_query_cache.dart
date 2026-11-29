// File created by
// Lung Razvan <long1eu>
// on 21/09/2018

part of 'memory_persistence.dart';

/// An implementation of the [QueryCache] protocol that merely keeps queries in memory, suitable for online only clients
/// with persistence disabled.
class MemoryQueryCache implements QueryCache {
  /// Creates an empty cache; its targets are lost when the process ends.
  MemoryQueryCache(this.persistence);

  /// Maps a target to the data about that target.
  final Map<Target, QueryData> queries = <Target, QueryData>{};

  /// A ordered bidirectional mapping between documents and the remote target ids.
  final ReferenceSet references = ReferenceSet();

  /// The highest numbered target id encountered.
  @override
  int highestTargetId = 0;

  /// The last received snapshot version.
  @override
  SnapshotVersion lastRemoteSnapshotVersion = SnapshotVersion.none;

  /// The highest listen sequence number of any target that was stored; 0 when none was.
  int highestSequenceNumber = 0;

  /// The persistence this cache belongs to; its reference delegate is told when targets add or remove documents.
  final MemoryPersistence persistence;

  @override
  int get targetCount => queries.length;

  @override
  Future<void> forEachTarget(Consumer<QueryData> consumer) async {
    queries.values.forEach(consumer);
  }

  @override
  int get highestListenSequenceNumber => highestSequenceNumber;

  @override
  Future<void> setLastRemoteSnapshotVersion(
    SnapshotVersion snapshotVersion,
  ) async {
    lastRemoteSnapshotVersion = snapshotVersion;
  }

  // Query tracking

  @override
  Future<void> addQueryData(QueryData queryData) async {
    queries[queryData.target] = queryData;
    final int targetId = queryData.targetId;
    if (targetId > highestTargetId) {
      highestTargetId = targetId;
    }
    if (queryData.sequenceNumber > highestSequenceNumber) {
      highestSequenceNumber = queryData.sequenceNumber;
    }
  }

  @override
  Future<void> updateQueryData(QueryData queryData) async {
    // Memory persistence doesn't need to do anything different between add and remove.
    return addQueryData(queryData);
  }

  @override
  Future<void> removeQueryData(QueryData queryData) async {
    queries.remove(queryData.target);
    references.removeReferencesForId(queryData.targetId);
  }

  /// Drops any targets with sequence number less than or equal to the upper bound, excepting those present in
  /// [activeTargetIds]. Document associations for the removed targets are also removed.
  int removeQueries(int upperBound, Set<int> activeTargetIds) {
    int removed = 0;
    queries.removeWhere((Target target, QueryData queryData) {
      final int targetId = queryData.targetId;
      final int sequenceNumber = queryData.sequenceNumber;

      if (sequenceNumber <= upperBound && !activeTargetIds.contains(targetId)) {
        _removeMatchingKeysForTargetId(targetId);
        removed++;
        return true;
      }
      return false;
    });

    return removed;
  }

  @override
  Future<QueryData?> getQueryData(Target target) async => queries[target];

  // Reference tracking

  @override
  Future<void> addMatchingKeys(
    ImmutableSortedSet<DocumentKey> keys,
    int targetId,
  ) async {
    references.addReferences(keys, targetId);
    final ReferenceDelegate referenceDelegate = persistence.referenceDelegate;

    for (final DocumentKey key in keys) {
      await referenceDelegate.addReference(key);
    }
  }

  @override
  Future<void> removeMatchingKeys(
    ImmutableSortedSet<DocumentKey> keys,
    int targetId,
  ) async {
    references.removeReferences(keys, targetId);
    final ReferenceDelegate referenceDelegate = persistence.referenceDelegate;

    for (final DocumentKey key in keys) {
      await referenceDelegate.removeReference(key);
    }
  }

  @override
  Future<void> removeMatchingKeysForTargetId(int targetId) async {
    _removeMatchingKeysForTargetId(targetId);
  }

  void _removeMatchingKeysForTargetId(int targetId) {
    references.removeReferencesForId(targetId);
  }

  @override
  Future<ImmutableSortedSet<DocumentKey>> getMatchingKeysForTargetId(
    int targetId,
  ) async {
    return references.referencesForId(targetId);
  }

  @override
  Future<bool> containsKey(DocumentKey key) async =>
      references.containsKey(key);

  /// Returns the size in bytes of all the stored targets once encoded by [serializer].
  int getByteSize(LocalSerializer serializer) {
    int count = 0;
    for (final QueryData value in queries.values) {
      count += serializer.encodeQueryData(value).writeToBuffer().length;
    }
    return count;
  }
}

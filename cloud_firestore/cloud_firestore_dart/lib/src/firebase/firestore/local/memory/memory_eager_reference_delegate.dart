// File created by
// Lung Razvan <long1eu>
// on 20/09/2018

part of 'memory_persistence.dart';

/// Provides eager garbage collection for [MemoryPersistence].
class MemoryEagerReferenceDelegate implements ReferenceDelegate {
  /// Creates the delegate; it removes documents from the caches of [persistence] when a transaction commits.
  MemoryEagerReferenceDelegate(this.persistence);

  /// The persistence whose remote document cache is cleaned; the delegate reads its query cache and mutation queues to
  /// decide whether a document is still referenced.
  final MemoryPersistence persistence;

  /// The documents that may have lost their last reference during the running transaction. When it commits, each one is
  /// checked again and only those that are no longer referenced are removed; null outside a transaction.
  Set<DocumentKey>? orphanedDocuments;

  /// The documents that are in memory (referenced by active views) and so are never removed; set by the local store.
  @override
  ReferenceSet? inMemoryPins;

  @override
  int get currentSequenceNumber => ListenSequence.invalid;

  @override
  Future<void> addReference(DocumentKey key) async {
    orphanedDocuments!.remove(key);
  }

  @override
  Future<void> removeReference(DocumentKey key) async {
    orphanedDocuments!.add(key);
  }

  @override
  Future<void> removeMutationReference(DocumentKey key) async {
    orphanedDocuments!.add(key);
  }

  @override
  Future<void> removeTarget(QueryData queryData) async {
    final MemoryQueryCache queryCache = persistence.queryCache;
    (await queryCache.getMatchingKeysForTargetId(
      queryData.targetId,
    )).forEach(orphanedDocuments!.add);

    await queryCache.removeQueryData(queryData);
  }

  @override
  void onTransactionStarted() {
    orphanedDocuments = <DocumentKey>{};
  }

  @override
  void onTransactionRolledBack() {
    orphanedDocuments = null;
  }

  /// In eager garbage collection, collection is run on transaction commit.
  @override
  Future<void> onTransactionCommitted() async {
    final MemoryRemoteDocumentCache remoteDocuments =
        persistence.remoteDocumentCache;

    for (final DocumentKey key in orphanedDocuments!) {
      final bool isReferenced = await _isReferenced(key);
      if (!isReferenced) {
        await remoteDocuments.remove(key);
      }
    }
    orphanedDocuments = null;
  }

  @override
  Future<void> updateLimboDocument(DocumentKey key) async {
    final bool isReferenced = await _isReferenced(key);
    if (isReferenced) {
      orphanedDocuments!.remove(key);
    } else {
      orphanedDocuments!.add(key);
    }
  }

  bool _mutationQueuesContainKey(DocumentKey key) {
    for (final MemoryMutationQueue queue in persistence.getMutationQueues()) {
      if (queue.containsKey(key)) {
        return true;
      }
    }
    return false;
  }

  /// Returns true if the given document is referenced by anything.
  Future<bool> _isReferenced(DocumentKey key) async {
    final bool containsKey = await persistence.queryCache.containsKey(key);
    if (containsKey) {
      return true;
    }

    if (_mutationQueuesContainKey(key)) {
      return true;
    }

    final ReferenceSet? inMemoryPins = this.inMemoryPins;
    if (inMemoryPins != null && inMemoryPins.containsKey(key)) {
      return true;
    }

    return false;
  }
}

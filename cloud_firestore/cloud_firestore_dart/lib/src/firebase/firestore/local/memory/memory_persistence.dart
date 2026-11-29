// File created by
// Lung Razvan <long1eu>
// on 20/09/2018

library;

import 'dart:async';
import 'dart:typed_data';

import 'package:cloud_firestore_dart/src/database_collection/database_collection.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/auth/user.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/listent_sequence.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/query.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/target.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/document_reference.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/local_serializer.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/lru_delegate.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/lru_garbage_collector.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/memory/memory_bundle_cache.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/memory/memory_document_overlay_cache.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/memory/memory_globals_cache.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/persistance/bundle_cache.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/persistance/document_overlay_cache.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/persistance/globals_cache.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/persistance/index_manager.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/persistance/mutation_queue.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/persistance/overlay_migration_manager.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/persistance/persistence.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/persistance/query_cache.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/persistance/reference_delegate.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/persistance/remote_document_cache.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/persistance/stats_collector.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/query_data.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/query_context.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/reference_set.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/document.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/document_collections.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/document_key.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/field_index.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/maybe_document.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/mutation/mutation.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/mutation/mutation_batch.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/resource_path.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/snapshot_version.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/assert.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/types.dart';
import 'package:cloud_firestore_dart/src/firebase/timestamp.dart';
import 'package:firebase_app_dart/internal.dart';
import 'package:semaphore/semaphore.dart';

part 'memory_eager_reference_delegate.dart';
part 'memory_index_manager.dart';
part 'memory_lru_reference_delegate.dart';
part 'memory_mutation_queue.dart';
part 'memory_query_cache.dart';
part 'memory_remote_document_cache.dart';

/// A persistence that keeps all its data in memory and loses it when the process ends. It is used when the cache is
/// disabled, and by tests.
class MemoryPersistence extends Persistence {
  /// Use factory constructors to instantiate
  MemoryPersistence._(StatsCollector statsCollector)
    : _statsCollector = statsCollector,
      mutationQueues = <User, MemoryMutationQueue>{},
      _semaphore = LocalSemaphore(1),
      indexManager = MemoryIndexManager() {
    queryCache = MemoryQueryCache(this);
    remoteDocumentCache = MemoryRemoteDocumentCache(this, _statsCollector);
  }

  /// Creates a persistence that removes a document as soon as no target or mutation references it.
  factory MemoryPersistence.createEagerGcMemoryPersistence([
    StatsCollector statsCollector = StatsCollector.noOp,
  ]) {
    final MemoryPersistence persistence = MemoryPersistence._(statsCollector);
    persistence.referenceDelegate = MemoryEagerReferenceDelegate(persistence);
    return persistence;
  }

  /// Creates a persistence whose documents are removed by an LRU collector tuned by [params]; [serializer] measures
  /// their
  /// size.
  factory MemoryPersistence.createLruGcMemoryPersistence(
    LruGarbageCollectorParams params,
    LocalSerializer serializer, [
    StatsCollector statsCollector = StatsCollector.noOp,
  ]) {
    final MemoryPersistence persistence = MemoryPersistence._(statsCollector);
    persistence.referenceDelegate = MemoryLruReferenceDelegate(
      persistence,
      params,
      serializer,
    );
    return persistence;
  }

  final Semaphore _semaphore;
  final StatsCollector _statsCollector;

  @override
  final MemoryIndexManager indexManager;

  // The persistence objects backing MemoryPersistence are retained here to make
  // it easier to write tests affecting both the in-memory and SQLite-backed
  // persistence layers. Tests can create a new LocalStore wrapping this
  // Persistence instance and this will make the in-memory persistence layer
  // behave as if it were actually persisting values.
  /// The mutation queue of each user that used this persistence, created on first use and kept for the life of the
  /// persistence.
  Map<User, MemoryMutationQueue> mutationQueues;

  @override
  late MemoryRemoteDocumentCache remoteDocumentCache;

  @override
  late MemoryQueryCache queryCache;

  @override
  final BundleCache bundleCache = MemoryBundleCache();

  @override
  final GlobalsCache globalsCache = MemoryGlobalsCache();

  @override
  late ReferenceDelegate referenceDelegate;

  @override
  bool started = false;

  @override
  Future<void> start() async {
    await _semaphore.acquire();
    try {
      hardAssert(!started, 'MemoryPersistence double-started!');
      started = true;
    } finally {
      _semaphore.release();
    }
  }

  @override
  Future<void> shutdown() async {
    await _semaphore.acquire();
    // TODO(long1eu): This assertion seems problematic, since we may attempt
    //  shutdown in the finally block after failing to initialize.
    try {
      hardAssert(started, 'MemoryPersistence shutdown without start');
      started = false;
    } finally {
      _semaphore.release();
    }
  }

  @override
  MutationQueue getMutationQueue(User user) {
    MemoryMutationQueue? queue = mutationQueues[user];
    if (queue == null) {
      queue = MemoryMutationQueue(this, _statsCollector);
      mutationQueues[user] = queue;
    }
    return queue;
  }

  /// Returns the queues of all users, which the reference delegates scan to find documents that a pending write still
  /// needs.
  Iterable<MemoryMutationQueue> getMutationQueues() => mutationQueues.values;

  final Map<User, MemoryDocumentOverlayCache> _overlays =
      <User, MemoryDocumentOverlayCache>{};

  @override
  OverlayMigrationManager get overlayMigrationManager =>
      const NoOpOverlayMigrationManager();

  @override
  IndexManager getIndexManager(User user) {
    // We do not currently support indices for memory persistence, so we can return the same shared instance of the
    // memory index manager.
    return indexManager;
  }

  @override
  DocumentOverlayCache getDocumentOverlayCache(User user) {
    return _overlays.putIfAbsent(user, () => MemoryDocumentOverlayCache());
  }

  @override
  Future<void> runTransaction(
    String action,
    Transaction<void> operation,
  ) async {
    return runTransactionAndReturn(action, operation);
  }

  @override
  Future<T> runTransactionAndReturn<T>(
    String action,
    Transaction<T> operation,
  ) async {
    beforeTransaction?.call(action);
    await _semaphore.acquire();

    try {
      Log.d('$runtimeType', 'Starting transaction: $action');
      referenceDelegate.onTransactionStarted();
      final T result = await operation();
      Log.d('$runtimeType', 'Commit transaction: $action');
      await referenceDelegate.onTransactionCommitted();
      return result;
    } catch (_) {
      referenceDelegate.onTransactionRolledBack();
      rethrow;
    } finally {
      _semaphore.release();
    }
  }
}

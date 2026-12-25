// File created by
// Lung Razvan <long1eu>
// on 23/09/2018

/// @docImport 'package:cloud_firestore_dart/src/firebase/firestore/core/sync_engine.dart';
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:cloud_firestore_dart/src/database_collection/database_collection.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/auth/user.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/bundle/bundle_callback.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/bundle/bundle_metadata.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/bundle/named_query.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/query.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/target.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/target_id_generator.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/firestore_error.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/default_query_engine.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/local_documents_view.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/local_view_changes.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/local_write_result.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/persistance/index_manager.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/persistance/bundle_cache.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/persistance/document_overlay_cache.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/persistance/globals_cache.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/persistance/mutation_queue.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/persistance/persistence.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/persistance/query_cache.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/persistance/remote_document_cache.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/query_data.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/query_engine.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/query_purpose.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/query_result.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/reference_set.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/unsent_write_merge.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/document.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/document_collections.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/document_key.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/field_index.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/maybe_document.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/mutation/field_mask.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/mutation/mutation.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/mutation/mutation_batch.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/mutation/mutation_batch_result.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/mutation/overlay.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/mutation/patch_mutation.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/mutation/precondition.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/no_document.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/resource_path.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/snapshot_version.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/unknown_document.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/value/field_value.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/remote_event.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/remote_store.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/target_change.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/assert.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/util.dart';
import 'package:cloud_firestore_dart/src/firebase/timestamp.dart';
import 'package:firebase_app_dart/internal.dart';

import 'package:meta/meta.dart';

import 'lru_garbage_collector.dart';

/// Local storage in the Firestore client. Coordinates persistence components like the mutation queue and remote
/// document cache to present a latency compensated view of stored data.
///
/// The [LocalStore] is responsible for accepting mutations from the [SyncEngine]. Writes from the client are put into a
/// queue as provisional `Mutations` until they are processed by the [RemoteStore] and confirmed as having been written
/// to the server.
///
/// The local store provides the local version of documents that have been modified locally.
/// It maintains the constraint:
///   LocalDocument = RemoteDocument + Active(LocalMutations)
///   (Active mutations are those that are enqueued and have not been previously acknowledged or rejected).
///
/// The RemoteDocument ('ground truth') state is provided via the applyChangeBatch method. It will be some version of a
/// server-provided document OR will be a server-provided document PLUS acknowledged mutations:
///   RemoteDocument = RemoteDocument + Acknowledged(LocalMutations)
///
/// Note that this 'dirty' version of a RemoteDocument will not be identical to a server base version, since it has
/// LocalMutations added to it pending getting an authoritative copy from the server.
///
/// Since LocalMutations can be rejected by the server, we have to be able to revert a LocalMutation that has already
/// been applied to the LocalDocument (typically done by replaying all remaining LocalMutations to the RemoteDocument to
/// re-apply).
///
/// The [LocalStore] is responsible for the garbage collection of the documents it contains. For now, it every doc
/// referenced by a view, the mutation queue, or the [RemoteStore].
///
/// It also maintains the persistence of mapping queries to resume tokens and target ids. It needs to know this data
/// about queries to properly know what docs it would be allowed to garbage collect.
///
/// The [LocalStore] must be able to efficiently execute queries against its local cache of the documents, to provide
/// the initial set of results before any remote changes have been received.
class LocalStore implements BundleCallback {
  static const String _tag = 'LocalStore';

  /// Creates a local store on top of [persistence] for [initialUser]. Queries are executed by [queryEngine], which
  /// defaults to a [DefaultQueryEngine].
  factory LocalStore(
    Persistence persistence,
    User initialUser, {
    QueryEngine? queryEngine,
  }) {
    hardAssert(
      persistence.started,
      'LocalStore was passed an unstarted persistence implementation',
    );

    final QueryCache queryCache = persistence.queryCache;
    final TargetIdGenerator targetIdGenerator = TargetIdGenerator.forQueryCache(
      queryCache.highestTargetId,
    );
    final MutationQueue mutationQueue = persistence.getMutationQueue(
      initialUser,
    );
    final RemoteDocumentCache remoteDocuments = persistence.remoteDocumentCache;
    final DocumentOverlayCache documentOverlayCache = persistence
        .getDocumentOverlayCache(initialUser);
    final IndexManager indexManager = persistence.getIndexManager(initialUser);
    final LocalDocumentsView localDocuments = LocalDocumentsView(
      remoteDocumentCache: remoteDocuments,
      mutationQueue: mutationQueue,
      documentOverlayCache: documentOverlayCache,
      indexManager: indexManager,
    );
    remoteDocuments.indexManager = indexManager;
    final QueryEngine engine = (queryEngine ?? DefaultQueryEngine())
      ..setLocalDocumentsView(localDocuments);

    final ReferenceSet localViewReferences = ReferenceSet();
    persistence.referenceDelegate.inMemoryPins = localViewReferences;

    return LocalStore._(
      persistence,
      queryCache,
      targetIdGenerator,
      mutationQueue,
      remoteDocuments,
      documentOverlayCache,
      indexManager,
      localDocuments,
      engine,
      localViewReferences,
      <int, QueryData>{},
      <Target, int>{},
      persistence.bundleCache,
      initialUser.uid ?? '',
    );
  }

  LocalStore._(
    this._persistence,
    this._queryCache,
    this._targetIdGenerator,
    this._mutationQueue,
    this._remoteDocuments,
    this._documentOverlayCache,
    this._indexManager,
    this._localDocuments,
    this._queryEngine,
    this._localViewReferences,
    this._targetIds,
    this._targetIdByTarget,
    this._bundleCache,
    this._uid,
  );

  /// The maximum time to leave a resume token buffered without writing it out.
  ///
  /// This value is arbitrary: it's long enough to avoid several writes (possibly indefinitely if updates come more
  /// frequently than this) but short enough that restarting after crashing will still have a pretty recent resume
  /// token.
  static final int _resultTokenMaxAgeSeconds = const Duration(
    minutes: 5,
  ).inSeconds;

  /// Manages our in-memory or durable persistence.
  final Persistence _persistence;

  /// The set of all mutations that have been sent but not yet been applied to the backend.
  MutationQueue _mutationQueue;

  /// The last known state of all referenced documents according to the backend.
  final RemoteDocumentCache _remoteDocuments;

  /// The overlays that can be used to short circuit applying all mutations from the mutation queue.
  DocumentOverlayCache _documentOverlayCache;

  /// Manages the list of active field and collection indices of the current user.
  IndexManager _indexManager;

  /// The current state of all referenced documents, reflecting local changes.
  LocalDocumentsView _localDocuments;

  /// The local documents view of the current user, exposed for tests.
  @visibleForTesting
  LocalDocumentsView get localDocumentsForTesting => _localDocuments;

  /// Performs queries over the [_localDocuments] (and potentially maintains
  /// indexes).
  QueryEngine _queryEngine;

  /// The set of document references maintained by any local views.
  final ReferenceSet _localViewReferences;

  /// Maps a query to the data about that query.
  final QueryCache _queryCache;

  /// Maps a targetId to data about its query.
  final Map<int, QueryData> _targetIds;

  /// Maps a target to its targetId.
  final Map<Target, int> _targetIdByTarget;

  /// Holds information about the bundles loaded into the SDK.
  final BundleCache _bundleCache;

  /// The normalized uid of the current user ('' for no user), the key of its [QueuedWritesMergeMark].
  String _uid;

  /// Used to generate targetIds for queries tracked locally.
  final TargetIdGenerator _targetIdGenerator;

  /// The keys of the mutation batches that this client wrote or looked up, by batch id, until the batch is acknowledged
  /// or rejected here ([acknowledgeBatch], [rejectBatch]) or [removeCachedMutationBatchMetadata]: a batch that another
  /// client acknowledged is gone from the mutation queue when this client learns about it (the JS
  /// `IndexedDbMutationQueue.documentKeysByBatchId`). Read by the multi-client path only.
  final Map<int, Set<DocumentKey>> _documentKeysByBatchId =
      <int, Set<DocumentKey>>{};

  /// The highest read time of the documents of each collection group that [getNewDocumentChanges] returned.
  /// Multi-client only.
  final Map<String, SnapshotVersion> _collectionGroupReadTime =
      <String, SnapshotVersion>{};

  /// Starts the local store: runs the overlay migration, then starts the index manager and the mutation queue of the
  /// current user.
  Future<void> start() async {
    await _persistence.overlayMigrationManager.run();
    await startIndexManager();
    await startMutationQueue();
  }

  /// Starts the index manager of the current user in its own transaction.
  Future<void> startIndexManager() {
    return _persistence.runTransaction(
      'Start IndexManager',
      _indexManager.start,
    );
  }

  /// The index manager of the current user. It is replaced when the user changes.
  IndexManager get indexManagerForCurrentUser => _indexManager;

  /// The local documents view of the current user. It is replaced when the user changes.
  LocalDocumentsView get localDocumentsForCurrentUser => _localDocuments;

  /// Returns all configured field indexes.
  List<FieldIndex> getFieldIndexes() => _indexManager.getFieldIndexes();

  /// Makes [newFieldIndexes] the configured field indexes: the indexes that are not in the list are deleted with
  /// their entries, the ones that are new are added (and filled by the index backfiller), the others are kept.
  Future<void> configureFieldIndexes(List<FieldIndex> newFieldIndexes) {
    return _persistence.runTransaction(
      'Configure indexes',
      () => diffCollections(
        _indexManager.getFieldIndexes(),
        newFieldIndexes,
        FieldIndex.semanticCompare,
        _indexManager.addFieldIndex,
        _indexManager.deleteFieldIndex,
      ),
    );
  }

  /// Removes all field indexes and their entries.
  Future<void> deleteAllFieldIndexes() {
    return _persistence.runTransaction(
      'Delete All Indexes',
      _indexManager.deleteAllFieldIndexes,
    );
  }

  /// Lets the query engine create field indexes for the queries it would have served faster with one.
  // ignore: avoid_setters_without_getters
  set indexAutoCreationEnabled(bool isEnabled) {
    _queryEngine.indexAutoCreationEnabled = isEnabled;
  }

  /// Starts the mutation queue of the current user in its own transaction.
  Future<void> startMutationQueue() {
    return _persistence.runTransaction(
      'Start MutationQueue',
      _mutationQueue.start,
    );
  }

  // PORTING NOTE: no shutdown for [LocalStore] or persistence components on Android.
  /// Switches the local store to [user] and returns the documents whose local view may differ now: those written by the
  /// pending batches of the previous or the new user.
  Future<ImmutableSortedMap<DocumentKey, MaybeDocument>> handleUserChange(
    User user,
  ) async {
    return (await handleUserChangeWithBatchIds(user)).affectedDocuments;
  }

  /// Like [handleUserChange], and also returns the ids of the batches of the previous user
  /// ([UserChangeResult.removedBatchIds])
  /// and of the new user ([UserChangeResult.addedBatchIds]), which the other clients of a shared persistence are told
  /// about.
  Future<UserChangeResult> handleUserChangeWithBatchIds(User user) async {
    // Swap out the mutation queue, grabbing the pending mutation batches before and after.
    //
    // The components of the new user are started before any of them replaces the current one: when the persistence
    // fails on the way (see isRecoverablePersistenceError), the local store still belongs to the previous user and the
    // whole change can be retried.
    final List<MutationBatch> oldBatches = await _persistence
        .runTransactionAndReturn<List<MutationBatch>>(
          'Handle user change',
          _mutationQueue.getAllMutationBatches,
        );

    final MutationQueue mutationQueue = _persistence.getMutationQueue(user);
    final IndexManager indexManager = _persistence.getIndexManager(user);
    await _persistence.runTransaction('Start IndexManager', indexManager.start);
    await _persistence.runTransaction(
      'Start MutationQueue',
      mutationQueue.start,
    );
    final List<MutationBatch> newBatches = await _persistence
        .runTransactionAndReturn<List<MutationBatch>>(
          'Handle user change',
          mutationQueue.getAllMutationBatches,
        );

    // Union the old/new changed keys.
    ImmutableSortedSet<DocumentKey> changedKeys = DocumentKey.emptyKeySet;
    for (final List<MutationBatch> batches in <List<MutationBatch>>[
      oldBatches,
      newBatches,
    ]) {
      for (final MutationBatch batch in batches) {
        for (final Mutation mutation in batch.mutations) {
          changedKeys = changedKeys.insert(mutation.key);
        }
      }
    }

    // The view of the new user, and through it the last read of the change: the set of all (potentially) changed
    // documents. It is read before anything is swapped. Should it fail, the retry starts from the queue of the
    // previous user again; after a swap it would take the new user's batches for the old ones, and report neither
    // the previous user's documents nor their batch ids.
    final DocumentOverlayCache documentOverlayCache = _persistence
        .getDocumentOverlayCache(user);
    final LocalDocumentsView localDocuments = LocalDocumentsView(
      remoteDocumentCache: _remoteDocuments,
      mutationQueue: mutationQueue,
      documentOverlayCache: documentOverlayCache,
      indexManager: indexManager,
    );
    final ImmutableSortedMap<DocumentKey, MaybeDocument> affectedDocuments =
        await localDocuments.getDocuments(changedKeys);

    // Nothing below can fail: the swap is whole.
    _mutationQueue = mutationQueue;
    _uid = user.uid ?? '';
    // The merge of the queue of the previous user stops (its mark keeps what it did). The sync engine starts the merge
    // of the queue of the new user.
    _queuedWritesMerge = null;
    _queueMerged = false;
    _documentOverlayCache = documentOverlayCache;
    _indexManager = indexManager;
    _remoteDocuments.indexManager = _indexManager;
    _localDocuments = localDocuments;
    _queryEngine.setLocalDocumentsView(_localDocuments);
    // The cached keys belong to the batches of the previous mutation queue.
    _documentKeysByBatchId.clear();

    return UserChangeResult(
      affectedDocuments,
      <int>[for (final MutationBatch batch in oldBatches) batch.batchId],
      <int>[for (final MutationBatch batch in newBatches) batch.batchId],
    );
  }

  /// Accepts locally generated `Mutations` and commits them to storage.
  ///
  /// With [mergeUnsentWrites] and [mayMerge] (false when the sync engine shares the state of its batches with other
  /// clients), a write that [_findUnsentWriteMerge] can merge replaces the pending write of its document: the batch of
  /// that write is removed and its id is in [LocalWriteResult.mergedBatchIds].
  Future<LocalWriteResult> writeLocally(
    List<Mutation> mutations, {
    bool mayMerge = false,
  }) async {
    final Timestamp localWriteTime = Timestamp.now();
    // TODO(long1eu): Call queryEngine.handleDocumentChange() appropriately.

    final Set<DocumentKey> keys = mutations.map((Mutation e) => e.key).toSet();
    return _persistence.runTransactionAndReturn('Locally write mutations', () async {
      // Figure out which keys do not have a remote version in the cache, this is needed to create the right overlay
      // mutation: if no remote version presents, we do not need to create overlays as patch mutations.
      final Map<DocumentKey, MaybeDocument?> remoteDocs = await _remoteDocuments
          .getAll(keys);
      final Set<DocumentKey> docsWithoutRemoteVersion = <DocumentKey>{
        for (final MapEntry<DocumentKey, MaybeDocument?> entry
            in remoteDocs.entries)
          if (entry.value == null) entry.key,
      };

      // Load and apply all existing mutations. This lets us compute the
      // current base state for all non-idempotent transforms before applying
      // any additional user-provided writes.
      final Map<DocumentKey, OverlayedDocument> overlayedDocuments =
          await _localDocuments.getOverlayedDocuments(remoteDocs);

      // For non-idempotent mutations (such as `FieldValue.increment()`), we
      // record the base state in a separate patch mutation. This is later
      // used to guarantee consistent values and prevents flicker even if the
      // backend sends us an update that already includes our transform.
      final List<Mutation> baseMutations = <Mutation>[];
      for (final Mutation mutation in mutations) {
        final ObjectValue? baseValue = mutation.extractTransformBaseValue(
          overlayedDocuments[mutation.key]!.document,
        );
        if (baseValue != null) {
          // NOTE: The base state should only be applied if there's some existing
          // document to override, so use a Precondition of exists=true
          baseMutations.add(
            PatchMutation(
              mutation.key,
              baseValue,
              baseValue.fieldMask,
              Precondition(exists: true),
            ),
          );
        }
      }

      // DEVIATION FROM UPSTREAM (opt-in, see [mergeUnsentWrites]): the merged write is added as a new batch, at the
      // end of the queue, and the batch it replaces is removed.
      // While the queue is merged (see [mergeQueuedWrites]) the new write is only added: the merge of the queue reaches
      // it in turn, as if it had been made after the writes before it were merged.
      final _UnsentWriteMerge? merge =
          mergeUnsentWrites && mayMerge && _queuedWritesMerge == null
          ? await _findUnsentWriteMerge(mutations)
          : null;
      final MutationBatch batch = await _mutationQueue.addMutationBatch(
        localWriteTime,
        merge == null
            ? baseMutations
            : mergedBaseMutations(
                merge.replaced,
                baseMutations,
                merge.mutation,
              ),
        merge == null ? mutations : <Mutation>[merge.mutation],
      );
      if (merge != null) {
        await _mutationQueue.removeMutationBatch(merge.replaced);
        _documentKeysByBatchId.remove(merge.replaced.batchId);
      }
      _documentKeysByBatchId[batch.batchId] = batch.keys;
      if (_queueMerged && mayMerge) {
        // The queue up to the new batch is what the merge at write time made of the writes (see
        // [startMergingQueuedWrites]): the merge of the queue at the next start begins after it.
        await _persistence.globalsCache.setQueuedWritesMergeMark(
          _uid,
          QueuedWritesMergeMark(batch.batchId, localWriteTime),
        );
      }
      _localDocuments.forgetPendingWrites(batch.keys);
      // Apply the new batch on top of the current local view and save the resulting overlays.
      ImmutableSortedMap<DocumentKey, MaybeDocument> changedDocuments =
          DocumentCollections.emptyMaybeDocumentMap();
      final Map<DocumentKey, Mutation> overlays = <DocumentKey, Mutation>{};
      for (final DocumentKey key in keys) {
        final OverlayedDocument overlayed = overlayedDocuments[key]!;
        final (MaybeDocument? document, FieldMask? mutatedFields) = batch
            .applyToLocalViewWithMask(
              key,
              overlayed.document,
              overlayed.mutatedFields,
            );
        // Set mutatedFields to null if the document is only from local mutations, this creates a Set (or Delete)
        // mutation, instead of trying to create a patch mutation as the overlay (unless no mutation applied).
        final bool hasLocalMutations =
            mutatedFields == null ||
            mutatedFields.mask.isNotEmpty ||
            (document is Document && document.hasLocalMutations);
        final Mutation? overlay = Mutation.calculateOverlayMutation(
          document,
          hasLocalMutations && docsWithoutRemoteVersion.contains(key)
              ? null
              : mutatedFields,
        );
        if (overlay != null) {
          overlays[key] = overlay;
        }
        changedDocuments = changedDocuments.insert(
          key,
          document ??
              NoDocument(
                key,
                SnapshotVersion.none,
                hasCommittedMutations: false,
              ),
        );
      }
      if (merge != null && !overlays.containsKey(merge.mutation.key)) {
        // The pending writes leave the document as it is (a patch whose precondition fails locally): an overlay that
        // an earlier batch saved stays, now under the id of the batch that replaced it.
        final Overlay? kept = await _documentOverlayCache.getOverlay(
          merge.mutation.key,
        );
        if (kept != null && kept.largestBatchId == merge.replaced.batchId) {
          overlays[merge.mutation.key] = kept.mutation;
        }
      }
      await _documentOverlayCache.saveOverlays(batch.batchId, overlays);
      return LocalWriteResult(
        batch.batchId,
        changedDocuments,
        mergedBatchIds: merge == null
            ? const <int>[]
            : <int>[merge.replaced.batchId],
      );
    });
  }

  /// The batch that the single write in [mutations] can replace, and the mutation that replaces both, or null. Runs in
  /// the transaction of [writeLocally]. The conditions, all required:
  ///
  /// * [mutations] is one write, and the newest batch of its document has only one write, to that document.
  /// * That batch was never handed to the remote store ([_highestBatchIdHandedOut]): it is not in the write pipeline
  ///   and was not sent in this session. One sent in an earlier session that ended before its acknowledgement may
  ///   have been committed; the merged write applied again on top of it gives the same document (see below).
  /// * No other client uses the cache ([Persistence.hasOtherClients]): another client may have the batch in its write
  ///   pipeline, and the client that wrote a batch completes its future.
  /// * [mergeUnsentMutations] knows a mutation equivalent to the two.
  ///
  /// The batches in between touch other documents only (the replaced batch is the newest one of this document). The
  /// merged write takes the place of the newer write, so the last write of every document keeps its order; only the
  /// earlier state of this document never reaches the backend.
  ///
  /// A replaced write sent and committed in a previous session would be sent again without the merge (writes are sent
  /// at least once), so the backend would see it twice and then the new write. With the merge it sees it once and then
  /// the merged write, which is the same as the replaced write followed by the new one: the same document in the end,
  /// also for increments.
  ///
  /// The new batch is applied to the local view after the replaced one, which already includes the replaced write.
  /// That is the same as the two writes because the merged write rewrites every field the replaced write wrote, and
  /// its other transforms are idempotent (server timestamps, array transforms), except for increments: those of the
  /// replaced write that stay keep its base value (the value before it), see [mergedBaseMutations].
  Future<_UnsentWriteMerge?> _findUnsentWriteMerge(
    List<Mutation> mutations,
  ) async {
    if (mutations.length != 1) {
      return null;
    }
    final Mutation next = mutations.single;
    final MutationBatch? previous = await _mutationQueue
        .getNewestMutationBatchAffectingDocumentKey(next.key);
    if (previous == null ||
        previous.batchId <= _highestBatchIdHandedOut ||
        previous.mutations.length != 1) {
      return null;
    }
    final Mutation? merged = mergeUnsentMutations(
      previous.mutations.single,
      next,
    );
    if (merged == null || await _persistence.hasOtherClients()) {
      return null;
    }
    return _UnsentWriteMerge(previous, merged);
  }

  /// NOT IN THE OFFICIAL SDKS: the number of batches that one transaction of [mergeQueuedWrites] goes through, at most
  /// two writes and three indexed reads each. Small enough that an operation queued behind a transaction (the first
  /// read of the app) waits tens of milliseconds, not the whole merge; large enough that the cost of a transaction
  /// (a commit, on the web an IndexedDB write) is shared by many batches.
  static const int queuedWritesMergeBatchesPerTransaction = 500;

  /// The merge of the queue that runs (see [startMergingQueuedWrites]), or null.
  _QueuedWritesMerge? _queuedWritesMerge;

  /// Whether the queue of the current user was merged to its end in this session ([mergeQueuedWrites]): every write
  /// that [writeLocally] adds then keeps the queue as the merge at write time leaves it, and moves the
  /// [QueuedWritesMergeMark] to its batch.
  bool _queueMerged = false;

  /// Whether the merge of the queue runs: [startMergingQueuedWrites] started it, and [mergeQueuedWrites] did not
  /// reach the end of the queue yet.
  bool get mergingQueuedWrites => _queuedWritesMerge != null;

  /// NOT IN THE OFFICIAL SDKS: starts the merge of the writes that are already queued (with [mergeUnsentWrites]), which
  /// [mergeQueuedWrites] then does a part at a time. The sync engine calls it after [start] and before the remote store
  /// starts, and after a change of user; not when the clients of the cache share the state of their batches (as
  /// [writeLocally] with `mayMerge` false). Returns whether there is something to merge ([mergingQueuedWrites]).
  ///
  /// The writes that an earlier session queued, or that were queued with the setting off, are one batch each. The
  /// merge goes through the queue in order and does to each batch what [writeLocally] would have done if its write had
  /// been made now: it merges it into the newest earlier batch of its document, on the same conditions (see
  /// [_findUnsentWriteMerge]). The merged write takes the place of the later batch (its id and local write time), and
  /// the earlier batch is removed: as at write time, where the merged write is the newest batch. A chain of writes to a
  /// document stops at the first pair that does not merge, as at write time. The queue that results is the one the
  /// merge at write time would have built from the same writes.
  ///
  /// The [QueuedWritesMergeMark] of the user records how far the queue is merged, in the transaction that merged it:
  /// a merge that stopped (a crash, a shutdown, a failed transaction) resumes after it at the next start, and a queue
  /// that is merged to its end is not read again. Writes made with the setting on move the mark (see [writeLocally]).
  ///
  /// The merge does not start when another client uses the cache ([Persistence.hasOtherClients]), and stops when
  /// one appears. Until it ends, [getNextMutationBatch] holds the batches back and [writeLocally] does not merge.
  Future<bool> startMergingQueuedWrites() async {
    _queuedWritesMerge = null;
    _queueMerged = false;
    if (!mergeUnsentWrites) {
      return false;
    }
    final _QueuedWritesMerge?
    merge = await _persistence.runTransactionAndReturn<_QueuedWritesMerge?>(
      'Start merging queued writes',
      () async {
        if (await _persistence.hasOtherClients()) {
          return null;
        }
        final MutationBatch? oldest = await _mutationQueue
            .getNextMutationBatchAfterBatchId(MutationBatch.unknown);
        if (oldest == null) {
          return const _QueuedWritesMerge(MutationBatch.unknown, done: true);
        }
        final QueuedWritesMergeMark? mark = await _persistence.globalsCache
            .getQueuedWritesMergeMark(_uid);
        if (mark == null ||
            (oldest.batchId <= mark.batchId &&
                oldest.localWriteTime.compareTo(mark.localWriteTime) > 0)) {
          // Never merged, or the ids were reused since the mark was set (see [QueuedWritesMergeMark]).
          return const _QueuedWritesMerge(MutationBatch.unknown);
        }
        final int newest = await _mutationQueue
            .getHighestUnacknowledgedBatchId();
        return _QueuedWritesMerge(mark.batchId, done: newest <= mark.batchId);
      },
    );
    if (merge == null) {
      return false;
    }
    if (merge.done) {
      _queueMerged = true;
      return false;
    }
    _queuedWritesMerge = merge;
    return true;
  }

  /// NOT IN THE OFFICIAL SDKS: merges the next [maxBatches] batches of the queue (see [startMergingQueuedWrites]) in
  /// one
  /// transaction, and returns the merges it made, oldest first. Does nothing when the merge does not run. Once it
  /// reaches the end of the queue, or when another client uses the cache, the merge ends ([mergingQueuedWrites] is
  /// false); a failed transaction leaves it where it was.
  ///
  /// A transaction leaves a valid queue: each merge replaces two batches with one in that transaction, with its base
  /// mutations ([mergedBaseMutations]) and the overlay of its document, and the mark moves to the last batch it went
  /// through.
  Future<List<MergedBatch>> mergeQueuedWrites({
    int maxBatches = queuedWritesMergeBatchesPerTransaction,
  }) async {
    final _QueuedWritesMerge? merge = _queuedWritesMerge;
    if (merge == null) {
      return const <MergedBatch>[];
    }
    final List<MergedBatch> merged = <MergedBatch>[];
    final _QueuedWritesMerge? next = await _persistence
        .runTransactionAndReturn<_QueuedWritesMerge?>(
          'Merge queued writes',
          () async {
            merged.clear();
            if (await _persistence.hasOtherClients()) {
              return null;
            }
            int afterBatchId = merge.afterBatchId;
            MutationBatch? last;
            for (int i = 0; i < maxBatches; i++) {
              final MutationBatch? batch = await _mutationQueue
                  .getNextMutationBatchAfterBatchId(afterBatchId);
              if (batch == null) {
                break;
              }
              afterBatchId = batch.batchId;
              last = batch;
              final int? replaced = await _mergeQueuedBatch(batch);
              if (replaced != null) {
                merged.add(
                  MergedBatch(mergedBatchId: replaced, batchId: batch.batchId),
                );
              }
            }
            if (last != null) {
              await _persistence.globalsCache.setQueuedWritesMergeMark(
                _uid,
                QueuedWritesMergeMark(last.batchId, last.localWriteTime),
              );
            }
            return _QueuedWritesMerge(
              afterBatchId,
              done:
                  await _mutationQueue.getNextMutationBatchAfterBatchId(
                    afterBatchId,
                  ) ==
                  null,
            );
          },
        );
    if (!identical(_queuedWritesMerge, merge)) {
      // The user changed meanwhile.
      return merged;
    }
    if (next == null) {
      _queuedWritesMerge = null;
    } else if (next.done) {
      _queuedWritesMerge = null;
      _queueMerged = true;
    } else {
      _queuedWritesMerge = next;
    }
    return merged;
  }

  /// NOT IN THE OFFICIAL SDKS: stops the merge of the queue (see [startMergingQueuedWrites]) where it is, after a
  /// failure. The mark keeps what it did; [writeLocally] merges again and [getNextMutationBatch] returns the batches.
  void stopMergingQueuedWrites() {
    _queuedWritesMerge = null;
  }

  /// Merges [batch] into the newest earlier batch of its document, as [writeLocally] would have merged its write into
  /// that batch (the conditions of [_findUnsentWriteMerge]), and returns the id of the removed batch, or null. Runs in
  /// the transaction of [mergeQueuedWrites], whose caller checked [Persistence.hasOtherClients].
  ///
  /// The merged write replaces [batch] in place: its id and local write time (the merge at write time gives the
  /// merged batch the local write time of the newer write too), with the base mutations that the merge at write time
  /// would have given it. The base mutations of [batch] were computed on the local view after the earlier batch, as
  /// at write time.
  ///
  /// The overlay of the document is kept: the local view of the merged write is that of the two writes (see
  /// [mergeUnsentMutations]), and it already includes both, under the id of [batch] or of a later batch. Only when the
  /// writes left the document as it was (no overlay was saved for them) is an overlay saved with the id of the removed
  /// batch; it moves to the id of [batch], as in [writeLocally].
  Future<int?> _mergeQueuedBatch(MutationBatch batch) async {
    // Never a batch that was handed to the remote store (none was in this session when the merge started, and
    // [getNextMutationBatch] hands none out while it runs; after a change of user some may have been).
    if (batch.mutations.length != 1 ||
        batch.batchId <= _highestBatchIdHandedOut) {
      return null;
    }
    final Mutation next = batch.mutations.single;
    final MutationBatch? previous = await _mutationQueue
        .getNewestMutationBatchAffectingDocumentKey(
          next.key,
          beforeBatchId: batch.batchId,
        );
    if (previous == null ||
        previous.batchId <= _highestBatchIdHandedOut ||
        previous.mutations.length != 1) {
      return null;
    }
    final Mutation? merged = mergeUnsentMutations(
      previous.mutations.single,
      next,
    );
    if (merged == null) {
      return null;
    }
    await _mutationQueue.replaceMutationBatch(
      MutationBatch(
        batchId: batch.batchId,
        localWriteTime: batch.localWriteTime,
        baseMutations: mergedBaseMutations(
          previous,
          batch.baseMutations,
          merged,
        ),
        mutations: <Mutation>[merged],
      ),
    );
    await _mutationQueue.removeMutationBatch(previous);
    _documentKeysByBatchId.remove(previous.batchId);
    _localDocuments.forgetPendingWrites(batch.keys);
    final Overlay? kept = await _documentOverlayCache.getOverlay(next.key);
    if (kept != null && kept.largestBatchId == previous.batchId) {
      await _documentOverlayCache.saveOverlays(
        batch.batchId,
        <DocumentKey, Mutation>{next.key: kept.mutation},
      );
    }
    return previous.batchId;
  }

  /// Acknowledges the given batch.
  ///
  /// On the happy path when a batch is acknowledged, the local store will
  ///   * remove the batch from the mutation queue;
  ///   * apply the changes to the remote document cache;
  ///   * recalculate the latency compensated view implied by those changes
  ///     (there may be mutations in the queue that affect the documents but
  ///     haven't been acknowledged yet); and
  ///   * give the changed documents back the sync engine
  Future<ImmutableSortedMap<DocumentKey, MaybeDocument>> acknowledgeBatch(
    MutationBatchResult batchResult,
  ) {
    return _persistence.runPrimaryTransaction<
      ImmutableSortedMap<DocumentKey, MaybeDocument>
    >('Acknowledge batch', () async {
      final MutationBatch batch = batchResult.batch;
      await _mutationQueue.acknowledgeBatch(batch, batchResult.streamToken);
      await _applyWriteToRemoteDocuments(batchResult);
      await _mutationQueue.performConsistencyCheck();

      await _documentOverlayCache.removeOverlaysForBatchId(batch.batchId);
      // DEVIATION FROM UPSTREAM: the overlays are recalculated from a summary of the remaining batches of each document
      // that the previous acknowledgement of the document kept, not by applying those batches one by one, which made
      // draining many pending writes with a transform on one document quadratic. The overlays and local views are the
      // same (see LocalDocumentsView.recalculateAndSaveOverlaysAfterAcknowledgement).
      await _localDocuments.recalculateAndSaveOverlaysAfterAcknowledgement(
        batch,
        _getKeysWithTransformResults(batchResult),
        _persistence.changesByOtherClients,
      );
      // As the JS SDK: the batch is gone from the queue, so are its cached keys (a failed commit leaves the batch in
      // the queue, where lookupMutationDocuments finds it again).
      _documentKeysByBatchId.remove(batch.batchId);

      return _localDocuments.getDocuments(batch.keys);
    });
  }

  /// Removes mutations from the [MutationQueue] for the specified batch. LocalDocuments will be recalculated.
  Future<ImmutableSortedMap<DocumentKey, MaybeDocument>> rejectBatch(
    int batchId,
  ) {
    // TODO(long1eu): Call queryEngine.handleDocumentChange() appropriately.
    return _persistence.runPrimaryTransaction<
      ImmutableSortedMap<DocumentKey, MaybeDocument>
    >('Reject batch', () async {
      final MutationBatch? foundBatch = await _mutationQueue
          .lookupMutationBatch(batchId);
      hardAssert(foundBatch != null, 'Attempt to reject nonexistent batch!');
      final MutationBatch toReject = foundBatch!;

      await _mutationQueue.removeMutationBatch(toReject);
      await _mutationQueue.performConsistencyCheck();

      await _documentOverlayCache.removeOverlaysForBatchId(batchId);
      _localDocuments.forgetPendingWrites(toReject.keys);
      await _localDocuments.recalculateAndSaveOverlays(toReject.keys);
      _documentKeysByBatchId.remove(batchId);

      final ImmutableSortedMap<DocumentKey, MaybeDocument> documents =
          await _localDocuments.getDocuments(toReject.keys);
      // PORTING NOTE: the documents changed back without anything that the index backfill looks for (their remote
      // version is the same, and the overlays that are left keep the batch ids they had), so the entries of the
      // field indexes are written here. Android does not, and a query served by an index keeps the rejected state.
      await _indexManager.updateIndexEntries(<DocumentKey, MaybeDocument?>{
        for (final MapEntry<DocumentKey, MaybeDocument> entry in documents)
          entry.key: entry.value,
      });
      return documents;
    });
  }

  /// Returns the keys of the documents whose mutations in the acknowledged batch had transform results: their
  /// overlays hold the local estimates of the transforms and are recalculated on top of the server values.
  static Set<DocumentKey> _getKeysWithTransformResults(
    MutationBatchResult batchResult,
  ) {
    final Set<DocumentKey> result = <DocumentKey>{};
    for (int i = 0; i < batchResult.mutationResults.length; ++i) {
      if (batchResult.mutationResults[i].transformResults.isNotEmpty) {
        result.add(batchResult.batch.mutations[i].key);
      }
    }
    return result;
  }

  /// Returns the last recorded stream token for the current user.
  Uint8List get lastStreamToken => _mutationQueue.lastStreamToken;

  /// Sets the stream token for the current user without acknowledging any mutation batch. This is usually only useful
  /// after a stream handshake or in response to an error that requires clearing the stream token.
  ///
  /// Use `WriteStream.emptyStreamToken` to clear the current value.
  Future<void> setLastStreamToken(Uint8List streamToken) async {
    await _persistence.runTransaction(
      'Set stream token',
      () => _mutationQueue.setLastStreamToken(streamToken),
    );
  }

  /// Returns the stored session token, or an empty token when none was stored (Android `LocalStore.getSessionToken`).
  ///
  /// PORTING NOTE: Android reads the globals cache outside a transaction; this runs in one, as the JS
  /// `TestGlobalsCache` does, so that it is ordered with the other persistence work.
  Future<Uint8List> getSessionToken() {
    return _persistence.runTransactionAndReturn(
      'Get session token',
      () => _persistence.globalsCache.getSessionToken(),
    );
  }

  /// Stores [sessionToken] (Android `LocalStore.setSessionsToken`).
  Future<void> setSessionToken(Uint8List sessionToken) {
    return _persistence.runTransaction(
      'Set session token',
      () => _persistence.globalsCache.setSessionToken(sessionToken),
    );
  }

  /// Returns the last consistent snapshot processed (used by the [RemoteStore] to determine whether to buffer incoming
  /// snapshots from the backend).
  SnapshotVersion getLastRemoteSnapshotVersion() {
    return _queryCache.lastRemoteSnapshotVersion;
  }

  /// Reads the last consistent snapshot processed in a transaction of its own (the JS
  /// `localStoreGetLastRemoteSnapshotVersion`). The [RemoteStore] uses it for every global snapshot of Watch and to
  /// probe whether a failed persistence works again.
  Future<SnapshotVersion> readLastRemoteSnapshotVersion() {
    return _persistence.runTransactionAndReturn<SnapshotVersion>(
      'Get last remote snapshot version',
      () async => _queryCache.lastRemoteSnapshotVersion,
    );
  }

  /// Updates the 'ground-state' (remote) documents. We assume that the remote event reflects any write batches that
  /// have been acknowledged or rejected (i.e. we do not re-apply local mutations to updates from this event).
  ///
  /// `LocalDocuments` are re-calculated if there are remaining mutations in the queue.
  Future<ImmutableSortedMap<DocumentKey, MaybeDocument>> applyRemoteEvent(
    RemoteEvent remoteEvent,
  ) async {
    // The new target data replaces the in-memory one only once the transaction committed (as JS): a transaction that
    // fails leaves the resume tokens of the targets where they were, so the changes are asked for again.
    final Map<int, QueryData> updatedTargets = <int, QueryData>{};
    final ImmutableSortedMap<DocumentKey, MaybeDocument> changes =
        await _applyRemoteEvent(remoteEvent, updatedTargets);
    for (final MapEntry<int, QueryData> entry in updatedTargets.entries) {
      // The target may have been released meanwhile.
      if (_targetIds.containsKey(entry.key)) {
        _targetIds[entry.key] = entry.value;
      }
    }
    return changes;
  }

  Future<ImmutableSortedMap<DocumentKey, MaybeDocument>> _applyRemoteEvent(
    RemoteEvent remoteEvent,
    Map<int, QueryData> updatedTargets,
  ) {
    // TODO(long1eu): Call queryEngine.handleDocumentChange() appropriately.
    return _persistence.runPrimaryTransaction<
      ImmutableSortedMap<DocumentKey, MaybeDocument>
    >('Apply remote event', () async {
      final int sequenceNumber =
          _persistence.referenceDelegate.currentSequenceNumber;

      final Map<int, TargetChange> targetChanges = remoteEvent.targetChanges;
      for (final MapEntry<int, TargetChange> entry in targetChanges.entries) {
        final int targetId = entry.key;
        final TargetChange change = entry.value;

        // Do not ref/unref unassigned targetIds - it may lead to leaks.
        final QueryData? existingQueryData = _targetIds[targetId];
        if (existingQueryData == null) {
          continue;
        }
        final QueryData queryData = existingQueryData;

        await _queryCache.removeMatchingKeys(change.removedDocuments, targetId);
        await _queryCache.addMatchingKeys(change.addedDocuments, targetId);

        QueryData newQueryData = queryData.copyWith(
          snapshotVersion: queryData.snapshotVersion,
          resumeToken: queryData.resumeToken,
          sequenceNumber: sequenceNumber,
        );
        final bool isMismatch = remoteEvent.targetMismatches.containsKey(
          targetId,
        );
        if (isMismatch) {
          // An existence filter mismatch invalidates the target: forget its resume token so that the next listen
          // (also after a restart) gets a full update. The previous results can no longer be trusted either.
          newQueryData = newQueryData
              .copyWith(
                snapshotVersion: SnapshotVersion.none,
                resumeToken: Uint8List(0),
                sequenceNumber: sequenceNumber,
              )
              .withLastLimboFreeSnapshotVersion(SnapshotVersion.none);
        } else if (change.resumeToken.isNotEmpty) {
          // Update the resume token if the change includes one.
          newQueryData = newQueryData.copyWith(
            snapshotVersion: remoteEvent.snapshotVersion,
            resumeToken: change.resumeToken,
            sequenceNumber: sequenceNumber,
          );
        }

        updatedTargets[targetId] = newQueryData;

        // Update the query data if there are target changes (or if sufficient time has passed since the last update).
        // A cleared resume token is always persisted, otherwise the stale token would be used again after a restart.
        if (isMismatch ||
            _shouldPersistQueryData(queryData, newQueryData, change)) {
          await _queryCache.updateQueryData(newQueryData);
        }
      }

      final Map<DocumentKey, MaybeDocument> changedDocs =
          <DocumentKey, MaybeDocument>{};
      final Map<DocumentKey, MaybeDocument> documentUpdates =
          remoteEvent.documentUpdates;
      final Set<DocumentKey> limboDocuments =
          remoteEvent.resolvedLimboDocuments;
      // Each loop iteration only affects its "own" doc, so it's safe to get all the remote documents in advance in a
      // single call.
      final Map<DocumentKey, MaybeDocument?> existingDocs =
          await _remoteDocuments.getAll(documentUpdates.keys);
      final Set<DocumentKey> existenceChangedKeys = <DocumentKey>{};
      final List<DocumentKey> storedKeys = <DocumentKey>[];
      for (final MapEntry<DocumentKey, MaybeDocument> entry
          in documentUpdates.entries) {
        final DocumentKey key = entry.key;
        final MaybeDocument doc = entry.value;
        final MaybeDocument? existingDoc = existingDocs[key];
        // Check if see if there is a existence state change for this document.
        if ((doc is Document) != (existingDoc is Document)) {
          existenceChangedKeys.add(key);
        }

        // Note: The order of the steps below is important, since we want to ensure that rejected limbo resolutions
        // (which fabricate NoDocuments with SnapshotVersion.none) never add documents to cache.
        if (doc is NoDocument && doc.version == SnapshotVersion.none) {
          // NoDocuments with SnapshotVersion.none are used in manufactured events. We remove these documents from
          // cache since we lost access.
          await _remoteDocuments.remove(doc.key);
          changedDocs[key] = doc;
        } else if (existingDoc == null ||
            doc.version.compareTo(existingDoc.version) > 0 ||
            (doc.version.compareTo(existingDoc.version) == 0 &&
                existingDoc.hasPendingWrites)) {
          hardAssert(
            remoteEvent.snapshotVersion != SnapshotVersion.none,
            'Cannot add a document when the remote version is zero',
          );
          await _remoteDocuments.add(doc, remoteEvent.snapshotVersion);
          changedDocs[key] = doc;
          storedKeys.add(key);
        } else {
          Log.d(
            'LocalStore',
            'Ignoring outdated watch update for $key. Current version: ${existingDoc.version}  Watch version: '
                '${doc.version}',
          );
        }

        if (limboDocuments.contains(key)) {
          await _persistence.referenceDelegate.updateLimboDocument(key);
        }
      }

      // HACK: The only reason we allow snapshot version none is so that we can synthesize remote events when we get
      // permission denied errors while trying to resolve the state of a locally cached document that is in limbo.
      final SnapshotVersion lastRemoteVersion =
          _queryCache.lastRemoteSnapshotVersion;
      final SnapshotVersion remoteVersion = remoteEvent.snapshotVersion;
      if (remoteVersion != SnapshotVersion.none) {
        hardAssertLazy(
          remoteVersion.compareTo(lastRemoteVersion) >= 0,
          () =>
              'Watch stream reverted to previous snapshot?? ($remoteVersion < $lastRemoteVersion)',
        );
        if (remoteVersion == lastRemoteVersion) {
          await _moveIndexOffsetsBefore(storedKeys, remoteVersion);
        }
        await _queryCache.setLastRemoteSnapshotVersion(remoteVersion);
      }

      return _localDocuments.getLocalViewOfDocuments(
        changedDocs,
        existenceChangedKeys,
      );
    });
  }

  /// Makes the index backfill read again the documents of [keys], which a remote event stored at [readTime], the
  /// snapshot version of the event before it.
  ///
  /// PORTING NOTE: the backfill may already have moved its offset to ([readTime], some key) with the documents of that
  /// earlier event; a document of this event whose key sorts before that key would be behind the offset and never be
  /// indexed (the JS and Android SDKs have this gap). The offset never passes the last snapshot version of watch (see
  /// `IndexBackfiller._getNewOffset`), so an event at a newer version can not land behind it.
  Future<void> _moveIndexOffsetsBefore(
    List<DocumentKey> keys,
    SnapshotVersion readTime,
  ) async {
    final Map<String, DocumentKey> smallestKeyByGroup = <String, DocumentKey>{};
    for (final DocumentKey key in keys) {
      final DocumentKey? smallest = smallestKeyByGroup[key.collectionGroup];
      if (smallest == null || key.compareTo(smallest) < 0) {
        smallestKeyByGroup[key.collectionGroup] = key;
      }
    }
    for (final MapEntry<String, DocumentKey> entry
        in smallestKeyByGroup.entries) {
      await _indexManager.moveOffsetsBefore(entry.key, readTime, entry.value);
    }
  }

  /// Returns true if the [newQueryData] should be persisted during an update of an active target. [QueryData] should
  /// always be persisted when a target is being released and should not call this function.
  ///
  /// While the target is active, [QueryData] updates can be omitted when nothing about the target has changed except
  /// metadata like the resume token or snapshot version. Occasionally it's worth the extra write to prevent these
  /// values from getting too stale after a crash, but this doesn't have to be too frequent.
  static bool _shouldPersistQueryData(
    QueryData oldQueryData,
    QueryData newQueryData,
    TargetChange? change,
  ) {
    // Any resume token is interesting if there isn't one already.
    if (oldQueryData.resumeToken.isEmpty) {
      return true;
    }

    // Don't allow resume token changes to be buffered indefinitely. This allows us to be reasonably up-to-date after a
    // crash and avoids needing to loop over all active queries on shutdown. Especially in the browser we may not get
    // time to do anything interesting while the current tab is closing.
    final int newSeconds = newQueryData.snapshotVersion.timestamp.seconds;
    final int oldSeconds = oldQueryData.snapshotVersion.timestamp.seconds;
    final int timeDelta = newSeconds - oldSeconds;
    if (timeDelta >= _resultTokenMaxAgeSeconds) {
      return true;
    }

    // Update the query cache if sufficient time has passed since the last persisted last limbo free snapshot version.
    final int newLimboFreeSeconds =
        newQueryData.lastLimboFreeSnapshotVersion.timestamp.seconds;
    final int oldLimboFreeSeconds =
        oldQueryData.lastLimboFreeSnapshotVersion.timestamp.seconds;
    final int limboFreeTimeDelta = newLimboFreeSeconds - oldLimboFreeSeconds;
    if (limboFreeTimeDelta >= _resultTokenMaxAgeSeconds) {
      return true;
    }

    // Otherwise if the only thing that has changed about a target is its resume token it's not worth persisting. Note
    // that the [RemoteStore] keeps an in-memory view of the currently active targets which includes the current resume
    // token, so stream failure or user changes will still use an up-to-date resume token regardless of what we do here.
    if (change == null) {
      return false;
    }
    final int changes =
        change.addedDocuments.length +
        change.modifiedDocuments.length +
        change.removedDocuments.length;
    return changes > 0;
  }

  /// Notify the local store of the changed views to locally pin / unpin documents.
  ///
  /// The advanced last limbo free snapshot versions are persisted by the primary client only: a client that knows it
  /// is not primary passes false for [persistLimboFreeVersions] and does not try (in the JS SDK no client persists
  /// them). A client that believes it is primary tries, and a lost lease then fails that part quietly.
  Future<void> notifyLocalViewChanges(
    List<LocalViewChanges> viewChanges, {
    bool persistLimboFreeVersions = true,
  }) async {
    try {
      await _notifyLocalViewChanges(
        viewChanges,
        persistLimboFreeVersions: persistLimboFreeVersions,
      );
    } catch (e) {
      if (!isRecoverablePersistenceError(e)) {
        rethrow;
      }
      // As JS: the sequence numbers of the documents of these views were not advanced, which may let the garbage
      // collector remove them earlier than it would have, but does not make the data inconsistent. The last limbo free
      // snapshot versions are still advanced in memory.
      Log.d('LocalStore', 'Failed to update sequence numbers: $e');
      for (final LocalViewChanges viewChange in viewChanges) {
        final QueryData? queryData = _targetIds[viewChange.targetId];
        if (!viewChange.fromCache && queryData != null) {
          _targetIds[viewChange.targetId] = queryData
              .withLastLimboFreeSnapshotVersion(queryData.snapshotVersion);
        }
      }
    }
  }

  Future<void> _notifyLocalViewChanges(
    List<LocalViewChanges> viewChanges, {
    required bool persistLimboFreeVersions,
  }) async {
    final List<QueryData> toPersist = <QueryData>[];
    await _persistence.runTransaction('notifyLocalViewChanges', () async {
      for (final LocalViewChanges viewChange in viewChanges) {
        if (!_targetIds.containsKey(viewChange.targetId)) {
          // The target was released while the view change was in flight: pinning documents for it would never be
          // undone.
          continue;
        }
        _localViewReferences.addReferences(
          viewChange.added,
          viewChange.targetId,
        );
        final ImmutableSortedSet<DocumentKey> removed = viewChange.removed;
        for (final DocumentKey key in removed) {
          await _persistence.referenceDelegate.removeReference(key);
        }
        _localViewReferences.removeReferences(removed, viewChange.targetId);

        if (!viewChange.fromCache) {
          final QueryData queryData = _targetIds[viewChange.targetId]!;

          // Advance the last limbo free snapshot version
          final SnapshotVersion lastLimboFreeSnapshotVersion =
              queryData.snapshotVersion;
          final QueryData updatedQueryData = queryData
              .withLastLimboFreeSnapshotVersion(lastLimboFreeSnapshotVersion);
          _targetIds[viewChange.targetId] = updatedQueryData;

          if (_shouldPersistQueryData(queryData, updatedQueryData, null)) {
            toPersist.add(updatedQueryData);
          }
        }
      }
    });
    if (toPersist.isEmpty || !persistLimboFreeVersions) {
      return;
    }
    // Only the primary client writes target data (as in the JS SDK, where this update is not persisted at all): the
    // in-memory target data of a secondary client is not updated by remote events and would overwrite the resume token
    // that the primary client stored.
    try {
      await _persistence.runPrimaryTransaction(
        'Persist last limbo free snapshot versions',
        () async {
          for (final QueryData queryData in toPersist) {
            await _queryCache.updateQueryData(queryData);
          }
        },
      );
    } on FirestoreException catch (e) {
      if (!isPrimaryLeaseLoss(e)) {
        rethrow;
      }
      Log.d(
        _tag,
        'Not primary: the last limbo free snapshot versions are not persisted',
      );
    }
  }

  /// Returns the mutation batch after the passed in `batchId` in the mutation queue or null if empty.
  ///
  /// [afterBatchId] The batch to search after, or -1 for the first mutation in the queue.
  ///
  /// Returns the next mutation or null if there wasn't one.
  ///
  /// Skips the batches of the other live clients of a shared cache unless [sendsOtherClientsBatches].
  ///
  /// The remote store sends the batches it gets here: a batch returned once is never merged into by [writeLocally]
  /// (see [mergeUnsentWrites]).
  ///
  /// Returns null while the queue is merged ([mergingQueuedWrites]): no batch is sent before the merge is done, so
  /// that every batch can still be merged. The sync engine fills the write pipeline when the merge ends.
  Future<MutationBatch?> getNextMutationBatch(int afterBatchId) async {
    if (_queuedWritesMerge != null) {
      return null;
    }
    final MutationBatch? batch = await _mutationQueue
        .getNextMutationBatchAfterBatchId(
          afterBatchId,
          skipOtherClients: !sendsOtherClientsBatches,
        );
    if (batch != null && batch.batchId > _highestBatchIdHandedOut) {
      _highestBatchIdHandedOut = batch.batchId;
    }
    return batch;
  }

  /// The highest batch id that [getNextMutationBatch] returned, in this session. It only grows (also across a restart
  /// of the network or a change of user, which empty the write pipeline): a batch at or below it may be in the write
  /// pipeline of the remote store, or on the wire.
  int _highestBatchIdHandedOut = MutationBatch.unknown;

  /// NOT IN THE OFFICIAL SDKS: whether [writeLocally] merges a write into the pending write of the same document that
  /// was not sent yet (`PersistentCacheSettings.mergeUnsentWrites` and `MemoryCacheSettings.mergeUnsentWrites`, which
  /// document the conditions). Set by the client at start; false by default.
  bool mergeUnsentWrites = false;

  /// Whether this client sends the batches that other clients of a shared cache wrote: only when the clients share
  /// the state of their batches, so that the client that wrote one learns its result. Set by the sync engine.
  bool sendsOtherClientsBatches = false;

  /// Returns the highest batch id of the current user's mutation queue (the newest batch that was not yet acknowledged
  /// or rejected), or [MutationBatch.unknown] if there are no pending writes.
  Future<int> getHighestUnacknowledgedBatchId() {
    return _mutationQueue.getHighestUnacknowledgedBatchId();
  }

  /// Returns the number of batches in the current user's mutation queue: the writes the backend has not acknowledged
  /// or rejected yet. In a transaction, so that a SQLite queue sees what other clients of the cache committed.
  Future<int> getPendingWriteCount() {
    return _persistence.runTransactionAndReturn(
      'Get pending write count',
      () => _mutationQueue.getMutationBatchCount(),
    );
  }

  /// Like [getHighestUnacknowledgedBatchId], among the batches that this client sends (see [getNextMutationBatch]): the
  /// batch whose acknowledgement completes `waitForPendingWrites`.
  Future<int> getHighestBatchIdToSend() {
    return _mutationQueue.getHighestUnacknowledgedBatchId(
      skipOtherClients: !sendsOtherClientsBatches,
    );
  }

  /// Returns the current value of a document with a given key, or null if not found.
  Future<MaybeDocument?> readDocument(DocumentKey key) async {
    return _localDocuments.getDocument(key);
  }

  /// Assigns the given target an internal id so that its results can be pinned so they don't get GC'd. A target must
  /// be allocated in the local store before the store can be used to manage its view.
  ///
  /// Allocating an already allocated target will return the existing [QueryData] for that target.
  Future<QueryData> allocateTarget(Target target) async {
    late int targetId;
    late QueryData cached;
    // One transaction, as in JS, so that a failing persistence fails the listen whether or not the target is cached.
    await _persistence.runTransaction('Allocate target', () async {
      // This client, or another client of the same cache, may have listened to the target before.
      final QueryData? existing = await _queryCache.getQueryData(target);
      if (existing != null) {
        // TODO(long1eu): freshen last accessed date?
        cached = existing;
        targetId = cached.targetId;
        return;
      }
      _targetIdGenerator.advancePast(_queryCache.highestTargetId);
      targetId = _targetIdGenerator.nextId;
      cached = QueryData(
        target,
        targetId,
        _persistence.referenceDelegate.currentSequenceNumber,
        QueryPurpose.listen,
      );

      await _queryCache.addQueryData(cached);
    });

    // Several queries may map to the same target (e.g. a limit query and a mirroring limitToLast query), in which case
    // the target is already active and its in-memory data must not be replaced.
    // A newer persisted state (another client, the primary, updated the target) replaces the in-memory one.
    final QueryData? active = _targetIds[targetId];
    if (active != null &&
        cached.snapshotVersion.compareTo(active.snapshotVersion) <= 0) {
      return active;
    }
    _targetIds[targetId] = cached;
    _targetIdByTarget[target] = targetId;
    return cached;
  }

  /// Returns the [QueryData] as seen by the [LocalStore], including updates that may have not yet been persisted to
  /// the [QueryCache].
  @visibleForTesting
  Future<QueryData?> getQueryData(Target target) async {
    final int? targetId = _targetIdByTarget[target];
    if (targetId != null) {
      return _targetIds[targetId];
    }
    return _queryCache.getQueryData(target);
  }

  /// Unpin all the documents associated with the given target.
  ///
  /// Releasing a non-existing target is an error.
  ///
  /// Recording the final state of the target in the persisted target data is primary-only (as in the JS SDK). With
  /// [keepPersistedTargetData] (a client that is not primary), or when this client turns out not to be primary, the
  /// target is only released in memory: the target data was recorded while the target was active, so the loss is a
  /// slightly older sequence number for the LRU garbage collector.
  ///
  /// When the persistence fails (see [isRecoverablePersistenceError]) the target is released in memory all the same (as
  /// JS): the release only records the final state of the target, which has been recorded periodically while the
  /// target was active.
  Future<void> releaseTarget(
    int targetId, {
    bool keepPersistedTargetData = false,
  }) async {
    final QueryData? cachedQueryData = _targetIds[targetId];
    hardAssertLazy(
      cachedQueryData != null,
      () => 'Tried to release nonexistent target: $targetId',
    );
    try {
      await _releaseTargetInTransaction(
        targetId,
        keepPersistedTargetData: keepPersistedTargetData,
      );
    } catch (e) {
      if (!isRecoverablePersistenceError(e)) {
        rethrow;
      }
      Log.d(_tag, 'Failed to update sequence numbers for target $targetId: $e');
      _localViewReferences.removeReferencesForId(targetId);
      _targetIds.remove(targetId);
      _targetIdByTarget.remove(cachedQueryData!.target);
    }
  }

  Future<void> _releaseTargetInTransaction(
    int targetId, {
    required bool keepPersistedTargetData,
  }) async {
    if (!keepPersistedTargetData) {
      try {
        return await _persistence.runPrimaryTransaction(
          'Release target',
          () => _releaseTarget(targetId, keepPersistedTargetData: false),
        );
      } on FirestoreException catch (e) {
        if (!isPrimaryLeaseLoss(e)) {
          rethrow;
        }
        Log.d(
          _tag,
          'Not primary: target $targetId is released without updating its persisted data',
        );
      }
    }
    return _persistence.runTransaction(
      'Release target',
      () => _releaseTarget(targetId, keepPersistedTargetData: true),
    );
  }

  Future<void> _releaseTarget(
    int targetId, {
    required bool keepPersistedTargetData,
  }) async {
    final QueryData? cachedQueryData = _targetIds[targetId];
    hardAssertLazy(
      cachedQueryData != null,
      () => 'Tried to release nonexistent target: $targetId',
    );
    final QueryData queryData = cachedQueryData!;

    // References for documents sent via Watch are automatically removed when we delete a query's target data from the
    // reference delegate. Since this does not remove references for locally mutated documents, we have to remove the
    // target associations for these documents manually.
    final ImmutableSortedSet<DocumentKey> removedReferences =
        _localViewReferences.removeReferencesForId(queryData.targetId);
    for (final DocumentKey key in removedReferences) {
      await _persistence.referenceDelegate.removeReference(key);
    }
    // Note: This also updates the query cache with the in-memory query data (resume token, last limbo free snapshot
    // version) that may not have been persisted yet.
    if (!keepPersistedTargetData) {
      await _persistence.referenceDelegate.removeTarget(queryData);
    }
    _targetIds.remove(queryData.targetId);
    _targetIdByTarget.remove(queryData.target);
  }

  /// Returns the documents changed by the mutation batch [batchId], or null if the batch is neither in the mutation
  /// queue nor cached (see [_documentKeysByBatchId]). Multi-client only.
  Future<ImmutableSortedMap<DocumentKey, MaybeDocument>?>
  lookupMutationDocuments(int batchId) {
    return _persistence.runTransactionAndReturn(
      'Lookup mutation documents',
      () async {
        Set<DocumentKey>? keys = _documentKeysByBatchId[batchId];
        if (keys == null) {
          final MutationBatch? batch = await _mutationQueue.lookupMutationBatch(
            batchId,
          );
          if (batch == null) {
            return null;
          }
          keys = _documentKeysByBatchId[batchId] = batch.keys;
        }
        return _localDocuments.getDocuments(keys);
      },
    );
  }

  /// The ids of the clients of the persistence that are alive, this one included. Multi-client only.
  Future<List<String>> getActiveClients() => _persistence.getActiveClients();

  /// Forgets the keys of the mutation batch [batchId] once its result is known. Multi-client only.
  void removeCachedMutationBatchMetadata(int batchId) {
    _documentKeysByBatchId.remove(batchId);
  }

  /// Returns the target of [targetId], from the targets of this client or from the query cache. Multi-client only: the
  /// primary client listens to the targets of the other clients.
  Future<Target?> getCachedTarget(int targetId) async {
    final QueryData? active = _targetIds[targetId];
    if (active != null) {
      return active.target;
    }
    return _persistence.runTransactionAndReturn('Get target data', () async {
      // PORTING NOTE: the query cache has no lookup by target id.
      Target? target;
      await _queryCache.forEachTarget((QueryData queryData) {
        if (queryData.targetId == targetId) {
          target = queryData.target;
        }
      });
      return target;
    });
  }

  /// Returns the remote documents of [collectionGroup] that were read since the last call (on the first call: since
  /// the start of the cache), and remembers the highest read time. Multi-client only: a secondary client reads the
  /// documents that the primary client received.
  Future<ImmutableSortedMap<DocumentKey, MaybeDocument>> getNewDocumentChanges(
    String collectionGroup,
  ) async {
    final SnapshotVersion readTime =
        _collectionGroupReadTime[collectionGroup] ?? SnapshotVersion.none;
    final Map<DocumentKey, ReadDocument> changed = await _persistence
        .runTransactionAndReturn(
          'Get new document changes',
          () => _remoteDocuments.getAllForCollectionGroup(
            collectionGroup,
            IndexOffset.createSuccessor(
              readTime,
              FieldIndex.initialLargestBatchId,
            ),
            0x7fffffff,
          ),
        );
    ImmutableSortedMap<DocumentKey, MaybeDocument> changes =
        DocumentCollections.emptyMaybeDocumentMap();
    for (final MapEntry<DocumentKey, ReadDocument> entry in changed.entries) {
      changes = changes.insert(entry.key, entry.value.document);
      final String group = entry.key.collectionGroup;
      final SnapshotVersion current =
          _collectionGroupReadTime[group] ?? SnapshotVersion.none;
      if (entry.value.readTime.compareTo(current) > 0) {
        _collectionGroupReadTime[group] = entry.value.readTime;
      }
    }
    return changes;
  }

  /// Runs the specified query against the local store and returns the results, potentially taking advantage of query
  /// data from previous executions (such as the set of remote keys).
  ///
  /// [usePreviousResults] is whether results from previous executions can be used to optimize this query execution.
  ///
  /// PORTING NOTE: the JS SDK's `localStoreExecuteQuery` also advances the read time of each collection group with the
  /// read times of the returned documents (`setMaxReadTime`), so that the next [getNewDocumentChanges] of a secondary
  /// client returns only documents read after them. The documents of the port carry no read time and the query
  /// engine returns plain documents, so this is not done: the first [getNewDocumentChanges] of a collection group
  /// returns all of its cached documents. The views filter them, so the results are the same; only the work differs.
  Future<QueryResult> executeQuery(
    Query query, {
    required bool usePreviousResults,
  }) async {
    final QueryData? queryData = await getQueryData(query.toTarget());
    SnapshotVersion lastLimboFreeSnapshotVersion = SnapshotVersion.none;
    ImmutableSortedSet<DocumentKey> remoteKeys = DocumentKey.emptyKeySet;

    if (queryData != null) {
      lastLimboFreeSnapshotVersion = queryData.lastLimboFreeSnapshotVersion;
      remoteKeys = await _queryCache.getMatchingKeysForTargetId(
        queryData.targetId,
      );
    }

    final ImmutableSortedMap<DocumentKey, Document> documents =
        await _queryEngine.getDocumentsMatchingQuery(
          query,
          usePreviousResults
              ? lastLimboFreeSnapshotVersion
              : SnapshotVersion.none,
          usePreviousResults ? remoteKeys : DocumentKey.emptyKeySet,
        );
    return QueryResult(documents, remoteKeys);
  }

  /// Returns the keys of the documents that are associated with the given target id in the remote table.
  Future<ImmutableSortedSet<DocumentKey>> getRemoteDocumentKeys(int targetId) {
    return _queryCache.getMatchingKeysForTargetId(targetId);
  }

  Future<void> _applyWriteToRemoteDocuments(
    MutationBatchResult batchResult,
  ) async {
    final MutationBatch batch = batchResult.batch;
    final Set<DocumentKey> docKeys = batch.keys;
    for (final DocumentKey docKey in docKeys) {
      final MaybeDocument? remoteDoc = await _remoteDocuments.get(docKey);
      MaybeDocument? doc = remoteDoc;
      final SnapshotVersion? ackVersion = batchResult.docVersions[docKey];
      hardAssert(
        ackVersion != null,
        'docVersions should contain every doc in the write.',
      );

      if (doc == null || _shouldApplyAcknowledgedWrite(doc, ackVersion!)) {
        doc = batch.applyToRemoteDocument(docKey, doc, batchResult);
        if (doc == null) {
          hardAssertLazy(
            remoteDoc == null,
            () =>
                'Mutation batch ${batch.batchId} applied to document $docKey resulted in null.',
          );
        } else {
          await _remoteDocuments.add(doc, batchResult.commitVersion);
        }
      }
    }

    await _mutationQueue.removeMutationBatch(batch);
  }

  /// Whether an acknowledged write still has to be applied to the cached [doc], given the version the backend
  /// reports for the document after the write.
  ///
  /// A cached document that is newer than the acknowledgement already contains the write (the watch stream
  /// delivered it first), and an older acknowledgement must never overwrite it. That is the upstream rule
  /// (`doc.version < ackVersion`).
  ///
  /// PORTING NOTE: the port also applies the write when the versions are equal and the cached document is itself
  /// only the result of earlier acknowledgements (it has committed mutations; it did not come from the backend).
  /// The backend reports an unchanged update time for a write that did not change the document, for example a write
  /// that is sent again after its acknowledgement was lost. The backend document at that version includes the
  /// write, but the estimate in the cache may not, and upstream then drops the write from the cache until the
  /// document is read from the backend again. A document that came from the backend at that version is left alone,
  /// as upstream does.
  static bool _shouldApplyAcknowledgedWrite(
    MaybeDocument doc,
    SnapshotVersion ackVersion,
  ) {
    final int comparison = doc.version.compareTo(ackVersion);
    if (comparison != 0) {
      return comparison < 0;
    }
    return doc is UnknownDocument ||
        (doc is Document && doc.hasCommittedMutations) ||
        (doc is NoDocument && doc.hasCommittedMutations);
  }

  /// Runs one collection of [garbageCollector] in a primary transaction, keeping the targets that are currently
  /// listened to.
  Future<LruGarbageCollectorResults> collectGarbage(
    LruGarbageCollector garbageCollector,
  ) {
    return _persistence.runPrimaryTransaction(
      'Collect garbage',
      () => garbageCollector.collect(_targetIds.keys.toSet()),
    );
  }

  /// Returns whether the given bundle has already been loaded and its create time is newer or equal to the currently
  /// loading bundle.
  Future<bool> hasNewerBundle(BundleMetadata bundleMetadata) {
    return _persistence.runTransactionAndReturn<bool>(
      'Has newer bundle',
      () async {
        final BundleMetadata? cachedMetadata = await _bundleCache
            .getBundleMetadata(bundleMetadata.bundleId);
        return cachedMetadata != null &&
            cachedMetadata.createTime.compareTo(bundleMetadata.createTime) >= 0;
      },
    );
  }

  @override
  Future<void> saveBundle(BundleMetadata bundleMetadata) {
    return _persistence.runTransaction(
      'Save bundle',
      () => _bundleCache.saveBundleMetadata(bundleMetadata),
    );
  }

  @override
  Future<ImmutableSortedMap<DocumentKey, MaybeDocument>> applyBundledDocuments(
    ImmutableSortedMap<DocumentKey, MaybeDocument> documents,
    String bundleId, {
    Map<DocumentKey, SnapshotVersion>? readTimes,
  }) async {
    // Allocates a target to hold all document keys from the bundle, such that they will not get garbage collected right
    // away.
    final QueryData umbrellaQueryData = await allocateTarget(
      _newUmbrellaQuery(bundleId).toTarget(),
    );

    return _persistence.runTransactionAndReturn<
      ImmutableSortedMap<DocumentKey, MaybeDocument>
    >('Apply bundle documents', () async {
      ImmutableSortedSet<DocumentKey> documentKeys = DocumentKey.emptyKeySet;
      final Map<DocumentKey, MaybeDocument> documentMap =
          <DocumentKey, MaybeDocument>{};

      for (final MapEntry<DocumentKey, MaybeDocument> entry in documents) {
        final DocumentKey documentKey = entry.key;
        final MaybeDocument document = entry.value;

        if (document is Document) {
          documentKeys = documentKeys.insert(documentKey);
        }
        documentMap[documentKey] = document;
      }

      await _queryCache.removeMatchingKeysForTargetId(
        umbrellaQueryData.targetId,
      );
      await _queryCache.addMatchingKeys(
        documentKeys,
        umbrellaQueryData.targetId,
      );

      final Set<DocumentKey> existenceChangedKeys = <DocumentKey>{};
      final Map<DocumentKey, MaybeDocument> changedDocs =
          await _populateBundledDocumentChanges(
            documentMap,
            readTimes,
            existenceChangedKeys,
          );
      return _localDocuments.getLocalViewOfDocuments(
        changedDocs,
        existenceChangedKeys,
      );
    });
  }

  /// Populates the remote document cache with the documents from a bundle. Returns the document changes resulting from
  /// applying those documents.
  ///
  /// Each document is stored with its read time from [readTimes] (the bundle's document metadata, as the Android SDK
  /// does since the MutableDocument refactor), or with its version if there is none.
  Future<Map<DocumentKey, MaybeDocument>> _populateBundledDocumentChanges(
    Map<DocumentKey, MaybeDocument> documents,
    Map<DocumentKey, SnapshotVersion>? readTimes,
    Set<DocumentKey> existenceChangedKeys,
  ) async {
    final Map<DocumentKey, MaybeDocument> changedDocs =
        <DocumentKey, MaybeDocument>{};

    // Each loop iteration only affects its 'own' doc, so it's safe to get all the remote documents in advance in a
    // single call.
    final Map<DocumentKey, MaybeDocument?> existingDocs = await _remoteDocuments
        .getAll(documents.keys);

    for (final MapEntry<DocumentKey, MaybeDocument> entry
        in documents.entries) {
      final DocumentKey key = entry.key;
      final MaybeDocument doc = entry.value;
      final MaybeDocument? existingDoc = existingDocs[key];
      if ((doc is Document) != (existingDoc is Document)) {
        existenceChangedKeys.add(key);
      }

      // Note: The order of the steps below is important, since we want to ensure that rejected limbo resolutions (which
      // fabricate NoDocuments with SnapshotVersion.none) never add documents to cache.
      if (doc is NoDocument && doc.version == SnapshotVersion.none) {
        // NoDocuments with SnapshotVersion.none are used in manufactured events. We remove these documents from cache
        // since we lost access.
        await _remoteDocuments.remove(doc.key);
        changedDocs[key] = doc;
      } else if (existingDoc == null ||
          doc.version.compareTo(existingDoc.version) > 0 ||
          (doc.version.compareTo(existingDoc.version) == 0 &&
              existingDoc.hasPendingWrites)) {
        hardAssert(
          doc.version != SnapshotVersion.none,
          'Cannot add a document when the remote version is zero',
        );
        await _remoteDocuments.add(doc, readTimes?[key] ?? doc.version);
        changedDocs[key] = doc;
      } else {
        Log.d(
          'LocalStore',
          'Ignoring outdated bundle document for $key. Current version: ${existingDoc.version}  Bundle version: '
              '${doc.version}',
        );
      }
    }
    return changedDocs;
  }

  @override
  Future<void> saveNamedQuery(
    NamedQuery namedQuery,
    ImmutableSortedSet<DocumentKey> documentKeys,
  ) async {
    // Allocate a target for the named query such that it can be resumed from associated read time if users use it to
    // listen.
    // NOTE: this also means if no corresponding target exists, the new target will remain active and will not get
    // collected, unless users happen to unlisten the query somehow.
    final QueryData existingQueryData = await allocateTarget(
      namedQuery.bundledQuery.toQuery().toTarget(),
    );
    final int targetId = existingQueryData.targetId;

    await _persistence.runTransaction('Saved named query', () async {
      // Only update the matching documents if it is newer than what the SDK already has
      if (namedQuery.readTime.compareTo(existingQueryData.snapshotVersion) >
          0) {
        // Update existing target data because the query from the bundle is newer.
        final QueryData newQueryData = existingQueryData.copyWith(
          snapshotVersion: namedQuery.readTime,
          resumeToken: Uint8List(0),
          sequenceNumber: existingQueryData.sequenceNumber,
        );
        _targetIds[targetId] = newQueryData;

        await _queryCache.updateQueryData(newQueryData);
        await _queryCache.removeMatchingKeysForTargetId(targetId);
        await _queryCache.addMatchingKeys(documentKeys, targetId);
      }

      await _bundleCache.saveNamedQuery(namedQuery);
    });
  }

  /// Returns the [NamedQuery] associated with [queryName] or null if not found.
  Future<NamedQuery?> getNamedQuery(String queryName) {
    return _persistence.runTransactionAndReturn<NamedQuery?>(
      'Get named query',
      () => _bundleCache.getNamedQuery(queryName),
    );
  }

  /// Adds mutation batches written by another SDK (the import of the JS SDK's cache) to the mutation queues of their
  /// users, in their order, with new batch ids, and saves the document overlays they imply. [currentUser] is the user
  /// of this local store. [inTransaction] runs last, in the same transaction: the importer records there what it
  /// imported, so that the batches and the record are committed together or not at all.
  ///
  /// Nothing is written, and [ImportedMutationBatches.nonEmptyQueues] names the users, when the mutation queue of one
  /// of the users of [batchesByUser] is not empty: the imported batches were written before the ones in the queue, and
  /// appending them would send them after those.
  ///
  /// PORTING NOTE: not in the official SDKs.
  Future<ImportedMutationBatches> importMutationBatches(
    Map<User, List<MutationBatch>> batchesByUser,
    User currentUser,
    Future<void> Function() inTransaction,
  ) {
    return _persistence.runTransactionAndReturn<
      ImportedMutationBatches
    >('Import mutation batches', () async {
      // The queue of the current user is the instance of this store: a SQLite queue counts its batches in memory.
      MutationQueue queueOf(User user) => user == currentUser
          ? _mutationQueue
          : _persistence.getMutationQueue(user);

      final List<User> nonEmpty = <User>[];
      for (final MapEntry<User, List<MutationBatch>> entry
          in batchesByUser.entries) {
        if (entry.value.isEmpty) {
          continue;
        }
        final MutationQueue queue = queueOf(entry.key);
        if (entry.key != currentUser) {
          await queue.start();
        }
        if (!await queue.isEmpty()) {
          nonEmpty.add(entry.key);
        }
      }
      if (nonEmpty.isNotEmpty) {
        return ImportedMutationBatches(
          const <int>[],
          DocumentCollections.emptyMaybeDocumentMap(),
          nonEmpty,
        );
      }

      // The current user first: its queue read the next batch id when it started. The queue of each other user reads
      // it when it starts, after the batches added before.
      final List<User> users = <User>[
        if (batchesByUser.containsKey(currentUser)) currentUser,
        for (final User user in batchesByUser.keys)
          if (user != currentUser) user,
      ];
      final List<int> currentUserBatchIds = <int>[];
      Set<DocumentKey> currentUserKeys = <DocumentKey>{};
      for (final User user in users) {
        final List<MutationBatch> batches = batchesByUser[user]!;
        if (batches.isEmpty) {
          continue;
        }
        final MutationQueue queue = queueOf(user);
        if (user != currentUser) {
          await queue.start();
        }
        final Set<DocumentKey> keys = <DocumentKey>{};
        for (final MutationBatch batch in batches) {
          final MutationBatch added = await queue.addMutationBatch(
            batch.localWriteTime,
            batch.baseMutations,
            batch.mutations,
          );
          keys.addAll(added.keys);
          if (user == currentUser) {
            currentUserBatchIds.add(added.batchId);
            _documentKeysByBatchId[added.batchId] = added.keys;
          }
        }
        final LocalDocumentsView view = user == currentUser
            ? _localDocuments
            : LocalDocumentsView(
                remoteDocumentCache: _remoteDocuments,
                mutationQueue: queue,
                documentOverlayCache: _persistence.getDocumentOverlayCache(
                  user,
                ),
                indexManager: _persistence.indexManager,
              );
        await view.recalculateAndSaveOverlays(keys);
        if (user == currentUser) {
          currentUserKeys = keys;
        }
      }
      // The batch ids are global: the queue of this store reads the next one again, after the other users' batches.
      await _mutationQueue.start();
      await inTransaction();

      return ImportedMutationBatches(
        currentUserBatchIds,
        await _localDocuments.getDocuments(currentUserKeys),
        const <User>[],
      );
    });
  }

  /// Creates a new query using the given bundle name, which will be used to hold the keys of all documents from the
  /// bundle in query-document mappings. This ensures that the loaded documents do not get garbage collected right away.
  static Query _newUmbrellaQuery(String bundleName) {
    // It is OK that the path used for the query is not valid, because this will not be read and queried.
    return Query(ResourcePath.fromString('__bundle__/docs/$bundleName'));
  }
}

/// The result of [LocalStore.importMutationBatches].
class ImportedMutationBatches {
  /// Creates the result of an import of mutation batches.
  const ImportedMutationBatches(
    this.currentUserBatchIds,
    this.currentUserChanges,
    this.nonEmptyQueues,
  );

  /// The new ids of the batches added to the queue of the current user.
  final List<int> currentUserBatchIds;

  /// The local view of the documents that the batches of the current user write.
  final ImmutableSortedMap<DocumentKey, MaybeDocument> currentUserChanges;

  /// The users whose queue was not empty: nothing was imported when there is one.
  final List<User> nonEmptyQueues;
}

/// The result of [LocalStore.handleUserChangeWithBatchIds].
class UserChangeResult {
  /// Creates the result of a user change.
  const UserChangeResult(
    this.affectedDocuments,
    this.removedBatchIds,
    this.addedBatchIds,
  );

  /// The documents that (potentially) changed: the ones written by the batches of either user.
  final ImmutableSortedMap<DocumentKey, MaybeDocument> affectedDocuments;

  /// The batches of the previous user.
  final List<int> removedBatchIds;

  /// The batches of the new user.
  final List<int> addedBatchIds;
}

/// NOT IN THE OFFICIAL SDKS: a merge that [LocalStore.mergeQueuedWrites] made: the write of the batch [mergedBatchId]
/// was merged into the batch [batchId], and [mergedBatchId] is gone.
class MergedBatch {
  /// Creates a record of the merge of the batch [mergedBatchId] into [batchId].
  const MergedBatch({required this.mergedBatchId, required this.batchId});

  /// The id of the batch that was merged into another one and no longer exists.
  final int mergedBatchId;

  /// The id of the batch that absorbed the merged one.
  final int batchId;

  @override
  String toString() => 'MergedBatch{$mergedBatchId into $batchId}';
}

/// Where the merge of the queue is (see [LocalStore.startMergingQueuedWrites]): the batches up to [afterBatchId] are
/// merged; [done] when there is no batch after it.
class _QueuedWritesMerge {
  const _QueuedWritesMerge(this.afterBatchId, {this.done = false});

  final int afterBatchId;

  final bool done;
}

/// A write that replaces the pending write in [replaced] (see [LocalStore._findUnsentWriteMerge]).
class _UnsentWriteMerge {
  const _UnsentWriteMerge(this.replaced, this.mutation);

  /// The batch that is removed.
  final MutationBatch replaced;

  /// The only mutation of the new batch, whose base mutations are [mergedBaseMutations].
  final Mutation mutation;
}

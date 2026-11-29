// File created by
// Lung Razvan <long1eu>
// on 24/09/2018

/// @docImport 'package:cloud_firestore_dart/src/firebase/firestore/local/local_store.dart';
/// @docImport 'package:cloud_firestore_dart/src/firebase/firestore/remote/remote_store.dart';
library;

import 'dart:typed_data';

import 'package:cloud_firestore_dart/src/database_collection/database_collection.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/document_view_change.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/target.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/query_data.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/local/query_purpose.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/database_id.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/document.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/document_key.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/maybe_document.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/no_document.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/snapshot_version.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/bloom_filter.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/remote_event.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/target_change.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/target_state.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/watch_change.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/assert.dart';
import 'package:cloud_firestore_dart/src/proto/google/firestore/v1/index.dart'
    as proto;
import 'package:firebase_app_dart/internal.dart';

/// A helper class to accumulate watch changes into a [RemoteEvent] and other target information.
class WatchChangeAggregator {
  /// Creates an aggregator that reads the targets it needs to know about (their remote keys,
  /// queries and the database id) from [_targetMetadataProvider].
  WatchChangeAggregator(this._targetMetadataProvider);

  final TargetMetadataProvider _targetMetadataProvider;

  /// The internal state of all tracked targets.
  final Map<int, TargetState> _targetStates = <int, TargetState>{};

  /// Keeps track of the documents to update since the last raised snapshot.
  Map<DocumentKey, MaybeDocument> _pendingDocumentUpdates =
      <DocumentKey, MaybeDocument>{};

  /// The targets that added each document of [_pendingDocumentUpdates] since the last raised snapshot (JS
  /// `pendingDocumentUpdatesByTarget`). Removals are not recorded: a limbo target that only saw its document removed,
  /// or saw it through another target, has not received it.
  Map<DocumentKey, Set<int>> _pendingDocumentUpdatesByTarget =
      <DocumentKey, Set<int>>{};

  /// A mapping of document keys to their set of target IDs.
  Map<DocumentKey, Set<int>> _pendingDocumentTargetMapping =
      <DocumentKey, Set<int>>{};

  /// A map of targets with existence filter mismatches. These targets are known to be inconsistent
  /// and their listens needs to be re-established by [RemoteStore], with the given purpose.
  Map<int, QueryPurpose> _pendingTargetResets = <int, QueryPurpose>{};

  static const String _tag = 'WatchChangeAggregator';

  /// Processes and adds the [WatchChangeDocumentChange] to the current set of changes.
  void handleDocumentChange(WatchChangeDocumentChange documentChange) {
    final MaybeDocument? document = documentChange.newDocument;
    final DocumentKey documentKey = documentChange.documentKey;

    for (final int targetId in documentChange.updatedTargetIds) {
      if (document is Document) {
        _addDocumentToTarget(targetId, document);
      } else if (document is NoDocument) {
        _removeDocumentFromTarget(targetId, documentKey, document);
      }
    }

    for (final int targetId in documentChange.removedTargetIds) {
      _removeDocumentFromTarget(
        targetId,
        documentKey,
        documentChange.newDocument,
      );
    }
  }

  /// Processes and adds the [WatchChangeWatchTargetChange] to the current set of changes.
  void handleTargetChange(WatchChangeWatchTargetChange targetChange) {
    for (final int targetId in _getTargetIds(targetChange)) {
      final TargetState? targetState = _targetStates[targetId];
      // An unknown target means the change is for an old target
      // (firebase-js-sdk #9985).
      if (targetState == null) {
        Log.d(
          _tag,
          'handleTargetChange received targetChange for untracked target ID '
          '($targetId) with state (${targetChange.changeType})',
        );
        continue;
      }

      switch (targetChange.changeType) {
        case WatchTargetChangeType.noChange:
          if (_isActiveTarget(targetId)) {
            targetState.updateResumeToken(targetChange.resumeToken);
          }
          break;
        case WatchTargetChangeType.added:
          // We need to decrement the number of pending acks needed from watch for this [targetId].
          targetState.recordTargetResponse();
          if (!targetState.isPending()) {
            // We have a freshly added target, so we need to reset any state that we had previously.
            // This can happen e.g. when remove and add back a target for existence filter
            // mismatches.
            targetState.clearChanges();
          }
          targetState.updateResumeToken(targetChange.resumeToken);
          break;
        case WatchTargetChangeType.removed:
          // We need to keep track of removed targets to we can post-filter and remove any target
          // changes. We need to decrement the number of pending acks needed from watch for this
          // targetId.
          targetState.recordTargetResponse();
          if (!targetState.isPending()) {
            removeTarget(targetId);
          }
          hardAssert(
            targetChange.cause == null,
            'WatchChangeAggregator does not handle errored targets',
          );
          break;
        case WatchTargetChangeType.current:
          if (_isActiveTarget(targetId)) {
            targetState.markCurrent();
            targetState.updateResumeToken(targetChange.resumeToken);
          }
          break;
        case WatchTargetChangeType.reset:
          if (_isActiveTarget(targetId)) {
            // Reset the target and synthesizes removes for all existing documents. The backend will
            // re-add any documents that still match the target before it sends the next global
            // snapshot.
            _resetTarget(targetId);
            targetState.updateResumeToken(targetChange.resumeToken);
          }
          break;
      }
    }
  }

  /// Returns all `targetIds` that the watch change applies to: either the `targetIds` explicitly
  /// listed in the change or the `targetIds` of all currently active targets.
  Iterable<int> _getTargetIds(WatchChangeWatchTargetChange targetChange) {
    final List<int> targetIds = targetChange.targetIds;
    if (targetIds.isNotEmpty) {
      return targetIds;
    } else {
      return _targetStates.keys;
    }
  }

  /// Handles existence filters and synthesizes deletes for filter mismatches. Targets that are
  /// invalidated by filter mismatches are added to `pendingTargetResets`.
  void handleExistenceFilter(
    WatchChangeExistenceFilterWatchChange watchChange,
  ) {
    final int targetId = watchChange.targetId;
    final int expectedCount = watchChange.existenceFilter.count;

    final QueryData? queryData = _queryDataForActiveTarget(targetId);
    if (queryData != null) {
      final Target target = queryData.target;
      if (target.isDocumentQuery) {
        if (expectedCount == 0) {
          // The existence filter told us the document does not exist. We deduce that this document
          // does not exist and apply a deleted document to our updates. Without applying this
          // deleted document there might be another query that will raise this document as part of
          // a snapshot until it is resolved, essentially exposing inconsistency between queries.
          final DocumentKey key = DocumentKey.fromPath(target.path);
          _removeDocumentFromTarget(
            targetId,
            key,
            NoDocument(key, SnapshotVersion.none, hasCommittedMutations: false),
          );
        } else {
          hardAssertLazy(
            expectedCount == 1,
            () => 'Single document existence filter with count: $expectedCount',
          );
        }
      } else {
        final int currentSize = _getCurrentDocumentCountForTarget(targetId);
        if (currentSize != expectedCount) {
          // Apply the bloom filter (if the backend sent one) to identify and mark the removed documents.
          final BloomFilter? bloomFilter = _parseBloomFilter(watchChange);
          final _BloomFilterApplicationStatus status = bloomFilter != null
              ? _applyBloomFilter(bloomFilter, watchChange, currentSize)
              : _BloomFilterApplicationStatus.skipped;

          if (status != _BloomFilterApplicationStatus.success) {
            // Existence filter mismatch that the bloom filter could not resolve: We reset the mapping and raise a new
            // snapshot with [isFromCache:true], and the query is re-run in full.
            _resetTarget(targetId);

            final QueryPurpose purpose =
                status == _BloomFilterApplicationStatus.falsePositive
                ? QueryPurpose.existenceFilterMismatchBloom
                : QueryPurpose.existenceFilterMismatch;
            _pendingTargetResets[targetId] = purpose;
          }
        }
      }
    }
  }

  /// Parses the bloom filter from the `unchanged_names` field of an existence filter. Returns `null` if there is none
  /// or if it is not usable, in which case the caller falls back to a full re-query.
  BloomFilter? _parseBloomFilter(
    WatchChangeExistenceFilterWatchChange watchChange,
  ) {
    final proto.BloomFilter? unchangedNames =
        watchChange.existenceFilter.unchangedNames;

    if (unchangedNames == null || !unchangedNames.hasBits()) {
      return null;
    }

    final BloomFilter bloomFilter;
    try {
      bloomFilter = BloomFilter.create(
        Uint8List.fromList(unchangedNames.bits.bitmap),
        unchangedNames.bits.padding,
        unchangedNames.hashCount,
      );
    } on BloomFilterCreateException catch (e) {
      Log.w(
        _tag,
        'Applying bloom filter failed: (${e.message}); ignoring the bloom filter and falling back to full '
        're-query.',
      );
      return null;
    }

    if (bloomFilter.bitCount == 0) {
      return null;
    }

    return bloomFilter;
  }

  /// Applies the bloom filter to remove the deleted documents, and returns the application status.
  _BloomFilterApplicationStatus _applyBloomFilter(
    BloomFilter bloomFilter,
    WatchChangeExistenceFilterWatchChange watchChange,
    int currentCount,
  ) {
    final int expectedCount = watchChange.existenceFilter.count;
    final int removedDocumentCount = _filterRemovedDocuments(
      bloomFilter,
      watchChange.targetId,
    );

    return expectedCount != currentCount - removedDocumentCount
        ? _BloomFilterApplicationStatus.falsePositive
        : _BloomFilterApplicationStatus.success;
  }

  /// Filters out removed documents based on the bloom filter membership result and returns the number of documents
  /// removed.
  int _filterRemovedDocuments(BloomFilter bloomFilter, int targetId) {
    final ImmutableSortedSet<DocumentKey> existingKeys = _targetMetadataProvider
        .getRemoteKeysForTarget(targetId);
    final DatabaseId databaseId = _targetMetadataProvider.getDatabaseId();
    int removalCount = 0;
    for (final DocumentKey key in existingKeys) {
      final String documentPath =
          'projects/${databaseId.projectId}'
          '/databases/${databaseId.databaseId}'
          '/documents/${key.path.canonicalString}';
      if (!bloomFilter.mightContain(documentPath)) {
        _removeDocumentFromTarget(targetId, key, null);
        removalCount++;
      }
    }
    return removalCount;
  }

  /// Converts the currently accumulated state into a remote event at the provided snapshot version.
  /// Resets the accumulated changes before returning.
  RemoteEvent createRemoteEvent(SnapshotVersion snapshotVersion) {
    final Map<int, TargetChange> targetChanges = <int, TargetChange>{};
    final Set<int> currentTargets = <int>{};

    for (final MapEntry<int, TargetState> entry in _targetStates.entries) {
      final int targetId = entry.key;
      final TargetState targetState = entry.value;

      final QueryData? queryData = _queryDataForActiveTarget(targetId);
      if (queryData != null) {
        if (targetState.isCurrent) {
          currentTargets.add(targetId);
        }
        if (targetState.isCurrent && queryData.target.isDocumentQuery) {
          // Document queries for document that don't exist can produce an empty result set. To
          // update our local cache, we synthesize a document delete if we have not previously
          // received the document. This resolves the limbo state of the document, removing it from
          // [limboDocumentRefs].
          //
          // Only an update this target received counts (as JS, firebase-js-sdk#8474): an update of the document that
          // arrived through another target in the same snapshot window does not resolve the limbo target.
          final DocumentKey key = DocumentKey.fromPath(queryData.target.path);
          if (!(_pendingDocumentUpdatesByTarget[key]?.contains(targetId) ??
                  false) &&
              !_targetContainsDocument(targetId, key)) {
            _removeDocumentFromTarget(
              targetId,
              key,
              NoDocument(key, snapshotVersion, hasCommittedMutations: false),
            );
          }
        }

        if (targetState.hasChanges) {
          targetChanges[targetId] = targetState.toTargetChange();
          targetState.clearChanges();
        }
      }
    }

    final Set<DocumentKey> resolvedLimboDocuments = <DocumentKey>{};

    // We extract the set of limbo-only document updates as the GC logic special-cases documents
    // that do not appear in the query cache.
    for (final MapEntry<DocumentKey, Set<int>> entry
        in _pendingDocumentTargetMapping.entries) {
      final DocumentKey key = entry.key;
      final Set<int> targets = entry.value;

      bool isOnlyLimboTarget = true;

      for (final int targetId in targets) {
        final QueryData? queryData = _queryDataForActiveTarget(targetId);
        if (queryData != null &&
            queryData.purpose != QueryPurpose.limboResolution) {
          isOnlyLimboTarget = false;
          break;
        }
      }

      if (isOnlyLimboTarget) {
        resolvedLimboDocuments.add(key);
      }
    }

    final RemoteEvent remoteEvent = RemoteEvent(
      snapshotVersion: snapshotVersion,
      targetChanges: Map<int, TargetChange>.from(targetChanges),
      targetMismatches: Map<int, QueryPurpose>.from(_pendingTargetResets),
      documentUpdates: Map<DocumentKey, MaybeDocument>.from(
        _pendingDocumentUpdates,
      ),
      resolvedLimboDocuments: Set<DocumentKey>.from(resolvedLimboDocuments),
      currentTargets: currentTargets,
    );

    // Re-initialize the current state to ensure that we do not modify the generated [RemoteEvent].
    _pendingDocumentUpdates = <DocumentKey, MaybeDocument>{};
    _pendingDocumentUpdatesByTarget = <DocumentKey, Set<int>>{};
    _pendingDocumentTargetMapping = <DocumentKey, Set<int>>{};
    _pendingTargetResets = <int, QueryPurpose>{};

    return remoteEvent;
  }

  /// Adds the provided document to the internal list of document updates and its document key to
  /// the given target's mapping.
  void _addDocumentToTarget(int targetId, MaybeDocument document) {
    final TargetState? targetState = _targetStates[targetId];
    if (targetState == null || !_isActiveTarget(targetId)) {
      Log.d(
        _tag,
        'addDocumentToTarget received document for unknown inactive target '
        '($targetId)',
      );
      return;
    }

    final DocumentViewChangeType changeType =
        _targetContainsDocument(targetId, document.key)
        ? DocumentViewChangeType.modified
        : DocumentViewChangeType.added;

    targetState.addDocumentChange(document.key, changeType);

    _pendingDocumentUpdates[document.key] = document;
    (_pendingDocumentUpdatesByTarget[document.key] ??= <int>{}).add(targetId);

    _ensureDocumentTargetMapping(document.key).add(targetId);
  }

  /// Removes the provided document from the target mapping. If the document no inter matches the
  /// target, but the document's state is still known (e.g. we know that the document was deleted or
  /// we received the change that caused the filter mismatch), the new document can be provided to
  /// update the remote document cache.
  void _removeDocumentFromTarget(
    int targetId,
    DocumentKey key,
    MaybeDocument? updatedDocument,
  ) {
    final TargetState? targetState = _targetStates[targetId];
    if (targetState == null || !_isActiveTarget(targetId)) {
      Log.d(
        _tag,
        'removeDocumentFromTarget received document for unknown or inactive '
        'target ($targetId)',
      );
      return;
    }

    if (_targetContainsDocument(targetId, key)) {
      targetState.addDocumentChange(key, DocumentViewChangeType.removed);
    } else {
      // The document may have entered and left the target before we raised a snapshot, so we can
      // just ignore the change.
      targetState.removeDocumentChange(key);
    }

    _ensureDocumentTargetMapping(key).add(targetId);

    if (updatedDocument != null) {
      _pendingDocumentUpdates[key] = updatedDocument;
    }
  }

  /// => Stops tracking [targetId] and drops its accumulated state, so later changes for it are ignored.
  void removeTarget(int targetId) => _targetStates.remove(targetId);

  /// Returns the current count of documents in the target. This includes both the number of
  /// documents that the [LocalStore] considers to be part of the target as well as any accumulated
  /// changes.
  int _getCurrentDocumentCountForTarget(int targetId) {
    final TargetState? targetState = _targetStates[targetId];
    if (targetState == null) {
      return 0;
    }
    final TargetChange targetChange = targetState.toTargetChange();
    return _targetMetadataProvider.getRemoteKeysForTarget(targetId).length +
        targetChange.addedDocuments.length -
        targetChange.removedDocuments.length;
  }

  /// Increment the number of acks needed from watch before we can consider the server to be
  /// 'in-sync' with the client's active targets.
  void recordPendingTargetRequest(int targetId) {
    // For each request we get we need to record we need a response for it.
    TargetState? targetState = _targetStates[targetId];
    if (targetState == null) {
      Log.d(
        _tag,
        'recordPendingTargetRequest set up tracking for target ID $targetId',
      );
      targetState = _targetStates[targetId] = TargetState();
    }
    targetState.recordPendingTargetRequest();
  }

  Set<int> _ensureDocumentTargetMapping(DocumentKey key) {
    return _pendingDocumentTargetMapping[key] ??= <int>{};
  }

  /// Verifies that the user is still interested in this target (by calling `getQueryDataForTarget`)
  /// and that we are not waiting for pending ADDs from watch.
  bool _isActiveTarget(int targetId) {
    return _queryDataForActiveTarget(targetId) != null;
  }

  /// Returns the [QueryData] for an active target (i.e. a target that the user is still interested
  /// in that has no outstanding target change requests).
  QueryData? _queryDataForActiveTarget(int targetId) {
    final TargetState? targetState = _targetStates[targetId];
    // An untracked target is not active either (firebase-js-sdk #9985).
    return targetState == null || targetState.isPending()
        ? null
        : _targetMetadataProvider.getQueryDataForTarget(targetId);
  }

  /// Resets the state of a `Watch` target to its initial state (e.g. sets `current` to false,
  /// clears the resume token and removes its target mapping from all documents).
  void _resetTarget(int targetId) {
    final TargetState? currentState = _targetStates[targetId];
    hardAssert(
      currentState != null && !currentState.isPending(),
      'Should only reset active targets',
    );
    _targetStates[targetId] = TargetState();

    // Trigger removal for any documents currently mapped to this target. These removals will be
    // part of the initial snapshot if [Watch] does not resend these documents.
    final ImmutableSortedSet<DocumentKey> existingKeys = _targetMetadataProvider
        .getRemoteKeysForTarget(targetId);
    for (final DocumentKey key in existingKeys) {
      _removeDocumentFromTarget(targetId, key, null);
    }
  }

  /// Returns whether the LocalStore considers the document to be part of the specified target.
  bool _targetContainsDocument(int targetId, DocumentKey key) {
    final ImmutableSortedSet<DocumentKey> existingKeys = _targetMetadataProvider
        .getRemoteKeysForTarget(targetId);
    return existingKeys.contains(key);
  }
}

/// Interface implemented by [RemoteStore] to expose target metadata to the [WatchChangeAggregator].
class TargetMetadataProvider {
  /// Creates a provider from the three lookups.
  const TargetMetadataProvider({
    required this.getRemoteKeysForTarget,
    required this.getQueryDataForTarget,
    required this.getDatabaseId,
  });

  /// Returns the set of remote document keys for the given target id as of the last raised snapshot
  /// or an empty set of document keys for unknown targets.
  final ImmutableSortedSet<DocumentKey> Function(int targetId)
  getRemoteKeysForTarget;

  /// Returns the [QueryData] for an active target id or 'null' if this query is unknown or has
  /// become inactive.
  final QueryData? Function(int targetId) getQueryDataForTarget;

  /// Returns the database ID of the Firestore instance.
  final DatabaseId Function() getDatabaseId;
}

/// The bloom filter application status while handling an existence filter mismatch.
enum _BloomFilterApplicationStatus { success, skipped, falsePositive }

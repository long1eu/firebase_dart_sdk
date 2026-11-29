// File created by
// Lung Razvan <long1eu>
// on 17/09/2018

import 'package:cloud_firestore_dart/src/database_collection/database_collection.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/document_view_change.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/query.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/document.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/document_key.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/document_set.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/snapshot_version.dart';
import 'package:collection/collection.dart';
import 'package:firebase_app_dart/internal.dart';

/// The possibly states a document can be in w.r.t syncing from local storage to the backend.
enum ViewSnapshotSyncState {
  /// The view has not computed a result yet.
  none,

  /// The result is not confirmed by the backend (from the cache, or waiting on limbo documents).
  local,

  /// The view is current with the backend and has no unresolved limbo documents.
  synced,
}

/// The results of a query at one moment, with what changed since the previous
/// snapshot and whether they are from the cache or have pending writes.
class ViewSnapshot {
  /// Creates a snapshot; see [ViewSnapshot.fromInitialDocuments] for the
  /// snapshot of a first result.
  const ViewSnapshot(
    this.query,
    this.documents,
    this.oldDocuments,
    this.changes,
    this.mutatedKeys, {
    required this.isFromCache,
    required this.didSyncStateChange,
    required this.excludesMetadataChanges,
    required this.hasCachedResults,
    this.readTime = SnapshotVersion.none,
  });

  /// Returns a view snapshot as if all documents in the snapshot were added.
  factory ViewSnapshot.fromInitialDocuments(
    Query query,
    DocumentSet documents,
    ImmutableSortedSet<DocumentKey> mutatedKeys, {
    required bool isFromCache,
    required bool excludesMetadataChanges,
    required bool hasCachedResults,
    SnapshotVersion readTime = SnapshotVersion.none,
  }) {
    final List<DocumentViewChange> viewChanges = <DocumentViewChange>[];
    for (final Document doc in documents) {
      viewChanges.add(DocumentViewChange(DocumentViewChangeType.added, doc));
    }
    return ViewSnapshot(
      query,
      documents,
      DocumentSet.emptySet(query.comparator),
      viewChanges,
      mutatedKeys,
      isFromCache: isFromCache,
      didSyncStateChange: true,
      excludesMetadataChanges: excludesMetadataChanges,
      hasCachedResults: hasCachedResults,
      readTime: readTime,
    );
  }

  /// The query the snapshot answers; [documents] and [oldDocuments] are sorted by its comparator.
  final Query query;

  /// The full result, sorted in the order of [query]; includes documents with pending writes.
  final DocumentSet documents;

  /// The result of the previous snapshot, which [changes] are computed against; empty for a first snapshot.
  final DocumentSet oldDocuments;

  /// The differences between [oldDocuments] and [documents], sorted by change type and then by the query order.
  final List<DocumentViewChange> changes;

  /// The keys of the documents in [documents] that have local mutations not yet acknowledged by the backend.
  final ImmutableSortedSet<DocumentKey> mutatedKeys;

  /// True while the view is not confirmed by the backend ([ViewSnapshotSyncState.local]), so the result may be stale.
  final bool isFromCache;

  /// Whether the sync state of the view ([ViewSnapshotSyncState]) changed since the previous snapshot. It is
  /// independent of [isFromCache]: [ViewSnapshot.copyWith] sets them separately, a first snapshot always has it true,
  /// and
  /// a snapshot can be raised for this alone, with no document changes.
  final bool didSyncStateChange;

  /// True when the metadata-only changes were removed from [changes] because the listener did not ask for them.
  final bool excludesMetadataChanges;

  /// Whether the snapshot was computed from a target that has been synced with the backend before (it has a resume
  /// token), so that even an empty result is a meaningful cached result.
  final bool hasCachedResults;

  /// The backend snapshot version at which the documents of this snapshot are known to be consistent with the
  /// server, or [SnapshotVersion.none] when unknown (for example when the snapshot is from cache).
  ///
  /// It is a lower bound: the view may still be consistent at later versions. It is used as the read time of the
  /// bundle written by `QuerySnapshot.toJson()`, so that resuming the listen does not miss changes. It is not part of
  /// [operator ==] or [hashCode].
  final SnapshotVersion readTime;

  /// => Whether any document of [documents] has local writes the backend has not acknowledged yet.
  bool get hasPendingWrites => mutatedKeys.isNotEmpty;

  /// Returns a copy of this snapshot; arguments that are omitted keep the value of this one.
  ViewSnapshot copyWith({
    Query? query,
    DocumentSet? documents,
    DocumentSet? oldDocuments,
    List<DocumentViewChange>? changes,
    bool? isFromCache,
    ImmutableSortedSet<DocumentKey>? mutatedKeys,
    bool? didSyncStateChange,
    bool? excludesMetadataChanges,
    bool? hasCachedResults,
    SnapshotVersion? readTime,
  }) {
    return ViewSnapshot(
      query ?? this.query,
      documents ?? this.documents,
      oldDocuments ?? this.oldDocuments,
      changes ?? this.changes,
      mutatedKeys ?? this.mutatedKeys,
      isFromCache: isFromCache ?? this.isFromCache,
      didSyncStateChange: didSyncStateChange ?? this.didSyncStateChange,
      excludesMetadataChanges:
          excludesMetadataChanges ?? this.excludesMetadataChanges,
      hasCachedResults: hasCachedResults ?? this.hasCachedResults,
      readTime: readTime ?? this.readTime,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }

    if (other is ViewSnapshot && runtimeType == other.runtimeType) {
      return isFromCache == other.isFromCache &&
          mutatedKeys == other.mutatedKeys &&
          didSyncStateChange == other.didSyncStateChange &&
          excludesMetadataChanges == other.excludesMetadataChanges &&
          hasCachedResults == other.hasCachedResults &&
          query == other.query &&
          documents == other.documents &&
          oldDocuments == other.oldDocuments &&
          const DeepCollectionEquality().equals(changes, other.changes);
    }

    return false;
  }

  @override
  int get hashCode =>
      query.hashCode ^
      documents.hashCode ^
      oldDocuments.hashCode ^
      const DeepCollectionEquality().hash(changes) ^
      mutatedKeys.hashCode ^
      (isFromCache ? 0 : 1) ^
      (didSyncStateChange ? 2 : 3) ^
      (excludesMetadataChanges ? 4 : 5) ^
      (hasCachedResults ? 6 : 7);

  @override
  String toString() {
    return (ToStringHelper(runtimeType)
          ..add('query', query)
          ..add('documents', documents)
          ..add('oldDocuments', oldDocuments)
          ..add('changes', changes)
          ..add('isFromCache', isFromCache)
          ..add('mutatedKeys', mutatedKeys)
          ..add('didSyncStateChange', didSyncStateChange)
          ..add('excludesMetadataChanges', excludesMetadataChanges)
          ..add('hasCachedResults', hasCachedResults)
          ..add('readTime', readTime))
        .toString();
  }
}

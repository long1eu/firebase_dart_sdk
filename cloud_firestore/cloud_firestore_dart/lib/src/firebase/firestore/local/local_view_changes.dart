// File created by
// Lung Razvan <long1eu>
// on 20/09/2018

/// @docImport 'package:cloud_firestore_dart/src/firebase/firestore/local/local_store.dart';
library;

import 'package:cloud_firestore_dart/src/database_collection/database_collection.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/document_view_change.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/sync_engine.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/view.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/view_snapshot.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/document_key.dart';

/// A set of changes to what documents are currently in view and out of view for a given query.
/// These changes are sent to the [LocalStore] by the [View] (via the [SyncEngine]) and are used to
/// pin / unpin documents as appropriate.
class LocalViewChanges {
  /// Creates the changes of the target [targetId]: the keys that entered ([added]) and left ([removed]) its view.
  /// [fromCache] tells whether the snapshot they come from was served from the cache.
  const LocalViewChanges(
    this.targetId,
    this.added,
    this.removed, {
    required this.fromCache,
  });

  /// Creates the changes that the document changes of [snapshot] make to the view of [targetId]: added and removed
  /// documents count, modified ones do not.
  factory LocalViewChanges.fromViewSnapshot(
    int targetId,
    ViewSnapshot snapshot,
  ) {
    ImmutableSortedSet<DocumentKey> addedKeys = ImmutableSortedSet<DocumentKey>(
      <DocumentKey>[],
      DocumentKey.comparator,
    );
    ImmutableSortedSet<DocumentKey> removedKeys =
        ImmutableSortedSet<DocumentKey>(
          <DocumentKey>[],
          DocumentKey.comparator,
        );

    for (final DocumentViewChange docChange in snapshot.changes) {
      if (docChange.type == DocumentViewChangeType.added) {
        addedKeys = addedKeys.insert(docChange.document.key);
      } else if (docChange.type == DocumentViewChangeType.removed) {
        removedKeys = removedKeys.insert(docChange.document.key);
      } else {
        // Do nothing.
      }
    }

    return LocalViewChanges(
      targetId,
      fromCache: snapshot.isFromCache,
      addedKeys,
      removedKeys,
    );
  }

  /// The id of the target whose view changed.
  final int targetId;

  /// Whether the view snapshot these changes were computed from was served from cache. A snapshot that is not from
  /// cache is free of limbo documents, which lets the [LocalStore] advance the target's last limbo free snapshot
  /// version.
  final bool fromCache;

  /// The keys of the documents that entered the view.
  final ImmutableSortedSet<DocumentKey> added;

  /// The keys of the documents that left the view.
  final ImmutableSortedSet<DocumentKey> removed;
}

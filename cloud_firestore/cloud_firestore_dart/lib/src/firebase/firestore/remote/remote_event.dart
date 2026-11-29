// File created by
// Lung Razvan <long1eu>
// on 18/09/2018

/// @docImport 'package:cloud_firestore_dart/src/firebase/firestore/remote/remote_store.dart';
library;

import 'package:cloud_firestore_dart/src/firebase/firestore/local/query_purpose.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/document_key.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/maybe_document.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/snapshot_version.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/target_change.dart';
import 'package:firebase_app_dart/internal.dart';

/// An event from the [RemoteStore]. It is split into [targetChanges] (changes
/// to the state or the set of documents in our watched targets) and
/// [documentUpdates] (changes to the actual documents).
class RemoteEvent {
  /// Creates an event from its parts. Targets, mismatches and the snapshot version default to empty
  /// or [SnapshotVersion.none].
  const RemoteEvent({
    required this.documentUpdates,
    required this.resolvedLimboDocuments,
    this.snapshotVersion = SnapshotVersion.none,
    this.targetChanges = const <int, TargetChange>{},
    this.targetMismatches = const <int, QueryPurpose>{},
    this.currentTargets = const <int>{},
  });

  /// Returns the snapshot version this event brings us up to.
  final SnapshotVersion snapshotVersion;

  /// Returns a map from target to changes to the target.
  final Map<int, TargetChange> targetChanges;

  /// Returns a map of targets that is known to be inconsistent, and the purpose
  /// for re-listening. Listens for these targets should be re-established
  /// without resume tokens.
  final Map<int, QueryPurpose> targetMismatches;

  /// The targets that watch marked CURRENT on the current watch stream, and did not reset since: their documents are
  /// consistent with [snapshotVersion]. A target resumed after the stream reconnected is not in it until watch marks
  /// it CURRENT again, even when the view of the target still is (see `View._removedByWatch`).
  ///
  /// PORTING NOTE: not upstream, which has no use for it.
  final Set<int> currentTargets;

  /// Returns a set of which documents have changed or been deleted, along with
  /// the doc's new values (if not deleted).
  final Map<DocumentKey, MaybeDocument> documentUpdates;

  /// Returns the set of document updates that are due only to limbo resolution
  /// targets.
  final Set<DocumentKey> resolvedLimboDocuments;

  @override
  String toString() {
    return (ToStringHelper(runtimeType)
          ..add('snapshotVersion', snapshotVersion)
          ..add('targetChanges', targetChanges)
          ..add('targetMismatches', targetMismatches)
          ..add('currentTargets', currentTargets)
          ..add('documentUpdates', documentUpdates)
          ..add('resolvedLimboDocuments', resolvedLimboDocuments))
        .toString();
  }
}

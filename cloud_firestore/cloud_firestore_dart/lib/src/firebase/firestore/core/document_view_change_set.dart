// File created by
// Lung Razvan <long1eu>
// on 17/09/2018

import 'package:cloud_firestore_dart/src/firebase/firestore/core/document_view_change.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/document_key.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/assert.dart';
import 'package:firebase_app_dart/internal.dart';

/// A set of changes to documents with respect to a view. This set is mutable.
class DocumentViewChangeSet {
  /// Creates an empty set; `View.applyChanges` fills it from the document changes of a batch.
  DocumentViewChangeSet() : changes = <DocumentKey, DocumentViewChange>{};

  // Insertion ordered. The order of the changes is not significant:
  // [View.applyChanges] sorts them (by type and query order) before use.
  /// The pending change of each document, keyed by document key. Adding a
  /// change for a key that already has one merges the two (see [addChange]).
  final Map<DocumentKey, DocumentViewChange> changes;

  /// Records [change], merging it with the change already held for the same
  /// document so that the set holds the net effect: for example an addition
  /// followed by a removal cancels out, and a removal followed by an addition
  /// becomes a modification. Throws for sequences that cannot happen, such as
  /// two additions in a row.
  void addChange(DocumentViewChange change) {
    final DocumentKey key = change.document.key;
    final DocumentViewChange? old = changes[key];
    if (old == null) {
      changes[key] = change;
      return;
    }

    final DocumentViewChangeType oldType = old.type;
    final DocumentViewChangeType newType = change.type;
    if (newType != DocumentViewChangeType.added &&
        oldType == DocumentViewChangeType.metadata) {
      changes[key] = change;
    } else if (newType == DocumentViewChangeType.metadata &&
        oldType != DocumentViewChangeType.removed) {
      final DocumentViewChange newChange = DocumentViewChange(
        oldType,
        change.document,
      );
      changes[key] = newChange;
    } else if (newType == DocumentViewChangeType.modified &&
        oldType == DocumentViewChangeType.modified) {
      final DocumentViewChange newChange = DocumentViewChange(
        DocumentViewChangeType.modified,
        change.document,
      );
      changes[key] = newChange;
    } else if (newType == DocumentViewChangeType.modified &&
        oldType == DocumentViewChangeType.added) {
      final DocumentViewChange newChange = DocumentViewChange(
        DocumentViewChangeType.added,
        change.document,
      );
      changes[key] = newChange;
    } else if (newType == DocumentViewChangeType.removed &&
        oldType == DocumentViewChangeType.added) {
      changes.remove(key);
    } else if (newType == DocumentViewChangeType.removed &&
        oldType == DocumentViewChangeType.modified) {
      final DocumentViewChange newChange = DocumentViewChange(
        DocumentViewChangeType.removed,
        old.document,
      );
      changes[key] = newChange;
    } else if (newType == DocumentViewChangeType.added &&
        oldType == DocumentViewChangeType.removed) {
      final DocumentViewChange newChange = DocumentViewChange(
        DocumentViewChangeType.modified,
        change.document,
      );

      changes[key] = newChange;
    } else {
      // This includes these cases, which don't make sense:
      // Added -> Added
      // Removed -> Removed
      // Modified -> Added
      // Removed -> Modified
      // Metadata -> Added
      // Removed -> Metadata
      throw fail('Unsupported combination of changes $newType after $oldType');
    }
  }

  /// => Returns the merged changes as a new list in insertion order; changing the list does not change the set.
  List<DocumentViewChange> getChanges() => changes.values.toList();

  @override
  String toString() {
    return (ToStringHelper(runtimeType) //
          ..add('changes', changes))
        .toString();
  }
}

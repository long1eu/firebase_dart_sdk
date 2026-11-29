// File created by
// Lung Razvan <long1eu>
// on 17/09/2018

import 'package:cloud_firestore_dart/src/firebase/firestore/model/document.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/maybe_document.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/snapshot_version.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/assert.dart';

/// Encodes a precondition for a mutation. This follows the model that the backend accepts with the
/// special case of an explicit 'empty' precondition (meaning no precondition).
class Precondition {
  /// Creates a precondition that requires the document to exist or not ([exists]) or to be at [updateTime]; giving
  /// both is an error.
  Precondition({this.updateTime, this.exists}) {
    hardAssert(
      updateTime == null || exists == null,
      'Precondition can specify \'exists\' or \'updateTime\' but not both',
    );
  }

  const Precondition._() : updateTime = null, exists = null;

  /// The empty precondition: [isValidFor] accepts every document, including a missing one.
  static const Precondition none = Precondition._();

  /// If set, preconditions a mutation based on the last updateTime.
  final SnapshotVersion? updateTime;

  /// If set, preconditions a mutation based on whether the document exists.
  final bool? exists;

  /// Returns whether this Precondition is empty.
  bool get isNone => updateTime == null && exists == null;

  /// Returns true if the preconditions is valid for the given document (or null if no document is
  /// available).
  bool isValidFor(MaybeDocument? maybeDoc) {
    if (updateTime != null) {
      return maybeDoc is Document && maybeDoc.version == updateTime;
    } else if (exists != null) {
      return exists == (maybeDoc is Document);
    } else {
      hardAssert(isNone, 'Precondition should be empty');
      return true;
    }
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is Precondition &&
          runtimeType == other.runtimeType &&
          updateTime == other.updateTime &&
          exists == other.exists;

  @override
  int get hashCode => updateTime.hashCode ^ exists.hashCode;

  @override
  String toString() {
    if (isNone) {
      return 'Precondition{<none>}';
    } else if (updateTime != null) {
      return 'Precondition{updateTime: $updateTime}';
    } else if (exists != null) {
      return 'Precondition{exists: $exists}';
    } else {
      throw fail('Invalid Precondition');
    }
  }
}

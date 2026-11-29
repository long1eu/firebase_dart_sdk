// File created by
// Lung Razvan <long1eu>
// on 18/09/2018

import 'package:cloud_firestore_dart/src/firebase/firestore/model/document_key.dart';

/// The type of the change.
enum LimboDocumentChangeType {
  /// The document entered limbo: it is in the view but the backend has not confirmed it.
  added,

  /// The document left limbo, because the backend confirmed it or it left the view.
  removed,
}

/// Change to a particular document wrt to whether it is in 'limbo'.
class LimboDocumentChange {
  /// Creates a change for [key].
  const LimboDocumentChange(this.type, this.key);

  /// Whether the document entered limbo (the sync engine has to resolve it) or left it (the resolution ends).
  final LimboDocumentChangeType type;

  /// The document whose limbo status changed.
  final DocumentKey key;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LimboDocumentChange &&
          runtimeType == other.runtimeType &&
          type == other.type &&
          key == other.key;

  @override
  int get hashCode => type.hashCode ^ key.hashCode;
}

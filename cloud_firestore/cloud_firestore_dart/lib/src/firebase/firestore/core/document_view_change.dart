// File created by
// Lung Razvan <long1eu>
// on 17/09/2018

import 'package:cloud_firestore_dart/src/firebase/firestore/model/document.dart';
import 'package:firebase_app_dart/internal.dart';

/// The types of changes that can happen to a document with respect to a view.
class DocumentViewChangeType implements Comparable<DocumentViewChangeType> {
  const DocumentViewChangeType._(this._i);

  final int _i;

  /// The document left the view, because it was deleted or no longer matches
  /// the query.
  static const DocumentViewChangeType removed = DocumentViewChangeType._(0);

  /// The document entered the view.
  static const DocumentViewChangeType added = DocumentViewChangeType._(1);

  /// The document is in the view and its data changed.
  static const DocumentViewChangeType modified = DocumentViewChangeType._(2);

  /// The document is in the view and only its metadata (such as pending writes)
  /// changed.
  static const DocumentViewChangeType metadata = DocumentViewChangeType._(3);

  @override
  int compareTo(DocumentViewChangeType other) => _i.compareTo(other._i);

  /// All the change types, in declaration order (the order [compareTo] uses).
  static const List<DocumentViewChangeType> values = <DocumentViewChangeType>[
    removed,
    added,
    modified,
    metadata,
  ];

  static const List<String> _values = <String>[
    'removed',
    'added',
    'modified',
    'metadata',
  ];

  @override
  String toString() => _values[_i];

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DocumentViewChangeType &&
          runtimeType == other.runtimeType &&
          _i == other._i;

  @override
  int get hashCode => _i.hashCode;
}

/// One change to one document of a view: what happened ([type]) and the
/// document as it is after the change ([document]).
class DocumentViewChange {
  /// Creates a change; the same document key can have several changes in one batch until they are merged by
  /// `DocumentViewChangeSet`.
  const DocumentViewChange(this.type, this.document);

  /// What happened to [document]; changes are sorted by it before they are raised.
  final DocumentViewChangeType type;

  /// The document the change is about. For a removal this is the version that
  /// was in the view before.
  final Document document;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DocumentViewChange &&
          runtimeType == other.runtimeType &&
          type == other.type &&
          document == other.document;

  @override
  int get hashCode => type.hashCode ^ document.hashCode;

  @override
  String toString() {
    return (ToStringHelper(runtimeType) //
          ..add('type', type)
          ..add('document', document))
        .toString();
  }
}

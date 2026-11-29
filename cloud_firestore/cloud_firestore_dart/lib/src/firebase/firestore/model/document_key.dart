// File created by
// Lung Razvan <long1eu>
// on 17/09/2018
import 'package:cloud_firestore_dart/src/database_collection/database_collection.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/resource_path.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/assert.dart';

/// DocumentKey represents the location of a document in the Firestore database.
class DocumentKey implements Comparable<DocumentKey> {
  DocumentKey._(this.path) {
    hardAssertLazy(isDocumentKey(path), () => 'Not a document key path: $path');
  }

  /// Returns a document key for the empty path.
  factory DocumentKey.empty() => DocumentKey._(ResourcePath.empty);

  /// Creates and returns a new document key with the given path.
  factory DocumentKey.fromPath(ResourcePath path) => DocumentKey._(path);

  /// Creates and returns a new document key with the given segments.
  factory DocumentKey.fromSegments(List<String> segments) {
    return DocumentKey._(ResourcePath.fromSegments(segments));
  }

  /// Creates and returns a new document key using '/' to split the string into segments.
  factory DocumentKey.fromPathString(String path) {
    return DocumentKey._(ResourcePath.fromString(path));
  }

  /// The reserved field name that refers to the key of a document in queries (`__name__`).
  static const String keyFieldName = '__name__';

  /// Returns the collection group (the ID of the collection that immediately contains the document) of this key.
  String get collectionGroup => path.getSegment(path.length - 2);

  /// The path to the document.
  final ResourcePath path;

  /// Returns true if the document is in the specified collectionId.
  bool hasCollectionId(String collectionId) {
    return path.length >= 2 && path.segments[path.length - 2] == collectionId;
  }

  /// Orders keys by their path, so it can be used wherever a [Comparator] of keys is expected.
  static int comparator(DocumentKey a, DocumentKey b) =>
      a.path.compareTo(b.path);

  /// A sorted set of keys that holds no key.
  static final ImmutableSortedSet<DocumentKey> emptyKeySet =
      ImmutableSortedSet<DocumentKey>();

  /// Returns true iff the given path is a path to a document.
  static bool isDocumentKey(ResourcePath path) => path.length.remainder(2) == 0;

  /// Returns true iff the given path is a path to a document.
  @override
  int compareTo(DocumentKey other) {
    return path.compareTo(other.path);
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DocumentKey &&
          runtimeType == other.runtimeType &&
          path == other.path;

  @override
  int get hashCode => path.hashCode;

  /// The path of the document, as in the JS and Android SDKs.
  @override
  String toString() => path.canonicalString;
}

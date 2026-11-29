// File created by
// Lung Razvan <long1eu>
// on 17/09/2018

import 'package:cloud_firestore_dart/src/firebase/firestore/model/field_path.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/maybe_document.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/value/field_value.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/assert.dart';
import 'package:cloud_firestore_dart/src/proto/google/firestore/v1/document.pb.dart';
import 'package:cloud_firestore_dart/src/proto/index.dart' as pb;

/// Converts a proto [Value] of a document into the model [FieldValue].
typedef Converter = FieldValue Function(Value value);

/// Describes the hasPendingWrites state of a document.
enum DocumentState {
  /// Local mutations applied via the mutation queue. Document is potentially inconsistent.
  localMutations,

  /// Mutations applied based on a write acknowledgment. Document is potentially inconsistent.
  committedMutations,

  /// No mutations applied. Document was sent to us by Watch.
  synced,
}

/// A document that exists at a given version, with its field data.
///
/// A document built from a proto keeps the proto and decodes it lazily: all of it on the first read of [data], or one
/// field at a time through [getField] until then.
class Document extends MaybeDocument implements Comparable<Document> {
  /// Creates a document whose [data] is already decoded; [proto] and [converter] stay null.
  Document(super.key, super.version, this.documentState, this._objectValue)
    : proto = null,
      converter = null;

  /// Creates a document that keeps [proto] and decodes it with [converter] only when a field is read.
  Document.fromProto(
    super.key,
    super.version,
    this.documentState,
    this.proto,
    this.converter,
  ) : _objectValue = null;

  /// Where the data comes from, which tells whether Watch has confirmed it: [DocumentState.synced] (sent by Watch) or
  /// unconfirmed local or acknowledged mutations.
  final DocumentState documentState;

  /// The backend representation the data is decoded from, or null for a document built from an [ObjectValue].
  final pb.Document? proto;

  /// Decodes a proto [Value] of [proto] on demand. Set together with [proto]: both are null for a document that was
  /// built from
  /// an [ObjectValue], and a lazily decoded document needs both to read its data.
  final Converter? converter;

  /// A cache for FieldValues that have already been deserialized in [getField]
  Map<FieldPath, FieldValue>? _fieldValueCache;
  ObjectValue? _objectValue;

  /// The fields of this document. The first read decodes the whole proto and caches the result.
  ObjectValue get data {
    ObjectValue? objectValue = _objectValue;
    if (objectValue == null) {
      final pb.Document? proto = this.proto;
      final Converter? converter = this.converter;
      hardAssert(
        proto != null && converter != null,
        'Expected proto and converter to be non-null',
      );

      ObjectValue result = ObjectValue.empty;
      for (final MapEntry<String, Value> entry in proto!.fields.entries) {
        final FieldPath path = FieldPath.fromSingleSegment(entry.key);
        final FieldValue value = converter!(entry.value);
        result = result.set(path, value);
      }
      _objectValue = objectValue = result;

      // Once objectValue is computed, values inside the fieldValueCache are no
      // longer accessed.
      _fieldValueCache = null;
    }

    return objectValue;
  }

  /// Returns the value at [path], or null if the field does not exist.
  ///
  /// Before [data] has been decoded, only the requested field is converted (and cached), which keeps query filtering
  /// cheap.
  FieldValue? getField(FieldPath path) {
    final ObjectValue? objectValue = _objectValue;
    if (objectValue != null) {
      return objectValue.get(path);
    } else {
      final pb.Document? proto = this.proto;
      final Converter? converter = this.converter;
      hardAssert(
        proto != null && converter != null,
        'Expected proto and converter to be non-null',
      );

      // TODO(b-136090445): Remove the cache when `getField` is no longer called
      //  during Query ordering.
      final Map<FieldPath, FieldValue> cache = _fieldValueCache ??=
          <FieldPath, FieldValue>{};
      FieldValue? fieldValue = cache[path];
      if (fieldValue == null) {
        // Instead of deserializing the full Document proto, we only deserialize
        // the value at the requested field path. This speeds up Query execution
        // as query filters can discard documents based on a single field.
        Value? protoValue = proto!.fields[path.getFirstSegment()];
        for (int i = 1; protoValue != null && i < path.length; ++i) {
          if (protoValue.whichValueType() != Value_ValueType.mapValue) {
            return null;
          }
          protoValue = protoValue.mapValue.fields[path.getSegment(i)];
        }

        if (protoValue != null) {
          fieldValue = converter!(protoValue);
          cache[path] = fieldValue;
        }
      }

      return fieldValue;
    }
  }

  /// Returns the user-facing value of the field at [path] (see [FieldValue.value]), or null if the field does not
  /// exist.
  Object? getFieldValue(FieldPath path) {
    final FieldValue? value = getField(path);
    return value?.value;
  }

  /// Whether local mutations have been applied that the backend has not acknowledged yet.
  bool get hasLocalMutations {
    return documentState == DocumentState.localMutations;
  }

  /// Whether the backend acknowledged mutations that Watch has not yet reflected, so the data may still be
  /// inconsistent.
  bool get hasCommittedMutations {
    return documentState == DocumentState.committedMutations;
  }

  @override
  bool get hasPendingWrites => hasLocalMutations || hasCommittedMutations;

  /// Orders documents by key only, ignoring their data; use it as the tie breaker of other orderings.
  static int keyComparator(Document left, Document right) =>
      left.key.compareTo(right.key);

  @override
  int compareTo(Document other) => key.compareTo(other.key);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is Document &&
          runtimeType == other.runtimeType &&
          version == other.version &&
          key == other.key &&
          documentState == other.documentState &&
          data == other.data;

  @override
  int get hashCode {
    // Note: We deliberately decided to omit `getData()` since its computation
    // is expensive.
    return key.hashCode ^ version.hashCode ^ documentState.hashCode;
  }

  @override
  String toString() =>
      'Document{key=$key, version=$version, documentState=$documentState, value=$data}';
}

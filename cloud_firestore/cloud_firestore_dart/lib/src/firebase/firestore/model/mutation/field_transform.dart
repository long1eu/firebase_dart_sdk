// File created by
// Lung Razvan <long1eu>
// on 17/09/2018

import 'package:cloud_firestore_dart/src/firebase/firestore/model/field_path.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/mutation/transform_operation.dart';
import 'package:firebase_app_dart/internal.dart';

/// A field path and the operation to perform upon it.
class FieldTransform {
  /// Creates a transform of [fieldPath] by [operation].
  const FieldTransform(this.fieldPath, this.operation);

  /// The field the transform is applied to.
  final FieldPath fieldPath;

  /// The operation that computes the new value of the field.
  final TransformOperation operation;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FieldTransform &&
          runtimeType == other.runtimeType &&
          fieldPath == other.fieldPath &&
          operation == other.operation;

  @override
  int get hashCode => fieldPath.hashCode ^ operation.hashCode;

  @override
  String toString() {
    return (ToStringHelper(runtimeType)
          ..add('fieldPath', fieldPath)
          ..add('operation', operation))
        .toString();
  }
}

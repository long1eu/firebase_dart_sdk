// File created by
// Lung Razvan <long1eu>
// on 17/09/2018

import 'package:cloud_firestore_dart/src/firebase/firestore/model/field_path.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/mutation/transform_operation.dart';
import 'package:firebase_app_dart/internal.dart';

/// A field path and the operation to perform upon it.
class FieldTransform {
  /// Pairs the field to change with the [operation] that computes its new value.
  const FieldTransform(this.fieldPath, this.operation);

  /// The field the transform changes, relative to the document root.
  final FieldPath fieldPath;

  /// Computes the new value of the field from its current one (or from nothing when it is missing).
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

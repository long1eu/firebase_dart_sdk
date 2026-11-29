// File created by
// Lung Razvan <long1eu>
// on 17/09/2018

import 'package:cloud_firestore_dart/src/firebase/firestore/model/mutation/transform_operation.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/value/field_value.dart';
import 'package:cloud_firestore_dart/src/firebase/timestamp.dart';

/// Transforms a value into a server-generated timestamp.
class ServerTimestampOperation implements TransformOperation {
  /// Returns [sharedInstance]; the operation has no state, so one instance serves every field.
  factory ServerTimestampOperation() => sharedInstance;

  const ServerTimestampOperation._();

  /// The one instance, which is what the factory returns.
  static const ServerTimestampOperation sharedInstance =
      ServerTimestampOperation._();

  @override
  FieldValue applyToLocalView(
    FieldValue? previousValue,
    Timestamp localWriteTime,
  ) {
    return ServerTimestampValue(localWriteTime, previousValue);
  }

  @override
  FieldValue applyToRemoteDocument(
    FieldValue? previousValue,
    FieldValue transformResult,
  ) {
    return transformResult;
  }

  @override
  FieldValue? computeBaseValue(FieldValue? currentValue) {
    // Server timestamps are idempotent and don't require a base value.
    return null;
  }

  // NOTE: Since we've guaranteed a singleton instance, we can rely on Object's
  // default implementation of equals() / hashCode().
}

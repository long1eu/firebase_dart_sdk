// File created by
// Lung Razvan <long1eu>
// on 17/09/2018

/// @docImport 'package:cloud_firestore_dart/src/firebase/firestore/document_snapshot.dart';
library;

import 'dart:math';
import 'dart:typed_data';

import 'package:cloud_firestore_dart/src/database_collection/database_collection.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/blob.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/bson_object_id.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/bson_timestamp.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/decimal128_value.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/geo_point.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/int32_value.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/max_key.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/min_key.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/database_id.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/document_key.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/field_path.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/mutation/field_mask.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/value/canonical_value.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/regex_value.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/server_timestamp_behavior.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/assert.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/exact_number.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/util.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/vector_value.dart';
import 'package:cloud_firestore_dart/src/firebase/timestamp.dart';
import 'package:collection/collection.dart';
import 'package:firebase_app_dart/internal.dart';

part 'array_value.dart';
part 'blob_value.dart';
part 'bool_value.dart';
part 'bson_values.dart';
part 'double_value.dart';
part 'geo_point_value.dart';
part 'integer_value.dart';
part 'null_value.dart';
part 'number_value.dart';
part 'object_value.dart';
part 'reference_value.dart';
part 'server_timestamp_value.dart';
part 'string_value.dart';
part 'timestamp_value.dart';
part 'vector_field_value.dart';

/// A field value represents a data type as stored by Firestore.
///
/// Supported types are:
///   * Null
///   * Boolean
///   * Double
///   * Timestamp
///   * ServerTimestamp (a sentinel used in uncommitted writes)
///   * String
///   * Binary
///   * (Document) References
///   * GeoPoint
///   * Array
///   * Object
abstract class FieldValue implements Comparable<FieldValue> {
  /// Base constructor of the immutable value classes; being const lets shared instances be compile-time constants.
  const FieldValue();

  // This order is the order of the backend. The numbers are only compared in
  // memory, they are never persisted.
  /// The position of null in the backend order of types.
  static const int typeOrderNull = 0;

  /// The position of min key in the backend order of types.
  static const int typeOrderMinKey = 1;

  /// The position of booleans in the backend order of types.
  static const int typeOrderBool = 2;
  // All the numbers (64-bit integers, doubles, 32-bit integers and 128-bit
  // decimals) sort together by their numeric value.
  /// The position of numbers of every kind in the backend order of types.
  static const int typeOrderNumber = 3;

  /// The position of timestamps in the backend order of types.
  static const int typeOrderTimestamp = 4;

  /// The position of BSON timestamps in the backend order of types.
  static const int typeOrderBsonTimestamp = 5;

  /// The position of pending server timestamps in the backend order of types.
  static const int typeOrderServerTimestamp = 6;

  /// The position of strings in the backend order of types.
  static const int typeOrderString = 7;
  // Blobs with a subtype (BSON binary data) sort with the regular blobs.
  /// The position of blobs in the backend order of types.
  static const int typeOrderBlob = 8;

  /// The position of document references in the backend order of types.
  static const int typeOrderReference = 9;

  /// The position of BSON ObjectIds in the backend order of types.
  static const int typeOrderBsonObjectId = 10;

  /// The position of geo points in the backend order of types.
  static const int typeOrderGeopoint = 11;

  /// The position of regular expressions in the backend order of types.
  static const int typeOrderRegex = 12;

  /// The position of arrays in the backend order of types.
  static const int typeOrderArray = 13;

  /// The position of vectors in the backend order of types.
  static const int typeOrderVector = 14;

  /// The position of objects in the backend order of types.
  static const int typeOrderObject = 15;

  /// The position of max key in the backend order of types.
  static const int typeOrderMaxKey = 16;

  /// The position of the type of this value in the backend order of types; values of different types compare by it.
  int get typeOrder;

  /// Converts a [FieldValue] into the value that users will see in document snapshots using the
  /// default deserialization options.
  Object? get value;

  @override
  bool operator ==(Object other);

  @override
  int get hashCode;

  @override
  int compareTo(FieldValue other);

  @override
  String toString() {
    final Object? val = value;
    return val == null ? 'null' : val.toString();
  }

  /// Compares by [typeOrder]; for subclasses to call once they know [other] is not of their own type, and it asserts
  /// that the orders differ.
  int defaultCompareTo(FieldValue other) {
    final int cmp = typeOrder.compareTo(other.typeOrder);
    hardAssert(
      cmp != 0,
      'Default compareTo should not be used for values of same type.',
    );
    return cmp;
  }
}

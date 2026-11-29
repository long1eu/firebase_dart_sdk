// File created by
// Lung Razvan <long1eu>
// on 17/09/2018

import 'package:cloud_firestore_dart/src/firebase/firestore/model/document.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/field_path.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/value/field_value.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/assert.dart';

/// The direction of the ordering
class OrderByDirection {
  const OrderByDirection._(this._comparisonModifier);

  final int _comparisonModifier;

  /// Smallest value first; the comparison of two documents keeps its sign.
  static const OrderByDirection ascending = OrderByDirection._(1);

  /// Largest value first; the comparison of two documents has its sign reversed.
  static const OrderByDirection descending = OrderByDirection._(-1);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is OrderByDirection &&
          runtimeType == other.runtimeType &&
          _comparisonModifier == other._comparisonModifier;

  @override
  int get hashCode => _comparisonModifier.hashCode;
}

/// Represents a sort order for a Firestore Query
class OrderBy {
  /// Creates an ordering of documents by [field] in [direction]; ordering by [FieldPath.keyPath] sorts by document key.
  OrderBy(this.direction, this.field) : _isKeyPath = field == FieldPath.keyPath;

  /// Returns the ordering by [path] in [direction]; it creates a new one each time.
  factory OrderBy.getInstance(OrderByDirection direction, FieldPath path) {
    return OrderBy(direction, path);
  }

  /// The direction applied to the comparison of [field]; descending reverses its sign.
  final OrderByDirection direction;

  /// The field to sort by; [FieldPath.keyPath] stands for the document key.
  final FieldPath field;

  /// Whether [field] is the key path, computed once: [compare] runs for every comparison of a sort.
  final bool _isKeyPath;

  /// Compares [d1] with [d2] by [field], reversed for a descending [direction]. Both documents must have the field
  /// unless it is the key.
  int compare(Document d1, Document d2) {
    if (_isKeyPath) {
      return direction._comparisonModifier * d1.key.compareTo(d2.key);
    } else {
      final FieldValue? v1 = d1.getField(field);
      final FieldValue? v2 = d2.getField(field);
      hardAssert(
        v1 != null && v2 != null,
        'Trying to compare documents on fields that don\'t exist.',
      );
      return direction._comparisonModifier * v1!.compareTo(v2!);
    }
  }

  @override
  String toString() {
    return (direction == OrderByDirection.ascending ? '' : '-') +
        field.canonicalString;
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is OrderBy &&
          runtimeType == other.runtimeType &&
          direction == other.direction &&
          field == other.field;

  @override
  int get hashCode => direction.hashCode ^ field.hashCode;
}

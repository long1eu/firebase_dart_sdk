// File created by
// Lung Razvan <long1eu>
// on 17/09/2018

part of 'field_value.dart';

/// A wrapper for geo point values in Firestore.
class GeoPointValue extends FieldValue {
  /// Wraps the [GeoPoint]; two values are equal when their points are.
  const GeoPointValue(this._value);

  /// Same as the constructor; named to mirror the other value classes.
  factory GeoPointValue.valueOf(GeoPoint value) => GeoPointValue(value);

  final GeoPoint _value;

  @override
  int get typeOrder => FieldValue.typeOrderGeopoint;

  @override
  GeoPoint get value => _value;

  @override
  int compareTo(FieldValue other) {
    if (other is GeoPointValue) {
      return _value.compareTo(other._value);
    } else {
      return defaultCompareTo(other);
    }
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is GeoPointValue &&
          runtimeType == other.runtimeType &&
          _value == other._value;

  @override
  int get hashCode => _value.hashCode;
}

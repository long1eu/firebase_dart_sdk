// File created by
// Lung Razvan <long1eu>
// on 17/09/2018

part of 'field_value.dart';

/// A point in time, as the Firestore timestamp type.
class TimestampValue extends FieldValue {
  /// Creates a value over [_value].
  const TimestampValue(this._value);

  /// Creates a value over [value].
  factory TimestampValue.valueOf(Timestamp value) => TimestampValue(value);

  final Timestamp _value;

  @override
  int get typeOrder => FieldValue.typeOrderTimestamp;

  @override
  Timestamp get value => _value;

  @override
  int compareTo(FieldValue other) {
    if (other is TimestampValue) {
      return _value.compareTo(other._value);
    } else {
      return defaultCompareTo(other);
    }
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TimestampValue &&
          runtimeType == other.runtimeType &&
          _value == other._value;

  @override
  int get hashCode => _value.hashCode;

  @override
  String toString() => _value.toString();
}

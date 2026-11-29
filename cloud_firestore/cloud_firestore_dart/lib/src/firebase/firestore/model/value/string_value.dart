// File created by
// Lung Razvan <long1eu>
// on 17/09/2018

part of 'field_value.dart';

/// A wrapper for string values in Firestore.
// TODO(long1eu): Add truncation support
class StringValue extends FieldValue {
  /// Creates a value over [_value].
  const StringValue(this._value);

  /// Creates a value over [value].
  factory StringValue.valueOf(String value) {
    return StringValue(value);
  }

  final String _value;

  @override
  int get typeOrder => FieldValue.typeOrderString;

  @override
  String get value => _value;

  @override
  int compareTo(FieldValue other) {
    if (other is StringValue) {
      return compareUtf8Strings(_value, other._value);
    } else {
      return defaultCompareTo(other);
    }
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is StringValue &&
            runtimeType == other.runtimeType &&
            _value == other._value;
  }

  @override
  int get hashCode => _value.hashCode;
}

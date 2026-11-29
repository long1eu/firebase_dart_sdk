// File created by
// Lung Razvan <long1eu>
// on 17/09/2018

part of 'field_value.dart';

/// A wrapper for boolean value in Firestore.
class BoolValue extends FieldValue {
  const BoolValue._(this._value);

  /// Returns the shared [trueValue] or [falseValue].
  // ignore: avoid_positional_boolean_parameters
  /// Returns [trueValue] or [falseValue]; no other instances exist, so values can be compared by identity.
  factory BoolValue.valueOf(bool value) => value ? trueValue : falseValue;

  /// The shared value of `true`.
  static const BoolValue trueValue = BoolValue._(true);

  /// The shared value of `false`.
  static const BoolValue falseValue = BoolValue._(false);

  final bool _value;

  @override
  int get typeOrder => FieldValue.typeOrderBool;

  // Since we create shared instances for true / false, we can use reference equality.
  @override
  bool get value => _value;

  @override
  int compareTo(FieldValue other) {
    if (other is BoolValue) {
      return _value == other._value
          ? 0
          : _value
          ? 1
          : -1;
    } else {
      return defaultCompareTo(other);
    }
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      super == other &&
          other is BoolValue &&
          runtimeType == other.runtimeType &&
          _value == other._value;

  @override
  int get hashCode => _value ? 1 : 0;
}

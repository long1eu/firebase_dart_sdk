// File created by
// Lung Razvan <long1eu>
// on 16/03/2020

part of 'filter.dart';

/// A Filter that implements the array-contains operator.
class ArrayContainsFilter extends FieldFilter {
  /// Matches documents whose array field contains [value] (`array-contains`).
  ArrayContainsFilter(FieldPath field, FieldValue value)
    : super._(field, FilterOperator.arrayContains, value);

  @override
  bool matches(Document doc) {
    final FieldValue? other = doc.getField(field);
    return other is ArrayValue &&
        _containsForBackend(other.internalValue, value);
  }
}

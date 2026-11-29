// File created by
// Lung Razvan <long1eu>
// on 16/03/2020

part of 'filter.dart';

/// The comparison of a field filter. The names are those of the JS SDK and are
/// part of the canonical ids stored in the cache.
class FilterOperator {
  // The names of the operators in the JS SDK.
  const FilterOperator._(this._value);

  final String _value;

  /// Field is less than the value (`<`).
  static const FilterOperator lessThan = FilterOperator._('<');

  /// Field is less than or equal to the value (`<=`).
  static const FilterOperator lessThanOrEqual = FilterOperator._('<=');

  /// Field equals the value (`==`).
  static const FilterOperator equal = FilterOperator._('==');

  /// Field exists, is not null and differs from the value (`!=`). Documents without the field and documents where it
  /// is null do not match.
  static const FilterOperator notEqual = FilterOperator._('!=');

  /// Field is greater than the value (`>`). The misspelling is historic.
  static const FilterOperator graterThan = FilterOperator._('>');

  /// Field is greater than or equal to the value (`>=`). The misspelling is
  /// historic.
  static const FilterOperator graterThanOrEqual = FilterOperator._('>=');

  /// Field is an array that contains the value (`array-contains`).
  static const FilterOperator arrayContains = FilterOperator._(
    'array-contains',
  );

  /// Field is an array that contains any element of the value array
  /// (`array-contains-any`).
  static const FilterOperator arrayContainsAny = FilterOperator._(
    'array-contains-any',
  );

  /// Field equals any element of the value array (`in`).
  // ignore: constant_identifier_names
  static const FilterOperator IN = FilterOperator._('in');

  /// Field exists and equals no element of the value array (`not-in`).
  // ignore: constant_identifier_names
  static const FilterOperator NOT_IN = FilterOperator._('not-in');

  /// The operators that need an array field.
  static const List<FilterOperator> arrayOperators = <FilterOperator>[
    arrayContains,
    arrayContainsAny,
  ];

  /// The operators that match a field against several alternatives at once.
  static const List<FilterOperator> disjunctiveOperators = <FilterOperator>[
    arrayContainsAny,
    IN,
  ];

  /// The operators that count as inequalities, including `!=` and `not-in`.
  static const List<FilterOperator> inequalityOperators = <FilterOperator>[
    lessThan,
    lessThanOrEqual,
    graterThan,
    graterThanOrEqual,
    notEqual,
    NOT_IN,
  ];

  /// The name of this operator in the canonical id of a query, which is stored in the cache: the name in the JS SDK.
  String get canonicalName => _value;

  /// The name of this operator in the JS SDK (`array-contains`, `not-in`), for messages.
  @override
  String toString() => _value;
}

/// The canonical JSON text of variables, for `OperationRef.operationId`.
library;

import 'dart:convert';

import 'package:firebase_data_connect_dart/src/value/json_values.dart';

/// [value] as JSON text with the keys of every map sorted, so equal values give equal text whatever
/// the order their maps were filled in. A whole-number double within ±(2^53 − 1) is written as an
/// integer (`1.0` as `1`), as both transports send it, so the id is the same on the VM and the
/// web.
///
/// [value] holds only JSON values, as `checkVariables` leaves them.
String canonicalJson(Object? value) => jsonEncode(_sorted(value));

Object? _sorted(Object? value) {
  return switch (value) {
    Map<Object?, Object?>() => <String, Object?>{
      for (final String key in value.keys.cast<String>().toList()..sort())
        key: _sorted(value[key]),
    },
    List<Object?>() => <Object?>[
      for (final Object? item in value) _sorted(item),
    ],
    double()
        when value == value.truncateToDouble() &&
            value.abs() <= maxSafeInteger =>
      value.toInt(),
    _ => value,
  };
}

/// `operationName|<canonical JSON of variables>`, with `null` when there are no variables.
String operationIdOf(String operationName, Map<String, Object?>? variables) {
  final String encoded = variables == null ? 'null' : canonicalJson(variables);
  return '$operationName|$encoded';
}

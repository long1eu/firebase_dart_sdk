/// The JSON value rules shared by both transports: variables are checked before anything is sent,
/// results are normalised the same way on the VM and the web. No protobuf here.
library;

import 'package:firebase_data_connect_dart/src/errors.dart';

/// The largest integer a JSON number or a proto3 `Struct` double holds exactly: 2^53 − 1.
const int maxSafeInteger = 9007199254740991;

/// The deepest nesting of maps and lists in variables and results; the outermost map is depth 1.
const int maxDataDepth = 100;

/// [variables] checked against the value rules, as a fresh map.
///
/// Allowed values are `null`, `bool`, `int` within ±(2^53 − 1), finite `double`, `String`,
/// `List<Object?>` and `Map<String, Object?>`, nested at most [maxDataDepth] deep. On the web
/// (dart2js), where every integral number is an `int` (`jsonDecode('1e20') is int`), a number
/// beyond ±(2^53 − 1) is a finite double and is allowed, as it is on the VM and with dart2wasm;
/// only the bound of a real `int` is checked there. Throws an
/// [ArgumentError] naming the path of the first value that breaks a rule by the kind of each step
/// (`variables.<key>[3].<key>`: a map entry, then a list index, then a map entry), never the value
/// and never a key: a map may be keyed by the application's data.
Map<String, Object?> checkVariables(Map<Object?, Object?> variables) {
  return _checkedMap(variables, 'variables', 1);
}

Object? _checkedValue(Object? value, String path, int depth) {
  return switch (value) {
    null || bool() || String() => value,
    int() =>
      _jsNumbers ? _checkedJsNumber(value, path) : _checkedInt(value, path),
    double() => _checkedDouble(value, path),
    Map<Object?, Object?>() => _checkedMap(value, path, depth),
    List<Object?>() => _checkedList(value, path, depth),
    _ => throw ArgumentError(
      'holds a ${value.runtimeType}; variables hold only null, bool, num, String, List and Map',
      path,
    ),
  };
}

/// Whether numbers are JavaScript numbers (dart2js), where `1.0 is int` and a large double such as
/// 1e20 is an `int` too.
const bool _jsNumbers = identical(0, 0.0);

/// A JavaScript number that `is int`: within ±(2^53 − 1) it is an integer; beyond, it cannot be
/// told from a double, so it is checked as one (dart2js also counts the infinities as `int`).
num _checkedJsNumber(int value, String path) {
  if (value <= maxSafeInteger && value >= -maxSafeInteger) {
    return value;
  }
  return _checkedDouble(value.toDouble(), path);
}

int _checkedInt(int value, String path) {
  if (value > maxSafeInteger || value < -maxSafeInteger) {
    throw ArgumentError(
      'is an integer outside ±(2^53 − 1), which the server would round',
      path,
    );
  }
  return value;
}

double _checkedDouble(double value, String path) {
  if (!value.isFinite) {
    throw ArgumentError('is not a finite number', path);
  }
  return value;
}

Map<String, Object?> _checkedMap(
  Map<Object?, Object?> map,
  String path,
  int depth,
) {
  _checkDepth(path, depth);
  final Map<String, Object?> checked = <String, Object?>{};
  for (final MapEntry<Object?, Object?> entry in map.entries) {
    final Object? key = entry.key;
    if (key is! String) {
      throw ArgumentError('has a key that is not a String', path);
    }
    checked[key] = _checkedValue(entry.value, '$path.<key>', depth + 1);
  }
  return checked;
}

List<Object?> _checkedList(List<Object?> list, String path, int depth) {
  _checkDepth(path, depth);
  final List<Object?> checked = <Object?>[];
  for (int i = 0; i < list.length; i++) {
    checked.add(_checkedValue(list[i], '$path[$i]', depth + 1));
  }
  return checked;
}

void _checkDepth(String path, int depth) {
  if (depth > maxDataDepth) {
    throw ArgumentError('nests deeper than $maxDataDepth levels', path);
  }
}

/// A result number as both transports hand it out: an `int` when [value] is integral and within
/// ±(2^53 − 1), else the `double`.
///
/// Throws a [FormatException] for a value that is not finite (the response is then
/// `invalid-response`).
num resultNumber(double value) {
  if (!value.isFinite) {
    throw const FormatException(
      'The response holds a number that is not finite.',
    );
  }
  if (value == value.truncateToDouble() && value.abs() <= maxSafeInteger) {
    return value.toInt();
  }
  return value;
}

/// A decoded JSON [data] object as a fresh `Map<String, Object?>`, with every integral double
/// within ±(2^53 − 1) turned into an `int`.
///
/// Throws a [FormatException] when it nests deeper than [maxDataDepth] or holds a value that is not
/// JSON.
Map<String, Object?> normalizedResult(Map<Object?, Object?> data) {
  return _normalizedMap(data, 1);
}

Object? _normalizedValue(Object? value, int depth) {
  return switch (value) {
    // On dart2js JSON.parse gives Infinity for 1e400, and Infinity passes `is int` there; the
    // isFinite guard sends it to the double arm, which refuses it as on the VM.
    null || bool() || String() || int(isFinite: true) => value,
    double() => resultNumber(value),
    Map<Object?, Object?>() => _normalizedMap(value, depth),
    List<Object?>() => _normalizedList(value, depth),
    _ => throw const FormatException(
      'The response holds a value that is not JSON.',
    ),
  };
}

Map<String, Object?> _normalizedMap(Map<Object?, Object?> map, int depth) {
  _checkResultDepth(depth);
  final Map<String, Object?> normalized = <String, Object?>{};
  for (final MapEntry<Object?, Object?> entry in map.entries) {
    final Object? key = entry.key;
    if (key is! String) {
      throw const FormatException(
        'The response holds a key that is not a string.',
      );
    }
    normalized[key] = _normalizedValue(entry.value, depth + 1);
  }
  return normalized;
}

List<Object?> _normalizedList(List<Object?> list, int depth) {
  _checkResultDepth(depth);
  return <Object?>[
    for (final Object? item in list) _normalizedValue(item, depth + 1),
  ];
}

void _checkResultDepth(int depth) {
  if (depth > maxDataDepth) {
    throw const FormatException(
      'The response nests deeper than $maxDataDepth levels.',
    );
  }
}

/// A GraphQL error path from [raw]: each entry a `String` or an integral, non-negative number
/// within ±(2^53 − 1) (as an index). Anything else, including a [raw] that is not a list, gives
/// `[]`, and the error is kept.
List<GraphqlPathSegment> errorPathOf(Object? raw) {
  if (raw is! List<Object?>) {
    return const <GraphqlPathSegment>[];
  }
  final List<GraphqlPathSegment> path = <GraphqlPathSegment>[];
  for (final Object? entry in raw) {
    final GraphqlPathSegment? segment = switch (entry) {
      String() => GraphqlFieldSegment(entry),
      int() when entry >= 0 && entry <= maxSafeInteger => GraphqlIndexSegment(
        entry,
      ),
      double() when _isIndex(entry) => GraphqlIndexSegment(entry.toInt()),
      _ => null,
    };
    if (segment == null) {
      return const <GraphqlPathSegment>[];
    }
    path.add(segment);
  }
  return path;
}

/// A segment of an entity path in `extensions.dataConnect`: a `String`, or an integral,
/// non-negative number within ±(2^53 − 1) as an `int`; null for anything else.
Object? entityPathSegmentOf(Object? raw) => switch (raw) {
  String() => raw,
  int() when raw >= 0 && raw <= maxSafeInteger => raw,
  double() when _isIndex(raw) => raw.toInt(),
  _ => null,
};

bool _isIndex(double value) =>
    value.isFinite &&
    value >= 0 &&
    value <= maxSafeInteger &&
    value == value.truncateToDouble();

/// A deep copy of the JSON value [value]: fresh maps and lists, so that no two callers share one
/// (each listener and each caller gets its own).
Object? copyJson(Object? value) {
  return switch (value) {
    Map<Object?, Object?>() => <String, Object?>{
      for (final MapEntry<Object?, Object?> entry in value.entries)
        entry.key as String: copyJson(entry.value),
    },
    List<Object?>() => <Object?>[
      for (final Object? item in value) copyJson(item),
    ],
    _ => value,
  };
}

/// A deep copy of the JSON object [data]; see [copyJson].
Map<String, Object?> copyJsonObject(Map<String, Object?> data) =>
    copyJson(data) as Map<String, Object?>;

/// Whether the JSON values [a] and [b] are equal, at every depth; the order of keys does not
/// count.
bool jsonEquals(Object? a, Object? b) {
  if (a is Map<String, Object?>) {
    return b is Map<String, Object?> &&
        a.length == b.length &&
        a.entries.every(
          (MapEntry<String, Object?> entry) =>
              b.containsKey(entry.key) && jsonEquals(entry.value, b[entry.key]),
        );
  }
  if (a is List<Object?>) {
    if (b is! List<Object?> || a.length != b.length) {
      return false;
    }
    for (int i = 0; i < a.length; i++) {
      if (!jsonEquals(a[i], b[i])) {
        return false;
      }
    }
    return true;
  }
  return a == b;
}

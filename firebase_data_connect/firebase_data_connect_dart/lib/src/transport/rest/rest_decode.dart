/// Reading the REST transport's response bodies: success bodies, error extensions and error bodies.
///
/// Plain Dart: the unit tests run it on the VM against the same table as the gRPC decoder.
library;

import 'dart:typed_data';

import 'package:_firebase_transport_dart/_firebase_transport_dart.dart'
    hide maxSafeInteger;
import 'package:firebase_data_connect_dart/src/errors.dart';
import 'package:firebase_data_connect_dart/src/transport/transport.dart';
import 'package:firebase_data_connect_dart/src/value/json_values.dart';

/// The JSON depth a success body may have: data depth 100 plus the envelope.
const int _successDepth = maxDataDepth + 1;

/// The JSON depth read from an error body.
const int _errorDepth = maxJsonDepth;

/// The six known keys of `GraphqlErrorExtensions` and, for each, the values that mean its proto3
/// default (the gRPC decoder omits a field that holds its default). `null` is a default of every
/// key; an empty list is the default of `workarounds`.
const Map<String, Set<Object>> _extensionDefaults = <String, Set<Object>>{
  'file': <Object>{''},
  'code': <Object>{'OK', 0},
  'debugDetails': <Object>{''},
  'resource': <Object>{''},
  'warningLevel': <Object>{'WARNING_LEVEL_UNKNOWN', 0},
  'workarounds': <Object>{},
};

const WireFailure _invalid = WireFailure(
  RpcStatus.internal,
  invalidResponse: true,
);

/// The result of a 2xx [body]: a [WireResponse], or an invalid-response [WireFailure] when the body
/// is not strict JSON within the depth limit, is not an object, has a `data` that is not an object
/// or null, an `errors` that is not a list or null, or an error without a string `message`.
WireResult decodeSuccessBody(Uint8List body) {
  try {
    final Object? decoded = decodeGuardedBytes(body, maxDepth: _successDepth);
    if (decoded is! Map<String, Object?>) {
      return _invalid;
    }
    final ({List<EntityIdsAtPath> entries, bool malformed}) ids = _entityIdsOf(
      decoded['extensions'],
    );
    return WireResponse(
      data: _dataOf(decoded['data']),
      errors: _errorsOf(decoded['errors']),
      entityIds: ids.entries,
      entityIdsMalformed: ids.malformed,
    );
  } on FormatException {
    return _invalid;
  }
}

const ({List<EntityIdsAtPath> entries, bool malformed}) _noEntityIds = (
  entries: <EntityIdsAtPath>[],
  malformed: false,
);

const ({List<EntityIdsAtPath> entries, bool malformed}) _malformedEntityIds = (
  entries: <EntityIdsAtPath>[],
  malformed: true,
);

/// The entries of `extensions.dataConnect` in [extensions] that name entity ids, with the proto3
/// JSON names `path`, `entityId` and `entityIds`; other keys are not read. Anything of another
/// shape, a path segment that is neither a string nor an index included, makes the whole list
/// malformed; the response itself stays valid.
({List<EntityIdsAtPath> entries, bool malformed}) _entityIdsOf(
  Object? extensions,
) {
  if (extensions == null) {
    return _noEntityIds;
  }
  if (extensions is! Map<String, Object?>) {
    return _malformedEntityIds;
  }
  final Object? dataConnect = extensions['dataConnect'];
  if (dataConnect == null) {
    return _noEntityIds;
  }
  if (dataConnect is! List<Object?>) {
    return _malformedEntityIds;
  }
  final List<EntityIdsAtPath> entries = <EntityIdsAtPath>[];
  for (final Object? entry in dataConnect) {
    if (entry is! Map<String, Object?>) {
      return _malformedEntityIds;
    }
    final Object? rawId = entry['entityId'];
    final Object? rawIds = entry['entityIds'];
    final Object? rawPath = entry['path'];
    if (rawId != null && rawId is! String) {
      return _malformedEntityIds;
    }
    final String? entityId = rawId == null || rawId == ''
        ? null
        : rawId as String;
    final List<String> entityIds = <String>[];
    if (rawIds != null) {
      if (rawIds is! List<Object?>) {
        return _malformedEntityIds;
      }
      for (final Object? id in rawIds) {
        if (id is! String || id.isEmpty) {
          return _malformedEntityIds;
        }
        entityIds.add(id);
      }
    }
    if (entityId == null && entityIds.isEmpty) {
      continue;
    }
    final List<Object> path = <Object>[];
    if (rawPath != null) {
      if (rawPath is! List<Object?>) {
        return _malformedEntityIds;
      }
      for (final Object? raw in rawPath) {
        final Object? segment = entityPathSegmentOf(raw);
        if (segment == null) {
          return _malformedEntityIds;
        }
        path.add(segment);
      }
    }
    entries.add(
      EntityIdsAtPath(
        path,
        entityId: entityId,
        entityIds: List<String>.unmodifiable(entityIds),
      ),
    );
  }
  return (entries: entries, malformed: false);
}

Map<String, Object?>? _dataOf(Object? data) {
  return switch (data) {
    null => null,
    Map<String, Object?>() => normalizedResult(data),
    _ => throw const FormatException('data is not an object'),
  };
}

List<GraphqlError> _errorsOf(Object? errors) {
  return switch (errors) {
    null => const <GraphqlError>[],
    List<Object?>() => <GraphqlError>[
      for (final Object? error in errors) _errorOf(error),
    ],
    _ => throw const FormatException('errors is not a list'),
  };
}

GraphqlError _errorOf(Object? error) {
  if (error is! Map<String, Object?>) {
    throw const FormatException('an error is not an object');
  }
  final Object? message = error['message'];
  if (message is! String) {
    throw const FormatException('an error has no message');
  }
  return GraphqlError(
    message: message,
    path: errorPathOf(error['path']),
    locations: _locationsOf(error['locations']),
    extensions: restExtensions(error['extensions']),
  );
}

/// The source locations of [raw]: `[]` unless it is a list of objects, each with a whole-number
/// `line` and `column`.
List<SourceLocation> _locationsOf(Object? raw) {
  if (raw is! List<Object?>) {
    return const <SourceLocation>[];
  }
  final List<SourceLocation> locations = <SourceLocation>[];
  for (final Object? entry in raw) {
    if (entry is! Map<String, Object?>) {
      return const <SourceLocation>[];
    }
    final int? line = _wholeNumber(entry['line']);
    final int? column = _wholeNumber(entry['column']);
    if (line == null || column == null) {
      return const <SourceLocation>[];
    }
    locations.add(SourceLocation(line, column));
  }
  return locations;
}

/// The extensions of an error from the decoded [raw]: every key kept with its value, except that
/// each of the six known keys is dropped when it holds its own default value (`file`,
/// `debugDetails` and `resource` `""`; `code` `OK` or 0; `warningLevel` `WARNING_LEVEL_UNKNOWN` or
/// 0; `workarounds` `[]`; any of them `null`). Anything but an object gives `{}`.
Map<String, Object?> restExtensions(Object? raw) {
  if (raw is! Map<String, Object?>) {
    return const <String, Object?>{};
  }
  final Map<String, Object?> extensions = <String, Object?>{};
  for (final MapEntry<String, Object?> entry in raw.entries) {
    if (_isDefault(entry.key, entry.value)) {
      continue;
    }
    extensions[entry.key] = copyJson(entry.value);
  }
  return extensions;
}

bool _isDefault(String key, Object? value) {
  final Set<Object>? defaults = _extensionDefaults[key];
  if (defaults == null) {
    return false;
  }
  return switch (value) {
    null => true,
    List<Object?>() => key == 'workarounds' && value.isEmpty,
    _ => defaults.contains(value),
  };
}

/// [value] as an `int` when it is a whole number within ±(2^53 − 1), whether the decoder gave an
/// `int` or a `double` (`16` and `16.0` read the same on the VM and the web); null otherwise.
int? _wholeNumber(Object? value) {
  return switch (value) {
    int() when value.abs() <= maxSafeInteger => value,
    double()
        when value.isFinite &&
            value == value.truncateToDouble() &&
            value.abs() <= maxSafeInteger =>
      value.toInt(),
    _ => null,
  };
}

/// The failure of a non-2xx answer with [statusCode] and [body], in this order: a Google error body
/// with a known `error.status`; a grpc-gateway body (an object with a whole-number `code` from 1 to 16
/// and no `error` key); else the HTTP status. The server's message is `error.message`, else
/// `message`, through `sanitizeServerText`.
WireFailure decodeErrorBody(int statusCode, Uint8List body) {
  final RpcErrorBody? errorBody = parseRpcErrorBody(
    body,
    maxDepth: _errorDepth,
  );
  final RpcStatus? status = errorBody?.status;
  if (errorBody != null && status != null) {
    return WireFailure(status, serverMessage: errorBody.message);
  }
  final Map<String, Object?>? gateway = _objectOf(body);
  final int? code = _wholeNumber(gateway?['code']);
  final Object? message = gateway?['message'];
  final String? serverMessage =
      errorBody?.message ??
      (message is String ? sanitizeServerText(message) : null);
  if (gateway != null &&
      !gateway.containsKey('error') &&
      code != null &&
      code >= 1 &&
      code <= 16) {
    return WireFailure(RpcStatus.fromCode(code), serverMessage: serverMessage);
  }
  return WireFailure(
    RpcStatus.fromHttpStatus(statusCode),
    serverMessage: serverMessage,
  );
}

Map<String, Object?>? _objectOf(Uint8List body) {
  try {
    final Object? decoded = decodeGuardedBytes(body, maxDepth: _errorDepth);
    return decoded is Map<String, Object?> ? decoded : null;
  } on FormatException {
    return null;
  }
}

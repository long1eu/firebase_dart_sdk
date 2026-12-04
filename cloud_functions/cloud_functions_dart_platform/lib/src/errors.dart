import 'package:cloud_functions_dart/cloud_functions_dart.dart' as fd;
import 'package:cloud_functions_platform_interface/cloud_functions_platform_interface.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_core/firebase_core.dart';

/// [error] as the official plugin would report it.
///
/// * A `FirebaseFunctionsException` of `cloud_functions_dart` becomes the
///   `FirebaseFunctionsException` of FlutterFire with the same code, message
///   and details: the codes are the 16 canonical ones of every SDK, and
///   `details` is what the function put in its `HttpsError`, as the native
///   plugins pass it on.
/// * An [ArgumentError] of the client (an invalid name, region, custom domain,
///   URL, timeout or value, decision 25 of `docs/functions_decisions.md`)
///   becomes `invalid-argument`, and a [StateError] `internal`: FlutterFire
///   reports every failure of a call as a `FirebaseFunctionsException`.
/// * Another `FirebaseException` of `firebase_app_dart` (the `app-deleted`
///   error of a call in flight when its app is deleted) becomes the
///   `FirebaseException` of `firebase_core` with the same fields.
/// * Anything else, `firebase_core`'s own `no-app` among them, is returned
///   unchanged.
Object convertError(Object error, [StackTrace? stackTrace]) {
  return switch (error) {
    fd.FirebaseFunctionsException() => FirebaseFunctionsException(
      code: error.code,
      message: error.message ?? '',
      details: error.details,
      stackTrace: error.stackTrace ?? stackTrace,
    ),
    dart_app.FirebaseException() => FirebaseException(
      plugin: error.plugin,
      code: error.code,
      message: error.message,
      stackTrace: error.stackTrace ?? stackTrace,
    ),
    ArgumentError() => FirebaseFunctionsException(
      code: 'invalid-argument',
      message: _argumentMessage(error),
      stackTrace: stackTrace,
    ),
    StateError() => FirebaseFunctionsException(
      code: 'internal',
      message: error.message,
      stackTrace: stackTrace,
    ),
    _ => error,
  };
}

String _argumentMessage(ArgumentError error) {
  final String? name = error.name;
  final Object? message = error.message;
  final String text = message == null ? 'Invalid argument' : '$message';
  return name == null ? text : '$text ($name)';
}

/// Runs [body] and rethrows what it throws as [convertError] reports it.
Future<T> guard<T>(Future<T> Function() body) async {
  try {
    return await body();
  } catch (error, stackTrace) {
    final Object converted = convertError(error, stackTrace);
    if (identical(converted, error)) {
      rethrow;
    }
    Error.throwWithStackTrace(converted, stackTrace);
  }
}

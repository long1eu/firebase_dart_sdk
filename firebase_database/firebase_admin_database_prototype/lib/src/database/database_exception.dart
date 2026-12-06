// Copyright 2026 Google LLC
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

part of 'database.dart';

/// Realtime Database error code values.
///
/// Node's admin layer defines `internal-error` and `invalid-argument`; the
/// others are the kebab-case forms of the codes Node's database client puts on
/// plain errors (`PERMISSION_DENIED`, `UNAVAILABLE`, `TOO_BIG`, `maxretry`).
enum DatabaseErrorCode {
  internalError('internal-error'),
  invalidArgument('invalid-argument'),
  permissionDenied('permission-denied'),
  unauthenticated('unauthenticated'),
  notFound('not-found'),
  tooBig('too-big'),
  unavailable('unavailable'),
  maxRetries('max-retries'),
  unknownError('unknown-error');

  const DatabaseErrorCode(this.code);

  /// The string identifier for this error code.
  final String code;
}

/// Firebase Realtime Database exception.
class FirebaseDatabaseException extends FirebaseAdminException
    implements Exception {
  FirebaseDatabaseException(this.errorCode, [String? message])
    : super(databaseServiceName, errorCode.code, message);

  /// Builds an exception from a failed data request.
  ///
  /// Realtime Database error bodies are `{"error": "<message>"}` with no
  /// structured code, so the code comes from the HTTP status (and, for 401
  /// and 413, the message). The server's message is kept.
  @internal
  factory FirebaseDatabaseException.fromResponse(int statusCode, String body) {
    final message = _serverErrorMessage(body);
    final lower = message.toLowerCase();
    final code = switch (statusCode) {
      400 when lower.contains('exceeds the maximum size') =>
        DatabaseErrorCode.tooBig,
      400 => DatabaseErrorCode.invalidArgument,
      401 when lower.contains('permission denied') =>
        DatabaseErrorCode.permissionDenied,
      401 => DatabaseErrorCode.unauthenticated,
      403 => DatabaseErrorCode.permissionDenied,
      404 => DatabaseErrorCode.notFound,
      413 => DatabaseErrorCode.tooBig,
      >= 500 && < 600 => DatabaseErrorCode.unavailable,
      _ => DatabaseErrorCode.unknownError,
    };
    return FirebaseDatabaseException(code, message);
  }

  /// Builds the exception Node's admin layer throws for a failed security
  /// rules request: always `internal-error`, with the message
  /// `Error while accessing security rules: <server error>`.
  @internal
  factory FirebaseDatabaseException.fromRulesResponse(String body) {
    return FirebaseDatabaseException(
      DatabaseErrorCode.internalError,
      'Error while accessing security rules: ${_serverErrorMessage(body)}',
    );
  }

  /// The structured error code associated with this exception.
  final DatabaseErrorCode errorCode;

  @override
  String toString() => 'FirebaseDatabaseException: $code: $message';
}

/// The `error` string of a Realtime Database error body, or the whole body
/// when it has none.
String _serverErrorMessage(String body) {
  try {
    if (jsonDecode(body) case {'error': final String error}) {
      return error.trim();
    }
  } on FormatException {
    // Not JSON: the body itself is the message.
  }
  return body;
}

/// Wraps the body of an async function so any thrown exception is rethrown as
/// a [FirebaseDatabaseException] when applicable.
Future<T> _dbGuard<T>(Future<T> Function() fn) async {
  try {
    return await fn();
  } on FirebaseDatabaseException {
    rethrow;
  } on ClientException catch (error, stackTrace) {
    Error.throwWithStackTrace(
      FirebaseDatabaseException(
        DatabaseErrorCode.unavailable,
        'Network error: ${error.message}',
      ),
      stackTrace,
    );
  } on IOException catch (error, stackTrace) {
    Error.throwWithStackTrace(
      FirebaseDatabaseException(
        DatabaseErrorCode.unavailable,
        'Network error: $error',
      ),
      stackTrace,
    );
  }
}

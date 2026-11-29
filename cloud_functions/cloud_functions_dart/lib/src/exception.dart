import 'dart:async';

import 'package:_firebase_transport_dart/_firebase_transport_dart.dart';
import 'package:cloud_functions_dart/src/platform.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart'
    show FirebaseException;
import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';

/// Thrown when a callable function call or stream fails.
///
/// It extends [FirebaseException] with the plugin `firebase_functions`, as FlutterFire's
/// exception does, so `on FirebaseException catch (e)` catches it too. Branch on [code], or on
/// [errorCode], its typed form; [message] is for people.
///
/// The function chose the code when it threw an `HttpsError`; the server's message and [details]
/// are kept for every code. The client makes these codes itself:
///
/// - `unavailable`: the request did not reach the server, or the connection broke (on the web
///   also a response without CORS headers); the auth token provider did not answer within 10 s.
/// - `deadline-exceeded`: the call did not finish within its timeout; a stream got no response,
///   or no bytes, for its timeout.
/// - `cancelled`: the abort trigger completed, or the `FirebaseFunctions` was closed.
/// - `unauthenticated`: the auth token provider failed.
/// - `failed-precondition`: the ID token is longer than 8192 characters; tokens may not be sent
///   to the URL.
/// - `internal`: the response is not a callable response, is too large or holds an invalid value.
///
/// A response without a callable error body takes its code from the HTTP status (404 is
/// `not-found`, 500 is `internal`, and so on); see [httpStatus].
///
/// Equality is [FirebaseException]'s: [plugin], [code] and [message]. [httpStatus], [details] and
/// [cause] are not compared, so equality stays symmetric with a plain [FirebaseException]; compare
/// those fields directly when they matter.
final class FirebaseFunctionsException extends FirebaseException {
  /// Creates an exception with [code] and [message]. The package creates them; you need this only
  /// in tests.
  const FirebaseFunctionsException({
    required String code,
    required String message,
    this.details,
    this.httpStatus,
    this.cause,
    super.stackTrace,
  }) : super(plugin: 'firebase_functions', code: code, message: message);

  /// The decoded `details` of the function's error, or null.
  final Object? details;

  /// The HTTP status of the response, or null when no status is known: there was no response (a
  /// network error, a timeout, a cancel or a token failure), or the 2xx body of a unary call was
  /// stopped at its 32 MiB cap, which the transport reports without the status. A stream's JSON
  /// answer or event over its cap reports the HTTP status of its response.
  final int? httpStatus;

  /// Always null in this version.
  ///
  /// A token failure is described only by the provider error's type name in [message]; a transport
  /// failure carries nothing, since the transport's text can print the request URL.
  final Object? cause;

  /// The [code] as a [FunctionsErrorCode]; [FunctionsErrorCode.unknown] for a code that is not
  /// one of the 16 canonical codes.
  FunctionsErrorCode get errorCode => FunctionsErrorCode.fromCode(code);

  /// `[firebase_functions/<code>] <message>`, plus ` (HTTP <n>)` when [httpStatus] is set. It never
  /// holds [details] or [cause].
  @override
  String toString() {
    final int? status = httpStatus;
    final String suffix = status == null ? '' : ' (HTTP $status)';
    return '[$plugin/$code] $message$suffix';
  }
}

/// The codes a [FirebaseFunctionsException] can have: the 16 canonical error codes in kebab case.
@Deprecated('Use FunctionsErrorCode')
const Set<String> firebaseFunctionsExceptionCodes = <String>{
  'cancelled',
  'unknown',
  'invalid-argument',
  'deadline-exceeded',
  'not-found',
  'already-exists',
  'permission-denied',
  'resource-exhausted',
  'failed-precondition',
  'aborted',
  'out-of-range',
  'unimplemented',
  'internal',
  'unavailable',
  'data-loss',
  'unauthenticated',
};

/// The 16 canonical error codes of a [FirebaseFunctionsException], as returned by
/// [FirebaseFunctionsException.errorCode].
///
/// New values may be added in any minor release: a `switch` over this enum needs a `default` (or
/// wildcard) branch.
enum FunctionsErrorCode {
  /// The call was cancelled.
  cancelled('cancelled'),

  /// An error that fits no other code, or a code this version does not know.
  unknown('unknown'),

  /// The client sent an invalid argument.
  invalidArgument('invalid-argument'),

  /// The call did not finish in time.
  deadlineExceeded('deadline-exceeded'),

  /// The function or a resource it needs was not found.
  notFound('not-found'),

  /// The resource the call tried to create exists already.
  alreadyExists('already-exists'),

  /// The caller may not run the function.
  permissionDenied('permission-denied'),

  /// A quota or another resource is exhausted.
  resourceExhausted('resource-exhausted'),

  /// The system is not in a state the call needs.
  failedPrecondition('failed-precondition'),

  /// The call was aborted, for example by a concurrency conflict.
  aborted('aborted'),

  /// A value was outside the valid range.
  outOfRange('out-of-range'),

  /// The function is not implemented or not enabled.
  unimplemented('unimplemented'),

  /// An error of the server or of the response.
  internal('internal'),

  /// The service is unavailable or the request did not arrive.
  unavailable('unavailable'),

  /// Data was lost or corrupted.
  dataLoss('data-loss'),

  /// The caller has no valid authentication.
  unauthenticated('unauthenticated');

  const FunctionsErrorCode(this.code);

  /// The kebab-case string of [FirebaseFunctionsException.code].
  final String code;

  /// The value for [code], or [unknown] when [code] is none of the 16 codes.
  static FunctionsErrorCode fromCode(String code) {
    for (final FunctionsErrorCode value in values) {
      if (value.code == code) {
        return value;
      }
    }
    return unknown;
  }
}

/// The message of a call that was cancelled by its abort trigger or a stream subscription cancel.
@internal
const String cancelledMessage = 'The call was cancelled.';

/// The message of a call that was ended by `FirebaseFunctions.close` or the deletion of its app.
@internal
const String closedMessage = 'This FirebaseFunctions was closed.';

/// The message of a response body over 32 MiB, or of a stream event over 32 MiB.
@internal
const String tooLargeMessage = 'Response is larger than 32 MiB.';

/// The message of a value the decoder refused (§5.6 rule 4).
@internal
const String invalidValueMessage = 'Response contains an invalid value.';

/// An `internal` exception with [message], for a response with [httpStatus].
@internal
FirebaseFunctionsException internalError(
  String message, {
  int? httpStatus,
  Object? details,
}) {
  return FirebaseFunctionsException(
    code: RpcStatus.internal.firebaseCode,
    message: message,
    details: details,
    httpStatus: httpStatus,
  );
}

/// A `cancelled` exception; [closed] picks the message of `close()` over the abort trigger's.
@internal
FirebaseFunctionsException cancelledError({required bool closed}) {
  return FirebaseFunctionsException(
    code: RpcStatus.cancelled.firebaseCode,
    message: closed ? closedMessage : cancelledMessage,
  );
}

/// A `deadline-exceeded` exception with [message].
@internal
FirebaseFunctionsException deadlineError(String message) {
  return FirebaseFunctionsException(
    code: RpcStatus.deadlineExceeded.firebaseCode,
    message: message,
  );
}

/// `<n> s` in whole seconds (rounded), or `<n> ms` below one second, for the deadline messages.
@internal
String describeDuration(Duration duration) {
  final int milliseconds = duration.inMilliseconds;
  if (milliseconds < 1000) {
    return '$milliseconds ms';
  }
  return '${(milliseconds / 1000).round()} s';
}

/// The exception a call reports for [error], a failure of the token wait or of a shared send, or
/// null when [error] is not one, which the caller rethrows unchanged.
///
/// [closed] picks the message of a cancel. [instanceClosed] is true once `FirebaseFunctions.close`
/// started (deleting the app starts it); a [StateError] (the deleted app's, from the token wait)
/// is then the `cancelled` "This FirebaseFunctions was closed." of a call the deletion ended, and
/// otherwise passes through. [deadlineMessage] is the message of a
/// [TimeoutException]. No exception of the transport is kept, not even as `cause`, and its
/// `causeType` and `detail` are not copied into the message.
@internal
FirebaseFunctionsException? exceptionOfFailure(
  Object error, {
  required bool closed,
  required bool instanceClosed,
  required String deadlineMessage,
}) {
  return switch (error) {
    FirebaseFunctionsException() => error,
    TimeoutException() => deadlineError(deadlineMessage),
    TransportException(failure: TransportFailure.cancelled) => cancelledError(
      closed: closed,
    ),
    TransportException() || http.ClientException() => _networkError(),
    CapExceededException() => internalError(tooLargeMessage),
    TokenFetchException() => _tokenError(error),
    StateError() when instanceClosed => cancelledError(closed: true),
    _ => null,
  };
}

FirebaseFunctionsException _networkError() {
  const String message =
      'The request did not reach the server, or the connection broke.';
  const String web =
      ' On the web this is also how a response without CORS headers appears.';
  return FirebaseFunctionsException(
    code: RpcStatus.unavailable.firebaseCode,
    message: isWeb ? '$message$web' : message,
  );
}

FirebaseFunctionsException _tokenError(TokenFetchException error) {
  final String message = switch (error.failure) {
    TokenFailure.authProviderFailed => _providerFailedMessage(error.causeType),
    TokenFailure.authTimedOut =>
      'The auth token provider did not answer within 10 s.',
    TokenFailure.authTokenTooLong =>
      'The ID token is longer than 8192 characters.',
    TokenFailure.destinationRefused => 'Tokens may not be sent to this URL.',
  };
  return FirebaseFunctionsException(
    code: rpcStatusOfFailure(error).firebaseCode,
    message: message,
  );
}

String _providerFailedMessage(String? causeType) {
  const String base = 'Could not get the ID token of the signed-in user';
  return causeType == null ? '$base.' : '$base ($causeType).';
}

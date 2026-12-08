import 'package:_firebase_transport_dart/_firebase_transport_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_data_connect_dart/src/transport/transport.dart';
import 'package:meta/meta.dart';

/// What went wrong with a Data Connect call, as [DataConnectException.errorCode] reports it.
///
/// Most values are the gRPC status the service answered with (or that a transport failure maps
/// to), with the same names as in the other Firebase clients. [partialError], [invalidResponse],
/// [codecFailed] and [clientClosed] come from this client.
///
/// New values may be added in any minor release: a `switch` over this enum needs a `default` (or
/// wildcard) branch.
enum DataConnectExceptionCode {
  /// The call was cancelled.
  cancelled('cancelled'),

  /// An unknown error, or a status this client has no name for.
  unknown('unknown'),

  /// The service refused an argument of the call.
  invalidArgument('invalid-argument'),

  /// The call ran out of time.
  deadlineExceeded('deadline-exceeded'),

  /// The service, connector or operation was not found.
  notFound('not-found'),

  /// The thing to create exists already.
  alreadyExists('already-exists'),

  /// The caller may not run the operation.
  permissionDenied('permission-denied'),

  /// A quota or limit is used up.
  resourceExhausted('resource-exhausted'),

  /// The system is not in the state the call needs.
  failedPrecondition('failed-precondition'),

  /// The call was aborted: by the service (its `ABORTED` status, for example a conflict), or by
  /// this client before anything was sent, because the signed-in user or the app's Auth provider
  /// changed while the call waited for its tokens or before its one retry.
  ///
  /// The two cannot be told apart by the code; the client's own has no
  /// [DataConnectException.serverMessage], but so has a service status without a message. Do not
  /// retry on this code automatically: a retry of a call that was made for one user runs as the
  /// user who is signed in now. Call again only where that is what the application means.
  aborted('aborted'),

  /// A value is outside the range the service accepts.
  outOfRange('out-of-range'),

  /// The service does not implement the call.
  unimplemented('unimplemented'),

  /// The service failed on its side.
  internal('internal'),

  /// The service cannot be reached, or did not answer in time.
  unavailable('unavailable'),

  /// Data was lost or is corrupt.
  dataLoss('data-loss'),

  /// The call has no valid credentials, or the service refused them.
  unauthenticated('unauthenticated'),

  /// The response has GraphQL errors ([DataConnectOperationException]).
  partialError('partial-error'),

  /// The response could not be read.
  invalidResponse('invalid-response'),

  /// The `decode` function of the reference threw.
  codecFailed('codec-failed'),

  /// The instance was closed (`DataConnect.close`, or its app was deleted).
  clientClosed('client-closed'),

  /// A query with `FetchPolicy.cacheOnly` has no cached result for the caller, or the instance
  /// has no cache. No request was sent.
  cacheMiss('cache-miss');

  const DataConnectExceptionCode(this.code);

  /// The kebab-case text of this value, which is [FirebaseException.code] of the exception.
  final String code;
}

/// The exception a Data Connect call throws.
///
/// [errorCode] says what went wrong; [code] is its kebab-case text. The message never contains a
/// token, the API key, a URL with its query, variables or result data. Text the server sent is
/// only in [serverMessage].
class DataConnectException extends FirebaseException {
  /// An exception of kind [errorCode]; [message] describes it for people.
  DataConnectException(
    this.errorCode, {
    super.message,
    this.serverMessage,
    this.cause,
  }) : super(plugin: 'data_connect', code: errorCode.code);

  /// What went wrong.
  final DataConnectExceptionCode errorCode;

  /// The message the server sent with its error, with control characters removed and cut to 1 KiB;
  /// null when it sent none.
  final String? serverMessage;

  /// What the application's own `decode` function threw, for [DataConnectExceptionCode.codecFailed];
  /// null otherwise. A transport or token failure never sets it.
  final Object? cause;
}

/// The server answered with GraphQL errors ([DataConnectExceptionCode.partialError]), for queries
/// and mutations alike.
///
/// A mutation that reports errors may have written: [rawData] and [data] carry what the server
/// returned.
final class DataConnectOperationException<Data> extends DataConnectException {
  /// An exception for [errors], with the data the server returned alongside them.
  DataConnectOperationException({
    required List<GraphqlError> errors,
    this.rawData,
    this.data,
  }) : errors = List<GraphqlError>.unmodifiable(errors),
       super(
         DataConnectExceptionCode.partialError,
         message: errors.length == 1
             ? 'The operation returned 1 GraphQL error.'
             : 'The operation returned ${errors.length} GraphQL errors.',
       );

  /// The GraphQL errors the server returned.
  final List<GraphqlError> errors;

  /// The `data` object of the response; null when the server sent none.
  final Map<String, Object?>? rawData;

  /// [rawData] as the reference's `decode` function read it; null when there was no data or
  /// `decode` threw.
  final Data? data;
}

/// One GraphQL error of a response.
///
/// It has no value equality: two errors are equal only when they are the same object.
@immutable
final class GraphqlError {
  /// An error with [message] at [path] and [locations], with [extensions].
  ///
  /// The error keeps its own unmodifiable copies of the arguments.
  GraphqlError({
    required this.message,
    Iterable<GraphqlPathSegment> path = const <GraphqlPathSegment>[],
    Iterable<SourceLocation> locations = const <SourceLocation>[],
    Map<String, Object?> extensions = const <String, Object?>{},
  }) : path = List<GraphqlPathSegment>.unmodifiable(path),
       locations = List<SourceLocation>.unmodifiable(locations),
       extensions = Map<String, Object?>.unmodifiable(extensions);

  /// What went wrong, as the server wrote it.
  final String message;

  /// Where in the result the error belongs. Empty when the server sent none, or sent one that was
  /// not a list of field names and list indexes.
  final List<GraphqlPathSegment> path;

  /// Where in the operation's source the error belongs.
  final List<SourceLocation> locations;

  /// The error's extensions with their proto3-JSON names (`file`, `code`, `debugDetails`,
  /// `resource`, `warningLevel`, `workarounds`), without default values; for example `{'code':
  /// 'INVALID_ARGUMENT'}`.
  final Map<String, Object?> extensions;

  /// The status of `extensions['code']`, read as a status name or as a whole-number code from 1 to
  /// 16; [DataConnectExceptionCode.internal] when it is absent, `OK` (or 0) or neither.
  ///
  /// It is one of the gRPC status values of [DataConnectExceptionCode].
  DataConnectExceptionCode get errorCode {
    final Object? raw = extensions['code'];
    final RpcStatus? status =
        raw is num && raw.isFinite && raw == raw.truncateToDouble()
        ? (raw >= 1 && raw <= 16 ? RpcStatus.fromCode(raw.toInt()) : null)
        : RpcStatus.fromWireName(raw);
    if (status == null || status == RpcStatus.ok) {
      return DataConnectExceptionCode.internal;
    }
    return exceptionCodeOfStatus(status);
  }

  @override
  String toString() => 'GraphqlError(${errorCode.code})';
}

/// One step of the path of a [GraphqlError]: a field name or a list index.
///
/// Switch over it exhaustively. Adding a subtype is a breaking change and ships only in a major
/// release.
///
/// ```dart
/// switch (segment) {
///   case GraphqlFieldSegment(:final name): ...
///   case GraphqlIndexSegment(:final index): ...
/// }
/// ```
@immutable
sealed class GraphqlPathSegment {
  const GraphqlPathSegment();
}

/// A field name in the path of a [GraphqlError].
final class GraphqlFieldSegment extends GraphqlPathSegment {
  /// The segment for the field [name].
  const GraphqlFieldSegment(this.name);

  /// The field name, or its alias.
  final String name;

  @override
  bool operator ==(Object other) =>
      other is GraphqlFieldSegment && other.name == name;

  @override
  int get hashCode => name.hashCode;

  @override
  String toString() => name;
}

/// A list index in the path of a [GraphqlError].
final class GraphqlIndexSegment extends GraphqlPathSegment {
  /// The segment for the list position [index].
  const GraphqlIndexSegment(this.index);

  /// The position in the list, from 0.
  final int index;

  @override
  bool operator ==(Object other) =>
      other is GraphqlIndexSegment && other.index == index;

  @override
  int get hashCode => index.hashCode;

  @override
  String toString() => '$index';
}

/// A line and column in the source of an operation.
@immutable
final class SourceLocation {
  /// The position [line], [column].
  const SourceLocation(this.line, this.column);

  /// The line, from 1.
  final int line;

  /// The column, from 1.
  final int column;

  @override
  bool operator ==(Object other) =>
      other is SourceLocation && other.line == line && other.column == column;

  @override
  int get hashCode => Object.hash(line, column);

  @override
  String toString() => 'SourceLocation($line, $column)';
}

/// The exception for [failure]: `invalid-response` when the response could not be read, else the
/// status's kebab code with the server's message in [DataConnectException.serverMessage].
@internal
DataConnectException exceptionOfFailure(WireFailure failure) {
  if (failure.invalidResponse) {
    return DataConnectException(
      DataConnectExceptionCode.invalidResponse,
      message: 'The response could not be read.',
    );
  }
  final RpcStatus status = failure.status == RpcStatus.ok
      ? RpcStatus.unknown
      : failure.status;
  return DataConnectException(
    exceptionCodeOfStatus(status),
    message: 'The call failed with status ${status.firebaseCode}.',
    serverMessage: failure.serverMessage,
  );
}

/// The exception for [error]: the code of `rpcStatusOfFailure`, a null cause, and a message that
/// names the failure and, when the provider threw, the type of its error.
@internal
DataConnectException exceptionOfTokenFailure(TokenFetchException error) {
  final String? causeType = error.causeType;
  final String thrown = causeType == null
      ? ''
      : ' (the provider threw $causeType)';
  return DataConnectException(
    exceptionCodeOfStatus(rpcStatusOfFailure(error)),
    message:
        'The tokens of the call could not be fetched: ${error.failure.name}$thrown.',
  );
}

/// The exception of a call made during or after `close()`.
@internal
DataConnectException clientClosedException() => DataConnectException(
  DataConnectExceptionCode.clientClosed,
  message: 'The DataConnect instance was closed.',
);

/// The code of the gRPC status [status]; `OK`, which is no failure, is
/// [DataConnectExceptionCode.unknown].
@internal
DataConnectExceptionCode exceptionCodeOfStatus(RpcStatus status) {
  return switch (status) {
    RpcStatus.ok || RpcStatus.unknown => DataConnectExceptionCode.unknown,
    RpcStatus.cancelled => DataConnectExceptionCode.cancelled,
    RpcStatus.invalidArgument => DataConnectExceptionCode.invalidArgument,
    RpcStatus.deadlineExceeded => DataConnectExceptionCode.deadlineExceeded,
    RpcStatus.notFound => DataConnectExceptionCode.notFound,
    RpcStatus.alreadyExists => DataConnectExceptionCode.alreadyExists,
    RpcStatus.permissionDenied => DataConnectExceptionCode.permissionDenied,
    RpcStatus.resourceExhausted => DataConnectExceptionCode.resourceExhausted,
    RpcStatus.failedPrecondition => DataConnectExceptionCode.failedPrecondition,
    RpcStatus.aborted => DataConnectExceptionCode.aborted,
    RpcStatus.outOfRange => DataConnectExceptionCode.outOfRange,
    RpcStatus.unimplemented => DataConnectExceptionCode.unimplemented,
    RpcStatus.internal => DataConnectExceptionCode.internal,
    RpcStatus.unavailable => DataConnectExceptionCode.unavailable,
    RpcStatus.dataLoss => DataConnectExceptionCode.dataLoss,
    RpcStatus.unauthenticated => DataConnectExceptionCode.unauthenticated,
  };
}

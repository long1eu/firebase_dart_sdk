import 'package:_firebase_transport_dart/src/headers.dart' show maxTokenLength;

/// A failure of this package, as one closed family.
///
/// Every exception the package throws on its own is a subtype, so a product that wants to handle
/// "any transport problem" catches [TransportError], and a `switch` over it is exhaustive:
///
/// - [TransportException]: the request failed below HTTP, was cancelled or was redirected;
/// - [CapExceededException]: a body was longer than its cap;
/// - [TokenFetchException]: no tokens could be given;
/// - [SseException]: a server-sent events body is malformed or too large.
///
/// A `TimeoutException` of `dart:async` (a deadline) and the `FormatException` of the guarded JSON
/// decoders are not in the family: they are the SDK's own types. `rpcStatusOfFailure` maps all of
/// them to a status.
sealed class TransportError implements Exception {
  /// Subclasses only.
  const TransportError();
}

/// Why a request failed below HTTP.
enum TransportFailure {
  /// The client failed to send the request or to read its response.
  network,

  /// The request was aborted: its `cancel` future completed, or the client reported an abort.
  cancelled,

  /// The server answered with a redirect, which is never followed or returned.
  redirected,
}

/// A failure of the transport, with nothing of the request's URL in it.
///
/// The client's exception object and its stack trace are not kept: only its type name in
/// [causeType] and, for an `http.ClientException`, its message in [detail] with the request URL,
/// its query, its query values and its header values redacted.
final class TransportException extends TransportError {
  /// A failure of kind [failure].
  const TransportException(
    this.failure, {
    this.causeType,
    this.detail,
    this.statusCode,
  });

  /// What failed.
  final TransportFailure failure;

  /// For [TransportFailure.redirected], the HTTP status of the refused response: a 3xx, or the
  /// status a client gave from another origin after following a redirect itself. Null for the other
  /// failures.
  final int? statusCode;

  /// The runtime type name of the client's exception. Under dart2js it may be a minified name.
  final String? causeType;

  /// An `http.ClientException`'s message, redacted and sanitized; null for any other cause.
  ///
  /// It can still name the host (a failed lookup) or quote text the server sent, such as a
  /// response header value in a browser's message.
  final String? detail;

  @override
  String toString() => 'TransportException: ${failure.name}';
}

/// A 2xx body longer than its cap.
final class CapExceededException extends TransportError {
  /// The body was longer than [cap] bytes.
  const CapExceededException(this.cap);

  /// The cap in bytes.
  final int cap;

  @override
  String toString() =>
      'CapExceededException: the body is longer than $cap bytes';
}

/// Why `TokenSource.tokensFor` could not give tokens.
enum TokenFailure {
  /// The Auth provider threw, or gave a token that is not token text.
  authProviderFailed,

  /// The Auth provider did not answer within the wait, or is paused after doing so.
  authTimedOut,

  /// The Auth token is longer than [maxTokenLength].
  authTokenTooLong,

  /// The destination may not receive tokens.
  destinationRefused,
}

/// `TokenSource.tokensFor` could not give tokens for a reason that must fail the call.
///
/// A product catches it and throws its own exception; `rpcStatusOfFailure` gives the status.
final class TokenFetchException extends TransportError {
  /// A failure of the kind [failure], caused by an error of the type named [causeType].
  const TokenFetchException(this.failure, {this.causeType});

  /// The reason.
  final TokenFailure failure;

  /// The runtime type name of the provider's error, for [TokenFailure.authProviderFailed] when the
  /// provider threw; null otherwise. The error itself is not kept: its text can hold a URL.
  final String? causeType;

  /// `TokenFetchException: <failure name>`.
  @override
  String toString() => 'TokenFetchException: ${failure.name}';
}

/// A server-sent events body that `SseDecoder` could not go on with.
///
/// The decoder adds one of these as an error of its stream, after the events completed before it,
/// and then ends the stream.
sealed class SseException extends TransportError {
  /// Subclasses only.
  const SseException();
}

/// The body holds invalid UTF-8, a chunk value outside 0 to 255 (not a byte), or it ended inside a
/// line or inside an event.
final class SseMalformed extends SseException {
  /// The body is malformed; [truncated] is true when it ended inside a line or an event.
  const SseMalformed({this.truncated = false});

  /// True when the body ended inside a line or an event, false for invalid bytes.
  final bool truncated;

  @override
  bool operator ==(Object other) =>
      other is SseMalformed && other.truncated == truncated;

  @override
  int get hashCode => Object.hash(SseMalformed, truncated);

  @override
  String toString() => 'SseMalformed(truncated: $truncated)';
}

/// The bytes of the current line plus the event's accumulated data passed `maxEventBytes`.
///
/// The line counts every byte of its text, field name and colon included (`data: x` is 7 bytes),
/// without its line end; the accumulated data counts each value with its line feed (`x` gives 2
/// bytes). Comment lines count while they are read.
final class SseEventTooLarge extends SseException {
  /// The event is too large.
  const SseEventTooLarge();

  @override
  bool operator ==(Object other) => other is SseEventTooLarge;

  @override
  int get hashCode => (SseEventTooLarge).hashCode;

  @override
  String toString() => 'SseEventTooLarge()';
}

/// The bytes of the body so far passed `maxStreamBytes`.
final class SseStreamTooLarge extends SseException {
  /// The stream is too large.
  const SseStreamTooLarge();

  @override
  bool operator ==(Object other) => other is SseStreamTooLarge;

  @override
  int get hashCode => (SseStreamTooLarge).hashCode;

  @override
  String toString() => 'SseStreamTooLarge()';
}

import 'dart:async';

import 'package:cloud_functions_dart/src/call_engine.dart';
import 'package:cloud_functions_dart/src/exception.dart';
import 'package:cloud_functions_dart/src/firebase_functions.dart';
import 'package:cloud_functions_dart/src/request.dart';
import 'package:cloud_functions_dart/src/serializer.dart';
import 'package:cloud_functions_dart/src/streaming.dart';

/// The options of one callable.
final class HttpsCallableOptions {
  /// Options with [timeout] and [limitedUseAppCheckTokens].
  ///
  /// [timeout] null uses the timeout of the `FirebaseFunctions` instance. Any positive duration is
  /// accepted and clamped to 2147483647 ms; zero or negative is an [ArgumentError] when the
  /// callable is created.
  ///
  /// [limitedUseAppCheckTokens] sends a limited-use App Check token instead of the session token.
  /// It needs an App Check provider that implements `LimitedUseAppCheckTokenProvider`; with any
  /// other provider no App Check header is sent.
  const HttpsCallableOptions({
    this.timeout,
    this.limitedUseAppCheckTokens = false,
  });

  /// The timeout of each call, token wait included, or null for the instance's.
  final Duration? timeout;

  /// Whether each call sends a limited-use App Check token.
  final bool limitedUseAppCheckTokens;
}

/// A reference to one callable function, from [FirebaseFunctions.httpsCallable] or
/// [FirebaseFunctions.httpsCallableFromUrl]; it has no public constructor.
///
/// It holds no connection: each [call] and each listen to a [stream] sends one request.
final class HttpsCallable {
  HttpsCallable._(
    this._engine, {
    required this.url,
    required this.options,
    required this.timeout,
    required bool originChosenByApplication,
  }) : _originChosenByApplication = originChosenByApplication;

  final CallEngine _engine;
  final bool _originChosenByApplication;

  /// The URL the call goes to.
  final Uri url;

  /// The options this callable was created with.
  final HttpsCallableOptions options;

  /// The effective timeout: `options.timeout`, or the instance's timeout, clamped to 2147483647 ms.
  final Duration timeout;

  /// Calls the function with [data] and returns its result; `callable(data)` does the same.
  ///
  /// [T] is the type the caller expects `result.data` to have, for example
  /// `call<Map<String, Object?>>(...)`; without it [T] is `dynamic`. A result of another type
  /// fails the call with a [FirebaseFunctionsException] whose code is `internal`; the decoded
  /// types are listed at [HttpsCallableResult.data]. Decoded lists and maps are `List<Object?>`
  /// and `Map<String, Object?>`, so `call<List<String>>()` always fails: ask for `List<Object?>`
  /// and cast the items.
  ///
  /// [data] is encoded synchronously: a value that is not JSON (null, bool, finite num, String,
  /// List, Map with String keys, at most 512 levels deep) throws an [ArgumentError] at once.
  ///
  /// Throws a [StateError] at once, before [data] is encoded, when the [FirebaseFunctions] was
  /// closed ([FirebaseFunctions.isClosed]). A call that is in flight when it is closed fails with
  /// the code `cancelled` instead.
  ///
  /// Fails with a [FirebaseFunctionsException] for an error the function threw, a network
  /// failure, the timeout (which covers the token wait) and an invalid response. The function may
  /// still run to its end on the server after a timeout or a cancel.
  ///
  /// To cancel the call from outside, use [callAbortable].
  Future<HttpsCallableResult<T>> call<T>([Object? data]) =>
      _call<T>(data, null);

  /// [call] with an [abortTrigger]: when it completes, with a value or an error, the request is
  /// aborted and the future fails with a [FirebaseFunctionsException] whose code is `cancelled`.
  ///
  /// A trigger that completed before the call sends nothing. Completing it after the call ended
  /// has no effect. Everything else is as in [call].
  Future<HttpsCallableResult<T>> callAbortable<T>(
    Object? data, {
    required Future<void> abortTrigger,
  }) {
    // Handled before anything can throw, so a trigger that fails later is never unhandled.
    abortTrigger.ignore();
    return _call<T>(data, abortTrigger);
  }

  /// Calls a streaming function with [data]; emits each chunk as a [CallableMessage] and the
  /// return value as the last event, a [CallableResult].
  ///
  /// [data] is encoded synchronously, as in [call], and the same [StateError] is thrown at once
  /// after [FirebaseFunctions.close]. The stream is single-subscription and the request is sent
  /// when it is listened to. Cancelling the subscription aborts the request; nothing is emitted
  /// after it.
  ///
  /// [timeout] bounds the wait for the response headers (token wait included) and each silence in
  /// the body, not the stream's total time: keep it above the function's `heartbeatSeconds`.
  /// Errors are [FirebaseFunctionsException]s, each followed by done.
  Stream<CallableStreamEvent> stream([Object? data]) =>
      CallableStream(_request(data)).stream;

  Future<HttpsCallableResult<T>> _call<T>(
    Object? data,
    Future<void>? abortTrigger,
  ) {
    final CallRequest request = _request(data);
    final InFlightCall inFlight = _engine.startCall(abortTrigger);
    return request.send(inFlight).then(_typed<T>);
  }

  /// The closed check comes before the encoding.
  CallRequest _request(Object? data) {
    _engine.throwIfClosed();
    return CallRequest(
      engine: _engine,
      url: url,
      body: encodeRequestBody(data),
      timeout: timeout,
      limitedUseAppCheckTokens: options.limitedUseAppCheckTokens,
      originChosenByApplication: _originChosenByApplication,
    );
  }
}

/// The result of [HttpsCallable.call].
///
/// [T] is the type of [data] that the caller asked for in `call<T>`; the call fails with an
/// `internal` [FirebaseFunctionsException] when the response is of another type, so a result
/// always holds a `T`.
final class HttpsCallableResult<T> {
  /// A result holding [data].
  const HttpsCallableResult(this.data);

  /// The decoded value: null, bool, int, double, String, `List<Object?>` or
  /// `Map<String, Object?>`. Numbers keep the type the JSON gave them; read them as `num`.
  ///
  /// The protocol's 64-bit wrappers (`Int64Value` and `UInt64Value`) have no Dart type: they
  /// arrive here as plain `int`s. One outside the range of a Dart `int` (or, on the web, outside
  /// ±(2^53 - 1)) fails the call with an `internal` [FirebaseFunctionsException].
  final T data;
}

/// An event of [HttpsCallable.stream]: a [CallableMessage] for each chunk, then a
/// [CallableResult].
///
/// Read the payload with [data], or match the kind of event:
///
/// ```dart
/// await for (final CallableStreamEvent event in callable.stream(input)) {
///   switch (event) {
///     case CallableMessage(:final Object? data):
///       print('chunk: $data');
///     case CallableResult(:final Object? data):
///       print('result: $data');
///   }
/// }
/// ```
///
/// Adding a subtype is a breaking change and ships only in a major release.
sealed class CallableStreamEvent {
  /// Subclasses only.
  const CallableStreamEvent(this.data);

  /// The decoded payload of the event, typed as [HttpsCallableResult.data].
  final Object? data;
}

/// A chunk the function sent with `sendChunk`.
final class CallableMessage extends CallableStreamEvent {
  /// A chunk holding [data].
  const CallableMessage(super.data);
}

/// The function's return value; always the last event.
final class CallableResult extends CallableStreamEvent {
  /// A result holding [data].
  const CallableResult(super.data);
}

/// The callable of [url] for [engine]; the only way to make one, so [HttpsCallable] has no
/// public constructor.
///
/// [timeout] is the effective timeout, already checked and clamped; [originChosenByApplication]
/// is true only for `FirebaseFunctions.httpsCallableFromUrl`.
HttpsCallable newCallable(
  CallEngine engine, {
  required Uri url,
  required HttpsCallableOptions options,
  required Duration timeout,
  required bool originChosenByApplication,
}) {
  return HttpsCallable._(
    engine,
    url: url,
    options: options,
    timeout: timeout,
    originChosenByApplication: originChosenByApplication,
  );
}

HttpsCallableResult<T> _typed<T>(Object? value) {
  if (value is! T) {
    throw internalError('The result is not of the type the call asked for.');
  }
  return HttpsCallableResult<T>(value);
}

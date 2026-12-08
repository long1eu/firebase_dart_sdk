import 'dart:async';
import 'dart:typed_data';

import 'package:_firebase_transport_dart/_firebase_transport_dart.dart';
import 'package:cloud_functions_dart/src/exception.dart';
import 'package:cloud_functions_dart/src/request.dart';
import 'package:cloud_functions_dart/src/response.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:http/http.dart' as http;

/// What the calls of one `FirebaseFunctions` share: the HTTP client, the token source, the calls
/// in flight and the closed state.
///
/// `FirebaseFunctions` owns it and hands it to the callables it makes, so none of this plumbing
/// is a member of a public class.
final class CallEngine {
  /// An engine for [app]; [tokenSource] gets the tokens, [messagingToken] the FCM registration
  /// token (see `FirebaseFunctions`), [elapsed] is the monotonic clock of the calls and of the
  /// token source.
  CallEngine({
    required this.app,
    required TokenSource tokenSource,
    required http.Client? httpClient,
    required Duration Function() elapsed,
    Future<String?> Function()? messagingToken,
  }) : _ownsClient = httpClient == null,
       httpClient = httpClient ?? http.Client(),
       _elapsed = elapsed,
       _tokenSource = tokenSource,
       _messagingToken = messagingToken {
    _appDeleted = app.onDeleteApp.listen((String _) => unawaited(close()));
  }

  /// The app whose tokens the calls use.
  final FirebaseApp app;

  /// The client the requests are sent with.
  final http.Client httpClient;

  final bool _ownsClient;
  final Duration Function() _elapsed;
  final TokenSource _tokenSource;
  final Future<String?> Function()? _messagingToken;
  final Set<InFlightCall> _inFlight = <InFlightCall>{};
  late final StreamSubscription<String> _appDeleted;
  Future<void>? _closing;

  /// Whether [close] was called (or the app was deleted).
  bool get isClosed => _closing != null;

  /// Throws a [StateError] with [closedMessage] after [close].
  void throwIfClosed() {
    if (isClosed) {
      throw StateError(closedMessage);
    }
  }

  /// Aborts every call and stream in flight, waits until each has settled, then closes the client
  /// when the engine created it. Idempotent: every call returns the same future.
  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    // Not awaited: the cancel future of a subscription made in another zone may never complete
    // under a fake clock.
    unawaited(_appDeleted.cancel());
    final List<Future<void>> settlements = <Future<void>>[
      for (final InFlightCall call in _inFlight.toList())
        (call..abort(AbortReason.closed)).settled,
    ];
    await Future.wait<void>(settlements);
    if (_ownsClient) {
      httpClient.close();
    }
  }

  /// Whether [call] must not be sent: it was aborted, or [app] was deleted. Called in the same
  /// synchronous step as the send.
  ///
  /// The deletion reaches [close] one microtask after `FirebaseApp.delete`, so an app deleted in
  /// the last microtask before the send is not yet seen as a close; [call] is then aborted with
  /// [AbortReason.closed] here, and ends `cancelled` "This FirebaseFunctions was closed.".
  bool abortedBeforeSend(InFlightCall call) {
    if (!call.isAborted && _isAppDeleted) {
      call.abort(AbortReason.closed);
    }
    return call.isAborted;
  }

  bool get _isAppDeleted {
    try {
      // Reading the name of a deleted app throws.
      app.name;
    } on StateError {
      return true;
    }
    return false;
  }

  /// Registers a call or a stream that is about to start and watches [abortTrigger], given only
  /// by `HttpsCallable.callAbortable`, for it.
  ///
  /// The caller must call [InFlightCall.settle] exactly when the call ended, whatever its outcome:
  /// [close] waits for it.
  ///
  /// Throws a [StateError] after [close].
  InFlightCall startCall([Future<void>? abortTrigger]) {
    throwIfClosed();
    final InFlightCall call = InFlightCall(
      elapsed: _elapsed,
      onSettled: _inFlight.remove,
    );
    _inFlight.add(call);
    return call..watch(abortTrigger);
  }

  /// The tokens of the one request [call] makes to [url], fetched within what is left of
  /// [timeout], and the FCM registration token of the messaging token source when there is one.
  ///
  /// The messaging token is asked for together with the others and is best effort: a source that
  /// throws, gives null, an empty value or one that is not token text, or has not answered within
  /// [TokenSource.providerWait] (or the time left), gives no token and fails nothing. Its value
  /// and its error are never logged.
  ///
  /// [originChosenByApplication] is true only for a callable made by `httpsCallableFromUrl`. When
  /// the future completes with tokens, [call] was not aborted meanwhile and the request may be
  /// sent at once.
  ///
  /// Throws, through the future:
  /// - a [TransportException] with [TransportFailure.cancelled] when [call] was aborted before or
  ///   during the wait; [InFlightCall.reason] says why. The token result is then ignored and
  ///   nothing may be sent;
  /// - a [TimeoutException] when the time of the call ran out before or during the wait; the
  ///   reason [AbortReason.deadline] is recorded;
  /// - a [TokenFetchException] and a [StateError] (a deleted app) as [TokenSource.tokensFor]
  ///   throws them.
  Future<CallTokens> tokensFor(
    InFlightCall call,
    Uri url, {
    required Duration timeout,
    required bool limitedUseAppCheck,
    required bool originChosenByApplication,
  }) async {
    const TransportException cancelled = TransportException(
      TransportFailure.cancelled,
    );
    if (call.isAborted) {
      throw cancelled;
    }
    final Duration timeLeft = call.timeLeft(timeout);
    if (timeLeft <= Duration.zero) {
      call.abort(AbortReason.deadline);
      throw TimeoutException('The call ran out of time.', timeout);
    }
    final Future<String?>? messaging = _askMessagingToken();
    final Completer<RequestTokens> result = Completer<RequestTokens>();
    unawaited(
      _tokenSource
          .tokensFor(
            url,
            limitedUseAppCheck: limitedUseAppCheck,
            originChosenByApplication: originChosenByApplication,
            timeLeft: timeLeft,
          )
          .then<void>(
            (RequestTokens tokens) {
              if (!result.isCompleted) {
                result.complete(tokens);
              }
            },
            onError: (Object error, StackTrace stackTrace) {
              // After an abort the late failure of a provider is dropped here.
              if (!result.isCompleted) {
                result.completeError(error, stackTrace);
              }
            },
          ),
    );
    unawaited(
      call.aborted.then<void>((_) {
        if (!result.isCompleted) {
          result.completeError(cancelled);
        }
      }),
    );
    final RequestTokens tokens;
    try {
      tokens = await result.future;
    } on TimeoutException {
      call.abort(AbortReason.deadline);
      rethrow;
    }
    // An abort that came after the tokens arrived and before this point found the result
    // already completed. The caller repeats this check in the step that sends.
    if (call.isAborted) {
      throw cancelled;
    }
    if (messaging == null) {
      return CallTokens(tokens, null);
    }
    final String? instanceIdToken = await _messagingTokenWithin(
      messaging,
      call,
      timeout,
    );
    if (call.isAborted) {
      throw cancelled;
    }
    return CallTokens(tokens, instanceIdToken);
  }

  /// The answer of the messaging token source, null for no token; null without a source. Never
  /// completes with an error.
  Future<String?>? _askMessagingToken() {
    final Future<String?> Function()? source = _messagingToken;
    if (source == null) {
      return null;
    }
    Future<String?> ask() async {
      try {
        final String? token = await source();
        return token != null && isTokenText(token) ? token : null;
      } on Object {
        // Best effort, as upstream: a source that fails leaves the header off.
        return null;
      }
    }

    return ask();
  }

  /// [pending], or null when it has not answered within [TokenSource.providerWait], within what
  /// is left of [timeout], or before [call] was aborted.
  Future<String?> _messagingTokenWithin(
    Future<String?> pending,
    InFlightCall call,
    Duration timeout,
  ) {
    final Completer<String?> result = Completer<String?>();
    void finish(String? token) {
      if (!result.isCompleted) {
        result.complete(token);
      }
    }

    final Duration left = call.timeLeft(timeout);
    final Timer timer = Timer(
      left < TokenSource.providerWait ? left : TokenSource.providerWait,
      () => finish(null),
    );
    unawaited(pending.then<void>(finish));
    unawaited(call.aborted.then<void>((_) => finish(null)));
    return result.future.whenComplete(timer.cancel);
  }

  /// Records that the transport itself answered HTTP 401, without a callable error body, to the
  /// request that carried [tokens].
  ///
  /// When that request carried an Auth token, the next call forces a refresh of it, at most once
  /// per [TokenSource.authForcedRefreshMinInterval]. Never call it for an `UNAUTHENTICATED`
  /// envelope or stream event: that is the answer of the callable layer or of the function. The
  /// App Check token is never invalidated, and the failed call is not sent again.
  void bareUnauthorized(CallTokens tokens) {
    if (tokens.tokens.hasAuthToken) {
      _tokenSource.invalidate(TokenKind.auth);
    }
  }
}

/// What one request carries besides its body: the Auth and App Check [tokens] and the FCM
/// registration token [instanceIdToken], null when there is none.
final class CallTokens {
  /// The tokens of one request.
  const CallTokens(this.tokens, this.instanceIdToken);

  /// The Auth and App Check tokens; they work once.
  final RequestTokens tokens;

  /// The value of the `Firebase-Instance-ID-Token` header; null sends no header.
  final String? instanceIdToken;
}

/// One encoded call of a callable: what a unary call and a stream share.
final class CallRequest {
  /// The call of [url] through [engine] with the encoded [body].
  const CallRequest({
    required this.engine,
    required this.url,
    required this.body,
    required this.timeout,
    required this.limitedUseAppCheckTokens,
    required this.originChosenByApplication,
  });

  /// The engine the call belongs to.
  final CallEngine engine;

  /// The URL called.
  final Uri url;

  /// The UTF-8 bytes of `{"data": ...}`.
  final Uint8List body;

  /// The effective timeout.
  final Duration timeout;

  /// Whether a limited-use App Check token is asked for.
  final bool limitedUseAppCheckTokens;

  /// True only for `httpsCallableFromUrl`.
  final bool originChosenByApplication;

  /// "The call did not finish within `<t>`.": the unary deadline and the token wait.
  String get callDeadlineMessage =>
      'The call did not finish within ${describeDuration(timeout)}.';

  /// The tokens of the one request of [call], fetched within its time left.
  ///
  /// Throws what [CallEngine.tokensFor] throws: a cancelled [TransportException] when [call] was
  /// aborted (nothing may be sent then), a [TimeoutException], a [TokenFetchException] or a
  /// [StateError].
  Future<CallTokens> tokensFor(InFlightCall call) {
    return engine.tokensFor(
      call,
      url,
      timeout: timeout,
      limitedUseAppCheck: limitedUseAppCheckTokens,
      originChosenByApplication: originChosenByApplication,
    );
  }

  /// What is left of [timeout] for [call]; throws [TimeoutException] when nothing is left.
  Duration timeLeft(InFlightCall call) {
    final Duration left = call.timeLeft(timeout);
    if (left <= Duration.zero) {
      throw TimeoutException('The call ran out of time.', timeout);
    }
    return left;
  }

  /// After a bare transport 401 the next call forces an Auth refresh when this request carried an
  /// Auth token. Never for a callable envelope or an error frame.
  void afterResponse(int statusCode, DecodedBody body, CallTokens tokens) {
    if (isBareUnauthorized(statusCode, body)) {
      engine.bareUnauthorized(tokens);
    }
  }

  /// The `HttpsCallable.call` flow: tokens, one capped send, the unary response rules; the
  /// decoded value of the response. Settles [call] whatever the outcome.
  Future<Object?> send(InFlightCall call) async {
    try {
      final CallTokens tokens = await tokensFor(call);
      // In the same synchronous step as the send (sendCapped calls the client before its first
      // await), so a cancel, a close or an app deletion that landed as the tokens arrived sends
      // nothing.
      if (engine.abortedBeforeSend(call)) {
        throw call.reason == AbortReason.deadline
            ? TimeoutException('The call ran out of time.', timeout)
            : const TransportException(TransportFailure.cancelled);
      }
      final CappedResponse response = await sendCapped(
        engine.httpClient,
        (Future<void> abort) => buildCallableRequest(
          url: url,
          body: body,
          tokens: tokens.tokens,
          instanceIdToken: tokens.instanceIdToken,
          abort: abort,
        ),
        successCap: successCap,
        errorCap: errorCap,
        deadline: timeLeft(call),
        cancel: call.aborted,
      );
      final DecodedBody decoded = DecodedBody.of(
        response.body,
        truncated: response.truncated,
      );
      afterResponse(response.statusCode, decoded, tokens);
      return valueOfResponse(response.statusCode, decoded);
    } on Object catch (error, stackTrace) {
      if (error is TimeoutException) {
        call.abort(AbortReason.deadline);
      }
      final FirebaseFunctionsException? mapped = exceptionOfFailure(
        error,
        closed: call.reason == AbortReason.closed,
        instanceClosed: engine.isClosed,
        deadlineMessage: callDeadlineMessage,
      );
      if (mapped == null) {
        rethrow;
      }
      Error.throwWithStackTrace(mapped, stackTrace);
    } finally {
      call.settle();
    }
  }
}

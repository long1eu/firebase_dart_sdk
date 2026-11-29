/// A fake [OperationTransport]: it records every attempt and answers from a script.
///
/// Give [FakeTransport.create] to `DataConnect`'s `transportFactory`:
///
/// ```dart
/// final FakeTransport transport = FakeTransport()
///   ..respond(<String, Object?>{'items': <Object?>[]})
///   ..fail(RpcStatus.unauthenticated);
/// final DataConnect dc = DataConnect.test(..., transportFactory: transport.create);
/// ```
///
/// Each `execute` takes the next scripted entry; with none left it answers [FakeTransport.fallback].
/// Every attempt applies its tokens (as the real transports do, once) and records the headers. An
/// attempt that has not answered within its `timeout` ends [RpcStatus.deadlineExceeded], as the
/// real transports' deadline does. After [FakeTransport.close] an attempt is recorded, spends no
/// token and ends [RpcStatus.cancelled].
library;

import 'dart:async';

import 'package:_firebase_transport_dart/_firebase_transport_dart.dart';
import 'package:firebase_data_connect_dart/src/errors.dart';
import 'package:firebase_data_connect_dart/src/transport/transport.dart';

/// The origin a [FakeTransport] gives as its token URL before [FakeTransport.create] ran.
final Uri fakeTransportOrigin = Uri.parse(
  'https://firebasedataconnect.googleapis.com:443',
);

/// One attempt the code under test sent through a [FakeTransport].
final class FakeCall {
  FakeCall._({
    required this.kind,
    required this.operationName,
    required this.variables,
    required this.tokens,
    required this.timeLeft,
    required this.tokenHeaders,
  });

  /// Query or mutation.
  final OperationKind kind;

  /// The operation name.
  final String operationName;

  /// The variables as passed to `execute` (already encoded); null when none.
  final Map<String, Object?>? variables;

  /// The tokens of the attempt; already spent when the transport applied them.
  final RequestTokens tokens;

  /// The `timeout` the attempt was given: what was left of its budget.
  final Duration timeLeft;

  /// The token headers of the attempt, keys lowercased; empty when tokens were not applied.
  final Map<String, String> tokenHeaders;

  /// The value of `x-firebase-auth-token`; null when absent.
  String? get authToken => tokenHeaders['x-firebase-auth-token'];

  /// The value of `x-firebase-appcheck`; null when absent.
  String? get appCheckToken => tokenHeaders['x-firebase-appcheck'];

  @override
  String toString() =>
      'FakeCall(${kind.name} $operationName, variables: $variables, '
      'timeLeft: $timeLeft, auth: ${authToken != null}, '
      'appCheck: ${appCheckToken != null})';
}

/// An [OperationTransport] whose answers a test scripts, recording each attempt in [calls].
final class FakeTransport implements OperationTransport {
  /// A transport; with [applyTokens] false it records the tokens without spending them.
  FakeTransport({this.applyTokens = true});

  /// Whether each attempt spends its tokens through `takeHeaders` (as the real transports do).
  final bool applyTokens;

  /// What an attempt answers when the script is empty: a response with empty data.
  WireResult fallback = const WireResponse(
    data: <String, Object?>{},
    errors: <GraphqlError>[],
  );

  /// Every attempt, in order.
  final List<FakeCall> calls = <FakeCall>[];

  /// Every config [create] was called with, in order.
  final List<TransportConfig> configs = <TransportConfig>[];

  /// The completers of the attempts answered by [hold], in order.
  final List<Completer<WireResult>> held = <Completer<WireResult>>[];

  /// How many times [close] was called.
  int closeCount = 0;

  final List<Future<WireResult> Function()> _script =
      <Future<WireResult> Function()>[];

  /// Whether [close] was called.
  bool get isClosed => closeCount > 0;

  /// The scripted entries not yet used.
  int get pending => _script.length;

  /// A `transportFactory`: records [config] and returns this transport.
  OperationTransport create(TransportConfig config) {
    configs.add(config);
    return this;
  }

  /// Scripts a response with [data] and [errors].
  void respond(
    Map<String, Object?>? data, {
    List<GraphqlError> errors = const <GraphqlError>[],
  }) => answer(WireResponse(data: data, errors: errors));

  /// Scripts a failure with [status].
  void fail(
    RpcStatus status, {
    bool invalidResponse = false,
    String? serverMessage,
  }) => answer(
    WireFailure(
      status,
      invalidResponse: invalidResponse,
      serverMessage: serverMessage,
    ),
  );

  /// Scripts [result].
  void answer(WireResult result) =>
      _script.add(() => Future<WireResult>.value(result));

  /// Scripts an attempt that throws [error] (a defect, such as a `StateError`).
  void throwError(Object error) =>
      _script.add(() => Future<WireResult>.error(error));

  /// Scripts an attempt that waits until the test completes its entry of [held]; [close] ends
  /// it with [RpcStatus.cancelled], and its `timeout` with [RpcStatus.deadlineExceeded].
  void hold() => _script.add(() {
    final Completer<WireResult> completer = Completer<WireResult>();
    held.add(completer);
    return completer.future;
  });

  /// Scripts an attempt that answers [result] after [delay] (fake time inside `fakeAsync`).
  void answerAfter(Duration delay, WireResult result) =>
      _script.add(() => Future<WireResult>.delayed(delay, () => result));

  @override
  Uri tokenUrl(OperationKind kind) =>
      configs.isEmpty ? fakeTransportOrigin : configs.last.origin;

  @override
  Future<WireResult> execute(
    OperationKind kind,
    String operationName,
    Map<String, Object?>? variables,
    RequestTokens tokens, {
    required Duration timeout,
  }) {
    final Map<String, String> headers = applyTokens && !isClosed
        ? <String, String>{
            for (final MapEntry<String, String> entry
                in tokens
                    .takeHeaders(
                      tokenUrl(kind),
                      auth: AuthHeaderStyle.firebaseAuthToken,
                    )
                    .entries)
              entry.key.toLowerCase(): entry.value,
          }
        : const <String, String>{};
    calls.add(
      FakeCall._(
        kind: kind,
        operationName: operationName,
        variables: variables,
        tokens: tokens,
        timeLeft: timeout,
        tokenHeaders: headers,
      ),
    );
    if (isClosed) {
      return Future<WireResult>.value(const WireFailure(RpcStatus.cancelled));
    }
    if (_script.isEmpty) {
      return Future<WireResult>.value(fallback);
    }
    return _script
        .removeAt(0)()
        .timeout(
          timeout,
          onTimeout: () => const WireFailure(RpcStatus.deadlineExceeded),
        );
  }

  @override
  Future<void> close() async {
    closeCount++;
    for (final Completer<WireResult> completer in held) {
      if (!completer.isCompleted) {
        completer.complete(const WireFailure(RpcStatus.cancelled));
      }
    }
  }
}

import 'package:_firebase_transport_dart/_firebase_transport_dart.dart';
import 'package:test/test.dart';

/// A switch with no default: it compiles only while [TransportError] is sealed and these are all
/// its cases.
String _describe(TransportError error) {
  return switch (error) {
    TransportException(:final TransportFailure failure) =>
      'transport:${failure.name}',
    CapExceededException(:final int cap) => 'cap:$cap',
    TokenFetchException(:final TokenFailure failure) => 'token:${failure.name}',
    SseException() => 'sse',
  };
}

void main() {
  test('every failure of the package is a TransportError', () {
    final List<TransportError> errors = <TransportError>[
      const TransportException(TransportFailure.network),
      const CapExceededException(10),
      const TokenFetchException(TokenFailure.authTimedOut),
      const SseMalformed(),
      const SseEventTooLarge(),
      const SseStreamTooLarge(),
    ];

    expect(errors.map(_describe), <String>[
      'transport:network',
      'cap:10',
      'token:authTimedOut',
      'sse',
      'sse',
      'sse',
    ]);
    for (final TransportError error in errors) {
      expect(error, isA<Exception>());
    }
  });

  test('SseException is a closed family of three', () {
    String describe(SseException error) => switch (error) {
      SseMalformed(:final bool truncated) => 'malformed:$truncated',
      SseEventTooLarge() => 'event',
      SseStreamTooLarge() => 'stream',
    };

    expect(
      <SseException>[
        const SseMalformed(truncated: true),
        const SseEventTooLarge(),
        const SseStreamTooLarge(),
      ].map(describe),
      <String>['malformed:true', 'event', 'stream'],
    );
  });

  test('the SSE errors have value equality', () {
    expect(const SseMalformed(), const SseMalformed());
    expect(const SseMalformed(), isNot(const SseMalformed(truncated: true)));
    expect(const SseEventTooLarge(), const SseEventTooLarge());
    expect(const SseEventTooLarge(), isNot(const SseStreamTooLarge()));
  });

  test('rpcStatusOfFailure maps the whole family', () {
    expect(rpcStatusOfFailure(const SseEventTooLarge()), RpcStatus.internal);
    expect(
      rpcStatusOfFailure(const CapExceededException(1)),
      RpcStatus.internal,
    );
    expect(
      rpcStatusOfFailure(
        const TokenFetchException(TokenFailure.authProviderFailed),
      ),
      RpcStatus.unauthenticated,
    );
  });
}

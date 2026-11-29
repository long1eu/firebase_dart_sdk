@TestOn('vm')
library;

import 'dart:async';

import 'package:_firebase_transport_dart/_firebase_transport_dart.dart';
import 'package:_firebase_transport_dart/testing.dart';
import 'package:_firebase_transport_grpc_dart/_firebase_transport_grpc_dart.dart';
import 'package:grpc/grpc.dart';
import 'package:protobuf/well_known_types/google/protobuf/wrappers.pb.dart';
import 'package:test/test.dart';

import 'support/raw_h2_server.dart';

/// The limit of every caller here: small, so a message over it fits in one DATA frame.
const int limit = 1000;

/// A call deadline far beyond any wait of these tests: a refusal must not wait for it.
const Duration callTimeout = Duration(seconds: 30);

/// How long a test waits for the stream to end before it calls the refusal late.
const Duration promptly = Duration(seconds: 10);

void main() {
  late RawH2Server server;
  late GrpcCaller caller;

  /// The length of every message the method's `decode` was handed, in order.
  late List<int> decoded;

  Future<void> start(void Function(RawStream stream) respond) async {
    server = await RawH2Server.start(respond);
    caller = GrpcCaller(
      GrpcTarget(host: '127.0.0.1', port: server.port, secure: false),
      options: GrpcChannelOptions(maxInboundMessageBytes: limit),
    );
  }

  setUp(() {
    decoded = <int>[];
  });

  tearDown(() async {
    await caller.shutdown();
    await server.close();
  });

  Stream<BytesValue> call() {
    final RpcMethod<BytesValue, BytesValue> method =
        RpcMethod<BytesValue, BytesValue>(
          '/test.Limit/Read',
          BytesValue.new,
          decode: (List<int> bytes) {
            decoded.add(bytes.length);
            return BytesValue();
          },
        );
    return caller.startCall(
      method,
      Stream<BytesValue>.value(BytesValue()),
      tokens: fakeRequestTokens(origin: caller.target.origin),
      auth: AuthHeaderStyle.firebaseAuthToken,
      timeout: callTimeout,
    );
  }

  Matcher refusal({required int announced}) => isA<InboundLimitExceeded>()
      .having((InboundLimitExceeded e) => e.limit, 'limit', limit)
      .having((InboundLimitExceeded e) => e.announced, 'announced', announced);

  test('a message of exactly the limit is delivered', () async {
    await start((RawStream stream) {
      stream
        ..sendHeaders()
        ..sendData(grpcMessage(List<int>.filled(limit, 7)))
        ..sendTrailers();
    });

    final List<BytesValue> responses = await call().toList().timeout(promptly);

    expect(responses, hasLength(1));
    expect(decoded, <int>[limit]);
  });

  test('a message of the limit + 1 ends the stream with InboundLimitExceeded, '
      'not a GrpcError, before its bytes arrive', () async {
    // Only the prefix is sent, and the stream stays open: a client that waited for the message
    // would wait until the deadline.
    await start((RawStream stream) {
      stream
        ..sendHeaders()
        ..sendData(grpcPrefix(limit + 1));
    });

    final List<Object> errors = <Object>[];
    await call().handleError(errors.add).toList().timeout(promptly);

    expect(errors, hasLength(1));
    expect(errors.single, refusal(announced: limit + 1));
    expect(errors.single, isNot(isA<GrpcError>()));
    expect(decoded, isEmpty);
  });

  test('a message within the limit is delivered before a later one over it is '
      'refused', () async {
    await start((RawStream stream) {
      stream
        ..sendHeaders()
        ..sendData(grpcMessage(List<int>.filled(10, 1)))
        ..sendData(grpcPrefix(limit + 1));
    });

    final List<Object> events = <Object>[];
    await call().handleError(events.add).forEach(events.add).timeout(promptly);

    expect(events, hasLength(2));
    expect(events.first, isA<BytesValue>());
    expect(events.last, refusal(announced: limit + 1));
    expect(decoded, <int>[10]);
  });

  test('the refusal reports the length the prefix announced', () async {
    const int announced = 0x7fffffff;
    await start((RawStream stream) {
      stream
        ..sendHeaders()
        ..sendData(grpcPrefix(announced));
    });

    await expectLater(
      call().timeout(promptly),
      emitsInOrder(<Object>[
        emitsError(refusal(announced: announced)),
        emitsDone,
      ]),
    );
  });

  group('a prefix split across DATA frames', () {
    test('is read whole: a message of the limit is delivered', () async {
      final List<int> message = grpcMessage(List<int>.filled(limit, 3));
      await start((RawStream stream) {
        stream
          ..sendHeaders()
          // Flag byte | first length byte | three length bytes and the body, split again.
          ..sendData(message.sublist(0, 1))
          ..sendData(message.sublist(1, 2))
          ..sendData(message.sublist(2, 4))
          ..sendData(message.sublist(4, 100))
          ..sendData(message.sublist(100))
          ..sendTrailers();
      });

      final List<BytesValue> responses = await call().toList().timeout(
        promptly,
      );

      expect(responses, hasLength(1));
      expect(decoded, <int>[limit]);
    });

    test('is read whole: the limit + 1 is refused', () async {
      final List<int> prefix = grpcPrefix(limit + 1);
      await start((RawStream stream) {
        stream
          ..sendHeaders()
          ..sendData(prefix.sublist(0, 2))
          ..sendData(prefix.sublist(2, 3))
          ..sendData(prefix.sublist(3));
      });

      await expectLater(
        call().timeout(promptly),
        emitsInOrder(<Object>[
          emitsError(refusal(announced: limit + 1)),
          emitsDone,
        ]),
      );
      expect(decoded, isEmpty);
    });

    test('a prefix that starts in the frame of the previous message', () async {
      final List<int> first = grpcMessage(List<int>.filled(20, 1));
      final List<int> second = grpcMessage(List<int>.filled(limit, 2));
      final List<int> both = <int>[...first, ...second];
      await start((RawStream stream) {
        stream
          ..sendHeaders()
          // The first message and two bytes of the second prefix, then the rest.
          ..sendData(both.sublist(0, first.length + 2))
          ..sendData(both.sublist(first.length + 2))
          ..sendTrailers();
      });

      final List<BytesValue> responses = await call().toList().timeout(
        promptly,
      );

      expect(responses, hasLength(2));
      expect(decoded, <int>[20, limit]);
    });
  });

  group('padding', () {
    test(
      'is not counted: padded frames carry two messages of the limit',
      () async {
        final List<int> first = grpcMessage(List<int>.filled(limit, 4));
        final List<int> second = grpcMessage(List<int>.filled(limit, 5));
        await start((RawStream stream) {
          stream
            ..sendHeaders()
            // Padding after part of the first prefix: counted, it would become length bytes.
            ..sendData(first.sublist(0, 2), padding: 10)
            ..sendData(first.sublist(2), padding: 200)
            ..sendData(second, padding: 1)
            ..sendTrailers();
        });

        final List<BytesValue> responses = await call().toList().timeout(
          promptly,
        );

        expect(responses, hasLength(2));
        expect(decoded, <int>[limit, limit]);
      },
    );

    test(
      'is not counted: a padded prefix of the limit + 1 is refused',
      () async {
        final List<int> prefix = grpcPrefix(limit + 1);
        await start((RawStream stream) {
          stream
            ..sendHeaders()
            ..sendData(prefix.sublist(0, 3), padding: 5)
            ..sendData(prefix.sublist(3), padding: 5);
        });

        await expectLater(
          call().timeout(promptly),
          emitsInOrder(<Object>[
            emitsError(refusal(announced: limit + 1)),
            emitsDone,
          ]),
        );
        expect(decoded, isEmpty);
      },
    );
  });

  test('InboundLimitExceeded names the two numbers only', () {
    expect(
      const InboundLimitExceeded(limit: 10, announced: 11).toString(),
      'InboundLimitExceeded: a message of 11 bytes exceeds the limit of 10 bytes',
    );
  });
}

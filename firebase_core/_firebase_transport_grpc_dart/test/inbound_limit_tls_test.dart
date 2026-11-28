// The inbound limit over TLS. inbound_limit_test.dart covers the framing cases over plaintext; the
// limit wraps the HTTP/2 stream the same way on both links, and this test checks that a message
// over it is refused on a TLS connection too.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:_firebase_transport_dart/_firebase_transport_dart.dart';
import 'package:_firebase_transport_grpc_dart/_firebase_transport_grpc_dart.dart';
import 'package:_firebase_transport_grpc_dart/src/keep_alive_transport.dart';
import 'package:grpc/grpc.dart';
import 'package:protobuf/well_known_types/google/protobuf/wrappers.pb.dart';
import 'package:test/test.dart';

import 'support/self_signed_certificate.dart';

/// The limit of the caller: small, so the test messages stay small.
const int limit = 1000;

/// Answers each request with a message of the length the request asks for.
final class _SizedService extends Service {
  _SizedService() {
    $addMethod(
      ServiceMethod<Int32Value, BytesValue>(
        'Read',
        (ServiceCall call, Stream<Int32Value> requests) => requests.map(
          (Int32Value request) =>
              BytesValue(value: List<int>.filled(request.value, 7)),
        ),
        true,
        true,
        Int32Value.fromBuffer,
        (BytesValue value) => value.writeToBuffer(),
      ),
    );
  }

  @override
  String get $name => 'test.Limit';
}

const RpcMethod<Int32Value, BytesValue> _read =
    RpcMethod<Int32Value, BytesValue>('/test.Limit/Read', BytesValue.new);

/// Why the test cannot run here (openssl is missing), or null.
final String? _unavailable = SelfSignedCertificate.unavailableReason;

/// Whether the test runs on CI (GitHub Actions sets `CI`). There a missing openssl fails the test
/// instead of skipping it, so the TLS case cannot pass unnoticed.
final bool _onCi = Platform.environment['CI'] != null;

void main() {
  late SelfSignedCertificate certificate;
  late Server server;
  late GrpcCaller caller;

  setUpAll(() async {
    if (_unavailable != null) {
      return;
    }
    certificate = SelfSignedCertificate.create(
      'localhost',
      ips: <String>['127.0.0.1'],
    );
    server = Server.create(services: <Service>[_SizedService()]);
    await server.serve(
      address: InternetAddress.loopbackIPv4,
      port: 0,
      security: ServerTlsCredentials(
        certificate: certificate.certificate,
        privateKey: certificate.privateKey,
      ),
    );
  });

  tearDownAll(() async {
    if (_unavailable != null) {
      return;
    }
    await server.shutdown();
    certificate.delete();
  });

  setUp(() {
    if (_unavailable != null) {
      return;
    }
    final GrpcTarget target = GrpcTarget(
      host: '127.0.0.1',
      port: server.port!,
      secure: true,
    );
    caller = GrpcCaller(
      target,
      maxInboundMessageBytes: limit,
      channel: ClientTransportConnectorChannel(
        KeepAliveTransportConnector(
          host: '127.0.0.1',
          port: server.port!,
          credentials: ChannelCredentials.secure(
            certificates: certificate.certificate,
            authority: 'localhost',
          ),
          pingInterval: const Duration(seconds: 30),
          pingTimeout: const Duration(seconds: 20),
          maxInboundMessageBytes: limit,
          connectTimeout: const Duration(seconds: 10),
        ),
        options: const ChannelOptions(
          credentials: ChannelCredentials.insecure(),
        ),
      ),
    );
  });

  tearDown(() async {
    if (_unavailable != null) {
      return;
    }
    await caller.shutdown();
  });

  Future<List<Object>> read(int length) {
    final List<Object> events = <Object>[];
    return caller
        .startCall(
          _read,
          Stream<Int32Value>.value(Int32Value(value: length)),
          tokens: RequestTokens.forTesting(origin: caller.target.origin),
          auth: AuthHeaderStyle.firebaseAuthToken,
          timeout: const Duration(seconds: 30),
        )
        .handleError(events.add)
        .forEach(events.add)
        .then((_) => events)
        .timeout(const Duration(seconds: 10));
  }

  test(
    'over TLS, a message within the limit is delivered and one over it ends the stream with '
    'InboundLimitExceeded',
    () async {
      final String? unavailable = _unavailable;
      if (unavailable != null) {
        fail('On CI this test must run: $unavailable');
      }
      // A BytesValue of n bytes is n + 3 bytes on the wire (tag and a two-byte length).
      final List<Object> within = await read(limit - 3);
      expect(within, hasLength(1));
      expect(within.single, isA<BytesValue>());

      final List<Object> over = await read(limit);
      expect(over, hasLength(1));
      expect(
        over.single,
        isA<InboundLimitExceeded>()
            .having((InboundLimitExceeded e) => e.limit, 'limit', limit)
            .having(
              (InboundLimitExceeded e) => e.announced,
              'announced',
              limit + 3,
            ),
      );
    },
    skip: _onCi ? null : _unavailable,
  );
}

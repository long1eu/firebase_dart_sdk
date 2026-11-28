// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//      http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

// The :authority of an IPv6 host and the connect deadline of KeepAliveTransportConnector (Data
// Connect review G-N1 and G-N2, which named Firestore's copy too; Firestore untraced review 1).

@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/keep_alive_transport.dart';
import 'package:grpc/grpc.dart';
import 'package:http2/transport.dart'
    show
        ActiveStateHandler,
        ClientTransportConnection,
        ClientTransportStream,
        Header;
import 'package:test/test.dart';

import '../../../../util/child_probe.dart';
import '../../../../util/self_signed_certificate.dart';

KeepAliveTransportConnector _connector(
  String host,
  int port, {
  ChannelCredentials credentials = const ChannelCredentials.insecure(),
  Duration? connectTimeout,
  int? flowControlWindow,
}) {
  return KeepAliveTransportConnector(
    host: host,
    port: port,
    credentials: credentials,
    pingInterval: const Duration(seconds: 30),
    pingTimeout: const Duration(seconds: 20),
    connectTimeout: connectTimeout,
    flowControlWindow: flowControlWindow ?? 65535,
  );
}

/// A TCP server that accepts connections and never sends a byte: a peer that stalls the TLS
/// handshake.
class _StalledServer {
  _StalledServer._(this._server) {
    _server.listen((Socket socket) {
      final Completer<void> closed = Completer<void>();
      accepted.add(socket);
      closedByClient.add(closed);
      socket.listen((_) {}, onError: (Object _) {}, onDone: closed.complete);
    });
  }

  static Future<_StalledServer> start() async => _StalledServer._(
    await ServerSocket.bind(InternetAddress.loopbackIPv4, 0),
  );

  final ServerSocket _server;
  final List<Socket> accepted = <Socket>[];

  /// Completes when the client closes the connection of the same index.
  final List<Completer<void>> closedByClient = <Completer<void>>[];

  int get port => _server.port;

  Future<void> close() async {
    for (final Socket socket in accepted) {
      socket.destroy();
    }
    await _server.close();
  }
}

void main() {
  group('authority', () {
    test('an IPv6 literal is put in brackets', () {
      expect(_connector('::1', 8080).authority, '[::1]:8080');
      expect(_connector('2001:db8::7', 9399).authority, '[2001:db8::7]:9399');
    });

    test('port 443 is left out, also for an IPv6 literal', () {
      expect(_connector('::1', 443).authority, '[::1]');
      expect(
        _connector('firestore.googleapis.com', 443).authority,
        'firestore.googleapis.com',
      );
    });

    test('a host name, an IPv4 address and a bracketed host are kept', () {
      expect(_connector('localhost', 8080).authority, 'localhost:8080');
      expect(_connector('127.0.0.1', 8080).authority, '127.0.0.1:8080');
      expect(_connector('[::1]', 8080).authority, '[::1]:8080');
    });

    test('the zone id of an IPv6 literal is left out', () {
      expect(_connector('fe80::1%en0', 8080).authority, '[fe80::1]:8080');
      expect(_connector('fe80::1%25en0', 443).authority, '[fe80::1]');
      expect(_connector('[fe80::1%en0]', 8080).authority, '[fe80::1]:8080');
    });

    test('the authority of the credentials wins', () {
      expect(
        _connector(
          '::1',
          8080,
          credentials: const ChannelCredentials.insecure(
            authority: 'example.test',
          ),
        ).authority,
        'example.test',
      );
    });
  });

  group('done', () {
    late Server server;

    setUp(() async {
      server = Server.create(services: <Service>[]);
      await server.serve(address: InternetAddress.loopbackIPv4, port: 0);
    });
    tearDown(() => server.shutdown());

    test(
      'the late close of a replaced connection does not complete done',
      () async {
        final KeepAliveTransportConnector connector =
            KeepAliveTransportConnector(
              host: '127.0.0.1',
              port: server.port!,
              credentials: const ChannelCredentials.insecure(),
              pingInterval: const Duration(seconds: 30),
              pingTimeout: const Duration(seconds: 20),
              connectTimeout: const Duration(seconds: 5),
              uselessConnectionWindow: Duration.zero,
            );
        final ClientTransportConnection first = await connector.connect();
        bool firstDone = false;
        unawaited(connector.done.then((_) => firstDone = true));

        // gRPC replaced the first connection; it closes only afterwards.
        await connector.connect();
        bool secondDone = false;
        unawaited(connector.done.then((_) => secondDone = true));
        await first.terminate();
        await Future<void>.delayed(const Duration(milliseconds: 500));
        expect(
          firstDone,
          isFalse,
          reason: 'gRPC would abandon the newer connection',
        );
        expect(secondDone, isFalse);

        connector.shutdown();
        final Stopwatch stopwatch = Stopwatch()..start();
        while (!secondDone && stopwatch.elapsed < const Duration(seconds: 5)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(secondDone, isTrue);
      },
    );
  });

  group('finish', () {
    test(
      'destroys the socket when the connection does not finish in time',
      () async {
        bool destroyed = false;
        final KeepAliveTransportConnection connection =
            KeepAliveTransportConnection(
              _UnfinishedTransport(),
              pingInterval: const Duration(seconds: 30),
              pingTimeout: const Duration(seconds: 20),
              destroySocket: () => destroyed = true,
            );

        final Stopwatch stopwatch = Stopwatch()..start();
        await connection.finish().timeout(
          gracefulFinishTimeout + const Duration(seconds: 2),
        );
        expect(destroyed, isTrue);
        expect(
          stopwatch.elapsed,
          greaterThanOrEqualTo(
            gracefulFinishTimeout - const Duration(milliseconds: 5),
          ),
        );
        expect(connection.closedByClient, isTrue);
      },
      timeout: const Timeout(Duration(seconds: 30)),
    );
  });

  group('completeWithin', () {
    /// Runs [body] and collects the errors that nothing handled.
    Future<List<Object>> uncaughtErrorsOf(Future<void> Function() body) async {
      final List<Object> uncaught = <Object>[];
      final Completer<void> finished = Completer<void>();
      // The work must be created inside the zone: an error does not cross to a listener in
      // another error zone, it is reported as uncaught where the future was made.
      unawaited(
        runZonedGuarded(() async {
          await body();
          finished.complete();
        }, (Object error, StackTrace _) => uncaught.add(error)),
      );
      await finished.future.timeout(const Duration(seconds: 10));
      return uncaught;
    }

    test('passes on a result that comes in time, and does not abort', () async {
      int aborted = 0;
      final int value = await completeWithin(
        Future<int>.delayed(const Duration(milliseconds: 10), () => 7),
        const Duration(seconds: 5),
        abort: () => aborted++,
        discard: (int _) => fail('nothing to discard'),
      );
      expect(value, 7);
      expect(aborted, 0);
    });

    test('passes on a failure that comes in time', () async {
      await expectLater(
        completeWithin(
          Future<int>.error(const SocketException('handshake failed')),
          const Duration(seconds: 5),
          abort: () => fail('nothing to abort'),
          discard: (int _) => fail('nothing to discard'),
        ),
        throwsA(isA<SocketException>()),
      );
    });

    test(
      'aborts once and fails with a TimeoutException when the work is late',
      () async {
        int aborted = 0;
        final Completer<int> work = Completer<int>();
        await expectLater(
          completeWithin(
            work.future,
            const Duration(milliseconds: 50),
            abort: () => aborted++,
            discard: (int _) {},
          ),
          throwsA(isA<TimeoutException>()),
        );
        expect(aborted, 1);
      },
    );

    test('discards a result that comes after the timeout', () async {
      final List<int> discarded = <int>[];
      final List<Object> uncaught = await uncaughtErrorsOf(() async {
        final Completer<int> work = Completer<int>();
        await expectLater(
          completeWithin(
            work.future,
            const Duration(milliseconds: 50),
            abort: () {},
            discard: discarded.add,
          ),
          throwsA(isA<TimeoutException>()),
        );
        work.complete(42);
        await Future<void>.delayed(Duration.zero);
      });
      expect(discarded, <int>[42]);
      expect(uncaught, isEmpty);
    });

    test('drops a failure that comes after the timeout', () async {
      final List<Object> uncaught = await uncaughtErrorsOf(() async {
        final Completer<int> work = Completer<int>();
        await expectLater(
          completeWithin(
            work.future,
            const Duration(milliseconds: 50),
            abort: () {},
            discard: (int _) => fail('a failure is not a result'),
          ),
          throwsA(isA<TimeoutException>()),
        );
        work.completeError(const SocketException('a late failure'));
        await Future<void>.delayed(Duration.zero);
      });
      expect(uncaught, isEmpty);
    });
  });

  group('a stalled TLS handshake', () {
    late _StalledServer server;

    setUp(() async => server = await _StalledServer.start());
    tearDown(() => server.close());

    test(
      'fails the attempt after the connect timeout and closes its connection',
      () async {
        const Duration connectTimeout = Duration(milliseconds: 300);
        final KeepAliveTransportConnector connector = _connector(
          '127.0.0.1',
          server.port,
          credentials: const ChannelCredentials.secure(),
          connectTimeout: connectTimeout,
        );

        final Stopwatch stopwatch = Stopwatch()..start();
        await expectLater(
          connector.connect().timeout(const Duration(seconds: 10)),
          throwsA(
            isA<SocketException>().having(
              (SocketException e) => e.message,
              'message',
              allOf(
                contains('TLS handshake'),
                contains('127.0.0.1:${server.port}'),
              ),
            ),
          ),
        );
        expect(
          stopwatch.elapsed,
          // Timers may fire a few milliseconds early.
          greaterThanOrEqualTo(
            connectTimeout - const Duration(milliseconds: 5),
          ),
        );
        expect(server.accepted, hasLength(1));
        // Seen from the server: the client closed the connection of the abandoned handshake.
        // (Closing it leaves the handshake future pending, not failed; that holds nothing open.)
        await server.closedByClient.single.future.timeout(
          const Duration(seconds: 5),
        );
      },
    );

    test(
      'after the channel is terminated, the isolate exits',
      () async {
        final ChildProbeResult result = await runChildProbe(
          _exitProbe,
          <String>['${server.port}'],
          marker: 'probe-terminated',
        );

        expect(
          result.exitCode,
          0,
          reason: 'the probe did not exit (null) or failed:\n${result.output}',
        );
        expect(result.output, contains('probe-terminated'));
        // Well under the close bound: a stray close timer (5 s) would keep the isolate alive.
        expect(result.afterMarker, lessThan(const Duration(seconds: 3)));
        expect(server.accepted, isNotEmpty);
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );
  });

  test(
    'the TCP connection, the TLS handshake and the HTTP/2 settings share one deadline',
    () async {
      // The handshake starts after 2.5 s, and the HTTP/2 settings never come. With one
      // deadline of 4 s the attempt fails at about 4 s; with 4 s per step it would fail at
      // about 6.5 s at the earliest (load only makes it later). The bound of 5.5 s leaves
      // 1.5 s for a loaded machine.
      final SelfSignedCertificate certificate = SelfSignedCertificate.create(
        'localhost',
        ips: <String>['127.0.0.1'],
      );
      addTearDown(certificate.delete);
      final SecurityContext serverContext = SecurityContext()
        ..useCertificateChainBytes(certificate.certificate)
        ..usePrivateKeyBytes(certificate.privateKey);
      final ServerSocket server = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final List<Socket> sockets = <Socket>[];
      server.listen((Socket socket) async {
        sockets.add(socket);
        await Future<void>.delayed(const Duration(milliseconds: 2500));
        try {
          final SecureSocket secured = await SecureSocket.secureServer(
            socket,
            serverContext,
          );
          sockets.add(secured);
          secured.listen((_) {}, onError: (Object _) {});
        } on Object {
          // The client gave up first.
        }
      });
      addTearDown(() async {
        for (final Socket socket in sockets) {
          socket.destroy();
        }
        await server.close();
      });
      const Duration connectTimeout = Duration(seconds: 4);
      final KeepAliveTransportConnector connector = _connector(
        '127.0.0.1',
        server.port,
        credentials: ChannelCredentials.secure(
          certificates: certificate.certificate,
          authority: 'localhost',
        ),
        connectTimeout: connectTimeout,
        flowControlWindow: 1 << 20,
      );

      final Stopwatch stopwatch = Stopwatch()..start();
      await expectLater(
        connector.connect().timeout(const Duration(seconds: 10)),
        throwsA(
          isA<SocketException>().having(
            (SocketException e) => e.message,
            'message',
            contains('HTTP/2 settings were not acknowledged'),
          ),
        ),
      );
      expect(
        stopwatch.elapsed,
        // Timers may fire a few milliseconds early.
        greaterThanOrEqualTo(connectTimeout - const Duration(milliseconds: 5)),
      );
      expect(stopwatch.elapsed, lessThan(const Duration(milliseconds: 5500)));
    },
    skip: SelfSignedCertificate.unavailableReason,
  );
}

/// Run in a child VM. Argument: the port of a server that stalls the TLS handshake. Starts a call
/// on Firestore's channel with a connect timeout of 300 ms, waits for it to fail, terminates the
/// channel and returns from main: the VM exits only when nothing (such as the socket of the
/// abandoned handshake) keeps the isolate alive.
const String _exitProbe = r'''
import 'dart:io';

import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/grpc_channel.dart';
import 'package:grpc/grpc.dart';
import 'package:grpc/grpc_connection_interface.dart' show ClientChannelBase;

Future<void> main(List<String> args) async {
  final ClientChannelBase channel = createGrpcChannel(
    host: '127.0.0.1',
    port: int.parse(args[0]),
    sslEnabled: true,
    connectTimeout: const Duration(milliseconds: 300),
  );
  try {
    await Client(channel).$createUnaryCall(
      ClientMethod<List<int>, List<int>>(
        '/test.Probe/Call',
        (List<int> value) => value,
        (List<int> value) => value,
      ),
      <int>[1],
    );
    stdout.writeln('probe-unexpected-answer');
  } on GrpcError catch (e) {
    stdout.writeln('probe-failed-as-expected: ${e.code}');
  }
  await channel.terminate();
  stdout.writeln('probe-terminated');
}
''';

/// An HTTP/2 connection whose finish never completes: an upload stalled at a peer that does not
/// read.
class _UnfinishedTransport implements ClientTransportConnection {
  final Completer<void> _never = Completer<void>();

  @override
  set onActiveStateChanged(ActiveStateHandler callback) {}

  @override
  bool get isOpen => true;

  @override
  ClientTransportStream makeRequest(
    List<Header> headers, {
    bool endStream = false,
  }) => throw UnsupportedError('no requests in this test');

  @override
  Future<void> ping() => _never.future;

  @override
  Future<void> get onInitialPeerSettingsReceived => _never.future;

  @override
  Stream<int> get onPingReceived => const Stream<int>.empty();

  @override
  Stream<void> get onFrameReceived => const Stream<void>.empty();

  @override
  Future<void> finish() => _never.future;

  @override
  Future<void> terminate([int? errorCode]) => _never.future;
}

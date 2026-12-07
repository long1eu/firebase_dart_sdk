// The :authority of an IPv6 host and the connect deadline of KeepAliveTransportConnector (Data
// Connect review G-N1 and G-N2; Firestore untraced review 1). Ported from Firestore's
// test/unit/.../remote/keep_alive_connect_test.dart at 42aa44f2, which pins the same code in
// Firestore's copy of the connector. Changed: the connector and the connection take
// maxInboundMessageBytes, and the exit probe builds this package's channel.

@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:_firebase_transport_grpc_dart/src/keep_alive_transport.dart';
import 'package:grpc/grpc.dart';
import 'package:http2/transport.dart';
import 'package:test/test.dart';

import 'support/child_probe.dart';
import 'support/self_signed_certificate.dart';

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
    maxInboundMessageBytes: 1 << 20,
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
  // The TLS tests below make a certificate; on CI they must run.
  setUpAll(SelfSignedCertificate.ensureAvailable);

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
              maxInboundMessageBytes: 1 << 20,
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
    test('a refresh-style finish while Listen- and Write-like streams are active does not cut them; '
        'the bound starts once they end', () async {
      // gRPC finishes a connection older than its connectionTimeout while streams run on it
      // (_refreshConnectionIfUnhealthy), and does not wait for the result.
      bool destroyed = false;
      final _ControllableTransport transport = _ControllableTransport();
      final KeepAliveTransportConnection connection =
          KeepAliveTransportConnection(
            transport,
            pingInterval: const Duration(milliseconds: 100),
            pingTimeout: const Duration(seconds: 30),
            maxInboundMessageBytes: 1 << 20,
            destroySocket: () => destroyed = true,
          );
      final List<bool> reported = <bool>[];
      connection.onActiveStateChanged = reported.add;
      transport.setActive(active: true);
      expect(reported, <bool>[true]);

      final Future<void> finished = connection.finish();
      await Future<void>.delayed(
        gracefulFinishTimeout + const Duration(seconds: 1),
      );
      expect(destroyed, isFalse, reason: 'the live streams were cut');
      expect(transport.pings, greaterThan(5), reason: 'the pings stopped');

      // The streams end: the bound starts now. gRPC is not told, it abandoned the connection.
      final Stopwatch stopwatch = Stopwatch()..start();
      transport.setActive(active: false);
      await finished.timeout(
        gracefulFinishTimeout + const Duration(seconds: 2),
      );
      expect(destroyed, isTrue);
      expect(
        stopwatch.elapsed,
        greaterThanOrEqualTo(
          gracefulFinishTimeout - const Duration(milliseconds: 5),
        ),
      );
      expect(reported, <bool>[true]);
    }, timeout: const Timeout(Duration(seconds: 40)));

    test(
      'an idle finish destroys the socket when the connection does not close in time',
      () async {
        bool destroyed = false;
        final KeepAliveTransportConnection connection =
            KeepAliveTransportConnection(
              _ControllableTransport(),
              pingInterval: const Duration(seconds: 30),
              pingTimeout: const Duration(seconds: 20),
              maxInboundMessageBytes: 1 << 20,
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

    test(
      'a finish that completes in time destroys nothing',
      () async {
        bool destroyed = false;
        final _ControllableTransport transport = _ControllableTransport()
          ..finishAtOnce = true;
        final KeepAliveTransportConnection connection =
            KeepAliveTransportConnection(
              transport,
              pingInterval: const Duration(seconds: 30),
              pingTimeout: const Duration(seconds: 20),
              maxInboundMessageBytes: 1 << 20,
              destroySocket: () => destroyed = true,
            );

        await connection.finish().timeout(const Duration(seconds: 1));
        await Future<void>.delayed(
          gracefulFinishTimeout + const Duration(milliseconds: 500),
        );
        expect(destroyed, isFalse);
      },
      timeout: const Timeout(Duration(seconds: 30)),
    );

    test(
      'after its socket closed, a connection reports nothing more to gRPC',
      () async {
        final Completer<void> socketDone = Completer<void>();
        final _ControllableTransport transport = _ControllableTransport();
        final KeepAliveTransportConnection connection =
            KeepAliveTransportConnection(
              transport,
              pingInterval: const Duration(seconds: 30),
              pingTimeout: const Duration(seconds: 20),
              maxInboundMessageBytes: 1 << 20,
              destroySocket: () {},
              socketDone: socketDone.future,
            );
        final List<bool> reported = <bool>[];
        connection.onActiveStateChanged = reported.add;
        transport.setActive(active: true);

        socketDone.complete();
        await Future<void>.delayed(Duration.zero);
        transport.setActive(active: false);

        expect(reported, <bool>[true]);
      },
    );

    test(
      'terminating a connection that already finished destroys its socket',
      () async {
        bool destroyed = false;
        final _ControllableTransport transport = _ControllableTransport()
          ..finishAtOnce = true
          ..terminateThrows = true;
        final KeepAliveTransportConnection connection =
            KeepAliveTransportConnection(
              transport,
              pingInterval: const Duration(seconds: 30),
              pingTimeout: const Duration(seconds: 20),
              maxInboundMessageBytes: 1 << 20,
              destroySocket: () => destroyed = true,
            );
        await connection.finish();

        await connection.terminate().timeout(const Duration(seconds: 2));
        expect(destroyed, isTrue);
      },
    );

    test(
      'a ping that throws at once still arms the ping timeout, which terminates the connection',
      () async {
        bool destroyed = false;
        final _ControllableTransport transport = _ControllableTransport()
          ..pingThrows = true;
        final KeepAliveTransportConnection connection =
            KeepAliveTransportConnection(
              transport,
              pingInterval: const Duration(milliseconds: 50),
              pingTimeout: const Duration(milliseconds: 100),
              maxInboundMessageBytes: 1 << 20,
              destroySocket: () => destroyed = true,
            );
        connection.onActiveStateChanged = (bool _) {};
        transport.setActive(active: true);

        // The fake's terminate never completes: the terminate bound (1 s) destroys the socket.
        final Stopwatch stopwatch = Stopwatch()..start();
        while (!destroyed && stopwatch.elapsed < const Duration(seconds: 5)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(transport.pings, greaterThanOrEqualTo(1));
        expect(destroyed, isTrue, reason: 'the ping timeout was never armed');
      },
    );

    test(
      'when the socket closes, a pending finish ends and destroys nothing',
      () async {
        bool destroyed = false;
        final Completer<void> socketDone = Completer<void>();
        final KeepAliveTransportConnection connection =
            KeepAliveTransportConnection(
              _ControllableTransport(),
              pingInterval: const Duration(seconds: 30),
              pingTimeout: const Duration(seconds: 20),
              maxInboundMessageBytes: 1 << 20,
              destroySocket: () => destroyed = true,
              socketDone: socketDone.future,
            );

        final Future<void> finished = connection.finish();
        socketDone.complete();
        await finished.timeout(const Duration(seconds: 1));
        await Future<void>.delayed(
          gracefulFinishTimeout + const Duration(milliseconds: 500),
        );
        expect(
          destroyed,
          isFalse,
          reason: 'the finish bound outlived the socket',
        );
      },
      timeout: const Timeout(Duration(seconds: 30)),
    );
  });

  test(
    'a late close of the previous connection while the next one is still in its TLS handshake '
    'does not complete done',
    () async {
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
      int connections = 0;
      server.listen((Socket socket) async {
        sockets.add(socket);
        if (++connections > 1) {
          // The second handshake stalls.
          socket.listen((_) {}, onError: (Object _) {});
          return;
        }
        try {
          final SecureSocket secured = await SecureSocket.secureServer(
            socket,
            serverContext,
          );
          sockets.add(secured);
          secured.listen((_) {}, onError: (Object _) {});
        } on Object {
          // The client went away.
        }
      });
      addTearDown(() async {
        for (final Socket socket in sockets) {
          socket.destroy();
        }
        await server.close();
      });
      final KeepAliveTransportConnector connector = KeepAliveTransportConnector(
        host: '127.0.0.1',
        port: server.port,
        credentials: ChannelCredentials.secure(
          certificates: certificate.certificate,
          authority: 'localhost',
        ),
        pingInterval: const Duration(seconds: 30),
        pingTimeout: const Duration(seconds: 20),
        maxInboundMessageBytes: 1 << 20,
        connectTimeout: const Duration(seconds: 3),
        uselessConnectionWindow: Duration.zero,
      );
      final ClientTransportConnection first = await connector.connect();
      bool firstDone = false;
      unawaited(connector.done.then((_) => firstDone = true));

      // gRPC connects again; the handshake hangs while the first connection closes.
      final Future<ClientTransportConnection> second = connector.connect();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      unawaited(first.terminate());
      await Future<void>.delayed(const Duration(milliseconds: 1500));
      expect(
        firstDone,
        isFalse,
        reason: 'gRPC would abandon the connection it is still making',
      );

      await expectLater(second, throwsA(isA<SocketException>()));
      expect(firstDone, isFalse);
    },
    skip: SelfSignedCertificate.skipReason,
  );

  test(
    'a finish waiting for a stream ends when the socket of the real link is destroyed',
    () async {
      // A server that accepts streams and never answers them: the client's stream stays
      // active, so its finish waits.
      final ServerSocket server = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final List<Socket> accepted = <Socket>[];
      int streams = 0;
      server.listen((Socket socket) {
        accepted.add(socket);
        ServerTransportConnection.viaSocket(socket).incomingStreams.listen((
          ServerTransportStream stream,
        ) {
          streams++;
          stream.incomingMessages.listen((_) {}, onError: (Object _) {});
        }, onError: (Object _) {});
      });
      addTearDown(() async {
        for (final Socket socket in accepted) {
          socket.destroy();
        }
        await server.close();
      });
      final KeepAliveTransportConnector connector = KeepAliveTransportConnector(
        host: '127.0.0.1',
        port: server.port,
        credentials: const ChannelCredentials.insecure(),
        pingInterval: const Duration(seconds: 30),
        pingTimeout: const Duration(seconds: 20),
        maxInboundMessageBytes: 1 << 20,
        connectTimeout: const Duration(seconds: 5),
      );
      final ClientTransportConnection connection = await connector.connect();
      connection
          .makeRequest(<Header>[
            Header.ascii(':method', 'POST'),
            Header.ascii(':scheme', 'http'),
            Header.ascii(':path', '/test.Probe/Call'),
            Header.ascii(':authority', connector.authority),
          ])
          .incomingMessages
          .listen((_) {}, onError: (Object _) {});
      final Stopwatch stopwatch = Stopwatch()..start();
      while (streams < 1 && stopwatch.elapsed < const Duration(seconds: 5)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      bool finished = false;
      unawaited(connection.finish().then((_) => finished = true));
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(finished, isFalse, reason: 'the stream is still active');

      connector.shutdown();

      final Stopwatch closing = Stopwatch()..start();
      while (!finished && closing.elapsed < const Duration(seconds: 3)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(finished, isTrue, reason: 'the finish outlived its socket');
    },
  );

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
    skip: SelfSignedCertificate.skipReason,
  );
}

/// Run in a child VM. Argument: the port of a server that stalls the TLS handshake. Starts a call
/// on this package's channel with a connect timeout of 300 ms, waits for it to fail, terminates the
/// channel and returns from main: the VM exits only when nothing (such as the socket of the
/// abandoned handshake) keeps the isolate alive.
const String _exitProbe = r'''
import 'dart:io';

import 'package:_firebase_transport_grpc_dart/_firebase_transport_grpc_dart.dart';
import 'package:grpc/grpc.dart';
import 'package:grpc/grpc_connection_interface.dart' show ClientChannelBase;

Future<void> main(List<String> args) async {
  final ClientChannelBase channel = createGrpcChannel(
    GrpcTarget(host: '127.0.0.1', port: int.parse(args[0]), secure: true),
    const GrpcChannelOptions(
      maxInboundMessageBytes: 1 << 20,
      connectTimeout: Duration(milliseconds: 300),
    ),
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

/// An HTTP/2 connection whose streams the test starts and ends, whose pings are answered with a
/// frame, and whose finish never completes unless [finishAtOnce] is set.
class _ControllableTransport implements ClientTransportConnection {
  final Completer<void> _never = Completer<void>();
  final StreamController<void> _frames = StreamController<void>.broadcast();
  ActiveStateHandler? _onActiveStateChanged;

  /// Whether finish completes at once.
  bool finishAtOnce = false;

  /// Whether terminate throws at once, like package:http2 on a connection
  /// that already finished.
  bool terminateThrows = false;

  /// Whether ping throws at once, like package:http2 on a finishing
  /// connection whose writer already closed.
  bool pingThrows = false;

  /// The number of pings sent.
  int pings = 0;

  /// Reports that streams started (true) or that the last one ended (false).
  void setActive({required bool active}) => _onActiveStateChanged?.call(active);

  @override
  set onActiveStateChanged(ActiveStateHandler callback) =>
      _onActiveStateChanged = callback;

  bool _finishing = false;

  /// Like package:http2: a connection that is finishing is not open.
  @override
  bool get isOpen => !_finishing;

  @override
  ClientTransportStream makeRequest(
    List<Header> headers, {
    bool endStream = false,
  }) => throw UnsupportedError('no requests in this test');

  @override
  Future<void> ping() {
    pings++;
    if (pingThrows) {
      throw StateError('Cannot add event after closing');
    }
    scheduleMicrotask(() => _frames.add(null));
    return Future<void>.value();
  }

  @override
  Future<void> get onInitialPeerSettingsReceived => _never.future;

  @override
  Stream<int> get onPingReceived => const Stream<int>.empty();

  @override
  Stream<void> get onFrameReceived => _frames.stream;

  @override
  Future<void> finish() {
    _finishing = true;
    return finishAtOnce ? Future<void>.value() : _never.future;
  }

  @override
  int? get peerMaxConcurrentStreams => null;

  @override
  Future<void> terminate([int? errorCode, String? message]) {
    if (terminateThrows) {
      throw StateError('Cannot add event after closing');
    }
    return _never.future;
  }
}

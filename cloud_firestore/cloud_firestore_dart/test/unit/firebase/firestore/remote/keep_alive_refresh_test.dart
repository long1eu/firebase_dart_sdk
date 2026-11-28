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

// Connections that gRPC finished (its 50-minute refresh) while a Listen-like stream still runs on
// them, on real sockets: the stream is not cut by a shutdown, a dead peer is still detected,
// destroyAll closes them, and the socket's end stops the keepalive timers.

@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/keep_alive_transport.dart';
import 'package:grpc/grpc.dart';
import 'package:http2/transport.dart';
import 'package:test/test.dart';

import '../../../../util/child_probe.dart';

/// An HTTP/2 server that answers each stream with headers and keeps it open: a Listen stream.
class _ListenServer {
  _ListenServer._(this._server) {
    _server.listen(_onConnection);
  }

  static Future<_ListenServer> start() async =>
      _ListenServer._(await ServerSocket.bind(InternetAddress.loopbackIPv4, 0));

  final ServerSocket _server;
  final List<Socket> _sockets = <Socket>[];

  /// Completes when the client closes the connection of the same index.
  final List<Completer<void>> closedByClient = <Completer<void>>[];

  /// The number of streams that reached the server.
  int streams = 0;

  int get port => _server.port;

  void _onConnection(Socket socket) {
    final Completer<void> closed = Completer<void>();
    closedByClient.add(closed);
    _sockets.add(socket);
    void onEnd() {
      if (!closed.isCompleted) {
        closed.complete();
      }
    }

    final Stream<List<int>> incoming = socket.cast<List<int>>().transform(
      StreamTransformer<List<int>, List<int>>.fromHandlers(
        handleDone: (EventSink<List<int>> sink) {
          onEnd();
          sink.close();
        },
        handleError:
            (Object error, StackTrace stackTrace, EventSink<List<int>> sink) =>
                onEnd(),
      ),
    );
    ServerTransportConnection.viaStreams(
      incoming,
      socket,
    ).incomingStreams.listen((ServerTransportStream stream) {
      streams++;
      stream.incomingMessages.listen((_) {}, onError: (Object _) {});
      stream.sendHeaders(<Header>[
        Header.ascii(':status', '200'),
        Header.ascii('content-type', 'application/grpc'),
      ]);
    }, onError: (Object _) {});
  }

  Future<void> close() async {
    for (final Socket socket in _sockets) {
      socket.destroy();
    }
    await _server.close();
  }
}

/// A TCP proxy that can start dropping everything without closing a socket: a half-dead peer.
class _BlackholeProxy {
  _BlackholeProxy._(this._server, int target) {
    _server.listen((Socket client) async {
      final Socket upstream = await Socket.connect(
        InternetAddress.loopbackIPv4,
        target,
      );
      _sockets
        ..add(client)
        ..add(upstream);
      void pipe(Socket from, Socket to) {
        from.listen(
          (Uint8List data) {
            if (!blackhole) {
              to.add(data);
            }
          },
          onError: (Object _) {},
          onDone: () {},
        );
      }

      pipe(client, upstream);
      pipe(upstream, client);
    });
  }

  static Future<_BlackholeProxy> start(int target) async => _BlackholeProxy._(
    await ServerSocket.bind(InternetAddress.loopbackIPv4, 0),
    target,
  );

  final ServerSocket _server;
  final List<Socket> _sockets = <Socket>[];
  bool blackhole = false;

  int get port => _server.port;

  Future<void> close() async {
    for (final Socket socket in _sockets) {
      socket.destroy();
    }
    await _server.close();
  }
}

KeepAliveTransportConnector _connector(
  int port, {
  Duration pingInterval = const Duration(seconds: 30),
  Duration pingTimeout = const Duration(seconds: 20),
}) {
  return KeepAliveTransportConnector(
    host: '127.0.0.1',
    port: port,
    credentials: const ChannelCredentials.insecure(),
    pingInterval: pingInterval,
    pingTimeout: pingTimeout,
    connectTimeout: const Duration(seconds: 5),
    uselessConnectionWindow: Duration.zero,
  );
}

/// The ending of a Listen-like stream that the test opened.
class _Listen {
  _Listen(ClientTransportConnection connection, String authority)
    : stream = connection.makeRequest(<Header>[
        Header.ascii(':method', 'POST'),
        Header.ascii(':scheme', 'http'),
        Header.ascii(':path', '/test.Probe/Listen'),
        Header.ascii(':authority', authority),
      ]) {
    stream.incomingMessages.listen(
      (_) {},
      onError: (Object _) => ended = true,
      onDone: () => ended = true,
    );
  }

  final ClientTransportStream stream;

  /// Whether the stream ended, with an error or not.
  bool ended = false;
}

Future<void> _waitFor(
  bool Function() condition,
  String what, {
  Duration? within,
}) async {
  final Stopwatch stopwatch = Stopwatch()..start();
  while (!condition()) {
    if (stopwatch.elapsed > (within ?? const Duration(seconds: 5))) {
      fail('Timed out waiting until $what');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  late _ListenServer server;

  setUp(() async => server = await _ListenServer.start());
  tearDown(() => server.close());

  test(
    'a graceful shutdown during a connect cuts no call on a refresh-finished connection',
    () async {
      final KeepAliveTransportConnector connector = _connector(server.port);
      final ClientTransportConnection first = await connector.connect();
      final _Listen listen = _Listen(first, connector.authority);
      await _waitFor(
        () => server.streams == 1,
        'the Listen stream reached the server',
      );

      // gRPC's refresh finishes the old connection and connects again; a shutdown() races that
      // connect, and gRPC then shuts the connector down.
      unawaited(first.finish());
      await connector.connect();
      await _waitFor(
        () => server.closedByClient.length == 2,
        'the second connection arrived',
      );
      connector.shutdown();

      await server.closedByClient[1].future.timeout(const Duration(seconds: 5));
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(
        listen.ended,
        isFalse,
        reason: 'the live call on the finished connection was cut',
      );
      expect(server.closedByClient[0].isCompleted, isFalse);
    },
  );

  test(
    'destroyAll closes every open connection, also the finished ones',
    () async {
      final KeepAliveTransportConnector connector = _connector(server.port);
      final ClientTransportConnection first = await connector.connect();
      _Listen(first, connector.authority);
      await _waitFor(
        () => server.streams == 1,
        'the Listen stream reached the server',
      );
      unawaited(first.finish());
      await connector.connect();
      await _waitFor(
        () => server.closedByClient.length == 2,
        'the second connection arrived',
      );

      connector.destroyAll();

      await Future.wait(
        server.closedByClient.map((Completer<void> closed) => closed.future),
      ).timeout(const Duration(seconds: 5));
    },
  );

  test(
    'a dead Listen stream on a refresh-finished connection is detected by the pings',
    () async {
      final _BlackholeProxy proxy = await _BlackholeProxy.start(server.port);
      addTearDown(proxy.close);
      final KeepAliveTransportConnector connector = _connector(
        proxy.port,
        pingInterval: const Duration(milliseconds: 100),
        pingTimeout: const Duration(milliseconds: 300),
      );
      final ClientTransportConnection first = await connector.connect();
      final _Listen listen = _Listen(first, connector.authority);
      await _waitFor(
        () => server.streams == 1,
        'the Listen stream reached the server',
      );

      unawaited(first.finish());
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(listen.ended, isFalse);
      // The peer goes half-dead: nothing arrives any more, no socket closes.
      proxy.blackhole = true;

      await _waitFor(
        () => listen.ended,
        'the stream failed instead of hanging',
        within: const Duration(seconds: 5),
      );
    },
  );

  test(
    'a connection that gRPC abandoned by connecting again reports nothing more to it',
    () async {
      final KeepAliveTransportConnector connector = _connector(server.port);
      final ClientTransportConnection first = await connector.connect();
      final List<bool> reported = <bool>[];
      first.onActiveStateChanged = reported.add;
      final _Listen listen = _Listen(first, connector.authority);
      await _waitFor(
        () => server.streams == 1,
        'the Listen stream reached the server',
      );
      expect(reported, <bool>[true]);

      // gRPC abandoned the first connection (a GOAWAY, or unhealthy) and connects again; the call
      // on the first one ends later. Reporting that would start gRPC's idle timer on the channel.
      await connector.connect();
      listen.stream.terminate();
      await Future<void>.delayed(const Duration(milliseconds: 300));

      expect(reported, <bool>[true]);
    },
  );

  test(
    'a connection that gRPC abandoned without finishing it closes after its last call',
    () async {
      final KeepAliveTransportConnector connector = _connector(server.port);
      final ClientTransportConnection first = await connector.connect();
      final _Listen listen = _Listen(first, connector.authority);
      await _waitFor(
        () => server.streams == 1,
        'the Listen stream reached the server',
      );

      // gRPC abandoned the first connection without finishing it (a GOAWAY that keeps the TCP
      // connection open, or an unhealthy connection) and connects again.
      await connector.connect();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(listen.ended, isFalse, reason: 'the call on it was cut');
      expect(server.closedByClient.first.isCompleted, isFalse);

      // Its last call ends: it closes, long before the channel is terminated.
      listen.stream.terminate();
      await server.closedByClient.first.future.timeout(
        const Duration(seconds: 3),
        onTimeout: () => fail('the abandoned connection is still open'),
      );
    },
  );

  test(
    'after destroyAll, the pending finish of a connection with a live stream ends, and the '
    'isolate exits',
    () async {
      final ChildProbeResult result = await runChildProbe(
        _socketGoneProbe,
        <String>['${server.port}'],
        marker: 'probe-destroyed',
      );

      expect(
        result.exitCode,
        0,
        reason: 'the probe did not exit (null) or failed:\n${result.output}',
      );
      // Well under the ping interval of 30 s: a ping timer left running keeps the isolate alive.
      expect(result.afterMarker, lessThan(const Duration(seconds: 3)));
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
}

/// Run in a child VM. Argument: the port of a server that keeps streams open. Opens a stream on a
/// connection with a 30 s ping interval, finishes the connection (the stream keeps it active),
/// destroys its socket, prints `probe-destroyed` and returns from main.
const String _socketGoneProbe = r'''
import 'dart:io';

import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/keep_alive_transport.dart';
import 'package:grpc/grpc.dart';
import 'package:http2/transport.dart';

Future<void> main(List<String> args) async {
  final KeepAliveTransportConnector connector = KeepAliveTransportConnector(
    host: '127.0.0.1',
    port: int.parse(args[0]),
    credentials: const ChannelCredentials.insecure(),
    pingInterval: const Duration(seconds: 30),
    pingTimeout: const Duration(seconds: 20),
    connectTimeout: const Duration(seconds: 5),
  );
  final ClientTransportConnection connection = await connector.connect();
  connection
      .makeRequest(<Header>[
        Header.ascii(':method', 'POST'),
        Header.ascii(':scheme', 'http'),
        Header.ascii(':path', '/test.Probe/Listen'),
        Header.ascii(':authority', connector.authority),
      ])
      .incomingMessages
      .listen((_) {}, onError: (Object _) {});
  await Future<void>.delayed(const Duration(milliseconds: 300));
  connection.finish().ignore();
  connector.destroyAll();
  stdout.writeln('probe-destroyed');
}
''';

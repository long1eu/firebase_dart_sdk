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

// channel.terminate() closes the connections that gRPC abandoned while a call still ran on them.
// gRPC itself terminates only its current connection.

@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/grpc_channel.dart';
import 'package:grpc/grpc.dart';
import 'package:grpc/grpc_connection_interface.dart' show ClientChannelBase;
import 'package:http2/transport.dart';
import 'package:test/test.dart';

import '../../../../util/child_probe.dart';

/// An HTTP/2 server that answers the first call with headers only and then sends GOAWAY, keeping
/// that call open, and answers every later call (on a new connection) with an OK status.
class _GoAwayServer {
  _GoAwayServer._(this._server) {
    _server.listen(_onConnection);
  }

  static Future<_GoAwayServer> start() async =>
      _GoAwayServer._(await ServerSocket.bind(InternetAddress.loopbackIPv4, 0));

  final ServerSocket _server;
  final List<Socket> _sockets = <Socket>[];

  /// Completes when the client closes the connection of the same index.
  final List<Completer<void>> closedByClient = <Completer<void>>[];

  /// The number of calls that reached the server.
  int calls = 0;

  int get port => _server.port;

  void _onConnection(Socket socket) {
    final int index = closedByClient.length;
    final Completer<void> closed = Completer<void>();
    closedByClient.add(closed);
    _sockets.add(socket);
    final Stream<List<int>> incoming = socket.cast<List<int>>().transform(
      StreamTransformer<List<int>, List<int>>.fromHandlers(
        handleDone: (EventSink<List<int>> sink) {
          if (!closed.isCompleted) {
            closed.complete();
          }
          sink.close();
        },
        handleError:
            (Object error, StackTrace stackTrace, EventSink<List<int>> sink) {
              if (!closed.isCompleted) {
                closed.complete();
              }
            },
      ),
    );
    final ServerTransportConnection connection =
        ServerTransportConnection.viaStreams(incoming, socket);
    connection.incomingStreams.listen((ServerTransportStream stream) {
      calls++;
      stream.incomingMessages.listen((_) {}, onError: (Object _) {});
      stream.sendHeaders(<Header>[
        Header.ascii(':status', '200'),
        Header.ascii('content-type', 'application/grpc'),
      ]);
      if (index == 0) {
        // The call stays open; the client has to connect again for the next one.
        unawaited(connection.finish().catchError((Object _) {}));
      } else {
        stream.sendHeaders(<Header>[
          Header.ascii('grpc-status', '0'),
        ], endStream: true);
      }
    }, onError: (Object _) {});
  }

  Future<void> close() async {
    for (final Socket socket in _sockets) {
      socket.destroy();
    }
    await _server.close();
  }
}

/// A service whose streaming call never answers: the client's deadline ends it.
class _HangService extends Service {
  _HangService() {
    $addMethod(
      ServiceMethod<List<int>, List<int>>(
        'Hang',
        (ServiceCall call, Stream<List<int>> requests) => _hanging.stream,
        true,
        true,
        (List<int> value) => value,
        (List<int> value) => value,
      ),
    );
  }

  final StreamController<List<int>> _hanging =
      StreamController<List<int>>.broadcast();

  Future<void> close() => _hanging.close();

  @override
  String get $name => 'test.Probe';
}

void main() {
  test(
    'terminate closes a connection that gRPC abandoned while a call still runs on it',
    () async {
      final _GoAwayServer server = await _GoAwayServer.start();
      addTearDown(server.close);
      final ClientChannelBase channel = createGrpcChannel(
        host: '127.0.0.1',
        port: server.port,
        sslEnabled: false,
      );
      final ClientMethod<List<int>, List<int>> method =
          ClientMethod<List<int>, List<int>>(
            '/test.Probe/Call',
            (List<int> value) => value,
            (List<int> value) => value,
          );
      // A Listen-like call: it never ends on its own.
      final StreamController<List<int>> requests =
          StreamController<List<int>>();
      addTearDown(requests.close);
      Client(channel)
          .$createStreamingCall(method, requests.stream)
          .listen((_) {}, onError: (Object _) {});
      final Stopwatch stopwatch = Stopwatch()..start();
      while (server.calls < 1 &&
          stopwatch.elapsed < const Duration(seconds: 5)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await Future<void>.delayed(const Duration(milliseconds: 200));

      // After the GOAWAY, gRPC abandons the first connection and makes a second one.
      await Client(channel)
          .$createStreamingCall(method, Stream<List<int>>.value(<int>[1]))
          .toList()
          .timeout(const Duration(seconds: 5));
      expect(server.closedByClient, hasLength(2));
      expect(server.closedByClient.first.isCompleted, isFalse);

      await channel.terminate();

      await server.closedByClient.first.future.timeout(
        const Duration(seconds: 3),
        onTimeout: () =>
            fail('the abandoned connection is still open after terminate'),
      );
    },
  );

  test(
    'after terminate, the isolate exits at once',
    () async {
      final _GoAwayServer server = await _GoAwayServer.start();
      addTearDown(server.close);

      final ChildProbeResult result = await runChildProbe(
        _terminateProbe,
        <String>['${server.port}'],
        marker: 'probe-terminated',
        timeout: const Duration(seconds: 30),
      );

      expect(
        result.exitCode,
        0,
        reason: 'the probe did not exit (null) or failed:\n${result.output}',
      );
      expect(result.output, contains('probe-two-connections'));
      // Well under the close bound (5 s): an abandoned connection left open keeps the isolate alive.
      expect(result.afterMarker, lessThan(const Duration(seconds: 3)));
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test(
    'after a call that hit its deadline, terminate lets a gRPC server shut down',
    () async {
      final _HangService service = _HangService();
      final Server server = Server.create(services: <Service>[service]);
      await server.serve(address: InternetAddress.loopbackIPv4, port: 0);
      final ClientChannelBase channel = createGrpcChannel(
        host: '127.0.0.1',
        port: server.port!,
        sslEnabled: false,
      );
      final List<Object> errors = <Object>[];
      await Client(channel)
          .$createStreamingCall(
            ClientMethod<List<int>, List<int>>(
              '/test.Probe/Hang',
              (List<int> value) => value,
              (List<int> value) => value,
            ),
            Stream<List<int>>.value(<int>[1]),
            options: CallOptions(timeout: const Duration(milliseconds: 300)),
          )
          .handleError(errors.add)
          .toList()
          .timeout(const Duration(seconds: 10));
      expect(errors, <Matcher>[
        isA<GrpcError>().having(
          (GrpcError e) => e.code,
          'code',
          StatusCode.deadlineExceeded,
        ),
      ]);

      await channel.terminate();
      await service.close();

      await server.shutdown().timeout(
        const Duration(seconds: 5),
        onTimeout: () => fail('the server did not shut down'),
      );
    },
  );
}

/// Run in a child VM. Argument: the port of a [_GoAwayServer]. Starts a call that never ends,
/// makes a second call on the new connection, terminates the channel, prints `probe-terminated`
/// and returns from main.
const String _terminateProbe = r'''
import 'dart:async';
import 'dart:io';

import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/grpc_channel.dart';
import 'package:grpc/grpc.dart';
import 'package:grpc/grpc_connection_interface.dart' show ClientChannelBase;

Future<void> main(List<String> args) async {
  final ClientChannelBase channel = createGrpcChannel(
    host: '127.0.0.1',
    port: int.parse(args[0]),
    sslEnabled: false,
  );
  final ClientMethod<List<int>, List<int>> method = ClientMethod<List<int>, List<int>>(
    '/test.Probe/Call',
    (List<int> value) => value,
    (List<int> value) => value,
  );
  final StreamController<List<int>> requests = StreamController<List<int>>();
  Client(channel).$createStreamingCall(method, requests.stream).listen((_) {}, onError: (Object _) {});
  await Future<void>.delayed(const Duration(milliseconds: 500));
  await Client(channel)
      .$createStreamingCall(method, Stream<List<int>>.value(<int>[1]))
      .toList()
      .timeout(const Duration(seconds: 5));
  stdout.writeln('probe-two-connections');
  await channel.terminate();
  stdout.writeln('probe-terminated');
}
''';

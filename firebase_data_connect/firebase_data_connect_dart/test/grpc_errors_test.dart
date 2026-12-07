@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:_firebase_transport_dart/testing.dart';
import 'package:_firebase_transport_grpc_dart/_firebase_transport_grpc_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';
import 'package:firebase_data_connect_dart/src/proto/google/protobuf/index.dart'
    as pb;
import 'package:firebase_data_connect_dart/src/proto/index.dart' as pb;
import 'package:firebase_data_connect_dart/src/transport/grpc/grpc_transport.dart';
import 'package:firebase_data_connect_dart/src/transport/transport.dart';
import 'package:grpc/grpc.dart';
import 'package:test/test.dart';

import '../../../firebase_core/_firebase_transport_grpc_dart/test/support/raw_h2_server.dart';

const ConnectorConfig connector = ConnectorConfig(
  location: 'us-central1',
  serviceId: 'grpc-errors',
  connector: 'tests',
);

/// The kebab code of every gRPC status code, 1 to 16.
const Map<int, String> kebabOfCode = <int, String>{
  1: 'cancelled',
  2: 'unknown',
  3: 'invalid-argument',
  4: 'deadline-exceeded',
  5: 'not-found',
  6: 'already-exists',
  7: 'permission-denied',
  8: 'resource-exhausted',
  9: 'failed-precondition',
  10: 'aborted',
  11: 'out-of-range',
  12: 'unimplemented',
  13: 'internal',
  14: 'unavailable',
  15: 'data-loss',
  16: 'unauthenticated',
};

int _appCount = 0;

FirebaseApp _newApp() => FirebaseApp.withOptions(
  const FirebaseOptions(
    apiKey: 'fake-api-key',
    appId: '1:1234567890:web:grpcerrors',
    projectId: 'demo-grpc-errors',
  ),
  name: 'grpc-errors-test-${_appCount++}',
);

/// Bytes that are not a protobuf message: a field tag followed by a truncated varint.
const List<int> notAMessage = <int>[0x08, 0xff, 0xff, 0xff];

/// `ConnectorService`, answering by the operation name:
/// - `ok`: one response with `{'ok': true}`;
/// - `code-N`: the status N with the message `server says N`;
/// - `trailers`: `NOT_FOUND` with a custom trailer;
/// - `bell`: `NOT_FOUND` whose message holds a control character;
/// - `zero`, `two`: no response or two responses, then OK;
/// - `garbage`: one response message that does not parse;
/// - `data-loss`: `DATA_LOSS` with the text `package:grpc` uses for a local parse failure;
/// - `hang`: never answers.
final class _ConnectorService extends Service {
  _ConnectorService() {
    $addMethod(
      ServiceMethod<pb.ExecuteQueryRequest, List<int>>(
        'ExecuteQuery',
        (ServiceCall call, Future<pb.ExecuteQueryRequest> request) =>
            Stream<pb.ExecuteQueryRequest>.fromFuture(request).asyncExpand((
              pb.ExecuteQueryRequest r,
            ) {
              queryRequests.add(r);
              return _answer(r.operationName);
            }),
        false,
        true,
        pb.ExecuteQueryRequest.fromBuffer,
        (List<int> bytes) => bytes,
      ),
    );
    $addMethod(
      ServiceMethod<pb.ExecuteMutationRequest, List<int>>(
        'ExecuteMutation',
        (ServiceCall call, Future<pb.ExecuteMutationRequest> request) =>
            Stream<pb.ExecuteMutationRequest>.fromFuture(request).asyncExpand((
              pb.ExecuteMutationRequest r,
            ) {
              mutationRequests.add(r);
              return _answer(r.operationName);
            }),
        false,
        true,
        pb.ExecuteMutationRequest.fromBuffer,
        (List<int> bytes) => bytes,
      ),
    );
  }

  /// How many calls reached the service.
  int calls = 0;

  /// The query and mutation requests that reached the service, in order.
  final List<pb.ExecuteQueryRequest> queryRequests = <pb.ExecuteQueryRequest>[];
  final List<pb.ExecuteMutationRequest> mutationRequests =
      <pb.ExecuteMutationRequest>[];

  /// The streams of `hang`, closed by [close].
  final List<StreamController<List<int>>> _hanging =
      <StreamController<List<int>>>[];

  static final List<int> _okResponse = pb.ExecuteQueryResponse(
    data: pb.Struct(
      fields: <MapEntry<String, pb.Value>>[
        MapEntry<String, pb.Value>('ok', pb.Value(boolValue: true)),
      ],
    ),
  ).writeToBuffer();

  Stream<List<int>> _answer(String operationName) {
    calls++;
    if (operationName.startsWith('code-')) {
      final int code = int.parse(operationName.substring('code-'.length));
      return Stream<List<int>>.error(
        GrpcError.custom(code, 'server says $code'),
      );
    }
    switch (operationName) {
      case 'ok':
        return Stream<List<int>>.value(_okResponse);
      case 'trailers':
        return Stream<List<int>>.error(
          const GrpcError.custom(
            StatusCode.notFound,
            'operation trailers not found',
            null,
            null,
            <String, String>{'x-extra-trailer': 'present'},
          ),
        );
      case 'bell':
        return Stream<List<int>>.error(
          const GrpcError.notFound('ring\u0007ring'),
        );
      case 'zero':
        return const Stream<List<int>>.empty();
      case 'two':
        return Stream<List<int>>.fromIterable(<List<int>>[
          _okResponse,
          _okResponse,
        ]);
      case 'garbage':
        return Stream<List<int>>.value(notAMessage);
      case 'data-loss':
        return Stream<List<int>>.error(
          const GrpcError.dataLoss('Error parsing response'),
        );
      case 'hang':
        final StreamController<List<int>> controller =
            StreamController<List<int>>();
        _hanging.add(controller);
        return controller.stream;
    }
    return Stream<List<int>>.error(
      const GrpcError.unimplemented('no such case'),
    );
  }

  Future<void> close() async {
    for (final StreamController<List<int>> controller in _hanging) {
      unawaited(controller.close());
    }
  }

  @override
  String get $name => 'google.firebase.dataconnect.v1.ConnectorService';
}

/// A port nothing listens on.
Future<int> _closedPort() async {
  final ServerSocket socket = await ServerSocket.bind(
    InternetAddress.loopbackIPv4,
    0,
  );
  final int port = socket.port;
  await socket.close();
  return port;
}

/// A TCP proxy on 127.0.0.1 to the server on [_target], which forwards both ways until a test
/// cuts the connections with [blackHole] or [reset].
final class _Proxy {
  _Proxy._(this._server, this._target) {
    _server.listen(_accept);
  }

  static Future<_Proxy> start(int target) async => _Proxy._(
    await ServerSocket.bind(InternetAddress.loopbackIPv4, 0),
    target,
  );

  final ServerSocket _server;
  final int _target;
  final List<Socket> _sockets = <Socket>[];
  final List<Socket> _clients = <Socket>[];
  bool _dropping = false;

  int get port => _server.port;

  Future<void> _accept(Socket client) async {
    final Socket upstream = await Socket.connect(
      InternetAddress.loopbackIPv4,
      _target,
    );
    _sockets
      ..add(client)
      ..add(upstream);
    _clients.add(client);
    bool clientOpen = true;
    bool upstreamOpen = true;
    void closeBoth() {
      clientOpen = false;
      upstreamOpen = false;
      client.destroy();
      upstream.destroy();
    }

    client.listen(
      (List<int> bytes) {
        if (upstreamOpen) {
          upstream.add(bytes);
        }
      },
      onDone: closeBoth,
      onError: (Object _) => closeBoth(),
    );
    upstream.listen(
      (List<int> bytes) {
        if (clientOpen && !_dropping) {
          client.add(bytes);
        }
      },
      onDone: closeBoth,
      onError: (Object _) => closeBoth(),
    );
  }

  /// Keeps the connections open but drops every byte from the server from now on, so the
  /// client's keepalive pings go unanswered.
  void blackHole() => _dropping = true;

  /// Destroys the client side of every connection, as a reset socket would.
  void reset() {
    for (final Socket client in _clients) {
      client.destroy();
    }
  }

  Future<void> close() async {
    for (final Socket socket in _sockets) {
      socket.destroy();
    }
    await _server.close();
  }
}

/// Waits until [condition] holds, polling; fails after 15 s.
Future<void> _waitFor(bool Function() condition, String description) async {
  final Stopwatch stopwatch = Stopwatch()..start();
  while (!condition()) {
    if (stopwatch.elapsed > const Duration(seconds: 15)) {
      fail('Timed out waiting until $description');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

Matcher _failure(String code, {Object? serverMessage}) =>
    isA<DataConnectException>()
        .having((DataConnectException e) => e.code, 'code', code)
        .having(
          (DataConnectException e) => e.serverMessage,
          'serverMessage',
          serverMessage,
        )
        .having((DataConnectException e) => e.cause, 'cause', isNull);

void main() {
  late Server server;
  late _ConnectorService service;
  final List<DataConnect> instances = <DataConnect>[];

  setUp(() async {
    service = _ConnectorService();
    server = Server.create(services: <Service>[service]);
    await server.serve(address: InternetAddress.loopbackIPv4, port: 0);
  });

  tearDown(() async {
    for (final DataConnect instance in instances) {
      await instance.close();
    }
    instances.clear();
    await service.close();
    await server.shutdown();
  });

  DataConnect connect({
    int? port,
    bool emulatorSecure = false,
    Duration requestTimeout = const Duration(seconds: 30),
    OperationTransport Function(TransportConfig config)? transportFactory,
  }) {
    final DataConnect instance = DataConnect.test(
      _newApp(),
      connector: connector,
      emulatorHost: '127.0.0.1:${port ?? server.port}',
      emulatorSecure: emulatorSecure,
      requestTimeout: requestTimeout,
      transportFactory: transportFactory,
    );
    instances.add(instance);
    return instance;
  }

  test('control: an OK response gives its data', () async {
    expect(await connect().executeQuery('ok'), <String, Object?>{'ok': true});
    expect(await connect().executeMutation('ok'), <String, Object?>{
      'ok': true,
    });
  });

  group('each server status code', () {
    for (final MapEntry<int, String> entry in kebabOfCode.entries) {
      test(
        '${entry.key} gives ${entry.value} with the server message',
        () async {
          await expectLater(
            connect().executeQuery('code-${entry.key}'),
            throwsA(
              _failure(entry.value, serverMessage: 'server says ${entry.key}'),
            ),
          );
        },
      );
    }

    test('a mutation maps the status the same way', () async {
      await expectLater(
        connect().executeMutation('code-7'),
        throwsA(_failure('permission-denied', serverMessage: 'server says 7')),
      );
    });

    test('16 without an Auth token is not sent twice', () async {
      await expectLater(
        connect().executeQuery('code-16'),
        throwsA(_failure('unauthenticated', serverMessage: 'server says 16')),
      );
      expect(service.calls, 1);
    });
  });

  group('server message', () {
    test('a server error with no custom trailers keeps its message', () async {
      // package:grpc's server sends only :status, content-type, grpc-status and grpc-message, so
      // the client's custom trailer map is empty: the message must still count as the server's.
      await expectLater(
        connect().executeQuery('code-5'),
        throwsA(_failure('not-found', serverMessage: 'server says 5')),
      );
    });

    test('a server error with a custom trailer keeps its message', () async {
      await expectLater(
        connect().executeQuery('trailers'),
        throwsA(
          _failure('not-found', serverMessage: 'operation trailers not found'),
        ),
      );
    });

    test(
      'the server message is sanitized: control characters removed',
      () async {
        await expectLater(
          connect().executeQuery('bell'),
          throwsA(_failure('not-found', serverMessage: 'ringring')),
        );
      },
    );

    test('a bare server DATA_LOSS "Error parsing response" stays data-loss '
        'with its message', () async {
      await expectLater(
        connect().executeQuery('data-loss'),
        throwsA(_failure('data-loss', serverMessage: 'Error parsing response')),
      );
    });

    test("the client's own parse failure is invalid-response, with no server "
        'message', () async {
      await expectLater(
        connect().executeQuery('garbage'),
        throwsA(_failure('invalid-response')),
      );
    });
  });

  group('response count', () {
    test('zero responses give internal', () async {
      await expectLater(
        connect().executeQuery('zero'),
        throwsA(_failure('internal')),
      );
    });

    test('two responses give internal', () async {
      await expectLater(
        connect().executeQuery('two'),
        throwsA(_failure('internal')),
      );
    });

    test('a mutation with two responses gives internal', () async {
      await expectLater(
        connect().executeMutation('two'),
        throwsA(_failure('internal')),
      );
    });
  });

  group('local failures keep no text', () {
    test('a secure channel to the plaintext server fails unavailable '
        '(TLS failure)', () async {
      Object? error;
      try {
        await connect(emulatorSecure: true).executeQuery('ok');
      } on DataConnectException catch (e) {
        error = e;
      }

      expect(error, _failure('unavailable'));
      expect(error.toString(), isNot(contains('${server.port}')));
      expect(error.toString(), isNot(contains('127.0.0.1')));
    });

    test('a closed port fails unavailable (socket failure)', () async {
      final int port = await _closedPort();
      Object? error;
      try {
        await connect(port: port).executeQuery('ok');
      } on DataConnectException catch (e) {
        error = e;
      }

      expect(error, _failure('unavailable'));
      expect(error.toString(), isNot(contains('$port')));
      expect(error.toString(), isNot(contains('127.0.0.1')));
    });

    test('the deadline gives deadline-exceeded', () async {
      final Stopwatch stopwatch = Stopwatch()..start();

      await expectLater(
        connect(
          requestTimeout: const Duration(seconds: 1),
        ).executeQuery('hang'),
        throwsA(_failure('deadline-exceeded')),
      );
      expect(
        stopwatch.elapsed,
        greaterThanOrEqualTo(const Duration(milliseconds: 900)),
      );
    });
  });

  group('the request on the wire', () {
    const String resource =
        'projects/demo-grpc-errors/locations/us-central1/services/grpc-errors/'
        'connectors/tests';

    test('a query without variables sends the resource name, the operation '
        'name and no variables field', () async {
      await connect().executeQuery('ok');

      final pb.ExecuteQueryRequest request = service.queryRequests.single;
      expect(request.name, resource);
      expect(request.operationName, 'ok');
      expect(request.hasVariables(), isFalse);
    });

    test('a mutation with variables sends them as a Struct', () async {
      await connect().executeMutation(
        'ok',
        variables: <String, Object?>{'id': 'x'},
      );

      final pb.ExecuteMutationRequest request = service.mutationRequests.single;
      expect(request.name, resource);
      expect(request.operationName, 'ok');
      expect(request.hasVariables(), isTrue);
      expect(request.variables.fields['id']!.stringValue, 'x');
    });
  });

  group('a reply that is not a gRPC reply (departure 15)', () {
    RawH2Server? raw;

    tearDown(() async {
      // Null when the server did not start: the test then shows the start's own error.
      await raw?.close();
      raw = null;
    });

    Future<Object?> failureOf(List<(String, String)> headers) async {
      final RawH2Server server = await RawH2Server.start(
        (RawStream stream) => stream.sendRawHeaders(headers, endStream: true),
      );
      raw = server;
      try {
        await connect(
          port: server.port,
        ).executeQuery('ok').timeout(const Duration(seconds: 10));
      } on DataConnectException catch (error) {
        return error;
      }
      return null;
    }

    test('a 200 with a content-type that is not gRPC (a captive portal) is '
        'unavailable', () async {
      expect(
        await failureOf(<(String, String)>[
          (':status', '200'),
          ('content-type', 'text/html'),
        ]),
        _failure('unavailable'),
      );
    });

    test('a 200 without a content-type is unavailable', () async {
      expect(
        await failureOf(<(String, String)>[(':status', '200')]),
        _failure('unavailable'),
      );
    });

    test('a reply without an HTTP status is unavailable', () async {
      expect(
        await failureOf(<(String, String)>[
          ('content-type', 'application/grpc'),
        ]),
        _failure('unavailable'),
      );
    });

    test('a portal that answers 302 stays unknown, with grpc\'s text as the '
        'server message', () async {
      expect(
        await failureOf(<(String, String)>[
          (':status', '302'),
          ('location', 'http://portal.example.test/'),
          ('content-type', 'text/html'),
        ]),
        _failure(
          'unknown',
          serverMessage: 'HTTP connection completed with 302 instead of 200',
        ),
      );
    });

    test('a portal that answers 500 stays unknown', () async {
      expect(
        await failureOf(<(String, String)>[
          (':status', '500'),
          ('content-type', 'text/html'),
        ]),
        _failure(
          'unknown',
          serverMessage: 'HTTP connection completed with 500 instead of 200',
        ),
      );
    });
  });

  group('GrpcTransport', () {
    test('a StateError of startCall (tokens for another origin) is rethrown, '
        'not mapped', () async {
      final GrpcTransport transport = GrpcTransport(
        TransportConfig(
          host: '127.0.0.1',
          port: server.port!,
          secure: false,
          connectorResourceName:
              'projects/p/locations/l/services/s/connectors/c',
          location: 'l',
          projectId: 'p',
          serviceId: 's',
          appId: '1:1234567890:web:grpcerrors',
          apiKey: null,
          callerSdkType: CallerSdkType.base,
        ),
      );
      addTearDown(transport.close);

      await expectLater(
        transport.execute(
          OperationKind.query,
          'ok',
          null,
          fakeRequestTokens(origin: Uri.parse('https://other.example.test')),
          timeout: const Duration(seconds: 5),
        ),
        throwsStateError,
      );
      expect(service.calls, 0);
    });
  });

  group('a connection lost mid-call (departure 15)', () {
    const Duration pingInterval = Duration(milliseconds: 100);
    const Duration pingTimeout = Duration(milliseconds: 200);

    late _ConnectorService lossService;
    late Server lossServer;
    late _Proxy proxy;

    setUp(() async {
      lossService = _ConnectorService();
      // No ping counts as bad, so the server never ends the connection for pinging too often:
      // only the proxy cuts it.
      lossServer = Server.create(
        services: <Service>[lossService],
        keepAliveOptions: const ServerKeepAliveOptions(maxBadPings: 0),
      );
      await lossServer.serve(address: InternetAddress.loopbackIPv4, port: 0);
      proxy = await _Proxy.start(lossServer.port!);
    });

    tearDown(() async {
      await proxy.close();
      await lossService.close();
      await lossServer.shutdown();
    });

    /// A transport that pings every [pingInterval] while a call is open and gives up on a ping
    /// unanswered for [pingTimeout].
    GrpcTransport keepAliveTransport(TransportConfig config) {
      final GrpcTarget target = GrpcTarget(
        host: config.host,
        port: config.port,
        secure: false,
      );
      return GrpcTransport(
        config,
        caller: GrpcCaller.test(
          target,
          createGrpcChannel(
            target,
            GrpcChannelOptions(
              maxInboundMessageBytes: maxResponseBytes,
              keepAlivePingInterval: pingInterval,
              keepAliveTimeout: pingTimeout,
            ),
          ),
        ),
      );
    }

    test('a keepalive timeout mid-call fails unavailable', () async {
      final Future<Map<String, Object?>> result = connect(
        port: proxy.port,
        transportFactory: keepAliveTransport,
      ).executeQuery('hang');
      await _waitFor(
        () => lossService._hanging.isNotEmpty,
        'the call reached the server',
      );

      // Nothing else ends the call: `hang` never answers and the deadline is 30 s away.
      proxy.blackHole();

      await expectLater(
        result.timeout(const Duration(seconds: 10)),
        throwsA(_failure('unavailable')),
      );
    });

    test('a connection reset mid-call fails unavailable', () async {
      final Future<Map<String, Object?>> result = connect(
        port: proxy.port,
      ).executeQuery('hang');
      await _waitFor(
        () => lossService._hanging.isNotEmpty,
        'the call reached the server',
      );

      proxy.reset();

      await expectLater(result, throwsA(_failure('unavailable')));

      // The tearDown's `lossServer.shutdown()` finishes every connection the server still holds,
      // and that finish never completes when the reset reaches the server after it began. Wait
      // until the server has dropped the connection (and cancelled `hang`) first.
      await _waitFor(
        () => !lossService._hanging.single.hasListener,
        'the server dropped the reset connection',
      );
    });

    test('a server-sent UNKNOWN stays unknown with its message', () async {
      await expectLater(
        connect(port: proxy.port).executeQuery('code-2'),
        throwsA(_failure('unknown', serverMessage: 'server says 2')),
      );
    });
  });

  group('emulatorSecure', () {
    Future<GrpcTransport> transportOf({required bool emulatorSecure}) async {
      final int port = await _closedPort();
      GrpcTransport? transport;
      final DataConnect instance = connect(
        port: port,
        emulatorSecure: emulatorSecure,
        transportFactory: (TransportConfig config) =>
            transport = GrpcTransport(config),
      );
      // The transport is created by the first call, which then fails at the closed port.
      await expectLater(
        instance.executeQuery('ok'),
        throwsA(isA<DataConnectException>()),
      );
      return transport!;
    }

    test('builds a secure GrpcTarget', () async {
      final GrpcTransport transport = await transportOf(emulatorSecure: true);

      expect(transport.tokenUrl(OperationKind.query).scheme, 'https');
      expect(transport.tokenUrl(OperationKind.mutation).scheme, 'https');
    });

    test('without it the emulator target is plaintext', () async {
      final GrpcTransport transport = await transportOf(emulatorSecure: false);

      expect(transport.tokenUrl(OperationKind.query).scheme, 'http');
    });
  });
}

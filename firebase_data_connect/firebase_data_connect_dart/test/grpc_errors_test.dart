@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';
import 'package:firebase_data_connect_dart/src/proto/google/protobuf/index.dart'
    as pb;
import 'package:firebase_data_connect_dart/src/proto/index.dart' as pb;
import 'package:firebase_data_connect_dart/src/transport/grpc/grpc_transport.dart';
import 'package:firebase_data_connect_dart/src/transport/transport.dart';
import 'package:grpc/grpc.dart';
import 'package:test/test.dart';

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
            Stream<pb.ExecuteQueryRequest>.fromFuture(request).asyncExpand(
              (pb.ExecuteQueryRequest r) => _answer(r.operationName),
            ),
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
            Stream<pb.ExecuteMutationRequest>.fromFuture(request).asyncExpand(
              (pb.ExecuteMutationRequest r) => _answer(r.operationName),
            ),
        false,
        true,
        pb.ExecuteMutationRequest.fromBuffer,
        (List<int> bytes) => bytes,
      ),
    );
  }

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
    final DataConnect instance = DataConnect(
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
      await expectLater(
        connect(emulatorSecure: true).executeQuery('ok'),
        throwsA(_failure('unavailable')),
      );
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

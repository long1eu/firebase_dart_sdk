@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';
import 'package:firebase_data_connect_dart/src/proto/google/protobuf/index.dart'
    as pb;
import 'package:firebase_data_connect_dart/src/proto/index.dart' as pb;
import 'package:firebase_data_connect_dart/src/transport/grpc/response_parser.dart';
import 'package:firebase_data_connect_dart/src/transport/transport.dart';
import 'package:grpc/grpc.dart';
import 'package:protobuf/protobuf.dart';
import 'package:test/test.dart';

import '../../../firebase_core/_firebase_transport_grpc_dart/test/support/raw_h2_server.dart';

const ConnectorConfig connector = ConnectorConfig(
  location: 'us-central1',
  serviceId: 'grpc-depth',
  connector: 'tests',
);

int _appCount = 0;

FirebaseApp _newApp() => FirebaseApp.withOptions(
  const FirebaseOptions(
    apiKey: 'fake-api-key',
    appId: '1:1234567890:web:grpcdepth',
    projectId: 'demo-grpc-depth',
  ),
  name: 'grpc-depth-test-${_appCount++}',
);

/// A `data` struct of data depth [depth]: [depth] maps nested under the key `a`, the innermost
/// holding `{'leaf': 1}`.
pb.Struct nestedStruct(int depth) {
  pb.Struct struct = pb.Struct(
    fields: <MapEntry<String, pb.Value>>[
      MapEntry<String, pb.Value>('leaf', pb.Value(numberValue: 1)),
    ],
  );
  for (int level = 1; level < depth; level++) {
    struct = pb.Struct(
      fields: <MapEntry<String, pb.Value>>[
        MapEntry<String, pb.Value>('a', pb.Value(structValue: struct)),
      ],
    );
  }
  return struct;
}

/// The innermost map of [data], following the key `a`; each map on the way must hold only `a`.
Object? innermost(Map<String, Object?> data) {
  Map<String, Object?> map = data;
  while (map.containsKey('a')) {
    expect(map.keys, <String>['a']);
    map = map['a']! as Map<String, Object?>;
  }
  return map;
}

/// The data depth of [value]: 1 for a flat map, plus one per nested map or list.
int depthOf(Object? value) {
  if (value is Map<String, Object?>) {
    int deepest = 0;
    for (final Object? child in value.values) {
      final int depth = depthOf(child);
      deepest = depth > deepest ? depth : deepest;
    }
    return deepest + 1;
  }
  if (value is List<Object?>) {
    int deepest = 0;
    for (final Object? child in value) {
      final int depth = depthOf(child);
      deepest = depth > deepest ? depth : deepest;
    }
    return deepest + 1;
  }
  return 0;
}

/// `ConnectorService` answering the operation `depth-N` (query or mutation) with a response
/// whose data has depth N.
final class _DepthService extends Service {
  _DepthService() {
    $addMethod(
      ServiceMethod<pb.ExecuteQueryRequest, List<int>>(
        'ExecuteQuery',
        (ServiceCall call, Future<pb.ExecuteQueryRequest> request) async* {
          final pb.ExecuteQueryRequest query = await request;
          yield pb.ExecuteQueryResponse(
            data: nestedStruct(_depthOf(query.operationName)),
          ).writeToBuffer();
        },
        false,
        true,
        pb.ExecuteQueryRequest.fromBuffer,
        (List<int> bytes) => bytes,
      ),
    );
    $addMethod(
      ServiceMethod<pb.ExecuteMutationRequest, List<int>>(
        'ExecuteMutation',
        (ServiceCall call, Future<pb.ExecuteMutationRequest> request) async* {
          final pb.ExecuteMutationRequest mutation = await request;
          yield pb.ExecuteMutationResponse(
            data: nestedStruct(_depthOf(mutation.operationName)),
          ).writeToBuffer();
        },
        false,
        true,
        pb.ExecuteMutationRequest.fromBuffer,
        (List<int> bytes) => bytes,
      ),
    );
  }

  static int _depthOf(String operationName) =>
      int.parse(operationName.substring('depth-'.length));

  @override
  String get $name => 'google.firebase.dataconnect.v1.ConnectorService';
}

Matcher _failure(String code) => isA<DataConnectException>()
    .having((DataConnectException e) => e.code, 'code', code)
    .having(
      (DataConnectException e) => e.serverMessage,
      'serverMessage',
      isNull,
    )
    .having((DataConnectException e) => e.cause, 'cause', isNull);

void main() {
  final List<DataConnect> instances = <DataConnect>[];

  tearDown(() async {
    for (final DataConnect instance in instances) {
      await instance.close();
    }
    instances.clear();
  });

  DataConnect connect(int port) {
    final DataConnect instance = DataConnect(
      _newApp(),
      connector: connector,
      emulator: DataConnectEmulator.parse('127.0.0.1:$port'),
      requestTimeout: const Duration(seconds: 30),
    );
    instances.add(instance);
    return instance;
  }

  group('the response parser', () {
    test('depth 100 parses with the recursion limit 310', () {
      expect(protobufRecursionLimit, 310);
      final List<int> bytes = pb.ExecuteQueryResponse(
        data: nestedStruct(100),
      ).writeToBuffer();

      final pb.ExecuteQueryResponse response = parseExecuteQueryResponse(bytes);

      expect(response.hasData(), isTrue);
    });

    test('control: the default reading (newResponse()..mergeFromBuffer) '
        'refuses depth 100', () {
      final List<int> bytes = pb.ExecuteQueryResponse(
        data: nestedStruct(100),
      ).writeToBuffer();

      expect(
        () => pb.ExecuteQueryResponse()..mergeFromBuffer(bytes),
        throwsA(isA<InvalidProtocolBufferException>()),
      );
    });

    test('the mutation parser reads depth 100 too', () {
      final List<int> bytes = pb.ExecuteMutationResponse(
        data: nestedStruct(100),
      ).writeToBuffer();

      expect(parseExecuteMutationResponse(bytes).hasData(), isTrue);
    });

    test('more than 16 MiB is refused by the parser as a fallback', () {
      expect(
        () => parseExecuteQueryResponse(
          List<int>.filled(maxResponseBytes + 1, 0),
        ),
        throwsFormatException,
      );
    });
  });

  group('over gRPC', () {
    late Server server;

    setUp(() async {
      server = Server.create(services: <Service>[_DepthService()]);
      await server.serve(address: InternetAddress.loopbackIPv4, port: 0);
    });

    tearDown(() async {
      await server.shutdown();
    });

    test('RpcMethod.decode is used, not newResponse: a query of depth 100 '
        'returns its data', () async {
      // The default reading refuses depth 100 (control above), which would end the call
      // invalid-response; only the method's decode with the limit 310 reads it.
      final Map<String, Object?> data = await connect(
        server.port!,
      ).executeQuery('depth-100');

      expect(depthOf(data), 100);
      expect(innermost(data), <String, Object?>{'leaf': 1});
    });

    test('a mutation of depth 100 returns its data', () async {
      final Map<String, Object?> data = await connect(
        server.port!,
      ).executeMutation('depth-100');

      expect(depthOf(data), 100);
      expect(innermost(data), <String, Object?>{'leaf': 1});
    });

    test('depth 101 is refused by the value rules: invalid-response', () async {
      await expectLater(
        connect(server.port!).executeQuery('depth-101'),
        throwsA(_failure('invalid-response')),
      );
    });

    test('a mutation of depth 101 is invalid-response', () async {
      await expectLater(
        connect(server.port!).executeMutation('depth-101'),
        throwsA(_failure('invalid-response')),
      );
    });
  });

  group('a message announcing 16 MiB + 1', () {
    late RawH2Server server;

    tearDown(() async {
      await server.close();
    });

    test(
      'is refused before allocation: a server sending only the 5-byte '
      'prefix gives invalid-response, without waiting for the deadline',
      () async {
        // The server never sends the message and keeps the stream open; a client that buffered
        // the announced length would wait until its 30 s deadline.
        server = await RawH2Server.start((RawStream stream) {
          stream
            ..sendHeaders()
            ..sendData(grpcPrefix(maxResponseBytes + 1));
        });

        await expectLater(
          connect(
            server.port,
          ).executeQuery('big').timeout(const Duration(seconds: 10)),
          throwsA(_failure('invalid-response')),
        );
      },
    );

    test('a message of exactly 16 MiB is let through to the parser', () async {
      // Announced at the limit, the message is not refused by the prefix check: the call then
      // waits for its bytes, and ends at the deadline instead of invalid-response.
      server = await RawH2Server.start((RawStream stream) {
        stream
          ..sendHeaders()
          ..sendData(grpcPrefix(maxResponseBytes));
      });
      final DataConnect instance = DataConnect(
        _newApp(),
        connector: connector,
        emulator: DataConnectEmulator.parse('127.0.0.1:${server.port}'),
        requestTimeout: const Duration(seconds: 1),
      );
      instances.add(instance);

      await expectLater(
        instance.executeQuery('big'),
        throwsA(_failure('deadline-exceeded')),
      );
    });
  });
}

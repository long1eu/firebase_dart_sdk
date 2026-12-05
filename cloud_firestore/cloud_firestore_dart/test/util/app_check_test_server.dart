// An in-process gRPC Firestore server for the App Check tests: it records the metadata of every call and answers just
// enough for the real client to work. A listen stream stays open (without responses) until the client closes it, a
// write stream acknowledges the handshake and each write, an aggregation answers 0 for each alias and a batch get
// answers that each document is missing. Every other method is refused with PERMISSION_DENIED. A test can refuse any call with [AppCheckTestServer.refuse].

import 'dart:async';

import 'package:cloud_firestore_dart/src/proto/google/firestore/v1/firestore.pbgrpc.dart'
    show FirestoreServiceBase;
import 'package:cloud_firestore_dart/src/proto/google/firestore/v1/index.dart'
    as proto;
import 'package:cloud_firestore_dart/src/proto/google/protobuf/index.dart'
    as protobuf;
import 'package:fixnum/fixnum.dart';
import 'package:grpc/grpc.dart';

/// One call the server received: the method (`Listen`, `Write`, `RunAggregationQuery`, ...) and its metadata.
class ServerCall {
  ServerCall(this.method, this.metadata);

  final String method;
  final Map<String, String> metadata;

  /// The App Check header, or null when the call had none.
  String? get appCheck => metadata['x-firebase-appcheck'];

  @override
  String toString() => '$method(appCheck: $appCheck)';
}

class AppCheckTestServer {
  AppCheckTestServer._(this._server);

  final Server _server;

  /// Uncaught errors of the server other than the known race above; [shutdown] fails when there are any.
  final List<Object> serverErrors = <Object>[];

  /// Every call received, in order.
  final List<ServerCall> calls = <ServerCall>[];

  /// Called with each call before it is served; an error returned refuses the call with it.
  GrpcError? Function(ServerCall call)? refuse;

  /// The port on 127.0.0.1.
  int get port => _server.port!;

  /// The calls of [method].
  List<ServerCall> callsOf(String method) =>
      calls.where((ServerCall c) => c.method == method).toList();

  static Future<AppCheckTestServer> start() async {
    late final AppCheckTestServer server;
    server = AppCheckTestServer._(
      Server.create(
        services: <Service>[_Service()],
        interceptors: <Interceptor>[
          (ServiceCall call, ServiceMethod<dynamic, dynamic> method) {
            final ServerCall recorded = ServerCall(
              method.name,
              Map<String, String>.of(call.clientMetadata!),
            );
            server.calls.add(recorded);
            return server.refuse?.call(recorded);
          },
        ],
      ),
    );
    // As in credentials_proxy.dart: the gRPC server of package:grpc adds the next message of a client stream after the
    // client closed the connection ("Cannot add event after closing", uncaught, in the zone of `serve`). Only that
    // error is ignored; the others are kept in [serverErrors].
    final Completer<void> serving = Completer<void>();
    unawaited(
      runZonedGuarded(
        () => server._server
            .serve(address: '127.0.0.1', port: 0)
            .then(serving.complete, onError: serving.completeError),
        (Object error, StackTrace stackTrace) {
          if (error is StateError &&
              error.message == 'Cannot add event after closing') {
            return;
          }
          server.serverErrors.add(error);
        },
      ),
    );
    await serving.future;
    return server;
  }

  Future<void> shutdown() async {
    await _server.shutdown();
    if (serverErrors.isNotEmpty) {
      throw StateError('The test server failed: $serverErrors');
    }
  }
}

class _Service extends FirestoreServiceBase {
  @override
  Stream<proto.ListenResponse> listen(
    ServiceCall call,
    Stream<proto.ListenRequest> request,
  ) async* {
    await for (final proto.ListenRequest _ in request) {}
  }

  @override
  Stream<proto.WriteResponse> write(
    ServiceCall call,
    Stream<proto.WriteRequest> request,
  ) async* {
    int token = 0;
    await for (final proto.WriteRequest r in request) {
      token++;
      yield proto.WriteResponse()
        ..streamToken = <int>[token]
        ..commitTime = (protobuf.Timestamp()..seconds = Int64(token))
        ..writeResults.addAll(<proto.WriteResult>[
          for (final proto.Write _ in r.writes)
            proto.WriteResult()
              ..updateTime = (protobuf.Timestamp()..seconds = Int64(token)),
        ]);
    }
  }

  @override
  Stream<proto.RunAggregationQueryResponse> runAggregationQuery(
    ServiceCall call,
    proto.RunAggregationQueryRequest request,
  ) async* {
    yield proto.RunAggregationQueryResponse()
      ..readTime = (protobuf.Timestamp()..seconds = Int64(1))
      ..result = proto.AggregationResult(
        aggregateFields: <String, proto.Value>{
          for (final proto.StructuredAggregationQuery_Aggregation a
              in request.structuredAggregationQuery.aggregations)
            a.alias: proto.Value()..integerValue = Int64.ZERO,
        }.entries,
      );
  }

  @override
  Stream<proto.BatchGetDocumentsResponse> batchGetDocuments(
    ServiceCall call,
    proto.BatchGetDocumentsRequest request,
  ) async* {
    for (final String name in request.documents) {
      yield proto.BatchGetDocumentsResponse()
        ..missing = name
        ..readTime = (protobuf.Timestamp()..seconds = Int64(1));
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw const GrpcError.permissionDenied('rejected by the test server');
}

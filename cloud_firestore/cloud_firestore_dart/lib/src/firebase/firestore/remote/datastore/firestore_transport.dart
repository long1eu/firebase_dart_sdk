// The seam between the Firestore client and the wire. The native transport
// speaks gRPC over HTTP/2 (grpc_transport.dart); other platforms plug in their
// own implementation through transport_factory.dart.

import 'dart:async';

import 'package:async/async.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/grpc_status.dart';
import 'package:cloud_firestore_dart/src/proto/index.dart' as proto;
import 'package:protobuf/protobuf.dart';
import 'package:protobuf/well_known_types/google/protobuf/empty.pb.dart';

/// Describes one RPC of the `google.firestore.v1.Firestore` service.
class FirestoreRpc<Req extends GeneratedMessage, Res extends GeneratedMessage> {
  const FirestoreRpc._(
    this.name,
    this.newResponse, {
    this.clientStreaming = false,
  });

  /// The method name, for example `Commit`.
  final String name;

  /// Creates an empty response message, to decode into.
  final Res Function() newResponse;

  /// Whether the client sends more than one request (Listen and Write).
  final bool clientStreaming;

  /// The gRPC path of the method.
  String get path => '/google.firestore.v1.Firestore/$name';

  /// The unary-request, server-streaming `BatchGetDocuments` RPC: reads several documents by name.
  static const FirestoreRpc<
    proto.BatchGetDocumentsRequest,
    proto.BatchGetDocumentsResponse
  >
  batchGetDocuments =
      FirestoreRpc<
        proto.BatchGetDocumentsRequest,
        proto.BatchGetDocumentsResponse
      >._('BatchGetDocuments', proto.BatchGetDocumentsResponse.create);

  /// The server-streaming `RunQuery` RPC: runs a structured query and streams the matching
  /// documents.
  static const FirestoreRpc<proto.RunQueryRequest, proto.RunQueryResponse>
  runQuery = FirestoreRpc<proto.RunQueryRequest, proto.RunQueryResponse>._(
    'RunQuery',
    proto.RunQueryResponse.create,
  );

  /// The server-streaming `RunAggregationQuery` RPC: runs a count, sum or average over a query.
  static const FirestoreRpc<
    proto.RunAggregationQueryRequest,
    proto.RunAggregationQueryResponse
  >
  runAggregationQuery =
      FirestoreRpc<
        proto.RunAggregationQueryRequest,
        proto.RunAggregationQueryResponse
      >._('RunAggregationQuery', proto.RunAggregationQueryResponse.create);

  /// The server-streaming `ExecutePipeline` RPC: runs a pipeline and streams its results.
  static const FirestoreRpc<
    proto.ExecutePipelineRequest,
    proto.ExecutePipelineResponse
  >
  executePipeline =
      FirestoreRpc<
        proto.ExecutePipelineRequest,
        proto.ExecutePipelineResponse
      >._('ExecutePipeline', proto.ExecutePipelineResponse.create);

  /// The unary `BeginTransaction` RPC: starts a read-write or read-only transaction and returns its
  /// id.
  static const FirestoreRpc<
    proto.BeginTransactionRequest,
    proto.BeginTransactionResponse
  >
  beginTransaction =
      FirestoreRpc<
        proto.BeginTransactionRequest,
        proto.BeginTransactionResponse
      >._('BeginTransaction', proto.BeginTransactionResponse.create);

  /// The unary `Rollback` RPC: abandons a transaction, returning nothing.
  static const FirestoreRpc<proto.RollbackRequest, Empty> rollback =
      FirestoreRpc<proto.RollbackRequest, Empty>._('Rollback', Empty.new);

  /// The unary `Commit` RPC: applies writes, optionally within a transaction.
  static const FirestoreRpc<proto.CommitRequest, proto.CommitResponse> commit =
      FirestoreRpc<proto.CommitRequest, proto.CommitResponse>._(
        'Commit',
        proto.CommitResponse.create,
      );

  /// The bidirectional `Listen` RPC behind the watch stream: the client sends targets to add or
  /// remove and receives watch changes.
  static const FirestoreRpc<proto.ListenRequest, proto.ListenResponse> listen =
      FirestoreRpc<proto.ListenRequest, proto.ListenResponse>._(
        'Listen',
        proto.ListenResponse.create,
        clientStreaming: true,
      );

  /// The bidirectional `Write` RPC behind the write stream: the client sends mutation batches and
  /// receives their results.
  static const FirestoreRpc<proto.WriteRequest, proto.WriteResponse> write =
      FirestoreRpc<proto.WriteRequest, proto.WriteResponse>._(
        'Write',
        proto.WriteResponse.create,
        clientStreaming: true,
      );
}

/// Sends the RPCs of the Firestore service to the backend.
///
/// Failures are reported as [GrpcError]s on the returned stream, whatever the
/// wire protocol is.
abstract class FirestoreTransport {
  /// Starts [rpc]. The call is returned right away, without waiting for a
  /// connection: [requests] are buffered until it is up, and a failed
  /// connection is an error on the returned stream.
  ///
  /// [options] are merged over the default options of the transport (which
  /// carry the credentials).
  ResponseStream<Res> startCall<
    Req extends GeneratedMessage,
    Res extends GeneratedMessage
  >(FirestoreRpc<Req, Res> rpc, Stream<Req> requests, {CallOptions? options});

  /// Terminates the transport. All open calls are terminated immediately, and
  /// no further calls may be made.
  Future<void> shutdown();
}

/// A gRPC response producing a stream of values.
class ResponseStream<R> extends DelegatingStream<R> implements Response {
  /// Wraps the response stream of a call. [response] provides the values, [_response] the headers
  /// and the cancel; [connected] is the optional connection signal, see [ResponseStream.connected].
  ResponseStream(this._response, Stream<R> response, {this.connected})
    : super(response);

  final Response _response;

  /// Completes when the transport has a connection to the backend for this
  /// call, before any message arrives (the WebChannel handshake). Null when
  /// the transport has no such signal (gRPC): the first message then marks
  /// the connection, as in the JS SDK, where the gRPC connection emulates the
  /// `onConnected` event of WebChannel on its first message.
  final Future<void>? connected;

  @override
  Future<Map<String, String>> get headers => _response.headers;

  @override
  Future<Map<String, String>> get trailers => _response.trailers;

  @override
  Future<void> cancel() => _response.cancel();
}

/// A gRPC response producing a single value.
class ResponseFuture<R> extends DelegatingFuture<R> implements Response {
  /// Wraps the pending value of a call, with [_response] providing the headers, trailers and
  /// cancel.
  ResponseFuture(this._response, Future<R> future) : super(future);

  final Response _response;

  @override
  Future<Map<String, String>> get headers => _response.headers;

  @override
  Future<Map<String, String>> get trailers => _response.trailers;

  @override
  Future<void> cancel() => _response.cancel();
}

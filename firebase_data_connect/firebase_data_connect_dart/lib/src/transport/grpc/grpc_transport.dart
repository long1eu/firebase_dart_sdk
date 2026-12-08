import 'dart:io';

import 'package:_firebase_transport_dart/_firebase_transport_dart.dart';
import 'package:_firebase_transport_grpc_dart/_firebase_transport_grpc_dart.dart';
import 'package:firebase_data_connect_dart/src/errors.dart';
import 'package:firebase_data_connect_dart/src/proto/google/protobuf/index.dart'
    as pb;
import 'package:firebase_data_connect_dart/src/proto/index.dart' as pb;
import 'package:firebase_data_connect_dart/src/transport/grpc/response_parser.dart';
import 'package:firebase_data_connect_dart/src/transport/grpc/struct_codec.dart';
import 'package:firebase_data_connect_dart/src/transport/transport.dart';
import 'package:grpc/grpc.dart';
import 'package:meta/meta.dart';
import 'package:protobuf/protobuf.dart';

const RpcMethod<pb.ExecuteQueryRequest, pb.ExecuteQueryResponse> _executeQuery =
    RpcMethod<pb.ExecuteQueryRequest, pb.ExecuteQueryResponse>(
      '/google.firebase.dataconnect.v1.ConnectorService/ExecuteQuery',
      pb.ExecuteQueryResponse.new,
      decode: parseExecuteQueryResponse,
    );

const RpcMethod<pb.ExecuteMutationRequest, pb.ExecuteMutationResponse>
_executeMutation =
    RpcMethod<pb.ExecuteMutationRequest, pb.ExecuteMutationResponse>(
      '/google.firebase.dataconnect.v1.ConnectorService/ExecuteMutation',
      pb.ExecuteMutationResponse.new,
      decode: parseExecuteMutationResponse,
    );

/// The transport of the VM: unary gRPC calls of `ConnectorService`.
final class GrpcTransport implements OperationTransport {
  /// A transport for the target of `config`, on a [GrpcCaller] it creates, or on [caller] in tests.
  ///
  /// The channel connects to `config.host` and `config.port`, over TLS when `config.secure`, and
  /// limits every response message to 16 MiB.
  GrpcTransport(this._config, {@visibleForTesting GrpcCaller? caller})
    : _caller =
          caller ??
          GrpcCaller(
            GrpcTarget(
              host: _config.host,
              port: _config.port,
              secure: _config.secure,
            ),
            options: const GrpcChannelOptions(
              maxInboundMessageBytes: maxResponseBytes,
            ),
          );

  final TransportConfig _config;
  final GrpcCaller _caller;
  bool _closed = false;

  /// The origin of the channel's target, for every kind.
  @override
  Uri tokenUrl(OperationKind kind) => _caller.target.origin;

  @override
  Future<WireResult> execute(
    OperationKind kind,
    String operationName,
    Map<String, Object?>? variables,
    RequestTokens tokens, {
    required Duration timeout,
  }) async {
    if (_closed) {
      return WireFailure(RpcStatus.cancelled);
    }
    final Map<String, String> headers = _headers();
    final pb.Struct? encoded = variables == null
        ? null
        : encodeStruct(variables);
    final String name = _config.connectorResourceName;
    return _receive(
      () => switch (kind) {
        OperationKind.query => _start(
          _executeQuery,
          pb.ExecuteQueryRequest(
            name: name,
            operationName: operationName,
            variables: encoded,
          ),
          headers,
          tokens,
          timeout,
        ),
        OperationKind.mutation => _start(
          _executeMutation,
          pb.ExecuteMutationRequest(
            name: name,
            operationName: operationName,
            variables: encoded,
          ),
          headers,
          tokens,
          timeout,
        ),
      },
    );
  }

  /// Starts a unary call of [method]: a one-element request stream.
  ///
  /// The [StateError] of tokens fetched for another origin or used before is a defect and is not
  /// caught by [_receive].
  ResponseStream<Res>
  _start<Req extends GeneratedMessage, Res extends GeneratedMessage>(
    RpcMethod<Req, Res> method,
    Req request,
    Map<String, String> headers,
    RequestTokens tokens,
    Duration timeout,
  ) {
    return _caller.startCall(
      method,
      Stream<Req>.value(request),
      tokens: tokens,
      auth: AuthHeaderStyle.firebaseAuthToken,
      headers: headers,
      timeout: timeout,
    );
  }

  /// The metadata, in its order; the token headers are added by [GrpcCaller].
  ///
  /// Throws the [StateError] or [ArgumentError] of [TransportConfig.checkedAppId].
  Map<String, String> _headers() {
    return <String, String>{
      'x-goog-request-params': 'location=${_config.location}&frontend=data',
      'x-firebase-sqlconnect-affinity':
          '${_config.projectId}${_config.serviceId}',
      'x-goog-api-client': _config.apiClient(
        extra: <String>['grpc/$grpcVersion'],
      ),
      'x-client-version': _config.clientVersion,
      'x-firebase-gmpid': _config.checkedAppId(),
    };
  }

  /// Starts the call with [start], waits for its one response and turns it, or the failure, into
  /// a [WireResult].
  Future<WireResult> _receive(
    ResponseStream<GeneratedMessage> Function() start,
  ) async {
    try {
      GeneratedMessage? response;
      await for (final GeneratedMessage message in start()) {
        if (response != null) {
          return WireFailure(RpcStatus.internal);
        }
        response = message;
      }
      if (response == null) {
        return WireFailure(RpcStatus.internal);
      }
      return _toWire(response);
    } on InboundLimitExceeded {
      return _closed
          ? WireFailure(RpcStatus.cancelled)
          : WireFailure(RpcStatus.internal, invalidResponse: true);
    } on GrpcError catch (error) {
      return _failureOf(error);
    } on IOException {
      return WireFailure(_closed ? RpcStatus.cancelled : RpcStatus.unavailable);
    }
  }

  WireResult _toWire(GeneratedMessage response) {
    if (response is pb.ExecuteQueryResponse) {
      return _decode(
        response.hasData() ? response.data : null,
        response.errors,
        response.hasExtensions() ? response.extensions : null,
      );
    }
    if (response is pb.ExecuteMutationResponse) {
      return _decode(
        response.hasData() ? response.data : null,
        response.errors,
      );
    }
    return WireFailure(RpcStatus.internal);
  }

  /// Decodes a response's [data] and [errors], and the entity ids of a query's [extensions]; a
  /// value the value rules refuse is `invalid-response`. A mutation's extensions are not read
  /// (docs/data_connect_entity_cache.md, section 3).
  WireResult _decode(
    pb.Struct? data,
    List<pb.GraphqlError> errors, [
    pb.GraphqlResponseExtensions? extensions,
  ]) {
    try {
      final ({List<EntityIdsAtPath> entries, bool malformed}) ids =
          extensions == null
          ? (entries: const <EntityIdsAtPath>[], malformed: false)
          : decodeEntityIds(extensions);
      return WireResponse(
        data: data == null ? null : decodeStruct(data),
        errors: <GraphqlError>[
          for (final pb.GraphqlError error in errors) decodeGraphqlError(error),
        ],
        entityIds: ids.entries,
        entityIdsMalformed: ids.malformed,
      );
    } on FormatException {
      return WireFailure(RpcStatus.internal, invalidResponse: true);
    }
  }

  /// A status the server sent keeps its sanitized message; a failure `package:grpc` made
  /// itself (connection, deadline, cancel) keeps nothing of its text, which can name the host (see
  /// [isFromServer]).
  ///
  /// An `UNKNOWN` that `package:grpc` made itself is `unavailable`: grpc 5.2.0 wraps the error of a
  /// connection lost mid-call (a keepalive timeout, a reset socket) in `GrpcError.unknown`
  /// (`ClientCall._onResponseError`). An `UNKNOWN` the server sent stays `unknown` (departure 15 of
  /// docs/data_connect_decisions.md).
  WireFailure _failureOf(GrpcError error) {
    if (_closed) {
      return WireFailure(RpcStatus.cancelled);
    }
    if (isParseFailure(error)) {
      return WireFailure(RpcStatus.internal, invalidResponse: true);
    }
    final bool fromServer = isFromServer(error);
    if (error.code == StatusCode.unknown && !fromServer) {
      return WireFailure(RpcStatus.unavailable);
    }
    final String? message = error.message;
    return WireFailure(
      rpcStatusOfGrpcError(error),
      serverMessage: fromServer && message != null
          ? sanitizeServerText(message)
          : null,
    );
  }

  /// Shuts the channel down; calls in flight end `cancelled`.
  @override
  Future<void> close() async {
    if (_closed) {
      return;
    }
    _closed = true;
    await _caller.shutdown();
  }
}

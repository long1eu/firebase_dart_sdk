/// Raw requests: what the service answers before the client reads it. Nothing here prints.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:_firebase_transport_dart/_firebase_transport_dart.dart';
import 'package:_firebase_transport_grpc_dart/_firebase_transport_grpc_dart.dart';
import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';
import 'package:firebase_data_connect_dart/src/proto/google/protobuf/index.dart'
    as pb;
import 'package:firebase_data_connect_dart/src/proto/index.dart' as pb;
import 'package:firebase_data_connect_dart/src/transport/grpc/response_parser.dart';
import 'package:firebase_data_connect_dart/src/transport/grpc/struct_codec.dart';
import 'package:firebase_data_connect_dart/src/transport/rest/rest_decode.dart';
import 'package:firebase_data_connect_dart/src/transport/transport.dart';
import 'package:firebase_data_connect_dart/src/version.dart';
import 'package:grpc/grpc.dart';
import 'package:http/http.dart' as http;
import 'package:protobuf/protobuf.dart';

const Duration _timeout = Duration(seconds: 30);

/// The two transports.
enum Via {
  grpc('gRPC'),
  rest('REST');

  const Via(this.label);

  final String label;
}

/// One answer of the service.
class Answer {
  const Answer({
    required this.via,
    required this.result,
    this.httpStatus,
    this.body,
    this.extensions,
    this.unreachable = false,
  });

  final Via via;

  /// The answer as the client's own decoders read it.
  final WireResult result;

  /// REST only.
  final int? httpStatus;

  /// The body as it came, REST only. Not to be printed unredacted.
  final String? body;

  /// `extensions` as JSON.
  final Object? extensions;

  /// Whether no answer came at all.
  final bool unreachable;

  WireResponse? get response {
    final WireResult r = result;
    return r is WireResponse ? r : null;
  }

  Map<String, Object?>? get data => response?.data;

  List<GraphqlError> get errors => response?.errors ?? const <GraphqlError>[];

  bool get ok => data != null && errors.isEmpty;

  /// The status name: `ok`, `graphql-error/<CODE>` or the status of the failure.
  String get code {
    switch (result) {
      case final WireFailure failure:
        return failure.invalidResponse
            ? 'invalid-response'
            : failure.status.firebaseCode;
      case final WireResponse response:
        return response.errors.isEmpty
            ? 'ok'
            : 'graphql-error/${response.errors.first.extensions['code'] ?? 'no code'}';
    }
  }

  String get status => httpStatus == null ? code : '$code (HTTP $httpStatus)';
}

/// Where the kit sends its requests, and as which app.
class Endpoint {
  Endpoint({
    required this.host,
    required this.port,
    required this.secure,
    required this.projectId,
    required this.appId,
    required this.apiKey,
  });

  final String host;
  final int port;
  final bool secure;
  final String projectId;
  final String appId;
  final String apiKey;

  Uri get origin =>
      Uri(scheme: secure ? 'https' : 'http', host: host, port: port);

  /// The headers of a gRPC call, as `GrpcTransport` sends them.
  Map<String, String> grpcHeaders(ConnectorConfig connector) =>
      <String, String>{
        'x-goog-request-params': 'location=${connector.location}&frontend=data',
        'x-firebase-sqlconnect-affinity': '$projectId${connector.serviceId}',
        'x-goog-api-client': apiClientHeader(
          sdkVersion: packageVersion,
          extra: <String>['grpc/$grpcVersion'],
        ),
        'x-client-version': 'dart/$packageVersion',
        'x-firebase-gmpid': appId,
      };
}

class _RawClient extends Client {
  _RawClient(super.channel);

  static ClientMethod<List<int>, List<int>> _method(String name) =>
      ClientMethod<List<int>, List<int>>(
        '/google.firebase.dataconnect.v1.$name',
        (List<int> bytes) => bytes,
        (List<int> bytes) => bytes,
      );

  ResponseFuture<List<int>> unary(
    String name,
    List<int> request,
    Map<String, String> metadata,
  ) => $createUnaryCall(
    _method(name),
    request,
    options: CallOptions(metadata: metadata, timeout: _timeout),
  );

  ResponseStream<List<int>> connect(
    Stream<List<int>> requests,
    Map<String, String> metadata,
  ) => $createStreamingCall(
    _method('ConnectorStreamService/Connect'),
    requests,
    options: CallOptions(metadata: metadata),
  );
}

/// Sends raw requests to one [Endpoint].
class Wire {
  Wire(this.endpoint);

  final Endpoint endpoint;
  final http.Client _http = http.Client();
  late final _channel = createGrpcChannel(
    GrpcTarget(
      host: endpoint.host,
      port: endpoint.port,
      secure: endpoint.secure,
    ),
    const GrpcChannelOptions(maxInboundMessageBytes: maxResponseBytes),
  );
  late final _RawClient _grpc = _RawClient(_channel);

  /// Runs [operation] of [connector] over [via], as the user of [token] (nobody when it is null).
  /// [without] leaves headers out, [extra] adds some; [key] is false for REST without `?key=`.
  Future<Answer> run(
    Via via,
    ConnectorConfig connector,
    String operation,
    Map<String, Object?> variables, {
    bool mutation = false,
    String? token,
    Set<String> without = const <String>{},
    Map<String, String> extra = const <String, String>{},
    bool key = true,
  }) => switch (via) {
    Via.grpc => _runGrpc(
      connector,
      operation,
      variables,
      mutation: mutation,
      headers: <String, String>{
        ...endpoint.grpcHeaders(connector),
        'x-firebase-auth-token': ?token,
        ...extra,
      }..removeWhere((String name, String _) => without.contains(name)),
    ),
    Via.rest => _runRest(
      connector,
      operation,
      variables,
      mutation: mutation,
      headers: <String, String>{
        'content-type': 'application/json',
        'x-goog-api-client': apiClientHeader(sdkVersion: packageVersion),
        'x-client-version': 'dart/$packageVersion',
        'x-firebase-gmpid': endpoint.appId,
        'x-firebase-auth-token': ?token,
        ...extra,
      }..removeWhere((String name, String _) => without.contains(name)),
      key: key,
    ),
  };

  Uri restUrl(ConnectorConfig connector, {required bool mutation}) =>
      endpoint.origin.replace(
        pathSegments: <String>[
          'v1',
          ...'${connector.resourceName(endpoint.projectId)}:'
                  '${mutation ? 'executeMutation' : 'executeQuery'}'
              .split('/'),
        ],
      );

  Future<Answer> _runRest(
    ConnectorConfig connector,
    String operation,
    Map<String, Object?> variables, {
    required bool mutation,
    required Map<String, String> headers,
    required bool key,
  }) async {
    Uri url = restUrl(connector, mutation: mutation);
    if (key) {
      url = url.replace(
        queryParameters: <String, String>{'key': endpoint.apiKey},
      );
    }
    final http.Request request = http.Request('POST', url)
      ..followRedirects = false
      ..headers.addAll(headers)
      ..bodyBytes = utf8.encode(
        jsonEncode(<String, Object?>{
          'name': connector.resourceName(endpoint.projectId),
          'operationName': operation,
          'variables': variables,
        }),
      );
    try {
      final http.StreamedResponse streamed = await _http
          .send(request)
          .timeout(_timeout);
      final Uint8List bytes = await streamed.stream.toBytes().timeout(_timeout);
      final int status = streamed.statusCode;
      final bool success = status >= 200 && status < 300;
      return Answer(
        via: Via.rest,
        result: success
            ? decodeSuccessBody(bytes)
            : decodeErrorBody(status, bytes),
        httpStatus: status,
        body: decodeUtf8Lenient(bytes),
        extensions: success ? _extensionsOf(bytes) : null,
      );
    } on TimeoutException {
      return const Answer(
        via: Via.rest,
        result: WireFailure(RpcStatus.deadlineExceeded),
        unreachable: true,
      );
    } on Exception {
      // The text of the error is dropped: it can hold the URL, and with it the key.
      return const Answer(
        via: Via.rest,
        result: WireFailure(RpcStatus.unavailable),
        unreachable: true,
      );
    }
  }

  static Object? _extensionsOf(Uint8List bytes) {
    try {
      final Object? json = jsonDecode(decodeUtf8Lenient(bytes));
      return json is Map<String, Object?> ? json['extensions'] : null;
    } on FormatException {
      return null;
    }
  }

  Future<Answer> _runGrpc(
    ConnectorConfig connector,
    String operation,
    Map<String, Object?> variables, {
    required bool mutation,
    required Map<String, String> headers,
  }) async {
    final String name = connector.resourceName(endpoint.projectId);
    final pb.Struct encoded = encodeStruct(variables);
    try {
      if (mutation) {
        final pb.ExecuteMutationResponse response =
            parseExecuteMutationResponse(
              await _grpc.unary(
                'ConnectorService/ExecuteMutation',
                pb.ExecuteMutationRequest(
                  name: name,
                  operationName: operation,
                  variables: encoded,
                ).writeToBuffer(),
                headers,
              ),
            );
        return grpcAnswer(
          response.hasData() ? response.data : null,
          response.errors,
          response.hasExtensions() ? response.extensions : null,
        );
      }
      final pb.ExecuteQueryResponse response = parseExecuteQueryResponse(
        await _grpc.unary(
          'ConnectorService/ExecuteQuery',
          pb.ExecuteQueryRequest(
            name: name,
            operationName: operation,
            variables: encoded,
          ).writeToBuffer(),
          headers,
        ),
      );
      return grpcAnswer(
        response.hasData() ? response.data : null,
        response.errors,
        response.hasExtensions() ? response.extensions : null,
      );
    } on GrpcError catch (error) {
      final bool fromServer = isFromServer(error);
      return Answer(
        via: Via.grpc,
        result: WireFailure(
          rpcStatusOfGrpcError(error),
          serverMessage: fromServer ? error.message : null,
        ),
        unreachable: !fromServer,
      );
    } on Exception {
      return const Answer(
        via: Via.grpc,
        result: WireFailure(RpcStatus.internal, invalidResponse: true),
      );
    }
  }

  /// The gRPC bidirectional stream `ConnectorStreamService/Connect`.
  StreamLink openGrpcStream(ConnectorConfig connector, {String? token}) =>
      _GrpcLink(_grpc, <String, String>{
        ...endpoint.grpcHeaders(connector),
        'x-firebase-auth-token': ?token,
      });

  /// The WebSocket URL forms: what JS builds (`util/url.ts`, `{project}` without `projects/`),
  /// the same with `projects/`, and the form of the service's own HTTP rule.
  Map<String, Uri> socketUrls(ConnectorConfig connector) {
    const String service =
        'ws/google.firebase.dataconnect.v1.ConnectorStreamService';
    final String rest =
        'locations/${connector.location}/services/${connector.serviceId}';
    Uri url(String path) => Uri(
      scheme: endpoint.secure ? 'wss' : 'ws',
      host: endpoint.host,
      port: endpoint.port,
      path: path,
    );
    return <String, Uri>{
      'dot form of JS': url('$service.Connect/${endpoint.projectId}/$rest'),
      'dot form with projects/': url(
        '$service.Connect/projects/${endpoint.projectId}/$rest',
      ),
      'slash form': url('$service/Connect/$rest'),
    };
  }

  Future<StreamLink> openSocket(Uri url) async {
    final HttpClient client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);
    try {
      return _SocketLink(
        await WebSocket.connect(
          '$url',
          customClient: client,
        ).timeout(const Duration(seconds: 15)),
        client,
      );
    } on Object {
      client.close(force: true);
      rethrow;
    }
  }

  /// The status and headers of a CORS preflight for a REST query from [origin].
  Future<(int, Map<String, String>)> preflight(
    ConnectorConfig connector,
    String origin,
  ) async {
    final http.Request
    request = http.Request('OPTIONS', restUrl(connector, mutation: false))
      ..followRedirects = false
      ..headers.addAll(<String, String>{
        'origin': origin,
        'access-control-request-method': 'POST',
        'access-control-request-headers':
            'content-type,x-client-version,x-firebase-appcheck,x-firebase-auth-token,x-firebase-gmpid,x-goog-api-client',
      });
    final http.StreamedResponse response = await _http
        .send(request)
        .timeout(_timeout);
    await response.stream.drain<void>().timeout(_timeout);
    return (response.statusCode, response.headers);
  }

  Future<void> close() async {
    _http.close();
    await _channel.terminate();
  }
}

/// The answer in a gRPC response message; the client's own decoders read it.
Answer grpcAnswer(
  pb.Struct? data,
  List<pb.GraphqlError> errors,
  pb.GraphqlResponseExtensions? extensions,
) {
  WireResult result;
  try {
    final ({List<EntityIdsAtPath> entries, bool malformed}) ids =
        decodeEntityIds(extensions ?? pb.GraphqlResponseExtensions());
    result = WireResponse(
      data: data == null ? null : decodeStruct(data),
      errors: errors.map(decodeGraphqlError).toList(),
      entityIds: ids.entries,
      entityIdsMalformed: ids.malformed,
    );
  } on FormatException {
    result = const WireFailure(RpcStatus.internal, invalidResponse: true);
  }
  return Answer(
    via: Via.grpc,
    result: result,
    extensions: extensions == null ? null : extensionsJson(extensions),
  );
}

/// [extensions] as JSON with the proto3 names, only the fields that were sent; a field this
/// package's copy of the proto does not know is named by its number.
Map<String, Object?> extensionsJson(pb.GraphqlResponseExtensions extensions) {
  Map<String, Object?> unknown(GeneratedMessage message) => <String, Object?>{
    for (final int tag in message.unknownFields.asMap().keys)
      'unknown_field_$tag': true,
  };
  return <String, Object?>{
    'dataConnect': <Object?>[
      for (final pb.DataConnectProperties entry in extensions.dataConnect)
        <String, Object?>{
          if (entry.hasPath())
            'path': <Object?>[
              for (final pb.Value segment in entry.path.values)
                switch (segment.whichKind()) {
                  pb.Value_Kind.stringValue => segment.stringValue,
                  pb.Value_Kind.numberValue =>
                    segment.numberValue == segment.numberValue.roundToDouble()
                        ? segment.numberValue.toInt()
                        : segment.numberValue,
                  _ => null,
                },
            ],
          if (entry.entityId.isNotEmpty) 'entityId': entry.entityId,
          if (entry.entityIds.isNotEmpty)
            'entityIds': <Object?>[...entry.entityIds],
          if (entry.action.value != 0) 'action': entry.action.name,
          if (entry.hasMaxAge())
            'maxAge':
                '${entry.maxAge.seconds.toInt() + entry.maxAge.nanos / 1e9}s',
          ...unknown(entry),
        },
    ],
    ...unknown(extensions),
  };
}

/// One response frame of a stream.
class Frame {
  const Frame({
    this.requestId,
    this.data,
    this.etag = '',
    this.cancelled = false,
    this.errorCount = 0,
    this.extensions,
    this.failure,
    this.failureMessage,
  });

  final String? requestId;
  final Map<String, Object?>? data;
  final String etag;
  final bool cancelled;
  final int errorCount;
  final Object? extensions;

  /// The status name when the frame (or the end of the stream) is a failure.
  final String? failure;

  /// The server's text; redact it before printing.
  final String? failureMessage;
}

/// What a request frame asks for.
enum Ask { subscribe, resume, cancel }

/// An open stream.
abstract class StreamLink {
  final List<Frame> _waiting = <Frame>[];
  Completer<void>? _wake;
  bool ended = false;

  void add(Frame frame) {
    _waiting.add(frame);
    _wake?.complete();
    _wake = null;
  }

  void end() {
    ended = true;
    _wake?.complete();
    _wake = null;
  }

  /// The next frame, or null when none came within [wait] or the stream ended.
  Future<Frame?> next(Duration wait) async {
    if (_waiting.isEmpty && !ended) {
      final Completer<void> wake = _wake = Completer<void>();
      await wake.future.timeout(wait, onTimeout: () => _wake = null);
    }
    return _waiting.isEmpty ? null : _waiting.removeAt(0);
  }

  /// Sends a frame. [name] and [headers] belong to the first one only.
  void send(
    Ask ask, {
    required String requestId,
    String? name,
    Map<String, String> headers = const <String, String>{},
    String? operation,
    Map<String, Object?>? variables,
    String? etag,
  });

  Future<void> close();
}

class _GrpcLink extends StreamLink {
  _GrpcLink(_RawClient client, Map<String, String> metadata) {
    final ResponseStream<List<int>> call = _call = client.connect(
      _requests.stream,
      metadata,
    );
    call.listen(
      (List<int> bytes) => add(decodeStreamResponse(bytes)),
      onError: (Object error) {
        add(
          error is GrpcError
              ? Frame(
                  failure: rpcStatusOfGrpcError(error).firebaseCode,
                  failureMessage: isFromServer(error) ? error.message : null,
                )
              : const Frame(failure: 'unreadable'),
        );
        end();
      },
      onDone: end,
    );
  }

  final StreamController<List<int>> _requests = StreamController<List<int>>();
  late final ResponseStream<List<int>> _call;

  @override
  void send(
    Ask ask, {
    required String requestId,
    String? name,
    Map<String, String> headers = const <String, String>{},
    String? operation,
    Map<String, Object?>? variables,
    String? etag,
  }) => _requests.add(
    encodeStreamRequest(
      ask,
      requestId: requestId,
      name: name,
      operation: operation,
      variables: variables,
      etag: etag,
    ),
  );

  @override
  Future<void> close() async {
    unawaited(_requests.close());
    await _call.cancel();
  }
}

/// The bytes of a `StreamRequest` (`connector_stream_service.proto` of the Android and iOS SDKs;
/// this package has no generated code for it).
List<int> encodeStreamRequest(
  Ask ask, {
  required String requestId,
  String? name,
  String? operation,
  Map<String, Object?>? variables,
  String? etag,
}) {
  final CodedBufferWriter writer = CodedBufferWriter();
  void string(int tag, String? value) {
    if (value != null) {
      writer.writeField(tag, PbFieldType.OS, value);
    }
  }

  string(1, name);
  string(2, requestId);
  final CodedBufferWriter body = CodedBufferWriter();
  if (operation != null) {
    body.writeField(2, PbFieldType.OS, operation);
  }
  if (variables != null) {
    body.writeField(3, PbFieldType.OY, encodeStruct(variables).writeToBuffer());
  }
  writer.writeField(
    switch (ask) {
      Ask.subscribe => 3,
      Ask.resume => 5,
      Ask.cancel => 6,
    },
    PbFieldType.OY,
    body.toBuffer(),
  );
  string(8, etag);
  return writer.toBuffer();
}

/// Reads a `StreamResponse`.
Frame decodeStreamResponse(List<int> bytes) {
  try {
    final UnknownFieldSet fields = UnknownFieldSet();
    final CodedBufferReader reader = CodedBufferReader(bytes);
    fields.mergeFromCodedBufferReader(reader);
    List<int>? last(int tag) {
      final List<List<int>>? all = fields.getField(tag)?.lengthDelimited;
      return all == null || all.isEmpty ? null : all.last;
    }

    final List<int>? data = last(2);
    final List<int>? extensions = last(6);
    return Frame(
      requestId: utf8.decode(last(1) ?? const <int>[]),
      data: data == null ? null : decodeStruct(pb.Struct.fromBuffer(data)),
      etag: utf8.decode(last(4) ?? const <int>[]),
      cancelled: fields.getField(5)?.varints.any((v) => !v.isZero) ?? false,
      errorCount: fields.getField(3)?.lengthDelimited.length ?? 0,
      extensions: extensions == null
          ? null
          : extensionsJson(pb.GraphqlResponseExtensions.fromBuffer(extensions)),
    );
  } on Exception {
    return const Frame(failure: 'unreadable');
  }
}

class _SocketLink extends StreamLink {
  _SocketLink(this._socket, this._client) {
    _socket.listen(
      (Object? message) => add(
        decodeSocketFrame(
          message is List<int>
              ? utf8.decode(message, allowMalformed: true)
              : '$message',
        ),
      ),
      onError: (Object _) => add(const Frame(failure: 'socket-error')),
      onDone: () {
        add(Frame(failure: 'closed-${_socket.closeCode ?? 'without-code'}'));
        end();
      },
    );
  }

  final WebSocket _socket;
  final HttpClient _client;

  @override
  void send(
    Ask ask, {
    required String requestId,
    String? name,
    Map<String, String> headers = const <String, String>{},
    String? operation,
    Map<String, Object?>? variables,
    String? etag,
  }) => _socket.add(
    jsonEncode(<String, Object?>{
      'name': ?name,
      if (headers.isNotEmpty) 'headers': headers,
      'requestId': requestId,
      ask.name: <String, Object?>{
        'operationName': ?operation,
        'variables': ?variables,
      },
      'dataEtag': ?etag,
    }),
  );

  @override
  Future<void> close() async {
    try {
      await _socket.close(1000).timeout(const Duration(seconds: 3));
    } on Object {
      // The peer did not answer the close; the client below drops the connection.
    }
    _client.close(force: true);
  }
}

/// Reads one JSON frame of the WebSocket: `{"result": {...}}`, `{"error": {...}}`, or a bare
/// response or status.
Frame decodeSocketFrame(String text) {
  final Object? json;
  try {
    json = jsonDecode(text);
  } on FormatException {
    return const Frame(failure: 'unreadable');
  }
  if (json is! Map<String, Object?>) {
    return const Frame(failure: 'unreadable');
  }
  final Object? error = json['error'] ?? (json['code'] == null ? null : json);
  if (error is Map<String, Object?>) {
    final Object? code = error['code'];
    return Frame(
      failure: code is int && code >= 0 && code <= 16
          ? RpcStatus.fromCode(code).firebaseCode
          : 'error',
      failureMessage: '${error['message']}',
    );
  }
  final Object result = json['result'] ?? json;
  if (result is! Map<String, Object?>) {
    return const Frame(failure: 'unreadable');
  }
  final Object? data = result['data'];
  final Object? errors = result['errors'];
  return Frame(
    requestId: '${result['requestId']}',
    data: data is Map<String, Object?> ? data : null,
    etag: '${result['dataEtag'] ?? ''}',
    cancelled: result['cancelled'] == true,
    errorCount: errors is List<Object?> ? errors.length : 0,
    extensions: result['extensions'],
  );
}

// The native gRPC channel of the Firestore client. Needs `dart:io`: only the
// io side of the transport may import this file.
//
// The channel itself (keepalive, connect timeout, flow-control window, inbound
// message limit, no timeline tasks) is the shared one of
// `_firebase_transport_grpc_dart`; this file only maps Firestore's settings and
// defaults onto it.

import 'package:_firebase_transport_grpc_dart/_firebase_transport_grpc_dart.dart'
    as shared;
import 'package:cloud_firestore_dart/src/firebase/firestore/firestore_settings.dart';
import 'package:grpc/grpc_connection_interface.dart' show ClientChannelBase;

/// How often a keepalive ping is sent while there are active calls.
///
/// The Android SDK configures `ManagedChannelBuilder.keepAliveTime(30,
/// SECONDS)` "to ensure gRPC recovers from a dead connection (not typically
/// necessary, as the OS will usually notify gRPC when a connection dies, but
/// not always)". grpc-java defaults are kept for the other two settings, they
/// are also the defaults of grpc-dart: a 20 s ping timeout and no pings
/// without active calls (Firestore keeps the Listen stream open while it has
/// listeners and closes idle streams itself after one minute).
const Duration defaultKeepAlivePingInterval = Duration(seconds: 30);

/// How long to wait for the answer to a keepalive ping before the connection
/// is considered dead and shut down.
const Duration defaultKeepAliveTimeout = Duration(seconds: 20);

/// How long a connection attempt may take, in total: the TCP connection, the
/// TLS handshake and the HTTP/2 settings. The Android SDK resets the channel
/// when it stays in CONNECTING for 15 s instead of waiting for gRPC's own
/// timeout of several minutes.
const Duration defaultConnectTimeout = Duration(seconds: 15);

/// The largest response message the channel accepts: 17 MiB, the limit of the
/// Android and JS SDKs, for documents of up to 16 MiB.
const int defaultMaxInboundMessageBytes = 17 * 1024 * 1024;

/// Creates the gRPC channel that talks to the backend: the channel of
/// `_firebase_transport_grpc_dart`, with keepalive pings and an HTTP/2
/// flow-control window of [flowControlWindow] bytes for the connection and for
/// each call.
///
/// No response message longer than [maxInboundMessageBytes] reaches gRPC:
/// `package:grpc` has no limit of its own and allocates what a message's
/// prefix announces, up to 4 GiB. A larger message fails its call with
/// `RESOURCE_EXHAUSTED`.
///
/// No call of the channel records anything on the Dart developer timeline,
/// which would otherwise hold the Auth and App Check tokens of its metadata.
///
/// Throws an [ArgumentError] for an empty [host] or a [port] outside 1 to
/// 65535.
///
/// [keepAlivePingInterval], [keepAliveTimeout], [connectTimeout] and
/// [maxInboundMessageBytes] can be overridden for tests.
ClientChannelBase createGrpcChannel({
  required String host,
  required int port,
  required bool sslEnabled,
  Duration keepAlivePingInterval = defaultKeepAlivePingInterval,
  Duration keepAliveTimeout = defaultKeepAliveTimeout,
  Duration connectTimeout = defaultConnectTimeout,
  int flowControlWindow = Settings.defaultGrpcFlowControlWindow,
  int maxInboundMessageBytes = defaultMaxInboundMessageBytes,
}) {
  return shared.createGrpcChannel(
    shared.GrpcTarget(host: host, port: port, secure: sslEnabled),
    shared.GrpcChannelOptions(
      maxInboundMessageBytes: maxInboundMessageBytes,
      connectTimeout: connectTimeout,
      keepAlivePingInterval: keepAlivePingInterval,
      keepAliveTimeout: keepAliveTimeout,
      flowControlWindow: flowControlWindow,
    ),
  );
}

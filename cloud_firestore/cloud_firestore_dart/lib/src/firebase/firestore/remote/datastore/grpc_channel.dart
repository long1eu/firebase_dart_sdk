// The native gRPC channel of the Firestore client. Needs `dart:io`: only the
// io side of the transport may import this file.

import 'package:cloud_firestore_dart/src/firebase/firestore/firestore_settings.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/inbound_limit.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/keep_alive_transport.dart';
import 'package:grpc/grpc.dart';
import 'package:grpc/grpc_connection_interface.dart'
    show ClientChannelBase, ClientConnection;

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

/// The options of the gRPC channel that talks to the backend.
ChannelOptions grpcChannelOptions({
  required bool sslEnabled,
  Duration connectTimeout = defaultConnectTimeout,
}) {
  return ChannelOptions(
    credentials: sslEnabled
        ? const ChannelCredentials.secure()
        : const ChannelCredentials.insecure(),
    connectTimeout: connectTimeout,
  );
}

/// Creates the gRPC channel that talks to the backend, with keepalive pings
/// (see [KeepAliveTransportConnector]) and an HTTP/2 flow-control window of
/// [flowControlWindow] bytes for the connection and for each call (see
/// `FlowControlWindow`).
///
/// No response message longer than [maxInboundMessageBytes] reaches gRPC
/// (see `InboundLimitStream`): `package:grpc` has no limit of its own and
/// allocates what a message's prefix announces, up to 4 GiB. A larger message
/// fails its call with `RESOURCE_EXHAUSTED`. The default, 17 MiB, is the limit
/// of the Android and JS SDKs, for documents of up to 16 MiB.
///
/// No call of the channel records anything on the Dart developer timeline (see
/// [_UntracedChannel]).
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
  final ChannelOptions options = grpcChannelOptions(
    sslEnabled: sslEnabled,
    connectTimeout: connectTimeout,
  );
  return _UntracedChannel(
    KeepAliveTransportConnector(
      host: host,
      port: port,
      credentials: options.credentials,
      pingInterval: keepAlivePingInterval,
      pingTimeout: keepAliveTimeout,
      connectTimeout: options.connectTimeout,
      flowControlWindow: flowControlWindow,
      maxInboundMessageBytes: maxInboundMessageBytes,
    ),
    options: options,
  );
}

/// A channel whose calls never record anything on the Dart developer timeline.
///
/// When an application or any package sets `package:grpc`'s global
/// `isTimelineLoggingEnabled`, the stock channel gives every `ClientCall` a
/// `TimelineTask`, and the call then records its metadata (which holds the
/// Auth and App Check tokens), its requests and its responses on the timeline
/// (grpc 5.2.0 `client/channel.dart:118-120`, `client/call.dart:297-306,
/// 391-394`), where DevTools, the VM service or a saved trace can read them.
/// This channel builds each call without a task; the rest is the stock
/// `ClientChannelBase.createCall` of grpc 5.2.0, which is why pubspec.yaml
/// holds grpc to 5.2.x. Re-check this override against the new `createCall`
/// before widening that constraint.
///
/// Copied from `_UntracedChannel` in
/// `firebase_core/_firebase_transport_grpc_dart/lib/src/grpc_channel.dart`
/// (the Data Connect transport, unpublished, so Firestore cannot depend on
/// it). A fix to one copy must be made in the other.
final class _UntracedChannel extends ClientTransportConnectorChannel {
  _UntracedChannel(
    KeepAliveTransportConnector super.transportConnector, {
    required super.options,
  }) : _connector = transportConnector;

  final KeepAliveTransportConnector _connector;

  /// Also closes the connections that gRPC abandoned and no longer tracks
  /// (see [KeepAliveTransportConnector.destroyAll]): gRPC terminates only
  /// its current one.
  @override
  Future<void> terminate() async {
    try {
      await super.terminate();
    } finally {
      _connector.destroyAll();
    }
  }

  @override
  ClientCall<Q, R> createCall<Q, R>(
    ClientMethod<Q, R> method,
    Stream<Q> requests,
    CallOptions options,
  ) {
    final ClientCall<Q, R> call = ClientCall<Q, R>(method, requests, options);
    getConnection().then((ClientConnection connection) {
      if (!call.isCancelled) {
        connection.dispatchCall(call);
      }
    }, onError: call.onConnectionError);
    return call;
  }
}

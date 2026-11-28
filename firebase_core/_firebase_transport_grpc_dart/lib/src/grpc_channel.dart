// Derived from cloud_firestore/cloud_firestore_dart/lib/src/firebase/firestore/remote/datastore/
// grpc_channel.dart at commit b73a298d, synced at 42aa44f2. Changed: the factory takes a
// GrpcTarget and no Firestore settings, so there is no grpcChannelOptions; its own window
// default; the inbound message limit; checks of the arguments (ArgumentError). Both copies build
// an _UntracedChannel (Firestore's, since 2c57cbf8, is a copy of this one), which gives no call a
// timeline task, depends on grpc 5.2.x internals (the pubspec pins them), and on terminate also
// closes the connections gRPC abandoned. The keepalive defaults are Firestore's. A fix to one copy
// must be made in the other.
//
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

import 'package:_firebase_transport_grpc_dart/src/grpc_target.dart';
import 'package:_firebase_transport_grpc_dart/src/inbound_limit.dart';
import 'package:_firebase_transport_grpc_dart/src/keep_alive_transport.dart';
import 'package:grpc/grpc.dart';
import 'package:grpc/grpc_connection_interface.dart'
    show ClientChannelBase, ClientConnection;

/// The HTTP/2 flow-control window of a channel, for the connection and for each call: 256 KiB, the
/// `grpcFlowControlWindow` of the Android and JS SDKs.
const int defaultFlowControlWindow = 262144;

/// How long one connection attempt of a channel may take by default: 15 s, as Firestore's.
const Duration defaultConnectTimeout = Duration(seconds: 15);

/// How often a channel pings by default while there are active calls: 30 s, as Firestore's.
const Duration defaultKeepAlivePingInterval = Duration(seconds: 30);

/// How long a channel waits by default for any frame after a ping: 20 s, as Firestore's.
const Duration defaultKeepAliveTimeout = Duration(seconds: 20);

/// Creates a gRPC channel to [target], with keepalive pings, a limit on the size of each response
/// message, and an HTTP/2 flow-control window of [flowControlWindow] bytes.
///
/// - [maxInboundMessageBytes]: the largest response message a call may receive. A larger one ends
///   the call before anything of it is allocated (see [InboundLimitExceeded]). Must be positive.
/// - [connectTimeout]: how long one connection attempt may take, in total: the TCP connection,
///   the TLS handshake and the HTTP/2 settings.
/// - [keepAlivePingInterval]: how often a ping is sent while there are active calls.
/// - [keepAliveTimeout]: how long to wait for any frame after a ping before the connection is
///   terminated.
///
/// The defaults are those of Firestore's channel. No codec registry is set, so a compressed
/// response message is refused by `package:grpc`.
///
/// Throws an [ArgumentError] when [maxInboundMessageBytes] or [flowControlWindow] is not positive,
/// or when [flowControlWindow] is above 2^31 - 1.
ClientChannelBase createGrpcChannel(
  GrpcTarget target, {
  required int maxInboundMessageBytes,
  Duration connectTimeout = defaultConnectTimeout,
  Duration keepAlivePingInterval = defaultKeepAlivePingInterval,
  Duration keepAliveTimeout = defaultKeepAliveTimeout,
  int flowControlWindow = defaultFlowControlWindow,
}) {
  if (maxInboundMessageBytes < 1) {
    throw ArgumentError.value(
      maxInboundMessageBytes,
      'maxInboundMessageBytes',
      'must be positive',
    );
  }
  if (flowControlWindow < 1 || flowControlWindow > 0x7fffffff) {
    throw ArgumentError.value(
      flowControlWindow,
      'flowControlWindow',
      'must be 1 to 2^31 - 1',
    );
  }
  final ChannelOptions options = ChannelOptions(
    credentials: target.secure
        ? const ChannelCredentials.secure()
        : const ChannelCredentials.insecure(),
    connectTimeout: connectTimeout,
  );
  return _UntracedChannel(
    KeepAliveTransportConnector(
      host: target.host,
      port: target.port,
      credentials: options.credentials,
      pingInterval: keepAlivePingInterval,
      pingTimeout: keepAliveTimeout,
      maxInboundMessageBytes: maxInboundMessageBytes,
      connectTimeout: connectTimeout,
      flowControlWindow: flowControlWindow,
    ),
    options: options,
  );
}

/// A channel whose calls never record anything on the Dart developer timeline.
///
/// When an application or any package sets `package:grpc`'s global `isTimelineLoggingEnabled`,
/// the stock channel gives every `ClientCall` a `TimelineTask`, and the call then records its
/// metadata (which holds the Auth and App Check tokens), its requests and its responses on the
/// timeline (grpc 5.2.0 `client/channel.dart:118-120`, `client/call.dart:297-306, 391-394`), where
/// DevTools, the VM service or a saved trace can read them. This channel builds each call without a
/// task; the rest is the stock `ClientChannelBase.createCall`.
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

## Unreleased

- Requires grpc 5.2.1 and http2 3. `KeepAliveTransportConnection` implements http2 3's `peerMaxConcurrentStreams` and
  `terminate(errorCode, message)`.

## 0.1.1

- No code change. `cloud_firestore_dart` now builds its channel on this package instead of keeping copies of its
  files; the file headers and the README say so. The flow-control window tests moved here from Firestore.

## 0.1.0

First version. Internal gRPC channel helpers shared by the `firebase_*_dart` packages of this repository. Not for
application code. VM only.

- `GrpcTarget`: host, port and TLS of a channel, and the origin its tokens are fetched for; with `==` and `hashCode`.
- `GrpcChannelOptions` and `createGrpcChannel(target, options)`: keepalive pings, a connect timeout, a 256 KiB
  flow-control window and a limit on the size of each response message (`maxInboundMessageBytes`, required), checked
  on the announced length before anything is allocated (`InboundLimitExceeded`, with `==` and `hashCode`).
- `GrpcCaller(target, options: ...)` and `RpcMethod`: calls with the tokens of one attempt as metadata (through
  `RequestTokens.takeHeaders` of `_firebase_transport_dart`), checked product headers and a required deadline.
  `GrpcCaller.test(target, channel)` takes a ready channel, for tests.
- `rpcStatusOfGrpcError` and `grpcVersion`.

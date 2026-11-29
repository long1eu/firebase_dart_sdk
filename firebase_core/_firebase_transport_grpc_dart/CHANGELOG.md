## Unreleased

### Breaking (unreleased API)

The package was never published, so these changes have no deprecation path; the callers in this repository are updated.

- **`GrpcChannelOptions`** is a new const value with the channel settings. `createGrpcChannel(target, options)` takes it
  instead of five named parameters, and `GrpcCaller(target, options: ...)` takes it instead of `maxInboundMessageBytes`.
  The four `default*` constants are removed: the defaults are those of the constructor. Migration:
  `GrpcCaller(target, options: const GrpcChannelOptions(maxInboundMessageBytes: n))`.
- **`GrpcCaller(channel:)` is `GrpcCaller.test(target, channel)`**, a `@visibleForTesting` constructor.
- Follows `_firebase_transport_dart`: `RequestTokens.takeHeaders` replaces `headersFor`, and tests use `fakeRequestTokens`.

- `GrpcTarget` and `InboundLimitExceeded` get `==` and `hashCode`.
- Docs: no longer cite the Android and JS SDKs as provenance.

## 0.1.0

First version. Internal gRPC channel helpers shared by the `firebase_*_dart` packages of this repository. Not for
application code. VM only.

- `GrpcTarget`: host, port and TLS of a channel, and the origin its tokens are fetched for.
- `createGrpcChannel`: keepalive pings, a connect timeout, a 256 KiB flow-control window and a limit on the size of each
  response message, checked on the announced length before anything is allocated (`InboundLimitExceeded`).
- `GrpcCaller` and `RpcMethod`: calls with the tokens of one attempt as metadata, checked product headers and a required
  deadline.
- `rpcStatusOfGrpcError` and `grpcVersion`.
